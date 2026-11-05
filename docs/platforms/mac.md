# Mac

The Mac app's identity, data folder, menu-bar icon, main window, setup steps and signing, and how to build, run and check it. Code: `apps/mac/project.yml`, `apps/mac/App`, `apps/mac/Packages/DeliaCore`, `apps/mac/Packages/DeliaKit`, `apps/mac/scripts/check-all.sh`.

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

Home has no content after setup completes. The app has no recording, transcription, model download, note storage or export implementation.

## Setup on the Mac

- Two steps, both automatic: `os-version` and `disk-space` ([Guided setup](../specs/setup.md)). They start as soon as Delia does, whether the window is open or not, and run off the main thread. After every event, the main actor attempts to save the state synchronously. A save error is logged and does not roll back the runner.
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
| `swift test --package-path apps/mac/Packages/DeliaKit` | Runs the store tests. |
| `xcodegen --spec apps/mac/project.yml` | Writes `Delia.xcodeproj` and its `Info.plist` next to `project.yml`; git ignores both. Run it after a change to `project.yml` and after adding or removing a source file. |
| `xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build` | Builds `Delia.app` into `DerivedData/Build/Products/Debug/` in `apps/mac`. |
| `open apps/mac/DerivedData/Build/Products/Debug/Delia.app` | Starts the debug build. |

After a change to `shared/strings/catalog.json`, run `python3 tools/delia.py strings` from the repository root to regenerate the string accessors.

### The run check

Started with the launch argument `-DeliaRunCheck <file>`, Delia writes the page its window shows, `home`, `notes`, `settings` or `setup`, to that file whenever the window opens or changes page, and `closed` when it closes. So the check needs no Accessibility or Screen Recording access, and it sends no input: the quit is an Apple event. The check uses the real Application Support folder and replaces its setup state. Run it in a test macOS user account. From the repository root, after the debug build, with no other Delia running:

```
app=apps/mac/DerivedData/Build/Products/Debug/Delia.app
state="$HOME/Library/Application Support/cloud.lazarev.delia/setup-state.json"
report="$PWD/_prive/run-check.txt"
mkdir -p _prive
rm -f "$state" "$report"
open "$app" --args -DeliaRunCheck "$report"
```

1. Removing `setup-state.json` starts setup afresh. With enough disk space on a supported OS, within 10 s, `cat "$report"` prints `setup`, and `cat "$state"` holds `disk-space` and `os-version`, both `done`.
2. `osascript -e 'quit app "Delia"'`. Within 5 s, `pgrep -x Delia` prints nothing.
3. `rm "$report"`, then `open "$app" --args -DeliaRunCheck "$report"` again. After 10 s, `pgrep -x Delia` prints one process id and `$report` does not exist: setup is complete, so no window opened.
4. `osascript -e 'quit app "Delia"'`.
