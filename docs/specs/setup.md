# Guided setup

The Setup page and the step runner behind it: the steps, the rules both apps implement, the settings in `shared/config/setup.json`, the Mac model steps in `shared/config/model-steps-mac.json`, the saved state in `setup-state.json` and the fixtures in `shared/fixtures/setup/`.

## What the user sees

- On Windows, a launch before setup is complete opens the main window on a draft with the cursor in My notes, so the user can type at once ([Note file](note.md) R13, R14); a launch at login opens no window (R18). On the Mac, it opens on the Setup page.
- Every page stays usable; setup is never a modal and never a form: it asks nothing.
- Home shows how many steps are done until setup is complete, with a link to Setup: "{done} of {total} done" on the Mac, "Setting up Delia: {done} of {total} done" on Windows, where the Notes page shows it too, above the note. On Windows, once setup completes, both say "Ready" until the next launch.
- On Windows, Setup is in the sidebar only when setup was not complete at launch.
- Settings has a Setup section.
- A microphone the user turned off in the system's privacy settings gets one card: microphone access is off, so Delia records only the computer's sound, with the way to the setting and a button that opens it. Delia checks again by itself when it becomes active (R20).

## Steps

On Windows seven steps are defined, all automatic, in this order:

- `os-version` and `disk-space`, with no dependencies.
- `mic-test` and `system-audio-test`, with no dependencies. Each opens the device a recording would use ([Recording and transcription](recording.md) R15) for `probeSeconds` (R16).
- `model-diarizer`, `model-parakeet` and `model-gigaam`, which depend on `disk-space`. Each runs `install_set` for the set `shared/config/speech.json` names for the diarizer or for its engine ([Speech to text](speech.md)): `diarizer-pyannote3-campplus`, `parakeet-tdt-0.6b-v3-int8` and `gigaam-v3-e2e-rnnt` ([Model downloads](models.md)). They download one set at a time (R17). Each shows how far it is in percent while it downloads.

On the Mac eight steps are defined, in this order:

- automatic `os-version` and `disk-space`, and external permission steps `mic-test` and `system-audio-test`, all without dependencies. The external steps use no automatic worker slot. They remain waiting while an OS dialog or missing permission is unresolved and become done only after a passing probe. First-launch OS requests start automatically, microphone first and system audio second.
- the model steps of `shared/config/model-steps-mac.json`, all automatic: `model-parakeet` and `model-diarizer` depend on `disk-space` and verify, or download, the set `parakeet-ultra-coreml` or `diarizer-pyannote3-campplus` of `models-mac.json` ([Model downloads](models.md)), showing the percent of the set's bytes done while they run; `load-parakeet` and `load-diarizer` depend on their set's download step and load it once (R21). The sets download one at a time (R22).

The Mac has no blank first-note editor; a blank first note is a separate Mac design requirement, outside R13.

## Rules

- **R1** On `start`, every automatic step whose dependencies are all done starts, up to `maxParallel` running at once, in definition order. Before `start`, an event changes states by its rule but starts no step and shows no card; what it makes eligible starts on `start`. A second `start` changes nothing and produces no effect.
- **R2** When a step becomes done, any step whose dependencies are now all done becomes eligible. Every free slot starts the next eligible automatic step in definition order.
- **R3** A step that needs the user moves to `waitingForUser` (its card shows) once its dependencies are done. It uses no slot and never delays an automatic step. `userCompleted` makes it done.
- **R4** `failed` keeps the step's reason and leaves its dependents pending; its freed slot starts the next eligible automatic step, as in R2. `retry` on a failed step makes it pending, and it starts when a slot is free.
- **R5** `userSkipped` is accepted for a failed step or a waiting card. The step and all its transitive dependents become skipped.
- **R6** `rerun` on a done or skipped step makes it, every skipped step it depends on (transitively), and all their transitive dependents pending; then R1–R3 apply. Any step reset this way that still depends, directly or transitively, on a skipped step becomes skipped again, as in R5. While any step it would reset is running, `rerun` is refused: it changes nothing and produces no effect, as in R9.
- **R7** On launch, done and skipped steps keep their saved state. On Windows, a saved state held by another program is retried first ([Storage](../architecture/storage.md)); Mac reports read errors immediately. A saved state that cannot be read counts as no saved state for that launch, which then does not save the state, so the file keeps its steps for the next launch. Every other saved state, and every step with no saved state, becomes pending. Saved steps that are no longer defined are dropped. A step that depends, directly or transitively, on a skipped step becomes skipped too, as in R5.
- **R8** Setup is complete when every step is done or skipped.
- **R9** An event that names an unknown step, or is not valid in the step's current state, changes nothing and produces no effect.
- **R10** Step definitions with an unknown dependency, a duplicate id or a cycle are rejected when the runner is created. A maxParallel below 1 is rejected too.
- **R11** Versions compare as dotted numbers, with missing parts read as 0 (`15` = `15.0.0`). Each part is ASCII digits only, at most 18446744073709551615 (2^64 − 1). A version with any other part, such as a letter, a sign or an empty part, cannot be compared, and the check fails with `setup.fail.os-unknown`.
- **R12** `disk-space` passes when the free bytes on the data folder's volume are at least `minFreeDiskBytes`. An error reading them fails the step with the OS error.
- **R13** The app is usable during setup. Setup is a page and a progress summary, never a modal or a form. Setup is complete at launch when it is complete before `start` (R1), after R7 and R15.
  - On Windows, a launch at which setup is not complete opens the window on the first run's draft in Notes, with the cursor in My notes ([Note file](note.md) R14), or on Setup when no draft can be made. A launch at login opens no window and makes no draft (R18); while setup is not complete, the first Open after it opens on the draft. Setup's progress shows above the note and on Home until setup is complete; then both say "Ready" until the next launch, and never at a launch at which setup is complete. The sidebar shows Setup only when setup was not complete at launch; the page stays reachable from Home's progress link, and Settings keeps the steps (R14).
  - On the Mac (manual), the first launch opens on the Setup page, and the sidebar shows Setup only when setup was not complete at launch.
- **R14 (manual)** Settings → Setup lists every step with its state. Windows automatic failures show Retry or Skip, except a `mic-test` failed while microphone access is off, which shows Open microphone settings and Skip (R20), and done or skipped steps show Run again. Mac automatic checks retain these controls; external permission steps show waiting and Skip until resolved, with Run again on done/skipped steps. Only authorization denial shows a source-specific Settings card. Activation rechecks automatically, without a timer or Retry.
- **R15** At launch, a model step saved as done whose set is not installed is run again (`rerun`), before `start` (R1).
  - Mac: the check is `ModelCatalog.installed`, the size-only presence check of [Model downloads](models.md) R6, run once just after launch for each download step saved as done; a set that is present is verified and loaded again instead (R21), and its steps show running until it is ready.
- **R16** `mic-test` passes when the microphone opens and delivers audio within `probeSeconds` that is not all exact digital silence, which a muted microphone sends (`setup.fail.mic-muted`). `system-audio-test` passes when the loopback opens. Both probes fail if the stream reports an error during the probe. Neither keeps any audio. A failure names its cause. Windows uses automatic failure/retry controls; its `mic-test` first reads whether microphone access is off (R20), and then fails at once with the card's text, without opening the device. Mac permission steps instead remain waiting on denial, unavailable hardware or mute; a muted microphone shows `setup.fail.mic-muted` and is still available to Record. A saved done permission returns to waiting when the current probe no longer passes. Microphone authorization waits separately from bounded driver opening; the system probe actually constructs/starts the tap and aggregate. Sampling starts after the permission operation and successful open, for the full probe interval. A timed-out open never grants or denies permission and retains its source lease through late cleanup. Denial has one Settings card per source, after the OS request; activation rechecks it.

On Mac, a source leased by CaptureSession returns occupied on an activation probe. Its health, warning state and completed setup step stay unchanged; the controller rechecks pending sources after recording returns to idle and when their leases are released. A timed-out open can outlive Stop: if the idle probe is still occupied, a one-shot lease-release callback rechecks it after late cleanup. Registration also checks whether the lease has already ended, so a release cannot be missed. From the Record click through cleanup retries and source opens, new probes and lease-release rechecks are deferred. They run after startup finishes, including failure; an occupied source stays pending until recording ends or its lease is released. An explicit microphone authorization denial still takes effect immediately. Failed probe cleanup retains the resource and source lease for a retry on the next probe, logs only operation/status codes and reports unavailable until cleanup succeeds. Each probe drain pass consumes at most the ring capacity and checks the sampling deadline between packets, then suspends for the configured writer poll interval. Continuous refill cannot prevent other probes from running or hold the source lease past sampling and cleanup. The probe checks C ring error flags before and after conversion, at the end of sampling and after cleanup. A malformed packet, abnormal stop or format/device change invalidates the stream and discards all probe samples, including earlier nonzero audio. It reports unavailable only after cleanup, so the permission step stays waiting or returns to waiting. No idle retry timer runs.

- **R17** On Windows the model steps download one set at a time. A model step waiting for its turn is running, keeps its slot (R1) and shows no progress yet. The next set is the one notes needed most recently: the engine of a note being recorded, or of a note waiting for its engine, Auto's wait for GigaAM included ([Recording and transcription](recording.md) R29, R30); otherwise the first in definition order. A download that has started is never interrupted. This order is the Windows shell's, outside the runner of R1 to R10; the Mac's is R22.
- **R18** Launch at login is on by default, and is not an action on the user's behalf. Once setup is complete (R8), at launch or when its last step ends, the app registers itself to start at login, once: its own data records that it did, and it never registers again, so a user who turns it off, in the system's settings or by removing the registration, stays off. A registration the system records as turned off by the user, found before the first registration, is the user's choice too, and the app does not register. A launch at login starts with no window, whatever setup's state, and so with no first-run draft (R13). Only Windows implements R18 yet.
  - Windows: the registration is a string value under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, named by the identifier in `shared/config/app.json` and holding `"<path of delia.exe>" --login`. The system's record is the binary value of the same name under `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run`, which Task Manager's Startup apps and Settings > Apps > Startup write: a first byte of 02 or 06 is on, 03 or 07 off, any other odd byte is read as off, and no value is on. Delia reads it and never writes it. The app's own record is `launchAtLoginRegistered` in `settings.json`, saved after the Run value, so a write that failed is tried again at the next launch; until it is saved, the switch still saves a choice first (R19). While the Run value is there and not turned off, each time setup is complete it is pointed at the running `delia.exe`, so a new version in another folder still starts at login; a value turned off is left as it is.
  - Mac, not built yet: `SMAppService.mainApp`, registered once setup is complete so that macOS's notice does not arrive with the permission dialogs.
- **R19** Settings has a launch-at-login switch that shows the state the system has, read again each time Settings is shown, when the app becomes active, and when the app registers itself (R18) or a change of the switch ends, also one that failed, while Settings is open. Turning it on or off records the choice first (R18), so a choice that cannot be saved is refused and changes nothing; then on registers the running app and off removes the registration. When the system records that the user turned it off, the switch shows off and cannot be turned on, and Settings names the system's own switch, with a button that opens it: the app never changes the system's record of the user's choice. Only Windows implements R19 yet.
  - Windows: the state is `on` when the Run value is there and not turned off, `off` when there is no Run value, and `windowsOff` when Explorer records it turned off. On writes the value with the running `delia.exe`, off removes it. When Explorer still records Delia as turned off from before, turning the switch on adds the value, so that Windows' own switch lists Delia, and Settings then names it. The button opens `startupAppsUri`.
  - Mac, not built yet: `SMAppService.status`, refreshed when Delia becomes active; "requires approval" gets a card that opens Login Items (`openSystemSettingsLoginItems()`).
- **R20** A permission the user denied in the system's privacy settings gets one card: what stops working, the way to the setting, and a button that opens that settings page. Meanwhile the permitted source records alone ([Recording and transcription](recording.md) R25). The app checks again by itself each time it becomes active: never on a timer, never while idle, and with no Retry. A check that finds the permission granted again removes the card.
  - Windows: only the microphone has a permission; the computer's sound, a loopback of the playback device, has none. Microphone access is off when any of four `Value` strings reads `Deny`, in any case: under `HKEY_LOCAL_MACHINE` or `HKEY_CURRENT_USER`, on `Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone` or on its `NonPackaged` subkey, which holds the switch for desktop apps such as Delia. Settings > Privacy & security > Microphone writes them; which switch writes which value on a given Windows build is an owner's check ([Hardware tests](../development/hardware-tests.md)). Windows has no switch for one desktop app, so the per-program subkeys under `NonPackaged`, which hold only usage times, are not read. A missing key or value, or any other text, is not a denial, and a consent store that cannot be read counts as not denied; an open that Windows refuses still fails in its own words (R16). Delia reads these values and never writes them.
    - The card says "Microphone access is off, so Delia records only the computer's sound. Windows Settings → Privacy & security → Microphone." (`permissions.mic-denied`), with Open microphone settings (`permissions.open-mic-settings`), which opens `microphoneSettingsUri`.
    - It shows on Home and on the Notes page while no recording runs. On Setup and in Settings' step list the microphone step is the card: `mic-test` fails with the card's text without opening the device (R16), and shows Open microphone settings and Skip instead of Retry (R14).
    - Delia becomes active when its window gets the focus, as the page's focus event or Windows' activation of the window reports it, and when a window is made again from the tray or a second launch. When a check finds access on after the previous check found it off, a failed `mic-test` runs again by itself (R4). A `mic-test` already done stays done when access is turned off later, and setup stays complete; the card follows the consent store.
    - Record still tries the microphone, so a consent store read wrongly never costs a recording its microphone. Windows refuses a desktop app's open while access is off (`E_ACCESSDENIED` from `IAudioClient::Initialize`), so the microphone gets `unavailable` and the computer's sound records alone (recording R25); that every Windows build refuses rather than sending silence is not verified ([Hardware tests](../development/hardware-tests.md)). While recording, the microphone's line in the Record control says "Access is off in Windows Settings" (`record.source.denied`) instead of "Not connected" when it did not open. The tray menu's source line ([Recording and transcription](recording.md) R37) does not tell the two apart.
    - Access turned off during a recording reaches the open stream however Windows delivers it, which is not verified ([Hardware tests](../development/hardware-tests.md)): a stream error is `disconnected` (recording R17), each reopen of recording R16 fails while access is off, the computer's sound records on, and the next check shows the card's state.
  - Mac (R14, R16): one card per source, the microphone and the system audio, in the Record controls of the menu and the window, after macOS's own dialog; the pane URLs and manual paths are in recording R30. `NSApplication.didBecomeActiveNotification` rechecks.
  - Only Windows implements the consent store reads, the card on Home, the Notes page and the microphone step, and the Record control's wording yet.

- **R21** Mac: a model set is ready only when every file of the set is verified against the manifest, downloaded where it is missing or damaged ([Model downloads](models.md) R4), and its first load has succeeded: the engine's one warm-up decode on the decoder pool's shared lane, or the diarizer's models created and released once its `ModelAdmission` permit is granted, which never happens while a recording runs ([Recording and transcription](recording.md) R33). Installed files alone are not ready. A download step is done once its set is verified, and the load step once the load succeeds; a step that starts after its set is ready finishes at once. A set that fails its download or its load fails its running steps with `setup.fail.download` and the failure's code, and shows Retry; Retry asks for the set's work again, and nothing retries by itself. A set that was ready and later goes missing or fails to load, when a run or the live worker meets it, fails its steps again, done ones included, so setup is no longer complete until a Retry makes it ready under a new generation; a ready report of an older generation changes nothing.
- **R22** Mac: model work runs one set at a time. The next set is the engine of a note being recorded or waiting for it, which also stops an optional set's transfer in progress; the stopped transfer keeps its `.part` and waits behind it ([Model downloads](models.md) R5). Record never waits for a model, and Stop saves the note processing whether or not the engine is ready ([Recording and transcription](recording.md) R30). A processing note waiting for a set keeps all its audio and runs once the set's ready event arrives: each event wakes waiting notes once, a repeated event or a repeated request admits no second run, and no timer or poll runs while it waits. A note that needs a set which went missing after it was ready waits for that set's next ready generation (R21), which counts even when it arrives while the loss is still being reported; one whose set is still downloading or loading, or failed and waits for its Retry, waits for that work's ready event.

## Settings and defaults

`shared/config/setup.json`:

| Key | Default | Meaning |
|---|---|---|
| `maxParallel` | 3 | How many automatic steps run at once (R1, R2). |
| `minFreeDiskBytes` | 5000000000 | The free bytes `disk-space` needs (R12). |
| `minVersions` | `windows` 10.0.22000, `macos` 26.0 | The lowest system version `os-version` accepts on each platform (R11). |
| `progressIntervalMs` | 250 | The shortest time between Windows model-download progress reports. Mac does not read this field. |
| `startupAppsUri` | `ms-settings:startupapps` | The Windows Settings page with the user's own launch-at-login switch, Settings > Apps > Startup (R19). Mac does not read this field. |
| `microphoneSettingsUri` | `ms-settings:privacy-microphone` | The Windows Settings page with the microphone access switches, Settings > Privacy & security > Microphone (R20). Mac does not read this field. |

`probeSeconds` in `shared/config/recording.json` (2) is how long the device tests listen (R16).

`shared/config/model-steps-mac.json` lists the Mac model steps in definition order, each `{"id", "set", "load"}`: the step's id, its set in `models-mac.json`, and `true` for the set's first load or `false` for its verified download (R21).

## Saved state

The data folder holds `setup-state.json`: `{"version": 1, "steps": {"<id>": "done" | "skipped"}}`.

- After every event the app attempts to save the steps that are done or skipped, and no other state, unless saving was disabled at launch.
- A missing file starts setup fresh.
- A file that was read but is invalid, including any version other than 1, triggers an attempt to rename it to `setup-state.json.bad`, replacing an earlier one. Setup starts fresh even if that rename fails.
- A file that cannot be read is left in place. Windows retries access/share/lock errors; Mac reports the read error immediately. Both run setup from an empty saved state and disable saving for that launch (R7).
- A save error is logged. The runner and UI keep the new state, so the next launch can repeat work that was not saved.

## Failure and privacy

- Setup downloads only the pinned models, through `delia-net` on Windows and DeliaNet on the Mac ([Model downloads](models.md)).
- A failed step shows its reason.
- The device tests keep no audio: only whether audio arrived and its peak.

## Fixtures

Both apps' tests replay every file in `shared/fixtures/setup/`. A runner fixture looks like this:

```json
{
  "rules": ["R1", "R2"],
  "maxParallel": 2,
  "steps": [{"id": "a", "needsUser": false, "dependsOn": []}, {"id": "b", "needsUser": false, "dependsOn": ["a"]}],
  "saved": {"a": "done"},
  "expectError": false,
  "trace": [
    {"event": {"type": "start"},
     "effects": [{"type": "startStep", "id": "b"}],
     "states": {"a": "done", "b": "running"}}
  ]
}
```

- `rules` names the rules the fixture pins. `steps` are in definition order.
- `saved` is the saved state the runner is created with (R7), or `null`.
- Each trace entry is one event, the effects it produces, compared in order, and `states`: every step's state after the event. The last entry may hold `"complete": true` or `false` (R8).
- When `expectError` is true, `trace` is empty and creating the runner must fail (R10). Otherwise `trace` has at least one entry.
- Event types: `start`; `finished` (`id`); `failed` (`id`, `reason`); `userCompleted` (`id`); `userSkipped` (`id`); `retry` (`id`); `rerun` (`id`).
- The one effect is `startStep` (`id`): the app starts that automatic step.
- State names: `pending`, `running`, `waitingForUser`, `done`, `failed`, `skipped`.
- An entry may hold `reasons`, `{"<id>": "<text>"}`: the reason of every step that is failed after the event, and of no other step (R4). An entry without `reasons` does not check them.
- A key that this section does not define, at any level of a fixture, is an error.

`versions.json` holds the version comparisons of R11 instead: `{"rules": ["R11"], "cases": [{"actual", "min", "result"}]}`. Every case has `result`: `true` when `actual` is at least `min`, `false` when it is lower and `null` when the two cannot be compared.

| File | Rules | What it pins |
|---|---|---|
| `parallel-start.json` | R1, R8 | 4 automatic steps with `maxParallel` 2: 2 start, then each `finished` starts the next in definition order; complete at the end. |
| `dependencies.json` | R2 | `a`, defined first, depends on `b` and `c`; it starts only after both finish. |
| `user-card.json` | R3 | With `maxParallel` 1, a card and an automatic step start together. Finishing the automatic step doesn't touch the card and shows the card that waited for it; `userCompleted` completes each card. |
| `failure-retry.json` | R4 | A failed step keeps its reason across later events and its dependent pending. `retry` while every slot is taken leaves it pending, and it starts on the next free slot. |
| `failure-frees-slot.json` | R4 | With `maxParallel` 1, a failure starts the next eligible step at once. `retry` leaves the failed step pending until that step finishes, then it starts before a later-defined step. |
| `skip-cascade.json` | R5, R8 | Skipping a failed step skips its transitive dependents, and a waiting card can be skipped; setup is complete. |
| `rerun.json` | R6 | `rerun` of a done step resets its transitive dependents and starts it; a step that does not depend on it stays done. |
| `rerun-skipped-chain.json` | R6 | `a` fails and `userSkipped` skips `a` and its dependent `b`; `rerun` of `b` makes both pending and starts `a`, then `b` starts when `a` finishes; complete at the end. |
| `rerun-while-dependent-runs.json` | R6 | Saved `{a: done}`; `b` depends on `a` and starts. `rerun` of `a` while `b` runs changes nothing; after `b` finishes, `rerun` of `a` starts `a` and makes `b` pending. |
| `rerun-with-other-skipped-dependency.json` | R6 | `y` depends on `a` and `s`; after `s` is skipped, `rerun` of `a` starts `a` and leaves `y` skipped, because `s` still is; complete when `a` finishes. |
| `rerun-before-start.json` | R1, R6, R9, R15 | Saved `{a: done, b: done}`, with `b` depending on `a`, and a card `c`. Before `start`, `userCompleted` of `c` changes nothing, and `rerun` of `b` makes it pending but starts nothing. `start` starts `b` and shows `c`; a second `start` changes nothing; complete at the end. |
| `restart-mid-step.json` | R7 | Saved `{a: done, b: running, c: failed, z: done}`, with `z` no longer defined: `a` stays done, `b` and `c` become pending and start, `z` is dropped. |
| `restart-new-dependent-of-skipped.json` | R7 | Saved `{a: skipped}`, with `b`, which depends on `a`, newly defined: after `start`, `b` is skipped, nothing starts and setup is complete. |
| `ignores-stray-events.json` | R9 | `finished` for a skipped step, `retry` for a done step, `userCompleted` for an automatic step and an unknown id: each produces no effect and no change. |
| `invalid-unknown-dependency.json`, `invalid-duplicate-id.json`, `invalid-cycle.json`, `invalid-max-parallel.json` | R10 | Creating the runner fails for an unknown dependency, a duplicate id, a cycle of two steps and a `maxParallel` of 0. |
| `versions.json` | R11 | Numeric comparison, missing parts read as 0, a part of 2^64 − 1, and `null` for `abc`, `15.x`, an empty string, `+15`, `15.` and a part of 2^64. |

## Code

- Mac: `apps/mac/Packages/DeliaCore`: the runner (R1 to R10) and the free-space comparison and the rounded-down gigabytes of R12 in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/SetupRunner.swift`, R11 in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Version.swift`, the fixture test in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/SetupTests.swift`.
- Mac: `apps/mac/Packages/DeliaKit`: the saved state in `apps/mac/Packages/DeliaKit/Sources/DeliaStore/SetupState.swift` and the free space of R12 in `apps/mac/Packages/DeliaKit/Sources/DeliaStore/Disk.swift`.
- Mac: `apps/mac/App/PermissionController.swift` and `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/PermissionProbe.swift`: ordered authorization, off-thread bounded opening and activation rechecks (R16), tested in `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/PermissionProbeTests.swift` and `apps/mac/AppTests/RecordingControllerTests.swift`. Continuously refilled-ring checks cover fast and delayed packet consumption, bounded actor service, the sampling deadline, source-lease release and a subsequent probe. The controller checks inject both C abnormal-stop and change callbacks for each source before conversion, after nonzero samples and during cleanup, and verify that setup returns to waiting.
- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaNotes`: the model work of R21 and R22, one set at a time with the note's engine first, in `apps/mac/Packages/DeliaKit/Sources/DeliaNotes/ModelWorkQueue.swift`, the notes waiting for a set in `apps/mac/Packages/DeliaKit/Sources/DeliaNotes/TranscriptionQueue.swift`, and their wiring in `apps/mac/Packages/DeliaKit/Sources/DeliaNotes/TranscriptionCoordinator.swift`, tested in `apps/mac/Packages/DeliaKit/Tests/DeliaNotesTests/ModelWorkQueueTests.swift` and `apps/mac/Packages/DeliaKit/Tests/DeliaNotesTests/TranscriptionQueueTests.swift`.
- Mac: `apps/mac/App`: the step list, what each step does and saving after every event in `apps/mac/App/SetupController.swift`; the model steps' events in `apps/mac/App/SetupModelBridge.swift`; the launch check of R15 and the downloads' byte progress in `apps/mac/App/TranscriptionApp.swift`; the controller tests in `apps/mac/AppTests/IntegrationTests.swift` and `apps/mac/AppTests/TranscriptionIntegrationTests.swift`; opening the first launch on the Setup page (R13) in `apps/mac/App/DeliaApp.swift` and `apps/mac/App/MainWindow.swift`; the Setup page `apps/mac/App/Pages/SetupPage.swift`, the Setup section of `apps/mac/App/Pages/SettingsPage.swift` and the step list both show, `apps/mac/App/Pages/StepList.swift`.
- Windows: `apps/windows/crates/delia-core`: the runner (R1 to R10) and the free-space comparison of R12 in `apps/windows/crates/delia-core/src/setup.rs`, R11 in `apps/windows/crates/delia-core/src/version.rs`, the fixture test in `apps/windows/crates/delia-core/tests/fixtures.rs`.
- Windows: `apps/windows/crates/delia-audio`: the device test of R16 in `apps/windows/crates/delia-audio/src/probe.rs`.
- Windows: `apps/windows/crates/delia-store`: the saved state in `apps/windows/crates/delia-store/src/setup_state.rs`, the free space of R12 in `apps/windows/crates/delia-store/src/disk.rs` and the record of R18 in `apps/windows/crates/delia-store/src/settings.rs`.
- Windows: `apps/windows/shell`: the step list, what each step does, the launch re-check of R15, the download order of R17, saving after every event and the setup commands in `apps/windows/shell/src/setup.rs`; opening a launch before setup is complete on the first run's draft, telling the page whether setup was complete at launch (R13), and no window and no draft at a launch at login (R18), in `apps/windows/shell/src/lib.rs`, with the draft from `first_run_draft` in `apps/windows/shell/src/notes.rs`; the Run value, the system's record, the registration of R18 and the switch's commands of R19 in `apps/windows/shell/src/login.rs`; the consent store reads, the check that retries `mic-test` and the card's button of R20 in `apps/windows/shell/src/permissions.rs`, with the registry read and the Settings page opener in `apps/windows/shell/src/system.rs`, and `mic-test`'s denial in `apps/windows/shell/src/setup.rs`.
- Windows: `apps/windows/ui`: progress (R8), the summary and Ready of R13, the actions of R14 and the step and state names in `apps/windows/ui/src/lib/setup.ts`, tested by `apps/windows/ui/tests/setup.test.ts`; the sidebar of R13 in `apps/windows/ui/src/lib/view.ts`, tested by `apps/windows/ui/tests/view.test.ts`; the summary Home and the Notes page show, `apps/windows/ui/src/components/SetupSummary.svelte`; the cursor in a draft's My notes in `apps/windows/ui/src/components/MyNotes.svelte`, from `startsInMyNotes` in `apps/windows/ui/src/lib/notes.ts`; the Setup page `apps/windows/ui/src/pages/Setup.svelte`, the Setup section and the launch-at-login switch of R19 in `apps/windows/ui/src/pages/Settings.svelte`, with the switch's reads in `apps/windows/ui/src/lib/login.ts`, tested by `apps/windows/ui/tests/login.test.ts`, the step list both pages show, `apps/windows/ui/src/lib/StepList.svelte`; the card, the Record control's wording and the checks on focus of R20 in `apps/windows/ui/src/lib/permissions.ts`, tested by `apps/windows/ui/tests/permissions.test.ts`, followed in `apps/windows/ui/src/App.svelte` and shown by `apps/windows/ui/src/components/RecordControl.svelte`.
