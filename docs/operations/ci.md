# CI

Understand which checks GitHub runs, which are local, and how to read a result. Start in `.github/workflows/shared.yml`.

Start from the commit you are reviewing, not the most recent workflow with a similar title. Shared jobs run Python, the repository checker and an optimized GLib security regression on Linux; the full Linux desktop workflow runs on both architectures, the Windows workflow is manual and Mac checks run on the host. A failed job with no steps does not establish which test failed.

## Workflows

| Workflow | Runs on | Runner |
|---|---|---|
| `.github/workflows/shared.yml` | Every pull request, and by hand. | `ubuntu-24.04` and `ubuntu-latest` |
| `.github/workflows/windows.yml` | By hand. | `windows-latest` |
| `.github/workflows/linux.yml` | Every pull request, and by hand. | `ubuntu-24.04` and `ubuntu-24.04-arm` |

### Shared

One matrix job has two entries: Python 3.9.25 on `ubuntu-24.04`, and Python 3.15.3 on `ubuntu-latest`. Python 3.9 is the supported floor. Each entry has a 15-minute timeout; `fail-fast: false` lets the other entry finish after a failure. Each runs:

1. `python -m unittest discover -s tools/tests`
2. `python tools/delia.py check`

A separate `glib-regression` job on `ubuntu-24.04` installs the system GLib development libraries and the repository's pinned Rust toolchain, then runs `python3 apps/linux/scripts/check-glib.py`. It builds the actual workspace-selected GLib in release mode and tests every affected string-iterator operation for RUSTSEC-2024-0429. It opens no window or device. The Python suite verifies that the lockfile has just one registry copy matching the notices.

### Linux

The native x86_64/ARM64 jobs install desktop development libraries and the pinned Node/Rust toolchains, then run `apps/linux/scripts/check-all.sh` and the private synthetic audio check. No model weights or owner audio devices are used. The full check includes the embedded frontend build, workspace tests, Clippy and optimized GLib regression. Each job has a 45-minute timeout.

On manual Linux runs, select **Build and unpack all five package formats with the checked binaries** to run `apps/linux/scripts/check-packages.sh` after the UI check. Each architecture packages the debug binaries in DEB, Arch, RPM, AppImage and Flatpak form. The check extracts each package, verifies every staged file and checks that both entry points remain executable. It uses an isolated Flatpak installation and deletes the temporary files on exit. It uploads nothing. Release builds, installation tests and physical device checks remain separate.

### Windows

Run the Windows workflow with its default settings for the desktop checks below. Select **Check the public speech corpus decoder only** when validating a change to the [meeting recipe](../development/hardware-tests.md#meeting-corpus-and-reference-comparison). That separate run checks the FFmpeg archive before extracting its executable, fetches the five pinned public audio sources and compares 55 WAV hashes. It does not run the app or upload audio. A decoder check alone does not validate the desktop build.

Node comes from `apps/windows/.nvmrc` through `actions/setup-node`, and Rust, with rustfmt and clippy, from `apps/windows/rust-toolchain.toml` through rustup, which the runner has. Python is the one the `windows-latest` image has; the workflow does not install or pin it. Then, in `apps/windows`:

1. Restore this month's Rust build cache (below).
2. Download the pinned sherpa-onnx static archive into `$RUNNER_TEMP/sherpa`, check its sha256, then unpack it. Set `SHERPA_ONNX_ARCHIVE_DIR` to that folder and `SHERPA_ONNX_LIB_DIR` to the extracted libraries after checking for `sherpa-onnx-c-api.lib`. This supplies the native files even when Cargo reuses the output of the crate's build script ([Build](build.md)).
3. Download the llama.cpp zip that `archive` of `shared/config/llama-server.json` names into `$RUNNER_TEMP/LLAMA_SERVER_ARCHIVE_DIR`, and Microsoft's VC++ redistributable that `vcRuntime.redist` names into `$RUNNER_TEMP/VC_REDIST_DIR`, check each one's sha256 and set each variable to its folder ([Build](build.md#the-llamacpp-archive)).
4. `node scripts/check-all.mjs`, the same command as a local run: `python tools/delia.py check` and the tool tests (`python -m unittest discover -s tools/tests`), `npm ci`, `npm test`, `npx svelte-check`, `cargo fmt --all --check`, clippy with warnings as errors, `cargo test --workspace --locked`, which must pass at least one test in every crate, the Debug build, then `python -I ../../tools/check-mcp-stream.py` against the built `delia-mcp.exe` in a throwaway data folder. The first failed step stops the run.
5. `python ../../tools/check-desktop-ui.py` with a disposable WebView2 profile.
6. `npm run tauri bundle -- --debug --bundles nsis --no-sign` compiles the debug installer, including the three translations and local hooks. The job fails on missing LangString warnings or an absent or empty installer. The runner uses 7-Zip to extract the seven notice and license files and compare them byte for byte with the sources. The installer stays on the runner and is never executed.

#### The Rust build cache

`Swatinem/rust-cache` caches `apps/windows -> target`, with a UTC `YYYY-MM` key added by the workflow. Cache hits, restore fallbacks and eviction are managed by the action and GitHub; the workflow does not delete old caches or enforce a clean build.

### Embedded UI on manual runs

The Windows and Linux workflows launch the built desktop app on disposable hosted runners when dispatched by hand.
`tools/check-desktop-ui.py` creates temporary settings that predate call access. Only the OS check and invitation
remain pending. It skips both audio probes and the model steps, disables meeting detection and notifications,
marks login registration complete and sets the removal marker for the local writing model.

The Windows check reads the WebView2 accessibility tree with UI Automation in `apps/windows/scripts/check-assistants.ps1`.
The Linux check starts an isolated Xvfb display before its D-Bus session so the services it starts share that display.
Xvfb keeps its state between GTK clients (`-noreset`). The check reads the WebKitGTK accessibility tree through
AT-SPI. Both checks follow the invitation and setup routes through Settings, visit the summary engine and verify
that access remains off on disk. In that empty profile the Windows check also tries ChatGPT Desktop’s Copy request
and verifies the Plugin Creator guidance. Both checks verify the VS Code profile button and invoke Copy command
for GitHub Copilot and Google Antigravity. They also invoke Copy JSON for Google Antigravity, VS Code and
Other apps. They check each set of paste instructions and
the saved on setting, revoke access through the switch and check the saved off setting.
Neither sends keyboard or mouse input, reads the clipboard, connects an assistant or uploads a screenshot.
These checks leave real devices, screen readers and installed packages to the platform checks.

## Local checks

None of the workflows has a push trigger, so a direct push to `main` does not start these checks. Windows runs only through `workflow_dispatch`; its job has a 45-minute timeout. There is no macOS CI.

- Before a pull request that touches Linux or shared Rust/Svelte code, run `apps/linux/scripts/check-all.sh` and `apps/linux/scripts/check-audio.sh` on Linux.
- Before a pull request that touches Windows or shared code, run `node scripts/check-all.mjs` on the Windows PC. Hardware tests and the note UI run check stay separate ([Windows](../platforms/windows.md)).
- Before a pull request that touches Mac or shared code, run `apps/mac/scripts/check-all.sh` on the Mac. The app run check stays separate ([Mac](../platforms/mac.md)).
- To request Windows CI, select Run workflow in Actions or use `gh workflow run windows.yml --ref <branch>`.

The workflows do not run dependency advisory audits, hardware tests or GUI checks. They do not sign, notarize, publish or deploy the app.

## What every workflow does

- `permissions: contents: read`, and `actions/checkout` does not keep the token in the checkout.
- A newly triggered run on the same ref cancels the run still in progress (`concurrency` group of workflow and ref).
- Every job has a `timeout-minutes`, so a hung job cannot use up the minutes.
- Every action is pinned by its full commit SHA, with the release in a comment. The sherpa-onnx static archive is pinned by version and sha256 in the workflow's `env`, and the llama.cpp zip and the VC++ redistributable by size and sha256 in `shared/config/llama-server.json`, which the workflow reads for their URLs and sha256, and the shell's build script checks again. Each pin is listed in [Dependencies](../architecture/dependencies.md). To update an action, find the newest stable release at least 14 days old (list releases with `gh api repos/<owner>/<repo>/releases`), resolve its tag to the commit (`gh api repos/<owner>/<repo>/git/ref/tags/<tag>`, and dereference an annotated tag), then change the SHA, the comment and the dependencies row together.

## Reading a run

1. Match the run's commit to the proposed change. A green result on a different commit does not verify this one.
2. Check the job's steps. If none ran, the status shows a failed job, not a failed assertion or an established cause. Use a readable annotation or log to distinguish infrastructure, setup, and test failures.
3. Report native results separately. A hosted Shared pass, a mock UI capture, and a check on an installed app establish different things.

```
gh run list --branch <branch> --limit 5
gh run view <id>
gh run view <id> --log-failed
```

A change is ready to merge when Shared shows `completed success` on its pull request and `node scripts/check-all.mjs` passed on the Windows PC, or `apps/mac/scripts/check-all.sh` on the Mac, for the app it touches. The same checks are listed in [Build](build.md).

## Source reference

What GitHub Actions runs, on which runner and when, and why only the Linux checks run on their own. Code: `tools/check-desktop-ui.py`, `tools/check-mcp-stream.py`, `.github/workflows/shared.yml`, `.github/workflows/linux.yml`, `apps/linux/scripts/check-all.sh`, `.github/workflows/windows.yml`, `apps/windows/scripts/check-all.mjs`, `apps/mac/scripts/check-all.sh`.
