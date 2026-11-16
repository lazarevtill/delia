# Mac meeting detection

**Goal:** the Mac app offers to record a meeting as Windows does: [Meeting detection](../docs/specs/detection.md) R1 to R8 on the notch island, for the Mac session to build, test and merge. Windows has it on `main` from `windows/meeting-detection`; nothing here was built or run on a Mac.

**Owner decision:** "i want exactly same idea of pill that allow start rec on meeting as user want ... as was done in coucou" (2026-11-16), with "Auto mode fully" (2026-11-13): build, test and merge without asking.

## What to reuse

- **The rules:** port `apps/windows/crates/delia-core/src/detection.rs` to DeliaCore as a pure value type: `holding` (R1), the episodes (R2), the offer (R3), prompt or start (R4) and the owned recording's stop, with the recording not yet reported still owned (R5), and `next`, the next moment (R7). Replay `shared/fixtures/detection/detector.json` in a DeliaCore test, tagged `spec: detection R1 R2 R3 R4 R5`, and remove `detection` from `shared/fixtures/pending.json`.
- **The apps:** add a `mac` list of bundle ids to each app in `shared/config/detection.json` (Zoom `us.zoom.xos`, Teams `com.microsoft.teams2`, Webex `Cisco-Systems.Spark`, Slack `com.tinyspeck.slackmacgap`, Discord `com.hnc.Discord`, Chrome `com.google.Chrome`, Edge `com.microsoft.edgemac`, Firefox `org.mozilla.firefox`, Brave `com.brave.Browser`, each to check on the Mac), and FaceTime (`com.apple.FaceTime`, native) and Safari (`com.apple.Safari`, browser), which Windows does not have. The Windows reader (`apps/windows/shell/src/detection.rs`, `App`) denies unknown fields: give it a `mac: Vec<String>` it ignores in the same commit, and say in R1 that a process is named by its bundle id on the Mac.
- **The signal (R7):** event-driven as `plans/delia-mac-design.md` §5 says: a snapshot of `kAudioHardwarePropertyProcessObjectList` and a listener on it, and on each process `kAudioProcessPropertyIsRunningInput`, named by `kAudioProcessPropertyBundleID`; Delia's own process left out. A listener only wakes the detector's owner, which reads again and steps; the only timer is the detector's next moment, one at a time.
- **The prompt (R4, R8):** the island's precedence is already recording, then the detection prompt, then notes ready (`plans/delia-mac-design.md` §6). Show "Meeting detected · Zoom" (`detection.prompt`), Record (`record.start`) and Not now (`detection.dismiss`) in the island's glass card, for `promptSeconds`, longer while the pointer is over it; real buttons with labels; announce it with `NSAccessibility.post(element:notification: .announcementRequested, …)`. Drop `"platforms": ["windows"]` from those catalog keys and from `notes.title.app`, which names the meeting's note.
- **Recording (R5):** the prompt's Record and the automatic start go through `RecordingController`'s Record with the title `notes.title.app`; the controller's note id then belongs to the app. Stop as the menu's Stop; never stop a paused one (recording R36).
- **Settings (R6):** "Detect meetings" (on) and "Record meetings automatically" (off, disabled while detection is off) in Settings → Recording, `detectMeetings` and `recordMeetings` in the Mac `settings.json`, saved before they are taken; the design's one-time card "Record Zoom, Teams and FaceTime calls automatically?" may set the second.

## Done when

- `apps/mac/scripts/check-all.sh` passes with the replay, a controller test for the owned stop and the paused case, and a Settings test for the two switches.
- A live check on the Mac with a throwaway process holding the microphone, as Windows' hardware test does (`sessions::tests::the_watch_wakes_when_another_process_opens_and_lets_go_of_the_microphone`), shows the prompt within a second of `sustainSeconds` and nothing running between notifications.
- `docs/platforms/mac.md`, `docs/specs/detection.md` (its scope line and Code section) and `docs/architecture/overview.md` describe the Mac's detection.
