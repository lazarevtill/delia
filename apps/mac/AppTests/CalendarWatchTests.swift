// The calendar's watch (docs/specs/calendar.md R9, R11, R12, the Mac's lines), over the fake calendar, notifications the test
// posts and a clock it steps: what it reads and when, its one timer, the heads-up it gives, what macOS allowing or refusing it
// changes, the one dialog, the check launch's stand-in and the log. Nothing reads the real calendar or asks macOS.
import AppKit
import DeliaCore
import Foundation
import SwiftUI
import Synchronization
import Testing

let calendarHour: Int64 = 3_600_000, calendarMinute: Int64 = 60_000
/// A day of the tests, at UTC midnight, whose end is the next UTC midnight.
let calendarDay: Int64 = 20_400 * 86_400_000
func utcDayEnd(_ ms: Int64) -> Int64 { (ms / 86_400_000 + 1) * 86_400_000 }
/// The shipped `calendar.json`, as the app reads it.
func shippedCalendarConfig() throws -> CalendarConfig {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try JSONDecoder().decode(CalendarConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/calendar.json")))
}
/// A meeting of the user's in macOS Calendar, with `people` invited by address and `notes` as its notes.
func calendarMeeting(_ id: String, _ title: String, start: Int64, end: Int64, link: Bool = false, people: [String] = [],
                     notes: String? = nil, allDay: Bool = false, mine: Bool = true) -> RawEvent {
    let me = RawAttendee(name: "Me", address: "mailto:me@example.com", isUser: true, isRoom: false, declined: false)
    let invited = people.map { RawAttendee(name: $0, address: "mailto:\($0.lowercased().replacingOccurrences(of: " ", with: "."))@example.com",
                                           isUser: false, isRoom: false, declined: false) }
    return RawEvent(identifier: id, title: title, startMs: start, endMs: end, allDay: allDay, cancelled: false,
                    url: link ? "https://us02web.zoom.us/j/123" : nil, location: nil, notes: notes, organizer: nil,
                    attendees: people.isEmpty && mine ? [] : (mine ? [me] : []) + invited)
}

/// The system's notifications, posted by the test: each stream handed out lives until its iteration ends.
final class FakeNotices: Sendable {
    private let live = Mutex<[UUID: (kind: CalendarNotifications.Kind, continuation: AsyncStream<Void>.Continuation)]>([:])
    var notifications: CalendarNotifications { CalendarNotifications { [self] in make($0) } }
    private func make(_ kind: CalendarNotifications.Kind) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in _ = self?.live.withLock { $0.removeValue(forKey: id) } }
        live.withLock { $0[id] = (kind, continuation) }
        return stream
    }
    func post(_ kind: CalendarNotifications.Kind) {
        for continuation in live.withLock({ $0.values.filter { $0.kind == kind }.map(\.continuation) }) { continuation.yield() }
    }
    /// The notifications followed now.
    var followed: Set<CalendarNotifications.Kind> { live.withLock { Set($0.values.map(\.kind)) } }
}

/// The watch over the fake calendar, on a clock the test steps, with its real timer over a sleep the test wakes.
@MainActor final class CalendarRig {
    let source: FakeCalendarSource, notices: FakeNotices, sleeper: TestSleeper
    let watch: CalendarWatch
    private let clockBox: Shared<Int64>, logBox: Shared<[String]>
    init(permission: CalendarPermission = .allowed, events: [RawEvent] = []) throws {
        let source = FakeCalendarSource(), notices = FakeNotices(), sleeper = TestSleeper()
        let clock = Shared<Int64>(calendarDay + 9 * calendarHour), logged = Shared<[String]>([])
        source.set(permission: permission); source.set(events: events)
        watch = CalendarWatch(source: source, config: try shippedCalendarConfig(), mac: CalendarMacConfig(settingsUrl: "x-apple.systempreferences:", agendaChars: 500, titleChars: 200,
                                                                                              pastDays: 30, aheadDays: 7),
                              notifications: notices.notifications,
                              now: { clock.value }, sleep: { try await sleeper.sleep($0) }, dayEnd: utcDayEnd, log: { logged.value.append($0) })
        self.source = source; self.notices = notices; self.sleeper = sleeper; clockBox = clock; logBox = logged
    }
    var clock: Int64 { clockBox.value }
    /// Moves the clock.
    func at(_ ms: Int64) { clockBox.value = ms }
    var lines: [String] { logBox.value }
    /// The reads published, failed and dropped.
    var published: Int { lines.filter { $0.hasPrefix("calendar-read ") }.count }
    var failures: Int { lines.filter { $0 == "calendar-read-failed" }.count }
    var dropped: Int { lines.filter { $0 == "calendar-read-dropped" }.count }
    /// Starts the watch and waits for its first read when macOS allows the calendar.
    func start() async throws {
        watch.start()
        if watch.allowed { try await waitUntil { published + failures == 1 } }
    }
    /// Fires the one sleep the timer waits on, at its moment.
    func fire() async throws {
        let wake = try #require(watch.wakeAt)
        at(wake)
        try await waitUntil { sleeper.asleep.count == 1 }
        sleeper.wakeOldest()
        try await waitUntil { watch.wakeAt != wake }
    }
    /// The heads-ups given and spent, as the log tells.
    var given: Int { lines.filter { $0 == "calendar-heads-up" }.count }
    var spent: Int { lines.filter { $0 == "calendar-heads-up-spent" }.count }
    /// The island showing the watch's heads-up through `connectHeadsUp`, on the watch's clock, over a stand-in screen; each change
    /// reaches it at once, or, with `held`, once the test lets it through.
    func island(held: HeldChanges? = nil) throws -> IslandController {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let presence = try JSONDecoder().decode(PresenceConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/presence.json")))
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
        island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32), builtin: true)] }
        island.pointer = { nil }; island.announce = { _ in }
        island.now = { [clockBox] in clockBox.value }
        island.sleep = { [prompts = TestSleeper()] in try await prompts.sleep($0) } // its own time never runs out here
        if let held { connectHeadsUp(island, calendar: watch, recording: nil, later: { held.later($0) }) }
        else { connectHeadsUp(island, calendar: watch, recording: nil) }
        return island
    }
}

/// Holds back what the watch's heads-up sends the island until the test lets it through.
@MainActor final class HeldChanges {
    var held: [@MainActor @Sendable () -> Void] = []
    nonisolated func later(_ work: @escaping @MainActor @Sendable () -> Void) { MainActor.assumeIsolated { held.append(work) } }
    func release() { let now = held; held = []; for work in now { work() } }
}

@MainActor @Suite(.serialized) struct CalendarWatchTests {
    // spec: calendar R9: not asked and refused: no read, no timer, only the active notification followed
    @Test(.timeLimit(.minutes(1)), arguments: [CalendarPermission.notAsked, .refused])
    func nothingIsArmedWhileTheCalendarIsNotAllowed(permission: CalendarPermission) async throws {
        let rig = try CalendarRig(permission: permission, events: [calendarMeeting("a", "Sync", start: calendarDay + 10 * calendarHour, end: calendarDay + 11 * calendarHour)])
        try await rig.start()
        rig.watch.windowOnScreen = true
        #expect(!rig.watch.allowed && !rig.watch.armed && rig.watch.wakeAt == nil && rig.watch.events.isEmpty)
        #expect(rig.source.reads.isEmpty && rig.source.listening == 0 && rig.notices.followed == [.becameActive])
        rig.notices.post(.dayChanged); rig.notices.post(.woke); rig.source.change()
        #expect(rig.source.reads.isEmpty && rig.sleeper.started == 0)
    }

    // spec: calendar R9: one read at once, then a read only when told; a stepped hour with nothing told reads nothing, and the
    // timer firing lists again without a read
    @Test(.timeLimit(.minutes(1))) func itReadsAtOnceThenOnlyWhenToldOrWhenItsOneTimerFires() async throws {
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: calendarDay + 10 * calendarHour, end: calendarDay + 11 * calendarHour)])
        rig.watch.windowOnScreen = true
        try await rig.start()
        #expect(rig.source.reads.count == 1 && rig.watch.events.map(\.title) == ["Sync"])
        #expect(rig.source.listening == 1 && rig.notices.followed == Set(CalendarNotifications.Kind.allCases))
        try await rig.fire() // its heads-up: given, no read
        #expect(rig.source.reads.count == 1 && rig.given == 1 && rig.watch.wakeAt == calendarDay + 10 * calendarHour)
        try await rig.fire() // its start, on screen: listed again, no read
        #expect(rig.source.reads.count == 1 && rig.watch.listedMs == calendarDay + 10 * calendarHour && rig.watch.wakeAt == calendarDay + 11 * calendarHour)
        rig.at(rig.clock + calendarHour / 2)
        #expect(rig.source.reads.count == 1)
        rig.source.change()
        try await waitUntil { rig.published == 2 }
        #expect(rig.source.reads.count == 2)
    }

    // spec: calendar R9: macOS's sync posts a burst of changes: one more read after the one under way, never one per change
    @Test(.timeLimit(.minutes(1))) func changesDuringAReadMakeOneMoreRead() async throws {
        let rig = try CalendarRig()
        rig.source.hold()
        rig.watch.start()
        try await waitUntil { rig.source.heldReads == 1 }
        let looks = rig.source.looks
        for _ in 0..<5 { rig.source.change() }
        try await waitUntil { rig.source.looks == looks + 5 }
        rig.source.release()
        try await waitUntil { rig.published == 2 }
        #expect(rig.source.reads.count == 2)
    }

    // spec: calendar R9: a read under way never holds the main actor: macOS's permission is looked at, and a change of it
    // seen, while the read waits
    @Test(.timeLimit(.minutes(1))) func aReadUnderWayNeverHoldsThePermissionLook() async throws {
        let rig = try CalendarRig()
        rig.source.hold()
        rig.watch.start()
        try await waitUntil { rig.source.heldReads == 1 }
        #expect(rig.source.permission() == .allowed, "asked on the main actor while the read waits")
        let looks = rig.source.looks
        rig.source.set(permission: .refused); rig.notices.post(.becameActive)
        try await waitUntil { rig.source.looks > looks && !rig.watch.allowed }
        #expect(rig.source.heldReads == 1 && rig.watch.events.isEmpty && !rig.watch.armed)
        rig.source.release()
        try await waitUntil { rig.dropped == 1 }
    }

    // spec: calendar R1 R9: a read's events become meetings off the main actor; the main actor only publishes them
    @Test(.timeLimit(.minutes(1))) func eventsBecomeMeetingsOffTheMainActor() async throws {
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: calendarDay + 10 * calendarHour, end: calendarDay + 11 * calendarHour)])
        let onMain = Shared<[Bool]>([]), made = rig.watch.meetings
        rig.watch.meetings = { raw, at, config, mac in onMain.value.append(Thread.isMainThread); return made(raw, at, config, mac) }
        try await rig.start()
        #expect(onMain.value == [false] && rig.watch.events.map(\.title) == ["Sync"])
    }

    // spec: calendar R9: the window, the day's end or the clock moved
    @Test(.timeLimit(.minutes(1))) func theDayChangingWakingAndTheClockChangingEachRead() async throws {
        let rig = try CalendarRig()
        try await rig.start()
        for (index, kind) in [CalendarNotifications.Kind.dayChanged, .woke, .clockChanged, .zoneChanged].enumerated() {
            rig.notices.post(kind)
            try await waitUntil { rig.published == index + 2 }
        }
        #expect(rig.source.reads.count == 5)
        // Delia becoming active looks at the permission, and reads only when it changed.
        rig.notices.post(.becameActive)
        let looks = rig.source.looks
        try await waitUntil { rig.source.looks > looks }
        #expect(rig.source.reads.count == 5)
    }

    // spec: calendar R12: the one timer is aimed at the next heads-up with the window closed too; on screen, at the nearest of
    // it and Home's next start or end; once the heads-up is given, at the start alone, and with the window closed again, at
    // nothing
    @Test(.timeLimit(.minutes(1))) func oneTimerAimsAtTheNextHeadsUp() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Soon", start: now + 30 * calendarMinute, end: now + calendarHour)])
        try await rig.start()
        #expect(rig.watch.wakeAt == now + 28 * calendarMinute && rig.watch.headsUp == nil)
        rig.watch.windowOnScreen = true
        #expect(rig.watch.wakeAt == now + 28 * calendarMinute)
        try await rig.fire()
        #expect(rig.watch.headsUp?.title == "Soon" && rig.watch.wakeAt == now + 30 * calendarMinute && rig.source.reads.count == 1)
        rig.watch.windowOnScreen = false
        #expect(rig.watch.wakeAt == nil)
    }

    // spec: calendar R12: after each heads-up the timer is aimed again, at the next one still to give
    @Test(.timeLimit(.minutes(1))) func theTimerIsAimedAgainAfterEachHeadsUp() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: (1...3).map { calendarMeeting("m\($0)", "Meeting \($0)", start: now + Int64($0) * 10 * calendarMinute,
                                                                      end: now + Int64($0) * 10 * calendarMinute + 5 * calendarMinute) })
        try await rig.start()
        for n in 1...3 {
            #expect(rig.watch.wakeAt == now + Int64(n) * 10 * calendarMinute - 2 * calendarMinute)
            try await rig.fire()
            #expect(rig.watch.headsUp?.title == "Meeting \(n)" && rig.given == n)
        }
        #expect(rig.watch.wakeAt == nil && rig.source.reads.count == 1)
    }

    // spec: calendar R12 R11: every heads-up spent, the window on screen and a meeting under way: the timer is aimed at its
    // end, and the list drops it then; with the window closed nothing is armed
    // It cannot fail first: Home's end was aimed at since Stage 1; it pins that a spent heads-up leaves that aim as it was.
    @Test(.timeLimit(.minutes(1))) func homesEndIsAimedAtAfterEveryHeadsUpIsSpent() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarMinute, end: now + 31 * calendarMinute)])
        try await rig.start()
        #expect(rig.given == 1 && rig.watch.wakeAt == nil, "its heads-up given at the read; nothing ahead with the window closed")
        rig.watch.windowOnScreen = true
        try await rig.fire() // its start
        #expect(rig.watch.today.map(\.title) == ["Sync"] && rig.watch.wakeAt == now + 31 * calendarMinute)
        rig.watch.windowOnScreen = false
        #expect(rig.watch.wakeAt == nil && rig.sleeper.asleep.isEmpty)
        rig.watch.windowOnScreen = true
        try await rig.fire() // its end
        #expect(rig.watch.today.isEmpty && rig.watch.wakeAt == nil && rig.source.reads.count == 1)
    }

    // spec: calendar R12 R11: a meeting over gives the timer nothing, with the window closed and with it on screen
    @Test(.timeLimit(.minutes(1))) func noTimerWhileNoMeetingIsAhead() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Over", start: now - 2 * calendarHour, end: now - calendarHour)])
        try await rig.start()
        #expect(rig.watch.wakeAt == nil && rig.watch.today.isEmpty)
        rig.watch.windowOnScreen = true
        #expect(rig.watch.wakeAt == nil && rig.sleeper.started == 0)
    }

    // spec: calendar R12 R11: the day's end the list's next change gives is never aimed at: the day's notification reads it
    @Test(.timeLimit(.minutes(1))) func anEmptyCalendarArmsNothingWithHomeOnScreen() async throws {
        let rig = try CalendarRig()
        rig.watch.windowOnScreen = true
        try await rig.start()
        #expect(CalendarRules.nextChange(shown: rig.watch.today, nowMs: rig.clock, dayEndMs: utcDayEnd(rig.clock)) == utcDayEnd(rig.clock))
        #expect(rig.watch.wakeAt == nil && rig.sleeper.started == 0)
    }

    // spec: calendar R9 R12: a read at midnight reaches past the next one by the larger of the lead and the heads-up, so a
    // meeting at 00:01 tomorrow is read in time, and with no notification since, the timer gives its heads-up at 23:59
    @Test(.timeLimit(.minutes(1))) func aHeadsUpAcrossMidnightIsAimedAt() async throws {
        let tomorrow = calendarDay + 86_400_000
        let rig = try CalendarRig(events: [calendarMeeting("late", "Early call", start: tomorrow + calendarMinute, end: tomorrow + 30 * calendarMinute),
                                           calendarMeeting("far", "Too far", start: tomorrow + 2 * calendarHour, end: tomorrow + 3 * calendarHour)])
        rig.at(calendarDay)
        try await rig.start()
        let read = try #require(rig.source.reads.first)
        #expect(read.fromMs == calendarDay - 60 * calendarMinute && read.toMs == tomorrow + 10 * calendarMinute)
        #expect(rig.watch.events.map(\.title) == ["Early call"] && rig.watch.wakeAt == tomorrow - calendarMinute)
        try await rig.fire()
        #expect(rig.watch.headsUp?.title == "Early call" && rig.watch.headsUp?.startMs == tomorrow + calendarMinute && rig.source.reads.count == 1)
    }

    // spec: calendar R1 R2: a read reaches back `overrunMinutes`, so a meeting that overruns is still among the events a recording
    // chooses from; one that ended longer ago is not read, and neither shows on Home
    @Test(.timeLimit(.minutes(1))) func aReadReachesBackOverrunMinutes() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("over", "Planning", start: now - 2 * calendarHour, end: now - 30 * calendarMinute),
                                           calendarMeeting("long", "Long ago", start: now - 3 * calendarHour, end: now - 61 * calendarMinute)])
        try await rig.start()
        #expect(rig.source.reads.first?.fromMs == now - Int64(try shippedCalendarConfig().overrunMinutes) * calendarMinute)
        #expect(rig.watch.events.map(\.title) == ["Planning"] && rig.watch.today.isEmpty)
    }

    // spec: calendar R11 R12: at 23:59, Home lists the meetings of the heads-up just given, starting after midnight, so its Open
    // Delia finds them there; one starting later tomorrow is not listed yet
    @Test(.timeLimit(.minutes(1))) func homeListsAHeadsUpsMeetingsAfterMidnight() async throws {
        let tomorrow = calendarDay + 86_400_000
        let rig = try CalendarRig(events: [calendarMeeting("a", "Design review", start: tomorrow + calendarMinute, end: tomorrow + calendarHour),
                                           calendarMeeting("b", "Client call", start: tomorrow + calendarMinute, end: tomorrow + calendarHour),
                                           calendarMeeting("c", "Later", start: tomorrow + 2 * calendarMinute, end: tomorrow + calendarHour)])
        rig.at(tomorrow - calendarMinute)
        try await rig.start()
        #expect(rig.watch.today.map(\.title) == ["Design review", "Client call"])
    }

    // spec: calendar R12 R11: a meeting's start or end counts for the timer only while the window is on screen
    @Test(.timeLimit(.minutes(1))) func homesNextStartOrEndCountsOnlyWhileTheWindowIsOnScreen() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Under way", start: now - calendarHour, end: now + calendarHour)])
        try await rig.start()
        #expect(rig.watch.wakeAt == nil && rig.watch.today.map(\.title) == ["Under way"])
        rig.watch.windowOnScreen = true
        #expect(rig.watch.wakeAt == now + calendarHour)
        rig.watch.windowOnScreen = false
        #expect(rig.watch.wakeAt == nil && rig.watch.armed)
    }

    // spec: calendar R11: the window back on screen lists again at once from the events held
    @Test(.timeLimit(.minutes(1))) func theWindowComingBackListsAgainAtOnce() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + 10 * calendarMinute, end: now + 40 * calendarMinute)])
        try await rig.start()
        #expect(rig.watch.today.map(\.title) == ["Sync"] && rig.watch.wakeAt == now + 8 * calendarMinute, "only its heads-up")
        rig.at(now + 50 * calendarMinute) // over, with nothing but its heads-up aimed at while the window was closed
        #expect(rig.watch.today.map(\.title) == ["Sync"])
        rig.watch.windowOnScreen = true
        #expect(rig.watch.today.isEmpty && rig.watch.listedMs == now + 50 * calendarMinute && rig.source.reads.count == 1)
    }

    // spec: calendar R9: allowed in System Settings, Delia sees it when it becomes active
    @Test(.timeLimit(.minutes(1))) func allowedLaterInSystemSettingsIsSeenWhenDeliaBecomesActive() async throws {
        let rig = try CalendarRig(permission: .refused, events: [calendarMeeting("a", "Sync", start: calendarDay + 10 * calendarHour, end: calendarDay + 11 * calendarHour)])
        try await rig.start()
        rig.source.set(permission: .allowed)
        rig.notices.post(.becameActive)
        try await waitUntil { rig.published == 1 }
        #expect(rig.watch.allowed && rig.watch.events.map(\.title) == ["Sync"] && rig.watch.armed)
    }

    // spec: calendar R9: refused in System Settings: the meetings go and nothing but the active notification stays
    @Test(.timeLimit(.minutes(1))) func refusedLaterEmptiesTheMeetingsAndDisarmsEverything() async throws {
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: calendarDay + 10 * calendarHour, end: calendarDay + 11 * calendarHour)])
        try await rig.start()
        #expect(rig.watch.armed && !rig.watch.events.isEmpty)
        rig.source.set(permission: .refused)
        rig.notices.post(.becameActive)
        try await waitUntil { !rig.watch.allowed }
        #expect(rig.watch.events.isEmpty && rig.watch.today.isEmpty && !rig.watch.armed && rig.watch.wakeAt == nil)
        try await waitUntil { rig.source.listening == 0 && rig.notices.followed == [.becameActive] }
    }

    // spec: calendar R9 R12: refused while Delia stays in the background: the calendar's own change tells, a read under way
    // publishes nothing, and everything goes at once, the heads-up shown too
    @Test(.timeLimit(.minutes(1))) func revokedWithoutDeliaBecomingActiveDropsTheReadClearsEverythingAndDisarms() async throws {
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: calendarDay + 9 * calendarHour + calendarMinute, end: calendarDay + 11 * calendarHour)])
        rig.watch.windowOnScreen = true
        try await rig.start()
        #expect(rig.watch.wakeAt != nil && rig.watch.headsUp?.title == "Sync")
        rig.source.hold()
        rig.notices.post(.dayChanged)
        try await waitUntil { rig.source.heldReads == 1 }
        rig.source.set(permission: .refused)
        rig.source.change()
        try await waitUntil { !rig.watch.allowed }
        rig.source.release()
        try await waitUntil { rig.dropped == 1 && rig.source.listening == 0 && rig.notices.followed == [.becameActive] }
        #expect(rig.published == 1 && rig.watch.events.isEmpty && !rig.watch.armed && rig.watch.wakeAt == nil && rig.watch.headsUp == nil)
    }

    // spec: calendar R9: a read that began before the permission changed is dropped; the read after it publishes
    @Test(.timeLimit(.minutes(1))) func aReadThatBeganBeforeThePermissionChangedIsDropped() async throws {
        let rig = try CalendarRig()
        rig.source.hold()
        rig.watch.start()
        try await waitUntil { rig.source.heldReads == 1 }
        rig.source.set(permission: .refused); rig.notices.post(.becameActive)
        try await waitUntil { !rig.watch.allowed }
        rig.source.set(permission: .allowed); rig.notices.post(.becameActive)
        try await waitUntil { rig.watch.allowed }
        rig.source.set(events: [calendarMeeting("a", "Sync", start: calendarDay + 10 * calendarHour, end: calendarDay + 11 * calendarHour)])
        rig.source.release()
        try await waitUntil { rig.published == 1 }
        #expect(rig.dropped == 1 && rig.source.reads.count == 2 && rig.watch.events.map(\.title) == ["Sync"])
    }

    // spec: calendar R9: macOS's dialog once, at Home's first moment with nothing else in the way, never at a check launch
    @Test(.timeLimit(.minutes(1))) func theDialogIsAskedOnceAndOnlyWhenNothingElseIsInTheWay() async throws {
        let rig = try CalendarRig(permission: .notAsked)
        try await rig.start()
        let all = [true, true, true, true, true, false, false]
        for blocked in 0..<7 {
            var conditions = all; conditions[blocked].toggle()
            await rig.watch.askIfDue {
                calendarAskDue(setupComplete: conditions[0], welcomed: conditions[1], audioAnswered: conditions[2], homeShown: conditions[3],
                               idle: conditions[4], checkLaunch: conditions[5], dialogOpen: conditions[6])
            }
            #expect(rig.source.asks == 0, "condition \(blocked)")
        }
        await rig.watch.askIfDue {
            calendarAskDue(setupComplete: true, welcomed: true, audioAnswered: true, homeShown: true, idle: true, checkLaunch: false, dialogOpen: false)
        }
        #expect(rig.source.asks == 1 && rig.watch.allowed)
        try await waitUntil { rig.published == 1 }
        // A second Home appearance asks nothing, also once macOS's answer was taken back in System Settings.
        rig.source.set(permission: .notAsked)
        await rig.watch.askIfDue { true }
        #expect(rig.source.asks == 1)
    }

    // spec: calendar R9: a dialog that leaves macOS with no answer can be asked again from Settings; Home asks by itself once
    @Test(.timeLimit(.minutes(1))) func aDialogThatLeavesMacOSNotAskedCanBeAskedAgainFromSettings() async throws {
        let rig = try CalendarRig(permission: .notAsked)
        rig.source.set(answer: .notAsked) // macOS could not show its dialog
        try await rig.start()
        await rig.watch.askIfDue { true }
        #expect(rig.source.asks == 1 && rig.watch.permission == .notAsked)
        await rig.watch.askIfDue { true }
        #expect(rig.source.asks == 1, "Home asks by itself once a launch")
        await rig.watch.askNow(); await rig.watch.askNow()
        #expect(rig.source.asks == 3, "Show my meetings asks again while macOS has no answer")
        rig.source.set(answer: .allowed)
        await rig.watch.askNow()
        #expect(rig.source.asks == 4 && rig.watch.allowed)
        await rig.watch.askNow()
        #expect(rig.source.asks == 4, "answered: nothing left to ask")
    }

    // spec: calendar R9: every form of check launch gets the stand-in, and only a plain launch makes the real calendar
    @Test func everyCheckLaunchGetsTheFakeCalendarAndNeverMakesTheRealOne() {
        var made = 0
        for launch in [["Delia", "-DeliaCheckData", "/tmp/x"], ["Delia", "-DeliaRunCheck", "/tmp/r"], ["Delia", "-DeliaUICheck", "/tmp/u"],
                       ["Delia", "-DeliaInstanceCheck", "YES"], ["Delia", "-DeliaAnything"]] {
            #expect(calendarSource(launch: launch) { made += 1; return FakeCalendarSource() } is FakeCalendarSource)
        }
        #expect(made == 0)
        _ = calendarSource(launch: ["Delia"]) { made += 1; return FakeCalendarSource() }
        _ = calendarSource(launch: ["Delia", "-NSDocumentRevisionsDebugMode", "YES"]) { made += 1; return FakeCalendarSource() }
        #expect(made == 2)
    }

    // MARK: The heads-up (R12)

    // spec: calendar R12 R3: a meeting about to start gets its heads-up once a launch: dismissed, a read, and macOS's
    // permission taken back and given again give it no second one
    @Test(.timeLimit(.minutes(1))) func eachMeetingGetsItsHeadsUpOnceALaunch() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarMinute, end: now + 30 * calendarMinute)])
        try await rig.start()
        let offered = try #require(rig.watch.headsUp)
        #expect(offered.title == "Sync" && offered.startMs == now + calendarMinute && offered.events == ["a:\(now + calendarMinute)"])
        rig.watch.dismiss(offered)
        #expect(rig.watch.headsUp == nil)
        rig.source.change()
        try await waitUntil { rig.published == 2 }
        rig.source.set(permission: .refused); rig.notices.post(.becameActive)
        try await waitUntil { !rig.watch.allowed }
        rig.source.set(permission: .allowed); rig.notices.post(.becameActive)
        try await waitUntil { rig.published == 3 }
        #expect(rig.watch.headsUp == nil && rig.given == 1)
    }

    // spec: calendar R12: two meetings due together come as one heads-up naming both, by start, until the first one's start, and
    // both are spent
    @Test(.timeLimit(.minutes(1))) func twoDueTogetherComeAsOneHeadsUpNamingBoth() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("b", "Later one", start: now + 90_000, end: now + 30 * calendarMinute),
                                           calendarMeeting("a", "Sooner one", start: now + calendarMinute, end: now + 30 * calendarMinute)])
        try await rig.start()
        let offered = try #require(rig.watch.headsUp)
        #expect(offered.title == "Sooner one, Later one" && offered.events == ["a:\(now + calendarMinute)", "b:\(now + 90_000)"])
        #expect(offered.startMs == now + calendarMinute && rig.watch.wakeAt == nil, "both spent: nothing left to aim at")
        rig.watch.dismiss(offered)
        rig.source.change()
        try await waitUntil { rig.published == 2 }
        #expect(rig.watch.headsUp == nil && rig.given == 1)
    }

    // spec: calendar R12: a meeting coming due while an earlier one's heads-up shows gives a new heads-up naming both, as the
    // earlier one is still to start
    @Test(.timeLimit(.minutes(1))) func aLaterHeadsUpNamesTheEarlierMeetingsStillToStart() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Design review", start: now + 3 * calendarMinute, end: now + calendarHour),
                                           calendarMeeting("c", "Standup", start: now + 4 * calendarMinute, end: now + calendarHour)])
        try await rig.start()
        #expect(rig.watch.wakeAt == now + calendarMinute)
        try await rig.fire()
        let first = try #require(rig.watch.headsUp)
        #expect(first.title == "Design review" && rig.watch.wakeAt == now + 2 * calendarMinute)
        try await rig.fire()
        let both = try #require(rig.watch.headsUp)
        #expect(both.title == "Design review, Standup" && both.id != first.id && both.startMs == now + 3 * calendarMinute && rig.given == 2)
    }

    // spec: calendar R12: a meeting of a heads-up naming several deleted while it shows: the heads-up names the others, and its
    // Record records the one left
    @Test(.timeLimit(.minutes(1))) func aMeetingOfSeveralGoneLeavesTheOthersInTheHeadsUp() async throws {
        let now = calendarDay + 9 * calendarHour
        let a = calendarMeeting("a", "Design review", start: now + calendarMinute, end: now + calendarHour)
        let rig = try CalendarRig(events: [a, calendarMeeting("b", "Client call", start: now + calendarMinute, end: now + calendarHour)])
        var recorded: [String] = []
        rig.watch.recordMeeting = { recorded.append($0) }
        try await rig.start()
        let shown = try #require(rig.watch.headsUp)
        #expect(shown.title == "Design review, Client call")
        rig.source.set(events: [a]); rig.source.change()
        try await waitUntil { rig.published == 2 }
        let left = try #require(rig.watch.headsUp)
        #expect(left.title == "Design review" && left.events == ["a:\(now + calendarMinute)"] && left.id == shown.id && left.startMs == shown.startMs)
        rig.watch.record(left)
        #expect(recorded == ["a:\(now + calendarMinute)"] && rig.watch.headsUp == nil)
    }

    // spec: calendar R12: a heads-up naming several: its button is Open Delia, which takes it away and opens the window on Home,
    // where each has its Record, and records nothing
    @Test(.timeLimit(.minutes(1))) func openDeliaOnAHeadsUpOfSeveralOpensHomeAndRecordsNothing() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Design review", start: now + calendarMinute, end: now + calendarHour),
                                           calendarMeeting("b", "Client call", start: now + calendarMinute, end: now + calendarHour)])
        var recorded: [String] = [], opened = 0
        rig.watch.recordMeeting = { recorded.append($0) }
        rig.watch.openHome = { opened += 1 }
        let island = try rig.island()
        defer { island.hide() }
        try await rig.start()
        try await waitUntil { island.prompt?.kind == .meeting }
        #expect(island.prompt?.text == S.calendarHeadsUp("Design review, Client call"))
        island.answerPrompt(record: true)
        #expect(opened == 1 && recorded.isEmpty && rig.watch.headsUp == nil && island.prompt == nil)
    }

    // spec: calendar R12: a button acts on the offer it was drawn with: Open Delia, drawn for A and B, pressed once B is gone and
    // the offer names A alone, records nothing; A's own Record, drawn for the offer now shown, records A
    @Test(.timeLimit(.minutes(1))) func aButtonDrawnForAnOfferSinceChangedRecordsNothing() async throws {
        let now = calendarDay + 9 * calendarHour
        let a = calendarMeeting("a", "Design review", start: now + calendarMinute, end: now + calendarHour)
        let rig = try CalendarRig(events: [a, calendarMeeting("b", "Client call", start: now + calendarMinute, end: now + calendarHour)])
        var recorded: [String] = []
        rig.watch.recordMeeting = { recorded.append($0) }
        let island = try rig.island()
        defer { island.hide() }
        try await rig.start()
        try await waitUntil { island.prompt?.kind == .meeting }
        let drawn = try #require(island.prompt) // Open Delia
        rig.source.set(events: [a]); rig.source.change()
        try await waitUntil { rig.published == 2 && island.prompt != drawn }
        island.answerPrompt(record: true, shown: drawn)
        #expect(recorded.isEmpty && island.prompt != nil, "the old Open Delia records nothing")
        let current = try #require(island.prompt)
        island.answerPrompt(record: true, shown: current)
        #expect(recorded == ["a:\(now + calendarMinute)"] && island.prompt == nil)
    }

    // spec: calendar R12: a heads-up of several whose first meeting is deleted is timed to the next one's start
    @Test(.timeLimit(.minutes(1))) func aHeadsUpOfSeveralWhoseFirstWentEndsAtTheNextStart() async throws {
        let now = calendarDay + 9 * calendarHour
        let b = calendarMeeting("b", "Client call", start: now + 2 * calendarMinute, end: now + calendarHour)
        let rig = try CalendarRig(events: [calendarMeeting("a", "Design review", start: now + calendarMinute, end: now + calendarHour), b])
        try await rig.start()
        let shown = try #require(rig.watch.headsUp)
        #expect(shown.title == "Design review, Client call" && shown.startMs == now + calendarMinute)
        rig.source.set(events: [b]); rig.source.change()
        try await waitUntil { rig.published == 2 }
        let left = try #require(rig.watch.headsUp)
        #expect(left.title == "Client call" && left.id == shown.id && left.startMs == now + 2 * calendarMinute)
    }

    // spec: calendar R12: the app's Open Delia of a heads-up naming several shows the window on Home, whatever page it showed
    @Test(.timeLimit(.minutes(1))) func openDeliaOfSeveralShowsHome() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), start = calendarDay + 9 * calendarHour
        runtime.library.selection = .page(.notes)
        runtime.calendar.record(MeetingHeadsUp(events: ["a:\(start)", "b:\(start)"], title: "Design review, Client call", startMs: start, id: 1))
        #expect(runtime.library.selection == .page(.home))
    }

    // spec: calendar R12: while something records or starts at the heads-up's moment, the meeting is spent and nothing shows,
    // also once the recording is over
    @Test(.timeLimit(.minutes(1))) func whileSomethingRecordsTheMeetingIsSpentAndNothingShows() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarMinute, end: now + 30 * calendarMinute)])
        rig.watch.busy = { true }
        try await rig.start()
        #expect(rig.watch.headsUp == nil && rig.spent == 1 && rig.watch.wakeAt == nil)
        rig.watch.busy = { false }
        rig.source.change()
        try await waitUntil { rig.published == 2 }
        #expect(rig.watch.headsUp == nil && rig.given == 0)
    }

    // spec: calendar R12 R3: a meeting under way gets none, and no heads-up is aimed at for it
    // It cannot fail first: R3's rule, `CalendarRules.headsUp`, replayed by the fixtures since Stage 1, already gives none.
    @Test(.timeLimit(.minutes(1))) func aMeetingUnderWayGetsNone() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Under way", start: now - 5 * calendarMinute, end: now + 30 * calendarMinute)])
        try await rig.start()
        #expect(rig.watch.headsUp == nil && rig.given == 0 && rig.watch.wakeAt == nil)
    }

    // spec: calendar R12: a meeting moved to another time is another id, so it gets its heads-up at its new time
    @Test(.timeLimit(.minutes(1))) func aMeetingMovedGetsOneAtItsNewTime() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarMinute, end: now + 30 * calendarMinute)])
        try await rig.start()
        rig.watch.dismiss(try #require(rig.watch.headsUp))
        rig.source.set(events: [calendarMeeting("a", "Sync", start: now + 30 * calendarMinute, end: now + calendarHour)])
        rig.source.change()
        try await waitUntil { rig.published == 2 }
        #expect(rig.watch.headsUp == nil && rig.watch.wakeAt == now + 28 * calendarMinute)
        try await rig.fire()
        #expect(rig.watch.headsUp?.startMs == now + 30 * calendarMinute && rig.given == 2)
    }

    // spec: calendar R12: a heads-up whose moment passed while the Mac slept is given by the wake's read only while its meeting
    // has not started
    @Test(.timeLimit(.minutes(1))) func aHeadsUpWhoseMomentPassedWhileTheMacSleptIsGivenOnlyBeforeItsStart() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + 10 * calendarMinute, end: now + 30 * calendarMinute),
                                           calendarMeeting("b", "Review", start: now + 20 * calendarMinute, end: now + 40 * calendarMinute)])
        try await rig.start()
        #expect(rig.watch.wakeAt == now + 8 * calendarMinute)
        rig.at(now + 9 * calendarMinute) // asleep through 9:08, awake at 9:09
        rig.notices.post(.woke)
        try await waitUntil { rig.published == 2 }
        #expect(rig.watch.headsUp?.title == "Sync" && rig.watch.wakeAt == now + 18 * calendarMinute)
        rig.at(now + 21 * calendarMinute) // asleep through "Review"'s heads-up and its start
        rig.notices.post(.woke)
        try await waitUntil { rig.published == 3 }
        #expect(rig.watch.headsUp == nil && rig.given == 1 && rig.watch.wakeAt == nil)
    }

    // spec: calendar R12: a meeting deleted while its heads-up shows: the offer goes at the read, and the island's prompt with it
    @Test(.timeLimit(.minutes(1))) func aHeadsUpWhoseMeetingIsGoneGoesAway() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarMinute, end: now + 30 * calendarMinute)])
        let island = try rig.island()
        defer { island.hide() }
        try await rig.start()
        try await waitUntil { island.prompt?.kind == .meeting }
        rig.source.set(events: [])
        rig.source.change()
        try await waitUntil { rig.published == 2 }
        #expect(rig.watch.headsUp == nil)
        try await waitUntil { island.prompt == nil }
    }

    // spec: calendar R12: a meeting moved while its heads-up shows under the pointer: the offer goes at once, hovered or not,
    // and a title read again only updates the one shown
    @Test(.timeLimit(.minutes(1))) func aHeadsUpWhoseMeetingMovedGoesAwayAlsoWhileHovered() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarMinute, end: now + 30 * calendarMinute)])
        let island = try rig.island()
        defer { island.hide() }
        try await rig.start()
        try await waitUntil { island.prompt?.kind == .meeting }
        island.pointerInside(true)
        rig.source.set(events: [calendarMeeting("a", "Sync in room 4", start: now + calendarMinute, end: now + 30 * calendarMinute)])
        rig.source.change()
        try await waitUntil { island.prompt?.text == S.calendarHeadsUp("Sync in room 4") }
        #expect(rig.watch.headsUp?.id == 1 && rig.given == 1)
        rig.source.set(events: [calendarMeeting("a", "Sync in room 4", start: now + 15 * calendarMinute, end: now + 45 * calendarMinute)])
        rig.source.change()
        try await waitUntil { rig.published == 3 }
        #expect(rig.watch.headsUp == nil)
        try await waitUntil { island.prompt == nil }
    }

    // spec: calendar R12: the Mac asleep past a shown heads-up's start: the offer goes at the wake, before its read lands
    @Test(.timeLimit(.minutes(1))) func aHeadsUpShownWhenTheMacSleptPastItsStartIsGoneOnWake() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarMinute, end: now + 30 * calendarMinute)])
        try await rig.start()
        #expect(rig.watch.headsUp != nil)
        rig.source.hold()
        rig.at(now + 5 * calendarMinute)
        rig.notices.post(.woke)
        try await waitUntil { rig.source.heldReads == 1 }
        #expect(rig.watch.headsUp == nil, "before the wake's read lands")
        rig.source.release()
        try await waitUntil { rig.published == 2 }
    }

    // spec: calendar R12 R9: the calendar refused while a heads-up shows: the offer goes with the events
    @Test(.timeLimit(.minutes(1))) func aHeadsUpGoesWhenTheCalendarIsRefused() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarMinute, end: now + 30 * calendarMinute)])
        try await rig.start()
        #expect(rig.watch.headsUp != nil)
        rig.source.set(permission: .refused); rig.notices.post(.becameActive)
        try await waitUntil { !rig.watch.allowed }
        #expect(rig.watch.headsUp == nil)
    }

    // spec: calendar R12 R10: the heads-up's Record records that meeting, once, and its offer goes
    @Test(.timeLimit(.minutes(1))) func recordOnTheHeadsUpRecordsThatMeeting() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarMinute, end: now + 30 * calendarMinute),
                                           calendarMeeting("b", "Other", start: now + 5 * calendarMinute, end: now + 30 * calendarMinute)])
        var recorded: [String] = []
        rig.watch.recordMeeting = { recorded.append($0) }
        let island = try rig.island()
        defer { island.hide() }
        try await rig.start()
        try await waitUntil { island.prompt?.kind == .meeting }
        island.answerPrompt(record: true)
        #expect(recorded == ["a:\(now + calendarMinute)"] && rig.watch.headsUp == nil && island.prompt == nil)
        island.answerPrompt(record: true)
        #expect(recorded.count == 1)
    }

    // spec: calendar R12 R10: Record on a heads-up whose meeting was deleted before the island heard: the click records, and the
    // meeting it names is no longer among the last read's, so the recording takes none
    @Test(.timeLimit(.minutes(1))) func recordOnAHeadsUpWhoseMeetingJustWentRecordsAsWithNone() async throws {
        let now = calendarDay + 9 * calendarHour, lead = Int64(try shippedCalendarConfig().leadMinutes) * calendarMinute
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarMinute, end: now + 30 * calendarMinute)])
        var taken: [CalendarEvent?] = []
        rig.watch.recordMeeting = { taken.append(CalendarRules.taken(rig.watch.events, named: $0, nowMs: rig.clock, leadMs: lead)) } // as `takeEvent`
        let held = HeldChanges(), island = try rig.island(held: held)
        defer { island.hide() }
        try await rig.start()
        held.release()
        #expect(island.prompt?.kind == .meeting)
        rig.source.set(events: [])
        rig.source.change()
        try await waitUntil { rig.published == 2 }
        #expect(rig.watch.headsUp == nil && island.prompt?.kind == .meeting, "the island has not heard yet")
        island.answerPrompt(record: true)
        #expect(taken.count == 1 && taken.first! == nil && island.prompt == nil)
        held.release()
        #expect(island.prompt == nil)
    }

    // spec: calendar R9 R12: the log gets counts and fixed codes, never a title, a name or an agenda, also for a heads-up given
    // and one spent while something records
    @Test(.timeLimit(.minutes(1))) func theLogHoldsCountsAndCodesOnly() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Quarterly numbers", start: now + calendarHour, end: now + 2 * calendarHour, link: true,
                                                           people: ["Ana Ruiz", "Bob Lee"], notes: "Budget for Lisbon"),
                                           calendarMeeting("b", "Hiring sync", start: now + calendarMinute, end: now + 30 * calendarMinute, people: ["Cleo Diaz"])])
        try await rig.start()
        #expect(rig.lines.contains("calendar-heads-up") && rig.watch.headsUp?.title == "Hiring sync")
        rig.watch.busy = { true }
        try await rig.fire() // "Quarterly numbers"' heads-up, while something records
        #expect(rig.lines.contains("calendar-heads-up-spent"))
        rig.source.failNextRead()
        rig.source.change()
        try await waitUntil { rig.failures == 1 }
        #expect(rig.lines.contains("calendar-read 2") && rig.watch.events.isEmpty)
        for text in ["Quarterly", "numbers", "Hiring", "Ana", "Ruiz", "Bob", "Lee", "Cleo", "Diaz", "Budget", "Lisbon", "example.com", "zoom"] {
            #expect(!rig.lines.contains { $0.contains(text) }, "\(text)")
        }
    }
}

/// The Meetings page's reads and its days (calendar R16).
@MainActor @Suite(.serialized) struct MeetingsPageReadTests {
    // spec: calendar R16: the page reads only while it shows with the window on screen: one read of its days, from `pastDays`
    // before today to `aheadDays` after it, as the shipped config gives them, when it shows and each time the window comes back,
    // none while it is hidden; its meetings are Home's kind, so declined, all-day and another person's stay off, and only those
    // that start within its days are listed. Hidden, its meetings go
    @Test(.timeLimit(.minutes(1))) func thePageReadsItsDaysOnlyWhenItShows() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let shipped = try JSONDecoder().decode(CalendarMacConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/calendar-mac.json")))
        #expect(shipped.pastDays == 30 && shipped.aheadDays == 7)
        let now = calendarDay + 9 * calendarHour, day: Int64 = 86_400_000
        let range = meetingsPageRange(nowMs: now, pastDays: shipped.pastDays, aheadDays: shipped.aheadDays)
        let me = RawAttendee(name: "Me", address: "mailto:me@example.com", isUser: true, isRoom: false, declined: true)
        let rig = try CalendarRig(events: [
            calendarMeeting("edge", "Across the first midnight", start: range.fromMs - 30 * calendarMinute, end: range.fromMs + 30 * calendarMinute),
            calendarMeeting("past", "Retro", start: now - 10 * day, end: now - 10 * day + calendarHour, people: ["Ana Ruiz"]),
            calendarMeeting("coming", "Planning", start: now + 3 * day, end: now + 3 * day + calendarHour),
            calendarMeeting("old", "Long ago", start: now - 40 * day, end: now - 40 * day + calendarHour),
            calendarMeeting("later", "Far ahead", start: now + 9 * day, end: now + 9 * day + calendarHour),
            calendarMeeting("holiday", "Holiday", start: now - day, end: now, allDay: true),
            calendarMeeting("theirs", "Their one to one", start: now - day, end: now - day + calendarHour, people: ["Bob Lee"], mine: false),
            RawEvent(identifier: "declined", title: "Declined review", startMs: now - 2 * day, endMs: now - 2 * day + calendarHour, allDay: false,
                     cancelled: false, url: nil, location: nil, notes: nil, organizer: nil, attendees: [me]),
        ])
        try await rig.start()
        func pageReads() -> Int { rig.source.reads.filter { $0.fromMs == range.fromMs && $0.toMs == range.toMs }.count }
        rig.watch.pageShown = true // the window is not on screen
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.source.reads.count == 1 && rig.watch.pageMs == 0)
        rig.watch.windowOnScreen = true
        try await waitUntil { rig.watch.pageMs == now }
        #expect(rig.source.reads.count == 2 && pageReads() == 1)
        #expect(rig.watch.pageEvents.map(\.title) == ["Retro", "Planning"] && rig.watch.pageDays.map(\.ids).count == 2)
        rig.watch.windowOnScreen = false; rig.watch.windowOnScreen = true // the window comes back
        try await waitUntil { pageReads() == 2 }
        rig.watch.pageShown = false
        #expect(rig.watch.pageEvents.isEmpty && rig.watch.pageDays.isEmpty && rig.watch.pageMs == 0)
        rig.watch.windowOnScreen = false; rig.watch.windowOnScreen = true
        rig.source.change() // Home's own read, as the calendar changed
        try await waitUntil { rig.published == 2 }
        #expect(pageReads() == 2 && rig.source.reads.count == 4)
        #expect(!rig.lines.contains { $0.contains("Retro") || $0.contains("Planning") })
    }

    // spec: calendar R16: the page's days are whole local days, however long: from the start of the day `pastDays` before
    // today to the end of the day `aheadDays` after it, also across a change of the clocks
    @Test func thePagesDaysAreWholeLocalDays() throws {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
        let day: Int64 = 86_400_000, range = meetingsPageRange(nowMs: calendarDay + 9 * calendarHour, pastDays: 30, aheadDays: 7, calendar: utc)
        #expect(range.fromMs == calendarDay - 30 * day && range.toMs == calendarDay + 8 * day)
        var madrid = Calendar(identifier: .gregorian); madrid.timeZone = try #require(TimeZone(identifier: "Europe/Madrid"))
        // 1 November 2026 at noon, after summer time ended on 25 October, and 25 March 2026, before it starts on the 29th.
        let autumn = meetingsPageRange(nowMs: 1_793_530_800_000, pastDays: 30, aheadDays: 7, calendar: madrid)
        #expect(autumn.fromMs == 1_790_892_000_000 && autumn.toMs == 1_794_178_800_000)
        let spring = meetingsPageRange(nowMs: 1_774_436_400_000, pastDays: 30, aheadDays: 7, calendar: madrid)
        #expect(spring.fromMs == 1_771_801_200_000 && spring.toMs == 1_775_080_800_000)
    }

    // spec: calendar R16: the page's days latest first, each under the day it starts on in the Mac's zone, so the coming days
    // come first, then today, then the past, and each day's meetings earliest first; the days' headers are the Notes list's
    // (note R7, R21). The page opens at today, else at the nearest day before it, else at the nearest coming day
    @Test func thePagesDaysAreLatestFirstAndEachDaysMeetingsEarliestFirst() throws {
        let day: Int64 = 86_400_000, hour = calendarHour
        let read = [meetingEvent("a", "Ten days ago", start: calendarDay - 10 * day + 9 * hour, end: calendarDay - 10 * day + 10 * hour),
                    meetingEvent("b", "Yesterday early", start: calendarDay - day + 8 * hour, end: calendarDay - day + 9 * hour),
                    meetingEvent("c", "Yesterday late", start: calendarDay - day + 20 * hour, end: calendarDay - day + 21 * hour),
                    meetingEvent("d", "This morning", start: calendarDay + 8 * hour, end: calendarDay + 9 * hour),
                    meetingEvent("e", "This afternoon", start: calendarDay + 15 * hour, end: calendarDay + 16 * hour),
                    meetingEvent("f", "In three days", start: calendarDay + 3 * day + 9 * hour, end: calendarDay + 3 * day + 10 * hour)]
        let days = meetingDays(read, zone: .gmt)
        #expect(days.map(\.ids) == [["f"], ["d", "e"], ["b", "c"], ["a"]])
        var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
        let headers = days.map { dayHeader($0.day, now: Date(timeIntervalSince1970: Double(calendarDay + 9 * hour) / 1000), calendar: utc,
                                           locale: Locale(identifier: "en_US"), today: "Today", yesterday: "Yesterday") }
        #expect(headers == ["November 11", "Today", "Yesterday", "October 29"])
        #expect(meetingsOpenDay(days, today: "2025-11-08") == days[1].id)
        #expect(meetingsOpenDay(days, today: "2025-11-10") == days[1].id, "no meeting today: the nearest day before it")
        #expect(meetingsOpenDay(Array(days.prefix(1)), today: "2025-11-08") == days[0].id && meetingsOpenDay([], today: "2025-11-08") == nil)
        // 23:00 on 7 November in Los Angeles is 07:00 on the 8th in GMT: the meeting is under the 7th, which the headers, read in
        // the same zone at 01:00 on the 8th there, call Yesterday.
        let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let late = meetingDays([meetingEvent("g", "Late call", start: calendarDay + 7 * hour, end: calendarDay + 8 * hour)], zone: losAngeles)
        var local = Calendar(identifier: .gregorian); local.timeZone = losAngeles
        #expect(late.map(\.day) == ["2025-11-07"])
        #expect(dayHeader(late[0].day, now: Date(timeIntervalSince1970: Double(calendarDay + 9 * hour) / 1000), calendar: local,
                          locale: Locale(identifier: "en_US"), today: "Today", yesterday: "Yesterday") == "Yesterday")
    }

    // spec: calendar R16: the rows follow the watch's own moments, with no read and no timer of the page's: a meeting says Now
    // from its start, as its timer moves Home's list, and once it has ended offers nothing. Record only while Home lists the
    // meeting, under way or today; Brief for every meeting under way or coming
    @Test(.timeLimit(.minutes(1))) func thePagesRowsFollowTheClockWithNoRead() async throws {
        let now = calendarDay + 9 * calendarHour, day: Int64 = 86_400_000
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + calendarHour, end: now + 90 * calendarMinute),
                                           calendarMeeting("b", "Planning", start: now + 2 * day, end: now + 2 * day + calendarHour)])
        rig.watch.windowOnScreen = true
        try await rig.start()
        rig.watch.pageShown = true
        try await waitUntil { rig.watch.pageMs == now }
        let sync = try #require(rig.watch.pageEvents.first { $0.title == "Sync" })
        let plan = try #require(rig.watch.pageEvents.first { $0.title == "Planning" })
        #expect(rig.watch.pageOffer(sync) == MeetingRowOffer(now: false, brief: true, record: true))
        #expect(rig.watch.pageOffer(plan) == MeetingRowOffer(now: false, brief: true, record: false), "Record only today")
        let reads = rig.source.reads.count
        try await rig.fire() // Sync's heads-up
        try await rig.fire() // Sync starts
        #expect(rig.watch.pageOffer(sync) == MeetingRowOffer(now: true, brief: true, record: true))
        try await rig.fire() // and ends
        #expect(rig.watch.pageOffer(sync) == MeetingRowOffer() && rig.watch.pageOffer(plan) == MeetingRowOffer(now: false, brief: true, record: false))
        #expect(rig.source.reads.count == reads)
    }

    // spec: calendar R16: while the page shows on screen it reads again at the calendar's change and when the time zone moves,
    // so a meeting moved since is no longer the page's; hidden, it reads at neither and its meetings go
    @Test(.timeLimit(.minutes(1))) func thePageReadsAgainWhenTheCalendarChangesWhileItShows() async throws {
        let now = calendarDay + 9 * calendarHour, day: Int64 = 86_400_000
        let rig = try CalendarRig(events: [calendarMeeting("a", "Review", start: now + 2 * day, end: now + 2 * day + calendarHour)])
        func pageReads() -> Int { rig.source.reads.filter { $0.fromMs < now - day }.count }
        rig.watch.windowOnScreen = true
        try await rig.start()
        rig.watch.pageShown = true
        try await waitUntil { rig.watch.pageMs == now }
        let old = try #require(rig.watch.pageEvents.first).id
        #expect(rig.watch.meeting(old)?.title == "Review")
        rig.source.set(events: [calendarMeeting("a", "Review", start: now + 2 * day + calendarHour, end: now + 2 * day + 2 * calendarHour)])
        rig.source.change()
        try await waitUntil { pageReads() == 2 && rig.watch.pageEvents.count == 1 && rig.watch.pageEvents[0].id != old }
        let moved = rig.watch.pageEvents[0].id
        #expect(rig.watch.meeting(old) == nil && rig.watch.meeting(moved)?.title == "Review")
        rig.notices.post(.zoneChanged)
        // Landed, not only begun, so the notices below find no read under way to fold into.
        try await waitUntil { pageReads() == 3 && rig.lines.filter { $0.hasPrefix("calendar-page-read ") }.count == 3 }
        rig.watch.pageShown = false
        #expect(rig.watch.pageEvents.isEmpty && rig.watch.meeting(moved) == nil)
        rig.source.change(); rig.notices.post(.zoneChanged)
        try await waitUntil { rig.published == 5 }
        #expect(pageReads() == 3)
    }

    // spec: calendar R16: while the page shows, the watch's one timer is aimed at the starts and ends of today's meetings it lists
    // too, also those past Home's `maxEvents`, so the last of them says Now and ends with no read; hidden, at none of them
    @Test(.timeLimit(.minutes(1))) func theClockCoversEveryMeetingOfTodayThePageLists() async throws {
        let now = calendarDay + 9 * calendarHour, config = try shippedCalendarConfig()
        let crowd = (0..<config.maxEvents).map { calendarMeeting("m\($0)", "Meeting \($0)", start: now + calendarHour, end: now + 90 * calendarMinute) }
        let rig = try CalendarRig(events: crowd + [calendarMeeting("last", "Last", start: now + 2 * calendarHour, end: now + 150 * calendarMinute)])
        rig.watch.windowOnScreen = true
        try await rig.start()
        #expect(rig.watch.events.count == config.maxEvents && !rig.watch.events.contains { $0.title == "Last" }, "Home keeps the first maxEvents")
        rig.watch.pageShown = true
        try await waitUntil { rig.watch.pageMs == now }
        let last = try #require(rig.watch.pageEvents.first { $0.title == "Last" })
        try await rig.fire() // the crowd's heads-up
        try await rig.fire() // the crowd starts
        try await rig.fire() // and ends
        #expect(rig.watch.wakeAt == now + 2 * calendarHour)
        rig.watch.pageShown = false
        #expect(rig.watch.wakeAt == nil)
        rig.watch.pageShown = true
        try await waitUntil { rig.watch.pageMs == now + 90 * calendarMinute && rig.watch.wakeAt == now + 2 * calendarHour }
        let reads = rig.source.reads.count
        try await rig.fire() // Last starts
        #expect(rig.watch.pageOffer(last).now && rig.watch.wakeAt == now + 150 * calendarMinute)
        try await rig.fire() // and ends
        #expect(rig.watch.pageOffer(last) == MeetingRowOffer() && rig.watch.wakeAt == nil && rig.source.reads.count == reads)
    }

    // spec: calendar R16: the page's rows read the moment its read lands, not when it began: a meeting that ended during a slow
    // read neither says Now nor offers anything
    @Test(.timeLimit(.minutes(1))) func aMeetingThatEndedDuringThePagesReadOffersNothing() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: now + 30 * calendarMinute, end: now + 60 * calendarMinute)])
        rig.watch.windowOnScreen = true
        try await rig.start()
        rig.source.hold()
        rig.watch.pageShown = true
        try await waitUntil { rig.source.heldReads == 1 }
        rig.at(now + 90 * calendarMinute) // the read spans the meeting's end, and no timer has fired
        rig.source.release()
        try await waitUntil { rig.watch.pageMs != 0 }
        let sync = try #require(rig.watch.pageEvents.first)
        #expect(rig.watch.pageMs == now + 90 * calendarMinute && rig.watch.pageOffer(sync) == MeetingRowOffer())
    }

    // spec: calendar R16: every meeting of the days is listed, also past `maxEvents`
    @Test(.timeLimit(.minutes(1))) func everyMeetingOfTheDaysIsListedPastMaxEvents() async throws {
        let now = calendarDay + 9 * calendarHour, config = try shippedCalendarConfig()
        let past = (1...60).map { calendarMeeting("m\($0)", "Meeting \($0)", start: now - Int64($0) * 12 * calendarHour, end: now - Int64($0) * 12 * calendarHour + calendarHour) }
        let rig = try CalendarRig(events: past)
        rig.watch.windowOnScreen = true
        try await rig.start()
        rig.watch.pageShown = true
        try await waitUntil { rig.watch.pageMs == now }
        #expect(config.maxEvents < 60 && rig.watch.pageEvents.count == 60)
    }

    // spec: calendar R16: a read that fails says so, never that there are no meetings; the next one lists them again
    @Test(.timeLimit(.minutes(1))) func aFailedReadOfThePageSaysSo() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Retro", start: now - 86_400_000, end: now - 86_400_000 + calendarHour)])
        rig.watch.windowOnScreen = true
        try await rig.start()
        rig.source.failNextRead()
        rig.watch.pageShown = true
        try await waitUntil { rig.watch.pageMs == now }
        #expect(rig.watch.pageFailed && rig.watch.pageEvents.isEmpty)
        rig.source.change()
        try await waitUntil { !rig.watch.pageFailed && rig.watch.pageEvents.count == 1 }
    }

    // spec: calendar R16: a month shown reads its own days, and the list its own again; the days shown before go at once, and a
    // read of another month that ends late is dropped
    @Test(.timeLimit(.minutes(1))) func aMonthReadsItsOwnDays() async throws {
        let now = calendarDay + 9 * calendarHour, day: Int64 = 86_400_000
        let rig = try CalendarRig(events: [calendarMeeting("near", "Retro", start: now - day, end: now - day + calendarHour),
                                           calendarMeeting("far", "Long ago", start: now - 62 * day, end: now - 62 * day + calendarHour)])
        rig.watch.windowOnScreen = true; rig.watch.pageShown = true
        try await rig.start()
        try await waitUntil { rig.watch.pageEvents.map(\.title) == ["Retro"] }
        let far = try #require(MeetingMonth(day: localDay(Date(timeIntervalSince1970: Double(now - 62 * day) / 1000))))
        rig.watch.pageMonth = far
        #expect(rig.watch.pageEvents.isEmpty && rig.watch.pageDays.isEmpty && rig.watch.pageMs == 0)
        try await waitUntil { rig.watch.pageEvents.map(\.title) == ["Long ago"] }
        #expect(rig.source.reads.last.map { [$0.fromMs, $0.toMs] } == [far.range().fromMs, far.range().toMs])
        // The next month's read is held while the page goes back to the list, whose own read follows it.
        rig.source.hold()
        rig.watch.pageMonth = far.stepped(1)
        try await waitUntil { rig.source.heldReads == 1 }
        rig.watch.pageMonth = nil
        rig.source.release()
        try await waitUntil { rig.watch.pageEvents.map(\.title) == ["Retro"] }
        #expect(rig.watch.pageMs == now && !rig.watch.pageFailed)
    }

    // spec: calendar R11: Home knows a read still going from one that failed and one that found nothing
    @Test(.timeLimit(.minutes(1))) func homeKnowsAReadThatFailedFromOneThatFoundNothing() async throws {
        let rig = try CalendarRig()
        rig.source.hold()
        rig.watch.start()
        try await waitUntil { rig.source.heldReads == 1 }
        #expect(rig.watch.homeRead == .reading)
        rig.source.release()
        try await waitUntil { rig.watch.homeRead == .done }
        rig.source.failNextRead(); rig.source.change()
        try await waitUntil { rig.watch.homeRead == .failed }
        rig.source.change()
        try await waitUntil { rig.watch.homeRead == .done }
    }
}

/// A meeting as the calendar's last read holds it.
func meetingEvent(_ id: String, _ title: String, start: Int64, end: Int64, conference: Bool = false, attendees: [String] = [],
                  agenda: String = "") -> CalendarEvent {
    CalendarEvent(id: id, title: title, startMs: start, endMs: end, conference: conference, attendees: attendees, agenda: agenda)
}
/// The test runtime's calendar allowed, with `events` read.
@MainActor func allowCalendar(_ runtime: AppRuntime, _ events: [RawEvent]) async throws {
    runtime.calendarSource.set(permission: .allowed); runtime.calendarSource.set(events: events)
    runtime.calendar.start()
    try await waitUntil { runtime.calendar.allowed && runtime.calendar.listedMs != 0 } // a read was published
}
