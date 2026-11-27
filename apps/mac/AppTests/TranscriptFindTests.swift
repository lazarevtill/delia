import AppKit
import DeliaCore
import DeliaStore
import Foundation
import SwiftUI
import Testing

// Find in a note's transcript (docs/specs/note.md R26): the bar's state as the lines change, and the bar on the note page in
// a window of the test process, through Find…'s own action, the field's own editor and the buttons' own accessibility
// presses. No keyboard or mouse input is sent.

/// Pumps the main queue until `done` holds, or records an issue at the caller's line once 20 s pass.
@MainActor private func until(_ done: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while !done(), ContinuousClock.now < deadline {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try await Task.sleep(for: .milliseconds(20))
    }
    if !done() { Issue.record("not reached in 20 s", sourceLocation: sourceLocation) }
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

private func line(_ id: String, _ startMs: Int64, _ text: String) -> NoteLine { NoteLine(id: id, speaker: "me", startMs: startMs, endMs: startMs + 1, text: text) }

@MainActor @Suite(.serialized) struct TranscriptFindTests {
    // spec: note R26 fillers R2: the matches are found again as lines arrive, change or are replaced, in the words shown;
    // the current one stays the one it was; the first to arrive while there was none is read out and brought into view, and
    // one that changes only the total is not; a new text goes to its first match; Next and Previous wrap; the counter
    @Test func theFindFollowsTheLinesAndReadsOutOnlyWhatTheUserDid() {
        let find = TranscriptFind()
        var said: [String] = []
        find.announce = { said.append($0) }
        find.lines([line("a", 0, "Um, the plan"), line("b", 10, "No")], fillers: ["um"], of: "n")
        find.start("n")
        #expect(find.open && find.counter == "" && said.isEmpty, "nothing typed, nothing read out")
        find.type("um")
        #expect(find.counter == S.noteFindNone() && said == [S.noteFindNone()], "the filler words hidden are not found")
        find.type("plan")
        #expect(find.counter == S.noteFindCount("1", "1") && find.current == Find.Match(line: "a", startMs: 0, range: 4..<8))
        let reveals = find.revealRequests
        // A live line with a match later: only the total changes, nothing is read out or moved.
        find.lines([line("a", 0, "Um, the plan"), line("b", 10, "No"), line("c", 20, "Plan B")], fillers: ["um"], of: "n")
        #expect(find.counter == S.noteFindCount("1", "2") && said.count == 2 && find.revealRequests == reveals)
        find.go(1); find.go(1)
        #expect(find.counter == S.noteFindCount("1", "2") && said.suffix(2) == [S.noteFindCount("2", "2"), S.noteFindCount("1", "2")], "wrapping")
        find.go(-1)
        #expect(find.current?.line == "c")
        // A line arrives before the current one: it stays the one it was.
        find.lines([line("z", 0, "plan"), line("a", 0, "Um, the plan"), line("c", 20, "Plan B")], fillers: ["um"], of: "n")
        #expect(find.current?.line == "c" && find.counter == S.noteFindCount("3", "3"))
        // The final transcript replaces every line: the first match from the current one's start and place on, else the last.
        find.lines([line("f1", 0, "plan"), line("f2", 15, "a plan")], fillers: ["um"], of: "n")
        #expect(find.current?.line == "f2" && find.counter == S.noteFindCount("2", "2"))
        // Hide filler words turned off: the words as shown again, the match now further in.
        find.lines([line("f1", 0, "plan"), line("f2", 15, "um a plan")], fillers: nil, of: "n")
        #expect(find.current == Find.Match(line: "f2", startMs: 15, range: 5..<9))
        // A text that finds nothing, then the first match to arrive: read out and brought into view.
        find.type("zebra")
        let before = said.count, revealed = find.revealRequests
        find.lines([line("f1", 0, "plan"), line("f2", 15, "um a plan"), line("f3", 30, "a zebra")], fillers: nil, of: "n")
        #expect(said.count == before + 1 && said.last == S.noteFindCount("1", "1") && find.revealRequests == revealed + 1)
        // White space alone finds nothing and the counter stays empty.
        find.type("   ")
        #expect(find.found.isEmpty && find.counter == "")
    }

    // spec: note R26: the bar never finds in speaker names or times; closing takes its marks off and the bar opened again starts
    // on the match it was on; another note starts it closed and empty, and the lines of another note are never found in
    @Test func theBarFindsOnlyTheNotesWordsAndKeepsItsPlaceWhileTheNoteShows() {
        let find = TranscriptFind()
        find.announce = { _ in }
        find.lines([line("a", 7000, "Shall we start?"), line("b", 14000, "Yes, we start now.")], fillers: nil, of: "n")
        find.start("n")
        for name in ["Me", "0:07"] { find.type(name); #expect(find.found.isEmpty, "\(name)") }
        find.type("start"); find.go(1)
        #expect(find.current?.line == "b" && find.marks["b"] == [Find.Mark(range: 8..<13, current: true)])
        find.close()
        #expect(!find.open && find.marks.isEmpty && find.found.isEmpty && find.query == "start")
        find.start("n")
        #expect(find.current?.line == "b" && find.counter == S.noteFindCount("2", "2"))
        find.show(note: "other")
        #expect(!find.open && find.query.isEmpty)
        find.start("other"); find.type("start")
        #expect(find.found.isEmpty, "the lines are note n's")
    }

    // spec: note R26 shortcuts R7: Find… shows the transcript and opens its bar with the cursor in the field; typed words are
    // counted and marked; Next, Return and Previous move and wrap; Escape closes it, giving the focus back to My notes; Find…
    // again opens it on its match with its text selected; Close closes it; a draft has no Find…
    @Test func findOpensTheBarWithTheCursorInItsFieldAndEscapeGivesTheFocusBack() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "Planning", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 61000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = [line("l0", 0, "Shall we start with the launch plan?"), line("l1", 7000, "Let's keep it simple: one plan for now.")]
        try await store.save(note)
        await runtime.library.select(note.header.id)
        runtime.ui.showTranscript = false
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let find = runtime.ui.find
        var said: [String] = []
        find.announce = { said.append($0) }; find.keyWindow = { window }
        func nodes() -> [AccessibilityNode] { accessibilityNodes(window) }
        func texts() -> [String] { nodes().flatMap { [$0.label, $0.value] } }
        func editor() -> NSTextView? { (window.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0 : nil } }
        // The cursor in My notes first, where Escape gives it back.
        try await until { window.contentView.flatMap(myNotes) != nil }
        let notes = try #require(window.contentView.flatMap(myNotes))
        window.makeFirstResponder(notes)
        try await until { window.firstResponder === notes }
        #expect(findCommandEnabled(runtime) && !findStepEnabled(runtime))
        findCommand(runtime)
        try await until { editor() != nil && nodes().contains { $0.role == "AXTextField" && $0.label == S.noteFind() } }
        #expect(nodes().contains { $0.role == "AXTextField" && $0.label == S.noteFind() }, "\(nodes().filter { $0.role.contains("Text") }.map(\.line))")
        #expect(runtime.ui.showTranscript && find.open && editor() != nil, "the transcript shows with the bar, the cursor in its field")
        let field = try #require(editor())
        field.insertText("plan", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await until { texts().contains(S.noteFindCount("1", "2")) }
        #expect(find.query == "plan" && said.last == S.noteFindCount("1", "2") && findStepEnabled(runtime))
        #expect(pressAccessibilityElement(window, label: S.noteFindNext()))
        try await until { texts().contains(S.noteFindCount("2", "2")) }
        field.doCommand(by: #selector(NSResponder.insertNewline(_:))) // Return, as the key gives it to the field
        try await until { texts().contains(S.noteFindCount("1", "2")) }
        #expect(pressAccessibilityElement(window, label: S.noteFindPrevious()))
        try await until { texts().contains(S.noteFindCount("2", "2")) }
        #expect(said.suffix(3) == [S.noteFindCount("2", "2"), S.noteFindCount("1", "2"), S.noteFindCount("2", "2")])
        field.doCommand(by: #selector(NSResponder.cancelOperation(_:))) // Escape
        try await until { !find.open && !nodes().contains { $0.label == S.noteFind() } && window.firstResponder === notes }
        #expect(window.firstResponder === notes, "the focus is back in My notes, not \(String(describing: window.firstResponder)), \((window.firstResponder as? NSTextView)?.isFieldEditor == true ? "a field" : "no field")")
        find.keyWindow = { nil } // Find… from where no view had the cursor: Close then leaves it to no text
        findCommand(runtime)
        try await until { editor().map { $0.string == "plan" && $0.selectedRange() == NSRange(location: 0, length: 4) } ?? false }
        #expect(editor()?.selectedRange() == NSRange(location: 0, length: 4), "the text kept, selected")
        #expect(find.counter == S.noteFindCount("2", "2"), "on the match it was on")
        editor()?.setSelectedRange(NSRange(location: 4, length: 0))
        findCommand(runtime) // Find… again, the cursor in the field: its text selected again
        try await until { editor()?.selectedRange() == NSRange(location: 0, length: 4) }
        #expect(editor()?.isContinuousSpellCheckingEnabled == false && editor()?.isAutomaticSpellingCorrectionEnabled == false)
        #expect(pressAccessibilityElement(window, label: S.noteFindClose()))
        try await until { !find.open && !nodes().contains { $0.label == S.noteFind() } && window.firstResponder === window }
        #expect(window.firstResponder === window, "the gone field keeps no cursor, not \(String(describing: window.firstResponder))")
        let draft = try #require(await runtime.library.newNote())
        try await until { runtime.library.selected?.header.id == draft.header.id }
        #expect(!findCommandEnabled(runtime), "a draft has nothing to find")
    }

    // spec: note R26: the current match, far down a long transcript, is brought into view through the viewport, and the cursor
    // stays in the field
    @Test func theCurrentMatchIsBroughtIntoView() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "Long", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 1000 + 400 * 500
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<400).map { line("l\($0)", Int64($0 * 500), $0 == 300 ? "The zebra crossing" : "Line \($0)") }
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let viewport = runtime.viewport, find = runtime.ui.find
        find.announce = { _ in }
        try await until { viewport.frames["l0"] != nil && window.contentView.flatMap(myNotes) != nil }
        // The cursor in My notes first, so the field editor that takes it next is the find field's.
        window.makeFirstResponder(try #require(window.contentView.flatMap(myNotes)))
        findCommand(runtime)
        try await until { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        let field = try #require(window.firstResponder as? NSTextView)
        field.insertText("zebra", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await until { viewport.frames["l300"].map { viewport.visible.contains($0) } ?? false }
        let parts: [String] = ["current \(String(describing: find.current))", "reveals \(find.revealRequests)", "visible \(viewport.visible)",
                               "frames \(viewport.frames.count)", "pending \(String(describing: viewport.pending))",
                               "requested \(String(describing: viewport.requestedY))", "first \(viewport.firstVisibleID ?? "-")",
                               "content \(viewport.contentHeight)", "responder \(String(describing: window.firstResponder))"]
        let state = parts.joined(separator: " ")
        let row = try #require(viewport.frames["l300"], "\(state)")
        #expect(viewport.visible.contains(row), "the match's line is in view")
        #expect(abs(row.midY - viewport.visible.midY) < viewport.visible.height / 4, "near the middle")
        #expect(window.firstResponder === field, "the cursor stays in the field")
    }
}

/// My notes' editor: the window's text view that is no field editor.
@MainActor private func myNotes(_ view: NSView) -> NSTextView? {
    if let text = view as? NSTextView, !text.isFieldEditor { return text }
    return view.subviews.lazy.compactMap(myNotes).first
}
