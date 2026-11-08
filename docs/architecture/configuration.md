# Shared configuration

The files in `shared/config/`, their readers and decoding contracts in `apps/windows`, `apps/mac/App` (including PermissionController, RecordingController, CaptureRunCheck and TranscriptionApp), `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit/Sources/DeliaAudio`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech`, `apps/mac/Packages/DeliaKit/Sources/DeliaNotes`, `apps/mac/Packages/DeliaKit/Sources/DeliaNet`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench`, `apps/mac/Packages/DeliaKit/Sources/DeliaTranscriptionBench`, `apps/mac/Packages/DeliaKit/Tests/DeliaCaptureHardwareTests`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests`, `apps/mac/Packages/DeliaKit/Tests/DeliaNotesTests`, `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteScaleTests.swift`, `apps/mac/scripts/speech-energy.sh`, `apps/mac/scripts/transcription-energy.sh`, `apps/mac/scripts/instance-check.py`, `apps/mac/scripts/build-sherpa-diarizer.py`, `tools/delialib` and `tools/gigaam-meetings.py` and `tools/meetings-fetch.sh`, and their defaults.

## Files and readers

| File | Contents | Readers and reference |
|---|---|---|
| `shared/config/app.json` | `identifier`: `cloud.lazarev.delia`; `displayName`: `Delia`; `repo`: `lazarevtill/delia`. | Windows data-folder lookup embeds the identifier. Mac reads it from the bundle. The models tool, Mac speech hardware tests and energy script read the identifier for their default model folder. The Python config check compares Windows identity/name and Mac bundle identity. No app consumes `repo`. |
| `shared/config/setup.json` | Parallel steps, free-space minimum, OS floors and progress interval. | Windows shell embeds all fields. Mac setup reads `maxParallel`, `minFreeDiskBytes` and `minVersions.macos`; it does not use `progressIntervalMs`. [Guided setup](../specs/setup.md). |
| `shared/config/model-steps-mac.json` | The Mac model steps in definition order, each `{"id", "set", "load"}`: `model-parakeet` and `load-parakeet` for `parakeet-ultra-coreml`, `model-diarizer` and `load-diarizer` for `diarizer-pyannote3-campplus`; `load` is true for the set's first load, false for its verified download. | The Mac app decodes it as `ModelStepConfig` in `apps/mac/App/TranscriptionApp.swift` and gives the steps to `SetupController` and `SetupModelBridge`. Windows does not read it. [Guided setup](../specs/setup.md) R21. |
| `shared/config/recording.json` | Capture, recovery, WAV alignment, retention and live transcript settings, plus Mac capture configuration contracts. | Windows audio embeds the file; notes reads audio's accessors. Mac `CaptureConfig` in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift` decodes its subset from supplied bytes and exposes explicit numeric validation. The Mac app decodes and validates the bundled file before acquiring its instance lease; `SingleInstance.swift` uses `mac.instanceWaitMs` and `mac.instanceRetryMs`. `TimelineFile` in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/WavWriter.swift` consumes `alignToleranceMs` and `live.keepSeconds` to align WAV writes and bound `LiveTail` from `CaptureBuffers.swift`. `CaptureClock.position` accepts a supplied maximum latency; `PacketRing` accepts explicit capacities and mappings. `HALDevice` consumes `writerQueue` (256 slots), `mac.ringFrames` (4096) and `mac.ringChannels` (8); `CaptureWriter` consumes `mac.writerPollMs` (10 ms), `maxCaptureLatencyMs` and `maxWarningsPerSource`. `CaptureSession` uses `deviceAnswerMs`, `reopenAfterMs`, `monitorIntervalMs` and `mac.activityReason`. Windows polls devices at `monitorIntervalMs`; Mac uses Core Audio listeners and the interval reports status/levels only. Mac retry delay begins after the previous attempt completes. The Mac capture module does not consume `loopbackIdleMs` or live decoding keys; only `live.keepSeconds` bounds its live tail. The app passes this bundled configuration to PermissionController and CaptureSession. PermissionProbe uses deviceAnswerMs, probeSeconds and mac.writerPollMs; PermissionController uses mac.microphoneSettings and mac.systemAudioSettings. AppRuntime uses mac.headerLimitBytes for NoteStore, and RecordingController uses audioRetentionBytes for launch retention. [Recording](../specs/recording.md) lists every default. |
| `shared/config/mac-capture-checks.json` | Mac capture check defaults, listed below. | `apps/mac/scripts/instance-check.py` reads `timeoutSeconds` and `pollMs` for isolated process and window checks. `apps/mac/App/CaptureRunCheck.swift` reads the bundled stopAfterSeconds, stopLimitMs, timeoutSeconds and pollMs, and decodes pauseSeconds without using it. `CaptureHardwareTests.swift` consumes the capture timing, tone, reference and WER values; `NoteScaleTests.swift` consumes the scale values; the quiet-power commands in the hardware catalog consume quietSamples and quietIntervalMs. |
| `shared/config/speech.json` | Threads, chunking, Windows and Mac engine sets, token timing, Auto routing, transcript, diarizer and energy settings. | Windows speech embeds the file; setup and notes use its accessors. The Windows speech bench embeds it too, for the warm-up length and the thread count it records. Mac `SpeechConfig` decodes the speech subset from supplied bytes, and `TranscriptionSettings` in `apps/mac/Packages/DeliaKit/Sources/DeliaNotes/TranscriptionSettings.swift` also decodes `transcript`, `auto` and the diarizer's `callWords` and `roomWords` for the Mac runner; the Mac app reads the bundled file, and tests and the bench read the checkout. The Mac energy script and `tools/windows-energy.py` read `energy`; the GigaAM reference runner validates the file hash and uses exported settings. [Speech](../specs/speech.md) and [Voice prints](../specs/voice-prints.md) list every default. |
| `shared/config/net.json` | HTTP timeouts, redirects and User-Agent, and `mac.writeBufferBytes`: 65536. | Windows net embeds the file and ignores `mac`. The Mac app decodes the bundled file as `TransferSettings` in `apps/mac/App/TranscriptionApp.swift` for DeliaNet's `DownloadConfig`. The Python models tool does not read it. [Model downloads](../specs/models.md). |
| `shared/config/storage.json` | `heldAttempts`: 10; `heldRetryMs`: 50. | Windows store embeds the file. The Mac app decodes the bundled file as `StorageSettings` in `apps/mac/App/TranscriptionApp.swift`; DeliaNet's `DownloadConfig` takes the two values as its model-rename tries. [Storage](storage.md). |
| `shared/config/notes.json` | `myNotesSaveMs`: 1000, how long after a change the My notes editor saves; `closeSaveWaitMs`: 2000, how long a window close waits for that save. | The Windows front end imports `myNotesSaveMs` at build time (`apps/windows/ui/src/lib/my-notes.ts`); the Windows shell embeds the file for `closeSaveWaitMs`. Mac does not read it. [Note file](../specs/note.md) R12. |
| `shared/config/presence.json` | `island`: the Windows island's size in DIPs: `widthDip` 340, `heightDip` 40, `topDip` 8, `buttonWidthDip` 88, `buttonHeightDip` 28, `dotDip` 10. | The Windows shell embeds the file (`apps/windows/shell/src/island.rs`). Mac does not read it. [Recording](../specs/recording.md) R40. |
| `shared/config/shortcuts.json` | `recordStop.windows`: `Ctrl+Alt+Shift+R`, the global Record/Stop combination of a `settings.json` without one. | The Windows store embeds the file for the default (`apps/windows/crates/delia-store/src/settings.rs`). Mac does not read it. [Shortcuts](../specs/shortcuts.md) R2. |
| `shared/config/models.json` | Ten model files: names, pinned URLs, hashes, sizes, licenses, origins and redirect hosts. | Windows net embeds the manifest; speech resolves its sets through net. Python generates the model notices. The models tool defaults to it on Windows. [Model downloads](../specs/models.md). |
| `shared/config/models-mac.json` | 20 file rows with the same fields as the Windows manifest: 18 for Parakeet Ultra, including nested Core ML folder contents, and the diarizer's two, `diarizer-pyannote3-campplus/segmentation.int8.onnx` and `embedding.onnx`, the same rows as in `models.json`. | The models tool defaults to this manifest everywhere but Windows and checks downloaded size/hash. Mac `ModelManifest` reads names, sizes and SHA-256 hashes: sizes for local presence checks, and hashes for the diarizer's check before sherpa-onnx opens a file. DeliaNet's `ModelCatalog` decodes and validates supplied manifest bytes; the app gives it the bundled file for its model steps. `TranscriptionSettings` requires the selected Parakeet set and `diarizerSet` to have rows. The bench and tests supply the file; Python generates its model notices. [Model downloads](../specs/models.md). |
| `shared/config/libraries.json` | sherpa-onnx 2.0.1 (Windows) and 2.0.0 (Mac), both Apache-2.0, onnxruntime 1.28.2 (MIT), which both sherpa-onnx archives link, and FluidAudio 0.18.2 (Apache-2.0), with upstream URLs. | Python generates the library notices. This is attribution metadata, not a dependency resolver. |
| `shared/config/transcription-mac.json` | The Mac transcription settings, listed below: the selected ASR variant, the diarizer set, its print fingerprint, threads and clustering, the live, diarization, retention and measurement settings, and `diarizerAccepted`. | `TranscriptionSettings` in `apps/mac/Packages/DeliaKit/Sources/DeliaNotes/TranscriptionSettings.swift` decodes the whole file and composes the runner's `RunParameters` from it with `speech.json` and `models-mac.json`; `LiveParameters` in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/LiveRules.swift` is its `live` object. The Mac app reads the bundled file in `apps/mac/App/TranscriptionApp.swift` and composes its runs and live work from it. The sherpa diarizer's tests and hardware tests in `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests` decode its `diarization` object as `DiarizationParameters` and take `diarizerSet`, `threads` and `clusterDistance` for `SherpaDiarizationEngine`. |
| `shared/config/transcription-bench-mac.json` | The system measurements' durations, counts and limits, listed below. | `BenchSettings` in `apps/mac/Packages/DeliaKit/Sources/DeliaTranscriptionBench/VisibilityHarness.swift` decodes and validates it from the measured checkout; `transcription-energy.sh` copies it with the other settings in its tests. The app does not read it. |
| `shared/config/sherpa-diarizer-mac.json` | The sherpa-onnx release the Mac diarizer links: version 2.0.0, its publication and eligibility dates, the macOS arm64 static no-TTS archive and the C header, each with its file name in the build cache, URL, size and SHA-256, the archive's folder and its thirteen static libraries. | `apps/mac/scripts/build-sherpa-diarizer.py` builds `SherpaDiarizationC.xcframework` from it ([Build](../operations/build.md)). Not bundled for any reader; the app's bundle copies the folder whole. [Dependencies](dependencies.md). |
| `shared/config/ported.json` | Source path, origin revision and license for each ported-code attribution. | Python generates the ported-code notices. This is not runtime configuration. |
| `shared/config/gigaam-reference-requirements.txt` | Exact sherpa-onnx 1.13.8 and sherpa-onnx-core 1.13.8 versions and reference wheel SHA-256 hashes. | pip installs the isolated reference environment with `--only-binary=:all: --require-hashes`. Neither wheel is an app dependency. [Dependencies](dependencies.md), [Hardware tests](../development/hardware-tests.md). |

| `shared/config/meetings.json` | Public meeting sources, byte ranges, cut spans, source/output hashes, attribution, licence checks, download/conversion settings, and each platform's FFmpeg build, arguments and WAV hashes (`platformDecodes`). | `tools/meetings-fetch.sh` rebuilds the ignored meeting corpus and verifies every WAV/reference byte. [Hardware tests](../development/hardware-tests.md). |

The Windows Rust readers use `include_str!` and the Windows front end imports its file into the build, so a config edit needs a rebuild; `apps/windows/vite.config.ts` lets the dev server serve `shared/config`. The Mac project bundles the config directory, and the app decodes `app.json`, `setup.json` and `recording.json` for startup, the instance lease, permissions, capture and retention, and `model-steps-mac.json`, `transcription-mac.json`, `speech.json`, `models-mac.json`, `net.json` and `storage.json` for its model steps and transcription; Debug CaptureRunCheck also reads mac-capture-checks.json. It links DeliaCore, DeliaStore, DeliaAudio, DeliaSpeech, DeliaNotes and DeliaNet. Neither app reads configuration from the checkout at runtime. The separate Mac benches, tests and development tools do read the checkout.

### Mac transcription defaults

`shared/config/transcription-mac.json` holds these values. `TranscriptionSettings` decodes every key, and `parameters(speechData:manifestData:me:person:)` checks them before it composes a run: every duration finite and positive, every share within 0...1, `threads` at least 1, `variant` `ultra`, the chunk within Parakeet's 15 s window with `cut`'s two windows no longer than it, the diarizer's `quietWindowSeconds` and `cutSearchSeconds` no longer than its part, each bounded before it becomes a sample count so a huge value is refused rather than trapping, both sets in the manifest, a 64-digit hex `fingerprint`, a nonempty `activityReason` and `live` within the bounds of `LiveParameters.validate`. Any other value is `LiveRuleError.config`, and so is `diarizerAccepted` false. It is true, so the shared file composes runs; a test refuses a copy that sets it false. The diarizer tests also read `diarizerSet`, `threads`, `clusterDistance` and the whole `diarization` object.

| Key | Default | Meaning |
|---|---|---|
| `variant` | `ultra` | The Parakeet variant transcription uses; its set is the runner's engine key. |
| `diarizerSet` | `diarizer-pyannote3-campplus` | The diarizer's model set in `models-mac.json`. |
| `fingerprint` | `64f52456…28ae` (64 hex digits) | The name stored with each voice print of this diarizer, versioned for the Mac apart from Windows ([Voice prints](../specs/voice-prints.md) R4): `sherpaPrintFingerprint` derives it from the set's file hashes, the linked sherpa-onnx version and how a print is made, and `theConfiguredFingerprintIsDerivedFromItsInputs` fails when this value differs. The runner stores it with each person's print. |
| `activityReason` | `Transcribing a recording` | The fixed reason of the runner's processing activity. |
| `threads` | 4 | sherpa-onnx's CPU threads for segmentation and embedding. |
| `clusterDistance` | 0.9 | sherpa-onnx's clustering threshold, with the speaker count left open, the Windows value. |
| `live` | `intervalMs` 250, `pauseSeconds` 0.4, `minimumProgressSeconds` 0.25, `cutSearchSeconds` 0.25, `cutWindowSeconds` 0.1, `quietPeak` 0.01, `minimumInputSeconds` 0.3, `keepSeconds` 30, `maximumSeconds` 6, `blankRecoverySeconds` 0.3, `maximumLatencySeconds` 6, `minimumWindowSeconds` 4 | Live transcription, read by `liveDecision` and `runLive` ([Recording](../specs/recording.md) R34). `validate` accepts only `intervalMs` 250, `pauseSeconds` 0.3 to 0.5, `maximumSeconds` 4 to 6, `minimumWindowSeconds` from 4 up to `maximumSeconds`, `maximumLatencySeconds` 6, `minimumProgressSeconds` from 0.25 up to `pauseSeconds`, `minimumInputSeconds` 0.3, `cutSearchSeconds` at most 0.25, `cutWindowSeconds` at most `cutSearchSeconds`, `keepSeconds` 30, `blankRecoverySeconds` 0.3 and a positive `quietPeak`. |
| `diarization.partSeconds`, `minSeconds` | 1800, 2 | The longest part diarized at once, and the shortest part diarized at all ([Recording](../specs/recording.md) R33). |
| `diarization.minPrintSeconds`, `printMaxSeconds` | 1.5, 10 | The shortest turn with a print, and the most of a turn a print is taken from ([Voice prints](../specs/voice-prints.md) R1). |
| `diarization.fragmentLongestSeconds`, `fragmentTotalSeconds`, `fragmentShare` | 3, 20, 0.1 | The fragment merge ([Voice prints](../specs/voice-prints.md) R2). |
| `diarization.linkSimilarity` | 0.5 | How alike two parts' voices must be to be one person ([Voice prints](../specs/voice-prints.md) R6). |
| `diarization.quietWindowSeconds`, `cutSearchSeconds` | 0.1, 8 | Where a part is cut: the middle of the quietest window of its last seconds. |
| `diarization.segmentationBatch`, `embeddingBatch`, `clusteringThreshold`, `warmStartFa`, `warmStartFb`, `embeddingMinimum`, `segmentationStepRatio`, `reembedZeroVotes` | 8, 8, 0.15, 0.12, 0.3, 0.4, 0.1, false | FluidAudio's diarizer settings, decoded with the rest; only the rejected diagnostic FluidAudio adapter uses them. |
| `retentionBytes` | 2147483648 | The ready-audio budget of the sweep after each ready save of a run; checked to be nonnegative. The launch sweep uses `audioRetentionBytes` of `recording.json`, the same value. |
| `diarizerAccepted` | true | Whether the diarizer is accepted: every attribution gate passes, and its one person-count miss, on the boundary meeting, is an accepted limitation ([Mac](../platforms/mac.md#diarizer-qualification)). `TranscriptionSettings` composes a run only while it is true. |
| `measurement` | `captureSeconds` 3600, `scaleSeconds` 7200, `copyBytes` 65536, `liveShiftSeconds` 0.5, `liveTailSeconds` 2, `liveFeedMs` 20 | System measurements, checked to be at least 3600, 7200 and 1: the transcription bench's two-hour `scale` copies its inputs to `scaleSeconds` in `copyBytes` blocks, and `transcription-energy.sh capture` records for `captureSeconds` ([Hardware tests](../development/hardware-tests.md#mac-transcription-bench)). The live file replay ([Hardware tests](../development/hardware-tests.md)) delays the computer's sound by `liveShiftSeconds`, ends both sources with `liveTailSeconds` of silence and feeds `liveFeedMs` blocks; the first two must be above 0 and at most `live.keepSeconds`, the last 1 to 1000. |

### Mac capture check defaults

`shared/config/transcription-bench-mac.json` holds these values, declared before any measurement; `BenchSettings.validate` refuses a value outside its bounds.

| Key | Default | Meaning |
|---|---|---|
| `recordSeconds` | 3600 | One hidden-recording arm, at least an hour; the bench always records it in real time. |
| `blockSeconds` | 0.02 | The replay's block, at most 0.1 s, as capture's writer receives audio. |
| `hiddenSeconds`, `catchUpPositions` | 60; 60, 120, 180, 240, 300, 360 | How long a view stays hidden at least (over 30 s), and the six or more positions at which catch-up opens one. |
| `timeoutSeconds`, `checkMs` | 30, 10 | The longest wait for setup's ready or a first line, and how often it is checked. |
| `maximumUncertaintyWhPerHour` | 0.05 | The hidden-hour pairs' precision budget, at most 0.05 Wh per recording hour: a wider interval is inconclusive. |
| `stopAfterSeconds`, `stopLimitMs` | 0.2, 500 | Stop after Record while a live load is held, and the longest note it may leave. |
| `quietSeconds`, `quietMaximumWakeups`, `quietMaximumCpuSeconds` | 600, 30, 0.05 | The quiet observation after every job ends and its limits on the process's idle and interrupt wakeups and CPU time. |
| `scaleOpenRepeats`, `scaleOpenTargetSeconds`, `regressionAllowance` | 5, 1, 0.2 | Opens of the two-hour note (the first cold), the initial target for the first, and the largest increase over a recorded baseline accepted without a measured reason. |
| `denseLineMs`, `denseWordsPerLine`, `densePeople` | 500, 3, 8 | The dense synthetic two-hour note: a line every 500 ms, 14,400 lines of three words for eight people with prints. |
| `captureOnsetSeconds`, `captureOnsetToleranceSeconds` | 1, 0.5 | When the reference starts playing after Record, and how far before it a live word may start. |
| `referenceMatchSeconds` | 1 | How far from a reference word's start a publication of the same normalized text may start to match it. |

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

`tools/delialib/config.py` checks identity only. It does not compare OS floors, app versions, colours, timings or dependency pins. `tools/delialib/notice.py` checks attribution field names and types in both model manifests and rejects invalid model paths, duplicate names and destination/staging aliases after Unicode NFC normalization and case folding. It does not verify remote bytes; the downloaders check size/hash when fetching. Rust tests check the Windows manifest and embedded runtime configuration; Swift tests cover Mac decoding, variant selection, presence checks and DeliaNet's row validation of the Mac manifest.

Some values live outside shared config: the 16 kHz audio rate, Windows window dimensions and dev-server port, and each app's build version. Their definitions are in `apps/windows/crates/delia-audio/src/lib.rs`, `apps/windows/shell/tauri.conf.json`, `apps/windows/vite.config.ts`, `apps/windows/Cargo.toml`, `apps/windows/package.json` and `apps/mac/project.yml`. The config check does not enforce the repository's rule against hardcoded limits and timings.
