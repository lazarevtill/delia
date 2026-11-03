# CI

What GitHub Actions runs, on which runner and when, and why only the Linux checks run on their own. Code: `.github/workflows/shared.yml`, `.github/workflows/windows.yml`, `.github/workflows/mac.yml`, `apps/windows/scripts/check-all.mjs`.

## Workflows

| Workflow | Runs on | Runner |
|---|---|---|
| `.github/workflows/shared.yml` | Every pull request, and by hand. | `ubuntu-24.04` and `ubuntu-latest` |
| `.github/workflows/windows.yml` | By hand. | `windows-latest` |
| `.github/workflows/mac.yml` | By hand. | `macos-15` |

### Shared

Two jobs, one on Python 3.9.25 and one on 3.15.2. 3.9 is the floor, because the system `python3` of macOS is 3.9; 3.15.2 is the latest stable. The 3.15.2 job runs on `ubuntu-latest`. The 3.9.25 job runs on `ubuntu-24.04`, because `ubuntu-latest` is Ubuntu 26.04 and setup-python has no Python 3.9 build for it. Each job runs the two checks that need nothing else:

1. `python -m unittest discover -s tools/tests`
2. `python tools/delia.py check`

### Windows

Node comes from `apps/windows/.nvmrc` through `actions/setup-node`, and Rust, with rustfmt and clippy, from `apps/windows/rust-toolchain.toml` through rustup, which the runner has. Then, in `apps/windows`:

1. Restore this month's Rust build cache (below).
2. Download the sherpa-onnx static archive of the version in the workflow's `env` into `$RUNNER_TEMP/sherpa`, check its sha256 and set `SHERPA_ONNX_ARCHIVE_DIR` to that folder, so the crate's build script never downloads it unchecked ([Build](build.md)).
3. `node scripts/check-all.mjs`, the same command as a local run: the shared checks, `npm ci`, `npm test`, `npx svelte-check`, `cargo fmt --check`, clippy with warnings as errors, `cargo test --workspace --locked`, which must pass at least one test in every crate, and the debug build of `delia.exe`, stopping at the first that fails.

The debug build makes a broken Tauri configuration or icon fail the run.

#### The Rust build cache

`Swatinem/rust-cache` keeps the Rust build of `apps/windows` between runs. Its key holds the month, in UTC, so the first run of each month builds from scratch and starts a new cache, and stale build output never piles up. GitHub removes a cache that no run used for 7 days, so the cache of an earlier month, and any cache between runs more than a week apart, goes on its own.

### Mac

A gate step runs first. It looks for the Mac project spec, `project.yml`, in `apps/mac/`. While the file is missing, the gate logs that there is nothing to build and every step below is skipped, so the run still succeeds. Once the file exists, the steps run in this order:

1. Test the two Swift packages, DeliaCore and DeliaKit, with `swift test --package-path`.
2. Install XcodeGen from its release zip. The job downloads the zip of the version in the workflow's `env` and checks its sha256 before it unpacks it.
3. Generate the Xcode project with `xcodegen --spec`.
4. Build the `Delia` scheme in the Debug configuration with `xcodebuild`, with code signing off.

## Why most checks run locally

The repository is private, so GitHub bills its Actions minutes against the plan's included usage, and a Windows or macOS minute costs several times a Linux minute ([Actions runner pricing](https://docs.github.com/en/billing/reference/actions-runner-pricing)). So only the Linux checks run on their own, and everything else runs on the hosts:

- Before opening a pull request that touches `apps/windows/` or `shared/`, run `node scripts/check-all.mjs` from `apps/windows` on the Windows PC; the hardware tests and the UI run check stay separate ([Windows](../platforms/windows.md)).
- The Mac session builds and tests on the owner's Mac before a change is merged.
- The Windows or Mac workflow runs by hand when a clean machine matters, as after a toolchain or dependency change: in the Actions tab, pick it and Run workflow, or run `gh workflow run windows.yml --ref <branch>` or `gh workflow run mac.yml --ref <branch>`.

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

A change is ready to merge when Shared shows `completed success` on its pull request and `node scripts/check-all.mjs` passed on the Windows PC, or the Mac checks on the Mac, for the app it touches. The same checks are listed in [Build](build.md).
