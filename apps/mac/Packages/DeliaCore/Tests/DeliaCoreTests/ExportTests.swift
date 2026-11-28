import DeliaCore
import Foundation
import Testing

// The Windows note schema's export inputs; the Mac codec never reads these files, this test does.
private struct WindowsNote: Decodable {
    struct Speaker: Decodable { let id: String; let name: String }
    struct Line: Decodable { let id: String; let speaker: String; let startMs: Int64; let endMs: Int64; let text: String }
    let title: String; let startMs: Int64; let endMs: Int64?; let startLocal: String; let myNotes: String
    let speakers: [Speaker]; let lines: [Line]
}
private struct ExportCase: Decodable {
    struct Labels: Decodable { let transcript: String; let minutes: String; let myNotes: String }
    let rules: [String]; let note: String; let labels: Labels; let markdown: String
}
private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appending(path: "shared/fixtures/note")
private let english = ExportLabels(transcript: "Transcript", minutes: "min", myNotes: "My notes")

// spec: note R4
@Test func markdownExportReplaysEveryFixtureByteForByte() throws {
    let folder = fixtures.appending(path: "export")
    let cases = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.sorted()
    #expect(cases.count >= 3)
    for name in cases {
        let decoder = JSONDecoder()
        let c = try decoder.decode(ExportCase.self, from: Data(contentsOf: folder.appending(path: name)))
        #expect(c.rules == ["R4"])
        let note = try decoder.decode(WindowsNote.self, from: Data(contentsOf: fixtures.appending(path: c.note)))
        // Bytes, not Strings: Swift's String equality holds for canonically equivalent text with other bytes.
        let expected = try Data(contentsOf: fixtures.appending(path: c.markdown))
        let out = markdownExport(title: note.title, startLocal: note.startLocal, startMs: note.startMs, endMs: note.endMs, myNotes: note.myNotes,
            speakers: note.speakers.map { NoteSpeaker(id: $0.id, name: $0.name, color: 0, isMe: $0.id == "me") },
            lines: note.lines.map { NoteLine(id: $0.id, speaker: $0.speaker, startMs: $0.startMs, endMs: $0.endMs, text: $0.text) },
            labels: ExportLabels(transcript: c.labels.transcript, minutes: c.labels.minutes, myNotes: c.labels.myNotes))
        #expect(Data(out.utf8) == expected, "\(name)")
    }
}

private struct SummaryExportCase: Decodable {
    struct Labels: Decodable { let transcript: String; let minutes: String; let myNotes: String; let summary: String }
    let rules: [String]; let note: String; let summary: String; let labels: Labels; let markdown: String
}

// spec: summary R17: the summary after My notes, its headings moved down under the section's own
@Test func markdownExportWithASummaryReplaysEveryFixtureByteForByte() throws {
    let folder = fixtures.deletingLastPathComponent().appending(path: "summary")
    let cases = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "export").path).filter { $0.hasSuffix(".json") }.sorted()
    #expect(cases.count >= 5, "fixtures/summary/export")
    for name in cases {
        let decoder = JSONDecoder()
        let c = try decoder.decode(SummaryExportCase.self, from: shaped(Data(contentsOf: folder.appending(path: "export").appending(path: name)),
                                                                        SummaryShapes.export, name))
        #expect(c.rules == ["R17"])
        let note = try decoder.decode(WindowsNote.self, from: Data(contentsOf: folder.appending(path: c.note)))
        let expected = try Data(contentsOf: folder.appending(path: c.markdown))
        let out = markdownExport(title: note.title, startLocal: note.startLocal, startMs: note.startMs, endMs: note.endMs, myNotes: note.myNotes,
            speakers: note.speakers.map { NoteSpeaker(id: $0.id, name: $0.name, color: 0, isMe: $0.id == "me") },
            lines: note.lines.map { NoteLine(id: $0.id, speaker: $0.speaker, startMs: $0.startMs, endMs: $0.endMs, text: $0.text) },
            labels: ExportLabels(transcript: c.labels.transcript, minutes: c.labels.minutes, myNotes: c.labels.myNotes, summary: c.labels.summary),
            summary: c.summary)
        #expect(Data(out.utf8) == expected, "\(name)")
    }
}

// spec: note R4
@Test func markdownExportSplitsAtLineFeedsAndTrimsWhiteSpaceScalars() {
    // "\r\n" is one Swift Character and " \u{301}" is a space carrying an accent: the rule splits at U+000A and trims
    // White_Space scalars, so the carriage returns go and the accented space stays.
    let out = markdownExport(title: "Plan \u{301}", startLocal: "2025-11-03 10:00", startMs: 0, endMs: nil,
                             myNotes: "\r\n \r\n  First\r\nSecond \r\n\r\n", speakers: [], lines: [], labels: english)
    #expect(out == "# Plan \u{301}\n\n_2025-11-03 10:00 · 1 min_\n\n## My notes\n\n  First\nSecond\n")
    // A hand-edited note can hold any two times; their difference must not trap.
    let span = markdownExport(title: "x", startLocal: "", startMs: .min, endMs: .max, myNotes: "", speakers: [], lines: [], labels: english)
    #expect(span == "# x\n\n_ · 307445734561826 min_\n")
}

// spec: note R4
@Test func exportFileNameKeepsLettersDigitsAndHyphens() {
    #expect(exportFileName("Release planning: v1.2 / final!", fallback: "Delia notes") == "Release planning v1 2 final.md")
    #expect(exportFileName("  ···  ", fallback: "Delia notes") == "Delia notes.md")
    #expect(exportFileName("Встреча · 2025-11-02", fallback: "Delia notes") == "Встреча 2025-11-02.md")
    #expect(clockText(75000) == "1:15" && clockText(3725000) == "1:02:05")
}

// spec: summary R17: a heading is found and moved down on a line that ends at CRLF, LF or a lone CR, as the page reads it
@Test func theSummarysHeadingsMoveDownAtEveryLineEnd() {
    let export = { (summary: String) in
        markdownExport(title: "x", startLocal: "", startMs: 0, endMs: nil, myNotes: "", speakers: [], lines: [],
                       labels: ExportLabels(transcript: "Transcript", minutes: "min", myNotes: "My notes", summary: "Summary"), summary: summary)
    }
    #expect(export("## One\r# Two") == "# x\n\n_ · 1 min_\n\n## Summary\n\n#### One\r### Two\n")
    #expect(export("## One\r\n# Two") == "# x\n\n_ · 1 min_\n\n## Summary\n\n#### One\n### Two\n")
    #expect(export("# One\n## Two") == "# x\n\n_ · 1 min_\n\n## Summary\n\n### One\n#### Two\n")
}

// spec: note R7: a call's length reads in minutes under an hour and in hours and the minutes left from an hour on, in the
// catalog's words, English and Russian; a call of no time is the export's one minute
@Test func aLengthReadsInHoursFromAnHourOn() throws {
    let catalog = fixtures.deletingLastPathComponent().deletingLastPathComponent().appending(path: "strings/catalog.json")
    let strings = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])["strings"] as? [String: [String: Any]]
    for (language, words) in [("en", ["1 min", "59 min", "1 h", "1 h 1 min", "2 h 5 min"]), ("ru", ["1 мин", "59 мин", "1 ч", "1 ч 1 мин", "2 ч 5 мин"])] {
        func word(_ key: String, _ args: String...) -> String {
            args.enumerated().reduce(strings?[key]?[language] as? String ?? "") { $0.replacingOccurrences(of: "{\($1.offset)}", with: $1.element) }
        }
        let shown = [callMinutes(startMs: 5, endMs: 5), 59, 60, 61, 125].map {
            lengthText($0, minutes: { word("notes.length.minutes", $0) }, hours: { word("notes.length.hours", $0, $1) },
                       hoursEven: { word("notes.length.hours-even", $0) })
        }
        #expect(shown == words, "\(language)")
    }
}
