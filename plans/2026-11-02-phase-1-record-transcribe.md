# Delia Phase 1 (record and transcribe) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** on Windows, the user clicks Record, Delia captures the microphone and the computer's sound, and after Stop the call shows up in Notes with its transcript (Parakeet, or GigaAM when the meeting language is Russian), its speakers told apart, and an export to Markdown. Setup downloads and checks the models by itself.

**Architecture:**
- **Pure rules** in `delia-core`: the recording pipeline as a state machine, the note types, the transcript builder, the Markdown export, voice-print merging. The pipeline and the note file run shared fixtures.
- **I/O crates,** each behind a narrow API: `delia-store` (note files, settings), `delia-net` (one HTTP client, the model downloader), `delia-audio` (WASAPI capture and loopback through cpal, WAV files), `delia-speech` (sherpa-onnx engines, chunking, diarization).
- **`delia-notes`** runs the recorder and executes the pipeline's effects. The shell's Tauri commands only parse, call `delia-notes` and return.
- **Order:** a thin vertical slice first (Tasks 1–10: record → Parakeet → note → Notes page → export, proven end to end by a hardware test). Then three separable tasks: GigaAM with the meeting language (11), diarization and voice prints (12), the live transcript (13).

**Tech Stack:** Rust (workspace from phase 0), sherpa-onnx `=2.0.1` (static), cpal, the `windows` crate, ureq, sha2; Tauri 2, Svelte 5, TypeScript (`node --test`); Python 3.9+ standard library for `tools/`.

**Spec:** `plans/delia-design.md` at `edd8af6` — §7.1 (recording, pipeline order and guarantees), §7.6 (voice prints), §7.8 (speech engines, chunk sizes), §6.1–§6.3 (pure rules, note file, modules, storage, network), §7.11 (guided setup), §10 (constraints). Phase 0's plan, `plans/2026-11-02-phase-0-bootstrap.md`, defines every interface this plan builds on. Executors read all three.

**Hosts and branch:**
- Every task is **[Windows]**, on the owner's PC. The Mac's phase 1 is a later plan, once the Mac has caught up with phase 0 (design §9 lets it trail one phase).
- Branch `phase-1` starts from `phase-0` while phase 0's last tasks finish; `phase-0` is merged forward into it after each of them. Push after every task. The pull request is `phase-1` → `main`, after `phase-0` is merged.
- Coucou reference code: the checkout `coucou-meetings`, branch `till/meetings` at `77cca6f`. "From" lines name paths inside it.

**Status:** Tasks 1–11b are done. Tasks 12–14 are open.

## Global Constraints

Phase 0's Global Constraints apply unchanged (identity, platforms, data folder, versions, nothing hardcoded, strings, secrets, docs, tests, commits, line endings, desktop input, brand). In addition:

- **Windows only:** every new shared fixture area is added to `shared/fixtures/pending.json` with `["mac"]` once the Rust suite reads it. An area that no suite reads yet is listed as `["windows", "mac"]`.
- **Green after every task:** `python tools/delia.py check`, `python -m unittest discover -s tools/tests`, and from `apps/windows/`: `cargo test --workspace --locked`, `npm test`, `npx svelte-check` (0 errors), `npm run tauri build -- --debug --no-bundle`.
- **Specs and modules:**
  - Each new Rust module starts with `// Spec: docs/specs/<stem>.md` (and the ported notice, below).
  - Each new crate is named in `docs/architecture/overview.md` in the same commit.
  - A spec's `Code:` line lists only paths that exist.
  - A task adds a rule to a spec only together with the test that names it. Rule numbers continue from the spec's last rule and are never renumbered.
- **Ported code:**
  - The file's header carries `// Ported from Coucou <path> (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.`
  - A row `{"path": "<delia path>", "from": "<coucou path>@77cca6f", "license": "MIT"}` goes in `shared/config/ported.json`, then `python tools/delia.py notice` regenerates `NOTICE.md`.
- **Dependencies:** cpal, `windows`, ureq, sha2 and `serde`/`serde_json` (outside `delia-core`) are allowed. Each is the latest stable at task time (crates.io API `max_stable_version` and the GitHub release), pinned `=x.y.z`, with a row in `docs/architecture/dependencies.md`. On 2026-11-02 they were cpal 0.18.2, ureq 3.5.0, sha2 0.11.1, windows 0.62.2, serde 1.0.229, serde_json 1.0.154, sherpa-onnx 2.0.1; check them again. No other new dependency.
- **Shared config:** each crate reads its `shared/config/*.json` with `include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../shared/config/<file>.json"))`, parsed once (`OnceLock`). Pure functions in `delia-core` take these values as parameters.
- **Network:** only model downloads, only through `delia-net`, only to the pinned URLs and their allowed redirect hosts. No call content ever goes out. `docs/architecture/privacy.md` lists every destination.
- **Audio** stays on the computer, in the note's folder. Once the ready note is saved, it is kept for re-transcription under a local budget (`audioRetentionBytes`, `docs/specs/recording.md` R31), and the oldest is swept beyond it (design §6.3).
- **No action without a click:** a recording starts only from the Record button (the `notes_start` command). Tests call the library directly; nothing in the product starts a recording on its own.
- **Hardware tests:** `#[ignore = "hardware: …"]`, and each one panics with a clear message unless `DELIA_HW_TESTS=1`. They find the models in `DELIA_MODELS_DIR`, defaulting to `%LOCALAPPDATA%\cloud.lazarev.delia\models`, and fail (never pass) with "run Delia's setup first" when a model is missing.
- **The sherpa-onnx static archive** reaches the build through `SHERPA_ONNX_ARCHIVE_DIR`: a folder holding `sherpa-onnx-v2.0.1-win-x64-static-MT-Release-lib.tar.bz2` (122,863,596 bytes, sha256 `23e7b986b197eda0bbc47ff3d7d5c87afd6ef2b9077214ba26b0f1ec52ef0e66`). CI downloads it from the k2-fsa GitHub release and checks the sha256; on the dev PC, `docs/operations/build.md` says how.
- **No desktop input:** run checks use UI Automation lookups and the WebView2 DevTools protocol on a test launch only (Task 9).

## Review Focus

1. **The disk fills up, or the note can't be written, at the end of processing.**
   - **Expected:** the note becomes failed with `save-failed`, both WAV files stay, the live lines stay, and Retry finishes the job once space is back. Audio is never deleted.
   - **Pinned by:** Task 8, `failed_save_keeps_audio_and_previous_lines`.
2. **Windows microphone access is off** (Settings → Privacy & security → Microphone), or there is no microphone.
   - **Expected:** `mic-test` fails with `setup.fail.mic`, and Retry works once access is on. A recording still starts with the computer's sound alone, and the note shows the `unavailable` warning for the microphone.
   - **Pinned by:** Task 5, `probe_verdict_names_the_failure`; Task 8, `start_outcome_records_what_opened_and_warns`.
3. **Russian is chosen while GigaAM is still downloading or failed to download.**
   - **Expected:** Record is disabled with `record.needs-gigaam`. A Russian note whose run starts without GigaAM fails with `model-missing`, keeps its audio, and Retry works after the download.
   - **Pinned by:** Task 11, `russian_without_gigaam_fails_with_model_missing_and_keeps_audio` and the shell test `can_record_needs_the_engine_of_the_chosen_language`.
4. **A headset is unplugged mid-call.**
   - **Expected:** the other source keeps recording. The lost source reopens on the device that is now the default, and the gap is digital silence on the call's timeline. `disconnected` stays in the note after processing and after its audio is swept by the retention budget.
   - **Pinned by:** Task 5, `recovery_follows_failures_and_device_changes` and `delayed_sources_and_reconnections_preserve_the_call_timeline`; Task 8, `final_note_keeps_capture_warnings`.
5. **A note file written by a newer Delia, or edited by hand.**
   - **Expected:** it is not listed and never rewritten, moved or deleted, and the Notes page says how many notes could not be opened.
   - **Pinned by:** Task 3, `unreadable_note_is_left_untouched_and_counted`.

---

### Task 1: The recording and note specs, with their shared fixtures

**Files:**
- Create:
  - `docs/specs/recording.md`
  - `docs/specs/note.md`
  - `shared/fixtures/recording/*.json` (table below)
  - `shared/fixtures/note/valid/*.json`, `shared/fixtures/note/invalid/*.json`
  - `shared/fixtures/note/export/*.json` and `*.md`
- Modify:
  - `shared/fixtures/pending.json`: add `"recording": ["windows", "mac"], "note": ["windows", "mac"]`
  - `tools/delialib/fixtures.py` and `tools/tests/test_fixtures.py`: the canonical-form check (Step 3)
  - `docs/README.md` (regenerated)

**Interfaces:**
- **Consumes:** phase 0's spec rule format (`- **R<n>** …` under `## Rules`), `pending.json`, and the rule that the `rules` check skips a spec whose same-named fixture area is pending on every platform.
- **Produces:** the fixture formats below. Tasks 2 and 3 read them, and so will the Mac.

**`docs/specs/recording.md`:**
- **What the user sees:** Record on Home and Notes. While recording: the elapsed time, both sources with their level, and any warning. After Stop, the note shows "Transcribing" with its progress, then the transcript. A failed note shows why, with Retry. The audio is kept under the retention budget (recording R31) for Re-transcribe.
- **Pipeline order:** final transcript (microphone, then the computer's sound) → speakers and voice prints → note saved → audio kept or swept by the retention budget.
- **Settings:** `shared/config/recording.json`, `shared/config/speech.json`. They don't exist yet, so this line is added by the tasks that create them.
- **Failure and privacy:** a failed step keeps the audio for Retry, and audio never leaves the computer.
- **Fixtures:** `shared/fixtures/recording/`.
- **Code:** none yet; Task 2 adds it.
- **Rules,** exact copy:
  - **R1** `stop` on a recording note emits `markProcessing` then `prepareAudio`, and the stage becomes preparing.
  - **R2** `audioPrepared` lists each recorded source, the microphone first, then the computer's sound, each as its chunks in time order. Chunks are decoded one at a time in that order. Each `chunkDone` for the chunk in progress emits the `decode` of the next chunk.
  - **R3** A chunk of exact digital silence (every sample 0.0) is never decoded. A source whose chunks are all silent, or that has no chunk, emits no `decode`.
  - **R4** After the last chunk, `diarize` is emitted when `audioPrepared` said `diarize: true`, otherwise `saveReady`. `diarized` emits `saveReady`.
  - **R5** Only `saved` emits `deleteAudio`, that is, once the ready note with its final transcript is on disk.
  - **R6** `stepFailed` while preparing, transcribing, diarizing or saving emits `markFailed` with the event's code and detail, and the stage becomes failed. Nothing after it runs: no later `decode`, `diarize`, `saveReady` or `deleteAudio`. The audio stays on disk.
  - **R7** A failed chunk fails the whole run (R6). A transcript is never saved as complete when one of its chunks failed.
  - **R8** `stepFailed` while deleting audio leaves the note ready: the stage becomes done, with no effect.
  - **R9** `retry` on a failed note emits `markProcessing` and `prepareAudio`, and every chunk runs again from the start.
  - **R10** `audioPrepared` with no source emits `markFailed` with `audio-missing`.
  - **R11** A note's saved status sets the starting stage. Recording and processing start at recording, so `stop` resumes them; ready starts at done; failed starts at failed.
  - **R12** An event that is not valid in the current stage changes nothing and emits nothing. This covers any event in done, `stop` outside recording, `retry` outside failed, `audioPrepared` outside preparing, `chunkDone` for a chunk other than the one in progress, and `diarized`, `saved` or `audioDeleted` in any other stage.

**Pipeline fixture format,** `shared/fixtures/recording/<name>.json`:

```json
{
  "rules": ["R1", "R2"],
  "status": "recording",
  "start": {"type": "recording"},
  "trace": [
    {"event": {"type": "stop"},
     "effects": [{"type": "markProcessing"}, {"type": "prepareAudio"}],
     "stage": {"type": "preparing"}}
  ]
}
```

- **Events:**
  - `{"type": "stop"}`, `{"type": "retry"}`
  - `{"type": "audioPrepared", "silent": [[false, true], [false]], "diarize": false}`: one list per source, one flag per chunk, true for exact digital silence
  - `{"type": "chunkDone", "source": 0, "chunk": 1}`
  - `{"type": "diarized"}`, `{"type": "saved"}`, `{"type": "audioDeleted"}`
  - `{"type": "stepFailed", "code": "decode-failed", "detail": "…"}`
- **Effects:**
  - `markProcessing`, `prepareAudio`, `diarize`, `saveReady`, `deleteAudio`
  - `{"type": "decode", "source": 0, "chunk": 0}`
  - `{"type": "markFailed", "code": "…", "detail": "…"}`
- **Stages:** `recording`, `preparing`, `{"type": "transcribing", "source": 0, "chunk": 0}`, `diarizing`, `saving`, `deletingAudio`, `done`, `failed`.
- **Error codes:** `audio-missing`, `audio-unreadable`, `model-missing`, `decode-failed`, `diarize-failed`, `save-failed`, `delete-failed`.
- **How fixtures are read:** effects are compared in order, and `stage` is the stage after the event. `start-stages.json` instead holds `"cases": [{"status": "processing", "stage": {"type": "recording"}}]`.

| File | Rules | What it pins |
|---|---|---|
| `happy-path.json` | R1 R2 R4 R5 | recording; `stop`; `audioPrepared` `[[false, false], [false]]`, no diarize; decodes 0/0, 0/1, 1/0; `saveReady`; `saved` → `deleteAudio`; `audioDeleted` → done |
| `silence.json` | R3 | `[[false, true, false], [true, true], []]`: decodes 0/0 then 0/2, then `saveReady` |
| `all-silent.json` | R3 R4 | `[[true], [true]]`: `audioPrepared` emits `saveReady` at once |
| `one-source.json` | R2 | `[[false]]` (one WAV missing): decode 0/0, then `saveReady` |
| `diarize.json` | R4 | `diarize: true`: the last `chunkDone` emits `diarize`, `diarized` emits `saveReady` |
| `failed-chunk.json` | R6 R7 | `stepFailed decode-failed` on 0/1 → `markFailed`; then `chunkDone 0/2`, `saved`, `audioDeleted` emit nothing |
| `failed-diarize.json` | R6 | `diarize-failed` while diarizing → `markFailed` |
| `failed-save.json` | R5 R6 | `save-failed` while saving → `markFailed`; a later `saved` emits nothing |
| `failed-prepare.json` | R6 | `model-missing` while preparing → `markFailed` |
| `delete-fails.json` | R8 | `stepFailed` while deleting audio → done, no effect |
| `retry.json` | R9 R11 | status failed starts at failed; `retry` → `markProcessing`, `prepareAudio`; a full run to done |
| `no-audio.json` | R10 | `audioPrepared` `[]` → `markFailed audio-missing` |
| `start-stages.json` | R11 | recording → recording, processing → recording, ready → done, failed → failed |
| `stray-events.json` | R12 | while transcribing 0/1: `stop`, `retry`, `audioPrepared`, `chunkDone 0/0`, `chunkDone 1/0`, `saved`, `diarized`, `audioDeleted`; then in done, `stop` and `retry`. Each emits nothing and leaves the stage as it was |

**`docs/specs/note.md`:**
- **What it covers:** the note file `notes/<id>/note.json` and its Markdown export.
- **The schema.** Keys appear in exactly this order. All of them are required, and integers are the only numbers.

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
| `error` | null or `{"code", "detail"}` | `code` is one of the pipeline's error codes; `detail` is a string |
| `sources` | list of `{"kind", "devices", "received", "peakPermille", "warnings"}` | `kind` is `microphone` or `system`; `devices` the device names used; `received` whether any audio arrived; `peakPermille` an integer 0–1000; `warnings` a list of `interrupted`, `disconnected`, `unavailable`, `overrun`, `write-failed` |
| `speakers` | list of `{"id", "name", "color", "isMe", "voicePrint"}` | `color` an integer ≥ 0; `voicePrint` null or `{"model", "q15"}`, where `model` is the embedding model's sha256 and `q15` a list of integers −32767…32767 (the unit-length print × 32767, rounded) |
| `lines` | list of `{"id", "speaker", "startMs", "endMs", "text"}` | times in ms from the start of the recording; `speaker` is a speaker id |

- **Rules,** exact copy:
  - **R1** A note file is UTF-8 JSON in canonical form:
    - 2-space indentation, `": "` after a key and `,` at the end of a line
    - the keys in schema order
    - `[]` for an empty list and `{}` for an empty object
    - LF line ends and one final newline
    - non-ASCII characters written as themselves
    - only `"`, `\` and U+0000–U+001F escaped, as `\"`, `\\`, `\b`, `\t`, `\n`, `\f`, `\r`, and otherwise `\u00xx` with lowercase hex

    This is exactly Python's `json.dumps(value, indent=2, ensure_ascii=False) + "\n"` and Rust's `serde_json::to_vec_pretty` plus `"\n"`.
  - **R2** Every file in `shared/fixtures/note/valid/` is read and written back byte-for-byte identical.
  - **R3** A file is rejected, and every file in `shared/fixtures/note/invalid/` is rejected, when any of these holds:
    - it is not UTF-8 JSON
    - `schemaVersion` is missing, not an integer, or not 1; a higher version reports "made by a newer Delia"
    - a key is missing or unknown, or a value has the wrong type or is a non-integer number
    - an enum value is unknown
    - `id` doesn't match its pattern
    - a line's `speaker` is not a speaker id, or its `endMs` is before its `startMs`
    - `peakPermille` is above 1000, or a `q15` value is out of range
  - **R4** The Markdown export is exactly the algorithm below. Each JSON fixture in `shared/fixtures/note/export/` names a valid note and the labels, and the `.md` file it names is the expected output, byte for byte.

**Markdown export:** exactly the algorithm in `docs/specs/note.md` (R4) as committed. No exported line ends in whitespace: the speakers line follows the date line after a blank line, not a two-space break.

**Note fixtures:**
- `valid/recording.json`: status recording, `endMs` null, two sources with no devices, `received` false, peak 0 and no warnings; no speakers, no lines.
- `valid/ready-call.json`, id `1762070400000`:
  - status ready; a microphone source and a system source, the system one with warnings `["interrupted"]`
  - speakers `me` ("Me", color 0, `isMe` true), `p2` ("Person 2", 1) and `p3` ("Person 3", 2), all with a null `voicePrint`
  - four lines: one in Cyrillic (`Ставим релиз на пятницу.`), one with a `"quoted"` word and a backslash, one with a tab and a U+0001 character (written `\t` and `\u0001`), and one past one hour (`startMs` 3725000)
- `valid/failed.json`: status failed, error `{"code": "decode-failed", "detail": "sherpa-onnx returned no result"}`, and one live line kept.
- `valid/russian-prints.json`: language `ru`, and speakers `p2` and `p3` with `voicePrint` `{"model": "aa3cfc16963a10586a9393f5035d6d6b57e98d358b347f80c2a30bf4f00ceba2", "q15": [eight integers]}`.
- `valid/no-speech.json`: ready, speakers `[me]`, lines `[]`.
- `invalid/`, one fault each in an otherwise valid note:
  - `not-json.json` (truncated)
  - `newer-version.json` (`schemaVersion` 2)
  - `missing-key.json` (no `language`)
  - `missing-nullable-key.json` (no `endMs`: a nullable key must still be present)
  - `unknown-key.json` (an extra `"titleEdited": false`)
  - `float-time.json` (a line `startMs` of 1.5)
  - `bad-status.json` (`"done"`)
  - `bad-warning.json` (`"loud"`)
  - `unknown-speaker.json` (a line spoken by `p9`)
  - `line-ends-before-start.json`
  - `bad-id.json` (`"../evil"`)
  - `bad-q15.json` (40000)
  - `bad-peak.json` (1001)
- `export/ready-call.json`: `{"rules": ["R4"], "note": "valid/ready-call.json", "labels": {"transcript": "Transcript", "minutes": "min"}, "markdown": "export/ready-call.md"}`, with `ready-call.md` written by hand from the algorithm.
- `export/no-speech-ru.json`: labels `{"transcript": "Расшифровка", "minutes": "мин"}`, so the output has no transcript section.

- [ ] **Step 1: Write both specs and every fixture** as above. Add the two entries to `pending.json`.
- [ ] **Step 2: Write the failing test** `test_note_fixture_must_be_canonical` in `tools/tests/test_fixtures.py`. A file in `shared/fixtures/note/valid/` whose bytes differ from `json.dumps(json.loads(text), indent=2, ensure_ascii=False) + "\n"` gives an error naming the file. Run `python -m unittest discover -s tools/tests -v`: it fails.
- [ ] **Step 3: Implement that check** in `tools/delialib/fixtures.py` (run by `check`). Run the unit tests and `python tools/delia.py docs --write && python tools/delia.py check`: both pass, so every valid note fixture is canonical.
- [ ] **Step 4: Commit and push.** Message: `Specify the recording pipeline and the note file, with their shared fixtures`.

### Task 2: The pipeline state machine in `delia-core`

**Files:**
- Create:
  - `apps/windows/crates/delia-core/src/pipeline.rs`
  - `apps/windows/crates/delia-core/src/note.rs` (only `NoteStatus` and `ErrorCode` for now)
  - `apps/windows/crates/delia-core/tests/pipeline_fixtures.rs`
- Modify:
  - `apps/windows/crates/delia-core/src/lib.rs`
  - `shared/fixtures/pending.json` (`recording` becomes `["mac"]`)
  - `docs/specs/recording.md` (`Code:` line), `docs/architecture/overview.md`

**Interfaces:**
- **Consumes:** the fixture format from Task 1.
- **Produces:**

```rust
// delia_core::note
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NoteStatus { Recording, Processing, Ready, Failed }
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ErrorCode { AudioMissing, AudioUnreadable, ModelMissing, DecodeFailed, DiarizeFailed, SaveFailed, DeleteFailed }
// each has: pub fn as_str(self) -> &'static str; pub fn parse(s: &str) -> Option<Self>  (the fixture spellings)

// delia_core::pipeline
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Stage { Recording, Preparing, Transcribing { source: usize, chunk: usize }, Diarizing, Saving, DeletingAudio, Done, Failed }
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PipelineEvent {
    Stop, Retry,
    AudioPrepared { silent: Vec<Vec<bool>>, diarize: bool },
    ChunkDone { source: usize, chunk: usize },
    Diarized, Saved, AudioDeleted,
    StepFailed { code: ErrorCode, detail: String },
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PipelineEffect {
    MarkProcessing, PrepareAudio,
    Decode { source: usize, chunk: usize },
    Diarize, SaveReady, DeleteAudio,
    MarkFailed { code: ErrorCode, detail: String },
}
pub struct Pipeline { /* private: stage, silent flags, diarize */ }
impl Pipeline {
    pub fn new(status: NoteStatus) -> Pipeline;               // R11
    pub fn handle(&mut self, event: PipelineEvent) -> Vec<PipelineEffect>;
    pub fn stage(&self) -> &Stage;
}
```

- [ ] **Step 1: Write the failing test** `tests/pipeline_fixtures.rs`:
  - It reads every file in `concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../shared/fixtures/recording")`.
  - It builds `Pipeline::new(status)` and asserts `start`, then replays `trace`, asserting the effects and the stage after each event. For `start-stages.json` it checks each case.
  - Test name `recording_fixtures`; tag line `// spec: recording R1 R2 R3 R4 R5 R6 R7 R8 R9 R10 R11 R12`.
- [ ] **Step 2: Run it; it fails.** Run `cargo test -p delia-core --locked --test pipeline_fixtures` from `apps/windows/`. Expected: a compile error, because `pipeline` doesn't exist yet.
- [ ] **Step 3: Implement `note.rs` and `pipeline.rs`.** The next chunk to decode is the first non-silent one after the current one, across sources in order. Keep no other state than the stage, the flags and `diarize`.
- [ ] **Step 4: Run it; it passes.** Set `pending.json` `recording` to `["mac"]`, add the `Code:` line, then run every check in the Global Constraints.
- [ ] **Step 5: Commit and push.** Message: `Add the recording pipeline state machine, run on the shared fixtures`.

### Task 3: Note types, the Markdown export, the note file and the note store

**Files:**
- Create:
  - `apps/windows/crates/delia-core/src/markdown.rs`
  - `apps/windows/crates/delia-store/src/note_file.rs` (the codec)
  - `apps/windows/crates/delia-store/src/notes.rs` (the store)
  - `apps/windows/crates/delia-store/tests/note_fixtures.rs`
  - `docs/architecture/storage.md`
- Modify:
  - `apps/windows/crates/delia-core/src/note.rs` (the rest of the types)
  - `apps/windows/crates/delia-store/src/lib.rs`
  - `shared/fixtures/pending.json` (`note` becomes `["mac"]`)
  - `docs/specs/note.md` (rules R5–R8, `Code:` line), `docs/architecture/overview.md`

**Interfaces:**
- **Consumes:** Task 2's `NoteStatus` and `ErrorCode`; phase 0's `DataDir` and `write_atomic`.
- **Produces:**

```rust
// delia_core::note (plain types: no derives beyond Clone, Debug, PartialEq; no serde)
pub const SCHEMA_VERSION: u32 = 1;
pub enum Language { Auto, Russian }                      // "auto" | "ru"
pub enum SourceKind { Microphone, System }               // "microphone" | "system"
pub enum CaptureWarning { Interrupted, Disconnected, Unavailable, Overrun, WriteFailed }
// Language, SourceKind and CaptureWarning each get as_str / parse like ErrorCode
pub struct NoteError { pub code: ErrorCode, pub detail: String }
pub struct SourceInfo { pub kind: SourceKind, pub devices: Vec<String>, pub received: bool, pub peak_permille: u16, pub warnings: Vec<CaptureWarning> }
pub struct VoicePrint { pub model: String, pub q15: Vec<i16> }
pub struct Speaker { pub id: String, pub name: String, pub color: u32, pub is_me: bool, pub voice_print: Option<VoicePrint> }
pub struct Line { pub id: String, pub speaker: String, pub start_ms: u64, pub end_ms: u64, pub text: String }
pub struct Note {
    pub id: String, pub title: String, pub start_ms: i64, pub end_ms: Option<i64>, pub start_local: String,
    pub status: NoteStatus, pub language: Language, pub error: Option<NoteError>,
    pub sources: Vec<SourceInfo>, pub speakers: Vec<Speaker>, pub lines: Vec<Line>,
}
// delia_core::markdown
pub struct MarkdownLabels<'a> { pub transcript: &'a str, pub minutes: &'a str }
pub fn markdown(note: &Note, labels: &MarkdownLabels) -> String;

// delia_store::note_file
#[derive(Debug)] pub struct NoteFormatError(pub String);  // Display; "made by a newer Delia" for schemaVersion > 1
pub fn parse_note(bytes: &[u8]) -> Result<Note, NoteFormatError>;
pub fn write_note(note: &Note) -> Vec<u8>;               // canonical bytes, final "\n"

// delia_store::notes
pub struct NoteStore { /* <data>/notes */ }
pub struct Listing { pub notes: Vec<Note>, pub unreadable: Vec<String> }   // notes newest first; unreadable folder names
impl NoteStore {
    pub fn open(dir: &DataDir) -> std::io::Result<NoteStore>;              // creates <data>/notes
    pub fn at(root: std::path::PathBuf) -> std::io::Result<NoteStore>;     // tests
    pub fn create(&self, start_ms: i64) -> std::io::Result<String>;        // R8: makes the folder, returns the id
    pub fn list(&self) -> Listing;
    pub fn save(&self, note: &Note) -> std::io::Result<()>;                // write_atomic(write_note)
    pub fn audio_path(&self, id: &str, kind: SourceKind) -> std::path::PathBuf; // mic.wav | system.wav
    pub fn delete_audio(&self, id: &str) -> std::io::Result<()>;           // both; a missing file is fine
    pub fn delete(&self, id: &str) -> std::io::Result<()>;                 // the whole folder; missing is fine; used when a recording can't start
}
```

- **Codec:** private serde mirror structs in `note_file.rs` with `#[serde(deny_unknown_fields, rename_all = "camelCase")]`, fields declared in schema order, and no `default` attributes.
  - **Reading:** parse to `serde_json::Value` first.
    - Check `schemaVersion`.
    - Check that every schema key is present in each object (the note, `error`, each source, speaker, `voicePrint` and line). serde would otherwise read a missing `Option` key, such as `endMs`, as null.
    - Then deserialize into the mirror, check the remaining R3 rules, and convert to `delia_core::note`.
  - **Writing:** convert back, call `serde_json::to_vec_pretty`, and append `\n`.

**Rules added to `docs/specs/note.md`,** exact copy:
- **R5** A note's folder name equals its `id`. A file whose `id` differs is not loaded.
- **R6** A note file that can't be read is never changed, moved or deleted. It is not listed, and the Notes page says how many notes could not be opened.
- **R7** Notes are listed newest first, by `startMs`.
- **R8** A new note's id is its `startMs` in decimal. While a folder of that name exists, the number goes up by one.

- [ ] **Step 1: Write the failing tests:**
  - `tests/note_fixtures.rs`, tagged `// spec: note R1 R2 R3 R4`:
    - `valid_notes_round_trip_byte_for_byte`
    - `invalid_notes_are_rejected` (and `newer-version.json`'s error contains `newer Delia`)
    - `export_fixtures_match` (parses the named note, calls `markdown`, compares bytes)
  - Inline in `notes.rs`, each using its own folder under `std::env::temp_dir()`:
    - `folder_name_must_equal_id` (`spec: note R5`)
    - `unreadable_note_is_left_untouched_and_counted` (`spec: note R6`): a `notes/x/note.json` holding `{` and a valid newer-version file → both counted in `unreadable`, and both files are byte-identical afterwards
    - `listing_is_newest_first` (`spec: note R7`)
    - `new_note_id_is_start_ms_and_skips_taken` (`spec: note R8`): `create(5)` twice → `"5"`, `"6"`
    - `delete_audio_removes_both_and_tolerates_missing`
- [ ] **Step 2: Run them; they fail.** Run `cargo test -p delia-store --locked`.
- [ ] **Step 3: Implement** the types, `markdown`, the codec and `NoteStore`.
- [ ] **Step 4: Run them; they pass.** Set `pending.json` `note` to `["mac"]`.
  - Write `docs/architecture/storage.md`: the data folder layout (`setup-state.json`, `notes/<id>/{note.json, mic.wav, system.wav}`, `models/<set>/<file>`, `settings.json`), with only what exists so far (the models folder and settings arrive in Tasks 4 and 11, which add their lines).
  - Run every check.
- [ ] **Step 5: Commit and push.** Message: `Add the note file format, its Markdown export and the note store`.

### Task 4: `delia-net`, the model manifest and the speech-model setup step

**Files:**
- Create:
  - `apps/windows/crates/delia-net/{Cargo.toml, src/lib.rs, src/manifest.rs, src/download.rs}`
  - `shared/config/net.json`: `{"connectTimeoutSeconds": 20, "readTimeoutSeconds": 60, "maxRedirects": 2, "userAgent": "Delia"}`
  - `docs/specs/models.md`
  - `docs/architecture/privacy.md`
- Modify:
  - `shared/config/models.json` (the Parakeet rows), `NOTICE.md` (regenerated)
  - `apps/windows/Cargo.toml` (workspace member)
  - `apps/windows/shell/src/setup.rs`: the step `model-parakeet`, its effect, the progress, and the launch re-check
  - `apps/windows/shell/Cargo.toml`
  - the shell's `StepView` and the UI's copy of it: `progress: Option<f64>`; the Setup page shows `{Math.round(progress * 100)} %` for a running step that has it
  - the UI's step id → name map (find it with `grep -rn setupStepOsVersion apps/windows/ui/src`)
  - `shared/strings/catalog.json` and the generated files
  - `docs/specs/setup.md` (step list, rule R15), `docs/architecture/{overview,dependencies,storage}.md`

**Interfaces:**
- **Consumes:** phase 0's `DataDir`, `SetupRunner` (`SetupEvent::Rerun`), the shell's setup executor and `StepView`.
- **Produces:**

```rust
// delia_net
pub struct ModelFile { pub name: String, pub url: String, pub sha256: String, pub size: u64, pub license: String, pub allowed_redirect_hosts: Vec<String> }
impl ModelFile { pub fn set(&self) -> &str; pub fn file(&self) -> &str; }     // name = "<set>/<file>"
pub fn manifest() -> &'static [ModelFile];
pub fn set_files(set: &str) -> Vec<&'static ModelFile>;
pub fn set_installed(models_dir: &std::path::Path, set: &str) -> bool;       // every file present with its exact size
pub fn host_allowed(host: &str, allowed: &[String]) -> bool;
pub fn next_hop(current: &str, location: &str, allowed: &[String]) -> Result<String, NetError>;
#[derive(Debug)]
pub enum NetError { Status(u16), Redirect { from: String, to: String }, TooManyRedirects, Checksum { file: String }, TooLong { file: String }, Io(String), Network(String) }
pub struct Http { /* ureq::Agent: no automatic redirects, timeouts from net.json, User-Agent "Delia/<CARGO_PKG_VERSION>" */ }
impl Http { pub fn new() -> Http; }
pub fn download_file(http: &Http, file: &ModelFile, dir: &std::path::Path, progress: &mut dyn FnMut(u64)) -> Result<(), NetError>;
pub fn install_set(http: &Http, models_dir: &std::path::Path, set: &str, progress: &mut dyn FnMut(u64, u64)) -> Result<(), NetError>;
```

- `models_dir` is `DataDir::root().join("models")`, and a set's files go in `models/<set>/`.
- A test-only `#[cfg(test)] fn Http::loopback()` allows `http://127.0.0.1` for the in-crate tests. The product only ever has `Http::new()`, which is https-only.

**`models.json` rows** (set `parakeet-tdt-0.6b-v3-int8`):
- **URL base:** `https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/2bda32ec70b097a55adaa07d9a7173915b43cc78/<file>`
- **License:** `CC-BY-4.0`, checked on the model card.
- **`allowedRedirectHosts`:** `["huggingface.co", "*.hf.co"]`. On 2026-11-02, small files answered a relative 307 on `huggingface.co`, and large files a 302 to `us.aws.cdn.hf.co`.

| file | size | sha256 |
|---|---|---|
| `encoder.int8.onnx` | 652184281 | `acfc2b4456377e15d04f0243af540b7fe7c992f8d898d751cf134c3a55fd2247` |
| `decoder.int8.onnx` | 11845275 | `179e50c43d1a9de79c8a24149a2f9bac6eb5981823f2a2ed88d655b24248db4e` |
| `joiner.int8.onnx` | 6355277 | `3164c13fc2821009440d20fcb5fdc78bff28b4db2f8d0f0b329101719c0948b3` |
| `tokens.txt` | 93939 | `d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d` |

**`docs/specs/models.md` rules,** exact copy:
- **R1** A model file is fetched only from its pinned `https` URL in `shared/config/models.json`.
- **R2** Delia follows a redirect only to an `https` URL whose host is listed in the file's `allowedRedirectHosts`. An entry `*.example.com` matches `example.com` and any host ending in `.example.com`. A relative `Location` keeps the current host. At most `maxRedirects` redirects are followed.
- **R3** The body is written to `<file>.part` and never read past the manifest size. The file is accepted only when its size and sha256 both match. Otherwise the `.part` is deleted and the step fails.
- **R4** An accepted file is put in place by renaming its `.part`. A file already present with its manifest size is not downloaded again.
- **R5** A `.part` left by an earlier attempt is discarded, and the file is downloaded from the start.
- **R6** A model set is installed when every one of its files is present with its manifest size.

**`docs/specs/setup.md` changes:**
- The step list gains `model-parakeet`: automatic, depends on `disk-space`; it runs `install_set` for `parakeet-tdt-0.6b-v3-int8`.
- **R15** At launch, a model step saved as done whose set is not installed is run again (`rerun`).

**`docs/architecture/privacy.md`:**
- One row per destination: `huggingface.co` and `*.hf.co`.
- What each receives: a GET of a pinned model URL, with User-Agent `Delia/<version>`. No call content, no account and no identifier is sent.

**Strings** (add to the catalog):

| key | en | ru |
|---|---|---|
| setup.step.model-parakeet | Downloading the speech model | Загрузка модели распознавания речи |
| setup.fail.download | Download failed: {0} | Загрузка не удалась: {0} |
| setup.fail.checksum | {0} did not match its checksum and was deleted. | {0} не совпал с контрольной суммой и удалён. |
| setup.fail.redirect | {0} redirected to {1}, which is not an allowed host. | {0} перенаправил на {1}, этот адрес не разрешён. |

- [ ] **Step 1: Check the facts the rows depend on.**
  - `curl -sI <url>` for each file must show `X-Linked-Size` and `X-Linked-ETag` equal to the table, for the LFS files.
  - Every redirect host seen must match `allowedRedirectHosts`.
  - Read the license on the model card.
  - Stop and report if anything differs.
- [ ] **Step 2: Write the failing tests,** inline in `download.rs`. They use a loopback `std::net::TcpListener` server thread that serves canned HTTP/1.1 answers. Tag `// spec: models R1 R2 R3 R4 R5 R6` on the module.
  - `redirect_rules`, on `next_hop`:
    - `https://huggingface.co/a` + `https://us.aws.cdn.hf.co/b` → ok
    - `https://evil.example/b` → `Redirect`
    - `http://us.aws.cdn.hf.co/b` → `Redirect`
    - `/api/resolve-cache/c` → `https://huggingface.co/api/resolve-cache/c`
    - host `evilhf.co` against `*.hf.co` → refused; `hf.co` → allowed
  - `download_checks_size_and_sha256_and_renames`: right bytes → the file is in place and no `.part` is left; wrong bytes → `Checksum`, with no file and no `.part`.
  - `body_past_manifest_size_is_refused`: the server sends size + 1000 bytes → `TooLong`, and no file is placed.
  - `leftover_part_is_discarded`
  - `installed_file_is_not_fetched_again`: the server counts 0 requests.
  - `too_many_redirects_fail`: 3 hops with `maxRedirects` 2.
  - `manifest_rows_are_complete`: every row has an https URL, a 64-hex sha256, a size > 0, a license and a `<set>/<file>` name.
  - In the shell, `steps_to_rerun_lists_done_model_steps_whose_set_is_missing` (`spec: setup R15`), for the pure `fn steps_to_rerun(saved: &BTreeMap<String, StepState>, installed: impl Fn(&str) -> bool) -> Vec<String>`.
- [ ] **Step 3: Run them; they fail.** Run `cargo test -p delia-net --locked` and `cargo test -p delia --locked` (the shell crate's package name from phase 0).
- [ ] **Step 4: Implement** `delia-net`, the rows, the step and the progress.
  - The step reports progress at most every 250 ms through `setup-changed`.
  - Failure reasons use the strings above; other `NetError`s use `setup.fail.download` with the error's text.
  - At launch, the shell sends `SetupEvent::Rerun(id)` for each id from `steps_to_rerun`.
  - Run `python tools/delia.py notice`.
- [ ] **Step 5: Run the checks,** then the run check:
  1. Start the debug `delia.exe` with `LOCALAPPDATA` pointed at an empty folder under `%TEMP%`.
  2. Within 15 minutes, `<tmp>/cloud.lazarev.delia/setup-state.json` holds `model-parakeet` as done, and `models/parakeet-tdt-0.6b-v3-int8/` holds the four files with their sizes and no `.part`.
  3. Stop the process by its pid.
  4. Move `<tmp>/cloud.lazarev.delia/models` to `%LOCALAPPDATA%\cloud.lazarev.delia\models`, then run Delia once with the real `LOCALAPPDATA`. Setup finds the files with their sizes, marks `model-parakeet` done without downloading (models R4), and later tasks find the model there.
- [ ] **Step 6: Commit and push.** Message: `Download the speech model in setup through one checked HTTP client`.

### Task 5: `delia-audio`: microphone and system-audio capture, WAV files and the device tests

**From:**
- `windows/src-tauri/src/speech/audio.rs`: `Resampler`, cpal capture, `communication_device`, `WavWriter`, `read_wav`, `capture_error`
- `windows/src-tauri/src/notes/mod.rs`: `Channel::push_at`
- `windows/src-tauri/src/notes/track.rs`: the writer thread
- `windows/src-tauri/src/speech/source.rs`: `LiveSource` recovery, `levels`, the warning cap
- `windows/src-tauri/src/speech/monitor.rs`: a short check that keeps no audio

**Not ported:**
- `routing.rs` (following the call app's audio sessions): phase 3, with detection, which shares the session enumeration
- `BandMeter`/`fft`: phase 5
- the device lists and pickers
- the Linux paths
- Coucou's i18n strings: warnings are codes

**Files:**
- Create:
  - `apps/windows/crates/delia-audio/{Cargo.toml, src/lib.rs, src/resample.rs, src/wav.rs, src/device.rs, src/capture.rs, src/track.rs, src/probe.rs}`
  - `shared/config/recording.json`: `{"monitorIntervalMs": 1000, "reopenAfterMs": 2000, "deviceAnswerMs": 5000, "writerQueue": 256, "alignToleranceMs": 20, "maxWarningsPerSource": 16, "probeSeconds": 2}`
- Modify:
  - `apps/windows/Cargo.toml`
  - `apps/windows/shell/src/setup.rs`, `apps/windows/shell/Cargo.toml`
  - the UI's step-name map
  - `shared/strings/catalog.json` and the generated files
  - `shared/config/ported.json`, `NOTICE.md`
  - `docs/specs/recording.md` (R13–R17, the `Settings:` line), `docs/specs/setup.md` (steps, R16)
  - `docs/platforms/windows.md` (audio devices, the microphone privacy switch), `docs/architecture/{overview,dependencies}.md`

**Interfaces:**
- **Consumes:** `delia_core::note::{SourceKind, CaptureWarning, SourceInfo}` (Task 3).
- **Produces:**

```rust
pub const SAMPLE_RATE: u32 = 16_000;
#[derive(Clone, Copy, Debug, PartialEq, Eq)] pub enum Source { Microphone, System }
impl Source { pub fn kind(self) -> SourceKind; }
pub struct Resampler; impl Resampler { pub fn new(input_rate: u32) -> Resampler; pub fn process(&mut self, input: &[f32], out: &mut Vec<f32>); }
pub struct WavWriter; impl WavWriter { pub fn create(path: &Path) -> io::Result<WavWriter>; pub fn write(&mut self, s: &[f32]) -> io::Result<()>; pub fn finish(self) -> io::Result<()>; }
pub fn read_wav(path: &Path) -> io::Result<Vec<f32>>;          // 16 kHz mono PCM16, tolerant of a crash-cut file
pub fn default_device(source: Source) -> Option<cpal::Device>;  // R15; System is the render endpoint, opened as loopback
#[derive(Clone, Debug)]
pub struct TrackStatus { pub kind: SourceKind, pub connected: bool, pub device: String, pub devices: Vec<String>, pub level: f32, pub received: bool, pub peak_seen: f32, pub warnings: Vec<CaptureWarning> }
impl TrackStatus { pub fn info(&self) -> SourceInfo; }          // peak_permille = round(peak_seen * 1000), at most 1000
pub struct Track { /* capture + writer thread + WAV */ }
impl Track {
    pub fn start(source: Source, origin: Instant, wav: &Path) -> io::Result<Track>; // Err only when the WAV can't be created; a device that won't open leaves connected = false
    pub fn refresh(&mut self);                                   // R16, called every monitorIntervalMs while recording
    pub fn status(&self) -> TrackStatus;
    pub fn stop(&mut self) -> TrackStatus;                       // closes the device, drains the queue, finishes the WAV; safe to call twice
}
pub struct Probe { pub device: String, pub received: bool, pub peak: f32 }
pub fn probe(source: Source, seconds: f64) -> Result<Probe, String>; // opens, keeps no sample, closes
```

**Rules added to `docs/specs/recording.md`,** exact copy:
- **R13** Each source is written to its own 16 kHz mono 16-bit WAV in the note's folder (`mic.wav`, `system.wav`), on one timeline that starts when recording starts. A gap is filled with digital silence: a device that starts late or reconnects, or a loopback with nothing playing. Audio that arrives more than `alignToleranceMs` early, over audio already written, is dropped.
- **R14** A WAV cut short by a crash is read up to the end of its data.
- **R15 (manual)** The microphone is Windows' default communications capture device, else the default capture device. The computer's sound is the loopback of the default communications playback device, else of the default playback device.
- **R16** A source whose device failed, disappeared or changed is reopened on the current device, at most once per `reopenAfterMs`, while the other source keeps recording.
- **R17** Capture problems become warnings on their source:
  - a WASAPI discontinuity is `interrupted`
  - a device error or change is `disconnected`
  - a full writer queue is `overrun`
  - a failed disk write is `write-failed`

  Each warning is kept once, and at most `maxWarningsPerSource` per source.

**`docs/specs/setup.md` changes:**
- The steps `mic-test` and `system-audio-test` are automatic, with no dependencies.
- **R16** `mic-test` passes when the microphone opens and delivers audio within `probeSeconds`. `system-audio-test` passes when the loopback opens. Neither keeps any audio. A failure names its cause.

**Strings:**

| key | en | ru |
|---|---|---|
| setup.step.mic-test | Testing the microphone | Проверка микрофона |
| setup.step.system-audio-test | Testing the computer's sound | Проверка звука компьютера |
| setup.fail.mic | Delia can't open the microphone: {0}. Check Windows Settings → Privacy & security → Microphone. | Delia не может открыть микрофон: {0}. Проверьте «Параметры Windows» → «Конфиденциальность и защита» → «Микрофон». |
| setup.fail.mic-silent | The microphone opened but sent no audio in {0} s. | Микрофон открылся, но за {0} с не передал звук. |
| setup.fail.system-audio | Delia can't capture the computer's sound: {0} | Delia не может записать звук компьютера: {0} |

- [ ] **Step 1: Write the failing tests,** inline in the module each one covers:
  - `resample.rs`:
    - `resampling_keeps_the_length_and_the_tone`
    - `resampling_suppresses_aliases_and_preserves_non_integer_rate_speech`
  - `wav.rs`:
    - `a_wav_reads_back_what_was_written`
    - `a_wav_cut_short_by_a_crash_reads_to_the_end_of_the_file` (`spec: recording R14`)
  - `track.rs`:
    - `delayed_sources_and_reconnections_preserve_the_call_timeline` (`spec: recording R13`): 1,600 samples at 2 s and 1,600 at 4 s → 65,600 samples, with zeros before, between and after
    - `stop_returns_while_an_orphaned_capture_thread_still_holds_a_sender`
    - `recovery_follows_failures_and_device_changes` (`spec: recording R16`): Coucou's `recovery_needed` table, unchanged
  - `capture.rs`:
    - `capture_problems_become_warnings_once_and_capped` (`spec: recording R17`): two discontinuities → one `interrupted` and no error; a device error → `disconnected`; 40 distinct problems → 16 warnings
    - `levels_distinguish_silence_speech_and_clipping`
  - In the shell, `probe_verdict_names_the_failure` (`spec: setup R16`), for the pure `fn probe_reason(source: Source, result: &Result<Probe, String>) -> Option<String>`:
    - an open error → `setup.fail.mic` with the error
    - `received == false` → `setup.fail.mic-silent`
    - a system open error → `setup.fail.system-audio`
    - success → `None`
  - Hardware, ignored: `live_dual_capture`, ported from `live_dual_capture_quiet`. It opens both default sources and plays a −54 dBFS tone for 2 s, without changing the volume.
- [ ] **Step 2: Run them; they fail.** Run `cargo test -p delia-audio --locked` and the shell's tests.
- [ ] **Step 3: Implement.**
  - Port the behaviour named in "From", with the values from `recording.json`.
  - The callback does no file I/O and only queues samples (`try_send`; a full queue is `overrun`).
  - The `windows` crate supplies `IMMDeviceEnumerator::GetDefaultAudioEndpoint(…, eCommunications)`.
  - The shell's two new steps call `probe` on a background thread. Add both step names to the UI map.
- [ ] **Step 4: Run them; they pass,** then run every check. On this PC, run the hardware test once, `$env:DELIA_HW_TESTS=1; cargo test -p delia-audio --locked -- --ignored --nocapture live_dual_capture`, and keep its output for the task report.
- [ ] **Step 5: Commit and push.** Message: `Capture the microphone and the computer's sound on one timeline, with device recovery and setup tests`.

### Task 6: `delia-speech`: Parakeet through sherpa-onnx, chunking, and the English reference

**From:**
- `windows/src-tauri/src/speech/mod.rs`: `create_recognizer`, the `decode_chunks` rules, `words_from_tokens`, and the tests `chunk_progress_skips_only_digital_silence_and_keeps_original_offsets`, `a_short_final_stretch_of_speech_is_padded_for_the_model_not_dropped` and `tokens_make_words_with_their_times`
- `windows/src-tauri/src/speech/audio.rs`: `split_for_model` and `long_audio_is_cut_in_the_quiet`

**Not ported:** `performance.rs` (automatic thread tuning; the thread count comes from config), the global recognizer slot, dictation.

**Files:**
- Create:
  - `apps/windows/crates/delia-speech/{Cargo.toml, src/lib.rs, src/engine.rs, src/chunks.rs, src/words.rs}`
  - `apps/windows/crates/delia-core/src/transcript.rs` (`TimedWord` only), `apps/windows/crates/delia-core/src/text.rs`
  - `shared/config/speech.json`: `{"threads": 4, "minDecodeSeconds": 0.25, "cut": {"quietWindowSeconds": 0.1, "searchSeconds": 8}, "engines": {"parakeet": {"set": "parakeet-tdt-0.6b-v3-int8", "maxChunkSeconds": 28}}}`
  - `docs/specs/speech.md`
  - `shared/fixtures/speech/librispeech-6930-75918.wav`, `.txt` and `source.json`
- Modify:
  - `apps/windows/Cargo.toml`
  - `shared/fixtures/pending.json` (`"speech": ["mac"]`)
  - `.github/workflows/windows.yml`: before `cargo test`, download the sherpa archive from `https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.1/sherpa-onnx-v2.0.1-win-x64-static-MT-Release-lib.tar.bz2` into `$RUNNER_TEMP/sherpa`, check its sha256 (Global Constraints), and set `SHERPA_ONNX_ARCHIVE_DIR`
  - `docs/operations/build.md` (the same for the dev PC), `docs/architecture/{overview,dependencies}.md`
  - `shared/config/ported.json`, `NOTICE.md`

**Interfaces:**
- **Consumes:** `delia_net::{set_files, set_installed}` (Task 4), `delia_core::note::Language` (Task 3), `delia_audio::read_wav` (Task 5, tests only).
- **Produces:**

```rust
// delia_core::transcript
#[derive(Clone, Debug, PartialEq)] pub struct TimedWord { pub text: String, pub start: f64, pub end: f64 } // seconds on the recording's timeline
// delia_core::text
pub fn normalized_words(s: &str) -> Vec<String>;   // lowercase, ё→е, every non-alphanumeric char → space, split on whitespace
pub fn word_distance(reference: &[String], hypothesis: &[String]) -> usize; // word-level Levenshtein
// delia_speech
#[derive(Clone, Copy, Debug, PartialEq, Eq)] pub enum EngineKind { Parakeet }
impl EngineKind { pub fn for_language(language: Language) -> EngineKind; pub fn set(self) -> &'static str; pub fn max_chunk_seconds(self) -> f64; }
#[derive(Clone, Debug, PartialEq, Eq)] pub struct Chunk { pub offset: usize, pub len: usize, pub silent: bool }
pub fn split_for_model(samples: &[f32], max_seconds: f64) -> Vec<(usize, usize)>;  // (offset, len)
pub fn plan_chunks(samples: &[f32], kind: EngineKind) -> Vec<Chunk>;
pub fn words_from_tokens(tokens: &[String], timestamps: &[f32], offset: f64, length: f64) -> Vec<TimedWord>;
pub fn threads(configured: i32, available: usize) -> i32;
#[derive(Debug)] pub enum SpeechError { ModelMissing(String), LoadFailed(String) }
pub struct Recognizer { /* sherpa_onnx::OfflineRecognizer, kind */ }
impl Recognizer {
    pub fn load(models_dir: &Path, kind: EngineKind) -> Result<Recognizer, SpeechError>;
    pub fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>>; // pads to minDecodeSeconds
}
pub fn transcribe(rec: &Recognizer, samples: &[f32], kind: EngineKind) -> Option<Vec<TimedWord>>; // every chunk; None if any fails
```

**The recognizer:** `nemo_transducer`, provider `cpu`, with the files `encoder.int8.onnx`, `decoder.int8.onnx`, `joiner.int8.onnx` and `tokens.txt` from `models/<set>/`, exactly as Coucou's `create_recognizer`.

**`docs/specs/speech.md` rules,** exact copy:
- **R1** Speech runs on the CPU through sherpa-onnx, with `threads` threads but never more than the logical processors.
- **R2** Audio longer than the engine's `maxChunkSeconds` is cut into chunks of at most that length. Each cut falls at the quietest `quietWindowSeconds` window in the last `searchSeconds` before the limit. The chunks cover the audio exactly, with no gap and no overlap.
- **R3** A chunk is silent when every sample is exactly 0.0, and a silent chunk is never decoded (recording R3).
- **R4** A chunk shorter than `minDecodeSeconds` is padded with digital silence to that length before decoding; it is never dropped.
- **R5** Words carry times on the recording's timeline: the chunk's offset plus the token's time.
  - A token that starts with a space or `▁` starts a word.
  - A word ends where the next word starts. The last word ends at most 0.25 s after its last token, and within the chunk.
- **R6** A missing model file gives `model-missing`. A recognizer that can't be created gives `decode-failed`, with the reason.
- **R7** On the English reference (`shared/fixtures/speech/`), Parakeet's word error rate is at most 6 %, counted on `normalized_words`.

**The English reference:**
- Content: LibriSpeech test-clean utterances `6930-75918-0000`, `-0001`, `-0002` and `-0003` (CC-BY-4.0), in that order, joined with 0.3 s of digital silence. That is about 47.3 s and 126 words.
- File: 16 kHz mono PCM16. The `.txt` holds the four reference transcripts joined by one space, as LibriSpeech writes them.
- `source.json`: `{"dataset": "openslr/librispeech_asr", "config": "clean", "split": "test", "utterances": [...], "license": "CC-BY-4.0", "attribution": "LibriSpeech ASR corpus, Panayotov et al., openslr.org/12"}`.
- Where the clips come from: the NPU spike's `audio/` folder holds them as float WAVs with `refs.json` (`npu-spike.md` names the folder). Convert them with a one-off script kept outside the repo: read each float32 RIFF `data` chunk, check that it is 16 kHz mono, join, clamp, and write PCM16 with `wave`.
- **Threshold arithmetic:** 6 % of 126 words is 7.56, so at most 7 word errors. That is about twice Parakeet's 2.65 % on LibriSpeech test-clean in the NPU spike, which leaves room for one clip's spread.

- [ ] **Step 1: Build the reference** as above, and check it: 16 kHz, mono, 16-bit, 47–48 s.
- [ ] **Step 2: Write the failing tests:**
  - `text.rs`:
    - `normalized_words_follow_the_spike`: `"Ёлка, DON'T—stop!"` → `["елка", "don", "t", "stop"]`
    - `word_distance_counts_edits`
  - `chunks.rs`:
    - `long_audio_is_cut_in_the_quiet` (`spec: speech R2`)
    - `chunks_cover_the_audio_exactly` (`spec: speech R2`)
    - `only_exact_digital_silence_is_silent` (`spec: speech R3`): a chunk of `0.00001` is not silent
    - `a_short_final_stretch_is_padded_not_dropped` (`spec: speech R4`), on the pure `fn padded(chunk: &[f32], min: usize) -> Cow<[f32]>`
  - `words.rs`: `tokens_make_words_with_their_times` (`spec: speech R5`)
  - `engine.rs`:
    - `threads_are_capped_by_the_cpu` (`spec: speech R1`): `threads(4, 2) == 2`, `threads(4, 16) == 4`
    - `missing_model_is_model_missing` (`spec: speech R6`): an empty folder → `ModelMissing("parakeet-tdt-0.6b-v3-int8")`
  - Hardware, ignored: `parakeet_reads_the_reference` (`spec: speech R7`). It loads Parakeet from the models folder, runs `transcribe` on the reference, prints the text, the WER and the wall time, and asserts at most 7 word errors.
- [ ] **Step 3: Run them; they fail.** Run `cargo test -p delia-speech -p delia-core --locked` with `SHERPA_ONNX_ARCHIVE_DIR` set.
- [ ] **Step 4: Implement,** porting the behaviour in "From".
- [ ] **Step 5: Run them; they pass,** then run every check. Then `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture parakeet_reads_the_reference`: it passes, and its output goes in the task report.
- [ ] **Step 6: Commit and push,** then check that `windows.yml` passes on `phase-1` (`gh run list --branch phase-1 --limit 3`). Message: `Transcribe with Parakeet through sherpa-onnx, cut at the quietest point`.

### Task 7: The transcript builder in `delia-core`

**From:** `windows/src-tauri/src/notes/builder.rs`: `lines`, `assign`, `tokens`, `removing_echo`, `build`, and their tests. **Not yet:** `merging_fragments`, `build_room` (Task 12), `rename_speaker` (phase 3), the summary parsing (phase 2).

**Files:**
- Modify:
  - `apps/windows/crates/delia-core/src/transcript.rs`
  - `shared/config/speech.json`: add `"transcript": {"pauseSeconds": 1.4, "maxLineSeconds": 40, "assignWithinSeconds": 2.0, "echoMarginSeconds": 1.5, "echoMarginOneWordSeconds": 0.8, "echoShare": 0.6}`
  - `docs/specs/recording.md` (R18–R21)
  - `shared/config/ported.json`, `NOTICE.md`

**Interfaces:**
- **Consumes:** `TimedWord` (Task 6), `Speaker` and `Line` (Task 3).
- **Produces:**

```rust
#[derive(Clone, Debug, PartialEq)] pub struct Turn { pub speaker: String, pub start: f64, pub end: f64 }
pub struct BuildParams { pub pause_s: f64, pub max_line_s: f64, pub assign_within_s: f64, pub echo_margin_s: f64, pub echo_margin_one_word_s: f64, pub echo_share: f64 }
pub struct Transcript { pub speakers: Vec<Speaker>, pub lines: Vec<Line>, pub voices: Vec<(String, String)> } // voices: diarizer voice label → speaker id
pub fn build(mine: &[TimedWord], others: &[TimedWord], turns: &[Turn], params: &BuildParams, me_name: &str, person_name: &dyn Fn(usize) -> String) -> Transcript;
```

- Times become integer ms with `(seconds * 1000.0).round()`.
- Words with no turn go to the label `"others"`.

**Rules added to `docs/specs/recording.md`,** exact copy:
- **R18** Consecutive words of one speaker make one line while each starts less than `pauseSeconds` after the previous one ends, and the line stays under `maxLineSeconds`.
- **R19** Microphone words are the user's, Me. A word from the computer's sound goes to the voice whose turn contains its midpoint, else to the nearest turn within `assignWithinSeconds`, else to one voice shared by the others.
- **R20** A microphone line is echo, and is dropped, when the computer's sound has the same words at the same time:
  - For a line of two words or more: at least `echoShare` of its words appear in system lines overlapping it within `echoMarginSeconds`.
  - For a single word: that word appears in a system line overlapping it within `echoMarginOneWordSeconds`.
- **R21** Lines are in time order, with ids `l1`, `l2`, …. Me comes first among the speakers, when Me has lines or there is no system audio. The others follow as "Person 2", "Person 3", … in the order they first speak, with colours 0, 1, 2, ….

- [ ] **Step 1: Write the failing tests,** ported from Coucou with the same cases:
  - `a_pause_or_a_new_speaker_starts_a_new_line` (`spec: recording R18`)
  - `words_go_to_the_voice_speaking_or_the_nearest_one` (`spec: recording R19`)
  - `the_others_voices_heard_in_the_microphone_are_dropped` (`spec: recording R20`)
  - `a_call_is_you_then_the_people_in_the_order_they_speak` (`spec: recording R21`): also asserts the ids `l1…` and `voices == [("X", "p2"), ("Y", "p3")]`
  - `no_words_give_me_and_no_lines` (`spec: recording R21`)
- [ ] **Step 2: Run them; they fail.** Run `cargo test -p delia-core --locked`.
- [ ] **Step 3: Implement** `build` and its helpers.
- [ ] **Step 4: Run them; they pass,** then run every check.
- [ ] **Step 5: Commit and push.** Message: `Build the transcript from the two sources, dropping microphone echo`.

### Task 8: `delia-notes`: the recorder and the pipeline runner

**From:**
- `windows/src-tauri/src/notes/mod.rs`: `start`, `stop`, `process`, `transcript`, `setup`/`load`, and `change`'s writes serialized under the notes lock. Not ported: `notes_delete` (deleting notes is outside phase 1's scope; see Calls made).
- `windows/src-tauri/src/notes/storage.rs`: save the completed clone first, update memory only after the save succeeds, then remove the audio
- `windows/src-tauri/src/notes/progress.rs`

**Files:**
- Create:
  - `apps/windows/crates/delia-notes/{Cargo.toml, src/lib.rs, src/engines.rs, src/recorder.rs, src/runner.rs}`
  - `apps/windows/crates/delia-notes/tests/runner.rs`
- Modify:
  - `apps/windows/Cargo.toml`
  - `docs/specs/recording.md` (R22–R26, `Code:`)
  - `docs/architecture/overview.md`
  - `shared/config/ported.json`, `NOTICE.md`

**Interfaces:**
- **Consumes:**
  - `Pipeline`, `PipelineEvent`, `PipelineEffect` (Task 2)
  - `Note`, `NoteStore`, `now_ms` (Task 3, phase 0)
  - `Track`, `Source`, `read_wav`, `TrackStatus` (Task 5)
  - `EngineKind`, `plan_chunks`, `Recognizer` (Task 6)
  - `build`, `BuildParams` (Task 7)
- **Produces:**

```rust
pub struct Labels { pub me: String, pub person: String }          // person holds "{0}"
#[derive(Clone, Debug, PartialEq)] pub enum ProgressStage { Microphone, System, Speakers, Saving }
#[derive(Clone, Debug)] pub struct Progress { pub id: String, pub stage: ProgressStage, pub done_ms: u64, pub total_ms: u64 }
#[derive(Clone, Debug, Default)] pub struct RecorderStatus { pub recording: Option<String>, pub elapsed_ms: u64, pub sources: Vec<TrackStatus> }
pub enum NotesEvent { Changed(String), Progress(Progress), Recorder(RecorderStatus) }
pub trait Decoder: Send { fn decode(&self, chunk: &[f32], offset_seconds: f64) -> Option<Vec<TimedWord>>; }
pub trait Engines: Send + Sync {
    fn installed(&self, kind: EngineKind) -> bool;
    fn decoder(&self, kind: EngineKind) -> Result<Box<dyn Decoder>, String>;
}
pub struct SpeechEngines { pub models_dir: PathBuf }               // impl Engines over delia-speech
#[derive(Debug, PartialEq)] pub enum StartError { AlreadyRecording, ModelMissing, NoAudio, Io(String) }
pub struct Notes { /* Arc<Inner> */ }
impl Notes {
    pub fn open(store: NoteStore, engines: Arc<dyn Engines>, labels: Labels, emit: Arc<dyn Fn(NotesEvent) + Send + Sync>) -> Notes;
    pub fn list(&self) -> (Vec<Note>, usize);                        // notes newest first, unreadable count
    pub fn get(&self, id: &str) -> Option<Note>;
    pub fn start(&self, title: String, start_local: String, language: Language) -> Result<String, StartError>;
    pub fn stop(&self) -> Result<(), String>;
    pub fn retry(&self, id: &str) -> Result<(), String>;
    pub fn status(&self) -> RecorderStatus;
    pub fn progress(&self) -> Option<Progress>;
    pub fn wait_idle(&self, timeout: Duration) -> bool;              // nothing queued or running
}
fn start_outcome(mic: bool, system: bool) -> Result<Vec<(SourceKind, Option<CaptureWarning>)>, StartError>; // private, tested
```

**How it runs:**
- **Note writes:** all of them go through one `Mutex<Vec<Note>>`. Each change is saved with `NoteStore::save` and then emits `Changed(id)`.
- **Runner:** one thread with a queue of `(id, Stop | Retry)`. It runs one pipeline at a time to the end, executing each effect:
  - `MarkProcessing` / `MarkFailed`: set the status and the error, then save. A failed save here is logged with `eprintln!`, and memory keeps the new status.
  - `PrepareAudio`:
    - If the note's engine is not installed: `StepFailed(ModelMissing)`.
    - For each existing WAV, microphone then system: `read_wav`, where an error is `StepFailed(AudioUnreadable, <io error>)`. Then `plan_chunks`, and drop the samples.
    - A missing `endMs` becomes `startMs` plus the longest WAV.
    - Then `AudioPrepared { silent, diarize: false }`.
  - `Decode`: keep only the current source's samples in memory, reading them again when the source changes. Build the decoder once per run; an error there is `StepFailed(DecodeFailed)`. `None` from the decoder is `StepFailed(DecodeFailed)`. Emit `Progress` after each chunk.
  - `SaveReady`: `build(mic words, system words, &[], …)`. Save a clone that has status ready, the lines, the speakers and no error. Memory takes the clone only after `Saved`; on failure, `StepFailed(SaveFailed, <io error>)`.
  - `DeleteAudio`: `NoteStore::delete_audio`, then `AudioDeleted`, or `StepFailed` (logged).
- **Recorder:**
  - `start` checks, in order: `AlreadyRecording`, then `engines.installed(EngineKind::for_language(language))`, else `ModelMissing`.
  - Then `NoteStore::create(now_ms())`, then `Track::start` for both sources into `audio_path`, then `start_outcome`. `NoAudio` stops both tracks and deletes the folder.
  - The note is saved with status recording. Each source that didn't open gets `unavailable`.
  - A monitor thread runs every `monitorIntervalMs`: it refreshes both tracks, merges new warnings into the note (saving on change), and emits `Recorder`.
- **`stop`:** the monitor ends; both tracks stop; the final `TrackStatus::info()` goes into `sources`, and `endMs = now_ms()`. The note is saved, then `(id, Stop)` is queued.
- **`open`:** load the list. For ready notes, run `delete_audio` when a WAV is there. Queue `Stop` for recording and processing notes.

**Rules added,** exact copy. To `docs/specs/recording.md`:
- **R22** At launch, every note saved as recording or processing is run from `stop`, so a call cut short by a crash or a quit still gets its transcript. A missing end time becomes the start plus its longest recording. Audio left in the folder of a ready note is deleted. A failed note keeps its audio and waits for Retry.
- **R23** The warnings recorded during the call stay in the note, after processing and after its audio is deleted.
- **R24** A recording in which no word was heard is saved ready, with Me as its only speaker and no lines.
- **R25** Recording starts only when the engine for the note's language is installed and at least one source opens. A source that can't be opened gets the warning `unavailable`, and the other one records alone. When neither opens, nothing is saved, and Record says so.
- **R26 (manual)** A recording starts only from the user's click on Record. No code path in the app starts one on its own.

- [ ] **Step 1: Write the failing tests.**
  - In `tests/runner.rs`:
    - **The test helpers:** a `FakeEngines` whose decoder returns one word `w<offset ms>` per decoded chunk, can fail on the n-th call, and can run a closure first. Each test writes its notes and WAVs into its own folder with `WavWriter`.
    - `launch_resumes_unfinished_notes_and_sweeps_ready_audio` (`spec: recording R22`): a processing note with no `endMs` and a 2 s `mic.wav` of 0.1 becomes ready, with `endMs = startMs + 2000` and no WAV left. A ready note's leftover `mic.wav` is deleted. A failed note's `mic.wav` stays.
    - `final_note_keeps_capture_warnings` (`spec: recording R23`)
    - `no_words_give_a_ready_note_with_no_lines` (`spec: recording R24`)
    - `a_failed_chunk_fails_the_run_and_retry_finishes_it` (`spec: recording R7 R9`): 60 s of audio, the second decode fails → failed, `decode-failed`, both WAVs kept. `retry` → ready.
    - `failed_save_keeps_audio_and_previous_lines` (`spec: recording R6`): the decoder's closure replaces `note.json` with a folder of that name. The result is a failed note with `save-failed` in memory, both WAVs on disk, and the earlier lines kept.
    - `missing_model_fails_with_model_missing_and_keeps_audio` (`spec: recording R6`)
  - In `recorder.rs`: `start_outcome_records_what_opened_and_warns` (`spec: recording R25`), covering all four combinations.
- [ ] **Step 2: Run them; they fail.** Run `cargo test -p delia-notes --locked`.
- [ ] **Step 3: Implement** as described.
- [ ] **Step 4: Run them; they pass,** then run every check.
- [ ] **Step 5: Commit and push.** Message: `Record and transcribe notes through the pipeline, keeping audio until the note is saved`.

### Task 9: The shell and the UI: Record, the live status, the Notes list and detail, the Markdown export

**From:**
- `windows/src-tauri/src/notes/export.rs`: the Save As dialog on its own STA thread, overwrite confirmation, cancel writes nothing, and its two tests
- `windows/src-tauri/src/notes/mod.rs`: the command set, `notes_export`'s file-name cleanup, the commands running off the UI thread
- The Svelte pages are new. They follow Coucou's Notetaker layout: list and detail columns that stack in a narrow window, and one Record/Stop button pinned at the top that is disabled while an action is pending and keeps a failed action's error visible.

**Files:**
- Create:
  - `apps/windows/shell/src/notes.rs` (commands and wiring), `apps/windows/shell/src/export.rs`
  - `apps/windows/ui/src/lib/note-file.ts` (types of the note file), `apps/windows/ui/src/lib/notes.ts`
  - `apps/windows/ui/src/components/RecordControl.svelte`
  - `apps/windows/ui/tests/notes.test.ts`
  - `apps/windows/scripts/ui-check.mjs`
- Modify:
  - `apps/windows/shell/src/lib.rs`: `Notes::open` at startup, after `DataDir::system()`, with `SpeechEngines` on `<data>/models` and labels from `s::`; register the commands; forward `NotesEvent`s as events
  - `apps/windows/shell/Cargo.toml`
  - `apps/windows/ui/src/pages/{Home,Notes}.svelte`, and the sidebar (`data-page="<page>"` on each entry)
  - `shared/strings/catalog.json` and the generated files
  - `docs/specs/recording.md` (`Code:`), `docs/specs/note.md` (R9, `Code:`)
  - `docs/platforms/windows.md`, `AGENTS.md` (the UI check command)
  - `shared/config/ported.json`, `NOTICE.md`

**Interfaces:**
- **Consumes:** `Notes`, `NotesEvent`, `Labels`, `SpeechEngines`, `StartError` (Task 8); `write_note`, `markdown`, `MarkdownLabels` (Task 3); `EngineKind` (Task 6).
- **Produces:**
  - **Commands:** thin, `async` and run with `spawn_blocking` when they touch the recorder.
    - `notes_list() -> {notes: [{id, title, startMs, endMs, startLocal, status}], unreadable: number}`
    - `notes_get(id) -> NoteFile | null`: the canonical JSON as a value
    - `notes_start() -> id`: title `s::notes_title_default(<MM-DD HH:MM>)`, `startLocal` from `GetLocalTime`, language `Auto`
    - `notes_stop()`, `notes_retry(id)`
    - `notes_export(id) -> path | null`
    - `notes_status() -> StatusView`, where `StatusView = {recording: id | null, elapsedMs, canRecord, sources: [{kind, connected, device, level, warnings}], progress: {id, stage, doneMs, totalMs} | null}`
  - **Errors:** `StartError` maps to `record.error.busy`, `record.needs-model`, `record.error.no-audio` and `record.error.other`.
  - **Events:** `notes-changed` (`id`), `notes-progress` (the progress object) and `recorder-status` (`StatusView`).
  - **Export file name:** `fn export_file_name(title: &str) -> String`. Letters, digits, spaces and `-` are kept, every other character becomes a space, whitespace collapses, and an empty result is `Delia notes`. `.md` is appended.
  - **`ui/src/lib/notes.ts`:**
    - `clock(ms: number): string`
    - `minutes(startMs: number, endMs: number | null): number`: the spec's formula
    - `percent(doneMs: number, totalMs: number): number`: floored, 0 when the total is 0, at most 100
    - `noteWarnings(note: NoteFile): {kind, code}[]`: in source order
    - `speakerName(note: NoteFile, id: string): string`: the id when the speaker is unknown

**Rule added to `docs/specs/note.md`,** exact copy:
- **R9** Export asks where to save with the Windows Save As dialog, which confirms before overwriting. Cancelling writes no file, and exporting never changes the stored note.

**The pages:**
- **Home:** `RecordControl` and phase 0's setup progress.
- **Notes:**
  - `RecordControl` is pinned at the top.
  - The list (newest first) shows each note's title, start, minutes and status, with the `notes.unreadable` line when the count is above 0. Each list item carries `data-note-id="<id>"`.
  - The detail shows:
    - the title, the start and the minutes
    - each warning
    - the error with its detail, and Retry
    - the progress while processing: `notes.stage.*`, with `clock(doneMs)` of `clock(totalMs)`
    - the lines, as speaker name, `(clock)` and text, or `notes.no-speech`
    - Export
- **`RecordControl`:** one Record/Stop button, the elapsed clock, and each source's name with a level bar, its connected state and its warnings. When `canRecord` is false, it shows `record.needs-model`.

**Strings:**

| key | en | ru |
|---|---|---|
| record.start | Record | Записать |
| record.stop | Stop | Остановить |
| record.source.microphone | Microphone | Микрофон |
| record.source.system | Computer sound | Звук компьютера |
| record.source.off | Not connected | Не подключено |
| record.needs-model | Recording turns on when the speech model has downloaded. | Запись станет доступна, когда загрузится модель распознавания. |
| record.error.no-audio | Neither the microphone nor the computer's sound could be opened. | Не удалось открыть ни микрофон, ни звук компьютера. |
| record.error.busy | A recording is already running. | Запись уже идёт. |
| record.error.other | Recording could not start: {0} | Не удалось начать запись: {0} |
| notes.title.default | Call · {0} | Звонок · {0} |
| notes.speaker.me | Me | Я |
| notes.speaker.person | Person {0} | Участник {0} |
| notes.status.recording | Recording | Идёт запись |
| notes.status.processing | Transcribing | Расшифровка |
| notes.status.ready | Ready | Готово |
| notes.status.failed | Failed | Ошибка |
| notes.stage.microphone | Transcribing your microphone: {0} of {1} | Расшифровка микрофона: {0} из {1} |
| notes.stage.system | Transcribing the computer's sound: {0} of {1} | Расшифровка звука компьютера: {0} из {1} |
| notes.stage.saving | Saving | Сохранение |
| notes.action.retry | Retry | Повторить |
| notes.action.export | Export as Markdown | Экспорт в Markdown |
| notes.exported | Saved to {0} | Сохранено: {0} |
| notes.select | Select a note | Выберите заметку |
| notes.no-speech | No speech was heard. | Речь не распознана. |
| notes.unreadable | {0} notes could not be opened. Their files were left untouched. | Не удалось открыть заметок: {0}. Их файлы не тронуты. |
| notes.error.audio-missing | The recording of this call is gone. | Запись этого звонка пропала. |
| notes.error.audio-unreadable | The recording could not be read: {0} | Не удалось прочитать запись: {0} |
| notes.error.model-missing | The speech model is not installed. Retry once setup has downloaded it. | Модель распознавания не установлена. Повторите, когда настройка её загрузит. |
| notes.error.decode-failed | Transcription failed; the audio is kept for Retry. {0} | Расшифровка не удалась, запись сохранена для повтора. {0} |
| notes.error.diarize-failed | Telling the voices apart failed; the audio is kept for Retry. {0} | Не удалось разделить голоса, запись сохранена для повтора. {0} |
| notes.error.save-failed | The note could not be saved: {0} | Не удалось сохранить заметку: {0} |
| notes.warning.interrupted | {0}: the audio was interrupted; some may be missing. | {0}: звук прерывался, часть могла пропасть. |
| notes.warning.disconnected | {0}: the device disconnected or changed. | {0}: устройство отключилось или сменилось. |
| notes.warning.unavailable | {0} could not be opened and was not recorded. | {0}: не удалось открыть, не записано. |
| notes.warning.overrun | {0}: recording fell behind; some audio was lost. | {0}: запись не успевала, часть звука потеряна. |
| notes.warning.write-failed | {0}: the audio could not be written to disk. | {0}: не удалось записать звук на диск. |
| export.transcript | Transcript | Расшифровка |
| export.minutes | min | мин |

- [ ] **Step 1: Write the failing tests:**
  - `ui/tests/notes.test.ts`:
    - `clock`: 0 → `0:00`, 75000 → `1:15`, 3725000 → `1:02:05`
    - `minutes`: a null end → 1, 89999 ms → 1, 90000 ms → 2
    - `percent`: 0 total → 0, a done above the total → 100
    - `noteWarnings` on `ready-call.json`'s data → `[{kind: "system", code: "interrupted"}]`
    - `speakerName` for `p9` → `p9`
  - Rust, in `export.rs`:
    - `native_save_dialog_retains_overwrite_and_filesystem_checks`
    - `cancellation_writes_nothing_and_the_selected_file_receives_complete_utf8` (`spec: note R9`)
  - Rust, in `notes.rs`: `export_file_name_keeps_letters_digits_spaces_and_hyphens`, with `Звонок · 11-02 09:00` → `Звонок 11-02 09 00.md`, and `***` → `Delia notes.md`.
- [ ] **Step 2: Run them; they fail.** Run `npm test`, then the shell's `cargo test`.
- [ ] **Step 3: Implement** the shell, the pages and `ui-check.mjs`.
  - **`ui-check.mjs`:** Node, no packages, using the built-in `fetch` and `WebSocket`. Its arguments are `--port`, `--note <id>`, `--line <text>` and `--shot <png>`.
    - It reads `http://127.0.0.1:<port>/json/list` and opens the page target.
    - It runs `document.querySelector('[data-page="notes"]').click()`, then clicks `[data-note-id="<id>"]`.
    - It waits up to 10 s for the page text to contain `--line`, then saves `Page.captureScreenshot`.
    - It exits 1 and names what was missing.
- [ ] **Step 4: Run the checks** in the Global Constraints.
- [ ] **Step 5: Run check (no desktop input):**
  1. Make `%TEMP%\delia-ui-check\cloud.lazarev.delia\notes\1762070400000\note.json`, a copy of `shared/fixtures/note/valid/ready-call.json`.
  2. Write `setup-state.json` beside `notes\` as `{"version": 1, "steps": {"os-version": "done", "disk-space": "done", "model-parakeet": "skipped", "mic-test": "skipped", "system-audio-test": "skipped"}}`. Nothing then downloads or opens a device. When the check runs again after later tasks, every step defined by then (`model-gigaam`, `model-diarizer`) is listed as skipped too.
  3. Start `delia.exe` with `LOCALAPPDATA` set to `%TEMP%\delia-ui-check` and `WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS=--remote-debugging-port=9333`. Setup is complete, so it stays in the tray. Start it a second time: the single instance shows the window.
  4. A UI Automation lookup by process id finds the window `Delia`.
  5. Run `node apps/windows/scripts/ui-check.mjs --port 9333 --note 1762070400000 --line "Ставим релиз на пятницу." --shot _prive/phase1-notes.png`. Expected: exit 0. Look at the screenshot.
  6. Stop the process by its pid.
  - **Why this is not desktop input:** the clicks are DOM events inside Delia's own page, sent through the WebView2 DevTools protocol. That protocol is turned on only for this launch, by its environment variable, and nothing reaches the mouse, the keyboard or another window.
  - If port 9333 doesn't answer within 15 s, report the UI check as not verified (steps 4 and 6 still run). Don't work around it.
- [ ] **Step 6: Commit and push.** Message: `Add Record, the live status, the Notes list and detail, and the Markdown export`.

### Task 10: The end-to-end hardware test: a played recording comes back as a saved transcript

This is the slice's proof. It runs without any person, only when asked, and calls the library directly. It adds no code to the app.

**Files:**
- Create:
  - `apps/windows/crates/delia-notes/tests/hw_loopback.rs`
  - `docs/development/hardware-tests.md`: every opt-in test in the repo, what it plays and records, its variables, and how to run it
- Modify:
  - `apps/windows/crates/delia-notes/Cargo.toml` (`[dev-dependencies]` cpal, at the same pin as `delia-audio`)
  - `docs/specs/recording.md` (R27)
  - `AGENTS.md` (the hardware-test command)

**Interfaces:**
- **Consumes:** `Notes`, `SpeechEngines`, `Labels` (Task 8); `NoteStore`, `SourceKind` (Task 3); `delia_audio::{default_device, Source, read_wav}` (Task 5); `delia_speech::{Recognizer, transcribe, EngineKind}` (Task 6); `delia_core::text::{normalized_words, word_distance}`; the English reference (Task 6).
- **Produces:** nothing that other tasks use.

**Rule added to `docs/specs/recording.md`,** exact copy:
- **R27** The English reference, played through the default playback device while Delia records, comes back through capture, the pipeline and the saved note. Its word error rate on the computer's-sound lines is at most 3 points above Parakeet's on the file itself, and its audio is deleted afterwards.

**The test** `a_played_recording_comes_back_as_a_transcript` (`// spec: recording R27`), `#[ignore = "hardware: plays the English reference aloud through the default playback device and records the microphone and the computer's sound; DELIA_HW_TESTS=1"]`:
1. **Preconditions:** check `DELIA_HW_TESTS` and the models folder (Global Constraints), and that Parakeet is installed.
2. **The file itself:** `wer_direct = word_distance(ref, normalized_words(transcribe(reference)))` ÷ the reference word count, at most 0.06.
3. **Record:** `NoteStore::at(<temp>)`, `Notes::open(…)` with `SpeechEngines` and English labels, then `start("hw loopback", "2026-11-02 00:00", Language::Auto)`. Wait 1 s.
4. **Play** the reference on `default_device(Source::System)` with a cpal output stream, at the device's default config:
   - Linear interpolation from 16 kHz to the device rate is enough here, because Delia's capture resampler removes the images above 8 kHz.
   - Copy the sample to every channel, and handle F32 and I16 output.
   - Don't touch the volume. Block until the last sample has played.
5. **Stop:** wait 1.5 s, call `stop()`, then `wait_idle(180 s)`.
6. **Check the note:**
   - status ready, no error, and no `mic.wav` or `system.wav` left
   - **Gate before the WER:** the system source has `received` true and `peakPermille ≥ 10`, else panic with "the computer's sound came back below 1 % peak: playback muted, or loopback on another device than playback"
7. **Check the words:** `wer_loop` is computed on the text of every line whose speaker is not `me`, and `wer_loop ≤ wer_direct + 0.03`. Print both transcripts, both rates and the timings. Delete the temp folder.

**Threshold arithmetic:**
- **The file itself:** at most 7 of 126 words (Task 6).
- **The loop:** a digital loop (16 kHz → the device rate → 16 kHz) should change almost nothing. In the NPU spike, a pipeline change (OpenVINO against sherpa) moved 1.65 % of words, and 15 s against 28 s chunks 1.01 %. Twice the larger, rounded up, is 3 points: about 4 more words.
- **What is ignored:** the microphone also hears the speakers. Its lines are mostly dropped as echo (R20), and they don't count.

- [ ] **Step 1: Write the test and the doc.** The rule check now sees R27 tagged.
- [ ] **Step 2: Run the regular checks;** the ignored test compiles: `cargo test -p delia-notes --locked --no-run`.
- [ ] **Step 3: Run it on this PC.** Command: `$env:DELIA_HW_TESTS=1; cargo test -p delia-notes --locked --test hw_loopback -- --ignored --nocapture`. It plays about 47 s of speech aloud.
  - **Expected:** it passes. Save the output to `_prive/phase1-hw-loopback.txt` and quote the two rates in the task report.
  - **On a failure,** report the printed transcripts and peaks. Don't loosen the thresholds; the controller decides.
- [ ] **Step 4: Check that no automatic recording path exists.** Run `git grep -n "\.start(" -- apps/windows/shell/src`. The only `Notes::start` call must be inside `notes_start`. Quote the output in the report.
- [ ] **Step 5: Commit and push.** Message: `Prove recording end to end with an opt-in loopback test`.

### Task 11: GigaAM for Russian, and the meeting-language setting

**From:** `windows/src-tauri/src/speech/mod.rs` (`create_recognizer`); GigaAM's configuration is the one `gigaam-spike.md` and `hw-tests.md` B1 ran.

**Files:**
- Create:
  - `apps/windows/crates/delia-store/src/settings.rs`
  - `shared/fixtures/speech/fleurs-ru.wav`, `fleurs-ru.txt`, and the matching entries in `source.json`
- Modify:
  - `shared/config/models.json` (the GigaAM rows), `NOTICE.md`
  - `shared/config/speech.json`: `engines.gigaam = {"set": "gigaam-v3-e2e-rnnt", "maxChunkSeconds": 20}`
  - `apps/windows/crates/delia-speech/src/engine.rs`
  - `apps/windows/crates/delia-notes/src/{lib.rs, runner.rs}` (`set_language`, the Auto routing of R29)
  - `shared/config/speech.json`: `"auto": {"detectSeconds": 20, "cyrillicShare": 0.6}`
  - `apps/windows/shell/src/{setup.rs, notes.rs, lib.rs}`: the step `model-gigaam`; the commands `settings_get`, `settings_set_meeting_language(language)` and `notes_set_language(id, language)`; `notes_start` uses the setting; `can_record`
  - `apps/windows/ui/src/pages/{Settings,Notes}.svelte`, `apps/windows/ui/src/components/RecordControl.svelte`, the step-name map
  - `shared/strings/catalog.json` and the generated files
  - `docs/specs/speech.md` (R8, R9, Known limits), `docs/specs/recording.md` (R28–R30), `docs/specs/setup.md` (step list), `docs/architecture/storage.md` (`settings.json`)

**Interfaces:**
- **Consumes:** `EngineKind` (Task 6), `Notes` (Task 8), `Language` (Task 3), `DataDir` (phase 0).
- **Produces:**

```rust
// delia_speech
pub enum EngineKind { Parakeet, GigaAm }   // for_language: Auto → Parakeet, Russian → GigaAm
// delia_store::settings
#[derive(Clone, Debug, PartialEq)] pub struct Settings { pub meeting_language: Language }   // Default: Auto
pub fn load_settings(dir: &DataDir) -> Settings;            // missing → default; unreadable → renamed settings.json.bad, default
pub fn save_settings(dir: &DataDir, s: &Settings) -> std::io::Result<()>;   // {"version": 1, "meetingLanguage": "auto" | "ru"} via write_atomic
// delia_notes::Notes
pub fn set_language(&self, id: &str, language: Language) -> Result<(), String>;  // only while recording or failed
// shell (pure, tested)
fn can_record(language: Language, recording: bool, installed: impl Fn(EngineKind) -> bool) -> Result<(), &'static str>; // Err holds the string key
```

**GigaAM:**
- **The recognizer:** `nemo_transducer`, `cpu`, the same threads, with the files `encoder.int8.onnx`, `decoder.onnx`, `joiner.onnx` and `tokens.txt`. `is_giga_am` in the model sets the 64-dim features.
- **The `models.json` rows:**
  - Set `gigaam-v3-e2e-rnnt`.
  - URL base `https://huggingface.co/csukuangfj/sherpa-onnx-nemo-transducer-punct-giga-am-v3-russian-2025-12-16/resolve/a6039be7cee829a9044a69ac0ebaf1c191217c97/<file>`.
  - License `MIT`, and the same allowed hosts as Parakeet.
  - The sizes and LFS sha256s were read with `curl -sI` on 2026-11-02. The `tokens.txt` sha256 was computed from the file, because its ETag is a git oid.

| file | size | sha256 |
|---|---|---|
| `encoder.int8.onnx` | 224570820 | `369f35a71bf288d3b8e0391fabd8dba5f2314088d440bca474056b7b4b6e66bf` |
| `decoder.onnx` | 4600132 | `38fc7475443ea2a26f63211ca350f73ac50fff824ab7a3876ee2bd610c53bbc4` |
| `joiner.onnx` | 2712896 | `602ff7017a93311aad34df1437c8d7f49911353c13d6eae7a6ee7b041339465c` |
| `tokens.txt` | 13354 | `39abae20e692998290c574e606f11a9edef2902a1995463fcff63d1490cf22b7` |

- **The setup step `model-gigaam`:** automatic, depends on `disk-space`, and always downloaded (232 MB). Phase 4's language identification needs it on every machine. With it present, a Russian note can never lack its engine once setup is done.

**Rules,** exact copy. Added to `docs/specs/speech.md`:
- **R8** Russian uses GigaAM v3 e2e_rnnt through sherpa-onnx, like Parakeet, in chunks of at most 20 s.
- **R9** On the Russian reference (`shared/fixtures/speech/fleurs-ru.wav`), GigaAM's word error rate is at most 12 %.

And the **Known limits** section (from design §7.8): GigaAM can't transcribe English, which comes out as Latin-script nonsense. English terms inside Russian speech come out the same way. Punctuation and number style differ between the two engines.

Added to `docs/specs/recording.md`:
- **R28** The meeting language is a setting, Auto by default, kept in `settings.json`. An unreadable settings file is moved aside to `settings.json.bad`, and the defaults apply.
- **R29** Auto transcribes with Parakeet first; when at least `autoCyrillicShare` of the letters of its first `autoDetectSeconds` of microphone speech are Cyrillic and GigaAM is installed, the run starts over with GigaAM. Russian transcribes with GigaAM. Both sources use the same engine. A note takes the setting when it starts recording. Its language can be changed while it is recording or failed, and the next run uses the new one.
- **R30** Record is available only when the engine for the current meeting language is installed. Otherwise it shows why (`record.needs-model` or `record.needs-gigaam`).

**The Russian reference:**
- Content: FLEURS ru_ru test clips `1799`, `1697`, `1693` and `1694`, in the GigaAM spike's order (its `audio/` folder and `refs.json`; `gigaam-spike.md` names the folder), CC-BY-4.0. They are joined with 0.3 s of digital silence: about 39.8 s and 60 words.
- The `.txt` holds the raw FLEURS transcriptions joined by one space.
- **Threshold arithmetic:** the 12 % limit is three times GigaAM's 4.05 % FLEURS corpus rate, so at most 7 word errors on 60 words. That leaves room for clip `1693`'s digits, which the reference and the model may write differently.

**Strings:**

| key | en | ru |
|---|---|---|
| setup.step.model-gigaam | Downloading the Russian speech model | Загрузка модели для русской речи |
| settings.meeting-language | Meeting language | Язык встреч |
| settings.meeting-language.auto | Auto (Parakeet) | Авто (Parakeet) |
| settings.meeting-language.ru | Russian (GigaAM) | Русский (GigaAM) |
| settings.meeting-language.detail | Russian uses GigaAM: about twice as accurate on Russian, but it can't transcribe English. | Для русского используется GigaAM: на русском она примерно вдвое точнее, но английский не распознаёт. |
| notes.language | Language | Язык |
| record.needs-gigaam | Russian recording turns on when the Russian model has downloaded. | Запись на русском станет доступна, когда загрузится модель для русского. |

**UI:** Settings gets a Meeting language section with the two choices and the detail line. While recording, `RecordControl` shows a language select for the note being recorded, and a failed note's detail shows one beside Retry. Both call `notes_set_language`.

- [ ] **Step 1: Check the rows** with `curl -sI` against the table (the sizes, the LFS sha256s and the redirect hosts). Download `tokens.txt` into a new empty folder and run `sha256sum` on it. Read the license on the model card.
- [ ] **Step 2: Build the Russian reference** and check it: 16 kHz, mono, 16-bit.
- [ ] **Step 3: Write the failing tests:**
  - `engine.rs`:
    - `language_picks_the_engine` (`spec: speech R8`): Auto → Parakeet with 28 s chunks; Russian → GigaAm with 20 s chunks and its own file names
    - `missing_gigaam_is_model_missing` (`spec: speech R6`)
  - `runner.rs`:
    - `auto_routes_russian_speech_to_gigaam` (`spec: recording R29`): with Auto, a microphone whose first stretch Parakeet reads as mostly Cyrillic re-plans the chunks for GigaAM and decodes again; Latin speech and a missing GigaAM stay on Parakeet
  - `settings.rs`: `settings_default_save_reload_and_bad_file_moved_aside` (`spec: recording R28`)
  - `tests/runner.rs`:
    - `russian_without_gigaam_fails_with_model_missing_and_keeps_audio` (`spec: recording R29`)
    - `language_can_change_only_while_recording_or_failed` (`spec: recording R29`)
  - shell: `can_record_needs_the_engine_of_the_chosen_language` (`spec: recording R30`): Russian with GigaAM missing → `Err("record.needs-gigaam")`; Auto with Parakeet missing → `Err("record.needs-model")`; recording → `Ok`, so Stop stays available
  - Hardware, ignored: `gigaam_reads_the_russian_reference` (`spec: speech R9`), at most 7 word errors
- [ ] **Step 4: Run them; they fail.**
- [ ] **Step 5: Implement.**
- [ ] **Step 6: Run them; they pass,** then run every check.
  - Run the app once with the real `LOCALAPPDATA`, so setup downloads GigaAM.
  - Then run `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture gigaam_reads_the_russian_reference` and quote its output.
- [ ] **Step 7: Commit and push.** Message: `Transcribe Russian meetings with GigaAM, chosen by the meeting-language setting`.

### Task 11b: Re-transcription, and how long the audio is kept (owner, added 2026-11-02)

The owner asked: after a note is finished, it can be transcribed again with the other engine, and audio is kept only up to a budget — "keep only some amount of audio on the device". This changes the design's promise that a ready note's audio is always deleted (design 2 and 6.3): the design is amended in this task to *kept under a local budget, for re-transcription, never leaving the computer*.

**Files:**
- Modify:
  - `apps/windows/crates/delia-notes/src/{lib.rs, runner.rs}`: the runner keeps a ready note's WAVs while all kept audio stays under the budget; `retranscribe(id, language)`; the sweep at open and after each save, oldest first
  - `shared/config/recording.json`: `"audioRetentionBytes": 2147483648` (2 GB)
  - `apps/windows/shell/src/notes.rs`: the command `notes_retranscribe(id, language)`; `notes_get` and the detail carry `audioKept`
  - `apps/windows/ui/src/pages/Notes.svelte`, `shared/strings/catalog.json` and the generated files
  - `docs/specs/recording.md` (R31, R32, and R6/R22's "deleted once saved" reworded), `docs/specs/note.md` (`audioKept`), `docs/architecture/{privacy,storage}.md`, `plans/delia-design.md` (the amended promise)
  - `shared/fixtures/note/valid/ready-call.json` and the note fixtures: `audioKept` is not a note-file field; the store answers it from the folder, so no schema change

**Interfaces:**
```rust
// delia_notes::Notes
pub fn retranscribe(&self, id: &str, language: Language) -> Result<(), String>; // ready + WAVs present; runs the pipeline with that engine
pub fn audio_kept(&self, id: &str) -> bool;                                    // the WAVs are still in the folder
// the runner's DeleteAudio step: keep the WAVs when the total kept stays under audioRetentionBytes, else delete the note's own audio, oldest first until under
```

**Rules added to `docs/specs/recording.md`,** exact copy:
- **R31** A finished note's audio is kept on the computer, never beyond `audioRetentionBytes` of kept audio in total. At launch and after each save, the oldest notes' audio is deleted until the total is under the budget. Audio never leaves the computer.
- **R32** A ready note whose audio is still kept can be transcribed again with the engine for a chosen language: its lines and speakers are replaced, its warnings stay, and the run follows every rule of a first transcription.

**Strings:** `notes.action.retranscribe` (Re-transcribe / Переписать), `notes.retranscribe.auto` (Auto (Parakeet) / Авто (Parakeet)), `notes.retranscribe.ru` (Russian (GigaAM) / Русский (GigaAM)).

- [ ] **Step 1: Write the failing tests** in `tests/runner.rs`: `a_ready_note_keeps_its_audio_under_the_budget` (R31, small `audioRetentionBytes` via config override → audio deleted), `retranscribe_replaces_the_lines_with_the_other_engine` (R32, FakeEngines distinguishing the engine it got), `audio_past_the_budget_is_swept_oldest_first` (R31).
- [ ] **Step 2: Run them; they fail.**
- [ ] **Step 3: Implement** the keep-under-budget DeleteAudio, the sweep, `retranscribe`, the command, the UI action and the docs.
- [ ] **Step 4: Run them; they pass,** then run every check.
- [ ] **Step 5: Commit and push.** Message: `Keep a finished note's audio under a budget, and let it be transcribed again`.

### Task 12: Diarization and voice prints

**From:**
- `windows/src-tauri/src/speech/mod.rs`: `diarize` (the pyannote segmentation and the CAM++ embedding, unknown cluster count, and calls shorter than 2 s skipped)
- `windows/src-tauri/src/notes/builder.rs`: `merging_fragments`, `build_room`, `distance`
- `NotchBuddy/Sources/App/NoteModels.swift`: `mergingFragments` (centroids)
- the Coucou meetings plan G5: one print per turn, at most 10 s, with one extractor for the whole call

**Files:**
- Create:
  - `apps/windows/crates/delia-speech/src/diarize.rs`
  - `apps/windows/crates/delia-core/src/voice.rs`
  - `apps/windows/crates/delia-core/tests/voice_print_fixtures.rs`
  - `docs/specs/voice-prints.md`
  - `shared/fixtures/voice-prints/*.json`
  - `shared/fixtures/speech/two-voices.wav` and `two-voices.json` (the true turns)
- Modify:
  - `shared/config/models.json` (the diarizer rows), `NOTICE.md`
  - `shared/config/speech.json`: `"diarizer": {"set": "diarizer-pyannote3-campplus", "clusterDistance": 0.5, "minSeconds": 2, "minPrintSeconds": 1.5, "printMaxSeconds": 10, "callWords": 5, "roomWords": 20, "fragmentLongestSeconds": 3, "fragmentTotalSeconds": 20, "fragmentShare": 0.1}`
  - `apps/windows/crates/delia-core/src/transcript.rs`: `Turn` gains `print: Option<Vec<f32>>`; add `build_room`; update the test helpers
  - `apps/windows/crates/delia-notes/src/{engines.rs, runner.rs}`
  - `apps/windows/shell/src/setup.rs` (the step `model-diarizer`), the step-name map, the UI's `notes.stage.speakers`
  - `shared/fixtures/pending.json` (`"voice-prints": ["mac"]`)
  - `shared/strings/catalog.json` and the generated files
  - `docs/specs/recording.md` (R31), `docs/specs/setup.md` (step list), `docs/architecture/overview.md`
  - `shared/config/ported.json`

**Interfaces:**
- **Consumes:** `Turn`, `build`, `Transcript.voices` (Task 7); `Engines` (Task 8); `VoicePrint` (Task 3).
- **Produces:**

```rust
// delia_speech::diarize
pub fn diarize(models_dir: &Path, samples: &[f32]) -> Result<Vec<Turn>, String>;     // turns sorted by start, print: None; empty under minSeconds
pub fn turn_prints(models_dir: &Path, samples: &[f32], turns: &mut [Turn]) -> Result<(), String>; // unit-length print for turns ≥ minPrintSeconds (the extractor's raw norms are 5.6–15.9)
pub fn embedding_model() -> &'static str;                                            // the embedding file's sha256 from models.json
// delia_core::voice
pub struct FragmentParams { pub longest_s: f64, pub total_s: f64, pub share: f64 }
pub fn unit(v: &[f32]) -> Vec<f32>;
pub fn centroid(turns: &[Turn], speaker: &str) -> Option<Vec<f32>>;                 // R3
pub fn merging_fragments(turns: Vec<Turn>, params: &FragmentParams) -> Vec<Turn>;     // R2
pub fn quantize_q15(unit: &[f32]) -> Vec<i16>;                                      // R4
// delia_core::transcript
pub fn build_room(words: &[TimedWord], turns: &[Turn], params: &BuildParams, person_name: &dyn Fn(usize) -> String) -> Transcript;
// delia_notes::Engines gains
fn diarizer_installed(&self) -> bool;
fn diarize(&self, samples: &[f32]) -> Result<Vec<Turn>, String>;                     // diarize + turn_prints
fn embedding_model(&self) -> String;
```

**The diarizer:** sherpa-onnx `OfflineSpeakerDiarization`, with segmentation `segmentation.int8.onnx`, embedding `embedding.onnx`, `num_clusters` −1 and `threshold = clusterDistance`. Where it is set, put the comment `// shortcut: clusterDistance 0.5 comes from clean read speech (hw-tests B4: the error-minimizing similarity was 0.47–0.51; Coucou's 0.7 let 23 % of different-speaker pairs through); recalibrate on real calls.`

**Voice prints:** `SpeakerEmbeddingExtractor`, one stream per turn (`accept_waveform`, `input_finished`, `compute`), and one extractor for the whole call, dropped before returning.

**The `models.json` rows** (set `diarizer-pyannote3-campplus`, same allowed hosts as Parakeet; check each license on its model card and stop if it differs):

| file | URL | size | sha256 | license |
|---|---|---|---|---|
| `segmentation.int8.onnx` | `https://huggingface.co/csukuangfj/sherpa-onnx-pyannote-segmentation-3-0/resolve/9403a6902bb58e3d5ae8c7e77c3422de279db2e0/model.int8.onnx` | 1540506 | `d582f4b4c6b48205de7e0643c57df0df5615a3c176189be3fc461e9d18827b5d` | MIT |
| `embedding.onnx` | `https://huggingface.co/csukuangfj/speaker-embedding-models/resolve/0743f301363dec56491a490f6d6cbc9d67f9a3bf/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx` | 28281164 | `aa3cfc16963a10586a9393f5035d6d6b57e98d358b347f80c2a30bf4f00ceba2` | Apache-2.0 |

**`docs/specs/voice-prints.md` rules,** exact copy:
- **R1** A voice print is the speaker embedding of a turn's first `printMaxSeconds` at most, scaled to unit length. A turn shorter than `minPrintSeconds` gets no print, and its voice is never decided by print.
- **R2** A voice is solid when one of its turns lasts at least `fragmentLongestSeconds`, or when its turns add up to at least the larger of `fragmentTotalSeconds` and `fragmentShare` of all speech. When there are both solid voices and voices that are not, each turn of a non-solid voice moves to a solid voice:
  - by print, to the highest-cosine centroid, when the turn has a print and every solid voice has a centroid
  - otherwise, to the solid voice whose turn is nearest in time

  Turn times never change.
- **R3** A voice's centroid is the mean of its turns' prints, weighted by turn length and scaled to unit length. A voice with no printed turn has no centroid.
- **R4** A speaker's stored print is its centroid in `q15`: each component × 32767, rounded half away from zero, saved with the embedding model's sha256. The user's own microphone speaker never gets one.
- **R5** Single turns are never compared with each other. Matching is always against a centroid.

**Voice-print fixtures,** `shared/fixtures/voice-prints/`:
- `{"rules", "params": {"longest_s": 3, "total_s": 20, "share": 0.1}, "turns": [{"speaker", "start", "end", "print": [..] | null}], "expected": ["A", …]}` for:
  - `merge-by-print.json` (R2 R3 R5): A 0–8 s `[1, 0]`; a fragment 19–20.6 s `[0.9, 0.1]`; B 20–28 s `[0, 1]`. The fragment → A.
  - `merge-by-time.json` (R1 R2): a 1.0 s fragment with no print, next to B → B.
  - `merge-without-centroid.json` (R2): a solid voice with no print → time rule.
  - `no-solid-voice.json` (R2): all turns short → unchanged.
- `centroid.json` (R3): turns of 2 s `[1, 0]` and 6 s `[0, 1]` → `[0.316228, 0.948683]`, compared within 1e-6.
- `q15.json` (R4): `[0.6, 0.8]` → `[19660, 26214]`; `[1, 0]` → `[32767, 0]`; `[-0.6, -0.8]` → `[-19660, -26214]`.

**Rule added to `docs/specs/recording.md`,** exact copy:
- **R31** After the last chunk, speakers come from the computer's sound when it holds at least `callWords` words: its voices are told apart and merged (voice-prints R2), and the microphone stays Me. Otherwise, when the microphone holds at least `roomWords` words and more than one voice, everyone is on the microphone, as Person 1, Person 2, …. Otherwise nothing is diarized. Diarization runs only when the diarizer model is installed.

**Runner changes:**
- `AudioPrepared.diarize` is `engines.diarizer_installed()`.
- `Diarize` follows R31, with `StepFailed(DiarizeFailed)` on an error.
- `SaveReady` uses the turns. Each non-Me speaker found in `Transcript.voices` gets `VoicePrint { model: embedding_model(), q15: quantize_q15(centroid) }` when it has a centroid.
- Progress shows `Speakers`.

**The two-voice recording:** LibriSpeech `6930-75918-0004`, `1320-122617-0001`, `6930-75918-0005` and `1320-122617-0002`, from the NPU spike's `audio/` folder, joined with 0.3 s of digital silence (about 52 s). `two-voices.json` holds each turn's speaker and its start and end in ms. Add it to `source.json`.

**Strings:**

| key | en | ru |
|---|---|---|
| setup.step.model-diarizer | Downloading the voice separation model | Загрузка модели разделения голосов |
| notes.stage.speakers | Telling voices apart | Разделение голосов |

- [ ] **Step 1: Check the rows** with `curl -sI` and the model cards.
- [ ] **Step 2: Write the failing tests:**
  - `voice_print_fixtures` (`// spec: voice-prints R1 R2 R3 R4 R5`), reading `fixtures/voice-prints`
  - transcript: `a_room_recording_numbers_everyone_from_1` (Coucou's `build_room` case)
  - runner:
    - `call_audio_is_diarized_from_the_computers_sound` (`spec: recording R31`): a fake diarizer, 6 system words, two voices → `p2` and `p3`, each with a `q15` print, and Me with none
    - `room_audio_names_everyone_from_person_1` (`spec: recording R31`)
    - `a_diarizer_error_fails_the_run_and_keeps_audio` (`spec: recording R6`)
  - Hardware, ignored, in `delia-speech`: `diarizer_tells_two_voices_apart`. It runs `diarize`, then `turn_prints`, then `merging_fragments` on `two-voices.wav`. Then:
    - It prints the turns found and their similarity to each centroid.
    - It asserts exactly two voices.
    - It asserts that, with each found voice mapped to the true speaker it overlaps most, at least 90 % of the speech time is attributed correctly.
- [ ] **Step 3: Run them; they fail.**
- [ ] **Step 4: Implement.** Remove `voice-prints` from pending for windows (set it to `["mac"]`).
- [ ] **Step 5: Run them; they pass,** then run every check.
  - Run the app once so setup downloads the diarizer.
  - Run `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture diarizer_tells_two_voices_apart`.
  - If it splits or merges the voices, report the printed similarities. Don't change `clusterDistance` without the controller's decision.
- [ ] **Step 6: Commit and push.** Message: `Tell the voices of a call apart and keep a voice print per speaker`.

### Task 13: The live transcript

Last and separable: the slice works without it. It is in design §7.1 ("with a live transcript").

**From:** `windows/src-tauri/src/notes/mod.rs`: `Channel::take_chunk`, the bounded live buffer, `spawn_live`, and the tests `live_preview_memory_is_bounded_without_truncating_the_saved_audio`.

**Files:**
- Modify:
  - `apps/windows/crates/delia-audio/src/track.rs` (the live buffer)
  - `shared/config/recording.json`: add `"live": {"intervalMs": 1000, "minSeconds": 1.5, "quietTailSeconds": 0.5, "quietPeak": 0.01, "maxSeconds": 12, "keepSeconds": 30}`
  - `apps/windows/crates/delia-notes/src/{lib.rs, recorder.rs}`: the live thread; `Labels` gains `others`
  - `apps/windows/shell/src/notes.rs` (passes `s::notes_speaker_others()`)
  - `shared/strings/catalog.json` and the generated files
  - `docs/specs/recording.md` (R32, R33)

**Interfaces:**
- **Consumes:** `Track` (Task 5), `Engines::decoder` (Task 8).
- **Produces:**
  - `Track::take_live_chunk(&self) -> Option<(f64, Vec<f32>)>`: the start in seconds, and the samples
  - `Labels { me, person, others }`

**How it runs:**
- The decoder for the note's engine is loaded on a background thread when recording starts, and dropped at stop. Record returns at once.
- Every `intervalMs`, for each source, `take_live_chunk` → `decode`. Each result becomes a line `live-<n>`, with speaker `me` or `others`.
- When the first live line arrives, the note's speakers become `[me, others]`.
- Each live line is saved with the note and emits `Changed`.
- **One decoder per engine:** `Notes` holds one shared decoder per `EngineKind` (an `Arc`, built when first needed), used by both the live thread and the runner. Change `Engines::decoder` to return `Arc<dyn Decoder + Sync>`, and update Task 8's runner and fakes. A recording made while another note is processing then never loads Parakeet twice (about 1.2 GB each).

**Rules added to `docs/specs/recording.md`,** exact copy:
- **R32** While recording, each source's newest stretch is transcribed once it ends on a pause (its last `quietTailSeconds` stay under `quietPeak`) or reaches `maxSeconds`. Its lines appear at once: the microphone as Me, the computer's sound as Others. A stretch that stays under `quietPeak` throughout is skipped. The live buffer holds at most `keepSeconds`, and the WAV keeps everything.
- **R33** The final transcript replaces the live lines when the note is saved ready. A failed run keeps them.

**Strings:**

| key | en | ru |
|---|---|---|
| notes.speaker.others | Others | Собеседники |

- [ ] **Step 1: Write the failing tests:**
  - `track.rs`:
    - `live_chunks_end_on_a_pause_or_at_the_limit` (`spec: recording R32`)
    - `live_preview_memory_is_bounded_without_truncating_the_saved_audio` (`spec: recording R32`)
  - runner: `final_transcript_replaces_live_lines` (`spec: recording R33`). `failed_save_keeps_audio_and_previous_lines` from Task 8 already covers keeping them on failure; add `R33` to its tag.
- [ ] **Step 2: Run them; they fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them; they pass.** Run every check, and the Task 10 hardware test again: with the live transcript running, it still passes.
- [ ] **Step 5: Commit and push.** Message: `Show a live transcript while recording`.

### Task 14: Finish phase 1

- [ ] **Step 1: Run every check** in the Global Constraints. CI is green on `phase-1` (`gh run list --branch phase-1 --limit 5`; `shared` and `windows` show `completed success`).
- [ ] **Step 2: Run the hardware tests and the UI check** on this PC.
  - The hardware tests: `live_dual_capture`, `parakeet_reads_the_reference`, `gigaam_reads_the_russian_reference`, `diarizer_tells_two_voices_apart` and `a_played_recording_comes_back_as_a_transcript`.
  - Task 9's UI check, with every step skipped except `os-version` and `disk-space`.
  - Keep their output in `_prive/`.
- [ ] **Step 3: Check the docs.**
  - `AGENTS.md` lists the new commands: `SHERPA_ONNX_ARCHIVE_DIR`, the hardware tests and `ui-check.mjs`.
  - `docs/architecture/overview.md` names every crate.
  - `dependencies.md` has a row for each new dependency.
  - `privacy.md` lists the model hosts.
  - `pending.json` lists `recording`, `note`, `speech` and `voice-prints` as `["mac"]`.
- [ ] **Step 4: Whole-branch review** by a fresh reviewer, against `plans/delia-design.md` and this plan.
- [ ] **Step 5: Open the pull request** `phase-1` → `main`, with a summary, the check results, the hardware-test rates and what is left for the Mac plan. Merging follows the owner's go-ahead.
- [ ] **Step 6: Trim the plans** after the merge: delete this plan from `plans/` (git keeps it) and update `plans/README.md`.

---

## Self-review

- **Spec coverage:**
  - §7.1 pipeline order and the five guarantees:
    - failed step keeps audio: recording R6, R8, Tasks 2 and 8
    - saved before audio is released: R5, Tasks 2 and 8
    - lost-audio warnings stay: R17, R23, Tasks 5 and 8, plus note fixture `ready-call.json`
    - exact digital silence skipped: R3, speech R3
    - a failed chunk fails the run: R7
  - §7.1, the rest:
    - live transcript: Task 13
    - meeting language with per-note override: Task 11
    - Markdown export: note R4 and R9
  - §6.1:
    - the pipeline as a state machine with shared fixtures: Tasks 1 and 2
    - the note file with `schemaVersion` and valid and invalid round-trip fixtures: Tasks 1 and 3
    - Markdown export as a pure rule with fixtures: Tasks 1 and 3
    - speaker merging and voice-print matching: Task 12
  - §6.2: the modules core, audio, speech, store, net, notes and shell + ui, all in the crate graph. `calendar` and `ai` are not phase 1.
  - §6.3:
    - `%LOCALAPPDATA%` data folder and `notes/<id>/note.json`: Task 3
    - audio kept or swept after save: R5, R31
    - model downloads with allowed hosts and sha256: Task 4
  - §7.6:
    - prints per turn before deletion, averaged prints only, no print-based label under 1.5 s: Task 12
    - Coucou's 0.7 threshold not reused: Task 12
  - §7.8:
    - Parakeet on the CPU: Task 6
    - GigaAM through sherpa with 20 s chunks: Task 11
    - the known limits written into the spec: Task 11
  - §7.11:
    - model downloads with sha256, device test steps: Tasks 4, 5, 11 and 12
    - defaults: Auto language, system devices
    - the app usable during setup: phase 0, with Record gated per feature by R30
  - §10:
    - pins: Global Constraints
    - nothing hardcoded: `recording.json`, `speech.json`, `net.json`, `models.json`
    - strings: per-task tables
    - hardware tests opt-in and marked: Global Constraints
  - **Gaps, left on purpose** (see Calls made):
    - following the call app's devices (Coucou's `routing.rs`)
    - CPU thread auto-tuning
    - "keep the audio" (§6.3, "unless the user keeps it")
    - renaming notes and speakers (phase 3 / notes editor)
    - Mac phase 1
- **Step scan:** every test step names its tests and their key assertions, every code step its signatures and the values from the spec, and every run step its command and expected result. The two hardware thresholds are derived in their tasks.
- **Type consistency, checked across tasks:**
  - `NoteStatus`, `ErrorCode` (Task 2) → Tasks 3 and 8
  - `TimedWord` (Task 6) → Tasks 7, 8 and 12
  - `Turn` (Task 7) gains `print` in Task 12, which updates its constructors
  - `Transcript.voices` (Task 7) → Task 12
  - `EngineKind::for_language` (Task 6) gains `GigaAm` in Task 11
  - `Engines` (Task 8) gains three methods in Task 12
  - `Labels` gains `others` in Task 13
  - `TrackStatus::info()` → `SourceInfo` (Tasks 3 and 5)
  - `StepView.progress` (Task 4) → UI
  - The string keys used in the shell (`s::notes_title_default`, `s::notes_speaker_me`, `s::notes_speaker_person`, `s::notes_speaker_others`, `s::export_transcript`, `s::export_minutes`, `s::notes_action_export`) all exist in a task's table.
- **Review Focus:** five lines, each with its test added to its task (Tasks 3, 5, 8 and 11).
- **Proportion:** the plan carries signatures, rules, fixtures and test names; the bodies are left to the implementer. The exact copy is limited to the rules, strings, config values, model pins and the Markdown algorithm, which the spec fixes.

## Calls made (the owner was away; check these)

1. **The note file.**
   - Every number is an integer: times are in ms, peaks in permille, voice prints in q15. This keeps the byte-for-byte round trip exact between Rust and Swift, whose float printing differs.
   - The canonical form is `json.dumps(indent=2, ensure_ascii=False)` / `serde_json::to_vec_pretty` plus a newline. `tools/delia.py check` verifies it on the fixtures. The Mac needs a hand-written writer, because `JSONEncoder` prints `" : "`.
2. **Schema v1** holds everything phase 1 produces, including `language` and `voicePrint`, so the owner's notes from the slice need no migration when Tasks 11–12 land. It leaves out `titleEdited` (phase 3) and the summary fields (phase 2): each later addition bumps `schemaVersion`, with a default-filling migration in `store`. Readers are strict: all keys are required, and unknown keys are rejected.
3. **Warnings and errors are codes** in the note, worded at display time, so a note reads correctly after a language change.
4. **The note id** is the start time in ms, plus 1 while taken: no RNG and no new dependency.
5. **The pipeline machine** carries no note data. "Lost-audio warnings stay in the note" is therefore pinned by a runner test and a note fixture, not by a pipeline trace.
6. **Diarization failure fails the run,** keeping the audio, as the design's "a failed step keeps the audio" says. A missing diarizer model just skips the step.
7. **A failed audio deletion** leaves the note ready, and the next launch deletes the leftover, as Coucou does.
8. **Parakeet on the CPU keeps Coucou's 28 s chunks** (the design names only the NPU's 15 s). GigaAM uses 20 s, per the updated design and hw-tests B1.
9. **No CPU thread auto-tuning** (Coucou's `performance.rs`): 4 threads, capped by the CPU, from config.
10. **Devices follow Windows' defaults** (communications first, as Coucou's `communication_device`). Following the call app's own devices (`routing.rs`) moves to phase 3 with detection, which shares its session enumeration. There is no device picker in phase 1.
11. **Device recovery is in phase 1** (Task 5): without it, an unplugged headset loses the rest of the call.
12. **GigaAM always downloads** (232 MB), not only when Russian is chosen. Setup has no conditional steps, and phase 4 needs it everywhere. A Russian note without GigaAM fails with `model-missing` and keeps its audio, rather than falling back to Parakeet, so Retry gets the better engine.
13. **The setup device tests.** `mic-test` passes when audio packets arrive within 2 s, which says nothing about speech. `system-audio-test` passes when the loopback opens: with nothing playing, WASAPI loopback delivers no packets, and setup plays no sound by itself.
14. **Downloads are restart-safe, not resumable:** a leftover `.part` is discarded. One HTTP client (ureq, synchronous) is built now. Its request-and-reply helpers for phase 2 are not, since nothing in phase 1 would use them.
15. **Redirect hosts** may be written `*.domain`. The model rows allow `huggingface.co` and `*.hf.co`, because Hugging Face's CDN host is regional (`us.aws.cdn.hf.co` from this PC on 2026-11-02).
16. **The diarizer threshold** is cosine distance 0.5 instead of Coucou's 0.7 (hw-tests B4), as one config value with a `shortcut:` comment. Without real-call data it may split or merge voices; Task 12's hardware test measures it on two LibriSpeech voices. There is no second cluster-merge stage.
17. **"Turns shorter than about 1.5 s are never labelled automatically"** is read as: such turns get no print, and are placed only by the nearest-in-time rule.
18. **Test audio is committed** under `shared/fixtures/speech/` (about 1.5 MB English, 1.3 MB Russian, 1.7 MB two voices; LibriSpeech and FLEURS, CC-BY-4.0, attributed in `source.json`), so the hardware tests run on any PC without a download.
19. **The UI run check** drives Delia's own page through the WebView2 DevTools protocol, enabled for that launch only, instead of UI Automation's Invoke. It never sends input to the desktop.
20. **The sherpa-onnx static archive** comes through `SHERPA_ONNX_ARCHIVE_DIR`, sha256-checked in CI, rather than the crate's own build-time download.
21. **Out of scope for phase 1** (adjacent work, listed rather than done):
    - deleting a note from the app; its folder can be removed by hand
    - renaming notes and speakers
    - "keep the audio" (§6.3)
    - a device picker
    - the Mac
    - Coucou's per-app routing

    Phase 1's scope names the list, the detail and the export. Delete is the first of these to add, as a one-task follow-up: refuse while recording or processing, remove the folder, then the list entry, as Coucou's `notes_delete` does.
22. **One decoder per engine is shared** between the live transcript and the runner (Task 13), so recording during another note's processing doesn't load Parakeet twice.

## Not resolved

- **Whether WebView2 honours `WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS` next to the arguments Tauri passes.** Task 9 reports the UI check as not verified if the port doesn't answer.
- **Whether WASAPI loopback captures while the output is muted, or at zero volume.** Task 10's peak gate turns that into a clear failure, not a WER failure.
- **Real meeting audio** (codecs, crosstalk) is untested, and so are Parakeet's speed and memory on Russian from Rust. Task 10 is the first real end-to-end check.
- **The pyannote-segmentation and CAM++ licenses** (MIT, Apache-2.0) are as I recall them; Task 12 Step 1 checks them on the model cards.
