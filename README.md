# Delia

The desktop apps in `apps/windows` and `apps/mac`, with shared data in `shared/`.

On Windows, Delia records the microphone and system audio, transcribes on the CPU, separates voices and exports notes as Markdown. Audio and transcripts stay on the computer. Setup downloads the models.

On a click, Windows also writes a note's summary and follow-ups with the AI engine the user chose and answers a question across the saved calls. It offers to record a meeting app it hears on the microphone, serves the saved calls to the AI apps the user connects through a local MCP server, and connects the user's Google Calendar.

On the Mac, Delia records and transcribes calls on the Mac itself, from its menu-bar icon, notch island and main window, after a guided setup. On a click it writes a note's summary and follow-ups, answers a question about the saved calls and writes a brief before a calendar meeting, each on the Mac itself unless the user chose another engine. It offers to record a meeting it detects, serves the saved calls to the AI apps the user connects through a local MCP server, and, once the user allows it, reads macOS Calendar to list today's meetings and say on its island when one is about to start.

A separate speech bench measures the Mac's speech recognition for accuracy, meetings and energy; [Mac](docs/platforms/mac.md) describes the results and their limits.

Contributors start at [AGENTS.md](AGENTS.md) and [Getting started](docs/development/getting-started.md). [The documentation index](docs/README.md) lists every doc.
