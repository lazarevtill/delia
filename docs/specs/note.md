# Note file

The Windows note schema, My notes and Markdown export in `apps/windows/crates/delia-store`, `apps/windows/crates/delia-core`, `apps/windows/crates/delia-notes`, `apps/windows/shell` and `apps/windows/ui`, with Windows fixtures in `shared/fixtures/note/` and the save delay in `shared/config/notes.json`, and the Mac note contracts in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift`, transcript speakers and lines built by `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Transcript.swift`, codec and store in `apps/mac/Packages/DeliaKit/Sources/DeliaStore`, app consumer in `apps/mac/App/RecordingController.swift`, the Mac Markdown export in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Markdown.swift` with its test `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/ExportTests.swift`, and fixtures in `shared/fixtures/mac-note/`.

The Mac app's RecordingController uses NoteStore to create a note before capture, or to attach a draft (R16), enroll sources, persist recording status and the Stop boundary, recover interrupted recordings at launch and sweep retained audio. The package provides the note codec and store described below, including the run, language and live-line operations of [Recording and transcription](recording.md), which the app's transcription coordinator calls. The Mac app has no note editor or export; DeliaCore's `markdownExport` follows R4, but nothing in the Mac app calls it. User-facing behaviour and the unqualified schema/rules below describe Windows.

## What the user sees

- The Notes page lists loaded notes newest first and puts a new recording first, each with its title, local start time, length in minutes and status (R7).
- When some notes could not be opened, the page says how many, below the list (R6).
- A selected note shows its title, start time and length, its warnings, its progress while it is transcribed, and its transcript: each line with its speaker and time. A ready note in which no word was heard says so.
- A draft, the note the first run opens on, is listed as "Not recorded yet" with its start time and no length, and opens with the cursor in My notes; Record records into it (R13, R14).
- A selected note, in any status, has My notes: a plain text editor whose text is saved into the note as the user types (R11, R12). A save that fails says why below it, and the text stays.
- A note with an error shows it. A failed note has Retry, unless its error is `audio-missing`.
- A ready note has Export as Markdown (R4, R9), with the user's My notes before the transcript, and, while its audio is kept, Re-transcribe with a choice of Auto or Russian ([Recording and transcription](recording.md) R32).

## Schema

The Windows schema is shown below. Its writer emits keys in this order, with `schemaVersion` 3. The reader accepts other key orders and whitespace, and version 1 and 2 files: version 1 has no `myNotes`, and neither has the status `draft` (R10). All other keys are required, and numeric fields accept only integers. Unix times are signed 64-bit values, line times are unsigned 64-bit values, and colour indices are unsigned 32-bit values.

| Key | Type | Meaning |
|---|---|---|
| `schemaVersion` | integer, `3`; `1` and `2` are read too | format version |
| `id` | string matching `[0-9a-z-]{1,64}` | equals the folder name |
| `title` | string | |
| `startMs` | integer | Unix ms when recording started; in a draft, when the draft was made (R13) |
| `endMs` | integer or null | Unix ms when it stopped |
| `startLocal` | string | local start time, `YYYY-MM-DD HH:MM` |
| `status` | `draft`, `recording`, `processing`, `ready` or `failed`; `draft` not in versions 1 and 2 | `draft`: no recording yet (R13) |
| `language` | `auto` or `ru` | meeting language of this note |
| `error` | null or `{"code", "detail"}` | `code` is one of the pipeline's error codes except `delete-failed`, which no note stores ([Recording and transcription](recording.md) R8); `detail` is a string: what Windows said, or empty; the app words the error from its code, and Delia's own reasons go to its log |
| `myNotes` | string; not in version 1 | the user's own notes, plain text kept exactly as typed, empty until they write |
| `sources` | list of `{"kind", "devices", "received", "peakPermille", "warnings"}` | `kind` is `microphone` or `system`; `devices` the device names used; `received` whether any audio arrived; `peakPermille` an integer 0–1000; `warnings` a list of `interrupted`, `disconnected`, `unavailable`, `overrun`, `write-failed` |
| `speakers` | list of `{"id", "name", "color", "isMe", "voicePrint"}` | `color` an integer 0–4294967295; `voicePrint` null or `{"model", "q15"}`, where `model` is the embedding model's sha256 and `q15` a list of integers −32767…32767 (the unit-length print × 32767, rounded) |
| `lines` | list of `{"id", "speaker", "startMs", "endMs", "text"}` | times in ms from the start of the recording; `speaker` is a speaker id |

The pipeline's error codes are listed in [Recording and transcription](recording.md#fixtures). The reader checks the print's component range, but not its length, norm or model hash format. It does not require unique speaker/line ids, validate `startLocal` as a date, or check that a draft holds no recording (R13). Names such as Me and Person 2 are automatic source/voice labels, not verified identities.

### Mac envelope

On the Mac, note.json is a single JSON object with header and body. The header holds schemaVersion, id, title, startMs, optional endMs and exact stopSamples, startLocal, status, language, sources and recorded (the explicitly enrolled source kinds). Optional captureGeneration and captureSequence identify status updates. Version 2 adds five optional header fields: languageRevision, the number of saved language changes (a missing one counts as 0); runGeneration, the id of the latest accepted transcription run, 1 to 64 ASCII letters, digits and hyphens; runSequence, that run's last saved progress sequence; liveSequence, the last saved live update's sequence; and detectedLanguage, Auto's label for the saved transcript, `ru` or `und` ([Recording and transcription](recording.md) R29). Revisions and sequences are integers of 0 or more. The envelope has no `draft` status: a Mac draft is a ready note with no enrolled source (R16). The body holds required myNotes (plain text, initially empty), optional error, speakers and lines. Shared field meanings and enum spellings in the Windows table apply except for the explicit Mac differences here. Mac nil values are omitted. The Mac writes `schemaVersion` 2 of this envelope and reads versions 1 and 2, numbered apart from the Windows schema; a higher version is newer. Windows keeps its own schema and has no compatibility requirement with this format.

DeliaCore's `buildTranscript` makes Mac speakers and lines this way, though nothing in the Mac app calls it: Me is `me` with colour 0; each person is `p<n>` with colour n − 1, numbered from 2 in a call and from 1 in a room recording, which has no Me; lines are `l1`, `l2`, … in time order ([Recording and transcription](recording.md) R18 to R21). A Mac voicePrint's `model` is the fingerprint the caller gives for the Mac embedding model; a Mac print is not comparable with a Windows print or one from another model ([Voice prints](voice-prints.md) R4). Live lines use the speakers `me` and `others` and the ids `live-<source>-<n>`, such as `live-microphone-0` or `live-system-3`: `n` is the number of the line's first word in its source, counted from 0 and never reused ([Recording and transcription](recording.md) R34).

Mac R1 uses compact JSON with sorted keys within header and body, unescaped non-ASCII and slashes, LF, and a final newline. The first line is {"header": followed by the complete encoded header and a comma; the second line is "body": followed by the body and the outer closing brace. Header size is bounded by recording.mac.headerLimitBytes. Mac R2 replays shared/fixtures/mac-note; Windows keeps shared/fixtures/note. Mac R3 rejects duplicate keys at every depth, unknown fields, non-integer numbers and the same invalid values listed above; myNotes is required. It also rejects a version 1 header holding any version 2 field, a negative revision or sequence, and a runGeneration outside its pattern. The envelope version is inspected before current-version integer/schema validation. A newer schema version with fractional fields or a different body is preserved and reported separately.

Mac R6: listing reads only the first line and reports unreadable headers; selecting a note validates its body. Retention also validates the complete note before deleting its audio; a body error preserves the audio and is reported to the caller. Launch recovery loads each recording or processing note in full; one that fails to load is reported to the caller and skipped, and the other notes are still recovered. A malformed current-version full note is moved to note.json.bad, replacing an older .bad, only after it has been read successfully. An I/O failure, a newer version or a failed quarantine never permits a replacement with defaults. Listing itself never moves files. A body error can therefore be discovered on selection, recovery or retention after its valid header appeared in the list.

Mac R10: a version 1 note is read as it is: listing and loading change nothing on disk, and its next successful save writes it as version 2, as every Mac save does.

## Rules

- **R1** A Windows note file is UTF-8 JSON in canonical form:
  - 2-space indentation, `": "` after a key and `,` at the end of a line
  - the keys in schema order
  - `[]` for an empty list and `{}` for an empty object
  - LF line ends and one final newline
  - non-ASCII characters written as themselves
  - only `"`, `\` and U+0000–U+001F escaped, as `\"`, `\\`, `\b`, `\t`, `\n`, `\f`, `\r`, and otherwise `\u00xx` with lowercase hex

  This is exactly Python's `json.dumps(value, indent=2, ensure_ascii=False) + "\n"` and Rust's `serde_json::to_vec_pretty` plus `"\n"`.
- **R2** On Windows, every file in `shared/fixtures/note/valid/` is read and written back byte-for-byte identical. Mac R1–R3 use the [Mac envelope](#mac-envelope) and its separate fixtures.
- **R3** On Windows, a file is rejected, and every file in `shared/fixtures/note/invalid/` is rejected, when any of these holds (Mac R3: [Mac envelope](#mac-envelope)):
  - it is not UTF-8 JSON
  - `schemaVersion` is missing, not an integer, or not 1, 2 or 3; a higher version reports "made by a newer Delia"
  - a key is missing or unknown, or a value has the wrong type or is a non-integer number; `myNotes` is unknown in version 1 and required from version 2; the status `draft` is unknown in versions 1 and 2
  - a key appears twice in one object, at any level
  - an enum value is unknown
  - `error.code` is `delete-failed`
  - `id` doesn't match its pattern
  - a line's `speaker` is not a speaker id, or its `endMs` is before its `startMs`
  - `peakPermille` is above 1000, or a `q15` value is out of range

  Saving a note that would be rejected is refused: nothing is written, and a note file already on disk stays as it was.
- **R4** The Markdown export is exactly the algorithm below. Each JSON fixture in `shared/fixtures/note/export/` names a valid note and the labels, and the `.md` file it names is the expected output, byte for byte.
- **R5** A note's folder name equals its `id`. A file whose `id` differs is not loaded.
- **R6** On Windows, a note file that can't be read is never changed, moved or deleted. At launch it is not listed, and the Notes page says how many notes could not be opened; R15 says what happens to a listed note whose file becomes unreadable. Mac header listing and full-note quarantine follow the [Mac envelope](#mac-envelope); a valid listed header does not prove a valid body.
- **R7** At load, notes sort by descending `(startMs, id length, id)`. The id order is numeric for the positive decimal ids Delia creates, but the reader also accepts letters and hyphens. New recordings and drafts are inserted at the front, and a draft Record records into moves there (R14), without re-sorting; a backward wall-clock change can leave the in-memory list out of timestamp order until restart.
- **R8** A new note's id is its `startMs` in decimal. While a path of that name exists, the number goes up by one.
- **R9** Export asks where to save with the Windows Save As dialog, which confirms before overwriting. The file is written whole, through a temp file `<name>.<pid>.<n>.tmp` beside it: a write that fails leaves a file it was replacing as it was, and a kill during the write can leave the temp file there, as Delia never clears the user's folders. Cancelling writes no file, and exporting never changes the stored note.
- **R10** A version 1 file has no `myNotes` and is read as a note whose My notes are empty; a version 2 file is read as it is. Loading either changes nothing on disk; the note is written as version 3 at its next save. Every file in `shared/fixtures/note/migrate/v1/` and `migrate/v2/` is a note of that version that is written as the file of the same name in `valid/`, byte for byte.
- **R11** My notes can change in a note of any status. The changed note is saved first, and memory takes it only once the save succeeded: a save that fails leaves the note in memory and on disk as it was, and says why. Every other writer of a note (the recorder's warnings, the live transcript, Stop and each run) changes only its own fields, under the same lock, so none of them undoes My notes, and each of their saves carries them.
- **R12** The My notes editor saves its text `myNotesSaveMs` after the first change not saved yet, with the text as it is then; changes in between do not push that save back. It also saves at once when it loses focus, and when it closes because another note or page is shown, so text typed just before a switch goes to its own note. One save runs at a time, in the order the changes were made. A save that fails shows why below the editor and keeps the text: in the editor, and in the page's memory when the editor closes, so the note shows it again when it is opened; the next change, focus loss or opening tries again, and nothing retries on a timer. The editor takes the note's My notes only when it opens; the note's later changes, such as live lines, leave what is being typed alone. Export as Markdown first saves the note's text not saved yet, after any save before it, and exports nothing when that save fails, saying so (`notes.my-notes.unsaved`). When the window closes, by its close button or by Quit, the page first saves every text not saved yet, one save after another, and then destroys the window; a page that has not done so within `closeSaveWaitMs` loses its window anyway, so a close never hangs.
- **R13** A draft is a note no recording has started in yet: the user's My notes and nothing else, with `endMs` and `error` null and no sources, speakers or lines. Its `startMs` and `startLocal` are when it was made, and its id comes from that `startMs` (R8). Nothing runs on a draft ([Recording and transcription](recording.md) R11).
- **R14** The first run's draft is the newest draft there is, else a new one, saved at once, so My notes save into it as into any note. Record on a draft records into it: the draft becomes the recording's note, with the recording's title, start and language, keeps its id and My notes, and moves to the front of the list; a start that fails leaves it a draft, with what was typed meanwhile ([Recording and transcription](recording.md) R25). Record anywhere else makes a new note. At launch, a draft whose My notes are empty is deleted, so a first run leaves no empty notes behind; one that cannot be deleted stays listed and goes at a later launch.
- **R15** On Windows the list holds each note's header: its id, title, start and end, local start, status, language and error code, never its sources, speakers, voice prints, lines or My notes. Loading reads and checks every note file whole (R3, R6) and keeps only its header. A note is held whole in memory only while it is recording or processing, or while its last save failed, as memory then holds what its file lacks; any other note is read from its file again when it is shown, exported, changed or run. A listed note whose file can no longer be read shows nothing and takes no change: My notes say the save failed, other changes are logged. It stays listed until the next launch counts it among the notes that could not be opened (R6). The list command adds whether each note's audio is kept ([Recording and transcription](recording.md) R32) and the engine it waits for, and copies no transcript.
- **R16** On the Mac, a draft is a note saved `ready` with no enrolled source (`recorded` empty), no `endMs`, no speakers and no lines; what it holds is its My notes. It is not Windows' draft (R13, R14), as the [Mac envelope](#mac-envelope) has no `draft` status. `NoteStore.create(status: .ready)` makes one, titled "New note" (`note.new`): the toolbar's New note and the first launch whose listing found no note make one (`NotesLibrary.newNote`), and a draft that cannot be saved is reported in the sidebar. Record on a draft attaches the recording to it (`attachCapture`): in one save the draft becomes the recording's note, with the click's start time and a new capture generation, keeping its id and My notes, and with the recording's title when its own is still "New note" (`note.new`). A note that is not a draft refuses the attach and is left as it was. When no source opens, or the capture fails before any source enrolls, `revertUnstarted` makes it the draft it was, with its title, start and sources, and the My notes typed meanwhile, instead of removing it ([Recording and transcription](recording.md) R25). It first removes the unstarted capture's WAVs, which hold no audio, so a later Record into the same draft can make them again; a removal that fails leaves the note recording, as it was. A note that has enrolled a source refuses the revert.

## Markdown export

```text
out  = "# " + title + "\n\n"
min  = max(1, (((endMs ?? startMs) - startMs) + 30000) div 60000)
out += "_" + startLocal + " · " + min + " " + labels.minutes + "_"
if speakers is not empty: out += "\n\n_" + (speaker names joined by ", ") + "_"
out += "\n"
notes = myNotes from the start of its first line holding a non-whitespace character, right-trimmed of whitespace;
        empty when it has none
if notes is not empty: out += "\n## " + labels.myNotes + "\n\n" + notes + "\n"
if lines is not empty:
  out += "\n## " + labels.transcript + "\n\n"
  out += (for each line: "**" + its speaker's name + "** (" + clock(line.startMs) + "): " + line.text) joined by "\n\n"
  out += "\n"
out  = (each line of out, split at "\n", right-trimmed of whitespace) joined by "\n"
clock(ms): s = ms div 1000; s >= 3600 ? "h:mm:ss" : "m:ss"   (75000 → "1:15", 3725000 → "1:02:05")
```

My notes come before the transcript, and only when they hold text: blank lines before and after them are dropped, the indent of their first line and the blank lines inside them are kept. No exported line ends in whitespace, even when a title, a label, a line of My notes or a transcript line does. Whitespace here is any Unicode `White_Space` character. Titles, names, My notes and transcript text are inserted without Markdown escaping.

The suggested filename keeps letters, digits and hyphens, replaces other characters with spaces, collapses and trims those spaces, then appends `.md`. An empty result uses `Delia notes.md`.

## Settings and defaults

The schema version the app writes is the constant `SCHEMA_VERSION` in `apps/windows/crates/delia-core/src/note.rs` (3); the reader also takes versions 1 and 2 (R10). It is not a user setting. The Mac envelope's version is `NoteHeader.schemaVersion` in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift` (2); the Mac reader also takes version 1 (Mac R10).

`shared/config/notes.json` holds two timings of R12:
- `myNotesSaveMs` (1000): how long after the first change not saved yet the My notes editor saves. The Windows front end reads it at build time.
- `closeSaveWaitMs` (2000): how long a window close waits for the page to save My notes before the window is destroyed anyway. The shell reads it at build time.

## Failure and privacy

- The UI offers export only for ready notes. The `notes_export` command itself accepts any listed note. `notes_get` returns the note in the file schema: the one held in memory, which can differ from disk after a save error, else the one its file holds (R15).
- My notes are saved by the page (R12). A close or Quit saves them first; what is lost is a text whose save fails again at the close, what a page that does not answer within `closeSaveWaitMs` had not saved, and, when Delia is killed or crashes, the changes of the last `myNotesSaveMs`.
- A file that breaks R3 is rejected, and one with a higher `schemaVersion` reports "made by a newer Delia" (R3). A Delia that reads only versions up to 2 reports a version 3 file the same way, so going back to it leaves every note saved since unlisted and untouched (R6).
- A note folder whose `note.json` is missing, can't be read or holds another `id` is not listed. Loading leaves its note and audio files alone; startup can remove matching stale temp files from that folder. It counts among the notes that could not be opened (R5, R6).

## Fixtures

Windows tests read every fixture in `shared/fixtures/note/`. Mac replays only `export/` (R4), with a test-local reader of the note fields the export needs; the Mac codec never reads this family. `python tools/delia.py check` checks only the formatting part of R1, on the `.json` files in `shared/fixtures/note/valid/`: each must be byte-identical to `json.dumps(value, indent=2, ensure_ascii=False) + "\n"` of its own content. It checks neither the key order nor the schema.

- `valid/` (R1, R2), all version 3:
  - `draft.json`: status draft (R13), `endMs` null, no sources, speakers or lines; `myNotes` of two lines with an emoji outside the BMP and Cyrillic.
  - `recording.json`: status recording, `endMs` null, two sources with no devices, `received` false, peak 0 and no warnings; no speakers, no lines; empty `myNotes`.
  - `ready-call.json`, id `1762070400000`: status ready; a microphone source and a system source, the system one with warnings `["interrupted"]`; speakers `me` ("Me", color 0, `isMe` true), `p2` ("Person 2", 1) and `p3` ("Person 3", 2), all with a null `voicePrint`; four lines: one in Cyrillic, one with a `"quoted"` word and a backslash, one with a tab, U+0001, a backspace, a form feed and U+001F (written `\t`, `\u0001`, `\b`, `\f` and `\u001f`, the short escapes where JSON has one and lowercase hex otherwise), and one past one hour (`startMs` 3725000). Its `myNotes` has two blank lines before its text and two after, an emoji outside the BMP, Cyrillic, a `"quoted"` word and a backslash.
  - `failed.json`: status failed, error `{"code": "decode-failed", "detail": "sherpa-onnx returned no result"}`, and one live line kept; empty `myNotes`.
  - `russian-prints.json`: language `ru`, and speakers `p2` and `p3` with a `voicePrint` of eight integers; empty `myNotes`.
  - `no-speech.json`: ready, speakers `[me]`, lines `[]`; `myNotes` holds only spaces, a tab and line breaks.
  - `trailing-whitespace.json`: ready; a title ending in a space and U+00A0, one line ending in U+00A0 and a space, and `myNotes` whose first line ends in a space and U+00A0 and whose second ends in a tab, each with an emoji outside the BMP written as itself.
- `migrate/` (R10): in `v1/`, `recording.json`, `failed.json` and `russian-prints.json`, and in `v2/`, `ready-call.json` and `recording.json`: the version 1 and version 2 forms of the files of the same name in `valid/`.
- `invalid/` (R3), one fault each in an otherwise valid note: `not-json.json` (truncated), `newer-version.json` (`schemaVersion` 4), `v2-draft.json` (`valid/draft.json` as version 2), `missing-key.json` (no `language`), `missing-nullable-key.json` (no `endMs`: a nullable key must still be present), `missing-voice-print.json` (a speaker with no `voicePrint`, nested and nullable), `missing-my-notes.json` (version 2 with no `myNotes`), `v1-with-my-notes.json` (version 1 with a `myNotes`), `my-notes-not-text.json` (`"myNotes": null`), `unknown-key.json` (an extra `"titleEdited": false`), `float-time.json` (a line `startMs` of 1.5), `bad-status.json` (`"done"`), `bad-warning.json` (`"loud"`), `delete-failed-code.json` (status failed with error code `delete-failed`), `duplicate-key.json` (`"title"` twice), `unknown-speaker.json` (a line spoken by `p9`), `line-ends-before-start.json`, `bad-id.json` (`"../evil"`), `bad-q15.json` (40000), `low-q15.json` (−32768, below the range), `bad-peak.json` (1001). The other faults are in version 1 notes, which are still read.
- `export/` (R4): each JSON file names a valid note, the labels and the expected Markdown file, with paths relative to `shared/fixtures/note/`.
  - `ready-call.json`: `{"rules": ["R4"], "note": "valid/ready-call.json", "labels": {"transcript": "Transcript", "minutes": "min", "myNotes": "My notes"}, "markdown": "export/ready-call.md"}`; the output has a My notes section without the blank lines around them, then a transcript section.
  - `no-speech-ru.json`: `valid/no-speech.json` with labels `{"transcript": "Расшифровка", "minutes": "мин", "myNotes": "Мои заметки"}` and `export/no-speech-ru.md`; the output has neither a My notes section, as its notes are only whitespace, nor a transcript section.
  - `trailing-whitespace.json`: `valid/trailing-whitespace.json` with the English labels and `export/trailing-whitespace.md`; the title, both lines of My notes and the transcript line are right-trimmed and keep their emoji.

Mac tests replay every file in `shared/fixtures/mac-note/`. `valid.json`, a version 1 note, is read as version 1 and written back byte for byte; `valid-v2.json`, a ready version 2 note with every version 2 field, round-trips byte for byte. `duplicate.json` has `myNotes` twice in its body, so the full reader rejects it as invalid while the header reader, which never reads the body, accepts its header. `v1-run-fields.json` (version 1 with a `languageRevision`), `negative-sequence.json` (a `runSequence` of −1) and `bad-generation.json` (`run_1`) are rejected as invalid, and `newer.json` (version 3 with an unknown field) as newer, by both the full reader and the header reader. `draft.json` is a version 2 draft (R16) with My notes in Cyrillic: it round-trips byte for byte, and the store attaches it as it is, keeping its id and My notes. Windows is pending for this Mac-only format. `shared/fixtures/pending.json` has no `note` entry: the Mac replays only the shared Markdown export fixtures in `note/export/`, byte for byte, and its own note envelope has its own fixtures in `mac-note/`.

## Code

- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteCodec.swift` implements the strict envelope (R1–R3), `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift` owns serial saves, the version 2 upgrade, listing and quarantine (R3, R5–R8, Mac R10) and drafts (R16), and `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteTests.swift` replays the Mac fixtures and exercises listing, invalid saves, the version upgrade, newer-version preservation and a draft's attach and revert. `apps/mac/App/RecordingController.swift` attaches Record to a draft and reverts it (R16). `apps/mac/App/NotesLibrary.swift` holds the app's notes list as headers: one listing at launch, over which the changes published while it ran are applied again, then one changed note at a time, with a new note first (R7), and a note whose read fails or that is removed while open is shown as gone (Mac R6); it makes drafts (R16) and reads the full note only on selection, tested in `apps/mac/AppTests/NotesLibraryTests.swift`.
- Mac: the Markdown export (R4), the clock text and the suggested file name, and the notes list's grouping by the `YYYY-MM-DD` prefix of `startLocal` (`groupByDay`, which reads no clock), in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Markdown.swift`, replayed from `shared/fixtures/note/export/` by `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/ExportTests.swift` with a test-local reader of the Windows note fields. The export splits at U+000A and trims White_Space scalars, not Swift Characters, so a CR before a line feed goes and a space carrying a combining mark stays.

- Windows: the note types with their file spellings in `apps/windows/crates/delia-core/src/note.rs`, the Markdown export (R4) in `apps/windows/crates/delia-core/src/markdown.rs`, the note file reader and writer (R1 to R3, R10) in `apps/windows/crates/delia-store/src/note_file.rs`, the note store (the refused save of R3, R5 to R8, and the header listing and whole-note load of R15) in `apps/windows/crates/delia-store/src/notes.rs`, and the fixture test in `apps/windows/crates/delia-store/tests/note_fixtures.rs`.
- Windows: the header list in memory and the notes held whole (R15) in `Held`, `Notes::list` and `Notes::get` in `apps/windows/crates/delia-notes/src/lib.rs`, with the header in `NoteHeader` in `apps/windows/crates/delia-core/src/note.rs`; what memory holds and what a list copies, counted by a test allocator, and the opt-in scale test of 1,000 one-hour notes ([Hardware tests](../development/hardware-tests.md)) in `apps/windows/crates/delia-notes/tests/scale.rs`.
- Windows: the change of My notes (R11) in `Notes::set_my_notes`, the first run's draft and the launch's removal of empty drafts (R14) in `Notes::draft` and `Notes::open`, and Record on a draft (R14) in `Notes::start` with `attach` and `restore`, all in `apps/windows/crates/delia-notes/src/lib.rs`, with their tests there and in `apps/windows/crates/delia-notes/tests/runner.rs`.
- Windows: the My notes editor (R12) in `apps/windows/ui/src/components/MyNotes.svelte`, shown by `apps/windows/ui/src/pages/Notes.svelte`, with its texts not saved yet and their saves in `apps/windows/ui/src/lib/my-notes.ts` and their tests in `apps/windows/ui/tests/my-notes.test.ts`. The editor's module registers the window's close listener, which `core:window:allow-destroy` in `apps/windows/shell/capabilities/default.json` lets destroy the window.
- Windows: the close's bounded wait and Quit's close before the exit (R12) in `apps/windows/shell/src/lib.rs`.
- Windows: the My notes command `notes_set_my_notes`, the export command and the file name it offers (R9) in `apps/windows/shell/src/notes.rs`, and the Save As dialog on its own COM apartment in `apps/windows/shell/src/export.rs`.
