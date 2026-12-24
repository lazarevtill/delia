// Replays `shared/fixtures/speaker-merge/` and `shared/fixtures/transcript-turns/` (docs/specs/note.md, Fixtures) through the
// merge of two speakers and the transcript's turns, as the Windows tests replay them.
import DeliaCore
import Foundation
import Testing

private func fixture<T: Decodable>(_ path: String) throws -> T {
    let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: shared.appending(path: path)))
}

private struct MergeFixture: Decodable {
    struct Speaker: Decodable { let id, name: String; let isMe: Bool; let print: [Int]? }
    struct Expected: Decodable { let speakers: [Speaker]; let lines: [String] }
    struct Case: Decodable { let name: String; let automatic: [String]; let speakers: [Speaker]; let lines: [String]; let from, into: String; let expected: Expected? }
    let cases: [Case]
}
private func body(_ speakers: [MergeFixture.Speaker], _ lines: [String]) -> NoteBody {
    var body = NoteBody()
    body.speakers = speakers.map { speaker in
        NoteSpeaker(id: speaker.id, name: speaker.name, color: 0, isMe: speaker.isMe, voicePrint: speaker.print.map { StoredVoicePrint(model: "m", q15: $0) })
    }
    body.lines = lines.enumerated().map { NoteLine(id: "l\($0)", speaker: $1, startMs: Int64($0) * 1000, endMs: Int64($0) * 1000 + 500, text: "Hi.") }
    return body
}

// spec: note R19: one speaker's lines go to the other, who keeps their name and print unless Delia gave the name or there is no
// print; Me stays Me; Undo brings both back, once, but not a name given since
@Test func everySpeakerMergeFixture() throws {
    let cases = try (fixture("fixtures/speaker-merge/merge.json") as MergeFixture).cases
    #expect(!cases.isEmpty)
    for item in cases {
        let before = body(item.speakers, item.lines)
        var now = before
        let merged = mergeSpeakers(&now, from: item.from, into: item.into) { item.automatic.contains($0.name) }
        guard let expected = item.expected else { #expect(merged == nil && now == before, "\(item.name)"); continue }
        #expect(now == body(expected.speakers, expected.lines), "\(item.name)")
        let merge = try #require(merged, "\(item.name)")
        var undone = now
        #expect(unmergeSpeakers(&undone, merge) && undone == before, "\(item.name)")
        #expect(!unmergeSpeakers(&undone, merge) && undone == before, "once: \(item.name)")
        let kept = try #require(now.speakers.firstIndex { $0.id == item.into })
        now.speakers[kept].name = "Bob"
        #expect(unmergeSpeakers(&now, merge) && now.speakers.first { $0.id == item.into }?.name == "Bob", "\(item.name)")
    }
}

private struct TurnsFixture: Decodable {
    struct Line: Decodable { let id, speaker, text: String }
    struct Turn: Decodable, Equatable { let speaker: String; let paragraphs: [[String]] }
    struct Case: Decodable { let name: String; let paragraphChars: Int; let lines: [Line]; let turns: [Turn] }
    let cases: [Case]
}

// spec: note R28: each speaker's lines in a row are one turn, in paragraphs that end where a sentence does once long enough
@Test func everyTranscriptTurnsFixture() throws {
    let cases = try (fixture("fixtures/transcript-turns/turns.json") as TurnsFixture).cases
    #expect(!cases.isEmpty)
    for item in cases {
        let lines = item.lines.map { NoteLine(id: $0.id, speaker: $0.speaker, startMs: 0, endMs: 0, text: $0.text) }
        var turns: [TurnsFixture.Turn] = []
        for (line, start) in zip(lines, lineStarts(lines, paragraphChars: item.paragraphChars)) {
            let last = turns.last
            switch start {
            case .turn: turns.append(.init(speaker: line.speaker, paragraphs: [[line.id]]))
            case .paragraph: turns[turns.count - 1] = .init(speaker: line.speaker, paragraphs: (last?.paragraphs ?? []) + [[line.id]])
            case .none:
                let paragraphs = last?.paragraphs ?? []
                turns[turns.count - 1] = .init(speaker: line.speaker, paragraphs: paragraphs.dropLast() + [(paragraphs.last ?? []) + [line.id]])
            }
        }
        #expect(turns == item.turns, "\(item.name)")
    }
}
