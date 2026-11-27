// Spec: docs/specs/calendar.md
// The calendar's pure rules on the Mac, each as its Windows twin in `apps/windows/crates/delia-core/src/calendar.rs` and
// `apps/windows/ui/src/lib/calendar.ts`: the event a recording takes (R2, R10), which events get a heads-up and when (R3,
// R12), when a recording takes the event's title (R4) and Home's meetings (R11). Ids and titles are compared as Windows
// compares them, scalar by scalar.

import Foundation

/// A timed meeting the user goes to, as read from macOS Calendar (R1).
public struct CalendarEvent: Sendable, Equatable, Identifiable {
    public var id: String, title: String
    public var startMs: Int64, endMs: Int64
    /// Whether it has a conference link.
    public var conference: Bool
    public var attendees: [String]
    public var agenda: String
    /// Where its call may be, as read: its URL, its location and its notes, the ones that are not blank (R1, R2).
    public var links: [String]
    public init(id: String, title: String, startMs: Int64, endMs: Int64, conference: Bool, attendees: [String], agenda: String, links: [String] = []) {
        self.id = id; self.title = title; self.startMs = startMs; self.endMs = endMs; self.conference = conference
        self.attendees = attendees; self.agenda = agenda; self.links = links
    }
}

/// What a recording knows of its call (R2): the hosts of its meeting app's links (`linkHosts` of `shared/config/detection.json`)
/// and the titles of the app's windows, both empty when no meeting app is known, and how long after its end a meeting those
/// windows name still counts (`overrunMinutes`).
public struct CalendarCall: Sendable {
    public var hosts: [String], titles: [String]
    public var overrunMs: Int64
    public init(hosts: [String] = [], titles: [String] = [], overrunMs: Int64 = 0) { self.hosts = hosts; self.titles = titles; self.overrunMs = overrunMs }
}

/// The keys of `shared/config/calendar.json` the Mac reads; the others are Windows' and are not decoded.
public struct CalendarConfig: Sendable, Decodable {
    public var leadMinutes, overrunMinutes, headsUpMinutes, windowHours, maxEvents, maxAttendees: Int
    public var conferenceHosts: [String]
    public init(leadMinutes: Int, overrunMinutes: Int, headsUpMinutes: Int, windowHours: Int, maxEvents: Int, maxAttendees: Int, conferenceHosts: [String]) {
        self.leadMinutes = leadMinutes; self.overrunMinutes = overrunMinutes; self.headsUpMinutes = headsUpMinutes; self.windowHours = windowHours
        self.maxEvents = maxEvents; self.maxAttendees = maxAttendees; self.conferenceHosts = conferenceHosts
    }
}

public enum CalendarRules {
    /// R2: the event a recording at `nowMs` of `call` takes: one under way or starting within `leadMs`, `start − lead ≤ now < end`,
    /// or one that ended less than the call's `overrunMs` ago that a window of the call names, as its call goes on; one a window
    /// names first, by a Meet code in its link, then by its title, then one with a link on the call's hosts, then one with a
    /// conference link, then the start closest to now, then the earlier start.
    public static func choose(_ events: [CalendarEvent], nowMs: Int64, leadMs: Int64, call: CalendarCall = CalendarCall()) -> CalendarEvent? {
        events.filter { e in
            (e.startMs - leadMs <= nowMs && nowMs < e.endMs) || (e.endMs <= nowMs && nowMs < e.endMs + call.overrunMs && namedBy(e, call.titles) < 2)
        }.min { key($0, nowMs, call) < key($1, nowMs, call) }
    }
    private static func key(_ e: CalendarEvent, _ nowMs: Int64, _ call: CalendarCall) -> (Int, Int, Int, Int64, Int64) {
        (namedBy(e, call.titles), e.links.contains { linksTo($0, call.hosts) } ? 0 : 1, e.conference ? 0 : 1, abs(e.startMs - nowMs), e.startMs)
    }
    /// R2: how the windows' `titles` name `event`: 0 by a Meet code its link holds, 1 by its title, 2 not at all.
    private static func namedBy(_ event: CalendarEvent, _ titles: [String]) -> Int {
        let links = event.links.map { Array($0.utf8) }
        if titles.contains(where: { meetCodes($0).contains { code in links.contains { holds($0, code) } } }) { return 0 }
        return titles.contains { inWords($0, event.title) } ? 1 : 2
    }

    /// R3: the events that get a heads-up at `nowMs`: those starting within `aheadMs`, `start − ahead ≤ now < start`, not warned
    /// of already, by start.
    public static func headsUp(_ events: [CalendarEvent], nowMs: Int64, aheadMs: Int64, warned: [String]) -> [CalendarEvent] {
        byStart(events.filter { $0.startMs - aheadMs <= nowMs && nowMs < $0.startMs && !contains(warned, $0.id) })
    }
    /// R12: the heads-up due at `nowMs`: the soonest of the events R3 gives, every one of them spent into `warned`, so none
    /// comes twice.
    public static func spendHeadsUp(_ events: [CalendarEvent], nowMs: Int64, aheadMs: Int64, warned: inout [String]) -> CalendarEvent? {
        let due = headsUp(events, nowMs: nowMs, aheadMs: aheadMs, warned: warned)
        warned += due.map(\.id)
        return due.first
    }
    /// R12: the heads-up due at `nowMs`, which names every event starting within `aheadMs`, by start, those warned of already
    /// too, so meetings starting close together come as one; none while no event is due by R3. Every event due is spent into
    /// `warned`.
    public static func headsUpTogether(_ events: [CalendarEvent], nowMs: Int64, aheadMs: Int64, warned: inout [String]) -> [CalendarEvent] {
        spendHeadsUp(events, nowMs: nowMs, aheadMs: aheadMs, warned: &warned) == nil ? [] : headsUp(events, nowMs: nowMs, aheadMs: aheadMs, warned: [])
    }
    /// R12: when the next heads-up is due after `nowMs`: the earliest `start − ahead` after it of an event not warned of.
    public static func nextHeadsUp(_ events: [CalendarEvent], nowMs: Int64, aheadMs: Int64, warned: [String]) -> Int64? {
        events.filter { !contains(warned, $0.id) }.map { $0.startMs - aheadMs }.filter { $0 > nowMs }.min()
    }
    /// R10: the event a recording takes: the one `named`, while it is among `events`; with none named, the one R2 chooses.
    public static func taken(_ events: [CalendarEvent], named: String?, nowMs: Int64, leadMs: Int64, call: CalendarCall = CalendarCall()) -> CalendarEvent? {
        guard let named else { return choose(events, nowMs: nowMs, leadMs: leadMs, call: call) }
        return events.first { same($0.id, named) }
    }
    /// R4: the title a recording takes from its event: the event's, only while the recording still has the title Record gave
    /// it (`given`); a title the user typed, before or while the event was looked up, stays.
    public static func title(current: String, given: String, event: String) -> String? { same(current, given) ? event : nil }

    /// R11: the events of the day that ends at `dayEndMs` that have not ended at `nowMs`, and those starting within `aheadMs`,
    /// the heads-up's (R12), so a heads-up's meetings are listed also after midnight; by start.
    public static func today(_ events: [CalendarEvent], nowMs: Int64, dayEndMs: Int64, aheadMs: Int64 = 0) -> [CalendarEvent] {
        byStart(events.filter { $0.endMs > nowMs && ($0.startMs < dayEndMs || $0.startMs <= nowMs + aheadMs) })
    }
    /// R11: the titles of the meetings of `shown` that overlap `meeting`, sharing some of its time, in their order.
    public static func overlaps(_ meeting: CalendarEvent, in shown: [CalendarEvent]) -> [String] {
        shown.filter { !same($0.id, meeting.id) && $0.startMs < meeting.endMs && meeting.startMs < $0.endMs }.map(\.title)
    }
    /// R11: when the list of `shown` changes next by itself: a meeting starting or ending, else the day's end.
    public static func nextChange(shown: [CalendarEvent], nowMs: Int64, dayEndMs: Int64) -> Int64 {
        shown.flatMap { [$0.startMs, $0.endMs] }.filter { $0 > nowMs }.reduce(dayEndMs, min)
    }

    /// By start, keeping the order of equal starts, as Windows' stable sorts do.
    private static func byStart(_ events: [CalendarEvent]) -> [CalendarEvent] {
        events.enumerated().sorted { ($0.element.startMs, $0.offset) < ($1.element.startMs, $1.offset) }.map(\.element)
    }
    private static func contains(_ ids: [String], _ id: String) -> Bool { ids.contains { same($0, id) } }
}

/// Two texts the same as Windows compares them: scalar by scalar, so a composed and a decomposed letter differ.
func same(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }

/// R2: the Meet codes in `text`, three, four and three lowercase letters joined by `-`, each a whole word, as UTF-8.
private func meetCodes(_ text: String) -> [ArraySlice<UInt8>] {
    let shape = Array("aaa-aaaa-aaa".utf8), b = Array(text.utf8)
    let alphanumeric = { (c: UInt8) in (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) }
    let edge = { (at: Int) in !(b.indices.contains(at) && alphanumeric(b[at])) }
    guard b.count >= shape.count else { return [] }
    return (0...(b.count - shape.count)).filter { i in
        zip(b[i..<i + shape.count], shape).allSatisfy { $1 == 0x2D ? $0 == 0x2D : (0x61...0x7A).contains($0) } && edge(i - 1) && edge(i + shape.count)
    }.map { b[$0..<$0 + shape.count] }
}
/// Whether `text`, as UTF-8, holds `part`, as Windows looks for it byte by byte.
private func holds(_ text: [UInt8], _ part: ArraySlice<UInt8>) -> Bool {
    guard text.count >= part.count else { return false }
    return (0...(text.count - part.count)).contains { text[$0..<$0 + part.count].elementsEqual(part) }
}
/// R2: whether `words` stand in `text` as whole words, in any case: each match, from the left and not overlapping, as Windows
/// finds them, with no letter or digit before or after it.
private func inWords(_ text: String, _ words: String) -> Bool {
    let t = Array(text.lowercased().unicodeScalars), w = Array(words.lowercased().unicodeScalars)
    let numbers: Set<Unicode.GeneralCategory> = [.decimalNumber, .letterNumber, .otherNumber]
    let word = { (at: Int) in t.indices.contains(at) && (t[at].properties.isAlphabetic || numbers.contains(t[at].properties.generalCategory)) }
    guard !w.isEmpty else { return false }
    var at = 0
    while at + w.count <= t.count {
        guard t[at..<at + w.count].elementsEqual(w) else { at += 1; continue }
        if !word(at - 1) && !word(at + w.count) { return true }
        at += w.count
    }
    return false
}
/// R2: whether `text` holds an `http` or `https` link whose host is one of `hosts` or under one, read as Windows reads it: in
/// ASCII lower case, the host after a user and before a port, up to white space or one of `/?#<>"')],`.
private func linksTo(_ text: String, _ hosts: [String]) -> Bool {
    func ascii(_ s: String) -> [Unicode.Scalar] { s.unicodeScalars.map { (0x41...0x5A).contains($0.value) ? Unicode.Scalar($0.value + 32)! : $0 } }
    let t = ascii(text), stops = Set("/?#<>\"')],".unicodeScalars)
    let wanted = hosts.map(ascii)
    for at in t.indices where t[at...].starts(with: "http".unicodeScalars) {
        let rest = t[at...]
        guard let scheme = ["https://", "http://"].first(where: { rest.starts(with: $0.unicodeScalars) }) else { continue }
        let authority = rest.dropFirst(scheme.unicodeScalars.count).prefix { !$0.properties.isWhitespace && !stops.contains($0) }
        let host = Array((authority.split(separator: "@", omittingEmptySubsequences: false).last ?? [])
            .split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? [])
        if wanted.contains(where: { h in host == h || (host.count > h.count && host.suffix(h.count).elementsEqual(h) && host[host.count - h.count - 1] == ".") }) {
            return true
        }
    }
    return false
}

/// What the Mac's calendar gives of an event, copied field by field (the Mac's R1).
public struct RawEvent: Sendable, Equatable {
    public var identifier: String?, title: String?
    public var startMs: Int64, endMs: Int64
    public var allDay: Bool, cancelled: Bool
    public var url: String?, location: String?, notes: String?
    public var organizer: RawAttendee?
    public var attendees: [RawAttendee]
    public init(identifier: String?, title: String?, startMs: Int64, endMs: Int64, allDay: Bool, cancelled: Bool, url: String?, location: String?,
                notes: String?, organizer: RawAttendee?, attendees: [RawAttendee]) {
        self.identifier = identifier; self.title = title; self.startMs = startMs; self.endMs = endMs; self.allDay = allDay; self.cancelled = cancelled
        self.url = url; self.location = location; self.notes = notes; self.organizer = organizer; self.attendees = attendees
    }
}
/// One person of an event: its name and its address (a `mailto:` or another form), whether it is the user, a room or a
/// resource, and whether it declined.
public struct RawAttendee: Sendable, Equatable {
    public var name: String?, address: String?
    public var isUser: Bool, isRoom: Bool, declined: Bool
    public init(name: String?, address: String?, isUser: Bool, isRoom: Bool, declined: Bool) {
        self.name = name; self.address = address; self.isUser = isUser; self.isRoom = isRoom; self.declined = declined
    }
}
/// The Mac's R1: the meeting an event of macOS Calendar is, or nil when it is left out: an all-day, cancelled or untitled event,
/// one that does not end after it starts, one the user declined, one with no identifier, or another person's: one with
/// attendees, none of them the user, and an organizer who is not the user. An event with no attendees is kept, whoever
/// organized it. Its id is its identifier and its start, as every repeat of a repeating event shares one identifier; its title
/// is one line, each line break and other control character a space, trimmed and cut to `titleChars` characters, so a shared
/// invitation's title of any length fits the note's header; its people are its organizer, then its attendees, without the
/// user, rooms, the organizer's address again and a second mention of a name, the first `maxAttendees`; its agenda the first
/// `agendaChars` characters of its notes.
public func calendarEvent(_ raw: RawEvent, config: CalendarConfig, agendaChars: Int, titleChars: Int) -> CalendarEvent? {
    meeting(raw, config: config, agendaChars: agendaChars, titleChars: titleChars, links: linkDetector())
}
private func meeting(_ raw: RawEvent, config: CalendarConfig, agendaChars: Int, titleChars: Int, links detector: NSDataDetector?) -> CalendarEvent? {
    let title = oneLine(raw.title ?? "", titleChars)
    guard let identifier = raw.identifier, !identifier.isEmpty, !title.isEmpty, !raw.allDay, !raw.cancelled, raw.endMs > raw.startMs,
          !raw.attendees.contains(where: { $0.isUser && $0.declined }),
          raw.attendees.isEmpty || raw.organizer?.isUser == true || raw.attendees.contains(where: \.isUser) else { return nil }
    var people: [String] = []
    // The organizer once: an attendee with its address, whatever its name, is the organizer again.
    let organizer = raw.organizer.flatMap { mailAddress($0.address) }?.lowercased()
    let others = raw.attendees.filter { organizer == nil || mailAddress($0.address)?.lowercased() != organizer }
    for person in [raw.organizer].compactMap({ $0 }) + others where !person.isUser && !person.isRoom {
        if let name = personName(person), !people.contains(where: { sameName($0, name) }) { people.append(name) }
    }
    var agenda = String.UnicodeScalarView(); agenda.append(contentsOf: (raw.notes ?? "").unicodeScalars.prefix(agendaChars))
    let hosts = config.conferenceHosts.map { $0.lowercased() }
    let conference = [raw.url, raw.location, raw.notes].contains { text in
        links(text ?? "", detector).contains { host in hosts.contains { host == $0 || host.hasSuffix("." + $0) } }
    }
    // shortcut: the notes are kept whole for R2, as macOS gives them; cut them if a calendar's notes ever grow large.
    let found = [raw.url, raw.location, raw.notes].compactMap { $0 }.filter { !whiteSpaceTrimmed($0).isEmpty }
    return CalendarEvent(id: identifier + ":" + String(raw.startMs), title: title, startMs: raw.startMs, endMs: raw.endMs, conference: conference,
                         attendees: Array(people.prefix(config.maxAttendees)), agenda: String(agenda), links: found)
}

/// A title as one line: line breaks and other control characters are spaces; trimmed, then cut to `limit` scalars and trimmed
/// again. Read only as far as the cut, so a title of any length costs no more than its leading white space and `limit`.
private func oneLine(_ text: String, _ limit: Int) -> String {
    let breaks: Set<Unicode.GeneralCategory> = [.control, .lineSeparator, .paragraphSeparator]
    var line = String.UnicodeScalarView(), count = 0
    for scalar in text.unicodeScalars {
        guard count < limit else { break }
        let kept: Unicode.Scalar = breaks.contains(scalar.properties.generalCategory) ? " " : scalar
        if count == 0 && kept.properties.isWhitespace { continue }
        line.append(kept); count += 1
    }
    return whiteSpaceTrimmed(String(line))
}

/// The Mac's R1: the meetings of a read, by start, then by id, the first `maxEvents`.
public func calendarEvents(_ raw: [RawEvent], config: CalendarConfig, agendaChars: Int, titleChars: Int) -> [CalendarEvent] {
    let detector = linkDetector() // one for the read
    let kept = raw.compactMap { meeting($0, config: config, agendaChars: agendaChars, titleChars: titleChars, links: detector) }.sorted {
        $0.startMs != $1.startMs ? $0.startMs < $1.startMs : $0.id.unicodeScalars.lexicographicallyPrecedes($1.id.unicodeScalars)
    }
    return Array(kept.prefix(config.maxEvents))
}

/// A person's name: its own, unless blank or the address itself, else its address before the `@`; none for an address that is
/// no `mailto:`, as Exchange's and iCloud's `urn:` and `/principals/…` forms.
private func personName(_ person: RawAttendee) -> String? {
    let address = mailAddress(person.address)
    let name = whiteSpaceTrimmed(person.name ?? "")
    if !name.isEmpty, !([address, person.address].compactMap { $0 }.contains { sameName($0, name) }) { return name }
    let local = whiteSpaceTrimmed(String(address?.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""))
    return local.isEmpty ? nil : local
}

private func linkDetector() -> NSDataDetector? { try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) }
/// The mail address of a `mailto:` address, the scheme in any case; none for another form.
private func mailAddress(_ text: String?) -> String? {
    guard let text, text.lowercased().hasPrefix("mailto:") else { return nil }
    let mail = String(text.dropFirst(7))
    return mail.removingPercentEncoding ?? mail
}

/// The hosts, lower-cased, of the links in `text`, with a scheme or without, as macOS finds them.
private func links(_ text: String, _ detector: NSDataDetector?) -> [String] {
    guard !text.isEmpty, let detector else { return [] }
    return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { $0.url?.host()?.lowercased() }
}

extension CalendarRules {
    /// The Mac's R1: where a read ends: the later of now plus `windowHours` and the next local midnight plus `marginMinutes`
    /// (the larger of `leadMinutes` and `headsUpMinutes`), so a read at a day's start covers that whole day, also one of 25
    /// hours, and a meeting just after the next midnight is read in time for its heads-up and a recording taking it.
    public static func readEnd(nowMs: Int64, windowHours: Int, nextMidnightMs: Int64, marginMinutes: Int) -> Int64 {
        max(nowMs + Int64(windowHours) * 3_600_000, nextMidnightMs + Int64(marginMinutes) * 60_000)
    }
}
