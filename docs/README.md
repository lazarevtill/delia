# Delia docs

Every doc in this repository, one line each: its title and what it covers.

## specs

- [Model downloads](specs/models.md) — Which model files Delia downloads and how it checks them: the manifests `shared/config/models.json` (Windows) and `shared/config/models-mac.json` (Mac), the client settings in `shared/config/net.json` and the code in `apps/windows/crates/delia-net`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech` and `tools/delialib/models.py`.
- [Note file](specs/note.md) — The Windows note schema and Markdown export in `apps/windows/crates/delia-store`, `apps/windows/crates/delia-core` and `apps/windows/shell`, with Windows fixtures in `shared/fixtures/note/`, and the Mac note contracts in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift`, codec and store in `apps/mac/Packages/DeliaKit/Sources/DeliaStore`, and fixtures in `shared/fixtures/mac-note/`.
- [Recording and transcription](specs/recording.md) — Windows recording and transcription in `apps/windows/crates/delia-notes`, `apps/windows/crates/delia-audio` and `apps/windows/crates/delia-core`, Mac capture contracts and pure rules in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift`, Mac bounded buffers, conversion and WAV reading/writing in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio`, the C boundary in `apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT` and `apps/mac/Packages/DeliaKit/Sources/DeliaAudioControl`, capture regressions in `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/CaptureTests.swift`, note-store APIs in `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift`, and fixtures in `shared/fixtures/recording/` and `shared/fixtures/mac-capture/`.
- [Guided setup](specs/setup.md) — The Setup page and the step runner behind it: the steps, the rules both apps implement, the settings in `shared/config/setup.json`, the saved state in `setup-state.json` and the fixtures in `shared/fixtures/setup/`.
- [Speech to text](specs/speech.md) — How a recording becomes words with their times on the computer: the engines, the chunks, the word times and the English, Spanish and Russian references in `shared/fixtures/speech/`, with the settings in `shared/config/speech.json` and the code in `apps/windows/crates/delia-speech`, `apps/mac/Packages/DeliaCore` and `apps/mac/Packages/DeliaKit`.
- [Voice prints](specs/voice-prints.md) — How the voices of a call are told apart and merged, and the voice print each speaker keeps: the rules in `apps/windows/crates/delia-core/src/voice.rs`, the diarizer and the prints in `apps/windows/crates/delia-speech/src/diarize.rs`, the settings in `shared/config/speech.json` and the fixtures in `shared/fixtures/voice-prints/`.

## architecture

- [Shared configuration](architecture/configuration.md) — The files in `shared/config/`, their readers and decoding contracts in `apps/windows`, `apps/mac/App`, `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit/Sources/DeliaAudio`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench`, `apps/mac/scripts/speech-energy.sh`, `apps/mac/scripts/instance-check.py`, `tools/delialib` and `tools/gigaam-meetings.py` and `tools/meetings-fetch.sh`, and their defaults.
- [Dependencies](architecture/dependencies.md) — The direct dependencies, toolchain settings and selected transitive dependencies in `apps/windows/Cargo.toml`, `apps/windows/crates`, `apps/windows/shell/Cargo.toml`, `apps/windows/package.json`, `apps/windows/Cargo.lock`, `apps/windows/package-lock.json`, `apps/mac/Packages`, `apps/mac/project.yml`, `apps/mac/scripts/check-all.sh`, `apps/mac/Packages/DeliaKit/Package.resolved`, `shared/config/libraries.json`, `shared/config/gigaam-reference-requirements.txt`, `shared/config/meetings.json`, `tools/meetings-fetch.sh` and `.github/workflows/`.
- [Architecture overview](architecture/overview.md) — The modules and dependency graph in `apps/windows/crates`, `apps/windows/shell`, `apps/windows/ui`, `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit` (DeliaStore, DeliaAudio, DeliaAudioRT, DeliaAudioControl, DeliaSpeech and DeliaSpeechBench) and `apps/mac/App`.
- [Privacy and network](architecture/privacy.md) — App-owned requests in `apps/windows/crates/delia-net/src/download.rs`, the model-fetching tool `tools/delialib/models.py`, their manifests `shared/config/models.json` and `shared/config/models-mac.json`, Windows client settings in `shared/config/net.json`, and local Mac loading in `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/ParakeetEngine.swift`.
- [Repository areas](architecture/repository.md) — The source and support files in `apps/windows`, `apps/mac/App`, `apps/mac/Packages`, `apps/mac/scripts`, `shared/`, `tools/` and `.github/`.
- [Storage](architecture/storage.md) — What the data folder holds and which code writes each file: `apps/windows/crates/delia-store`, `apps/windows/crates/delia-net`, `apps/mac/Packages/DeliaKit`, `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteCodec.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift` and `tools/delialib/models.py`.

## platforms

- [Mac](platforms/mac.md) — The Mac app's identity, data folder, menu-bar icon, main window, setup steps, note-store and audio capture modules and signing, how to build, run and check it, and the measured speech reference accuracy, meeting WER, bench observations and the battery energy baseline with its validation limits. Code: `apps/mac/project.yml`, `apps/mac/App`, `apps/mac/App/SingleInstance.swift`, `apps/mac/App/StartupChecks.swift`, `apps/mac/Tests/StartupTests.swift`, `apps/mac/scripts/instance-check.py`, `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit`, `apps/mac/scripts/check-all.sh`, `apps/mac/scripts/speech-energy.sh`.
- [Windows](platforms/windows.md) — The Windows app's identity, data folder, main window, tray icon, single instance and audio devices, and how to build and run it. Code: `apps/windows/shell`, `apps/windows/ui`, `apps/windows/crates/delia-audio`.

## operations

- [Build](operations/build.md) — How to build and test each app on its own host. Code: `apps/windows/`, `apps/mac/`, `tools/delia.py`.
- [CI](operations/ci.md) — What GitHub Actions runs, on which runner and when, and why only the Linux checks run on their own. Code: `.github/workflows/shared.yml`, `.github/workflows/windows.yml`, `apps/windows/scripts/check-all.mjs`, `apps/mac/scripts/check-all.sh`.
- [Calendar access](operations/google-calendar-access.md) — Calendar support is absent from `apps/windows/shell`, `apps/windows/ui`, `apps/mac/App` and `shared/config/`.

## development

- [Hardware tests](development/hardware-tests.md) — Every opt-in test that needs real devices, the downloaded models or the network: what it plays, records or reads, its variables and how to run it. Code: `apps/windows/crates/delia-audio/src/track.rs`, `apps/windows/crates/delia-speech/src/engine.rs`, `apps/windows/crates/delia-speech/src/diarize.rs`, `apps/windows/crates/delia-notes/tests/hw_loopback.rs`, `apps/windows/crates/delia-net/src/download.rs`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench/main.swift`, `tools/gigaam-meetings.py`, `tools/meetings-fetch.sh`, `shared/config/meetings.json` and `apps/mac/scripts/speech-energy.sh`.
- [Strings](development/strings.md) — The English and Russian UI catalog `shared/strings/catalog.json` and the typed accessors that `python tools/delia.py strings` generates from it (generator: `tools/delialib/strings.py`).
- [The delia.py tool](development/tools.md) — The commands of `tools/delia.py`, their exit codes, the docs, strings, rules, fixtures, notice and config checks, model fetching and energy parsing in `tools/delialib/`, and the Mac capture inputs from `apps/mac/scripts/speech-energy.sh`.
- [Writing docs](development/writing-docs.md) — How a doc is shaped, how a spec numbers its rules and when docs change, with structural checks in `tools/delialib/docs.py` and rule-tag checks in `tools/delialib/rules.py`.

## brand

- [Brand colours](brand/colours.md) — The colour tokens for dark and light mode, the mascot gradient and their checked contrast. Tokens: `shared/brand/tokens/delia-colours.json`, with the same values in `shared/brand/tokens/delia-colours.css` and `shared/brand/tokens/delia-colours.csv`.
- [Brand identity](brand/identity.md) — Delia's look: the mascot, the app and tray icons and the wordmarks, where each asset lives and how to use it at small sizes. Assets: `shared/brand/mascot/`, `shared/brand/icons/`, `shared/brand/tray/`, `shared/brand/wordmarks/`.
- [Mascot motion](brand/motion.md) — The static states and three animated SVG references in `shared/brand/mascot/`, and their reduced-motion branches.
- [Sounds](brand/sounds.md) — The six sound recipes stored as parameters in `shared/brand/tokens/delia-sounds.json`. There are no rendered sound files, synthesizer or app playback calls.
