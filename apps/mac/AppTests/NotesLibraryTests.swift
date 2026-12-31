@testable import DeliaAudio
import AppKit
import DeliaCore
import DeliaStore
import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing

/// Holds a read until the test opens it.
actor AsyncGate { private var opened = false; private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if opened { return }; await withCheckedContinuation { waiters.append($0) } }
    func open() { opened = true; waiters.forEach { $0.resume() }; waiters.removeAll() } }

// spec: note R7 R17. A menu that is not open must not read all the chosen notes for each row on screen.
@MainActor @Test func closedRowMenusDoNotObserveTheWholeSelection() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    for ms in 1...3 {
        _ = try await store.create(startMs: Int64(ms), title: "call", startLocal: "2026-11-11 10:00", status: .ready)
    }
    await library.reload()
    library.listShows(["3", "2", "1"]); library.chosen = ["3", "2"]
    let row = try #require(library.rows.first), invalid = Mutex(false)
    withObservationTracking {
        _ = TableRow(row).contextMenu { NoteRowMenu(library: library, row: row) }
        _ = Text(row.header.title).contextMenu { NoteRowMenu(library: library, row: row) }
            .noteAccessibilityActions(row, library: library)
    } onChange: { invalid.withLock { $0 = true } }
    library.chosen = ["3", "1"]
    #expect(!invalid.withLock { $0 })
    #expect(library.trashTargets(row).map(\.id) == ["3", "1"])
    #expect(library.trashTargets(library.rows[1]).map(\.id) == ["2"])
}

// spec: note R7. Reappearing with the same visible notes leaves the selection and its observers alone.
@MainActor @Test func aListThatKeepsTheSelectionDoesNotPublishItAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    library.listShows(["2", "1"]); library.chosen = ["2"]
    let invalid = Mutex(false)
    withObservationTracking { _ = library.chosen } onChange: { invalid.withLock { $0 = true } }
    library.listShows(["1", "2"])
    library.listShows(["2", "3"])
    #expect(!invalid.withLock { $0 })
    library.listShows(["3"])
    #expect(invalid.withLock { $0 })
    #expect(library.chosen.isEmpty)
}

// spec: note R7 R17, search R2
@MainActor @Test func simultaneousStartsAndBulkUndoKeepTheListingOrder() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    for ms in 1...12 {
        _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready)
    }
    await library.reload()
    var latest = try await store.load("12")
    latest.header.startMs = 0
    library.noteChanged(latest)
    latest.header.startMs = 1
    try await store.save(latest)
    library.noteChanged(latest)
    let order = try await store.list().notes.map(\.id)
    #expect(library.rows.map(\.id) == order)
    var changed: [String] = [], refreshes = 0
    library.changed = { id, listed in
        if let id { changed.append(id) }
        if listed { refreshes += 1 }
    }
    library.trash(["9", "8", "10", "9", "missing", "1"])
    #expect(library.pending.notes == ["9", "8", "10", "1"])
    #expect(Set(changed) == ["9", "8", "10", "1"] && changed.count == 4 && refreshes == 1)
    #expect(library.undoTrash() == 4)
    #expect(library.rows.map(\.id) == order && library.groups.flatMap(\.ids) == order)
    #expect(changed.count == 8 && refreshes == 2)
}

// spec: note R7 R17, search R2. At scale, count refreshes independently of machine speed.
@MainActor @Test func largeTrashAndUndoEachRefreshOnceAndRestoreEveryDay() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var listing = try await store.list()
    for index in (1...10_000).reversed() {
        let day = index > 5000 ? "2026-11-12" : "2026-11-11"
        var header = NoteHeader(id: String(index), title: "Call", startMs: Int64(index), startLocal: day + " 10:00")
        header.status = .ready
        listing.notes.append(ListedNote(header: header, audioKept: false))
    }
    let library = NotesLibrary(store: store, load: { try await store.load($0) }, list: { listing })
    await library.reload()
    let ids = listing.notes.map(\.id), groups = library.groups
    var refreshes = 0
    library.changed = { _, listed in if listed { refreshes += 1 } }
    library.trash(ids)
    #expect(library.rows.isEmpty && library.groups.isEmpty && refreshes == 1)
    #expect(library.undoTrash() == ids.count)
    #expect(library.rows.map(\.id) == ids && library.groups == groups && refreshes == 2)
}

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
    await library.reload(); await library.newNote()
    #expect(library.rows.count == 1 && library.selected?.header.title == S.noteNew() && library.selection == .note(library.rows[0].id))
    #expect(library.selected.map { $0.header.isDraft } == true)
    #expect(library.focusMyNotes == library.rows[0].id) // the note editor takes the cursor when it shows this note
    library.selection = .page(.home)
    #expect(library.focusMyNotes == nil)
    #expect(library.recordTarget == library.rows[0].id) // the draft stays the target from Home
    let attached = try await store.attachCapture(library.rows[0].id, startMs: 5, startLocal: "x", title: "y", untitled: S.noteNew(), generation: "g", ownTitle: false)
    library.noteChanged(attached)
    #expect(library.recordTarget == nil)
}

// Mac design 6: the feed follows the recording note and keeps the newest live line by time
@MainActor @Test func feedKeepsTheNewestLineByTimeAndEndsWithTheRecording() {
    let feed = RecordingFeed()
    var note = StoredNote(header: NoteHeader(id: "r", title: "", startMs: 10, startLocal: "2026-11-06 09:00"))
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "others", name: "Others", color: 1, isMe: false)]
    note.body.lines = [NoteLine(id: "live-microphone-0", speaker: "me", startMs: 5000, endMs: 6000, text: "newest"), NoteLine(id: "live-system-0", speaker: "others", startMs: 1000, endMs: 2000, text: "older")]
    feed.noteChanged(note, starts: false)
    #expect(feed.summary == nil, "only the recording controller starts the feed")
    feed.noteChanged(note, starts: true)
    #expect(feed.summary == RecordingSummary(noteID: "r", startMs: 10, pauseState: .running, newestLine: "newest"))
    feed.pauseStateChanged(.resuming); #expect(feed.summary?.paused == false && feed.summary?.pauseState == .resuming)
    feed.pauseStateChanged(.paused); #expect(feed.summary?.paused == true)
    note.header.status = .processing; feed.noteChanged(note, starts: false); #expect(feed.summary == nil)
}

// The next call's note starts with the line of the note it goes on from in place of its live line, until its first live line
// replaces it or `promptSeconds` pass, whichever comes first, and a live failure drops it; a carried line is used once, and a
// recording ending drops one no recording took.
// spec: detection R5 note R25
@MainActor @Test func aCarriedLineShowsUntilTheFirstLiveLineOrItsTime() async throws {
    let line = "Stopped by itself: the call ended at 11:42."
    func carried(_ id: String) -> (RecordingFeed, TestSleeper, StoredNote) {
        let feed = RecordingFeed(), sleeper = TestSleeper()
        feed.sleep = { try await sleeper.sleep($0) }
        let note = StoredNote(header: NoteHeader(id: id, title: "", startMs: 10, startLocal: "2026-11-06 09:00"))
        feed.carry(line, for: 30_000)
        feed.noteChanged(note, starts: true)
        return (feed, sleeper, note)
    }
    // The first live line replaces it; its time then changes nothing.
    var (feed, sleeper, note) = carried("r")
    #expect(feed.summary?.newestLine == line)
    feed.noteChanged(note, starts: false)
    #expect(feed.summary?.newestLine == line, "a publication with no live line keeps it")
    note.body.lines = [NoteLine(id: "live-microphone-0", speaker: "me", startMs: 5000, endMs: 6000, text: "hello")]
    feed.noteChanged(note, starts: false)
    #expect(feed.summary?.newestLine == "hello")
    for _ in 0..<20 { await Task.yield() }
    sleeper.wakeAll(); for _ in 0..<20 { await Task.yield() }
    #expect(feed.summary?.newestLine == "hello" && sleeper.asleep.isEmpty, "its time is over")
    // Its time passes with no live line: it goes.
    (feed, sleeper, note) = carried("s")
    try await waitUntil { sleeper.asleep == [30_000] }
    sleeper.wakeAll(); try await waitUntil { feed.summary?.newestLine == "" }
    // A live failure drops it, so the failure's line shows in its place.
    (feed, sleeper, note) = carried("t")
    feed.liveWarning("live-failed")
    #expect(feed.summary?.newestLine == "" && feed.summary?.liveWarning == "live-failed")
    // Used once, and dropped by the end of a recording.
    feed.ended()
    feed.noteChanged(StoredNote(header: NoteHeader(id: "u", title: "", startMs: 20, startLocal: "2026-11-06 09:01")), starts: true)
    #expect(feed.summary?.newestLine == "", "used once")
    feed.carry(line, for: 30_000); feed.ended()
    feed.noteChanged(StoredNote(header: NoteHeader(id: "v", title: "", startMs: 30, startLocal: "2026-11-06 09:02")), starts: true)
    #expect(feed.summary?.newestLine == "", "dropped by the end of a recording")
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
    runtime.library.noteRemoved("5")
    #expect(runtime.library.rows.isEmpty && runtime.library.selected == nil)
}

/// A launch whose recovery could not save its one recording note, which stays recording on disk, and its id.
@MainActor private func launchWithANoteLeftRecording(_ runtime: AppRuntime) async throws -> (id: String, folder: URL) {
    let store = runtime.recording.store
    var note = try await store.create(startMs: 1, title: "left", startLocal: "2026-11-06 09:00")
    note.header.recorded = [.microphone]; try await store.save(note)
    let folder = try store.folder(note.header.id)
    try Data(repeating: 0, count: 46).write(to: folder.appending(path: "mic.wav"))
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) // no save can land
    try await runtime.recording.launch()
    try #require(runtime.recording.notice == .recoveryFailed && runtime.recording.pending.isEmpty)
    await runtime.library.reload()
    return (note.header.id, folder)
}
/// Opens `id` and waits for the selection's read of it, which the transcription publishes again.
@MainActor private func openAndRead(_ runtime: AppRuntime, _ id: String) async throws -> StoredNote {
    var read: StoredNote?
    let published = runtime.transcription.noteSaved
    runtime.transcription.noteSaved = { published($0); if $0.header.id == id { read = $0 } }
    await runtime.library.select(id)
    for _ in 0..<2000 where read == nil { try await Task.sleep(for: .milliseconds(5)) }
    return try #require(read)
}

// A note a failed launch recovery left recording is no recording: opened, it never fills the recording feed, which the
// island follows, and it reads as waiting, with no Stop or Pause (recording R22).
// spec: recording R22 R40
@MainActor @Test(.timeLimit(.minutes(1))) func aNoteLeftRecordingByAFailedRecoveryNeverShowsAsARecording() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir)
    let left = try await launchWithANoteLeftRecording(runtime)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: left.folder.path) }
    let read = try await openAndRead(runtime, left.id)
    #expect(read.header.status == .recording, "kept on disk for the next launch")
    #expect(runtime.feed.summary == nil && runtime.liveVisibility.recordingNoteID == nil)
    #expect(runtime.island.recording == nil && !runtime.island.scheduled)
    #expect(statusText(read.header, recording: runtime.feed.summary?.noteID) == S.notesStatusWaiting())
    #expect(runtime.recording.state == .idle, "the page offers no Stop or Pause: only a draft or the recording in progress does")
}

// The same note opened while a recording runs leaves that recording's feed alone.
// spec: recording R22 R40
@MainActor @Test(.timeLimit(.minutes(1))) func aNoteLeftRecordingNeverReplacesTheRecordingInProgress() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), controller = runtime.recording
    let left = try await launchWithANoteLeftRecording(runtime)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: left.folder.path) }
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening { source, _, _, _ in try controllerHandle(source, sounding: true) } }
    controller.record()
    for _ in 0..<2000 where controller.state != .recording { try await Task.sleep(for: .milliseconds(5)) }
    let active = try #require(controller.lastID)
    #expect(runtime.feed.summary?.noteID == active)
    let read = try await openAndRead(runtime, left.id)
    #expect(runtime.feed.summary?.noteID == active && runtime.liveVisibility.recordingNoteID == active)
    #expect(statusText(read.header, recording: runtime.feed.summary?.noteID) == S.notesStatusWaiting())
    let recording = try await controller.store.load(active)
    #expect(statusText(recording.header, recording: runtime.feed.summary?.noteID) == S.notesStatusRecording())
    controller.stop()
    for _ in 0..<2000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
    #expect(runtime.feed.summary == nil)
}

// The listing keeps what was published while it ran: a newer status, a new note and a removal win over its result.
// spec: note R6 R7
@MainActor @Test(.timeLimit(.minutes(1))) func aListingKeepsTheChangesPublishedWhileItRuns() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let a = try await store.create(startMs: 1, title: "a", startLocal: "2026-11-06 09:00", status: .recording)
    let b = try await store.create(startMs: 2, title: "b", startLocal: "2026-11-06 10:00", status: .ready)
    let gate = AsyncGate()
    var listed = false
    let library = NotesLibrary(store: store, load: { try await store.load($0) },
                               list: { let listing = try await store.list(); listed = true; await gate.wait(); return listing })
    let reload = Task { await library.reload() }
    while !listed { await Task.yield() } // the listing holds its result from before the changes below
    let processing = try await store.update(a.header.id) { $0.header.status = .processing }
    library.noteChanged(processing)
    let c = try await store.create(startMs: 3, title: "c", startLocal: "2026-11-07 09:00", status: .recording)
    library.noteChanged(c)
    try FileManager.default.removeItem(at: store.folder(b.header.id))
    library.noteRemoved(b.header.id)
    library.audioKeptChanged(a.header.id, true)
    await gate.open(); await reload.value
    #expect(library.rows.map(\.id) == ["3", "1"] && library.rows.map(\.header.status) == [.recording, .processing])
    #expect(library.rows.map(\.audioKept) == [false, true])
    #expect(library.groups.map(\.day) == ["2026-11-07", "2026-11-06"] && !library.listFailed)
    // Without a listing in flight nothing is kept for later: the next listing is the disk's.
    await library.reload()
    #expect(library.rows.map(\.id) == ["3", "1"] && library.rows.map(\.audioKept) == [false, false])
}

// A removed note that is shown, or still being read, is shown as gone; its read never brings it back.
// spec: note R6 recording R25
@MainActor @Test(.timeLimit(.minutes(1))) func removingTheShownNoteInvalidatesItsReadAndShowsItGone() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    for ms in [1, 2] { _ = try await store.create(startMs: Int64(ms), title: "t\(ms)", startLocal: "2026-11-06 09:00", status: .ready) }
    var loads = 0, captured = false
    let gate = AsyncGate()
    // The read takes the note's content before the removal and returns it after.
    let library = NotesLibrary(store: store, load: { id in
        loads += 1; let note = try await store.load(id)
        if id == "1" { captured = true; await gate.wait() }
        return note
    })
    await library.reload()
    // During the read: the one read of the selection has the content when the note is removed.
    let first = Task { await library.select("1") }
    while !captured { await Task.yield() }
    try FileManager.default.removeItem(at: store.folder("1")); library.noteRemoved("1")
    await gate.open()
    await first.value
    #expect(loads == 1 && library.selected == nil && library.loadFailed == "1" && library.selection == .note("1"))
    #expect(library.rows.map(\.id) == ["2"] && library.lastNoteID == nil && library.recordTarget == nil)
    // After the read.
    await library.select("2")
    #expect(library.selected?.header.id == "2")
    try FileManager.default.removeItem(at: store.folder("2")); library.noteRemoved("2")
    #expect(library.selected == nil && library.loadFailed == "2" && library.rows.isEmpty && library.recordTarget == nil)
}

// A listing that fails is not an empty library; a New note that fails says so.
// spec: note R6 R16
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedListingOrNewNoteIsShown() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var failing = true
    let library = NotesLibrary(store: store, load: { try await store.load($0) },
                               list: { if failing { throw CocoaError(.fileReadNoPermission) }; return try await store.list() })
    await library.reload()
    #expect(library.listFailed && library.rows.isEmpty && library.selection == nil)
    #expect(try await store.list().notes.isEmpty)
    failing = false; await library.reload()
    #expect(!library.listFailed)
    let diskFull = Mutex(true)
    let fullDir = try tempDir(); defer { try? FileManager.default.removeItem(at: fullDir.root) }
    let full = try NoteStore(dir: fullDir, headerLimit: 262144, atomicWrite: { data, url in
        if diskFull.withLock({ $0 }) { throw POSIXError(.ENOSPC) }; try writeAtomic(data, to: url)
    })
    let refused = NotesLibrary(store: full, load: { try await full.load($0) })
    await refused.reload()
    #expect(await refused.newNote() == nil)
    #expect(refused.newNoteFailed && refused.rows.isEmpty && refused.selection == nil)
    diskFull.withLock { $0 = false }
    #expect(await refused.newNote() != nil && !refused.newNoteFailed && refused.rows.count == 1)
}

// Open last note: the newest note that is not a draft, which while recording is the note being recorded.
// spec: recording R37
@MainActor @Test(.timeLimit(.minutes(1))) func openLastNoteIsTheNewestNoteThatIsNotADraft() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload()
    #expect(library.lastCallID == nil)
    var call = try await store.create(startMs: 1, title: "call", startLocal: "2026-11-06 09:00", status: .ready)
    call.header.recorded = [.microphone]; call.header.endMs = 2; try await store.save(call)
    _ = try await store.create(startMs: 3, title: S.noteNew(), startLocal: "2026-11-06 10:00", status: .ready)
    await library.reload()
    #expect(library.rows.map(\.id) == ["3", "1"] && library.lastCallID == "1")
    let recording = try await store.create(startMs: 4, title: "now", startLocal: "2026-11-06 11:00")
    library.noteChanged(recording)
    #expect(library.lastCallID == recording.header.id)
}

// spec: note R12: a My notes save published while the note's read is held wins over that older read, so reopening a
// note never brings back text that was saved over
@MainActor @Test(.timeLimit(.minutes(1))) func aSavePublishedWhileTheReadIsHeldWinsOverTheOlderRead() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-08 09:00", status: .ready)
    note.body.myNotes = "old"; try await store.save(note)
    let read = AsyncGate(), gate = AsyncGate()
    // The read takes the note as it is, then waits.
    let library = NotesLibrary(store: store, load: { id in let note = try await store.load(id); await read.open(); await gate.wait(); return note })
    let saver = NoteSaver(store: store, delayMs: 60_000)
    saver.saved = { library.noteChanged($0) }
    saver.typed(id: "1", text: "new") // typed before the note is opened again
    let opening = Task { await library.select("1") }
    await read.wait() // the read holds the old text
    await saver.flush() // the save lands and is published while the page has no note yet
    #expect(!saver.hasPending && library.selected?.body.myNotes == "new")
    await gate.open(); await opening.value
    #expect(library.selected?.body.myNotes == "new" && library.loadFailed == nil)
    #expect(saver.text(for: "1", stored: library.selected?.body.myNotes ?? "") == "new")
}

// spec: note R12 R17: the same for a note waiting under the Trash notice and opened again by its id, as an Ask source or the island's
// Open note opens it: a save published while its read is held wins, and the read that ends after it shows nothing older
@MainActor @Test(.timeLimit(.minutes(1))) func aSaveWhileAWaitingNotesReadIsHeldWinsOverTheOlderRead() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-08 09:00", status: .ready)
    note.body.myNotes = "old"; try await store.save(note)
    _ = try await store.create(startMs: 2, title: "other", startLocal: "2026-11-08 10:00", status: .ready)
    let read = AsyncGate(), gate = AsyncGate()
    var holding = false
    // Once held, the read takes the note as it is, then waits.
    let library = NotesLibrary(store: store, load: { id in
        let note = try await store.load(id)
        if holding { await read.open(); await gate.wait() }
        return note
    })
    let saver = NoteSaver(store: store, delayMs: 60_000)
    saver.saved = { library.noteChanged($0) }
    await library.reload()
    library.selection = .page(.home)
    library.trash(["1"])
    holding = true
    saver.typed(id: "1", text: "new")
    let opening = Task { await library.select("1") }
    await read.wait() // the read holds the old text
    await saver.flush() // the save lands and is published while the page has no note yet
    #expect(!saver.hasPending && library.selected?.body.myNotes == "new")
    await gate.open(); await opening.value
    #expect(library.selected?.body.myNotes == "new" && library.loadFailed == nil && library.rows.map(\.id) == ["2"])
    #expect(saver.text(for: "1", stored: library.selected?.body.myNotes ?? "") == "new")
}

/// A store whose Trash is `bin` in the test's folder, refusing the notes `refusing` names.
private func binStore(_ dir: DataDir, refusing: Set<String> = []) throws -> (NoteStore, URL) {
    let bin = dir.root.appending(path: "bin", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let store = try NoteStore(dir: dir, headerLimit: 262144, trashItem: { url in
        if refusing.contains(url.lastPathComponent) { throw CocoaError(.fileWriteNoPermission) }
        let target = bin.appending(path: url.lastPathComponent); try FileManager.default.moveItem(at: url, to: target); return target
    })
    return (store, bin)
}

/// The notice's waits, each held until the test lets it end; `reached` returns once that many were asked for.
private actor HeldWaits {
    private(set) var asked: [Int] = []
    private var held: [CheckedContinuation<Void, Never>?] = []
    private var watching: [(count: Int, go: CheckedContinuation<Void, Never>)] = []
    func wait(_ ms: Int) async {
        await withCheckedContinuation {
            asked.append(ms); held.append($0)
            let due = watching.filter { $0.count <= asked.count }
            watching.removeAll { $0.count <= asked.count }
            due.forEach { $0.go.resume() }
        }
    }
    func reached(_ count: Int) async { if asked.count < count { await withCheckedContinuation { watching.append((count, $0)) } } }
    func end(_ index: Int) { held[index]?.resume(); held[index] = nil }
    func endAll() { for index in held.indices { end(index) } }
}

// spec: note R17: Move to Trash asks nothing: the row leaves the list, its day and a set search at once, a page showing it
// moves to the next note, else the one before, else Notes, and nothing moves while the notice shows, whatever saves or
// lists meanwhile; its end moves the folder, drops what was not saved yet of it, and a save of it that lands after the move
// never brings the row back; a note that records stays and the window says so
@MainActor @Test(.timeLimit(.minutes(1))) func aNoteMovedToTheTrashLeavesAtOnceAndGoesWhenTheNoticeEnds() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin) = try binStore(dir)
    for ms in 1...3 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready) }
    let library = NotesLibrary(store: store, load: { try await store.load($0) }), saver = NoteSaver(store: store, delayMs: 60_000)
    library.didTrash = { saver.forget($0) }; saver.saved = { library.noteChanged($0) }
    var searched: [String] = []
    library.changed = { id, listed in if listed, let id { searched.append(id) } }
    await library.reload()
    await library.select("2")
    let before = try #require(library.selected)
    saver.typed(id: "2", text: "never written")
    library.trash(["2"])
    #expect(library.rows.map(\.id) == ["3", "1"] && library.groups.flatMap(\.ids) == ["3", "1"] && searched == ["2"])
    #expect(library.pending.notes == ["2"] && library.selection == .note("1") && library.loadFailed == nil)
    // A save of it published while the notice shows, and a listing, leave it out of the list and in its folder.
    library.noteChanged(before)
    #expect(library.rows.map(\.id) == ["3", "1"])
    await library.reload()
    let folder = try store.folder("2")
    #expect(library.rows.map(\.id) == ["3", "1"] && FileManager.default.fileExists(atPath: folder.path))
    await library.endNotice()
    #expect(library.pending.notes.isEmpty && library.trashProblem == nil && library.isTrashed("2"))
    #expect(!saver.hasPending && saver.failed.isEmpty)
    await saver.flush()
    let moved = try JSONSerialization.jsonObject(with: Data(contentsOf: bin.appending(path: "2/note.json"))) as? [String: Any]
    #expect((moved?["body"] as? [String: Any])?["myNotes"] as? String == "", "the pending text was never written")
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    library.noteChanged(before) // a save that raced the move, published after it
    #expect(library.rows.map(\.id) == ["3", "1"])
    // The oldest note goes: the page moves to the one before it; the last one leaves a page elsewhere as it is; one notice.
    library.trash(["1"])
    #expect(library.selection == .note("3"))
    library.selection = .page(.home)
    library.trash(["3"])
    #expect(library.rows.isEmpty && library.selection == .page(.home) && library.pending.notes == ["1", "3"])
    await library.endNotice()
    #expect(FileManager.default.fileExists(atPath: bin.appending(path: "1/note.json").path) && FileManager.default.fileExists(atPath: bin.appending(path: "3/note.json").path))
    // Refused while it records: nothing changes, and the window says so.
    let recording = try await store.create(startMs: 9, title: "live", startLocal: "2026-11-11 10:00")
    library.noteChanged(recording)
    #expect(library.trashRefusal(recording.header) == S.noteTrashRecording())
    library.trash([recording.header.id])
    #expect(library.trashProblem == S.noteTrashFailed() && library.rows.map(\.id) == [recording.header.id] && library.pending.notes.isEmpty)
    #expect(try await store.load(recording.header.id) == recording)
}

// spec: note R17: a delete while the notice shows joins it; Undo puts every note back where it was, as it was saved meanwhile,
// and the page back to the note it showed at the first delete while it still shows the one the deletes moved it to; nothing
// moves. Quit or sleep during the notice moves nothing either
@MainActor @Test(.timeLimit(.minutes(1))) func undoPutsTheNotesBackWhereTheyWereAndMovesNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin) = try binStore(dir)
    for ms in 1...5 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready) }
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload()
    await library.select("3")
    library.trash(["3"])
    #expect(library.selection == .note("2"))
    library.trash(["2", "4"])
    #expect(library.pending.notes == ["3", "2", "4"] && library.rows.map(\.id) == ["5", "1"] && library.selection == .note("1"))
    var renamed = try await store.load("3"); renamed.header.title = "kept"; try await store.save(renamed)
    library.noteChanged(renamed) // as a title typed when its page left
    library.undoTrash()
    #expect(library.rows.map(\.id) == ["5", "4", "3", "2", "1"] && library.groups.flatMap(\.ids) == ["5", "4", "3", "2", "1"])
    #expect(library.rows.first { $0.id == "3" }?.header.title == "kept" && library.selection == .note("3") && library.pending.notes.isEmpty)
    await library.endNotice()
    #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path).isEmpty, "Undo moved nothing")
    // A page that left the note the deletes moved it to stays.
    library.trash(["3"])
    library.selection = .page(.home)
    library.undoTrash()
    #expect(library.selection == .page(.home) && library.rows.count == 5)
    // Quit or sleep during the notice: the notes stay, listed again, and the notice's end has nothing to move.
    library.trash(["5", "1"])
    library.dropTrash()
    #expect(library.rows.map(\.id) == ["5", "4", "3", "2", "1"] && library.pending.notes.isEmpty)
    await library.endNotice()
    #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path).isEmpty)
}

// spec: note R17: the notice ends by itself after `deleteUndoMs`, whose whole time starts again when a delete joins it and when
// the pointer leaves it, and which waits while the pointer is over it; its one timer runs only while its time does
@MainActor @Test(.timeLimit(.minutes(1))) func theNoticeEndsByItselfOnlyOnceItsWholeTimeHasRun() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin) = try binStore(dir)
    for ms in 1...2 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready) }
    // The tests' package holds the shared config at its root, as the checkout does.
    let config = try JSONDecoder().decode(NotesConfig.self, from: Data(contentsOf: URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/config/notes.json")))
    let library = NotesLibrary(store: store, load: { try await store.load($0) }), waits = HeldWaits()
    library.undoMs = config.deleteUndoMs; library.wait = { await waits.wait($0) }
    defer { Task { await waits.endAll() } }
    await library.reload()
    // The test's time limit bounds each wait for the timer's ask.
    func asked(_ count: Int) async throws {
        await waits.reached(count)
        #expect(await waits.asked == Array(repeating: config.deleteUndoMs, count: count))
    }
    library.trash(["1"])
    let first = try #require(library.noticeTimer)
    try await asked(1)
    library.trash(["2"]) // joins: the whole time again
    try await asked(2)
    await waits.end(0); await first.value
    #expect(library.pending.notes == ["1", "2"], "the time that started before the join ends nothing")
    library.holdNotice(true)
    #expect(library.noticeTimer == nil, "no timer while the pointer holds it")
    library.holdNotice(false)
    let last = try #require(library.noticeTimer)
    try await asked(3)
    await waits.end(2); await last.value
    #expect(library.pending.notes.isEmpty && library.noticeTimer == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path).sorted() == ["1", "2"])
}

// spec: note R17: a move that fails at the notice's end puts its note back in the list; the others still go, and once they all
// ended one message names the notes that stay, by their titles, and says whether the others went. Each note is checked again
// right before its move: one whose failed Stop holds its files meanwhile stays
@MainActor @Test(.timeLimit(.minutes(1))) func aMoveThatFailsPutsItsNoteBackAndSaysWhich() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin) = try binStore(dir, refusing: ["2", "4", "5"])
    for ms in 1...6 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready) }
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload()
    library.trash(["3", "2", "1"])
    #expect(library.rows.map(\.id) == ["6", "5", "4"])
    await library.endNotice()
    #expect(library.rows.map(\.id) == ["6", "5", "4", "2"] && !library.isTrashed("2"))
    #expect(library.trashProblem == S.noteTrashFailedOneRestMac(S.noteTrashQuotedMac("n2")))
    #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path).sorted() == ["1", "3"])
    library.trashProblem = nil // the alert's OK
    library.trash(["5", "4"])
    await library.endNotice()
    #expect(library.trashProblem == S.noteTrashFailedManyMac(S.noteTrashQuotedMac("n5") + ", " + S.noteTrashQuotedMac("n4")))
    #expect(trashFailedText(["n2"], othersWent: false, named: 3) == S.noteTrashFailedOneMac(S.noteTrashQuotedMac("n2")))
    #expect(trashFailedText(["n2", "n4"], othersWent: true, named: 3) == S.noteTrashFailedManyRestMac(S.noteTrashQuotedMac("n2") + ", " + S.noteTrashQuotedMac("n4")))
    library.trashProblem = nil
    // Checked again right before the move: a failed Stop holds this note's files meanwhile, so it stays.
    library.trash(["6"])
    library.captureRetained = { $0 == "6" }
    await library.endNotice()
    #expect(library.rows.map(\.id) == ["6", "5", "4", "2"] && library.trashProblem == S.noteTrashFailedOneMac(S.noteTrashQuotedMac("n6")))
    #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path).sorted() == ["1", "3"])
}

// spec: note R17: the alert about moves that failed names at most `trashNamed` notes by their titles, and how many more: one to
// three read as they always did, a fourth is counted, and the library's alert says the same
@MainActor @Test(.timeLimit(.minutes(1))) func theFailureAlertNamesAtMostThreeNotes() async throws {
    let config = try JSONDecoder().decode(NotesConfig.self, from: Data(contentsOf: URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/config/notes.json")))
    let most = config.trashNamed, quoted = ["A", "B", "C"].map(S.noteTrashQuotedMac).joined(separator: ", ")
    #expect(most == 3)
    #expect(trashFailedText(["A", "B", "C"], othersWent: false, named: most) == S.noteTrashFailedManyMac(quoted))
    #expect(trashFailedText(["A", "B", "C", "D"], othersWent: false, named: most) == S.noteTrashFailedManyMac(S.noteTrashQuotedMoreMac(quoted, "1")))
    #expect(trashFailedText(["A", "B", "C", "D", "E", "F", "G"], othersWent: true, named: most)
            == S.noteTrashFailedManyRestMac(S.noteTrashQuotedMoreMac(quoted, "4")))
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, _) = try binStore(dir, refusing: ["1", "2", "3", "4"])
    for ms in 1...4 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready) }
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    library.trashNamed = most
    await library.reload()
    library.trash(["4", "3", "2", "1"])
    await library.endNotice()
    #expect(library.trashProblem == S.noteTrashFailedManyMac(S.noteTrashQuotedMoreMac(["n4", "n3", "n2"].map(S.noteTrashQuotedMac).joined(separator: ", "), "1")))
}

// spec: note R17: the alert about moves that failed comes once, when the notice's last move has ended: nothing is said while a
// later move still runs, and then one message names every note that stayed
@MainActor @Test(.timeLimit(.minutes(1))) func theFailureMessageComesOnceTheMovesEnded() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin) = try binStore(dir, refusing: ["2", "3"])
    for ms in 1...3 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready) }
    let library = NotesLibrary(store: store, load: { try await store.load($0) }), reached = AsyncGate(), gate = AsyncGate()
    library.moveToTrash = { id in
        if id == "1" { await reached.open(); await gate.wait() } // the last move, held
        _ = try await store.trash(id)
    }
    await library.reload()
    library.trash(["2", "3", "1"])
    var refreshes = 0
    library.changed = { _, listed in if listed { refreshes += 1 } }
    let ending = Task { await library.endNotice() }
    await reached.wait() // "2" and "3" failed; "1" is still being moved
    #expect(library.trashProblem == nil, "nothing said while a move still runs")
    await gate.open(); await ending.value
    #expect(library.trashProblem == S.noteTrashFailedManyRestMac(S.noteTrashQuotedMac("n2") + ", " + S.noteTrashQuotedMac("n3")))
    let moved = try FileManager.default.contentsOfDirectory(atPath: bin.path)
    #expect(library.rows.map(\.id) == ["3", "2"] && moved == ["1"])
    #expect(refreshes == 1, "all failed rows return with one list refresh")
}

// spec: note R17: while the alert about a failed move shows, a newer notice's time does not run, so nothing goes while the alert
// covers its Undo; the alert's OK starts its whole time again
@MainActor @Test(.timeLimit(.minutes(1))) func aNewerNoticeWaitsWhileTheFailureAlertShows() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin) = try binStore(dir, refusing: ["1"])
    for ms in 1...2 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready) }
    let library = NotesLibrary(store: store, load: { try await store.load($0) }), waits = HeldWaits(), reached = AsyncGate(), gate = AsyncGate()
    library.undoMs = 6000; library.wait = { await waits.wait($0) }
    defer { Task { await waits.endAll() } }
    library.moveToTrash = { id in
        if id == "1" { await reached.open(); await gate.wait() } // the first notice's move, held
        _ = try await store.trash(id)
    }
    await library.reload()
    library.trash(["1"])
    let ending = Task { await library.endNotice() }
    await reached.wait()
    library.trash(["2"]) // a newer notice, its time running
    let newer = try #require(library.noticeTimer)
    await waits.reached(2)
    await gate.open(); await ending.value // "1" could not go: the alert shows
    #expect(library.trashProblem == S.noteTrashFailedOneMac(S.noteTrashQuotedMac("n1")))
    #expect(library.noticeTimer == nil, "no time runs under the alert")
    await waits.end(1); await newer.value
    let none = try FileManager.default.contentsOfDirectory(atPath: bin.path)
    #expect(library.pending.notes == ["2"] && none.isEmpty, "the newer notice's wait ending under the alert moves nothing")
    library.trashProblem = nil // the alert's OK
    let again = try #require(library.noticeTimer)
    await waits.reached(3); await waits.end(2); await again.value
    let moved = try FileManager.default.contentsOfDirectory(atPath: bin.path)
    #expect(library.pending.notes.isEmpty && moved == ["2"])
}

// spec: note R17: a change of a note queued behind another save, when the notice's end moves that note before the chain goes on,
// never runs: it is dropped, not tried and refused by the store
@MainActor @Test(.timeLimit(.minutes(1))) func aChangeQueuedForANoteThatWentNeverRuns() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin) = try binStore(dir)
    _ = try await store.create(startMs: 1, title: "Old", startLocal: "2026-11-11 10:00", status: .ready)
    let library = NotesLibrary(store: store, load: { try await store.load($0) }), saver = NoteSaver(store: store, delayMs: 60_000)
    library.didTrash = { saver.forget($0) }
    await library.reload()
    let gate = AsyncGate(), called = Mutex(false)
    let held = saver.change { await gate.wait(); throw CancellationError() } // an earlier change holds the chain
    let queued = saver.change(of: "1") { called.withLock { $0 = true }; return try await store.rename("1", to: "never") }
    library.trash(["1"]); await library.endNotice()
    await gate.open(); _ = await held.value
    let written = await queued.value
    #expect(written == nil && !called.withLock { $0 } && saver.changes == 0)
    #expect(FileManager.default.fileExists(atPath: bin.appending(path: "1/note.json").path))
}

// spec: note R17: a waiting note opened again by its id, as an Ask source or the island's Open note opens it, shows what is saved
// of it meanwhile; when the notice's end moves it, its page goes to the next note in the list, else the one before, else Notes
@MainActor @Test(.timeLimit(.minutes(1))) func aWaitingNoteOpenedByItsIdLeavesThePageWhenItGoes() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin) = try binStore(dir)
    for ms in 1...3 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready) }
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload()
    library.selection = .page(.home)
    library.trash(["2"])
    await library.select("2")
    #expect(library.selected?.header.id == "2" && library.rows.map(\.id) == ["3", "1"])
    var renamed = try await store.load("2"); renamed.header.title = "kept"; try await store.save(renamed)
    library.noteChanged(renamed)
    #expect(library.selected?.header.title == "kept" && library.rows.map(\.id) == ["3", "1"])
    await library.endNotice()
    #expect(library.selection == .note("1") && library.selected?.header.id != "2" && library.lastNoteID != "2")
    #expect(FileManager.default.fileExists(atPath: bin.appending(path: "2/note.json").path))
    // The last note left: Notes.
    await library.select("1")
    library.trash(["3", "1"])
    await library.select("3")
    await library.endNotice()
    #expect(library.selection == .page(.notes) && library.selected == nil)
}

// spec: note R7 R17: notes chosen several at once: a row's Move to Trash takes them all when it is one of them, else its note;
// they go under one notice and leave the choice, which a note leaving the list and any page shown clear too. A plain click on
// one row opens it; ⌘ or ⇧, or several rows, choose
@MainActor @Test(.timeLimit(.minutes(1))) func severalNotesChosenGoUnderOneNotice() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, _) = try binStore(dir)
    for ms in 1...4 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready) }
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload()
    library.selection = .page(.notes)
    #expect(listPick(["2"], modifiers: []) == .open("2") && listPick(["2"], modifiers: [.command]) == .choose(["2"]))
    #expect(listPick(["2"], modifiers: [.shift, .option]) == .choose(["2"]) && listPick(["1", "2"], modifiers: []) == .choose(["1", "2"]))
    library.listShows(["4", "3", "2", "1"])
    library.chosen = ["1", "3", "4"]
    let rows = Dictionary(uniqueKeysWithValues: library.rows.map { ($0.id, $0) })
    #expect(library.trashTargets(try #require(rows["3"])).map(\.id) == ["4", "3", "1"], "the list's order")
    #expect(library.trashTargets(try #require(rows["2"])).map(\.id) == ["2"], "a row not chosen: its note alone")
    library.noteRemoved("4")
    #expect(library.chosen == ["1", "3"])
    // A search or a filter that hides a chosen note takes it out of the choice.
    library.chosen = ["1", "2", "3"]
    library.listShows(["3", "1"])
    let first = try #require(rows["1"])
    #expect(library.chosen == ["1", "3"] && library.trashTargets(first).map(\.id) == ["3", "1"])
    library.chosen.insert("2") // a choice the list does not show, which nothing in the app makes
    #expect(library.chosenRows.map(\.id) == ["3", "1"], "a note the list does not show is never a target")
    library.chosen.remove("2")
    library.trash(library.trashTargets(first).map(\.id))
    #expect(library.pending.notes == ["3", "1"] && library.chosen.isEmpty && library.rows.map(\.id) == ["2"])
    library.chosen = ["2"]
    library.selection = .page(.home)
    #expect(library.chosen.isEmpty, "another page clears the choice")
}

// spec: note R17: the Mac going to sleep during the notice moves nothing: the app's own hook puts the notes back before the
// notice's time ends, so its end has nothing to move. The sleep notice is posted to the runtime's own center, never the Mac's
@MainActor @Test(.timeLimit(.minutes(1))) func sleepDuringTheTrashNoticeMovesNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store, waits = HeldWaits()
    let note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-11 10:00", status: .ready)
    await runtime.library.reload()
    runtime.library.undoMs = 6000; runtime.library.wait = { await waits.wait($0) }
    defer { Task { await waits.endAll() } }
    runtime.library.trash([note.header.id])
    let timer = try #require(runtime.library.noticeTimer)
    await waits.reached(1)
    runtime.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    // The time limit bounds this wait; the hook puts the note back at once.
    while runtime.library.rows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    await waits.end(0); await timer.value
    #expect(runtime.library.rows.map(\.id) == [note.header.id] && runtime.library.pending.notes.isEmpty)
    #expect(FileManager.default.fileExists(atPath: try store.folder(note.header.id).appending(path: "note.json").path))
    #expect(!FileManager.default.fileExists(atPath: dir.root.appending(path: "check-trash/\(note.header.id)").path))
}

// spec: note R17: Quit during the notice moves nothing: its first step puts the notes back, and its end has nothing to move
@MainActor @Test(.timeLimit(.minutes(1))) func quitDuringTheTrashNoticeMovesNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    let note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-11 10:00", status: .ready)
    await runtime.library.reload()
    runtime.library.trash([note.header.id])
    #expect(runtime.library.rows.isEmpty)
    _ = closeThenMustWait(runtime)
    await runtime.library.endNotice()
    #expect(runtime.library.rows.map(\.id) == [note.header.id] && runtime.library.pending.notes.isEmpty)
    #expect(FileManager.default.fileExists(atPath: try store.folder(note.header.id).appending(path: "note.json").path))
}

// spec: note R17: a move that failed earlier in the same batch can be the next note to show.
@MainActor @Test func bulkFailureRestoresTheNearestSurvivingSelection() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, _) = try binStore(dir, refusing: ["2"])
    for ms in 1...2 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-11 10:00", status: .ready) }
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload()
    library.trash(["2", "1"])
    await library.select("1")
    var refreshes = 0
    library.changed = { _, listed in if listed { refreshes += 1 } }
    await library.endNotice()
    #expect(library.rows.map(\.id) == ["2"] && library.selection == .note("2"))
    #expect(refreshes == 1)
}

// spec: note R17, search R2: a row removed outside Delia and published again can join the same notice.
@MainActor @Test func reappearingRowStillInvalidatesSearchWhenTrashedAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, _) = try binStore(dir)
    let note = try await store.create(startMs: 1, title: "n1", startLocal: "2026-11-11 10:00", status: .ready)
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload()
    library.trash(["1"])
    library.noteRemoved("1")
    library.noteChanged(note)
    let before = library.versions["1"] ?? 0
    var refreshes = 0
    library.changed = { _, listed in if listed { refreshes += 1 } }
    library.trash(["1"])
    #expect(library.rows.isEmpty && library.pending.notes == ["1"])
    #expect(library.versions["1"] == before + 1 && refreshes == 1)
    #expect(library.undoTrash() == 1)
}
