// Replays shared/fixtures/voices/ (docs/specs/voice-prints.md R7, section Fixtures) strictly: each file's shape is checked
// first (FixtureShape.swift), so a key misspelt or missing, a wrong type or an omitted null fails instead of reading as
// absent; an empty case list, a rule other than R7 and a missing or extra file fail too.
import Foundation
import Testing
@testable import DeliaCore

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private let folder = shared.appending(path: "fixtures/voices")

enum VoicesShapes {
    private static let rules = Shape.list(.string)
    private static let kept = Shape.object(["note": .string, "speaker": .string, "startMs": .number, "model": .string, "q15": .list(.number)])
    static let centroid = Shape.object(["rules": rules, "cases": .list(.object([
        "name": .string, "model": .string, "prints": .list(kept), "expected": .null(.list(.number)),
    ]))])
}

private func load<T: Decodable>(_ type: T.Type, _ name: String, _ shape: Shape) throws -> T {
    try JSONDecoder().decode(type, from: shaped(Data(contentsOf: folder.appending(path: name)), shape, name))
}
/// A file's `rules`: R7 and no other.
private func ruled(_ rules: [String]) -> Bool { rules == ["R7"] }

private struct Centroids: Decodable {
    struct Case: Decodable { let name, model: String; let prints: [RememberedPrint]; let expected: [Double]? }
    let rules: [String]; let cases: [Case]
}

// spec: voice-prints R7
@Test func theVoicesFolderHoldsItsFiles() throws {
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path()).filter { $0.hasSuffix(".json") }
    #expect(Set(names) == ["centroid.json"])
}

// spec: voice-prints R7
@Test func everyVoiceCentroidCase() throws {
    let f = try load(Centroids.self, "centroid.json", VoicesShapes.centroid)
    try #require(ruled(f.rules) && !f.cases.isEmpty)
    for c in f.cases {
        let actual = voiceCentroid(prints: c.prints, model: c.model)
        if let expected = c.expected {
            let actual = try #require(actual, "\(c.name)")
            #expect(actual.count == expected.count && zip(actual, expected).allSatisfy { abs(Double($0) - $1) <= 1e-6 }, "\(c.name): \(actual)")
        } else {
            #expect(actual == nil, "\(c.name)")
        }
    }
}
