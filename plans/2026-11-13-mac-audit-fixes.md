# Mac fixes from the 2026-11-13 audit

**Goal:** the Mac app's findings of the repository audit of `main` at `d578cb2`, for the Mac session to fix, test and merge. Each item says what happens today, the concrete case, and the smallest fix found; the Mac session checks each against the code first, as nothing here was built or run on a Mac.

**Owner decision:** "Auto mode fully" (2026-11-13): fix, test and merge without asking, as the Windows half was.

## Items

1. **One recording note that cannot be saved stops every launch** (`apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift`, `recover`; `apps/mac/App/RecordingController.swift`, `apps/mac/App/DeliaApp.swift`).
   - Today a save failure, or the overflow error of `recoveryEnd`, inside launch recovery is thrown out of the whole loop, and Delia shows "Delia couldn't start" and quits. The note stays `recording`, so every later launch quits the same way, and the notes after it are never recovered.
   - Case: a recording note whose folder cannot be written (`chmod a-w notes/<id>`), or a valid note with `"startMs": 9223372036854775000`.
   - Windows logs that failure and goes on, as recording R22 says ("A failed save is logged; the next launch can still read recording from disk").
   - Fix: catch the per-note save and overflow errors as load failures already are (a `NoteStoreFailure`, then `continue`); `launch()` already shows the recovery notice for failure codes. This changes a documented Mac choice: the Mac note under R22 in `docs/specs/recording.md`, `docs/platforms/mac.md` ("a launch recovery that fails shows the same alert and quits") and `NoteTests.swift` (the two tests that pin the quit) change with it.
2. **The whole `note.json` is saved with a full flush every second while recording** (`RecordingController.statusChanged`, `NoteStore.captureStatus`).
   - Each monitor tick (`monitorIntervalMs`, 1000) loads, decodes, encodes and saves the note with `F_FULLFSYNC` and regroups the notes list, though the saved source infos (devices, received, peak, warnings) rarely change after the first seconds: about 3,600 full writes an hour, growing with the live transcript, each holding the store's actor while live lines and Stop wait.
   - Fix: when `value.sources.map(\.info) == note?.header.sources`, take the snapshots and the `lookupStalled` notice and return without saving. `RecordingControllerTests.swift` (the stale-reply test that sends two identical `sources: []`) then needs two different snapshots.
3. **A recording of only the computer's sound says "transcribing microphone"** (`apps/mac/App/Pages/NotePage.swift`, `ProgressLine`).
   - `NoteRunner` numbers only the recorded sources, so with the microphone blocked source 0 is the computer's sound, while `ProgressLine` reads 0 as the microphone. No test covers it.
   - Fix: give `ProgressLine` the note's recorded sources and name the source at that index; add a test.
4. **One retention budget read from two keys** (`apps/mac/App/TranscriptionApp.swift` `settings.retentionBytes` from `transcription-mac.json`, `RecordingController` `audioRetentionBytes` from `recording.json`).
   - Both are 2 GiB today; lowering one makes launch trim kept audio to it and each run let it grow back to the other. Windows has one key.
   - Fix: delete `retentionBytes` and pass `audioRetentionBytes`; its readers in `RunnerTests.swift`, `BenchMain.swift`, `ControllerHardwareTests.swift` and the row in `docs/architecture/configuration.md` change with it.
5. **Public functions only tests call:** `saveReadyThenSweep` (`NoteStore.swift`; `docs/architecture/storage.md`, `docs/platforms/mac.md` and recording R31's Mac note describe callers that do not exist), `wavSampleCount` (`Wav.swift`; production uses `recordedSampleCount`), and `CaptureSession.pause()` without a tick. Delete them, their tests and the sentences.
6. **The diarizer's gates are written twice:** 0.9, 0.8, 4 and 0.85 in `tools/delialib/transcription_evidence.py` and again in `SherpaGateTests.swift`. Move them to `shared/config/transcription-mac.json` (or the diarizer's config) and read them in both, so tightening one cannot leave the other behind.

## Changed on the Windows side, for the Mac to check

- `apps/mac/App/Generated/Strings.swift` lost the accessors of 72 strings no Swift file called; they are marked `"platforms": ["windows"]` in the catalog (PR #61). The Mac check-all has not run on it.
- Recording R32 now says a note already queued for re-transcription, or being re-transcribed, is refused with `notes.error.changed` (PR #62). Check that the Mac refuses it, or make it.
- The rules check now reads the tags in `apps/mac/AppTests/` (PR #61); a wrong tag there fails `delia.py check`.
