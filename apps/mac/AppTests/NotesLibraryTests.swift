import DeliaCore
import DeliaStore
import Foundation
import Testing

/// Holds a read until the test opens it.
actor AsyncGate { private var opened = false; private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if opened { return }; await withCheckedContinuation { waiters.append($0) } }
    func open() { opened = true; waiters.forEach { $0.resume() }; waiters.removeAll() } }

// spec: note R6 R7 R8
@MainActor @Test(.timeLimit(.minutes(1))) func libraryListsHeadersGroupsByDayAndInvalidatesLoadsOnNavigation() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    for (ms, day) in [(1, "2026-11-05 10:00"), (2, "2026-11-06 09:00"), (3, "2026-11-06 11:00")] {
        var note = try await store.create(startMs: Int64(ms), title: "t\(ms)", startLocal: day, status: .ready)
        note.body.myNotes = "body \(ms)"; try await store.save(note)
    }
    try Data("{".utf8).write(to: store.folder("1").appending(path: "note.json"))
    var loads = 0
    let gate = AsyncGate()
    let library = NotesLibrary(store: store, load: { id in loads += 1; await gate.wait(); return try await store.load(id) })
    await library.reload()
    #expect(library.rows.map(\.id) == ["3", "2"] && library.unreadable == 1 && loads == 0)
    #expect(library.groups == [DayGroup(day: "2026-11-06", ids: ["3", "2"])])
    library.selection = .note("2")
    while loads == 0 { await Task.yield() } // the load is outstanding at the gate
    library.selection = .page(.home)        // navigation invalidates it
    await gate.open()
    try await Task.sleep(for: .milliseconds(50))
    #expect(library.selected == nil && loads == 1 && library.lastNoteID == "2")
    await library.select("3")
    #expect(library.selected?.body.myNotes == "body 3")
    var changed = try await store.load("2"); changed.header.startMs = 9; changed.header.startLocal = "2026-11-07 08:00"; try await store.save(changed)
    library.noteChanged(changed)             // a changed start time re-sorts and regroups
    #expect(library.rows.map(\.id) == ["2", "3"] && library.groups.map(\.day) == ["2026-11-07", "2026-11-06"])
    let before = library.groups; library.noteChanged(changed); #expect(library.groups == before)
    // A missing note ends its read with an error state, never an endless wait; a removal takes its row.
    await library.select("9")
    #expect(library.selected == nil && library.loadFailed == "9")
    library.noteRemoved("3")
    #expect(library.rows.map(\.id) == ["2"] && library.groups.map(\.day) == ["2026-11-07"])
}

// spec: note R16 recording R25 R26
@MainActor @Test(.timeLimit(.minutes(1))) func newNoteIsADraftAtTheFrontAndStaysTheRecordTargetFromHome() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload(); await library.openFirstLaunchNote()
    #expect(library.rows.count == 1 && library.selected?.header.title == S.noteNew() && library.selection == .note(library.rows[0].id))
    #expect(library.selected.map { isDraft($0.header) } == true)
    await library.openFirstLaunchNote(); #expect(library.rows.count == 1)
    library.selection = .page(.home)
    #expect(library.recordTarget == library.rows[0].id) // the draft stays the target from Home
    let attached = try await store.attachCapture(library.rows[0].id, startMs: 5, startLocal: "x", title: "y", generation: "g")
    library.noteChanged(attached)
    #expect(library.recordTarget == nil)
}

// Mac design 6: the feed follows the recording note and keeps the newest live line by time
@MainActor @Test func feedKeepsTheNewestLineByTimeAndEndsWithTheRecording() {
    let feed = RecordingFeed()
    var note = StoredNote(header: NoteHeader(id: "r", title: "", startMs: 10, startLocal: "2026-11-06 09:00"))
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "others", name: "Others", color: 1, isMe: false)]
    note.body.lines = [NoteLine(id: "live-microphone-0", speaker: "me", startMs: 5000, endMs: 6000, text: "newest"), NoteLine(id: "live-system-0", speaker: "others", startMs: 1000, endMs: 2000, text: "older")]
    feed.noteChanged(note)
    #expect(feed.summary == RecordingSummary(noteID: "r", startMs: 10, pauseState: .running, newestLine: "newest"))
    feed.pauseStateChanged(.resuming); #expect(feed.summary?.paused == false && feed.summary?.pauseState == .resuming)
    feed.pauseStateChanged(.paused); #expect(feed.summary?.paused == true)
    note.header.status = .processing; feed.noteChanged(note); #expect(feed.summary == nil)
}

// The app's composition: the controller's and the transcription's publications reach the list and the feed, the
// end of a recording ends the feed, and a note left waiting for its engine is shown waiting when it is selected.
// spec: note R7 recording R30
@MainActor @Test(.timeLimit(.minutes(1))) func publicationsReachTheListAndTheFeedAndSelectionRestoresAWaitingNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir)
    var note = try await runtime.recording.store.create(startMs: 5, title: "", startLocal: "2026-11-06 09:00")
    runtime.recording.noteChanged(note)
    #expect(runtime.library.rows.map(\.id) == ["5"] && runtime.feed.summary?.noteID == "5")
    runtime.recording.didBecomeIdle?()
    #expect(runtime.feed.summary == nil)
    note.header.status = .processing; try await runtime.recording.store.save(note)
    runtime.transcription.noteSaved(note)
    #expect(runtime.library.rows.map(\.header.status) == [.processing])
    runtime.transcription.coordinator.waiting("5", true) // while no note is shown
    await runtime.library.select("5")
    #expect(runtime.transcription.transcript.noteID == "5" && runtime.transcription.transcript.transcriptionPending)
    runtime.recording.noteRemoved("5")
    #expect(runtime.library.rows.isEmpty && runtime.library.selected == nil)
}
