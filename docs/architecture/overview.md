# Architecture overview

The modules and dependency graph in `apps/windows/crates`, `apps/windows/shell`, `apps/windows/ui`, `apps/mac/Packages` and `apps/mac/App`.

Windows has recording, local transcription, speaker separation, note storage and Markdown export. Mac has its window, menu-bar icon, setup runner and setup store. Calendar, AI, meeting detection and MCP modules do not exist.

## Windows modules

Each crate below is under `apps/windows/crates`. The six crates and `apps/windows/shell` form the workspace in `apps/windows/Cargo.toml`.

| Module | Source files and jobs |
|---|---|
| `apps/windows/crates/delia-core` | Pure rules, with no runtime dependencies or I/O. `setup.rs` and `version.rs`: setup. `pipeline.rs`: processing stages. `note.rs` and `markdown.rs`: note types and export. `transcript.rs` and `text.rs`: timed words, lines and echo removal. `language.rs`: Auto routing. `retention.rs`: sweep order. `voice.rs`: centroids, prints and voice merging. `cut.rs`: quiet cuts shared by final and live transcription. |
| `apps/windows/crates/delia-audio` | `lib.rs`: config and source types. `device.rs`: Windows default devices. `capture.rs`: WASAPI streams and warnings. `resample.rs`: 16 kHz mono conversion. `track.rs`: per-source writer thread, timeline, meters and recovery. `wav.rs`: PCM16 files. `live.rs`: bounded live buffer. `probe.rs`: setup device checks. |
| `apps/windows/crates/delia-net` | `manifest.rs`: model files and installed-size checks. `download.rs`: HTTP client, redirects, hashes and model file writes. This is the app's explicit HTTP client. |
| `apps/windows/crates/delia-speech` | `lib.rs`: config and accessors. `engine.rs`: CPU Parakeet/GigaAM recognizers. `chunks.rs`: chunk planning and padding. `words.rs`: token times. `diarize.rs`: pyannote/CAM++ turns, prints and joining parts. |
| `apps/windows/crates/delia-store` | `data_dir.rs`: local data folder. `atomic.rs`: writes, retry and temp cleanup. `json_file.rs`: small JSON files. `setup_state.rs` and `settings.rs`: saved state. `disk.rs`: free space. `lib.rs`: wall clock. `note_file.rs`: strict note schema. `notes.rs`: folders, listing, saves and deletion. |
| `apps/windows/crates/delia-notes` | `lib.rs`: note cache, recording actions, monitor, live transcript, shared decoders and retention sweep. `recorder.rs`: two tracks on one timeline. `runner.rs`: one queued transcription at a time. `engines.rs`: real engines behind traits used by test fakes. |
| `apps/windows/shell` | `src/lib.rs`: startup, window, log and single instance. `src/tray.rs`: tray. `src/setup.rs`: setup executor and commands. `src/notes.rs`: note/settings commands, events and export formatting. `src/export.rs`: native Save As dialog. `src/strings.rs`: generated accessors. |
| `apps/windows/ui` | `src/App.svelte`: navigation, subscriptions and shared state. `src/pages/`: Home, Notes, Settings and Setup. `src/components/RecordControl.svelte`: Record/Stop. `src/lib/`: setup views, note views, typed payloads, URL state and generated strings. |

The behaviour is in [Guided setup](../specs/setup.md), [Recording](../specs/recording.md), [Note file](../specs/note.md), [Speech](../specs/speech.md), [Voice prints](../specs/voice-prints.md) and [Model downloads](../specs/models.md). [Windows](../platforms/windows.md) covers the shell and UI.

## Mac modules

| Module | Targets and source |
|---|---|
| `apps/mac/Packages/DeliaCore` | Library target `DeliaCore`, test target `DeliaCoreTests`. `Sources/DeliaCore/SetupRunner.swift` holds setup and disk-space rules. `Version.swift` compares versions. Tests replay the setup fixtures. |
| `apps/mac/Packages/DeliaKit` | Library target `DeliaStore`, test target `DeliaStoreTests`. `Sources/DeliaStore/` holds `DataDir.swift`, `AtomicWrite.swift`, `Clock.swift`, `SetupState.swift` and `Disk.swift`. |
| `apps/mac/App` | `DeliaApp.swift`: bundled config, startup and menu bar. `MainWindow.swift`: sidebar and run-check report. `SetupController.swift`: step definitions and execution. `Pages/`: Home, Notes, Settings, Setup and StepList. `Generated/Strings.swift`: generated accessors. |

The local packages build independently with `swift test`. Neither has a third-party dependency or a `Package.resolved`. `apps/mac/project.yml` defines the application and bundles shared config and brand resources. [Mac](../platforms/mac.md) covers building, signing and running it.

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
| Mac app | DeliaCore, DeliaStore; only the app imports SwiftUI and AppKit. |

Store owns the reusable persistence helpers, but it is not the only module with I/O. Audio writes WAVs; net writes model files; notes reads WAVs and file metadata. The Windows shell writes its log and reads the local clock. The Mac app reads bundled files and writes its optional run-check report through store.

[Dependencies](dependencies.md) lists third-party dependencies and toolchains. [Repository areas](repository.md) covers scripts, build inputs, fixtures, brand assets and tools. [Shared configuration](configuration.md) names every configuration file and its readers.
