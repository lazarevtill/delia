# Delia

Delia is a meeting notetaker for Windows and Mac. It records microphone and computer audio, transcribes on the same computer and turns the result into a searchable note. No meeting bot joins the call.

## What you can do

1. Open Delia and follow setup. It checks the OS, permissions and speech models; you can use the rest of the app while it works.
2. Record a call or import an existing audio or video file. When transcription finishes, open the note to review the text, edit your notes, and find important parts.
3. Export Markdown or play audio you chose to keep. If you need a summary, a follow-up, or an answer about your calls, use the on-demand AI feature and review its destination first.

| | Windows | Mac |
| --- | --- | --- |
| Supported host | Windows 11, build 22000 or later; the documented build is x64 | macOS 26 or later on Apple Silicon |
| Recording controls | Main window, tray and floating pill | Main window, menu bar and island |
| Speech recognition | Local Parakeet Ultra through sherpa-onnx | Local Parakeet Ultra through Core ML |
| Calendar | Google Calendar, or any calendar by its private link, once connected | macOS Calendar, once permission is granted |

Recording audio and transcription processing stay local. Some optional actions can send transcript or note text to a selected AI engine or saved webhook. An AI client connected to Delia can have its own data flow. Read [Privacy and network](docs/architecture/privacy.md) for what goes where and when.

## Where to start

- **Understand the app:** [A tour of Delia](docs/development/project-tour.md) follows a call from recording to a saved note and shows where each piece lives.
- **Build or contribute:** [Getting started](docs/development/getting-started.md), then [Build](docs/operations/build.md) and the [repository rules](AGENTS.md).
- **Fix a problem:** [Troubleshooting](docs/operations/troubleshooting.md), then the [Windows](docs/platforms/windows.md) or [Mac](docs/platforms/mac.md) guide.
- **Verify exact behavior:** the [documentation index](docs/README.md) links to each feature contract, component, and test guide. [Plans](plans/README.md) describe future work and open checks, not shipped behavior.
