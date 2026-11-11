import AppKit
import DeliaCore
import DeliaStore
import Foundation
import SwiftUI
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

// spec: note R12 R16: the note page takes the new draft's cursor mark when it shows that note, hydrating the editor is
// not typing, and what is typed is saved, also when the page goes away
@MainActor @Test(.timeLimit(.minutes(1))) func notePageTakesTheCursorMarkAndRecordsOnlyTyping() async throws {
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

// spec: note R18: Rename opens the note with its title being edited; clicking away saves what was typed, into the note
// it was typed in, and a blank title goes back to the one before. Typed through the field's own editor in a window of the
// test process; no desktop input is sent.
@MainActor @Test(.timeLimit(.minutes(1))) func theTitleIsEditedInPlaceAndSavedOnlyWhenItChanged() async throws {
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
    let window = show(NotesPage(library: runtime.library), width: 320, height: 480)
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
