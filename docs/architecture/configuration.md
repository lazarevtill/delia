# Shared configuration

The files in `shared/config/`, their readers and decoding contracts in `apps/windows`, `apps/mac/App` (including PermissionController, RecordingController and CaptureRunCheck), `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit/Sources/DeliaAudio`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech`, `apps/mac/Packages/DeliaKit/Sources/DeliaNet`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench`, `apps/mac/Packages/DeliaKit/Tests/DeliaCaptureHardwareTests`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests`, `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteScaleTests.swift`, `apps/mac/scripts/speech-energy.sh`, `apps/mac/scripts/instance-check.py`, `apps/mac/scripts/build-sherpa-diarizer.py`, `tools/delialib` and `tools/gigaam-meetings.py` and `tools/meetings-fetch.sh`, and their defaults.

## Files and readers

| File | Contents | Readers and reference |
|---|---|---|
| `shared/config/app.json` | `identifier`: `cloud.lazarev.delia`; `displayName`: `Delia`; `repo`: `lazarevtill/delia`. | Windows data-folder lookup embeds the identifier. Mac reads it from the bundle. The models tool, Mac speech hardware tests and energy script read the identifier for their default model folder. The Python config check compares Windows identity/name and Mac bundle identity. No app consumes `repo`. |
| `shared/config/setup.json` | Parallel steps, free-space minimum, OS floors and progress interval. | Windows shell embeds all fields. Mac setup reads `maxParallel`, `minFreeDiskBytes` and `minVersions.macos`; it does not use `progressIntervalMs`. [Guided setup](../specs/setup.md). |
| `shared/config/recording.json` | Capture, recovery, WAV alignment, retention and live transcript settings, plus Mac capture configuration contracts. | Windows audio embeds the file; notes reads audio's accessors. Mac `CaptureConfig` in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift` decodes its subset from supplied bytes and exposes explicit numeric validation. The Mac app decodes and validates the bundled file before acquiring its instance lease; `SingleInstance.swift` uses `mac.instanceWaitMs` and `mac.instanceRetryMs`. `TimelineFile` in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/WavWriter.swift` consumes `alignToleranceMs` and `live.keepSeconds` to align WAV writes and bound `LiveTail` from `CaptureBuffers.swift`. `CaptureClock.position` accepts a supplied maximum latency; `PacketRing` accepts explicit capacities and mappings. `HALDevice` consumes `writerQueue` (256 slots), `mac.ringFrames` (4096) and `mac.ringChannels` (8); `CaptureWriter` consumes `mac.writerPollMs` (10 ms), `maxCaptureLatencyMs` and `maxWarningsPerSource`. `CaptureSession` uses `deviceAnswerMs`, `reopenAfterMs`, `monitorIntervalMs` and `mac.activityReason`. Windows polls devices at `monitorIntervalMs`; Mac uses Core Audio listeners and the interval reports status/levels only. Mac retry delay begins after the previous attempt completes. The Mac capture module does not consume `loopbackIdleMs` or live decoding keys; only `live.keepSeconds` bounds its live tail. The app passes this bundled configuration to PermissionController and CaptureSession. PermissionProbe uses deviceAnswerMs, probeSeconds and mac.writerPollMs; PermissionController uses mac.microphoneSettings and mac.systemAudioSettings. AppRuntime uses mac.headerLimitBytes for NoteStore, and RecordingController uses audioRetentionBytes for launch retention. [Recording](../specs/recording.md) lists every default. |
| `shared/config/mac-capture-checks.json` | Mac capture check defaults, listed below. | `apps/mac/scripts/instance-check.py` reads `timeoutSeconds` and `pollMs` for isolated process and window checks. `apps/mac/App/CaptureRunCheck.swift` reads the bundled stopAfterSeconds, stopLimitMs, timeoutSeconds and pollMs, and decodes pauseSeconds without using it. `CaptureHardwareTests.swift` consumes the capture timing, tone, reference and WER values; `NoteScaleTests.swift` consumes the scale values; the quiet-power commands in the hardware catalog consume quietSamples and quietIntervalMs. |
| `shared/config/speech.json` | Threads, chunking, Windows and Mac engine sets, token timing, Auto routing, transcript, diarizer and energy settings. | Windows speech embeds the file; setup and notes use its accessors. The Windows speech bench embeds it too, for the warm-up length and the thread count it records. Mac `SpeechConfig` decodes the speech subset from supplied bytes; tests and the bench read the checkout. The energy script reads `energy`; the GigaAM reference runner validates the file hash and uses exported settings. [Speech](../specs/speech.md) and [Voice prints](../specs/voice-prints.md) list every default. |
| `shared/config/net.json` | HTTP timeouts, redirects and User-Agent, and `mac.writeBufferBytes`: 65536. | Windows net embeds the file and ignores `mac`. No Mac code reads it; DeliaNet's `DownloadConfig` takes its values. The Python models tool does not read it. [Model downloads](../specs/models.md). |
| `shared/config/storage.json` | `heldAttempts`: 10; `heldRetryMs`: 50. | Windows store embeds the file. No Mac code reads it; DeliaNet's `DownloadConfig` takes the two values as its model-rename tries. [Storage](storage.md). |
| `shared/config/notes.json` | `myNotesSaveMs`: 1000, how long after a change the My notes editor saves; `closeSaveWaitMs`: 2000, how long a window close waits for that save. | The Windows front end imports `myNotesSaveMs` at build time (`apps/windows/ui/src/lib/my-notes.ts`); the Windows shell embeds the file for `closeSaveWaitMs`. Mac does not read it. [Note file](../specs/note.md) R12. |
| `shared/config/presence.json` | `waveFps`: 30, `levelIntervalMs`: 100, `blinkMinMs`: 5000, `blinkMaxMs`: 8000, `blinkMs`: 120 (how long a blink keeps the eyes closed), `readySpinMs`: 700, `readyCheckMs`: 850, `readyHideMs`: 4000, `mascotPoints`: 24: the Mac island and mascot timings and the mascot's size. | Mac `PresenceConfig` in `apps/mac/App/Presence.swift` declares the fields and their validation, which also requires `levelIntervalMs` ≥ 1000 / `waveFps`, so the level is never read faster than the wave may redraw. `AppRuntime` decodes and validates the file at startup through `MascotResources.load`; a failure is `check-configuration`. `MascotView` and `MascotMotion` in `apps/mac/App/Mascot/` take a `PresenceConfig` and use `waveFps`, `blinkMinMs`, `blinkMaxMs`, `blinkMs`, `readySpinMs` and `readyCheckMs` ([Mascot motion](../brand/motion.md)). Windows does not read it. |
| `shared/config/shortcuts.json` | `mac.recordStop`: the default global Record/Stop shortcut, as `keyCode` 15 (R on ANSI and ISO layouts), the modifier names `command` and `shift`, and `key` `R`, the key Settings shows. | The Mac project bundles it with the config directory; no code reads it. Its object has the fields of `Shortcut` in `apps/mac/App/HotKey.swift`. Windows does not read it. |
| `shared/config/models.json` | Ten model files: names, pinned URLs, hashes, sizes, licenses, origins and redirect hosts. | Windows net embeds the manifest; speech resolves its sets through net. Python generates the model notices. [Model downloads](../specs/models.md). |
| `shared/config/models-mac.json` | 20 file rows with the same fields as the Windows manifest: 18 for Parakeet Ultra, including nested Core ML folder contents, and the diarizer's two, `diarizer-pyannote3-campplus/segmentation.int8.onnx` and `embedding.onnx`, the same rows as in `models.json`. | The models tool defaults to this manifest and checks downloaded size/hash. Mac `ModelManifest` reads names, sizes and SHA-256 hashes: sizes for local presence checks, and hashes for the diarizer's check before sherpa-onnx opens a file. DeliaNet's `ModelCatalog` decodes and validates supplied manifest bytes; the app does not use it. The bench and tests supply the file; Python generates its model notices. [Model downloads](../specs/models.md). |
| `shared/config/libraries.json` | sherpa-onnx 2.0.1 (Windows) and 1.13.8 (Mac), both Apache-2.0, onnxruntime 1.28.2 (MIT), which both sherpa-onnx archives link, and FluidAudio 0.18.2 (Apache-2.0), with upstream URLs. | Python generates the library notices. This is attribution metadata, not a dependency resolver. |
| `shared/config/transcription-mac.json` | The Mac transcription settings, listed below: the selected ASR variant, the diarizer set, its print fingerprint, threads and clustering, the live, diarization, retention and measurement settings, and `diarizerAccepted`. | Only tests read it today: the sherpa diarizer's tests and hardware tests in `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests` decode its `diarization` object as `DiarizationParameters` and take `diarizerSet`, `threads` and `clusterDistance` for `SherpaDiarizationEngine`. No app or runner code reads it. |
| `shared/config/sherpa-diarizer-mac.json` | The sherpa-onnx release the Mac diarizer links: version 1.13.8, its publication and eligibility dates, the macOS arm64 static no-TTS archive and the C header, each with URL, size and SHA-256, the archive's folder and its twelve static libraries. | `apps/mac/scripts/build-sherpa-diarizer.py` builds `SherpaDiarizationC.xcframework` from it ([Build](../operations/build.md)). Not bundled for any reader; the app's bundle copies the folder whole. [Dependencies](dependencies.md). |
| `shared/config/ported.json` | Source path, origin revision and license for each ported-code attribution. | Python generates the ported-code notices. This is not runtime configuration. |
| `shared/config/gigaam-reference-requirements.txt` | Exact sherpa-onnx 1.13.8 and sherpa-onnx-core 1.13.8 versions and reference wheel SHA-256 hashes. | pip installs the isolated reference environment with `--only-binary=:all: --require-hashes`. Neither wheel is an app dependency. [Dependencies](dependencies.md), [Hardware tests](../development/hardware-tests.md). |

| `shared/config/meetings.json` | Public meeting sources, byte ranges, cut spans, source/output hashes, attribution, licence checks, download/conversion settings, and each platform's FFmpeg build, arguments and WAV hashes (`platformDecodes`). | `tools/meetings-fetch.sh` rebuilds the ignored meeting corpus and verifies every WAV/reference byte. [Hardware tests](../development/hardware-tests.md). |

The Windows Rust readers use `include_str!` and the Windows front end imports its file into the build, so a config edit needs a rebuild; `apps/windows/vite.config.ts` lets the dev server serve `shared/config`. The Mac project bundles the config directory, and the app decodes `app.json`, `setup.json` and `recording.json` for startup, the instance lease, permissions, capture and retention, and `presence.json` for the mascot; Debug CaptureRunCheck also reads mac-capture-checks.json. It links DeliaCore, DeliaStore and DeliaAudio, with no DeliaSpeech dependency. Neither app reads configuration from the checkout at runtime. The separate Mac bench, tests and development tools do read the checkout.

### Mac transcription defaults

`shared/config/transcription-mac.json` holds these values. The diarizer tests read `diarizerSet`, `threads`, `clusterDistance` and the whole `diarization` object; every other key is not read by any code yet.

| Key | Default | Meaning |
|---|---|---|
| `variant` | `ultra` | The Parakeet variant transcription uses. Not read yet. |
| `diarizerSet` | `diarizer-pyannote3-campplus` | The diarizer's model set in `models-mac.json`. |
| `fingerprint` | `dd9fe6d2…51f3` (64 hex digits) | The name stored with each voice print of this diarizer, versioned for the Mac apart from Windows ([Voice prints](../specs/voice-prints.md) R4). Not read yet. |
| `activityReason` | `Transcribing a recording` | The reason of the processing activity. Not read yet. |
| `threads` | 4 | sherpa-onnx's CPU threads for segmentation and embedding. |
| `clusterDistance` | 0.9 | sherpa-onnx's clustering threshold, with the speaker count left open, the Windows value. |
| `live` | `intervalMs` 250, `pauseSeconds` 0.4, `minimumProgressSeconds` 0.25, `cutSearchSeconds` 0.25, `cutWindowSeconds` 0.1, `quietPeak` 0.01, `minimumInputSeconds` 0.3, `keepSeconds` 30, `maximumSeconds` 6, `blankRecoverySeconds` 0.3, `maximumLatencySeconds` 6, `minimumWindowSeconds` 4 | Live transcription. Not read yet. |
| `diarization.partSeconds`, `minSeconds` | 1800, 2 | The longest part diarized at once, and the shortest part diarized at all ([Recording](../specs/recording.md) R33). |
| `diarization.minPrintSeconds`, `printMaxSeconds` | 1.5, 10 | The shortest turn with a print, and the most of a turn a print is taken from ([Voice prints](../specs/voice-prints.md) R1). |
| `diarization.fragmentLongestSeconds`, `fragmentTotalSeconds`, `fragmentShare` | 3, 20, 0.1 | The fragment merge ([Voice prints](../specs/voice-prints.md) R2). |
| `diarization.linkSimilarity` | 0.5 | How alike two parts' voices must be to be one person ([Voice prints](../specs/voice-prints.md) R6). |
| `diarization.quietWindowSeconds`, `cutSearchSeconds` | 0.1, 8 | Where a part is cut: the middle of the quietest window of its last seconds. |
| `diarization.segmentationBatch`, `embeddingBatch`, `clusteringThreshold`, `warmStartFa`, `warmStartFb`, `embeddingMinimum`, `segmentationStepRatio`, `reembedZeroVotes` | 8, 8, 0.15, 0.12, 0.3, 0.4, 0.1, false | FluidAudio's diarizer settings, decoded with the rest; only the rejected diagnostic FluidAudio adapter uses them. |
| `retentionBytes` | 2147483648 | The ready-audio budget. Not read yet. |
| `diarizerAccepted` | false | Whether the diarizer passed its acceptance gates ([Mac](../platforms/mac.md#diarizer-qualification)). Not read yet. |
| `measurement` | `captureSeconds` 3600, `scaleSeconds` 7200, `copyBytes` 65536 | System measurements. Not read yet. |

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

## Mac speech and energy settings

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

The energy parser integrates the actual elapsed times printed by powermetrics, not the configured sample interval. [Hardware tests](../development/hardware-tests.md) describes capture and validation.

## Stored user settings

Windows stores `{"version": 1, "meetingLanguage": "auto", "launchAtLoginRegistered": false}` in `settings.json` in its data folder. The other language value is `ru`. `launchAtLoginRegistered` becomes `true` once launch at login was registered ([Guided setup](../specs/setup.md) R18); a file without it reads as `false`. The defaults are defined in `apps/windows/crates/delia-store/src/settings.rs`, not in shared config. [Recording](../specs/recording.md) R28 describes loading and saving.

On the Mac, `AppSettings` in `apps/mac/App/AppSettings.swift` reads and writes `{"version": 1, "launchAtLoginRegistered": false}` in `settings.json` in the data folder, with `recordShortcut`, an object with the fields of `Shortcut` (`keyCode`, `modifiers`, `key`), once one is saved; the defaults are `MacSettings` in the same file. A missing file is the defaults. A file that does not decode, or holds another `version`, is renamed to `settings.json.bad`, replacing an earlier file, and the defaults apply. A file that cannot be read, or one that does not decode and cannot be renamed, for example because `settings.json.bad` is a folder, is left where it is; the defaults apply and every save is refused until the next launch, so the file is never overwritten. A change is written whole, through `writeAtomic` ([Storage](storage.md)), before it is taken, so one that cannot be saved leaves the setting as it was. `LaunchAtLogin` in `apps/mac/App/LaunchAtLogin.swift` sets `launchAtLoginRegistered` to `true` before its one registration, when it finds the app already registered or awaiting approval, and before a change of its switch ([Guided setup](../specs/setup.md) R18, R19). The app creates no `AppSettings`, so the Mac app stores no user setting beyond setup state.

## Validation boundaries

`tools/delialib/config.py` checks identity only. It does not compare OS floors, app versions, colours, timings or dependency pins. `tools/delialib/notice.py` checks attribution field names and types in both model manifests and rejects invalid model paths, duplicate names and destination/staging aliases after Unicode NFC normalization and case folding. It does not verify remote bytes; the downloaders check size/hash when fetching. Rust tests check the Windows manifest and embedded runtime configuration; Swift tests cover Mac decoding, variant selection, presence checks and DeliaNet's row validation of the Mac manifest.

Some values live outside shared config: the 16 kHz audio rate, Windows window dimensions and dev-server port, and each app's build version. Their definitions are in `apps/windows/crates/delia-audio/src/lib.rs`, `apps/windows/shell/tauri.conf.json`, `apps/windows/vite.config.ts`, `apps/windows/Cargo.toml`, `apps/windows/package.json` and `apps/mac/project.yml`. The config check does not enforce the repository's rule against hardcoded limits and timings.
