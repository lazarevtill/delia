# Delia

Repository rules for `apps/windows`, `apps/mac`, `apps/linux`, `shared/` and `tools/`.

Delia records and transcribes calls locally, on Windows, Linux and the Mac. No bot joins the meeting, and audio never leaves the computer. Linux reuses the Windows Rust/Svelte app and its AI/calendar behavior, with the native capabilities and validation limits in [Linux](docs/platforms/linux.md).

Start at [A tour of Delia](docs/development/project-tour.md) for the call-to-note flow and the layer to change. Use the [generated documentation index](docs/README.md) to find a specific contract.

A new maintainer reads [Getting started](docs/development/getting-started.md) next. The designs and open plans are in [plans/](plans/README.md); [Repository areas](docs/architecture/repository.md#tools-and-automation) says how code and docs cite them.

## Hosts

- **Windows:** the owner's Windows 11 PC builds, runs and tests `apps/windows`.
- **Mac:** a Claude Code session on the owner's Mac builds, runs and tests `apps/mac`.
- **Linux:** a Linux session builds and checks the shared Rust/Svelte desktop with `apps/linux/scripts/check-all.sh`. `apps/linux/scripts/build.sh` builds release executables; [Linux](docs/platforms/linux.md) covers packages, isolated integration checks, ARM64 emulation and remaining hardware qualification.

## Commands

On the Mac, run the shared Python commands below as `python3`. GitHub Actions runs the Shared and Linux workflows on every pull request and the Windows workflow by hand; none triggers on a push ([CI](docs/operations/ci.md)).

- Shared repository checks: `python tools/delia.py check`
- Tool tests: `python -m unittest discover -s tools/tests`
- Linux desktop checks: `apps/linux/scripts/check-all.sh`; release build: `apps/linux/scripts/build.sh`
- Linux private synthetic audio: `apps/linux/scripts/check-audio.sh`
- Linux backend-only checks and release libraries: `apps/linux/scripts/check-backend.sh`
- Linux GLib security regression, with pkg-config and GLib development libraries: `python3 apps/linux/scripts/check-glib.py`
- Regenerate the string accessors after editing `shared/strings/catalog.json`: `python tools/delia.py strings`
- Release, on the owner's Windows PC for Windows and on the owner's Mac for the Mac: `python tools/release.py build`, then `python tools/release.py publish`, which gives the version to every user and needs the owner's go-ahead ([Give a version out](docs/operations/updates.md))
- Regenerate `docs/README.md` after adding, renaming or retitling a doc or changing its scope line: `python tools/delia.py docs --write`
- Regenerate `NOTICE.md` after editing `shared/config/ported.json`, `shared/config/libraries.json`, `shared/config/models.json` or `shared/config/models-mac.json`: `python tools/delia.py notice`
- Windows energy and idle of a running `delia.exe`, and the 20 % rule against a baseline: `python tools/windows-energy.py measure …` and `python tools/windows-energy.py compare …` ([Windows](docs/platforms/windows.md#energy-and-idle))
- Windows, from `apps/windows/` ([Windows](docs/platforms/windows.md)):
  - every check, before every pull request (CI runs only the Linux checks on its own): `node scripts/check-all.mjs`
  - front-end tests: `npm test`
  - type check: `npx svelte-check`
  - Rust tests: `cargo test --workspace --locked`, with `SHERPA_ONNX_ARCHIVE_DIR` naming a folder with the checked sherpa-onnx static archive, `LLAMA_SERVER_ARCHIVE_DIR` one with the llama.cpp zip and `VC_REDIST_DIR` one with Microsoft's VC++ redistributable ([Build](docs/operations/build.md))
  - debug build of `target\debug\delia.exe`: `npm run tauri build -- --debug --no-bundle`
  - release build and its installer, `target\release\bundle\nsis\Delia_<version>_x64-setup.exe`: `npm run tauri build` ([Build](docs/operations/build.md#the-installer))
  - UI run check, against a test launch with the WebView2 DevTools port: `node scripts/ui-check.mjs` ([Windows](docs/platforms/windows.md#the-ui-run-check))
  - hardware tests (play audio, load models): `$env:DELIA_HW_TESTS=1; cargo test -p <crate> --locked -- --ignored --nocapture <name>` ([Hardware tests](docs/development/hardware-tests.md))
- Mac, from the repository root ([Mac](docs/platforms/mac.md)):
  - once on a fresh checkout, before any DeliaKit or Xcode build (`check-all.sh` runs them too): `python3 apps/mac/scripts/build-sherpa-diarizer.py "$PWD" "$PWD/_prive/sherpa-diarizer-build"` and `python3 -I apps/mac/scripts/fetch-llama-server.py "$PWD" "$PWD/_prive/llama-server-build"` ([Build](docs/operations/build.md#mac))
  - every check, before every pull request (there is no macOS CI): `apps/mac/scripts/check-all.sh`
  - package tests: `swift test --package-path apps/mac/Packages/DeliaCore` and `swift test --package-path apps/mac/Packages/DeliaKit`
  - the Xcode project, on a fresh checkout and after a change to `apps/mac/project.yml` or a source file added or removed: `xcodegen --spec apps/mac/project.yml`
  - an App or AppTests file added or removed: update the file list in `apps/mac/scripts/check-capture-controller.py`, or its tests never run ([Mac](docs/platforms/mac.md#build-and-run))
  - debug build of `Delia.app` into `DerivedData` in `apps/mac`: `xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build`
  - UI check, with synthetic notes and no devices, after the Debug build: `apps/mac/scripts/ui-check.sh` ([Mac](docs/platforms/mac.md#the-ui-check)); the capture and transcription run checks need real devices ([Mac](docs/platforms/mac.md#the-run-check))

## Rules

- **Identity:** `cloud.lazarev.delia`, display name `Delia`. The website's address, `https://delia.lazarev.cloud`, is allowed only as a link for readers, as in the README; code, config and tests never hold it. These are the only lazarev.cloud strings allowed in the repo; nothing else about the owner's infrastructure goes in.
- **Platforms:** Windows 11 (build 22000 or later); macOS 26.0 or later, Apple Silicon only; Linux x86_64 and ARM64, native glibc 2.39 or newer, or GNOME 51 Flatpak. Distribution and hardware qualification is recorded in `docs/platforms/linux.md`.
- **Data folder:** Windows `%LOCALAPPDATA%\cloud.lazarev.delia\`, never `%APPDATA%`; Mac `~/Library/Application Support/cloud.lazarev.delia/`; Linux `$XDG_DATA_HOME/cloud.lazarev.delia/`, falling back to `~/.local/share/cloud.lazarev.delia/` when XDG_DATA_HOME is absent, empty or relative.
- **Versions:** every dependency, toolchain and GitHub Action is the latest stable release that is at least 14 days old, checked against upstream and pinned exactly: Cargo `=x.y.z`, npm without `^` or `~`, Actions by full commit SHA with the version in a comment. High and critical security fixes are exempt from the 14-day wait; use a stable upstream release, keep exact pins, and record the advisory and validation. Never adopt a replacement package from an unknown single maintainer to fix an advisory. Each one is listed in `docs/architecture/dependencies.md` with why it is needed and when it was checked.
- **Delia's own version:** no two builds that can do different things share a number. Once a build was given to anyone, installed on the owner's PC or Mac included, its commit on `main` is tagged, `v<version>` for Windows and Linux and `mac-v<version>` for the Mac, and the first pull request that changes the app after it raises the version: the middle number for anything a user can newly do or see, the last one for fixes alone. `python tools/delia.py check` refuses a changed app under a tagged version ([Versions](docs/operations/build.md#versions)).
- **Nothing hardcoded:** identity, repo coordinates, URLs, limits and timings live in `shared/config/`. Apps read shared data at build time or from their own bundle, never from a path on the user's machine.
- **Strings:** only through `shared/strings/catalog.json` (English, Russian and Spanish), with literal keys and the generated typed accessors.
- **Local outputs:** `_prive/` is a git-ignored folder for local outputs and evidence; nothing in it is committed or copied into tracked files ([Repository areas](docs/architecture/repository.md#tools-and-automation)).
- **Secrets:** only in the OS store (Keychain, Credential Manager, Linux's Secret Service). Never in code, commands, files, logs, errors or fixtures.
- **Docs:** current state only; git keeps the history. Each doc is `# Title` plus one scope line naming its code paths. A behaviour change and its docs land in the same commit. `docs/README.md` is generated.
- **Tests:** pure rules run the shared fixtures in `shared/fixtures/`. Tests name the rules they pin (`spec: <spec> R<n>`). A bug fix starts with a failing test. Hardware tests are opt-in and marked. A fixture area that one app's tests do not read yet is listed for that app in `shared/fixtures/pending.json`; the pull request whose tests start reading it removes the entry ([The delia.py tool](docs/development/tools.md#the-fixtures-check)).
- **Commits:** small, with a plain imperative subject and no trailers. Never `--no-verify`, never force-push.
- **Line endings:** LF on every text file (`.gitattributes`); generators write LF.
- **Desktop input:** never send keyboard or mouse input to the desktop, on any host.
- **No skills:** repo knowledge lives in `docs/` and `tools/`, so every harness and every person sees the same thing.

## Anti-goals

Delia fails, even if it works, when any of these happens:
- **Data leaves the computer** beyond this list:
  - the summary request, only to the AI provider the user chose, on a click or, for a ready note, automatically for the engine the user chose while its automatic summaries switch is on (on the Mac, On this Mac and Apple's model send nothing): transcript, the user's notes, title, attendees and agenda, and for a follow-up the note's summary
  - the title request after a summary or on a click of Name the call, only to that provider: the saved summary only
  - the engine check, only to that provider: one fixed line with no call content
  - a question across calls, only to that provider: the question and, of the calls the page names before the click, their titles, starts, lengths, people, agendas, notes, summaries and, for a call without one, its transcript
  - a question about one call, only to that provider: the question and that call's title, start, length, people, agenda, notes, summary and transcript
  - a pre-meeting brief, only to that provider: the calendar meeting's title, people and agenda, and of the earlier calls with its people the page names before the click, what a question carries
  - a webhook, only to the address the user saved and only on a click: a call's title, start, length, people, agenda, notes, summary and transcript, or as a Slack message its title, start, length and summary; and on Test one fixed line with no call content
  - calendar reads, model downloads and the update check, which carry no call content
  - with the local MCP server on, what an AI app the user connected sends to its own provider
- **Telemetry** or analytics of any kind.
- **Idle CPU** beyond three background tasks: the detection poll while detection is on, the calendar refresh while a calendar is connected, and on Windows and the Mac the daily update check of a build that updates itself.
- **Acting without a click,** except:
  - opt-in automatic recording for native meeting apps
  - stopping a recording by itself at its call's end ([Meeting detection](docs/specs/detection.md) R5), and after `live.quietStopMinutes` in which, on Windows, its live transcript found no speech and, on the Mac, neither source was heard, only while meeting detection runs and finds no listed meeting app holding the microphone ([Recording and transcription](docs/specs/recording.md) R34)
  - writing a ready note's summary and title automatically: by default with an engine on this computer (`localhost` or a loopback address, and on the Mac On this Mac or Apple's on-device model), and with any other, one on the user's own network included, from the moment the user chooses that engine or saves its address, the only consents, taken when the note is saved ready, so nothing recorded before a choice is sent because of it, with Settings naming the host its calls go to at that point, unless the user turned the switch off, which stays off; a settings file from before this, naming such an engine, sends nothing by itself until then ([Summary and follow-ups](docs/specs/summary.md) R24, R25)
  - downloading, once setup is complete and while the connection is not metered, or at once after the user's Download anyway whatever the connection costs, the file the built-in engine On this PC writes with, and on the Mac, while On this Mac is the engine, chosen or by default on a Mac with the memory for it, from the end of setup's own speech downloads, while the connection is neither expensive nor constrained, or whatever it costs after Download anyway, the file it writes with, until the user removes it; making that engine the engine once that file is in place, only in a first launch's settings with no engine chosen, or after the user's Download and use, unless the user chooses an engine or removes the file first ([Summary and follow-ups](docs/specs/summary.md) R30)
  - downloading, once setup is complete and while the connection is not metered, the speech model that replaces an installed one, and then deleting the replaced one ([Speech to text](docs/specs/speech.md) R12), and the model that reads Chinese (R14)
  - on Windows and the Mac, in a build that updates itself, downloading a newer Delia signed with the owner's key, on the Mac the owner's Developer ID, while the connection is not metered and no call is on, unless the user turned the switch off, and installing it at the next launch ([Updates](docs/specs/updates.md) R1, R3, R5)
  - saving a copy of each recorded call's audio into the folder the user chose in Settings ([Recording and transcription](docs/specs/recording.md) R47)
  - Launch at login, on by default, is not an action on the user's behalf ([Guided setup](docs/specs/setup.md) R18).
- **Editing another program's files.**
- **An automatic speaker label** shown as a verified identity.
