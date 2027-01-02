# Linux

Build, package and validate the Linux Rust/Svelte app in `apps/windows/` with the native adapters and scripts in `apps/linux/`.

Linux shares the Rust workspace, Svelte pages, note format, model manifests and lockfile with Windows. `apps/windows/` remains the source location; `apps/linux/` owns Linux build, packaging and integration checks. The desktop app builds for x86_64 and ARM64 (`aarch64-unknown-linux-gnu`). It does not use Wine.

## Packages and compatibility

The native release baseline is Ubuntu 24.04, glibc 2.39. Package architecture is checked from both ELF binaries before staging. Each package includes `delia`, `delia-mcp`, the verified architecture-specific llama.cpp server and libraries, an application-menu entry, icon and notices. Model weights download during setup and are not inside installers. Uninstalling a package does not delete notes or settings.

| Distribution | Format | Qualification |
| --- | --- | --- |
| Arch / Manjaro | `.pkg.tar.zst` | Native x86_64 build and tests on Manjaro; install, library resolution, server launch and uninstall in an Arch container. |
| Ubuntu 24.04 / 26.04 | `.deb` | x86_64 package installation and runtime checks; the Ubuntu 24.04 desktop renders in a private Xvfb display. |
| Debian 13 | `.deb` | x86_64 install, library resolution, server launch and uninstall in a clean container. |
| Fedora 45 | `.rpm` | x86_64 install, library resolution, server launch and uninstall in a container; dependency providers include FFmpeg. |
| openSUSE Tumbleweed | `.rpm` | The same x86_64 RPM passes installation and library/server checks in this rolling distribution. This does not qualify Leap's older glibc. |
| Portable desktop | `.AppImage` | x86_64 and ARM64, with Ubuntu-baseline WebKitGTK, media tools, plugins and dependent libraries; requires glibc 2.39 or newer and the desktop's matching graphics libraries/drivers. Extraction mode works without FUSE. |
| Flatpak | `.flatpak` | x86_64 and ARM64 local bundles on GNOME 51. The build verifies the runtime/SDK commits in `shared/config/flatpak.json`. This is not a Flathub publication. |

All five formats are built for ARM64 as distinct binaries. Ubuntu 24.04 CI passes the desktop build, workspace tests, Clippy and private synthetic audio checks on native x86_64 and ARM64 runners. The ARM64 backend and packaged MCP/helper server also run through QEMU. Hosted runners and emulation do not qualify real ARM desktop interaction, audio devices or inference. Distro-image digests used for local checks are in `shared/config/linux-validation.json`. Package outputs and logs stay under `_prive/` and are not committed. Check `SHA256SUMS` before installing a locally produced artifact.

Install native packages through the distribution's package manager so it resolves dependencies: `sudo pacman -U ./delia-*.pkg.tar.zst`, `sudo apt install ./delia_*_amd64.deb` (or `arm64`), `sudo dnf install ./delia-*.rpm`, or `sudo zypper install ./delia-*.rpm`. The initial local packages are unsigned. For an AppImage, make it executable and launch it; `APPIMAGE_EXTRACT_AND_RUN=1` selects extraction when FUSE is unavailable. Flatpak uses `flatpak install --user ./Delia-*.flatpak` and `flatpak run cloud.lazarev.delia`.

## Build and check

Use the exact Rust and Node versions in `apps/windows/rust-toolchain.toml` and `apps/windows/.nvmrc`. Python 3.9 or newer drives repository checks and verified downloads. The desktop needs GTK 3, WebKitGTK 4.1, ALSA/PulseAudio, OpenSSL and Vulkan development packages, a C/C++ compiler, pkg-config and FFmpeg/FFprobe. `apps/linux/Dockerfile` lists the Ubuntu packages; its base image is passed from `shared/config/linux.json` rather than a floating tag. Arch equivalents include `base-devel`, `webkit2gtk-4.1`, `alsa-lib`, `libpulse`, `libayatana-appindicator`, `openssl`, `vulkan-headers`, `vulkan-icd-loader`, `ffmpeg` and `pkgconf`.

From the repository root:

```sh
apps/linux/scripts/check-all.sh
apps/linux/scripts/build.sh
```

The full check runs the repository and Python checks, frontend tests/type checking/build, workspace formatting, Clippy, Rust tests, embedded-frontend desktop build, isolated [MCP stream checks](../specs/mcp.md#fixtures) and optimized GLib regression. Hardware and model tests remain opt-in. The build fetches and verifies sherpa-onnx, builds the frontend with `npm ci`, then release-builds both executables with `custom-protocol`. Never distribute a Cargo build without this feature: otherwise the webview expects the development server.

`CARGO_TARGET_DIR` defaults to `_prive/linux/target`. Archive cache variables are `SHERPA_ONNX_ARCHIVE_DIR` and `LLAMA_SERVER_ARCHIVE_DIR`. `DELIA_LINUX_ARCH=aarch64` selects the ARM target; cross-compiling additionally requires the Rust target, cross compiler/linker and target pkg-config libraries. On a native ARM host, those overrides are unnecessary. The verified archives and per-file llama.cpp allowlist are in `shared/config/sherpa-linux.json` and `shared/config/llama-server-linux.json`. A bad hash or wrong ELF architecture fails packaging.

`apps/linux/scripts/check-backend.sh` remains a smaller five-crate check for machines without desktop libraries. It does not claim to build the desktop.

## Make packages

To check all five package formats on a native Ubuntu 24.04 runner, use the optional [Linux workflow check](../operations/ci.md#linux) or run `apps/linux/scripts/check-packages.sh` after `check-all.sh`. It uses the debug build, installs GNOME's runtime and SDK under a temporary directory and checks the extracted files against the original stage. It needs the tools below plus `rpm2cpio`, `cpio`, `flatpak`, `ostree`, `squashfs-tools` and the base and good GStreamer plug-ins.

After a release build, stage a fresh directory, then package it. Paths below use the build script's defaults:

```sh
python3 apps/linux/scripts/package.py stage --arch x86_64 \
  --bin-dir _prive/linux/target/x86_64-unknown-linux-gnu/release \
  --stage _prive/linux/stage-x86_64
python3 apps/linux/scripts/package.py deb --arch x86_64 --stage _prive/linux/stage-x86_64
python3 apps/linux/scripts/package.py arch --arch x86_64 --stage _prive/linux/stage-x86_64
python3 apps/linux/scripts/package.py rpm --arch x86_64 --stage _prive/linux/stage-x86_64
```

Use `aarch64` and its binary directory for ARM64; cross staging needs `--strip aarch64-linux-gnu-strip`. Native packaging needs `dpkg-deb`, `tar`, `zstd` and `rpmbuild`. Metadata and dependencies are generated from shared configuration. No installation hook opens the app or removes user data. `apps/linux/scripts/appimage.py --stage … --arch … --output …` runs in the matching Ubuntu-baseline filesystem and bundles the dependency closure, WebKit subprocesses and GStreamer plugins. Its appimagetool and runtime downloads are size/hash checked against `shared/config/appimage.json`; no moving continuous build is downloaded. WebKit's compiled subprocess directory is relocated in the packaged library without changing ELF offsets; its original and relocated hashes are retained in the AppDir. glibc and the EGL/OpenGL/DRM/Wayland driver stack come from the host, so the package does not combine older bundled graphics loaders with newer host drivers. Distro copyright files and the exact runtime package inventory are retained with the notices.

Flatpak is a separate step. Set `FLATPAK_USER_DIR` to an isolated build installation, install the runtime and SDK for the target architecture, and select their exact configured commits with `flatpak update --commit=…` before building. `package.py flatpak` refuses any different commit. `flatpak-libs.py` supplies only optional AppIndicator libraries absent from that runtime; pass its output using `--extra-libs`. The bundle uses GNOME's FFmpeg and WebKitGTK. When validating an already pinned installation, install the app bundle with `--no-deps` so Flatpak does not update the test runtime. Normal user installations follow Flatpak's runtime updates.

The assistant page uses the same [call access rules](../specs/mcp.md) as Windows. The ChatGPT Desktop plugin row is absent on Linux. Google Antigravity offers Copy JSON and Copy command on all Linux builds. The user can run the command on the host after reviewing the replacement warning. GitHub Copilot, Codex and clients that accept a local MCP entry remain available. Native packages look for executables on `PATH`. The program runs with its own folder first on its search path, so a chosen program can find a runtime installed beside it. AppImage and Flatpak provide a quoted command for Claude Code, Codex and GitHub Copilot to paste into a terminal on the host. With a native package, Connect uses Copilot CLI and leaves an existing Copilot entry alone. VS Code offers Copy JSON for the personal Copilot configuration and Open profile setup for older setups. The Codex command can replace a `delia` entry and reset its settings. In native packages Connect checks for a Codex entry first and offers Replace entry separately if found. Claude Desktop offers Copy JSON first for local setup, then Open draft and Copy request for optional help. For clients that accept `mcpServers` JSON, Other apps copies the helper command, including the arguments for this package.

AppImage AI-client setup invokes the persistent image with its configured `--mcp` entry point. AppRun starts the bundled stdio helper directly, without GTK or a display, so its setup remains usable after the desktop's temporary mount disappears. Copied command paths are shell-quoted; JSON and install links retain their argument arrays. A kept extracted AppDir uses its AppRun for AI clients and autostart.

## Desktop and audio behavior

PipeWire's PulseAudio compatibility service, or PulseAudio itself, provides separate streams for the physical microphone and the default output sink's monitor. A monitor is never offered as a microphone. Native source/sink/server events refresh device state; capture-session events identify microphone holders by their actual process IDs and executable paths. They add no repeating idle device poll. `delia-audio/src/linux/record.rs` opens the selected source by name through libpulse, with a channel map that also accepts surround devices. A change of default goes through the track's reopen logic. The reader sleeps until the server or the stop socket wakes it. Setup distinguishes a missing source, access denied and an unavailable audio server.

The private integration check creates its own synthetic sinks and microphone and never connects to the owner's audio server. Once both recorders have received audio, a single stereo playback gives both tones the same start. The virtual microphone hears the left channel alone. The right channel contains twice the system signal minus the microphone signal, so mixing the monitor down to mono leaves only the system signal. This separates any delay in capture from the scheduling of independent players. The check compares track lengths and measures one second of 330 Hz on the microphone and 660 Hz on the output monitor. At least eight of ten 100 ms windows must contain the expected tone, allowing for partial windows at the start and end. Quiet padding, including low-level conversion noise, does not count. The audible span must be within 20 ms of a second, with the sources starting within 100 ms of one another.

The check also records an eight-channel monitor, checks the app's own microphone session and verifies the timeline across reader stalls of 180, 700 and 1,500 ms, including a stop during a stall. It stops mid-tone at the default latency and with a 150 ms input latency request. Both runs check the last 50 ms for sound and the exact file length. [PulseAudio's timing fields](https://www.freedesktop.org/software/pulseaudio/doxygen/structpa__timing__info.html) and [Recording and transcription](../specs/recording.md) R13 describe the sample clock and final drain.

```sh
apps/linux/scripts/check-audio.sh
```

Import decodes the first audio stream locally through FFmpeg. File/pipe protocol restrictions prevent a playlist from making network requests. Audio copies use local AAC encoding and an exclusive rename, including on filesystems without hard links. The recording clock includes suspend time; logind, with a portal fallback, inhibits idle sleep only while needed. Real suspend/resume, Bluetooth, unplugging and output changes still require device tests.

The shared interface scrolls long notes within the page so that bringing a reply into view keeps the navigation pane in place. The main window remains usable without a tray or a GlobalShortcuts portal. A desktop without shortcut support reports the shortcut unavailable. GNOME may need its AppIndicator extension for a tray; the application-menu launcher reopens the main window. The GTK floating panel follows recording events and exposes Record/Pause/Resume/Stop/Open. Wayland decides positioning and whether to honor keep-above; Delia cannot promise the Windows pill's placement. Linux does not inspect other windows' titles, so calendar matching uses available app/calendar evidence and leaves ambiguity to the user. Icon fonts are bundled locally; no CDN request is made.

Credentials use encrypted Secret Service sessions with the user's desktop keyring. Missing, locked or refused stores report an error; there is no plaintext fallback. Settings reads key status for the selected external engine only. The picker and the built-in engine work without a keyring and while an unlock request is pending. A failed lookup still stops an external request, including one with an optional key ([Summary and follow-ups](../specs/summary.md) R9). The calendar's initial keyring lookup runs off the GTK thread and cannot replace a newer connection choice. File selection uses portals, Trash uses the desktop implementation, and notifications use the notification portal. Native login launch uses Delia's own XDG autostart entry and respects a desktop's separate disabled state.

The Linux llama.cpp process uses verified resources, a private API key, loopback-only requests, listener-ownership checks, a separate process group and a kernel parent-death signal. The creating thread stays alive for the child's lifetime. Normal cleanup kills its process group; a process crash kills the direct server. Windows job-object semantics are not claimed for arbitrary Linux descendants. Automatic downloads use NetworkManager's metered status, or the NetworkMonitor portal in Flatpak; unknown cost waits unless the user chooses Download anyway.

## Flatpak boundaries

The bundle grants audio, network, graphics, display, Secret Service and tray access. It grants no blanket home/host filesystem or unrestricted session/system bus access. Import, export and the audio-copy folder use file portals. Saved data uses the sandbox's XDG path, separate from the native installation.

Meeting detection is unavailable in Flatpak because host process attribution cannot be established reliably through its PID namespace. Settings explains this and disables its switches; manual recording remains available. Launch at login uses the Background portal and records its last actual response, since the portal has no getter. An AI app on the host receives `flatpak run --command=delia-mcp cloud.lazarev.delia`; the sandbox does not try to run or edit a host AI client's configuration. Notification actions, persistent folder grants, keyring unlock prompts, shortcuts and autostart still need qualification with the actual desktop portal backend.

## Data, language and verification limits

Native data is `$XDG_DATA_HOME/cloud.lazarev.delia/`, falling back to `~/.local/share/cloud.lazarev.delia/` when XDG_DATA_HOME is absent, empty or relative. Newly created data folders are private. Note/settings formats are shared with Windows. Free space uses blocks available to the user; Windows sharing-violation codes are not interpreted on Linux. Locale follows the chosen language, then LC_ALL, LC_MESSAGES and LANG; unsupported values select English. Linux-specific wording lives in the catalog's `linux` variants and uses the generated accessors.

The native DEB, Flatpak and extracted AppImage render their bundled frontend and icons in private Xvfb displays; the AppImage check uses a clean Ubuntu 26.04 container without system WebKitGTK or FFmpeg. The native workspace and frontend tests, private two-source audio tests, FFmpeg import/copy tests, Secret Service round trip and real-model file-to-ready-note check provide automated evidence. CPU reference tests cover English, Russian, Spanish and two-voice diarization. These are public fixtures, not recordings of the owner's calls. Xvfb screenshots establish rendering without desktop input; containers and QEMU do not establish hardware behavior. Real Wayland/X11 portal interaction, microphone/speaker hardware, native ARM inference, GPU drivers, suspend/resume and idle-energy acceptance remain device checks. Windows and Mac native regression suites require their hosts.

## GLib security regression

Run `python3 apps/linux/scripts/check-glib.py` with GLib development libraries and pkg-config. Cargo builds the workspace’s upstream GLib 0.22.11 with optimizations. The script verifies the artifact’s registry and version against `shared/config/libraries.json` before running six iterator regressions for [RUSTSEC-2024-0429](https://rustsec.org/advisories/RUSTSEC-2024-0429.html).
