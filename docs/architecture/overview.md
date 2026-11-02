# Architecture overview

The modules of the two apps and which may use which, as far as the code exists: `apps/windows/crates/delia-core`, `apps/windows/crates/delia-store`, `apps/windows/shell` with `apps/windows/ui`, and `apps/mac/App`.

## Modules

Both apps are split into the same modules with the same jobs; the full list is in [the design](../../plans/delia-design.md), section 6.2. These exist so far:

- `apps/windows/crates/delia-core`: the Windows `core` module, pure rules with no I/O, no clock and no OS calls. It holds the guided-setup step runner and the free-space comparison (`apps/windows/crates/delia-core/src/setup.rs`) and the version check (`apps/windows/crates/delia-core/src/version.rs`) of [Guided setup](../specs/setup.md), and the pipeline state machine (`apps/windows/crates/delia-core/src/pipeline.rs`) of [Recording and transcription](../specs/recording.md) with the note statuses and error codes it uses (`apps/windows/crates/delia-core/src/note.rs`). Its tests replay `shared/fixtures/setup/` and `shared/fixtures/recording/`.
- `apps/windows/crates/delia-store`: the Windows `store` module, the only code that touches files and the clock. It holds the data folder `%LOCALAPPDATA%\<identifier>` (`apps/windows/crates/delia-store/src/data_dir.rs`), the atomic-write helper (`atomic.rs`), the milliseconds clock (`lib.rs`), the saved setup state `setup-state.json` (`setup_state.rs`) and the free space of a volume (`disk.rs`). The identifier comes from `shared/config/app.json`. The format of the saved setup state is in [Guided setup](../specs/setup.md).
- `apps/windows/shell`: the Windows `app` module, the Tauri commands. It holds only the generated strings file `apps/windows/shell/src/strings.rs`.
- `apps/windows/ui`: the Svelte front end of the Windows app. It holds only the generated strings file `apps/windows/ui/src/lib/strings.ts`.
- `apps/mac/App`: the Mac `app` module, SwiftUI and AppKit. It holds only the generated strings file `apps/mac/App/Generated/Strings.swift`.

## Windows workspace

The Rust crates form one Cargo workspace, `apps/windows/Cargo.toml`, which lists only the crates that exist. `apps/windows/Cargo.lock` is committed and `apps/windows/rust-toolchain.toml` pins the toolchain; [Dependencies](dependencies.md) lists every pin. Run the tests from `apps/windows/` with `cargo test --workspace --locked`.

## Dependency rules

- `core` uses nothing.
- `audio`, `speech`, `calendar`, `ai`, `net` and `store` may use `core`, `net` and `store`.
- `notes` may also use `audio`, `speech`, `calendar` and `ai`.
- `app` and the Windows `shell` may use anything; they alone use the UI framework or Tauri.
- Tauri commands only parse input, call a module and return.
- On Windows the crate graph enforces these rules. `delia-core` has no dependencies; `serde` and `serde_json` are dev-dependencies that only its fixture tests use. `delia-store` uses `delia-core`, `serde_json` and `windows-sys`.
