// Replays `shared/fixtures/ask/` (docs/specs/ask.md, Fixtures) through the request a question makes and the brief's
// question and people, as `apps/windows/crates/delia-core/tests/ask_fixtures.rs` replays them, and pins the Mac's own fit;
// and `shared/fixtures/ask-sources/` through the order a question across calls offers them in and an answer's sources.
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private func fixture<T: Decodable>(_ name: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: shared.appending(path: "fixtures/ask").appending(path: name)))
}

private struct RequestFixture: Decodable {
    struct Call: Decodable {
        let title, start: String; let minutes: Int; let people: [String]; let agenda: String?; let myNotes: String
        let summary: String?; let lines: [SummaryLine]
        var call: AskCall {
            AskCall(title: title, start: start, minutes: minutes, people: people, agenda: agenda, myNotes: myNotes, summary: summary, lines: lines)
        }
    }
    struct Expected: Decodable { let user: String?; let taken: Int?; let left: Int?; let error: String?; let withoutTranscript: Bool? }
    struct Case: Decodable { let name, question: String; let calls: [Call]; let maxChars: Int; let one: Bool?; let expected: Expected }
    let rules: [String]; let labels: AskLabels; let cases: [Case]
}

private let labels = AskLabels(question: "Question", call: "Call {0}", minutes: "min", people: "People", agenda: "Agenda", myNotes: "My notes",
                               summary: "Summary", transcript: "Transcript")
private func call(_ title: String = "Sync", people: [String] = [], agenda: String? = nil, myNotes: String = "", summary: String? = nil,
                  lines: [SummaryLine] = []) -> AskCall {
    AskCall(title: title, start: "2026-11-17 11:00", minutes: 30, people: people, agenda: agenda, myNotes: myNotes, summary: summary, lines: lines)
}

// spec: ask R1 R2 R6
@Test func requestFixturesMatch() throws {
    let f: RequestFixture = try fixture("request.json")
    #expect(f.rules == ["R1", "R2"] && f.cases.count >= 7)
    for c in f.cases {
        let calls = c.calls.map(\.call)
        let got = c.one == true
            ? askOne(labels: f.labels, question: c.question, call: calls[0], maxChars: c.maxChars)
            : askRequest(labels: f.labels, question: c.question, calls: calls, maxChars: c.maxChars)
        if c.expected.error == "tooLong" { #expect(got == nil, "\(c.name)"); continue }
        let user = try #require(c.expected.user), taken = try #require(c.expected.taken), left = try #require(c.expected.left)
        let omitted = c.expected.withoutTranscript ?? false
        #expect(got == Asked(user: user, taken: taken, left: left, withoutTranscript: omitted), "\(c.name)")
    }
}

private struct BriefFixture: Decodable {
    struct Labels: Decodable { let brief, meeting, people, agenda: String }
    struct Question: Decodable { let name, title: String; let people: [String]; let agenda, question: String }
    struct People: Decodable { let name: String; let event, call: [String]; let shared: Bool }
    let rules: [String]; let labels: Labels; let questions: [Question]; let people: [People]
}

// spec: ask R5
@Test func briefFixturesMatch() throws {
    let f: BriefFixture = try fixture("brief.json")
    #expect(f.rules == ["R5"] && !f.questions.isEmpty && !f.people.isEmpty)
    let labels = BriefLabels(brief: f.labels.brief, meeting: f.labels.meeting, people: f.labels.people, agenda: f.labels.agenda)
    for c in f.questions { #expect(briefQuestion(labels: labels, title: c.title, people: c.people, agenda: c.agenda) == c.question, "\(c.name)") }
    for c in f.people { #expect(sharesPeople(meeting: c.event, call: c.call) == c.shared, "\(c.name)") }
    // Names compare as Rust's `to_lowercase` and `==`: a composed and a decomposed letter are two names.
    #expect(!sharesPeople(meeting: ["Jos\u{E9}"], call: ["Jose\u{301}"]))
    #expect(sharesPeople(meeting: ["\u{2003}ÉMILE "], call: ["émile"]))
}

// spec: ask R2: the size is counted in Unicode scalars, as Rust counts `chars()`: a letter with its combining mark is two
@Test func theRequestIsCountedInScalars() throws {
    let question = "Who said e\u{301}?" // 12 scalars, 11 characters
    let line = "Question: " + question
    #expect(line.unicodeScalars.count == 22 && line.count == 21)
    #expect(AskBuilding(labels: labels, question: question, maxChars: 21) == nil)
    #expect(AskBuilding(labels: labels, question: question, maxChars: 22) != nil)
    // A call's block is counted the same way: one that fits by characters but not by scalars is not carried.
    let summary = "Cafe\u{301}"
    var building = try #require(AskBuilding(labels: labels, question: question, maxChars: 1000))
    let block = "Call 1: Sync (2026-11-17 11:00, 30 min)\nSummary:\n" + summary
    let exact = line.unicodeScalars.count + 2 + block.unicodeScalars.count
    building = try #require(AskBuilding(labels: labels, question: question, maxChars: exact - 1))
    #expect(building.offer(call(summary: summary)) == .full)
    building = try #require(AskBuilding(labels: labels, question: question, maxChars: exact))
    #expect(building.offer(call(summary: summary)) == .carried)
    #expect(building.finish(left: 0).user.unicodeScalars.count == exact)
}

// spec: ask R2: once a call does not fit, the request is full: a later call is never carried, nor even read for whether it
// says something
@Test func noCallIsHeldPastTheFirstThatDoesNotFit() throws {
    var building = try #require(AskBuilding(labels: labels, question: "When?", maxChars: 80))
    #expect(building.offer(call(myNotes: String(repeating: "x", count: 100))) == .full)
    #expect(building.offer(call()) == .full, "a call with nothing to say is not looked at")
    #expect(building.offer(call(myNotes: "Hi")) == .full, "a short call that would fit is not carried")
    #expect(building.finish(left: 3) == Asked(user: "Question: When?", taken: 0, left: 3))
    // Before it is full, a call with nothing to say is passed over and the next goes.
    building = try #require(AskBuilding(labels: labels, question: "When?", maxChars: 200))
    #expect(building.offer(call(myNotes: " \n ")) == .passed)
    #expect(building.offer(call(myNotes: "Hi")) == .carried)
    #expect(building.finish(left: 0).taken == 1)
}

// spec: ask R2: a call fits alone when its block, numbered 1, fits after the question's line alone, whatever is carried
@Test func aCallFitsAloneExactlyAtTheSize() throws {
    let long = call(summary: String(repeating: "s", count: 50))
    let alone = "Question: When?".unicodeScalars.count + 2 + "Call 1: Sync (2026-11-17 11:00, 30 min)\nSummary:\n".unicodeScalars.count + 50
    var building = try #require(AskBuilding(labels: labels, question: "When?", maxChars: alone))
    #expect(building.fitsAlone(long))
    #expect(try #require(AskBuilding(labels: labels, question: "When?", maxChars: alone - 1)).fitsAlone(long) == false)
    // After a call is carried it no longer fits after it, but still fits alone.
    #expect(building.offer(call(myNotes: "Hi")) == .carried)
    #expect(building.fitsAlone(long))
    #expect(building.offer(long) == .full)
}

// spec: ask R2: without its transcript, a call is measured by its title, people, agenda and My notes, which a summary would
// not take away
@Test func withoutItsTranscriptACallIsMeasuredByItsTitlePeopleAgendaAndMyNotes() throws {
    let lines = (0..<20).map { SummaryLine(speaker: "Me", startMs: Int64($0) * 1000, text: "A line of the call.") }
    let talk = call(people: ["Ana"], agenda: " Ship ", myNotes: "Hi", lines: lines)
    let head = "Call 1: Sync (2026-11-17 11:00, 30 min)\nPeople: Ana\nAgenda:\nShip\nMy notes:\nHi"
    let size = "Question: When?".unicodeScalars.count + 2 + head.unicodeScalars.count
    let building = try #require(AskBuilding(labels: labels, question: "When?", maxChars: size))
    #expect(!building.fitsAlone(talk), "its transcript does not fit")
    #expect(building.fitsAlone(talk, withoutTranscript: true))
    #expect(try #require(AskBuilding(labels: labels, question: "When?", maxChars: size - 1)).fitsAlone(talk, withoutTranscript: true) == false)
    // A summarised call is measured by its summary either way.
    let summarised = call(people: ["Ana"], agenda: " Ship ", myNotes: "Hi", summary: "S", lines: lines)
    #expect(building.fitsAlone(summarised) == building.fitsAlone(summarised, withoutTranscript: true))
}

// MARK: Sources (R7, R8): `shared/fixtures/ask-sources/`, as `ask_sources_fixtures.rs` and `sources.test.ts` replay it.

private func sourcesFixture<T: Decodable>(_ name: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: shared.appending(path: "fixtures/ask-sources").appending(path: name)))
}

private struct ChooseFixture: Decodable {
    struct Line: Decodable { let speaker, text: String }
    struct Call: Decodable {
        let start, title: String; let people: [String]; let collection: String?; let myNotes: String; let summary: String?; let lines: [Line]
        var call: AskCall {
            AskCall(title: title, start: start, minutes: 1, people: people, agenda: nil, myNotes: myNotes, summary: summary,
                    lines: lines.map { SummaryLine(speaker: $0.speaker, startMs: 0, text: $0.text) })
        }
    }
    struct Case: Decodable { let name, question, today: String; let calls: [Call]; let order: [Int] }
    let rules: [String]; let dates: AskDates; let cases: [Case]
}

// spec: ask R7
@Test func everyQuestionOffersTheCallsInTheOrderTheFixtureExpects() throws {
    let f: ChooseFixture = try sourcesFixture("choose.json")
    #expect(f.rules == ["R7"] && f.cases.count >= 17)
    for c in f.cases {
        var ranking = AskRanking(question: c.question, dates: f.dates, today: c.today)
        for call in c.calls { ranking.add(call.call, collection: call.collection) }
        #expect(ranking.order() == c.order, "\(c.name)")
    }
}

// spec: ask R7. Cached calls still use the collection name read for this question.
@Test func cachedWordsStopAtFieldBoundariesAndFollowTheCurrentCollection() throws {
    let f: ChooseFixture = try sourcesFixture("choose.json")
    let note = AskRanking.Text(call("Café", people: ["Ёж"], myNotes: "one", summary: "two",
                                  lines: [SummaryLine(speaker: "Ana", startMs: 0, text: "three")]))
    func order(_ question: String, name: String? = nil) -> [Int] {
        var ranking = AskRanking(question: question, dates: f.dates, today: "2026-11-18")
        ranking.add(call(), collection: nil)
        ranking.add(note, collection: name)
        return ranking.order()
    }
    for word in ["CAFÉ", "еж", "ONE", "two", "ana", "three"] { #expect(order(word) == [1, 0]) }
    for word in ["caféеж", "ежplan", "onetwo", "twoana"] { #expect(order(word, name: "Plan") == [0, 1]) }
    #expect(order("plan", name: "Plan") == [1, 0])
    #expect(order("plan", name: "Later") == [0, 1])
}

private struct MarksFixture: Decodable {
    struct Part: Decodable {
        let text: String?; let call: Int?; let time: String?; let ms: Int64?
        var part: AskSourcePart { call.map { .source(AskSource(call: $0, time: time, ms: ms)) } ?? .text(text ?? "") }
    }
    struct Case: Decodable { let name, text: String; let calls: Int; let parts: [Part] }
    struct Cite: Decodable { let name, text: String; let calls: Int; let cites: Bool }
    struct Formatted: Decodable {
        let name, text, strong, em, code: String
        let calls: Int
        let sources: [Part]
    }
    let rules: [String]; let cases: [Case]; let cites: [Cite]; let formatted: [Formatted]
}

// spec: ask R8
@Test func aMarkOfTheCallsCarriedIsASourceWithTheFirstTimeOfTheSentenceItEnds() throws {
    let f: MarksFixture = try sourcesFixture("marks.json")
    #expect(f.rules == ["R8"] && f.cases.count >= 17)
    for c in f.cases { #expect(askSources(c.text, calls: c.calls) == c.parts.map(\.part), "\(c.name)") }
}

// spec: ask R8
@Test func anAnswerWithNoMarkShownAsASourceFallsBackToTheListOfCalls() throws {
    let f: MarksFixture = try sourcesFixture("marks.json")
    #expect(f.cites.count >= 4)
    for c in f.cites { #expect(askCites(c.text, calls: c.calls) == c.cites, "\(c.name)") }
}

// spec: ask R8: an answer across calls shows each mark as a source run with its call's number, the time its sentence gives
// read across changes of style within the block; the same text with no sources, as a summary is read, keeps the
// mark as text, and a source never joins the text of a link beside it
@Test func anAnswersBlocksCarryItsSourcesOnlyWhenAskedFor() {
    let source = AskSource(call: 2, time: "12:05", ms: 725000)
    #expect(summaryBlocks("Ana agreed (12:05) [2].", sources: 3) == [.paragraph([
        SummaryRun("Ana agreed "), SummaryRun("12:05", ms: 725000), SummaryRun(" "), SummaryRun("2", source: source), SummaryRun(".")])])
    #expect(summaryBlocks("Ana agreed (12:05) [2].") == [.paragraph([SummaryRun("Ana agreed "), SummaryRun("12:05", ms: 725000), SummaryRun(" [2].")])])
    #expect(summaryBlocks("- **Prices rise [1]**", sources: 1)
        == [.list(ordered: false, items: [SummaryItem(runs: [SummaryRun("Prices rise ", style: .bold), SummaryRun("1", style: .bold, source: AskSource(call: 1))])])])
    #expect(summaryBlocks("See [notes](https://x.test) [1]", sources: 1)
        == [.paragraph([SummaryRun("See [notes](https://x.test) "), SummaryRun("1", source: AskSource(call: 1))])])
}

// spec: ask R8, summary R16 R22
@Test func aSourceKeepsItsSentenceAcrossEmphasisCodeAndLinks() throws {
    let f: MarksFixture = try sourcesFixture("marks.json")
    #expect(!f.formatted.isEmpty)
    for c in f.formatted {
        let blocks = summaryBlocks(c.text, sources: c.calls)
        guard case .paragraph(let runs) = blocks.first else { Issue.record("No paragraph: \(c.name)"); continue }
        let actual = runs.compactMap(\.source).map(AskSourcePart.source)
        #expect(actual == c.sources.map(\.part), "\(c.name)")
        func styled(_ style: SummaryRun.Style) -> String { runs.filter { $0.style.contains(style) }.map(\.text).joined() }
        #expect(styled(.bold) == c.strong, "\(c.name)")
        #expect(styled(.emphasis) == c.em, "\(c.name)")
        #expect(styled(.code) == c.code, "\(c.name)")
    }
}
