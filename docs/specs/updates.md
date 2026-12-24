# Updates

Bring a newer Delia to a Windows PC by itself, checked and without interrupting a call. Start in `apps/windows/shell/src/update.rs`.

Only a build made for it updates itself: one built on Windows with the update server's address (`DELIA_UPDATE_URL`) and with a public key in `shared/config/updates.json`. Every other build, and Linux and the Mac, shows its version alone and never asks a server. [Give a version out](../operations/updates.md) has the server and the release steps.

## What the user sees

- Settings begins with the version ([Guided setup](setup.md) R25). Under it: where the update is, Check for updates, and the switch "Update Delia automatically", on by default.
- Once a newer version is downloaded, Settings and the sidebar's foot offer Restart to update. Whoever does not click gets it the next time Delia starts, with the installer's small progress window, or with no window at a launch at login.
- Nothing pops up, and a recording is never interrupted.

## Rules

- **R1** Delia looks for an update at launch and then every `checkHours`, and again after `retryMinutes` when a look did not end. A look by itself waits while a call is on ([Recording and transcription](recording.md) R45) and while the connection is metered or its cost cannot be read; Check for updates looks at once whatever the connection costs, and waits only for a call. A look asks for `latest.json`, with the User-Agent of every request and nothing about the user or this PC.
- **R2** `latest.json` is `{"release", "signature"}`: `release` is a JSON text, `{"version", "windows-x86_64": {"file", "size", "sha256"}}`, and `signature` the Ed25519 signature of exactly that text, in hex. A list larger than `manifestMaxBytes`, not signed by the key of `publicKey`, or whose file name could leave its folder is refused whole. Only a version greater than the running one counts, compared number by number, so a server can never bring an older Delia back.
- **R3** The installer downloads in the background into `updates\` of the data folder, goes on from where it stopped, and counts only with the size and the sha256 the list names. A call stops it, and one the user did not ask for also stops when the connection turns metered or the switch goes off (R5); the next look goes on. At the next launch, before anything opens, Delia checks the signature and the bytes again and starts the installer, silent at a launch at login; the installer replaces the program and starts Delia as it was started. Each version is tried once by itself, so an install that did not take never repeats at every launch. The installer is deleted once its version runs.
- **R4** Restart to update quits as Quit does, saves everything first and then starts the installer. While a recording runs or is being saved it refuses and says to stop the recording first.
- **R5** With the switch off Delia neither looks nor downloads by itself, a download by itself under way stops, and Check for updates still works; an update downloaded already still installs at the next launch. Turning it on looks at once.

## Settings and defaults

`shared/config/updates.json`:

| Key | Default | Meaning |
|---|---|---|
| `publicKey` | empty | The Ed25519 public key updates are signed for, in hex. Empty: no build updates itself. |
| `checkHours` | 24 | How far apart the looks are (R1). |
| `retryMinutes` | 30 | How long after a look that did not end the next one starts (R1). |
| `manifestMaxBytes` | 65536 | The largest list read (R2). |

`autoUpdate` of `settings.json` is R5's switch.

## Fixtures

`shared/fixtures/updates/lists.json` pins R2's reading of a list, and `staged.json` holds a signed list and the bytes it names, for R3. Their keys sign nothing else.

## Code

- The list, its signature and the comparison: `apps/windows/crates/delia-net/src/update.rs`.
- The looks, the download, the install and the commands `update_get`, `update_auto_set`, `update_check` and `update_install`: `apps/windows/shell/src/update.rs`, called from `apps/windows/shell/src/lib.rs`.
- The page: `apps/windows/ui/src/components/Updates.svelte`, `apps/windows/ui/src/lib/update.ts`, and the sidebar in `apps/windows/ui/src/App.svelte`.
- The installer closes a running `delia-mcp.exe` and `llama-server.exe` first: `apps/windows/shell/installer-hooks.nsh`.
