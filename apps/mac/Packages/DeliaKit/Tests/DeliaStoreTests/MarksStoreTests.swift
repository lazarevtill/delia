// A note's highlights beside its note file (docs/specs/marks.md R1, R2): read, set aside, left alone and changed by the store.
import DeliaCore
import DeliaStore
import Foundation
import Testing

private let limits = MarkLimits(maxMarks: 2, maxCommentChars: 10)

/// A store over a fresh folder with one ready note of two lines, l1 at 75000 and l2 at 81000.
private func readyNote() async throws -> (NoteStore, URL, () -> Void) {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-18 09:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 90000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 75000, endMs: 78000, text: "One"),
                       NoteLine(id: "l2", speaker: "me", startMs: 81000, endMs: 86000, text: "Two")]
    try await store.save(note)
    return (store, try store.folder("1").appending(path: "marks.json"), { try? FileManager.default.removeItem(at: dir.root) })
}

// spec: marks R1
@Test func marksAreNoneWithoutAFileAndASaveReadsBack() async throws {
    let (store, file, done) = try await readyNote(); defer { done() }
    #expect(try await store.marks("1", limits: limits) == .marks([]))
    let saved = try await store.mark("1", line: "l2", startMs: 81000, marked: true, comment: " Send ", limits: limits)
    #expect(saved == [Mark(line: "l2", startMs: 81000, comment: "Send")])
    #expect(try await store.marks("1", limits: limits) == .marks(saved) && Marks.parse(Data(contentsOf: file), limits: limits) == saved)
}

// spec: marks R1
@Test func aMarksFileItCannotReadIsSetAsideAndANewerOneLeftAlone() async throws {
    let (store, file, done) = try await readyNote(); defer { done() }
    try Data("{\"version\": 1, \"marks\": [{\"line\": \" \", \"startMs\": 1, \"comment\": null}]}".utf8).write(to: file)
    #expect(try await store.marks("1", limits: limits) == .marks([]))
    #expect(!FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: file.path + ".bad"))
    let newer = Data("{\"version\": 2, \"marks\": [], \"color\": \"yellow\"}".utf8)
    try newer.write(to: file)
    #expect(try await store.marks("1", limits: limits) == .newer)
    await #expect(throws: MarkError.newer) { try await store.mark("1", line: "l1", startMs: 75000, marked: true, comment: nil, limits: limits) }
    #expect(try Data(contentsOf: file) == newer, "a newer version's file is never written over")
}

// spec: marks R2
@Test func aHighlightGoesOnlyOnALineTheReadyNoteHasNowByItsIdAndStart() async throws {
    let (store, _, done) = try await readyNote(); defer { done() }
    await #expect(throws: MarkError.lineGone) { try await store.mark("1", line: "l1", startMs: 75001, marked: true, comment: nil, limits: limits) }
    await #expect(throws: MarkError.lineGone) { try await store.mark("1", line: "l9", startMs: 75000, marked: true, comment: nil, limits: limits) }
    await #expect(throws: MarkError.commentLong) {
        try await store.mark("1", line: "l1", startMs: 75000, marked: true, comment: "far too long", limits: limits)
    }
    _ = try await store.mark("1", line: "l1", startMs: 75000, marked: true, comment: nil, limits: limits)
    _ = try await store.mark("1", line: "l2", startMs: 81000, marked: true, comment: nil, limits: limits)
    // l1 is written again under the same id with another start: its mark is of a line gone, which a highlight drops, so it
    // fills no limit.
    _ = try await store.update("1") { $0.body.lines[0].startMs = 76000 }
    let after = try await store.mark("1", line: "l1", startMs: 76000, marked: true, comment: "again", limits: limits)
    #expect(after == [Mark(line: "l2", startMs: 81000, comment: nil), Mark(line: "l1", startMs: 76000, comment: "again")])
    // Taking a highlight off changes nothing else, and a note that is not ready takes none.
    #expect(try await store.mark("1", line: "l2", startMs: 81000, marked: false, comment: nil, limits: limits) == [after[1]])
    _ = try await store.update("1") { $0.header.status = .failed }
    await #expect(throws: MarkError.lineGone) { try await store.mark("1", line: "l2", startMs: 81000, marked: true, comment: nil, limits: limits) }
}

// spec: marks R1: a file that cannot be set aside, as when a folder takes the `.bad` name, is kept: the read fails and no
// highlight or comment writes over it
@Test func aMarksFileThatCannotBeSetAsideIsNeverWrittenOver() async throws {
    let (store, file, done) = try await readyNote(); defer { done() }
    let original = Data("{\"version\": 1, \"marks\": [{\"line\": \" \", \"startMs\": 1, \"comment\": null}]}".utf8)
    try original.write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    await #expect(throws: (any Error).self) { try await store.marks("1", limits: limits) }
    await #expect(throws: (any Error).self) { try await store.mark("1", line: "l1", startMs: 75000, marked: true, comment: "x", limits: limits) }
    #expect(try Data(contentsOf: file) == original)
}
