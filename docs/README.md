# Delia docs

Every doc in this repository, one line each: its title and what it covers.

## specs

- [Model downloads](specs/models.md) — Which model files Delia downloads and how it checks them: the manifest `shared/config/models.json`, the client settings in `shared/config/net.json` and the code in `apps/windows/crates/delia-net`.
- [Note file](specs/note.md) — The Windows note schema and Markdown export in `apps/windows/crates/delia-store`, `apps/windows/crates/delia-core` and `apps/windows/shell`, with fixtures in `shared/fixtures/note/`.
- [Recording and transcription](specs/recording.md) — Windows recording and transcription in `apps/windows/crates/delia-notes`, `apps/windows/crates/delia-audio` and `apps/windows/crates/delia-core`, with fixtures in `shared/fixtures/recording/`.
- [Guided setup](specs/setup.md) — The Setup page and the step runner behind it: the steps, the rules both apps implement, the settings in `shared/config/setup.json`, the saved state in `setup-state.json` and the fixtures in `shared/fixtures/setup/`.
- [Speech to text](specs/speech.md) — How a recording becomes words with their times on the computer: the engines, the chunks, the word times and the English and Russian references in `shared/fixtures/speech/`, with the settings in `shared/config/speech.json` and the code in `apps/windows/crates/delia-speech`.
- [Voice prints](specs/voice-prints.md) — How the voices of a call are told apart and merged, and the voice print each speaker keeps: the rules in `apps/windows/crates/delia-core/src/voice.rs`, the diarizer and the prints in `apps/windows/crates/delia-speech/src/diarize.rs`, the settings in `shared/config/speech.json` and the fixtures in `shared/fixtures/voice-prints/`.

## architecture

- [Shared configuration](architecture/configuration.md) — The files in `shared/config/`, their readers in `apps/windows`, `apps/mac/App` and `tools/delialib`, and their defaults.
- [Dependencies](architecture/dependencies.md) — Every pinned toolchain and dependency, why it is needed and when it was checked against its latest stable upstream release: `apps/windows/rust-toolchain.toml`, `apps/windows/.nvmrc`, `apps/windows/crates/delia-audio/Cargo.toml`, `apps/windows/crates/delia-core/Cargo.toml`, `apps/windows/crates/delia-net/Cargo.toml`, `apps/windows/crates/delia-notes/Cargo.toml`, `apps/windows/crates/delia-speech/Cargo.toml`, `apps/windows/crates/delia-store/Cargo.toml`, `apps/windows/shell/Cargo.toml`, `apps/windows/package.json`, `apps/mac/Packages/DeliaCore/Package.swift`, `apps/mac/Packages/DeliaKit/Package.swift`, `apps/mac/project.yml`, `apps/mac/scripts/check-all.sh`, `.github/workflows/shared.yml` and `.github/workflows/windows.yml`, locked in `apps/windows/Cargo.lock` and `apps/windows/package-lock.json`.
- [Architecture overview](architecture/overview.md) — The modules and dependency graph in `apps/windows/crates`, `apps/windows/shell`, `apps/windows/ui`, `apps/mac/Packages` and `apps/mac/App`.
- [Privacy and network](architecture/privacy.md) — App-owned requests in `apps/windows/crates/delia-net/src/download.rs`, their destinations in `shared/config/models.json`, and the client settings in `shared/config/net.json`.
- [Repository areas](architecture/repository.md) — The source and support files in `apps/windows`, `apps/mac`, `shared/`, `tools/` and `.github/`.
- [Storage](architecture/storage.md) — What the data folder holds and which code writes each file: `apps/windows/crates/delia-store`, `apps/windows/crates/delia-net` and `apps/mac/Packages/DeliaKit`.

## platforms

- [Mac](platforms/mac.md) — The Mac app's identity, data folder, menu-bar icon, main window, setup steps and signing, and how to build, run and check it. Code: `apps/mac/project.yml`, `apps/mac/App`, `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit`, `apps/mac/scripts/check-all.sh`.
- [Windows](platforms/windows.md) — The Windows app's identity, data folder, main window, tray icon, single instance and audio devices, and how to build and run it. Code: `apps/windows/shell`, `apps/windows/ui`, `apps/windows/crates/delia-audio`.

## operations

- [Build](operations/build.md) — How to build and test each app on its own host. Code: `apps/windows/`, `apps/mac/`, `tools/delia.py`.
- [CI](operations/ci.md) — What GitHub Actions runs, on which runner and when, and why only the Linux checks run on their own. Code: `.github/workflows/shared.yml`, `.github/workflows/windows.yml`, `apps/windows/scripts/check-all.mjs`, `apps/mac/scripts/check-all.sh`.
- [Calendar access](operations/google-calendar-access.md) — Calendar support is absent from `apps/windows/shell`, `apps/windows/ui`, `apps/mac/App` and `shared/config/`.

## development

- [Hardware tests](development/hardware-tests.md) — Every opt-in test that needs real devices, the downloaded models or the network: what it plays, records or reads, its variables and how to run it. Code: `apps/windows/crates/delia-audio/src/track.rs`, `apps/windows/crates/delia-speech/src/engine.rs`, `apps/windows/crates/delia-speech/src/diarize.rs`, `apps/windows/crates/delia-notes/tests/hw_loopback.rs`, `apps/windows/crates/delia-net/src/download.rs`.
- [Strings](development/strings.md) — The English and Russian UI catalog `shared/strings/catalog.json` and the typed accessors that `python tools/delia.py strings` generates from it (generator: `tools/delialib/strings.py`).
- [The delia.py tool](development/tools.md) — The commands of `tools/delia.py`, their exit codes and the rules of every check: docs, strings, rules, fixtures, notice and config. Code: `tools/delia.py`, `tools/delialib/`.
- [Writing docs](development/writing-docs.md) — How a doc is shaped, how a spec numbers its rules and when docs change, with structural checks in `tools/delialib/docs.py` and rule-tag checks in `tools/delialib/rules.py`.

## brand

- [Brand colours](brand/colours.md) — The colour tokens for dark and light mode, the mascot gradient and their checked contrast. Tokens: `shared/brand/tokens/delia-colours.json`, with the same values in `shared/brand/tokens/delia-colours.css` and `shared/brand/tokens/delia-colours.csv`.
- [Brand identity](brand/identity.md) — Delia's look: the mascot, the app and tray icons and the wordmarks, where each asset lives and how to use it at small sizes. Assets: `shared/brand/mascot/`, `shared/brand/icons/`, `shared/brand/tray/`, `shared/brand/wordmarks/`.
- [Mascot motion](brand/motion.md) — How Delia moves in each state: the timings, the limits at small sizes and the reduced-motion behaviour. References: `shared/brand/mascot/`.
- [Sounds](brand/sounds.md) — The six UI sound cues and exactly how each one is synthesized. Parameters: `shared/brand/tokens/delia-sounds.json`. No sound file is rendered yet.
