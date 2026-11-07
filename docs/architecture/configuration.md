# Shared configuration

The files in `shared/config/`, their readers and decoding contracts in `apps/windows`, `apps/mac/App` (including PermissionController, RecordingController and CaptureRunCheck), `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit/Sources/DeliaAudio`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench`, `apps/mac/Packages/DeliaKit/Tests/DeliaCaptureHardwareTests`, `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteScaleTests.swift`, `apps/mac/scripts/speech-energy.sh`, `apps/mac/scripts/instance-check.py`, `tools/delialib` and `tools/gigaam-meetings.py` and `tools/meetings-fetch.sh`, and their defaults.

## Files and readers

| File | Contents | Readers and reference |
|---|---|---|
| `shared/config/app.json` | `identifier`: `cloud.lazarev.delia`; `displayName`: `Delia`; `repo`: `lazarevtill/delia`. | Windows data-folder lookup embeds the identifier. Mac reads it from the bundle. The models tool, Mac speech hardware tests and energy script read the identifier for their default model folder. The Python config check compares Windows identity/name and Mac bundle identity. No app consumes `repo`. |
| `shared/config/setup.json` | Parallel steps, free-space minimum, OS floors and progress interval. | Windows shell embeds all fields. Mac setup reads `maxParallel`, `minFreeDiskBytes` and `minVersions.macos`; it does not use `progressIntervalMs`. [Guided setup](../specs/setup.md). |
| `shared/config/recording.json` | Capture, recovery, WAV alignment, retention and live transcript settings, plus Mac capture configuration contracts. | Windows audio embeds the file; notes reads audio's accessors. Mac `CaptureConfig` in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift` decodes its subset from supplied bytes and exposes explicit numeric validation. The Mac app decodes and validates the bundled file before acquiring its instance lease; `SingleInstance.swift` uses `mac.instanceWaitMs` and `mac.instanceRetryMs`. `TimelineFile` in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/WavWriter.swift` consumes `alignToleranceMs` and `live.keepSeconds` to align WAV writes and bound `LiveTail` from `CaptureBuffers.swift`. `CaptureClock.position` accepts a supplied maximum latency; `PacketRing` accepts explicit capacities and mappings. `HALDevice` consumes `writerQueue` (256 slots), `mac.ringFrames` (4096) and `mac.ringChannels` (8); `CaptureWriter` consumes `mac.writerPollMs` (10 ms), `maxCaptureLatencyMs` and `maxWarningsPerSource`. `CaptureSession` uses `deviceAnswerMs`, `reopenAfterMs`, `monitorIntervalMs` and `mac.activityReason`. Windows polls devices at `monitorIntervalMs`; Mac uses Core Audio listeners and the interval reports status/levels only. Mac retry delay begins after the previous attempt completes. The Mac capture module does not consume `loopbackIdleMs` or live decoding keys; only `live.keepSeconds` bounds its live tail. The app passes this bundled configuration to PermissionController and CaptureSession. PermissionProbe uses deviceAnswerMs, probeSeconds and mac.writerPollMs; PermissionController uses mac.microphoneSettings and mac.systemAudioSettings. AppRuntime uses mac.headerLimitBytes for NoteStore, and RecordingController uses audioRetentionBytes for launch retention. [Recording](../specs/recording.md) lists every default. |
| `shared/config/mac-capture-checks.json` | Mac capture check defaults, listed below. | `apps/mac/scripts/instance-check.py` reads `timeoutSeconds` and `pollMs` for isolated process and window checks. `apps/mac/App/CaptureRunCheck.swift` reads the bundled stopAfterSeconds, stopLimitMs, timeoutSeconds and pollMs, and decodes pauseSeconds without using it. `CaptureHardwareTests.swift` consumes the capture timing, tone, reference and WER values; `NoteScaleTests.swift` consumes the scale values; the quiet-power commands in the hardware catalog consume quietSamples and quietIntervalMs. |
| `shared/config/speech.json` | Threads, chunking, Windows and Mac engine sets, token timing, Auto routing, transcript, diarizer and energy settings. | Windows speech embeds the file; setup and notes use its accessors. The Windows speech bench embeds it too, for the warm-up length and the thread count it records. Mac `SpeechConfig` decodes the speech subset from supplied bytes; tests and the bench read the checkout. The Mac energy script and `tools/windows-energy.py` read `energy`; the GigaAM reference runner validates the file hash and uses exported settings. [Speech](../specs/speech.md) and [Voice prints](../specs/voice-prints.md) list every default. |
| `shared/config/net.json` | HTTP timeouts, redirects and User-Agent. | Windows net embeds the file. The Python models tool does not read it. [Model downloads](../specs/models.md). |
| `shared/config/storage.json` | `heldAttempts`: 10; `heldRetryMs`: 50. | Windows store embeds the file. Mac does not read it. [Storage](storage.md). |
| `shared/config/notes.json` | `myNotesSaveMs`: 1000, how long after a change the My notes editor saves; `closeSaveWaitMs`: 2000, how long a window close waits for that save. | The Windows front end imports `myNotesSaveMs` at build time (`apps/windows/ui/src/lib/my-notes.ts`); the Windows shell embeds the file for `closeSaveWaitMs`. Mac does not read it. [Note file](../specs/note.md) R12. |
| `shared/config/presence.json` | `island`: the Windows island's size in DIPs: `widthDip` 340, `heightDip` 40, `topDip` 8, `buttonWidthDip` 88, `buttonHeightDip` 28, `dotDip` 10. | The Windows shell embeds the file (`apps/windows/shell/src/island.rs`). Mac does not read it. [Recording](../specs/recording.md) R40. |
| `shared/config/shortcuts.json` | `recordStop.windows`: `Ctrl+Alt+Shift+R`, the global Record/Stop combination of a `settings.json` without one. | The Windows store embeds the file for the default (`apps/windows/crates/delia-store/src/settings.rs`). Mac does not read it. [Shortcuts](../specs/shortcuts.md) R2. |
| `shared/config/models.json` | Ten model files: names, pinned URLs, hashes, sizes, licenses, origins and redirect hosts. | Windows net embeds the manifest; speech resolves its sets through net. Python generates the model notices. The models tool defaults to it on Windows. [Model downloads](../specs/models.md). |
| `shared/config/models-mac.json` | 18 file rows for Parakeet Ultra, including nested Core ML folder contents, with the same fields as the Windows manifest. | The models tool defaults to this manifest everywhere but Windows and checks downloaded size/hash. Mac `ModelManifest` reads names and sizes for local presence checks. The bench and tests supply the file; Python generates its model notices. No Mac app downloader reads it. [Model downloads](../specs/models.md). |
| `shared/config/libraries.json` | sherpa-onnx 2.0.1 (Apache-2.0), onnxruntime 1.28.2 (MIT) and FluidAudio 0.18.2 (Apache-2.0), with upstream URLs. | Python generates the library notices. This is attribution metadata, not a dependency resolver. |
| `shared/config/ported.json` | Source path, origin revision and license for each ported-code attribution. | Python generates the ported-code notices. This is not runtime configuration. |
| `shared/config/gigaam-reference-requirements.txt` | Exact sherpa-onnx 1.13.8 and sherpa-onnx-core 1.13.8 versions and reference wheel SHA-256 hashes. | pip installs the isolated reference environment with `--only-binary=:all: --require-hashes`. Neither wheel is an app dependency. [Dependencies](dependencies.md), [Hardware tests](../development/hardware-tests.md). |

| `shared/config/meetings.json` | Public meeting sources, byte ranges, cut spans, source/output hashes, attribution, licence checks, download/conversion settings, and each platform's FFmpeg build, arguments and WAV hashes (`platformDecodes`). | `tools/meetings-fetch.sh` rebuilds the ignored meeting corpus and verifies every WAV/reference byte. [Hardware tests](../development/hardware-tests.md). |

The Windows Rust readers use `include_str!` and the Windows front end imports its file into the build, so a config edit needs a rebuild; `apps/windows/vite.config.ts` lets the dev server serve `shared/config`. The Mac project bundles the config directory, and the app decodes `app.json`, `setup.json` and `recording.json` for startup, the instance lease, permissions, capture and retention; Debug CaptureRunCheck also reads mac-capture-checks.json. It links DeliaCore, DeliaStore and DeliaAudio, with no DeliaSpeech dependency. Neither app reads configuration from the checkout at runtime. The separate Mac bench, tests and development tools do read the checkout.

### Mac capture check defaults

`shared/config/mac-capture-checks.json` holds these values. The isolated `apps/mac/scripts/instance-check.py` consumes `timeoutSeconds` and `pollMs`; CaptureRunCheck uses stopAfterSeconds, stopLimitMs, timeoutSeconds and pollMs and decodes pauseSeconds. The nonshipping CaptureHardwareTests consumes delayedTeardownSeconds, stopAfterSeconds, stopLimitMs, pauseSeconds, timeoutSeconds, pollMs, every tone key, werMargin and both reference paths. NoteScaleTests consumes scaleNotes, scaleLines, scaleLineMs and scaleSeconds. The quiet-power commands consume quietSamples and quietIntervalMs. None of these tests or measurement commands adds an app timer:

| Key | Default |
|---|---|
| `stopAfterSeconds` | 0.2 |
| `stopLimitMs` | 500 |
| `timeoutSeconds` | 15 |
| `pollMs` | 10 |
| `pauseSeconds` | 0.5 |
| `toneLeadSeconds` | 0.5 |
| `toneSeconds` | 2 |
| `toneTailSeconds` | 0.5 |
| `toneHz` | 440 |
| `toneAmplitude` | 0.002 |
| `toneToleranceSeconds` | 0.1 |
| `werMargin` | 0.03 |
| `referenceWav` | `shared/fixtures/speech/librispeech-6930-75918.wav` |
| `referenceText` | `shared/fixtures/speech/librispeech-6930-75918.txt` |
| `scaleNotes` | 10000 |
| `scaleLines` | 14400 |
| `scaleLineMs` | 500 |
| `scaleSeconds` | 1 |
| `quietSamples` | 600 |
| `quietIntervalMs` | 1000 |
| `delayedTeardownSeconds` | 0.75 |

## Speech and energy settings

These are module and measurement settings in `shared/config/speech.json`, not stored user preferences or app controls.

| Key | Default and consumer |
|---|---|
| `threads` | 4. The Mac helper caps it at logical processors with a minimum of one, but no Mac product engine consumes that helper. The GigaAM reference runner caps the exported thread count at logical processors. |
| `cut.quietWindowSeconds`, `cut.searchSeconds` | 0.1 s and 8 s, used by `SpeechConfig.chunkPlan` for quiet cuts. |
| `lastWordSeconds` | 0.25 s, used by Mac Parakeet's token-to-word mapping. Windows speech reads the same key. |
| `engines.mac.parakeet.version` | `ultra`, selecting a key of `engines.mac.parakeetVariants`; the bench's `--variant` overrides it in memory. |
| `engines.mac.parakeet.maxChunkSeconds`, `engines.mac.parakeet.minDecodeSeconds` | 14.96 s maximum and 0.3 s padding/warm-up floor. |
| `engines.mac.parakeetVariants.ultra.set` | `parakeet-ultra-coreml`, pinned by the Mac manifest. |
| `engines.mac.gigaam.set`, `engines.mac.gigaam.maxChunkSeconds`, `minDecodeSeconds` | `gigaam-v3-e2e-rnnt`, 20 s and the 0.25 s fallback floor. The bench uses the chunk settings for Russian reference exports. There is no Mac GigaAM product engine or GigaAM row in the Mac manifest; the reference runner checks the Windows manifest. |
| `energy.runs`, `energy.baselineSeconds` | 3 paired runs, each with a 60 s quiet baseline. |
| `energy.sampleIntervalSeconds`, `energy.pollIntervalSeconds` | 1 s between sample requests and 0.1 s between polling checks. |
| `energy.timeoutSeconds` | 10 s for sampler discovery, sample completion, bench acknowledgement and each shutdown wait. The energy script requires finite positive values, with integer `runs` and `timeoutSeconds`. |
| `energy.sampleIntervalSeconds`, `energy.quietSeconds`, `energy.worseLimit` | Read by `tools/windows-energy.py`: 1 s between process snapshots, the 600 s quiet interval, and 0.2, the 20 % a median may be worse than its baseline ([Windows](../platforms/windows.md#energy-and-idle)). It requires finite positive values. |

The energy parser integrates the actual elapsed times printed by powermetrics, not the configured sample interval. [Hardware tests](../development/hardware-tests.md) describes capture and validation.

## Stored user settings

Windows stores `{"version": 1, "meetingLanguage": "auto", "launchAtLoginRegistered": false, "recordShortcut": "Ctrl+Alt+Shift+R"}` in `settings.json` in its data folder. The other language value is `ru`. `launchAtLoginRegistered` becomes `true` once launch at login was registered ([Guided setup](../specs/setup.md) R18); a file without it reads as `false`. `recordShortcut` is the global Record/Stop combination ([Shortcuts](../specs/shortcuts.md) R2); a file without it, or with one this version cannot read, reads as the default from `shared/config/shortcuts.json`, and keeps its other settings. The other defaults are defined in `apps/windows/crates/delia-store/src/settings.rs`, not in shared config. [Recording](../specs/recording.md) R28 describes loading and saving. Mac has no stored user setting beyond setup state.

## Validation boundaries

`tools/delialib/config.py` checks identity only. It does not compare OS floors, app versions, colours, timings or dependency pins. `tools/delialib/notice.py` checks attribution field names and types in both model manifests and rejects invalid model paths, duplicate names and destination/staging aliases after Unicode NFC normalization and case folding. It does not verify remote bytes; the downloaders check size/hash when fetching. Rust tests check the Windows manifest and embedded runtime configuration; Swift tests cover Mac decoding, variant selection and presence checks.

Some values live outside shared config: the 16 kHz audio rate, Windows window dimensions and dev-server port, and each app's build version. Their definitions are in `apps/windows/crates/delia-audio/src/lib.rs`, `apps/windows/shell/tauri.conf.json`, `apps/windows/vite.config.ts`, `apps/windows/Cargo.toml`, `apps/windows/package.json` and `apps/mac/project.yml`. The config check does not enforce the repository's rule against hardcoded limits and timings.
