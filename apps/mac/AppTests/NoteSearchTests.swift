import AppKit
import DeliaCore
import DeliaStore
import Foundation
import SwiftUI
import Synchronization
import Testing

/// A store with notes of the given titles, days and My notes, each with two transcript lines, and a library listing them.
@MainActor private func library(_ dir: DataDir, _ notes: [(title: String, local: String, myNotes: String)]) async throws -> (NoteStore, NotesLibrary) {
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    for (index, value) in notes.enumerated() {
        var note = try await store.create(startMs: Int64(index + 1), title: value.title, startLocal: value.local, status: .ready)
        note.body.myNotes = value.myNotes
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "p1", name: "Ana Ruiz", color: 1, isMe: false)]
        note.body.lines = [NoteLine(id: "a", speaker: "p1", startMs: 0, endMs: 1, text: "We ship on Friday."),
                           NoteLine(id: "b", speaker: "me", startMs: 1, endMs: 2, text: "Line \(index)")]
        try await store.save(note)
    }
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload()
    return (store, library)
}
private let limits = SearchLimits(delayMs: 10, snippetChars: 160, queryMaxChars: 200, cacheBytes: 1 << 20, flyoutResults: 8, questionWords: ["what"])

// spec: search R1 R2
@MainActor @Test(.timeLimit(.minutes(1))) func theListShowsTheNotesThatMatchWithTheirFirstLineAndTheDays() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Release planning", "2026-11-16 09:00", "Budget: 10k"),
                                                   ("Design review", "2026-11-17 10:00", ""), ("Kickoff", "2026-11-18 11:00", "budget later")])
    // Each search is run here by hand, so the field's own delayed search never fires and overtakes it.
    let search = NoteSearch(library: library, limits: manual, read: { try store.read($0) })
    #expect(search.matches == nil)
    search.query = "BUDGET"; await search.run()
    #expect(search.matches == ["1", "3"] && search.snippets == ["1": "Budget: 10k", "3": "budget later"])
    search.query = "friday ana"; await search.run() // a transcript line is read as its speaker's name and its text
    #expect(search.matches == ["1", "2", "3"] && search.snippets["2"] == "Ana Ruiz: We ship on Friday.")
    search.query = "friday monday"; await search.run()
    #expect(search.matches == [])
    search.query = ""; search.from = "2026-11-17"; await search.run() // no word: every note of those days, with no snippet
    #expect(search.matches == ["2", "3"] && search.snippets.isEmpty)
    search.to = "2026-11-17"; await search.run()
    #expect(search.matches == ["2"])
    search.query = String(repeating: "x", count: limits.queryMaxChars + 1); await search.run()
    #expect(search.tooLong && search.matches == [])
    // Characters are Unicode scalars, as on Windows: a letter and its combining accent are two.
    search.query = String(repeating: "e\u{301}", count: limits.queryMaxChars / 2 + 1); await search.run()
    #expect(search.tooLong)
    search.query = String(repeating: "e\u{301}", count: limits.queryMaxChars / 2); await search.run()
    #expect(!search.tooLong)
    search.clear(); await search.run()
    #expect(!search.tooLong && search.matches == nil && !search.isSet)
}

// spec: search R2
@MainActor @Test(.timeLimit(.minutes(1))) func aSetSearchRunsAgainWhenTheListChangesAndReadsANoteAgainOnceItChanged() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Release planning", "2026-11-16 09:00", ""), ("Design review", "2026-11-17 10:00", "")])
    let search = NoteSearch(library: library, limits: limits, read: { try store.read($0) })
    search.query = "budget" // searched `delayMs` later
    for _ in 0..<200 where search.matches == nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(search.matches == [])
    // A My notes save alone does not search again, but the next search reads the note's new text.
    let edited = try await store.update("1") { $0.body.myNotes = "the budget" }
    library.noteChanged(edited)
    try await Task.sleep(for: .milliseconds(limits.delayMs * 5))
    #expect(search.matches == [])
    await search.run()
    #expect(search.matches == ["1"])
    // A rename searches again by itself.
    let renamed = try await store.update("2") { $0.header.title = "Budget review" }
    library.noteChanged(renamed)
    for _ in 0..<200 where search.matches != ["1", "2"] { try await Task.sleep(for: .milliseconds(5)) }
    #expect(search.matches == ["1", "2"] && search.snippets["2"] == "Budget review")
    // A note that goes is gone from the matches.
    library.noteRemoved("1")
    for _ in 0..<200 where search.matches != ["2"] { try await Task.sleep(for: .milliseconds(5)) }
    #expect(search.matches == ["2"])
}

// A large library is searched off the main actor: the first search reads every note, later ones use the original lines kept
// in memory. `DELIA_SEARCH_NOTES=<count>` measures a larger one and prints the times (docs/platforms/mac.md). It runs in
// check-all's timing pass: beside the other tests, their main-actor work counts too.
// spec: search R1
@MainActor @Test(.timeLimit(.minutes(10))) func searchingALargeLibraryNeverHoldsTheMainActor() async throws {
    let count = Int(ProcessInfo.processInfo.environment["DELIA_SEARCH_NOTES"] ?? "") ?? 100
    let lines = 450 // about half an hour of talk
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let words = ["budget", "release", "customer", "pricing", "launch", "hiring", "design", "review", "metrics", "plan"]
    for index in 0..<count {
        var note = try await store.create(startMs: Int64(index + 1), title: "Call \(index)", startLocal: "2026-11-17 09:00", status: .ready)
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<lines).map { i in
            NoteLine(id: "l\(i)", speaker: "me", startMs: Int64(i * 4000), endMs: Int64(i * 4000 + 3000),
                     text: "We talked about the \(words[(i + index) % words.count]) and what comes next for the team in line \(i).")
        }
        if index == count - 1 { note.body.lines[lines - 1].text = "The quarterly zebra goes last." }
        try await store.save(note)
    }
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload()
    // The shared limits, except that the field's own delayed search never fires here, so each measured search runs alone.
    let shared: NotesConfig = try JSONDecoder().decode(NotesConfig.self, from: Data(contentsOf: URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/config/notes.json")))
    #expect(shared.search.valid)
    let search = NoteSearch(library: library, limits: SearchLimits(delayMs: 600_000, snippetChars: shared.search.snippetChars,
                                                                   queryMaxChars: shared.search.queryMaxChars, cacheBytes: shared.search.cacheBytes, flyoutResults: 8, questionWords: ["what"]),
                            read: { try store.read($0) })
    let ticker = Task { @MainActor in
        var last = ContinuousClock.now, worst = Duration.zero
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(2))
            let now = ContinuousClock.now; worst = max(worst, now - last); last = now
        }
        return worst
    }
    let clock = ContinuousClock()
    search.query = "zebra"
    let cold = await clock.measure { await search.run() }
    #expect(search.matches == [String(count)])
    search.query = "zebra quarterly"
    let warm = await clock.measure { await search.run() }
    #expect(search.matches == [String(count)] && search.snippets[String(count)] == "Me: The quarterly zebra goes last.")
    search.query = "budget"
    let many = await clock.measure { await search.run() }
    #expect(search.matches?.count == count)
    ticker.cancel()
    let worst = await ticker.value
    print("search-scale notes=\(count) lines=\(lines) cold=\(cold) warm=\(warm) everyNote=\(many) mainActorLongestWait=\(worst) kept=\(search.cachedBytes)")
    #expect(worst < .milliseconds(500))
}

// A change published while the first search still reads runs it again, and the search it overtook never shows.
// spec: search R2
@MainActor @Test(.timeLimit(.minutes(1))) func aChangeWhileTheFirstSearchReadsRunsItAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Alpha", "2026-11-16 09:00", ""), ("Budget review", "2026-11-17 10:00", "")])
    let held = Mutex(false), gate = DispatchSemaphore(value: 0)
    // The first read of note 1 takes its file as it was, then waits until the test opens the gate.
    let search = NoteSearch(library: library, limits: limits, read: { id in
        let note = try store.read(id)
        if id == "1", held.withLock({ let first = !$0; $0 = true; return first }) { gate.wait() }
        return note
    })
    search.query = "budget"
    while !held.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
    library.noteChanged(try await store.update("1") { $0.header.title = "Budget plan" })
    for _ in 0..<200 where search.matches != ["1", "2"] { try await Task.sleep(for: .milliseconds(5)) }
    gate.signal()
    try await Task.sleep(for: .milliseconds(100)) // the overtaken search ends with the old title
    #expect(search.matches == ["1", "2"] && search.snippets["1"] == "Budget plan")
}

// A line's words or a speaker's name the user changed run a set search again; a My notes save does not (above).
// spec: search R2 note R19 R20
@MainActor @Test(.timeLimit(.minutes(1))) func aCorrectedLineOrARenamedSpeakerRunsASetSearchAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    var note = try await store.create(startMs: 1, title: "Planning", startLocal: "2026-11-16 09:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "p1", name: "Ana", color: 1, isMe: false)]
    note.body.lines = [NoteLine(id: "a", speaker: "p1", startMs: 0, endMs: 1, text: "We ship on Friday.")]
    try await store.save(note)
    await runtime.library.reload()
    runtime.search.query = "friday"
    for _ in 0..<200 where runtime.search.matches != ["1"] { try await Task.sleep(for: .milliseconds(5)) }
    #expect(runtime.search.snippets["1"] == "Ana: We ship on Friday.")
    _ = await runtime.saver.change { try await store.editLine("1", line: "a", text: "We ship on Monday.") }.value
    for _ in 0..<200 where runtime.search.matches != [] { try await Task.sleep(for: .milliseconds(5)) }
    #expect(runtime.search.matches == [])
    runtime.search.query = "bea"
    for _ in 0..<200 where runtime.search.matches != [] { try await Task.sleep(for: .milliseconds(5)) }
    _ = await runtime.saver.change { try await store.renameSpeaker("1", speaker: "p1", to: "Beatriz") }.value
    for _ in 0..<200 where runtime.search.matches != ["1"] { try await Task.sleep(for: .milliseconds(5)) }
    #expect(runtime.search.snippets["1"] == "Beatriz: We ship on Monday.")
}

// The kept text stays within `cacheBytes`, a note past it is read again at each search, and all of it goes when the search
// is cleared or the window closes, so nothing is held while no search is set.
// spec: search R1
@MainActor @Test(.timeLimit(.minutes(1))) func theKeptTextStaysWithinItsBudgetAndGoesOnClearAndClose() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Ship one", "2026-11-16 09:00", ""), ("Ship two", "2026-11-16 10:00", ""),
                                                   ("Ship three", "2026-11-16 11:00", "")])
    let one = Search.Text(Search.fields(try store.read("1"), summary: nil)).bytes
    let search = NoteSearch(library: library, limits: SearchLimits(delayMs: 600_000, snippetChars: 160, queryMaxChars: 200, cacheBytes: one * 2, flyoutResults: 8, questionWords: ["what"]),
                            read: { try store.read($0) })
    search.query = "ship"; await search.run()
    // The scan itself keeps no more than the budget: a text that does not fit goes once it is matched.
    #expect(search.matches == ["1", "2", "3"] && search.cachedBytes > 0 && search.cachedBytes <= one * 2 && search.lastScanBytes <= one * 2)
    await search.run() // a note past the budget is read again, and still found
    #expect(search.matches == ["1", "2", "3"] && search.cachedBytes <= one * 2 && search.lastScanBytes <= one * 2)
    search.suspend() // the window closed: the text goes, the search and what it shows stay
    #expect(search.cachedBytes == 0 && search.query == "ship" && search.matches == ["1", "2", "3"])
    search.resume()
    await search.run()
    #expect(search.cachedBytes > 0)
    search.clear(); await search.run()
    #expect(search.cachedBytes == 0 && search.matches == nil)
}

// While the window is closed nothing searches: not a search typed just before the close, nor one a change would start;
// the query and what the list shows stay, and the window's return searches again.
// spec: search R2
@MainActor @Test(.timeLimit(.minutes(1))) func nothingSearchesWhileTheWindowIsClosedAndItsReturnSearchesAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Kickoff one", "2026-11-16 09:00", ""), ("Plan", "2026-11-16 10:00", "")])
    let search = NoteSearch(library: library, limits: SearchLimits(delayMs: 30, snippetChars: 160, queryMaxChars: 200, cacheBytes: 1 << 20, flyoutResults: 8, questionWords: ["what"]),
                            read: { try store.read($0) })
    // Typed, then the window closes within the delay.
    search.query = "kickoff"; search.suspend()
    try await Task.sleep(for: .milliseconds(150))
    #expect(search.matches == nil && search.cachedBytes == 0)
    search.resume()
    for _ in 0..<200 where search.matches != ["1"] { try await Task.sleep(for: .milliseconds(5)) }
    #expect(search.matches == ["1"] && search.cachedBytes > 0)
    // A note renamed while the window is closed, as a run that ends changes its status.
    search.suspend()
    library.noteChanged(try await store.update("2") { $0.header.title = "Kickoff two" })
    try await Task.sleep(for: .milliseconds(150))
    #expect(search.matches == ["1"] && search.cachedBytes == 0 && search.query == "kickoff")
    search.resume()
    for _ in 0..<200 where search.matches != ["1", "2"] { try await Task.sleep(for: .milliseconds(5)) }
    #expect(search.matches == ["1", "2"])
}

// spec: search R1: a word of the saved summary finds the note, with the summary's line as its snippet
@MainActor @Test(.timeLimit(.minutes(1))) func aWordOfTheSummaryFindsTheNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Release planning", "2026-11-16 09:00", ""), ("Design review", "2026-11-17 10:00", "")])
    let answer = SummaryAnswer(text: "## Points\n\n- [ ] Book the venue (0:00)", template: "general", preset: "apple", model: "", createdMs: 1)
    _ = try await store.saveAnswer("2", slot: .summary, answer: answer, readWith: try await store.load("2"), people: [], agenda: nil, limits: MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000), edits: 0, gate: EditGate())
    let search = NoteSearch(library: library, limits: manual, read: { try store.read($0) }, summary: { store.readSummary($0) })
    search.query = "venue"; await search.run()
    #expect(search.matches == ["2"] && search.snippets["2"] == "- [ ] Book the venue (0:00)")
}

// spec: search R1 R2: a summary saved after a search drops the note's kept text and runs the search again, which finds it; a
// summary file that cannot be read finds nothing and is left where it is
@MainActor @Test(.timeLimit(.minutes(1))) func aSummarySavedAfterASearchIsFoundAndAnUnreadableOneIsLeftAlone() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(reply: { _, _ in .success("Book the venue.") })
    let runtime = try summaryRuntime(dir, model: model), search = runtime.search, store = runtime.recording.store
    let id = try await readySummaryNote(runtime), other = try await readySummaryNote(runtime)
    let bad = try store.folder(other).appending(path: "summary.json"), garbage = Data("{\"version\": 1, \"summary\": \"venue\"".utf8)
    try garbage.write(to: bad)
    await runtime.library.reload()
    search.query = "venue"; await search.run()
    #expect(search.matches == [] && search.cachedBytes > 0)
    runtime.summaries.write(id, template: "general")
    try await waitUntil { search.matches == [id] }
    #expect(search.snippets[id] == "Book the venue.")
    #expect(try Data(contentsOf: bad) == garbage && !FileManager.default.fileExists(atPath: bad.path + ".bad"))
}

private let meetingLimits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)
/// Limits whose delay never ends within a test, so only the searches a test runs itself run, never one a change scheduled.
private let manual = SearchLimits(delayMs: 600_000, snippetChars: 160, queryMaxChars: 200, cacheBytes: 1 << 20, flyoutResults: 8, questionWords: ["what"])
/// Gives note `id` these people, as a page's change saves them.
private func give(_ store: NoteStore, _ id: String, _ people: [String]) async throws {
    _ = try await store.changePeople(id, limits: meetingLimits) { _ in MeetingFile(attendees: people) }
}
/// The people of a note's meeting file as the search reads them, counting each read in `count`.
private func meetings(_ store: NoteStore, count: Shared<Int> = Shared(0)) -> @Sendable (String) async -> [String] {
    { id in
        count.value += 1
        if case .file(let file) = store.readMeeting(id, limits: meetingLimits) { return file.attendees }
        return []
    }
}
@MainActor private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
}

// spec: search R2: a person keeps only the calls one of whose people they are, compared trimmed and folded as search compares,
// with the words and the days too
@MainActor @Test(.timeLimit(.minutes(1))) func aPersonKeepsOnlyTheirCalls() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Release planning", "2026-11-16 09:00", "budget"), ("Design review", "2026-11-17 10:00", "budget"),
                                                   ("Kickoff", "2026-11-17 11:00", "")])
    try await give(store, "1", ["Ana Ruiz", "Bo"]); try await give(store, "2", ["Bo"]); try await give(store, "3", ["ANA RUIZ"])
    let search = NoteSearch(library: library, limits: manual, read: { try store.read($0) }, meeting: meetings(store))
    search.person = "ana ruiz"; await search.run()
    #expect(search.isSet && search.matches == ["1", "3"] && search.snippets.isEmpty)
    search.query = "budget"; await search.run()
    #expect(search.matches == ["1"])
    search.query = ""; search.from = "2026-11-17"; await search.run()
    #expect(search.matches == ["3"])
    search.clear(); await search.run()
    #expect(search.person == nil && search.matches == nil)
}

// spec: search R2: the person list holds everyone in the calls' people once, compared as the filter compares them, sorted by
// name, read when the filter opens
@MainActor @Test(.timeLimit(.minutes(1))) func thePersonListHoldsEveryoneOnceSortedByName() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("A", "2026-11-16 09:00", ""), ("B", "2026-11-16 10:00", ""), ("C", "2026-11-16 11:00", "")])
    try await give(store, "1", ["Bo", "ana"]); try await give(store, "2", ["Ёлка", "Cy"]); try await give(store, "3", ["Ana", "елка"])
    let search = NoteSearch(library: library, limits: manual, read: { try store.read($0) }, meeting: meetings(store))
    #expect(search.people.isEmpty)
    search.filterShown = true
    try await eventually { !search.people.isEmpty }
    #expect(search.people == ["Ana", "Bo", "Cy", "елка"], "the newest call's spelling first")
}

// spec: search R2 people R2: a call whose meeting file cannot be read has no people, and the file stays as it is
@MainActor @Test(.timeLimit(.minutes(1))) func aCallWhoseMeetingFileCannotBeReadHasNoPeopleAndTheFileStays() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("A", "2026-11-16 09:00", ""), ("B", "2026-11-16 10:00", "")])
    try await give(store, "2", ["Ana"])
    let file = try store.folder("1").appending(path: "meeting.json"), broken = Data(#"{"version": 1, "attendees": ["Ana", "ana"]}"#.utf8)
    try broken.write(to: file)
    let search = NoteSearch(library: library, limits: manual, read: { try store.read($0) }, meeting: meetings(store))
    search.filterShown = true; search.person = "Ana"; await search.run()
    try await eventually { !search.people.isEmpty }
    #expect(search.matches == ["2"] && search.people == ["Ana"])
    search.query = "friday"; await search.run()
    #expect(search.matches == ["2"])
    let bytes = try Data(contentsOf: file)
    #expect(bytes == broken && !FileManager.default.fileExists(atPath: file.path + ".bad"))
}

// spec: search R2: a call's people saved run a set search again
@MainActor @Test(.timeLimit(.minutes(1))) func savingPeopleRunsTheSearchAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, search = runtime.search
    for start in [1, 2] as [Int64] { _ = try await store.create(startMs: start, title: "Call", startLocal: "2026-11-16 09:00", status: .ready) }
    await runtime.library.reload()
    #expect(await runtime.people.add("1", "Ana").value)
    search.person = "Ana"; await search.run()
    #expect(search.matches == ["1"])
    #expect(await runtime.people.add("2", "ana").value)
    try await eventually { search.matches == ["1", "2"] }
    #expect(search.matches == ["1", "2"])
}

// spec: search R2: while no search is set and the filter is closed, nothing reads a note or a meeting file, also when the
// list changes or a call's people are saved
@MainActor @Test(.timeLimit(.minutes(1))) func nothingIsReadWhileNoSearchIsSet() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("A", "2026-11-16 09:00", ""), ("B", "2026-11-16 10:00", "")])
    let notes = Shared(0), reads = Shared(0)
    let search = NoteSearch(library: library, limits: SearchLimits(delayMs: 5, snippetChars: 160, queryMaxChars: 200, cacheBytes: 1 << 20, flyoutResults: 8, questionWords: ["what"]),
                            read: { notes.value += 1; return try store.read($0) }, meeting: meetings(store, count: reads))
    let people = NotePeople(store: store, limits: meetingLimits, work: SettingsWork())
    search.followPeople { people.saved }
    #expect(await people.add("1", "Ana").value)
    library.noteChanged(try await store.update("2") { $0.header.title = "B renamed" })
    try await Task.sleep(for: .milliseconds(100))
    #expect(notes.value == 0 && reads.value == 0 && search.matches == nil && search.people.isEmpty)
}

// spec: search R2: a person with no words reads only the meeting files of the notes the days leave, and keeps nothing
@MainActor @Test(.timeLimit(.minutes(1))) func aPersonWithNoWordsReadsOnlyTheMeetingFilesAndKeepsNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("A", "2026-11-16 09:00", ""), ("B", "2026-11-17 10:00", ""), ("C", "2026-11-17 11:00", "")])
    try await give(store, "2", ["Ana"])
    let notes = Shared(0), reads = Shared(0)
    let search = NoteSearch(library: library, limits: manual, read: { notes.value += 1; return try store.read($0) },
                            meeting: meetings(store, count: reads))
    search.person = "Ana"; search.from = "2026-11-17"; await search.run()
    #expect(search.matches == ["2"] && notes.value == 0 && reads.value == 2 && search.cachedBytes == 0)
}

// spec: search R2: a person removed from their last call clears the filter, and the list comes back
@MainActor @Test(.timeLimit(.minutes(1))) func aPersonRemovedFromTheirLastCallClearsTheFilter() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, search = runtime.search
    for start in [1, 2] as [Int64] { _ = try await store.create(startMs: start, title: "Call", startLocal: "2026-11-16 09:00", status: .ready) }
    await runtime.library.reload()
    #expect(await runtime.people.add("1", "Ana").value)
    search.person = "Ana"; await search.run()
    #expect(search.matches == ["1"])
    #expect(await runtime.people.remove("1", "Ana").value)
    try await eventually { search.person == nil && search.matches == nil }
    #expect(search.person == nil && search.matches == nil && search.people.isEmpty)
}

// spec: search R2: the person picked takes the list's spelling of the same person when it is read again: the newest call's
@MainActor @Test(.timeLimit(.minutes(1))) func aPersonsSpellingChangedIsTakenFromTheList() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, search = runtime.search
    for start in [1, 2] as [Int64] { _ = try await store.create(startMs: start, title: "Call", startLocal: "2026-11-16 09:00", status: .ready) }
    await runtime.library.reload()
    #expect(await runtime.people.add("1", "ana ruiz").value)
    search.person = "ana ruiz"; await search.run()
    #expect(search.matches == ["1"])
    #expect(await runtime.people.add("2", "Ana Ruiz").value)
    try await eventually { search.person == "Ana Ruiz" && search.matches == ["1", "2"] }
    #expect(search.person == "Ana Ruiz" && search.people == ["Ana Ruiz"] && search.matches == ["1", "2"])
}

// spec: search R2: a read of the person list that answers after a newer one never brings back its earlier list
@MainActor @Test(.timeLimit(.minutes(1))) func aLateReadOfThePeopleNeverReplacesANewerOne() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("A", "2026-11-16 09:00", "")])
    try await give(store, "1", ["Ana"])
    let first = Mutex<(waiting: CheckedContinuation<Void, Never>?, done: Bool)>((nil, false)), read = meetings(store)
    // The first read takes the file as it was, then waits until the test lets it go; no thread waits meanwhile.
    let search = NoteSearch(library: library, limits: manual, read: { try store.read($0) }, meeting: { id in
        let people = await read(id)
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let hold = first.withLock { s in guard !s.done else { return false }; s.done = true; s.waiting = waiter; return true }
            if !hold { waiter.resume() }
        }
        return people
    })
    search.filterShown = true
    try await eventually { first.withLock { $0.waiting != nil } }
    try await give(store, "1", ["Ana", "Bo"])
    search.filterShown = false; search.filterShown = true // the filter opened again reads the list again
    try await eventually { search.people == ["Ana", "Bo"] }
    first.withLock { $0.waiting }?.resume()
    try await waitUntil { search.peopleReadsEnded == 2 } // the late read has ended, and was dropped
    #expect(search.people == ["Ana", "Bo"])
}

// spec: search R2: people are told apart as Windows tells them: a composed and a decomposed accent are two people, in the list,
// the filter and the person picked, a change between the two spellings searches again by itself, and a leading zero-width space
// is kept
@MainActor @Test(.timeLimit(.minutes(1))) func twoSpellingsOfAnAccentAreTwoPeople() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("A", "2026-11-16 09:00", ""), ("B", "2026-11-16 10:00", ""), ("C", "2026-11-16 11:00", "")])
    try await give(store, "1", ["Ren\u{E9}"]); try await give(store, "2", ["Rene\u{301}"]); try await give(store, "3", ["\u{200B}Ana"])
    // Only the searches the changes schedule run: the test runs none itself.
    let search = NoteSearch(library: library, limits: SearchLimits(delayMs: 10, snippetChars: 160, queryMaxChars: 200, cacheBytes: 1 << 20, flyoutResults: 8, questionWords: ["what"]),
                            read: { try store.read($0) }, meeting: meetings(store))
    let scalars = { (names: [String]) in names.map { Array($0.unicodeScalars) } }
    search.person = "Ren\u{E9}"; search.filterShown = true
    try await waitUntil { search.people.count == 3 && search.matches == ["1"] }
    #expect(scalars(search.people) == scalars(["Rene\u{301}", "Ren\u{E9}", "\u{200B}Ana"]))
    #expect(search.person.map { Array($0.unicodeScalars) } == Array("Ren\u{E9}".unicodeScalars), "the picked spelling stays")
    search.person = "Rene\u{301}" // equal to Swift's string equality, yet another person: it searches again
    try await waitUntil { search.matches == ["2"] }
    search.person = "Ana"
    try await waitUntil { search.matches == [] }
}

// spec: search R2: the person picker tells the two spellings of an accent apart: each is a choice of its own, by its bytes, and
// picking it picks that spelling; a choice no longer in the list picks no one
@MainActor @Test(.timeLimit(.minutes(1))) func thePickerPicksEachSpellingOfAnAccent() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("A", "2026-11-16 09:00", ""), ("B", "2026-11-16 10:00", "")])
    try await give(store, "1", ["Ren\u{E9}"]); try await give(store, "2", ["Rene\u{301}"])
    let search = NoteSearch(library: library, limits: manual, read: { try store.read($0) }, meeting: meetings(store))
    search.filterShown = true
    try await waitUntil { search.people.count == 2 }
    let keys = search.people.map(NoteSearch.pickerKey)
    #expect(Set(keys).count == 2, "two choices")
    for (name, key) in zip(search.people, keys) {
        search.picked = key
        #expect(search.person.map { Array($0.unicodeScalars) } == Array(name.unicodeScalars) && search.picked == key)
    }
    search.picked = NoteSearch.pickerKey("Ana")
    #expect(search.person == nil && search.picked == nil)
}

// spec: search R2: Ask reads the rows and never takes `NotesLibrary.changed`, the one closure the search owns, so a set search
// still runs again on a rename once Ask has planned
@MainActor @Test(.timeLimit(.minutes(1))) func searchStillHearsLibraryChangesWithAskOnScreen() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, library = runtime.library
    var note = try await store.create(startMs: 1, title: "Release planning", startLocal: "2026-11-18 09:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 60001; note.body.myNotes = "Ship Friday"
    library.noteChanged(try await store.save(note))
    runtime.ui.windowOpen = true
    _ = askPlanKey(runtime, .calls, question: "", model: .ready)
    #expect(await runtime.ask.plan(.calls, question: "").ids == ["1"])
    runtime.search.query = "budget"
    await runtime.search.run()
    #expect(runtime.search.matches == [])
    library.noteChanged(try await store.update("1") { $0.header.title = "Budget review" })
    try await waitUntil { runtime.search.matches == ["1"] }
}


/// The sidebar's options as `id:line` keys, `ask` for Ask about this, `-` for no line (search R3).
@MainActor private func keys(_ search: NoteSearch) -> [String] {
    search.sidebarOptions.map { switch $0 { case .ask: "ask"; case .note(let row, let line): row.id + ":" + (line ?? "-") } }
}
/// Collections as a test sets them, observed as the app's are (`NoteSearch.followCollections`).
@MainActor @Observable private final class Membership { var notes: [String: NoteCollection] = [:] }
/// Gives the notes of `ids` an end, so each is a call, not a draft (note R16), and lists them again.
@MainActor private func calls(_ store: NoteStore, _ library: NotesLibrary, _ ids: [String]) async throws {
    for id in ids { _ = try await store.update(id) { $0.header.endMs = $0.header.startMs + 1 } }
    await library.reload()
}
/// Holds every read through it until it opens, by continuations, never a sleeping thread.
private final class Gate: Sendable {
    private let state = Mutex<(open: Bool, entered: Int, waiting: [CheckedContinuation<Void, Never>])>((false, 0, []))
    var entered: Int { state.withLock { $0.entered } }
    func pass() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let go = state.withLock { s -> Bool in s.entered += 1; if s.open { return true }; s.waiting.append(c); return false }
            if go { c.resume() }
        }
    }
    func open() { state.withLock { s -> [CheckedContinuation<Void, Never>] in s.open = true; defer { s.waiting = [] }; return s.waiting }.forEach { $0.resume() } }
}

// spec: search R3: the sidebar lists the notes R1 finds among every listed note, with no filter of the Notes page: a word in the
// title first, then in a person's or the collection's name, then the rest, each newest first, at most `flyoutResults`, each with
// its first line with a word, none when that line is its title; Ask about this where the words put it; and only the answer for
// the words shown
@MainActor @Test(.timeLimit(.minutes(1))) func theSidebarListsTheMatchesTitleFirstThenPeopleAndTheCollectionThenTheRest() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Budget review", "2026-11-16 09:00", ""), ("Weekly", "2026-11-17 10:00", "budget later"),
                                                   ("Kickoff", "2026-11-18 11:00", "budget numbers")])
    try await give(store, "2", ["Ana Budget"])
    let search = NoteSearch(library: library, limits: manual, read: { try store.read($0) }, meeting: meetings(store))
    let membership = Membership()
    search.followCollections { membership.notes }
    search.from = "2026-11-18" // the Notes page's filter narrows nothing here
    search.sidebarFocused = true; search.sidebarQuery = "BUDGET"
    #expect(keys(search).isEmpty, "nothing listed before the answer")
    await search.runSidebar()
    #expect(keys(search) == ["1:-", "2:budget later", "3:budget numbers"])
    // A collection whose name holds the word ranks its note as a person's does, with no new search, and redraws rank nothing.
    let rankings = search.sidebarRankings, searches = search.sidebarSearches
    _ = search.sidebarOptions; _ = search.sidebarOptions
    #expect(search.sidebarRankings == rankings, "a redraw or an arrow key reads the ranked options")
    membership.notes = ["3": NoteCollection(id: "collection-1", name: "Budgets")]
    try await eventually { keys(search) == ["1:-", "3:budget numbers", "2:budget later"] }
    #expect(keys(search) == ["1:-", "3:budget numbers", "2:budget later"] && search.sidebarSearches == searches)
    #expect(search.collectionCounts == ["collection-1": 1])
    let two = NoteSearch(library: library, limits: SearchLimits(delayMs: 600_000, snippetChars: 160, queryMaxChars: 200, cacheBytes: 1 << 20,
                                                                flyoutResults: 2, questionWords: []), read: { try store.read($0) }, meeting: meetings(store))
    two.sidebarFocused = true; two.sidebarQuery = "budget"; await two.runSidebar()
    #expect(keys(two) == ["1:-", "2:budget later"])
    // Words changed: their answer is on its way, so no note shows.
    search.sidebarQuery = "budget numbers"
    #expect(keys(search).isEmpty)
}

// spec: search R3: Ask about this goes before the notes the words find when the words are marked as a question, after them when
// only their first word makes them one, and nowhere while no call is ready, as Home then has no Ask (ask R3)
@MainActor @Test(.timeLimit(.minutes(1))) func askAboutThisGoesBeforeOrAfterTheNotesAndOnlyWhileACallIsReady() async throws {
    let dir = try tempDir(), drafts = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir.root); try? FileManager.default.removeItem(at: drafts.root) }
    let (store, listed) = try await library(dir, [("Budget review", "2026-11-16 09:00", "what budget? works")])
    try await calls(store, listed, ["1"])
    let search = NoteSearch(library: listed, limits: manual, read: { try store.read($0) })
    search.sidebarFocused = true
    search.sidebarQuery = "budget?"
    #expect(keys(search) == ["ask"], "Ask about this already shows while the answer is on its way")
    await search.runSidebar()
    #expect(keys(search) == ["ask", "1:what budget? works"])
    search.sidebarQuery = "what budget"; await search.runSidebar()
    #expect(keys(search) == ["1:-", "ask"])
    let (draftStore, draftLibrary) = try await library(drafts, [("Budget review", "2026-11-16 09:00", "what budget? works")])
    let none = NoteSearch(library: draftLibrary, limits: manual, read: { try draftStore.read($0) })
    none.sidebarFocused = true; none.sidebarQuery = "what budget"; await none.runSidebar()
    #expect(keys(none) == ["1:-"], "a draft is no call")
}

// spec: search R3: Return pressed before the answer came waits for the answer of the newest search for the words shown: a search
// that a change overtook never answers it
@MainActor @Test(.timeLimit(.minutes(1))) func aReturnBeforeTheAnswerWaitsForTheNewestSearch() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Budget review", "2026-11-16 09:00", ""), ("Weekly", "2026-11-17 10:00", "budget later")])
    let gate = Gate()
    let search = NoteSearch(library: library, limits: limits, read: { try store.read($0) }, meeting: { _ in await gate.pass(); return [] })
    search.sidebarFocused = true; search.sidebarQuery = "budget"
    let pending = Task { await search.sidebarAnswerNow() }
    try await eventually { gate.entered > 0 } // the first search reads
    library.noteChanged(try await store.update("2") { $0.header.title = "Budget weekly" }) // and a rename overtakes it
    gate.open()
    #expect(await pending.value)
    #expect(keys(search) == ["2:-", "1:-"], "the answer of the search that ran after the rename")
    // Words changed while their search reads: the Return waiting for it opens nothing.
    let closed = Gate()
    let other = NoteSearch(library: library, limits: manual, read: { try store.read($0) }, meeting: { _ in await closed.pass(); return [] })
    other.sidebarFocused = true; other.sidebarQuery = "weekly"
    let changed = Task { await other.sidebarAnswerNow() }
    try await eventually { closed.entered > 0 } // only the Return's own search reads, as `manual` never runs the field's
    other.sidebarQuery = "review"
    #expect(await !changed.value, "words changed before their answer came")
    closed.open()
}

// spec: search R3: a note's change starts a new search for the words shown, and the answer before it no longer counts: a Return
// pressed then opens nothing until the new answer comes, and then its first row; through the same Return, a place chosen past
// the list's end opens its last row
@MainActor @Test(.timeLimit(.minutes(1))) func aReturnWaitsForTheSearchANoteChangeStarted() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, listed) = try await library(dir, [("Weekly", "2026-11-16 09:00", "what we said"), ("Kickoff", "2026-11-17 10:00", "")])
    try await calls(store, listed, ["1", "2"])
    let gates = Shared<Gate?>(nil)
    let search = NoteSearch(library: listed, limits: limits, read: { try store.read($0) },
                            meeting: { _ in if let gate = gates.value { await gate.pass() }; return [] })
    search.sidebarFocused = true; search.sidebarQuery = "what budget"
    #expect(await search.sidebarAnswerNow())
    #expect(keys(search) == ["ask"], "no note holds both words yet")
    let gate = Gate(); gates.value = gate
    listed.noteChanged(try await store.update("2") { $0.header.title = "What budget" }) // a new search for the same words
    let opened = Task { await search.sidebarReturn(active: { 0 }) }
    try await eventually { search.sidebarReturnsWaiting == 1 && gate.entered > 0 }
    #expect(search.sidebarReturnsWaiting == 1, "nothing opens before the new answer")
    gate.open()
    #expect(await opened.value?.id == "2", "the new answer's first row")
    #expect(await search.sidebarReturn(active: { 9 })?.id == "ask", "a place past the end opens the last row")
}

// spec: search R3: a Return that waited checks, right before it opens anything, that its words, the open list and the answer are
// still those it waited for: words changed after the answer came open nothing
@MainActor @Test(.timeLimit(.minutes(1))) func aWaitingReturnOpensNothingOnceItsWordsChange() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, listed) = try await library(dir, [("Budget review", "2026-11-16 09:00", "")])
    try await calls(store, listed, ["1"])
    let gate = Gate()
    let search = NoteSearch(library: listed, limits: manual, read: { try store.read($0) }, meeting: { _ in await gate.pass(); return [] })
    search.sidebarFocused = true; search.sidebarQuery = "budget"
    // Once the answer is handed to the waiting Return and before it goes on, the words change to a question, whose Ask about
    // this shows at once; in the same main-actor turn, so the Return cannot go on first.
    search.sidebarPublished = { [weak search] in search?.sidebarQuery = "what now?" }
    let opened = Task { await search.sidebarReturn(active: { 0 }) }
    try await eventually { search.sidebarReturnsWaiting == 1 && gate.entered > 0 } // only the Return's own search reads
    gate.open()
    #expect(await opened.value == nil, "its words changed after the answer came, before it went on")
    #expect(search.sidebarOptions.map(\.id) == ["ask"])
}

// spec: search R3: the search a Return starts at once, cancelled by a change of the words before it began, begins and publishes
// nothing, so a Return after the change waits for the answer to the new words
@MainActor @Test(.timeLimit(.minutes(1))) func aReturnsSearchCancelledBeforeItBeganPublishesNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, listed) = try await library(dir, [("Budget review", "2026-11-16 09:00", "")])
    let search = NoteSearch(library: listed, limits: manual, read: { try store.read($0) })
    search.sidebarFocused = true; search.sidebarQuery = "budget"
    let before = search.sidebarSearches
    // Queued ahead of the search the Return starts, so the words change after the Return started it and before it began.
    let change = Task { @MainActor in search.sidebarQuery = "budget review" }
    let first = await search.sidebarReturn(active: { 0 })
    await change.value
    #expect(first == nil, "its words changed")
    // The Return's search and the field's, scheduled by the change; the cancelled one never began.
    #expect(search.sidebarSearches == before + 2 && search.sidebarFound == nil, "the cancelled search began and published nothing")
    #expect(await search.sidebarReturn(active: { 0 })?.id == "1", "the next Return waits for the answer to the new words")
}

// spec: search R3: Return opens the row shown as chosen, also once the list shrank under the place chosen
@MainActor @Test func returnOpensTheRowShownAsChosen() {
    let row = ListedNote(header: NoteHeader(id: "1", title: "Budget review", startMs: 1, startLocal: "2026-11-16 09:00"), audioKept: false)
    let options: [SidebarOption] = [.note(row, line: nil), .ask]
    #expect(sidebarChosen(options, active: 2)?.id == "ask" && sidebarChosen(options, active: 0)?.id == "1")
    #expect(sidebarChosen([], active: 0) == nil)
}

// spec: search R3: when the answer comes, VoiceOver hears how many notes it lists, or that none match
@MainActor @Test func theAnswerIsAnnouncedWithItsCount() {
    let row = ListedNote(header: NoteHeader(id: "1", title: "Budget review", startMs: 1, startLocal: "2026-11-16 09:00"), audioKept: false)
    #expect(sidebarAnnouncement([.ask]) == S.notesSearchNone())
    #expect(sidebarAnnouncement([.note(row, line: nil), .ask]) == S.settingsCollectionsItem(S.searchSidebar(), "1"))
}

// spec: search R2 R3: the Notes page's search and the sidebar's, started together on notes larger than the budget, never hold
// more than `cacheBytes` together while they read
@MainActor @Test(.timeLimit(.minutes(1))) func twoScansStartedTogetherNeverHoldMoreThanTheBudget() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, (0..<8).map { ("Budget \($0)", "2026-11-16 09:00", String(repeating: "budget line ", count: 400)) })
    let bytes = Search.Text(Search.fields(try store.read("1"), summary: nil)).bytes, budget = bytes * 3 + bytes / 2
    let search = NoteSearch(library: library, limits: SearchLimits(delayMs: 600_000, snippetChars: 160, queryMaxChars: 200, cacheBytes: budget,
                                                                   flyoutResults: 8, questionWords: []), read: { try store.read($0) })
    search.query = "budget"; search.sidebarFocused = true; search.sidebarQuery = "budget"
    async let page: Void = search.run()
    async let side: Void = search.runSidebar()
    _ = await (page, side)
    #expect(search.matches?.count == 8 && search.sidebarAnswered)
    #expect(search.heldPeak > 0 && search.heldPeak <= budget, "held \(search.heldPeak) of \(budget)")
    #expect(search.cachedBytes <= budget)
}

// spec: search R3: the sidebar searches `delayMs` after its words change only while its field has the cursor and holds a word,
// again while open when a note is renamed, never for words over `queryMaxChars`; closed, it lets its kept text go, and the
// window's close empties it
@MainActor @Test(.timeLimit(.minutes(1))) func theSidebarSearchesOnlyWhileItsFieldHasTheCursorAndHoldsAWord() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Budget review", "2026-11-16 09:00", ""), ("Weekly", "2026-11-17 10:00", "")])
    let reads = Shared(0)
    let search = NoteSearch(library: library, limits: limits, read: { reads.value += 1; return try store.read($0) })
    search.sidebarQuery = "budget" // no cursor: nothing runs
    #expect(search.sidebarSearches == 0 && reads.value == 0 && !search.sidebarOpen && keys(search).isEmpty)
    search.sidebarFocused = true
    try await eventually { keys(search) == ["1:-"] }
    #expect(keys(search) == ["1:-"] && search.cachedBytes > 0)
    let renamed = try await store.update("2") { $0.header.title = "Budget weekly" }
    library.noteChanged(renamed)
    try await eventually { keys(search) == ["2:-", "1:-"] }
    #expect(keys(search) == ["2:-", "1:-"])
    search.sidebarFocused = false
    #expect(!search.sidebarOpen && keys(search).isEmpty && search.cachedBytes == 0)
    let before = search.sidebarSearches
    search.sidebarQuery = String(repeating: "x", count: limits.queryMaxChars + 1); search.sidebarFocused = true
    #expect(search.sidebarTooLong && search.sidebarSearches == before && keys(search).isEmpty)
    search.sidebarQuery = "   " // white space only holds no word
    #expect(!search.sidebarOpen)
    search.sidebarQuery = "budget"
    search.suspend()
    #expect(search.sidebarQuery.isEmpty && !search.sidebarFocused)
}

/// The main window as the app shows it, with the sidebar, off screen and with no input (search R3, collections R5).
@MainActor @Suite(.serialized) struct SidebarWindowTests {
    /// The window on Home, once the sidebar's search field is in it.
    private func window(_ runtime: AppRuntime) async throws -> NSWindow {
        runtime.appSettings.keep { $0.welcomed = true }
        runtime.library.selection = .page(.home)
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: runtime, library: runtime.library)))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
        NSApp.finishLaunching(); askOwnAccessibility()
        try await waitUntil { runtime.ui.sidebarField?.window === window }
        return window
    }
    /// The field shows: in the window, not hidden and not squeezed out by a closed sidebar.
    private func shown(_ field: NSView?) -> Bool { field.map { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.width > 20 } ?? false }

    // spec: shortcuts R7, search R3: ⌘K from Home with the sidebar hidden shows it and puts the cursor in its field with its words
    // selected; again with the cursor there, it keeps the answer and the kept text; the field's whole name is its help
    @Test(.timeLimit(.minutes(1))) func commandKShowsTheSidebarAndSelectsTheFieldsWords() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store, search = runtime.search, ui = runtime.ui
        var note = try await store.create(startMs: 1, title: "Budget review", startLocal: "2026-11-18 09:00", status: .ready)
        note.header.endMs = 2; try await store.save(note)
        await runtime.library.reload()
        let w = try await window(runtime); defer { w.close() }
        #expect(ui.sidebarField?.toolTip == S.searchSidebar())
        #expect(typeIntoField(w, label: S.searchSidebar(), "budget"))
        try await waitUntil { search.sidebarAnswered }
        w.makeFirstResponder(nil) // the cursor leaves; the words stay
        ui.sidebarColumns = .detailOnly
        try await waitUntil { !shown(ui.sidebarField) }
        searchCommand(runtime)
        try await waitUntil {
            ui.sidebarColumns == .all && shown(ui.sidebarField) && ui.sidebarField?.currentEditor()?.selectedRange == NSRange(location: 0, length: 6)
        }
        try await waitUntil { search.sidebarAnswered }
        let kept = search.cachedBytes
        searchCommand(runtime)
        #expect(search.sidebarAnswered && search.sidebarFocused && kept > 0 && search.cachedBytes == kept)
        #expect(ui.sidebarField?.currentEditor()?.selectedRange == NSRange(location: 0, length: 6))
    }

    // spec: search R3: VoiceOver hears every answer as it comes, also one that a note's change brought for the same words
    @Test(.timeLimit(.minutes(1))) func everyAnswerIsAnnounced() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1, title: "Budget review", startLocal: "2026-11-18 09:00", status: .ready)
        note.header.endMs = 2; try await store.save(note)
        await runtime.library.reload()
        let said = Shared<[String]>([])
        runtime.ui.announce = { said.value.append($0) }
        let w = try await window(runtime); defer { w.close() }
        #expect(typeIntoField(w, label: S.searchSidebar(), "budget"))
        try await waitUntil { said.value == [S.settingsCollectionsItem(S.searchSidebar(), "1")] }
        runtime.library.noteChanged(try await store.update("1") { $0.header.title = "Budget weekly" })
        try await waitUntil { said.value.count == 2 }
    }

    // spec: collections R5: a collection that holds no note shows 0, as the count beside its name and to VoiceOver
    @Test(.timeLimit(.minutes(1))) func anEmptyCollectionShowsZero() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir)
        #expect(await runtime.collections.change(.add(name: "Sales")).value)
        let w = try await window(runtime); defer { w.close() }
        try await waitUntil { accessibilityNodes(w).contains { $0.label == S.settingsCollectionsItem("Sales", "0") && $0.value == "0" } }
    }
}
