# Dependencies

The direct dependencies, toolchain settings and selected transitive dependencies in `apps/windows/Cargo.toml`, `apps/windows/crates`, `apps/windows/shell/Cargo.toml`, `apps/windows/package.json`, `apps/windows/Cargo.lock`, `apps/windows/package-lock.json`, `apps/mac/Packages`, `apps/mac/project.yml`, `apps/mac/scripts/check-all.sh`, `apps/mac/scripts/build-sherpa-diarizer.py`, `apps/mac/Packages/DeliaKit/Package.resolved`, `shared/config/libraries.json`, `shared/config/sherpa-diarizer-mac.json`, `shared/config/gigaam-reference-requirements.txt`, `shared/config/meetings.json`, `tools/meetings-fetch.sh` and `.github/workflows/`.

Never adopt a package version published less than 14 days ago, or a replacement package from an unknown single maintainer to fix an advisory; the repository rule is to choose the latest stable release at least 14 days old and pin it exactly. The table describes the versions actually selected. FluidAudio 0.18.2 is an owner-authorized exception to the 14-day minimum: it is pinned to its exact upstream version and commit; the accuracy and energy evidence is in [Mac](../platforms/mac.md).

The direct Cargo and npm versions below agree with their manifests and lockfiles. The date column records the upstream checks already attached to these pins; lockfiles do not establish release dates or prove that a pin is still the newest eligible release. A local inventory comparison is not a fresh upstream release check.

| Name | Selected version | Why | Recorded upstream check |
|---|---|---|---|
| Rust toolchain | 1.99.1 | Builds and tests the Windows crates and the shell. Pinned in `apps/windows/rust-toolchain.toml`. | 2026-11-04 |
| Node.js | 26.13.0 | Runs the front-end build, its tests and the Tauri CLI. Pinned in `apps/windows/.nvmrc`. | 2026-11-03 |
| serde | =1.0.229 | Dependency of `delia-audio`: derives the reading of `shared/config/recording.json`. Dependency of `delia-net`: derives the reading of `shared/config/models.json` and `shared/config/net.json`. Dependency of `delia-speech`: derives the reading of `shared/config/speech.json`. Dependency of `delia-store`: derives the reading and writing of the note file `note.json`. Dependency of the shell: serializes the setup steps, the notes, the recorder's status and the events it sends to the window, and reads `shared/config/setup.json` and `shared/config/notes.json`. Dev-dependency of `delia-core`: derives the types its fixture test reads the shared JSON fixtures into. | 2026-11-03 |
| serde_json | =1.0.154 | Dependency of `delia-audio`: parses `shared/config/recording.json`. Dependency of `delia-net`: parses `shared/config/models.json` and `shared/config/net.json`. Dependency of `delia-speech`: parses `shared/config/speech.json`. Dependency of `delia-store`: reads the identifier in `shared/config/app.json` and the retry timings in `shared/config/storage.json`, reads and writes `setup-state.json`, and reads and writes the note file `note.json` in its canonical form. Dependency of the shell: parses `shared/config/setup.json` and `shared/config/notes.json`, sends the note file to the window as JSON and names the shell's language to the page. Dev-dependency of `delia-core`: parses the shared JSON fixtures in its fixture test. | 2026-11-03 |
| ureq | =3.5.1 | Dependency of `delia-net`: the one HTTP client, blocking, with its own redirects turned off so `delia-net` checks each hop, https only, a host-lookup, a connect and a per-read timeout. Default features are off; the feature `rustls` gives TLS through rustls and ring, so no OpenSSL is linked, `platform-verifier` checks certificates against the Windows certificate store through rustls-platform-verifier 0.7.1, and `win-system-proxy` reads the static Windows proxy setting through winreg 0.56.0. | 2026-11-03 |
| sha2 | =0.11.1 | Dependency of `delia-net`: the sha256 of each downloaded model file. | 2026-11-03 |
| cpal | =0.18.2 | Dependency of `delia-audio`: opens the microphone and, through WASAPI loopback, the playback device as inputs, in the device's own format. No features: on Windows that is the WASAPI host. Dev-dependency of `delia-notes`: its loopback hardware test plays the English reference on the default playback device. | 2026-11-03 |
| windows | =0.62.2 | Dependency of `delia-audio`: `IMMDeviceEnumerator::GetDefaultAudioEndpoint` with the `eCommunications` role, the default communications devices that cpal does not expose, with the features `Win32_Media_Audio` and `Win32_System_Com`. The same release cpal 0.18.2 uses, so it is compiled once. Dependency of the shell: the Windows Save As dialog (`IFileSaveDialog`) that exports a note, with the features `Win32_Foundation`, `Win32_System_Com`, `Win32_UI_Shell` and `Win32_UI_Shell_Common`. | 2026-11-03 |
| sherpa-onnx | =2.0.1 | Dependency of `delia-speech`: runs Parakeet and GigaAM, each as a `nemo_transducer`, on the CPU through the sherpa-onnx C API. Default features are off; the feature `static` links sherpa-onnx and onnxruntime into the binary, so no DLL ships with them. Its `sherpa-onnx-sys` build script unpacks the static archive below from `SHERPA_ONNX_ARCHIVE_DIR`; its build-time crates `tar`, `bzip2`, `zip` and `ureq` 2 are in `apps/windows/Cargo.lock` for that, and `ureq` 2 downloads only when the variable is not set. Its `serde` and `serde_json` resolve to the pins above. | 2026-11-03 |
| sherpa-onnx static archive | v2.0.1 | The prebuilt static libraries sherpa-onnx 2.0.1 links on Windows x64: `sherpa-onnx-v2.0.1-win-x64-static-MT-Release-lib.tar.bz2` from the k2-fsa GitHub release, 122,863,596 bytes, sha256 `23e7b986b197eda0bbc47ff3d7d5c87afd6ef2b9077214ba26b0f1ec52ef0e66`. `.github/workflows/windows.yml` downloads it and checks the sha256; on the dev PC, [Build](../operations/build.md) says how. Built against the static C runtime (`/MT`). | 2026-11-03 |
| onnxruntime | 1.28.2 (attribution manifest) | The inference runtime linked by the sherpa-onnx static archive, recorded in `shared/config/libraries.json` and `NOTICE.md`. It is not a separate Cargo or npm dependency; the archive hash pins its delivered bytes. | Not separately recorded |
| windows-sys | =0.61.2 | Dependency of `delia-store`: `GetDiskFreeSpaceExW`, the free space on the data folder's volume. Dependency of the shell: `GetUserDefaultUILanguage` for the strings, `RtlGetVersion` for the `os-version` step, `GetLocalTime` for a new note's local start time, `RegGetValueW` for the taskbar theme, `RegGetValueW`, `RegSetKeyValueW` and `RegDeleteKeyValueW` for launch at login, `ShellExecuteW` to open Windows Settings > Apps > Startup, `MessageBoxW` for the data-folder error and `SetStdHandle` for `delia.log`, with the features `Win32_Globalization`, `Wdk_System_SystemServices`, `Win32_System_Console`, `Win32_System_SystemInformation`, `Win32_System_Registry`, `Win32_UI_Shell` and `Win32_UI_WindowsAndMessaging`. Dev-dependency of `delia-speech`: `GetProcessTimes` and `K32GetProcessMemoryInfo`, the speech bench's process CPU time and memory, with the features `Win32_Foundation`, `Win32_System_ProcessStatus` and `Win32_System_Threading`. 0.61.2 was still the newest release on crates.io on 2026-11-06. | 2026-11-06 |
| tauri | =2.12.5 | The shell: the main window and its webview, the commands and events, and the tray icon (feature `tray-icon`), whose PNG art it decodes (feature `image-png`). Its minor version matches `@tauri-apps/api` and `@tauri-apps/cli`. | 2026-11-04 |
| tauri-build | =2.7.4 | Build dependency of the shell: reads `tauri.conf.json` and the capabilities and puts the app icon into `delia.exe`. Used by the shell with tauri 2.12.5. | 2026-11-04 |
| tauri-plugin-single-instance | =2.5.5 | The shell: a second launch shows the running Delia's window instead of starting another copy. | 2026-11-04 |
| @tauri-apps/api | 2.12.4 | The front end calls the setup, notes and settings commands and listens for the `setup-changed`, `notes-changed`, `notes-progress` and `recorder-status` events. | 2026-11-04 |
| @tauri-apps/cli | 2.12.4 | `npm run tauri`: builds and runs the app with its front end. | 2026-11-04 |
| svelte | 5.57.3 | The front-end framework. | 2026-11-04 |
| @sveltejs/vite-plugin-svelte | 7.3.1 | Compiles the Svelte components in the Vite build. Its `deepmerge` dependency is overridden with the vendored patch below. | 2026-11-04 |
| deepmerge | Vendored 4.3.1 with the prototype-poisoning patch | `apps/windows/package.json` overrides the Svelte plugin's dependency with `apps/windows/vendor/deepmerge`. The retained provenance records the original tarball integrity; its MIT license and package manifest are retained. The local patch for [GHSA-gcqx-w48m-w2h4](https://github.com/advisories/GHSA-gcqx-w48m-w2h4) rejects `__proto__`, `constructor` and `prototype` in both merge loops, defines own data properties and fails closed on throwing property checks, without adopting a new fork. [Patch and provenance](../../apps/windows/vendor/deepmerge/PATCH.md). `apps/windows/scripts/deepmerge.test.mjs` covers the bypasses, both bundles, array replacement, callbacks and the plugin's use of the vendored copy. | 2026-11-04 |
| vite | 8.3.5 | Builds the front end and serves it while developing. | 2026-11-04 |
| svelte-check | 4.7.8 | Type-checks the front end and its tests. | 2026-11-03 |
| typescript | 6.0.3 | The type checker that svelte-check runs. The lockfile records svelte-check's peer range as TypeScript 5 or 6. | 2026-11-03 |
| @types/node | 26.6.6 | Types for `node:test` and `node:assert` in the front-end tests, matching Node 26. | 2026-11-03 |
| actions/checkout | v7.0.1 | Checks the repository out in every workflow. Pinned by commit SHA in `.github/workflows/shared.yml` and `.github/workflows/windows.yml`. | 2026-11-03 |
| actions/setup-node | v7.1.0 | Installs the Node version of `apps/windows/.nvmrc` in `.github/workflows/windows.yml`. Pinned by commit SHA. | 2026-11-03 |
| actions/setup-python | v7.1.0 | Installs Python for `tools/delia.py` and its tests in `.github/workflows/shared.yml`. Pinned by commit SHA. | 2026-11-03 |
| Swatinem/rust-cache | v2.9.3 | Keeps the Rust build of `apps/windows` between runs of `.github/workflows/windows.yml`, under a key that changes each month. Pinned by commit SHA. | 2026-11-03 |
| Python (CI) | 3.9.25 and 3.15.2 | Run `tools/delia.py` and its tests in `.github/workflows/shared.yml`, one job each. The 3.9.25 entry runs on `ubuntu-24.04`; 3.15.2 runs on `ubuntu-latest`. The tool needs 3.9 or later. | 2026-11-03 |
| FluidAudio | 0.18.2 | Dependency of `DeliaSpeech`: runs Parakeet through its Core ML models (`AsrModels.loadLocal`, `AsrManager.transcribe`), as `AsrModelVersion.ultra` (moondream's Parakeet Ultra, converted by FluidInference), with its model hub offline so it never downloads and its `AppLogger` raised to `.fault` with the console mirror off so it never writes a model path. Pinned `exact: "0.18.2"` with only its `Diarizer` trait, so its text normalization and TTS are not built. The diarizer serves only the diagnostic adapter in `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/FluidDiarization.swift`, which loads local Core ML files with `MLModel` and never FluidAudio's downloader; it was measured and rejected ([Mac](../platforms/mac.md#diarizer-qualification)). locked in `apps/mac/Packages/DeliaKit/Package.resolved`; listed in `shared/config/libraries.json` for `NOTICE.md`. Apache-2.0. The latest release on 2026-11-04. | 2026-11-04 |
| sherpa-onnx (Mac) | 2.0.0 | The Mac diarizer in `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SherpaDiarization.swift`: pyannote segmentation 3.0 and the CAM++ embedding on the CPU, through the sherpa-onnx C API. Linked statically into `DeliaSpeech` as the binary target `SherpaDiarizationC`, which `apps/mac/scripts/build-sherpa-diarizer.py` builds from the release's `sherpa-onnx-v2.0.0-osx-arm64-static-no-tts-lib.tar.bz2` (20,000,932 bytes, sha256 `4ebcb7cbb1ade49b0ce17866f71b89512312c29d677f1cebaf1f08e8df8427c5`, the digest GitHub lists for the asset) and the C header `sherpa-onnx/c-api/c-api.h` at tag v2.0.0 (172,420 bytes, sha256 `9764470f09d219d6e7a80c6950059502c900ef82691ed6bea260d8ce9518f78a`), both pinned in `shared/config/sherpa-diarizer-mac.json`. The archive's thirteen static libraries include onnxruntime 1.28.2 and, new in 2.0.0, utf8proc; nothing else is taken from a local installation. The declarations of every C function and struct the adapter uses are the same as in 1.13.8. `theLinkedSherpaOnnxIsThePinnedRelease` checks that the linked library reports the pinned version. Published 2026-10-23, eligible 2026-11-06: the newest stable release at least 14 days old on the check date. 2.0.1, published 2026-10-26 and on Windows already, is the next, from 2026-11-10. Listed in `shared/config/libraries.json` for `NOTICE.md`. Apache-2.0. | 2026-11-07 |
| Xcode / Swift | Not pinned | The packages declare a Swift tools floor of 6.4 and macOS 26. The app uses Swift 6 language mode. The selected Xcode supplies the compiler and SDK; the build script does not enforce an exact Xcode or Swift version. | No exact pin |
| XcodeGen | 2.46.0 | Generates `Delia.xcodeproj` from `apps/mac/project.yml`. The local installation must supply this version and can be held with `brew pin xcodegen` ([Build](../operations/build.md)). `apps/mac/scripts/check-all.sh` stops when `xcodegen --version` names another. | 2026-11-04 |

## Mac audio system dependencies

The buffer/converter/WAV consumers in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio`, `apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT` and `apps/mac/Packages/DeliaKit/Sources/DeliaAudioControl` use only the installed Apple SDK. The SDK is supplied by the selected Xcode and is not separately pinned. No new third-party package, version pin or notice is required.

| System dependency | Current consumer |
|---|---|
| CoreAudio | Audio formats, buffer lists and timestamps. `HALDevice.swift` opens the default input and a private output-bound process tap/aggregate, registers the C IOProc through `AudioDeviceCreateIOProcID` and the C property listeners through `AudioObjectAddPropertyListener`, and owns their checked cleanup. |
| AVFoundation | Per-generation AVAudioConverter after explicit equal-weight mono mixing in `SourceConverter.swift`. |
| Accelerate | RMS and peak levels on the writer side. |
| Foundation and Darwin | FileHandle/Data WAV I/O, exclusive nonsymlink file creation, durable flushing and absolute/continuous Mach clocks. |
| Apple Clang C11 atomics and command-line tools | Lock-free SPSC publication in DeliaAudioRT; separate allocation/destruction objects in DeliaAudioControl. `apps/mac/scripts/check-audio-rt.py` uses SwiftPM native Debug/Release builds, `xcrun nm -u -j` before linking and `otool` for tail-call evidence. |

## Mac network system dependencies

`apps/mac/Packages/DeliaKit/Sources/DeliaNet` uses only the installed Apple SDK and has no package dependency. Its tests start `apps/mac/Packages/DeliaKit/Tests/DeliaNetTests/loopback.py` with the local `python3` and its standard library only.

| System dependency | Current consumer |
|---|---|
| Foundation | URLSession for model transfers, with an ephemeral configuration and redirects refused by its delegate; FileHandle for `.part` files. |
| CryptoKit | SHA-256 of each model file. |
| Darwin | `openat`, `mkdirat`, `renameat`, `unlinkat` and `fsync` on folders opened without following symlinks. |

## GigaAM reference environment

The isolated Python environment uses [sherpa-onnx 1.13.8](https://pypi.org/project/sherpa-onnx/1.13.8/) and its only declared dependency, [sherpa-onnx-core 1.13.8](https://pypi.org/project/sherpa-onnx-core/1.13.8/). Their macOS arm64 wheels were uploaded on 2026-09-10 at 15:19:02 UTC (CPython 3.14) and 14:20:49 UTC (core). PyPI release metadata and downloaded hashes were checked on 2026-11-05: these are the newest stable wheels at least 14 days old. The 2.0.0 and 2.0.1 arm64 wheels were uploaded on October 23 and 27 and are not yet eligible. FluidAudio 0.18.2 is the only owner-authorized age exception.

| Name | Pinned version | Why | Checked |
|---|---|---|---|
| sherpa-onnx, reference wheel | 1.13.8 | `tools/gigaam-meetings.py` decodes Delia's exported GigaAM chunks using `OfflineRecognizer.from_transducer`, `nemo_transducer`, CPU and greedy search. CPython 3.14, macOS 11+ arm64 wheel; import verified on Python 3.14 / arm64. | 2026-11-05 |
| sherpa-onnx-core, reference wheel | 1.13.8 | Native runtime required by that wheel; Python 3, macOS 11+ arm64 wheel. Neither wheel is linked to the Mac app or its Swift packages. | 2026-11-05 |

The complete dependency closure is locked with wheel SHA-256 values in `shared/config/gigaam-reference-requirements.txt`. The [hardware recipe](../development/hardware-tests.md) uses `--only-binary=:all: --require-hashes`; no source build or unconstrained dependency resolution is permitted. Python's standard library reads PCM16, so NumPy is not needed by this runner.


## Meeting corpus converter

| Name | Recipe version | Why | Checked |
|---|---|---|---|
| FFmpeg | 9.0.2 | Decodes the pinned public corpus inputs to mono 16 kHz PCM16 for `tools/meetings-fetch.sh`. The version and each platform's build and arguments are recorded in `shared/config/meetings.json`; every rebuilt WAV must match its platform's exact SHA-256. [Upstream](https://ffmpeg.org/download.html) lists 9.0.2, released 2026-09-18, as the latest stable release; it meets the 14-day rule, and `n9.0.2` was still the newest release tag on 2026-11-06. On the Mac it comes from Homebrew. On Windows it is gyan.dev's `ffmpeg-9.0.2-essentials_build.zip` from the GyanD/codexffmpeg GitHub release 9.0.2, published 2026-09-20: 114,768,076 bytes, SHA-256 `60f467265b1e312373dbcd92200c2618a74850f98d3d078e94296bb3fa2047ba`, the digest GitHub publishes. The tool reports the local converter version and rejects differing output bytes. | 2026-11-06 |

## Pin boundaries

Cargo dependencies use exact `=x.y.z` versions; npm direct dependencies use exact versions. The local deepmerge override is a file dependency. Transitive resolutions are recorded in both lockfiles, not independently chosen by the direct-version rule. Mac DeliaKit selects FluidAudio with `exact: "0.18.2"` and only the `Diarizer` trait; `Package.resolved` locks revision `e396cf780c4abf8e395087467c0585d3b0d17f68`. DeliaCore and DeliaNet have no package dependency. The app links three local products: DeliaCore, DeliaStore and DeliaAudio. DeliaSpeech and the bench use FluidAudio and remain unlinked by the app.

The Rust toolchain and Node version live in `apps/windows/rust-toolchain.toml` and `apps/windows/.nvmrc`. XcodeGen is checked against 2.46.0 by the Mac script. GitHub Actions use full commit SHAs with version comments; the workflow runner image labels still move. Xcode, the Swift compiler, Windows build tools/SDK, WebView2, rustup, Homebrew and local Python have no exact repository pin. `swift-tools-version: 6.4` is a minimum, not a compiler pin. These are limits of the current setup, not enforcement of the exact-toolchain rule.

## Locked advisory dependencies

The following versions are present in `apps/windows/Cargo.lock`. The GLib advisory affects versions before 0.20.0 in the reported range, including the locked 0.18.5. The other rows are unmaintained-crate notices. These source-linked entries do not claim that a fresh complete advisory audit has passed.

| Name | Locked version | Why it is present / advisory |
|---|---|---|
| wry | 0.57.1 | Tauri webview engine; the lockfile selects GTK 0.18.2 and WebKitGTK 2.0.2. |
| tao | 0.37.2 | Tauri window/event loop; the lockfile selects GTK 0.18.2. |
| gtk | 0.18.2 | Linux UI dependency in the cross-platform Tauri lockfile; selects GLib 0.18.5. |
| webkit2gtk | 2.0.2 | Linux webview bindings; selects GTK 0.18.2 and GLib 0.18.5. |
| glib | 0.18.5 | Linux UI bindings. [RUSTSEC-2024-0429](https://rustsec.org/advisories/RUSTSEC-2024-0429.html) lists the affected range and fix at 0.20.0. |
| proc-macro-error | 1.0.4 | Macro diagnostics used by glib-macros and gtk3-macros. [RUSTSEC-2024-0370](https://rustsec.org/advisories/RUSTSEC-2024-0370.html) reports it unmaintained, with no patched release. |
| zbus | 5.19.0 | D-Bus dependency selected for the single-instance plugin. |
| zbus_names | 4.3.5 | D-Bus names. [RUSTSEC-2026-0371](https://rustsec.org/advisories/RUSTSEC-2026-0371.html) reports that the standalone crate is unmaintained and its code is in zbus 6. |
| zvariant | 5.15.1 | D-Bus serialization. [RUSTSEC-2026-0370](https://rustsec.org/advisories/RUSTSEC-2026-0370.html) reports the same move into zbus 6. |
| zvariant_derive | 5.15.1 | D-Bus derives. [RUSTSEC-2026-0372](https://rustsec.org/advisories/RUSTSEC-2026-0372.html) reports the same move into zbus 6. |

A lockfile includes packages for other targets; their presence alone does not establish exposure in the Windows binary. The workflows do not run `cargo audit` or `npm audit` ([CI](../operations/ci.md)). The vendored deepmerge patch and its tests are described in its [provenance file](../../apps/windows/vendor/deepmerge/PATCH.md).
