# Build

How to build and test each app on its own host. Code: `apps/windows/`, `apps/mac/`, `tools/delia.py`.

CI runs the same commands: [CI](ci.md).

## Both apps

From the repository root, with Python 3.9 or later:

```
python tools/delia.py check
python -m unittest discover -s tools/tests
```

After a change to `shared/strings/catalog.json`, run `python tools/delia.py strings` first. [Strings](../development/strings.md) explains the generated accessors.

## Windows

The Windows PC builds `apps/windows`. It needs Windows 11, the Visual Studio C++ build tools, and rustup and Node. Node is the version in `apps/windows/.nvmrc`. Rust is the version in `apps/windows/rust-toolchain.toml`: run `rustup toolchain install` in `apps/windows` once, and rustup installs it.

From `apps/windows`:

```
npm ci
npm test
npx svelte-check
cargo test --workspace --locked
npm run tauri build -- --debug --no-bundle
```

The last command builds the front end into `dist` and then `target\debug\delia.exe` with the front end inside. A plain `cargo build` makes a `delia.exe` that loads the Vite dev server instead; use `npm run tauri dev` for that. [Windows](../platforms/windows.md) describes every command.

## Mac

A Claude Code session on the owner's Mac builds `apps/mac`. It needs macOS 15 or later, Xcode and XcodeGen; the XcodeGen version that CI uses is set in `.github/workflows/mac.yml`.

The Mac project spec and the Swift packages are not in the repository yet; `apps/mac/` holds only the generated string accessors. When they land, the build is these commands from the repository root, the ones the Mac workflow runs:

```
swift test --package-path apps/mac/Packages/DeliaCore
swift test --package-path apps/mac/Packages/DeliaKit
xcodegen --spec apps/mac/project.yml
xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug build CODE_SIGNING_ALLOWED=NO
```

`Delia.xcodeproj` is generated from `project.yml` and ignored by git.
