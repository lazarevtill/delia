# Delia

Delia is a meeting notetaker for Windows, Mac and Linux. It records microphone and computer audio, transcribes on the same computer and turns the result into a searchable note. No meeting bot joins the call.

## What you can do

1. Open Delia and follow setup. It checks the OS, permissions and speech models; you can use the rest of the app while it works.
2. Record a call or import an existing audio or video file. When transcription finishes, open the note to review the text, edit your notes, and find important parts.
3. Export Markdown or play audio you chose to keep. Delia writes a ready note's summary and title by itself, on Windows by default on the PC itself and on the Mac with Apple's on-device model, and Settings turns that off. A follow-up or an answer about your calls is written on a click; check where it goes first.

| | Windows | Mac | Linux |
| --- | --- | --- | --- |
| Supported host | Windows 11, build 22000 or later; the documented build is x64 | macOS 26 or later on Apple Silicon | x86_64 / ARM64; native glibc 2.39+, or GNOME 51 Flatpak; [qualification matrix](docs/platforms/linux.md#packages-and-compatibility) |
| Recording controls | Main window, tray and floating pill | Main window, menu bar and island | Main window, available tray and GTK floating panel |
| Speech recognition | Local Parakeet Ultra, and SenseVoice for Chinese, through sherpa-onnx | Local Parakeet Ultra through Core ML | As on Windows |
| Calendar | Google Calendar, or any calendar by its private link, once connected | macOS Calendar, once permission is granted | Google Calendar or a private calendar link |

Recording audio and transcription processing stay local, and so do the default AI engines, On this PC on Windows and Linux and Apple's on-device model on the Mac. Another AI engine you choose receives transcript and note text when you click, and also by itself when a note is ready unless you turn that off; a saved webhook receives a note only on a click. An AI client connected to Delia can have its own data flow. Read [Privacy and network](docs/architecture/privacy.md) for what goes where and when.

## Where to start

- **Understand the app:** [A tour of Delia](docs/development/project-tour.md) follows a call from recording to a saved note and shows where each piece lives.
- **Build or contribute:** [Getting started](docs/development/getting-started.md), then [Build](docs/operations/build.md) and the [repository rules](AGENTS.md).
- **Build Linux:** [Linux](docs/platforms/linux.md) covers the shared Rust/Svelte desktop, Arch/Manjaro, Ubuntu/Debian, RPM, AppImage and Flatpak packages for x86_64 and ARM64, with the exact automated and hardware validation boundaries.
- **Fix a problem:** [Troubleshooting](docs/operations/troubleshooting.md), then the [Windows](docs/platforms/windows.md), [Mac](docs/platforms/mac.md) or [Linux](docs/platforms/linux.md) guide.
- **Verify exact behavior:** the [documentation index](docs/README.md) links to each feature contract, component, and test guide. [Plans](plans/README.md) describe future work and open checks, not shipped behavior.
