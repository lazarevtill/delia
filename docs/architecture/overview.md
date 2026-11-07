# Architecture overview

The modules and dependency graph in `apps/windows/crates`, `apps/windows/shell`, `apps/windows/ui`, `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit` (DeliaStore, DeliaAudio, DeliaAudioRT, DeliaAudioControl, DeliaSpeech, DeliaSpeechBench and DeliaCaptureHardwareTests) and `apps/mac/App`.

Windows has recording, local transcription, speaker separation, note storage and Markdown export. The Mac app has its window, menu-bar icon, setup and permission controllers, note store and shared Record/Stop controls. Its packages also provide a strict note codec and serial note store, HAL capture with device recovery and Pause/Resume, bounded capture buffers, conversion and WAV reading/writing, pure speech rules, Parakeet Ultra and v3 inference through FluidAudio, and a separate speech bench; the app links DeliaCore, DeliaStore and DeliaAudio; speech and the bench remain unlinked. Calendar, AI, meeting detection and MCP modules do not exist.

## Windows modules

Each crate below is under `apps/windows/crates`. The six crates and `apps/windows/shell` form the workspace in `apps/windows/Cargo.toml`.

| Module | Source files and jobs |
|---|---|
| `apps/windows/crates/delia-core` | Pure rules, with no runtime dependencies or I/O. `setup.rs` and `version.rs`: setup. `pipeline.rs`: processing stages. `note.rs` and `markdown.rs`: note types and export. `transcript.rs` and `text.rs`: timed words, lines and echo removal. `language.rs`: Auto routing. `retention.rs`: sweep order. `voice.rs`: centroids, prints and voice merging. `cut.rs`: quiet cuts shared by final and live transcription. `shortcut.rs`: global combinations. |
| `apps/windows/crates/delia-audio` | `lib.rs`: config and source types. `device.rs`: Windows default devices. `capture.rs`: WASAPI streams and warnings. `resample.rs`: 16 kHz mono conversion. `track.rs`: per-source writer thread, timeline, meters and recovery. `wav.rs`: PCM16 files. `live.rs`: bounded live buffer. `probe.rs`: setup device checks. |
| `apps/windows/crates/delia-net` | `manifest.rs`: model files and installed-size checks. `download.rs`: HTTP client, redirects, hashes and model file writes. This is the app's explicit HTTP client. |
| `apps/windows/crates/delia-speech` | `lib.rs`: config and accessors. `engine.rs`: CPU Parakeet/GigaAM recognizers. `chunks.rs`: chunk planning and padding. `words.rs`: token times. `diarize.rs`: pyannote/CAM++ turns, prints and joining parts. |
| `apps/windows/crates/delia-store` | `data_dir.rs`: local data folder. `atomic.rs`: writes, retry and temp cleanup. `json_file.rs`: small JSON files. `setup_state.rs` and `settings.rs`: saved state. `disk.rs`: free space. `lib.rs`: wall clock. `note_file.rs`: strict note schema. `notes.rs`: folders, header listing, whole-note loads, saves and deletion. |
| `apps/windows/crates/delia-notes` | `lib.rs`: note headers and the notes held whole, recording actions, monitor, live transcript, shared decoders and retention sweep. `recorder.rs`: two tracks on one timeline. `runner.rs`: one queued transcription at a time. `engines.rs`: real engines behind traits used by test fakes. `power.rs`: the power request while recording, behind a trait, and the runner's low priority. |
| `apps/windows/shell` | `src/lib.rs`: startup, window, log and single instance. `src/tray.rs`: tray. `src/setup.rs`: setup executor and commands. `src/login.rs`: launch at login. `src/permissions.rs`: the microphone's permission and its commands. `src/system.rs`: registry reads and Settings pages. `src/shortcuts.rs`: the global shortcut and its commands. `src/notes.rs`: note/settings commands, events and export formatting. `src/export.rs`: native Save As dialog. `src/strings.rs`: generated accessors. |
| `apps/windows/ui` | `src/App.svelte`: navigation, subscriptions and shared state. `src/pages/`: Home, Notes, Settings and Setup. `src/components/RecordControl.svelte`: Record/Stop and Pause/Resume. `src/lib/`: setup views, the microphone's permission, note views, typed payloads, URL state, key shortcuts and generated strings. |

The behaviour is in [Guided setup](../specs/setup.md), [Recording](../specs/recording.md), [Note file](../specs/note.md), [Speech](../specs/speech.md), [Voice prints](../specs/voice-prints.md), [Model downloads](../specs/models.md) and [Shortcuts](../specs/shortcuts.md). [Windows](../platforms/windows.md) covers the shell and UI.

## Mac modules

| Module | Targets and source |
|---|---|
| `apps/mac/Packages/DeliaCore` | Library target `DeliaCore`, test target `DeliaCoreTests`. `Sources/DeliaCore/SetupRunner.swift` holds setup and disk-space rules; `Version.swift` compares versions. `Rate.swift`, `Cut.swift`, `Chunks.swift`, `Words.swift` and `Text.swift` hold the sample rate, quiet cuts, chunk planning, timed words and word comparison. `CaptureTypes.swift` defines capture and note data contracts, configuration decoding/validation, pure timeline alignment and retention ordering; `CaptureRuleTests.swift` replays Mac timeline fixtures and the recording retention subset. Other tests replay setup fixtures and the Rust speech rules' unit cases. |
| `apps/mac/Packages/DeliaKit/Sources/DeliaStore` | Library target `DeliaStore`, test target `DeliaStoreTests`. `DataDir.swift`, `AtomicWrite.swift`, `Clock.swift`, `SetupState.swift` and `Disk.swift` provide app persistence and the clock. `NoteCodec.swift` validates the Mac header/body envelope. `NoteStore.swift` owns every note mutation through one serial actor, with header-only listing, recovery and ready-note retention. `NoteTests.swift` in the test target covers the codec, listing, recovery and retention; opt-in `NoteScaleTests.swift` measures 10,000 headers and one two-hour note. Listing suspends its caller while the system worker pool validates independent bounded headers, then returns all sorted results; it keeps no index or cross-call cache. Recovery and retention retain synchronous listing inside their serialized mutation operations. RecordingController uses the note store for recovery, Record, status and Stop. |
| `apps/mac/Packages/DeliaKit/Sources/DeliaAudio` | Library target `DeliaAudio`, test target `DeliaAudioTests` (also depends on DeliaCore). `Wav.swift` reads PCM16 to physical EOF regardless of header length, rejecting negative ranges. `CaptureBuffers.swift` supplies the control/writer ring wrapper, source mappings, packet clock and bounded live tail. `SourceConverter.swift` averages channels and converts through a persistent AVAudioConverter. `WavWriter.swift` writes, aligns and reconciles PCM16 WAVs. `HALDevice.swift` selects default devices, registers C callbacks and watches bindings/formats. `CaptureWriter.swift` owns conversion, WAVs, levels and live audio on one thread. `CaptureSession.swift` serializes lifecycle transitions, open deadlines, per-source recovery, Pause/Resume and click-boundary Stop. `CaptureTests.swift` covers these APIs and synthetic lifecycle interleavings alongside the unchanged `WavTests.swift`. PermissionProbe.swift opens probes on dedicated threads and keeps authorization separate from health. DeliaAudio depends on DeliaCore, DeliaAudioRT and DeliaAudioControl, never store or speech; the app links it for permissions and recording. |
| `DeliaAudioRT` | C target in `apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT`. `DeliaAudioRT.c` provides the fixed-storage IOProc, atomic listeners and SPSC publication. `include/DeliaAudioRT.h` is the opaque public API; `include/DeliaAudioRTLayout.h` is the C-only layout, excluded from Swift by `include/module.modulemap`. `apps/mac/scripts/check-audio-rt.py` checks every Debug/Release object against the copy/clock symbol allowlist and proves rejection of six unsafe variants. |
| `DeliaAudioControl` | Separate C target in `apps/mac/Packages/DeliaKit/Sources/DeliaAudioControl`. `DeliaAudioControl.c` and `include/DeliaAudioControl.h` allocate and destroy the ring and flags only on control threads. It depends on DeliaAudioRT for the shared C layout. Allocation is compiled separately from real-time operations, without cross-target LTO. |
| `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech` | Library target `DeliaSpeech`, test target `DeliaSpeechTests`. `SpeechConfig.swift` reads shared speech settings and model manifest rows. `Engine.swift` defines the engine interface, size-based model presence check, reader-based chunked transcription and warm-up. `ParakeetEngine.swift` loads local Ultra or v3 Core ML models through FluidAudio with its hub offline and logger silenced, and maps token start times through DeliaCore. Mac GigaAM and diarization are not implemented. |
| `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench` | Executable target `DeliaSpeechBench`, product `delia-speech-bench`, test target `DeliaSpeechBenchTests`. `main.swift` measures loading, decoding, footprint, swap and preferred Core ML operation assignment; scores meeting corpora; exports GigaAM reference chunks and scores verified hypotheses. The app does not link it. [Hardware tests](../development/hardware-tests.md). |
| `DeliaCaptureHardwareTests` | Nonshipping test target in `apps/mac/Packages/DeliaKit/Tests/DeliaCaptureHardwareTests`. `CaptureHardwareTests.swift` checks real two-source capture, silence alignment, Stop timing, Pause/Resume and captured-system-WAV versus file WER. Test-only dependencies: DeliaAudio, DeliaStore, DeliaSpeech and DeliaCore. Deterministic guards reject empty or incomplete captures and score through the shared word rules and validated WAV reader. |
| `apps/mac/App` | `DeliaApp.swift`: bundled config, startup after the instance lease, menu bar and one delegate-owned window recreated on demand. `SingleInstance.swift`: process-lifetime lease and acknowledged window activation before data-folder access. `StartupChecks.swift`: contained Debug data paths, Release refusal and failure-preserving run-check reports. `MainWindow.swift`: sidebar and run-check page updates. `SetupController.swift`: step definitions and execution. `Pages/`: Home, Notes, Settings, Setup and StepList. `PermissionController.swift`: ordered permission requests and activation rechecks. `RecordingController.swift`: note recovery, Record/Stop and stale status protection. `CaptureControls.swift`: shared menu/page controls. `CaptureRunCheck.swift`: isolated persisted capture check. `Generated/Strings.swift`: generated accessors; `Generated/en.lproj/InfoPlist.strings` and `Generated/ru.lproj/InfoPlist.strings`: localized usage descriptions. |

The local packages build independently with `swift test`. DeliaKit pins FluidAudio 0.18.2 in `Package.swift` and locks its commit in `Package.resolved`. `apps/mac/project.yml` defines the application and bundles shared config and brand resources. [Mac](../platforms/mac.md) covers building, signing and running it.

## Dependency graph

These are the current direct Delia dependencies, including test-only edges where noted. Manifests define the graph; the repository checks do not enforce an allowed-edge policy.

| Module | Delia dependencies |
|---|---|
| Windows core | None; serde and serde_json are third-party test dependencies only. |
| Windows audio | core |
| Windows net | None |
| Windows store | core |
| Windows speech | core, net; tests also use store and audio |
| Windows notes | audio, core, net, speech, store |
| Windows shell | All six crates; only the shell uses Tauri. |
| Mac DeliaCore | None |
| Mac DeliaStore | DeliaCore |
| Mac DeliaAudioRT | None |
| Mac DeliaAudioControl | DeliaAudioRT |
| Mac DeliaAudio | DeliaCore, DeliaAudioRT, DeliaAudioControl; tests also use DeliaCore. |
| Mac DeliaSpeech | DeliaCore; tests also use DeliaAudio and DeliaStore. FluidAudio is its third-party dependency. |
| Mac DeliaSpeechBench | DeliaSpeech, DeliaAudio, DeliaCore |
| Mac DeliaCaptureHardwareTests (nonshipping) | DeliaAudio, DeliaStore, DeliaSpeech, DeliaCore; test-only edges |
| Mac app | DeliaCore, DeliaStore, DeliaAudio; only the app imports SwiftUI and AppKit. |

Store owns the reusable persistence helpers, but it is not the only module with I/O. Windows audio writes WAVs; net writes model files; notes reads WAVs and file metadata. The Windows shell writes its log and reads the local clock. Mac audio reads, writes and reconciles WAVs, speech reads models, and the bench reads checkout configuration and writes measurement artifacts and reference chunks. The Mac app reads bundled files, persists setup and capture notes through store, opens devices/writes WAVs through audio, and writes its optional run-check reports through store. The isolated `tools/gigaam-meetings.py` runner uses pinned Python wheels for reference measurements and adds no app dependency.

[Dependencies](dependencies.md) lists third-party dependencies and toolchains. [Repository areas](repository.md) covers scripts, build inputs, fixtures, brand assets and tools. [Shared configuration](configuration.md) names every configuration file and its readers.
