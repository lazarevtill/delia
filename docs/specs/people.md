# People and the meeting

Who was in a call, what it was for and the calendar event it was: on Windows a note's meeting file in `apps/windows/crates/delia-store/src/meeting_file.rs`, read and written by `apps/windows/crates/delia-store/src/notes.rs`; on the Mac its rules in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Meeting.swift`; its limits in `shared/config/people.json` and the fixtures in `shared/fixtures/people/`.

Windows reads and writes the file, replayed against the fixtures, the note page edits its people, and a recording that takes a calendar event fills it ([phase 4 plan](../../plans/2026-11-17-phase-4-windows-people-calendar.md)). The Mac reads, checks and writes the file by the same rules, replayed against the same fixtures, with what an event brings; it fills the file from an event with the calendar ([Mac calendar plan](../../plans/2026-11-20-phase-4-mac-calendar.md)).

## What the user sees

- Every note shows People above My notes: each person, with × to remove them, and Add person, a field that adds what is typed on Return. A recording of a calendar event starts with the event's people and agenda.

## Rules

- **R1** A note's meeting file is `notes/<id>/meeting.json`, beside its note file, whose schema it leaves as it is: `{"version": 1, "attendees", "agenda", "event"}`. `attendees` are at most `maxAttendees` names, each not blank, without leading or trailing whitespace, at most `maxNameChars` characters and different from the others ignoring case; `agenda` is null or text that is not blank and at most `maxAgendaChars` characters; `event` is null or the calendar event the call was, `{"id", "startMs", "endMs"}`, with an id and an end after its start. No other key is taken. It is written whole, as indented JSON with a final newline, through a temp file as the note file is; a file the reader would refuse is never written, and the earlier one stays.
  Mac: a character is a Unicode scalar, as Rust's `char`, and white space is Unicode's `White_Space`, as Rust trims (`whiteSpaceTrimmed`). Names are compared after Foundation's lowering with no locale (`lowercased(with: nil)`), which lowers a final sigma as Rust's `to_lowercase` does, and then scalar by scalar, never with Swift's `==`, which holds a composed and a decomposed “é” equal where Rust does not, so a file Windows wrote with both reads. The file is read as Windows' serde reads it: a number with a fraction or a boolean is not a whole number, and an agenda or an event left out is none. It is written by hand in R1's key order, two spaces deep, non-ASCII as it is, so a valid file writes back byte for byte (`MeetingFile.encoded`).
- **R2** A missing meeting file is none. One this version cannot read is renamed to `meeting.json.bad`, replacing an earlier one, and is none; one a newer version wrote is left as it is, read as none and never written over, as the summary file is ([Summary and follow-ups](summary.md) R11). A reader that changes nothing, as the local MCP server, reads such a file as none and leaves it in place.
- **R3** The note page shows the call's people (`people.heading`), each with Remove (`people.remove`), and Add person (`people.add`), a field that adds what is typed on Return, without its leading and trailing whitespace; a blank name or one already there, ignoring case, adds nothing, and one longer than `maxNameChars` or past `maxAttendees` is refused, saying so (`people.error.too-long`, `people.error.too-many`). The page offers no change before it has read the file, so a list not read yet never replaces the saved one. Each change is saved at once, in the order made, to the note it was made in, also when another note opens meanwhile, and the page then shows what was saved; once it is saved, the window hears `meeting-changed` with the note's id. A change outlives the page that made it: a page opening on the note before it is saved shows it and hears how it ended, its failure said and the saved list then shown, and the window's close waits for every change queued, as for My notes ([Note file](note.md) R12); a save that fails says why and shows the file as it is. The shell takes the list again before it saves: each name without its leading and trailing whitespace, blank ones and repeats ignoring case dropped, the first kept, and refused past the limits; the rest of the meeting file stays as it was. A meeting file a newer version wrote shows no people and takes no change (`people.error.newer`).
- **R4** A recording that takes a calendar event ([Calendar](calendar.md) R10) fills its note's meeting file: the event's people when the file has none, by R1's rules (each without its leading and trailing whitespace, blank ones, repeats ignoring case and ones longer than `maxNameChars` dropped, the first `maxAttendees`), its agenda when the file has none (none when blank, else its first `maxAgendaChars` characters), and `event`, the event's id, start and end, replacing an earlier one. People and an agenda a draft already holds stay. A file a newer version wrote stays as it is, and a failure to save leaves the recording going. A note page showing the note's people then shows the ones the event brought, unless a change of its own is still to save (R3).

## Settings and defaults

`shared/config/people.json`:

| Key | Default | Meaning |
|---|---|---|
| `maxAttendees` | 30 | The most names a meeting file holds (R1). |
| `maxNameChars` | 80 | The longest name (R1). |
| `maxAgendaChars` | 2000 | The longest agenda (R1). |

## Fixtures

`shared/fixtures/people/`, replayed by the Windows tests and the Mac's DeliaCore tests:

- `file/` (R1, R2): `valid/` files in their canonical form, each read and written back byte for byte; `invalid/` files, one fault each, each set aside by a read that may and left in place by one that changes nothing; and `newer.json`, version 2, left alone.
- `event.json` (R4): `{"rules", "limits", "cases": [{"name", "file", "event", "expected"}]}`, a meeting file, the event a recording took (`id`, `startMs`, `endMs`, `attendees`, `agenda`) and the file it makes, with its own limits so a change of the shipped config changes no case.

## Code

- Windows: the file (R1) in `apps/windows/crates/delia-store/src/meeting_file.rs`, read and written (R2) by `NoteStore::load_meeting`, `NoteStore::read_meeting` and `NoteStore::save_meeting` in `apps/windows/crates/delia-store/src/notes.rs`, through the side-file reading the summary file shares (`Side`), with its fixture test in `apps/windows/crates/delia-store/tests/meeting_file_fixtures.rs`; what an event brings (R4) in `with_event` of the same file, saved by `take_event` in `apps/windows/shell/src/people.rs`; the page's people (R3) in `apps/windows/ui/src/components/People.svelte`, with its list rules in `apps/windows/ui/src/lib/people.ts`, tested in `apps/windows/ui/tests/people.test.ts`, and the commands in `apps/windows/shell/src/people.rs`, tested there.
- Mac: R1's file, R3's change and R4's event in `MeetingFile` of `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Meeting.swift`, tested against the fixtures in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/MeetingFileTests.swift`.
