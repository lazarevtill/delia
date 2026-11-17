# Calendar access

What a Google Calendar connection needs from the user and their Google Workspace, for `apps/windows/shell/src/calendar.rs`, `apps/windows/ui/src/components/CalendarSettings.svelte` and `shared/config/calendar.json`; `apps/mac/App` has no calendar screen.

The Windows shell signs in to Google with the user's own OAuth client and reads their primary calendar's events with the read-only scope `calendar.events.readonly` ([Calendar](../specs/calendar.md) R7 to R9). Delia ships no OAuth client: the user makes a desktop app client in a Google Cloud project with the Google Calendar API turned on, and in a Workspace the admin may have to allow it. The user pastes its ID and secret into Settings › Calendar and clicks Connect, which opens the sign-in in their browser. The Mac reads no calendar.

Windows names a new recording with `notes.title.default` from `shared/strings/catalog.json`, using the local month, day and time in `apps/windows/shell/src/notes.rs`. It does not use a calendar event or meeting-app name. Home shows Record and setup progress, with no upcoming meetings.

Mac Home shows setup progress. Its Notes page is empty and it has no recording action. [Mac](../platforms/mac.md) describes the available screens.
