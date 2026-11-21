// Spec: docs/specs/calendar.md
// The calendar's one seam (the Mac's R9): every check launch reads the stand-in, and only a launch that is no check launch
// makes the real one, so no check reads the owner's calendar or raises macOS's dialog.

/// The fake for every check launch (`isCheckLaunch`); else `real()`, which `DeliaApp` gives as `{ EventKitSource() }`.
@MainActor func calendarSource(launch: [String], real: () -> any CalendarSource) -> any CalendarSource {
    isCheckLaunch(launch) ? FakeCalendarSource() : real()
}
