// Spec: docs/specs/calendar.md
// Settings › Calendar (the Mac's R9): what macOS allows of the calendar, in one sentence with at most one button. Not asked:
// Show my meetings asks macOS at once. Refused or write-only: the way out in words and Open System Settings, which opens the
// Calendars pane through the link seam a check launch holds; allowed there again, Delia sees it when it becomes active, with no
// Retry. Restricted by this Mac's settings: one sentence and no button.

import SwiftUI

struct CalendarSection: View {
    let runtime: AppRuntime
    var body: some View {
        Section(S.calendarHeading()) {
            switch runtime.calendar.permission {
            case .allowed: Text(S.calendarAllowedMac())
            case .notAsked: Text(S.calendarNotAskedMac())
            case .restricted: Text(S.calendarRestrictedMac()) // this Mac's settings decide: nothing the user can change, so no button
            case .refused: Text(S.calendarRefusedMac())
            }
            CalendarButton(runtime: runtime)
        }
    }
}

/// The one button for what macOS allows of the calendar, Settings' and the Meetings page's (R9, R16): Show my meetings while
/// macOS was never asked, which asks at once; Open System Settings while it refused; none while it allows or this Mac's
/// settings decide.
struct CalendarButton: View {
    let runtime: AppRuntime
    var body: some View {
        let calendar = runtime.calendar
        switch calendar.permission {
        case .notAsked:
            Button(S.calendarShowMac()) { Task { await calendar.askNow() } }.help(S.calendarUsageMac())
        case .refused:
            Button(S.captureOpenSettings()) {
                if let url = URL(string: calendar.mac.settingsUrl) { runtime.noteSummary.openLink(url) }
            }
            .help(S.calendarUsageMac())
        case .allowed, .restricted:
            EmptyView()
        }
    }
}
