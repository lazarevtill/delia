# Calendar access

Calendar support is absent from `apps/windows/shell`, `apps/windows/ui`, `apps/mac/App` and `shared/config/`.

Neither app reads calendars. There is no OAuth client, calendar scope, credential storage, EventKit reader, calendar refresh or calendar connection screen. Granting access in Google Workspace or macOS does not enable a Delia feature.

Windows names a new recording with `notes.title.default` from `shared/strings/catalog.json`, using the local month, day and time in `apps/windows/shell/src/notes.rs`. It does not use a calendar event or meeting-app name. Home shows Record and setup progress, with no upcoming meetings.

Mac Home shows setup progress. Its Notes page is empty and it has no recording action. [Mac](../platforms/mac.md) describes the available screens.
