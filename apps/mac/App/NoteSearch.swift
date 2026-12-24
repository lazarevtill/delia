// The Notes list's search and its person and day filters (search R1, R2): the notes whose words match the query, whose day is
// in the chosen range and whose people hold the person picked, each with its first snippet. A note's text, its summary's
// included, and its people are read from its files by the first search that needs them, off the main actor, and kept, one
// copy and up to `cacheBytes`, until the note, its summary or its people change, the search is cleared or the window closes;
// with a person and no words only the meeting files are read, and nothing is kept. The person list is read when the filter
// opens and again as the calls' people change while it is open or a person is picked. Nothing is read in the background or
// on a timer, nothing is kept or runs while no search is set, and nothing runs while the window is closed. The sidebar's
// search (R3) reads every listed note through the same scan and kept text, with no filter, only while its field has the
// cursor and holds a word.

import DeliaCore
import DeliaStore
import Foundation
import Observation
import Synchronization

/// `shared/config/notes.json`, of which the Mac reads `search` (search R1, R2), `deleteUndoMs` and `trashNamed` (note R17), and `paragraphChars` (note R28).
struct NotesConfig: Decodable {
    let search: SearchLimits
    /// Note R17: how long the Trash notice shows, and the most notes the alert of moves that failed names.
    let deleteUndoMs: Int, trashNamed: Int
    /// Note R28: how many characters a paragraph of the transcript gets before a sentence's end ends it.
    let paragraphChars: Int
}
struct SearchLimits: Decodable {
    let delayMs: Int, snippetChars: Int, queryMaxChars: Int
    /// The most text, in UTF-8 bytes, kept between searches; a note past it is read again at each search.
    let cacheBytes: Int
    /// The most notes the sidebar's list shows, and the first words that make its words a question (R3).
    let flyoutResults: Int, questionWords: [String]
    var valid: Bool { delayMs >= 0 && snippetChars > 0 && queryMaxChars > 0 && cacheBytes >= 0 && flyoutResults > 0 }
}

/// R3: one option of the sidebar's list: Ask about this, or a note with its first line with a word, none when that line is its
/// title.
enum SidebarOption {
    case ask, note(ListedNote, line: String?)
    var id: String { if case .note(let row, _) = self { row.id } else { "ask" } }
}

@MainActor @Observable final class NoteSearch {
    /// The search field's text, and the first and last day, `YYYY-MM-DD`; each change searches `delayMs` later (R2).
    var query = "" { didSet { if query != oldValue { schedule() } } }
    var from: String? { didSet { if from != oldValue { schedule() } } }
    var to: String? { didSet { if to != oldValue { schedule() } } }
    /// The person picked, nil for Anyone; each change searches `delayMs` later, as a day does (R2).
    var person: String? { didSet { if person.map(scalars) != oldValue.map(scalars) { schedule() } } }
    /// Everyone in the calls' people once, compared as the filter compares them, sorted by name (R2): read when the filter
    /// opens, read again while it is open or a person is picked, and dropped when the window closes.
    private(set) var people: [String] = []
    /// The person picker's selection: the person picked, by `pickerKey`, so two spellings Swift's string equality holds equal
    /// are two choices; a key no one in the list has picks no one.
    var picked: [UInt8]? {
        get { person.map(Self.pickerKey) }
        set { person = newValue.flatMap { key in people.first { Self.pickerKey($0) == key } } }
    }
    /// A person as the picker tells them apart: their UTF-8 bytes.
    nonisolated static func pickerKey(_ name: String) -> [UInt8] { Array(name.utf8) }
    /// The filter is open, so its person list is read now and kept up to date.
    var filterShown = false { didSet { if filterShown, !oldValue { readPeople() } } }
    /// The Collection filter's collection, nil for Any: it narrows the list the search leaves, so it searches nothing
    /// (collections R5).
    var collection: String?
    /// R3: the sidebar field's words, and whether the field has the cursor; while it has it and they hold a word, each change
    /// searches every listed note `delayMs` later, with no filter.
    var sidebarQuery = "" { didSet { if scalars(sidebarQuery) != scalars(oldValue) { answered(nil); scheduleSidebar(); refreshSidebar() } } }
    var sidebarFocused = false { didSet { if sidebarFocused != oldValue { scheduleSidebar(); refreshSidebar() } } }
    /// R3: the sidebar's list shows: its field has the cursor and holds a word.
    var sidebarOpen: Bool { sidebarFocused && !Search.words(sidebarQuery).isEmpty }
    /// R3: the sidebar's words are longer than `queryMaxChars` Unicode scalars, so they are not run, and its list says so.
    var sidebarTooLong: Bool { sidebarQuery.unicodeScalars.count > limits.queryMaxChars }
    /// R3: the newest answer of the sidebar's search, the words it answered and the search it came from: each note found with its
    /// people and its first line with a word.
    private(set) var sidebarFound: (query: String, generation: Int, hits: [String: (people: [String], line: SearchLine?)])?
    /// R3: the sidebar's options, worked out when its words, its answer, the list or the collections change, never per redraw or
    /// key: Ask about this where `Search.askPlace` puts it, only while a call is ready, as Home has Ask only then (ask R3), and the
    /// notes of the answer for these very words, ranked.
    private(set) var sidebarOptions: [SidebarOption] = []
    /// Collections R5: how many of the listed notes each collection holds, counted again when the list or the collections change.
    private(set) var collectionCounts: [String: Int] = [:]
    /// The ids of the notes that match, nil while no word and no day is set, so the list shows every note.
    private(set) var matches: Set<String>?
    /// Each match's first snippet (R1, R2).
    private(set) var snippets: [String: String] = [:]
    /// The query is longer than `queryMaxChars` Unicode scalars, as Windows counts, so it is not run, and the page says so (R2).
    private(set) var tooLong = false
    let limits: SearchLimits
    var isSet: Bool { !query.isEmpty || from != nil || to != nil || person != nil }
    /// The bytes of text kept, never more than `cacheBytes`.
    @ObservationIgnored private(set) var cachedBytes = 0
    /// The bytes of text the last scan kept for the cache, within what `cacheBytes` left it.
    @ObservationIgnored private(set) var lastScanBytes = 0
    /// The window is closed: nothing searches until it opens again.
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var texts: [String: Kept] = [:]
    /// Counts each change of a note, so a read that began before the change is not kept.
    @ObservationIgnored private var versions: [String: Int] = [:]
    /// Counts each search started and each change that overtakes one: only the newest search shows (R2).
    @ObservationIgnored private var generation = 0
    /// Counts each release of the kept text, so a search that read before it keeps nothing.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The sidebar's own: only its newest search shows (R3).
    @ObservationIgnored private var sidebarGeneration = 0
    @ObservationIgnored private var sidebarTask: Task<Void, Never>?
    /// R3: the answer's notes ranked and cut to `flyoutResults`, for the words of `sidebarFound`.
    @ObservationIgnored private var sidebarRanked: [SidebarOption] = []
    /// Each listed note's collection, as `followCollections` reads it.
    @ObservationIgnored private var membership: [String: NoteCollection] = [:]
    @ObservationIgnored private var collectionsSeen: Observed?
    /// R3: Returns pressed before the answer came, each told the search whose answer came for the words shown, or nil as the words
    /// changed or the list closed first.
    @ObservationIgnored private var answerWaits: [CheckedContinuation<Int?, Never>] = []
    /// For tests: called once an answer is published and handed to the Returns waiting for it, before any of them goes on.
    @ObservationIgnored var sidebarPublished: (() -> Void)?
    /// For tests: the sidebar's searches scheduled or run, and its rankings.
    @ObservationIgnored private(set) var sidebarSearches = 0
    @ObservationIgnored private(set) var sidebarRankings = 0
    /// What is left of `cacheBytes` for every scan and the kept text together (R2, R3).
    @ObservationIgnored private let room: Room
    /// For tests: the most bytes the scans and the kept text held at once.
    var heldPeak: Int { room.peak }
    /// The counts of each note's summary saves last seen, and what follows them.
    @ObservationIgnored private var savedCounts: [String: Int] = [:]
    @ObservationIgnored private var summaries: Observed?
    /// The counts of each note's people saves last seen, and what follows them.
    @ObservationIgnored private var peopleCounts: [String: Int] = [:]
    @ObservationIgnored private var peopleSaves: Observed?
    /// Counts each read of the person list: only the newest one's list is kept.
    @ObservationIgnored private var peopleRead = 0
    /// Counts each read of the person list that has ended, kept or dropped, so a test waits for a read rather than for time.
    @ObservationIgnored private(set) var peopleReadsEnded = 0
    @ObservationIgnored private var peopleTask: Task<Void, Never>?
    private let library: NotesLibrary
    private let read: @Sendable (String) throws -> StoredNote
    private let summary: @Sendable (String) -> String?
    private let meeting: @Sendable (String) async -> [String]

    /// `read` is the store's `read`, which changes nothing and never waits for a save, `summary` its `readSummary` and
    /// `meeting` the people of its `readMeeting`, none for a file it cannot read, which set no file aside.
    init(library: NotesLibrary, limits: SearchLimits, read: @escaping @Sendable (String) throws -> StoredNote,
         summary: @escaping @Sendable (String) -> String? = { _ in nil }, meeting: @escaping @Sendable (String) async -> [String] = { _ in [] }) {
        self.library = library; self.limits = limits; self.read = read; self.summary = summary; self.meeting = meeting
        room = Room(limits.cacheBytes)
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
    /// R2: a note's people saved, as `saved` counts them by note (`NotePeople.saved`), drops its kept text and people, runs a
    /// set search again and reads the person list again while it is open or a person is picked.
    func followPeople(_ saved: @escaping @MainActor () -> [String: Int]) {
        peopleCounts = saved()
        peopleSaves = Observed { [weak self] in
            let now = saved()
            guard let self else { return }
            let changedIDs = now.filter { peopleCounts[$0.key] != $0.value }.map(\.key)
            for id in changedIDs { changed(id, listed: true) }
            peopleCounts = now
        }
    }
    /// Clear: the words, the person, both days and the collection (R2, collections R5).
    func clear() { query = ""; person = nil; from = nil; to = nil; collection = nil }
    /// The window closed: nothing searches, a search waiting or under way is dropped and the kept text and the person list
    /// go; the search and what it shows stay for the window's return, and the sidebar's field is emptied (R3).
    func suspend() {
        suspended = true; task?.cancel(); generation += 1; release()
        peopleTask?.cancel(); peopleRead += 1; people = []
        sidebarQuery = ""; sidebarFocused = false
    }
    /// The window opened: a search that is set runs again, and a person picked is read again with the list.
    func resume() { suspended = false; if isSet { schedule() }; if person != nil { readPeople() } }
    private func release() { room.give(cachedBytes); texts = [:]; cachedBytes = 0; epoch += 1 }

    /// A note's text may have changed (`id`), or the list did: the note's kept text goes, and a search that is set runs
    /// again, overtaking one still running, when a note is added or goes, is renamed, changes status or has its words or
    /// a speaker's name changed by the user; never for a My notes save or a live line alone (R2).
    private func changed(_ id: String?, listed: Bool) {
        if let id, let text = texts.removeValue(forKey: id) { cachedBytes -= text.bytes; room.give(text.bytes) }
        if let id { versions[id, default: 0] += 1 }
        if listed, isSet { schedule() }
        if listed, sidebarOpen { scheduleSidebar() }
        if listed { recount(); rankSidebar(); refreshSidebar() }
        if listed, filterShown || person != nil { readPeople() }
    }
    /// R2: the person list, read off the main actor from the listed notes' meeting files; only the newest read is kept, and
    /// the person picked then takes the list's spelling of the same person, or none when they are in no call.
    private func readPeople() {
        guard !suspended else { return }
        peopleTask?.cancel(); peopleRead += 1
        let mine = peopleRead, ids = library.rows.map(\.id), meeting = meeting
        peopleTask = Task { [weak self] in
            let list = await Self.everyone(ids, meeting: meeting)
            guard let self else { return }
            peopleReadsEnded += 1
            guard mine == peopleRead else { return }
            people = list
            if let picked = person { let key = Search.personKey(picked); person = list.first { Search.personKey($0) == key } }
        }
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
        let mine = generation, words = Search.words(query), filter = SearchFilter(from: from, to: to), person = person
        if words.isEmpty, !sidebarOpen { release() } // no words: nothing reads the kept text, so none is held
        tooLong = query.unicodeScalars.count > limits.queryMaxChars
        guard !tooLong else { matches = []; snippets = [:]; return }
        guard !words.isEmpty || from != nil || to != nil || person != nil else { matches = nil; snippets = [:]; return }
        let ids = library.rows.filter { Search.passes(startLocal: $0.header.startLocal, people: [], filter: filter) }.map(\.id)
        guard !words.isEmpty else {
            // With no words, only the meeting files of the notes the days leave are read, and nothing is kept.
            let found = if let person { await Self.attending(ids, person: person, meeting: meeting) } else { Set(ids) }
            guard mine == generation else { return }
            matches = found; snippets = [:]; return
        }
        let found = await scan(ids, words: words, person: person)
        guard mine == generation else { return }
        matches = found.matches; snippets = found.snippets.mapValues(\.text)
    }

    /// R3: the sidebar's search, `delayMs` after a change while its list shows; closed, its answer goes, a Return waiting for it is
    /// told none comes, and with no word in the Notes page's search the kept text goes too.
    private func scheduleSidebar() {
        sidebarTask?.cancel(); sidebarGeneration += 1
        guard !suspended, sidebarOpen, !sidebarTooLong else {
            sidebarFound = nil; sidebarRanked = []; answered(nil)
            if !sidebarOpen, Search.words(query).isEmpty { release() }
            return
        }
        sidebarSearches += 1
        let delay = limits.delayMs
        sidebarTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            await self?.runSidebar()
        }
    }
    /// R3: one search of the sidebar's words over every listed note, with no filter; a newer one, or its task cancelled before it
    /// began or while it read, means it never shows. Its answer is ranked once, and a Return waiting for it is told.
    func runSidebar() async {
        guard !Task.isCancelled, !suspended, sidebarOpen, !sidebarTooLong else { return }
        sidebarGeneration += 1; sidebarSearches += 1
        let mine = sidebarGeneration, text = sidebarQuery
        let found = await scan(library.rows.map(\.id), words: Search.words(text), person: nil)
        guard !Task.isCancelled, mine == sidebarGeneration else { return }
        sidebarFound = (text, mine, Dictionary(uniqueKeysWithValues: found.matches.map { ($0, (found.people[$0] ?? [], found.snippets[$0])) }))
        rankSidebar(); refreshSidebar(); answered(mine); sidebarPublished?()
    }
    /// R3: the newest answer is for the words the field holds: the list shows its notes.
    var sidebarAnswered: Bool { sidebarFound.map { scalars($0.query) == scalars(sidebarQuery) } ?? false }
    /// R3: that answer is also of the newest search: no change since started another, so Return may act on it.
    var sidebarCurrent: Bool { sidebarAnswered && sidebarFound?.generation == sidebarGeneration }
    /// R3: which answer the list shows, a new one with each search that answers, for VoiceOver to hear each.
    var sidebarAnswerID: Int? { sidebarFound?.generation }
    /// R3: Return in the field: the option shown as chosen, `active` clamped to the list, of the current answer for the words shown,
    /// waiting for it while it is on its way; nil when, right before it would open, the words changed, the list closed or a newer
    /// search began than the one whose answer it waited for. Words too long are never searched, so their Return takes what shows.
    func sidebarReturn(active: @MainActor () -> Int) async -> SidebarOption? {
        guard sidebarOpen else { return nil }
        let words = scalars(sidebarQuery)
        var answer = sidebarCurrent ? sidebarFound?.generation : nil
        if !sidebarTooLong, answer == nil {
            answer = await sidebarWait()
            guard answer != nil else { return nil }
        }
        guard sidebarOpen, scalars(sidebarQuery) == words, sidebarTooLong || (sidebarCurrent && sidebarFound?.generation == answer) else { return nil }
        return sidebarChosen(sidebarOptions, active: active())
    }
    /// R3: true once the newest search for the words shown answers; false when the words change or the list closes first.
    func sidebarAnswerNow() async -> Bool { sidebarCurrent ? true : await sidebarWait() != nil }
    /// For tests: the Returns waiting for an answer.
    var sidebarReturnsWaiting: Int { answerWaits.count }
    /// The search whose answer came for the words shown, run now in place of the one waiting, unless a Return already waits, for
    /// which a search is under way or due; nil when the words change or the list closes first. A search a change overtook answers
    /// nothing, as it is never the newest.
    private func sidebarWait() async -> Int? {
        guard !suspended, sidebarOpen, !sidebarTooLong else { return nil }
        return await withCheckedContinuation { continuation in
            let due = !answerWaits.isEmpty
            answerWaits.append(continuation)
            guard !due else { return }
            sidebarTask?.cancel(); sidebarGeneration += 1; sidebarSearches += 1
            sidebarTask = Task { [weak self] in await self?.runSidebar() }
        }
    }
    private func answered(_ answer: Int?) {
        let waits = answerWaits; answerWaits = []
        for wait in waits { wait.resume(returning: answer) }
    }
    /// R3, collections R5: each listed note's collection, as `membership` reads it, again whenever it changes; the counts and the
    /// sidebar's order follow with no search. The work runs after the read, so only the collections are followed.
    func followCollections(_ membership: @escaping @MainActor () -> [String: NoteCollection]) {
        collectionsSeen = Observed { [weak self] in
            let now = membership()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.membership = now; recount(); rankSidebar(); refreshSidebar()
            }
        }
    }
    private func recount() {
        collectionCounts = library.rows.reduce(into: [:]) { counts, row in if let id = membership[row.id]?.id { counts[id, default: 0] += 1 } }
    }
    /// R3: the answer's notes that the list still has, a word in the title first, then in a person's or the collection's name,
    /// then the rest, each group newest first as the list has them, at most `flyoutResults`.
    private func rankSidebar() {
        sidebarRankings += 1
        guard let found = sidebarFound else { sidebarRanked = []; return }
        let words = Search.words(found.query)
        let hits = library.rows.compactMap { row in found.hits[row.id].map { (row: row, hit: $0) } }
        let ranks = hits.map { Search.rank(title: $0.row.header.title, people: $0.hit.people, collection: membership[$0.row.id]?.name, words: words) }
        sidebarRanked = hits.indices.sorted { (ranks[$0], $0) < (ranks[$1], $1) }.prefix(limits.flyoutResults).map {
            .note(hits[$0].row, line: hits[$0].hit.line.flatMap { $0.field == "title" ? nil : $0.text })
        }
    }
    /// R3: the options again from what is ranked: the notes only of the answer for the words shown.
    private func refreshSidebar() {
        let notes = sidebarAnswered ? sidebarRanked : []
        let ask = library.callIDs.isEmpty ? nil : Search.askPlace(sidebarQuery, questionWords: limits.questionWords)
        sidebarOptions = switch ask {
        case .first?: [.ask] + notes
        case .last?: notes + [.ask]
        case nil: notes
        }
    }

    /// One scan over `ids` with the kept text: what it read stays, within the room every scan shares, unless its note changed or the
    /// text was let go meanwhile.
    private func scan(_ ids: [String], words: [String], person: String?) async -> Found {
        let seen = versions, kept = epoch
        let found = await Self.find(ids, words: words, person: person, kept: texts, read: read, summary: summary, meeting: meeting,
                                    maxChars: limits.snippetChars, room: room)
        lastScanBytes = found.read.values.reduce(0) { $0 + $1.bytes }
        // Each text read holds its share of the room: kept, it holds it until let go; not kept, it gives it back now.
        for (id, text) in found.read {
            if kept == epoch && versions[id] == seen[id] && texts[id] == nil { texts[id] = text; cachedBytes += text.bytes } else { room.give(text.bytes) }
        }
        return found
    }

    /// A note's text and people as kept, and their UTF-8 bytes.
    private struct Kept: Sendable {
        let text: Search.Text, people: [String]
        var bytes: Int { text.bytes + people.reduce(0) { $0 + $1.utf8.count } }
    }
    /// The notes that matched, each with its first snippet and its people (R3's order reads them), and the texts read to keep.
    private struct Found: Sendable {
        var matches: Set<String> = []; var snippets: [String: SearchLine] = [:]; var people: [String: [String]] = [:]; var read: [String: Kept] = [:]
    }
    /// What is left of `cacheBytes` for every scan and the kept text together, shared by the scans' parts, the Notes page's and
    /// the sidebar's: a part keeps a text it read only while it fits, holding its share until the text is let go, or not kept,
    /// so the searches together never hold more than the budget, and a text that does not fit goes once it is matched.
    private final class Room: Sendable {
        private let state: Mutex<(left: Int, peak: Int)>
        private let size: Int
        init(_ bytes: Int) { size = bytes; state = Mutex((bytes, 0)) }
        func take(_ bytes: Int) -> Bool {
            state.withLock { guard $0.left >= bytes else { return false }; $0.left -= bytes; $0.peak = max($0.peak, size - $0.left); return true }
        }
        func give(_ bytes: Int) { state.withLock { $0.left += bytes } }
        var peak: Int { state.withLock { $0.peak } }
    }
    /// Off the main actor, the notes shared out over the processor's cores: each note's text as kept, else read from its
    /// file; a note that cannot be read now is left out, as the list leaves it. Each part yields after each note, so a long
    /// first search never holds the threads other work, the main actor's wake-ups too, waits for. A cancelled search stops
    /// early and still hands back what it read.
    @concurrent private nonisolated static func find(_ ids: [String], words: [String], person: String?, kept: [String: Kept],
                                                     read: @escaping @Sendable (String) throws -> StoredNote,
                                                     summary: @escaping @Sendable (String) -> String?,
                                                     meeting: @escaping @Sendable (String) async -> [String], maxChars: Int,
                                                     room: Room) async -> Found {
        let cores = ProcessInfo.processInfo.activeProcessorCount, size = max(1, (ids.count + cores - 1) / cores)
        return await withTaskGroup(of: Found.self) { group in
            for start in stride(from: 0, to: ids.count, by: size) {
                let part = Array(ids[start..<min(start + size, ids.count)])
                group.addTask {
                    var found = Found()
                    for id in part where !Task.isCancelled {
                        await Task.yield()
                        let note: Kept
                        if let known = kept[id] { note = known } else {
                            guard let stored = try? read(id) else { continue }
                            note = Kept(text: Search.Text(Search.fields(stored, summary: summary(id))), people: await meeting(id))
                            if room.take(note.bytes) { found.read[id] = note }
                        }
                        if let person, !Search.passes(startLocal: "", people: note.people, filter: SearchFilter(person: person)) { continue }
                        guard let hit = Search.found(note.text, words: words, maxChars: maxChars, perCall: 1) else { continue }
                        found.matches.insert(id); found.snippets[id] = hit.first; found.people[id] = note.people
                    }
                    return found
                }
            }
            return await group.reduce(into: Found()) { all, part in
                all.matches.formUnion(part.matches); all.snippets.merge(part.snippets) { a, _ in a }
                all.people.merge(part.people) { a, _ in a }; all.read.merge(part.read) { a, _ in a }
            }
        }
    }

    /// R2: the notes of `ids` one of whose people is `person`, reading their meeting files alone; it stops early when cancelled.
    @concurrent private nonisolated static func attending(_ ids: [String], person: String, meeting: @escaping @Sendable (String) async -> [String]) async -> Set<String> {
        var found = Set<String>()
        for id in ids where !Task.isCancelled {
            if Search.passes(startLocal: "", people: await meeting(id), filter: SearchFilter(person: person)) { found.insert(id) }
        }
        return found
    }
    /// R2: everyone in the meeting files of `ids` once, by the first spelling read, trimmed, sorted by name as the filter
    /// compares them (`Search.personKey`).
    @concurrent private nonisolated static func everyone(_ ids: [String], meeting: @escaping @Sendable (String) async -> [String]) async -> [String] {
        var keys = Set<[UInt8]>(), people: [(key: [UInt8], name: String)] = []
        for id in ids where !Task.isCancelled {
            for name in await meeting(id) {
                let name = whiteSpaceTrimmed(name), key = Search.personKey(name)
                if !name.isEmpty, keys.insert(key).inserted { people.append((key, name)) }
            }
        }
        return people.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.name)
    }
}

/// A text's Unicode scalars, which tell apart what Swift's string equality holds equal.
private func scalars(_ text: String) -> [Unicode.Scalar] { Array(text.unicodeScalars) }
