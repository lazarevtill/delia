// Replays four files of `shared/fixtures/calendar/`, `shared/fixtures/calendar-month/` and `shared/fixtures/calendar-overlap/` (docs/specs/calendar.md,
// Fixtures), each by name, through the calendar's rules, as the Windows tests replay them, and pins how the Mac makes a meeting
// from what macOS Calendar gives (the Mac's R1). `time.json`, `events.json`, `oauth.json` and `read.json` are rules only Windows
// has (R1, R5 to R8), never opened here.
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private func fixture<T: Decodable>(_ name: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: shared.appending(path: "fixtures/calendar").appending(path: name)))
}
private func overlapFixture<T: Decodable>(_ name: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: shared.appending(path: "fixtures/calendar-overlap").appending(path: name)))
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
/// An event of `calendar-overlap/choice.json`, with its links.
private struct LinkedEvent: Decodable {
    let id, title: String; let startMs, endMs: Int64; let conference: Bool; let links: [String]
    var event: CalendarEvent {
        CalendarEvent(id: id, title: title, startMs: startMs, endMs: endMs, conference: conference, attendees: [], agenda: "", links: links)
    }
}
private struct ChoiceFixture: Decodable {
    struct Case: Decodable { let name: String; let nowMs: Int64; let events: String; let hosts, titles: [String]; let named, taken: String? }
    let leadMinutes, overrunMinutes: Int64; let events: [String: [LinkedEvent]]; let cases: [Case]
}
/// An event of `calendar-overlap/home.json`, with its title and times.
private struct ListedEvent: Decodable {
    let id, title: String; let startMs, endMs: Int64
    var event: CalendarEvent { CalendarEvent(id: id, title: title, startMs: startMs, endMs: endMs, conference: false, attendees: [], agenda: "") }
}
private struct OverlapHomeFixture: Decodable {
    struct Overlap: Decodable, Equatable { let id: String; let titles: [String] }
    struct Case: Decodable { let name: String; let nowMs, dayEndMs: Int64; let events: [ListedEvent]; let overlaps: [Overlap] }
    struct Ahead: Decodable { let name: String; let nowMs, dayEndMs, headsUpMinutes: Int64; let events: [ListedEvent]; let ids: [String] }
    let cases: [Case]; let ahead: [Ahead]
}
private struct TogetherFixture: Decodable {
    struct Case: Decodable { let name: String; let nowMs: Int64; let warned, named, warnedAfter: [String] }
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

// spec: calendar R2 R10: the recording's own call's meeting among overlapping ones, by its windows' Meet code or title, then its
// app's link hosts, and one its window names up to `overrunMinutes` after its end
@Test func overlapChoiceFixturesMatch() throws {
    let fixture: ChoiceFixture = try overlapFixture("choice.json")
    #expect(fixture.cases.count >= 31)
    for c in fixture.cases {
        let events = try #require(fixture.events[c.events], "\(c.name)").map(\.event)
        let call = CalendarCall(hosts: c.hosts, titles: c.titles, overrunMs: fixture.overrunMinutes * minute)
        #expect(CalendarRules.taken(events, named: c.named, nowMs: c.nowMs, leadMs: fixture.leadMinutes * minute, call: call)?.id == c.taken,
                "\(c.name)")
    }
}

// spec: calendar R2: a link's host is read as Windows reads it: any case, past a user and a port, whole or under a host, never
// in a path or a query, and only with `http` or `https`
@Test func aLinksHostIsReadWhole() {
    let hosts = ["video.example.com", "call.example.org"]
    func takes(_ link: String) -> Bool {
        let events = [CalendarEvent(id: "near", title: "Near", startMs: 0, endMs: 3_600_000, conference: true, attendees: [], agenda: ""),
                      CalendarEvent(id: "far", title: "Far", startMs: -600_000, endMs: 3_600_000, conference: false, attendees: [], agenda: "", links: [link])]
        return CalendarRules.choose(events, nowMs: 0, leadMs: 0, call: CalendarCall(hosts: hosts))?.id == "far"
    }
    #expect(takes("Join https://eu1.video.example.com/j/1"))
    #expect(takes("<https://call.example.org/abc>"))
    #expect(takes("HTTP://user@Video.Example.COM:443/j/1"))
    #expect(!takes("https://notvideo.example.com/j/1"))
    #expect(!takes("video.example.com/j/1, call.example.org"))
    #expect(!takes("https://example.com/?u=https:/video.example.com"))
    // It cannot fail first: the host was read whole since the rule came; these pin both sides of a look-alike host.
    #expect(!takes("https://video.example.com.evil.example/j/1"), "a listed host followed by another")
    #expect(!takes("https://video.example.com@evil.example/j/1"), "a listed host as the user")
}

// spec: calendar R2: a window names a meeting by its title in whole words, in any case, of any script
@Test func aWindowNamesAMeetingInWholeWords() {
    func named(_ title: String, by window: String) -> Bool {
        let events = [CalendarEvent(id: "near", title: "Near", startMs: 0, endMs: 3_600_000, conference: true, attendees: [], agenda: ""),
                      CalendarEvent(id: "it", title: title, startMs: -600_000, endMs: 3_600_000, conference: false, attendees: [], agenda: "")]
        return CalendarRules.choose(events, nowMs: 0, leadMs: 0, call: CalendarCall(titles: [window]))?.id == "it"
    }
    #expect(named("Планёрка", by: "ПЛАНЁРКА | Microsoft Teams"))
    #expect(!named("Планёрка", by: "Планёрка2 | Microsoft Teams"))
    #expect(named("Q4 review", by: "(Q4 Review)"))
    #expect(!named("", by: "anything"))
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

// spec: calendar R11: each listed meeting with the titles of the listed meetings that share some of its time
@Test func overlapHomeFixturesMatch() throws {
    let fixture: OverlapHomeFixture = try overlapFixture("home.json")
    #expect(fixture.cases.count >= 2)
    for c in fixture.cases {
        let shown = CalendarRules.today(c.events.map(\.event), nowMs: c.nowMs, dayEndMs: c.dayEndMs)
        #expect(shown.map { OverlapHomeFixture.Overlap(id: $0.id, titles: CalendarRules.overlaps($0, in: shown)) } == c.overlaps, "\(c.name)")
    }
}

// spec: calendar R11 R12: the meetings starting within the heads-up are listed after midnight too
@Test func homeListsAHeadsUpsMeetingsAfterMidnight() throws {
    let fixture: OverlapHomeFixture = try overlapFixture("home.json")
    #expect(fixture.ahead.count >= 2)
    for c in fixture.ahead {
        let shown = CalendarRules.today(c.events.map(\.event), nowMs: c.nowMs, dayEndMs: c.dayEndMs, aheadMs: c.headsUpMinutes * minute)
        #expect(shown.map(\.id) == c.ids, "\(c.name)")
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

// spec: calendar R12: one heads-up names every meeting starting within `headsUpMinutes`, by start, those warned of too, and
// spends every one due
@Test func overlapHeadsUpFixturesMatch() throws {
    let fixture: TogetherFixture = try overlapFixture("heads-up.json")
    #expect(fixture.cases.count >= 5)
    let events = fixture.events.map(\.event), ahead = fixture.headsUpMinutes * minute
    for c in fixture.cases {
        var warned = c.warned
        #expect(CalendarRules.headsUpTogether(events, nowMs: c.nowMs, aheadMs: ahead, warned: &warned).map(\.id) == c.named, "\(c.name)")
        #expect(warned == c.warnedAfter, "\(c.name)")
    }
}

// MARK: A meeting from macOS Calendar (the Mac's R1)

private let config = CalendarConfig(leadMinutes: 10, overrunMinutes: 60, headsUpMinutes: 2, windowHours: 24, maxEvents: 3, maxAttendees: 4, dayRows: 3,
                                    conferenceHosts: ["meet.google.com", "zoom.us", "teams.microsoft.com"], link: .init(maxValueChars: 1000))
private let me = RawAttendee(name: "Me", address: "mailto:me@example.com", isUser: true, isRoom: false, declined: false)
private func person(_ name: String?, _ address: String? = nil, room: Bool = false) -> RawAttendee {
    RawAttendee(name: name, address: address, isUser: false, isRoom: room, declined: false)
}
private func raw(_ identifier: String? = "E1", title: String? = "Weekly sync", startMs: Int64 = 3_600_000, endMs: Int64 = 7_200_000,
                 allDay: Bool = false, cancelled: Bool = false, url: String? = nil, location: String? = nil, notes: String? = nil,
                 organizer: RawAttendee? = nil, attendees: [RawAttendee] = []) -> RawEvent {
    RawEvent(identifier: identifier, title: title, startMs: startMs, endMs: endMs, allDay: allDay, cancelled: cancelled, url: url,
             location: location, notes: notes, organizer: organizer, attendees: attendees)
}
private func meeting(_ event: RawEvent, agendaChars: Int = 500, titleChars: Int = 200) -> CalendarEvent? {
    calendarEvent(event, config: config, agendaChars: agendaChars, titleChars: titleChars)
}

// spec: calendar R1
@Test func anAllDayACancelledAnUntitledAndADeclinedEventAreLeftOut() {
    #expect(meeting(raw())?.title == "Weekly sync")
    #expect(meeting(raw(title: " \u{A0}Weekly sync\n"))?.title == "Weekly sync", "taken trimmed")
    #expect(meeting(raw(allDay: true)) == nil)
    #expect(meeting(raw(cancelled: true)) == nil)
    #expect(meeting(raw(title: nil)) == nil && meeting(raw(title: " \n\u{3000}")) == nil)
    #expect(meeting(raw(endMs: 3_600_000)) == nil, "an end not after its start")
    var declined = me; declined.declined = true
    #expect(meeting(raw(attendees: [declined, person("Ana", "mailto:ana@example.com")])) == nil)
    #expect(meeting(raw(attendees: [me, person("Ana", "mailto:ana@example.com")]))?.attendees == ["Ana"])
}

// spec: calendar R1: every repeat of a repeating meeting shares one identifier, so each day's is its own by its start
@Test func theRepeatsOfOneEventHaveTheirOwnIds() {
    let day: Int64 = 86_400_000
    let monday = meeting(raw("standup", startMs: day, endMs: day + 900_000)), tuesday = meeting(raw("standup", startMs: 2 * day, endMs: 2 * day + 900_000))
    #expect(monday?.id == "standup:86400000" && tuesday?.id == "standup:172800000")
}

// spec: calendar R1
@Test func anEventWithNoIdentifierIsLeftOut() {
    #expect(meeting(raw(nil)) == nil && meeting(raw("")) == nil)
}

// spec: calendar R1: macOS has no field of its own for a call's link
@Test func aLinkInTheUrlTheLocationOrTheNotesIsAConferenceLink() {
    #expect(meeting(raw())?.conference == false)
    #expect(meeting(raw(url: "https://meet.google.com/abc-defg-hij"))?.conference == true)
    #expect(meeting(raw(location: "Zoom: https://us02web.zoom.us/j/123?pwd=x"))?.conference == true, "a host under one")
    #expect(meeting(raw(notes: "Join on your computer\nhttps://teams.microsoft.com/l/meetup-join/19%3ameeting\nOr call in"))?.conference == true)
    #expect(meeting(raw(location: "meet.google.com/abc-defg-hij"))?.conference == true, "with no scheme")
    #expect(meeting(raw(location: "https://notzoom.us/j/1"))?.conference == false, "a host that only ends alike")
    #expect(meeting(raw(location: "Room 4, zoom us"))?.conference == false)
    #expect(meeting(raw(url: "https://example.com/zoom.us"))?.conference == false, "the host, not the path")
}

// spec: calendar R1
@Test func peopleAreNamedOrTakenFromTheirAddressWithoutTheUserAndRooms() {
    let event = meeting(raw(attendees: [me, person("Ana Ruiz", "mailto:ana@example.com"), person(nil, "mailto:bob.lee@example.com"),
                                        person(" ", "mailto:cy@example.com"), person("Room 4", "mailto:room4@example.com", room: true)]))
    #expect(event?.attendees == ["Ana Ruiz", "bob.lee", "cy"])
    let many = meeting(raw(attendees: [me] + (1...6).map { person("P\($0)", "mailto:p\($0)@example.com") }))
    #expect(many?.attendees == ["P1", "P2", "P3", "P4"], "the first maxAttendees")
}

// spec: calendar R1
@Test func aNameThatIsTheAddressIsTakenBeforeTheAt() {
    let event = meeting(raw(attendees: [me, person("dana@example.com", "mailto:dana@example.com"), person("MAILTO:Eve@Example.com", "mailto:eve@example.com")]))
    #expect(event?.attendees == ["dana", "eve"])
}

// spec: calendar R1: Exchange's and iCloud's own forms give no address
@Test func anAddressThatIsNoMailtoGivesNoNameAndThePersonIsLeftOut() {
    let event = meeting(raw(attendees: [me, person(nil, "urn:uuid:1234"), person(nil, "/principals/__uuids__/ABCD/"), person("Fay", "urn:uuid:5678"),
                                        person(nil, nil)]))
    #expect(event?.attendees == ["Fay"])
}

// spec: calendar R1
@Test func theOrganizerIsAPersonAndComesFirstOnce() {
    let gil = person("Gil", "mailto:gil@example.com")
    let event = meeting(raw(organizer: gil, attendees: [me, person("Ana", "mailto:ana@example.com"), gil]))
    #expect(event?.attendees == ["Gil", "Ana"])
    var organizedByMe = me; organizedByMe.name = "Me"
    #expect(meeting(raw(organizer: organizedByMe, attendees: [me, person("Ana", "mailto:ana@example.com")]))?.attendees == ["Ana"])
}

// spec: calendar R1: the organizer once, by its address, also where the attendees list it under another name or none
@Test func theOrganizerIsOnceByItsAddressWhateverItsName() {
    let organizer = person("Ana Ruiz", "mailto:ana@example.com")
    #expect(meeting(raw(organizer: organizer, attendees: [me, person("Ana R.", "MAILTO:ANA@example.com"), person("Bob", "mailto:bob@example.com")]))?
        .attendees == ["Ana Ruiz", "Bob"])
    #expect(meeting(raw(organizer: organizer, attendees: [me, person(nil, "mailto:ana@example.com")]))?.attendees == ["Ana Ruiz"])
    #expect(meeting(raw(organizer: person(nil, "mailto:cy@example.com"), attendees: [me, person("Cy Lee", "mailto:Cy@Example.com")]))?.attendees == ["cy"])
}

// spec: calendar R1: a colleague's shared or delegated calendar never names the user's note or fills its people
@Test func anotherPersonsMeetingOnASharedCalendarIsLeftOut() {
    let ana = person("Ana", "mailto:ana@example.com"), bob = person("Bob", "mailto:bob@example.com")
    #expect(meeting(raw(title: "1:1 Ana / Bob", organizer: ana, attendees: [ana, bob])) == nil)
    #expect(meeting(raw(title: "1:1 Ana / Bob", organizer: nil, attendees: [ana, bob])) == nil)
}

// spec: calendar R1
@Test func aMeetingWithNoAttendeesAndOneTheUserOrganizedAreKept() {
    #expect(meeting(raw(title: "Focus"))?.attendees == [])
    var organizer = me; organizer.name = "Me"
    #expect(meeting(raw(organizer: organizer, attendees: [person("Ana", "mailto:ana@example.com")]))?.attendees == ["Ana"])
    // Organized by someone else, with no attendees: kept, the organizer its one person.
    #expect(meeting(raw(organizer: person("Ana", "mailto:ana@example.com")))?.attendees == ["Ana"])
}

// spec: calendar R1: a Teams or Zoom invitation's joining text must not fill a summary request's head
@Test func theAgendaIsCutInScalarsAtTheMacsOwnLimit() {
    let invitation = String(repeating: "e\u{301}", count: 2000)
    let agenda = meeting(raw(notes: invitation), agendaChars: 500)?.agenda ?? ""
    #expect(agenda.unicodeScalars.count == 500 && agenda.unicodeScalars.elementsEqual(invitation.unicodeScalars.prefix(500)))
    #expect(meeting(raw())?.agenda == "")
}

// spec: calendar R1: a shared invitation's title of any length is cut in scalars at the Mac's own limit, so the note's header
// always fits, and its line breaks and other control characters are spaces, so it stays one line
@Test func aTitleIsCutAtTheMacsOwnLimitAndStaysOneLine() {
    let huge = String(repeating: "Q\u{301}", count: 50_000)
    #expect(huge.unicodeScalars.count == 100_000)
    let cut = meeting(raw(title: huge), titleChars: 200)?.title ?? ""
    #expect(cut.unicodeScalars.count == 200 && cut.unicodeScalars.elementsEqual(huge.unicodeScalars.prefix(200)))
    #expect(meeting(raw(title: "Weekly\nsync\r\n\tnotes\u{2028}end\u{0}x"))?.title == "Weekly sync   notes end x")
    #expect(meeting(raw(title: "\n\n"))?.title == nil, "a title of line breaks only is blank")
    #expect(meeting(raw(title: String(repeating: "a", count: 199) + " \nbcd"))?.title == String(repeating: "a", count: 199), "no space left at the cut")
}

// spec: calendar R1 R2: macOS has no field of its own for a call's link, so a recording finds its call in all three
@Test func aMeetingsLinksAreItsUrlLocationAndNotesAsRead() {
    #expect(meeting(raw())?.links == [])
    #expect(meeting(raw(url: "https://meet.google.com/abc-defg-hij", location: " \n", notes: "Room 4, https://us02web.zoom.us/j/9"))?.links
        == ["https://meet.google.com/abc-defg-hij", "Room 4, https://us02web.zoom.us/j/9"])
    #expect(meeting(raw(location: "Room 4", notes: "Agenda"))?.links == ["Room 4", "Agenda"], "as read, a link or not")
}

// spec: calendar R1
@Test func eventsComeByStartAndAtMostTheLimit() {
    let events = calendarEvents([raw("b", startMs: 2000, endMs: 9000), raw("late", startMs: 5000, endMs: 9000), raw("a", startMs: 2000, endMs: 9000),
                                 raw("gone", allDay: true), raw("first", startMs: 1000, endMs: 9000)], config: config, agendaChars: 500, titleChars: 200,
                                nowMs: 0)
    #expect(events.map(\.id) == ["first:1000", "a:2000", "b:2000"])
}

// spec: calendar R1 R11: the meetings read back that ended before the read take none of the `maxEvents` places of those Home
// shows, and are kept to `maxEvents` themselves
@Test func meetingsEndedBeforeTheReadTakeNoneOfHomesPlaces() {
    let ended = (1...4).map { raw("ended\($0)", startMs: Int64($0) * 1000, endMs: Int64($0) * 1000 + 500) }
    let ahead = (1...4).map { raw("ahead\($0)", startMs: Int64($0) * 1000 + 100, endMs: 60_000) }
    let events = calendarEvents(ended + ahead, config: config, agendaChars: 500, titleChars: 200, nowMs: 10_000)
    #expect(events.map(\.id) == ["ended1:1000", "ahead1:1100", "ended2:2000", "ahead2:2100", "ended3:3000", "ahead3:3100"])
}

// spec: calendar R1 R2: each of a meeting's URL, location and notes is read to the first `link.maxValueChars` characters, as
// Windows reads a value, so a link beyond the bound is not one of its links
@Test func aLinkBeyondTheReadsBoundIsNotRead() {
    let notes = "Join https://us02web.zoom.us/j/1 " + String(repeating: "agenda ", count: 300) + "https://teams.microsoft.com/l/meetup-join/1"
    #expect(notes.unicodeScalars.count > 2000)
    let events = calendarEvents([raw("both", startMs: 0, endMs: 3_600_000, notes: notes),
                                 raw("near", startMs: 60_000, endMs: 3_600_000, url: "https://meet.google.com/abc-defg-hij")],
                                config: config, agendaChars: 500, titleChars: 200, nowMs: 120_000)
    #expect(events.first { $0.id.hasPrefix("both") }?.links.first?.unicodeScalars.count == 1000)
    #expect(CalendarRules.choose(events, nowMs: 120_000, leadMs: 0, call: CalendarCall(hosts: ["zoom.us"]))?.id.hasPrefix("both") == true, "inside")
    #expect(CalendarRules.choose(events, nowMs: 120_000, leadMs: 0, call: CalendarCall(hosts: ["teams.microsoft.com"]))?.id.hasPrefix("near") == true,
            "beyond")
}

// spec: calendar R2: with no call known, no host and no window title, the choice reads none of the meetings' links: it takes
// the conference link and the times alone, at once, however long their notes
@Test func aChoiceWithNoCallKnownReadsNoLinks() {
    let notes = String(repeating: "Join https://us02web.zoom.us/j/1 and more words ", count: 2000)
    let wide = CalendarConfig(leadMinutes: 10, overrunMinutes: 60, headsUpMinutes: 2, windowHours: 24, maxEvents: 50, maxAttendees: 4, dayRows: 3,
                              conferenceHosts: ["zoom.us"], link: .init(maxValueChars: 8192))
    let events = calendarEvents((0..<20).map { raw("m\($0)", startMs: Int64($0) * 1000, endMs: 3_600_000, notes: notes) }, config: wide,
                                agendaChars: 500, titleChars: 200, nowMs: 30_000)
    let clock = ContinuousClock(), start = clock.now
    for _ in 0..<10 { #expect(CalendarRules.choose(events, nowMs: 30_000, leadMs: 0)?.id == "m19:19000") }
    #expect(clock.now - start < .milliseconds(50), "ten choices over twenty meetings with long notes")
}

/// The next local midnight after `ms` in `zone`.
private func nextMidnight(_ ms: Int64, _ zone: String) throws -> Int64 {
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = try #require(TimeZone(identifier: zone))
    let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(ms) / 1000))
    return Int64(try #require(calendar.date(byAdding: .day, value: 1, to: day)).timeIntervalSince1970 * 1000)
}

// spec: calendar R1: a read at the start of the day the clocks go back covers that whole day of 25 hours, and a meeting just
// after the next midnight in time for its heads-up and a recording taking it
@Test func aReadReachesTheNextLocalMidnightOnADayOf25Hours() throws {
    let now: Int64 = 1_792_879_200_000 // 2026-10-25 00:00 in Berlin, the day of 25 hours
    let midnight = try nextMidnight(now, "Europe/Berlin")
    #expect(midnight - now == 25 * 3_600_000)
    let end = CalendarRules.readEnd(nowMs: now, windowHours: 24, nextMidnightMs: midnight, marginMinutes: 10)
    #expect(end == midnight + 10 * 60_000 && end > now + 24 * 3_600_000)
}

// spec: calendar R1: the read reaches the next midnight of the zone the Mac is in now
@Test func aReadReachesTheNextLocalMidnightAfterTheTimeZoneMoved() throws {
    let now: Int64 = 1_795_201_200_000 // 2026-11-20 20:00 in Berlin, 11:00 in Los Angeles
    let before = try nextMidnight(now, "Europe/Berlin"), after = try nextMidnight(now, "America/Los_Angeles")
    #expect(after - before == 9 * 3_600_000)
    // A window of one hour, so only the midnight decides.
    #expect(CalendarRules.readEnd(nowMs: now, windowHours: 1, nextMidnightMs: after, marginMinutes: 10) == after + 10 * 60_000)
    #expect(CalendarRules.readEnd(nowMs: now, windowHours: 1, nextMidnightMs: before, marginMinutes: 10) == before + 10 * 60_000)
}

// spec: detection R5 calendar R2: the next call's note takes only a meeting under way with a link on its own app's hosts, never
// the stopped note's own call's meeting, one with a link on the stopped app's hosts; a meeting the stopped note took by R2's
// fallback stays the next call's; none with no link there
@Test func theNextCallTakesOnlyItsOwnLinkedMeeting() {
    func event(_ id: String, _ link: String?) -> CalendarEvent {
        CalendarEvent(id: id, title: id, startMs: -600_000, endMs: 3_600_000, conference: link != nil, attendees: [], agenda: "", links: link.map { [$0] } ?? [])
    }
    let events = [event("sync", "https://us02web.zoom.us/j/1"), event("lunch", nil), event("teams", "https://teams.microsoft.com/l/1")]
    let zoom = CalendarCall(hosts: ["zoom.us"]), teams = CalendarCall(hosts: ["teams.microsoft.com"])
    let browser = CalendarCall(hosts: ["meet.google.com", "teams.microsoft.com", "zoom.us"])
    #expect(CalendarRules.ofCall(events, nowMs: 0, leadMs: 600_000, call: zoom, besides: nil)?.id == "sync")
    #expect(CalendarRules.ofCall(events, nowMs: 0, leadMs: 600_000, call: zoom, besides: (id: "sync", call: zoom)) == nil)
    #expect(CalendarRules.ofCall(events, nowMs: 0, leadMs: 600_000, call: browser, besides: (id: "sync", call: zoom))?.id == "teams")
    #expect(CalendarRules.ofCall(events, nowMs: 0, leadMs: 600_000, call: teams, besides: (id: "teams", call: zoom))?.id == "teams",
            "taken by the fallback, it was not the stopped call's own")
    #expect(CalendarRules.ofCall(events, nowMs: 0, leadMs: 600_000, call: teams, besides: (id: "teams", call: browser)) == nil)
    #expect(CalendarRules.ofCall(events, nowMs: 0, leadMs: 600_000, call: CalendarCall(hosts: ["webex.com"]), besides: nil) == nil)
    #expect(CalendarRules.ofCall(events, nowMs: 0, leadMs: 600_000, call: CalendarCall(), besides: nil) == nil, "no host: no meeting")
    #expect(CalendarRules.taken(events, named: nil, nowMs: 0, leadMs: 600_000, call: CalendarCall(hosts: ["webex.com"])) != nil, "where Record takes one")
}

// MARK: The Meetings page's month (R16): `shared/fixtures/calendar-month/`

private struct MonthFixture: Decodable {
    struct Case: Decodable { let name, month: String; let firstDay: Int; let previous, next, from, to: String; let lead, days: Int }
    struct Week: Decodable { let locale: String; let firstDay: Int }
    let cases: [Case], weekStart: [Week]
}

// spec: calendar R16: a month's own days, the days of its first week before them, its bounds in local time, also across a change
// of the clocks, and the months beside it; and the day a region starts its week on
@Test func everyCalendarMonthFixture() throws {
    let file = try JSONDecoder().decode(MonthFixture.self, from: Data(contentsOf: shared.appending(path: "fixtures/calendar-month/month.json")))
    #expect(!file.cases.isEmpty && !file.weekStart.isEmpty)
    for zone in ["GMT", "America/Los_Angeles", "Africa/Cairo"].compactMap(TimeZone.init(identifier:)) {
        let local = DateFormatter(); local.locale = Locale(identifier: "en_US_POSIX"); local.timeZone = zone; local.dateFormat = "yyyy-MM-dd HH:mm"
        func text(_ ms: Int64) -> String { local.string(from: Date(timeIntervalSince1970: Double(ms) / 1000)) }
        for item in file.cases {
            let month = try #require(MeetingMonth(day: item.month + "-15")), range = month.range(zone: zone), days = month.days(firstDay: item.firstDay)
            #expect(text(range.fromMs) == item.from && text(range.toMs) == item.to, "\(item.name) \(zone.identifier)")
            #expect(days.lead == item.lead && days.days.count == item.days, "\(item.name)")
            #expect(days.days.first == item.month + "-01" && days.days.last == item.month + "-\(item.days)", "\(item.name)")
            #expect(month.stepped(-1) == MeetingMonth(day: item.previous + "-01") && month.stepped(1) == MeetingMonth(day: item.next + "-01"), "\(item.name)")
        }
    }
    for week in file.weekStart {
        var calendar = Calendar(identifier: .gregorian); calendar.locale = Locale(identifier: week.locale)
        #expect(weekStart(calendar.firstWeekday) == week.firstDay, "\(week.locale)")
    }
    #expect(MeetingMonth(day: "soon") == nil && MeetingMonth(day: "2026-13-01") == nil)
}
