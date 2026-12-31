// Spec: docs/specs/calendar.md
// The Meetings page's month (R16): its days under the weekday the Mac starts a week on, each a button with the titles of its
// first meetings and calls, or of one fewer and how many more, or only how many where the page is too narrow for titles. A click
// picks a day, whose rows the page lists under the month.

import DeliaCore
import SwiftUI

struct MeetingsMonth: View {
    let month: MeetingMonth
    /// Today and the picked day, `YYYY-MM-DD`.
    let today: String, picked: String?
    /// Each day's meetings and calls, earliest first.
    let rows: [String: [CalendarEvent]]
    let recorded: (String) -> Bool
    /// How many lines a day has for its titles (`dayRows`).
    let most: Int
    let pick: (String) -> Void
    @State private var width: CGFloat = 0
    /// Too narrow for titles; and room for the start beside each.
    private var narrow: Bool { width > 0 && width < 560 }
    private var wide: Bool { width >= 1200 }

    var body: some View {
        let first = Calendar.autoupdatingCurrent.firstWeekday, (lead, days) = month.days(firstDay: weekStart(first))
        let names = weekdayNames()
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            // Each day's own name has its weekday.
            GridRow {
                ForEach(0..<7, id: \.self) { Text(names[(first - 1 + $0) % 7]).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity) }
            }
            .accessibilityHidden(true)
            ForEach(0..<(lead + days.count + 6) / 7, id: \.self) { week in
                GridRow {
                    ForEach(week * 7 - lead..<week * 7 - lead + 7, id: \.self) { index in
                        if days.indices.contains(index) { cell(days[index], index + 1) } else { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
    private func cell(_ day: String, _ number: Int) -> some View {
        let held = rows[day] ?? [], titles = held.count > most ? most - 1 : held.count, isToday = day == today
        let height: CGFloat = narrow ? 52 : 28 + 17 * CGFloat(most)
        return Button { pick(day) } label: {
            VStack(alignment: narrow ? .center : .leading, spacing: 2) {
                Text(verbatim: String(number)).font(.callout.monospacedDigit().weight(isToday ? .bold : .regular))
                    .foregroundStyle(isToday ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)).frame(height: 18)
                if narrow {
                    if !held.isEmpty { Text(verbatim: String(held.count)).font(.caption).foregroundStyle(.secondary) }
                } else {
                    ForEach(held.prefix(titles)) { entry($0) }
                    if held.count > titles { Text(verbatim: "+\(held.count - titles)").font(.caption).foregroundStyle(.secondary).frame(height: 15) }
                }
            }
            .padding(5)
            .frame(maxWidth: .infinity, minHeight: height, alignment: narrow ? .top : .topLeading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            .overlay { if day == picked { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken(day, held, titles: titles))
        .accessibilityAddTraits(day == picked ? .isSelected : []).accessibilityIdentifier("external.meeting-day")
    }
    /// Speak just the preview while moving between days. Picking a day gives every row below.
    private func spoken(_ day: String, _ held: [CalendarEvent], titles: Int) -> String {
        var parts: [String] = [monthDayShown(day)]
        if day == today { parts.append(S.notesDayToday()) }
        for meeting in held.prefix(titles) { parts.append(label(meeting, saved: recorded(meeting.id))) }
        if held.count > titles { parts.append(S.meetingsDayMore(String(held.count - titles))) }
        return parts.joined(separator: ", ")
    }
    private func label(_ meeting: CalendarEvent, saved: Bool) -> String {
        meetingTime(meeting.startMs) + " " + meeting.title + (saved ? ", " + S.meetingsRecorded() : "")
    }
    /// A double edge marks a recorded call even without colour. Both edges leave the same space for the title.
    private func entry(_ meeting: CalendarEvent) -> some View {
        let saved = recorded(meeting.id)
        return HStack(spacing: saved ? 2 : 4) {
            if saved {
                HStack(spacing: 2) { Rectangle(); Rectangle() }.foregroundStyle(.tint).frame(width: 4)
            } else {
                Rectangle().fill(.tertiary).frame(width: 2)
            }
            if wide { Text(meetingTime(meeting.startMs)).monospacedDigit().foregroundStyle(.secondary).fixedSize() }
            Text(meeting.title).lineLimit(1)
        }
        .font(.caption).frame(height: 15).help(label(meeting, saved: saved))
    }
}

/// The weekdays' short names, Sunday first, in the locale of the page's other dates.
private func weekdayNames() -> [String] {
    var calendar = Calendar(identifier: .gregorian); calendar.locale = startShownLocale()
    return calendar.shortStandaloneWeekdaySymbols
}
/// A day, `YYYY-MM-DD`, read and written in GMT, so no time zone moves it.
private func dayText(_ day: String, _ style: Date.FormatStyle) -> String {
    (try? Date(day, strategy: .iso8601.year().month().day()).formatted(style)) ?? day
}
/// R16: a month's name with its year, with a capital as a heading has.
func monthShown(_ month: MeetingMonth) -> String {
    let name = dayText(month.days(firstDay: 1).days[0], Date.FormatStyle(locale: startShownLocale(), timeZone: .gmt).month(.wide).year())
    return name.prefix(1).uppercased() + name.dropFirst()
}
/// R16: a day of the month in full, its weekday with it.
func monthDayShown(_ day: String) -> String { dayText(day, Date.FormatStyle(date: .complete, time: .omitted, locale: startShownLocale(), timeZone: .gmt)) }
