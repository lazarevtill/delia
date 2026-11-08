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
