// Replays four files of `shared/fixtures/calendar/` (docs/specs/calendar.md, Fixtures), each by name, through the calendar's
// rules, as the Windows tests replay them, and pins how the Mac makes a meeting from what macOS Calendar gives (the Mac's R1).
// `time.json`, `events.json`, `oauth.json` and `read.json` are rules only Windows has (R1, R5 to R8), never opened here.
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private func fixture<T: Decodable>(_ name: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: shared.appending(path: "fixtures/calendar").appending(path: name)))
}

/// An event of `rules.json`, with every key.
private struct FullEvent: Decodable {
    let id, title: String; let startMs, endMs: Int64; let conference: Bool; let attendees: [String]; let agenda: String
    var event: CalendarEvent { CalendarEvent(id: id, title: title, startMs: startMs, endMs: endMs, conference: conference, attendees: attendees, agenda: agenda) }
}
/// An event of `recording.json` and `heads-up.json`, which have no people or agenda.
private struct TitledEvent: Decodable {
    let id, title: String; let startMs, endMs: Int64; let conference: Bool
    var event: CalendarEvent { CalendarEvent(id: id, title: title, startMs: startMs, endMs: endMs, conference: conference, attendees: [], agenda: "") }
}
/// An event of `home.json`, which has its id and times only.
private struct TimedEvent: Decodable {
    let id: String; let startMs, endMs: Int64
    var event: CalendarEvent { CalendarEvent(id: id, title: "", startMs: startMs, endMs: endMs, conference: false, attendees: [], agenda: "") }
}
private struct RulesFixture: Decodable {
    struct Choice: Decodable { let name: String; let leadMinutes: Int64; let nowMs: Int64; let events: [FullEvent]; let chosen: String? }
    struct HeadsUp: Decodable { let name: String; let headsUpMinutes: Int64; let nowMs: Int64; let warned: [String]; let events: [FullEvent]; let due: [String] }
    struct Title: Decodable { let name, current, given, event: String; let title: String? }
    let choice: [Choice]; let headsUp: [HeadsUp]; let titles: [Title]
}
private struct RecordingFixture: Decodable {
    struct Case: Decodable { let name: String; let nowMs: Int64; let named: String?; let taken: String? }
    let leadMinutes: Int64; let events: [TitledEvent]; let cases: [Case]
}
private struct HomeFixture: Decodable {
    struct List: Decodable { let name: String; let nowMs, dayEndMs: Int64; let events: [TimedEvent]; let ids: [String] }
    struct Next: Decodable { let name: String; let nowMs, dayEndMs: Int64; let shown: [TimedEvent]; let next: Int64 }
    let list: [List]; let next: [Next]
}
private struct HeadsUpFixture: Decodable {
    struct Case: Decodable { let name: String; let nowMs: Int64; let warned: [String]; let offered: String?; let warnedAfter: [String]; let next: Int64? }
    let headsUpMinutes: Int64; let events: [TitledEvent]; let cases: [Case]
}
private let minute: Int64 = 60_000

// spec: calendar R2
@Test func choiceFixturesMatch() throws {
    let fixture: RulesFixture = try fixture("rules.json")
    #expect(fixture.choice.count >= 6)
    for c in fixture.choice {
        #expect(CalendarRules.choose(c.events.map(\.event), nowMs: c.nowMs, leadMs: c.leadMinutes * minute)?.id == c.chosen, "\(c.name)")
    }
}

// spec: calendar R3
@Test func headsUpFixturesMatch() throws {
    let fixture: RulesFixture = try fixture("rules.json")
    #expect(fixture.headsUp.count >= 3)
    for c in fixture.headsUp {
        let due = CalendarRules.headsUp(c.events.map(\.event), nowMs: c.nowMs, aheadMs: c.headsUpMinutes * minute, warned: c.warned)
        #expect(due.map(\.id) == c.due, "\(c.name)")
    }
}

// spec: calendar R4
@Test func titleFixturesMatch() throws {
    let fixture: RulesFixture = try fixture("rules.json")
    #expect(fixture.titles.count >= 2)
    for c in fixture.titles { #expect(CalendarRules.title(current: c.current, given: c.given, event: c.event) == c.title, "\(c.name)") }
    // Compared as Windows compares them, scalar by scalar: a composed and a decomposed letter are two titles.
    #expect(CalendarRules.title(current: "Caf\u{E9}", given: "Cafe\u{301}", event: "Sync") == nil)
}

// spec: calendar R10
@Test func recordingFixturesMatch() throws {
    let fixture: RecordingFixture = try fixture("recording.json")
    #expect(fixture.cases.count >= 5)
    let events = fixture.events.map(\.event)
    for c in fixture.cases {
        #expect(CalendarRules.taken(events, named: c.named, nowMs: c.nowMs, leadMs: fixture.leadMinutes * minute)?.id == c.taken, "\(c.name)")
    }
}

// spec: calendar R11
@Test func homeFixturesMatch() throws {
    let fixture: HomeFixture = try fixture("home.json")
    #expect(fixture.list.count >= 2 && fixture.next.count >= 4)
    for c in fixture.list {
        #expect(CalendarRules.today(c.events.map(\.event), nowMs: c.nowMs, dayEndMs: c.dayEndMs).map(\.id) == c.ids, "\(c.name)")
    }
    for c in fixture.next {
        #expect(CalendarRules.nextChange(shown: c.shown.map(\.event), nowMs: c.nowMs, dayEndMs: c.dayEndMs) == c.next, "\(c.name)")
    }
}

// spec: calendar R12
@Test func headsUpTimingFixturesMatch() throws {
    let fixture: HeadsUpFixture = try fixture("heads-up.json")
    #expect(fixture.cases.count >= 6)
    let events = fixture.events.map(\.event), ahead = fixture.headsUpMinutes * minute
    for c in fixture.cases {
        var warned = c.warned
        #expect(CalendarRules.spendHeadsUp(events, nowMs: c.nowMs, aheadMs: ahead, warned: &warned)?.id == c.offered, "\(c.name)")
        #expect(warned == c.warnedAfter, "\(c.name)")
        #expect(CalendarRules.nextHeadsUp(events, nowMs: c.nowMs, aheadMs: ahead, warned: warned) == c.next, "\(c.name)")
    }
}
