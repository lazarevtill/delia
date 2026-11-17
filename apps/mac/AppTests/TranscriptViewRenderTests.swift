import AppKit
import DeliaCore
import DeliaStore
import Foundation
import SwiftUI
import Synchronization
import Testing

/// A window of the test process, shown briefly while `check-all.sh` runs; no desktop input. Pumps the main queue so
/// SwiftUI's geometry callbacks reach the viewport.
@MainActor private func settle() async throws {
    for _ in 0..<25 {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try await Task.sleep(for: .milliseconds(20))
    }
}
/// Pumps the main queue until `done` holds or 20 s pass, so a loaded host only waits longer; the expectation after it
/// reports what is missing.
@MainActor private func until(_ done: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while !done(), ContinuousClock.now < deadline {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor private func show(_ view: some View, width: CGFloat, height: CGFloat) -> NSWindow {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view)
    window.orderFrontRegardless() // a window of the test process, shown briefly, with no input
    window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
    return window
}

// spec: recording R34: a rendered transcript measures its lazy rows and re-measures them for a restore
@MainActor @Test(.timeLimit(.minutes(1))) func renderedTranscriptMeasuresItsLazyRows() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = (0..<40).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 500), endMs: Int64($0 * 500 + 400), text: "Line \($0)") }
    try await store.save(note)
    runtime.transcription.select(note)
    let model = runtime.transcription.transcript, viewport = runtime.viewport
    let window = show(TranscriptView(runtime: runtime, noteID: note.header.id), width: 320, height: 240)
    defer { window.close() }
    try await until { viewport.frames["l0"] != nil }
    try await settle()
    // In a test process (no application run loop) SwiftUI lays the lazy rows out and reports their frames through the
    // generation-stamped measurement, but delivers no scroll geometry; the scroll paths are the UI check's.
    #expect(viewport.frames["l0"] != nil && viewport.frames["l30"] == nil && viewport.estimatedY("l39") > 240)
    viewport.restore(.anchor(lineID: "l0", offset: 0), lines: model.lines)
    try await settle()
    #expect(viewport.frames["l0"] != nil && viewport.restoreGeneration == 1)
}

// spec: recording R34: an open measures the rows and the content height again, as the window's rows can report before
// the page opens the note, so the reader's place and whether the view is at the bottom are known before any scroll
@MainActor @Test(.timeLimit(.minutes(1))) func anOpenMeasuresTheRowsAndTheHeightAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = (0..<40).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 500), endMs: Int64($0 * 500 + 400), text: "Line \($0)") }
    try await store.save(note)
    await runtime.library.select(note.header.id) // the page's transcript is the selected note's
    let model = runtime.transcription.transcript, viewport = runtime.viewport
    let window = show(TranscriptView(runtime: runtime, noteID: note.header.id), width: 320, height: 240)
    defer { window.close() }
    try await until { viewport.frames["l0"] != nil && viewport.contentHeight > 240 }
    viewport.open("other", lines: []); viewport.open(note.header.id, lines: model.lines)
    try await until { viewport.frames["l0"] != nil && viewport.contentHeight > 240 }
    #expect(viewport.frames["l0"] != nil && viewport.contentHeight > 240)
}

// spec: insights R2: a ready note with lines has Speaker insights over its transcript, folded until opened; opened, each speaker
// shows by the note's name for them, most talk first, with their share and a timeline named for screen readers. Opened
// through its own accessibility press in a window of the test process; no input is sent.
@MainActor @Test(.timeLimit(.minutes(1))) func speakerInsightsOpenOverTheTranscriptOfAReadyNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 61000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "p2", name: "Anna", color: 1, isMe: false)]
    note.body.lines = [NoteLine(id: "l0", speaker: "me", startMs: 0, endMs: 5000, text: "Shall we start?"),
                       NoteLine(id: "l1", speaker: "p2", startMs: 6000, endMs: 26000, text: "Yes, the beta goes out on Thursday.")]
    try await store.save(note)
    await runtime.library.select(note.header.id)
    let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
    defer { window.close() }
    NSApp.finishLaunching(); askOwnAccessibility()
    func texts() -> [String] { accessibilityNodes(window).flatMap { [$0.label, $0.value] } }
    try await until { texts().contains(S.insightsHeading()) }
    #expect(texts().contains(S.insightsHeading()) && !texts().contains(S.insightsTimeline("Anna")), "folded until opened")
    var toggle: NSObject?
    _ = accessibilityNodes(window, stop: { node, object in
        guard node.role == "AXDisclosureTriangle" else { return false }
        toggle = object; return true
    })
    _ = try #require(toggle).perform(NSSelectorFromString("accessibilityPerformPress"))
    try await until { texts().contains(S.insightsTimeline("Anna")) }
    let shown = texts()
    let anna = try #require(shown.firstIndex(of: S.insightsTimeline("Anna"))), me = try #require(shown.firstIndex(of: S.insightsTimeline("Me")))
    #expect(anna < me, "most talk first")
    #expect(shown.contains(S.insightsShare("80")) && shown.contains(S.insightsShare("20")))
}

// spec: note R6: a failed listing offers one Retry, which lists the notes again. The button is pressed through its own
// accessibility action in a window of the test process; no desktop input is sent.
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedListingOffersOneRetryThatListsAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var failing = true
    let runtime = try AppRuntime(dir: dir, list: { store in if failing { throw CocoaError(.fileReadNoPermission) }; return try await store.list() })
    _ = try await runtime.recording.store.create(startMs: 1, title: "kept", startLocal: "2026-11-08 09:00", status: .ready)
    await runtime.library.reload()
    #expect(runtime.library.listFailed && runtime.library.rows.isEmpty)
    failing = false
    let window = show(NotesPage(library: runtime.library, recording: nil), width: 320, height: 480)
    defer { window.close() }
    NSApp.finishLaunching() // the test process's app answers its own accessibility client only once launched
    askOwnAccessibility()
    func retries() -> [AccessibilityNode] { accessibilityNodes(window).filter { $0.role == "AXButton" && $0.label == S.notesActionRetry() } }
    try await until { !retries().isEmpty }
    #expect(retries().count == 1)
    var button: NSObject?
    _ = accessibilityNodes(window, stop: { node, object in
        guard node.role == "AXButton", node.label == S.notesActionRetry() else { return false }
        button = object; return true
    })
    _ = try #require(button).perform(NSSelectorFromString("accessibilityPerformPress"))
    try await until { !runtime.library.listFailed }
    #expect(!runtime.library.listFailed && runtime.library.rows.map(\.header.title) == ["kept"])
    try await until { retries().isEmpty }
    #expect(retries().isEmpty)
}

// Mac design 6: the main window's content is full size under a clear title bar, so the split view's toolbar is the only
// band above a page and every page starts right under it, never under an empty band
@MainActor @Test func theMainWindowStartsItsPagesRightUnderTheToolbar() {
    let window = makeMainWindow(NSView())
    #expect(window.styleMask.contains(.fullSizeContentView) && window.titlebarAppearsTransparent)
    #expect(window.contentView?.frame.height == window.frame.height) // the content reaches the window's top edge
    #expect(window.frame.size == NSSize(width: 1100, height: 700) && window.title == S.appName())
}

/// The tests that put the cursor in a field of a note page, one at a time: the test process has no key window, and SwiftUI
/// places a cursor asked for in only one of its windows at once, as the app has one main window.
@MainActor @Suite(.serialized) struct FocusedPageTests {
    // spec: note R12 R16: the note page takes the new draft's cursor mark when it shows that note, hydrating the editor is
    // not typing, and what is typed is saved, also when the page goes away
    @Test(.timeLimit(.minutes(1))) func notePageTakesTheCursorMarkAndRecordsOnlyTyping() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        defer { window.close() }
        guard let draft = await runtime.library.newNote() else { Issue.record("no draft"); return }
        #expect(runtime.library.focusMyNotes == draft.header.id)
        try await until { runtime.library.focusMyNotes == nil && window.firstResponder is NSTextView }
        #expect(runtime.library.focusMyNotes == nil) // the editor took it
        guard let editor = window.firstResponder as? NSTextView else { Issue.record("the cursor is not in My notes"); return }
        #expect(!runtime.saver.hasPending) // showing the stored text is not typing
        editor.insertText("Agenda", replacementRange: NSRange(location: NSNotFound, length: 0)) // the test's own view, no desktop input
        try await until { runtime.saver.hasPending }
        #expect(runtime.saver.text(for: draft.header.id, stored: "") == "Agenda")
        runtime.library.selection = .page(.home) // leaving the note saves it
        while runtime.saver.hasPending { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try await runtime.recording.store.load(draft.header.id).body.myNotes == "Agenda")
    }

    // spec: note R18: Rename on the note already open puts the cursor in its title too: the request is seen, not only a new
    // note id. No desktop input is sent.
    @Test(.timeLimit(.minutes(1))) func renameFocusesTheTitleOfTheNoteAlreadyOpen() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        let note = try await store.create(startMs: 1000, title: "Open", startLocal: "2026-11-06 10:00", status: .ready)
        await runtime.library.reload()
        runtime.library.selection = .note(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200)) // the page shows the open note, its title not being edited
        func titleEditing() -> Bool { (window.firstResponder as? NSTextView)?.isFieldEditor == true } // My notes is no field editor
        #expect(!titleEditing())
        runtime.library.rename(note.header.id) // the same note: its id does not change
        try await until { titleEditing() }
        #expect(runtime.library.focusTitle == nil) // the field took the mark
    }

    // spec: note R18: Rename opens the note with its title being edited; clicking away saves what was typed, into the note
    // it was typed in, and a blank title goes back to the one before. Typed through the field's own editor in a window of the
    // test process; no desktop input is sent.
    @Test(.timeLimit(.minutes(1))) func theTitleIsEditedInPlaceAndSavedOnlyWhenItChanged() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        let note = try await store.create(startMs: 1000, title: "Old", startLocal: "2026-11-06 10:00", status: .ready)
        await runtime.library.reload()
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        defer { window.close() }
        func type(_ text: String) throws {
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.selectAll(nil); editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        runtime.library.rename(note.header.id)
        try await until { window.firstResponder is NSTextView }
        #expect(runtime.library.focusTitle == nil) // the field took the mark
        try type("  New title ")
        window.makeFirstResponder(nil) // clicking away saves
        try await until { runtime.library.rows.first?.header.title == "New title" }
        #expect(try await store.load(note.header.id).header.title == "New title")
        #expect(runtime.library.selected?.header.title == "New title" && !runtime.saver.hasPending)
    }

    // spec: note R20 recording R34: a wrapping line in the middle of a two-hour note, which starts at the same time as the line
    // after it, reached by the app's own scroll and edited through its own Edit text action at once, before the rows around
    // it have settled: the note is saved once, the reader stays on that line at the same offset, and only a few rows' bodies
    // are evaluated again. The save and the layout after it are timed. No input is sent.
    @Test(.timeLimit(.minutes(3))) func editingALineOfATwoHourNoteKeepsTheReaderAndSavesOnce() async throws {
        let writes = Mutex(0)
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, noteWrite: { data, url in writes.withLock { $0 += 1 }; try writeAtomic(data, to: url) })
        let store = runtime.recording.store, count = 14_400, middle = count / 2
        var note = try await store.create(startMs: 1000, title: "Two hours", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 1000 + Int64(count * 500)
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        let long = String(repeating: "a wrapping line of words ", count: 8) + "end"
        note.body.lines = (0..<count).map {
            // The line after the edited one starts at the same time, as a microphone and a call line can.
            NoteLine(id: "l\($0)", speaker: "me", startMs: Int64(($0 == middle + 1 ? middle : $0) * 500), endMs: Int64($0 * 500 + 400),
                     text: $0 == middle ? long : "Line \($0)")
        }
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let model = runtime.transcription.transcript, viewport = runtime.viewport, target = "l\(middle)"
        // The note page as the app shows it, with the transcript in its inspector.
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        try await until { viewport.frames["l0"] != nil }
        viewport.restore(.anchor(lineID: target, offset: 0), lines: model.lines)
        try await until { viewport.pending == nil && viewport.requestedY == nil && viewport.firstVisibleID == target && viewport.anchor != nil }
        // No waiting for the rows around the reader to settle: the edit starts at once after the app's own scroll.
        try #require(viewport.firstVisibleID == target)
        let before = viewport.anchor, generation = viewport.restoreGeneration, framesBefore = viewport.frames
        let row = try #require(viewport.frames[target])
        #expect(row.height > 40, "the line wraps")
        writes.withLock { $0 = 0 }
        // This note's rows only: other tests' windows, running alongside, show short notes whose ids stay under l1000.
        var evaluated: [String] = []
        lineRowEvaluated = { id in if (Int(id.dropFirst()) ?? 0) >= 1000 { evaluated.append(id) } }
        defer { lineRowEvaluated = nil }
        #expect(performAccessibilityAction(window, label: clockText(Int64(middle * 500)) + ", Me, " + long, action: S.noteLineEdit()))
        // The line's own field takes the cursor: a field editor holding its words, not My notes' editor.
        try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == long } ?? false }
        let editor = try #require(window.firstResponder as? NSTextView), fixed = "One short line now"
        #expect(editor.isFieldEditor && editor.string == long)
        editor.selectAll(nil); editor.insertText(fixed, replacementRange: NSRange(location: NSNotFound, length: 0))
        let start = ContinuousClock.now
        window.makeFirstResponder(nil) // clicking away saves
        try await until { model.lines[middle].text == fixed }
        let saved = start.duration(to: .now)
        try await until { viewport.frames[target].map { $0.height < row.height - 10 } ?? false }
        for _ in 0..<5 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
        let laidOut = start.duration(to: .now)
        #expect(writes.withLock { $0 } == 1, "one save of the note")
        #expect(try await store.load(note.header.id).body.lines[middle].text == fixed)
        #expect(UIRunCheckRules.anchorKept(before: before, after: viewport.anchor) && viewport.firstVisibleID == target, "the reader stays on the line")
        let restores = viewport.restoreGeneration - generation
        #expect(restores <= 3, "the place is restored as the field opens, closes and the words change, no more")
        let moved = viewport.frames.filter { id, frame in framesBefore[id].map { $0 != frame } ?? true }.count
        #expect(moved < 200, "only the rows the lazy stack holds lay out again, never the note's \(count)")
        // Every row body evaluation during the edit: of the rows the lazy list held, only the edited one is evaluated again; a row
        // it creates as the line shrinks is evaluated once.
        let rows = Set(evaluated), held = Set(framesBefore.keys)
        let again = rows.intersection(held).subtracting([target])
        let twice = Dictionary(grouping: evaluated.filter { $0 != target }, by: { $0 }).filter { $0.value.count > 1 }
        #expect(rows.contains(target) && again.isEmpty && twice.isEmpty, "only the edited row of the \(held.count) held is evaluated again")
        #expect(rows.count < 100, "the rows created are bounded by the lazy list's window, never the note's \(count)")
        print("EDIT-TIMING lines \(count) saveAndShowSeconds \(saved) layoutSeconds \(laidOut) rowsHeld \(held.count) rowsMoved \(moved) restores \(restores)",
              "editedRowEvaluations \(evaluated.filter { $0 == target }.count) heldRowsEvaluatedAgain \(again.count) rowsCreated \(rows.subtracting(held).count)")
    }

    // spec: note R20: a correction still open when Transcribe Again is chosen is saved first, as Return would save it, so Cancel or
    // a refused run never loses it. Typed through the line field's own editor in a window of the test process; no input is sent.
    @Test(.timeLimit(.minutes(1))) func transcribeAgainSavesTheCorrectionStillOpenFirst() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 9000; note.body.edited = true
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<6).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 400), text: "Line \($0)") }
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let id = note.header.id, model = runtime.transcription.transcript
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func type(_ text: String, into line: Int) async throws {
            try await until { accessibilityNodes(window).contains { $0.label.hasPrefix("0:0\(line),") } }
            #expect(performAccessibilityAction(window, label: "0:0\(line)", action: S.noteLineEdit()))
            try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == "Line \(line)" } ?? false }
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.selectAll(nil); editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        // Cancel: the words typed are saved and shown, and the run never starts.
        try await type("Line two, fixed", into: 2)
        var started = 0
        try await transcribeAgain(id, saver: runtime.saver, store: store, ui: runtime.ui, ask: { false }, start: { started += 1 })
        #expect(try await store.load(id).body.lines[2].text == "Line two, fixed" && started == 0)
        try await until { model.lines[2].text == "Line two, fixed" }
        // A refused run: the words typed are saved all the same.
        try await type("Line three, fixed", into: 3)
        await #expect(throws: CocoaError.self) {
            try await transcribeAgain(id, saver: runtime.saver, store: store, ui: runtime.ui, ask: { true }, start: { throw CocoaError(.featureUnsupported) })
        }
        #expect(try await store.load(id).body.lines[3].text == "Line three, fixed")
    }

    // spec: note R20: Edit text on another line while a correction is still open, through its VoiceOver action so the cursor
    // never leaves the first field, saves the first correction as Return would before the second line opens. Typed through the
    // line field's own editor in a window of the test process; no input is sent.
    @Test(.timeLimit(.minutes(1))) func editingAnotherLineSavesTheCorrectionStillOpen() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 9000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<6).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 400), text: "Line \($0)") }
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let id = note.header.id, model = runtime.transcription.transcript
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func open(_ line: Int) async throws {
            try await until { accessibilityNodes(window).contains { $0.label.hasPrefix("0:0\(line),") } }
            #expect(performAccessibilityAction(window, label: "0:0\(line)", action: S.noteLineEdit()))
            try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == "Line \(line)" } ?? false }
        }
        try await open(2)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Line two, fixed", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await open(4) // the first field still has the cursor when the second line's action runs
        try await until { model.lines[2].text == "Line two, fixed" }
        while runtime.saver.hasPending { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try await store.load(id).body.lines[2].text == "Line two, fixed")
    }

    // spec: fillers R2 note R20: while Hide filler words is on, the transcript shows each line without its filler words and
    // leaves out a line of nothing else; Edit text opens on the words as saved, filler words too, and saves what the field
    // holds; turned off, every word shows again. Through the rows' own accessibility actions; no input is sent.
    @Test(.timeLimit(.minutes(1))) func theTranscriptHidesFillerWordsAndAnEditTakesTheSavedWords() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 9000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = [NoteLine(id: "l0", speaker: "me", startMs: 0, endMs: 400, text: "Um, we ship on Friday."),
                           NoteLine(id: "l1", speaker: "me", startMs: 1000, endMs: 1400, text: "Uh..."),
                           NoteLine(id: "l2", speaker: "me", startMs: 2000, endMs: 2400, text: "Thanks.")]
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let model = runtime.transcription.transcript
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func labels() -> [String] { accessibilityNodes(window).map(\.label).filter { $0.hasPrefix("0:0") } }
        try await until { labels().contains("0:02, Me, Thanks.") }
        #expect(labels().contains("0:00, Me, We ship on Friday.") && !labels().contains { $0.hasPrefix("0:01,") })
        #expect(performAccessibilityAction(window, label: "0:00", action: S.noteLineEdit()))
        try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == "Um, we ship on Friday." } ?? false }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Um, we ship on Monday.", replacementRange: NSRange(location: NSNotFound, length: 0))
        window.makeFirstResponder(nil) // clicking away saves
        try await until { model.lines[0].text == "Um, we ship on Monday." }
        try await until { labels().contains("0:00, Me, We ship on Monday.") }
        #expect(labels().contains("0:00, Me, We ship on Monday."))
        try await runtime.appSettings.update { $0.hideFillers = false }
        try await until { labels().contains("0:01, Me, Uh...") }
        #expect(labels().contains("0:00, Me, Um, we ship on Monday.") && labels().contains("0:01, Me, Uh..."))
    }

    // spec: note R12 R18 R19 R20: Quit ends a title, a line's words and a speaker's name still being typed, as Return would,
    // and waits for their saves, with no My notes text pending. Typed through the fields' own editors and asked through
    // Quit's own steps (`quitMustWait`, `settleBeforeQuit`); no input is sent.
    @Test(.timeLimit(.minutes(1))) func quitSavesTheEditsStillBeingTyped() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 9000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "p2", name: "Person 2", color: 1, isMe: false)]
        note.body.lines = (0..<6).map { (n: Int) -> NoteLine in
            let start = Int64(n * 1000)
            return NoteLine(id: "l\(n)", speaker: n % 2 == 0 ? "me" : "p2", startMs: start, endMs: start + 400, text: "Line \(n)")
        }
        try await store.save(note)
        let id = note.header.id
        await runtime.library.reload(); await runtime.library.select(id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func typeInto(_ target: NSWindow, from old: String, _ text: String) async throws {
            try await until { (target.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == old } ?? false }
            let editor = try #require(target.firstResponder as? NSTextView)
            editor.selectAll(nil); editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(!runtime.saver.hasPending, "the words are only in the field")
        }
        func quit() async {
            #expect(quitMustWait(runtime), "Quit has the open edit to save")
            #expect(await settleBeforeQuit(runtime: runtime) { Issue.record("asked about My notes"); return .quitAnyway })
        }
        // The title.
        runtime.library.rename(id)
        try await typeInto(window, from: "t", "Title at Quit")
        await quit()
        #expect(try await store.load(id).header.title == "Title at Quit")
        // A line's words.
        try await until { accessibilityNodes(window).contains { $0.label.hasPrefix("0:02,") } }
        #expect(performAccessibilityAction(window, label: "0:02", action: S.noteLineEdit()))
        try await typeInto(window, from: "Line 2", "Line two at Quit")
        await quit()
        #expect(try await store.load(id).body.lines[2].text == "Line two at Quit")
        // A speaker's name, in its popover.
        #expect(performAccessibilityAction(window, label: "0:01", action: S.noteSpeakerRename()))
        try await until { NSApp.windows.contains { $0 !== window && $0.isVisible && String(describing: type(of: $0)).contains("Popover") } }
        let popover = try #require(NSApp.windows.first { $0 !== window && $0.isVisible && String(describing: type(of: $0)).contains("Popover") })
        try await typeInto(popover, from: "Person 2", "Anna")
        await quit()
        #expect(try await store.load(id).body.speakers.first { $0.id == "p2" }?.name == "Anna")
    }
}
