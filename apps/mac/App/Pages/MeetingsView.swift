// Spec: docs/specs/calendar.md
// Home's meetings (R11): today's meetings of macOS Calendar that have not ended, and a heads-up's after midnight, only while macOS
// allows the calendar. The list is the watch's, worked out again at each read, each firing of its one timer and each return of
// the window; the view runs no timer of its own. A meeting's title and people are not Delia's words, nor are the titles of the
// listed meetings it overlaps. Each has Brief, whose row opens under it, one at a time (ask R5). The Meetings page (R16) lists
// the meetings of the days around today under their days, opening at today, each with the notes it recorded, Brief while it
// has not ended and Record while Home lists it.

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
                    Text(S.calendarMeetingsNone()).foregroundStyle(.secondary).padding(.vertical, 10)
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
    var now = S.calendarMeetingNow(), call = S.calendarMeetingCall(), open = S.islandOpen(), brief = S.briefButton(), record = S.recordStart()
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
    /// The Meetings page's: the notes it recorded, each with Open note, which `open` shows (R16).
    var notes: [ListedNote] = []
    var open: (String) -> Void = { _ in }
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
                HStack(spacing: 12) { buttons }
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
            }
            .fixedSize()
            VStack(alignment: .leading, spacing: 3) {
                Text(meeting.title).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("external.meeting-title")
                if !meeting.attendees.isEmpty {
                    Text(meeting.attendees.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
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
/// Home's kind, the latest day first under the Notes list's day headers, opening at today; read when it shows, when the window
/// comes back and at the calendar's changes while it shows (`CalendarWatch.pageShown`), never on a timer, its rows following the
/// watch's moments (`pageOffer`). Each row: its time, title and people, Open note for each note that recorded it, Brief while it
/// has not ended and Record while Home lists it. Before macOS allows the calendar, one sentence with the calendar's one button,
/// which only a click presses.
struct MeetingsPage: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    /// The meeting whose brief row is open; Brief again or Close closes it.
    @State private var briefing: String?
    /// The notes each meeting recorded, by its id, from one read of the calls' meeting files for each change of what they match.
    @State private var recorded: [String: [String]] = [:]
    /// The page was taken to today since it showed or its list last emptied.
    @State private var opened = false
    /// The scans of the notes' meeting files, one at a time.
    @State private var scans = MeetingFileScans()
    var body: some View {
        let calendar = runtime.calendar
        let calls = library.rows.filter { !$0.header.isDraft }.map(\.id)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if calendar.allowed {
                        meetings(calendar)
                    } else {
                        Text(calendar.permission == .notAsked ? S.meetingsNotAsked() : calendar.permission == .refused ? S.calendarRefusedMac()
                             : S.calendarRestrictedMac())
                            .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
                        CalendarButton(runtime: runtime)
                    }
                }
                .frame(maxWidth: windowSizes.meetingsMaxWidth, alignment: .leading) // grows with the window to a readable width, centred past it
                .padding(.horizontal, 32).padding(.top, 16).padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            // Its first read since it showed, or since its list emptied, takes it to today, once laid out; later reads leave the
            // reader where they are.
            .onChange(of: calendar.pageMs) { _, read in
                if read == 0 || calendar.pageDays.isEmpty { opened = false }
                guard read != 0, !opened, let day = meetingsOpenDay(calendar.pageDays, today: localDay(clockDate(calendar))) else { return }
                opened = true
                Task { @MainActor in proxy.scrollTo(day, anchor: .top) }
            }
        }
        .navigationTitle(S.appName())
        .onAppear { calendar.pageShown = true }
        .onDisappear { calendar.pageShown = false }
        // One scan of the calls' meeting files off the main actor, again only when the meetings, the calls or a meeting file
        // change; leaving the page or a newer scan stops it between files.
        .task(id: Matched(meetings: calendar.pageEvents.map(\.id), calls: calls, saved: runtime.people.saved)) {
            guard !calendar.pageEvents.isEmpty else { recorded = [:]; return }
            if let found = await scans.scan(calls, store: runtime.recording.store, limits: runtime.people.limits), !Task.isCancelled {
                recorded = found
            }
        }
    }
    /// What the notes are matched against: a change of any reads the meeting files again.
    private struct Matched: Hashable { let meetings: [String]; let calls: [String]; let saved: [String: Int] }

    @ViewBuilder private func meetings(_ calendar: CalendarWatch) -> some View {
        let rows = Dictionary(library.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(calendar.pageEvents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let at = clockDate(calendar)
        // Held while a recording runs or starts, as on Home.
        let held = runtime.recording.state != .idle || runtime.feed.summary != nil
        if calendar.pageFailed {
            Text(S.meetingsReadFailed()).foregroundStyle(.secondary).padding(.vertical, 10)
        } else if calendar.pageMs != 0 && calendar.pageDays.isEmpty {
            Text(S.meetingsNone(String(calendar.mac.pastDays), String(calendar.mac.aheadDays))).foregroundStyle(.secondary).padding(.vertical, 10)
        }
        ForEach(calendar.pageDays) { day in
            Text(dayShown(day.day, now: at)).font(.headline).accessibilityAddTraits(.isHeader).padding(.top, 20).padding(.bottom, 4).id(day.id)
            ForEach(Array(day.ids.compactMap { byID[$0] }.enumerated()), id: \.element.id) { index, meeting in
                if index > 0 { Divider() }
                let notes = (recorded[meeting.id] ?? []).compactMap { rows[$0] }, offer = calendar.pageOffer(meeting)
                MeetingRow(meeting: meeting, overlaps: [], started: offer.now, held: held, notes: notes, open: { library.selection = .note($0) },
                           briefs: offer.brief, records: offer.record, record: { calendar.recordFromPage(meeting) },
                           brief: { briefing = briefing == meeting.id ? nil : meeting.id })
                    .accessibilityLabel(meetingRowLabel(meeting, recorded: !notes.isEmpty)).accessibilityIdentifier("external.meeting-row")
                // An open brief closes once its meeting stops offering Brief, as when it ended.
                if briefing == meeting.id && offer.brief {
                    AskView(runtime: runtime, scope: .brief(meeting.id), close: { briefing = nil }).padding(.bottom, 10)
                }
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
/// R16: the notes each meeting recorded, from the meeting file of each of `calls`, read one at a time by `read`; nil once the
/// task is cancelled, as the page left or a newer scan began, which then reads no more files.
func scanRecordedNotes(_ calls: [String], read: (String) -> MeetingEvent?) -> [String: [String]]? {
    var files: [(note: String, event: MeetingEvent?)] = []
    for id in calls {
        guard !Task.isCancelled else { return nil }
        files.append((id, read(id)))
    }
    return recordedNotes(files)
}
/// The Meetings page's scans of the notes' meeting files, one at a time and off the main actor: an actor whose scan never
/// suspends, so a newer one waits for the one before to stop, which it does at its next file once cancelled.
actor MeetingFileScans {
    func scan(_ calls: [String], store: NoteStore, limits: MeetingLimits) -> [String: [String]]? {
        scanRecordedNotes(calls) { id in if case .file(let file) = store.readMeeting(id, limits: limits) { file.event } else { nil } }
    }
}
