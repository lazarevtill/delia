import DeliaCore
import DeliaStore
import Foundation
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
private let limits = SearchLimits(delayMs: 10, snippetChars: 160, queryMaxChars: 200)

// spec: search R1 R2
@MainActor @Test(.timeLimit(.minutes(1))) func theListShowsTheNotesThatMatchWithTheirFirstLineAndTheDays() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, library) = try await library(dir, [("Release planning", "2026-11-16 09:00", "Budget: 10k"),
                                                   ("Design review", "2026-11-17 10:00", ""), ("Kickoff", "2026-11-18 11:00", "budget later")])
    let search = NoteSearch(library: library, limits: limits, read: { try store.read($0) })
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

// A large library is searched off the main actor: the first search reads every note, later ones use the folded text kept
// in memory. `DELIA_SEARCH_NOTES=<count>` measures a larger one and prints the times (docs/platforms/mac.md).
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
    // The field's own delayed search never fires here, so each measured search runs alone.
    let search = NoteSearch(library: library, limits: SearchLimits(delayMs: 600_000, snippetChars: 160, queryMaxChars: 200),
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
    print("search-scale notes=\(count) lines=\(lines) cold=\(cold) warm=\(warm) everyNote=\(many) mainActorLongestWait=\(worst)")
    #expect(worst < .milliseconds(500))
}
