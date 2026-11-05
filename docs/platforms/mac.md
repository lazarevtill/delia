# Mac

The Mac app's identity, data folder, menu-bar icon, main window, setup steps and signing, how to build, run and check it, and the measured speech reference accuracy. Code: `apps/mac/project.yml`, `apps/mac/App`, `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit`, `apps/mac/scripts/check-all.sh`.

## Identity

- The bundle identifier is `cloud.lazarev.delia` and the product name `Delia`, from `shared/config/app.json`. `apps/mac/project.yml` repeats the identifier as `PRODUCT_BUNDLE_IDENTIFIER`, and `python3 tools/delia.py check` compares them.
- The app is `Delia.app`, built for Apple Silicon only (`ARCHS = arm64`) and for macOS 26.0 or later. The `os-version` setup step checks the running macOS against `minVersions.macos` in `shared/config/setup.json`.
- The app icon is `shared/brand/icons/macos/Delia.icns`, bundled by `project.yml` straight from `shared/` and named by `CFBundleIconFile`.
- Delia is not sandboxed, so its data folder is in the user's own Application Support folder.

## Data folder

- The data folder is `~/Library/Application Support/cloud.lazarev.delia/`, created at startup, with the identifier from the bundled `app.json`.
- If it cannot be created, an alert names the folder and the macOS error, and Delia exits with code 1. A config file missing from the bundle, or a setup step list the runner rejects, shows the same alert with the error.
- It holds `setup-state.json` ([Storage](../architecture/storage.md)).
- Errors go to the unified log as error codes only, with the bundle identifier as the subsystem: `/usr/bin/log show --last 1h --predicate 'subsystem == "cloud.lazarev.delia"'`. Delia writes no log file of its own.

## The menu-bar icon

- At rest Delia is only its menu-bar icon: `LSUIElement` keeps it out of the Dock and the app switcher.
- The icon is the brand's solid tray art, `shared/brand/tray/delia-tray-solid-18.png` and `shared/brand/tray/delia-tray-solid-18@2x.png`, bundled straight from `shared/`. Xcode joins the two into one image with both resolutions, which `NSImage(named:)` loads at 18 points as a template, so macOS tints it for the menu bar.
- Its menu holds Open Delia and Quit Delia.

## The main window

- There is one window, `main`. At launch, if setup is not complete, it opens on the Setup page; otherwise only the menu-bar icon shows, and Open Delia opens the window. A window open at quit is not restored at the next launch.
- While the window is open, Delia is a regular app with a Dock icon and a menu bar. Closing the window releases its views and hides Delia, which makes the app in line before it active, and Delia leaves the Dock.
- A sidebar leads to Home, Notes and Settings, and to Setup if setup was not complete at launch; the Setup row stays until the next launch. Every page works during setup.
  - Home shows how many setup steps are done until setup is complete; a click on it opens Setup.
  - Notes says there are no notes yet.
  - Settings has a Setup section with the same step list as the Setup page: each step's state and reason, Retry and Skip on a failed step, and Run again on a done or skipped one.
- Fonts and colours are the system's, light or dark as the system is. Texts are in the system UI language ([Strings](../development/strings.md)).

## Setup on the Mac

- Two steps, both automatic: `os-version` and `disk-space` ([Guided setup](../specs/setup.md)). They start as soon as Delia does, whether the window is open or not, and run off the main thread. The state is saved after every event.
- `os-version` compares `ProcessInfo.operatingSystemVersion`, as `major.minor.patch`, with `minVersions.macos`.
- `disk-space` reads the space available for important use on the data folder's volume, which counts what macOS frees on demand, and compares it with `minFreeDiskBytes`. A shortfall shows both sizes in gigabytes, rounded down to one decimal; a read that fails shows what macOS said.
- A saved state that cannot be read is not written at that launch, so its done and skipped steps are still there at the next one.

## Signing

`apps/mac/Base.xcconfig` signs the app to run on the Mac that built it. To sign it with your own Apple Development certificate, copy `apps/mac/Signing.example.xcconfig` to `Signing.xcconfig` next to it and put your team id in it; git ignores the copy, and `Base.xcconfig` includes it when it exists. Developer ID signing and notarization are not set up.

## Build and run

Run these from the repository root. [Build](../operations/build.md) says how to install XcodeGen once.

| Command | What it does |
|---|---|
| `apps/mac/scripts/check-all.sh` | Runs every check of the repository and the Mac app and stops at the first that fails, or when a package passed no test ([Build](../operations/build.md)). Run it before every pull request: there is no macOS CI ([CI](../operations/ci.md)). |
| `swift test --package-path apps/mac/Packages/DeliaCore` | Runs the pure rules' tests, the shared setup fixtures among them. |
| `swift test --package-path apps/mac/Packages/DeliaKit` | Runs the store, audio and speech tests. |
| `swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench` | Builds the speech bench in Release ([Hardware tests](../development/hardware-tests.md)). |
| `xcodegen --spec apps/mac/project.yml` | Writes `Delia.xcodeproj` and its `Info.plist` next to `project.yml`; git ignores both. Run it after a change to `project.yml` and after adding or removing a source file. |
| `xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build` | Builds `Delia.app` into `DerivedData/Build/Products/Debug/` in `apps/mac`. |
| `open apps/mac/DerivedData/Build/Products/Debug/Delia.app` | Starts the debug build. |

After a change to `shared/strings/catalog.json`, run `python3 tools/delia.py strings` from the repository root to regenerate the string accessors.

### The run check

Started with the launch argument `-DeliaRunCheck <file>`, Delia writes the page its window shows, `home`, `notes`, `settings` or `setup`, to that file whenever the window opens or changes page, and `closed` when it closes. So the check needs no Accessibility or Screen Recording access, and it sends no input: the quit is an Apple event. From the repository root, after the debug build, with no other Delia running:

```
app=apps/mac/DerivedData/Build/Products/Debug/Delia.app
state="$HOME/Library/Application Support/cloud.lazarev.delia/setup-state.json"
report="$PWD/_prive/run-check.txt"
mkdir -p _prive
rm -f "$state" "$report"
open "$app" --args -DeliaRunCheck "$report"
```

1. Removing `setup-state.json` starts setup afresh. Within 10 s, `cat "$report"` prints `setup`, and `cat "$state"` holds `disk-space` and `os-version`, both `done`.
2. `osascript -e 'quit app "Delia"'`. Within 5 s, `pgrep -x Delia` prints nothing.
3. `rm "$report"`, then `open "$app" --args -DeliaRunCheck "$report"` again. After 10 s, `pgrep -x Delia` prints one process id and `$report` does not exist: setup is complete, so no window opened.
4. `osascript -e 'quit app "Delia"'`.

## Speech reference accuracy

Measured on this Apple Silicon Mac with macOS 27.0.1 on 2026-11-05, through Delia's 14.96 s chunks and the serialized opt-in accuracy tests ([Hardware tests](../development/hardware-tests.md)). Both Parakeet variants passed English R7, Spanish R10 and word-time R11. The Russian reference was measured with `DELIA_RUSSIAN_ENGINE=pending`; these numbers do not select a variant or a Russian engine. The Russian decision remains pending, and the Mac GigaAM engine and app transcription pipeline are not built yet.

| Variant | English WER | Spanish WER | Russian WER, measured only | English word times |
|---|---|---|---|---|
| `v3` | 0.79 % (1/126) | 1.92 % (1/52) | 3.33 % (2/60) | 126/126 matched, all 126 within 0.5 s; worst 0.29 s |
| `ultra` | 0.00 % (0/126) | 1.92 % (1/52) | 0.00 % (0/60) | 126/126 matched, all 126 within 0.5 s; worst 0.29 s |

Both variants also passed the word-order and audio-bound checks. The suite completed all four tests, two cases each, with exit 0. FluidAudio 0.18.2 loaded the pinned local sets with `.int8` encoder selection, its model hub offline and its logger silenced. No timing, memory, placement or energy result is inferred from this accuracy run.

### Evidence map

`_prive/gate/evidence.json` records these entries with their input and model-manifest hashes. Both were measured on the clean implementation commit below; a later documentation commit is not a measured implementation. All hashes here are SHA-256.

| Entry | Tested SHA | Artifact | Artifact hash |
|---|---|---|---|
| `accuracy-parakeet-coreml-v3` | `695211924b1641516a017cf3b580e8084d0b9178` | `_prive/gate/695211924b1641516a017cf3b580e8084d0b9178/accuracy.txt` | `33d24380a166d78e1a1dc8955df59a5cae5688b901fefd5f93ea79dbf02b3923` |
| `accuracy-parakeet-coreml-ultra` | `695211924b1641516a017cf3b580e8084d0b9178` | `_prive/gate/695211924b1641516a017cf3b580e8084d0b9178/accuracy.txt` | `33d24380a166d78e1a1dc8955df59a5cae5688b901fefd5f93ea79dbf02b3923` |

The preserved exit status is in `_prive/gate/695211924b1641516a017cf3b580e8084d0b9178/accuracy.exit-status.txt` (hash `9a271f2a916b0b6ee6cecb2426f0b3206ef074578be55d9bc94f6f3fe3ab86aa`). The model manifest is `shared/config/models-mac.json` (hash `846e2fd433b6c4162a7f7740c942413e00c459c37adb6a5d7a2f894b39757955`); all 21 v3 files and 18 Ultra files were verified against their pinned sizes and hashes. The speech config is `shared/config/speech.json` (hash `1b6b229056d2f25161eb29f1be4c2fbeb3eb6e53c1929c516022af9afa2da895`).

| Input | Hash |
|---|---|
| `shared/fixtures/speech/librispeech-6930-75918.wav` | `4762b621b549fbfbdafa69b19be6cd4aff10d712fc1aa88a817d0751d110af45` |
| `shared/fixtures/speech/librispeech-6930-75918.txt` | `7fab2b3ec05d78820786f74611441f0df23bbf5f155a0e08a073dc2476472d11` |
| `shared/fixtures/speech/librispeech-6930-75918.words.json` | `e8e964708962eec0a078e74ccec1fe86fab51b2382336738177ce0721026acec` |
| `shared/fixtures/speech/fleurs-es.wav` | `6ae9fae7fa641abe8c7eab1e740c3dd66bd831917a870b304b1d62a3895f4e46` |
| `shared/fixtures/speech/fleurs-es.txt` | `cf39b6a6ad2e83cc9f805edba9d8b7e9090e884320e3cd34eb6f2cbdb1ecbb1f` |
| `shared/fixtures/speech/fleurs-ru.wav` | `c3d219248edb586762cf4b13eeca0c095bbbec1923f884b1a9947dc833b648b8` |
| `shared/fixtures/speech/fleurs-ru.txt` | `3848676c26dfa9dce48accb160bc4180e73b15347ddbfdd65185ae71d9aad0fb` |
