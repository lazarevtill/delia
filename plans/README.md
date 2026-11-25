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
  - `2026-11-17-phase-4-windows-people-calendar.md`: phase 4 on Windows: the calendar rules, the meeting file and people, Ask anything, Google connect and refresh, the home and the heads-up, and the pre-meeting brief are done, and so are Task 2 (the note edits' parity, the edited mark in `note.json` as the owner chose) and Task 5 (speaker name suggestions, [Summary and follow-ups](../docs/specs/summary.md) R23); the owner's checks of Task 9 are open.
  - `2026-11-17-phase-3-windows-summary.md`: phase 3 on Windows, the summary and follow-ups ([Summary and follow-ups](../docs/specs/summary.md)) and the [local MCP server](../docs/specs/mcp.md): Tasks 1 to 8 are done; the owner's checks of Task 9 are open.
  - `2026-11-20-phase-4-mac-people-ask.md`: phase 4 on the Mac, first plan: the meeting file and a note's People, the person filter of Notes, and Ask anything across calls and about one call, answered by the summary engine, Apple's on-device model by default; open.
  - `2026-11-20-phase-4-mac-calendar.md`: phase 4 on the Mac, second plan, built on the first: macOS Calendar read through EventKit, the event a recording takes, Home's meetings, the heads-up on the island and the pre-meeting brief; speaker name suggestions are open for the Mac, as Windows has them (summary R23, `speakers.json`); open.
  - Mac phase 3's plans (the summary and follow-ups, with Apple's on-device model as the default engine, and the local MCP server for AI apps) have landed; git keeps them.
  - `2026-11-06-phase-1-windows-parity.md`: Windows Phase 1 parity: every Mac idea, rule and practice on Windows, the owner's 2026-11-04 decisions, the Mac's speech evidence, and native UI where possible (hybrid: native tray, shortcut and island; Tauri main window until windows-reactor's next release); open.
  - `2026-11-25-windows-ui-refactor.md`: the Windows window's UI and UX refactor (owner, 2026-11-25), in five stages: the Notes page split, the Notes toolbar with dates and Home's recent notes, tabs on the note page, Settings groups and a real-window check; stage 1, the split, is done; open.
