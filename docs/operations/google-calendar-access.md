# Calendar access

Connect a calendar on Windows, by Google sign-in or by private link, and identify access that needs an administrator. Start in `apps/windows/shell/src/calendar.rs`.

Use this page when consent or sign-in fails before events can load. Verify the selected Google account and its Workspace policy before debugging event parsing. Mac uses the system calendar path instead; see [Calendar](../specs/calendar.md).

The Windows shell signs in to Google with the user's own OAuth client and reads their primary calendar's events with the read-only scope `calendar.events.readonly` ([Calendar](../specs/calendar.md) R7 to R9). Delia ships no OAuth client: the user makes a desktop app client in a Google Cloud project with the Google Calendar API turned on, and in a Workspace the admin may have to allow it. The user pastes its ID and secret into Settings › Calendar, clicks Save client, then Connect Google Calendar, which opens the sign-in in their browser. The Mac uses no Google Calendar: it reads macOS Calendar through EventKit once macOS allows it, and needs none of this ([Calendar](../specs/calendar.md) R9).

When the Workspace admin does not allow the client, or the calendar is Outlook's or another provider's, connect it by its private link instead, which needs no client and no admin approval ([Calendar](../specs/calendar.md) R13 to R15). In Settings › Calendar, under Connect with a private link, paste one of:

- Google Calendar's secret address: Settings › the calendar under Settings for my calendars › Integrate calendar › Secret address in iCal format. In a Workspace the admin's sharing settings can hide it.
- Outlook's ICS link: Settings › Calendar › Shared calendars › Publish a calendar, with the calendar and Can view all details, then Publish and copy the ICS link. In a work account the admin can turn publishing off.
- Any other calendar's iCalendar address over `https`; a `webcal` address is read as `https`.

Then click Save link. Anyone with the link can read the calendar, so Delia keeps it only in Credential Manager and shows only its host; Remove link forgets it, and resetting the secret address in Google or unpublishing in Outlook ends the old link for everyone. One calendar is connected at a time: remove the link before connecting Google, or disconnect Google before saving a link.

With a calendar connected, a recording takes the title of the event under way or about to start, Home lists the day's remaining meetings, and the Meetings page shows the days before and after ([Calendar](../specs/calendar.md) R10, R11, R16).

## Source reference

What a calendar connection on Windows needs from the user and their Google Workspace or Outlook, by Google sign-in or by private link, for `apps/windows/shell/src/calendar.rs`, `apps/windows/crates/delia-net/src/link.rs`, `apps/windows/ui/src/components/CalendarSettings.svelte` and `shared/config/calendar.json`.
