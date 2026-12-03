# Linux

Build and test the reusable Rust backend on Linux with `apps/linux/scripts/check-backend.sh` and `apps/windows/crates/`.

Linux currently has a backend development check, not an installable Delia desktop app. The check builds and tests `delia-core`, `delia-store`, `delia-strings`, `delia-net` and `delia-mcp` from the existing Windows workspace and lockfile. It does not build the Tauri shell, open an audio device, transcribe a call, start an MCP helper or produce an installer. The implementation and distribution work still needed is in [the Linux port plan](../../plans/2026-12-03-linux.md).

## Run the backend checks

Use Linux, a C compiler and linker, Python 3, and the exact Rust version in `apps/windows/rust-toolchain.toml`, with rustfmt and Clippy. With those tools on PATH, run from the repository root:

```sh
apps/linux/scripts/check-backend.sh
```

The script runs the shared repository checks, formatting, Clippy with warnings rejected, the five crates' tests and a release build of their libraries. It uses the existing Cargo lockfile with `--locked`. It runs no hardware tests and downloads no models. On the first run Cargo can download the locked build dependencies. Outputs default to `_prive/linux/target`; an explicit `CARGO_TARGET_DIR` overrides that. No Node installation, GTK libraries, Windows SDK or sherpa-onnx archive is needed for this subset.

The backend's unit and fixture tests are in the same crates Windows tests. A passing run is evidence for those libraries on its host architecture, not for the remaining audio, speech, notes coordinator or shell crates, another distribution, or another architecture. Windows-specific sharing and file-lock tests run only on Windows; Linux tests cover its own error and advisory-lock semantics.

## Data and language

The Linux store uses an absolute `XDG_DATA_HOME` plus the identifier from `shared/config/app.json`. If that variable is missing, empty or relative, it uses an absolute HOME plus `.local/share` and the identifier. Without either absolute base it returns an error. Thus the normal folder is `~/.local/share/cloud.lazarev.delia/`. It never falls back to the working directory, LOCALAPPDATA or APPDATA. This follows the [XDG base-directory rules](https://specifications.freedesktop.org/basedir/latest/).

`DataDir::system_path` only finds the path: it creates and sweeps nothing. `DataDir::system` creates the folder and removes only Delia's stale temporary files there. Newly created Linux data folders have no group or other access; existing folders' modes are not changed. The note and settings formats are shared with Windows. Linux free-space checks use `statvfs`'s blocks available to the current user. Windows sharing-violation error numbers are never interpreted as retryable Linux errors.

The Rust strings honor `s::choose` first. Without an explicit choice, the Linux locale adapter reads the first nonempty LC_ALL, LC_MESSAGES or LANG once per process. Russian and Spanish locales select those catalog translations; C, POSIX, missing and unsupported locales select English. Tests inject locale values without modifying the process environment. The adapter does not change the process locale or start a polling task. Windows still uses `GetUserDefaultUILanguage`.

The network crate retains its HTTP and consent rules. Its Windows system-proxy feature is enabled only on Windows; Linux uses the same rustls client with the platform certificate verifier. This backend check does not implement a Linux credential store or authorize sending any saved call.

## GLib security regression

With pkg-config and the GLib development libraries installed, run `python3 apps/linux/scripts/check-glib.py`. The workspace uses the official GLib 0.18.5 source with upstream's fix for RUSTSEC-2024-0429, because the eligible GTK/Tauri chain still requires GLib 0.18. The check builds that exact dependency with optimizations enabled, verifies its source selection, and tests string iteration without a display. See [patch provenance](../../apps/windows/vendor/glib/PATCH.md). This check runs in Shared CI separately from the backend check.

## Source reference

The check is `apps/linux/scripts/check-backend.sh`. Platform boundaries are in `apps/windows/crates/delia-store/src/data_dir.rs`, `apps/windows/crates/delia-store/src/disk.rs`, `apps/windows/crates/delia-store/src/atomic.rs` and `apps/windows/crates/delia-strings/src/locale.rs`; their Cargo manifests select native dependencies by target. `tools/delialib/strings.py` generates accessors that call the locale adapter. The Windows shell and its installer remain Windows-specific.
