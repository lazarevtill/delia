// The calendar's watch (docs/specs/calendar.md R9, R11, R12, the Mac's lines), over the fake calendar, notifications the test
// posts and a clock it steps: what it reads and when, its one timer, what macOS allowing or refusing it changes, the one
// dialog, the check launch's stand-in and the log. Nothing reads the real calendar or asks macOS.
import DeliaCore
import Foundation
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
        watch = CalendarWatch(source: source, config: try shippedCalendarConfig(), mac: CalendarMacConfig(settingsUrl: "x-apple.systempreferences:", agendaChars: 500, titleChars: 200),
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
        rig.watch.meetings = { raw, config, mac in onMain.value.append(Thread.isMainThread); return made(raw, config, mac) }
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

    // spec: calendar R9 R11: in this stage nothing gives a heads-up, so with the window closed a meeting ahead arms nothing;
    // on screen, the timer serves only Home's next start or end
    @Test(.timeLimit(.minutes(1))) func noHeadsUpMomentIsArmedInThisStage() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Soon", start: now + 30 * calendarMinute, end: now + calendarHour)])
        try await rig.start()
        #expect(rig.watch.wakeAt == nil && rig.sleeper.started == 0)
        rig.watch.windowOnScreen = true
        #expect(rig.watch.wakeAt == now + 30 * calendarMinute)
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

    // spec: calendar R9: a read at midnight reaches past the next one by the larger of the lead and the heads-up, so a meeting
    // at 00:01 tomorrow is read in time, with no notification since
    @Test(.timeLimit(.minutes(1))) func aReadAtMidnightReachesPastTheNextOne() async throws {
        let tomorrow = calendarDay + 86_400_000
        let rig = try CalendarRig(events: [calendarMeeting("late", "Early call", start: tomorrow + calendarMinute, end: tomorrow + 30 * calendarMinute),
                                           calendarMeeting("far", "Too far", start: tomorrow + 2 * calendarHour, end: tomorrow + 3 * calendarHour)])
        rig.at(calendarDay)
        try await rig.start()
        let read = try #require(rig.source.reads.first)
        #expect(read.fromMs == calendarDay && read.toMs == tomorrow + 10 * calendarMinute)
        #expect(rig.watch.events.map(\.title) == ["Early call"] && rig.watch.wakeAt == nil)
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
        #expect(rig.watch.today.map(\.title) == ["Sync"] && rig.watch.wakeAt == nil)
        rig.at(now + 50 * calendarMinute) // over, with nothing aimed at it while the window was closed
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

    // spec: calendar R9: refused while Delia stays in the background: the calendar's own change tells, a read under way
    // publishes nothing, and everything goes at once
    @Test(.timeLimit(.minutes(1))) func revokedWithoutDeliaBecomingActiveDropsTheReadClearsEverythingAndDisarms() async throws {
        let rig = try CalendarRig(events: [calendarMeeting("a", "Sync", start: calendarDay + 10 * calendarHour, end: calendarDay + 11 * calendarHour)])
        rig.watch.windowOnScreen = true
        try await rig.start()
        #expect(rig.watch.wakeAt != nil)
        rig.source.hold()
        rig.notices.post(.dayChanged)
        try await waitUntil { rig.source.heldReads == 1 }
        rig.source.set(permission: .refused)
        rig.source.change()
        try await waitUntil { !rig.watch.allowed }
        rig.source.release()
        try await waitUntil { rig.dropped == 1 && rig.source.listening == 0 && rig.notices.followed == [.becameActive] }
        #expect(rig.published == 1 && rig.watch.events.isEmpty && !rig.watch.armed && rig.watch.wakeAt == nil)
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

    // spec: calendar R9: the log gets counts and fixed codes, never a title, a name or an agenda
    @Test(.timeLimit(.minutes(1))) func theLogHoldsCountsAndCodesOnly() async throws {
        let now = calendarDay + 9 * calendarHour
        let rig = try CalendarRig(events: [calendarMeeting("a", "Quarterly numbers", start: now + calendarHour, end: now + 2 * calendarHour, link: true,
                                                           people: ["Ana Ruiz", "Bob Lee"], notes: "Budget for Lisbon")])
        try await rig.start()
        rig.source.failNextRead()
        rig.source.change()
        try await waitUntil { rig.failures == 1 }
        #expect(rig.lines.contains("calendar-read 1") && rig.watch.events.isEmpty)
        for text in ["Quarterly", "numbers", "Ana", "Ruiz", "Bob", "Lee", "Budget", "Lisbon", "example.com", "zoom"] {
            #expect(!rig.lines.contains { $0.contains(text) }, "\(text)")
        }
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
