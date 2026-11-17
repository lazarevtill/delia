// Replays `shared/fixtures/fillers/fillers.json` (docs/specs/fillers.md, Fixtures) and checks the shipped list.
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private struct Fixture: Decodable {
    struct Case: Decodable { let name: String; let text: String; let expected: String }
    let rules: [String]; let words: [String]; let cases: [Case]
}

// spec: fillers R1
@Test func fillersReplayEveryFixtureCase() throws {
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: shared.appending(path: "fixtures/fillers/fillers.json")))
    #expect(fixture.rules == ["R1"] && fixture.cases.count >= 28)
    for c in fixture.cases {
        #expect(withoutFillers(c.text, fillers: fixture.words) == c.expected, "\(c.name)")
        // The transcript leaves a line out by the same rule, without building the line.
        #expect(onlyFillers(c.text, fillers: fixture.words) == c.expected.isEmpty, "\(c.name)")
    }
}

// spec: fillers R1: the shipped words are lower case, and none is also a unit or a word of its own
@Test func theShippedFillerWordsAreLowerCaseAndNoUnit() throws {
    let config = try JSONDecoder().decode(FillerWords.self, from: Data(contentsOf: shared.appending(path: "config/fillers.json")))
    #expect(!config.words.isEmpty && config.words.allSatisfy { $0 == $0.lowercased() })
    #expect(!config.words.contains { ["mm", "мм", "em"].contains($0) })
}
