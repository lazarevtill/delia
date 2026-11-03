# CI

What GitHub Actions runs, on which runner and when, and why the Mac build runs only on `main` and by hand. Code: `.github/workflows/shared.yml`, `.github/workflows/windows.yml`, `.github/workflows/mac.yml`.

## Workflows

| Workflow | Runs on | Runner |
|---|---|---|
| `.github/workflows/shared.yml` | Every pull request, and every push to `main`. | `ubuntu-24.04` and `ubuntu-latest` |
| `.github/workflows/windows.yml` | A pull request, or a push to `main`, that changes `apps/windows/`, `shared/` or the workflow file. | `windows-latest` |
| `.github/workflows/mac.yml` | A push to `main` that changes `apps/mac/`, `shared/` or the workflow file, and a manual run. | `macos-15` |

### Shared

Two jobs, one on Python 3.9.25 and one on 3.15.2. 3.9 is the floor, because the system `python3` of macOS is 3.9; 3.15.2 is the latest stable. The 3.15.2 job runs on `ubuntu-latest`. The 3.9.25 job runs on `ubuntu-24.04`, because `ubuntu-latest` is Ubuntu 26.04 and setup-python has no Python 3.9 build for it. Each job runs the two checks that need nothing else:

1. `python -m unittest discover -s tools/tests`
2. `python tools/delia.py check`

### Windows

Node comes from `apps/windows/.nvmrc` through `actions/setup-node`, and Rust from `apps/windows/rust-toolchain.toml` through rustup, which the runner has. The steps run in `apps/windows`, in this order:

1. `npm ci`
2. `npm test`
3. `npx svelte-check`
4. Download the sherpa-onnx static archive of the version in the workflow's `env` into `$RUNNER_TEMP/sherpa`, check its sha256 and set `SHERPA_ONNX_ARCHIVE_DIR` to that folder, so the crate's build script never downloads it unchecked ([Build](build.md)).
5. `cargo test --workspace --locked`
6. `npm run tauri build -- --debug --no-bundle`

The last step builds the front end and a debug `delia.exe`, so a broken Tauri configuration or icon fails the run. Compiler warnings do not fail it.

### Mac

A gate step runs first. It looks for the Mac project spec, `project.yml`, in `apps/mac/`. While the file is missing, the gate logs that there is nothing to build and every step below is skipped, so the run still succeeds. Once the file exists, the steps run in this order:

1. Test the two Swift packages, DeliaCore and DeliaKit, with `swift test --package-path`.
2. Install XcodeGen from its release zip. The job downloads the zip of the version in the workflow's `env` and checks its sha256 before it unpacks it.
3. Generate the Xcode project with `xcodegen --spec`.
4. Build the `Delia` scheme in the Debug configuration with `xcodebuild`, with code signing off.

## Why the Mac build is limited

The repository is private, so GitHub bills the minutes. A macOS minute counts 10 times a Linux minute and a Windows minute twice. The Mac job therefore runs only when a change reaches `main`, and by hand:

- In the Actions tab, pick Mac and Run workflow, or run `gh workflow run mac.yml --ref <branch>`.
- The Mac session builds and tests on the owner's Mac before a change is merged, so the CI run on `main` is the second check, not the first.

## What every workflow does

- `permissions: contents: read`, and `actions/checkout` does not keep the token in the checkout.
- A newer push to the same ref cancels the run still in progress (`concurrency` group of workflow and ref).
- Every job has a `timeout-minutes`, so a hung job cannot use up the minutes.
- Every action is pinned by its full commit SHA, with the release in a comment. XcodeGen and the sherpa-onnx static archive are pinned by version and sha256. Each pin is listed in [Dependencies](../architecture/dependencies.md). To update an action, find the latest stable release (`gh api repos/<owner>/<repo>/releases/latest`), resolve its tag to the commit (`gh api repos/<owner>/<repo>/git/ref/tags/<tag>`, and dereference an annotated tag), then change the SHA, the comment and the dependencies row together.

## Reading a run

```
gh run list --branch <branch> --limit 5
gh run view <id>
gh run view <id> --log-failed
```

A change is ready to merge when every workflow that its files trigger shows `completed success`. The same checks run locally: [Build](build.md).
