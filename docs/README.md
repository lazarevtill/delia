# Delia docs

Every doc in this repository, one line each: its title and what it covers.

## specs

- [Model downloads](specs/models.md) — Which model files Delia downloads and how it checks them: the manifests `shared/config/models.json` (Windows) and `shared/config/models-mac.json` (Mac), the client settings in `shared/config/net.json` and the code in `apps/windows/crates/delia-net` and `tools/delialib/models.py`.
- [Note file](specs/note.md) — The note file `notes/<id>/note.json` and its Markdown export: the schema, the rules both apps implement, and the fixtures in `shared/fixtures/note/`.
- [Recording and transcription](specs/recording.md) — Recording a call and turning it into a saved transcript: what the user sees, the pipeline state machine both apps implement, and its fixtures in `shared/fixtures/recording/`.
- [Guided setup](specs/setup.md) — The Setup page and the step runner behind it: the steps, the rules both apps implement, the settings in `shared/config/setup.json`, the saved state in `setup-state.json` and the fixtures in `shared/fixtures/setup/`.
- [Speech to text](specs/speech.md) — How a recording becomes words with their times on the computer: the engines, the chunks, the word times and the English, Spanish and Russian references in `shared/fixtures/speech/`, with the settings in `shared/config/speech.json` and the code in `apps/windows/crates/delia-speech`, `apps/mac/Packages/DeliaCore` and `apps/mac/Packages/DeliaKit`.
- [Voice prints](specs/voice-prints.md) — How the voices of a call are told apart and merged, and the voice print each speaker keeps: the rules in `apps/windows/crates/delia-core/src/voice.rs`, the diarizer and the prints in `apps/windows/crates/delia-speech/src/diarize.rs`, the settings in `shared/config/speech.json` and the fixtures in `shared/fixtures/voice-prints/`.

## architecture

- [Dependencies](architecture/dependencies.md) — Every pinned toolchain and dependency, why it is needed and when it was checked against its latest stable upstream release: `apps/windows/rust-toolchain.toml`, `apps/windows/.nvmrc`, `apps/windows/crates/delia-audio/Cargo.toml`, `apps/windows/crates/delia-core/Cargo.toml`, `apps/windows/crates/delia-net/Cargo.toml`, `apps/windows/crates/delia-notes/Cargo.toml`, `apps/windows/crates/delia-speech/Cargo.toml`, `apps/windows/crates/delia-store/Cargo.toml`, `apps/windows/shell/Cargo.toml`, `apps/windows/package.json`, `apps/mac/Packages/DeliaCore/Package.swift`, `apps/mac/Packages/DeliaKit/Package.swift`, `apps/mac/Packages/DeliaKit/Package.resolved`, `apps/mac/project.yml`, `apps/mac/scripts/check-all.sh`, `.github/workflows/shared.yml` and `.github/workflows/windows.yml`, the reference-only wheel lock `shared/config/gigaam-reference-requirements.txt`, locked in `apps/windows/Cargo.lock` and `apps/windows/package-lock.json`.
- [Architecture overview](architecture/overview.md) — The modules of the two apps and which may use which, as far as the code exists: `apps/windows/crates/delia-audio`, `apps/windows/crates/delia-core`, `apps/windows/crates/delia-net`, `apps/windows/crates/delia-notes`, `apps/windows/crates/delia-speech`, `apps/windows/crates/delia-store`, `apps/windows/shell` with `apps/windows/ui`, `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit` with its targets `DeliaStore`, `DeliaAudio` and `DeliaSpeech`, and `apps/mac/App`.
- [Privacy and network](architecture/privacy.md) — Every host Delia's checked-in model manifests use and what each one receives. Network code: `apps/windows/crates/delia-net` and `tools/delialib/models.py`.
- [Storage](architecture/storage.md) — What the data folder holds and which code writes each file: `apps/windows/crates/delia-store`, `apps/windows/crates/delia-net`, `apps/mac/Packages/DeliaKit` and `tools/delialib/models.py`.

## platforms

- [Mac](platforms/mac.md) — The Mac app's identity, data folder, menu-bar icon, main window, setup steps and signing, how to build, run and check it, and the measured speech reference accuracy, meeting WER, bench observations and the battery energy baseline with its validation limits. Code: `apps/mac/project.yml`, `apps/mac/App`, `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit`, `apps/mac/scripts/check-all.sh`, `apps/mac/scripts/speech-energy.sh`.
- [Windows](platforms/windows.md) — The Windows app's identity, data folder, main window, tray icon, single instance and audio devices, and how to build and run it. Code: `apps/windows/shell`, `apps/windows/ui`, `apps/windows/crates/delia-audio`.

## operations

- [Build](operations/build.md) — How to build and test each app on its own host. Code: `apps/windows/`, `apps/mac/`, `tools/delia.py`.
- [CI](operations/ci.md) — What GitHub Actions runs, on which runner and when, and why only the Linux checks run on their own. Code: `.github/workflows/shared.yml`, `.github/workflows/windows.yml`, `apps/windows/scripts/check-all.mjs`, `apps/mac/scripts/check-all.sh`.
- [Google Calendar access](operations/google-calendar-access.md) — How to get the Google Workspace approval that Delia's calendar features need, on Windows and on the Mac. No code reads a calendar yet; the calendar features can't connect until IT approves.

## development

- [Hardware tests](development/hardware-tests.md) — Every opt-in test that needs real devices, the downloaded models or the network: what it plays, records or reads, its variables and how to run it. Code: `apps/windows/crates/delia-audio/src/track.rs`, `apps/windows/crates/delia-speech/src/engine.rs`, `apps/windows/crates/delia-speech/src/diarize.rs`, `apps/windows/crates/delia-notes/tests/hw_loopback.rs`, `apps/windows/crates/delia-net/src/download.rs`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench/main.swift` `tools/gigaam-meetings.py` and `apps/mac/scripts/speech-energy.sh`.
- [Strings](development/strings.md) — Every text the apps show comes from the catalog `shared/strings/catalog.json`, in English and Russian, through the typed accessors that `python tools/delia.py strings` generates from it (generator: `tools/delialib/strings.py`).
- [The delia.py tool](development/tools.md) — The commands of `tools/delia.py`, their exit codes and the rules of every check: docs, strings, rules, fixtures, notice and config. Code: `tools/delia.py`, `tools/delialib/`.
- [Writing docs](development/writing-docs.md) — How a doc is shaped, how a spec numbers its rules and when docs change, as enforced by `tools/delialib/docs.py`.

## brand

- [Brand colours](brand/colours.md) — The colour tokens for dark and light mode, the mascot gradient and their checked contrast. Tokens: `shared/brand/tokens/delia-colours.json`, with the same values in `shared/brand/tokens/delia-colours.css` and `shared/brand/tokens/delia-colours.csv`.
- [Brand identity](brand/identity.md) — Delia's look: the mascot, the app and tray icons and the wordmarks, where each asset lives and how to use it at small sizes. Assets: `shared/brand/mascot/`, `shared/brand/icons/`, `shared/brand/tray/`, `shared/brand/wordmarks/`.
- [Mascot motion](brand/motion.md) — How Delia moves in each state: the timings, the limits at small sizes and the reduced-motion behaviour. References: `shared/brand/mascot/`.
- [Sounds](brand/sounds.md) — The six UI sound cues and exactly how each one is synthesized. Parameters: `shared/brand/tokens/delia-sounds.json`. No sound file is rendered yet.
