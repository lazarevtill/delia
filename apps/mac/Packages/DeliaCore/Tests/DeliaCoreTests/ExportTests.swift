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
}

// spec: note R4, ask R1. Whole seconds below and above one hour, even for a hand-edited time.
@Test func theClockPadsEveryFieldAfterTheFirst() {
    for (ms, expected): (Int64, String) in [
        (0, "0:00"), (999, "0:00"), (9000, "0:09"), (75000, "1:15"), (3599999, "59:59"),
        (3600000, "1:00:00"), (3725000, "1:02:05"), (360059999, "100:00:59"),
        (.max, "2562047788015:12:55"), (.min, "-153722867280912:-55"), (-1000, "0:-1")
    ] { #expect(clockText(ms) == expected) }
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

// spec: note R27 R4: Copy transcript's lines are the export's transcript lines, a line each, without the bold marks, byte for
// byte, for every export fixture and for lines the export cuts at a line feed and trims
@Test func copiedTranscriptLinesAreTheExportsLinesWithoutTheirBoldMarks() throws {
    let folder = fixtures.appending(path: "export")
    let cases = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.sorted()
    #expect(cases.count >= 3)
    for name in cases {
        let decoder = JSONDecoder()
        let c = try decoder.decode(ExportCase.self, from: Data(contentsOf: folder.appending(path: name)))
        let note = try decoder.decode(WindowsNote.self, from: Data(contentsOf: fixtures.appending(path: c.note)))
        let speakers = note.speakers.map { NoteSpeaker(id: $0.id, name: $0.name, color: 0, isMe: $0.id == "me") }
        let lines = note.lines.map { NoteLine(id: $0.id, speaker: $0.speaker, startMs: $0.startMs, endMs: $0.endMs, text: $0.text) }
        let exported = try String(contentsOf: fixtures.appending(path: c.markdown), encoding: .utf8)
        let copied = copiedTranscript(speakers: speakers, lines: lines, fillers: nil).text
        #expect(Data(copied.utf8) == Data(transcriptLines(exported, c.labels.transcript).utf8), "\(name)")
        #expect(lines.isEmpty || !copied.isEmpty, "\(name)")
    }
    // A name and words that hold a line feed, a carriage return, trailing white space or an accented space, words that are
    // empty, and a speaker the note does not name.
    let speakers = [NoteSpeaker(id: "me", name: "Me \nAna ", color: 0, isMe: true)]
    let lines = [NoteLine(id: "a", speaker: "me", startMs: 0, endMs: 1, text: "one  \r\ntwo \u{301}  "),
                 NoteLine(id: "b", speaker: "p9", startMs: 3_725_000, endMs: 3_726_000, text: ""),
                 NoteLine(id: "c", speaker: "me", startMs: 75000, endMs: 76000, text: "  \nlast")]
    let exported = markdownExport(title: "t", startLocal: "", startMs: 0, endMs: nil, myNotes: "", speakers: speakers, lines: lines, labels: english)
    let copied = copiedTranscript(speakers: speakers, lines: lines, fillers: nil).text
    #expect(Data(copied.utf8) == Data(transcriptLines(exported, english.transcript).utf8))
    #expect(Data(copied.utf8) == Data("Me\nAna  (0:00): one\ntwo \u{301}\np9 (1:02:05):\nMe\nAna  (1:15):\nlast".utf8))
}

/// The export's transcript section, its lines joined by line feeds, each without the `**` around its speaker.
private func transcriptLines(_ markdown: String, _ heading: String) -> String {
    guard let section = markdown.components(separatedBy: "\n## " + heading + "\n\n").dropFirst().first else { return "" }
    return section.dropLast().components(separatedBy: "\n\n").map { line in
        guard line.hasPrefix("**"), let end = line.range(of: "** (", options: .literal) else { return line }
        return line[line.index(line.startIndex, offsetBy: 2)..<end.lowerBound] + " (" + line[end.upperBound...]
    }.joined(separator: "\n")
}

// spec: note R27 fillers R2: while filler words are hidden, each line goes without them and a line of nothing else goes, as in
// the export; shown, every word stays
@Test func copiedTranscriptLeavesOutFillerWordsWhileTheyAreHidden() {
    let speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    let lines = [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1000, text: "Um, we ship on Friday."),
                 NoteLine(id: "l2", speaker: "me", startMs: 2000, endMs: 3000, text: "Uh..."),
                 NoteLine(id: "l3", speaker: "me", startMs: 4000, endMs: 5000, text: "Thanks.")]
    #expect(copiedTranscript(speakers: speakers, lines: lines, fillers: ["um", "uh"]).text == "Me (0:00): We ship on Friday.\nMe (0:04): Thanks.")
    #expect(copiedTranscript(speakers: speakers, lines: lines, fillers: nil).text == "Me (0:00): Um, we ship on Friday.\nMe (0:02): Uh...\nMe (0:04): Thanks.")
    #expect(copiedTranscript(speakers: speakers, lines: [lines[1]], fillers: ["um", "uh"]).text == "")
}

// spec: note R27: the bold of the formatted text covers each line's speaker name, in UTF-16 as AppKit counts, and nothing else
@Test func theBoldRangesCoverEachSpeakerNameAndNothingElse() {
    let speakers = [NoteSpeaker(id: "me", name: "Я 🚀", color: 0, isMe: true), NoteSpeaker(id: "p2", name: "Ana Ruiz", color: 1, isMe: false)]
    let lines = [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1, text: "Привет 😀"),
                 NoteLine(id: "l2", speaker: "p2", startMs: 75000, endMs: 76000, text: "Ana Ruiz here"),
                 NoteLine(id: "l3", speaker: "p3", startMs: 80000, endMs: 81000, text: "Hi")]
    let copied = copiedTranscript(speakers: speakers, lines: lines, fillers: nil)
    #expect(copied.text == "Я 🚀 (0:00): Привет 😀\nAna Ruiz (1:15): Ana Ruiz here\np3 (1:20): Hi")
    let text = copied.text as NSString
    #expect(copied.bold.map { text.substring(with: $0) } == ["Я 🚀", "Ana Ruiz", "p3"])
    #expect(copied.bold.map(\.location) == [0, text.range(of: "Ana").location, text.range(of: "p3").location])
    // A name that holds a line feed and trailing white space is bold as the trim leaves it.
    let odd = copiedTranscript(speakers: [NoteSpeaker(id: "me", name: "Me \nAna ", color: 0, isMe: true)],
                               lines: [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1, text: "hi")], fillers: nil)
    #expect(odd.text == "Me\nAna  (0:00): hi" && odd.bold.map { (odd.text as NSString).substring(with: $0) } == ["Me\nAna "])
}

// spec: note R27: My notes are copied as typed, their leading lines, inner spaces and the blank lines between their runs kept,
// without the White_Space scalars at their end; blank ones copy nothing
@Test func myNotesAreCopiedAsTypedWithoutTheirTrailingWhiteSpace() {
    #expect(copiedNotes("\n  First\nSecond \n\n\nThird \t\r\n \n") == "\n  First\nSecond \n\n\nThird")
    #expect(copiedNotes("Plan \u{301}\u{2003}\n") == "Plan \u{301}")
    #expect(copiedNotes("") == nil && copiedNotes(" \n\t\u{2003}\r\n") == nil)
}

// spec: note R27: the formatted My notes hold each run of lines between blank lines as one paragraph: inside a run a line feed is a
// line separator (U+2028); the blank lines between runs, white space alone included, stay as typed
@Test func formattedMyNotesMakeEachRunOneParagraph() {
    #expect(formattedNotes("First\ncontinued\n\nSecond") == "First\u{2028}continued\n\nSecond")
    #expect(formattedNotes("\n  One\ntwo\n \t\nThree\nfour\nfive") == "\n  One\u{2028}two\n \t\nThree\u{2028}four\u{2028}five")
    #expect(formattedNotes("Only") == "Only" && formattedNotes("") == "" && formattedNotes("a\n\n") == "a\n\n")
    // A carriage return before a line feed inside a run goes with it, as AppKit ends a paragraph at either; the plain copy keeps it.
    #expect(formattedNotes("First\r\ncontinued\r\n\r\nSecond") == "First\u{2028}continued\r\n\r\nSecond")
}
