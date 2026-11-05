# Shared configuration

The files in `shared/config/`, their readers in `apps/windows`, `apps/mac/App` and `tools/delialib`, and their defaults.

## Files and readers

| File | Contents | Readers and reference |
|---|---|---|
| `shared/config/app.json` | `identifier`: `cloud.lazarev.delia`; `displayName`: `Delia`; `repo`: `lazarevtill/delia`. | Windows data-folder lookup embeds the identifier. Mac reads it from the bundle. The Python config check compares Windows identity/name and Mac bundle identity. No app consumes `repo`. |
| `shared/config/setup.json` | Parallel steps, free-space minimum, OS floors and progress interval. | Windows shell embeds all fields. Mac setup reads `maxParallel`, `minFreeDiskBytes` and `minVersions.macos`; it does not use `progressIntervalMs`. [Guided setup](../specs/setup.md). |
| `shared/config/recording.json` | Capture, recovery, WAV alignment, retention and live transcript settings. | Windows audio embeds the file; notes reads audio's accessors. [Recording](../specs/recording.md) lists every default. |
| `shared/config/speech.json` | Threads, chunking, engine sets, Auto routing, transcript and diarizer settings. | Windows speech embeds the file. Setup and notes use its accessors. [Speech](../specs/speech.md) and [Voice prints](../specs/voice-prints.md) list every default. |
| `shared/config/net.json` | HTTP timeouts, redirects and User-Agent. | Windows net embeds the file. [Model downloads](../specs/models.md). |
| `shared/config/storage.json` | `heldAttempts`: 10; `heldRetryMs`: 50. | Windows store embeds the file. Mac does not read it. [Storage](storage.md). |
| `shared/config/models.json` | Ten model files: names, pinned URLs, hashes, sizes, licenses, origins and redirect hosts. | Windows net embeds the manifest; speech resolves its sets through net. Python generates the model notices. [Model downloads](../specs/models.md). |
| `shared/config/libraries.json` | sherpa-onnx 2.0.1 (Apache-2.0) and onnxruntime 1.28.2 (MIT), with upstream URLs. | Python generates the static-library notices. This is attribution metadata, not a dependency resolver. |
| `shared/config/ported.json` | Source path, origin revision and license for each ported-code attribution. | Python generates the ported-code notices. This is not runtime configuration. |

The Windows readers use `include_str!`, so a config edit needs a rebuild. The Mac project bundles the config directory, but the app decodes only `app.json` and `setup.json`. Neither app reads configuration from the checkout at runtime.

## Stored user settings

Windows stores `{"version": 1, "meetingLanguage": "auto"}` in `settings.json` in its data folder. The other language value is `ru`. The default is defined in `apps/windows/crates/delia-store/src/settings.rs`, not in shared config. [Recording](../specs/recording.md) R28 describes loading and saving. Mac has no stored user setting beyond setup state.

## Validation boundaries

`tools/delialib/config.py` checks identity only. It does not compare OS floors, app versions, colours, timings or dependency pins. `tools/delialib/notice.py` checks attribution field names and types. Rust tests check the model manifest and parse the embedded runtime configuration.

Some values live outside shared config: the 16 kHz audio rate, the 0.25 s last-word tail, Windows window dimensions and dev-server port, and each app's build version. Their definitions are in `apps/windows/crates/delia-audio/src/lib.rs`, `apps/windows/crates/delia-speech/src/words.rs`, `apps/windows/shell/tauri.conf.json`, `apps/windows/vite.config.ts`, `apps/windows/Cargo.toml`, `apps/windows/package.json` and `apps/mac/project.yml`. The config check does not enforce the repository's rule against hardcoded limits and timings.
