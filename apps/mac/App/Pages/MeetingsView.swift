// Spec: docs/specs/calendar.md
// Home's meetings (R11): today's meetings of macOS Calendar that have not ended, and a heads-up's after midnight, only while macOS
// allows the calendar. The list is the watch's, worked out again at each read, each firing of its one timer and each return of
// the window; the view runs no timer of its own. A meeting's title and people are not Delia's words, nor are the titles of the
// listed meetings it overlaps. Each has Brief, whose row opens under it, one at a time (ask R5). The Meetings page (R16) lists
// the meetings of the days around today and the calls that took place, with the calendar or without it, under their days, opening
// at today: each with the notes it recorded and their people to edit, Brief while it has not ended and Record while Home lists
// it; or the same rows by month, the picked day's under it (`MeetingsMonth`).

import DeliaCore
import DeliaStore
import SwiftUI

struct MeetingsView: View {
    let runtime: AppRuntime
    /// The meeting whose brief row is open; Brief again or Close closes it.
    @State private var briefing: String?
    var body: some View {
        let calendar = runtime.calendar
        // Held while a recording runs or starts, as the feed shows it too.
        let held = runtime.recording.state != .idle || runtime.feed.summary != nil
        if calendar.allowed {
            VStack(alignment: .leading, spacing: 0) {
                Text(S.calendarMeetings()).font(.headline).accessibilityAddTraits(.isHeader).padding(.bottom, 8)
                if calendar.today.isEmpty {
                    // Only a read that got through can tell that none are left.
                    Text(calendar.homeRead == .failed ? S.meetingsReadFailed() : calendar.homeRead == .done ? S.calendarMeetingsNone() : S.calendarMeetingsReading())
                        .foregroundStyle(.secondary).padding(.vertical, 10)
                }
                ForEach(Array(calendar.today.enumerated()), id: \.element.id) { index, meeting in
                    if index > 0 { Divider() }
                    MeetingRow(meeting: meeting, overlaps: CalendarRules.overlaps(meeting, in: calendar.today), started: meeting.startMs <= calendar.listedMs,
                               held: held, record: { calendar.record(meeting) }, brief: { briefing = briefing == meeting.id ? nil : meeting.id })
                    if briefing == meeting.id {
                        AskView(runtime: runtime, scope: .brief(meeting.id), close: { briefing = nil }).padding(.bottom, 10)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 40)
        }
    }
}

/// A meeting row's own words, the catalog's in the Mac's language unless a test gives each the longest of its languages'.
struct MeetingRowWords {
    var now = S.calendarMeetingNow(), call = S.calendarMeetingCall(), open = S.islandOpen(), brief = S.briefButton(), record = S.recordStart(),
        people = S.meetingsPeople()
}
extension EnvironmentValues { @Entry var meetingRowWords: MeetingRowWords? = nil }

/// One meeting: its time, Now once it has started, Video call with a link, its title and people, the listed meetings it overlaps,
/// the notes it recorded, Brief and Record.
private struct MeetingRow: View {
    let meeting: CalendarEvent
    /// The titles of the listed meetings that share some of its time.
    let overlaps: [String]
    let started: Bool
    let held: Bool
    /// The Meetings page's: the notes it recorded, each with Open note, which `open` shows, and Edit people, which opens those of
    /// the one given to `people`; the people of its one note in place of the calendar's; and a call's own length (R16).
    var notes: [ListedNote] = []
    var open: (String) -> Void = { _ in }, people: (String) -> Void = { _ in }
    var names: [String]?, length: String?
    /// Brief and Record: on every one of Home's (R11); on the Meetings page's, Brief while it has not ended and Record while Home
    /// lists it (R16).
    var briefs = true, records = true
    let record: () -> Void
    let brief: () -> Void
    @Environment(\.meetingRowWords) private var given
    private var words: MeetingRowWords { given ?? MeetingRowWords() }
    var body: some View {
        // The buttons beside the meeting's lines while its time line fits beside them, else under them, as in a narrow window in a
        // longer language: the time line never breaks and each button stays whole.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                lines
                Spacer(minLength: 12)
                buttons
            }
            VStack(alignment: .leading, spacing: 6) {
                lines
                Wrap(spacing: 12) { buttons }
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }
    private var lines: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(S.calendarMeetingTime(meetingTime(meeting.startMs), meetingTime(meeting.endMs))).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                if started { Text(words.now).font(.callout.weight(.semibold)) }
                if meeting.conference {
                    Label(words.call, systemImage: "video").font(.callout).foregroundStyle(.secondary)
                }
                if let length { Text(length).font(.callout).foregroundStyle(.secondary) }
            }
            .fixedSize()
            VStack(alignment: .leading, spacing: 3) {
                Text(meeting.title).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("external.meeting-title")
                let names = names ?? meeting.attendees
                if !names.isEmpty {
                    Text(names.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityIdentifier("external.meeting-people")
                }
                if !overlaps.isEmpty {
                    Text(S.calendarMeetingOverlaps(overlaps.joined(separator: ", "))).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityIdentifier("external.meeting-overlaps")
                }
            }
            .frame(idealWidth: 0, alignment: .leading) // these wrap or cut with an ellipsis, so only the time line asks for room
        }
    }
    @ViewBuilder private var buttons: some View {
        // Several notes of one meeting each have their own, told apart by their starts.
        ForEach(notes) { note in Button(words.open) { open(note.id) }.help(startShown(note.header.startLocal)) }
        if notes.count == 1 {
            Button(words.people) { people(notes[0].id) }.accessibilityLabel(S.meetingsPeopleLabel(meeting.title)).accessibilityIdentifier("external.meeting-edit-people")
        } else if !notes.isEmpty {
            Menu(words.people) { ForEach(notes) { note in Button(startShown(note.header.startLocal)) { people(note.id) } } }.fixedSize()
                .accessibilityLabel(S.meetingsPeopleLabel(meeting.title)).accessibilityIdentifier("external.meeting-edit-people")
        }
        if briefs {
            Button(words.brief, action: brief)
                .accessibilityLabel(S.briefLabel(meeting.title)).accessibilityIdentifier("external.meeting-brief")
        }
        if records {
            Button(words.record, action: record)
                .disabled(held)
                .accessibilityLabel(S.calendarMeetingRecord(meeting.title)).accessibilityIdentifier("external.meeting-record")
        }
    }
}
/// The local time of `ms`, as the Mac shows a time.
func meetingTime(_ ms: Int64) -> String { Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .omitted, time: .shortened) }

/// The Meetings page (R16): the meetings of macOS Calendar that start from `pastDays` before today to `aheadDays` after it,
/// Home's kind, and the calls that took place and no listed meeting has, further back at Show earlier calls; the latest day first
/// under the Notes list's day headers, opening at today; or one month of them by day. The calendar is read when the page shows,
/// when the window comes back, at its changes while the page shows and for each month (`CalendarWatch.pageShown`, `pageMonth`),
/// never on a timer, the rows following the watch's moments (`pageOffer`). Each row: its time, title and people, Open note and
/// Edit people for each note that recorded it, Brief while it has not ended and Record while Home lists it. Before macOS allows
/// the calendar, one sentence over the calls with the calendar's one button, which only a click presses.
struct MeetingsPage: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    /// The meeting whose brief row is open; Brief again or Close closes it.
    @State private var briefing: String?
    /// The row whose people are being edited, and the note they are of; Edit people again closes it.
    @State private var editing: (row: String, note: String)?
    /// The calls' meeting files by note, nil before the first read of them, as a listed meeting's call could show twice until
    /// then, and the notes each meeting recorded, by its id: one read of the files for each change of the calls or of a file.
    @State private var files: [String: MeetingFile]?
    @State private var recorded: [String: [String]] = [:]
    /// Where the calls listed start, once Show earlier calls went past the list's first day.
    @State private var earlier: Int64?
    /// The day of the month whose rows show under it.
    @State private var picked: String?
    /// The moment the days are read against without the calendar, whose watch then follows no change of the day.
    @State private var now = Date.now
    /// The scans of the notes' meeting files, one at a time.
    @State private var scans = MeetingFileScans()
    var body: some View {
        let calendar = runtime.calendar, month = calendar.pageMonth, listing = listing(calendar), at = moment(calendar)
        let calls = library.rows.filter { !$0.header.isDraft }.map(\.id)
        VStack(spacing: 0) {
            Picker(S.pageMeetings(), selection: Binding(get: { month != nil }, set: { runtime.ui.meetingsMonth = $0; show($0 ? thisMonth(at) : nil, picked: localDay(at)) })) {
                Text(S.meetingsViewList()).tag(false)
                Text(S.calendarHeading()).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            // At the end of the column under it, which a wide window centres.
            .frame(maxWidth: month == nil ? windowSizes.meetingsMaxWidth : .infinity, alignment: .trailing).padding(.horizontal, 32).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !calendar.allowed {
                            Text(calendar.permission == .notAsked ? S.meetingsNotAsked() : calendar.permission == .refused ? S.calendarRefusedMac()
                                 : S.calendarRestrictedMac())
                                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
                            CalendarButton(runtime: runtime)
                        } else if calendar.pageFailed {
                            Text(S.meetingsReadFailed()).foregroundStyle(.secondary).padding(.vertical, 10)
                        } else if calendar.pageMs == 0, month == nil {
                            Text(S.calendarMeetingsReading()).foregroundStyle(.secondary).padding(.vertical, 10)
                        }
                        if let month { byMonth(month, listing, calendar, at, proxy) } else { byDay(listing, calendar, at) }
                    }
                    // The list grows with the window to a readable width, centred past it; the month takes the page's.
                    .frame(maxWidth: month == nil ? windowSizes.meetingsMaxWidth : .infinity, alignment: .leading)
                    .padding(.horizontal, 32).padding(.top, 16).padding(.bottom, 32)
                    .frame(maxWidth: .infinity)
                }
                // Once every row it will have is there, since it showed or since its list emptied, the list is taken to today, once
                // laid out; later reads leave the reader where they are, and a day at its top already stays there.
                .onChange(of: month == nil && listing.settled && !listing.days.isEmpty, initial: true) { _, ready in
                    guard ready, let day = meetingsOpenDay(listing.days, today: localDay(at)), day != listing.days.first?.id else { return }
                    Task { @MainActor in proxy.scrollTo(day, anchor: .top) }
                }
            }
        }
        .navigationTitle(S.appName())
        .onAppear {
            now = .now; picked = localDay(now)
            calendar.pageMonth = runtime.ui.meetingsMonth ? thisMonth(now) : nil
            calendar.pageShown = true
        }
        .onDisappear { calendar.pageShown = false }
        .task { for await _ in notices(.NSCalendarDayChanged) { now = .now } }
        // One scan of the calls' meeting files off the main actor, again only when the calls or a meeting file change; leaving the
        // page or a newer scan stops it between files.
        .task(id: Scanned(calls: calls, saved: runtime.people.saved)) {
            if let found = await scans.scan(calls, store: runtime.recording.store, limits: runtime.people.limits), !Task.isCancelled {
                recorded = recordedNotes(found.map { ($0.note, $0.file.event) })
                files = Dictionary(found.map { ($0.note, $0.file) }, uniquingKeysWith: { first, _ in first })
            }
        }
    }
    /// What the scan read: a change of any reads the meeting files again.
    private struct Scanned: Hashable { let calls: [String]; let saved: [String: Int] }

    /// The page's rows as they are now.
    private struct Listing {
        let rows: [String: CalendarEvent], days: [DayGroup]
        /// The note of each row that is a call's own, and every listed note, by their ids.
        let calls: [String: String], notes: [String: ListedNote]
        /// Where the calls start at Show earlier calls; nil with none older.
        let earlier: Int64?
        /// Every row there will be is there: the meeting files were read and, with the calendar, its days, or could not be.
        let settled: Bool
    }
    private func listing(_ calendar: CalendarWatch) -> Listing {
        let headers = library.rows.map(\.header), past = calendar.mac.pastDays
        let first = (calendar.pageMonth?.range()
                     ?? meetingsPageRange(nowMs: Int64(moment(calendar).timeIntervalSince1970 * 1000), pastDays: past, aheadDays: calendar.mac.aheadDays)).fromMs
        let from = calendar.pageMonth == nil ? earlier ?? first : first
        let own = files.map { ownCalls(headers, files: $0, meetings: Set(calendar.pageEvents.map(\.id)), fromMs: from) } ?? []
        let events = own.isEmpty ? calendar.pageEvents : (calendar.pageEvents + own.map(\.row)).sorted { ($0.startMs, $0.id) < ($1.startMs, $1.id) }
        return Listing(rows: Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                       days: own.isEmpty ? calendar.pageDays : meetingDays(events), calls: Dictionary(own.map { ($0.row.id, $0.note) }, uniquingKeysWith: { first, _ in first }),
                       notes: Dictionary(library.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                       earlier: earlierCalls(headers, fromMs: from, days: past), settled: files != nil && (!calendar.allowed || calendar.pageMs != 0))
    }
    /// The moment the page's days and rows are read against: the watch's while macOS allows the calendar.
    private func moment(_ calendar: CalendarWatch) -> Date { calendar.allowed && calendar.pageClockMs != 0 ? clockDate(calendar) : now }
    private func thisMonth(_ at: Date) -> MeetingMonth? { MeetingMonth(day: localDay(at)) }
    /// Shows `month`, or the list, with `picked` as the month's day; what was open under a row closes.
    private func show(_ month: MeetingMonth?, picked day: String?) {
        briefing = nil; editing = nil; picked = day
        runtime.calendar.pageMonth = month
    }

    @ViewBuilder private func byDay(_ listing: Listing, _ calendar: CalendarWatch, _ at: Date) -> some View {
        if listing.settled, listing.days.isEmpty, !calendar.pageFailed {
            Text(calendar.allowed ? S.meetingsNone(String(calendar.mac.pastDays), String(calendar.mac.aheadDays)) : S.meetingsNoCalls())
                .foregroundStyle(.secondary).padding(.vertical, 10)
        }
        ForEach(listing.days) { day in
            Text(dayShown(day.day, now: at)).font(.headline).accessibilityAddTraits(.isHeader).padding(.top, 20).padding(.bottom, 4).id(day.id)
            rows(day.ids, listing, calendar)
        }
        if listing.settled, let earlier = listing.earlier {
            Button(S.meetingsEarlier()) { self.earlier = earlier }.padding(.top, 20)
        }
    }
    @ViewBuilder private func byMonth(_ month: MeetingMonth, _ listing: Listing, _ calendar: CalendarWatch, _ at: Date, _ proxy: ScrollViewProxy) -> some View {
        let today = localDay(at)
        HStack(spacing: 8) {
            Text(monthShown(month)).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if calendar.allowed, calendar.pageMs == 0 { Text(S.calendarMeetingsReading()).foregroundStyle(.secondary) }
            Spacer()
            Button(S.meetingsMonthPrevious(), systemImage: "chevron.left") { show(month.stepped(-1), picked: nil) }.labelStyle(.iconOnly).help(S.meetingsMonthPrevious())
            Button(S.notesDayToday()) { show(thisMonth(at), picked: today) }
            Button(S.meetingsMonthNext(), systemImage: "chevron.right") { show(month.stepped(1), picked: nil) }.labelStyle(.iconOnly).help(S.meetingsMonthNext())
        }
        .padding(.bottom, 8)
        MeetingsMonth(month: month, today: today, picked: picked, rows: Dictionary(listing.days.map { ($0.day, $0.ids.compactMap { listing.rows[$0] }) }, uniquingKeysWith: +),
                      recorded: { listing.calls[$0] != nil || recorded[$0] != nil }, most: calendar.config.dayRows) { day in
            show(month, picked: day)
            Task { @MainActor in proxy.scrollTo("picked") }
        }
        if let picked {
            VStack(alignment: .leading, spacing: 0) {
                Text(monthDayShown(picked)).font(.headline).accessibilityAddTraits(.isHeader).padding(.top, 20).padding(.bottom, 4)
                if let ids = listing.days.first(where: { $0.day == picked })?.ids {
                    rows(ids, listing, calendar)
                } else if listing.settled, !calendar.pageFailed {
                    Text(S.meetingsDayNone()).foregroundStyle(.secondary).padding(.vertical, 10)
                }
            }
            .id("picked")
        }
    }
    @ViewBuilder private func rows(_ ids: [String], _ listing: Listing, _ calendar: CalendarWatch) -> some View {
        // Held while a recording runs or starts, as on Home.
        let held = runtime.recording.state != .idle || runtime.feed.summary != nil
        ForEach(Array(ids.compactMap { listing.rows[$0] }.enumerated()), id: \.element.id) { index, meeting in
            if index > 0 { Divider() }
            let call = listing.calls[meeting.id], notes = (call.map { [$0] } ?? recorded[meeting.id] ?? []).compactMap { listing.notes[$0] }
            let offer = call == nil ? calendar.pageOffer(meeting) : MeetingRowOffer()
            let length = call.map { _ in callLength(startMs: meeting.startMs, endMs: meeting.endMs) }
            // Once one note has it, the people are that call's, as edited, none too; else the calendar's.
            let people = notes.count == 1 ? files?[notes[0].id]?.attendees : nil
            MeetingRow(meeting: meeting, overlaps: [], started: offer.now, held: held, notes: notes, open: { library.selection = .note($0) },
                       people: { editing = editing?.row == meeting.id && editing?.note == $0 ? nil : (meeting.id, $0) }, names: people, length: length,
                       briefs: offer.brief, records: offer.record, record: { calendar.recordFromPage(meeting) },
                       brief: { briefing = briefing == meeting.id ? nil : meeting.id })
                .accessibilityLabel(meetingRowLabel(meeting, recorded: call == nil && !notes.isEmpty) + (length.map { ", " + $0 } ?? ""))
                .accessibilityIdentifier("external.meeting-row")
            if let editing, editing.row == meeting.id, let note = notes.first(where: { $0.id == editing.note }) {
                VStack(alignment: .leading, spacing: 4) {
                    if notes.count > 1 { Text(startShown(note.header.startLocal)).font(.callout).foregroundStyle(.secondary) }
                    PeopleView(runtime: runtime, id: note.id).id(note.id)
                }
                .padding(.bottom, 10)
                .task(id: note.id) { await runtime.people.open(note.id) }
            }
            // An open brief closes once its meeting stops offering Brief, as when it ended.
            if briefing == meeting.id && offer.brief {
                AskView(runtime: runtime, scope: .brief(meeting.id), close: { briefing = nil }).padding(.bottom, 10)
            }
        }
    }
}

/// The moment the page's days and rows are read against, as a date (`CalendarWatch.pageClockMs`).
@MainActor private func clockDate(_ calendar: CalendarWatch) -> Date { Date(timeIntervalSince1970: Double(calendar.pageClockMs) / 1000) }

/// R16: the notes each meeting recorded, by the meeting's id: each note of `files`, in their order, whose meeting file's event
/// is that meeting, so a repeating meeting's occurrence, its identifier and its start, has only its own.
func recordedNotes(_ files: [(note: String, event: MeetingEvent?)]) -> [String: [String]] {
    Dictionary(grouping: files.compactMap { file in file.event.map { (meeting: $0.id, note: file.note) } }, by: { $0.meeting }).mapValues { $0.map { $0.note } }
}
/// R16: what VoiceOver reads of a page's row: its time, its title, and Recorded when a note recorded it.
func meetingRowLabel(_ meeting: CalendarEvent, recorded: Bool) -> String {
    ([S.calendarMeetingTime(meetingTime(meeting.startMs), meetingTime(meeting.endMs)), meeting.title] + (recorded ? [S.meetingsRecorded()] : []))
        .joined(separator: ", ")
}
/// R16: the meeting file of each of `calls` that reads, read one at a time by `read`; nil once the task is cancelled, as the page
/// left or a newer scan began, which then reads no more files.
func scanMeetingFiles(_ calls: [String], read: (String) -> MeetingFile?) -> [(note: String, file: MeetingFile)]? {
    var files: [(note: String, file: MeetingFile)] = []
    for id in calls {
        guard !Task.isCancelled else { return nil }
        if let file = read(id) { files.append((id, file)) }
    }
    return files
}
/// The Meetings page's scans of the notes' meeting files, one at a time and off the main actor: an actor whose scan never
/// suspends, so a newer one waits for the one before to stop, which it does at its next file once cancelled.
actor MeetingFileScans {
    func scan(_ calls: [String], store: NoteStore, limits: MeetingLimits) -> [(note: String, file: MeetingFile)]? {
        scanMeetingFiles(calls) { id in if case .file(let file) = store.readMeeting(id, limits: limits) { file } else { nil } }
    }
}
