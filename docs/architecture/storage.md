# Storage

What the data folder holds and which code writes each file: `apps/windows/crates/delia-store`, `apps/windows/crates/delia-net`, `apps/mac/Packages/DeliaKit` and `tools/delialib/models.py`.

## Data folder

On Windows the data folder is `%LOCALAPPDATA%\cloud.lazarev.delia\` ([Windows](../platforms/windows.md)). It holds:

- `setup-state.json`: the saved setup state ([Guided setup](../specs/setup.md)), written by `apps/windows/crates/delia-store/src/setup_state.rs`. A file that is not valid is renamed to `setup-state.json.bad`, replacing an earlier one; one that another program holds is left where it is.
- `settings.json`: the user settings (the meeting language, recording R28), written by `apps/windows/crates/delia-store/src/settings.rs` through the shell commands, with the same rule for a file that is not valid (`settings.json.bad`).
- `delia.log`: Delia's error lines from this launch, created anew at each launch by `apps/windows/shell/src/lib.rs`; the log of the launch before is kept as `delia.previous.log`. They hold note ids, device names and OS errors, never call content.
- `notes/<id>/`: one folder per note, named by its id ([Note file](../specs/note.md), R5 and R8), managed by `apps/windows/crates/delia-store/src/notes.rs`:
  - `note.json`: the note file.
  - `mic.wav` and `system.wav`: the call's audio from the microphone and from the computer's sound. Kept under the retention budget of [Recording and transcription](../specs/recording.md) R31, for re-transcription (R32).
- `models/<set>/`: the files of each model set of the platform's manifest, `shared/config/models.json` on Windows, downloaded by `apps/windows/crates/delia-net/src/download.rs`, and `shared/config/models-mac.json` on the Mac ([Model downloads](../specs/models.md)); a row's path may have several parts under the set, as the Core ML model folders of the Mac's Parakeet do. A file being downloaded is `<file>.part` until its size and sha256 match. On the Mac, until plan 3, `python tools/delia.py models` fills the same folder the same way ([The delia.py tool](../development/tools.md)).
- `EBWebView\`: the WebView2 profile of the main window.

On the Mac the data folder is `~/Library/Application Support/cloud.lazarev.delia/` ([Mac](../platforms/mac.md)). It holds `setup-state.json`, written by `apps/mac/Packages/DeliaKit/Sources/DeliaStore/SetupState.swift` in the same format and with the same rule for a file that is not valid.

## Writes

`setup-state.json`, `settings.json` and each `note.json` are written whole by `apps/windows/crates/delia-store/src/atomic.rs`: to a temp file `<name>.<pid>.<n>.tmp` in the same folder, flushed to disk, then renamed over the old file. When another program holds the old file for a moment, as a virus scanner, an indexer or a backup tool does, the rename is tried again, `heldAttempts` times in all, `heldRetryMs` apart; reading `setup-state.json` or `settings.json` at launch waits out such a program the same way. Delia runs once at a time, so at launch the temp files a killed write left behind are removed from the data folder and from each note's folder.

| Key in `shared/config/storage.json` | Value | Meaning |
|---|---|---|
| `heldAttempts` | 10 | How many times a whole-file write tries to rename its temp file over a file another program holds, and a read of `setup-state.json` or `settings.json` tries to read it. |
| `heldRetryMs` | 50 | How long it waits between two tries. |

On the Mac, `apps/mac/Packages/DeliaKit/Sources/DeliaStore/AtomicWrite.swift` writes `setup-state.json` the same way, flushing it with `F_FULLFSYNC`, and at launch removes the temp files a killed write left in the data folder. macOS has no share modes, so no other program holds a file the way it can on Windows: nothing is tried again, and a `setup-state.json` that cannot be read is an error at once and is left where it is. Only Windows reads `heldAttempts` and `heldRetryMs`.

The Windows app writes a model file to `<file>.part` and flushes it to disk, then renames it into place only when its size and sha256 match. The `models` tool closes its `.part` before renaming it after the same size and sha256 checks; it does not explicitly flush it to disk.
