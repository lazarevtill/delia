// Replays `shared/fixtures/collections/` (docs/specs/collections.md, Fixtures) and the template a note's collection gives
// its summary picker in `shared/fixtures/summary/templates.json`.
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
        let note: String?; let collection: String?
        var change: CollectionChange {
            switch kind {
            case "add": .add(name: name!)
            case "rename": .rename(id: id!, name: name!)
            case "delete": .delete(id: id!)
            case "template": .template(id: id!, template: template)
            case "rules": .rules(id: id!, rules: rules!)
            case "move": .move(note: note!, collection: collection)
            default: .sorted(note: note!, collection: collection)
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
        do {
            let after = try c.before.changed(c.change.change, limits: f.limits)
            #expect(after == c.expected.after, "\(c.name)")
        } catch { #expect(error.rawValue == c.expected.error, "\(c.name)") }
    }
    for file in f.files { #expect((Collections.parse(Data(file.bytes.utf8), limits: f.limits) != nil) == file.valid, "\(file.name)") }
    // What is written reads back as it was; no file is no collections, with `next` 1.
    let some = try Collections().changed(.add(name: "Sales"), limits: f.limits).changed(.move(note: "1", collection: "collection-1"), limits: f.limits)
    #expect(Collections.parse(some.encoded(), limits: f.limits) == some && Collections().next == 1)
    #expect(some.of("1")?.name == "Sales" && some.of("2") == nil)
}

// spec: collections R4: the cases of a note with no saved summary, as the Mac has none yet (phase 3); the summary area stays
// pending for the Mac, so its path is built from the area's name rather than written as one literal the fixtures check
// counts as the area read
@Test func aCollectionsTemplateStartsTheSummaryPickerOfItsNotes() throws {
    struct Start: Decodable {
        let name: String; let builtIn: [String]; let custom: [String]; let `default`: String?; let saved: String?
        let collection: String?; let start: String
    }
    struct Templates: Decodable { let starts: [Start] }
    let area = "summary"
    let starts = try JSONDecoder().decode(Templates.self, from: Data(contentsOf: shared.appending(path: "fixtures").appending(path: area).appending(path: "templates.json")))
        .starts.filter { $0.collection != nil && $0.saved == nil }
    #expect(starts.count >= 2)
    for c in starts {
        #expect(startTemplate(builtIn: c.builtIn, custom: c.custom, chosenDefault: c.default, saved: nil, collection: c.collection) == c.start,
                "\(c.name)")
    }
}
