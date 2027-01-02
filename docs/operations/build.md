# Build

Build and package the Windows, Mac or Linux app. Start in `apps/windows/`, `apps/mac/` or `apps/linux/`.

Pick the host first. Windows needs its pinned Node and Rust toolchains, the checked sherpa-onnx archive, the llama.cpp zip and Microsoft's VC++ redistributable; Mac needs Apple Silicon, the supported macOS and Xcode setup, and its diarizer build and llama.cpp's server staged before the app build. A debug launch and a signed or bundled release exercise different paths.

CI runs the shared repository checks and GLib security regression on Linux on every pull request and the Windows checks by hand; the Mac checks run only on the owner's Mac: [CI](ci.md).

## Both apps

From the repository root, with Python 3.9 or later (`python` on Windows, `python3` on the Mac):

```
python tools/delia.py check
python -m unittest discover -s tools/tests
```

After a change to `shared/strings/catalog.json`, run `python tools/delia.py strings` first. On Mac, then run `python3 apps/mac/scripts/privacy-strings.py` before XcodeGen; it updates localized InfoPlist.strings and project.yml. [Strings](../development/strings.md) explains the generated accessors.

## Versions

Windows and Linux share one version, in `apps/windows/Cargo.toml`, `package.json` and `package-lock.json`; the Mac has its own, `CFBundleShortVersionString` in `apps/mac/project.yml`. A version names one build: two builds that can do different things never share it.

1. **Raise it** in the first pull request that changes the app after a version was given out. New or changed abilities raise the middle number and set the last to 0 (0.2.0 to 0.3.0); fixes alone raise the last (0.2.0 to 0.2.1). A later pull request before the next build raises the middle one if it brings the first new ability. On Windows, `cargo update --workspace` then brings `Cargo.lock` along. For Windows and Linux, the same pull request starts the version's lines in `apps/windows/ui/src/lib/changes.ts`, each a string of the catalog that says in the user's words what is new ([Updates](../specs/updates.md) R6), and later ones add theirs; `npm test` fails for a version without any.
2. **Build** what is given out from a commit of `main`.
3. **Tag** that commit once the build is given to anyone, the owner's own computers included, and push the tag; `tools/release.py publish` does it ([Give a version out](updates.md)). By hand: `git tag v0.2.0 <commit>` for Windows and Linux, `git tag mac-v0.1.0 <commit>` for the Mac. A tag is never moved.

`python tools/delia.py check` refuses an app that differs from the tag of its own version, so `check-all.mjs` and `check-all.sh` stop a pull request that forgot step 1. Markdown, `shared/fixtures/` and the front-end tests are not the app. The check compares only with the tags of the checkout, so run `git fetch --tags` first; CI has none. No test build needs a tag.

## Linux

`apps/linux/scripts/check-all.sh` checks the full Rust/Svelte workspace with native Linux adapters. `apps/linux/scripts/build.sh` builds release `delia` and `delia-mcp` for the selected x86_64 or ARM64 target, with an embedded frontend and verified sherpa-onnx/llama.cpp archives. [Linux](../platforms/linux.md#build-and-check) lists development dependencies and cache variables; [Make packages](../platforms/linux.md#make-packages) covers `.deb`, `.pkg.tar.zst`, `.rpm`, AppImage and Flatpak staging. Build native distributable binaries on Ubuntu 24.04's glibc baseline, not a newer rolling host.

The Linux Dockerfile takes the immutable base from shared configuration. Flatpak additionally checks exact GNOME runtime/SDK commits; its runtime is independent of the native package's glibc baseline. The small `check-backend.sh` remains useful without GUI libraries. Package and test evidence stays in `_prive/`; neither data folders nor model weights enter an installer.

## Windows

The Windows PC builds `apps/windows`. It needs Windows 11; Visual Studio or its Build Tools with the "Desktop development with C++" workload, which brings the MSVC x64 linker and a Windows SDK; rustup; and Node. Node is the version in `apps/windows/.nvmrc`. Run `rustup toolchain install` once in `apps/windows` to select `rust-toolchain.toml`. The TLS library builds with the C++ tools and [uses its packaged assembly objects](https://aws.github.io/aws-lc-rs/requirements/windows.html#prebuilt-nasm-objects) on x64 when NASM is absent.

From `apps/windows`, every check of the repository and the app, in CI's order, stopping at the first that fails. It also fails when a crate of the workspace passed no test, so deleting a crate's tests can't leave the run green; `scripts/test-counts.mjs` reads that from the `cargo test` output, and `npm test` tests it. On the Python side, `unittest` of Python 3.12 or later exits with 5 when no test ran.

```
node scripts/check-all.mjs
```

It first requires `SHERPA_ONNX_ARCHIVE_DIR`, `LLAMA_SERVER_ARCHIVE_DIR` and `VC_REDIST_DIR` to be set. It does not recheck the sherpa-onnx archive's hash itself; the shell's build script checks the llama.cpp archive's and the VC++ redistributable's ([The llama.cpp archive](#the-llamacpp-archive)). It runs the shared check, then the tool tests, then:

```
npm ci
npm test
npx svelte-check
cargo fmt --all --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --locked
npm run tauri build -- --debug --no-bundle
```

The last command builds the front end into `dist` and then `target\debug\delia.exe` with the front end inside. A plain `cargo build` makes a `delia.exe` that loads the Vite dev server instead; use `npm run tauri dev` for that. [Windows](../platforms/windows.md) describes every command.

`npm test` runs only the files named in the `test` script of `apps/windows/package.json`, not every test file. A new front-end or script test that is not added there never runs, and the zero-test guard covers only the Rust crates.

Every executable of the shell crate, its tests' too, carries the app manifest `apps/windows/shell/windows-app-manifest.xml`, which asks for Common Controls 6: `apps/windows/shell/build.rs` has the linker embed it, and Tauri's build step embeds none of its own. Tauri's step alone puts it in `delia.exe` only, and a test executable whose code reaches `TaskDialogIndirect`, which only Common Controls 6 has, does not start: `STATUS_ENTRYPOINT_NOT_FOUND`.

### The installer

From `apps/windows`, `npm run tauri build` builds the release `target\release\delia.exe` and its installer, `target\release\bundle\nsis\Delia_<version>_x64-setup.exe`, with the version of `apps/windows/Cargo.toml`. The bundle settings in `shell/tauri.conf.json` make one NSIS installer (`bundle.targets`), in English, Russian and Spanish, selected by [NSIS from the Windows language](https://nsis.sourceforge.io/Docs/Chapter4.html#languages-selection). The custom pages explain that recordings, notes and settings stay unless the user opts to delete them. The [catalog generator](../development/strings.md) writes the files in `shell/installer-text/`. When updating Tauri, compare their message names and placeholders to [the CLI’s language files](https://github.com/tauri-apps/tauri/tree/tauri-cli-v2.13.1/crates/tauri-bundler/src/bundle/windows/nsis/languages). The CLI pins NSIS 3.13 and `nsis_tauri_utils` 0.6.1 ([Dependencies](../architecture/dependencies.md)). Windows CI compiles an unsigned debug installer after checking the app.

- **Install:** for the current user, with no administrator rights, into `%LOCALAPPDATA%\Delia\`, with a Start menu shortcut, which carries the identifier as its AppUserModelID, under which Windows shows Delia's notifications ([Windows](../platforms/windows.md#the-ready-notification)), and an entry in Settings, Apps, Installed apps. Installing again over it, also a newer version, replaces the program and keeps everything else, after asking to close a running Delia, and a running `delia-mcp.exe`, which the AI app that started it starts again, and `llama-server.exe` the same way (`shell/installer-hooks.nsh`). WebView2 is part of Windows 11; the installer fetches Microsoft's bootstrapper only when it is missing.
- **What it holds:** `NOTICE.md`, `LICENSE`, `LICENSE-ASSETS.md`, the icon, Unicode and AWS-LC notices under `licenses/`, and `delia.exe`, with the front end, sherpa-onnx, onnxruntime and the C runtime inside ([The sherpa-onnx archive](#the-sherpa-onnx-archive)); `delia-mcp.exe` beside it, the local MCP server, a second binary of `shell` (`src/bin`), which Tauri builds and installs with the main one (`default-run`) ([Local MCP server](../specs/mcp.md)); and the `llama` folder, llama.cpp's `llama-server.exe` with its libraries and the VC++ runtime they import, 26 files and 90,486,336 bytes, which the engine On this PC starts ([The llama.cpp archive](#the-llamacpp-archive); [Summary and follow-ups](../specs/summary.md) R28). No model is in it: guided setup downloads the speech models on the first run ([Guided setup](../specs/setup.md)), and the file the engine On this PC writes with, Gemma 4 E4B (5,154,941,280 bytes), downloads by itself once setup is complete, on a PC that can run it ([Summary and follow-ups](../specs/summary.md) R30).
- **Uninstall:** closes a running `delia-mcp.exe` as it closes Delia, then removes the program, its shortcut and its entry. Delia's data folder, `%LOCALAPPDATA%\cloud.lazarev.delia\` with the notes, the recordings and the models, stays, unless "Delete this app’s recordings, notes, settings and models" is checked, which deletes it for good. This leaves copies saved outside the app’s folders alone. Launch at login's `Run` value goes: Tauri's uninstaller removes only a value named after the product, so Delia's hook `shell/installer-hooks.nsh` (`bundle.windows.nsis.installerHooks`) removes the one named after the identifier, unless the uninstaller runs for an update. When the value was there and the data folder stays, the hook leaves `launch-at-login.removed` in it, so a Delia installed again, also by an upgrade whose installer uninstalls first, as its page suggests, registers again at its next launch ([Guided setup](../specs/setup.md) R18).
- **Not signed:** no certificate signs the installer or `delia.exe`, so Windows may warn about an unknown publisher or block the installer or app. Managed policies and Smart App Control can block execution; if blocked, leave security protections on and contact support or your IT team, or wait for a signed installer. See Microsoft's [SmartScreen reputation](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/smartscreen-reputation) and [Smart App Control FAQ](https://support.microsoft.com/en-us/windows/security/threat-malware-protection/smart-app-control-frequently-asked-questions). No workflow builds or publishes it; `tools/release.py` does, by hand ([Give a version out](updates.md)). Built without `DELIA_UPDATE_URL`, Delia has no updater.

### The sherpa-onnx archive

`delia-speech` links sherpa-onnx statically, from the prebuilt archive `sherpa-onnx-v2.0.4-win-x64-static-MT-Release-lib.tar.bz2` of the k2-fsa release. The crate's build script takes it from the folder that `SHERPA_ONNX_ARCHIVE_DIR` names; without that variable it downloads the archive itself and checks nothing. So before the first `cargo test`, download it once into a folder outside the repository, check its sha256 against [Dependencies](../architecture/dependencies.md), and set the variable for your user, in PowerShell:

```
$dir = "$HOME\sherpa-onnx"
$name = "sherpa-onnx-v2.0.4-win-x64-static-MT-Release-lib.tar.bz2"
New-Item -ItemType Directory -Force $dir
Invoke-WebRequest "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/$name" -OutFile "$dir\$name"
if ((Get-FileHash "$dir\$name").Hash -ne "E20324F24F74EFD6977B7B17BD21F0304E019C49F57F03FC81B40302C29A2BE3") { throw "Archive checksum mismatch" }
[Environment]::SetEnvironmentVariable("SHERPA_ONNX_ARCHIVE_DIR", $dir, "User")
```

A hash mismatch stops this setup before the variable is set. Open a new terminal so it sees the variable. The build copies the archive to `target\sherpa-onnx-prebuilt\` and unpacks it there, and reads the variable again only when that folder is gone. A new sherpa-onnx version needs a new archive and a new sha256, together with the crate pin.

The archive is built against the static C runtime (`/MT`), and a Rust binary links the dynamic one by default; one binary with both makes the linker warn `LNK4098: defaultlib 'LIBCMT' conflicts`. `apps/windows/.cargo/config.toml` therefore gives every binary of the workspace the same C runtime tauri-build gives `delia.exe`: the C startup and the VC runtime static, the Universal CRT dynamic. One setting covers the shell, every crate's tests and any later crate that links `delia-speech`.

### The llama.cpp archive

The shell ships llama.cpp's server, from the release zip `shared/config/llama-server.json` names under `archive`, as the Tauri resource folder `llama` (`bundle.resources` in `shell/tauri.conf.json`), not as a sidecar, so the program and its DLLs stay in one folder. The shell's build script, `apps/windows/shell/build.rs` with `build/llama_server.rs`, makes `apps/windows/shell/llama/`, which git ignores, when it is missing:

- **The zip:** from the folder `LLAMA_SERVER_ARCHIVE_DIR` names; a zip of another size or sha256 than `archive`'s fails the build. Without the variable the build fails and downloads nothing.
- **Its files:** Windows' own `tar.exe` takes out exactly the files `files` lists, each with its size and sha256: `llama-server.exe`, a 9.7 KB stub that loads `llama-server-impl.dll`, then `llama-common.dll`, `llama.dll`, `mtmd.dll`, `ggml.dll`, `ggml-base.dll`, `ggml-vulkan.dll`, the fourteen `ggml-cpu-*.dll` and `libomp.dll`. The zip's other programs and `ggml-rpc.dll` never ship.
- **The VC++ runtime:** `msvcp140.dll`, `vcruntime140.dll` and `vcruntime140_1.dll`, which those files import, out of Microsoft's Visual C++ Redistributable (x64), `vcRuntime.redist`, from the folder `VC_REDIST_DIR` names; one of another size or sha256 fails the build, and so does a missing variable. The redistributable is a WiX Burn bundle, and nothing runs or installs it: its `.wixburn` section says where its attached container starts, a cabinet, from which `tar.exe` takes the x64 runtime's cabinet (`cabinet`), and from that each file, named there with `memberSuffix` (`msvcp140.dll_amd64`). `vcRuntime.files` pins each one's size and sha256, and the build also reads each one's version resource and refuses one older than `vcRuntime.minVersion`, the newest MSVC toolset among the zip's files ([Dependencies](../architecture/dependencies.md)). The app-local copies win over a newer runtime in `System32` for `llama-server.exe` only; `delia.exe` links its C runtime statically.

It makes the folder as `llama.partial\` and renames it once every file matches, so a stopped build leaves no folder that looks done. A later build reads neither the zip nor the redistributable: it checks the folder holds exactly the pinned files, each of its size and sha256, and a runtime no older than the floor, and fails on an extra, missing or changed file until the folder is removed. After a pin change, remove `apps/windows/shell/llama/` and build again. Tauri's build step copies the folder beside the binary, into `target\<profile>\llama\`, and the installer puts it in `llama\` of the install folder.

Fetch the zip and the redistributable once, each into a folder outside the repository, and set the variables for your user, from the repository root in PowerShell. A hash mismatch, or a redistributable that Microsoft Corporation did not sign, stops it before its variable is set:

```
$c = Get-Content -Raw shared\config\llama-server.json | ConvertFrom-Json
foreach ($f in @(@($c.archive, "llama-server", "LLAMA_SERVER_ARCHIVE_DIR"), @($c.vcRuntime.redist, "vc-redist", "VC_REDIST_DIR"))) {
  $a, $dir, $variable = $f[0], "$HOME\$($f[1])", $f[2]
  New-Item -ItemType Directory -Force $dir
  Invoke-WebRequest $a.url -OutFile "$dir\$($a.name)"
  if ((Get-FileHash "$dir\$($a.name)").Hash -ne $a.sha256) { throw "$($a.name): checksum mismatch" }
  if ($variable -eq "VC_REDIST_DIR") {
    $s = Get-AuthenticodeSignature "$dir\$($a.name)"
    if ($s.Status -ne "Valid" -or $s.SignerCertificate.Subject -notlike "CN=Microsoft Corporation,*") { throw "$($a.name): not signed by Microsoft" }
  }
  [Environment]::SetEnvironmentVariable($variable, $dir, "User")
}
```

Open a new terminal so it sees the variables. A new llama.cpp release needs a new `archive` and new `files` pins in the config, its files' imports checked again and `vcRuntime.minVersion` raised to the newest MSVC toolset among them; a new redistributable needs new `vcRuntime` pins, its `cabinet` read from the bundle's manifest, and its version at least that floor ([Dependencies](../architecture/dependencies.md)).

## Mac

The owner's Mac builds `apps/mac`. It needs:

- macOS 26 or later on Apple Silicon.
- A full Xcode, not only the Command Line Tools, as the active developer directory (`xcode-select -p` names the Xcode app), with Swift 6.4 or later and the macOS 27 SDK or later. `apps/mac/App/AppleTextModel.swift` compiles FoundationModels API that exists only from macOS 27. No exact Xcode is pinned ([Dependencies](../architecture/dependencies.md)).
- A `python3` whose `tarfile` has extraction filters, for `apps/mac/scripts/build-sherpa-diarizer.py` and `apps/mac/scripts/fetch-llama-server.py`: 3.12 or later, or 3.9.17, 3.10.12 or 3.11.4 or later. `python3 -c "import tarfile; tarfile.data_filter"` fails on a python3 without them.
- XcodeGen at the pinned version, installed once with Homebrew and pinned so that `brew upgrade` leaves it as it is:

```
brew install xcodegen
brew pin xcodegen
xcodegen --version
```

`xcodegen --version` must print the XcodeGen version in [Dependencies](../architecture/dependencies.md).

Homebrew installs only its current XcodeGen. When it prints another version, take that version's `xcodegen.zip` from XcodeGen's GitHub releases and check its sha256 against the digest GitHub lists for the asset. Unpack it outside the repository and keep the folder whole, because `bin/xcodegen` reads its presets from `share/xcodegen` beside it. Then put that `bin` folder first on PATH. From the repository root, `v` takes the pinned version from `apps/mac/scripts/check-all.sh`:

```
v=$(sed -n 's/^xcodegen_version=\([^ ]*\).*/\1/p' apps/mac/scripts/check-all.sh)
curl -L -o ~/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/download/$v/xcodegen.zip
shasum -a 256 ~/xcodegen.zip
unzip -d ~/xcodegen-$v ~/xcodegen.zip
export PATH="$HOME/xcodegen-$v/xcodegen/bin:$PATH"
xcodegen --version
```

A maintainer who wants new terminals to find this XcodeGen can add the export line to their own shell profile, from the shell that set `v`, which writes the version out; an agent leaves the profile alone:

```
echo "export PATH=\"\$HOME/xcodegen-$v/xcodegen/bin:\$PATH\"" >> ~/.zshrc
```

A newer release moves the pin only once it is at least 14 days old: `xcodegen_version` in `apps/mac/scripts/check-all.sh` and the XcodeGen row of [Dependencies](../architecture/dependencies.md) change together.

From the repository root, every check of the repository and the Mac app, stopping at the first that fails. It also fails when a package, the controller host or a startup suite passed no test or ended without its run's summary, so deleting tests or a test process that exits early can't leave the run green, and when `xcodegen --version` names another version.

```
apps/mac/scripts/check-all.sh
```

After the tool tests and shared check, the script runs the commands below. It measures the 100,000-item list parser in its own DeliaCore pass to avoid contention with the other tests. Both passes must run tests and the parser keeps its 0.5-second CPU limit.

```
python3 apps/mac/scripts/build-sherpa-diarizer.py "$PWD" "$PWD/_prive/sherpa-diarizer-build"
python3 -I apps/mac/scripts/fetch-llama-server.py "$PWD" "$PWD/_prive/llama-server-build"
list_timing=aHundredThousandItemListIsReadAtOnce
swift test --package-path apps/mac/Packages/DeliaCore --skip "$list_timing"
swift test --package-path apps/mac/Packages/DeliaCore --filter "$list_timing"
swift test --package-path apps/mac/Packages/DeliaKit
python3 apps/mac/scripts/check-audio-rt.py --self-test
python3 apps/mac/scripts/check-capture-controller.py --experimental-maximum-parallelization-width 8 --skip "$timing" --then --filter "$timing"
python3 apps/mac/scripts/privacy-strings.py
xcodegen --spec apps/mac/project.yml
xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build
python3 apps/mac/scripts/check-mcp-helper.py Debug
python3 apps/mac/scripts/check-llama-server.py Debug
```

The first command builds `apps/mac/Packages/DeliaKit/Frameworks/SherpaDiarizationC.xcframework`, the diarizer's sherpa-onnx static libraries, which SwiftPM needs before it can resolve DeliaKit, so a fresh checkout runs it, or `check-all.sh`, before any other DeliaKit or Xcode build. It downloads the release archive and the C header named in `shared/config/sherpa-diarizer-mac.json` into the ignored `_prive/sherpa-diarizer-build/`, checks each one's size and SHA-256, checks the archive holds exactly its thirteen libraries, joins them with `libtool` into one static library and wraps it with the header and a module map using `xcodebuild -create-xcframework`. It writes `sherpa-diarizer-build.json` beside the framework: the version and the SHA-256 of each of its files. A later run never rebuilds: it succeeds when the framework's files match that receipt and fails otherwise, until `apps/mac/Packages/DeliaKit/Frameworks` is removed; after a pin change, remove it and run the script again. A cached download that does not match fails until it is removed from `_prive/sherpa-diarizer-build/`. Git ignores the folder; nothing in it is committed. It needs no privileges.

The second stages llama.cpp's server in `apps/mac/Vendor/llama`, which the app's build copies into `Delia.app/Contents/Helpers/llama`, so a fresh checkout runs it, or `check-all.sh`, before `xcodegen`, which fails while the folder is missing. It downloads the release tarball `shared/config/llama-server-mac.json` names under `archive`, `llama-b12359-bin-macos-arm64.tar.gz`, over https only into the ignored `_prive/llama-server-build/`, reading at most one byte past its pinned size, as a `.part` file that takes the tarball's name only once its size and SHA-256 match, so a stopped download is fetched again; it reads nothing in it before then. It extracts it with `tarfile`'s `data` filter, which refuses a member outside the extraction folder, an absolute path and a link leaving it, and copies only the eleven files `files` pins, each checked by size and SHA-256, under the name each library is loaded by: `llama-server`, a 50 KB program that loads `libllama-server-impl.dylib`, then `libllama-common.1.dylib`, `libllama.1.dylib`, `libmtmd.1.dylib`, `libggml.1.dylib`, `libggml-base.1.dylib`, `libggml-cpu.1.dylib`, `libggml-blas.1.dylib`, `libggml-metal.1.dylib` and `libggml-rpc.1.dylib`, 31.6 MB in all. Each finds the others through its one rpath, `@loader_path`, so the files are copied as they are, with no links and no change; the tarball's other programs and libraries stay out. It takes the tarball's `LICENSE` too, llama.cpp's MIT copyright and permission notice, pinned by size and SHA-256 under `license`, as `apps/mac/Vendor/llama.cpp-LICENSE.txt` beside the folder, so the folder holds only the program and its libraries. It makes the folder under a temporary name and renames it once every file matches, then writes the receipt `apps/mac/Vendor/llama-server-build.json` beside it: the version and the SHA-256 of each file and of the licence. A later run reads no tarball: it succeeds when the folder holds exactly those files and the licence is there, each matching the pins and the receipt, and fails otherwise, until `apps/mac/Vendor/llama`, the licence and the receipt are removed. A cached tarball that does not match fails until it is removed from `_prive/llama-server-build/`. A new llama.cpp release needs new `version`, `published`, `eligible`, `folder`, `archive`, `files` and `license` pins, its files' `otool -L` checked again, and the staged folder, the licence, the receipt and `DerivedData` in `apps/mac` removed, since Xcode's copy never deletes a file an earlier build copied in. Git ignores `apps/mac/Vendor/`. It needs no privileges and runs nothing it downloaded.

The package tests remain mandatory. The controller checker copies actual app controllers/accessors and app tests into a temporary SwiftPM package; injected devices exercise real note persistence without launching AppKit or touching application data. It runs in two passes of that one package and build (`--then`): every test but those that time the main actor or catch an animation frame (`timing`), at most 8 at a time, since a time limit counts from a test's start and they share one main actor, then those alone, since beside the others they miss their moment; each pass must print its own passed run summary. The privacy generator writes NSMicrophoneUsageDescription, NSAudioCaptureUsageDescription and NSCalendarsFullAccessUsageDescription, the calendar's one dialog's sentence (`calendar.usage-mac`), into project.yml and localized InfoPlist.strings from the catalog, immediately before XcodeGen. `check-audio-rt.py` builds every dedicated real-time C object in Debug and Release and runs `nm -u -j` before linking or dead stripping. Only `_memcpy`, `___memcpy_chk`, `_mach_absolute_time` and `_mach_continuous_time` are allowed; control-thread allocation is a separate target. The mandatory self-test builds malloc, external `musttail` helper and real Swift `@_cdecl` export call variants in both configurations: all six must fail the same checker for their expected symbol. A compile/tool failure does not count as rejection. Objects, symbol listings, checker logs, tail assembly/relocations and Swift export evidence are saved under `_prive/capture/rt/`.

It then builds the standalone `StartupTests` bundle in Debug and Release with `xcodebuild build-for-testing` and runs each with `xcrun xctest`, enforcing a nonzero Swift Testing result. Finally it builds the Release app. After each app build, `check-mcp-helper.py` runs that build's helper for AI apps over a check folder ([Mac](../platforms/mac.md#the-helper-for-ai-apps)), and `check-llama-server.py` checks that build's `Contents/Helpers/llama`: exactly the pinned files, each a regular file for arm64 alone, signed as the app is, not with the linker's ad-hoc signature it came with, and passing `codesign --verify --strict`; every `@rpath/` library `otool -L` names is one of them and every other is macOS's own; the app passes `codesign --verify --deep --strict`; and `llama-server --version` exits 0 and names the pinned build, which loads every library and needs no model and no network; and `NOTICE.md` and `LICENSE-ASSETS.md` in `Contents/Resources/` match the checkout and `llama.cpp-LICENSE.txt` there has the pinned SHA-256. The isolated process checks stay separate: `python3 apps/mac/scripts/instance-check.py` requires both app builds and no Delia already running.

The script verifies XcodeGen after the package tests and before generating the project. It does not pin or verify the selected Xcode or Swift compiler. The packages build and test on their own, reading `shared/` from the checkout. The app bundles the JSON files of `shared/config/` and the brand art straight from `shared/`, through `project.yml`, and `NOTICE.md`, the notices and licences of the code it ships, llama.cpp's among them, as `Contents/Resources/NOTICE.md`, with `LICENSE-ASSETS.md` beside it for the brand art and llama.cpp's own copyright and permission notice, the staged `apps/mac/Vendor/llama.cpp-LICENSE.txt`, as `Contents/Resources/llama.cpp-LICENSE.txt`. `Delia.app` also holds `Contents/MacOS/delia-mcp`, the helper AI apps start for the local MCP server, a second target of `project.yml` that the app's build makes, copies beside the app's executable and signs as it signs the app ([Local MCP server](../specs/mcp.md)). It holds llama.cpp's server in `Contents/Helpers/llama` too, the files `project.yml` copies there from `apps/mac/Vendor/llama`, each signed as the app is (`CodeSignOnCopy`); the engine On this Mac starts it. `Delia.xcodeproj` and its `Info.plist` are generated, and git ignores them and `DerivedData`. [Mac](../platforms/mac.md) describes every command and the run check.

The two measurement benches are executable products of `apps/mac/Packages/DeliaKit` that the app never links: `delia-speech-bench` builds with `swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench`, and `delia-transcription-bench` needs `-Xswiftc -DDELIA_MEASUREMENTS` as well (`swift build --package-path apps/mac/Packages/DeliaKit -c release -Xswiftc -DDELIA_MEASUREMENTS --product delia-transcription-bench`), because it uses capture's `CaptureReplay`, which a Release build compiles only with that flag. [Hardware tests](../development/hardware-tests.md#mac-transcription-bench).

## Source reference

How to build and test each app on its own host. Code: `apps/linux/scripts/`, `apps/windows/`, `apps/windows/shell/build.rs`, `apps/windows/shell/build/llama_server.rs`, `shared/config/llama-server.json`, `apps/mac/`, `apps/mac/scripts/build-sherpa-diarizer.py`, `apps/mac/scripts/fetch-llama-server.py`, `apps/mac/scripts/check-llama-server.py`, `shared/config/llama-server-mac.json`, `tools/delia.py`.
