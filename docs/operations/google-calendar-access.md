# Calendar access

Connect Google Calendar on Windows and identify access that needs an administrator. Start in `apps/windows/shell/src/calendar.rs`.

Use this page when consent or sign-in fails before events can load. Verify the selected Google account and its Workspace policy before debugging event parsing. Mac uses the system calendar path instead; see [Calendar](../specs/calendar.md).

The Windows shell signs in to Google with the user's own OAuth client and reads their primary calendar's events with the read-only scope `calendar.events.readonly` ([Calendar](../specs/calendar.md) R7 to R9). Delia ships no OAuth client: the user makes a desktop app client in a Google Cloud project with the Google Calendar API turned on, and in a Workspace the admin may have to allow it. The user pastes its ID and secret into Settings › Calendar, clicks Save client, then Connect Google Calendar, which opens the sign-in in their browser. The Mac uses no Google Calendar: it reads macOS Calendar through EventKit once macOS allows it, and needs none of this ([Calendar](../specs/calendar.md) R9).

With a calendar connected, a recording takes the title of the event under way or about to start, and Home lists the day's remaining meetings ([Calendar](../specs/calendar.md) R10, R11).

## Source reference

What a Google Calendar connection on Windows needs from the user and their Google Workspace, for `apps/windows/shell/src/calendar.rs`, `apps/windows/ui/src/components/CalendarSettings.svelte` and `shared/config/calendar.json`.
