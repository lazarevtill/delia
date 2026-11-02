# Architecture overview

The modules of the two apps and which may use which, as far as the code exists: `apps/windows/crates/delia-audio`, `apps/windows/crates/delia-core`, `apps/windows/crates/delia-net`, `apps/windows/crates/delia-store`, `apps/windows/shell` with `apps/windows/ui`, and `apps/mac/App`.

## Modules

Both apps are split into the same modules with the same jobs; the full list is in [the design](../../plans/delia-design.md), section 6.2. These exist so far:

- `apps/windows/crates/delia-core`: the Windows `core` module, pure rules with no I/O, no clock and no OS calls. It holds the guided-setup step runner and the free-space comparison (`apps/windows/crates/delia-core/src/setup.rs`) and the version check (`apps/windows/crates/delia-core/src/version.rs`) of [Guided setup](../specs/setup.md), the pipeline state machine (`apps/windows/crates/delia-core/src/pipeline.rs`) of [Recording and transcription](../specs/recording.md), the note types with the statuses and error codes the pipeline uses (`apps/windows/crates/delia-core/src/note.rs`) and the Markdown export (`apps/windows/crates/delia-core/src/markdown.rs`) of the [Note file](../specs/note.md). Its tests replay `shared/fixtures/setup/` and `shared/fixtures/recording/`.
- `apps/windows/crates/delia-audio`: the Windows `audio` module: the microphone and the computer's sound through WASAPI (cpal), each turned into 16 kHz mono (`resample.rs`) and written to its WAV on the recording's timeline by a writer thread of its own, with device recovery (`apps/windows/crates/delia-audio/src/track.rs`); the stream and its warnings (`capture.rs`), the default devices (`device.rs`), the WAV files (`wav.rs`) and setup's device test (`probe.rs`). Its settings are in `shared/config/recording.json`; the rules are in [Recording and transcription](../specs/recording.md) and [Guided setup](../specs/setup.md).
- `apps/windows/crates/delia-net`: the Windows `net` module, the only code that goes on the network. It holds the model manifest `shared/config/models.json` and whether a model set is installed (`apps/windows/crates/delia-net/src/manifest.rs`), and the one HTTP client with the model download (`apps/windows/crates/delia-net/src/download.rs`) of [Model downloads](../specs/models.md). Its settings are in `shared/config/net.json`, and [Privacy](privacy.md) lists every host it contacts.
- `apps/windows/crates/delia-store`: the Windows `store` module, the only code that touches files and the clock. It holds the data folder `%LOCALAPPDATA%\<identifier>` (`apps/windows/crates/delia-store/src/data_dir.rs`), the atomic-write helper (`atomic.rs`), the milliseconds clock (`lib.rs`), the saved setup state `setup-state.json` (`setup_state.rs`), the free space of a volume (`disk.rs`), the note file reader and writer (`note_file.rs`) and the note store (`notes.rs`). The identifier comes from `shared/config/app.json`. The format of the saved setup state is in [Guided setup](../specs/setup.md), the note file in [Note file](../specs/note.md) and the folder layout in [Storage](storage.md). Its tests replay `shared/fixtures/note/`.
- `apps/windows/shell`: the Windows `app` module, a Tauri 2 app: the package `delia`, built as `delia.exe`. `apps/windows/shell/src/lib.rs` starts it (the data folder, single instance, the main window), `apps/windows/shell/src/tray.rs` is the tray icon, and `apps/windows/shell/src/setup.rs` holds the setup step list, runs each step the runner starts, model downloads through `delia-net` and the device tests through `delia-audio` included, and holds the setup commands. `apps/windows/shell/src/strings.rs` is generated. [Windows](../platforms/windows.md) describes the window, the tray and the build.
- `apps/windows/ui`: the Windows front end, Svelte 5 and TypeScript built by Vite (`apps/windows/vite.config.ts`). It holds the pages in `apps/windows/ui/src/pages/`, the setup view rules in `apps/windows/ui/src/lib/setup.ts` and the generated strings file `apps/windows/ui/src/lib/strings.ts`.
- `apps/mac/App`: the Mac `app` module, SwiftUI and AppKit. It holds only the generated strings file `apps/mac/App/Generated/Strings.swift`.

## Windows workspace

The Rust crates and the shell form one Cargo workspace, `apps/windows/Cargo.toml`, which lists only the crates that exist. The front end is one npm project, `apps/windows/package.json`. Both lockfiles, `apps/windows/Cargo.lock` and `apps/windows/package-lock.json`, are committed; `apps/windows/rust-toolchain.toml` and `apps/windows/.nvmrc` pin the toolchains, and [Dependencies](dependencies.md) lists every pin. [Windows](../platforms/windows.md) lists the build and test commands.

## Dependency rules

- `core` uses nothing.
- `audio`, `speech`, `calendar`, `ai`, `net` and `store` may use `core`, `net` and `store`.
- `notes` may also use `audio`, `speech`, `calendar` and `ai`.
- `app` and the Windows `shell` may use anything; they alone use the UI framework or Tauri.
- Tauri commands only parse input, call a module and return.
- On Windows the crate graph enforces these rules. `delia-core` has no dependencies; `serde` and `serde_json` are dev-dependencies that only its fixture tests use. `delia-net` uses `serde`, `serde_json`, `sha2` and `ureq`, and no other Delia crate. `delia-store` uses `delia-core`, `serde`, `serde_json` and `windows-sys`. `delia-audio` uses `delia-core`, `cpal`, `windows`, `serde` and `serde_json`. The shell uses `delia-audio`, `delia-core`, `delia-net`, `delia-store`, Tauri with `tauri-plugin-single-instance`, `serde`, `serde_json` and `windows-sys`.
