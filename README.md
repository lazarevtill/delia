# Delia

The desktop apps in `apps/windows` and `apps/mac`, with shared data in `shared/`.

On Windows, Delia records the microphone and system audio, transcribes on the CPU, separates voices and exports notes as Markdown. Audio and transcripts stay on the computer. Setup downloads the models.

On a click, Windows also writes a note's summary and follow-ups with the AI engine the user chose and answers a question across the saved calls. It offers to record a meeting app it hears on the microphone, serves the saved calls to AI apps through a local MCP server when the user turns it on, and connects the user's Google Calendar.

The Mac app has a menu-bar icon, a main window and setup checks for the OS and free disk space. Its Notes page is empty. Calendar access, summaries, meeting detection and a local MCP server are not implemented on the Mac.

The Mac packages also provide a WAV reader, local Parakeet Ultra and v3 speech recognition through Core ML, and a separate speech bench with accuracy, meeting and energy measurements. These modules are not integrated into the app; [Mac](docs/platforms/mac.md) describes the results and their limits.

Contributors start at [AGENTS.md](AGENTS.md). [The documentation index](docs/README.md) lists every doc.
