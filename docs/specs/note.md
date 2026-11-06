# Note file

The Windows note schema and Markdown export in `apps/windows/crates/delia-store`, `apps/windows/crates/delia-core` and `apps/windows/shell`, with Windows fixtures in `shared/fixtures/note/`, and the Mac note contracts in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift`, transcript speakers and lines built by `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Transcript.swift`, codec and store in `apps/mac/Packages/DeliaKit/Sources/DeliaStore`, app consumer in `apps/mac/App/RecordingController.swift`, and fixtures in `shared/fixtures/mac-note/`.

The Mac app's RecordingController uses NoteStore to create a note before capture, enroll sources, persist recording status and the Stop boundary, recover interrupted recordings at launch and sweep retained audio. The package provides the note codec and store described below. The Mac app has no note editor, transcript runner or export implementation. User-facing behaviour and the unqualified schema/rules below describe Windows.

## What the user sees

- The Notes page lists loaded notes newest first and puts a new recording first, each with its title, local start time, length in minutes and status (R7).
- When some notes could not be opened, the page says how many, below the list (R6).
- A selected note shows its title, start time and length, its warnings, its progress while it is transcribed, and its transcript: each line with its speaker and time. A ready note in which no word was heard says so.
- A note with an error shows it. A failed note has Retry, unless its error is `audio-missing`.
- A ready note has Export as Markdown (R4, R9), and, while its audio is kept, Re-transcribe with a choice of Auto or Russian ([Recording and transcription](recording.md) R32).

## Schema

The Windows schema is shown below. Its writer emits keys in this order. The reader accepts other key orders and whitespace. All keys are required, and numeric fields accept only integers. Unix times are signed 64-bit values, line times are unsigned 64-bit values, and colour indices are unsigned 32-bit values.

| Key | Type | Meaning |
|---|---|---|
| `schemaVersion` | integer, `1` | format version |
| `id` | string matching `[0-9a-z-]{1,64}` | equals the folder name |
| `title` | string | |
| `startMs` | integer | Unix ms when recording started |
| `endMs` | integer or null | Unix ms when it stopped |
| `startLocal` | string | local start time, `YYYY-MM-DD HH:MM` |
| `status` | `recording`, `processing`, `ready` or `failed` | |
| `language` | `auto` or `ru` | meeting language of this note |
| `error` | null or `{"code", "detail"}` | `code` is one of the pipeline's error codes except `delete-failed`, which no note stores ([Recording and transcription](recording.md) R8); `detail` is a string: what Windows said, or empty; the app words the error from its code, and Delia's own reasons go to its log |
| `sources` | list of `{"kind", "devices", "received", "peakPermille", "warnings"}` | `kind` is `microphone` or `system`; `devices` the device names used; `received` whether any audio arrived; `peakPermille` an integer 0–1000; `warnings` a list of `interrupted`, `disconnected`, `unavailable`, `overrun`, `write-failed` |
| `speakers` | list of `{"id", "name", "color", "isMe", "voicePrint"}` | `color` an integer 0–4294967295; `voicePrint` null or `{"model", "q15"}`, where `model` is the embedding model's sha256 and `q15` a list of integers −32767…32767 (the unit-length print × 32767, rounded) |
| `lines` | list of `{"id", "speaker", "startMs", "endMs", "text"}` | times in ms from the start of the recording; `speaker` is a speaker id |

The pipeline's error codes are listed in [Recording and transcription](recording.md#fixtures). The reader checks the print's component range, but not its length, norm or model hash format. It does not require unique speaker/line ids or validate `startLocal` as a date. Names such as Me and Person 2 are automatic source/voice labels, not verified identities.

### Mac envelope

On the Mac, note.json is a single JSON object with header and body. The header holds schemaVersion, id, title, startMs, optional endMs and exact stopSamples, startLocal, status, language, sources and recorded (the explicitly enrolled source kinds). Optional captureGeneration and captureSequence identify status updates. The body holds required myNotes (plain text, initially empty), optional error, speakers and lines. Shared field meanings and enum spellings in the Windows table apply except for the explicit Mac differences here. Mac nil values are omitted. Windows keeps its existing schema and has no compatibility requirement with this format.

DeliaCore's `buildTranscript` makes Mac speakers and lines this way, though nothing in the Mac app calls it: Me is `me` with colour 0; each person is `p<n>` with colour n − 1, numbered from 2 in a call and from 1 in a room recording, which has no Me; lines are `l1`, `l2`, … in time order ([Recording and transcription](recording.md) R18 to R21). A Mac voicePrint's `model` is the fingerprint the caller gives for the Mac embedding model; a Mac print is not comparable with a Windows print or one from another model ([Voice prints](voice-prints.md) R4). Live lines use the speakers `me` and `others` and the ids `live-1`, `live-2`, … ([Recording and transcription](recording.md) R34).

Mac R1 uses compact JSON with sorted keys within header and body, unescaped non-ASCII and slashes, LF, and a final newline. The first line is {"header": followed by the complete encoded header and a comma; the second line is "body": followed by the body and the outer closing brace. Header size is bounded by recording.mac.headerLimitBytes. Mac R2 replays shared/fixtures/mac-note; Windows keeps shared/fixtures/note. Mac R3 rejects duplicate keys at every depth, unknown fields, non-integer numbers and the same invalid values listed above; myNotes is required. The envelope version is inspected before current-version integer/schema validation. A newer schema version with fractional fields or a different body is preserved and reported separately.

Mac R6: listing reads only the first line and reports unreadable headers; selecting a note validates its body. Retention also validates the complete note before deleting its audio; a body error preserves the audio and is reported to the caller. A malformed current-version full note is moved to note.json.bad, replacing an older .bad, only after it has been read successfully. An I/O failure, a newer version or a failed quarantine never permits a replacement with defaults. Listing itself never moves files. A body error can therefore be discovered on selection or during retention after its valid header appeared in the list.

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
  - `schemaVersion` is missing, not an integer, or not 1; a higher version reports "made by a newer Delia"
  - a key is missing or unknown, or a value has the wrong type or is a non-integer number
  - a key appears twice in one object, at any level
  - an enum value is unknown
  - `error.code` is `delete-failed`
  - `id` doesn't match its pattern
  - a line's `speaker` is not a speaker id, or its `endMs` is before its `startMs`
  - `peakPermille` is above 1000, or a `q15` value is out of range

  Saving a note that would be rejected is refused: nothing is written, and a note file already on disk stays as it was.
- **R4** The Markdown export is exactly the algorithm below. Each JSON fixture in `shared/fixtures/note/export/` names a valid note and the labels, and the `.md` file it names is the expected output, byte for byte.
- **R5** A note's folder name equals its `id`. A file whose `id` differs is not loaded.
- **R6** On Windows, a note file that can't be read is never changed, moved or deleted. It is not listed, and the Notes page says how many notes could not be opened. Mac header listing and full-note quarantine follow the [Mac envelope](#mac-envelope); a valid listed header does not prove a valid body.
- **R7** At load, notes sort by descending `(startMs, id length, id)`. The id order is numeric for the positive decimal ids Delia creates, but the reader also accepts letters and hyphens. New recordings are inserted at the front without re-sorting; a backward wall-clock change can leave the in-memory list out of timestamp order until restart.
- **R8** A new note's id is its `startMs` in decimal. While a path of that name exists, the number goes up by one.
- **R9** Export asks where to save with the Windows Save As dialog, which confirms before overwriting. The file is written whole, through a temp file `<name>.<pid>.<n>.tmp` beside it: a write that fails leaves a file it was replacing as it was, and a kill during the write can leave the temp file there, as Delia never clears the user's folders. Cancelling writes no file, and exporting never changes the stored note.

## Markdown export

```text
out  = "# " + title + "\n\n"
min  = max(1, (((endMs ?? startMs) - startMs) + 30000) div 60000)
out += "_" + startLocal + " · " + min + " " + labels.minutes + "_"
if speakers is not empty: out += "\n\n_" + (speaker names joined by ", ") + "_"
out += "\n"
if lines is not empty:
  out += "\n## " + labels.transcript + "\n\n"
  out += (for each line: "**" + its speaker's name + "** (" + clock(line.startMs) + "): " + line.text) joined by "\n\n"
  out += "\n"
out  = (each line of out, split at "\n", right-trimmed of whitespace) joined by "\n"
clock(ms): s = ms div 1000; s >= 3600 ? "h:mm:ss" : "m:ss"   (75000 → "1:15", 3725000 → "1:02:05")
```

No exported line ends in whitespace, even when a title, a label or a transcript line does. Whitespace here is any Unicode `White_Space` character. Titles, names and transcript text are inserted without Markdown escaping.

The suggested filename keeps letters, digits and hyphens, replaces other characters with spaces, collapses and trims those spaces, then appends `.md`. An empty result uses `Delia notes.md`.

## Settings and defaults

The schema version is the constant `SCHEMA_VERSION` in `apps/windows/crates/delia-core/src/note.rs` (1). It is not a user setting.

## Failure and privacy

- The UI offers export only for ready notes. The `notes_export` command itself accepts any note in memory. `notes_get` also returns the in-memory note in the file schema, which can differ from disk after a save error.
- A file that breaks R3 is rejected, and one with a higher `schemaVersion` reports "made by a newer Delia" (R3).
- A note folder whose `note.json` is missing, can't be read or holds another `id` is not listed. Loading leaves its note and audio files alone; startup can remove matching stale temp files from that folder. It counts among the notes that could not be opened (R5, R6).

## Fixtures

Windows tests read every fixture in `shared/fixtures/note/`. Mac has no consumer for that Windows family, as recorded in `shared/fixtures/pending.json`. `python tools/delia.py check` checks only the formatting part of R1, on the `.json` files in `shared/fixtures/note/valid/`: each must be byte-identical to `json.dumps(value, indent=2, ensure_ascii=False) + "\n"` of its own content. It checks neither the key order nor the schema.

- `valid/` (R1, R2):
  - `recording.json`: status recording, `endMs` null, two sources with no devices, `received` false, peak 0 and no warnings; no speakers, no lines.
  - `ready-call.json`, id `1762070400000`: status ready; a microphone source and a system source, the system one with warnings `["interrupted"]`; speakers `me` ("Me", color 0, `isMe` true), `p2` ("Person 2", 1) and `p3` ("Person 3", 2), all with a null `voicePrint`; four lines: one in Cyrillic, one with a `"quoted"` word and a backslash, one with a tab, U+0001, a backspace, a form feed and U+001F (written `\t`, `\u0001`, `\b`, `\f` and `\u001f`, the short escapes where JSON has one and lowercase hex otherwise), and one past one hour (`startMs` 3725000).
  - `failed.json`: status failed, error `{"code": "decode-failed", "detail": "sherpa-onnx returned no result"}`, and one live line kept.
  - `russian-prints.json`: language `ru`, and speakers `p2` and `p3` with a `voicePrint` of eight integers.
  - `no-speech.json`: ready, speakers `[me]`, lines `[]`.
  - `trailing-whitespace.json`: ready; a title ending in a space and U+00A0, and one line ending in U+00A0 and a space, each with an emoji outside the BMP written as itself.
- `invalid/` (R3), one fault each in an otherwise valid note: `not-json.json` (truncated), `newer-version.json` (`schemaVersion` 2), `missing-key.json` (no `language`), `missing-nullable-key.json` (no `endMs`: a nullable key must still be present), `missing-voice-print.json` (a speaker with no `voicePrint`, nested and nullable), `unknown-key.json` (an extra `"titleEdited": false`), `float-time.json` (a line `startMs` of 1.5), `bad-status.json` (`"done"`), `bad-warning.json` (`"loud"`), `delete-failed-code.json` (status failed with error code `delete-failed`), `duplicate-key.json` (`"title"` twice), `unknown-speaker.json` (a line spoken by `p9`), `line-ends-before-start.json`, `bad-id.json` (`"../evil"`), `bad-q15.json` (40000), `low-q15.json` (−32768, below the range), `bad-peak.json` (1001).
- `export/` (R4): each JSON file names a valid note, the labels and the expected Markdown file, with paths relative to `shared/fixtures/note/`.
  - `ready-call.json`: `{"rules": ["R4"], "note": "valid/ready-call.json", "labels": {"transcript": "Transcript", "minutes": "min"}, "markdown": "export/ready-call.md"}`; the output has a transcript section.
  - `no-speech-ru.json`: `valid/no-speech.json` with labels `{"transcript": "Расшифровка", "minutes": "мин"}` and `export/no-speech-ru.md`; the output has no transcript section.
  - `trailing-whitespace.json`: `valid/trailing-whitespace.json` with the English labels and `export/trailing-whitespace.md`; the title and the line are right-trimmed and keep their emoji.

Mac tests replay every file in `shared/fixtures/mac-note/`: `valid.json` round-trips byte for byte and `duplicate.json` is rejected. Windows is pending for this Mac-only format; the Windows note family remains pending on Mac until its applicable semantics and exports have a consumer.

## Code

- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteCodec.swift` implements the strict envelope (R1–R3), `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift` owns serial saves, listing and quarantine (R3, R5–R8), and `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteTests.swift` replays the Mac fixtures and exercises listing, invalid saves and newer-version preservation.

- Windows: the note types with their file spellings in `apps/windows/crates/delia-core/src/note.rs`, the Markdown export (R4) in `apps/windows/crates/delia-core/src/markdown.rs`, the note file reader and writer (R1 to R3) in `apps/windows/crates/delia-store/src/note_file.rs`, the note store (the refused save of R3, R5 to R8) in `apps/windows/crates/delia-store/src/notes.rs`, and the fixture test in `apps/windows/crates/delia-store/tests/note_fixtures.rs`.
- Windows: the export command and the file name it offers (R9) in `apps/windows/shell/src/notes.rs`, and the Save As dialog on its own COM apartment in `apps/windows/shell/src/export.rs`.
