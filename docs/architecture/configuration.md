# Shared configuration

The files in `shared/config/`, their readers in `apps/windows`, `apps/mac/App`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench`, `apps/mac/scripts/speech-energy.sh`, `tools/delialib` and `tools/gigaam-meetings.py` and `tools/meetings-fetch.sh`, and their defaults.

## Files and readers

| File | Contents | Readers and reference |
|---|---|---|
| `shared/config/app.json` | `identifier`: `cloud.lazarev.delia`; `displayName`: `Delia`; `repo`: `lazarevtill/delia`. | Windows data-folder lookup embeds the identifier. Mac reads it from the bundle. The models tool, Mac speech hardware tests and energy script read the identifier for their default model folder. The Python config check compares Windows identity/name and Mac bundle identity. No app consumes `repo`. |
| `shared/config/setup.json` | Parallel steps, free-space minimum, OS floors and progress interval. | Windows shell embeds all fields. Mac setup reads `maxParallel`, `minFreeDiskBytes` and `minVersions.macos`; it does not use `progressIntervalMs`. [Guided setup](../specs/setup.md). |
| `shared/config/recording.json` | Capture, recovery, WAV alignment, retention and live transcript settings. | Windows audio embeds the file; notes reads audio's accessors. [Recording](../specs/recording.md) lists every default. |
| `shared/config/speech.json` | Threads, chunking, Windows and Mac engine sets, token timing, Auto routing, transcript, diarizer and energy settings. | Windows speech embeds the file; setup and notes use its accessors. The Windows speech bench embeds it too, for the warm-up length and the thread count it records. Mac `SpeechConfig` decodes the speech subset from supplied bytes; tests and the bench read the checkout. The energy script reads `energy`; the GigaAM reference runner validates the file hash and uses exported settings. [Speech](../specs/speech.md) and [Voice prints](../specs/voice-prints.md) list every default. |
| `shared/config/net.json` | HTTP timeouts, redirects and User-Agent. | Windows net embeds the file. The Python models tool does not read it. [Model downloads](../specs/models.md). |
| `shared/config/storage.json` | `heldAttempts`: 10; `heldRetryMs`: 50. | Windows store embeds the file. Mac does not read it. [Storage](storage.md). |
| `shared/config/notes.json` | `myNotesSaveMs`: 1000, how long after a change the My notes editor saves; `closeSaveWaitMs`: 2000, how long a window close waits for that save. | The Windows front end imports `myNotesSaveMs` at build time (`apps/windows/ui/src/lib/my-notes.ts`); the Windows shell embeds the file for `closeSaveWaitMs`. Mac does not read it. [Note file](../specs/note.md) R12. |
| `shared/config/models.json` | Ten model files: names, pinned URLs, hashes, sizes, licenses, origins and redirect hosts. | Windows net embeds the manifest; speech resolves its sets through net. Python generates the model notices. [Model downloads](../specs/models.md). |
| `shared/config/models-mac.json` | 18 file rows for Parakeet Ultra, including nested Core ML folder contents, with the same fields as the Windows manifest. | The models tool defaults to this manifest and checks downloaded size/hash. Mac `ModelManifest` reads names and sizes for local presence checks. The bench and tests supply the file; Python generates its model notices. No Mac app downloader reads it. [Model downloads](../specs/models.md). |
| `shared/config/libraries.json` | sherpa-onnx 2.0.1 (Apache-2.0), onnxruntime 1.28.2 (MIT) and FluidAudio 0.18.2 (Apache-2.0), with upstream URLs. | Python generates the library notices. This is attribution metadata, not a dependency resolver. |
| `shared/config/ported.json` | Source path, origin revision and license for each ported-code attribution. | Python generates the ported-code notices. This is not runtime configuration. |
| `shared/config/gigaam-reference-requirements.txt` | Exact sherpa-onnx 1.13.8 and sherpa-onnx-core 1.13.8 versions and reference wheel SHA-256 hashes. | pip installs the isolated reference environment with `--only-binary=:all: --require-hashes`. Neither wheel is an app dependency. [Dependencies](dependencies.md), [Hardware tests](../development/hardware-tests.md). |

| `shared/config/meetings.json` | Public meeting sources, byte ranges, cut spans, source/output hashes, attribution, licence checks, download/conversion settings, and each platform's FFmpeg build, arguments and WAV hashes (`platformDecodes`). | `tools/meetings-fetch.sh` rebuilds the ignored meeting corpus and verifies every WAV/reference byte. [Hardware tests](../development/hardware-tests.md). |

The Windows Rust readers use `include_str!` and the Windows front end imports its file into the build, so a config edit needs a rebuild; `apps/windows/vite.config.ts` lets the dev server serve `shared/config`. The Mac project bundles the config directory, but the app decodes only `app.json` and `setup.json`; it links DeliaCore and DeliaStore, not DeliaSpeech. Neither app reads configuration from the checkout at runtime. The separate Mac bench, tests and development tools do read the checkout.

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

Windows stores `{"version": 1, "meetingLanguage": "auto", "launchAtLoginRegistered": false}` in `settings.json` in its data folder. The other language value is `ru`. `launchAtLoginRegistered` becomes `true` once launch at login was registered ([Guided setup](../specs/setup.md) R18); a file without it reads as `false`. The defaults are defined in `apps/windows/crates/delia-store/src/settings.rs`, not in shared config. [Recording](../specs/recording.md) R28 describes loading and saving. Mac has no stored user setting beyond setup state.

## Validation boundaries

`tools/delialib/config.py` checks identity only. It does not compare OS floors, app versions, colours, timings or dependency pins. `tools/delialib/notice.py` checks attribution field names and types in both model manifests and rejects invalid model paths, duplicate names and destination/staging aliases after Unicode NFC normalization and case folding. It does not verify remote bytes; the downloaders check size/hash when fetching. Rust tests check the Windows manifest and embedded runtime configuration; Swift tests cover Mac decoding, variant selection and presence checks.

Some values live outside shared config: the 16 kHz audio rate, Windows window dimensions and dev-server port, and each app's build version. Their definitions are in `apps/windows/crates/delia-audio/src/lib.rs`, `apps/windows/shell/tauri.conf.json`, `apps/windows/vite.config.ts`, `apps/windows/Cargo.toml`, `apps/windows/package.json` and `apps/mac/project.yml`. The config check does not enforce the repository's rule against hardcoded limits and timings.
