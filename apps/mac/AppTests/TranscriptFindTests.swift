import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import SwiftUI
import Testing

// Find in a note's transcript (docs/specs/note.md R26): the bar's state as the lines change, and the bar on the note page in
// a window of the test process, through Find…'s own action, the field's own editor and the buttons' own accessibility
// presses. No keyboard or mouse input is sent.

/// Pumps the main queue until `done` holds, or records an issue at the caller's line, with `state`, once 20 s pass.
@MainActor private func until(_ done: () -> Bool, _ state: () -> String = { "" }, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while !done(), ContinuousClock.now < deadline {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try await Task.sleep(for: .milliseconds(20))
    }
    if !done() { Issue.record("not reached in 20 s \(state())", sourceLocation: sourceLocation) }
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

    // spec: note R26: a match that returns after the lines had none, as a line changed and changed back, is a first match: it is
    // current, read out and brought into view
    @Test func aMatchThatReturnsAfterNoneIsReadOutAndBroughtIntoView() {
        let find = TranscriptFind()
        var said: [String] = []
        find.announce = { said.append($0) }
        let with = [line("a", 0, "The plan"), line("b", 10, "Other")], without = [line("a", 0, "The idea"), line("b", 10, "Other")]
        find.lines(with, fillers: nil, of: "n")
        find.start("n"); find.type("plan")
        #expect(find.counter == S.noteFindCount("1", "1"))
        find.lines(without, fillers: nil, of: "n")
        #expect(find.counter == S.noteFindNone() && find.current == nil)
        let before = said.count, reveals = find.revealRequests
        find.lines(with, fillers: nil, of: "n")
        #expect(find.current?.line == "a" && said.count == before + 1 && said.last == S.noteFindCount("1", "1") && find.revealRequests == reveals + 1)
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
        #expect(find.current?.line == "b" && find.marks["b"]?.marks == [Find.Mark(range: 8..<13, current: true)])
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
        find.announce = { said.append($0) }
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
        window.makeFirstResponder(nil) // Find… from where no view had the cursor: Close then leaves it to no text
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
        // A match in view is not moved: the line a little under the top, Next on the one match leaves the page where it is.
        viewport.restore(.anchor(lineID: "l300", offset: -40), lines: runtime.transcription.transcript.lines)
        try await until { viewport.pending == nil && viewport.requestedY == nil && viewport.frames["l300"].map { viewport.visible.contains($0) } ?? false }
        let top = viewport.visible.minY, reveals = find.revealRequests
        find.go(1)
        try await turns(20)
        #expect(find.revealRequests == reveals + 1 && viewport.pending == nil && abs(viewport.visible.minY - top) < 1, "the page kept its place")
    }

    // spec: note R26: the current match is brought into view where its line's words lay it out: on the hundredth of a line's
    // own breaks, and again after Next further down the same line, in a long line that wraps, and on a line's first line
    @Test func theMatchIsBroughtIntoViewWhereItsWordsLayItOut() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        // A hundred short lines of its own, then a long one that wraps: the first match is far lower than its share of letters.
        let broken = String(repeating: "x\n", count: 100) + "needle " + String(repeating: "word ", count: 2000) + "needle"
        let wrapped = String(repeating: "word ", count: 600) + "needle end"
        var note = try await store.create(startMs: 1000, title: "Long", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 1000 + 300 * 500
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        let special: [Int: String] = [150: broken, 200: wrapped, 250: "needle and the rest"]
        var lines: [NoteLine] = []
        for i in 0..<300 { lines.append(line("l\(i)", Int64(i * 500), special[i] ?? "Line \(i)")) }
        note.body.lines = lines
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let viewport = runtime.viewport, find = runtime.ui.find
        find.announce = { _ in }
        func matchShown() -> Bool { findMatchShown(runtime) }
        try await until { viewport.frames["l0"] != nil && window.contentView.flatMap(myNotes) != nil }
        window.makeFirstResponder(try #require(window.contentView.flatMap(myNotes)))
        findCommand(runtime)
        try await until { findEditor(window) != nil }
        try #require(findEditor(window)).insertText("needle", replacementRange: NSRange(location: NSNotFound, length: 0))
        for (step, line) in [(0, "l150"), (1, "l150"), (2, "l200"), (3, "l250")] {
            if step > 0 { find.go(1) }
            try await until { find.current?.line == line && matchShown() }
            #expect(find.current?.line == line && matchShown(), "match \(step + 1) in view")
        }
    }

    // spec: note R26 fillers R2: after Hide filler words lays the transcript out again with Find open, a marked line with no
    // filler words, whose layout did not change, is measured again, so Next places its matches where its words lay them out
    @Test func aMatchIsPlacedByItsLayoutAfterFillerWordsAreShownOrHidden() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        // Lines of its own, then a wrapped tail, all shorter than the view, so the line stays on screen as it is laid out again.
        let broken = String(repeating: "x\n", count: 12) + "needle " + String(repeating: "word ", count: 60) + "needle"
        var note = try await store.create(startMs: 1000, title: "Long", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 1000 + 300 * 500
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        var lines: [NoteLine] = []
        for i in 0..<300 { lines.append(line("l\(i)", Int64(i * 500), i == 150 ? broken : "Line \(i)")) }
        note.body.lines = lines
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let viewport = runtime.viewport, find = runtime.ui.find
        find.announce = { _ in }
        func matchShown() -> Bool { findMatchShown(runtime) }
        try await until { viewport.frames["l0"] != nil && window.contentView.flatMap(myNotes) != nil }
        window.makeFirstResponder(try #require(window.contentView.flatMap(myNotes)))
        findCommand(runtime)
        try await until { findEditor(window) != nil }
        try #require(findEditor(window)).insertText("needle", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await until(matchShown)
        // Filler words shown: the transcript is laid out again, this line's words unchanged.
        let opened = viewport.openGeneration
        try await runtime.appSettings.update { $0.hideFillers = !$0.hideFillers }
        try await until { viewport.openGeneration > opened && viewport.pending == nil }
        for step in 1...2 {
            find.go(1)
            try await until(matchShown)
            #expect(matchShown(), "Next \(step): the match where its words lay it out")
        }
    }

    // spec: note R26: a tall line seen before, far off screen now with nothing changed since, its row's frame kept from then:
    // a match deep in its own line breaks is placed from its words as laid out once the row is made again, not from its share
    // of the row's old frame
    @Test func aMatchDeepInATallLineSeenBeforeIsPlacedByItsWords() async throws {
        let broken = String(repeating: "x\n", count: 100) + "needle " + String(repeating: "word ", count: 2000)
        let (runtime, window, id, dir) = try await transcriptWindow([150: broken], width: 600)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport, lines = runtime.transcription.transcript.lines
        for (line, seen) in [("l150", true), ("l290", false)] { // the line seen, then the view far below it
            viewport.restore(.anchor(lineID: line, offset: 0), lines: lines)
            try await until { viewport.pending == nil && viewport.frames["l150"].map { viewport.visible.intersects($0) == seen } ?? false }
        }
        #expect(viewport.wordsFrames["l150"] == nil, "no words measured while nothing was marked")
        runtime.ui.find.start(id); runtime.ui.find.type("needle")
        try await until({ findMatchShown(runtime) }, { findState(runtime) })
        try await turns(10)
        #expect(findMatchShown(runtime), "the match where its words lay it out: \(findState(runtime))")
    }

    // spec: note R26: a long line laid out with its match before the transcript narrowed, far off screen now, its words' frame
    // kept from the wider layout: Previous places the match from its words as laid out at the new width
    @Test func aMatchInALineLaidOutAtAnotherWidthIsPlacedByItsWordsNow() async throws {
        let wrapped = String(repeating: "word ", count: 2000) + "needle"
        let (runtime, window, id, dir) = try await transcriptWindow([150: wrapped, 200: "needle far below"], width: 600)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport, find = runtime.ui.find
        find.start(id); find.type("needle")
        try await until({ find.current?.line == "l150" && findMatchShown(runtime) }, { findState(runtime) })
        find.go(1)
        try await until({ find.current?.line == "l200" && findMatchShown(runtime) }, { findState(runtime) })
        let wide = try #require(viewport.wordsFrames["l150"]).width, visible = viewport.visible.width
        window.setContentSize(NSSize(width: 340, height: 600))
        try await until { viewport.visible.width < visible - 100 && viewport.pending == nil }
        try await turns(10)
        #expect(viewport.wordsFrames["l150"]?.width == wide, "the line's words keep their wider frame while off screen")
        find.go(-1)
        try await until({ find.current?.line == "l150" && viewport.wordsFrames["l150"].map { $0.width < wide } == true && findMatchShown(runtime) }, { findState(runtime) })
        try await turns(10)
        #expect(findMatchShown(runtime), "the match where its words lay it out at the new width: \(findState(runtime))")
    }

    // spec: note R26: once the match is placed from its words as laid out, a scroll by the reader stays: a later layout of the
    // line's words, as the transcript narrowing, moves nothing
    @Test func aScrollAfterTheMatchIsPlacedIsNotUndone() async throws {
        let broken = String(repeating: "x\n", count: 100) + "needle " + String(repeating: "word ", count: 2000)
        let (runtime, window, id, dir) = try await transcriptWindow([150: broken], width: 600)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport
        runtime.ui.find.start(id); runtime.ui.find.type("needle")
        try await until { findMatchShown(runtime) }
        try await turns(10)
        // The reader scrolls up, through the transcript's own scroll view, until the match is out of view.
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        let scroll = try #require(window.contentView.flatMap { scrolls($0).first })
        let from = viewport.visible.minY
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: scroll.contentView.bounds.minY - 500))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await until { abs(viewport.visible.minY - (from - 500)) <= 1 }
        try await turns(10)
        // The reader's place in the line: the lazy stack places the line itself again by its own estimates of the rows above.
        func read() -> CGFloat? { viewport.frames["l150"].map { viewport.visible.minY - $0.minY } }
        let place = try #require(read()), wide = try #require(viewport.wordsFrames["l150"]).width
        window.setContentSize(NSSize(width: 340, height: 600))
        try await until { viewport.wordsFrames["l150"].map { $0.width < wide } == true }
        try await turns(20)
        // The rows' new layout can move the view a few points; bringing the match back would move it hundreds.
        #expect(read().map { abs($0 - place) < 50 } == true && viewport.pending == nil && !findMatchShown(runtime),
                "the reader's place: \(String(describing: read())), not \(place)")
    }

    // spec: note R26 recording R34: a match at the end of a tall last line, whose middle is below the last place the view can
    // scroll to, is brought into view at the transcript's end, and its restore ends there: the reader's next scroll stays
    @Test func aMatchAtTheEndOfATallLastLineEndsItsRestoreAtTheEnd() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        let broken = String(repeating: "x\n", count: 100) + "needle " + String(repeating: "word ", count: 2000) + "needle"
        var note = try await store.create(startMs: 1000, title: "Long", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 1000 + 300 * 500
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<300).map { line("l\($0)", Int64($0 * 500), $0 == 299 ? broken : "Line \($0)") }
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let viewport = runtime.viewport, find = runtime.ui.find
        find.announce = { _ in }
        try await until { viewport.frames["l0"] != nil && window.contentView.flatMap(myNotes) != nil }
        window.makeFirstResponder(try #require(window.contentView.flatMap(myNotes)))
        findCommand(runtime)
        try await until { findEditor(window) != nil }
        try #require(findEditor(window)).insertText("needle", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await until({ findMatchShown(runtime) }, { findState(runtime) })
        find.go(1)
        try await until({ (find.current?.range.lowerBound ?? 0) > 1000 && findMatchShown(runtime) }, { findState(runtime) })
        try await turns(10)
        // The reader scrolls up, through the transcript's own scroll view.
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        let content = try #require(window.contentView)
        let scroll = try #require(scrolls(content).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        let read = viewport.visible.minY - 500
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: scroll.contentView.bounds.minY - 500))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await turns(20)
        #expect(abs(viewport.visible.minY - read) <= 1 && viewport.pending == nil, "the reader's place: \(read), not \(findState(runtime))")
    }

    // spec: note R26: a match in a line whose words are being edited, which shows no marked words to measure, is placed once by
    // its share of the line; the reader's scroll after that stays when the edit ends and the line's marked words appear
    @Test func aMatchInALineBeingEditedIsPlacedOnceAndLeftThere() async throws {
        // A long line near the start, on screen as the window opens, whose match lies far down its words.
        let broken = String(repeating: "x\n", count: 100) + "needle " + String(repeating: "word ", count: 2000)
        let (runtime, window, id, dir) = try await transcriptWindow([10: broken], width: 600, editable: true)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport
        // The line's words opened for editing through its own action, as a click opens them.
        let time = clockText(5_000)
        try await until({ accessibilityNodes(window).contains { $0.label.hasPrefix(time + ",") } },
                        { accessibilityNodes(window).map { "\($0.role) \($0.label.prefix(14))" }.joined(separator: " | ") })
        #expect(performAccessibilityAction(window, label: time, action: S.noteLineEdit()))
        try await until { runtime.ui.openEdits["line " + id] != nil }
        runtime.ui.find.start(id); runtime.ui.find.type("needle")
        try await until({ runtime.ui.find.current?.line == "l10" && viewport.pending == nil }, { findState(runtime) })
        try await turns(10)
        // The reader scrolls down, through the transcript's own scroll view, then the edit ends with the words unchanged.
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        let scroll = try #require(window.contentView.flatMap { scrolls($0).first })
        let from = viewport.visible.minY
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: scroll.contentView.bounds.minY + 500))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await until { abs(viewport.visible.minY - (from + 500)) <= 1 }
        try await turns(10)
        let read = viewport.visible.minY
        let finish = try #require(runtime.ui.openEdits["line " + id])
        finish()
        try await until({ viewport.wordsFrames["l10"] != nil && viewport.pending == nil }, { findState(runtime) })
        try await turns(20)
        #expect(abs(viewport.visible.minY - read) < 50 && viewport.pending == nil && !findMatchShown(runtime),
                "the reader's place: \(viewport.visible.minY), not \(read): \(findState(runtime))")
    }

    // spec: note R26: a match already in view that becomes current while the restore to a far match is still under way, as the
    // next keystroke's can, ends that restore: nothing is left asking for the far match, and the view stays on the match in view
    @Test func aMatchInViewEndsTheRestoreToAFarOneStillUnderWay() async throws {
        let (runtime, window, id, dir) = try await transcriptWindow([8: "needle near", 250: "needle far"], width: 600)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport, find = runtime.ui.find
        // The view's own geometry first, as a reader's scroll gives it, so the match near the start is seen in view.
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        let scroll = try #require(window.contentView.flatMap { scrolls($0).first })
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: scroll.contentView.bounds.minY + 1))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await until { viewport.visible.height > 0 && viewport.frames["l8"].map { viewport.visible.contains($0) } == true }
        find.start(id); find.type("needle")
        try await until({ find.current?.line == "l8" && findMatchShown(runtime) }, { findState(runtime) })
        try await turns(10)
        // The scrolls the restore to the far match asks are held back, as ones queued that have not run yet.
        var held: [CGFloat] = []
        viewport.scroll = { held.append($0) }
        find.go(1)
        try await until({ if case .anchor(lineID: "l250", offset: _)? = viewport.pending { return true } else { return false } }, { findState(runtime) })
        find.go(1) // back to the match in view, the far restore not done
        try await until { find.current?.line == "l8" && find.servedReveal == find.revealRequests }
        try await turns(10)
        #expect(!held.isEmpty && viewport.pending == nil && viewport.requestedY == nil && findMatchShown(runtime), "\(findState(runtime))")
    }

    // spec: note R26: a text that finds nothing, typed while the restore to the match of the text before is still under way, ends
    // that restore: nothing is left asking for the old match, and the view stays where it was
    @Test func aTextThatFindsNothingEndsTheRestoreToTheMatchBefore() async throws {
        let (runtime, window, id, dir) = try await transcriptWindow([250: "needle far"], width: 600)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport, find = runtime.ui.find
        // The view's own geometry first, as a reader's scroll gives it.
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        let scroll = try #require(window.contentView.flatMap { scrolls($0).first })
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: scroll.contentView.bounds.minY + 1))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await until { viewport.visible.height > 0 }
        find.start(id)
        try await turns(10)
        let top = viewport.visible.minY
        // The scrolls the restore to the far match asks are held back, as ones queued that have not run yet.
        var held: [CGFloat] = []
        viewport.scroll = { held.append($0) }
        find.type("needle f")
        try await until({ if case .anchor(lineID: "l250", offset: _)? = viewport.pending { return true } else { return false } }, { findState(runtime) })
        find.type("needle fx") // the next keystroke finds nothing
        try await until { find.counter == S.noteFindNone() }
        try await turns(10)
        #expect(!held.isEmpty && viewport.pending == nil && viewport.requestedY == nil && abs(viewport.visible.minY - top) < 1, "\(findState(runtime))")
    }

    // spec: note R26: a transcript made again, as when it moves between the inspector and the page, keeps the reader's place;
    // a find made while no transcript showed is brought into view once one appears
    @Test func aTranscriptMadeAgainKeepsTheReadersPlace() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "Long", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 1000 + 400 * 500
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<400).map { line("l\($0)", Int64($0 * 500), $0 == 300 ? "The zebra crossing" : "Line \($0)") }
        try await store.save(note)
        let id = note.header.id
        await runtime.library.select(id)
        let viewport = runtime.viewport, find = runtime.ui.find, model = runtime.transcription.transcript
        find.announce = { _ in }
        try await until { model.noteID == id && model.lines.count == 400 }
        find.lines(model.lines, fillers: nil, of: id)
        find.start(id); find.type("zebra") // Find… before any transcript shows
        let window = show(TranscriptView(runtime: runtime, noteID: id), width: 340, height: 600)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func matchSeen() -> Bool { viewport.frames["l300"].map { viewport.visible.intersects($0) } ?? false }
        try await until { matchSeen() && viewport.pending == nil }
        #expect(matchSeen(), "the find made before the view is shown once it appears")
        // The match's line is placed again once its row measures, a turn or two later; that is over before the reader scrolls.
        try await turns(20)
        // The view goes, the reader's place is kept at line 20 (as their scroll would keep it), and the view is made again.
        window.contentView = NSView()
        try await turns(10)
        viewport.keep(id, at: model.lines[20])
        window.contentView = NSHostingView(rootView: TranscriptView(runtime: runtime, noteID: id))
        try await until { viewport.pending == nil && viewport.requestedY == nil && viewport.firstVisibleID == "l20" }
        try await turns(20)
        #expect(viewport.firstVisibleID == "l20" && !matchSeen(), "the reader's place, not the match: \(viewport.firstVisibleID ?? "-")")
    }

    // spec: note R26: a match near the end of a row taller than the view, which has no frame yet, is brought into view once the
    // row measures, at its place in the row, not at the row's top
    @Test func aMatchNearTheEndOfATallRowNotMeasuredYetIsBroughtIntoView() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        let tall = String(repeating: "and so we talked about the plan again ", count: 80) + "zebra end"
        var note = try await store.create(startMs: 1000, title: "Long", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 1000 + 400 * 500
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<400).map { line("l\($0)", Int64($0 * 500), $0 == 300 ? tall : "Line \($0)") }
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let viewport = runtime.viewport, find = runtime.ui.find
        find.announce = { _ in }
        try await until { viewport.frames["l0"] != nil && window.contentView.flatMap(myNotes) != nil }
        #expect(viewport.frames["l300"] == nil, "the row has no frame yet")
        window.makeFirstResponder(try #require(window.contentView.flatMap(myNotes)))
        findCommand(runtime)
        try await until { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        try #require(window.firstResponder as? NSTextView).insertText("zebra", replacementRange: NSRange(location: NSNotFound, length: 0))
        let share = CGFloat(tall.unicodeScalars.count - 9) / CGFloat(tall.unicodeScalars.count)
        func matchSeen() -> Bool {
            guard let row = viewport.frames["l300"], viewport.pending == nil, row.height > viewport.visible.height else { return false }
            return viewport.visible.insetBy(dx: 0, dy: 10).contains(CGPoint(x: viewport.visible.midX, y: row.minY + row.height * share))
        }
        try await until(matchSeen)
        #expect(matchSeen(), "the match's place in the tall row is in view")
    }

    // spec: note R26 fillers R2: marks are drawn only over the words they were found in: filler words hidden over a marked
    // line, a marked line edited shorter, a same-length edit and a new transcript draw no wrong mark and trap nothing, and once
    // the find runs again the marks are right
    @Test func marksAreDrawnOnlyOverTheWordsTheyWereFoundIn() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        try await runtime.appSettings.update { $0.hideFillers = false }
        var note = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 61000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = [line("fm0", 0, "Um, the plan"), line("fm1", 7000, "Let's keep it simple: one plan for now."), line("fm2", 14000, "Line two")]
        try await store.save(note)
        let id = note.header.id
        await runtime.library.select(id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close(); lineRowMarked = nil }
        NSApp.finishLaunching(); askOwnAccessibility()
        let find = runtime.ui.find, model = runtime.transcription.transcript
        find.announce = { _ in }
        // Every row drawn: its words and the marks over them, which must be none or this query's matches in those very words.
        // The lines' ids are this test's own, as tests running beside it draw rows of their own.
        var drawn: [String: (shown: String, marks: [Find.Mark])] = [:], wrong: [String] = []
        lineRowMarked = { line, shown, marks in
            guard line.hasPrefix("fm") else { return }
            drawn[line] = (shown, marks)
            if !marks.isEmpty, marks.map(\.range) != Find.ranges(shown, "plan") { wrong.append("\(line) \(shown) \(marks.map(\.range))") }
        }
        func shows(_ line: String, _ words: String, _ ranges: [Range<Int>]) -> Bool {
            drawn[line].map { $0.shown.unicodeScalars.elementsEqual(words.unicodeScalars) && $0.marks.map(\.range) == ranges } ?? false
        }
        try await until { window.contentView.flatMap(myNotes) != nil }
        window.makeFirstResponder(try #require(window.contentView.flatMap(myNotes)))
        findCommand(runtime)
        try await until { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        try #require(window.firstResponder as? NSTextView).insertText("plan", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await until { shows("fm0", "Um, the plan", [8..<12]) && shows("fm1", "Let's keep it simple: one plan for now.", [26..<30]) }
        // Filler words hidden over the marked line: “The plan”, eight letters, where the mark was at 8.
        try await runtime.appSettings.update { $0.hideFillers = true }
        try await until { shows("fm0", "The plan", [4..<8]) }
        // The marked line edited shorter, as Edit text saves it.
        func edit(_ line: Int, _ text: String) throws {
            var changed = note; changed.body.lines[line].text = text; note = changed
            model.edited(changed, stamp: try #require(model.stamp(id)))
        }
        try edit(1, "Keep it simple.")
        try await until { shows("fm1", "Keep it simple.", []) && find.found.count == 1 }
        // The same length, other words: no letter of them is marked.
        try edit(0, "Um, the clan")
        try await until { shows("fm0", "The clan", []) && find.found.isEmpty }
        // Transcribe Again: new lines under the same ids.
        let replaced = [line("fm0", 0, "A plan, a plan"), line("fm1", 7000, "Nothing"), line("fm2", 14000, "Line two plan")]
        model.apply(.replace(BuiltTranscript(speakers: note.body.speakers, lines: replaced)), stamp: try #require(model.stamp(id)), wasAtBottom: false, anchor: nil)
        try await until { shows("fm0", "A plan, a plan", [2..<6, 10..<14]) && shows("fm2", "Line two plan", [9..<13]) && shows("fm1", "Nothing", []) }
        #expect(wrong.isEmpty, "\(wrong)")
    }

    // spec: note R26: while the field is edited, its editor checks no spelling, corrects nothing and makes no smart quotes,
    // dashes or replacements; it gives each setting back when the bar closes with nothing to give the cursor to, when the
    // window closes and when another note shows
    @Test func theFieldsEditorSettingsComeBackWhicheverWayTheFieldGoes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var ids: [String] = []
        for title in ["One", "Two"] {
            var note = try await store.create(startMs: 1000, title: title, startLocal: "2026-11-06 10:00", status: .ready)
            note.header.recorded = [.microphone]; note.header.endMs = 61000
            note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
            note.body.lines = [line("l0", 0, "Let's keep it simple: one plan for now.")]
            try await store.save(note); ids.append(note.header.id)
        }
        await runtime.library.reload()
        await runtime.library.select(ids[0])
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let find = runtime.ui.find
        find.announce = { _ in }
        func settings(_ editor: NSTextView) -> [Bool] {
            [editor.isContinuousSpellCheckingEnabled, editor.isAutomaticSpellingCorrectionEnabled, editor.isAutomaticQuoteSubstitutionEnabled,
             editor.isAutomaticDashSubstitutionEnabled, editor.isAutomaticTextReplacementEnabled]
        }
        func set(_ editor: NSTextView, _ on: Bool) {
            editor.isContinuousSpellCheckingEnabled = on; editor.isAutomaticSpellingCorrectionEnabled = on; editor.isAutomaticQuoteSubstitutionEnabled = on
            editor.isAutomaticDashSubstitutionEnabled = on; editor.isAutomaticTextReplacementEnabled = on
        }
        // The editor the field edits with, found once, its settings then all turned on before each Find….
        window.makeFirstResponder(nil)
        findCommand(runtime)
        try await until { findEditor(window) != nil }
        let quieted = try #require(findEditor(window))
        quieted.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await until { !find.open }
        // A plain text field of the window's own, beside the page: the settings the editor has for a field that asks nothing,
        // with those AppKit does not set for each field left all on, are what the find field must give back.
        let plain = NSTextField(string: "plain")
        window.contentView?.addSubview(plain)
        func baseline() throws -> [Bool] {
            set(quieted, true)
            window.makeFirstResponder(plain)
            try #require(window.firstResponder === quieted, "one editor for the window's fields")
            defer { window.makeFirstResponder(nil) }
            return settings(quieted)
        }
        var expected: [Bool] = []
        /// Find… after the plain field: while the find field edits, every setting is off.
        func open() async throws {
            expected = try baseline()
            findCommand(runtime)
            try await until { findEditor(window) === quieted && settings(quieted) == [false, false, false, false, false] }
            #expect(findEditor(window) === quieted && settings(quieted) == [false, false, false, false, false], "quiet while it edits")
        }
        // A click back into the field after the cursor left it: quiet at once, before anything is typed.
        try await open()
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        let findField = try #require(window.contentView.map(fields)?.first { $0.placeholderString == S.noteFind() })
        expected = try baseline() // the cursor leaves the find field for the plain one, and comes back
        window.makeFirstResponder(findField)
        #expect(findEditor(window) === quieted && settings(quieted) == [false, false, false, false, false], "quiet as it takes the cursor back")
        // Close, with nothing to give the cursor to.
        #expect(pressAccessibilityElement(window, label: S.noteFindClose()))
        try await until { !find.open && settings(quieted) == expected }
        #expect(settings(quieted) == expected, "back after Close")
        // Another note shown while the field edits.
        try await open()
        await runtime.library.select(ids[1])
        try await until { !find.open && settings(quieted) == expected }
        #expect(settings(quieted) == expected, "back after another note")
        // The window closing while the field edits, as the app lets its content go.
        try await open()
        window.contentView = nil
        try await until { settings(quieted) == expected }
        #expect(settings(quieted) == expected, "back after the window closed")
    }

    // spec: note R26: a bar made again, as when the transcript moves between the inspector and the page, does not take the
    // cursor: only a Find… does. The bar alone in a window of the test process, its view made again as the page makes it.
    @Test func theBarMadeAgainLeavesTheCursorWhereItIs() async throws {
        let find = TranscriptFind()
        find.announce = { _ in }
        find.lines([line("l0", 0, "One plan for now.")], fillers: nil, of: "n")
        find.start("n")
        let window = show(FindBar(find: find), width: 420, height: 60)
        defer { window.close() }
        var made = 0
        findFieldMade = { made += 1 }
        defer { findFieldMade = nil }
        try await until { findEditor(window) != nil }
        window.makeFirstResponder(nil) // the cursor goes elsewhere, as into My notes
        window.contentView = NSHostingView(rootView: FindBar(find: find))
        try await until { made == 1 }
        try await turns(20)
        #expect(made == 1 && findEditor(window) == nil, "the bar made again, its field takes no cursor")
        find.start("n") // Find… again: the field takes it
        try await until { findEditor(window) != nil }
        #expect(findEditor(window) != nil)
    }

    // spec: note R26: hiding the transcript closes the bar over it, and leaving the note's page forgets the find
    @Test func hidingTheTranscriptClosesTheBarAndLeavingThePageForgetsIt() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 61000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = [line("l0", 0, "One plan for now.")]
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let find = runtime.ui.find
        find.announce = { _ in }
        findCommand(runtime)
        find.type("plan")
        try await until { find.open && find.found.count == 1 }
        runtime.ui.showTranscript = false
        try await until { !find.open }
        #expect(!find.open && find.marks.isEmpty, "the bar closed with the transcript")
        findCommand(runtime)
        try await until { find.open && runtime.ui.showTranscript && find.found.count == 1 }
        runtime.library.selection = .page(.home)
        try await until { find.noteID == nil }
        #expect(find.noteID == nil && !find.open && find.query.isEmpty, "the page left, the find forgotten")
    }

    // spec: note R26 shortcuts R7: as the find field takes and gives up the cursor, text has the cursor and then not, so Move
    // to Trash gives ⌘⌫ to the text and takes it back; read from the state the menu is made of, with no menu updated
    @Test func theTrashKeyFollowsTheFindFieldsCursor() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 61000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = [line("l0", 0, "One plan for now.")]
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let find = runtime.ui.find, ui = runtime.ui
        find.announce = { _ in }
        let focus = TextFocus(window: { window }) { ui.textFocused = $0 } // as the app follows its window
        defer { withExtendedLifetime(focus) {} }
        window.makeFirstResponder(nil) // no text has the cursor to start with
        try await until { !ui.textFocused }
        #expect(trashShortcut(textFocused: ui.textFocused) == KeyboardShortcut(.delete))
        findCommand(runtime)
        try await until { ui.textFocused && findEditor(window) != nil }
        #expect(trashShortcut(textFocused: ui.textFocused) == nil, "the field has the cursor: ⌘⌫ is the text's")
        #expect(pressAccessibilityElement(window, label: S.noteFindClose()))
        try await until { !find.open && !ui.textFocused }
        #expect(trashShortcut(textFocused: ui.textFocused) == KeyboardShortcut(.delete), "closed: ⌘⌫ is Move to Trash's again")
        findCommand(runtime)
        try await until { ui.textFocused && findEditor(window) != nil }
        try #require(findEditor(window)).doCommand(by: #selector(NSResponder.cancelOperation(_:))) // Escape
        try await until { !find.open && !ui.textFocused }
        #expect(trashShortcut(textFocused: ui.textFocused) == KeyboardShortcut(.delete), "after Escape too")
    }

    // spec: note R26: Find… takes the cursor after a line's or a speaker's field had it in a window that closed, after another
    // note showed while the find field had it, and after a window closed while it had it; none of these stops the app
    @Test func findTakesTheCursorAfterFieldsThatHadItWent() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var ids: [String] = []
        for title in ["One", "Two"] {
            var note = try await store.create(startMs: 1000, title: title, startLocal: "2026-11-06 10:00", status: .ready)
            note.header.recorded = [.microphone]; note.header.endMs = 61000
            note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
            note.body.lines = [line("l0", 7000, "One plan for now.")]
            try await store.save(note); ids.append(note.header.id)
        }
        await runtime.library.reload()
        await runtime.library.select(ids[0])
        let find = runtime.ui.find
        find.announce = { _ in }
        var window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        NSApp.finishLaunching(); askOwnAccessibility()
        func findField() -> Bool {
            (window.firstResponder as? NSTextView).map { $0.isFieldEditor && ($0.delegate as? NSTextField)?.placeholderString == S.noteFind() } ?? false
        }
        /// The window closed as the app closes it, its content let go, and a new one opened on the page.
        func reopen() async throws {
            window.contentView = nil; window.close()
            window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
            try await until { window.contentView.flatMap(myNotes) != nil }
        }
        func findOpens() async throws {
            findCommand(runtime)
            try await until(findField)
            #expect(findField(), "the find field has the cursor")
        }
        try await until { accessibilityNodes(window).contains { $0.label.hasPrefix("0:07,") } }
        // A line's words being edited when the window closes.
        #expect(performAccessibilityAction(window, label: "0:07", action: S.noteLineEdit()))
        // The line's field, with the cursor in it: its own focus gives it, else the test does, as a click would.
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        try await until { window.contentView.map(fields)?.contains { $0.stringValue == "One plan for now." } ?? false }
        if let field = window.contentView.map(fields)?.first(where: { $0.stringValue == "One plan for now." }), field.currentEditor() == nil {
            window.makeFirstResponder(field)
        }
        try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == "One plan for now." } ?? false }
        try await reopen()
        try await findOpens()
        // Another note shown while the find field has the cursor, then Find… there.
        await runtime.library.select(ids[1])
        try await until { find.noteID == ids[1] && !find.open }
        try await findOpens()
        // The window closing while the find field has the cursor.
        try await reopen()
        try await findOpens()
        find.close()
        // A speaker's name field open when the window closes.
        try await until { accessibilityNodes(window).contains { $0.label.hasPrefix("0:07,") } }
        #expect(performAccessibilityAction(window, label: "0:07", action: S.noteSpeakerRename()))
        // This window's own popover, never another test's, and its name field, holding the speaker's name.
        func popover() -> NSWindow? { window.childWindows?.first { $0.isVisible && String(describing: type(of: $0)).contains("Popover") } }
        func nameField() -> NSTextField? { popover()?.contentView.map(fields)?.first { $0.placeholderString == S.noteSpeakerName() } }
        func naming() -> Bool {
            guard let field = nameField(), let editor = popover()?.firstResponder as? NSTextView else { return false }
            return editor.isFieldEditor && editor.delegate === field && editor.string == "Me"
        }
        try await until { nameField() != nil }
        if let shown = popover(), let field = nameField(), field.currentEditor() == nil { shown.makeFirstResponder(field) }
        try await until(naming)
        #expect(naming(), "the speaker's name field has the cursor as the window closes")
        try await reopen()
        try await findOpens()
        window.contentView = nil; window.close()
    }

    // spec: note R26: the words as a row draws them: the match on the peach, the current one on the coral and underlined, with
    // a decomposed accent and a joined emoji kept whole
    @Test func theMarkedWordsAreRunsOfTheirColours() {
        let tint = FindTint(match: .yellow, current: .orange, text: .black)
        func runs(_ text: String, _ query: String) -> [String] {
            let found = Find.matches([line("l", 0, text)], query)
            let marked = findMarked(text, Find.marks(found, current: 0)["l"] ?? [], tint: tint)
            return marked.runs.map { run in
                let words = String(marked[run.range].characters)
                let kind = run.backgroundColor == tint.current && run.underlineStyle == .single ? "current"
                    : run.backgroundColor == tint.match && run.underlineStyle == nil ? "match" : run.backgroundColor == nil ? "-" : "?"
                return kind + ":" + words.unicodeScalars.map { String(format: "%X", $0.value) }.joined(separator: " ")
            }
        }
        func hex(_ text: String) -> String { text.unicodeScalars.map { String(format: "%X", $0.value) }.joined(separator: " ") }
        #expect(runs("Jose\u{301} y jose", "josé") == ["current:" + hex("Jose\u{301}"), "-:" + hex(" y "), "match:" + hex("jose")])
        #expect(runs("👩‍💻 ok 👩‍💻", "👩") == ["current:" + hex("👩‍💻"), "-:" + hex(" ok "), "match:" + hex("👩‍💻")])
    }
}

/// Note R26: the current match's place, as its line's words lay it out at their measured width, is in the view, with no restore
/// pending.
@MainActor private func findMatchShown(_ runtime: AppRuntime) -> Bool {
    let viewport = runtime.viewport, lines = runtime.transcription.transcript.lines
    guard let match = runtime.ui.find.current, let text = viewport.wordsFrames[match.line], text.width > 0, viewport.pending == nil,
          viewport.visible.height > 0, let words = lines.first(where: { $0.id == match.line })?.text else { return false }
    let rect = findMatchRect(words, match.range, width: text.width), y = text.minY + rect.minY
    return y >= viewport.visible.minY && y + rect.height <= viewport.visible.maxY
}

/// The current match's line and place against the view, for a failure's message.
@MainActor private func findState(_ runtime: AppRuntime) -> String {
    let viewport = runtime.viewport, match = runtime.ui.find.current, id = match?.line ?? "-"
    let words = runtime.transcription.transcript.lines.first { $0.id == id }?.text ?? ""
    let y = match.flatMap { match in viewport.wordsFrames[id].map { $0.minY + findMatchRect(words, match.range, width: $0.width).minY } }
    return "line \(id) at \(String(describing: y)) visible \(viewport.visible) row \(String(describing: viewport.frames[id])) words "
        + "\(String(describing: viewport.wordsFrames[id])) pending \(String(describing: viewport.pending)) requested \(String(describing: viewport.requestedY))"
        + " rows " + viewport.frames.filter { $0.value.intersects(viewport.visible.insetBy(dx: 0, dy: -300)) }.sorted { $0.value.minY < $1.value.minY }
            .map { "\($0.key)@\(Int($0.value.minY))+\(Int($0.value.height))" }.joined(separator: " ")
}

/// A ready note of 300 short lines, `special` by index, its transcript alone in a window `width` by 600 points, its lines'
/// words editable or not, the find given its lines as the note page gives them, and nothing read out.
@MainActor private func transcriptWindow(_ special: [Int: String], width: CGFloat, editable: Bool = false) async throws
    -> (runtime: AppRuntime, window: NSWindow, id: String, dir: DataDir) {
    let dir = try tempDir()
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1000, title: "Long", startLocal: "2026-11-06 10:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 1000 + 300 * 500
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = (0..<300).map { line("l\($0)", Int64($0 * 500), special[$0] ?? "Line \($0)") }
    try await store.save(note)
    let id = note.header.id, model = runtime.transcription.transcript
    await runtime.library.select(id)
    try await until { model.noteID == id && model.lines.count == 300 }
    runtime.ui.find.announce = { _ in }
    runtime.ui.find.lines(model.lines, fillers: nil, of: id)
    let window = show(TranscriptView(runtime: runtime, noteID: id, editable: editable), width: width, height: 600)
    NSApp.finishLaunching(); askOwnAccessibility()
    try await until { runtime.viewport.frames["l0"] != nil }
    return (runtime, window, id, dir)
}

/// Pumps the main queue `count` times, for a change that must not come to show it did not.
@MainActor private func turns(_ count: Int) async throws {
    for _ in 0..<count {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// The find field's editor while it has the cursor in `window`, nil while another view has it.
@MainActor private func findEditor(_ window: NSWindow) -> NSTextView? {
    (window.firstResponder as? NSTextView).flatMap { $0.isFieldEditor && ($0.delegate as? NSTextField)?.placeholderString == S.noteFind() ? $0 : nil }
}

/// My notes' editor: the window's text view that is no field editor.
@MainActor private func myNotes(_ view: NSView) -> NSTextView? {
    if let text = view as? NSTextView, !text.isFieldEditor { return text }
    return view.subviews.lazy.compactMap(myNotes).first
}
