# Import audio or video

A sound or video file made into a note on Windows, decoded and transcribed as a recording is: the title rule in `apps/windows/crates/delia-core/src/import.rs`, the decoding in `apps/windows/crates/delia-audio/src/import.rs`, the note in `Notes::import` of `apps/windows/crates/delia-notes/src/lib.rs` and the temp file in `apps/windows/crates/delia-store/src/notes.rs`, the queue, the Open dialog and the drop in `apps/windows/shell/src/import.rs`, the page's part in `apps/windows/ui/src/components/Import.svelte` with its state in `apps/windows/ui/src/lib/import.ts`, the file types in `shared/config/import.json` and the fixtures in `shared/fixtures/import/`.

## What the user sees

- On Windows, the Notes page has Import audio or video… under Record, and says a file can be dropped on the window too. Each file becomes a note named after it, at the time the file was made, which opens when it is made and is then transcribed as a recording is; the page says which file is being imported and how many wait, or why one could not be.

## Rules

- **R1** Import audio or video… shows Windows' Open dialog over the window, its first filter the `extensions` of `shared/config/import.json` (`import.filter`), its second every file (`import.filter-all`); the file chosen joins the imports and a cancel adds none. Files dropped on the window join them too, in the order Windows gives them; a folder is left out. Paths come from the dialog and the drop only: no command takes a path from the page. A debug build with `DELIA_TEST_IMPORT` set takes that file in place of the dialog, so a run check needs no input; a release build never reads it.
- **R2** The note's title is the file's name without its last extension, trimmed: the text before its last `.` when that text is not blank, else the whole name; a blank name gives the title a recording gets (`notes.title-default`). Its start is the earlier of the file's creation and last change, as a copy keeps the change time and a download the creation time, else now, and its local start is that time on the computer's clock, by its time zone's rules of that year (`YYYY-MM-DD HH:MM`).
- **R3** The file's first audio stream is read by Media Foundation's source reader as 32-bit float at the file's own rate and channels, each buffer placed on the stream's timeline as Media Foundation times it, a gap before it silence, written a second at a time, and what overlaps the sound already written, as an encoder's lead-in before zero, left out, mixed to mono by averaging its channels, resampled to 16 kHz as a recording's sound is ([Recording and transcription](recording.md) R13) and written as a 16 kHz mono WAV to a temp file in the notes folder, which no listing reads and the next launch removes. Then the note's folder is made, its note saved as processing with the computer's sound as its one source, the WAV moved in as `system.wav`, and the note is transcribed as a stopped recording is: its words as the others', its people from the diarizer when it is installed (recording R33), waiting for the engine when it is not (recording R30). It takes its place in the list by its start, as the next launch lists it (note R7). Its sound is kept as a recording's is, so a file older than the days kept (recording R43) loses its sound once its note is ready.
- **R4** A Windows without Media Foundation, as an N edition without the Media Feature Pack (`import.error.unavailable`): its functions are looked up in System32 when an import starts, never linked, so Delia starts and records without them. A file with no audio stream (`import.error.no-audio`), one that is protected (`import.error.protected`), one Windows cannot read with what it has, with Media Foundation's code, or whose rate is over `maxSampleRate` (`import.error.unreadable`), one whose sound as that WAV would not fit in the free space of the data folder's volume, by the length the file gives before anything is written and by what is written while it is decoded (`import.error.disk`), and a write or save that fails (`import.error.save`) make no note and leave nothing behind, the temp file included.
- **R5** One file is imported at a time, in the order they came, on a thread of its own, so the window and a recording go on meanwhile; the window shows Notes when an import starts, as a file can be dropped on any page, and each new note opens when it is made. The window hears `import-changed` with `{"importing", "waiting", "error"}`: the name of the file being imported or null, how many wait after it, and why the last one that failed did, or null; a file that joins clears the error. The page shows the file under way (`notes.importing`) and how many wait (`notes.import-waiting`), and the error; it listens before its first read (`import_get`) and keeps what it heard over a read that answers later.

## Settings and defaults

`shared/config/import.json`:

| Key | Default | Meaning |
|---|---|---|
| `maxSampleRate` | 384000 | The highest rate a file's sound is read at; a file that claims more is not read (R4). |
| `extensions` | mp3, m4a, aac, wav, wma, flac, mp4, m4v, mov, wmv, avi, mkv | The Open dialog's first filter (R1); any other file can still be chosen under every file, or dropped, and is read when Windows can. |

## Fixtures

`shared/fixtures/import/titles.json`, replayed by the Windows tests; the Mac has it pending: `{"rules", "cases": [{"name", "file", "expected"}]}`, `expected` null for no title.

## Code

- Windows: R2's title in `import_title` of `apps/windows/crates/delia-core/src/import.rs`, tested against the fixture in `apps/windows/crates/delia-core/tests/import_fixtures.rs`; R3's and R4's decoding in `import_file` of `apps/windows/crates/delia-audio/src/import.rs`, tested there; the note in `Notes::import` of `apps/windows/crates/delia-notes/src/lib.rs`, tested in `apps/windows/crates/delia-notes/tests/runner.rs`; the temp file in `NoteStore::import_temp`, removed by `NoteStore::open`, in `apps/windows/crates/delia-store/src/notes.rs`; R1's dialog and drop, R2's start and R5's queue in `apps/windows/shell/src/import.rs`, the drop received in `apps/windows/shell/src/lib.rs` and the local start in `local_stamp_at` of `apps/windows/shell/src/notes.rs`; the page's part in `apps/windows/ui/src/components/Import.svelte` and `apps/windows/ui/src/lib/import.ts`, tested in `apps/windows/ui/tests/import.test.ts`.
