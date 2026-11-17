// Replays `shared/fixtures/insights/insights.json` (docs/specs/insights.md, Fixtures) and checks the shipped limits.
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private struct Fixture: Decodable {
    struct Line: Decodable { let speaker: String; let startMs: Int64; let endMs: Int64; let text: String }
    struct Case: Decodable { let name: String; let lines: [Line]; let expected: [SpeakerInsight] }
    let rules: [String]; let limits: InsightLimits; let cases: [Case]
}

// spec: insights R1
@Test func insightsReplayEveryFixtureCase() throws {
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: shared.appending(path: "fixtures/insights/insights.json")))
    #expect(fixture.rules == ["R1"] && fixture.cases.count >= 7)
    for c in fixture.cases {
        let lines = c.lines.enumerated().map { NoteLine(id: "l\($0)", speaker: $1.speaker, startMs: $1.startMs, endMs: $1.endMs, text: $1.text) }
        #expect(insights(lines, limits: fixture.limits) == c.expected, "\(c.name)")
    }
    // The app reads the same keys from the shipped file.
    _ = try JSONDecoder().decode(InsightLimits.self, from: Data(contentsOf: shared.appending(path: "config/insights.json")))
}

// spec: insights R1: a hand-edited note's times never trap the sums
@Test func insightsOfHugeTimesDoNotTrap() {
    let lines = (0..<3).map { NoteLine(id: "l\($0)", speaker: "me", startMs: 0, endMs: .max, text: "a") }
    let shown = insights(lines, limits: InsightLimits(monologueGapMs: 2000, minPaceSeconds: 10, fastWpm: 175))
    #expect(shown.count == 1 && shown[0].share == 100)
}
