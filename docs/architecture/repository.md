# Repository areas

The source and support files in `apps/windows`, `apps/mac`, `shared/`, `tools/` and `.github/`.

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
| `apps/windows/shell/tauri.conf.json`, `apps/windows/shell/capabilities/default.json` | Window and build settings, CSP, and main-window event listen/unlisten permissions. App commands are registered in the shell. |
| `apps/windows/Cargo.toml`, `apps/windows/.cargo/config.toml`, `apps/windows/package.json` | Workspace version and members, Windows x64 linker flags, npm scripts and pins. [Build](../operations/build.md). |
| `apps/windows/rust-toolchain.toml`, `apps/windows/.nvmrc`, `apps/windows/Cargo.lock`, `apps/windows/package-lock.json` | Toolchain pins and resolved dependencies. [Dependencies](dependencies.md). |

## Mac

| Area | Contents and documentation |
|---|---|
| `apps/mac/App` | SwiftUI entry point, AppKit menu/window integration, setup executor, five page/view files and generated strings. [Mac](../platforms/mac.md). |
| `apps/mac/Packages/DeliaCore` | Product and target `DeliaCore`; test target `DeliaCoreTests`. Setup runner, version and disk-space rules. [Guided setup](../specs/setup.md). |
| `apps/mac/Packages/DeliaKit` | Product and target `DeliaStore`; test target `DeliaStoreTests`. Data folder, atomic writes, setup state, disk space and clock. [Storage](storage.md). |
| `apps/mac/project.yml` | XcodeGen application target, local package dependencies, shared bundle resources, macOS floor, arm64 and Swift 6 language mode. [Mac](../platforms/mac.md). |
| `apps/mac/Base.xcconfig`, `apps/mac/Signing.example.xcconfig` | Ad-hoc signing and an optional local Apple Development signing override. [Mac](../platforms/mac.md). |
| `apps/mac/scripts/check-all.sh` | Shared checks, both package tests with a nonzero-test guard, XcodeGen version check, project generation and debug build. [Build](../operations/build.md). |

## Shared data

| Area | Contents and readers |
|---|---|
| `shared/config` | Nine JSON files. [Shared configuration](configuration.md) lists each reader. |
| `shared/strings/catalog.json` | English and Russian text. Generates TypeScript, Rust and Swift accessors. [Strings](../development/strings.md). |
| `shared/fixtures/setup` | Setup traces and version comparisons, read by Rust and Swift tests. [Guided setup](../specs/setup.md). |
| `shared/fixtures/recording` | Pipeline traces, Auto language decisions and retention ordering. [Recording](../specs/recording.md). |
| `shared/fixtures/note` | Valid and invalid JSON notes and exact Markdown exports. [Note file](../specs/note.md). |
| `shared/fixtures/models` | Redirect URL and host cases. [Model downloads](../specs/models.md). |
| `shared/fixtures/speech` | Four WAV references, transcripts, speaker truth and provenance. [Speech](../specs/speech.md). |
| `shared/fixtures/voice-prints` | Print normalization, centroids, fragment merge, quantization and links between parts. [Voice prints](../specs/voice-prints.md). |
| `shared/fixtures/pending.json` | Mac has no fixture consumer for recording, note, models, speech or voice prints. All six areas have Windows consumers. |
| `shared/brand` | Mascot, app icons, tray art, wordmarks and colour/sound tokens. [Identity](../brand/identity.md), [Colours](../brand/colours.md), [Motion](../brand/motion.md), [Sounds](../brand/sounds.md). |

## Tools and automation

`tools/delia.py` dispatches to `tools/delialib/docs.py`, `strings.py`, `rules.py`, `fixtures.py`, `notice.py` and `config.py`. `tools/delialib/__init__.py` marks the package. The seven files in `tools/tests/` test those modules and the combined check. [The tool reference](../development/tools.md) describes their commands and limits.

`.github/workflows/shared.yml` runs Python checks on pull requests or manual dispatch. `.github/workflows/windows.yml` runs Windows checks only on manual dispatch. Neither workflow publishes a release. There is no Mac workflow, updater or signing/notarization automation. [CI](../operations/ci.md).

`AGENTS.md` defines contributor rules; `CLAUDE.md` points to it. The root [README](../../README.md) describes the apps. [The documentation index](../README.md) is generated. `NOTICE.md` is generated from the three attribution manifests; `LICENSE` holds the MIT license. `.gitattributes` sets LF text endings and `.gitignore` excludes build output and local files.
