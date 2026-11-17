// The Notes list's search and day filter (search R1, R2): the notes whose words match the query and whose day is in the
// chosen range, each with its first snippet. A note's text is read from its file by the first search that needs it, off
// the main actor, and kept folded in memory until the note changes; nothing is read in the background or on a timer, and
// nothing runs while no search is set.

import DeliaCore
import DeliaStore
import Foundation
import Observation

/// `shared/config/notes.json`, of which the Mac reads `search` (search R1, R2).
struct NotesConfig: Decodable { let search: SearchLimits }
struct SearchLimits: Decodable { let delayMs: Int; let snippetChars: Int; let queryMaxChars: Int }

@MainActor @Observable final class NoteSearch {
    /// The search field's text, and the first and last day, `YYYY-MM-DD`; each change searches `delayMs` later (R2).
    var query = "" { didSet { if query != oldValue { schedule() } } }
    var from: String? { didSet { if from != oldValue { schedule() } } }
    var to: String? { didSet { if to != oldValue { schedule() } } }
    /// The ids of the notes that match, nil while no word and no day is set, so the list shows every note.
    private(set) var matches: Set<String>?
    /// Each match's first snippet (R1, R2).
    private(set) var snippets: [String: String] = [:]
    /// The query is longer than `queryMaxChars`, so it is not run, and the page says so (R2).
    private(set) var tooLong = false
    let limits: SearchLimits
    var isSet: Bool { !query.isEmpty || from != nil || to != nil }
    @ObservationIgnored private var texts: [String: Search.Text] = [:]
    /// Counts each change of a note, so a read that began before the change is not kept.
    @ObservationIgnored private var versions: [String: Int] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    private let library: NotesLibrary
    private let read: @Sendable (String) throws -> StoredNote

    /// `read` is the store's `read`, which changes nothing and never waits for a save.
    init(library: NotesLibrary, limits: SearchLimits, read: @escaping @Sendable (String) throws -> StoredNote) {
        self.library = library; self.limits = limits; self.read = read
        library.changed = { [weak self] id, listed in self?.changed(id, listed: listed) }
    }
    /// Clear: the words and both days (R2).
    func clear() { query = ""; from = nil; to = nil }

    /// A note's text may have changed (`id`), or the list did: the note's kept text goes, and a search that is set runs
    /// again when a note is added or goes, is renamed or changes status, never for a My notes save alone (R2).
    private func changed(_ id: String?, listed: Bool) {
        if let id { texts[id] = nil; versions[id, default: 0] += 1 }
        if listed, matches != nil || tooLong { schedule() }
    }
    private func schedule() {
        task?.cancel()
        let delay = limits.delayMs
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }
    /// One search over the listed notes; a newer one cancels it, so only the newest shows (R2).
    func run() async {
        let words = Search.words(query), filter = SearchFilter(from: from, to: to)
        tooLong = query.count > limits.queryMaxChars
        guard !tooLong else { matches = []; snippets = [:]; return }
        guard !words.isEmpty || from != nil || to != nil else { matches = nil; snippets = [:]; return }
        // The Mac has no people yet, so there is no person to filter by.
        let ids = library.rows.filter { Search.passes(startLocal: $0.header.startLocal, people: [], filter: filter) }.map(\.id)
        guard !words.isEmpty else { matches = Set(ids); snippets = [:]; return }
        let seen = versions
        let found = await Self.find(ids, words: words, kept: texts, read: read, maxChars: limits.snippetChars)
        for (id, text) in found.read where versions[id] == seen[id] { texts[id] = text }
        guard !Task.isCancelled else { return }
        matches = found.matches; snippets = found.snippets
    }

    private struct Found: Sendable { var matches: Set<String> = []; var snippets: [String: String] = [:]; var read: [String: Search.Text] = [:] }
    /// Off the main actor, the notes shared out over the processor's cores: each note's text as kept, else read from its
    /// file; a note that cannot be read now is left out, as the list leaves it. Each part yields after each note, so a long
    /// first search never holds the threads other work, the main actor's wake-ups too, waits for. A cancelled search stops
    /// early and still hands back what it read.
    @concurrent private nonisolated static func find(_ ids: [String], words: [String], kept: [String: Search.Text],
                                                     read: @escaping @Sendable (String) throws -> StoredNote, maxChars: Int) async -> Found {
        let cores = ProcessInfo.processInfo.activeProcessorCount, size = max(1, (ids.count + cores - 1) / cores)
        return await withTaskGroup(of: Found.self) { group in
            for start in stride(from: 0, to: ids.count, by: size) {
                let part = Array(ids[start..<min(start + size, ids.count)])
                group.addTask {
                    var found = Found()
                    for id in part where !Task.isCancelled {
                        let text: Search.Text
                        if let known = kept[id] { text = known } else {
                            guard let note = try? read(id) else { continue }
                            text = Search.Text(Search.fields(note)); found.read[id] = text
                            await Task.yield()
                        }
                        guard let hit = Search.found(text, words: words, maxChars: maxChars, perCall: 1) else { continue }
                        found.matches.insert(id); found.snippets[id] = hit.first?.text
                    }
                    return found
                }
            }
            return await group.reduce(into: Found()) { all, part in
                all.matches.formUnion(part.matches); all.snippets.merge(part.snippets) { a, _ in a }; all.read.merge(part.read) { a, _ in a }
            }
        }
    }
}
