// The Notes list's search and day filter (search R1, R2): the notes whose words match the query and whose day is in the
// chosen range, each with its first snippet. A note's text, its summary's included, is read from its files by the first
// search that needs it, off the main actor, and kept, one copy and up to `cacheBytes`, until the note or its summary changes,
// the search is cleared or the window closes; nothing is read in the background or on a timer, nothing is kept or runs while no search is set, and nothing
// runs while the window is closed.

import DeliaCore
import DeliaStore
import Foundation
import Observation
import Synchronization

/// `shared/config/notes.json`, of which the Mac reads `search` (search R1, R2).
struct NotesConfig: Decodable { let search: SearchLimits }
struct SearchLimits: Decodable {
    let delayMs: Int, snippetChars: Int, queryMaxChars: Int
    /// The most text, in UTF-8 bytes, kept between searches; a note past it is read again at each search.
    let cacheBytes: Int
    var valid: Bool { delayMs >= 0 && snippetChars > 0 && queryMaxChars > 0 && cacheBytes >= 0 }
}

@MainActor @Observable final class NoteSearch {
    /// The search field's text, and the first and last day, `YYYY-MM-DD`; each change searches `delayMs` later (R2).
    var query = "" { didSet { if query != oldValue { schedule() } } }
    var from: String? { didSet { if from != oldValue { schedule() } } }
    var to: String? { didSet { if to != oldValue { schedule() } } }
    /// The Collection filter's collection, nil for Any: it narrows the list the search leaves, so it searches nothing
    /// (collections R5).
    var collection: String?
    /// The ids of the notes that match, nil while no word and no day is set, so the list shows every note.
    private(set) var matches: Set<String>?
    /// Each match's first snippet (R1, R2).
    private(set) var snippets: [String: String] = [:]
    /// The query is longer than `queryMaxChars` Unicode scalars, as Windows counts, so it is not run, and the page says so (R2).
    private(set) var tooLong = false
    let limits: SearchLimits
    var isSet: Bool { !query.isEmpty || from != nil || to != nil }
    /// The bytes of text kept, never more than `cacheBytes`.
    @ObservationIgnored private(set) var cachedBytes = 0
    /// The bytes of text the last scan kept for the cache, within what `cacheBytes` left it.
    @ObservationIgnored private(set) var lastScanBytes = 0
    /// The window is closed: nothing searches until it opens again.
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var texts: [String: Search.Text] = [:]
    /// Counts each change of a note, so a read that began before the change is not kept.
    @ObservationIgnored private var versions: [String: Int] = [:]
    /// Counts each search started and each change that overtakes one: only the newest search shows (R2).
    @ObservationIgnored private var generation = 0
    /// Counts each release of the kept text, so a search that read before it keeps nothing.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The counts of each note's summary saves last seen, and what follows them.
    @ObservationIgnored private var savedCounts: [String: Int] = [:]
    @ObservationIgnored private var summaries: Observed?
    private let library: NotesLibrary
    private let read: @Sendable (String) throws -> StoredNote
    private let summary: @Sendable (String) -> String?

    /// `read` is the store's `read`, which changes nothing and never waits for a save, and `summary` its `readSummary`, which
    /// sets no file aside.
    init(library: NotesLibrary, limits: SearchLimits, read: @escaping @Sendable (String) throws -> StoredNote,
         summary: @escaping @Sendable (String) -> String? = { _ in nil }) {
        self.library = library; self.limits = limits; self.read = read; self.summary = summary
        library.changed = { [weak self] id, listed in self?.changed(id, listed: listed) }
    }
    /// R2: a note's summary saved or ticked, as `saved` counts them by note (`SummaryRunner.saved`), drops its kept text and
    /// runs a set search again.
    func follow(_ saved: @escaping @MainActor () -> [String: Int]) {
        savedCounts = saved()
        summaries = Observed { [weak self] in
            let now = saved()
            guard let self else { return }
            for (id, count) in now where savedCounts[id] != count { changed(id, listed: true) }
            savedCounts = now
        }
    }
    /// Clear: the words, both days and the collection (R2, collections R5).
    func clear() { query = ""; from = nil; to = nil; collection = nil }
    /// The window closed: nothing searches, a search waiting or under way is dropped and the kept text goes; the search and
    /// what it shows stay for the window's return.
    func suspend() { suspended = true; task?.cancel(); generation += 1; release() }
    /// The window opened: a search that is set runs again.
    func resume() { suspended = false; if isSet { schedule() } }
    private func release() { texts = [:]; cachedBytes = 0; epoch += 1 }

    /// A note's text may have changed (`id`), or the list did: the note's kept text goes, and a search that is set runs
    /// again, overtaking one still running, when a note is added or goes, is renamed, changes status or has its words or
    /// a speaker's name changed by the user; never for a My notes save or a live line alone (R2).
    private func changed(_ id: String?, listed: Bool) {
        if let id, let text = texts.removeValue(forKey: id) { cachedBytes -= text.bytes }
        if let id { versions[id, default: 0] += 1 }
        if listed, isSet { schedule() }
    }
    private func schedule() {
        task?.cancel(); generation += 1
        guard !suspended else { return }
        let delay = limits.delayMs
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }
    /// One search over the listed notes; a newer one, or a change that overtakes it, means it never shows (R2).
    func run() async {
        guard !suspended else { return }
        generation += 1
        let mine = generation, words = Search.words(query), filter = SearchFilter(from: from, to: to)
        if words.isEmpty { release() } // no words: nothing reads the kept text, so none is held
        tooLong = query.unicodeScalars.count > limits.queryMaxChars
        guard !tooLong else { matches = []; snippets = [:]; return }
        guard !words.isEmpty || from != nil || to != nil else { matches = nil; snippets = [:]; return }
        // The Mac has no people yet, so there is no person to filter by.
        let ids = library.rows.filter { Search.passes(startLocal: $0.header.startLocal, people: [], filter: filter) }.map(\.id)
        guard !words.isEmpty else { matches = Set(ids); snippets = [:]; return }
        let seen = versions, kept = epoch
        let found = await Self.find(ids, words: words, kept: texts, read: read, summary: summary, maxChars: limits.snippetChars,
                                    room: Room(max(0, limits.cacheBytes - cachedBytes)))
        lastScanBytes = found.read.values.reduce(0) { $0 + $1.bytes }
        // What the scan kept stays, unless its note changed or the text was let go meanwhile.
        for (id, text) in found.read where kept == epoch && versions[id] == seen[id] && texts[id] == nil
            && cachedBytes + text.bytes <= limits.cacheBytes {
            texts[id] = text; cachedBytes += text.bytes
        }
        guard mine == generation else { return }
        matches = found.matches; snippets = found.snippets
    }

    private struct Found: Sendable { var matches: Set<String> = []; var snippets: [String: String] = [:]; var read: [String: Search.Text] = [:] }
    /// What is left of `cacheBytes` for one scan, shared by its parts: a part keeps a text it read only while it fits, so a
    /// scan never holds more than the budget, and a text that does not fit goes once it is matched.
    private final class Room: Sendable {
        private let left: Mutex<Int>
        init(_ bytes: Int) { left = Mutex(bytes) }
        func take(_ bytes: Int) -> Bool { left.withLock { guard $0 >= bytes else { return false }; $0 -= bytes; return true } }
    }
    /// Off the main actor, the notes shared out over the processor's cores: each note's text as kept, else read from its
    /// file; a note that cannot be read now is left out, as the list leaves it. Each part yields after each note, so a long
    /// first search never holds the threads other work, the main actor's wake-ups too, waits for. A cancelled search stops
    /// early and still hands back what it read.
    @concurrent private nonisolated static func find(_ ids: [String], words: [String], kept: [String: Search.Text],
                                                     read: @escaping @Sendable (String) throws -> StoredNote,
                                                     summary: @escaping @Sendable (String) -> String?, maxChars: Int,
                                                     room: Room) async -> Found {
        let cores = ProcessInfo.processInfo.activeProcessorCount, size = max(1, (ids.count + cores - 1) / cores)
        return await withTaskGroup(of: Found.self) { group in
            for start in stride(from: 0, to: ids.count, by: size) {
                let part = Array(ids[start..<min(start + size, ids.count)])
                group.addTask {
                    var found = Found()
                    for id in part where !Task.isCancelled {
                        await Task.yield()
                        let text: Search.Text
                        if let known = kept[id] { text = known } else {
                            guard let note = try? read(id) else { continue }
                            text = Search.Text(Search.fields(note, summary: summary(id)))
                            if room.take(text.bytes) { found.read[id] = text }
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
