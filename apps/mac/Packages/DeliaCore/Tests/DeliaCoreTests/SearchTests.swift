@testable import DeliaCore
import Foundation
import Testing

// Replays `shared/fixtures/search/search.json` (docs/specs/search.md) through the match and its snippets (R1) and the
// Notes list's filters (R2), as Windows' `search_fixtures.rs` does.
private let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/fixtures/search/search.json")

private struct Fixture: Decodable {
    struct Found: Decodable { let name: String; let fields: [[String]]; let query: String; let maxChars: Int; let perCall: Int; let expected: [[String]]? }
    struct Filter: Decodable { let person: String?; let from: String?; let to: String? }
    struct Passes: Decodable { let name: String; let startLocal: String; let people: [String]; let filter: Filter; let passes: Bool }
    let rules: [String]; let found: [Found]; let filters: [Passes]
}

private func load() throws -> Fixture { try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: fixture)) }

// spec: search R1
@Test func aCallMatchesWhenEveryWordIsInItWithItsSnippets() throws {
    let cases = try load().found
    #expect(!cases.isEmpty)
    for c in cases {
        let lines = c.fields.map { SearchLine($0[0], $0[1]) }
        let got = Search.found(Search.Text(lines), words: Search.words(c.query), maxChars: c.maxChars, perCall: c.perCall)
        #expect(got == c.expected?.map { SearchLine($0[0], $0[1]) }, "\(c.name)")
    }
}

// spec: search R2
@Test func theFiltersPassACallByItsDayAndItsPeople() throws {
    let fixture = try load()
    #expect(fixture.rules == ["R1", "R2"] && !fixture.filters.isEmpty)
    for c in fixture.filters {
        let filter = SearchFilter(person: c.filter.person, from: c.filter.from, to: c.filter.to)
        #expect(Search.passes(startLocal: c.startLocal, people: c.people, filter: filter) == c.passes, "\(c.name)")
    }
}

// spec: search R1
@Test func aNoteIsReadAsTitleMyNotesSummaryAndTranscriptWithEachSpeakersName() {
    var note = StoredNote(header: NoteHeader(id: "1", title: "Planning", startMs: 0, startLocal: "2026-11-17 09:00"))
    note.body.myNotes = "first\n\nsecond\r\nthird"
    note.body.speakers = [NoteSpeaker(id: "p1", name: "Ana", color: 0, isMe: false)]
    note.body.lines = [NoteLine(id: "a", speaker: "p1", startMs: 0, endMs: 1, text: "We ship."),
                       NoteLine(id: "b", speaker: "p9", startMs: 1, endMs: 2, text: "Who?")]
    let head = [SearchLine("title", "Planning")] + ["first", "", "second", "third"].map { SearchLine("myNotes", $0) }
    let transcript = [SearchLine("transcript", "Ana: We ship."), SearchLine("transcript", "p9: Who?")]
    let points = ["## Points", "", "- [x] Ship (0:00)"].map { SearchLine("summary", $0) }
    expectLines(Search.Text(note: note, summary: nil), head + transcript)
    expectLines(Search.Text(note: note, summary: "## Points\n\n- [x] Ship (0:00)"), head + points + transcript)
    expectLines(Search.Text(note: note, summary: "Ship"), head + [SearchLine("summary", "Ship")] + transcript)
}

// spec: search R1. Keep one transcript field per turn, even with duplicate ids, a fallback id and embedded LF.
@Test func aSpeakersNameAndWordsNeverSplitASearchLine() {
    var note = StoredNote(header: NoteHeader(id: "1", title: "\nTitle", startMs: 0, startLocal: "2026-11-17 09:00"))
    note.body.speakers = [NoteSpeaker(id: "p1", name: "Ana\nS.", color: 0, isMe: false),
                          NoteSpeaker(id: "p1", name: "Wrong", color: 1, isMe: true)]
    note.body.lines = [NoteLine(id: "a", speaker: "p1", startMs: 0, endMs: 1, text: "Будет\nплан."),
                       NoteLine(id: "b", speaker: "p\n9", startMs: 1, endMs: 2, text: "Plan\u{0} mañana."),
                       NoteLine(id: "c", speaker: "p1", startMs: 2, endMs: 3, text: "")]
    let text = Search.Text(note: note, summary: "\n")
    let transcript = [SearchLine("transcript", "Ana S.: Будет план."),
                      SearchLine("transcript", "p 9: Plan\u{0} mañana."), SearchLine("transcript", "Ana S.: ")]
    expectLines(text, [SearchLine("title", " Title"), SearchLine("summary", "")] + transcript)
    #expect(Search.found(text, words: Search.words("план MAÑANA"), maxChars: 60, perCall: 3) == Array(transcript.prefix(2)))
}

private func expectLines(_ text: Search.Text, _ lines: [SearchLine]) {
    #expect(text.joined.utf8.elementsEqual(lines.map(\.text).joined(separator: "\n").utf8))
    #expect(text.runs.flatMap { Array(repeating: $0.field, count: $0.count) } == lines.map(\.field))
}

// spec: search R1. Match Rust str::lines in both text fields, including interior blank lines.
@Test func notesAndSummarySeparateLinesOnlyAtLFOrCRLF() {
    var note = StoredNote(header: NoteHeader(id: "1", title: "Plan", startMs: 0, startLocal: "2026-11-17 09:00"))
    note.body.myNotes = "alpha\u{2028}beta\n\ngamma\r\ndelta\r"
    let pieces = ["alpha\u{2028}beta", "", "gamma", "delta\r"]
    let expected = [SearchLine("title", "Plan")] + pieces.map { SearchLine("myNotes", $0) } + pieces.map { SearchLine("summary", $0) }
    expectLines(Search.Text(note: note, summary: note.body.myNotes), expected)
}

// spec: search R1: characters are Unicode scalars, as Rust's `char`, so a combining accent and each part of a joined emoji
// count on their own; the expected cuts are those of `search.rs`.
@Test func aSnippetCountsUnicodeScalarsAsTheRustRuleDoes() {
    let accents = Search.Text([SearchLine("myNotes", "cafe\u{301} cafe\u{301} cafe\u{301} cafe\u{301} budget cafe\u{301}")])
    #expect(Search.found(accents, words: Search.words("budget"), maxChars: 12, perCall: 1) == [SearchLine("myNotes", "…cafe\u{301} budget…")])
    let emoji = Search.Text([SearchLine("transcript", "Me: 👩\u{200D}👩\u{200D}👧 family plan budget")])
    #expect(Search.found(emoji, words: Search.words("family"), maxChars: 10, perCall: 1) == [SearchLine("transcript", "…\u{200D}👩\u{200D}👧 famil…")])
}

// spec: search R2: a person is compared as Windows compares one: trimmed of Unicode white space only and folded, then byte for
// byte, so a composed and a decomposed accent are two people and a leading zero-width space is kept
@Test func aPersonIsComparedAsWindowsComparesOne() {
    let composed = SearchFilter(person: "Ren\u{E9}"), decomposed = SearchFilter(person: "Rene\u{301}")
    #expect(Search.passes(startLocal: "2026-11-18 09:00", people: [" REN\u{C9} "], filter: composed))
    #expect(!Search.passes(startLocal: "2026-11-18 09:00", people: ["Rene\u{301}"], filter: composed))
    #expect(!Search.passes(startLocal: "2026-11-18 09:00", people: ["Ren\u{E9}"], filter: decomposed))
    #expect(!Search.passes(startLocal: "2026-11-18 09:00", people: ["\u{200B}Ana"], filter: SearchFilter(person: "Ana")))
    #expect(Search.passes(startLocal: "2026-11-18 09:00", people: ["\u{200B}Ana"], filter: SearchFilter(person: "\u{200B}ana")))
}

// Replays `shared/fixtures/search/sidebar.json` through the sidebar's order and its question rule (R3), with the question
// words of `shared/config/notes.json`, as Windows' `search_fixtures.rs` and `search.test.ts` do.
private struct Sidebar: Decodable {
    struct Rank: Decodable { let name: String; let title: String; let people: [String]; let collection: String?; let query: String; let rank: Int }
    struct Question: Decodable { let text: String; let ask: String? }
    let rules: [String]; let ranks: [Rank]; let questions: [Question]
}
private func sidebar() throws -> Sidebar {
    try JSONDecoder().decode(Sidebar.self, from: Data(contentsOf: fixture.deletingLastPathComponent().appending(path: "sidebar.json")))
}
private struct NotesConfig: Decodable { struct Search: Decodable { let questionWords: [String] }; let search: Search }
private func questionWords() throws -> [String] {
    let checkout = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    return try JSONDecoder().decode(NotesConfig.self, from: Data(contentsOf: checkout.appending(path: "shared/config/notes.json"))).search.questionWords
}

// spec: search R3
@Test func theSidebarRanksATitleThenPeopleAndTheCollectionThenTheRest() throws {
    let fixture = try sidebar()
    #expect(fixture.rules == ["R3"] && !fixture.ranks.isEmpty)
    for c in fixture.ranks {
        #expect(Search.rank(title: c.title, people: c.people, collection: c.collection, words: Search.words(c.query)) == c.rank, "\(c.name)")
    }
}

// spec: search R3
@Test func theSidebarOffersAskAboutThisForAQuestion() throws {
    let cases = try sidebar().questions, words = try questionWords()
    #expect(!cases.isEmpty && !words.isEmpty)
    for c in cases {
        #expect(Search.askPlace(c.text, questionWords: words)?.rawValue == c.ask, "\(c.text)")
    }
}

// spec: search R3: a question word is compared by its Unicode scalars, as Windows compares strings, so a decomposed accent is
// another word than the list's composed one.
@Test func aQuestionWordIsComparedByItsScalars() {
    #expect(Search.askPlace("Qué dijo", questionWords: ["qu\u{E9}"]) == .last)
    #expect(Search.askPlace("Que\u{301} dijo", questionWords: ["qu\u{E9}"]) == nil)
}
