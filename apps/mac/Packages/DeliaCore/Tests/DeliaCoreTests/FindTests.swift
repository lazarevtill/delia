import DeliaCore
import Foundation
import Testing

// Replays `shared/fixtures/note/find.json` (docs/specs/note.md R26) through the match rule, as Windows' `find.test.ts` does.
private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")

private struct Fixture: Decodable {
    struct Case: Decodable { let name: String; let text: String; let query: String; let marked: String }
    let rules: [String]; let cases: [Case]
}

/// The line's words with each match in brackets, as the fixture writes them.
private func marked(_ text: String, _ query: String) -> String {
    let scalars = Array(text.unicodeScalars)
    var out = "", at = 0
    for range in Find.ranges(text, query) {
        out += String(String.UnicodeScalarView(scalars[at..<range.lowerBound])) + "["
        out += String(String.UnicodeScalarView(scalars[range])) + "]"
        at = range.upperBound
    }
    return out + String(String.UnicodeScalarView(scalars[at...]))
}

// spec: note R26
@Test func everyFindCaseMarksItsMatches() throws {
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: shared.appending(path: "fixtures/note/find.json")))
    #expect(fixture.rules == ["R26"] && fixture.cases.count >= 16)
    for c in fixture.cases {
        // Compared by Unicode scalars, never by Swift's string equality, which takes a decomposed accent for a composed one.
        #expect(Array(marked(c.text, c.query).unicodeScalars) == Array(c.marked.unicodeScalars), "\(c.name)")
    }
}

// spec: note R26: the Mac takes a whole character, also a symbol's skin tone, which is no combining mark
@Test func aMatchTakesTheWholeCharacterItEndsInside() {
    #expect(marked("👍🏽 ok 👍", "👍") == "[👍🏽] ok [👍]")
}
