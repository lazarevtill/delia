# Plans

The design and the phase plans. These are not current-state docs; `docs/` describes what exists.

- `delia-design.md`: the approved design, covering what Delia is, how it is structured and the order of the phases.
- `delia-mac-design.md`: the Mac app's design (structure, capture, speech, presence, power, tests); it wins over `delia-design.md` for the Mac where they differ.
- One plan per phase, named `<date>-phase-<n>-<name>.md`. A phase's plan is deleted once its phase lands; git keeps it.
  - `2026-11-02-phase-0-bootstrap.md`: the Windows Tasks 1–9 and Task 14 are done and the owner's Task 13 is open; its Mac Tasks 10–12 were replaced by the Mac phase 0 plan, which has landed (git keeps it).
  - Mac Phase 1's four plans (speech gate, capture, transcription, the app) have landed; git keeps them. The owner's open checks are in `docs/platforms/mac.md` (Owner checks).
  - `2026-11-17-video-recording.md`: video and screen recording on Windows, Task 16 of the Bluedot plan: capture, encoding, the player and retention; open.
  - `2026-11-17-mac-bluedot-parity.md`: the same features on the Mac, for the Mac session: what each needs, which wait for the Mac's summary and calendar phases, and the fixture areas to take off pending; open.
  - `2026-11-17-bluedot-parity.md`: Bluedot's paid features on Windows (owner, 2026-11-17): custom templates, delete, search, insights, playback, marks, filler words, retention, file import, a webhook on a click, Ask about one call, collections, vocabulary, the ready notification, and video in a plan of its own; open.
  - `2026-11-17-phase-4-windows-people-calendar.md`: phase 4 on Windows: the calendar rules, the meeting file and people, Ask anything, Google connect and refresh, the home and the heads-up, and the pre-meeting brief are done; Task 2 (the note edits' parity) waits for the owner's call on where the edited mark lives, Task 5 (speaker name suggestions) waits for Task 2, and the owner's checks of Task 9 are open.
  - `2026-11-17-phase-3-windows-summary.md`: phase 3 on Windows, the summary and follow-ups ([Summary and follow-ups](../docs/specs/summary.md)) and the [local MCP server](../docs/specs/mcp.md): Tasks 1 to 8 are done; the owner's checks of Task 9 are open.
  - `2026-11-16-mac-meeting-detection.md`: meeting detection on the Mac, as Windows has it ([Meeting detection](../docs/specs/detection.md)): the rules' port and replay, the event-driven signal, the island's prompt and the settings; open.
  - `2026-11-13-mac-audit-fixes.md`: the Mac app's findings of the 2026-11-13 repository audit, and what the Windows half of it changed that the Mac should check; open.
  - `2026-11-06-phase-1-windows-parity.md`: Windows Phase 1 parity: every Mac idea, rule and practice on Windows, the owner's 2026-11-04 decisions, the Mac's speech evidence, and native UI where possible (hybrid: native tray, shortcut and island; Tauri main window until windows-reactor's next release); open.
