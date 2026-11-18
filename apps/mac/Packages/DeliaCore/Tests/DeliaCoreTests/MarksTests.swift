// Replays `shared/fixtures/marks/marks.json` with its expected exports (docs/specs/marks.md, Fixtures).
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private struct Fixture: Decodable {
    struct File: Decodable { let name: String; let bytes: String; let valid: Bool }
    struct Change: Decodable {
        struct Expected: Decodable { let after: [Mark]?; let error: String? }
        let name: String; let before: [Mark]; let line: String; let startMs: Int64; let marked: Bool; let comment: String?
        let expected: Expected
    }
    struct Export: Decodable {
        struct Labels: Decodable { let transcript: String; let minutes: String; let myNotes: String; let summary: String }
        let name: String; let note: String; let summary: String?; let marks: [Mark]; let labels: Labels; let highlights: String
        let markdown: String
    }
    let rules: [String]; let limits: MarkLimits; let files: [File]; let changes: [Change]; let export: [Export]
}
// The Windows note schema's export inputs, as `ExportTests` reads them.
private struct WindowsNote: Decodable {
    struct Speaker: Decodable { let id: String; let name: String }
    struct Line: Decodable { let id: String; let speaker: String; let startMs: Int64; let endMs: Int64; let text: String }
    let title: String; let startMs: Int64; let endMs: Int64?; let startLocal: String; let myNotes: String
    let speakers: [Speaker]; let lines: [Line]
}
private let folder = shared.appending(path: "fixtures/marks")
private func fixture() throws -> Fixture { try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: folder.appending(path: "marks.json"))) }

// spec: marks R1
@Test func marksFilesReadAsTheFixtureSays() throws {
    let f = try fixture()
    #expect(f.rules == ["R1", "R2", "R3"] && f.files.count >= 9)
    for file in f.files { #expect((Marks.parse(Data(file.bytes.utf8), limits: f.limits) != nil) == file.valid, "\(file.name)") }
    // What is written reads back as it was, and a file a newer version wrote is told apart from one that is broken.
    let marks = [Mark(line: "l2", startMs: 81000, comment: "Send it today"), Mark(line: "l1", startMs: 75000, comment: nil)]
    #expect(Marks.parse(Marks.encode(marks), limits: f.limits) == marks)
    #expect(Marks.version(Data("{\"version\": 2, \"marks\": [], \"color\": 1}".utf8)) == 2 && Marks.version(Data("[]".utf8)) == nil)
}

// spec: marks R2
@Test func marksChangesReplayEveryFixtureCase() throws {
    let f = try fixture()
    #expect(f.changes.count >= 6)
    for c in f.changes {
        do {
            let after = try Marks.changed(c.before, line: c.line, startMs: c.startMs, marked: c.marked, comment: c.comment, limits: f.limits)
            #expect(c.expected.after == after, "\(c.name)")
        } catch { #expect(c.expected.error == error.rawValue, "\(c.name)") }
    }
    // A mark past maxMarks is refused; a line already marked takes its new comment in its place.
    let full = (0..<f.limits.maxMarks).map { Mark(line: "l\($0)", startMs: Int64($0), comment: nil) }
    #expect(throws: MarkError.full) { try Marks.changed(full, line: "new", startMs: 1, marked: true, comment: nil, limits: f.limits) }
    #expect(try Marks.changed(full, line: "l3", startMs: 3, marked: true, comment: "x", limits: f.limits)[3].comment == "x")
}

// spec: marks R3: the Mac has no summary yet (phase 3), so a case's summary section is taken out of its expected bytes and
// the rest, Highlights right after My notes, compared byte for byte
@Test func marksExportReplaysEveryFixtureByteForByte() throws {
    let f = try fixture()
    #expect(f.export.count >= 2)
    for c in f.export {
        let note = try JSONDecoder().decode(WindowsNote.self, from: Data(contentsOf: folder.appending(path: c.note)))
        var expected = try Data(contentsOf: folder.appending(path: c.markdown))
        if let summary = c.summary {
            let section = try #require(expected.range(of: Data(("\n## " + c.labels.summary + "\n\n" + summary + "\n").utf8)), "\(c.name)")
            expected.removeSubrange(section)
        }
        let out = markdownExport(title: note.title, startLocal: note.startLocal, startMs: note.startMs, endMs: note.endMs, myNotes: note.myNotes,
            speakers: note.speakers.map { NoteSpeaker(id: $0.id, name: $0.name, color: 0, isMe: $0.id == "me") },
            lines: note.lines.map { NoteLine(id: $0.id, speaker: $0.speaker, startMs: $0.startMs, endMs: $0.endMs, text: $0.text) },
            labels: ExportLabels(transcript: c.labels.transcript, minutes: c.labels.minutes, myNotes: c.labels.myNotes, highlights: c.highlights),
            marks: c.marks)
        #expect(Data(out.utf8) == expected, "\(c.name)")
    }
}
