// Replays `shared/fixtures/summary/` tick.json, times.json, mailto.json and speakers.json (docs/specs/summary.md, Fixtures)
// through what an answer's text means to the note page, with the cases Windows' `markdown.test.ts` pins for the safe
// Markdown subset.
import DeliaCore
import Foundation
import Testing

private let folder = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    .appending(path: "shared").appending(path: "fixtures/summary")
/// A fixture, once it has its shape.
private func fixture<T: Decodable>(_ type: T.Type, _ name: String, _ shape: Shape) throws -> T {
    try JSONDecoder().decode(type, from: shaped(Data(contentsOf: folder.appending(path: name)), shape, name))
}
/// The tasks `summaryBlocks` reads, in order: their numbers and ticks.
private func tasks(_ text: String) -> [(task: Int, ticked: Bool)] {
    summaryBlocks(text).flatMap { block -> [(task: Int, ticked: Bool)] in
        guard case .list(_, let items) = block else { return [] }
        return items.compactMap { item in item.task.map { ($0, item.ticked) } }
    }
}

private struct TickFixture: Decodable {
    struct Expected: Decodable { let text: String?; let error: String? }
    struct Case: Decodable { let name: String; let text: String; let tasks: Int; let index: Int; let checked: Bool; let expected: Expected }
    let rules: [String]; let cases: [Case]
}

// spec: summary R18: the rewrite, and the tasks the page numbers in the same order
@Test func ticksReplayEveryFixtureCase() throws {
    let f = try fixture(TickFixture.self, "tick.json", SummaryShapes.ticks)
    #expect(!f.cases.isEmpty && f.rules == ["R18"])
    for c in f.cases {
        let shown = tasks(c.text)
        #expect(shown.map(\.task) == Array(0..<c.tasks), "\(c.name)")
        let after = ticked(c.text, task: c.index, checked: c.checked)
        #expect(after == c.expected.text, "\(c.name)")
        if after == nil { #expect(c.expected.error == "noTask", "\(c.name)") }
        if let after {
            let ticks = tasks(after).map(\.ticked)
            #expect(ticks.count == shown.count && ticks[c.index] == c.checked, "\(c.name)")
            #expect(ticks.indices.allSatisfy { $0 == c.index || ticks[$0] == shown[$0].ticked }, "\(c.name): the other tasks stay")
        }
    }
}

// The displayed task number and its one-byte edit agree through mixed line endings and non-ASCII text.
// spec: summary R16 R18
@Test func aTickChangesOnlyTheMarkInItsOriginalLine() throws {
    let before = "🎧\r# Plan\n\u{FEFF}1) [X]\tOui\r\n- Detail\r* ["
    let after = "]\u{A0}е\u{0308}лка\r\n+ [ ] 予定\r"
    let text = before + " " + after
    #expect(tasks(text).map(\.ticked) == [true, false, false])
    let edited = try #require(ticked(text, task: 1, checked: true))
    #expect(edited.utf8.elementsEqual((before + "x" + after).utf8))
    #expect(ticked(text, task: -1, checked: true) == nil)
    #expect(ticked(text, task: 3, checked: true) == nil)
}

private struct TimesFixture: Decodable {
    struct Part: Decodable { let text: String?; let time: String?; let ms: Int64?; let listed: Bool? }
    struct Case: Decodable { let name: String; let text: String; let parts: [Part] }
    struct Line: Decodable { let id: String; let startMs: Int64 }
    struct Target: Decodable { let name: String; let ms: Int64; let line: String }
    let rules: [String]; let cases: [Case]; let lines: [Line]; let targets: [Target]
}

// spec: summary R22
@Test func timesReplayEveryFixtureCase() throws {
    let f = try fixture(TimesFixture.self, "times.json", SummaryShapes.times)
    #expect(!f.cases.isEmpty && !f.targets.isEmpty && f.rules == ["R22"])
    for c in f.cases {
        #expect(timeParts(c.text) == c.parts.map { SummaryRun($0.text ?? $0.time ?? "", ms: $0.ms, listed: $0.listed ?? false) }, "\(c.name)")
    }
    let lines = f.lines.map { NoteLine(id: $0.id, speaker: "me", startMs: $0.startMs, endMs: $0.startMs + 1000, text: "x") }
    for t in f.targets { #expect(lineForTime(t.ms, shown: lines)?.id == t.line, "\(t.name)") }
    #expect(lineForTime(0, shown: []) == nil)
    // Hours of any length the transcript writes; a time too large for a whole number of ms stays text.
    #expect(timeParts("(100:00:00)") == [SummaryRun("100:00:00", ms: 360_000_000)])
    let largest = clockText(.max)
    #expect(timeParts("(" + largest + ")") == [SummaryRun(largest, ms: Int64.max / 1000 * 1000)])
    #expect(timeParts("(99999999999999999999:00:00)") == [SummaryRun("(99999999999999999999:00:00)")])
    #expect(timeParts("(9000000000000000:00:00)") == [SummaryRun("(9000000000000000:00:00)")])
    #expect(lineForTime(Int64.max / 1000 * 1000, shown: lines)?.id == "l3")
    // A combining mark after a time's parenthesis is text of its own, never a second copy of the parenthesis.
    #expect(timeParts("(1:15)\u{301}x") == [SummaryRun("1:15", ms: 75000), SummaryRun("\u{301}x")])
    // A time in bold or emphasis is a time too; in code it stays text.
    #expect(summaryBlocks("**Agreed (1:15)** `(0:05)`") == [.paragraph([SummaryRun("Agreed ", style: .bold), SummaryRun("1:15", style: .bold, ms: 75000),
                                                                        SummaryRun(" "), SummaryRun("(0:05)", style: .code)])])
}

private struct MailtoFixture: Decodable {
    struct Expected: Decodable { let url: String; let cut: Bool }
    struct Case: Decodable { let name: String; let text: String; let people: [String]; let maxChars: Int; let expected: Expected }
    let rules: [String]; let subjectLabels: [String]; let cases: [Case]
}

// spec: summary R21
@Test func mailDraftsReplayEveryFixtureCase() throws {
    let f = try fixture(MailtoFixture.self, "mailto.json", SummaryShapes.mailto)
    #expect(!f.cases.isEmpty && f.rules == ["R21"])
    for c in f.cases {
        let draft = mailDraft(c.text, people: c.people, subjectLabels: f.subjectLabels, maxChars: c.maxChars)
        #expect(draft.url == c.expected.url && draft.cut == c.expected.cut, "\(c.name)")
    }
}

private struct SpeakersFixture: Decodable {
    struct Case: Decodable { let name: String; let speakers: [SpeakerLabel]; let answer: String; let expected: [String: String] }
    let rules: String; let maxNameChars: Int; let cases: [Case]
}

// spec: summary R23
@Test func speakerNamesReplayEveryFixtureCase() throws {
    let f = try fixture(SpeakersFixture.self, "speakers.json", SummaryShapes.speakers)
    #expect(f.cases.count == 14 && f.rules.hasPrefix("summary R23"))
    for c in f.cases {
        #expect(suggestedNames(c.answer, speakers: c.speakers, maxNameChars: f.maxNameChars) == c.expected, "\(c.name)")
    }
    // Labels and names are compared scalar by scalar, as Windows' page compares them: an `é` written as `e` and an accent is
    // another label, and another name than the one a speaker has.
    let accented = SpeakerLabel(id: "p2", name: "Pers\u{E9} 2", automatic: "Pers\u{E9} 2", isMe: false)
    #expect(suggestedNames("Perse\u{301} 2: Ana", speakers: [accented], maxNameChars: 60).isEmpty)
    let named = SpeakerLabel(id: "p3", name: "Jos\u{E9}", automatic: "Person 3", isMe: false)
    #expect(suggestedNames("Pers\u{E9} 2: Jose\u{301}", speakers: [accented, named], maxNameChars: 60) == ["p2": "Jose\u{301}"])
    #expect(SpeakerLabel(id: "p2", name: "Person 2", automatic: "Person 2", isMe: false).unnamed)
    #expect(!SpeakerLabel(id: "me", name: "Me", automatic: "Me", isMe: true).unnamed && !named.unnamed)
}

// The cases of Windows' `markdown.test.ts`: headings, paragraphs, lists and task lists become blocks.
// spec: summary R16
@Test func headingsParagraphsListsAndTasksBecomeBlocks() {
    let text = ["## Summary", "Ship on **Friday**.", "Budget stays.", "", "### Action items", "- [ ] Me: send the build",
                "- [x] Anna: book the room", "- plain point", "1. first", "2) second"].joined(separator: "\r\n")
    #expect(summaryBlocks(text) == [
        .heading(level: 2, runs: [SummaryRun("Summary")]),
        .paragraph([SummaryRun("Ship on "), SummaryRun("Friday", style: .bold), SummaryRun(". Budget stays.")]),
        .heading(level: 3, runs: [SummaryRun("Action items")]),
        .list(ordered: false, items: [SummaryItem(runs: [SummaryRun("Me: send the build")], task: 0, ticked: false),
                                      SummaryItem(runs: [SummaryRun("Anna: book the room")], task: 1, ticked: true),
                                      SummaryItem(runs: [SummaryRun("plain point")])]),
        .list(ordered: true, items: [SummaryItem(runs: [SummaryRun("first")]), SummaryItem(runs: [SummaryRun("second")])]),
    ])
}

// A tag, a link and an image stay text, and a fourth-level heading is shown at the third.
// spec: summary R16
@Test func tagsLinksAndImagesStayTextAndDeepHeadingsAreTheThirdLevel() {
    let evil = #"<img src=x onerror="alert(1)"> [click](javascript:alert(1)) ![i](http://x/i.png)"#
    #expect(summaryBlocks(evil) == [.paragraph([SummaryRun(evil)])])
    #expect(summaryBlocks("###### Deep ##") == [.heading(level: 3, runs: [SummaryRun("Deep")])])
    #expect(summaryBlocks("#### Fourth") == [.heading(level: 3, runs: [SummaryRun("Fourth")])])
    #expect(summaryBlocks("#no space") == [.paragraph([SummaryRun("#no space")])])
    #expect(summaryBlocks(" \n\n ").isEmpty)
}

// Strong, emphasis and code; an underscore inside a word and a lone star stay text.
// spec: summary R16
@Test func inlineMarksKeepSnakeCaseWhole() {
    #expect(summaryBlocks("a **b** *c* _d_ `e*f*` snake_case_name") == [.paragraph([
        SummaryRun("a "), SummaryRun("b", style: .bold), SummaryRun(" "), SummaryRun("c", style: .emphasis), SummaryRun(" "),
        SummaryRun("d", style: .emphasis), SummaryRun(" "), SummaryRun("e*f*", style: .code), SummaryRun(" snake_case_name"),
    ])])
    #expect(summaryBlocks("2 * 3 * 4") == [.paragraph([SummaryRun("2 * 3 * 4")])])
}

// Mac: the times one pair of parentheses holds, as a list or a range, or beside other words, are each a time of their own,
// with the same line as a single time; the parentheses and every other word stay text.
// spec: summary R22
@Test func eachTimeInOnePairOfParenthesesIsATime() {
    func t(_ clock: String, _ ms: Int64) -> SummaryRun { SummaryRun(clock, ms: ms, listed: true) }
    #expect(timeParts("Agreed (0:01, 0:07).") == [SummaryRun("Agreed "), SummaryRun("("), t("0:01", 1000), SummaryRun(", "), t("0:07", 7000),
                                                 SummaryRun(")"), SummaryRun(".")])
    #expect(timeParts("(0:01 and 0:07)") == [SummaryRun("("), t("0:01", 1000), SummaryRun(" and "), t("0:07", 7000), SummaryRun(")")])
    #expect(timeParts("(0:00–1:12)") == [SummaryRun("("), t("0:00", 0), SummaryRun("–"), t("1:12", 72000), SummaryRun(")")])
    #expect(timeParts("(0:05, 1:00-1:30 и 2:00)").filter { $0.ms != nil }.map(\.ms) == [5000, 60000, 90000, 120000], "a mix, in Russian")
    #expect(timeParts("(1:02:05 — 1:03:00)").filter { $0.ms != nil }.map(\.ms) == [3_725_000, 3_780_000], "hours")
    #expect(timeParts("(2:30 onward)") == [SummaryRun("("), t("2:30", 150_000), SummaryRun(" onward)")])
    #expect(timeParts("(0:01, 1:75)").filter { $0.ms != nil }.map(\.text) == ["0:01"], "a time past 59 seconds stays text")
    #expect(timeParts("(1:15)") == [SummaryRun("1:15", ms: 75000)], "a time alone takes its parentheses, as before")
    // In a link the list stays text, as the link does.
    #expect(summaryBlocks("See [notes](https://example.com/(0:01, 0:07)) now") == [.paragraph([SummaryRun("See [notes](https://example.com/(0:01, 0:07)) now")])])
}

// A link or an image is text as written: never searched for a time or a mark.
// spec: summary R16 R22
@Test func aLinkOrAnImageIsTextNeverATime() {
    #expect(summaryBlocks("[plan](https://example.com/(0:42))") == [.paragraph([SummaryRun("[plan](https://example.com/(0:42))")])])
    #expect(summaryBlocks("- [ ] Read ![chart](https://example.com/(1:15)/**x**.png) (0:05)")
            == [.list(ordered: false, items: [SummaryItem(runs: [SummaryRun("Read ![chart](https://example.com/(1:15)/**x**.png) "), SummaryRun("0:05", ms: 5000)],
                                                          task: 0, ticked: false)])])
}

// A list as long as an answer can be is read in time that grows with its lines, never with their square: the work of the
// thread that reads it. check-all.sh runs this measurement alone to avoid contention with other tests.
// spec: summary R16
@Test func aHundredThousandItemListIsReadAtOnce() {
    func cpu() -> Double { var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
    let text = String(repeating: "- a\n", count: 100_000)
    let start = cpu()
    let blocks = summaryBlocks(text)
    let took = cpu() - start
    guard case .list(_, let items)? = blocks.first else { Issue.record("no list"); return }
    #expect(blocks.count == 1 && items.count == 100_000)
    #expect(took < 0.5, "\(took) s of work") // about 0.16 s on the owner's Mac; a square would take minutes
}

// A link's or an image's address is taken whole, its parentheses nested to any depth, and nothing in it is a time.
// spec: summary R16 R22
@Test func aNestedLinkAddressIsTextAndHoldsNoTime() {
    #expect(summaryBlocks("[plan](https://example.com/a(b(0:42)))") == [.paragraph([SummaryRun("[plan](https://example.com/a(b(0:42)))")])])
    #expect(summaryBlocks("![c](x(y(z(1:15)))) then (0:05)")
            == [.paragraph([SummaryRun("![c](x(y(z(1:15)))) then "), SummaryRun("0:05", ms: 5000)])])
}

// A code span is taken first and whole: no link and no time in it.
// spec: summary R16 R22
@Test func aCodeSpanIsTakenWholeBeforeLinksAndTimes() {
    #expect(summaryBlocks("`See [plan](https://example.com) (0:42)`") == [.paragraph([SummaryRun("See [plan](https://example.com) (0:42)", style: .code)])])
    #expect(summaryBlocks("Run `a(0:01)` then (0:02)") == [.paragraph([SummaryRun("Run "), SummaryRun("a(0:01)", style: .code), SummaryRun(" then "),
                                                                       SummaryRun("0:02", ms: 2000)])])
}

// A code span and a link are each taken whole in the order they open: a link or an image opened first holds its code, its
// times and its address as text as written, and a code span opened first holds its link.
// spec: summary R16 R22
@Test func whicheverOpensFirstOfACodeSpanAndALinkHoldsTheOther() {
    let link = "[see `code`](https://example.com/(0:42))"
    #expect(summaryBlocks(link) == [.paragraph([SummaryRun(link)])])
    #expect(summaryBlocks("![a `chart` at (0:42)](https://example.com/c.png) then (0:05)")
            == [.paragraph([SummaryRun("![a `chart` at (0:42)](https://example.com/c.png) then "), SummaryRun("0:05", ms: 5000)])])
    #expect(summaryBlocks("`[see](https://example.com/(0:42))` and [x `y`](z)")
            == [.paragraph([SummaryRun("[see](https://example.com/(0:42))", style: .code), SummaryRun(" and [x `y`](z)")])])
}

// Brackets and backticks that never close are read in one pass, mixed as they may be.
// spec: summary R16 R22
@Test func manyUnclosedBracketsAndBackticksAreReadAtOnce() {
    func cpu() -> Double { var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
    let text = String(repeating: "[a `b ", count: 8_000) + "(0:01)"
    let start = cpu()
    let blocks = summaryBlocks(text)
    let took = cpu() - start
    guard case .paragraph(let runs)? = blocks.first else { Issue.record("no paragraph"); return }
    #expect(runs.last == SummaryRun("0:01", ms: 1000) && runs.filter { $0.style == .code }.count == 4_000)
    #expect(took < 0.25, "\(took) s of work")
}

// Brackets that never close are read in one pass: 16,000 of them before a time, in a small part of a second of the thread's
// own work.
// spec: summary R16 R22
@Test func sixteenThousandOpenBracketsAreReadAtOnce() {
    func cpu() -> Double { var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t); return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
    let text = String(repeating: "[", count: 16_000) + "(0:01)"
    let start = cpu()
    let blocks = summaryBlocks(text)
    let took = cpu() - start
    #expect(blocks == [.paragraph([SummaryRun(String(repeating: "[", count: 16_000)), SummaryRun("0:01", ms: 1000)])])
    #expect(took < 0.25, "\(took) s of work")
}
