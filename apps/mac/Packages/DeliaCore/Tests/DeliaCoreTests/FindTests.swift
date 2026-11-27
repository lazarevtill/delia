import DeliaCore
import Foundation
import Testing

// Replays `shared/fixtures/note/find.json` (docs/specs/note.md R26) through the path a row takes, the lines' matches, their
// marks and the pieces a line is shown in, as Windows' `find.test.ts` does, then pins the current match and Next and Previous.
private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")

private struct Fixture: Decodable {
    struct Case: Decodable { let name: String; let text: String; let query: String; let marked: String }
    let rules: [String]; let cases: [Case]
}

/// The line's words as the transcript shows them, through the production path a row takes (`matches`, `marks`, `pieces`):
/// each match in brackets, as the fixture writes them, and the current one, the first, in braces.
private func marked(_ text: String, _ query: String) -> String {
    let found = Find.matches([NoteLine(id: "l", speaker: "me", startMs: 0, endMs: 1, text: text)], query)
    return Find.pieces(text, Find.marks(found, current: found.isEmpty ? nil : 0)["l"] ?? []).map { piece in
        switch piece.mark {
        case .current?: "{" + piece.text + "}"
        case .match?: "[" + piece.text + "]"
        case nil: piece.text
        }
    }.joined()
}
/// The fixture's brackets, the first one in braces, as `marked` writes the current match.
private func current(_ marked: String) -> String {
    guard let open = marked.unicodeScalars.firstIndex(of: "["), let close = marked.unicodeScalars[open...].firstIndex(of: "]") else { return marked }
    var scalars = marked.unicodeScalars
    scalars.replaceSubrange(close...close, with: ["}"]); scalars.replaceSubrange(open...open, with: ["{"])
    return String(scalars)
}

// spec: note R26
@Test func everyFindCaseMarksItsMatches() throws {
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: shared.appending(path: "fixtures/note/find.json")))
    #expect(fixture.rules == ["R26"] && fixture.cases.count >= 16)
    for c in fixture.cases {
        // Compared by Unicode scalars, never by Swift's string equality, which takes a decomposed accent for a composed one.
        #expect(Array(marked(c.text, c.query).unicodeScalars) == Array(current(c.marked).unicodeScalars), "\(c.name)")
    }
    // Beside the fixture's: a decomposed accent in the words with a composed one typed, and a joined emoji.
    #expect(Array(marked("Jose\u{301} y jose", "josé").unicodeScalars) == Array("{Jose\u{301}} y [jose]".unicodeScalars))
    #expect(Array(marked("👩‍💻 ok 👩‍💻", "👩").unicodeScalars) == Array("{👩‍💻} ok [👩‍💻]".unicodeScalars))
}

// spec: note R26: the Mac takes a whole character, also a symbol's skin tone, which is no combining mark
@Test func aMatchTakesTheWholeCharacterItEndsInside() {
    #expect(marked("👍🏽 ok 👍", "👍") == "{👍🏽} ok [👍]")
}

private func line(_ id: String, _ startMs: Int64, _ text: String) -> NoteLine { NoteLine(id: id, speaker: "me", startMs: startMs, endMs: startMs + 1, text: text) }

// spec: note R26: the matches of the lines in their order, each with its line and start
@Test func theMatchesAreInTheLinesInOrder() {
    let lines = [line("a", 0, "The plan is the plan"), line("b", 10, "No"), line("c", 20, "THE end")]
    #expect(Find.matches(lines, "the") == [Find.Match(line: "a", startMs: 0, range: 0..<3), Find.Match(line: "a", startMs: 0, range: 12..<15),
                                           Find.Match(line: "c", startMs: 20, range: 0..<3)])
    #expect(Find.matches(lines, " \n ").isEmpty)
}

// spec: note R26: the current match after the lines change: the one it was, by its line and place; when gone, the first from
// its line's start and place on, else the last; the first for a new text; none with no match
@Test func theCurrentMatchStaysTheOneItWas() {
    let one = Find.Match(line: "a", startMs: 10, range: 0..<2), two = Find.Match(line: "a", startMs: 10, range: 5..<7)
    let three = Find.Match(line: "b", startMs: 20, range: 0..<2), early = Find.Match(line: "e", startMs: 5, range: 0..<2)
    #expect(Find.current([], was: two) == nil && Find.current([one, two], was: nil) == 0)
    #expect(Find.current([early, one, two, three], was: two) == 2, "a line arrived before it")
    // The final transcript replaced the lines: the first from its line's start and place on.
    #expect(Find.current([Find.Match(line: "x", startMs: 10, range: 4..<6), Find.Match(line: "y", startMs: 10, range: 9..<11)], was: two) == 1)
    #expect(Find.current([Find.Match(line: "x", startMs: 12, range: 0..<2)], was: two) == 0)
    #expect(Find.current([early, one], was: three) == 1, "else the last")
}

// spec: note R26: Next and Previous wrap at the ends
@Test func nextAndPreviousWrapAtTheEnds() {
    #expect(Find.step(0, count: 3, by: 1) == 1 && Find.step(2, count: 3, by: 1) == 0)
    #expect(Find.step(0, count: 3, by: -1) == 2 && Find.step(1, count: 3, by: -1) == 0 && Find.step(0, count: 1, by: 1) == 0)
}

// spec: note R26: each line's matches, the current one marked apart, and its words cut at them
@Test func aLinesWordsAreCutAtItsMatchesTheCurrentApart() {
    let found = [Find.Match(line: "a", startMs: 0, range: 0..<1), Find.Match(line: "a", startMs: 0, range: 4..<5), Find.Match(line: "b", startMs: 1, range: 2..<4)]
    let marks = Find.marks(found, current: 1)
    #expect(marks == ["a": [Find.Mark(range: 0..<1, current: false), Find.Mark(range: 4..<5, current: true)], "b": [Find.Mark(range: 2..<4, current: false)]])
    #expect(Find.pieces("a é a", marks["a"]!) == [Find.Piece(text: "a", mark: .match), Find.Piece(text: " é ", mark: nil), Find.Piece(text: "a", mark: .current)])
    #expect(Find.pieces("noël", [Find.Mark(range: 2..<4, current: false)]) == [Find.Piece(text: "no", mark: nil), Find.Piece(text: "ël", mark: .match)])
    #expect(Find.pieces("", []) == [Find.Piece(text: "", mark: nil)])
}

// spec: note R26: marks that no longer fit the words, as after an edit, are left out, never sliced
@Test func marksPastTheWordsAreLeftOut() {
    #expect(Find.pieces("ab", [Find.Mark(range: 5..<9, current: true)]) == [Find.Piece(text: "ab", mark: nil)])
    #expect(Find.pieces("abc", [Find.Mark(range: 0..<2, current: false), Find.Mark(range: 1..<3, current: true), Find.Mark(range: 2..<4, current: false)])
            == [Find.Piece(text: "ab", mark: .match), Find.Piece(text: "c", mark: nil)])
}

// spec: note R26: a line of 50,000 letters, each a match, is found within a bound a slow Mac meets: widening matches to whole
// characters walks the boundaries once
@Test func aLineOfFiftyThousandMatchesIsFoundAtOnce() {
    let text = String(repeating: "a", count: 50_000), clock = ContinuousClock(), start = clock.now
    let found = Find.ranges(text, "a")
    let took = start.duration(to: clock.now)
    #expect(found.count == 50_000 && found.last == 49_999..<50_000)
    #expect(took < .seconds(1), "\(took)")
}
