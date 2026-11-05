# Storage

What the data folder holds and which code writes each file: `apps/windows/crates/delia-store`, `apps/windows/crates/delia-net`, `apps/mac/Packages/DeliaKit`, `apps/mac/App/RecordingController.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteCodec.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift` and `tools/delialib/models.py`.

## Data folder

On Windows the data folder is `%LOCALAPPDATA%\cloud.lazarev.delia\` ([Windows](../platforms/windows.md)). It holds:

- `setup-state.json`: the saved setup state ([Guided setup](../specs/setup.md)), written by `apps/windows/crates/delia-store/src/setup_state.rs`. An invalid file triggers a rename to `setup-state.json.bad`, replacing an earlier one; a failed rename is ignored; one that another program holds is left where it is.
- `settings.json`: `{"version": 1, "meetingLanguage": "auto"}` or `"ru"` for Russian (recording R28), written by `apps/windows/crates/delia-store/src/settings.rs` through the shell commands, with the same rule for a file that is not valid (`settings.json.bad`).
- `delia.log`: Delia's error lines from this launch, created anew at each launch by `apps/windows/shell/src/lib.rs`; the log of the launch before is kept as `delia.previous.log`. App-written diagnostics hold note ids, device names, paths and OS errors. Log creation and rotation failures do not stop startup; a failed rotation can lose the earlier log. This is stderr redirection, not a content-redaction layer.
- `notes/<id>/`: one folder per note, named by its id ([Note file](../specs/note.md), R5 and R8), managed by `apps/windows/crates/delia-store/src/notes.rs`:
  - `note.json`: the note file.
  - `mic.wav` and `system.wav`: the call's audio from the microphone and from the computer's sound. Kept under the retention budget of [Recording and transcription](../specs/recording.md) R31, for re-transcription (R32).
- `models/<set>/`: the files of each model set in `shared/config/models.json`, downloaded by `apps/windows/crates/delia-net/src/download.rs` ([Model downloads](../specs/models.md)). A file being downloaded is `<file>.part` until its size and sha256 match.
- `EBWebView\`: the WebView2 profile of the main window.

On the Mac the data folder is `~/Library/Application Support/cloud.lazarev.delia/` ([Mac](../platforms/mac.md)). The app writes `setup-state.json` (and a `.bad` file if an invalid file was successfully set aside) through `apps/mac/Packages/DeliaKit/Sources/DeliaStore/SetupState.swift`, in the same format and with the same rule for a file that is not valid. The app instantiates NoteStore after the instance lease and writes `notes/<id>/note.json`, an optional `note.json.bad`, and `mic.wav` and `system.wav` in each note folder. RecordingController performs launch recovery, saves the new recording before audio opens, persists source snapshots and saves Stop before teardown.

The Mac model-fetching tool also defaults to `models/<set>/` there; `DELIA_MODELS_DIR` or `--dir` selects another folder. `shared/config/models-mac.json` lists every file under each compiled Core ML model folder, so a row's path may have several parts. The tool stages each file as `<file>.part` and checks its size and sha256. The Mac app has no model-download setup step. Speech tests and the bench load the local files; bench measurements and private meeting inputs are kept outside tracked source under `_prive/` ([Hardware tests](../development/hardware-tests.md)).

## Writes

`setup-state.json`, `settings.json` and each `note.json` are written whole by `apps/windows/crates/delia-store/src/atomic.rs`: to a temp file `<name>.<pid>.<n>.tmp` in the same folder, flushed to disk, then renamed over the old file. When another program holds the old file for a moment, as a virus scanner, an indexer or a backup tool does, the rename is tried again, `heldAttempts` times in all, `heldRetryMs` apart; reading `setup-state.json` or `settings.json` at launch waits out such a program the same way. Delia runs once at a time, so at launch the temp files a killed write left behind are removed from the data folder and from each note's folder.

| Key in `shared/config/storage.json` | Value | Meaning |
|---|---|---|
| `heldAttempts` | 10 | How many times a whole-file write tries to rename its temp file over a file another program holds, and a read of `setup-state.json` or `settings.json` tries to read it. |
| `heldRetryMs` | 50 | How long it waits between two tries. |

On the Mac, `apps/mac/Packages/DeliaKit/Sources/DeliaStore/AtomicWrite.swift` writes `setup-state.json` and each `note.json` through a same-folder `<name>.<pid>.<n>.<uuid>.tmp` file. It creates that unpredictable name exclusively with `O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY` and mode `0600`; an existing entry is refused without touching it or its target. Writing and `F_FULLFSYNC` use the same descriptor, with `fsync` as the fallback only on ENOTSUP, EINVAL or ENOTTY, before the rename replaces the destination. Startup cleanup removes regular, nonsymlink temp files matching either the UUID pattern or the older pattern without a UUID, in the data folder at launch and in each note folder when the store is initialized. Cleanup must run after acquiring the instance lease. macOS has no share modes, so no other program holds a file the way it can on Windows: nothing is tried again, and a `setup-state.json` that cannot be read is an error at once and is left where it is. Only Windows reads `heldAttempts` and `heldRetryMs`.

The Windows app writes a model file to `<file>.part` and flushes it to disk, then renames it into place only when its size and sha256 match. The `models` tool closes its `.part` before renaming it after the same size and sha256 checks; it does not explicitly flush it to disk.

The Windows retry helper retries only OS errors 5, 32 and 33. Model-file renames do not use it: a failed rename fails the download and attempts to delete the `.part`. Cached valid models return before stale `.part` cleanup. Temp cleanup removes regular files matching `<name>.<digits>.<digits>.tmp`; it is best effort.

## Windows save boundaries

A new Windows recording is saved before capture opens. The final ready note and global meeting-language setting update memory only after a successful save. Other note changes keep their memory state when saving fails, and setup save failures also leave the runner changed. [Recording](../specs/recording.md) describes what can be lost at restart.

Windows retention can delete one WAV while the other is locked. Re-transcription is offered when either WAV path exists; it does not check that all original sources remain. [Recording](../specs/recording.md) R31 and R32 describe the sweep and replacement transcript.

## Mac notes

DeliaStore owns notes through a serial NoteStore actor. Each notes/id folder contains note.json and the capture WAVs. A save validates the complete note, writes a same-directory temporary file, flushes and atomically renames it with writeAtomic. Only owned stale temp files are cleaned after the instance lease. The Mac envelope and quarantine rules are in [Note file](../specs/note.md).

list returns ListedNote headers and audioKept, never transcripts, speaker arrays or My notes. Independent bounded header reads and validation run on the system worker pool while the caller is suspended; completion returns all sorted results without blocking a cooperative executor thread. Atomic writes permit these concurrent readers. Recovery and retention use synchronous listing within their serialized read-modify-write operations. There is no index, full-note cache or idle listing worker; note mutations remain serial. load reads one full note. update is used by RecordingController to persist Stop boundaries and final status; it reads the latest note and atomically applies the supplied change under the store actor, preserving other fields. create persists the recording before returning its id. participate durably enrolls each prepared source before its IOProc starts. captureStatus accepts only the recording generation and a newer sequence while the note is still recording. recover(length:reconcile:) preserves participation, persists the exact target, reconciles every expected WAV, persists processing and returns ResumeCandidate(id:endMs:); missing audio is recorded as failed instead. Only failures from the supplied WAV functions become audio-unreadable. Every save failure propagates unchanged to the caller. Sample-to-millisecond multiplication, upward rounding and end-time addition are checked; overflow throws EOVERFLOW before saving a boundary or reconciling audio. RecordingController supplies both WAV functions at launch, so storage has no audio-module dependency. It exposes returned processing ids without starting a decoder, then sweeps only ready-note audio. Stop captures its continuous tick before suspension and persists stopSamples/endMs before device teardown. A failed pre-close save still closes devices; final status requires complete cleanup/finalization and exact enrolled WAV lengths. Status replies are rejected before saving and again after suspension if the recording id, generation or sequence is stale.

saveReadyThenSweep saves first and invokes retention only on success. sweep counts bytes of ready-note WAVs, including partial leftovers, and selects oldest first. Before deleting a selected note's audio, it loads and validates the complete note and checks that it is still ready. A validation or read failure keeps the audio, skips that note for the rest of the sweep and is reported; current-version malformed notes follow load's quarantine rule. Deletions are attempted independently, and a failed deletion does not stop work on other notes. Both methods return RetentionResult: changed lists ids with at least one WAV removed, and failures lists each failed deletion with its note id, source and delete-failed code, or a full-note check failure with its id and note-invalid, note-newer or note-unreadable code. Failures contain no note text, paths or raw OS error descriptions. Protected or undeletable audio can leave the total above budget. Recording, processing and failed audio is never budget-deleted. audioKept requires every recorded source, including a silent open source. A full-note parse error discovered during recovery is surfaced rather than silently losing that note.

At launch RecordingController consumes the sweep's failures, shows their distinct safe codes through the existing status message and logs only those codes. Per-note retention failures do not discard recovered processing ids or stop the rest of the sweep.

## Clocks

Windows `apps/windows/crates/delia-store/src/lib.rs` returns signed wall-clock Unix milliseconds, truncating sub-millisecond precision toward zero. Mac `apps/mac/Packages/DeliaKit/Sources/DeliaStore/Clock.swift` rounds Unix milliseconds down. Neither helper supplies a monotonic clock; Windows capture keeps its own `Instant` in the recorder.
