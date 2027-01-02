// Replays `shared/fixtures/playback/player.json` and `mix.json` (docs/specs/playback.md, Fixtures). `ranges.json` is the
// Windows window's byte ranges (R1), which the Mac's player has no use for.
import DeliaCore
import Foundation
import Testing

private let fixtures = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    .appending(path: "shared/fixtures/playback")

private struct PlayerFixture: Decodable {
    struct Line: Decodable { let id: String; let startMs: Int64; let endMs: Int64 }
    struct Heard: Decodable { let name: String; let ms: Int64; let line: String? }
    struct Next: Decodable {
        let name: String; let ms: Int64; let next: RunStep
        enum CodingKeys: String, CodingKey { case name, ms, next }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name); ms = try c.decode(Int64.self, forKey: .ms)
            if try c.decodeNil(forKey: .next) { next = .on }
            else if let at = try? c.decode(Int64.self, forKey: .next) { next = .to(at) }
            else { next = try c.decode(String.self, forKey: .next) == "stop" ? .stop : .on }
        }
    }
    struct Clip: Decodable { let name: String; let selected: [String]; let clip: ClipSpan? }
    let rules: [String]; let lines: [Line]; let heard: [Heard]; let runs: [[Int64]]; let next: [Next]; let clips: [Clip]
}

private struct MixFixture: Decodable {
    struct Mix: Decodable { let name: String; let mic: [Int16]?; let system: [Int16]?; let mixed: [Int16] }
    struct Clip: Decodable { let name: String; let mic: [Int16]?; let system: [Int16]?; let startMs: Int64; let endMs: Int64; let samples: [Int16] }
    let rules: [String]; let sampleRate: Int; let mixes: [Mix]; let clips: [Clip]
}

// spec: playback R2 R3 R4
@Test func thePlayersRulesReplayEveryFixtureCase() throws {
    let f = try JSONDecoder().decode(PlayerFixture.self, from: Data(contentsOf: fixtures.appending(path: "player.json")))
    #expect(f.rules == ["R2", "R3", "R4"])
    let lines = f.lines.map { NoteLine(id: $0.id, speaker: "me", startMs: $0.startMs, endMs: $0.endMs, text: "") }
    let timeline = PlaybackTimeline(lines)
    for c in f.heard {
        #expect(heardLine(lines, at: c.ms) == c.line, "\(c.name)")
        #expect(timeline.line(at: c.ms) == c.line, "\(c.name)")
    }
    for c in f.next { #expect(nextRun(f.runs, at: c.ms) == c.next, "\(c.name)") }
    for c in f.clips { #expect(clipSpan(lines, selected: Set(c.selected)) == c.clip, "\(c.name)") }
}

// spec: playback R2. Seeking back into an overlap or a gap gives the same line as a scan in saved order.
@Test func thePlaybackTimelinePreservesSavedOrderOnEverySeek() {
    let lines = (0..<500).map { i -> NoteLine in
        let start = Int64(i / 3 * 17)
        return NoteLine(id: String(i), speaker: "me", startMs: start, endMs: start + Int64(i * 157 % 313), text: "")
    }
    for input in [[], lines, Array(lines.reversed()), Array(lines.dropFirst()) + [lines[0]]] {
        let timeline = PlaybackTimeline(input)
        for i in 0..<3200 {
            let ms = Int64(i * 997 % 3200)
            #expect(timeline.line(at: ms) == heardLine(input, at: ms))
        }
    }
}

// spec: playback R1 R4
@Test func theMixAndAClipsSamplesReplayEveryFixtureCase() throws {
    let f = try JSONDecoder().decode(MixFixture.self, from: Data(contentsOf: fixtures.appending(path: "mix.json")))
    #expect(f.rules == ["R1", "R4"] && f.sampleRate == sampleRate)
    for c in f.mixes { #expect(mixed([c.mic, c.system].compactMap { $0 }) == c.mixed, "\(c.name)") }
    for c in f.clips {
        let all = mixed([c.mic, c.system].compactMap { $0 })
        #expect(Array(all[clipRange(startMs: c.startMs, endMs: c.endMs, samples: all.count)]) == c.samples, "\(c.name)")
    }
    // The header a clip is written with: 16 kHz mono 16-bit, its sizes from the count.
    let header = wavHeader(16)
    #expect(header.count == 44 && header.prefix(4) == Data("RIFF".utf8) && header.suffix(4) == Data([32, 0, 0, 0]))
}
