# Meeting detection

Delia noticing a meeting app on the microphone and offering to record it: the detector in `apps/windows/crates/delia-core/src/detection.rs`, the settings in `apps/windows/crates/delia-store/src/settings.rs`, the capture sessions' watch in `apps/windows/crates/delia-audio/src/sessions.rs`, its runner and the Settings commands in `apps/windows/shell/src/detection.rs`, the prompt in `apps/windows/shell/src/island.rs`, the Settings switches in `apps/windows/ui/src/pages/Settings.svelte`, on the Mac the detector in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Detection.swift` and the microphone's watch in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/MicrophoneWatch.swift`, the timings and the apps in `shared/config/detection.json` and the fixtures in `shared/fixtures/detection/`.

Windows implements these rules. The Mac has no detection yet; [its plan](../../plans/2026-11-16-mac-meeting-detection.md) brings the same rules to the notch island.

## What the user sees

- A call starts in Teams, Zoom, Webex, Slack, Discord or, on the Mac, FaceTime, or a meeting in Chrome, Edge, Firefox, Brave or, on the Mac, Safari, and the app starts using the microphone. A few seconds later the pill opens beside it with "Meeting detected · Zoom", Record and Not now.
- Record starts a recording in a note named after the app. Once the app has let go of the microphone for a while, as at the end of the call, the recording stops by itself and the note is transcribed.
- With "Record meetings automatically" on, a meeting app's call is recorded without the question, and stops the same way. A meeting in a browser is only ever offered.
- A recording started by hand is never stopped by detection.
- Settings has "Detect meetings", on by default, and "Record meetings automatically", off by default.

## Rules

- **R1** An app holds the microphone while one of its processes has an active capture session on an active capture device, whichever device it is. On Windows a process is named by its executable's file name without `.exe`, compared without regard to case with the names `apps[].windows` in `shared/config/detection.json` lists for each app. On the Mac a process is named by its bundle id, compared the same way with `apps[].mac`, which also lists the helper processes an app records the microphone in, as a browser's audio process, FaceTime's call service and Safari's WebKit process. Delia's own process never counts. When several apps hold it, they are taken in the file's order.
- **R2** An app's episode starts when it starts holding the microphone. It ends `graceSeconds` after the app last let go of it; holding it again before then continues the same episode, so a mute or a change of device that lets go for a moment is one episode. An end whose moment passed unseen, as across a sleep, is the end all the same: holding the microphone again after it is a new episode.
- **R3** While no recording runs, an app's episode is offered once, at the first moment the app holds the microphone and the episode started at least `sustainSeconds` before. When several apps are due at once, the first in the file's order is offered and the episodes of the others count as offered. An episode that sees a recording run, started by hand or by detection, counts as offered, so stopping a recording during a call offers nothing.
- **R4** An offer is the prompt on the pill: "Meeting detected · Zoom" (`detection.prompt`), with Record (`record.start`) and Not now (`detection.dismiss`). With `recordMeetings` on, a native app's offer, one whose `browser` is false, starts the recording instead (R5); a browser's is always the prompt. A newer offer replaces the prompt it finds. With the pill turned off ([Recording and transcription](recording.md) R40) a prompt shows nowhere, while an automatic start still records. The prompt goes after `promptSeconds`, or later, once the pointer has left the pill or UI Automation's Collapse; at once at Not now, at Record, when a recording starts, and when detection is turned off.
- **R5** The prompt's Record and the automatic start of R4 record as the tray's Record does ([Recording and transcription](recording.md) R25, R37), in a new note titled "Zoom · 11-16 14:05" (`notes.title.app`), the app's name and the local start time, or, with a connected calendar's event under way or about to start, the event's title ([Calendar](calendar.md) R10). A Record that is refused says why in the tray menu's dialog. The recording belongs to the offered app: when an episode of that app ends while the recording runs, Delia stops it, as Stop does. A paused recording is not stopped then and stays the user's (recording R36); the stop checks, as it takes the recording, that it is still that note's and not paused, so a Pause or another recording in between is never stopped. A recording that ended, by Stop or otherwise, or another recording running, ends its belonging to the app, and a recording Delia did not start this way is never stopped by detection; a recording that has not been reported running yet, as just after its start, still belongs to its app. A Record clicked after the app let go of the microphone is stopped at the end of the app's next episode.
- **R6** `detectMeetings`, on by default, and `recordMeetings`, off by default, are settings in `settings.json`, each saved before it is taken (recording R28). Turning detection off ends the watch at once, takes the prompt away and leaves a recording it started to the user. What detection decided and has not done when it is turned off, a prompt, a start or a stop, is not done, and an automatic start is not done once `recordMeetings` is off; one already past that check is done, and the switch returns after it. A recording whose devices are still opening when detection is turned off, also when it is turned on again meanwhile, belongs to no app. `recordMeetings` acts only while detection is on; Settings shows its switch off and disabled while detection is off.
- **R7** Detection never polls. On Windows it follows Windows' audio notifications: capture devices added, removed or changing state, capture sessions made on each active capture device, and each capture session's state. On the Mac it follows the audio server's: its list of processes, and whether each one runs input. Between them it wakes only at the detector's next moment during an episode: an offer's `sustainSeconds` or an end's `graceSeconds`. While no meeting app holds the microphone and no episode is open, it runs nothing. With detection off, nothing of it runs.
- **R8 (manual)** The prompt shows over a full-screen app, as a recording does ([Recording and transcription](recording.md) R40), and a screen reader hears it: the pill's name is the prompt's text, and its buttons are buttons with their names and Invoke.

## Settings and defaults

`shared/config/detection.json`:

| Key | Default | Meaning |
|---|---|---|
| `sustainSeconds` | 5 | How long an app's episode must have lasted before it is offered (R3). |
| `graceSeconds` | 20 | How long after an app last let go of the microphone its episode ends (R2), and a recording it owns stops (R5). |
| `promptSeconds` | 30 | How long the prompt shows when the pointer is not over the pill (R4). |
| `apps` | Teams, Zoom, Webex, Slack, Discord, FaceTime, Chrome, Edge, Firefox, Brave, Safari | Each app's `name` as the prompt and the note show it, `windows`, the executable names of its processes on Windows, empty for FaceTime and Safari, which only the Mac has, `mac`, the bundle ids of its processes on the Mac (R1), and `browser`, true for a browser, which is only ever offered (R4). |

`settings.json`: `detectMeetings` (true) and `recordMeetings` (false), R6. A file written before them gives the defaults.

## Failure and privacy

- Detection reads which processes hold a capture session, or on the Mac which run input, and their executable names or bundle ids, never their audio. Nothing of it leaves the computer or is saved.
- A watch Windows refuses, as when its audio service is not running, is logged as `meeting detection could not watch the microphone` with the HRESULT, and on the Mac as `meeting-detection-watch-failed` with the status; Delia works on without detection until the next launch or the next time it is turned on.
- A process whose name Windows or the Mac will not give, as a protected one, counts as no app.

## Fixtures

`shared/fixtures/detection/`:

| File | Rules | Cases |
|---|---|---|
| `detector.json` | R1 R2 R3 R4 R5 | `config`: the timings and two apps, a native one and a browser. `names`: the apps holding the microphone for a list of process names, in the file's order, without regard to case, Delia and unknown processes left out. `cases`: steps of one detector, each at a time in ms with the apps holding the microphone and the recording running (its note and whether it is paused), the action it gives (`prompt <app>`, `start <app>`, `stop` or none) and its next moment in ms, or none; a step `owns` gives a recording to an app, as the prompt's Record and R4's start do. They cover the first offer, a browser with automatic recording, several apps at once, a stop at the end of the owner's episode, a recording the recorder reports after the start that gave it, an episode that starts as the owned recording stops, another recording running, an end whose moment passed unseen, a short let-go, Record after the app let go, a recording by hand, Stop by hand, a paused recording, and a blip shorter than `sustainSeconds`. |

## Code

- Windows: the detector (R1 to R5) in `apps/windows/crates/delia-core/src/detection.rs`, replaying `detector.json` in `apps/windows/crates/delia-core/tests/detection_fixtures.rs`; the settings (R6) in `apps/windows/crates/delia-store/src/settings.rs`; the capture sessions and their notifications (R1, R7) in `apps/windows/crates/delia-audio/src/sessions.rs`; the runner on its own thread, the recordings it starts and stops, and the Settings commands in `apps/windows/shell/src/detection.rs`; the note's title in `apps/windows/shell/src/notes.rs`; the prompt (R4, R8) in `apps/windows/shell/src/island.rs`; the switches in `apps/windows/ui/src/pages/Settings.svelte`.
- Mac: the detector (R1 to R5, R7's next moment) in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Detection.swift`, replaying `detector.json` in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/DetectionTests.swift`; the audio server's process list and each process's input, and their notifications (R1, R7), in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/MicrophoneWatch.swift`, tested against a fake server in `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/MicrophoneWatchTests.swift` and against the real one by an opt-in hardware test ([Hardware tests](../development/hardware-tests.md)).
