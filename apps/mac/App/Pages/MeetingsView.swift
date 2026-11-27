// Spec: docs/specs/calendar.md
// Home's meetings (R11): today's meetings of macOS Calendar that have not ended, and a heads-up's after midnight, only while macOS
// allows the calendar. The list is the watch's, worked out again at each read, each firing of its one timer and each return of
// the window; the view runs no timer of its own. A meeting's title and people are not Delia's words, nor are the titles of the
// listed meetings it overlaps. Each has Brief, whose row opens under it, one at a time (ask R5).

import DeliaCore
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

/// One meeting: its time, Now once it has started, Video call with a link, its title and people, the listed meetings it overlaps,
/// Brief and Record.
private struct MeetingRow: View {
    let meeting: CalendarEvent
    /// The titles of the listed meetings that share some of its time.
    let overlaps: [String]
    let started: Bool
    let held: Bool
    let record: () -> Void
    let brief: () -> Void
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(S.calendarMeetingTime(time(meeting.startMs), time(meeting.endMs))).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    if started { Text(S.calendarMeetingNow()).font(.callout.weight(.semibold)) }
                    if meeting.conference {
                        Label(S.calendarMeetingCall(), systemImage: "video").font(.callout).foregroundStyle(.secondary)
                    }
                }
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
            Spacer(minLength: 12)
            Button(S.briefButton(), action: brief)
                .accessibilityLabel(S.briefLabel(meeting.title)).accessibilityIdentifier("external.meeting-brief")
            Button(S.recordStart(), action: record)
                .disabled(held)
                .accessibilityLabel(S.calendarMeetingRecord(meeting.title)).accessibilityIdentifier("external.meeting-record")
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }
    /// The local time of `ms`, as the Mac shows a time.
    private func time(_ ms: Int64) -> String { Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .omitted, time: .shortened) }
}
