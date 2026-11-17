# Calendar

The calendar's rules: reading the events of a Google Calendar answer, the event a recording takes, which events get a heads-up and when a recording takes the event's title. The rules in `apps/windows/crates/delia-core/src/calendar.rs`, the reading of an answer in `apps/windows/crates/delia-net/src/calendar.rs`, the endpoints, timings and limits in `shared/config/calendar.json` and the fixtures in `shared/fixtures/calendar/`.

Windows implements these rules, replayed against the fixtures; no app reads a calendar yet ([phase 4 plan](../../plans/2026-11-17-phase-4-windows-people-calendar.md)). The Mac has none of it yet (`shared/fixtures/pending.json`).

## Rules

- **R1** An event's start and end are RFC 3339 times with an offset, `2026-11-18T10:00:00+01:00` or `…Z`, `T` and `Z` in either case, with an optional fraction whose first three digits are milliseconds; a date alone, a time without an offset and a value out of range are no time. The events of an `events.list` answer are its `items` that have an `id`, a `summary` that is not blank, taken without its leading and trailing whitespace, a `start.dateTime` and an `end.dateTime` that are times, the end after the start (an all-day event has only dates), a `status` that is not `cancelled`, and no attendee who is the user (`self`) with `responseStatus` `declined`, in the answer's order. An event has a conference link when it has a `hangoutLink`, a `conferenceData.entryPoints` entry with a `uri`, or a `location` that names one of `conferenceHosts`. Its attendees are the answer's, without the user and without rooms (`resource`), each by its `displayName` when that is not blank and else by its email before the `@`, the first `maxAttendees` of them; its agenda is the first `maxAgendaChars` characters of its `description`, or nothing.
- **R2** A recording at `now` takes the event under way or starting within `leadMinutes`, `start − lead ≤ now < end`: one with a conference link first, then the one whose start is closest to now, then the earlier start; none when no event is in that window.
- **R3** At `now`, the events starting within `headsUpMinutes`, `start − headsUp ≤ now < start`, get a heads-up, by start, each once: an event warned of already gets none again, nor does one under way.
- **R4** A recording takes its event's title only while it still has the title Record gave it; a title the user typed, before the event was looked up or while it was, stays.

## Settings and defaults

`shared/config/calendar.json`:

| Key | Default | Meaning |
|---|---|---|
| `google.authUrl`, `google.tokenUrl`, `google.revokeUrl`, `google.eventsUrl`, `google.scope` | Google's OAuth and Calendar endpoints, the read-only events scope | Where a connected calendar is read. |
| `leadMinutes` | 10 | How far ahead a recording takes an event that has not started (R2). |
| `headsUpMinutes` | 2 | How long before an event starts its heads-up comes (R3). |
| `refreshMinutes` | 10 | How often a connected calendar is read. |
| `maxAttendees`, `maxAgendaChars` | 30, 2000 | How many attendees and how much of the description an event keeps (R1). |
| `conferenceHosts` | Meet, Zoom, Teams, Webex | The hosts a location names when it is a conference link (R1). |

## Fixtures

`shared/fixtures/calendar/`, replayed by the Windows tests; the Mac has them pending:

- `time.json` (R1): `{"rules", "cases": [{"text", "ms"}]}`, `ms` null for no time.
- `events.json` (R1): `{"rules", "conferenceHosts", "maxAttendees", "maxAgendaChars", "cases": [{"name", "answer", "events"}]}`, an answer and the events read from it, with its own limits so a change of the shipped config changes no case.
- `rules.json` (R2 to R4): `choice` cases (`leadMinutes`, `nowMs`, `events`, the `chosen` id or null), `headsUp` cases (`headsUpMinutes`, `nowMs`, `warned`, `events`, the `due` ids) and `titles` cases (`current`, `given`, `event`, the `title` taken or null).

## Code

- Windows: the times, the choice, the heads-up and the title (R1 to R4) in `apps/windows/crates/delia-core/src/calendar.rs`, with their fixture test in `apps/windows/crates/delia-core/tests/calendar_fixtures.rs`; the events of an answer (R1) in `events` of `apps/windows/crates/delia-net/src/calendar.rs`, with its fixture test in `apps/windows/crates/delia-net/tests/calendar_fixtures.rs`.
