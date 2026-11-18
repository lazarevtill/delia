// Replays `shared/fixtures/import/titles.json` (docs/specs/import.md, Fixtures).
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")

// spec: import R2
@Test func importTitlesReplayEveryFixtureCase() throws {
    struct Fixture: Decodable {
        struct Case: Decodable { let name: String; let file: String; let expected: String? }
        let rules: [String]; let cases: [Case]
    }
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: shared.appending(path: "fixtures/import/titles.json")))
    #expect(fixture.rules == ["R2"] && fixture.cases.count >= 7)
    for c in fixture.cases { #expect(importTitle(c.file) == c.expected, "\(c.name)") }
}
