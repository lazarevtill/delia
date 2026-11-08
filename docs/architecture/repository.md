# Repository areas

The source and support files in `apps/windows`, `apps/mac/App`, `apps/mac/Packages`, `apps/mac/scripts`, `shared/`, `tools/` and `.github/`.

## Windows

[Architecture overview](overview.md) names all six crates and the shell. Each crate has its own Cargo manifest, source modules and inline tests. The core and store also have fixture tests; notes has runner and hardware integration tests.

| Area | Contents and documentation |
|---|---|
| `apps/windows/shell` | Startup, tray, setup, note commands, native export and generated strings. `build.rs` runs tauri-build; `src/main.rs` starts the library. [Windows](../platforms/windows.md). |
| `apps/windows/ui` | Svelte pages, Record control, setup and note view helpers, URL state, typed event shapes and generated strings. Tests cover helpers and event shapes. [Windows](../platforms/windows.md), [Strings](../development/strings.md). |
| `apps/windows/scripts/check-all.mjs` | Shared checks, npm install and tests, type checks, Rust formatting, linting, tests and debug build. [Build](../operations/build.md). |
| `apps/windows/scripts/test-counts.mjs` | Parses Cargo test output and metadata to reject a workspace package with no passed test. `apps/windows/scripts/test-counts.test.mjs` tests the parser. |
| `apps/windows/scripts/deepmerge.test.mjs` | Tests the local deepmerge patch, both bundles and its resolution by the Svelte plugin. [Dependencies](dependencies.md). |
| `apps/windows/scripts/ui-check.mjs` | WebView2 DevTools checks against a running test app. [Windows](../platforms/windows.md). |
| `apps/windows/vendor/deepmerge` | Vendored npm source, bundles, types, license and provenance in [PATCH.md](../../apps/windows/vendor/deepmerge/PATCH.md). |
| `apps/windows/vite.config.ts`, `apps/windows/tsconfig.json` | Vite serves port 5173 with a strict port, builds the UI into `dist`, and uses the Svelte plugin. TypeScript checks UI source and tests with strict types and no emitted JavaScript. |
| `apps/windows/shell/tauri.conf.json`, `apps/windows/shell/capabilities/default.json` | Window and build settings, CSP, and the main window's permissions to listen and unlisten to events and to destroy itself after a close. App commands are registered in the shell. |
| `apps/windows/Cargo.toml`, `apps/windows/.cargo/config.toml`, `apps/windows/package.json` | Workspace version and members, Windows x64 linker flags, npm scripts and pins. [Build](../operations/build.md). |
| `apps/windows/rust-toolchain.toml`, `apps/windows/.nvmrc`, `apps/windows/Cargo.lock`, `apps/windows/package-lock.json` | Toolchain pins and resolved dependencies. [Dependencies](dependencies.md). |

## Mac

| Area | Contents and documentation |
|---|---|
| `apps/mac/App` | SwiftUI entry point, process-lifetime instance lease before data-folder access, AppKit menu and delegate-owned window recreated on demand, setup and permission controllers, Record/Stop controller and shared controls, page views, CaptureRunCheck.swift and generated strings. Generated/en.lproj/InfoPlist.strings and Generated/ru.lproj/InfoPlist.strings supply localized privacy descriptions. [Mac](../platforms/mac.md). |
| `apps/mac/Packages/DeliaCore` | Product and target `DeliaCore`; test target `DeliaCoreTests`. Setup runner, version and disk-space rules, plus sample/time conversion, quiet cuts, chunk planning, timed words and word-error comparison. Capture and note data contracts, configuration validation, pure timeline alignment and retention ordering. [Guided setup](../specs/setup.md), [Speech](../specs/speech.md), [Recording](../specs/recording.md). |
| `apps/mac/Packages/DeliaKit` | Library products and targets `DeliaStore`, `DeliaAudio`, `DeliaSpeech`, `DeliaNotes` and `DeliaNet`, each with its own test target; target `DeliaFluidDiarizer`, without a product, which only `DeliaSpeechTests` links; executable targets `DeliaSpeechBench` (product `delia-speech-bench`) with `DeliaSpeechBenchTests`, and `DeliaTranscriptionBench` (product `delia-transcription-bench`) with `DeliaTranscriptionBenchTests`; nonshipping `DeliaCaptureHardwareTests` has test-only audio/store/speech/core dependencies. `NoteScaleTests.swift` measures header listing and selected-note loading. Store provides data-folder, atomic-write, setup-state, disk and clock helpers, plus `NoteCodec.swift` and the serial `NoteStore.swift` for strict note files, header listing, recovery and retention; `NoteTests.swift` covers the note APIs. Audio registers HAL capture in `HALDevice.swift`, serializes recording, recovery and Pause/Resume in `CaptureSession.swift`, and owns WAVs, converters, levels and bounded live tails on one `CaptureWriter.swift` thread; `CaptureTests.swift` covers the buffer/WAV APIs and synthetic lifecycle interleavings. Separate C targets `DeliaAudioRT` and `DeliaAudioControl` provide real-time operations and control-thread allocation, with an opaque public header, C-only layout header and explicit module map. Speech loads local Parakeet Ultra/v3 through FluidAudio and holds the shared model admission and the serialized `DecoderPool.swift`, the accepted sherpa-onnx diarizer `SherpaDiarization.swift`, over the binary target `SherpaDiarizationC`, and a diagnostic FluidAudio diarizer adapter, measured and rejected; DeliaNotes runs a note's transcription, decodes live windows and decodes the Mac transcription settings, tested with fake engines in `RunnerTests.swift` and `LiveTests.swift`; DeliaNet downloads and verifies model files, tested against the local `loopback.py` server; the bench measures and scores speech, exports reference chunks and scores verified GigaAM hypotheses. PermissionProbe.swift provides off-thread probes and authorization/health separation, with PermissionProbeTests.swift regressions. The app links DeliaStore and DeliaAudio from this package. [Storage](storage.md), [Speech](../specs/speech.md), [Hardware tests](../development/hardware-tests.md). |
| `apps/mac/Packages/DeliaKit/Frameworks/` | Generated, ignored by git: `SherpaDiarizationC.xcframework`, sherpa-onnx 2.0.0's static libraries joined into one with its C header, and `sherpa-diarizer-build.json`, the receipt of its files' hashes. `apps/mac/scripts/build-sherpa-diarizer.py` writes both. [Build](../operations/build.md). |
| `apps/mac/Packages/DeliaKit/Package.resolved` | FluidAudio 0.18.2's exact revision; `Package.swift` selects the exact version with only its `Diarizer` trait. [Dependencies](dependencies.md). |
| `apps/mac/project.yml` | XcodeGen application target, local package dependencies, shared bundle resources, macOS floor, arm64 and Swift 6 language mode. [Mac](../platforms/mac.md). |
| `apps/mac/Base.xcconfig`, `apps/mac/Signing.example.xcconfig` | Ad-hoc signing and an optional local Apple Development signing override. [Mac](../platforms/mac.md). |
| `apps/mac/scripts/check-all.sh` | Shared checks, the diarizer framework's build or receipt check, both package suites and Debug/Release startup tests with nonzero-test guards, the real-time C object allowlist and its six mandatory negative cases, isolated controller checks, XcodeGen version check, privacy-string generation, project generation and Debug/Release app builds. [Build](../operations/build.md). |
| `apps/mac/Tests/StartupTests.swift` | Startup helper regressions, built as a standalone test bundle from the app sources in Debug and Release. [Mac](../platforms/mac.md#single-instance). |
| `apps/mac/scripts/build-sherpa-diarizer.py` | Builds the diarizer's `SherpaDiarizationC.xcframework` from the release bytes pinned in `shared/config/sherpa-diarizer-mac.json`, or verifies an existing one against its receipt. [Build](../operations/build.md). |
| `apps/mac/scripts/check-audio-rt.py` | Builds every DeliaAudioRT object in Debug and Release and checks `nm -u -j` against an explicit copy/clock allowlist before linking. Self-tests reject malloc, an external tail call and a Swift C export in both configurations; artifacts go under `_prive/capture/rt/`. [Build](../operations/build.md#mac). |
| `apps/mac/scripts/check-capture-controller.py` | Copies the real controllers and generated accessors into a temporary SwiftPM test package and runs `apps/mac/AppTests/RecordingControllerTests.swift` with injected devices, without launching AppKit. |
| `apps/mac/scripts/privacy-strings.py` | Generates localized InfoPlist.strings and project.yml usage descriptions from the catalog before XcodeGen. [Strings](../development/strings.md). |
| `apps/mac/scripts/instance-check.py` | Real processes with isolated Debug data; checks acknowledged exit 0, timeout exit 1, untouched secondary data, primary window recreation, Release refusal and symlink rejection without desktop input. Artifacts go under `_prive/capture/instance/`. [Mac](../platforms/mac.md#single-instance). |
| `apps/mac/scripts/speech-energy.sh` | Release bench and paired quiet-baseline captures with powermetrics; bounded sampler/worker shutdown and terminal process attribution. Reads shared speech energy settings. Hardware measurement is opt-in; the script requires the owner's existing root authorization. [Hardware tests](../development/hardware-tests.md). |
| `apps/mac/scripts/transcription-energy.sh` | The owner's battery energy of the whole transcription path: sources `speech-energy.sh`, builds `delia-transcription-bench` and samples each run after its own quiet baseline. Opt-in; it requires the owner's existing root authorization and battery power. [Hardware tests](../development/hardware-tests.md#mac-transcription-energy). |

## Shared data

| Area | Contents and readers |
|---|---|
| `shared/config` | Thirteen JSON files, including `models-mac.json`, `mac-capture-checks.json` and `notes.json`, plus the hash-pinned GigaAM reference wheel requirements. [Shared configuration](configuration.md) lists each reader, speech defaults and energy settings. |
| `shared/strings/catalog.json` | English and Russian text. Generates TypeScript, Rust and Swift accessors. [Strings](../development/strings.md). |
| `shared/fixtures/setup` | Setup traces and version comparisons, read by Rust and Swift tests. [Guided setup](../specs/setup.md). |
| `shared/fixtures/recording` | Pipeline traces, Auto language decisions and retention ordering. [Recording](../specs/recording.md). |
| `shared/fixtures/mac-capture` | Pure timeline alignment cases replayed by Mac tests, with Windows pending. [Recording](../specs/recording.md). |
| `shared/fixtures/mac-live` | Where a Mac live window closes, replayed by Mac tests, with Windows pending. [Recording](../specs/recording.md). |
| `shared/fixtures/mac-note` | Mac header/body note envelope fixtures replayed by Mac tests, with Windows pending. [Note file](../specs/note.md#mac-envelope). |
| `shared/fixtures/note` | Valid and invalid JSON notes, version 1 and 2 notes and what they are written as, and exact Markdown exports. [Note file](../specs/note.md). |
| `shared/fixtures/models` | Redirect URL and host cases. [Model downloads](../specs/models.md). |
| `shared/fixtures/speech` | Five WAV references, English/Spanish/Russian transcripts, English word times, speaker truth and provenance; sanitized energy captures and source hashes for parser tests. [Speech](../specs/speech.md), [Hardware tests](../development/hardware-tests.md). |
| `shared/fixtures/voice-prints` | Print normalization, centroids, fragment merge, quantization and links between parts. [Voice prints](../specs/voice-prints.md). |
| `shared/fixtures/pending.json` | Lists the note family as pending on the Mac, and the Mac capture, live, note and transcript formats as pending on Windows. The Mac speech tests replay the whole speech family: the accuracy references and word times, and the diarization references in the sherpa diarizer's hardware tests. Mac replays only the recording retention subset of the recording family. The other areas have consumers on both platforms. |
| `shared/brand` | Mascot, app icons, tray art, wordmarks and colour/sound tokens. [Identity](../brand/identity.md), [Colours](../brand/colours.md), [Motion](../brand/motion.md), [Sounds](../brand/sounds.md). |

## Tools and automation

`tools/delia.py` dispatches the six checks to `tools/delialib/docs.py`, `strings.py`, `rules.py`, `fixtures.py`, `notice.py` and `config.py`; the `models` and `energy` commands use `models.py` and `energy.py`. The models tool fetches a selected manifest's set with size/hash checks. The energy parser validates captures, integrates CPU/GPU/ANE power over actual elapsed intervals, subtracts paired baselines and reports the median net total. `tools/delialib/__init__.py` marks the package. [The tool reference](../development/tools.md) describes commands and limits.

`tools/gigaam-meetings.py` validates exported chunk, input, configuration and model hashes, decodes with the isolated sherpa-onnx wheels and writes hypotheses for Swift scoring. It is a reference tool, not an app engine. The Python tests in `tools/tests/` cover the shared checks, platform-scoped string generation, model fetching, energy parsing, reference runner and sampler/worker handshake; the capture tests use fake processes without root or hardware. [Hardware tests](../development/hardware-tests.md) gives the meeting and energy commands.

`.github/workflows/shared.yml` runs Python checks on pull requests or manual dispatch. `.github/workflows/windows.yml` runs Windows checks only on manual dispatch. Neither workflow publishes a release. There is no Mac workflow, updater or signing/notarization automation. [CI](../operations/ci.md).

`AGENTS.md` defines contributor rules; `CLAUDE.md` points to it. The root [README](../../README.md) describes the apps. [The documentation index](../README.md) is generated. `NOTICE.md` is generated from the four attribution manifests, including `models-mac.json`; `LICENSE` holds the MIT license. `.gitattributes` sets LF text endings and `.gitignore` excludes build output and local files.
