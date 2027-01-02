import AppKit
import CoreGraphics
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import SwiftUI
import Testing

// spec: note R11 R12: versioned buffers, serialized saves, failures kept, successful saves published
@MainActor @Test(.timeLimit(.minutes(1))) func autosaveAcknowledgesOnlySuccessfulRevisionsAndKeepsFailedText() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-06 09:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1, text: "kept")]; try await store.save(note)
    _ = try await store.create(startMs: 2, title: "u", startLocal: "2026-11-06 09:00", status: .ready)
    let saver = NoteSaver(store: store, delayMs: 5)
    var published: [String] = []
    saver.saved = { published.append($0.body.myNotes) }
    saver.typed(id: "1", text: "first"); saver.typed(id: "1", text: "second")
    await saver.flush()
    #expect(try await store.load("1").body.myNotes == "second" && !saver.hasPending && published == ["second"])
    let folder = try store.folder("1")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) // the write fails
    saver.typed(id: "1", text: "third"); saver.typed(id: "2", text: "other")
    await saver.flush()
    #expect(saver.failed.contains("1") && saver.hasPending && saver.text(for: "1", stored: "stale") == "third")
    let one = try await store.load("1"), two = try await store.load("2")
    #expect(one.body.myNotes == "second" && two.body.myNotes == "other" && published == ["second", "other"])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    _ = try await store.update("1") { $0.body.lines.append(NoteLine(id: "l2", speaker: "me", startMs: 2, endMs: 3, text: "live")) }
    async let a: Void = saver.flush()
    async let b: Void = saver.flush() // concurrent flushes are serialized
    _ = await (a, b)
    let saved = try await store.load("1")
    #expect(saved.body.myNotes == "third" && saved.body.lines.count == 2 && saver.failed.isEmpty && !saver.hasPending)
    saver.typed(id: "1", text: "fourth")
    var choices = [QuitChoice.retry, .quitAnyway], asked = 0
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    let mayQuit = await flushBeforeQuit(saver: saver) { asked += 1; return choices.removeFirst() }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    #expect(mayQuit && asked == 2 && saver.hasPending) // Quit Anyway after one Retry; nothing was lost silently
    #expect(await flushBeforeQuit(saver: saver) { Issue.record("asked without a failure"); return .quitAnyway })
    #expect(try await store.load("1").body.myNotes == "fourth")
}

// spec: note R11 R12: three overlapping flushes with typing between them never cross acknowledgements
@MainActor @Test(.timeLimit(.minutes(1))) func overlappingFlushesRunInOneChainAndTypingBetweenThemIsSaved() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    _ = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-06 09:00", status: .ready)
    let gate = AsyncGate(), started = AsyncGate(), saver = NoteSaver(store: store, delayMs: 1000)
    var writes: [String] = []
    saver.write = { id, text in writes.append(text); await started.open(); await gate.wait(); return try await store.update(id) { $0.body.myNotes = text } }
    saver.typed(id: "1", text: "a")
    let first = saver.flushTask()
    await started.wait() // the first write is in flight before the next keystroke
    saver.typed(id: "1", text: "b")
    let second = saver.flushTask()
    saver.typed(id: "1", text: "c")
    let third = saver.flushTask()
    try await Task.sleep(for: .milliseconds(20)); await gate.open()
    await first.value; await second.value; await third.value
    #expect(writes == ["a", "c"] && !saver.hasPending) // one chain: a first, then the newest text once, nothing crossed
    #expect(try await store.load("1").body.myNotes == "c")
}

// spec: note R18: a title change waits in the one chain for the My notes save before it, and each keeps the other
@MainActor @Test(.timeLimit(.minutes(1))) func aTitleChangeRunsInTheOneChainAndKeepsTheSaveBeforeIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    _ = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-06 09:00", status: .ready)
    let gate = AsyncGate(), started = AsyncGate(), saver = NoteSaver(store: store, delayMs: 1000)
    saver.write = { id, text in await started.open(); await gate.wait(); return try await store.update(id) { $0.body.myNotes = text } }
    var published: [String] = []
    saver.saved = { published.append($0.header.title + "|" + $0.body.myNotes) }
    saver.typed(id: "1", text: "typed")
    let flushing = saver.flushTask()
    await started.wait() // the My notes save is in flight
    let renaming = saver.change { try await store.rename("1", to: "Renamed") }
    try await Task.sleep(for: .milliseconds(30))
    #expect(try await store.load("1").header.title == "t", "the change waits for the save before it")
    await gate.open()
    let renamed = await renaming.value; await flushing.value
    #expect(renamed?.header.title == "Renamed" && renamed?.body.myNotes == "typed")
    #expect(published == ["t|typed", "Renamed|typed"])
    // A change that fails returns nothing and publishes nothing.
    #expect(await saver.change { try await store.rename("1", to: " ") }.value == nil)
    #expect(published.count == 2)
}

// spec: note R12 R18 R19 R20: Quit waits for a title, speaker or line change already asked for, as for My notes, with no
// My notes text pending
@MainActor @Test(.timeLimit(.minutes(1))) func quitWaitsForAChangeStillBeingSaved() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    let note = try await store.create(startMs: 1, title: "Old", startLocal: "2026-11-06 09:00", status: .ready)
    let gate = AsyncGate()
    let changing = runtime.saver.change { await gate.wait(); return try await store.rename(note.header.id, to: "New") }
    #expect(quitMustWait(runtime), "a change being saved is pending")
    var finished = false
    let quitting = Task { let may = await settleBeforeQuit(runtime: runtime) { Issue.record("asked"); return .quitAnyway }; finished = true; return may }
    try await Task.sleep(for: .milliseconds(50))
    #expect(!finished, "Quit waits for the change")
    await gate.open()
    #expect(await quitting.value && finished)
    _ = await changing.value
    #expect(try await store.load(note.header.id).header.title == "New")
    #expect(!quitMustWait(runtime))
}

// spec: note R20: Transcribe Again closes the transcript to changes, saves the ones already asked for, and asks only when the
// saved note holds the user's changes, in either order of a change and the click
@MainActor @Test(.timeLimit(.minutes(1))) func transcribeAgainAsksFromTheSavedNoteAfterTheChangesBeforeIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-06 09:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 2
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1, text: "helo")]
    try await store.save(note)
    let id = note.header.id, ui = runtime.ui
    // A change asked for first, still held behind a save: Transcribe Again waits for it and then asks.
    let gate = AsyncGate()
    let first = runtime.saver.change { await gate.wait(); return try await store.editLine(id, line: "l1", text: "hello") }
    var asked = 0, started = 0
    let again = Task {
        try await transcribeAgain(id, saver: runtime.saver, store: store, ui: ui, ask: { asked += 1; return false }, start: { started += 1 })
    }
    try await Task.sleep(for: .milliseconds(30))
    #expect(ui.transcriptClosed.contains(id) && asked == 0, "closed to changes, and not asked before the change is saved")
    await gate.open(); _ = await first.value; try await again.value
    #expect(asked == 1 && started == 0 && !ui.transcriptClosed.contains(id), "the saved change makes it ask; Cancel starts nothing")
    // The click first: the transcript is closed to changes until the run is admitted, and the saved note decides.
    let admit = AsyncGate()
    let second = Task {
        try await transcribeAgain(id, saver: runtime.saver, store: store, ui: ui, ask: { asked += 1; return true }, start: { await admit.wait(); started += 1 })
    }
    try await Task.sleep(for: .milliseconds(30))
    let header = try await store.load(id).header
    #expect(ui.transcriptClosed.contains(id) && !transcriptEditable(header, closed: ui.transcriptClosed))
    await admit.open(); try await second.value
    #expect(asked == 2 && started == 1 && !ui.transcriptClosed.contains(id))
    // With no change of the user's, nothing is asked.
    var plain = try await store.load(id); plain.body.edited = nil; try await store.save(plain)
    try await transcribeAgain(id, saver: runtime.saver, store: store, ui: ui, ask: { asked += 1; return false }, start: { started += 1 })
    #expect(asked == 2 && started == 2)
}

// spec: note R20: a second Transcribe Again for a note whose first one is still deciding adds nothing, and the first one's
// Cancel opens the transcript again only once that first request is over
@MainActor @Test(.timeLimit(.minutes(1))) func aSecondTranscribeAgainWhileTheFirstDecidesIsRefused() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-06 09:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 2; note.body.edited = true
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1, text: "fixed")]
    try await store.save(note)
    let id = note.header.id, ui = runtime.ui, answer = AsyncGate()
    var asked = 0, started = 0
    let first = Task {
        try await transcribeAgain(id, saver: runtime.saver, store: store, ui: ui, ask: { asked += 1; await answer.wait(); return false }, start: { started += 1 })
    }
    for _ in 0..<1000 where asked == 0 { try await Task.sleep(for: .milliseconds(5)) } // the first one asks and waits
    #expect(asked == 1 && ui.transcriptClosed.contains(id))
    try await transcribeAgain(id, saver: runtime.saver, store: store, ui: ui, ask: { asked += 1; return true }, start: { started += 1 })
    #expect(asked == 1 && started == 0 && ui.transcriptClosed.contains(id), "the second request is refused and opens nothing")
    await answer.open(); try await first.value
    #expect(started == 0 && !ui.transcriptClosed.contains(id), "Cancel starts nothing; the transcript opens once the first request ends")
}

// spec: note R7 R17: while text has the cursor the menu's Move to Trash is off and has no ⌘⌫, so the key goes to the text,
// and the notice's Undo has no ⌘Z, which stays the text's undo; the menu item itself moves the note to the Trash, asking
// nothing, and never edits text. On Notes, it takes the notes chosen. In a window of the test process; no input is sent.
@MainActor @Test(.timeLimit(.minutes(1))) func moveToTrashInTheMenuNeverEditsText() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    let note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-06 09:00", status: .ready)
    await runtime.library.reload(); await runtime.library.select(note.header.id)
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200)); text.string = "keep me"
    window.contentView?.addSubview(text); window.orderFrontRegardless(); defer { window.close() }
    var focused: [Bool] = []
    let focus = TextFocus(window: { window }) { focused.append($0) }
    window.makeFirstResponder(text)
    #expect(focused.last == true && !trashCommandEnabled(runtime, textFocused: true) && trashShortcut(textFocused: true) == nil)
    window.makeFirstResponder(nil)
    #expect(focused.last == false && trashCommandEnabled(runtime, textFocused: false) && trashShortcut(textFocused: false) == KeyboardShortcut(.delete))
    // The item clicked with the cursor in the text: the note goes under the notice, the text untouched.
    window.makeFirstResponder(text); text.setSelectedRange(NSRange(location: 7, length: 0))
    trashCommand(runtime)
    #expect(text.string == "keep me" && runtime.library.pending.notes == [note.header.id])
    #expect(undoTrashShortcut(textFocused: true) == nil && undoTrashShortcut(textFocused: false) == KeyboardShortcut("z"))
    runtime.library.undoTrash()
    // On Notes, the notes chosen, while each can go.
    let other = try await store.create(startMs: 2, title: "u", startLocal: "2026-11-06 09:00", status: .ready)
    runtime.library.noteChanged(other)
    runtime.library.selection = .page(.notes)
    #expect(!trashCommandEnabled(runtime, textFocused: false), "nothing chosen, nothing shown")
    runtime.library.listShows([other.header.id, note.header.id]) // as the list shows them
    runtime.library.chosen = [note.header.id, other.header.id]
    #expect(trashCommandEnabled(runtime, textFocused: false) && !trashCommandEnabled(runtime, textFocused: true))
    trashCommand(runtime)
    #expect(runtime.library.pending.notes == [other.header.id, note.header.id] && runtime.library.rows.isEmpty)
    _ = focus
}

// spec: note R17: Undo, the notice's or Edit ▸ Undo Move to Trash's (⌘Z), puts the notes back and VoiceOver hears how many
// once, through the notice's own announcement: "2 notes put back", "Note put back"; with nothing waiting it says nothing. In a
// window of the test process; no input is sent: Undo is pressed through its own accessibility action, and the menu's item runs
// the action the button runs.
@MainActor @Test(.timeLimit(.minutes(1))) func undoIsAnnouncedOnceAsTheNoticeIs() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store, library = runtime.library
    for ms in 1...2 { _ = try await store.create(startMs: Int64(ms), title: "n\(ms)", startLocal: "2026-11-06 09:00", status: .ready) }
    await library.reload()
    var said: [String] = []
    runtime.ui.announce = { said.append($0) }
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 400, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: TrashNotice(library: library, ui: runtime.ui))
    window.orderFrontRegardless(); defer { window.close() } // off screen; no input
    NSApp.finishLaunching(); askOwnAccessibility()
    library.trash(["1", "2"])
    try await waitUntil { said == [S.notesNoticeTrashedManyMac("2")] }
    try await waitUntil { pressAccessibilityElement(window, label: S.notesNoticeUndo()) }
    try await waitUntil { library.pending.notes.isEmpty }
    #expect(said == [S.notesNoticeTrashedManyMac("2"), S.notesNoticeRestoredManyMac("2")] && library.rows.count == 2)
    library.trash(["1"])
    try await waitUntil { said.count == 3 }
    undoTrash(library, ui: runtime.ui) // Edit ▸ Undo Move to Trash
    #expect(said.suffix(2) == [S.notesNoticeTrashedMac(), S.notesNoticeRestoredMac()] && library.rows.count == 2)
    undoTrash(library, ui: runtime.ui)
    #expect(said.count == 4, "nothing waiting, nothing said")
}

// spec: note R19: a speaker's name saved empty is the one Delia gives by itself
@MainActor @Test func aClearedSpeakerNameIsTheAutomaticOne() {
    #expect(automaticSpeakerName("me") == S.notesSpeakerMe() && automaticSpeakerName("others") == S.notesSpeakerOthers())
    #expect(automaticSpeakerName("p2") == S.notesSpeakerPerson("2") && automaticSpeakerName("p1") == S.notesSpeakerPerson("1"))
    #expect(automaticSpeakerName("s1") == "s1" && automaticSpeakerName("px") == "px")
}

// spec: recording R34
@MainActor @Test func liveVisibilityIsTheOrOfInspectorAndHoverCardWhileTheWindowIsOnScreen() {
    var sent: [Bool] = []
    let live = LiveVisibility { sent.append($0) }
    live.recordingNoteID = "7"
    live.inspector(noteID: "7", presented: true)
    live.window(onScreen: true)                  // true
    live.hoverCard(true)
    live.window(onScreen: false)                 // the card keeps it
    live.hoverCard(false)                        // false
    live.window(onScreen: true)                  // true
    live.inspector(noteID: "8", presented: true) // false: reading another note
    live.inspector(noteID: "7", presented: true) // true
    live.recordingNoteID = nil                   // false
    #expect(sent == [true, false, true, false, true, false])
}

// spec: recording R34 fillers R2. Lazy rows arrive out of order and can disappear without a scroll.
@MainActor @Test func measuredRowsFollowTheVisibleTranscriptThroughReplacement() {
    let v = TranscriptViewport()
    let lines = (0..<12).map { NoteLine(id: "r\($0)", speaker: "me", startMs: Int64(1000 * $0), endMs: Int64(1000 * $0 + 700), text: "x") }
    func frame(_ y: Int, height: Int = 30) -> CGRect { CGRect(x: 0, y: y, width: 200, height: height) }
    v.open("n", lines: lines)
    v.viewport(frame(204, height: 120), contentHeight: 480)
    for i in [9, 5, 1, 10, 6, 0, 3] { v.rowFrame(lines[i].id, frame(i * 40)) }
    #expect(v.firstVisibleID == "r5")
    #expect(v.estimatedY("r2") == 80 && v.estimatedY("r11") == 440)
    // A tall earlier measurement can overlap several rows until the next layout settles.
    v.rowFrame("r1", frame(40, height: 400))
    #expect(v.firstVisibleID == "r5")
    v.rowFrame("r1", frame(40))
    v.lines(lines.filter { $0.id != "r5" })
    #expect(v.frames["r5"] == nil && v.firstVisibleID == "r6")
    v.lines([])
    #expect(v.frames.isEmpty && v.firstVisibleID == nil)
    v.lines(Array(lines.reversed()))
    v.rowFrame("r11", frame(0))
    v.rowFrame("r1", frame(300))
    #expect(v.estimatedY("r6") == 150)
    v.relaidOut()
    #expect(v.frames.isEmpty && v.estimatedY("r6") == 200)
}

// spec: recording R34 note R26. A narrower column wraps earlier lines. An old row can cover the new top edge
// even though the lazy stack no longer draws it.
@MainActor @Test func resizingTheTranscriptLeavesOnlyTheNewColumnsRows() {
    let v = TranscriptViewport()
    let lines = (0..<200).map { NoteLine(id: "r\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for i in 100..<160 { v.rowFrame(lines[i].id, CGRect(x: 0, y: i * 40, width: 400, height: 36)) }
    v.viewport(CGRect(x: 0, y: 6010, width: 400, height: 400), contentHeight: 8000)
    #expect(v.firstVisibleID == "r150")
    let oldWords = CGRect(x: 12, y: 6008, width: 376, height: 22)
    v.wordsFrame("r150", oldWords)
    #expect(v.wordsFrames["r150"] == oldWords)
    let narrow = CGRect(x: 0, y: 6010, width: 200, height: 400)
    v.viewport(narrow, contentHeight: 12000)
    #expect(v.wordsFrames["r150"] == nil && v.frames["r150"] == nil)
    v.rowFrame("r100", CGRect(x: 0, y: 5980, width: 200, height: 78))
    v.rowFrame("r101", CGRect(x: 0, y: 6060, width: 200, height: 78))
    #expect(v.firstVisibleID == "r100")
    #expect(v.anchor == ViewportAnchor(timeMs: 100_000, offset: 30))
    v.viewport(narrow, contentHeight: 12000)
    #expect(v.anchor == ViewportAnchor(timeMs: 100_000, offset: 30))
}

// spec: recording R34. A note switch can precede a queued scroll's turn on the main queue.
@MainActor @Test func switchingNotesCancelsTheLastScrollEvenWithoutANewAnchor() {
    let v = TranscriptViewport(), line = NoteLine(id: "l", speaker: "me", startMs: 0, endMs: 1000, text: "x")
    var queued: CGFloat?
    v.scroll = { queued = $0 }
    v.dropScrolls = { queued = nil }
    v.open("a", lines: [line])
    v.restore(.bottom, lines: [line])
    #expect(queued != nil)
    v.open("b", lines: [line])
    #expect(queued == nil)
    #expect(v.pending == nil && !v.requestedBottom)
}

// spec: recording R34: the viewport keeps the first visible line's time and pixel offset across a replacement
@MainActor @Test func viewportAnchorsByTimeAndOffsetAndFollowsOnlyFromTheBottom() {
    let v = TranscriptViewport()
    let lines = (0..<5).map { NoteLine(id: "live-microphone-\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 40), width: 300, height: 40)) }
    v.viewport(CGRect(x: 0, y: 55, width: 300, height: 100), contentHeight: 200)
    #expect(v.anchor == ViewportAnchor(timeMs: 1000, offset: 15) && !v.atBottom && v.firstVisibleID == "live-microphone-1")
    let final = (0..<6).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "y") }
    v.restore(.anchor(lineID: "l1", offset: 15), lines: final)
    #expect(abs((v.requestedY ?? -1) - 200 / 6) < 0.01 && v.pending != nil && v.frames.isEmpty && v.restoreGeneration == 1) // no frame: its share of the 200-point content; stale frames pruned
    v.viewport(CGRect(x: 0, y: 50, width: 300, height: 100), contentHeight: 300)
    #expect(v.anchor == ViewportAnchor(timeMs: 1000, offset: 15) && v.pending != nil) // the saved anchor stays until the restore completes
    for (i, line) in final.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 50), width: 300, height: 50)) }
    #expect(v.requestedY == 65 && v.pending != nil) // the exact y once the row measured; pending until applied
    v.applied(at: 65); #expect(v.pending == nil && v.requestedY == nil)
    #expect(v.estimatedY("l5") == 250 && v.estimatedY("l1") == 50) // from the nearest measured row and the mean height
    v.viewport(CGRect(x: 0, y: 100, width: 300, height: 100), contentHeight: 200)
    #expect(v.atBottom && v.anchor == ViewportAnchor(timeMs: 2000, offset: 0))
    v.restore(.bottom, lines: final)
    #expect(v.requestedBottom && v.requestedY == nil)
    v.open("other", lines: []); #expect(v.anchor == nil && v.frames.isEmpty)
    v.open("n", lines: final); #expect(v.anchor == ViewportAnchor(timeMs: 2000, offset: 0) && v.pending == .anchor(lineID: "l2", offset: 0) && v.requestedY == 0) // no frames and no content height after open: the estimate is 0
    // A live line appended below the reader leaves the anchored row's frame unchanged: the restore still completes,
    // from the re-measure the generation forces, and from the geometry pass when the position already matches.
    for (i, line) in final.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 50), width: 300, height: 50)) }
    v.applied(at: 100)
    v.viewport(CGRect(x: 0, y: 100, width: 300, height: 100), contentHeight: 350)
    let appended = final + [NoteLine(id: "l6", speaker: "me", startMs: 6000, endMs: 6900, text: "live")]
    v.restore(followAction(wasAtBottom: false, anchor: v.anchor, lines: appended), lines: appended)
    #expect(v.pending == .anchor(lineID: "l2", offset: 0) && v.restoreGeneration == 3 && v.requestedY == nil) // the row has a frame: no scroll by estimate
    v.viewport(CGRect(x: 0, y: 100, width: 300, height: 350), contentHeight: 350) // a geometry pass before the re-measure: a stale frame never completes it
    #expect(v.pending != nil)
    v.rowFrame("l2", CGRect(x: 0, y: 100, width: 300, height: 50)) // same frame, re-reported by the generation: in place, complete
    #expect(v.requestedY == nil && v.pending == nil && v.anchor == ViewportAnchor(timeMs: 2000, offset: 0))
    // A line interleaved above the reader moved the anchored row: the stale frame says 100, the re-measure says 150;
    // the restore completes with the re-measured y, never the stale one.
    v.restore(.anchor(lineID: "l2", offset: 0), lines: appended)
    v.viewport(CGRect(x: 0, y: 100, width: 300, height: 100), contentHeight: 400); #expect(v.pending != nil)
    v.rowFrame("l2", CGRect(x: 0, y: 125, width: 300, height: 50)); #expect(v.requestedY == 125 && v.pending != nil)
    v.viewport(CGRect(x: 0, y: 125, width: 300, height: 100), contentHeight: 400); #expect(v.pending == nil && v.anchor == ViewportAnchor(timeMs: 2000, offset: 0))
    // Navigating away during a pending restore installs only the destination's; the destination's scrolling saves.
    v.restore(.anchor(lineID: "l1", offset: 0), lines: appended); #expect(v.pending != nil)
    v.open("other", lines: final); #expect(v.pending == nil)
    for (i, line) in final.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 50), width: 300, height: 50)) }
    v.viewport(CGRect(x: 0, y: 50, width: 300, height: 100), contentHeight: 300)
    #expect(v.anchor == ViewportAnchor(timeMs: 1000, offset: 0))
}

// spec: recording R34: reopening the window on the same note scrolls the new view back to the kept place; the old
// window's position is never taken for the new one's
@MainActor @Test func reopeningTheSameNoteScrollsTheNewViewToTheKeptPlace() {
    let v = TranscriptViewport()
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 40), width: 300, height: 40)) }
    v.viewport(CGRect(x: 0, y: 95, width: 300, height: 100), contentHeight: 400)
    #expect(v.anchor == ViewportAnchor(timeMs: 2000, offset: 15))
    v.open("n", lines: lines) // a new window, whose scroll view starts at the top
    #expect(v.pending == .anchor(lineID: "l2", offset: 15))
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 40), width: 300, height: 40)) }
    #expect(v.requestedY == 95 && v.pending != nil)
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 100), contentHeight: 400) // the new view's first geometry, at the top
    #expect(v.pending != nil && v.anchor == ViewportAnchor(timeMs: 2000, offset: 15))
    v.applied(at: 95); v.viewport(CGRect(x: 0, y: 95, width: 300, height: 100), contentHeight: 400)
    #expect(v.pending == nil && v.anchor == ViewportAnchor(timeMs: 2000, offset: 15))
}

// spec: recording R34: a restore whose view is not where it asked, after a newer request for the same y, asks again,
// so a scroll the view never received cannot leave the reader elsewhere
@MainActor @Test func aRestoreAsksForTheSameYAgainUntilTheViewIsThere() {
    let v = TranscriptViewport()
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    v.open("n", lines: lines)
    v.restore(.anchor(lineID: "l2", offset: 15), lines: lines)
    v.rowFrame("l2", CGRect(x: 0, y: 80, width: 300, height: 40))
    #expect(v.requestedY == 95 && asked.last == 95)
    let count = asked.count
    v.viewport(CGRect(x: 0, y: 700, width: 300, height: 100), contentHeight: 4000) // the view went somewhere else
    #expect(v.requestedY == 95 && asked.count > count && asked.last == 95 && v.pending != nil)
    v.restore(.bottom, lines: lines); #expect(asked.last == .greatestFiniteMagnitude)
}

// spec: recording R34: so does one that waits for a row with no frame, when the rows measured where the view came instead give the
// same estimate again, as rows of one height do
@MainActor @Test func aRestoreAsksForTheSameEstimateAgainUntilTheViewIsThere() {
    let v = TranscriptViewport()
    let lines = (0..<100).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    v.open("n", lines: lines)
    for i in 80..<85 { v.rowFrame("l\(i)", CGRect(x: 0, y: CGFloat(i * 20), width: 300, height: 18)) }
    v.viewport(CGRect(x: 0, y: 1600, width: 300, height: 100), contentHeight: 2000)
    v.restore(.anchor(lineID: "l50", offset: 0), lines: lines)
    #expect(v.requestedY == 1000 && asked.last == 1000)
    v.viewport(CGRect(x: 0, y: 1200, width: 300, height: 100), contentHeight: 2000) // the view came elsewhere
    let count = asked.count
    for i in 60..<65 { v.rowFrame("l\(i)", CGRect(x: 0, y: CGFloat(i * 20), width: 300, height: 18)) } // the same estimate
    #expect(asked.count == count)
    v.viewport(CGRect(x: 0, y: 1200, width: 300, height: 100), contentHeight: 2100)
    #expect(v.requestedY == 1000 && asked.count > count && asked.last == 1000 && v.pending != nil)
}

// spec: recording R34: a row with no frame is never looked for inside a line far taller than the view, where no other row would
// measure and the restore would wait for good: its estimate starts below that line, with or without a measured row after it
@MainActor @Test func aRowBelowATallLineIsEstimatedBelowItsEnd() {
    let v = TranscriptViewport()
    let lines = (0..<100).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for i in 0...10 { v.rowFrame("l\(i)", CGRect(x: 0, y: CGFloat(i * 20), width: 300, height: i == 10 ? 2000 : 18)) }
    #expect(v.estimatedY("l50") == 2980)
    v.rowFrame("l99", CGRect(x: 0, y: 3960, width: 300, height: 18))
    #expect(v.estimatedY("l50") == 2980 && v.estimatedY("l11") == 2200)
}

// spec: recording R34: an estimate past the last line's end, where no row is drawn and none would ever measure, is taken back half way
// to the last row measured, again and again until a row is drawn; that row's measurement then gives the next estimate
@MainActor @Test func aRestoreComesBackFromWhereNoRowIsDrawn() {
    let v = TranscriptViewport()
    let lines = (0..<100).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    v.open("n", lines: lines)
    for i in 60...70 { v.rowFrame("l\(i)", CGRect(x: 0, y: CGFloat(i * 20), width: 300, height: 20)) }
    v.viewport(CGRect(x: 0, y: 1300, width: 300, height: 100), contentHeight: 3000)
    v.restore(.anchor(lineID: "l90", offset: 0), lines: lines)
    #expect(asked.last == 1800)
    v.viewport(CGRect(x: 0, y: 1800, width: 300, height: 100), contentHeight: 3000) // no row there
    #expect(asked.last == 1610 && v.pending != nil)
    v.viewport(CGRect(x: 0, y: 1610, width: 300, height: 100), contentHeight: 3000) // nor there
    #expect(asked.last == 1515)
    v.viewport(CGRect(x: 0, y: 1515, width: 300, height: 100), contentHeight: 3000)
    for i in 71...99 { v.rowFrame("l\(i)", CGRect(x: 0, y: CGFloat(1420 + (i - 71) * 5), width: 300, height: 5)) } // the rest is short: l90 is here
    #expect(v.pending == nil && v.requestedY == nil && asked.last == 1515, "there, once the row measured where the view is")
}

// spec: recording R34 note R26: a restore asked above the content's start, as a find's match in the first lines brought to
// the middle, completes at the top, where the view cannot go further, and the reader's place is kept from there again
@MainActor @Test func aRestoreAboveTheStartCompletesAtTheTop() {
    let v = TranscriptViewport()
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(16 + i * 40), width: 300, height: 40)) }
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 200), contentHeight: 432)
    v.restore(.anchor(lineID: "l1", offset: -100), lines: lines)
    v.rowFrame("l1", CGRect(x: 0, y: 56, width: 300, height: 40)) // re-measured in place: its y, -44, is above the start
    #expect(v.pending == nil && v.requestedY == nil, "at the top already")
    v.viewport(CGRect(x: 0, y: 200, width: 300, height: 200), contentHeight: 432)
    v.restore(.anchor(lineID: "l1", offset: -100), lines: lines)
    v.rowFrame("l1", CGRect(x: 0, y: 56, width: 300, height: 40)) // the row measured again for this restore, before the view moved
    #expect(v.requestedY == -44 && v.pending != nil)
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 200), contentHeight: 432) // the view stops at its start
    #expect(v.pending == nil && v.requestedY == nil)
    v.viewport(CGRect(x: 0, y: 50, width: 300, height: 200), contentHeight: 432)
    #expect(v.anchor == ViewportAnchor(timeMs: 0, offset: 34))
}

// spec: recording R34 note R26 fillers R2: a restore asked below the last place the view can scroll to, as the reader's place in
// a tall last line that hiding filler words made shorter, completes with the view at the content's end, also when its row
// measures there after the view's last geometry, which then never comes; the reader's scroll after it is never asked back
@MainActor @Test func aRestorePastTheEndCompletesWhenItsRowMeasuresThere() {
    let v = TranscriptViewport()
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(16 + i * 40), width: 300, height: i == 9 ? 200 : 40)) }
    v.viewport(CGRect(x: 0, y: 392, width: 300, height: 200), contentHeight: 592) // at the end
    v.restore(.anchor(lineID: "l9", offset: 100), lines: lines) // y 476, past 392, the last y the view can take
    v.rowFrame("l9", CGRect(x: 0, y: 376, width: 300, height: 200)) // re-measured in place, and no geometry after it
    #expect(v.pending != nil && asked == [476], "asked of the scroll view: \(asked)")
    v.landed(asked: 476, at: 392) // which stops at its last place, with no geometry pass as the view does not move
    #expect(v.pending == nil && v.requestedY == nil && asked == [476], "at the end: asked \(asked)")
    v.viewport(CGRect(x: 0, y: 100, width: 300, height: 200), contentHeight: 592) // the reader scrolls up
    #expect(asked == [476] && v.anchor == ViewportAnchor(timeMs: 2000, offset: 4), "the reader's scroll stays: asked \(asked)")
}

// spec: recording R34 fillers R2: an anchor's offset deeper than its row is now, as the reader's line made shorter by hiding its
// filler words, keeps the reader on that row with its end in view, never on a later one
@MainActor @Test func anOffsetDeeperThanItsRowIsHeldAtTheRowsEnd() {
    let v = TranscriptViewport()
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    // l2 is 300 points high, every other row 40.
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(16 + i * 40 + (i > 2 ? 260 : 0)), width: 300, height: i == 2 ? 300 : 40)) }
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 100), contentHeight: 732)
    v.restore(.anchor(lineID: "l2", offset: 500), lines: lines) // 500 points into a row now 300 high
    v.rowFrame("l2", CGRect(x: 0, y: 96, width: 300, height: 300))
    #expect(v.requestedY == 296 && v.pending != nil, "its last 100 points in view, not \(String(describing: v.requestedY))")
    v.viewport(CGRect(x: 0, y: 296, width: 300, height: 100), contentHeight: 732)
    #expect(v.pending == nil && v.firstVisibleID == "l2" && v.anchor == ViewportAnchor(timeMs: 2000, offset: 200))
    // A row shorter than the view is shown whole from its top.
    v.restore(.anchor(lineID: "l5", offset: 500), lines: lines) // 500 points into a row 40 high, at 476
    v.rowFrame("l5", CGRect(x: 0, y: 476, width: 300, height: 40))
    #expect(v.requestedY == 476, "its top, not \(String(describing: v.requestedY))")
}

// spec: recording R34: a restore asked below the place the scroll view stops at, 8 points short of the content's end, completes
// where the scroll view says it stopped, also with no geometry after it as the view does not move; the reader's place is saved
// then, as at any completion
@MainActor @Test func aRestoreCompletesAtTheBottomTheScrollViewStopsAt() {
    let v = TranscriptViewport()
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    v.rowFrame("l9", CGRect(x: 0, y: 945, width: 300, height: 39))
    v.viewport(CGRect(x: 0, y: 892, width: 300, height: 100), contentHeight: 1000) // the scroll view's end, 8 points short
    v.rowFrame("l8", CGRect(x: 0, y: 860, width: 300, height: 39)) // measured with no geometry after it
    v.restore(.anchor(lineID: "l9", offset: 20), lines: lines) // y 965, below 892, the last y the view can take
    v.rowFrame("l9", CGRect(x: 0, y: 945, width: 300, height: 39))
    #expect(v.pending != nil && asked == [965], "asked of the scroll view: \(asked)")
    v.landed(asked: 965, at: 892)
    #expect(v.pending == nil && v.requestedY == nil && asked == [965], "at the bottom: asked \(asked)")
    #expect(v.anchor == ViewportAnchor(timeMs: 8000, offset: 32), "the place saved: \(String(describing: v.anchor))")
}

// spec: recording R34 note R26: a restore ended because it is no longer needed, as a find's match already in view, keeps and
// publishes the place the view is at, as a completed one does; the scroll view's report of a scroll is refused for a restore
// whose row has not measured (the y asked an estimate) and for a y it no longer asks
@MainActor @Test func aRestoreEndedEarlyKeepsThePlaceAndTheScrollViewsReportIsForTheYAskedLast() throws {
    let v = TranscriptViewport()
    var published = 0
    v.settled = { published += 1 }
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for (i, line) in lines.enumerated() where i < 6 { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(16 + i * 40), width: 300, height: 40)) }
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 100), contentHeight: 432)
    v.restore(.anchor(lineID: "l9", offset: 0), lines: lines) // no frame: an estimate asked
    let estimate: CGFloat = try #require(v.requestedY)
    v.landed(asked: estimate, at: 0) // the row has not measured: the report ends nothing
    #expect(v.pending != nil, "not ended by the report of an estimate")
    v.viewport(CGRect(x: 0, y: 96, width: 300, height: 100), contentHeight: 432) // the view moved meanwhile
    v.cancel()
    #expect(v.pending == nil && v.anchor == ViewportAnchor(timeMs: 2000, offset: 0) && published == 1, "kept and published: \(String(describing: v.anchor)), \(published)")
    v.restore(.anchor(lineID: "l1", offset: 0), lines: lines)
    v.rowFrame("l1", CGRect(x: 0, y: 56, width: 300, height: 40)) // y 56 asked
    v.restore(.anchor(lineID: "l4", offset: 0), lines: lines)
    v.rowFrame("l4", CGRect(x: 0, y: 176, width: 300, height: 40)) // y 176 asked now
    v.landed(asked: 56, at: 40) // the report of the scroll asked before
    #expect(v.pending != nil && v.requestedY == 176, "not ended by the report of a y no longer asked")
}

// spec: recording R34: a restore ended where the scroll view stopped, before the geometry pass that reports the view there,
// keeps and publishes the place at the stop, with that place's bottom state and first line; that pass then changes nothing
@MainActor @Test func aRestoreEndedWhereTheScrollViewStoppedKeepsThatPlace() {
    let v = TranscriptViewport()
    var asked: [CGFloat] = [], published: [ViewportAnchor?] = []
    v.scroll = { asked.append($0) }
    v.settled = { published.append(v.anchor) }
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(16 + i * 40), width: 300, height: 40)) }
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 100), contentHeight: 432) // at the top
    v.restore(.anchor(lineID: "l9", offset: 20), lines: lines)
    v.rowFrame("l9", CGRect(x: 0, y: 376, width: 300, height: 40)) // y 396 asked
    let count = asked.count
    v.landed(asked: 396, at: 332) // the scroll view stops at its end, 332, before any geometry pass reports it
    let there = ViewportAnchor(timeMs: 7000, offset: 36)
    #expect(v.pending == nil && v.anchor == there && published == [there], "kept and published: \(String(describing: v.anchor)), \(published)")
    #expect(v.atBottom && v.firstVisibleID == "l7" && v.visible.minY == 332 && v.visible.height == 100)
    v.viewport(CGRect(x: 0, y: 332, width: 300, height: 100), contentHeight: 432) // the geometry pass for the same place
    #expect(v.anchor == there && v.atBottom && asked.count == count && published == [there], "nothing changes: asked \(asked)")
}

// spec: recording R34 note R26: once the scroll of a restore ran, a find's match placed before a geometry pass goes by where it
// stopped; the restore itself ends only at that pass, which asks again when the view is elsewhere, as under bars not known before
@MainActor @Test func aMatchIsPlacedByWhereTheScrollStoppedButOnlyAGeometryPassEndsTheRestore() {
    let v = TranscriptViewport()
    let lines = (0..<20).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 40), width: 300, height: 40)) }
    v.viewport(CGRect(x: 0, y: 600, width: 300, height: 100), contentHeight: 800)
    v.restore(.anchor(lineID: "l5", offset: 0), lines: lines)
    v.rowFrame("l5", CGRect(x: 0, y: 200, width: 300, height: 40))
    #expect(v.requestedY == 200 && v.visible.minY == 600)
    v.landed(asked: 200, at: 200)
    #expect(v.visibleNow == CGRect(x: 0, y: 200, width: 300, height: 100) && v.visible.minY == 600)
    v.rowFrame("l5", CGRect(x: 0, y: 200, width: 300, height: 40)) // measured again before the pass
    v.viewport(v.visible, contentHeight: 810) // the content's new height says nothing of the view's place
    #expect(v.pending != nil && v.visibleNow.minY == 200)
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    v.viewport(CGRect(x: 0, y: 148, width: 300, height: 100), contentHeight: 810) // elsewhere
    #expect(asked == [200] && v.pending != nil && v.visibleNow.minY == 148)
    v.landed(asked: 200, at: 200)
    v.viewport(CGRect(x: 0, y: 200, width: 300, height: 100), contentHeight: 810)
    #expect(v.pending == nil && v.firstVisibleID == "l5" && v.anchor == ViewportAnchor(timeMs: 5000, offset: 0))
}

// spec: recording R34: a row measured in a new layout before the content's new height: the restore is not ended by the old
// height, which put the view at the end, but where the scroll view stops after the layout, the grown content's end
@MainActor @Test func aRestoreEndsWhereTheScrollViewStopsNotByAnOlderContentHeight() {
    let v = TranscriptViewport()
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    v.rowFrame("l9", CGRect(x: 0, y: 945, width: 300, height: 39))
    v.viewport(CGRect(x: 0, y: 900, width: 300, height: 100), contentHeight: 1000) // at the end
    v.restore(.anchor(lineID: "l9", offset: 20), lines: lines)
    v.rowFrame("l9", CGRect(x: 0, y: 1045, width: 300, height: 39)) // the new layout's row, before its content height
    #expect(v.pending != nil && v.requestedY == 1065, "not ended at the old end: \(String(describing: v.requestedY))")
    v.landed(asked: 1065, at: 1000) // the scroll view, after the layout, reaches the grown content's end
    #expect(v.pending == nil && v.requestedY == nil)
}

// spec: recording R34 fillers R2: a row's frame is trusted as a restore's measurement only in the layout it was measured in: a
// line added above it (a live line), a new width or its words edited shorter take it out, so the restore waits for the row's
// new frame instead of ending where the view is, and goes by it, the edited line whole from its top
@MainActor @Test func aFrameIsTrustedOnlyInTheLayoutItWasMeasuredIn() {
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    // l5 is 2000 points high, at 216, every other row 40; the view, 200 high, holds 284 points into it.
    func reading() -> TranscriptViewport {
        let v = TranscriptViewport()
        v.open("n", lines: lines)
        for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(16 + i * 40 + (i > 5 ? 1960 : 0)), width: 300, height: i == 5 ? 2000 : 40)) }
        v.viewport(CGRect(x: 0, y: 500, width: 300, height: 200), contentHeight: 2472)
        return v
    }
    let live = NoteLine(id: "a1", speaker: "me", startMs: 2500, endMs: 2900, text: "a live line")
    let added = Array(lines[..<3]) + [live] + Array(lines[3...])
    var v = reading()
    v.restore(.anchor(lineID: "l5", offset: 284), lines: added)
    #expect(v.pending != nil, "a line added above: not ended on the frame from before it")
    v.rowFrame("l5", CGRect(x: 0, y: 256, width: 300, height: 2000)) // 40 points lower
    #expect(v.requestedY == 540 && v.pending != nil, "by the new frame: \(String(describing: v.requestedY))")
    v = reading()
    v.viewport(CGRect(x: 0, y: 500, width: 250, height: 200), contentHeight: 2472) // a narrower view
    v.restore(.anchor(lineID: "l5", offset: 284), lines: lines)
    #expect(v.pending != nil, "a new width: not ended on the frame from before it")
    v.rowFrame("l5", CGRect(x: 0, y: 216, width: 250, height: 2400))
    #expect(v.pending == nil && v.requestedY == nil, "by the new frame, where the view is")
    v = reading()
    var edited = lines
    edited[5] = NoteLine(id: "l5", speaker: "me", startMs: 5000, endMs: 5900, text: "one short line now")
    v.restore(.anchor(lineID: "l5", offset: 284), lines: edited) // the place read from the frame before the edit, where the view is
    #expect(v.pending != nil, "its words edited: not ended on the frame from before the edit")
    v.rowFrame("l5", CGRect(x: 0, y: 216, width: 300, height: 40))
    #expect(v.requestedY == 216 && v.pending != nil, "the edited line whole from its top: \(String(describing: v.requestedY))")
}

// spec: recording R34 fillers R2: after a new layout, a row holding the whole view, as a line far taller than the view once filler
// words are hidden, which the lazy stack may not measure again until the view moves: every restore until the layout is replaced
// takes the frame that layout gave it as its own measurement, so two restores in turn both complete with no further
// measurement. After the switch, a row that does not hold the view is reached by estimate as before.
@MainActor @Test func everyRestoreGoesByTheFrameOfARowHoldingTheView() {
    let v = TranscriptViewport()
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    // l5 is 2000 points high, every other row 40.
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(16 + i * 40 + (i > 5 ? 1960 : 0)), width: 300, height: i == 5 ? 2000 : 40)) }
    v.viewport(CGRect(x: 0, y: 500, width: 300, height: 200), contentHeight: 2472)
    v.relaidOut()
    v.rowFrame("l5", CGRect(x: 0, y: 216, width: 300, height: 1000)) // the new layout's frame, holding the view
    v.restore(.anchor(lineID: "l5", offset: 284), lines: lines, relaid: true) // the switch's restore: y 500, where the view is
    #expect(v.pending == nil && v.requestedY == nil && asked.isEmpty, "the switch's restore: asked \(asked)")
    v.restore(.anchor(lineID: "l5", offset: 384), lines: lines) // another, as a live update's, with no measurement after it
    #expect(v.requestedY == 600 && v.pending != nil, "asked from the row's frame: \(String(describing: v.requestedY))")
    v.viewport(CGRect(x: 0, y: 600, width: 300, height: 200), contentHeight: 1512)
    #expect(v.pending == nil && v.requestedY == nil, "and completed where the view arrives")
    v.restore(.anchor(lineID: "l5", offset: 384), lines: lines) // and again, already there
    #expect(v.pending == nil && v.requestedY == nil)
    v.relaidOut()
    v.rowFrame("l4", CGRect(x: 0, y: 176, width: 300, height: 40)) // a row of the new layout that does not hold the view
    v.restore(.anchor(lineID: "l4", offset: 0), lines: lines, relaid: true)
    #expect(v.frames.isEmpty && v.pending != nil && v.requestedY == v.estimatedY("l4"), "the new layout's other frames dropped: by estimate")
}

// spec: recording R34 note R26: the lazy stack lays out again by estimate the rows it does not show, so a row's frame from
// before a restore can be stale: a row measured in the restore drops the older frames out of order with it, and the row the
// restore waits for, its frame dropped, is reached by an estimate between the measured rows on either side of it
@MainActor @Test func aRestoreGoesByTheRowsMeasuredInItNotByOlderFramesOutOfOrderWithThem() {
    let v = TranscriptViewport()
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 50), width: 300, height: 40)) }
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 100), contentHeight: 500)
    v.restore(.anchor(lineID: "l8", offset: 0), lines: lines)
    #expect(v.requestedY == 400 && v.pending != nil) // the row's last known y
    // There, the rows laid out 200 points lower than before: l2 where l6 was, l3 where l7 was, l4 where l8 was.
    v.rowFrame("l2", CGRect(x: 0, y: 300, width: 300, height: 40))
    v.rowFrame("l3", CGRect(x: 0, y: 350, width: 300, height: 40))
    #expect(v.frames["l5"] == nil && v.frames["l6"] == nil && v.frames["l7"] == nil && v.frames["l8"] != nil && v.requestedY == 400)
    v.rowFrame("l4", CGRect(x: 0, y: 400, width: 300, height: 40))
    // Its share of the space between l4's end and l9's frame, still in order with every row measured.
    #expect(v.frames["l8"] == nil && v.frames["l0"] != nil && v.frames["l9"] != nil && v.requestedY == 447.5 && v.pending != nil)
    v.rowFrame("l8", CGRect(x: 0, y: 600, width: 300, height: 40))
    #expect(v.requestedY == 600 && v.pending != nil)
    v.viewport(CGRect(x: 0, y: 600, width: 300, height: 100), contentHeight: 700)
    #expect(v.pending == nil && v.requestedY == nil)
}

// spec: recording R34: a restore that completes where the view already is, while a y it asked for meanwhile, as an estimate,
// may still be on its way to the view, asks for its own y last, so that scroll never ends the view
@MainActor @Test func aRestoreCompletedWhereTheViewIsAsksForItsYLast() {
    let v = TranscriptViewport()
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 50), width: 300, height: 40)) }
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 100), contentHeight: 500)
    v.restore(.anchor(lineID: "l8", offset: 0), lines: lines) // its last known y, 400
    v.viewport(CGRect(x: 0, y: 400, width: 300, height: 100), contentHeight: 500) // the view there, the row not measured again yet
    v.rowFrame("l3", CGRect(x: 0, y: 400, width: 300, height: 40)) // a row reported where it only passes through: an estimate asked
    v.rowFrame("l8", CGRect(x: 0, y: 400, width: 300, height: 40)) // then the row, where the view is
    #expect(v.pending == nil && v.requestedY == nil && asked.last == 400, "asked \(asked)")
}

// spec: recording R34: two scrolls run before the next geometry pass: the second's stop, short of a y past the content's end,
// is told where the clip stops, the view's place kept in step with the first scroll, not the place before it
@MainActor @Test func twoScrollsBeforeTheNextGeometryReportWhereTheClipStops() async {
    let view = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    view.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 2000))
    let scroller = TranscriptView.Scroller()
    var landed: [[CGFloat]] = []
    scroller.view = view; scroller.landed = { landed.append([$0, $1]) }
    scroller.seen(0)
    scroller.request(800)
    await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } // after the queued scroll
    scroller.request(1990)
    await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    let end = 2000 - view.contentView.bounds.height
    #expect(view.contentView.bounds.minY == end && landed == [[800, 800], [1990, end]], "stopped at \(view.contentView.bounds.minY), told \(landed)")
}

// spec: recording R34 note R26: a scroll asked, then superseded by another before it ran, does nothing, so the view goes to the
// newest y only; a restore ended before its scroll ran leaves that scroll doing nothing too
@MainActor @Test func aSupersededScrollDoesNothing() async {
    final class Clip: NSClipView {
        var went: [CGFloat] = []
        override func scroll(to point: NSPoint) { went.append(point.y); super.scroll(to: point) }
    }
    let view = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 100)), clip = Clip()
    view.contentView = clip
    view.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 2000))
    let scroller = TranscriptView.Scroller(), viewport = TranscriptViewport()
    scroller.view = view; viewport.scroll = scroller.request; viewport.dropScrolls = scroller.cancel
    clip.went = []
    scroller.request(500); scroller.request(800)
    await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } // after the queued scrolls
    #expect(clip.went == [800], "went \(clip.went)")
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    viewport.open("n", lines: lines)
    viewport.restore(.anchor(lineID: "l8", offset: 0), lines: lines) // no frame: a scroll asked by estimate
    viewport.cancel()
    await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    #expect(clip.went == [800] && viewport.pending == nil && viewport.requestedY == nil, "went \(clip.went)")
}

// spec: recording R34: the lazy stack can report a new row first where it only passes through, then where it is: the
// restore follows the anchored row's newest measurement
@MainActor @Test func aRestoreFollowsTheAnchoredRowsNewestMeasurement() {
    let v = TranscriptViewport()
    let lines = (0..<10).map { NoteLine(id: "f\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    v.restore(.anchor(lineID: "f2", offset: 15), lines: lines)
    v.rowFrame("f2", CGRect(x: 0, y: 3101.5, width: 300, height: 31)) // created at the end of the old content first
    v.rowFrame("f2", CGRect(x: 0, y: 94, width: 300, height: 31)) // then placed
    #expect(v.requestedY == 109 && v.pending != nil)
}

// spec: recording R34: a row still holding a taller measurement from a narrower layout never takes the top edge from
// the row really there
@MainActor @Test func theAnchorIsTheRowAtTheTopEdgeEvenWithAStaleTallerRowAbove() {
    let v = TranscriptViewport()
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    v.rowFrame("l0", CGRect(x: 0, y: 16, width: 300, height: 359)) // measured while the inspector was still narrow
    v.rowFrame("l1", CGRect(x: 0, y: 55, width: 300, height: 31)); v.rowFrame("l2", CGRect(x: 0, y: 94, width: 300, height: 31))
    v.viewport(CGRect(x: 0, y: 109, width: 300, height: 700), contentHeight: 3000)
    #expect(v.firstVisibleID == "l2" && v.anchor == ViewportAnchor(timeMs: 2000, offset: 15))
}

// spec: recording R34: after Jump to live, content that grows below the reader, as a long transcript's rows replace
// their estimated heights, is followed; the reader scrolling up ends it
@MainActor @Test func theBottomIsFollowedAsTheContentGrowsUntilTheReaderScrollsUp() {
    let v = TranscriptViewport()
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 100), contentHeight: 1000)
    v.restore(.bottom, lines: lines)
    v.viewport(CGRect(x: 0, y: 900, width: 300, height: 100), contentHeight: 1000)
    #expect(v.atBottom)
    asked.removeAll()
    v.viewport(CGRect(x: 0, y: 900, width: 300, height: 100), contentHeight: 1008) // the rows near the end measured taller
    #expect(asked == [.greatestFiniteMagnitude])
    v.viewport(CGRect(x: 0, y: 908, width: 300, height: 100), contentHeight: 1008)
    asked.removeAll()
    v.viewport(CGRect(x: 0, y: 500, width: 300, height: 100), contentHeight: 1008) // the reader scrolled up
    v.viewport(CGRect(x: 0, y: 500, width: 300, height: 100), contentHeight: 1100)
    #expect(asked.isEmpty && !v.atBottom)
}

// spec: recording R34: removing Jump to live makes the viewport taller, moving its top up without the reader
// scrolling. Follow the bottom through that layout, and through a late measurement of the last row.
@MainActor @Test func removingJumpToLiveKeepsTheBottomUntilTheReaderScrolls() {
    let v = TranscriptViewport()
    var asked: [CGFloat] = []
    v.scroll = { asked.append($0) }
    let lines = [NoteLine(id: "last", speaker: "me", startMs: 0, endMs: 1, text: "last")]
    v.open("n", lines: lines)
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 100), contentHeight: 1000)
    v.restore(.bottom, lines: lines)
    v.viewport(CGRect(x: 0, y: 900, width: 300, height: 100), contentHeight: 1000)
    v.viewport(CGRect(x: 0, y: 862, width: 300, height: 138), contentHeight: 1000)
    asked.removeAll()
    v.viewport(v.visible, contentHeight: 1038)
    #expect(v.requestedBottom && !v.atBottom && asked == [.greatestFiniteMagnitude])
    // While the new end is in flight another live line must still follow it. Putting Jump back now
    // would shorten the clip and ask SwiftUI for another pass at the same geometry.
    #expect(v.followsLive)
    v.rowFrame("last", CGRect(x: 0, y: 980, width: 300, height: 18))
    #expect(v.atBottom)
    v.viewport(CGRect(x: 0, y: 820, width: 300, height: 138), contentHeight: 1038)
    #expect(!v.requestedBottom && !v.atBottom && !v.followsLive)
}

// spec: recording R34: the content's height is its newest measurement, so a row frame left over from an estimated
// layout below the real end never keeps the view from being at the bottom
@MainActor @Test func aStaleRowBelowTheEndNeverKeepsTheViewFromTheBottom() {
    let v = TranscriptViewport()
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    v.rowFrame("l9", CGRect(x: 0, y: 968, width: 300, height: 40)) // measured where the stack first estimated it
    v.viewport(CGRect(x: 0, y: 0, width: 300, height: 100), contentHeight: 1000) // the content measured
    v.viewport(CGRect(x: 0, y: 900, width: 300, height: 100), contentHeight: v.contentHeight) // a scroll, as the view reports it
    #expect(v.contentHeight == 1000 && v.atBottom)
}

// spec: recording R34: the view is at the bottom once the last line is in full view, also when the scroll view stops a
// few points before the content's measured end, as a long lazy transcript's does
@MainActor @Test func theLastLineInFullViewIsTheBottom() {
    let v = TranscriptViewport()
    let lines = (0..<10).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    v.rowFrame("l9", CGRect(x: 0, y: 945, width: 300, height: 39))
    v.viewport(CGRect(x: 0, y: 892, width: 300, height: 100), contentHeight: 1000) // the scroll view's end, 8 points short
    #expect(v.atBottom)
    v.viewport(CGRect(x: 0, y: 860, width: 300, height: 100), contentHeight: 1000)
    #expect(!v.atBottom)
}

// spec: recording R34: returning to a long transcript reaches the kept place through a lazy stack that measures only
// the rows near where the view is; no frame is supplied by hand
@MainActor @Test func returningToALongTranscriptReachesTheKeptPlaceThroughTheLazyRows() {
    let v = TranscriptViewport(), count = 1000, spacing: CGFloat = 8, height: CGFloat = 300
    let lines = (0..<count).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    let heights = (0..<count).map { CGFloat(30 + ($0 % 3) * 20) }
    var tops: [CGFloat] = [], top: CGFloat = 0
    for h in heights { tops.append(top); top += h + spacing }
    let total = top - spacing
    /// What the view does at `y`: the lazy stack creates and measures the rows near the visible rect, then the scroll
    /// geometry reaches TranscriptView, which acknowledges a requested y it arrived at.
    var target: CGFloat?
    func show(_ y: CGFloat) {
        let rect = CGRect(x: 0, y: y, width: 300, height: height)
        for i in 0..<count where tops[i] < rect.maxY + 100 && tops[i] + heights[i] > rect.minY - 100 {
            v.rowFrame(lines[i].id, CGRect(x: 0, y: tops[i], width: 300, height: heights[i]))
        }
        if let t = target, abs(y - t) <= 1 { v.applied(at: y); target = nil }
        v.viewport(rect, contentHeight: total)
    }
    v.open("n", lines: lines)
    show(tops[700] + 12)
    let kept = ViewportAnchor(timeMs: 700_000, offset: 12)
    #expect(v.anchor == kept)
    v.open("other", lines: []); v.open("n", lines: lines)
    #expect(v.pending == .anchor(lineID: "l700", offset: 12))
    // TranscriptView scrolls to every new requested y; the restore must arrive within a few layouts.
    var y: CGFloat = 0, asked: CGFloat?, passes = 0
    while v.pending != nil, passes < 30 {
        passes += 1
        if v.requestedY != asked { asked = v.requestedY; if let r = asked { target = r; y = min(max(0, r), total - height) } }
        show(y)
    }
    #expect(v.pending == nil && v.anchor == kept && abs(y - (tops[700] + 12)) <= 1 && passes < 10, "\(passes) passes, at \(y)")
}

// spec: recording R34 fillers R2: a restore anchored on a line the transcript no longer shows moves to the next line shown, else
// the one before, at its top; a line still shown, the bottom and none stay as they are, and a line gone altogether is none
@MainActor @Test func aRestoreOnAHiddenLineMovesToTheNearestShownLine() {
    let all = (0..<5).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 500), text: "Line \($0)") }
    let shown = all.filter { $0.id != "l2" && $0.id != "l4" }
    #expect(shownFollow(.anchor(lineID: "l2", offset: 12), shown: shown, all: all) == .anchor(lineID: "l3", offset: 0))
    #expect(shownFollow(.anchor(lineID: "l4", offset: 12), shown: shown, all: all) == .anchor(lineID: "l3", offset: 0))
    #expect(shownFollow(.anchor(lineID: "l1", offset: 12), shown: shown, all: all) == .anchor(lineID: "l1", offset: 12))
    #expect(shownFollow(.anchor(lineID: "gone", offset: 12), shown: shown, all: all) == FollowAction.none)
    #expect(shownFollow(.bottom, shown: shown, all: all) == .bottom && shownFollow(.none, shown: [], all: all) == FollowAction.none)
}

// spec: recording R34 insights R2: the reader's place is measured in the part of the transcript no bar covers, as Speaker
// insights' over its top
@MainActor @Test func theReadersViewportStartsBelowTheBarsOverTheTranscript() {
    #expect(unobscured(CGRect(x: 0, y: -40, width: 300, height: 500), top: 120) == CGRect(x: 0, y: 80, width: 300, height: 380))
    #expect(unobscured(CGRect(x: 0, y: 10, width: 300, height: 100), top: 140) == CGRect(x: 0, y: 150, width: 300, height: 0))
}

// spec: note R4 R11: export waits for the My notes save; typing then exporting at once exports the new text
@MainActor @Test(.timeLimit(.minutes(1))) func exportAfterTypingWaitsForTheSaveAndExportsTheNewText() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready)
    let saver = NoteSaver(store: store, delayMs: 60_000) // no autosave delay elapses in this test
    saver.typed(id: note.header.id, text: "latest text")
    guard case .ready(let saved, _) = await prepareExport(note, saver: saver, store: store) else { Issue.record("not ready"); return }
    #expect(saved.body.myNotes == "latest text" && !saver.hasPending)
    let target = dir.root.appending(path: "out.md")
    try await exportMarkdown(ExportSnapshot(saved), to: target)
    #expect(try String(contentsOf: target, encoding: .utf8).contains("## \(S.exportMyNotes())\n\nlatest text\n"))
}

// spec: note R4 R11: a failed My notes save stops the export; nothing is written
@MainActor @Test(.timeLimit(.minutes(1))) func exportStopsWhenTheMyNotesSaveFails() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready)
    let saver = NoteSaver(store: store, delayMs: 60_000)
    let folder = try store.folder(note.header.id)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
    saver.typed(id: note.header.id, text: "unsaved")
    guard case .failed(let message) = await prepareExport(note, saver: saver, store: store) else { Issue.record("exported"); return }
    #expect(message == S.noteExportUnsaved() && saver.hasPending && saver.failed.contains(note.header.id))
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.root.path).filter { $0.hasSuffix(".md") }.isEmpty)
}

// spec: note R4 R9
@MainActor @Test(.timeLimit(.minutes(1))) func exportWritesASnapshotThroughATempAndReportsAFailedOverwrite() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 75000, title: "Release planning", startLocal: "2025-11-02 11:00", status: .ready)
    note.header.endMs = 75000 + 63 * 60000 - 20000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 75000, endMs: 76000, text: "Thanks ")]
    note.body.myNotes = "\n  Ship Friday \n\nAsk about beta  \n"
    try await store.save(note)
    let before = try Data(contentsOf: store.folder(note.header.id).appending(path: "note.json"))
    let target = dir.root.appending(path: exportFileName(note.header.title, fallback: S.exportDefaultName()))
    try await exportMarkdown(ExportSnapshot(note), to: target)
    #expect(target.lastPathComponent == "Release planning.md")
    let expected = "# Release planning\n\n_2025-11-02 11:00 · 63 \(S.exportMinutes())_\n\n_Me_\n\n## \(S.exportMyNotes())\n\n  Ship Friday\n\nAsk about beta\n\n## \(S.exportTranscript())\n\n**Me** (1:15): Thanks\n"
    #expect(try String(contentsOf: target, encoding: .utf8) == expected)
    #expect(try Data(contentsOf: store.folder(note.header.id).appending(path: "note.json")) == before)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.root.path).filter { $0.hasSuffix(".tmp") }.isEmpty)
    let locked = dir.root.appending(path: "locked", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
    await #expect(throws: (any Error).self) { try await exportMarkdown(ExportSnapshot(note), to: locked.appending(path: "x.md")) }
    #expect(try String(contentsOf: target, encoding: .utf8).hasPrefix("# Release planning"))
}

// spec: summary R17 marks R3: the export holds the saved summary after My notes and before Highlights, its headings moved
// under the section's own
@MainActor @Test(.timeLimit(.minutes(1))) func theExportHoldsTheSummaryBeforeHighlights() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    let id = try await readySummaryNote(runtime, myNotes: "Ship it")
    let note = try await store.load(id)
    let answer = SummaryAnswer(text: "# Points\n\n- [x] Ship on Friday (0:00)", template: "general", preset: "apple", model: "", createdMs: 1)
    _ = try await store.saveAnswer(id, slot: .summary, answer: answer, readWith: note, people: [], agenda: nil, limits: MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000), edits: 0, gate: EditGate())
    let marks = [Mark(line: "l0", startMs: 0, comment: nil)]
    guard case .ready(let saved, let summary) = await prepareExport(note, saver: runtime.saver, store: store) else { Issue.record("not ready"); return }
    #expect(summary == answer.text)
    let target = dir.root.appending(path: "out.md")
    try await exportMarkdown(ExportSnapshot(saved, marks: marks, summary: summary), to: target)
    let text = try String(contentsOf: target, encoding: .utf8)
    let section = "## \(S.exportMyNotes())\n\nShip it\n\n## \(S.exportSummaryMac())\n\n### Points\n\n- [x] Ship on Friday (0:00)\n\n## \(S.exportHighlights())\n"
    #expect(text.contains(section))
}

// spec: summary R17: a summary file that can be neither read nor set aside stops the export with why; one a newer Delia wrote
// exports as none
@MainActor @Test(.timeLimit(.minutes(1))) func anUnreadableSummaryStopsTheExport() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    let id = try await readySummaryNote(runtime), note = try await store.load(id)
    let file = try store.folder(id).appending(path: "summary.json")
    try Data(#"{"version": 3, "summary": null, "followUps": {}}"#.utf8).write(to: file)
    guard case .ready(_, let summary) = await prepareExport(note, saver: runtime.saver, store: store) else { Issue.record("not ready"); return }
    #expect(summary == nil)
    try Data(#"{"version": 1, "summary": 3"#.utf8).write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    guard case .failed(let message) = await prepareExport(note, saver: runtime.saver, store: store) else { Issue.record("exported"); return }
    #expect(message == S.noteExportFailed())
}

// spec: fillers R2: while Hide filler words is on, the export takes each line without its filler words and leaves out a line of
// nothing else; the note keeps every word
@MainActor @Test(.timeLimit(.minutes(1))) func exportLeavesOutFillerWordsWhileTheSwitchIsOn() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 0, title: "Call", startLocal: "2026-11-17 09:00", status: .ready)
    note.header.endMs = 60000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1000, text: "Um, we ship on Friday."),
                       NoteLine(id: "l2", speaker: "me", startMs: 2000, endMs: 3000, text: "Uh...")]
    try await store.save(note)
    let target = dir.root.appending(path: "out.md")
    #expect(runtime.appSettings.value.hideFillers)
    try await exportMarkdown(ExportSnapshot(note, fillers: runtime.fillerWords), to: target)
    let hidden = try String(contentsOf: target, encoding: .utf8)
    #expect(hidden.hasSuffix("## \(S.exportTranscript())\n\n**Me** (0:00): We ship on Friday.\n"))
    try await exportMarkdown(ExportSnapshot(note, fillers: nil), to: target)
    #expect(try String(contentsOf: target, encoding: .utf8).contains("**Me** (0:00): Um, we ship on Friday.\n\n**Me** (0:02): Uh...\n"))
    #expect(try await store.load(note.header.id).body.lines == note.body.lines)
}

// spec: note R11 R16 recording R34: the app's composition publishes every My notes save to the list, keeps the
// recording note for live visibility, and shows a live warning on the recording until a newer live line arrives
@MainActor @Test(.timeLimit(.minutes(1))) func compositionPublishesMyNotesSavesLiveWarningsAndTheRecordingNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir)
    #expect(runtime.timings.uiAutosaveMs > 0)
    guard let draft = await runtime.library.newNote() else { Issue.record("no draft"); return }
    runtime.saver.typed(id: draft.header.id, text: "typed")
    await runtime.saver.flush()
    #expect(runtime.library.selected?.body.myNotes == "typed") // published, so the list and the page are never stale
    var recording = draft
    recording.header.status = .recording
    recording.header.liveSequence = 1
    recording.body.lines = [NoteLine(id: "live-microphone-0", speaker: "me", startMs: 0, endMs: 1, text: "hello")]
    runtime.recording.noteChanged(recording) // the controller's publication, as composed
    #expect(runtime.liveVisibility.recordingNoteID == draft.header.id && runtime.feed.summary?.liveWarning == nil)
    runtime.transcription.coordinator.liveWarning("live-save-failed")
    #expect(runtime.feed.summary?.liveWarning == "live-save-failed")
    recording.body.myNotes = "more"
    runtime.recording.noteChanged(recording) // a save that is not a live publication: the warning stays
    #expect(runtime.feed.summary?.liveWarning == "live-save-failed")
    // A newer live publication repeating the same words: live lines are saved again, so the warning is over.
    recording.header.liveSequence = 3
    recording.body.lines = [NoteLine(id: "live-microphone-1", speaker: "me", startMs: 2, endMs: 3, text: "hello")]
    runtime.recording.noteChanged(recording)
    #expect(runtime.feed.summary?.liveWarning == nil && runtime.feed.summary?.newestLine == "hello")
    runtime.recording.didBecomeIdle?()
    #expect(runtime.liveVisibility.recordingNoteID == nil && runtime.feed.summary == nil)
}

// spec: note R16: the cursor mark of a new draft is taken once, by that note's editor
@MainActor @Test(.timeLimit(.minutes(1))) func theNewDraftsCursorMarkIsTakenOnceByItsOwnEditor() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    guard let draft = await library.newNote() else { Issue.record("no draft"); return }
    #expect(!library.takeFocus("other") && library.focusMyNotes == draft.header.id)
    #expect(library.takeFocus(draft.header.id) && library.focusMyNotes == nil)
    #expect(!library.takeFocus(draft.header.id))
}

// spec: recording R2 R35: the runner numbers only the sources the note recorded, the microphone first, so the progress
// names the source at that number: a recording of the computer's sound alone never says the microphone
@MainActor @Test func theProgressNamesTheRecordedSourceBeingTranscribed() {
    let token = RunToken(id: "1", generation: "g", languageRevision: 0)
    func line(_ source: Int, _ recorded: [CaptureSource]) -> String {
        progressText(RunProgress(token: token, sequence: 1, stage: .transcribing(source, 0), completed: 1, total: 2), recorded: recorded)
    }
    #expect(line(0, [.system]) == S.notesStageSystem("1", "2"))
    #expect(line(0, [.system, .microphone]) == S.notesStageMicrophone("1", "2"), "in the runner's order, not the order they joined")
    #expect(line(1, [.system, .microphone]) == S.notesStageSystem("1", "2"))
    #expect(line(0, [.microphone]) == S.notesStageMicrophone("1", "2"))
    #expect(progressText(nil, recorded: [.system]) == S.notesStatusProcessing())
}

/// A note's header for the progress rules (note R24): `status`, recording the computer's sound alone.
private func progressHeader(_ id: String, _ status: NoteStatus = .processing) -> NoteHeader {
    var header = NoteHeader(id: id, title: "Call " + id, startMs: 1, startLocal: "2026-11-06 09:00")
    header.status = status; header.recorded = [.system]; header.endMs = 60_000
    return header
}
private func report(_ id: String, _ stage: PipelineStage, _ completed: Int = 0, _ total: Int = 0) -> RunProgress {
    RunProgress(token: RunToken(id: id, generation: "g", languageRevision: 0), sequence: 1, stage: stage, completed: completed, total: total)
}

// spec: note R24: the runner's last report is a note's only while that note is transcribed and does not wait for its engine,
// so another note's, or one kept from a run that ended, shows nowhere
@MainActor @Test func theRunnersReportIsTheNotesOnlyWhileItIsTranscribed() {
    let last = report("1", .saving)
    #expect(runningProgress(progressHeader("1"), last, waiting: [], call: false) == last)
    #expect(runningProgress(progressHeader("2"), last, waiting: [], call: false) == nil)
    #expect(runningProgress(progressHeader("1", .ready), last, waiting: [], call: false) == nil)
    #expect(runningProgress(progressHeader("1"), last, waiting: ["1"], call: false) == nil)
    #expect(runningProgress(progressHeader("1"), nil, waiting: [], call: false) == nil)
}

// spec: note R24: the bar tracks source parts or samples processed for speaker labels, only when measured.
@MainActor @Test func theBarCountsTheSourceAndSpeakerProgressAndStandsStillOtherwise() {
    let counting = progressBar(report("1", .transcribing(0, 2), 3, 12))
    #expect(counting.value == 3 && counting.total == 12 && !counting.still)
    let voices = progressBar(report("1", .diarizing, 16000, 48000))
    #expect(voices.value == 16000 && voices.total == 48000 && !voices.still)
    #expect(progressBar(report("1", .diarizing)).still)
    for stage in [PipelineStage.preparing, .saving] {
        let still = progressBar(report("1", stage, 5, 10))
        #expect(still.value == 1 && still.total == 1 && still.still, "\(stage)")
    }
    #expect(progressBar(report("1", .transcribing(0, 0), 0, 0)).still, "a source with no parts counts nothing")
}

// spec: note R24: a row says the stage with no count where it would say its status, and its status before the first stage,
// while the note waits for its engine, and for every other note
@MainActor @Test func aRowSaysTheStageWithNoCount() {
    let header = progressHeader("1")
    #expect(rowStatus(header, recording: nil, running: report("1", .transcribing(0, 0), 1, 2)) == S.notesStageSystemShort())
    var both = header; both.recorded = [.microphone, .system]
    #expect(rowStatus(both, recording: nil, running: report("1", .transcribing(0, 0), 1, 2)) == S.notesStageMicrophoneShort())
    #expect(rowStatus(header, recording: nil, running: report("1", .diarizing, 1, 2)) == S.notesStageSpeakers())
    #expect(rowStatus(header, recording: nil, running: report("1", .saving)) == S.notesStageSaving())
    #expect(rowStatus(header, recording: nil, running: report("1", .preparing)) == S.notesStatusWriting())
    #expect(rowStatus(header, recording: nil, running: nil) == S.notesStatusWriting())
    #expect(rowStatus(progressHeader("2", .ready), recording: nil, running: nil) == S.notesStatusReady())
}

// spec: note R7: a row says its start, then its call's length, the export's count of minutes, in hours from an hour on, then
// its status or stage; a note that still says Recording, its end written after Stop or not, and a draft say no length
@MainActor @Test func aRowSaysItsStartThenItsLengthThenItsStatus() {
    var ready = progressHeader("1", .ready)
    let start = startShown(ready.startLocal, day: false), status = S.notesStatusReady()
    ready.endMs = ready.startMs + 42 * 60_000
    #expect(rowLine(ready, day: false, recording: nil, running: nil) == start + " · " + S.notesLengthMinutes("42") + " · " + status)
    ready.endMs = ready.startMs + 29 * 60_000 + 31_000 // half a minute counts up, as the export counts
    #expect(rowLine(ready, day: false, recording: nil, running: nil) == start + " · " + S.notesLengthMinutes("30") + " · " + status)
    ready.endMs = ready.startMs + 65 * 60_000
    #expect(rowLine(ready, day: true, recording: nil, running: nil)
            == startShown(ready.startLocal) + " · " + S.notesLengthHours("1", "5") + " · " + status)
    let processing = progressHeader("2") // a minute long, transcribed now
    #expect(rowLine(processing, day: false, recording: nil, running: report("2", .transcribing(0, 0), 1, 2))
            == start + " · " + S.notesLengthMinutes("1") + " · " + S.notesStageSystemShort())
    var recording = progressHeader("3", .recording); recording.endMs = nil // its sources open, no end yet
    #expect(rowLine(recording, day: false, recording: "3", running: nil) == start + " · " + S.notesStatusRecording())
    recording.endMs = recording.startMs + 5 * 60_000 // after Stop, before the save that ends the recording
    #expect(rowLine(recording, day: false, recording: "3", running: nil) == start + " · " + S.notesStatusRecording())
    #expect(rowLine(recording, day: false, recording: nil, running: nil) == start + " · " + S.notesStatusWaiting())
    var draft = NoteHeader(id: "4", title: "Call 4", startMs: 1, startLocal: "2026-11-06 09:00")
    draft.status = .ready // never recorded
    #expect(draft.isDraft && rowLine(draft, day: false, recording: nil, running: nil) == start + " · " + S.notesStatusDraft())
}

// spec: note R7 R24: the line under the note page's title says the start, then the call's length as its row does, then its
// status: a recording, its end written after Stop or not, and a draft say no length, and a note paused during the call says no
// status, as its progress line says it
@MainActor @Test func theNotePageSaysItsStartThenItsLengthThenItsStatus() {
    var ready = progressHeader("1", .ready)
    let start = startShown(ready.startLocal)
    ready.endMs = ready.startMs + 65 * 60_000
    #expect(pageLine(ready, recording: nil, paused: false) == start + " · " + S.notesLengthHours("1", "5") + " · " + S.notesStatusReady())
    var recording = progressHeader("3", .recording); recording.endMs = nil
    #expect(pageLine(recording, recording: "3", paused: false) == start + " · " + S.notesStatusRecording())
    recording.endMs = recording.startMs + 5 * 60_000 // after Stop, before the save that ends the recording
    #expect(pageLine(recording, recording: "3", paused: false) == start + " · " + S.notesStatusRecording())
    var draft = NoteHeader(id: "4", title: "Call 4", startMs: 1, startLocal: "2026-11-06 09:00")
    draft.status = .ready // never recorded
    #expect(draft.isDraft && pageLine(draft, recording: nil, paused: false) == start + " · " + S.notesStatusDraft())
    let processing = progressHeader("2") // a minute long
    #expect(pageLine(processing, recording: nil, paused: true) == start + " · " + S.notesLengthMinutes("1"))
    #expect(pageLine(processing, recording: nil, paused: false) == start + " · " + S.notesLengthMinutes("1") + " · " + S.notesStatusWriting())
}

// spec: note R24: the sidebar's line names the note transcribed now, else the first processing note listed, by its stage or
// status, and how many more wait; none while no note is processing
@MainActor @Test func theSidebarLineNamesTheNoteTranscribedAndHowManyWait() {
    let rows = [progressHeader("3", .ready), progressHeader("2"), progressHeader("1")].map { ListedNote(header: $0, audioKept: false) }
    let now = activity(rows, last: report("1", .saving), waiting: [], call: false)
    #expect(now?.note.id == "1" && now?.text == S.notesActivityQueued(S.notesStageSaving(), "1"))
    let first = activity(rows, last: report("1", .saving), waiting: ["1"], call: false)
    #expect(first?.note.id == "2" && first?.text == S.notesActivityQueued(S.notesStatusWriting(), "1"))
    let alone = activity(Array(rows.prefix(2)), last: nil, waiting: [], call: false)
    #expect(alone?.note.id == "2" && alone?.text == S.notesStatusWriting())
    #expect(activity(Array(rows.prefix(1)), last: report("3", .saving), waiting: [], call: false) == nil)
}

// spec: recording R45 note R24: the call, a recording or one detection sees, holds the queue, and the run it stopped reports
// nothing more, so its last report shows nowhere meanwhile: a note being transcribed that does not wait for its engine says it
// is paused during the call, on its page over a still bar, on its row and on the sidebar's line, in the catalog's words, English
// and Russian among them; one that waits for its engine, and every other note, says what it says otherwise
@MainActor @Test func aNoteBeingTranscribedSaysItIsPausedDuringTheCall() throws {
    let header = progressHeader("1"), last = report("1", .transcribing(0, 0), 1, 2), paused = S.notesStagePaused()
    #expect(runningProgress(header, last, waiting: [], call: true) == nil)
    #expect(pausedForCall(header, waiting: [], call: true))
    #expect(!pausedForCall(header, waiting: ["1"], call: true) && !pausedForCall(header, waiting: [], call: false))
    #expect(!pausedForCall(progressHeader("2", .ready), waiting: [], call: true))
    let start = startShown(header.startLocal, day: false)
    #expect(rowLine(header, day: false, recording: nil, running: nil, paused: true) == start + " · " + S.notesLengthMinutes("1") + " · " + paused)
    let rows = [progressHeader("2"), header].map { ListedNote(header: $0, audioKept: false) }
    #expect(activity(Array(rows.suffix(1)), last: last, waiting: [], call: true)?.text == paused)
    #expect(activity(rows, last: last, waiting: [], call: true)?.text == S.notesActivityQueued(paused, "1"))
    #expect(activity(Array(rows.suffix(1)), last: last, waiting: ["1"], call: true)?.text == S.notesStatusWriting())
    #expect(progressText(nil, recorded: header.recorded, paused: true) == paused && progressBar(nil).still)
    #expect(progressText(nil, recorded: header.recorded) == S.notesStatusProcessing())
    let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/strings/catalog.json")
    let strings = try #require((try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["strings"] as? [String: [String: Any]])
    let entry = try #require(strings["notes.stage.paused"])
    #expect(entry["en"] as? String == "Paused during the call" && entry["ru"] as? String == "Пауза на время звонка")
    #expect([entry["en"], entry["ru"], entry["es"]].contains { $0 as? String == paused })
}

// spec: recording R29 R32: a Retry, Transcribe Again or language change the note's state no longer allows, as a second
// Transcribe Again for a note already queued or being transcribed again, says the note changed; any other failure says
// Delia couldn't do it
@MainActor @Test func aRefusedNoteActionSaysTheNoteChanged() {
    #expect(actionFailureText(RunStoreError.invalidState) == S.noteChanged())
    #expect(actionFailureText(RunStoreError.stale) == S.noteChanged())
    #expect(actionFailureText(POSIXError(.EIO)) == S.noteActionFailed())
}

// spec: note R11 recording R34: what the note page shows for a code is one plain sentence with at most one action,
// never the code or a technical word
@MainActor @Test func notePageSaysEachCodeAsOnePlainSentence() {
    for code in ["model-missing", "decode-failed", "diarize-failed", "save-failed", "something-new"] {
        let shown = failureText(code)
        #expect(shown.text == S.noteFailedRetry() && shown.retry, "\(code)")
    }
    let missing = failureText("audio-missing")
    #expect(missing.text == S.notesErrorAudioMissing() && !missing.retry)
    // A recording that could not be finished or read whole is never called safe.
    let unreadable = failureText("audio-unreadable")
    #expect(unreadable.text == S.noteFailedUnreadable() && unreadable.retry && !unreadable.text.lowercased().contains("safe"))
    let texts = [S.noteFailedRetry(), S.notesErrorAudioMissing(), S.noteFailedUnreadable(), S.noteLiveStopped(), S.noteWaitingSetup(), S.noteSetupFailed(),
                 S.noteExportUnsaved(), S.noteExportFailed(), S.noteActionFailed(), S.quitUnsavedTitle(), S.quitUnsavedBody(),
                 S.noteLanguageAuto(), S.noteLanguageRu(), S.noteRetranscribe(), S.noteSaveFailed(),
                 warningText(.disconnected, source: .microphone)]
    let technical = ["device", "input", "wav", "diariz", "asr", "model", "chunk", "parakeet", "gigaam", "disk", "-failed", "устройств", "модел", "диск"]
    for text in texts { #expect(!technical.contains { text.lowercased().contains($0) }, "\(text)") }
}

// spec: note R23: a recorded note's warnings are one line each, microphone first, and one both sources have is one sentence
// naming both, in its place, the Mac's own key's in the language shown; in every language that sentence names both sources
// (test_mac_plain_language.py holds each to plain words)
@MainActor @Test func aWarningBothSourcesHaveIsOneLine() throws {
    var microphone = SourceInfo(.microphone), system = SourceInfo(.system)
    microphone.warnings = [.interrupted, .overrun]; system.warnings = [.disconnected, .interrupted]
    #expect(noteWarnings([system, microphone]) == [bothWarningText(.interrupted), warningText(.overrun, source: .microphone),
                                                   warningText(.disconnected, source: .system)])
    system.warnings = []
    #expect(noteWarnings([microphone, system]) == [warningText(.interrupted, source: .microphone), warningText(.overrun, source: .microphone)])
    let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/strings/catalog.json")
    let strings = try #require((try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["strings"] as? [String: [String: Any]])
    let names = [("en", ["microphone", "computer"]), ("ru", ["микрофон", "компьютер"]), ("es", ["micrófono", "computadora"])]
    for warning in CaptureWarning.allCases {
        microphone.warnings = [warning]; system.warnings = [warning]
        let code = warning.rawValue, entry = try #require(strings["notes.warning.both.\(code)-mac"], "\(code)")
        #expect(noteWarnings([microphone, system]) == [bothWarningText(warning)], "\(warning)")
        #expect(names.contains { entry[$0.0] as? String == bothWarningText(warning) }, "\(warning) shows its own key")
        for (language, words) in names {
            let text = try #require(entry[language] as? String).lowercased()
            #expect(words.allSatisfy { text.contains($0) }, "\(code) \(language): \(text)")
        }
    }
}

// spec: mcp R10: an AI app reads a call in the export's own words, as Export as Markdown writes them, with no highlights,
// which are the window's own choice; check-mcp-helper.py reads them in Russian from the helper itself
@MainActor @Test func readCallsWordsAreTheExportsWords() {
    let labels = readCallLabels(), export = ExportSnapshot(StoredNote(header: NoteHeader(id: "1", title: "", startMs: 0, startLocal: ""))).labels
    #expect(labels == ExportLabels(transcript: export.transcript, minutes: export.minutes, myNotes: export.myNotes, summary: export.summary))
}

private let nameLimits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)
/// A ready note Record named itself.
@MainActor private func ownNote(_ store: NoteStore) async throws -> StoredNote {
    var note = try await store.create(startMs: 1, title: "Call · 11-25 10:01", startLocal: "2026-11-25 10:01", ownTitle: true)
    note.header.status = .ready
    return try await store.save(note)
}

// spec: summary R27: Delia's name queued behind a held save in the one chain writes nothing once its gate closed meanwhile
@MainActor @Test(.timeLimit(.minutes(1))) func aQueuedNameBehindAHeldSaveWritesNothingOnceItsGateCloses() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144), saver = NoteSaver(store: store, delayMs: 5)
    let note = try await ownNote(store), hold = AsyncGate(), run = RunGate()
    let held = saver.change { await hold.wait(); return try await store.update(note.header.id) { $0.body.myNotes = "typed" } }
    let naming = saver.name(note.header.id, from: note.header.title, to: "Release planning", limits: nameLimits, gate: run)
    run.close()
    await hold.open()
    let wrote = await held.value, named = await naming.value
    #expect(wrote != nil && !named)
    let saved = try await store.load(note.header.id)
    #expect(saved.header.title == note.header.title && saved.header.titleOwn == true && saved.body.myNotes == "typed")
}

// spec: summary R27: a title the user typed, still saving when Delia's name is queued, lands first and Delia's loses
@MainActor @Test(.timeLimit(.minutes(1))) func deliasNameLandsAfterATypedTitleStillSavingAndLoses() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144), saver = NoteSaver(store: store, delayMs: 5)
    let note = try await ownNote(store), hold = AsyncGate()
    let typed = saver.change { await hold.wait(); return try await store.rename(note.header.id, to: "Budget") }
    let naming = saver.name(note.header.id, from: note.header.title, to: "Release planning", limits: nameLimits, gate: RunGate())
    await hold.open()
    let typedTitle = await typed.value?.header.title, named = await naming.value
    #expect(typedTitle == "Budget" && !named)
    let saved = try await store.load(note.header.id)
    #expect(saved.header.title == "Budget" && saved.header.titleOwn == nil)
}

// spec: summary R27: Delia's name is published as a typed title's is, through `saved` and `edited`, and is not counted by Quit
@MainActor @Test(.timeLimit(.minutes(1))) func deliasNameIsPublishedAsARename() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    let note = try await ownNote(store)
    await runtime.library.reload()
    var saved: [String] = [], edited: [String] = []
    let wiredSaved = runtime.saver.saved, wiredEdited = runtime.saver.edited
    runtime.saver.saved = { saved.append($0.header.title); wiredSaved($0) }
    runtime.saver.edited = { edited.append($0.header.title); wiredEdited($0) }
    let naming = runtime.saver.name(note.header.id, from: note.header.title, to: "Release planning", limits: nameLimits, gate: RunGate())
    #expect(!runtime.saver.hasPending)
    #expect(await naming.value && saved == ["Release planning"] && edited == ["Release planning"])
    #expect(runtime.library.rows.first { $0.id == note.header.id }?.header.title == "Release planning")
    let named = try await store.load(note.header.id)
    #expect(named.header.titleOwn == true && named.body.edited == nil)
}

// spec: note R25 recording R34: the note's line says its end, the stop's own time, in local `HH:mm`, or for a quiet stop its minutes
@MainActor @Test func theStopLineIsTheNotesEndInLocalTime() throws {
    var local = Calendar(identifier: .gregorian); local.timeZone = .current
    let end = try #require(local.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 11, minute: 42, second: 30)))
    let endMs = Int64(end.timeIntervalSince1970 * 1000)
    #expect(stopLine(.callEnded, endMs: endMs) == S.notesStoppedCallEnded("11:42"))
    let evening = try #require(local.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 21, minute: 5)))
    #expect(stopLine(.callEnded, endMs: Int64(evening.timeIntervalSince1970 * 1000)) == S.notesStoppedCallEnded("21:05"))
    // A quiet stop's line says the minutes of `live.quietStopMinutes`, whatever its end; with none given it has none.
    #expect(stopLine(.quiet, endMs: endMs, quietMinutes: 10) == S.notesStoppedQuiet("10"))
    #expect(stopLine(.quiet, endMs: nil, quietMinutes: 10) == S.notesStoppedQuiet("10") && stopLine(.quiet, endMs: endMs) == nil)
}

// spec: note R25: no line for no file, a file this version cannot read, as one with another reason, a newer file, or a note
// with no end, and the quiet stop's line for its file; read from the store as the page reads it
@MainActor @Test func noLineForNoFileAnotherReasonOrANewerFile() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-27 11:00"), id = note.header.id
    let file = try store.folder(id).appending(path: "stop.json")
    #expect(stopLine(store.readStop(id), endMs: 60_000, quietMinutes: 10) == nil)
    try Data(#"{"version": 1, "reason": "some-later-reason"}"#.utf8).write(to: file)
    #expect(stopLine(store.readStop(id), endMs: 60_000, quietMinutes: 10) == nil)
    try Data(#"{"version": 1, "reason": "quiet"}"#.utf8).write(to: file)
    #expect(stopLine(store.readStop(id), endMs: 60_000, quietMinutes: 10) == S.notesStoppedQuiet("10"))
    try Data(#"{"version": 2, "reason": "call-ended"}"#.utf8).write(to: file)
    #expect(stopLine(store.readStop(id), endMs: 60_000) == nil)
    try FileManager.default.removeItem(at: file)
    try await store.saveStop(id)
    #expect(stopLine(store.readStop(id), endMs: 60_000) != nil && stopLine(store.readStop(id), endMs: nil) == nil)
}

/// The page's stop reads, held until the test answers each, by its note.
@MainActor private final class HeldStopReads {
    private var waiting: [String: CheckedContinuation<StopRead, Never>] = [:]
    var asked: Set<String> { Set(waiting.keys) }
    func read(_ id: String) async -> StopRead { await withCheckedContinuation { waiting[id] = $0 } }
    func answer(_ id: String, _ read: StopRead) { waiting.removeValue(forKey: id)?.resume(returning: read) }
}

// spec: note R25: a read the page moved on from changes nothing: note A's read, its task cancelled as B shows, ends after B's, and
// B's line stays
@MainActor @Test(.timeLimit(.minutes(1))) func aReadThePageMovedOnFromLeavesTheShownNotesLine() async throws {
    let stops = StopLines(), held = HeldStopReads()
    let a = Task { await stops.load("A") { await held.read($0) } }
    try await waitUntil { held.asked == ["A"] }
    a.cancel() // the page shows note B now
    let b = Task { await stops.load("B") { await held.read($0) } }
    try await waitUntil { held.asked == ["A", "B"] }
    held.answer("B", .callEnded); await b.value
    held.answer("A", .none); await a.value
    #expect(stops.last?.id == "B" && stops.last?.read == .callEnded)
}

// spec: note R27 fillers R2: More offers Copy My notes while My notes as typed hold more than blank space, and Copy transcript
// while the transcript shows a line, a line of filler words alone not counting while they are hidden
@MainActor @Test func moreOffersEachCopyOnlyWhileItsPartHasText() {
    let line = { (text: String) in NoteLine(id: text, speaker: "me", startMs: 0, endMs: 1, text: text) }
    let fillers = ["um", "uh"]
    #expect(copyOffers(myNotes: "", lines: [], fillers: nil) == (false, false))
    #expect(copyOffers(myNotes: " \n\t\u{2003}\r\n", lines: [], fillers: fillers) == (false, false))
    #expect(copyOffers(myNotes: "  Plan", lines: [], fillers: nil) == (true, false))
    #expect(copyOffers(myNotes: "", lines: [line("Hello.")], fillers: fillers) == (false, true))
    #expect(copyOffers(myNotes: "Plan", lines: [line("Hello.")], fillers: nil) == (true, true))
    #expect(copyOffers(myNotes: "", lines: [line("Um, uh.")], fillers: fillers) == (false, false))
    #expect(copyOffers(myNotes: "", lines: [line("Um, uh.")], fillers: nil) == (false, true))
    #expect(copyOffers(myNotes: "", lines: [line("Uh."), line("We ship.")], fillers: fillers) == (false, true))
}

/// What a test's pasteboard writer was given, one entry per call.
@MainActor private final class Copies {
    var given: [(plain: String, formatted: NSAttributedString)] = []
    var write: @MainActor (String, NSAttributedString) -> Void { { [unowned self] in given.append(($0, $1)) } }
}

/// A ready, recorded note whose one speaker, `p2` "Person 2", says two lines, the second a filler word alone.
@MainActor private func spokenNote(_ store: NoteStore, startMs: Int64 = 1) async throws -> String {
    var note = try await store.create(startMs: startMs, title: "Call", startLocal: "2026-11-06 09:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = startMs + 1
    note.body.speakers = [NoteSpeaker(id: "p2", name: "Person 2", color: 1, isMe: false)]
    note.body.lines = [NoteLine(id: "l1", speaker: "p2", startMs: 75000, endMs: 76000, text: "Um, we ship."),
                       NoteLine(id: "l2", speaker: "p2", startMs: 80000, endMs: 81000, text: "Uh.")]
    return try await store.save(note).header.id
}

// spec: note R27 R11: Copy My notes saves the typing not saved yet first and copies the saved text without its trailing white
// space, plain and formatted in one call; a save that fails copies nothing and says why
@MainActor @Test(.timeLimit(.minutes(1))) func copyMyNotesWaitsForItsSaveAndCopiesNothingWhenItFails() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let id = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready).header.id
    let saver = NoteSaver(store: store, delayMs: 60_000), copies = Copies() // no autosave delay elapses in this test
    saver.typed(id: id, text: "Ship Friday \n\nAsk about beta  \n")
    #expect(await copyPart(.myNotes, of: id, saver: saver, store: store, fillers: nil, write: copies.write).value == nil)
    #expect(try await store.load(id).body.myNotes == "Ship Friday \n\nAsk about beta  \n" && !saver.hasPending)
    #expect(copies.given.map(\.plain) == ["Ship Friday \n\nAsk about beta"] && copies.given.map(\.formatted.string) == ["Ship Friday \n\nAsk about beta"])
    let folder = try store.folder(id)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) // the next save fails
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
    saver.typed(id: id, text: "unsaved")
    #expect(await copyPart(.myNotes, of: id, saver: saver, store: store, fillers: nil, write: copies.write).value == S.noteCopyUnsavedMac())
    #expect(copies.given.count == 1 && saver.failed.contains(id))
}

// spec: note R27: the formatted My notes hold each run of lines between blank lines as one paragraph, the first here holding both
// its lines; the plain text keeps its line feeds
@MainActor @Test(.timeLimit(.minutes(1))) func formattedMyNotesHoldEachRunAsOneParagraph() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready)
    note.body.myNotes = "First\ncontinued\n\nSecond"; try await store.save(note)
    let copies = Copies()
    #expect(await copyPart(.myNotes, of: note.header.id, saver: NoteSaver(store: store, delayMs: 60_000), store: store, fillers: nil,
                           write: copies.write).value == nil)
    let formatted = try #require(copies.given.first?.formatted), text = formatted.string as NSString
    var paragraphs: [String] = []
    text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { paragraph, _, _, _ in paragraphs.append(paragraph ?? "") }
    #expect(copies.given.first?.plain == "First\ncontinued\n\nSecond")
    #expect(paragraphs.filter { !$0.isEmpty } == ["First\u{2028}continued", "Second"])
}

// spec: note R27 R19 fillers R2: Copy transcript waits for a speaker's name still saving and copies the new name, in bold in the
// formatted text, without filler words while they are hidden; a change still saving at the click that fails copies nothing and
// says so, while one that failed before the click holds nothing back
@MainActor @Test(.timeLimit(.minutes(1))) func copyTranscriptWaitsForANameStillSavingAndStopsAtAFailedChange() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let id = try await spokenNote(store), saver = NoteSaver(store: store, delayMs: 60_000), copies = Copies(), fillers = ["um", "uh"]
    var events: [String] = []
    let gate = AsyncGate()
    let renaming = saver.change(of: id, transcript: true) {
        await gate.wait()
        let saved = try await store.renameSpeaker(id, speaker: "p2", to: "Ana"); events.append("renamed"); return saved
    }
    // The click while the name is still being saved.
    let copying = copyPart(.transcript, of: id, saver: saver, store: store, fillers: fillers, write: { copies.write($0, $1); events.append("copied") })
    await gate.open()
    #expect(await copying.value == nil && events == ["renamed", "copied"])
    #expect(copies.given.map(\.plain) == ["Ana (1:15): We ship."] && copies.given.map(\.formatted.string) == ["Ana (1:15): We ship."])
    _ = await renaming.value
    // The formatted text, as the pasteboard's RTF too, has the speaker in bold and nothing else.
    let formatted = try #require(copies.given.first?.formatted)
    let rtf = try #require(formatted.rtf(from: NSRange(location: 0, length: formatted.length), documentAttributes: [:]))
    for text in [formatted, try #require(NSAttributedString(rtf: rtf, documentAttributes: nil))] {
        let bold = { (at: Int) in ((text.attribute(.font, at: at, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold)) ?? false }
        #expect(text.string == "Ana (1:15): We ship." && (0..<3).allSatisfy(bold) && !(3..<text.length).contains(where: bold))
    }
    // A name still being saved at the click whose save fails: nothing is copied, and the page says so.
    let held = AsyncGate()
    let first = saver.change(of: id, transcript: true) { await held.wait(); return try await store.renameSpeaker(id, speaker: "p2", to: "Bo") }
    let failing = saver.change(of: id, transcript: true) { throw CocoaError(.fileWriteNoPermission) }
    let refused = copyPart(.transcript, of: id, saver: saver, store: store, fillers: nil, write: copies.write)
    await held.open()
    #expect(await refused.value == S.noteChangeFailed() && copies.given.count == 1)
    let renamed = await first.value, failed = await failing.value
    #expect(renamed != nil && failed == nil)
    // That failure, before the next click, holds nothing back.
    #expect(await copyPart(.transcript, of: id, saver: saver, store: store, fillers: nil, write: copies.write).value == nil)
    #expect(copies.given.map(\.plain).last == "Bo (1:15): Um, we ship.\nBo (1:20): Uh.")
}

// spec: note R27 R19: what Copy transcript waits for is taken at its click: a change still saving at the click that fails before
// the copy's work starts still refuses it, and a change asked for after the click is not waited for
@MainActor @Test(.timeLimit(.minutes(1))) func copyTranscriptTakesTheChangesItWaitsForAtItsClick() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let id = try await spokenNote(store), saver = NoteSaver(store: store, delayMs: 60_000), copies = Copies()
    // The change fails in the first turn it gets, before the copy's own work runs.
    let failing = saver.change(of: id, transcript: true) { throw CocoaError(.fileWriteNoPermission) }
    let refused = copyPart(.transcript, of: id, saver: saver, store: store, fillers: nil, write: copies.write)
    let failed = await failing.value
    #expect(failed == nil)
    #expect(await refused.value == S.noteChangeFailed() && copies.given.isEmpty)
    // A change asked for after the click, held, is not waited for: the copy writes while it is still held.
    let gate = AsyncGate(), before = copies.given.count
    let copying = copyPart(.transcript, of: id, saver: saver, store: store, fillers: nil, write: copies.write)
    let later = saver.change(of: id, transcript: true) { await gate.wait(); return try await store.renameSpeaker(id, speaker: "p2", to: "Late") }
    let wrote = (try? await waitUntil { copies.given.count > before }) != nil
    await gate.open(); _ = await later.value
    #expect(wrote && copies.given.map(\.plain).last == "Person 2 (1:15): Um, we ship.\nPerson 2 (1:20): Uh.")
    #expect(await copying.value == nil)
}

// spec: note R27 R18: a title's change still saving at the click does not hold Copy transcript, failing or not: the title is not
// in it; and a note's entry of changes still saving goes with its last change
@MainActor @Test(.timeLimit(.minutes(1))) func onlyNamesAndWordsHoldCopyTranscript() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let id = try await spokenNote(store), saver = NoteSaver(store: store, delayMs: 60_000), copies = Copies(), gate = AsyncGate()
    let titling = saver.change(of: id) { await gate.wait(); throw CocoaError(.fileWriteNoPermission) } // as the title's field asks
    let copying = copyPart(.transcript, of: id, saver: saver, store: store, fillers: nil, write: copies.write)
    await gate.open()
    #expect(await copying.value == nil && copies.given.count == 1)
    let titled = await titling.value
    _ = await saver.change(of: id, transcript: true) { try await store.renameSpeaker(id, speaker: "p2", to: "Ana") }.value
    _ = await saver.change(of: id, transcript: true) { throw CocoaError(.fileWriteNoPermission) }.value
    #expect(titled == nil && saver.running.isEmpty)
}

// More's Copy through the app's runtime, one test at a time (each builds a whole runtime).
@MainActor @Suite(.serialized) struct CopyFromMore {
    // spec: note R27: More's Copy puts the part on the page's pasteboard writer and VoiceOver hears "Copied", with nothing shown;
    // a copy that fails says why on the page and is not announced; a check launch's page, with its writer left out, copies,
    // says and announces nothing, and a launch with no check has a writer
    @Test(.timeLimit(.minutes(1))) func copyFromMoreIsAnnouncedFailsAloudAndACheckLaunchCopiesNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        let id = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready).header.id
        var heard: [String] = []
        runtime.ui.announce = { heard.append($0) }
        runtime.saver.typed(id: id, text: "Ship it")
        await copyFromMore(.myNotes, of: id, runtime: runtime).value
        #expect(runtime.copiedParts.map(\.plain) == ["Ship it"] && heard == [S.summaryCopied()] && runtime.ui.noteMessage.isEmpty)
        let folder = try store.folder(id)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) // the next save fails
        runtime.saver.typed(id: id, text: "Ship it today")
        await copyFromMore(.myNotes, of: id, runtime: runtime).value
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(runtime.ui.noteMessage == S.noteCopyUnsavedMac() && heard == [S.summaryCopied()] && runtime.copiedParts.count == 1)
        // Tried again once the save can go: copied, and the message of the copy that failed goes.
        await copyFromMore(.myNotes, of: id, runtime: runtime).value
        #expect(runtime.copiedParts.map(\.plain).last == "Ship it today" && heard.count == 2 && runtime.ui.noteMessage.isEmpty)
        for arguments in [["/Delia", "-DeliaCheckData", "/data", "-DeliaRunCheck", "/window.txt"], ["/Delia", "-DeliaUICheck", "/reports"]] {
            #expect(NoteSummary(store: store, launch: arguments).copyParts == nil, "\(arguments)")
        }
        #expect(NoteSummary(store: store, launch: ["/Delia"]).copyParts != nil)
        // The check launch's writer, on My notes with text: nothing is written, said or announced.
        runtime.noteSummary.copyParts = NoteSummary(store: store, launch: ["/Delia", "-DeliaUICheck", "/reports"]).copyParts
        await copyFromMore(.myNotes, of: id, runtime: runtime).value
        #expect(try await store.load(id).body.myNotes == "Ship it today")
        #expect(heard.count == 2 && runtime.copiedParts.count == 2 && runtime.ui.noteMessage.isEmpty)
    }

    // spec: note R27: a copy belongs to its click: a newer copy ends it, so only that one writes; the page showing another note
    // ends it, so once its wait ends it writes, says and announces nothing there; a change dropped as its note went to the Trash
    // says nothing on the page the Trash moved to
    @Test(.timeLimit(.minutes(1))) func aCopyEndsAtANewerCopyAnotherNoteOrTheTrash() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, saver = runtime.saver
        let a = try await spokenNote(store, startMs: 1000), b = try await spokenNote(store, startMs: 2000)
        await runtime.library.reload(); await runtime.library.select(a)
        var heard: [String] = []
        runtime.ui.announce = { heard.append($0) }
        // Two copies, the first held on a name still being saved: only the second writes, and "Copied" is heard once.
        let named = AsyncGate()
        let renaming = saver.change(of: a, transcript: true) { await named.wait(); return try await store.renameSpeaker(a, speaker: "p2", to: "Ana") }
        let first = copyFromMore(.transcript, of: a, runtime: runtime)
        saver.typed(id: a, text: "Ship it")
        let second = copyFromMore(.myNotes, of: a, runtime: runtime)
        await named.open(); _ = await renaming.value; await first.value; await second.value
        #expect(runtime.copiedParts.map(\.plain) == ["Ship it"] && heard == [S.summaryCopied()])
        // Note A's copy held on its save while the page shows note B: it writes and announces nothing, and a save that fails says
        // nothing on B's page.
        let write = saver.write
        for fails in [false, true] {
            let saving = AsyncGate()
            saver.write = { id, text in await saving.wait(); if fails { throw CocoaError(.fileWriteNoPermission) }; return try await write(id, text) }
            await runtime.library.select(a)
            saver.typed(id: a, text: fails ? "Ship it later" : "Ship it now")
            let held = copyFromMore(.myNotes, of: a, runtime: runtime)
            await runtime.library.select(b)
            runtime.ui.noteMessage = "B's line"
            await saving.open(); await held.value
            #expect(runtime.copiedParts.count == 1 && heard == [S.summaryCopied()] && runtime.ui.noteMessage == "B's line", "fails: \(fails)")
        }
        saver.write = write; await saver.flush()
        // A change dropped as its note went to the Trash: the page the Trash moved to hears and shows nothing of it.
        await runtime.library.select(a)
        let holding = AsyncGate()
        let before = saver.change(of: a, transcript: true) { await holding.wait(); return try await store.renameSpeaker(a, speaker: "p2", to: "Bo") }
        let dropped = saver.change(of: a, transcript: true) { try await store.renameSpeaker(a, speaker: "p2", to: "Cy") }
        let copying = copyFromMore(.transcript, of: a, runtime: runtime)
        runtime.library.trash([a])
        #expect(runtime.library.selection == .note(b))
        runtime.ui.noteMessage = "B's line"
        runtime.library.didTrash(a) // as the move at the notice's end says: what is queued of the note is dropped
        await holding.open(); _ = await before.value
        let gone = await dropped.value
        await copying.value
        #expect(gone == nil && runtime.copiedParts.count == 1 && heard == [S.summaryCopied()] && runtime.ui.noteMessage == "B's line")
        runtime.library.dropTrash() // the notice's timer goes with the test
    }

    // spec: note R27 summary R16: every Copy on the note page takes the copy turn: a More copy still waiting on a speaker's name
    // ends at an answer's Copy, so the answer is what the pasteboard got last, and the More copy announces nothing
    @Test(.timeLimit(.minutes(1))) func anAnswersCopyEndsAMoreCopyStillWaiting() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        let id = try await spokenNote(store)
        var heard: [String] = [], written: [String] = []
        runtime.ui.announce = { heard.append($0) }
        runtime.noteSummary.copy = { written.append($0) }
        runtime.noteSummary.copyParts = { plain, _ in written.append(plain) }
        let named = AsyncGate()
        let renaming = runtime.saver.change(of: id, transcript: true) { await named.wait(); return try await store.renameSpeaker(id, speaker: "p2", to: "Ana") }
        let copying = copyFromMore(.transcript, of: id, runtime: runtime)
        copyOnPage("We ship on Friday.", runtime: runtime) // the Copy beside an answer
        await named.open(); _ = await renaming.value; await copying.value
        #expect(written == ["We ship on Friday."] && heard.isEmpty)
    }

    // spec: note R27 R19 R20: Copy transcript first ends a line's words and a speaker's name still being typed in its note, as
    // Return would, so what was typed is saved and then copied
    @Test(.timeLimit(.minutes(1))) func copyTranscriptEndsTheFieldsStillBeingTypedFirst() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, saver = runtime.saver
        let id = try await spokenNote(store)
        // As the fields register themselves while they are open: ending one queues its save.
        runtime.ui.openEdits["line " + id] = { saver.change(of: id, transcript: true) { try await store.editLine(id, line: "l1", text: "We ship today.") } }
        runtime.ui.openEdits["speaker " + id] = { saver.change(of: id, transcript: true) { try await store.renameSpeaker(id, speaker: "p2", to: "Ana") } }
        #expect(runtime.appSettings.value.hideFillers) // the line of a filler word alone goes
        await copyFromMore(.transcript, of: id, runtime: runtime).value
        #expect(runtime.copiedParts.map(\.plain) == ["Ana (1:15): We ship today."])
    }
}

// spec: recording R34: a slow trackpad gesture accumulates, even when individual moves are one point.
@MainActor @Test func gentleScrollUpLeavesLiveFollowing() {
    for positions in [[897, 896, 895], [899, 898, 897, 896, 895]] {
        let v = TranscriptViewport()
        let lines = [NoteLine(id: "last", speaker: "me", startMs: 0, endMs: 1, text: "last")]
        v.open("n", lines: lines)
        v.restore(.bottom, lines: lines)
        v.viewport(CGRect(x: 0, y: 900, width: 300, height: 100), contentHeight: 1000)
        v.rowFrame("last", CGRect(x: 0, y: 980, width: 300, height: 20))
        var asked: [CGFloat] = []
        v.scroll = { asked.append($0) }
        for y in positions {
            v.viewport(CGRect(x: 0, y: CGFloat(y), width: 300, height: 100), contentHeight: 1000)
        }
        #expect(!v.requestedBottom && !v.atBottom && asked.isEmpty)
    }
}
