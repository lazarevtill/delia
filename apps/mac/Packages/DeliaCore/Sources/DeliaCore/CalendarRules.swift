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
    public init(id: String, title: String, startMs: Int64, endMs: Int64, conference: Bool, attendees: [String], agenda: String) {
        self.id = id; self.title = title; self.startMs = startMs; self.endMs = endMs; self.conference = conference
        self.attendees = attendees; self.agenda = agenda
    }
}

/// The keys of `shared/config/calendar.json` the Mac reads; the others are Windows' and are not decoded.
public struct CalendarConfig: Sendable, Decodable {
    public var leadMinutes, headsUpMinutes, windowHours, maxEvents, maxAttendees: Int
    public var conferenceHosts: [String]
    public init(leadMinutes: Int, headsUpMinutes: Int, windowHours: Int, maxEvents: Int, maxAttendees: Int, conferenceHosts: [String]) {
        self.leadMinutes = leadMinutes; self.headsUpMinutes = headsUpMinutes; self.windowHours = windowHours; self.maxEvents = maxEvents
        self.maxAttendees = maxAttendees; self.conferenceHosts = conferenceHosts
    }
}

public enum CalendarRules {
    /// R2: the event a recording at `nowMs` takes: one under way or starting within `leadMs`, `start − lead ≤ now < end`; one
    /// with a conference link first, then the start closest to now, then the earlier start.
    public static func choose(_ events: [CalendarEvent], nowMs: Int64, leadMs: Int64) -> CalendarEvent? {
        events.filter { $0.startMs - leadMs <= nowMs && nowMs < $0.endMs }
            .min { key($0, nowMs) < key($1, nowMs) }
    }
    private static func key(_ e: CalendarEvent, _ nowMs: Int64) -> (Int, Int64, Int64) { (e.conference ? 0 : 1, abs(e.startMs - nowMs), e.startMs) }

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
    /// R12: when the next heads-up is due after `nowMs`: the earliest `start − ahead` after it of an event not warned of.
    public static func nextHeadsUp(_ events: [CalendarEvent], nowMs: Int64, aheadMs: Int64, warned: [String]) -> Int64? {
        events.filter { !contains(warned, $0.id) }.map { $0.startMs - aheadMs }.filter { $0 > nowMs }.min()
    }
    /// R10: the event a recording takes: the one `named`, while it is among `events`; with none named, the one R2 chooses.
    public static func taken(_ events: [CalendarEvent], named: String?, nowMs: Int64, leadMs: Int64) -> CalendarEvent? {
        guard let named else { return choose(events, nowMs: nowMs, leadMs: leadMs) }
        return events.first { same($0.id, named) }
    }
    /// R4: the title a recording takes from its event: the event's, only while the recording still has the title Record gave
    /// it (`given`); a title the user typed, before or while the event was looked up, stays.
    public static func title(current: String, given: String, event: String) -> String? { same(current, given) ? event : nil }

    /// R11: the events of the day that ends at `dayEndMs` that have not ended at `nowMs`, by start.
    public static func today(_ events: [CalendarEvent], nowMs: Int64, dayEndMs: Int64) -> [CalendarEvent] {
        byStart(events.filter { $0.endMs > nowMs && $0.startMs < dayEndMs })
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
