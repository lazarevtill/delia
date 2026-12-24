// Spec: docs/specs/calendar.md
// The calendar on the Mac (the Mac's R9, R12, R16): macOS Calendar read through one seam, `CalendarSource`, its events kept in
// memory only. While macOS allows it, the calendar's change, the day changing, a wake and the clock or the time zone moving
// each read it again, Delia becoming active looks at the permission again, and one one-shot timer is aimed at the next
// heads-up still to give or, while the window is on screen, at the next start or end of a meeting Home lists. The Meetings
// page's days are read when the page shows on screen, when the window comes back to it and, while it shows, at each of those
// changes; its rows follow Home's moments. Nothing else wakes it, and nothing but the active notification is followed while
// macOS does not allow it.

import AppKit
import DeliaCore
import Foundation
import Observation
import Synchronization

/// `shared/config/calendar-mac.json`: the Calendars pane, how much of a meeting's notes is its agenda, how long its title may
/// be, and how many days before and after today the Meetings page lists (R16). The way to the pane by hand is in the refused
/// sentence's own words.
struct CalendarMacConfig: Decodable {
    let settingsUrl: String
    let agendaChars: Int
    let titleChars: Int
    let pastDays: Int
    let aheadDays: Int
}

/// The calendar meetings about to start, as the island offers them in one heads-up (R12): their ids by start, their titles joined
/// by commas, the first one's start, and the offer's own number, so a title read again updates the offer shown and an answer to
/// an offer gone does nothing.
struct MeetingHeadsUp: Equatable, Sendable { let events: [String]; let title: String; let startMs: Int64; let id: Int }

/// What macOS allows Delia of the calendar: not asked yet, allowed (full access), refused (denied or write-only), which the user
/// can change in System Settings, or restricted, which this Mac's settings decide.
enum CalendarPermission: Equatable, Sendable { case notAsked, allowed, refused, restricted }

/// macOS Calendar, or a stand-in: its permission, its one dialog, the events of a range, and its changes, a stream observed
/// from its making until its iteration ends.
protocol CalendarSource: Sendable {
    func permission() -> CalendarPermission
    func ask() async -> CalendarPermission
    func events(fromMs: Int64, toMs: Int64) async throws -> [RawEvent]
    var changes: AsyncStream<Void> { get }
}

/// The calendar of every check launch and test, as `FakeTextModel` is the model's: events and a permission the test or the UI
/// check sets, the reads it was asked for in order, and reads it holds or fails. Its dialog answers at once, with no window.
final class FakeCalendarSource: CalendarSource {
    private struct Box {
        var permission = CalendarPermission.notAsked
        var answer = CalendarPermission.allowed
        var events: [RawEvent] = []
        var failNext = false
        var held = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var reads: [(fromMs: Int64, toMs: Int64)] = []
        var asks = 0, looks = 0
        var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
    }
    private struct ReadFailed: Error {}
    private let box = Mutex(Box())

    func permission() -> CalendarPermission { box.withLock { $0.looks += 1; return $0.permission } }
    func ask() async -> CalendarPermission {
        box.withLock { box in
            box.asks += 1
            if box.permission == .notAsked { box.permission = box.answer }
            return box.permission
        }
    }
    /// The events overlapping the range, as macOS's own range read gives them; a held read waits until `release`.
    func events(fromMs: Int64, toMs: Int64) async throws -> [RawEvent] {
        let (fail, held) = box.withLock { box in
            box.reads.append((fromMs, toMs))
            defer { box.failNext = false }
            return (box.failNext, box.held)
        }
        if held { await withCheckedContinuation { waiter in box.withLock { $0.waiting.append(waiter) } } }
        if fail { throw ReadFailed() }
        return box.withLock { $0.events }.filter { $0.startMs < toMs && $0.endMs > fromMs }
    }
    var changes: AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in _ = self?.box.withLock { $0.listeners.removeValue(forKey: id) } }
        box.withLock { $0.listeners[id] = continuation }
        return stream
    }

    func set(permission: CalendarPermission) { box.withLock { $0.permission = permission } }
    /// What the dialog answers when macOS was not asked.
    func set(answer: CalendarPermission) { box.withLock { $0.answer = answer } }
    func set(events: [RawEvent]) { box.withLock { $0.events = events } }
    /// The next read throws.
    func failNextRead() { box.withLock { $0.failNext = true } }
    /// The calendar changed, as `EKEventStoreChanged` tells.
    func change() { for listener in box.withLock({ Array($0.listeners.values) }) { listener.yield() } }
    /// Reads wait until `release`.
    func hold() { box.withLock { $0.held = true } }
    func release() {
        let waiting = box.withLock { box in box.held = false; defer { box.waiting = [] }; return box.waiting }
        for waiter in waiting { waiter.resume() }
    }
    /// Each read asked for, in order.
    var reads: [(fromMs: Int64, toMs: Int64)] { box.withLock { $0.reads } }
    /// The reads waiting now.
    var heldReads: Int { box.withLock { $0.waiting.count } }
    /// How many times the permission was looked at.
    var looks: Int { box.withLock { $0.looks } }
    /// How many times the dialog was asked for.
    var asks: Int { box.withLock { $0.asks } }
    /// The changes streams followed now.
    var listening: Int { box.withLock { $0.listeners.count } }
}

/// The system notifications the calendar wakes on (the Mac's R9), each a stream observed from its making until its iteration
/// ends; a test hands out its own.
struct CalendarNotifications {
    enum Kind: CaseIterable, Sendable { case dayChanged, woke, clockChanged, zoneChanged, becameActive }
    let stream: @MainActor (Kind) -> AsyncStream<Void>

    /// macOS's own: the wake on the workspace's centre, the others on the default one.
    @MainActor static func system() -> CalendarNotifications {
        let workspace = NSWorkspace.shared.notificationCenter
        return CalendarNotifications { kind in
            switch kind {
            case .dayChanged: notices(.NSCalendarDayChanged)
            case .woke: notices(NSWorkspace.didWakeNotification, workspace)
            case .clockChanged: notices(.NSSystemClockDidChange)
            case .zoneChanged: notices(.NSSystemTimeZoneDidChange)
            case .becameActive: notices(NSApplication.didBecomeActiveNotification)
            }
        }
    }
}

/// Each posting of `name` on `center`, observed only while the stream is iterated.
func notices(_ name: Notification.Name, _ center: NotificationCenter = .default) -> AsyncStream<Void> {
    AsyncStream { continuation in
        let task = Task { for await _ in center.notifications(named: name) { continuation.yield() }; continuation.finish() }
        continuation.onTermination = { _ in task.cancel() }
    }
}

/// The end of the local day of `ms`, the next local midnight in the Mac's time zone now.
func localDayEnd(_ ms: Int64) -> Int64 {
    let calendar = Calendar.autoupdatingCurrent
    let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(ms) / 1000))
    return Int64((calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)).timeIntervalSince1970 * 1000)
}

/// R16: the Meetings page's days, whole local days in `calendar`'s zone however long: from the start of the day `pastDays`
/// before the day of `nowMs` to the end of the day `aheadDays` after it.
func meetingsPageRange(nowMs: Int64, pastDays: Int, aheadDays: Int, calendar: Calendar = .autoupdatingCurrent) -> (fromMs: Int64, toMs: Int64) {
    let today = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(nowMs) / 1000))
    func start(_ days: Int) -> Int64 { Int64(((calendar.date(byAdding: .day, value: days, to: today) ?? today).timeIntervalSince1970 * 1000).rounded()) }
    return (start(-pastDays), start(aheadDays + 1))
}
/// R16: `meetings`, by start as a read gives them, under the local day each starts on in `zone`, as the Notes list heads its
/// notes (note R7): the latest day first, so the coming days come first, then today, then the past, and each day's meetings
/// earliest first.
func meetingDays(_ meetings: [CalendarEvent], zone: TimeZone = .current) -> [DayGroup] {
    let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = zone
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return groupByDay(meetings.map { ($0.id, formatter.string(from: Date(timeIntervalSince1970: Double($0.startMs) / 1000))) }).reversed()
}

/// R16: what a Meetings page row offers: Now, Brief and Record.
struct MeetingRowOffer: Equatable { var now = false, brief = false, record = false }
/// R16: the day the page opens at, at its top: `today` (`YYYY-MM-DD`), else the nearest day before it, else the nearest coming
/// day, so the coming days sit above it and the past below; none with no day.
func meetingsOpenDay(_ days: [DayGroup], today: String) -> [String]? { (days.first { $0.day <= today } ?? days.last)?.id }

/// R16: whether a listed note is a call that took place: neither a draft nor one still recording.
private func tookPlace(_ note: NoteHeader) -> Bool { !note.isDraft && note.status != .recording && note.endMs != nil }
/// R16: the calls of `notes` that started at `fromMs` or later and that no meeting of `meetings`, by id, has, each as a row of
/// its own with its people, and its note's id: so a call shows without the calendar, and one recorded outside it, or from a
/// meeting moved since.
func ownCalls(_ notes: [NoteHeader], files: [String: MeetingFile], meetings: Set<String>, fromMs: Int64) -> [(row: CalendarEvent, note: String)] {
    notes.compactMap { note in
        guard tookPlace(note), let end = note.endMs, note.startMs >= fromMs, files[note.id]?.event.map({ meetings.contains($0.id) }) != true else { return nil }
        return (CalendarEvent(id: "note/" + note.id, title: note.title, startMs: note.startMs, endMs: end, conference: false,
                              attendees: files[note.id]?.attendees ?? [], agenda: ""), note.id)
    }
}
/// R16: where the page's calls start once Show earlier calls is clicked: `days` whole local days before the newest call older
/// than `fromMs`; nil with none older.
func earlierCalls(_ notes: [NoteHeader], fromMs: Int64, days: Int) -> Int64? {
    notes.filter { tookPlace($0) && $0.startMs < fromMs }.map(\.startMs).max().map { meetingsPageRange(nowMs: $0, pastDays: days, aheadDays: 0).fromMs }
}

/// Ruling 5 of the calendar plan: Home asks macOS for the calendar only once setup is complete and Get started was clicked, the
/// microphone's and the call sound's dialogs are answered, the window is on screen showing Home with no sheet or other dialog
/// open, nothing records or starts, and it is no check launch.
func calendarAskDue(setupComplete: Bool, welcomed: Bool, audioAnswered: Bool, homeShown: Bool, idle: Bool, checkLaunch: Bool,
                    dialogOpen: Bool) -> Bool {
    setupComplete && welcomed && audioAnswered && homeShown && idle && !checkLaunch && !dialogOpen
}

/// R11: how Home's last read of the calendar went, which it says while it lists no meeting; `reading` until the first ends.
enum CalendarRead { case reading, done, failed }

@MainActor @Observable final class CalendarWatch {
    private(set) var permission: CalendarPermission = .notAsked
    /// The last read's meetings, in memory only; none while macOS does not allow the calendar.
    private(set) var events: [CalendarEvent] = []
    var allowed: Bool { permission == .allowed }
    /// Home's meetings (R11) as of `listedMs`, worked out again at each read, each firing of the timer and each return of the
    /// window, so a meeting shows Now once it has started and goes once it has ended, and a heads-up's meetings show also after
    /// midnight.
    private(set) var today: [CalendarEvent] = []
    private(set) var listedMs: Int64 = 0
    private(set) var homeRead = CalendarRead.reading
    /// The Meetings page's meetings (R16): those that start within its days as of its last read, by start, in memory only, and
    /// only while the page shows and macOS allows the calendar.
    private(set) var pageEvents: [CalendarEvent] = []
    /// The same meetings under the days they start on: the latest day first, each day's meetings earliest first.
    private(set) var pageDays: [DayGroup] = []
    /// When the page's last read landed; 0 before one.
    private(set) var pageMs: Int64 = 0
    /// The page's last read failed, so it says the calendar could not be read.
    private(set) var pageFailed = false
    /// The Meetings page shows: it reads its days at once while the window is on screen, again each time the window comes back,
    /// and while it shows at the calendar's change, the day changing, a wake and the clock or the time zone moving; never while
    /// it is hidden and never on a timer. Hidden, its meetings go, so nothing falls back to them (R16).
    var pageShown = false {
        didSet {
            guard pageShown != oldValue else { return }
            if pageShown { readPage() } else { pageAgain = false; pageEvents = []; pageDays = []; pageMs = 0; pageFailed = false; refresh() }
        }
    }
    /// The month the page shows as a calendar (R16), nil while it shows its list. Another month's meetings are not these days',
    /// so they go until its read lands.
    var pageMonth: MeetingMonth? {
        didSet {
            guard pageMonth != oldValue else { return }
            pageEvents = []; pageDays = []; pageMs = 0; pageFailed = false
            if pageShown { refresh(); readPage() }
        }
    }
    /// The moment the page's rows are read against: its last read, or Home's list worked out again, at each read, at each start
    /// or end of a meeting Home or the page lists today while the window is on screen, and when the window comes back (R16), so
    /// it needs no timer of its own.
    var pageClockMs: Int64 { max(listedMs, pageMs) }
    /// R16: what the page's row of `meeting` offers at `pageClockMs`: Now while it is under way, Brief while it is under way or
    /// coming, and Record only while Home lists it (R11), under way or today.
    func pageOffer(_ meeting: CalendarEvent) -> MeetingRowOffer {
        let at = pageClockMs
        return MeetingRowOffer(now: meeting.startMs <= at && at < meeting.endMs, brief: at < meeting.endMs,
                            record: today.contains { $0.id.unicodeScalars.elementsEqual(meeting.id.unicodeScalars) })
    }
    /// Where the one timer is aimed, nil while none is armed.
    private(set) var wakeAt: Int64?
    /// The meeting the island offers as about to start (R12), nil while none: given when its moment comes and nothing records,
    /// ended once its meeting is gone, moved or started, or a recording starts. An app's offer taking the island's prompt leaves
    /// it set, unseen, until then; nothing shows it again.
    private(set) var headsUp: MeetingHeadsUp?
    /// Whether anything of the calendar is armed: an observer but the active notification, or the timer.
    var armed: Bool { timer != nil || !followers.isEmpty }
    /// The main window is on screen: Home's list is worked out again at once, as no timer was aimed at it meanwhile.
    var windowOnScreen = false {
        didSet {
            guard windowOnScreen != oldValue else { return }
            if windowOnScreen { refresh(); readPage() } else { aim(now()) }
        }
    }
    let source: any CalendarSource
    let config: CalendarConfig
    /// The Mac's own values: the Calendars pane and how much of a meeting is kept.
    let mac: CalendarMacConfig
    @ObservationIgnored private let notifications: CalendarNotifications
    @ObservationIgnored private let now: @MainActor () -> Int64
    @ObservationIgnored private let sleep: @Sendable (Int) async throws -> Void
    @ObservationIgnored private let dayEnd: (Int64) -> Int64
    @ObservationIgnored private let log: @MainActor (String) -> Void
    /// What turns a read's events at a moment into meetings; a test wraps it to see where it runs.
    @ObservationIgnored var meetings: @Sendable ([RawEvent], Int64, CalendarConfig, CalendarMacConfig) -> [CalendarEvent] = {
        calendarEvents($0, config: $2, agendaChars: $3.agendaChars, titleChars: $3.titleChars, nowMs: $1)
    }
    /// Records the meeting of this id, as the island's Record does (`connectCalendar`).
    @ObservationIgnored var recordMeeting: @MainActor (String) -> Void = { _ in }
    /// Shows the window on Home, where each meeting has its Record (`connectCalendar`).
    @ObservationIgnored var openHome: @MainActor () -> Void = {}
    /// Whether something records or starts, when a heads-up is due: it is spent and nothing shows (R12).
    @ObservationIgnored var busy: @MainActor () -> Bool = { false }
    /// The meetings warned of this launch, each once (R12), and the heads-ups given, each its own number.
    @ObservationIgnored private var warned: [String] = []
    @ObservationIgnored private var offers = 0
    @ObservationIgnored private var started = false
    /// Home asked by itself this launch; it does so at most once.
    @ObservationIgnored private var homeAsked = false
    /// macOS's dialog shows now.
    @ObservationIgnored private var asking = false
    @ObservationIgnored private var active: Task<Void, Never>?
    @ObservationIgnored private var followers: [Task<Void, Never>] = []
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// Changes told while a read runs make one more read after it, never a queue.
    @ObservationIgnored private var again = false
    /// The Meetings page asked for its read while another ran: it comes after it.
    @ObservationIgnored private var pageAgain = false
    /// Each change of the permission takes the next number, so a read that began before it is dropped.
    @ObservationIgnored private var epoch = 0

    init(source: any CalendarSource, config: CalendarConfig, mac: CalendarMacConfig, notifications: CalendarNotifications,
         now: @escaping @MainActor () -> Int64, sleep: @escaping @Sendable (Int) async throws -> Void, dayEnd: @escaping (Int64) -> Int64,
         log: @escaping @MainActor (String) -> Void = { appLog.info("\($0, privacy: .public)") }) {
        self.source = source; self.config = config; self.mac = mac; self.notifications = notifications
        self.now = now; self.sleep = sleep; self.dayEnd = dayEnd; self.log = log
    }

    /// The launch: the permission is looked at, the active notification followed, and while macOS allows the calendar,
    /// everything else armed and a read made at once.
    func start() {
        guard !started else { return }
        started = true
        active = follow(notifications.stream(.becameActive)) { _ = $0.look() }
        permission = source.permission()
        log("calendar-permission \(permission)")
        if allowed { arm() }
    }
    /// Home's appearance, or a state of Ruling 5 changing while it shows: macOS's dialog, once a launch, only while macOS was
    /// never asked and nothing else is in the way, which `due` tells right before macOS is asked.
    func askIfDue(_ due: @MainActor () -> Bool) async {
        guard source.permission() == .notAsked, !homeAsked, due() else { return }
        homeAsked = true
        await ask()
    }
    /// Settings › Calendar's Show my meetings: macOS's dialog at once, and again while macOS still has no answer, as when its
    /// dialog could not show.
    func askNow() async {
        guard source.permission() == .notAsked else { return }
        await ask()
    }
    private func ask() async {
        guard !asking else { return }
        asking = true
        defer { asking = false }
        _ = await source.ask()
        _ = look()
    }

    /// Home's, the Meetings page's and the heads-up's Record (R10): that meeting, while it is among the last read's, else as a
    /// Record with none.
    func record(_ event: CalendarEvent) { recordMeeting(event.id) }
    /// A Record clicked on the Meetings page is under way, in the click's own turn: it takes its meeting from the page's read,
    /// the one its row shows (R16).
    @ObservationIgnored private(set) var recordingFromPage = false
    /// The Meetings page's Record (R10, R16): that meeting as the page last read it, while it is among that read.
    func recordFromPage(_ event: CalendarEvent) {
        recordingFromPage = true
        defer { recordingFromPage = false }
        recordMeeting(event.id)
    }
    /// The meetings a brief can take (ask R5, R16): while the Meetings page shows, its read's first, the ones its rows show, then
    /// Home's last read's, that have not ended, so none is written for a meeting that has.
    func briefMeetings() -> [CalendarEvent] { let at = now(); return (pageEvents + events).filter { $0.endMs > at } }
    /// A meeting a brief can take, by its id.
    func meeting(_ id: String) -> CalendarEvent? { briefMeetings().first { $0.id.unicodeScalars.elementsEqual(id.unicodeScalars) } }
    /// The heads-up's Record (R12): its meeting, looked up again at the click (R10), so one gone meanwhile records as with none,
    /// as the click is the user's choice; with several, which Record cannot tell apart, its Open Delia: the window on Home, where
    /// each has its Record. The offer goes while it is still the one open.
    func record(_ offered: MeetingHeadsUp) {
        if headsUp?.id == offered.id { headsUp = nil }
        if offered.events.count > 1 { openHome() } else if let event = offered.events.first { recordMeeting(event) }
    }
    /// The heads-up's Not now, also its meeting's start, only for the offer still open.
    func dismiss(_ offered: MeetingHeadsUp) { if headsUp?.id == offered.id { headsUp = nil } }

    /// The permission looked at again; a change arms everything and reads, or disarms everything and clears the events.
    /// True when it changed.
    private func look() -> Bool {
        let seen = source.permission()
        guard seen != permission else { return false }
        permission = seen; epoch += 1
        log("calendar-permission \(seen)")
        if seen == .allowed { arm() } else { disarm() }
        return true
    }
    private func arm() {
        followers = [follow(source.changes) { if !$0.look() { $0.read(); $0.readPage() } }]
            + [CalendarNotifications.Kind.dayChanged, .woke, .clockChanged, .zoneChanged].map {
                follow(notifications.stream($0)) { $0.settle($0.now()); $0.read(); $0.readPage() }
            }
        read(); readPage()
    }
    /// Revoked: a read under way is dropped (`epoch` moved on), the events, the page's and the heads-up go, and nothing but the
    /// active notification stays.
    private func disarm() {
        followers.forEach { $0.cancel() }; followers = []
        timer?.cancel(); timer = nil; wakeAt = nil
        again = false; events = []; today = []; headsUp = nil; homeRead = .reading
        pageAgain = false; pageEvents = []; pageDays = []; pageMs = 0; pageFailed = false
    }
    private func follow(_ stream: AsyncStream<Void>, _ action: @escaping @MainActor (CalendarWatch) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            for await _ in stream {
                guard let self else { return }
                action(self)
            }
        }
    }

    /// One read at a time, from `overrunMinutes` back, so a meeting that overruns is still read (R2), to `CalendarRules.readEnd`,
    /// its events made meetings off the main actor; one asked for while it runs comes after it.
    private func read() {
        guard allowed else { return }
        guard reading == nil else { again = true; return }
        let at = now(), mine = epoch, source = source, config = config, mac = mac, meetings = meetings
        let from = at - Int64(config.overrunMinutes) * 60_000
        let to = CalendarRules.readEnd(nowMs: at, windowHours: config.windowHours, nextMidnightMs: dayEnd(at),
                                       marginMinutes: max(config.leadMinutes, config.headsUpMinutes))
        reading = Task {
            let result = await Task.detached(priority: .utility) { () -> Result<[CalendarEvent], any Error> in
                do { return .success(meetings(try await source.events(fromMs: from, toMs: to), at, config, mac)) } catch { return .failure(error) }
            }.value
            finished(result, mine)
        }
    }
    /// Publishes a read's bounded meetings, only after the permission and the read's own number are checked.
    private func finished(_ result: Result<[CalendarEvent], any Error>, _ mine: Int) {
        reading = nil
        // The permission is looked at once more before a read is published; one that began before a change is dropped.
        if mine == epoch { _ = look() }
        if mine == epoch, allowed {
            switch result {
            case .success(let made):
                events = made; homeRead = .done
                log("calendar-read \(events.count)")
            case .failure:
                events = []; homeRead = .failed
                log("calendar-read-failed")
            }
            refresh()
        } else {
            log("calendar-read-dropped")
        }
        next()
    }
    /// The read asked for while another ran: Home's first, then the Meetings page's.
    private func next() {
        if again { again = false; read() } else if pageAgain { pageAgain = false; readPage() }
    }

    /// R16: the Meetings page's read of its days, or of the month it shows, in turn with Home's, every meeting that starts within them made off the main
    /// actor, as the days bound it, and put under its day there; only while the page shows on screen and macOS allows the calendar.
    private func readPage() {
        guard allowed, pageShown, windowOnScreen else { return }
        guard reading == nil else { pageAgain = true; return }
        let at = now(), mine = epoch, source = source, mac = mac, meetings = meetings, month = pageMonth
        var every = config
        every.maxEvents = .max // every meeting of the page's days, which bound the read
        let unbounded = every
        let (from, to) = month?.range() ?? meetingsPageRange(nowMs: at, pastDays: mac.pastDays, aheadDays: mac.aheadDays)
        reading = Task {
            let result = await Task.detached(priority: .utility) { () -> Result<([CalendarEvent], [DayGroup]), any Error> in
                do {
                    // The source gives every event the days overlap: one that started before the first is not the page's.
                    let made = meetings(try await source.events(fromMs: from, toMs: to), at, unbounded, mac).filter { $0.startMs >= from && $0.startMs < to }
                    return .success((made, meetingDays(made)))
                } catch { return .failure(error) }
            }.value
            finishedPage(result, mine, month)
        }
    }
    /// Publishes the page's read as `finished` does Home's, only while the page shows; one that fails gives no meetings and
    /// says so; one of another month than the page now shows is dropped, and the one shown is read next.
    private func finishedPage(_ result: Result<([CalendarEvent], [DayGroup]), any Error>, _ mine: Int, _ month: MeetingMonth?) {
        reading = nil
        if mine == epoch { _ = look() }
        if mine == epoch, allowed, pageShown, month == pageMonth {
            switch result {
            case .success(let (made, days)):
                pageEvents = made; pageDays = days; pageFailed = false
                log("calendar-page-read \(made.count)")
            case .failure:
                pageEvents = []; pageDays = []; pageFailed = true
                log("calendar-page-read-failed")
            }
            // Its rows read the moment it landed, and the timer takes its meetings of today, any moment due meanwhile given first.
            pageMs = now()
            refresh()
        } else {
            log("calendar-page-read-dropped")
        }
        next()
    }

    /// Home's list as of now, the heads-up shown checked against the events and the one due given, and the timer aimed again.
    private func refresh() {
        let at = now()
        listedMs = at
        today = CalendarRules.today(events, nowMs: at, dayEndMs: dayEnd(at), aheadMs: aheadMs)
        settle(at)
        giveHeadsUp(at)
        aim(at)
    }
    private var aheadMs: Int64 { Int64(config.headsUpMinutes) * 60_000 }
    /// R12: the heads-up due now, naming every meeting starting within `headsUpMinutes`, those warned of too, every one due spent;
    /// with something recording or starting, every one is spent and nothing shows.
    private func giveHeadsUp(_ at: Int64) {
        let due = CalendarRules.headsUpTogether(events, nowMs: at, aheadMs: aheadMs, warned: &warned)
        guard let first = due.first else { return }
        guard !busy() else { return log("calendar-heads-up-spent") }
        offers += 1
        headsUp = MeetingHeadsUp(events: due.map(\.id), title: due.map(\.title).joined(separator: ", "), startMs: first.startMs, id: offers)
        log("calendar-heads-up")
    }
    /// The heads-up shown, against the events read: its first meeting started, or every one gone or moved to another start
    /// (another id), ends it at once; one of several gone leaves the others, timed to the first of them; still due, they take
    /// their titles as last read.
    private func settle(_ at: Int64) {
        guard let shown = headsUp else { return }
        let still = shown.events.compactMap { id in events.first { $0.id.unicodeScalars.elementsEqual(id.unicodeScalars) } }
        guard let first = still.first, at < first.startMs else { headsUp = nil; return }
        let title = still.map(\.title).joined(separator: ", ")
        if still.count != shown.events.count || !title.unicodeScalars.elementsEqual(shown.title.unicodeScalars) {
            headsUp = MeetingHeadsUp(events: still.map(\.id), title: title, startMs: first.startMs, id: shown.id)
        }
    }
    /// The one timer, aimed at the nearest of the next heads-up still to give among the events read and, only while the window
    /// is on screen, the next start or end of a meeting Home lists or, while the Meetings page shows, one of today it lists
    /// (R16); never at the day's end, which the day's own notification reads, and none when there is no such moment.
    private func aim(_ at: Int64) {
        timer?.cancel(); timer = nil; wakeAt = nil
        guard allowed else { return }
        let end = dayEnd(at), change = windowOnScreen ? CalendarRules.nextChange(shown: today + pageEvents, nowMs: at, dayEndMs: end) : end
        let heads = CalendarRules.nextHeadsUp(events, nowMs: at, aheadMs: aheadMs, warned: warned)
        guard let next = [change < end ? change : nil, heads].compactMap({ $0 }).min() else { return }
        wakeAt = next
        let sleep = sleep
        timer = Task { [weak self] in
            do { try await sleep(Int(next - at)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            timer = nil
            refresh()
        }
    }
}

/// Calendar R2, R10, people R4: a recording takes its meeting from the last read's events while macOS allows the calendar, in the
/// click's own turn, by what it knows of its call: the link hosts of its app (`linkHosts`, detection's), and no window's title,
/// as macOS gives another app's window titles only with Screen Recording, which Delia never asks for; its note's meeting file is
/// filled through the people's chain; a Record of a meeting records it as the island's Record does, showing the window on Home
/// (`showWindow`) when its start fails, where it says why; a heads-up's Open Delia shows the window on Home too. A brief's
/// meeting is Home's last read's or, while the page shows, the Meetings page's, until it ends (ask R5, R16).
@MainActor func connectCalendar(_ calendar: CalendarWatch, recording: RecordingController, library: NotesLibrary, people: NotePeople,
                                ask: AskRunner, linkHosts: @escaping @MainActor (_ app: String?) -> [String],
                                showWindow: @escaping @MainActor () -> Void) {
    let lead = Int64(calendar.config.leadMinutes) * 60_000, overrun = Int64(calendar.config.overrunMinutes) * 60_000
    recording.takeEvent = { named, app, nowMs in
        guard calendar.allowed else { return nil }
        let call = CalendarCall(hosts: linkHosts(app), titles: [], overrunMs: overrun)
        // A Record clicked on the Meetings page takes its meeting from the page's read, the one its row shows (R16).
        let read = named != nil && calendar.recordingFromPage ? calendar.pageEvents : calendar.events
        return CalendarRules.taken(read, named: named, nowMs: nowMs, leadMs: lead, call: call)
    }
    recording.takeCallEvent = { app, nowMs, besides in
        guard calendar.allowed else { return nil }
        let call = CalendarCall(hosts: linkHosts(app), titles: [], overrunMs: overrun)
        let stopped = besides.map { (id: $0.id, call: CalendarCall(hosts: linkHosts($0.app), titles: [], overrunMs: overrun)) }
        return CalendarRules.ofCall(calendar.events, nowMs: nowMs, leadMs: lead, call: call, besides: stopped)
    }
    recording.tookEvent = { id, event in people.take(id, event: event) }
    calendar.recordMeeting = { id in recordFromIsland(recording, library: library, event: id, failed: showWindow) }
    calendar.openHome = { library.selection = .page(.home); showWindow() }
    calendar.busy = { recording.state != .idle }
    ask.meetings = { calendar.briefMeetings() }
}

/// R12: the island shows the calendar's heads-up as its prompt, whose Record and Not now are the calendar's, an app's going to
/// what was wired before; the heads-up gone, only a heads-up's prompt goes, and its title read again updates it in place. Only
/// the heads-up is followed. A recording starting, in Record's own turn (`willStart`, whose earlier work stays), ends the
/// prompt and the calendar's offer at once, before the feed shows the recording. Each change reaches the island through
/// `later`, a main-actor task; a test holds it back.
@MainActor func connectHeadsUp(_ island: IslandController, calendar: CalendarWatch, recording: RecordingController?,
                               later: @escaping @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void = { work in Task { @MainActor in work() } }) {
    let (record, dismiss) = (island.actions.recordMeeting, island.actions.dismissMeeting)
    island.actions.recordMeeting = { if case .meeting(let offer) = $0 { calendar.record(offer) } else { record($0) } }
    island.actions.dismissMeeting = { if case .meeting(let offer) = $0 { calendar.dismiss(offer) } else { dismiss($0) } }
    if let recording {
        let started = recording.willStart
        recording.willStart = {
            started?()
            island.endPrompt()
            if let offer = calendar.headsUp { calendar.dismiss(offer) }
        }
    }
    followHeadsUp(island, calendar, later, shown: nil)
}
/// `shown` is the number of the heads-up last handed to the island, so the same offer read again is an update, never a new
/// appearance, also once a recording or another offer has taken its place.
@MainActor private func followHeadsUp(_ island: IslandController, _ calendar: CalendarWatch,
                                      _ later: @escaping @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void, shown: Int?) {
    let offer = withObservationTracking { calendar.headsUp } onChange: { [id = calendar.headsUp?.id ?? shown] in
        later { followHeadsUp(island, calendar, later, shown: id) }
    }
    if let offer { if offer.id == shown { island.updatePrompt(.meeting(offer)) } else { island.showPrompt(.meeting(offer)) } }
    else { island.endPrompt(.meeting) }
}
