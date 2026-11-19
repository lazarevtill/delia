// The note page's highlights (docs/specs/marks.md R2, R3): the stars, a comment's Save and Remove, saved in turn, and
// Highlights in the transcript's order, as the page and the export take them.
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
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
    #expect(marks.starred(id) == [] && marks.starred("other") == nil)
    marks.toggle(id, lines[2]); marks.toggle(id, lines[0]); marks.toggle(id, lines[2])
    #expect(quitMustWait(runtime), "a highlight being saved is pending")
    await runtime.settingsWork.settle()
    #expect(marks.starred(id) == [markKey("l1", 1000)])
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
    #expect(marks.highlights(id, lines: shown).map(\.line.id) == ["l1", "l3"])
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
