// Replays `shared/fixtures/collections/` (docs/specs/collections.md, Fixtures).
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private struct RulesFixture: Decodable {
    struct Case: Decodable {
        struct Collection: Decodable { let id: String; let rules: [CollectionRule] }
        let name: String; let collections: [Collection]; let title: String; let people: [String]; let expected: String?
    }
    let rules: [String]; let cases: [Case]
}
private struct ChangesFixture: Decodable {
    struct Change: Decodable {
        let kind: String; let name: String?; let id: String?; let template: String?; let rules: [CollectionRule]?
        let note: String?; let notes: [String]?; let collection: String?
        var change: CollectionChange? {
            switch kind {
            case "add": .add(name: name!)
            case "rename": .rename(id: id!, name: name!)
            case "delete": .delete(id: id!)
            case "template": .template(id: id!, template: template)
            case "rules": .rules(id: id!, rules: rules!)
            case "move": .move(note: note!, collection: collection)
            case "moveMany": .moveMany(notes: notes!, collection: collection)
            case "sorted": .sorted(note: note!, collection: collection)
            default: nil
            }
        }
    }
    struct Case: Decodable {
        struct Expected: Decodable { let after: Collections?; let error: String? }
        let name: String; let before: Collections; let change: Change; let expected: Expected
    }
    struct File: Decodable { let name: String; let bytes: String; let valid: Bool }
    let rules: [String]; let limits: CollectionLimits; let cases: [Case]; let files: [File]
}

// spec: collections R2 R3
@Test func collectionsRulesSortEveryFixtureCase() throws {
    let f = try JSONDecoder().decode(RulesFixture.self, from: Data(contentsOf: shared.appending(path: "fixtures/collections/rules.json")))
    #expect(f.rules == ["R3"] && f.cases.count >= 8)
    for c in f.cases {
        #expect(sortInto(c.collections.map { ($0.id, $0.rules) }, title: c.title, people: c.people) == c.expected, "\(c.name)")
    }
}

// spec: collections R1 R2 R3 R5
@Test func collectionsChangesAndFilesReplayEveryFixtureCase() throws {
    let f = try JSONDecoder().decode(ChangesFixture.self, from: Data(contentsOf: shared.appending(path: "fixtures/collections/changes.json")))
    #expect(f.rules == ["R1", "R2", "R3", "R5"] && f.cases.count >= 20 && f.files.count >= 6)
    for c in f.cases {
        let change = try #require(c.change.change, "Unknown change: \(c.change.kind)")
        do {
            let after = try c.before.changed(change, limits: f.limits)
            #expect(after == c.expected.after, "\(c.name)")
        } catch { #expect(error.rawValue == c.expected.error, "\(c.name)") }
    }
    for file in f.files { #expect((Collections.parse(Data(file.bytes.utf8), limits: f.limits) != nil) == file.valid, "\(file.name)") }
    // What is written reads back as it was; no file is no collections, with `next` 1.
    let some = try Collections().changed(.add(name: "Sales"), limits: f.limits).changed(.move(note: "1", collection: "collection-1"), limits: f.limits)
    #expect(Collections.parse(some.encoded(), limits: f.limits) == some && Collections().next == 1)
    #expect(some.of("1")?.name == "Sales" && some.of("2") == nil)
}

// spec: collections R1: a file whose `next` is the largest whole number reads, and Add is refused, never a crash
@Test func addIsRefusedWhenNoNewIdIsLeft() throws {
    let limits = CollectionLimits(maxCollections: 2, maxNameChars: 8, maxRules: 2, maxRuleChars: 12)
    let last = try #require(Collections.parse(Data(#"{"version": 1, "next": 9223372036854775807, "collections": [], "notes": {}}"#.utf8), limits: limits))
    #expect(throws: CollectionError.noId) { try last.changed(.add(name: "Sales"), limits: limits) }
    #expect(try last.changed(.move(note: "1", collection: nil), limits: limits).notes["1"] == .some(nil))
}

// spec: collections R2 R3: a person's rule compares as Windows compares, byte for byte once folded: a composed and a decomposed
// accent are two names, in a name and in an address's domain
@Test func aPersonRuleComparesAsWindowsDoes() {
    let name = CollectionRule(kind: "person", text: "Ren\u{E9}"), domain = CollectionRule(kind: "person", text: "@caf\u{E9}.example")
    #expect(name.matches(title: "", people: ["REN\u{C9}"]) && !name.matches(title: "", people: ["Rene\u{301}"]))
    #expect(domain.matches(title: "", people: ["ana@caf\u{E9}.example"]) && domain.matches(title: "", people: ["ana@sub.caf\u{E9}.example"]))
    #expect(!domain.matches(title: "", people: ["ana@cafe\u{301}.example"]) && !domain.matches(title: "", people: ["ana@sub.cafe\u{301}.example"]))
}

// spec: collections R2: a rule's words are trimmed of Unicode white space only, as Windows' `trim`, so a person's rule saved with
// a leading zero-width space keeps it, reads back with it and matches only that person
@Test func aRuleKeepsWhatWindowsTrimKeeps() throws {
    let limits = CollectionLimits(maxCollections: 2, maxNameChars: 8, maxRules: 2, maxRuleChars: 12)
    let added = try Collections().changed(.add(name: "Ana"), limits: limits)
    let saved = try added.changed(.rules(id: "collection-1", rules: [CollectionRule(kind: "person", text: " \u{200B}Ana\n")]), limits: limits)
    #expect(saved.collections.first?.rules.map { Array($0.text.unicodeScalars) } == [Array("\u{200B}Ana".unicodeScalars)])
    let read = try #require(Collections.parse(saved.encoded(), limits: limits))
    let rule = try #require(read.collections.first?.rules.first)
    #expect(rule.matches(title: "", people: ["\u{200B}Ana"]) && !rule.matches(title: "", people: ["Ana"]))
}
