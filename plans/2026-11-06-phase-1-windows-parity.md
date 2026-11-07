# Windows Phase 1 parity

**Goal:** Windows gets every idea, rule and practice the Mac work has added: the owner's 2026-11-04 decisions, the Mac's speech evidence and its testing practice. The UI goes native where possible, and every case of each change is covered by a test.

**Owner decisions:**
- **2026-11-04, on the Mac:** see `plans/delia-mac-design.md` §1 and §12.
- **2026-11-06:**
  - Every Mac idea comes to Windows.
  - Hybrid UI now: the tray menu, the global shortcut and the island are native Win32; the main window stays Tauri until windows-reactor's next release, then WinUI (`_prive/winui-design-2026-11-04.md`, revised with its reviews).
  - Commit, push and merge in auto mode when each task is ready.

**Evidence:**
- **The parity list:** 34 gaps and 19 spec conflicts, ranked (owner's local notes).
- **The Windows speech bench of 2026-11-06,** meeting word error rate:

  | | en | es | ru |
  |---|---|---|---|
  | Parakeet v3 int8 | 25.56 % | 6.25 % | 20.38 % |
  | Parakeet Ultra int8, community export | 19.39 % | 5.69 % | 17.93 % |
  | GigaAM | – | – | 19.32 % |

  FLEURS ru: v3 26.67 %, Ultra 8.33 %, GigaAM 3.33 %.

## Global constraints

- AGENTS.md rules hold:
  - exact pins of the latest stable, checked upstream
  - strings only through `shared/strings/catalog.json`
  - nothing hardcoded
  - LF line endings
  - no desktop input in any test
  - a bug fix starts with a failing test
  - a behaviour change and its docs land in one commit
- **One task, one pull request.** Every task needs:
  - a failing test first, or the measurement that motivates it;
  - `node scripts/check-all.mjs`;
  - the silent hardware tests that apply. Nothing that plays audio or opens windows on the owner's screen without need ("nothing loud").
  - Codex's review on GitHub, and a local `codex exec` review of any later commit, before the merge.
- Shared rules change in `docs/specs/` with their fixtures. A rule that only Windows implements yet says so in the spec.
- **The Mac's files need not be compatible with Windows** (owner, 2026-11-04). Windows keeps its own note format and adds fields to it, as note R3 allows.

## Spec conflicts and their answers

- **Speech engine for Russian (C2, C17, C19):** decided by the Mac's rule (hardware-tests.md) on Windows measurements, once Ultra is adopted (Task 4). Until then, GigaAM.
- **Record without a model, first run, Pause and launch at login (C3 to C7):** the owner's 2026-11-04 decisions. Recording R25, R29, R30 and setup R13 change; Pause becomes recording R36, a rule for both apps; AGENTS.md gains the launch-at-login exception.
- **Audit fixes written as Mac-only (C8 to C14):** Windows adopts them in Task 14.
- **Logging (C16):** Windows logs error codes, not paths or device names (Task 16).
- **Island timing (C18):** now, natively (Task 17).
- **Meeting detection, event-driven (C15):** Phase 2.

## Tasks

### Wave 1: speech

1. **A Windows speech bench and meeting scorer.**
   - Port the spike harness (`spike/speech-bench` f2d4835) into an opt-in hardware test plus `tools/speech-bench.py`, documented in `docs/development/hardware-tests.md`. It measures load time, real-time factor, CPU time, peak memory and meeting word error rate the way the Mac does.
   - Make `tools/meetings-fetch.sh` verify on Windows: its pinned WAV hashes depend on the platform's decoder. Pin what decodes, or verify per platform, and say which in the recipe.
   - Make its metadata files LF.
2. **Chunk length.** Windows decodes 28 s Parakeet chunks; the Mac decodes 14.96 s. On Windows, v3 lost a whole sentence on FLEURS ru, and English meetings measure 25.6 % against the Mac's 18.4 %. Measure 14.96 s and 20 s on the meeting set and the fixtures, and adopt the best in `speech.json` with the evidence.
3. **Speech R5, R10 and R11 on Windows** (Mac design §11):
   - Clamp each token's time to the chunk's real length.
   - Set word boundaries after removing empty words: tokens `["▁a", "▁", "▁b"]` at `[0, 0.2, 0.4]` leave `a` ending at 0.4.
   - Read `LAST_WORD_SECONDS` from `shared/config/speech.json` as `lastWordSeconds`.
   - Add the Windows tests for Spanish (R10) and word times (R11) on the shared fixtures.
4. **Parakeet Ultra.**
   - Make a trusted sherpa-onnx export of `moondream/parakeet-ultra` (CC BY 4.0): convert it ourselves and compare it with the community export the bench used.
   - Pin it in `models.json`, `speech.json` and NOTICE, and update the setup step.
   - Then apply the Mac's Russian rule on the Windows bench and record the decision. Ultra peaks at about 1.8 GB against GigaAM's 0.4 GB; check delia.exe's memory during a real recording before switching.

### Wave 2: recording and the first run

5. **Record never waits for a model.**
   - Record depends only on audio and storage.
   - A note whose engine is missing waits ("Transcribing · waiting for the speech model") and runs by itself once the engine is installed. A failed or skipped download leaves "transcription pending" with Retry download.
   - The engine of the note being recorded downloads first.
   - Changes recording R25, R29 and R30 and the runner.
6. **Pause and Resume (recording R36).**
   - Pause closes both devices.
   - The pause is digital silence on the timeline (R13), and its chunks are skipped (R3).
   - Resume reopens the devices on the same note and origin.
   - Stop works while paused.
   - Pause and Resume are in the note, the tray menu and the island.
   - Shared fixtures in `shared/fixtures/recording/`.
7. **My notes.**
   - A plain-text `myNotes` field in the Windows note, additive with its migration and fixtures (note R3).
   - An editor in the note, autosaved through `update_saved`.
   - Markdown export includes My notes, and note.md says so.
8. **First run.** A blank note opens with the cursor in My notes. Setup's progress shows above it and on Home; Setup is a progress summary, never a form. Home says "Ready" once. Changes setup R13.
9. **Launch at login, on by default,** once setup is complete.
   - It is an `HKCU\...\Run` value.
   - Delia honours `StartupApproved\Run`: a user who turns it off is never registered again.
   - The Settings switch shows the real state.
   - AGENTS.md gains the exception to "acting without a click".

### Wave 3: the shell, native

10. **The tray menu:**
    - Record/Stop, Pause/Resume, Open Delia, Open last note, and Quit;
    - the elapsed time and each source's state while recording;
    - the recording tray art (`shared/brand/tray/delia-tray-recording-*`);
    - the theme and DPI followed when they change, not read once.
11. **Shortcuts:**
    - a global Record/Stop shortcut (`RegisterHotKey`, no permission), changeable in Settings;
    - in the window: Ctrl+R Record/Stop, Ctrl+E Export, Ctrl+, Settings.
12. **Power.**
    - A system-required power request while recording, ended on every path.
    - The run after Stop at low priority (EcoQoS); the live transcript stays normal.
    - A rule and an owner test for sleep and wake mid-call: the timeline clock, and sources reopening after wake.
13. **Permissions.** A denied microphone gets one card with a button to `ms-settings:privacy-microphone`. Delia checks again when it becomes active, with no Retry and no timer. Record says what is missing.

### Wave 4: robustness

14. **The audit fixes** the Mac design adopted as rules: stop time, audio kept, retry wait, a language change whose save fails, Auto after a decode error, download resume, echo matching. Check each in code first; fix each with a failing test.
15. **Headers-only listing and a scale test.** `list()` stops copying every transcript; a test lists 1,000 notes within a bound.
16. **The live transcript, the capture callback and the log:**
    - The live transcript follows the bottom only when it was at the bottom; "Jump to live" brings it back.
    - Real-time discipline in the capture callback: no allocation and no lock waits.
    - The log holds error codes, not paths or device names.
    - Accessibility beyond names: states, values and live regions.

### Wave 5: presence and measurement

17. **The island,** native: a borderless, topmost, non-activating Win32 window with Direct2D. It shows the recording state with Pause and Stop. The mascot follows in Phase 5. The spike's island code and numbers (`spike/winui-reactor`, `_prive/winui-spike-2026-11-04.md`) are the starting point.
18. **Energy and idle measurement on Windows,** with baselines in `docs/platforms/windows.md` and the Mac's 20 % rule.
19. **The WinUI main window,** when windows-reactor's next release passes the design's gate. The design is revised first with every review finding.

### Wave 6: the Mac ideas the waves above left out

20. **The models tool's default manifest:** `python tools/delia.py models <set>` takes `shared/config/models.json` on Windows and `shared/config/models-mac.json` elsewhere.
21. **The warm-up decode** (speech R3): after an engine loads, one decode of `minDecodeSeconds` of near-silence, failing as a load failure. Record never waits for it (recording R30), and it runs with the live engine's background load (R34).
22. **Reduced motion and high contrast** in the main window: the page follows Windows' animation effects and contrast themes. The island draws no animation.
23. **Device changes by notification while recording:** `IMMNotificationClient` for the default device, handed to the monitor thread, instead of asking every second. The levels keep their status tick.

The in-app run check (gap 26) belongs to Task 19: the WinUI design replaces `ui-check.mjs` with a UI Automation run check.

### Wave 7: gaps left in the landed tasks

24. **Disabled controls:** a control while an action runs (`aria-disabled`) looks disabled on every page, and in a Windows contrast theme it is drawn in `GrayText` at full opacity instead of dimmed.
25. **COM for the default devices:** no change. A default device asked for (`device.rs`) on a thread that then ends stays usable on another, also with no other COM user in the process: an opt-in check of 400 asks across 20 ending threads, debug and release, found no failure on 2026-11-07, so no failing test exists for a fix.
26. **A default that moves away and back:** a source whose default moved and came back to the device it records before `reopenAfterMs` is shown connected again, instead of disconnected for the rest of the recording.
27. **The WAV writer's wakes:** each source's writer takes its queue every `writerPollMs` of 100 ms instead of 10 ms, a tenth of the wakes while recording, with the queue still holding about 25 takes at WASAPI's usual pace.

## Order

Waves in order. Within a wave, tasks may run in parallel on separate branches. Task 5 comes before 8, 6 before 10 and 17, and 7 before 8.
