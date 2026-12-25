# Updates

Bring a newer Delia to a Windows PC or a Mac by itself, checked and without interrupting a call. Start in `apps/windows/shell/src/update.rs` or `apps/mac/App/Updates.swift`.

Only a build made for it updates itself: one built with the update server's address (`DELIA_UPDATE_URL`) and, on Windows, with a public key in `shared/config/updates.json`, on the Mac, signed with the owner's Developer ID. Every other build, and Linux, shows its version alone and never asks a server. [Give a version out](../operations/updates.md) has the server and the release steps.

## What the user sees

- Settings begins with the version ([Guided setup](setup.md) R25). Under it: where the update is, Check for updates, and the switch "Update Delia automatically", on by default.
- Once a newer version is downloaded, Settings and the sidebar's foot offer Restart to update. Whoever does not click gets it the next time Delia starts, on Windows with the installer's small progress window, or with no window at a launch at login; on the Mac with no window, a few seconds before Delia's icon shows.
- Nothing pops up, and a recording is never interrupted.
- A Mac's Delia that cannot replace itself where it is, as on its disk image or in a folder the user cannot change, says in Settings to move it (`update.move-mac`) and looks for nothing.

## Rules

- **R1** Delia looks for an update at launch and then every `checkHours`, and again after `retryMinutes` when a look did not end. A look by itself waits while a call is on ([Recording and transcription](recording.md) R45) and while the connection is metered or its cost cannot be read; Check for updates looks at once whatever the connection costs, and waits only for a call. A look asks for `latest.json`, with the User-Agent of every request and nothing about the user or this PC.
  - Mac: it asks for `latest-mac.json`; a connection that is expensive or constrained counts as metered; and a look due while the Mac sleeps runs once it wakes.
- **R2** `latest.json` is `{"release", "signature"}`: `release` is a JSON text, `{"version", "windows-x86_64": {"file", "size", "sha256"}}`, and `signature` the Ed25519 signature of exactly that text, in hex. A list larger than `manifestMaxBytes`, not signed by the key of `publicKey`, or whose file name could leave its folder is refused whole. Only a version greater than the running one counts, compared number by number, so a server can never bring an older Delia back.
  - Mac: `latest-mac.json` is `{"version", "macos-arm64": {"file", "size", "sha256"}}`, with the Mac's own version and no signature of its own, as the disk image it names carries one. The image, before anything opens it, and the app in it each count only when their signature is whole and meets what the running Delia's own signature requires (its designated requirement): Delia's identifier and the same Developer ID team, the words macOS keeps its microphone, call's sound and calendar permissions by, so an update never loses them. The app must name the version the list names. An image that does not pass is deleted, and that look has ended, so it is not downloaded again before the next one, a day later.
- **R3** The installer downloads in the background into `updates\` of the data folder, goes on from where it stopped, and counts only with the size and the sha256 the list names. A call stops it, and one the user did not ask for also stops when the connection turns metered or the switch goes off (R5); the next look goes on. At the next launch, before anything opens, Delia checks the signature and the bytes again and starts the installer, silent at a launch at login; the installer replaces the program and starts Delia as it was started. Each version is tried once by itself, so an install that did not take never repeats at every launch. The installer is deleted once its version runs.
  - Mac: the installer is a disk image. At the next launch, once no other Delia runs and before the data folder is read, Delia opens the image unseen, copies its app beside itself, checks it (R2) and exchanges the two in one step, then goes on as the new version in the same process, so a file it was opened with still arrives. A step that fails leaves the app as it was, and Delia starts as usual.
- **R4** Restart to update quits as Quit does, saves everything first and then starts the installer. While a recording runs or is being saved it refuses and says to stop the recording first.
  - Mac: Delia opens again by itself once it has quit, and that launch installs the update, also one an earlier launch tried.
- **R5** With the switch off Delia neither looks nor downloads by itself, a download by itself under way stops, and Check for updates still works; an update downloaded already still installs at the next launch. Turning it on looks at once.

## Settings and defaults

`shared/config/updates.json`:

| Key | Default | Meaning |
|---|---|---|
| `publicKey` | the owner's key | The Ed25519 public key Windows' updates are signed for, in hex. Empty, no Windows build updates itself. The Mac does not read it. |
| `checkHours` | 24 | How far apart the looks are (R1). |
| `retryMinutes` | 30 | How long after a look that did not end the next one starts (R1). |
| `manifestMaxBytes` | 65536 | The largest list read (R2). |

`shared/config/updates-mac.json` has `toolSeconds` 60, how long the Mac's `hdiutil` may take to open or close the image (R3), and `reopenPollSeconds` 0.2, how often the Mac looks whether Delia has quit before it opens it again (R4).

`autoUpdate` of `settings.json` is R5's switch.

## Fixtures

`shared/fixtures/updates/lists.json` pins R2's reading of a list, Windows' under `lists` and the Mac's under `macLists`, and the comparison of versions for both; `staged.json` holds a signed list and the bytes it names, for Windows' R3. Their keys sign nothing else.

## Code

- The list, its signature and the comparison: `apps/windows/crates/delia-net/src/update.rs`.
- The looks, the download, the install and the commands `update_get`, `update_auto_set`, `update_check` and `update_install`: `apps/windows/shell/src/update.rs`, called from `apps/windows/shell/src/lib.rs`.
- The page: `apps/windows/ui/src/components/Updates.svelte`, `apps/windows/ui/src/lib/update.ts`, and the sidebar in `apps/windows/ui/src/App.svelte`.
- Mac: the list and the comparison in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Release.swift`; its GET and the image's download in `apps/mac/Packages/DeliaKit/Sources/DeliaNet/UpdateList.swift` and `ModelDownloader.swift`; the looks, Restart to update and the rows of Settings and the sidebar in `apps/mac/App/Updates.swift`; the folder, the signature and the install in `apps/mac/App/UpdateFolder.swift`; called from `apps/mac/App/DeliaApp.swift`. Tested in `apps/mac/AppTests/UpdatesTests.swift` over an image the test makes; a real signed update is an owner check ([Mac](../platforms/mac.md#owner-checks)).
- The installer closes a running `delia-mcp.exe` and `llama-server.exe` first: `apps/windows/shell/installer-hooks.nsh`.
