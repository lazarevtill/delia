// Replays `shared/fixtures/vocabulary/` (docs/specs/vocabulary.md, Fixtures) and reads the shipped limits.
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private func fixture<T: Decodable>(_ name: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: shared.appending(path: "fixtures/vocabulary/\(name)")))
}

// spec: vocabulary R2
@Test func vocabularyReplacesEveryFixtureCase() throws {
    struct Fixture: Decodable {
        struct Case: Decodable { let name: String; let text: String; let entries: [[String]]; let expected: String }
        let rules: [String]; let cases: [Case]
    }
    let replace: Fixture = try fixture("replace.json")
    #expect(replace.rules == ["R2"] && replace.cases.count >= 11)
    for c in replace.cases {
        let entries = c.entries.map { VocabularyEntry(heard: $0[0], written: $0[1]) }
        #expect(vocabularyReplaced(c.text, entries: entries) == c.expected, "\(c.name)")
    }
}

// spec: vocabulary R1
@Test func vocabularyChecksEveryFixtureCase() throws {
    struct Fixture: Decodable {
        struct Expected: Decodable { let entries: [VocabularyEntry]?; let error: String? }
        struct Case: Decodable { let name: String; let entries: [VocabularyEntry]; let expected: Expected }
        let rules: [String]; let limits: VocabularyLimits; let cases: [Case]
    }
    let checks: Fixture = try fixture("entries.json")
    #expect(checks.rules == ["R1"] && checks.cases.count >= 8)
    for c in checks.cases {
        do {
            let kept = try vocabularyChecked(c.entries, limits: checks.limits)
            #expect(kept == c.expected.entries, "\(c.name)")
        } catch {
            #expect(error.rawValue == c.expected.error, "\(c.name)")
        }
    }
}

// spec: vocabulary R1: the shipped limits read and allow a vocabulary
@Test func theShippedVocabularyLimitsRead() throws {
    let limits = try JSONDecoder().decode(VocabularyLimits.self, from: Data(contentsOf: shared.appending(path: "config/vocabulary.json")))
    #expect(limits.maxEntries > 0 && limits.maxChars > 0)
}
