# Phase 4 on Windows: people, Ask anything, calendar and home

**Goal:** a call knows who was in it and what it was for, the user can ask a question across the saved calls, and with Google Calendar connected the home lists today's meetings, warns before one starts and names the recording after it (design §7.2, §7.4, §7.5).

**Specs:** `docs/specs/people.md` (attendees, agenda, speaker names), `docs/specs/ask.md` (Ask anything and the pre-meeting brief) and `docs/specs/calendar.md` (event choice, heads-up, Google), each landing with its first task, with its fixtures in a new area pending for the Mac; the design is `plans/delia-design.md` §7.2, §7.4, §7.5.

## Global constraints

- **Only on a click:** Ask anything, the brief and Connect. The calendar refresh is the one background task this phase adds, and it runs only while a calendar is connected (AGENTS.md anti-goals).
- **What leaves the computer:** a question goes, with the calls it names before the click, only to the summary engine the user chose; calendar reads carry no call content. The AGENTS.md data list and `docs/architecture/privacy.md` change in the commit that adds each flow; the intro's "neither app reads calendars" changes with the first calendar read.
- **Secrets:** the Google client's id and secret and the refresh token only in Credential Manager; the access token only in memory. Tests use throwaway targets.
- **Endpoints and timings** in `shared/config/calendar.json`; a loopback Google for tests is set in code by the test, never reachable from `settings.json`.
- **The browser:** Connect opens the user's browser through one seam the hidden-desktop check replaces, so the check makes the redirect itself.
- **Data shape (my call, for the owner to check):** attendees, the agenda and the event live in a sidecar `notes/<id>/meeting.json`, as the summary does (`summary.json`), so `note.json` and its schema, which the Mac reads, stay as they are; the calendar's title goes into the note's own `title`.
- **UI state** in `ui/src/lib/*.ts` with node tests before each component, as the summary pages taught (six review rounds on untested component state).
- **The Mac:** each new area pending in `shared/fixtures/pending.json` until its session builds it (EventKit, design §7.2).

## Tasks

1. **Rules and fixtures, no I/O:** `calendar.md` R1–R3 in `delia-core` with `shared/fixtures/calendar/`.
   - **Event choice:** only timed events that are not cancelled and not declined, with `start − lead ≤ now < end`. Events with a conference link come first, then the start closest to now.
   - **Heads-up window:** which events get one at `now`, once each.
   - **Title precedence:** the calendar's title over a generated one, never over a title the user typed, also one typed while the lookup ran.
2. **Windows parity first:** the Mac's title edit, speaker rename and line edit (note R18 to R20) on Windows, with the edited mark Re-transcribe asks about; where that mark lives (a `note.json` schema bump the Mac also reads, or a side file) is the owner's call before this starts.
3. **The meeting file and people:** `people.md`.
   - **Done:** the file itself (R1, R2), read and written as the summary file is.
   - **The file:** `meeting.json` read and written as `summary.json` is: atomic, a newer version left alone, a broken one set aside.
   - **The note page:** editable attendees.
   - **Speaker rename:** offers the attendees.
   - **The summary request:** gains attendees and agenda (summary R1 already names them).
4. **Ask anything:** `ask.md`, on the summary runner and the fake engine.
   - **What goes:** the page names which calls go and to which host before the click, within the engine's `maxRequestChars`: the newest ready calls' summaries and My notes first, transcripts only when they fit.
   - **The answer:** shown with the calls it used, each with Copy.
   - **Docs:** the AGENTS.md data list in the same commit.
5. **Speaker name suggestions:** the summary may suggest a name for a speaker label, shown as "Ana Ruiz?" and applied only with a click; never on its own, never for the user's own microphone.
6. **Google connect and refresh,** against a fake Google on `127.0.0.1`.
   - **The client:** bring-your-own, its id and secret typed in Settings.
   - **Sign-in:** a loopback redirect with PKCE and `state`.
   - **Scope:** read only.
   - **Refresh:** every `refreshMinutes` while connected, the access token kept in memory until it expires.
   - **Errors:** `invalid_grant` clears the stored token and shows not connected; a sign-in abandoned, denied or with the wrong `state` stores nothing.
7. **Home and the heads-up:**
   - today's upcoming meetings, with Record;
   - a heads-up in the pill before a meeting starts;
   - a recording takes its title, attendees and agenda from the current event (R3 precedence).
8. **The pre-meeting brief on click:** from the attendees and the earlier calls with them, through Ask anything's request.
9. **Owner checks:**
   - a live Google connection with the owner's client and the IT approval (design §7.2);
   - a live question with the owner's engine;
   - the Phase 3 owner checks still open.

## Review focus

- **Two overlapping events,** one declined or a free-time block beside the real call: the accepted event with the conference link names the note.
- **A refresh token revoked or expired:** the recording still starts with its generated title, the token is cleared, and Settings says not connected.
- **The user renames the note while the lookup runs:** the user's title stays.
- **A question over more calls than the engine takes:** the newest calls go and the page says how many were left out, never a cut call.
- **No calendar connected:** no timer runs, and the home shows no meetings and no error.
