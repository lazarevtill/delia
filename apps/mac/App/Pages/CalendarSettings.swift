// Spec: docs/specs/calendar.md
// Settings › Calendar (the Mac's R9): what macOS allows of the calendar, in one sentence with at most one button. Not asked:
// Show my meetings asks macOS at once. Refused, restricted or write-only: Open System Settings opens the Calendars pane through
// the link seam a check launch holds; allowed there again, Delia sees it when it becomes active, with no Retry.

import SwiftUI

struct CalendarSection: View {
    let runtime: AppRuntime
    var body: some View {
        let calendar = runtime.calendar
        Section(S.calendarHeading()) {
            switch calendar.permission {
            case .allowed:
                Text(S.calendarAllowedMac())
            case .notAsked:
                Text(S.calendarNotAskedMac())
                Button(S.calendarShowMac()) { Task { await calendar.askNow() } }.help(S.calendarUsageMac())
            case .refused:
                Text(S.calendarRefusedMac())
                Button(S.captureOpenSettings()) {
                    if let url = URL(string: calendar.mac.settingsUrl) { runtime.noteSummary.openLink(url) }
                }
                .help(S.calendarUsageMac())
            }
        }
    }
}
