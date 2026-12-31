// The note page's highlights (docs/specs/marks.md R2, R3): the stars, a comment's Save and Remove, saved in turn, and
// Highlights in the transcript's order, as the page and the export take them.
import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import SwiftUI
import Testing

/// A runtime with one ready note of three lines, l1, l2 (filler words alone) and l3, shown in the transcript.
@MainActor private func shownNote() async throws -> (AppRuntime, StoredNote, () -> Void) {
    let dir = try tempDir()
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1, title: "Call", startLocal: "2026-11-18 09:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 60000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 1000, endMs: 2000, text: "Um, we ship on Friday."),
                       NoteLine(id: "l2", speaker: "me", startMs: 3000, endMs: 4000, text: "Uh..."),
                       NoteLine(id: "l3", speaker: "me", startMs: 5000, endMs: 6000, text: "Send the draft.")]
    note = try await store.save(note)
    runtime.transcription.transcript.select(note)
    await runtime.marks.open(note.header.id)
    return (runtime, note, { try? FileManager.default.removeItem(at: dir.root) })
}

// spec: marks R2: the stars wait for the note's marks; a star highlights a line and takes its highlight off, each change saved in
// turn and shown once saved, and Quit waits for a change queued
@MainActor @Test(.timeLimit(.minutes(1))) func aStarHighlightsALineOnceItsMarksAreReadAndQuitWaitsForIt() async throws {
    let (runtime, note, done) = try await shownNote(); defer { done() }
    let marks = runtime.marks, id = note.header.id, lines = note.body.lines
    #expect(marks.starred(id) == [:] && marks.starred("other") == nil)
    marks.toggle(id, lines[2]); marks.toggle(id, lines[0]); marks.toggle(id, lines[2])
    #expect(quitMustWait(runtime), "a highlight being saved is pending")
    await runtime.settingsWork.settle()
    #expect(marks.starred(id) == [MarkTarget("l1", 1000): Mark(line: "l1", startMs: 1000, comment: nil)])
    #expect(try await runtime.recording.store.marks(id, limits: marks.limits) == .marks([Mark(line: "l1", startMs: 1000, comment: nil)]))
    // A page opened for another note shows none of these stars.
    await marks.open("2")
    #expect(marks.starred(id) == nil && marks.highlights(id, lines: lines).isEmpty)
}

// spec: marks R2: a comment typed stays until it is saved; a refused one stays to be corrected and the page says why; a save that
// ends after a newer comment was typed leaves the newer one; each line's comment is its own
@MainActor @Test(.timeLimit(.minutes(1))) func aCommentStaysUntilItIsSavedAndARefusedOneStaysToCorrect() async throws {
    let (runtime, note, done) = try await shownNote(); defer { done() }
    let marks = runtime.marks, id = note.header.id, line = note.body.lines[0]
    marks.toggle(id, line); await runtime.settingsWork.settle()
    marks.type(id, line, String(repeating: "x", count: marks.limits.maxCommentChars + 1))
    marks.save(id, line, saved: nil); await runtime.settingsWork.settle()
    #expect(marks.notice(id) == S.marksErrorCommentLong(String(marks.limits.maxCommentChars)) && marks.draft(id, line) != nil)
    marks.type(id, line, "  Friday! ")
    marks.save(id, line, saved: nil)
    marks.type(id, line, "Friday, sure") // typed while the save runs
    await runtime.settingsWork.settle(); await Task.yield()
    #expect(marks.highlights(id, lines: note.body.lines).map(\.mark.comment) == ["Friday!"] && marks.notice(id) == nil)
    #expect(marks.draft(id, line) == "Friday, sure" && marks.draft(id, note.body.lines[2]) == nil)
    marks.save(id, line, saved: "Friday!"); await runtime.settingsWork.settle()
    for _ in 0..<10 where marks.draft(id, line) != nil { await Task.yield() }
    #expect(marks.draft(id, line) == nil && marks.highlights(id, lines: note.body.lines).map(\.mark.comment) == ["Friday, sure"])
    // Remove takes the mark away; a line the note no longer has, by its id and start, is refused in plain words.
    marks.remove(id, line); await runtime.settingsWork.settle()
    #expect(marks.highlights(id, lines: note.body.lines).isEmpty)
    marks.toggle(id, NoteLine(id: "l1", speaker: "me", startMs: 999, endMs: 2000, text: "x")); await runtime.settingsWork.settle()
    #expect(marks.notice(id) == S.noteChanged())
}

// spec: marks R3: Highlights lists the lines marked in the transcript's order, as the transcript shows them, and the export puts
// them under Highlights after My notes, without filler words while they are hidden
@MainActor @Test(.timeLimit(.minutes(1))) func highlightsFollowTheTranscriptsOrderAndGoIntoTheExport() async throws {
    let (runtime, note, done) = try await shownNote(); defer { done() }
    let marks = runtime.marks, id = note.header.id, lines = note.body.lines
    marks.toggle(id, lines[2]); marks.toggle(id, lines[1]); marks.toggle(id, lines[0])
    marks.save(id, lines[2], saved: nil); marks.type(id, lines[2], "today"); marks.save(id, lines[2], saved: nil)
    let shown = lines.filter { !onlyFillers($0.text, fillers: runtime.fillerWords) } // filler words hidden, as by default
    #expect(await marks.exported(id).map(\.line) == ["l3", "l2", "l1"])
    let display = runtime.transcriptDisplay
    let highlighted = marks.highlights(id, lines: display.lines)
    #expect(display.lines == shown)
    #expect(highlighted.map(\.line.id) == ["l1", "l3"])
    #expect(highlighted.map(\.index) == [0, 1])
    #expect(highlighted.map { display.words[$0.index] } == shown.map { withoutFillers($0.text, fillers: runtime.fillerWords) })
    var changed = shown
    changed[0].startMs += 1
    #expect(marks.highlights(id, lines: changed).map(\.line.id) == ["l3"])
    let target = try tempDir().root.appending(path: "out.md")
    try await exportMarkdown(ExportSnapshot(note, fillers: runtime.fillerWords, marks: await marks.exported(id)), to: target)
    #expect(try String(contentsOf: target, encoding: .utf8).contains("""
        ## \(S.exportHighlights())

        - **Me** (0:01): We ship on Friday.
        - **Me** (0:05): Send the draft. — today

        ## \(S.exportTranscript())
        """))
}

// spec: marks R1: a file that cannot be set aside is kept: the page shows no star and says so in plain words, and a star's
// change writes nothing over it
@MainActor @Test(.timeLimit(.minutes(1))) func aMarksFileThatCannotBeSetAsideIsKeptAndThePageSaysSo() async throws {
    let (runtime, note, done) = try await shownNote(); defer { done() }
    let marks = runtime.marks, id = note.header.id, file = try runtime.recording.store.folder(id).appending(path: "marks.json")
    let original = Data("{\"version\": 1, \"marks\": 3}".utf8)
    try original.write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    await marks.open(id)
    #expect(marks.notice(id) == S.marksUnreadable() && marks.starred(id) == nil)
    marks.toggle(id, note.body.lines[0]); await runtime.settingsWork.settle()
    #expect(marks.notice(id) == S.noteChangeFailed() && marks.starred(id) == nil)
    #expect(try Data(contentsOf: file) == original)
}

// spec: marks R3: a file that cannot be read or set aside never stops the export: the note goes out with its My notes and
// transcript and no Highlights, the page keeps saying why, and a change of the marks still refuses
@MainActor @Test(.timeLimit(.minutes(1))) func anUnreadableMarksFileStillLetsTheNoteBeExported() async throws {
    let (runtime, note, done) = try await shownNote(); defer { done() }
    let marks = runtime.marks, id = note.header.id, file = try runtime.recording.store.folder(id).appending(path: "marks.json")
    _ = try await runtime.recording.store.update(id) { $0.body.myNotes = "Ship it" }
    try Data("{\"version\": 1, \"marks\": 3}".utf8).write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    await marks.open(id)
    guard case .ready(let saved, _) = await prepareExport(note, saver: runtime.saver, store: runtime.recording.store) else { Issue.record("not ready"); return }
    let exported = await marks.exported(id)
    #expect(exported.isEmpty && marks.notice(id) == S.marksUnreadable())
    let target = try tempDir().root.appending(path: "out.md")
    try await exportMarkdown(ExportSnapshot(saved, fillers: nil, marks: exported), to: target)
    let text = try String(contentsOf: target, encoding: .utf8)
    #expect(text.contains("## \(S.exportMyNotes())\n\nShip it\n") && text.contains("**Me** (0:05): Send the draft."))
    #expect(!text.contains("## \(S.exportHighlights())"))
    marks.toggle(id, note.body.lines[0]); await runtime.settingsWork.settle()
    #expect(marks.notice(id) == S.noteChangeFailed())
}

// spec: marks R2: Highlights starts open and a click on the whole title folds it and opens it again, through the one button the
// title row is, in a window of the test process; no input is sent.
@MainActor @Test(.timeLimit(.minutes(1))) func aClickOnTheWholeHighlightsTitleFoldsAndOpensIt() async throws {
    let (runtime, note, done) = try await shownNote(); defer { done() }
    runtime.marks.toggle(note.header.id, note.body.lines[0]); await runtime.settingsWork.settle()
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: HighlightsView(runtime: runtime, header: note.header))
    window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless()
    defer { window.close() }
    NSApp.finishLaunching(); askOwnAccessibility()
    func accessibilityFrames(_ window: NSWindow, _ match: (AccessibilityNode) -> Bool) -> [CGRect] {
        var frames: [CGRect] = []
        _ = accessibilityNodes(window, stop: { node, object in
            if match(node), let frame = object.value(forKey: "accessibilityFrame") as? NSValue { frames.append(frame.rectValue) }
            return false
        })
        return frames
    }
    func nodes() -> [AccessibilityNode] { accessibilityNodes(window) }
    func comment() -> Bool { nodes().contains { $0.label == S.notesHighlightShow("0:01") } }
    func title() -> AccessibilityNode? { nodes().first { $0.role == "AXDisclosureTriangle" && $0.label == S.notesHighlights() } }
    func press() {
        var found: NSObject?
        _ = accessibilityNodes(window, stop: { node, object in
            guard node.role == "AXDisclosureTriangle", node.label == S.notesHighlights() else { return false }
            found = object; return true
        })
        _ = found?.perform(NSSelectorFromString("accessibilityPerformPress"))
    }
    func wait(_ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    }
    try await wait { comment() }
    let frame = accessibilityFrames(window) { $0.role == "AXDisclosureTriangle" && $0.label == S.notesHighlights() }.first
    #expect((frame?.width ?? 0) > 400 && (frame?.height ?? 999) < 40, "the element is the title row, not the open group")
    #expect(nodes().filter { $0.label == S.notesHighlights() }.count == 1, "one element, announced once")
    #expect(comment() && title()?.value == "1", "starts open")
    press(); try await wait { !comment() }
    #expect(!comment() && title()?.value == "0", "a press on the title folds it")
    press(); try await wait { comment() }
    #expect(comment(), "and again opens it")
}
