# Dependencies

Every pinned toolchain and dependency, why it is needed and when it was checked against its latest stable upstream release: `apps/windows/rust-toolchain.toml`, `apps/windows/.nvmrc`, `apps/windows/crates/delia-audio/Cargo.toml`, `apps/windows/crates/delia-core/Cargo.toml`, `apps/windows/crates/delia-net/Cargo.toml`, `apps/windows/crates/delia-store/Cargo.toml`, `apps/windows/shell/Cargo.toml`, `apps/windows/package.json`, `.github/workflows/shared.yml`, `.github/workflows/windows.yml` and `.github/workflows/mac.yml`, locked in `apps/windows/Cargo.lock` and `apps/windows/package-lock.json`.

| Name | Pinned version | Why | Checked |
|---|---|---|---|
| Rust toolchain | 1.99.1 | Builds and tests the Windows crates and the shell. Pinned in `apps/windows/rust-toolchain.toml`. | 2026-11-02 |
| Node.js | 26.13.0 | Runs the front-end build, its tests and the Tauri CLI. The latest LTS release, pinned in `apps/windows/.nvmrc`. | 2026-11-02 |
| serde | =1.0.229 | Dependency of `delia-audio`: derives the reading of `shared/config/recording.json`. Dependency of `delia-net`: derives the reading of `shared/config/models.json` and `shared/config/net.json`. Dependency of `delia-store`: derives the reading and writing of the note file `note.json`. Dependency of the shell: serializes the setup steps it sends to the window and reads `shared/config/setup.json`. Dev-dependency of `delia-core`: derives the types its fixture test reads the shared JSON fixtures into. | 2026-11-02 |
| serde_json | =1.0.154 | Dependency of `delia-audio`: parses `shared/config/recording.json`. Dependency of `delia-net`: parses `shared/config/models.json` and `shared/config/net.json`. Dependency of `delia-store`: reads the identifier in `shared/config/app.json`, reads and writes `setup-state.json`, and reads and writes the note file `note.json` in its canonical form. Dependency of the shell: parses `shared/config/setup.json`. Dev-dependency of `delia-core`: parses the shared JSON fixtures in its fixture test. | 2026-11-02 |
| ureq | =3.5.0 | Dependency of `delia-net`: the one HTTP client, blocking, with its own redirects turned off so `delia-net` checks each hop, https only, a connect and a per-read timeout. Default features are off; the feature `rustls` gives TLS through rustls and ring with the Mozilla root certificates of webpki-roots, so no OpenSSL is linked. | 2026-11-02 |
| sha2 | =0.11.1 | Dependency of `delia-net`: the sha256 of each downloaded model file. | 2026-11-02 |
| cpal | =0.18.2 | Dependency of `delia-audio`: opens the microphone and, through WASAPI loopback, the playback device as inputs, in the device's own format. No features: on Windows that is the WASAPI host. | 2026-11-02 |
| windows | =0.62.2 | Dependency of `delia-audio`: `IMMDeviceEnumerator::GetDefaultAudioEndpoint` with the `eCommunications` role, the default communications devices that cpal does not expose, with the features `Win32_Media_Audio` and `Win32_System_Com`. The same release cpal 0.18.2 uses, so it is compiled once. | 2026-11-02 |
| windows-sys | =0.61.2 | Dependency of `delia-store`: `GetDiskFreeSpaceExW`, the free space on the data folder's volume. Dependency of the shell: `GetUserDefaultUILanguage` for the strings, `RtlGetVersion` for the `os-version` step, `RegGetValueW` for the taskbar theme and `MessageBoxW` for the data-folder error, with the features `Win32_Globalization`, `Wdk_System_SystemServices`, `Win32_System_SystemInformation`, `Win32_System_Registry` and `Win32_UI_WindowsAndMessaging`. | 2026-11-02 |
| tauri | =2.12.5 | The shell: the main window and its webview, the commands and events, and the tray icon (feature `tray-icon`), whose PNG art it decodes (feature `image-png`). Its minor version matches `@tauri-apps/api` and `@tauri-apps/cli`. | 2026-11-02 |
| tauri-build | =2.7.4 | Build dependency of the shell: reads `tauri.conf.json` and the capabilities and puts the app icon into `delia.exe`. The release that goes with tauri 2.12.5. | 2026-11-02 |
| tauri-plugin-single-instance | =2.5.5 | The shell: a second launch shows the running Delia's window instead of starting another copy. | 2026-11-02 |
| @tauri-apps/api | 2.12.4 | The front end calls the setup commands and listens for the `setup-changed` event. | 2026-11-02 |
| @tauri-apps/cli | 2.12.4 | `npm run tauri`: builds and runs the app with its front end. | 2026-11-02 |
| svelte | 5.57.3 | The front-end framework. | 2026-11-02 |
| @sveltejs/vite-plugin-svelte | 7.3.1 | Compiles the Svelte components in the Vite build. | 2026-11-02 |
| vite | 8.3.5 | Builds the front end and serves it while developing. | 2026-11-02 |
| svelte-check | 4.7.8 | Type-checks the front end and its tests. | 2026-11-02 |
| typescript | 6.0.3 | The type checker that svelte-check runs. TypeScript 7.0.2 is newer, but svelte-check 4.7.8 supports TypeScript 5 and 6 only; 6.0.3 is the latest 6. | 2026-11-02 |
| @types/node | 26.6.6 | Types for `node:test` and `node:assert` in the front-end tests, matching Node 26. | 2026-11-02 |
| actions/checkout | v7.0.1 | Checks the repository out in every workflow. Pinned by commit SHA in `.github/workflows/shared.yml`, `.github/workflows/windows.yml` and `.github/workflows/mac.yml`. | 2026-11-02 |
| actions/setup-node | v7.1.0 | Installs the Node version of `apps/windows/.nvmrc` in `.github/workflows/windows.yml`. Pinned by commit SHA. | 2026-11-02 |
| actions/setup-python | v7.1.0 | Installs Python for `tools/delia.py` and its tests in `.github/workflows/shared.yml`. Pinned by commit SHA. | 2026-11-02 |
| Python (CI) | 3.9.25 and 3.15.2 | Run `tools/delia.py` and its tests in `.github/workflows/shared.yml`, one job each. 3.9.25 is the last 3.9 release, the floor set by the system `python3` of macOS; it runs on `ubuntu-24.04`, because setup-python has no 3.9 build for `ubuntu-latest` (Ubuntu 26.04). 3.15.2 is the latest stable release and runs on `ubuntu-latest`. The tool needs 3.9 or later. | 2026-11-02 |
| XcodeGen | 2.46.0 | Generates the Xcode project of the Mac app in `.github/workflows/mac.yml`. Installed from the release zip `xcodegen.zip`, whose sha256 the workflow checks. | 2026-11-02 |
