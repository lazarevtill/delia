# People and the meeting

Who was in a call, what it was for and the calendar event it was: a note's meeting file in `apps/windows/crates/delia-store/src/meeting_file.rs`, read and written by `apps/windows/crates/delia-store/src/notes.rs`, its limits in `shared/config/people.json` and the fixtures in `shared/fixtures/people/`.

Windows reads and writes the file, replayed against the fixtures, and the note page edits its people; no calendar fills it yet ([phase 4 plan](../../plans/2026-11-17-phase-4-windows-people-calendar.md)). The Mac has none of it yet (`shared/fixtures/pending.json`).

## What the user sees

- Every note shows People above My notes: each person, with × to remove them, and Add person, a field that adds what is typed on Return.

## Rules

- **R1** A note's meeting file is `notes/<id>/meeting.json`, beside its note file, whose schema it leaves as it is: `{"version": 1, "attendees", "agenda", "event"}`. `attendees` are at most `maxAttendees` names, each not blank, without leading or trailing whitespace, at most `maxNameChars` characters and different from the others ignoring case; `agenda` is null or text that is not blank and at most `maxAgendaChars` characters; `event` is null or the calendar event the call was, `{"id", "startMs", "endMs"}`, with an id and an end after its start. No other key is taken. It is written whole, as indented JSON with a final newline, through a temp file as the note file is; a file the reader would refuse is never written, and the earlier one stays.
- **R2** A missing meeting file is none. One this version cannot read is renamed to `meeting.json.bad`, replacing an earlier one, and is none; one a newer version wrote is left as it is, read as none and never written over, as the summary file is ([Summary and follow-ups](summary.md) R11). A reader that changes nothing, as the local MCP server, reads such a file as none and leaves it in place.
- **R3** The note page shows the call's people (`people.heading`), each with Remove (`people.remove`), and Add person (`people.add`), a field that adds what is typed on Return, without its leading and trailing whitespace; a blank name or one already there, ignoring case, adds nothing, and one longer than `maxNameChars` or past `maxAttendees` is refused, saying so (`people.error.too-long`, `people.error.too-many`). The page offers no change before it has read the file, so a list not read yet never replaces the saved one. Each change is saved at once, in the order made, to the note it was made in, also when another note opens meanwhile, and the page then shows what was saved. A change outlives the page that made it: a page opening on the note before it is saved shows it and hears how it ended, its failure said and the saved list then shown, and the window's close waits for every change queued, as for My notes ([Note file](note.md) R12); a save that fails says why and shows the file as it is. The shell takes the list again before it saves: each name without its leading and trailing whitespace, blank ones and repeats ignoring case dropped, the first kept, and refused past the limits; the rest of the meeting file stays as it was. A meeting file a newer version wrote shows no people and takes no change (`people.error.newer`).

## Settings and defaults

`shared/config/people.json`:

| Key | Default | Meaning |
|---|---|---|
| `maxAttendees` | 30 | The most names a meeting file holds (R1). |
| `maxNameChars` | 80 | The longest name (R1). |
| `maxAgendaChars` | 2000 | The longest agenda (R1). |

## Fixtures

`shared/fixtures/people/`, replayed by the Windows tests; the Mac has them pending:

- `file/` (R1, R2): `valid/` files in their canonical form, each read and written back byte for byte; `invalid/` files, one fault each, each set aside by a read that may and left in place by one that changes nothing; and `newer.json`, version 2, left alone.

## Code

- Windows: the file (R1) in `apps/windows/crates/delia-store/src/meeting_file.rs`, read and written (R2) by `NoteStore::load_meeting`, `NoteStore::read_meeting` and `NoteStore::save_meeting` in `apps/windows/crates/delia-store/src/notes.rs`, through the side-file reading the summary file shares (`Side`), with its fixture test in `apps/windows/crates/delia-store/tests/meeting_file_fixtures.rs`; the page's people (R3) in `apps/windows/ui/src/components/People.svelte`, with its list rules in `apps/windows/ui/src/lib/people.ts`, tested in `apps/windows/ui/tests/people.test.ts`, and the commands in `apps/windows/shell/src/people.rs`, tested there.
