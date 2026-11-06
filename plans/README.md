# Plans

The design and the phase plans. These are not current-state docs; `docs/` describes what exists.

- `delia-design.md`: the approved design, covering what Delia is, how it is structured and the order of the phases.
- `delia-mac-design.md`: the Mac app's design (structure, capture, speech, presence, power, tests); it wins over `delia-design.md` for the Mac where they differ.
- One plan per phase, named `<date>-phase-<n>-<name>.md`. A phase's plan is deleted once its phase lands; git keeps it.
  - `2026-11-02-phase-0-bootstrap.md`: the Windows Tasks 1–9 and Task 14 are done and the owner's Task 13 is open; its Mac Tasks 10–12 were replaced by the Mac phase 0 plan, which has landed (git keeps it).
  - `2026-11-04-phase-1-mac-capture.md`: Mac Phase 1, second of four plans: audio capture, the note store, single instance, permissions at launch and a minimal Record/Stop, following `delia-mac-design.md`; open.
  - `2026-11-05-phase-1-mac-transcription.md`: Mac Phase 1, third of four plans: model downloads, the transcription pipeline, diarization and voice prints, and the live transcript, following `delia-mac-design.md`; open.
