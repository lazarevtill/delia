# Delia Mac app — design

How the native Mac app is built: its structure, audio capture, speech, presence, power, errors and tests. It adds to `plans/delia-design.md`, which stays the design of the whole product; where the two differ, this file wins for the Mac.

Sources:
- Owner decisions of 2026-11-04, taken in a Claude Code session on the owner's Mac.
- Reviews of every section by Codex (`gpt-6-astra`, effort `xhigh`) and Fable, each "OK with changes"; their changes are folded in.
- Measured on the owner's Mac (Apple M3, 16 GB, macOS 27.0.1, Xcode 27.2, Swift 6.4.2): `SpeechTranscriber.supportedLocales` has English and Spanish but no Russian; `SystemLanguageModel.default.availability` is `available`.
- The whole-repo audit of the Windows app (2026-11-04). Its lessons are Mac rules from the start (§8).

## 1. Goal and owner decisions

Delia is an open-source, local-first meeting notetaker. The Mac app should look and feel as good as possible on any Apple Silicon MacBook, Air or Pro, with the lowest heat and battery use. Owner decision of 2026-11-04: the Windows and Mac apps need not be compatible. A user on Windows stays on Windows and a user on a Mac stays on the Mac; notes, voice prints, settings, model files and their formats never move between the two apps. The specs (`docs/specs/`) describe each platform's behaviour, with a per-platform line where they differ, and the shared fixtures (`shared/fixtures/`) are used where a Mac rule is the same rule. Parity is no reason for any Mac choice.

Owner decisions:
- **Floor:** macOS 26 or later. Every Apple Silicon Mac can run it.
- **Native only:** Swift 6, SwiftUI and AppKit. No web view, no Electron, no Tauri on the Mac.
- **Speech:** Parakeet through FluidAudio's Core ML models for every language if the gate's Russian rule allows it (§4), else GigaAM for Russian through sherpa-onnx; speaker separation and voice prints are plan 3's choice by measurement (§4).
- **MLX:** not for speech. A candidate summary engine, compared in the summary phase (§10).
- **Notetaker features in scope:** a plain My notes editor and Pause/Resume in Phase 1; Enhanced notes, one-click follow-ups, templates and the local MCP server in Phase 3; Ask anything across meetings and a pre-meeting brief on click in Phase 4. Share links, team spaces and phone apps stay out: they need a cloud.
- **First run with no setup (§12):** a blank note to type in at first launch, the two permission dialogs at first launch, Record never waiting for a model, launch at login on by default, and MCP clients connected with one click each, Delia running the CLIs' own commands on that click.
- **Order on the Mac:** foundation; record and transcribe with the recording island; meeting detection with the prompt and opt-in auto-recording; the notes core; then the rest (§10).
- **The Mac may go ahead of Windows.** A phase's spec and shared fixtures land with the first platform that builds it; the other lists them in `shared/fixtures/pending.json` until it catches up.
- **Every Mac step runs on the owner's MacBook:** setup, builds, tests, hardware tests, measurements and UI checks. There is no macOS CI.

## 2. Structure

```
apps/mac/
├─ project.yml              XcodeGen → Delia.xcodeproj (generated, git-ignored)
├─ App/                     SwiftUI + AppKit: the app, menu bar, main window, notch panel, pages
│  └─ Generated/Strings.swift
└─ Packages/
   ├─ DeliaCore/            the pure rules: no I/O, no clock; replays shared/fixtures/
   └─ DeliaKit/             one target per module
      └─ DeliaStore   DeliaNet   DeliaAudio   DeliaSpeech   DeliaNotes
         (detection, the engines and the calendar run in App/; the AI apps' helper is McpHelper/)
```

- **Module rules by the compiler.** Each module is its own Swift target, and the target dependencies mirror the Windows crate graph: `DeliaCore` uses nothing; audio, speech, net and store may use core, net and store; notes may also use audio and speech; the app uses anything. This replaces the `import`-line check the main design planned, which cannot work inside one target.
- **Third-party libraries, all in `DeliaSpeech`:**
  - FluidAudio, pinned exactly (0.18.2 when checked), for Parakeet on Core ML.
  - sherpa-onnx's Apple Silicon static archives, combined into one XCFramework for a SwiftPM binary target by a documented local command from the archive and header pinned by sha256 in `shared/config/sherpa-diarizer-mac.json`, only if the gate's Russian rule keeps GigaAM (§4), or later if plan 3 chooses sherpa diarization.
  - Apple frameworks do everything else.
- **Apple Silicon only:** `ARCHS = arm64`, whole-module optimization in Release, dead-code stripping.
- **Concurrency:** Swift 6 strict concurrency. Audio callbacks only copy into preallocated buffers; a writer thread per recording writes the WAVs; speech runs in one actor off the main thread; the UI uses `@Observable` state on the main actor.
- **Shared data without copies:** the app bundles `shared/config/*.json` and the brand art as resources straight from `shared/` at build time, through `project.yml`. Modules take their settings as parameters. Package tests read `shared/` from the checkout through `#filePath`; `swift test` builds from the checkout. No copied `app.json` and no copy check.
- **Ported rules:** each Windows pure rule is written again in Swift against the same fixtures: the setup runner and version check, the pipeline, the transcript builder, the voice merge and stored print, the cut, Auto's language decision, the retention order, the note file and the Markdown export.
- **Build tool:** XcodeGen, installed with Homebrew and pinned in `docs/architecture/dependencies.md`.

## 3. Audio capture

It implements recording R13–R17, R25 and R34 on the Mac.

**Sources.** Both are a Core Audio device with an IOProc, a real-time callback. Each recovers on its own (R16).
- **Microphone:** the default input device. No voice processing: it would duck the call's audio, and echo is handled in the transcript (R20).
- **The computer's sound:** a process tap bound to the default output device's UID (a device-bound `CATapDescription`), with Delia's own process excluded, unmuted. It feeds a private aggregate device that holds only the tap, clocked by the default output device, with tap drift compensation on and `tapautostart` off. The tap and the aggregate are rebuilt when the default output changes. With no output device or no valid format, the source is `unavailable` (R25).
- **R15 on the Mac:** the default input device and the default output device.
- The two sources keep separate clocks, so each recovers alone; drift between them is absorbed by R13's alignment, as on Windows.

**One timeline.**
- The origin is `mach_continuous_time` at the Record click; it keeps counting during sleep. Each buffer's host time is mapped onto it. A sleep gap becomes digital silence (R13), and the sources are reopened after wake without moving the origin.
- Each ring entry carries the capture host time, whether it is valid, the callback's arrival time, the frame count and a format number. Latency is checked when the entry is taken in; a packet with a bad timestamp lands at its arrival time (`maxCaptureLatencyMs`); the first sample's position is carried through the converter's buffering.
- Gaps are filled with digital silence and audio more than `alignToleranceMs` early is dropped (R13).
- **Stop reads its time first**, before it waits on anything, and both WAVs are padded or cut to that moment.

**Path.**
```
IOProc (real-time)          →  preallocated lock-free ring  →  writer thread
copies samples and timing;      one per source; full means       converts to 16 kHz mono, writes the WAV,
never allocates or locks        `overrun` (R17)                  measures levels with Accelerate, feeds
                                                                 the 30 s live buffer (R34)
```
- **Converter:** one persistent `AVAudioConverter` per source (the input-block API, an explicit mono downmix), rebuilt when the source's sample rate or channel count changes, as when AirPods switch to their microphone profile. A format change counts as "changed" for R16.
- **WAV:** a small writer of Delia's own. The header is flushed at creation (R14). The reader reads to the physical end of the file whatever the header says, dropping a partial last sample, as Windows' reader does. A failed write is discarded back to a whole sample; later audio lands by its timestamp, and the gap is silence (R17 `write-failed`).
- The note is saved as recording before the devices open (R25), and launch resumes notes saved as recording or processing (R22).

**Device changes, without polling.**
- Core Audio property listeners, only while recording: the default input and output changed, `DeviceIsAlive`, `IOStoppedAbnormally`, the nominal sample rate and the stream format.
- While a source is down, one coalesced, cancellable retry fires `reopenAfterMs` after the previous attempt ended. Opens run off the caller and the writer, bounded by `deviceAnswerMs`; time spent in a permission prompt never counts. A result that comes back after Stop is discarded, and Stop cancels the retries.
- Each reopen saves the new device together with its warning.
- **Warnings (R17):** `interrupted` for a processor overload or a jump in timestamps; `disconnected` for a dead or changed device; `overrun` for a full ring; `write-failed`; `unavailable` (R25).

**Permissions.** macOS's own microphone and system-audio dialogs appear once Get started is clicked on the welcome screen; each device probe starts after its dialog is answered, and a denied permission gets one card with a button to its System Settings pane, checked again when Delia becomes active (§12). Microphone-only, system-only and neither-open follow R25. `Info.plist` carries `NSMicrophoneUsageDescription` and `NSAudioCaptureUsageDescription`. Record says which permission is missing.

**Sleep.** While recording, Delia holds `ProcessInfo.beginActivity(.userInitiated)`, which also keeps idle sleep off, and ends it at Stop.

## 4. Speech

**Engines.** One interface, `SpeechEngine.decode(samples, at:) -> [TimedWord]?`, with Parakeet TDT 0.6B v3 through FluidAudio's Core ML model, in one of two variants selected by `engines.mac.parakeet.version` in `shared/config/speech.json`: `v3`, FluidInference's conversion of NVIDIA's model with a 6-bit palettized encoder, and `ultra`, FluidInference's conversion of moondream's Parakeet Ultra, a full-precision post-training of v3 with an int8-linear encoder (the same tokenizer, 15 s window and decoder and joint contract, so only FluidAudio's `version` differs). Core ML places the model's work on the Neural Engine where it can; the placement is measured with `MLComputePlan`, never assumed. GigaAM v3 e2e_rnnt through sherpa-onnx on the CPU exists only if the Russian rule below keeps it. FluidAudio's own downloads (`AsrModels.download`, from Hugging Face `main` without a checksum) and its logger are never used: models come from Delia's pinned manifest, and FluidAudio's `AppLogger` is raised to `.fault` with its console mirror off.

Speaker separation and voice prints are plan 3's decision, by measurement: FluidAudio's `OfflineDiarizerManager` on Core ML, or sherpa-onnx's pyannote and CAM++. Prints need not match Windows.

**Residency.**
- One shared decoder per engine, held while anything uses it (a live transcript, a run) and freed when the last user lets go, as Windows' `shared_decoder`. A run drops its own handle before it diarizes.
- Every run loads its engine at its first decode: Retry (R9), launch resume (R22), Auto's restart with GigaAM on the GigaAM Russian branch (R29), re-transcription (R32) and a language override all start without a Record click. Record never preloads or warms an engine for the live transcript: live work loads it in the background only while a live view is visible, and Record never waits for it (R34).
- Only the selected Parakeet variant is required for speech on the Parakeet Russian branch. On the GigaAM branch, GigaAM is resident only when the run needs Russian. Plan 3 chooses the diarizer and measures joint peak memory and swap on an 8 GB Mac; no unmeasured combined residency is assumed.

**Chunks and words.**
- Delia cuts chunks at the quietest points (speech R2), skips silent ones (R3) and pads short ones (R4).
- Mac Parakeet chunks are at most 14.96 s (239,360 samples), so each chunk is one FluidAudio `transcribe` call and FluidAudio's own overlapping chunker and seam repair never run. FluidAudio 0.18.2 may retry internally after a blank first decode; a successful tail-trimmed retry can omit speech at the chunk's end, with no overlap from adjacent chunks to restore it ([Speech to text](../docs/specs/speech.md#blank-decode-recovery)). Its shortest input is 0.3 s, because FluidAudio rejects shorter audio; the word times stay bounded by the original length. On the GigaAM Russian branch, its chunks stay at most 20 s (speech R8); on the Parakeet branch Russian uses the selected Parakeet's chunks.
- Word times follow speech R5 over the tokens' start times (a Swift twin of `words_from_tokens`), never FluidAudio's `buildWordTimings`. The chunk's offset is added once; the last word ends at the audio's end. Whether FluidAudio's token text keeps the `▁` word boundary is checked in the first task.
- On the GigaAM Russian branch, Auto's read or decode failure fails the check instead of choosing from partial words. On the Parakeet branch there is no engine switch. The Windows fix is a separate follow-up.
- The Mac engines get their own keys in `shared/config/speech.json`: the set names, `maxChunkSeconds` 14.96 and `minDecodeSeconds` 0.3 for Parakeet on Core ML.

**Models.**
- Delia's own `DeliaNet` downloads the Core ML files from pinned Hugging Face commits, with each file's size and sha256 in `shared/config/models-mac.json`, the Mac's own manifest with the same row shape as Windows' `models.json`. A `.mlmodelc` is a folder, so the manifest allows nested relative paths (`<set>/Encoder.mlmodelc/weights/weight.bin`), one row per file plus the vocabulary; Windows never reads it, and `tools/delia.py` validates both manifests.
- FluidAudio loads them with `AsrModels.loadLocal(from:version:encoderPrecision:)` with `ModelHub.offlineMode` on; never `loadWithAutoRecovery`, which downloads. The default int8 encoder is a 6-bit palettized model; the gate covers its accuracy.
- Setup does the first load, which compiles the model for this Mac. That only saves time: macOS may drop its compiled-model cache after an update or under disk pressure, so a later Record may cold-load. Recording then starts at once, and live lines start when the engine is ready and a live view is visible.

**Priorities.** The live transcript runs at `.userInitiated`. The run after Stop starts at `.utility`, so macOS may use the efficiency cores on battery. On the GigaAM Russian branch, its thread count and the run's priority are set by measurement.

**The gate, in two stages.** Nothing is built on top of an engine until its stage passes.
- **The engine stage** runs first on file input on the owner's Mac. Both Parakeet variants run through Delia's chunks on the committed references and on the real recorded meetings in `_prive/meetings/`: Russian, English and Spanish, about 3,000 or more reference words per language; German and French when available. The committed references keep the hard limits: R7 English at most 6 %, R10 Spanish at most 10 %, R11 word times, and R9 Russian at most 12 % for the engine that handles Russian. The bench reports each item's word distance and WER on `normalizedWords`, and each language's total errors divided by total reference words. It also measures cold, cached-new-process and same-process load, first-decode readiness, speed, peak memory, swap, Core ML placement and energy per hour, the median of three runs on battery with a quiet baseline subtracted.
- **The variant comes first:** among variants passing R7, R10 and R11, choose the lower mean of the meeting-set English, Spanish and Russian WERs. Within 0.5 percentage points, the lower median net energy wins. Optional German and French are reported separately. The loser's set and config entry leave the repository in the selection commit.
- **Then the Russian rule:** measure GigaAM v3 e2e_rnnt, the Windows model set, on the same Russian meeting items with the PyPI wheel `sherpa-onnx==2.0.1` in a venv under `_prive/`. This needs no product XCFramework. Record GigaAM v3 rnnt without punctuation too, for information only. The selected Parakeet variant keeps Russian when its meeting-set Russian WER is at most the e2e_rnnt reference plus 2 percentage points and its FLEURS Russian WER is at most 12 %. Otherwise build Task 9's GigaAM and sherpa support for Russian. R9 must pass for that resulting Russian engine before the stage passes. On the Parakeet branch, drop product GigaAM, sherpa-onnx, the XCFramework, the sherpa Parakeet benchmark adapter and Auto's engine switch. Plan 3 may still choose a sherpa diarizer by measurement.
- **Sherpa against FluidAudio,** only when the Russian rule kept sherpa: build the small sherpa Parakeet benchmark adapter. If plain sherpa comes within 10 % of the selected Core ML variant's energy, it wins on simplicity, and the whole engine stage runs again before merge. Every implementation is committed before a clean-tree measurement; results land in a later documentation commit. `_prive/gate/evidence.json` maps the tested SHAs, artifacts and Russian decision. Every later task reads it. All commands, including the reference venv and `_prive/meetings/fetch.sh`, live in `docs/development/hardware-tests.md`. Plans 2 and 3 build on no engine before the stage passes.
- **The system stage** runs with plans 2 and 3 and passes before Phase 1's plan 4 starts: the loopback proof within 3 points of the file (recording R27), the live latency with both sources, the Stop-to-ready time, and the energy of Auto restarts and diarization. These need capture and the pipeline, and Auto and diarization run identically under both Parakeet engines, so they cannot change the engine choice; a failure there can still send Parakeet to the sherpa fallback.
- An 8 GB Mac on macOS 26 is needed before release; the owner's M3 runs first.

## 5. Meeting detection on the Mac

The rules come with the detection spec, written when that phase starts (§10), for both platforms: the detector state machine with its sustain, grace and prompt timings in `shared/config/`, the one-click prompt, opt-in auto-recording for native meeting apps only, browsers only prompting, and only detection-started recordings stopping by themselves.

On the Mac it is event-driven, with no polling, and it follows each app on its own:
- At start Delia takes a snapshot of `kAudioHardwarePropertyProcessObjectList` and listens for changes to it, and to each process's `kAudioProcessPropertyIsRunningInput`; each process is named by `kAudioProcessPropertyBundleID` and matched against a list in `shared/config/`. Delia's own process is left out.
- So a meeting app is seen starting and stopping its microphone whichever input device it uses, whether another app already holds the microphone, and while Delia itself records; the end of a detection-started recording follows the meeting app's own process.
- A recording detection started stops by itself at its call's end uncut, as before, and only when a fresh read of the microphone's apps, made just before the stop, finds no listed app holding it; the fresh read can only cancel that stop. A recording started by hand stops the same way once a call corroborates it, the computer's sound heard long enough while a meeting app held the microphone ([Meeting detection](../docs/specs/detection.md) R5); any recording stops after a long quiet ([Recording and transcription](../docs/specs/recording.md) R34).
- Nothing runs between those notifications.

## 6. Look and presence

Delia stays invisible until she is useful. At rest only the menu-bar icon and, on a display with a notch, the island's still peek exist; nothing animates and no timer runs.

**Menu bar.**
- `MenuBarExtra` with the brand's template tray art from `shared/brand/tray/` at 18 pt, 1x and 2x: `solid` at rest, `recording` while recording.
- The menu holds Record/Stop, Pause/Resume while recording, Open Delia, Open last note and Quit, and while recording, the elapsed time and each source's state. Everything the island shows is reachable here, by keyboard and VoiceOver.
- Delia is an accessory app (`LSUIElement`). The activation policy is `.regular` only while the main window is open. Closing the window releases its views, yields activation, then returns to `.accessory`.

**The notch island.**
- A borderless, non-activating `NSPanel` that never becomes key: level `.statusBar`, `hidesOnDeactivate = false`, collection behaviour `.canJoinAllSpaces`, `.canJoinAllApplications`, `.fullScreenAuxiliary`, `.stationary` and `.ignoresCycle`. It is checked over a full-screen Zoom and Stage Manager, with Delia both `.regular` and `.accessory`.
- **Which screen:** exactly one, by display id: the screen under the pointer when the island first appears (a prompt or a recording), so it shows where the user is looking, and it stays there for that recording or prompt. With no pointer position, the built-in display when it is active (`CGDisplayIsBuiltin`), else the menu-bar display (`NSScreen.screens[0]`). It is placed again on `didChangeScreenParametersNotification`: a lid closed or opened, a monitor plugged in or out, a new arrangement.
- **Shape:** with a notch (validated `auxiliaryTopLeftArea` and `auxiliaryTopRightArea`), black and growing sideways out of the hardware notch; without one, a small black pill hanging from the top centre. It uses only the notch area or the empty centre of the menu bar.
- **At rest:** on a display with a notch, a still peek beside it that opens under the pointer with Record ([Recording and transcription](../docs/specs/recording.md) R42); without one, the panel is ordered out and its view tree removed.
- **Recording:** the mascot at 24 pt with her red light left of the notch, the elapsed time right of it, and her bottom edge as the live wave. Hovering opens the island into a black card below: the newest live line, each source's state, level and warnings, Stop and Open.
- **Notes ready:** the 700 ms spin and the check (`docs/brand/motion.md`); she hides a few seconds later; a click opens the note.
- **Precedence:** recording, even with one source down, then the detection prompt, then notes-ready, then rest. Every pending hide is tied to its own state and note.
- **Later on the same surface:** the detection peek with Record, the heads-up before a meeting, and dictation.
- Only clicks act: the island never starts anything by itself (R26), except opt-in auto-recording once detection lands.
- Its controls are real buttons with labels, outside the mascot's `Canvas`; the mascot has an accessibility label for its state. The island uses no material, so Reduce Transparency changes nothing; it follows Increase Contrast.

**The mascot.**
- A small reader of `shared/brand/mascot/delia-base.svg`: the path data (M L H V C S Q Z), the eye circles and the gradient stops. In the listening state, the wave curve replaces the body's straight bottom segment; it is never a line inside the body.
- Drawn in a SwiftUI `Canvas` under `TimelineView`. The schedule runs only while the mascot is actually moving (a one-shot such as the spin, or the wave while recording), its panel is visible (`occlusionState`) and Reduce Motion is off; otherwise it is paused. The wave redraws at most `presence.waveFps` times a second, the island's levels arrive every `presence.levelIntervalMs` only while it is visible, and the blink is one scheduled event at a time, only while visible.
- These timings, with the motion timings, live in a new `shared/config/presence.json` for both platforms: `waveFps` 30, `levelIntervalMs` 100, blink 5000–8000 ms.
- Below 24 pt only the still triangle, the eyes and the dot (`docs/brand/identity.md`); the tray uses its tuned PNGs.

**The main window: a document's feel.**
- SwiftUI `NavigationSplitView`: a sidebar (the search field, Home, Meetings, Notes, the user's collections, and Settings at its bottom) and the note as a document. macOS 26 gives the sidebar and toolbar Liquid Glass; the content uses the brand's `bg` and `surface` tokens and follows the system appearance.
- **First launch:** the window opens on the welcome screen (setup R13); Settings › Troubleshooting lists the setup steps and reruns them (R14). The setup runner lives in the app, not in the window.
- **The note page, final shape:** title, date and attendees at the top; "My notes | Enhanced" (the summary phase); the transcript in a right-hand `.inspector`, with the speakers in the note file's colours. A Transcript toggle in the toolbar and the View menu; a resizable inspector; in a narrow window the transcript moves into the document area, keeping the reading position.
- **The note page in Phase 1:** My notes as a plain text editor in the document area, autosaved into the note, with the transcript in the inspector, and the status, progress, warnings, language, Pause/Resume, Retry, Re-transcribe and Export.
- **Live lines:** Phase 1 uses cheap pause-cut transcription only while the recording note page's transcript inspector or the island hover card is visible. Plan 4 drives the OR of these states through `setLiveViewVisible(Bool)`; selecting a note, displaying the island strip or opening another window alone does not count. Hidden recording keeps the 30 s capture buffer and full WAVs, with no live decode or live timer. On opening, immediately decode the newest unconsumed buffered tail (at most 6 s per source), publish the first line after one successful decode, then continue pause-cut: 4 s minimum window age, 6 s maximum, .4 s pause, 250 ms inspection tick, .25 s cut search/progress, .1 s cut window and .3 s input/recovery padding. While visible, measured per-word p95 is 5.34 s; the gate remains ≤6 s on each source. Silent tails produce no fabricated line. Keep disjoint successful windows, bounded blank recovery, stable ids and insertion by start time (Mac R34). Follow only from a previously bottom viewport; preserve an earlier reader's time/offset anchor; “Jump to live” returns. R35's durably saved final transcript covers the whole WAV and replaces all live lines and temporary speakers, preserving that anchor; a failed final save keeps live text. Plan 3 retains streaming measurements: adoption requires ≤2 s per-word p95 on each source, clearly <1 W added CPU+ANE power with owner powermetrics confirmation, eligible pinned model files, and acceptable English/Spanish/Russian live WER on the same meeting set. Only a qualified result may lead to a replacement task.
- **Large libraries:** headers only, end to end. The store lists title, date, status and the audio flag without holding transcripts; the full note is read only when it is selected; ids are the note ids; the grouping by day is computed once per change; level ticks never touch the list. An index file is added only if the scale case (§9) needs it.
- System fonts (SF Pro, SF Mono for times), a readable line length, the vector wordmark on Setup and About.
- Keyboard: ⌘R Record/Stop and ⌘E Export as app shortcuts, ⌘, Settings; a global Record/Stop shortcut (§12).

**Sounds.** The six cues of `docs/brand/sounds.md`, rendered once and committed, come in the presence-polish phase with their on/off setting, named in the shared settings then.

## 7. Power

Every limit is measured on the owner's Mac and recorded in `docs/platforms/mac.md` as the baseline.

- **Quiet:** no recording, no processing, no setup or download work, and no timed presence on screen. Then Delia runs no timer, no polling and no thread that wakes on its own; it only waits on system notifications (the microphone listener for detection, the calendar's change notification). The one exception (Phase 4, owner's anti-goals: the calendar refresh while a calendar is connected): while macOS allows the calendar and either a heads-up is still to give among the events read (one at 23:59 for a meeting at 00:01 tomorrow too) or, only while the main window is on screen, a meeting Home lists still has its start or end ahead, one one-shot timer aimed at the nearest of those; the day's end is the system's day-changed notification, never the timer; nothing is armed otherwise. Nor does a note waiting for Apple's model arm anything: it waits on the model's own change and on Delia becoming active. App Nap is allowed.
- **Recording:** `.userInitiated` activity (§3). Capture continues regardless of live visibility. Live `.userInitiated` decoding, its timer and its decoder lease exist only while recording, unpaused and a live view is visible. Closing the last view cancels pending work and suppresses late results; one already running Core ML call may drain, with no following inference. Do not preload or warm ASR merely because Record was clicked with all live views hidden. Model readiness from explicit Setup remains separate. Measure three paired one-hour recordings with both views hidden against recording alone, reporting signed CPU/GPU/ANE energy, process CPU and uncertainty, plus zero live loads/decodes/timer wakes. Measure visibility-on to first published line and both sources separately, with model load/cache state stated. Hidden recording must match recording-alone energy within a sufficiently precise measurement; catch-up must begin immediately and publish after its first successful tail decode. Visible pause-cut and R35 after-Stop energy remain separately reported workloads, not near-zero claims. Keep the existing owner battery/powermetrics procedure and quiet-after-completion checks.
- **Processing after Stop:** `ProcessInfo.beginActivity(.userInitiatedAllowingIdleSystemSleep)`, ended on every completion and failure path, so a run finishes with the window closed but never keeps the Mac awake. The execution priority stays as §4 sets it. A ready note's automatic summary and title are processing too: they run at once, on battery too, under the same kind of activity, yield to a recording with an engine on this Mac, and arm no timer.
- **What is measured, the median of three runs on battery:**
  - a 10-minute quiet interval: Delia's CPU time (`top -l 600 -s 1 -pid <pid> -stats pid,cpu,time,idlew`) and its wakeups (`sudo powermetrics --samplers tasks`), telling notification-driven activity apart from Delia's own timers
  - a 1-hour two-source recording, and Stop to a ready note for 1 hour of English and 1 hour of Russian: CPU, GPU and Neural Engine energy in joules from `sudo powermetrics --samplers cpu_power,gpu_power,ane_power,tasks -i 1000`, integrated over the run and labelled as the subsystem estimates they are; Delia's CPU time; wall time
  - peak memory
  - to be measured: Stop to a summarised and named note for 1 hour of English with Apple's model, the switch on, the window closed and another app in front: requests, wall time and the same energy samplers, as a workload of its own; the Stop-to-ready baseline is measured with the switch off
- **Limits:** no wakeup from a Delia timer or thread while quiet, apart from the calendar's one timer of Quiet above; no later change may make a baseline more than 20 % worse without a recorded reason.

## 8. Errors and privacy

- **Startup:** if the data folder or the note store cannot be opened, an `NSAlert` names the folder and the OS error, then Delia quits (design §7.11). Nothing at startup dies silently: a window that fails to build is logged, and the menu bar stays.
- **Logging:** the unified log (`os.Logger`, subsystem `cloud.lazarev.delia`). Call content, note titles, paths under the home folder, URLs, secrets and raw error descriptions are never passed to the logger at all; only safe fields (error codes, warning kinds, counts, durations) are logged, marked `.public`. `precondition` and `fatalError` messages carry no values. Delia writes no log file of its own.
- **The Windows audit's lessons, as Mac rules:** headers-only listing (finding 1); Stop's time at the click (2); audio counts as kept only when every recorded source's WAV is there (3); echo checked against the other side's words near the line, not whole lines (4); every startup failure shown (5); the retry clock starts after an attempt (6); a language change saved before it is taken (7); Auto's check failing on a decode error (8); downloads resume with `Range`, and a verified file survives a failed rename (10); the save-then-sweep order (R5, R31).

## 9. Testing and checks

All of it runs on the owner's MacBook.
- **One local command** runs every Mac check before each pull request, as Windows' `node scripts/check-all.mjs`: `python3 tools/delia.py check`, `swift test` for `DeliaCore` and `DeliaKit`, and an `xcodebuild` Debug build. Its output goes in the pull request.
- **`DeliaCore`:** `swift test` replays every shared fixture family (setup, recording, note, speech, voice-prints, models) as strictly as the Rust replay: unknown keys rejected, an empty trace fails, required files must be seen. Each suite names its literal `shared/fixtures/<area>` path, which the fixtures check looks for, and its `mac` entry leaves `pending.json` only after its strict replay passes. Swift Testing (`import Testing`), with `// spec: <spec> R<n>` tags, which the rules check reads from `Tests` folders.
- **`DeliaKit`:** tests with fakes, as Windows' runner tests: the pipeline effects, crash resume, Retry, retention, re-transcription, and the Windows assertions that apply, among them one decode per chunk under Auto, one decoder acquisition per run, and the removal of live line ids and the temporary Others speaker when the final transcript replaces them. Store tests (atomic writes, `.bad` files, held files); net tests against a loopback HTTP server, including a redirect to a host outside the manifest; the WAV reader past a stale header.
- **Hardware tests,** opt-in with `DELIA_HW_TESTS=1`, each with a row in `docs/development/hardware-tests.md`: the English reference played while recording (R27); Stop 0.2 s after Record while the live engine loads (the note ends within 500 ms of the click, and the WAVs no later than the note); two-source alignment (the computer's sound is silent on the timeline until the tone starts); the model host over HTTPS through the product client; a device unplugged and AirPods switching; sleep and wake mid-call (manual); the speech gate; the speaker tests ported from Windows with all their assertions; the power measurements.
- **UI checks without desktop input** (AGENTS.md): Delia starts with a test argument that runs a scripted check inside the app: it selects a note through the app's own actions, waits for an expected line, closes and reopens the window, and checks the live-scroll anchor; it fails on any of them. Delia writes its own accessibility tree and window image, so no other program needs Accessibility or Screen Recording access. Only synthetic note data is used, and the output goes only to the git-ignored `_prive/`. XCUITest is not used: it synthesizes input.
- **Scale:** 10,000 notes and a 2-hour transcript. Initial targets, set again after the first measurement: the list shows within 1 s of opening the window, and the 2-hour note opens within 1 s.
- **`tools/delia.py`:** its module discovery learns the Swift target folders (`apps/mac/Packages/*/Sources/*`), and every Mac module is named in `docs/architecture/`, so the docs check covers each target.
- **No macOS CI.** `.github/workflows/mac.yml` is deleted; CI keeps the shared Linux checks.

## 10. Phases and order

The phases of the whole product, in the new order (design §9 is amended to match):
0. **Bootstrap.** Windows done. Mac done, as amended by this design (macOS 26, module targets, no copied `app.json`, no CI).
1. **Record and transcribe.** Windows done. Mac: capture, the speech gate's engine stage, then its system stage (§4), Parakeet and, if the Russian rule keeps it, GigaAM, diarization and prints, the note store, the notes list and page, Markdown export, the recording island with the mascot, a single instance as on Windows (a second launch shows the running Delia and exits before it touches the data folder), and, ahead of Windows: the first run of §12, a plain My notes editor, Pause and Resume, and recording that never waits for a model.
2. **Meeting detection,** the one-click prompt and opt-in auto-recording (moved up from Phase 3).
3. **The notes core:** the summary engines (MLX compared here as a candidate), Apple's on-device model, My notes and Enhanced, to-dos, one-click follow-ups, templates, a ready note's automatic summary and title, and the local MCP server for AI apps (§12).
4. **Calendar and home,** the heads-up, people, the pre-meeting brief on click, Ask anything across meetings. Speaker suggestions wait for the owner's call on Windows phase 4 Task 2 (where an edited name's mark lives).
5. **Windows NPU and automatic language identification.**
6. **Presence polish:** sounds, the Windows tray states, the remaining island states.
7. **Voice memory.**
8. **Dictation.**
9. **Release.**

## 11. What changes elsewhere, and when

- **With this design:** `plans/delia-design.md` (§3, §6.2, §7.3, §7.4, §7.6, §7.8, §7.9, §9, §10, §12) and `plans/README.md`.
- **With the first Mac commit (Phase 0):** `AGENTS.md` (the macOS 26 floor, the Mac commands); `shared/config/setup.json` `minVersions.macos` 26.0 and its row in `docs/specs/setup.md`; `docs/operations/build.md` and `docs/operations/ci.md`; `.github/workflows/mac.yml` deleted; `docs/platforms/mac.md`; `docs/architecture/overview.md` and `dependencies.md`; `tools/delialib/docs.py` module discovery; Tasks 10–12 of the phase 0 plan.
- **With Mac Phase 1:** `docs/specs/speech.md` (R1 per platform, the Mac engine keys), `docs/specs/models.md` and its checks (nested paths), `docs/specs/voice-prints.md` (plan 3 chooses and measures the Mac diarizer and voice prints; CAM++ is required only if it chooses sherpa), `docs/specs/recording.md` (R15's Mac line, R34's follow rule, and §12's changes to R25, R29, R30 with the new Pause rule), `docs/specs/note.md` (`myNotes`), `docs/specs/setup.md` (§12), `shared/config/presence.json`.
- **Windows follow-ups:** the audit findings, nested manifest paths, the recording tray art, the live-follow rule; the Windows tests for speech R10 and R11; the word clamp of R5 in `apps/windows/crates/delia-speech/src/words.rs` (a token the model places in the padding gives a word after the real audio ends; the Mac clamps every token's time to the chunk's real length); and `LAST_WORD_SECONDS` in the same file, a timing in code, which the Mac reads as `lastWordSeconds` from `shared/config/speech.json`.
  In `apps/windows/crates/delia-speech/src/words.rs`, set adjacent word boundaries after removing empty words (speech R5): tokens `["▁a", "▁", "▁b"]` at `[0, 0.2, 0.4]` leave `a` ending at 0.2 instead of `b`'s start at 0.4; the Mac now sets boundaries after removal.
  In `apps/windows/crates/delia-core/src/transcript.rs`, the echo filter (recording R20) currently searches all words of each system line that overlaps a microphone line, so a word said far away in a long overlapping line erases a microphone line: a system "yes" at 0 s in a 30 s line drops a microphone "yes" at 25 s. The Mac compares only the individual system words near the line. Add that distant repeated word as a failing Windows regression, which must keep the microphone "yes", before fixing it. The same file's R19 takes the first turn in list order that holds a word's midpoint; the Mac decides overlapping turns by longest overlap, then earliest start, then voice id (`shared/fixtures/mac-transcript/build.json` pins both).
  Windows retains its present format and behaviour. Pending behavioural fixes include stop-at-click review, all-recorded-sources audio retention, retry delay measured from attempt completion, model-independent Record and Pause/Resume. No Windows source change is part of the Mac capture work.

## 12. First run with no setup

The goal: from opening Delia for the first time to a note being taken, the only clicks are the ones macOS itself requires. Reviewed by Codex and Fable (both "OK with changes"); the owner's answers of 2026-11-04 are folded in.

**The first run.**
1. **Open Delia.** No account, no sign-in, no key. The first launch of a downloaded app also shows macOS's own Gatekeeper confirmation, which only notarization at release makes lighter.
2. **The welcome screen opens,** with one button, Get started, which leads to Home. Setup's progress shows as one line on Home; Setup is a progress summary, never a form.
3. **Every step that needs no answer starts at once** (design §7.11): the OS version, the disk space, the downloads and the first loads. The downloads and first loads cover the selected Parakeet set and the diarizer set chosen by plan 3. GigaAM downloads only on the GigaAM Russian branch. The engine of the note being recorded downloads first.
4. **macOS asks.** After Get started, with one line saying why before each dialog, Delia asks macOS for the microphone (`AVCaptureDevice.requestAccess(for: .audio)`); then the system-audio probe builds the tap and its aggregate device and starts its audio, which is when macOS shows the system-audio dialog. Allow, Allow. Each probe's `probeSeconds` start only after its dialog is answered.
5. **A denied permission** gets one card: what stops working, and a button that opens that pane of System Settings (the pane URLs live in `shared/config/`, with the manual path written next to them). When Delia becomes active again (`NSApplication.didBecomeActiveNotification`), it checks again by itself: no Retry click, no timer. The permitted source keeps working meanwhile (R25).
6. **Record works at once, whatever the models are doing.** Recording depends only on audio and storage. The WAVs are written as usual; the note shows "Transcribing · waiting for the speech model" while its engine downloads, and runs as soon as it lands. If the download fails or is skipped, the note keeps its audio as "transcription pending", with Retry download, and runs by itself once the engine is installed. Live lines start when the engine is ready and a live view is visible. Record attaches the recording to the open note.
7. Auto handles Russian without a question. On the GigaAM Russian branch, Auto's Russian check waits while GigaAM downloads; when the microphone has no speech in its first autoDetectSeconds, the check reads the computer's sound instead. On the Parakeet branch, the selected Parakeet transcribes Russian directly, with no wait for GigaAM and no Auto engine switch.
8. **Every other default is picked without a question:**
   - The meeting language is Auto; the microphone and output follow the system.
   - Summaries (Phase 3) use Apple's on-device model (`SystemLanguageModel`, never Private Cloud Compute). When it is unavailable, Enhanced says why: Apple Intelligence is off (a button opens its settings, and the request waits), the model is still downloading (the request waits and runs when it is ready), or the Mac or language is not supported (the other engines are offered). Nothing ever moves to a cloud engine without the user choosing it. A ready note is summarised and named by itself; nothing goes to another engine the user did not choose before the call was ready.
   - Detection (Phase 2) is on and only prompts. Auto-recording stays off until the user opts in: one optional card, "Record Zoom, Teams and FaceTime calls automatically?", Yes or Not now, which never blocks anything.
   - Launch at login is on by default (owner, 2026-11-04). Delia registers `SMAppService.mainApp` once setup is complete, so macOS's notice does not arrive with the permission dialogs. The switch in Settings shows `SMAppService.status` itself, refreshed when Delia becomes active; "requires approval" gets a card that opens Login Items (`openSystemSettingsLoginItems()`); a user who turns it off in System Settings is never re-registered.
   - The calendar (Phase 4) is requested once with the system's own dialog, by itself, the first time Home shows after setup is complete, with nothing recording and no other dialog in the way, never with the first launch's audio dialogs; Settings › Calendar can ask too. Refused, notes take their names from the app instead.
9. When everything is done, Home says "Ready" once; Settings › Troubleshooting keeps the steps (R14).

**Clicks.** On top of installing the app (and Gatekeeper's confirmation on the very first launch): opening Delia, 1; Get started, 1; the calendar, Allow once on macOS's own dialog, which comes after Get started, on Home, never with the audio dialogs; the first recording, Allow, Allow (asked after Get started), then Record; a Russian call, Record and Stop; a browser call, the Record in its prompt; a native meeting app after the one-time opt-in, none; a denied permission, the card's button and the switch in System Settings; an AI app over MCP, 1, Connect, plus the app's own confirmation where it has one; Claude, Copy and its four steps (below).

**Pause and Resume** (owner, 2026-11-04; a new recording rule for both apps). Pause closes both devices completely; the pause becomes digital silence on the timeline (R13), whose chunks are skipped (R3); Resume reopens them on the same note. Pause and Resume are in the note, the island and the menu-bar menu. Detection never restarts a paused meeting by itself, and a paused recording is never stopped by detection's grace.

**Getting back to a note.** The menu-bar menu has "Open last note". Record and Stop have a global shortcut, registered with `RegisterEventHotKey`, which needs no permission; Settings can change it.

**Connecting AI apps over MCP** (with the notes core, Phase 3). On the Mac the switch is on by default (owner, 2026-11-19), where design §7.10 keeps it off; Settings always shows the sentence that a connected app can send what it reads to its own AI provider, no app reads anything until the user connects it, and Delia never edits another program's files.
- **Transport:** a small stdio helper inside the app bundle (`Delia.app/Contents/MacOS/delia-mcp`). The client starts it only while the client runs: no port, no listener, nothing running in Delia at rest. It reads the notes read-only and serves only while Settings › AI apps' "Let AI apps read my calls" is on; when it is off, it answers with an error that says so.
- **One click per client:** the rows, with the sentence that a connected app can send what it reads to its own AI provider, show with the switch on or off; Connect, and Copy, turn the switch on first when it is off, then Connect starts that client's own flow. The client writes its own settings, after its own confirmation where it has one:
  - Claude Desktop: Copy with its steps (in Claude, Settings, then Developer, then Edit Config; paste; if the file already lists other apps, put the `delia` part beside them; save, quit Claude and open it again), until a bundle that runs the app's helper is verified: the `.mcpb` format describes a server inside the bundle and does not say a bundle may run a program outside it, so it is unverified, not ruled out.
  - Cursor: its MCP install deep link; Cursor asks to confirm.
  - VS Code: its MCP install link (or `code --add-mcp`); VS Code asks to confirm.
  - Claude Code: Delia runs `claude mcp remove --scope user delia`, its outcome ignored, then `claude mcp add --scope user --transport stdio delia -- <helper>` on the click (owner, 2026-11-04), in the home folder, so Delia is there in every project, and a second Connect, or one after Delia moved, replaces Delia's own entry.
  - Codex CLI: Delia runs `codex mcp remove delia`, its outcome ignored, then `codex mcp add delia -- <helper>` on the click, in the home folder.
  - The two CLIs are found through the user's login shell, since a GUI app does not see the shell's `PATH`, with "Choose…" when they are not found. The login shell is asked only on that click, and only `zsh`, `bash`, `sh` or `ksh` as `/etc/shells` lists it; each program and the shell run in a process group of their own, which gets `SIGKILL` when the program ends, at its time limit, and at Quit. Every row also has Copy, as the fallback.
  - A Delia opened from a disk image, or from where macOS moved it, offers no Connect or Copy: one card says to move it to Applications, with Show Delia in Finder.
  - Clients found installed (by bundle id through `NSWorkspace`, or the CLIs found) come first; the others stay listed.
- **Tools, read-only:** list meetings, get one meeting (title, date, attendees, my notes, Enhanced notes, transcript), search.

**Specs this section changes, for both platforms:** `docs/specs/setup.md` (the Mac's permission and download steps, permissions asked at launch, the recheck on activation, the progress summary, the auto-record card, launch at login), `docs/specs/recording.md` (R25 and R30: recording never waits for a model; R29: on the Mac's GigaAM Russian branch, Auto waits for GigaAM and falls back to the computer's sound; on its Parakeet branch there is no GigaAM wait or engine switch; a new Pause rule), `docs/specs/note.md` (an additive `myNotes` field), design §7.10 (running the client's own CLI on the user's click is allowed; Delia still never edits another program's files) and §7.11. `AGENTS.md` gains one line with the first Mac commit: launch at login, on by default, is not an action on the user's behalf.
