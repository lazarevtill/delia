# Delia — design

What Delia is, how its repository, docs and two apps are structured, and the order to build it in. It is the input for the implementation plans, one plan per phase. As each phase lands, what it built is described in `docs/architecture/`.

Sources (the owner's local notes in the Coucou fork's `_prive/`, not in this repo):
- `_prive/reshape-decisions.md`: earlier owner decisions. This doc overrides it where they differ.
- `_prive/reshape-inventory-{windows,apple,rest}.md`: what Coucou contains.
- `_prive/2026-11-02-meetings-plan.md`: the meetings rules.
- `_prive/npu-spike.md`, `_prive/gigaam-spike.md`: speech measurements.
- `_prive/hw-tests.md`: hardware tests through Rust.
- Reviews applied: a builder check, a ponytail audit and a Fable review (2026-11-02).
- The Mac app's design, `plans/delia-mac-design.md` (2026-11-04, reviewed by Codex and Fable). Where it differs from this doc for the Mac, it wins.

## 1. What Delia is and why

Delia is a desktop meeting notetaker for Windows and Mac:
- It records a call on the computer (microphone plus system audio) and transcribes it on the device.
- It names the note from the calendar and notices when a meeting app starts using the microphone.
- It turns what the user typed during the call into the backbone of the summary.
- No bot joins the meeting, and audio never leaves the computer.

Why a new app instead of reshaping Coucou: Coucou grew around coding agents. Its two apps (68k lines of Swift, 136k lines of Rust/TypeScript), phone companions and about twenty integrations make every change wide. Delia starts with a clean layout and ports only the proven pieces, each through a spec and with its tests.

Success looks like this:
- The owner records every work meeting with Delia on Windows and on the Mac, in English and in Russian.
- Anyone new to the repo reaches the code of any behaviour in three hops: `AGENTS.md` → `docs/README.md` → the spec → the code. One command runs every check.

## 2. Goals, non-goals, anti-goals

Goals:
- Record, transcribe, summarize and export calls on both platforms, with the same behaviour wherever the platforms allow.
- Calendar names and an upcoming-meetings home, meeting detection, "My notes", people and speaker suggestions, voice prints.
- What makes a meeting notetaker useful, kept local: Enhanced notes built on the user's own, Ask anything across meetings, one-click follow-ups, a pre-meeting brief on click, templates.
- The best on-device speech each machine allows: one multilingual model for every language, the Intel NPU on Windows, the Neural Engine on the Mac.
- A repository whose structure, docs and checks keep it maintainable as it grows.

Non-goals:
- Crypto.
- Phone apps, phone links, relays, Live Activities, widgets.
- Coding-agent sessions and approvals.
- A Mac App Store build.
- Slack (for now, §7.7).
- A meeting bot, cloud sync, sharing links, team workspaces.
- The other Coucou integrations listed in §7.10.

Anti-goals: Delia fails even if it works when any of these happens.
- **Data leaves the computer beyond this list:**
  - The summary request goes only to the AI provider the user chose, on a click or, for a ready note, while the automatic summaries switch is on. It holds the transcript, the user's notes, the title, attendees and agenda. With a self-hosted endpoint, it stays on the user's own machines. The title request after an automatic summary holds the saved summary only.
  - A webhook the user saves (owner, 2026-11-17: paid notetaker features), only on a click: the call, as JSON or a Slack message, to that address alone.
  - Calendar reads (Windows), model downloads and the update check carry no call content.
  - If the user turns on the local MCP server, a connected client such as Claude Code can send call content to its own provider. Delia says so when the server is turned on.
- **Telemetry** or analytics of any kind.
- **CPU use while idle** beyond two background tasks: the detection poll while detection is on, and the calendar refresh while a calendar is connected.
- **Acting without a click:** Delia records or sends anything on the user's behalf without one. The exceptions are opt-in automatic recording for native meeting apps, stopping a recording by itself at its call's end ([Meeting detection](../docs/specs/detection.md) R5) and writing a ready note's summary and title, on by default for an engine on this computer (on the Mac, Apple's on-device model among them) and, for any other, from the moment the user chooses that engine or saves its address, unless the user turned it off.
- An automatic speaker label is presented as a verified identity.

## 3. Owner decisions

**Product:**
- **Name and mascot:** the name is Delia, written as the wordmark DELIΔ. The mascot is a soft rounded triangle with two dark eyes and no mouth: the bottom edge ripples as a live sound wave, a detached red light shows above the top corner while recording, she peeks from the notch when a meeting is detected, she spins once with a ✓ when notes are ready, and she blinks. She is drawn in code. The owner's brand kit fixes her shape, the icons, wordmarks, colours, motion and sounds: the assets are in `shared/brand/` and described in `docs/brand/`.
- **Identity:** `cloud.lazarev.delia`, for the Mac bundle id, the Windows app identifier and the credential-store service. It is the only lazarev.cloud string allowed in the repo.
- **What stays from Coucou:** meetings, plus hold-a-key dictation and the local MCP server for saved calls. Everything else is dropped, including Claude Code sessions, crypto, phone apps and relays.
- **Slack:** off for now. A real Slack integration gets its own design later.
- **Home:** today's upcoming meetings. The calendar is refreshed in the background while connected (§7.2).
- **Summary engines:**
  - Claude through the Anthropic API.
  - ChatGPT through the OpenAI API.
  - Any OpenAI-compatible endpoint: LiteLLM, a self-hosted llama.cpp server, Ollama, LM Studio and so on.
  - On the Mac also Apple Intelligence.
  - No CLI-based engines.
- **Speech languages:** Delia works best in English, Russian and Spanish, and well in the others.
- **Russian:** transcribed by the same multilingual model as every other language (§7.8).
- **Spanish:** transcribed by the same multilingual model (§7.8).
- **NPU on Windows** through OpenVINO, accepted by a tolerance rule (§7.8).
- **Interface languages:** English, Russian and Spanish (Spanish added by the owner, 2026-11-17).
- **Automatic summary and title** (2026-11-25; on the Mac too, 2026-11-27): a note saved ready gets its summary and a title without a click, on by default for an engine on this computer and, for any other host, from the moment the user chooses that engine or saves its address, which is the consent, with no further decision asked (owner, 2026-11-25: "as auto as nearly possible but without decision for user"), and a switch to turn it off; the title replaces only the one Delia gave the note, never one the user typed or a calendar event's ([Summary and follow-ups](../docs/specs/summary.md) R24 to R27). The built-in local engine is On this PC, and On this Mac ([Summary and follow-ups](../docs/specs/summary.md) R28 to R30).
- **Paid notetaker features** (2026-11-17): everything the paid plans of call notetakers offer that a local, single-user app can do comes to Delia (`plans/2026-11-17-windows-parity.md`).

**Structure:**
- Two native apps: Swift on the Mac, Tauri on Windows. They share specs, strings and data (§4), and nothing else.
- A new private repository `delia`, public only from the first release. The Coucou fork stays as it is, for the upstream PRs.
- Docs use progressive disclosure, with no skills and an inspectable layout (§5).
- **The Mac app is built, run and tested by a Claude Code session on the owner's Mac.** Development builds are signed with the owner's free personal Apple team, so macOS keeps its permissions across rebuilds. Every Mac setup, build, test and measurement runs on that MacBook; there is no macOS CI (2026-11-04).
- **The Mac app** (2026-11-04, `plans/delia-mac-design.md`): native only (Swift 6, SwiftUI, AppKit), macOS 26 or later, as fast and power-efficient as Apple Silicon allows, with Coucou's presence ideas (a notch island invisible at rest, the mascot drawn in code) applied to meetings. Either platform may build a phase first.
- **Before going public:** a name-collision search of app stores, GitHub, the web and the domain. No trademark-register search.

## 4. Repository layout

```
delia/
├─ AGENTS.md          entry point: what Delia is, the rules, the one check command, link to docs/README.md
├─ CLAUDE.md          one line, "@AGENTS.md", so every harness reads the same file
├─ README.md          for users: what Delia does, install, link to docs/
├─ LICENSE            MIT, with Louis Raillé's notice (ported code) and the owner's
├─ NOTICE.md          generated: ported Coucou code, libraries and every model with its license
├─ docs/              the doc tree (§5)
├─ shared/            data both apps use, so behaviour cannot drift
│  ├─ strings/        the one string catalog (English, Russian, Spanish); generated into each app
│  ├─ config/         defaults: detector timings, meeting-app lists, calendar refresh, limits,
│  │                  model manifests (URL, allowed redirect hosts, size, sha256, license)
│  ├─ licenses/       licence texts of what Delia ships
│  ├─ fixtures/       test data both test suites run (§6.1), including example note files
│  └─ brand/          the mascot SVGs, colour and sound tokens; the rendered app icons,
│                     tray icons and wordmarks, committed
├─ apps/
│  ├─ linux/          build, packaging and check scripts for the Linux build of windows/
│  ├─ mac/            project.yml (XcodeGen), Packages/DeliaCore, Packages/DeliaKit, App/
│  └─ windows/        crates/ (Rust workspace), ui/ (Svelte + TypeScript), shell/ (Tauri)
├─ tools/             python tools/delia.py <command> (standard library only)
└─ .github/workflows/ shared.yml, linux.yml, windows.yml
```

Rules:
- `shared/` holds data, never code.
- An app reads shared data at build time (generated files, `include_str!`, resources) or from its own bundle at run time. It never reads it from a path on the user's machine.
- The brand renders (icon files, sound files) are made once with standard tools, committed, and redone by hand when the brand changes. They are not generated by `tools/`.

## 5. Docs: progressive disclosure

The path is short, and each level says just enough to choose the next:

`AGENTS.md` → `docs/README.md` (every doc, one line each) → the doc → the section → the code paths it names.

```
docs/
├─ README.md          generated index: every doc with its scope line, grouped by folder
├─ specs/             behaviour both apps implement, one doc per feature
├─ architecture/      overview, modules and dependencies, storage, privacy and network
├─ platforms/         mac.md, windows.md, linux.md: OS APIs, permissions, packaging
├─ operations/        build, CI, release, signing, versions, update channel
├─ development/       setup, tools/delia.py, testing, writing docs, strings, porting from Coucou
└─ brand/             identity, colours, motion and sounds of the mascot, icons and wordmarks
```

**Shape of every doc:**
- `# Title`, then one line on what it covers, with its code paths.
- One topic per file, with a kebab-case name.
- Current state only; git keeps the history.
- No written outline: the headings are the outline. `tools/delia.py outline <doc>` prints them, and GitHub shows them.

**Shape of a spec** (`docs/specs/<feature>.md`):
- What the user sees.
- Rules, `R1…Rn`.
  - Each rule is testable.
  - Rule numbers are never renumbered or reused. A removed rule stays as `R4 (retired)`.
- Settings and defaults, pointing at `shared/config/`.
- Failure and privacy behaviour.
- Fixtures.
- Code: the Mac and Windows paths.
- Tests name the rules they pin, for example `spec: detection R3`. A rule only a person can check is marked `(manual)`.
- Each module's header comment names its spec.

**`tools/delia.py`** runs on both platforms and in CI:
- `check` runs all of the following.
- `docs`:
  - `docs/README.md` matches what `docs --write` would generate.
  - Every link resolves, and every doc has its scope line.
  - Every code path a doc names exists.
  - Every module is named by a spec or an architecture doc.
- `rules`:
  - Every live rule has a test that names it, or is marked `(manual)`.
  - Every rule a test names exists and is not retired.
- `strings`:
  - String keys are written out in full in code, never built at run time.
  - It generates typed accessors for each app: a Swift enum and a TypeScript const. A missing key is a compile error, and an unused key fails the check.
- `fixtures`: every fixture is read by both test suites, or is marked as belonging to one platform.
- `notice`: generates `NOTICE.md` from the model manifests and the list of ported code.
- `outline <doc>`.

**No skills.** Repo knowledge lives in the doc tree and the tool, so every harness and every person sees the same thing.

**Docs are gated:** a behaviour change and its docs land in the same commit (an `AGENTS.md` rule), and `tools/delia.py check` gates CI. If the owner keeps a control-center repo, it links to Delia's `AGENTS.md`. Delia copies no cross-project rules.

## 6. Architecture

### 6.1 Shared contract

**Pure rules:** both apps write them, Swift and Rust, against the same fixtures in `shared/fixtures/`:
- **The recording pipeline**, as a state machine: state × event → next state + effects. It encodes every guarantee in §7.1. Each platform only implements the effects (capture, write, transcribe, delete, call the AI).
- **The detector state machine** (§7.3).
- **Event picking and the upcoming list** (§7.2).
- **The summary request and its parsing** (§7.4).
- **Speaker merging and voice-print matching** (§7.5, §7.6).
- **Markdown export.**
- **The setup step runner** (§7.11): which steps start, wait, retry or are skipped.

All pure rules take the current time as a parameter. Only `store` reads the clock.

**The note file:**
- One format, carrying a `schemaVersion`, and defined by its spec plus example files in `shared/fixtures/note/`.
- The examples include valid and invalid notes. Both apps must read each valid one and write it back byte-for-byte identical, and must reject each invalid one.
- Changes are additive, or come with one migration per version in `store`.

**Windows-only rules** have Windows-only fixtures: the NPU calibration tolerance (§7.8).

### 6.2 Modules

The same modules, with the same jobs, on both apps:

| Module | Job | Mac | Windows |
|---|---|---|---|
| core | The pure rules from §6.1. No I/O, no clock, no OS calls. | `DeliaCore` package | `delia-core` crate |
| audio | Microphone and system-audio capture; which apps hold the microphone | `DeliaKit/Audio`: Core Audio process tap, process objects | `delia-audio`: WASAPI capture and loopback, audio sessions |
| speech | Transcription, diarization, voice prints, accelerators | `DeliaSpeech`: FluidAudio (Parakeet through Core ML) and sherpa-onnx (diarization, voice prints) | `delia-speech`: sherpa-onnx, OpenVINO |
| calendar | Current, next and today's events | `App/`: EventKit | `delia-core` (rules), `delia-net` (Google OAuth and Calendar API, private links), `shell/` |
| store | Note files, settings, secrets, the clock, one atomic-write helper, migrations | `DeliaKit/Store`: files and Keychain | `delia-store`: files and Credential Manager |
| net | One HTTP client (no redirects, capped bodies, timeouts) and one download helper (redirects only to the manifest's allowed hosts, sha256 check) | `DeliaKit/Net` | `delia-net` |
| ai | Summary engines: the Anthropic API, the OpenAI-style API (OpenAI, LiteLLM, llama.cpp, Ollama, …), the built-in local one, and on the Mac Apple Intelligence | `DeliaCore`, `DeliaKit/Net`, `App/` | `delia-core`, `delia-net`, `shell/` |
| notes | Runs the pipeline and the detection loop, executing the effects from `core` | `DeliaKit/Notes` | `delia-notes` |
| app | Main window, notch or island, menu bar or tray, prompt, mascot, settings | `App/` (SwiftUI + AppKit) | `shell/` (Tauri commands) + `ui/` |

Dependency rules:
- `core` uses nothing.
- audio, speech, calendar, ai, net and store may use `core`, `net` and `store`.
- `notes` may also use audio, speech, calendar and ai.
- `app` and `shell` may use anything; they alone use the UI framework or Tauri.
- Tauri commands only parse input, call a module and return.

How the rules are enforced:
- **Windows:** the crate graph enforces them.
- **Mac:** there are two packages. `DeliaCore` keeps the pure rules apart and fast to test with `swift test`. `DeliaKit` holds one target per module (`DeliaStore`, `DeliaNet`, `DeliaAudio`, `DeliaSpeech`, `DeliaNotes`, and later ones), and the target dependencies enforce the rules, as the crate graph does on Windows. The `import`-line check planned earlier is dropped: it cannot work inside one target.

### 6.3 Storage, secrets, network

**Data folders:**
- Mac: `~/Library/Application Support/cloud.lazarev.delia/`.
- Windows: `%LOCALAPPDATA%\cloud.lazarev.delia\`, never the roaming `%APPDATA%`. On a roaming profile, Windows would copy audio and about 2 GB of models to a server.
- Notes live in `notes/<id>/note.json`.
- Audio is kept until the pipeline has transcribed it, diarized it, computed the voice prints and saved the note. Then it is kept for re-transcription under a local budget (`audioRetentionBytes`, recording R31), and the oldest is swept beyond it. It never leaves the computer. (Amended 2026-11-02 by the owner: re-transcription with another engine, and a retention budget instead of always deleting.)

**Secrets** are kept only in the OS store, under the service `cloud.lazarev.delia`: the Mac Keychain, and on Windows the Credential Manager with target `<key>.cloud.lazarev.delia`.

**Network:** Delia contacts only the services below. `docs/architecture/privacy.md` lists what each one receives.
- **Model downloads:** pinned URLs, redirects only to the hosts listed in the manifest, sha256-checked. Files Delia had to patch are hosted on the `delia` releases.
- **Google OAuth and Calendar (Windows),** after the user connects: every 10 minutes while Delia runs, and at each recording start.
- **A calendar's private link** (Windows) the user saved, in place of Google.
- **The AI endpoint** the user chose.
- **The webhook** the user saved, on a click.
- **The update check** against the `delia` releases.

## 7. Features

Each subsection becomes one spec. "From" names the Coucou code to port: the fork's paths and the branches `till/meetings` and `till/meetings-mac`.

### 7.1 Recording and transcription
- Record the microphone and system audio, with a live transcript. Then the pipeline runs in this order:
  1. final transcript
  2. diarization and voice prints
  3. note saved and synced
  4. audio kept under the retention budget (§6.3), the oldest swept
  5. summary
- Guarantees, kept from Coucou and pinned by the pipeline fixtures:
  - A failed step keeps the audio for retry.
  - The note is saved and synced before any audio is swept.
  - Lost-audio warnings stay in the note.
  - Exact digital silence is skipped.
  - A failed chunk fails the run; it never saves a partial transcript as complete.
- **Export:** Markdown.
- **From:** Windows `notes/`, `speech/`; Mac `NoteTaker`, `NoteAudio`, `NoteModels`, `ParakeetEngine`.

### 7.2 Calendar
- **Home:** lists today's upcoming meetings. Recording can start from the list, and a heads-up comes a couple of minutes before a meeting starts.
- **Refresh:**
  - Windows: Google Calendar every 10 minutes while connected (the interval lives in `shared/config`). The access token is kept in memory until it expires, so a refresh is one call.
  - Mac: EventKit is local, so Delia follows its change notifications.
  - Known limit on Windows: a meeting created less than 10 minutes before its start may get no heads-up. Detection and the recording-start lookup still name it.
- **Each recording** takes its title, attendees and agenda from the current event.
- **Event choice:**
  - Only timed events that are not cancelled and not declined, with `start − lead ≤ now < end`.
  - Prefer events with a conference link, then the start closest to now.
- A calendar title is kept over the generated title.
- **Calendar sources:**
  - Mac: EventKit, covering accounts added to macOS.
  - Windows: any calendar by its private link ([Calendar](../docs/specs/calendar.md) R13), or Google, with a bring-your-own OAuth client.
    - Delia ships no client. The user or their company creates a Desktop client (Internal consent screen), and its ID and secret are stored as secrets, never in `shared/config`.
    - Scope: read-only.
    - The refresh token is kept in the credential store.
- **IT dependency:** both platforms depend on the Workspace admin allowing Google Calendar access to an app (Windows) or to macOS. The owner files that request with IT in Phase 0.
- **From:** meetings plan W1–W3 and M1, and `windows/docs/google-calendar.md`.

### 7.3 Meeting detection
- Delia follows the system's notifications of which meeting apps hold the microphone, with no polling, and feeds the detector state machine.
- Defaults come from `shared/config`: sustain 5 s, grace 20 s, prompt 30 s.
- What happens:
  - A one-click prompt: "Meeting detected · {event or app}".
  - Opt-in automatic recording for native apps only; browsers only ever prompt.
  - A recording that detection started, or that a call plainly corroborates, stops by itself at the call's end ([Meeting detection](../docs/specs/detection.md) R5), and any recording after a long quiet ([Recording and transcription](../docs/specs/recording.md) R34).
- Process names come from the live probe: Google Meet in Brave showed up as the process `brave` holding the microphone. Whether muting releases the microphone is not yet known.
- **Mac:** event-driven, with no polling: a listener on the default input's `kAudioDevicePropertyDeviceIsRunningSomewhere`, then the Core Audio process objects' `kAudioProcessPropertyIsRunningInput` and `kAudioProcessPropertyBundleID`, matched against bundle ids in `shared/config/` (`plans/delia-mac-design.md` §5).
- **Phase:** right after record and transcribe (§9).
- **From:** meetings plan W4 and M2 (`meetings/mod.rs` on `till/meetings`).

### 7.4 My notes and the summary
- **Notes editor:** open during the call and after.
- **The summary request** puts the title, attendees, agenda and the user's notes before the transcript. It keeps the user's notes as the backbone of the key points.
- **Engines, in two protocols:**
  - The Anthropic Messages API (Claude).
  - The OpenAI-style chat API, with these presets:
    - OpenAI (ChatGPT models)
    - LiteLLM
    - llama.cpp server
    - Ollama
    - LM Studio
    - a custom base URL

    Each preset takes a base URL, an optional key and a model.
  - On the Mac also Apple Intelligence. It is gated at run time on macOS 26. Because its context window is small, it summarizes the transcript in parts, as `NoteTaker.swift` does. That path is a Mac-only part of the summary spec, with its own fixtures.
- **Keys** are kept in the OS store. Model clients never follow redirects.
- **MLX on the Mac** is a candidate fifth engine: a larger local model on the GPU for long calls. The summary phase compares it with Apple's on-device model and an OpenAI-compatible local endpoint (quality, memory, heat on an Air) and adds it only if it clearly wins.
- **Built on the same request, each sending only to the engine the user chose, and only on a click:**
  - Ask anything across the saved meetings (Phase 4).
  - One-click follow-ups such as "List actions" and "Write follow-up email" (Phase 3).
  - A pre-meeting brief from the attendees and earlier notes with them (Phase 4).
  - Templates for kinds of meetings, such as a 1:1 or a standup (Phase 3).
- **From:** meetings plan G1; Windows `text_ai`, `claude`, `openai_compat`, `local_chat`; Mac `NoteTaker` (Apple Intelligence).

### 7.5 People and speakers
- The attendee list is editable.
- When renaming a speaker, the user picks from the attendees.
- The summary may suggest a name for a speaker label:
  - shown as "Ana Ruiz?" and applied only with one click
  - never applied on its own
  - never offered for the user's own microphone
- **From:** meetings plan G3 and G4.

### 7.6 Voice prints and voice memory
- Each speaker turn gets a voice print during the pipeline run (§7.1): sherpa `SpeakerEmbeddingExtractor` (CAM++) on both platforms, with the same model and quantization, so prints made on a Mac and on a PC are comparable.
- Optional, off by default: remembered voices.
  - Only vectors are stored, never audio.
  - Each vector records its model.
  - Settings has Forget and Forget all.
- Matching (hw-tests B4, clean read speech, so a best case):
  - A remembered voice is a print averaged over several turns; single turns are never compared with each other, since same-speaker and different-speaker pairs overlap.
  - Turns shorter than about 1.5 s are never labelled automatically.
  - Coucou's diarizer setting (cosine distance 0.7, complete linkage) is too loose to reuse as is: 23 % of different-speaker pairs pass it.
- **From:** meetings plan G5 and G6.

### 7.7 Slack (later)
Off for now. There is no Slack code, setting or network access. A real integration gets its own design later, and nothing is shaped for it in the meantime.

### 7.8 Speech engines

**Default engine:**
- Windows: Parakeet Ultra, moondream's post-training of Parakeet TDT 0.6B v3, on the CPU, through sherpa-onnx's int8 export.
- Mac: Parakeet through FluidAudio's Core ML model, which Core ML places on the Neural Engine where it can; the placement is measured, never assumed. Mac chunks are at most 14.96 s, one FluidAudio pass each (`plans/delia-mac-design.md` §4).

**No language to choose** (owner): Russian and Spanish go through the same model as English. Parakeet has no Chinese, so on Windows SenseVoice Small reads the parts of a call Parakeet is unsure of and that turn out to be Mandarin or Cantonese (speech R13, owner, 2026-12-23).
- Both apps run Parakeet Ultra for every other language. On the Windows bench it is more accurate than v3 on every language at the same CPU time ([Windows](../docs/platforms/windows.md#speech-engine)); a PC with v3 from an earlier version keeps using it, with setup complete and nothing to do, while Ultra downloads in the background, then deletes it.
- The Mac's language label and its unused GigaAM settings go in a Mac session.
- **First launch** opens a guided setup screen.
  - Every step that needs no answer starts at once in the background, in parallel where it can, without waiting for the user. Examples: model downloads with their sha256 checks, the OS and disk-space checks, microphone and system-audio test recordings, NPU detection and calibration.
  - A step waits only for the steps it depends on. For example, calibration starts as soon as its model has landed.
  - Steps that need the user are cards. Examples: OS permission prompts, connecting a calendar, choosing a summary engine and entering its key. Cards never block the automatic steps, and every card can be skipped.
- **Defaults are picked automatically:**
  - The NPU is used when it is present and its calibration passes.
  - The microphone and output device follow the system, the same as Coucou's routing.
- **The app is usable during setup.** Each feature turns on when its steps are done. Record works while the speech models are still downloading: the note waits and is transcribed when its engine lands (owner, 2026-11-04).
- **Launch at login** is on by default, switchable in Settings (owner, 2026-11-04). Setup progress shows on the home page until everything is done or skipped.
- **A failed step** shows why, with Retry. It never stops the other steps.
- **Settings → Setup** shows every step's state and can re-run any step, for example after a driver update or a new microphone.
- The step runner is a pure rule in `core` (§6.1), tested against shared fixtures. Each phase adds its own steps: Phase 0 builds the runner and the screen, with the OS-version and disk-space steps.
- **The data folder is not a setup step.** It is created at startup, because nothing works without it. If it can't be created, Delia names the folder and the error, then quits.

### 7.12 Update and Coucou import
- **Update:** from the `delia` releases, once the repo is public. Windows downloads an installer with a sha256 check. The Mac build is signed and notarized (Phase 9, release).
- **Coucou import:** on first launch Delia offers a one-click import of the call notes only, converted to the Delia format. Coucou's data stays untouched.
- **Keys** are entered again by hand. On the Mac, reading Coucou's Keychain items would prompt once per item.

## 8. Porting from Coucou
- A module comes over only through its spec: first the spec, then the code with its tests, then the shared fixtures for its pure rules.
- Port the behaviour, not the structure; code is reshaped to fit §6.
- **Licensing:** ported code keeps its MIT notice, and `NOTICE.md` lists it.
  - No Coucou asset is used: not Mochi, the icon, the sounds, `design/` or `docs/media`.
  - The Android and phone-link code is not ported.
- **Duplicates the inventories found** each become one helper: the eight `now_ms`, the twelve HTTP client builders, the two base64 implementations, the hand-written SHA-256 and the ten JSON store owners.
- **The Coucou fork** ends feature work at W5 (`77cca6f` on `till/meetings`). Its branches are reference code.

## 9. Phases

Each phase becomes its own plan and ends with something the owner can run.
- **Gate:** a phase's specs and shared fixtures land with the first platform that builds it, before its code. The other platform lists those fixtures in `shared/fixtures/pending.json` until it catches up. Either platform may lead (2026-11-04).
- **The Mac** is built and tested by a Claude Code session on the owner's Mac. The shared fixtures keep the two apps in step.

**Phases** (reordered 2026-11-04):
0. **Bootstrap:**
   - the repo, LICENSE, generated NOTICE
   - `AGENTS.md`, `CLAUDE.md`, the doc tree
   - `tools/delia.py check`
   - `shared/` with the strings generator
   - CI for the shared checks
   - Mac development signing
   - both apps launch with a menu-bar or tray icon and a main window (home, notes, settings), under the new identity
   - the guided setup screen and its step runner, with the OS-version and disk-space steps; later phases add their steps (models, permissions, devices, engine, calendar, calibration)
   - the owner files the Google Calendar request with IT
1. **Record and transcribe:** capture, the pipeline state machine, the speech model, diarization, voice prints, the note store and format, the notes list and detail, Markdown export. On the Mac also the speech gate, the recording island with the mascot, and the first run with no setup (`plans/delia-mac-design.md` §12): a plain My notes editor, Pause and Resume, and recording that never waits for a model.
2. **Meeting detection and the prompt:** the detector, the one-click prompt, opt-in auto-recording for native meeting apps.
3. **Summary and My notes, the notes core:** the two engine protocols with their presets, Apple Intelligence on the Mac, MLX compared as a candidate, summary, to-dos, the notes editor, My notes and Enhanced, one-click follow-ups, templates, and the local MCP server for saved calls.
4. **Calendar and home; people and speaker suggestions:** the upcoming-meetings home, the heads-up, the pre-meeting brief on click, Ask anything across meetings.
5. **Windows NPU.**
6. **Presence polish:** sounds, the remaining notch and island states, the tray states.
7. **Voice memory.**
8. **Dictation.**
9. **Files:** transcribe an audio or video file the user picks or drops on Delia: its sound track is read and made into a note, as a recording is, with the same transcript, speakers and export (owner, 2026-11-16).
10. **Release:**
   - update channel, Coucou notes import
   - Mac Developer ID signing and notarization, which needs the paid Apple Developer Program (99 USD a year); otherwise users allow an unsigned app by hand
   - the Windows signing decision
   - the name-collision search
   - then the repo goes public

## 10. Global constraints

- **Platforms:** macOS 26 or later (2026-11-04), Apple Silicon only; Apple Intelligence is still checked for readiness and language at run time. Windows 11. The NPU path needs an Intel NPU and driver; the versions tested are recorded in `hw-tests`.
- **Dependencies:** latest stable, checked against upstream releases, pinned exactly.
  - Mac: Swift 6, SwiftUI + AppKit, FluidAudio, sherpa-onnx, XcodeGen.
  - Windows: Tauri 2, Svelte 5, sherpa-onnx, and the OpenVINO runtime as an optional download.
  - Anything else needs a line in `docs/architecture/` saying why.
- **Nothing hardcoded:** URLs, limits, timings, model manifests and repo coordinates live in `shared/config` or the build config.
- **Strings:** English, Russian and Spanish, through `shared/strings`, with literal keys and typed accessors.
- **Secrets:** only in the OS store. Never in a command, file, log line, error or test fixture.
- **Tests:**
  - every pure rule against the shared fixtures
  - one failing-first test per bug fix
  - hardware tests opt-in and marked
- **CI:**
  - `shared.yml` runs `tools/delia.py check`, and `linux.yml` the Linux checks, on every pull request.
  - `windows.yml` runs by hand.
  - There is no macOS CI (2026-11-04): every Mac check runs on the owner's MacBook, through one local command, before each pull request.
- **Idle CPU:** zero beyond the two background tasks in §2.
- **Clicks:** never act for the user without a click, except opt-in automatic recording, stopping a recording by itself at its call's end, and the automatic summary and title of §3. Never edit another program's files.
- **Commits:** small, with plain messages, no trailers.

## 11. Open questions for the owner

- **The brand's licence,** before the repo goes public (Phase 9): MIT with the code, or reserved apart from it, as Coucou does for its artwork.

## 12. Calls made for the owner (check these)

- No Mac App Store build: Coucou's Notetaker was never in its App Store build.
- The docs are in English. `tools/delia.py` is Python with only the standard library.
- **Windows UI:** Svelte 5 components with scoped styles. The logic lives in plain TypeScript modules tested with `node:test`.
- **"ChatGPT"** means the OpenAI API with a key. A ChatGPT subscription works only through the Codex CLI, which is out.
- **Apple Intelligence** stays as the Mac's zero-setup summary engine.
- **The Mac's code** is organized as two packages, with one target per module inside `DeliaKit`, not one package per module.
- **The NPU moves into Phase 5.**
- **Either platform may lead** a phase (owner, 2026-11-04).
- **Coucou import** brings notes only; keys are typed in again.
- **MCP setup** goes through each client's own install flow (a bundle, a deep link, or a command to copy); Delia never edits other programs' files.
- **Dictation's first version** is hold, transcribe, paste, plus the dictionary.
- **Icons and sounds** are rendered once and committed; the tool doesn't render them.
- **At rest Delia is hidden**, and her breathing plays only on screen.
- **Windows builds stay unsigned** until the release phase.
- **The Coucou fork** gets no new feature work after W5.

## 13. Left to the builder

- Project files, CI runner images, and the module split below §6.2.
- The mel and feature pipeline for the NPU.
- The installer format.
- How the note editor and settings pages look, within the brand tokens.
