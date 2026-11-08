# Delia Mac Phase 1: transcription implementation plan

> Execute the checked steps in order using the repository's docs and tools. This document is a draft, not authorization to execute its commits or branch commands during drafting.

**Goal:** A recorded Mac note becomes a durable, timed transcript with local speaker separation and stored voice prints. Record never waits for models. Delia downloads and verifies its own models, resumes pending work after installation or a crash, supports Retry and re-transcription, supplies live lines and a time-based viewport model, and proves the system speech gate before app work begins.

**Architecture:** `DeliaCore` owns deterministic pipeline, transcript, Auto, voice, retention and follow rules. `DeliaNet` owns manifest validation, HTTP, resumable files and installation events. `DeliaSpeech` owns serialized local model adapters and decoder residency. `DeliaNotes` composes `DeliaStore`, `DeliaAudio` and `DeliaSpeech`; a serial queue executes effects, with one acquisition per engine used by a run. Store mutations are atomic compare-and-save operations. The app wires existing recording/setup controllers to these services; its observable model contains one selected transcript and lightweight updates, never a clone of the notes list. SwiftUI views belong to the following app work.

**Tech Stack:** Observed Swift 6.4.2 / Xcode 27.2 (the prerequisite does not enforce an exact compiler pin), Swift 6 strict concurrency, Swift Testing, macOS 26+ / arm64; Foundation, URLSession, CryptoKit, Core ML, Observation and Darwin. FluidAudio **exactly 0.18.2**, revision `e396cf780c4abf8e395087467c0585d3b0d17f68`, enabling only its `Diarizer` trait in addition to ASR. No TTS, NemoTextProcessing, HTTP library, Python runtime dependency or cloud service. Python standard-library loopback/scoring tools are test tools only. Product sherpa-onnx 1.13.8 is required for diarization in Task 4B; ASR remains Parakeet Ultra only (Task 9).

**Spec:** `plans/delia-mac-design.md` §§1–4, 6–12 wins for Mac. Recording R1–R12, R18–R35 and capture's R36; speech R1–R11; voice-prints R1–R6; models R1–R6; setup R1–R20 plus the explicit Mac additions R21/R22; the Mac note schema. Read `docs/README.md`, the design, the committed capture plan for context, `docs/platforms/mac.md` and the indexed engine-gate evidence, then the prerequisite code. No speech-gate implementation-plan file exists in f3cd812; do not require one. Owner decisions in this request override older shared wording.

**Status:** drafting probes are recorded below. The latest drafting recheck found `decision.variant: ultra`, `decision.russian: parakeet`, `status: selected`; the current Mac docs record its accepted owner battery baseline. This revision does not reproduce that engine-only baseline. Verify the complete gate acceptance again at implementation, not only this decision field. The tuned offline diarizer **fails the real boundary speaker-count gate**; Task 4B is selected. These are explicit acceptance gates, not passes inferred from a successful build. Implementation starts after the engine gate and capture prerequisites land; the system gate must pass before app implementation starts.

## Global Constraints

- During drafting, the only writable repository file is `plans/2026-11-05-phase-1-mac-transcription.md`. Never modify another plan, commit, push or switch branches. For this reconciliation, build/run only under `/private/tmp/claude-501/-Users-lazarevtill-Documents-GitHub-delia/51c4aa50-2f79-4a62-bc50-50e7446f72e1/scratchpad/transcription-reconcile/`, from `git archive f3cd812` (or a removable detached worktree). Never build or run checks in the active checkout; the owner is testing there. Leave the plan untracked and its local exclude unchanged.
- All implementation, package/build checks and hardware measurements run locally on the owner's MacBook. No macOS CI. No keyboard/mouse input, XCUITest, answering system dialogs or password entry. The drafting agent never runs sudo. Only the explicitly labelled owner energy procedure uses `sudo -n`; it fails if authorization is unavailable.
- Identity is `cloud.lazarev.delia`, display name Delia, read from bundled `shared/config/app.json`; no other owner's infrastructure strings. The Mac data folder is `~/Library/Application Support/cloud.lazarev.delia/`, supplied through `DataDir.system(identifier:)`. macOS 26.0+, Apple Silicon only. Windows remains Windows 11 build 22000+, with its existing LOCALAPPDATA folder; nothing in this work changes Windows.
- Windows and Mac require no compatibility: not notes, settings, model files, voice prints or embeddings. Never edit `apps/windows/` or `shared/config/models.json`. Add a per-platform spec line where rules differ. Replay shared fixtures only when they pin the same rule. New Mac-only fixture families list Windows in `shared/fixtures/pending.json`. Windows findings go in Mac design §11 during implementation, not into a Windows fix.
- Every dependency/toolchain remains exactly pinned to an eligible stable release at least 14 days old, checked against upstream and documented in `docs/architecture/dependencies.md`. FluidAudio 0.18.2 is the only approved package exception. No replacement package from an unknown maintainer. CAM++ v2 is excluded because it is beta and under 14 days old. There is no eligibility-approval step for it.
- Identity, repository coordinates, URLs, allowed hosts, model hashes/sizes, limits and timings live in `shared/config/`. Bundle shared files at build time; modules receive decoded values. Tests locate fixtures via `#filePath`. No product code reads the checkout or a developer home path. Audio's one `sampleRate` remains the committed `DeliaCore` constant.
- All visible strings, errors, stage names, speaker names and Retry download labels use literal generated catalog accessors, English and Russian. Use capture's platform-scoped catalog support so regeneration does not alter Windows output. Add accessors with `python3 tools/delia.py strings`, never hand-edit them. Core receives localized names as arguments.
- Secrets live only in Keychain/Credential Manager. This work needs none. Log only fixed error codes with explicit `.public` privacy through `os.Logger`. Never log transcripts, audio, titles, attendee data, user-home paths, URLs, raw errors or secrets. Set FluidAudio offline/logger policy once through `ParakeetEngine.silenceFluidAudio()` before any FluidAudio call; never call its model downloader, auto-recovery or model preparation fallback.
- No telemetry or analytics. Audio, embeddings and call text stay local. Product network activity here consists solely of pinned model GETs. The product's other allowed exceptions remain chosen-provider summaries, calendar reads, update checks and an explicitly enabled local MCP client's own provider; none is implemented here.
- Recording needs a click and working storage/audio, never an installed model. There is no detection, automatic recording, calendar, summary, note-page/editor, island, mascot, global shortcut or new permission UI here. Never edit another application's files. Automatic speaker labels are proposals, never verified identities.
- No idle timer/background loop except the product's opt-in detection and connected-calendar exceptions, neither used here. Model events wake waiting notes once; no polling for installed files. Live ticking exists only while recording, ready to decode and at least one live view is visible; hiding the last view, Pause and Stop cancel it. Hidden recording neither polls the live buffer nor loads/warms an ASR model for live work. Setup load checks release models when done.
- Capture owns C real-time callbacks, rings, converter/WAV writer and the 30 s live buffer. Transcription never adds work to an IOProc or changes capture's clock. `LiveSlice.start` and chunk offsets are absolute sample indices on the Record timeline, including silence, pause and sleep. Stop's cutoff is captured before waiting; live cancellation never delays reading it.
- A source set is complete only when **every** durable `NoteHeader.recorded` entry has its regular, nonsymlink, valid WAV. Open-but-silent counts. Never infer participation from `received` or whichever files survived. A partial retained set disables re-transcription and never replaces the saved transcript. Partial leftovers still count against the ready-audio budget.
- Retention sweeps only ready notes, oldest first/ties by id, after durable save or launch recovery. Processing, pending-model and failed audio is protected. A deletion failure after a successful ready save leaves the note ready. Separate save and sweep results; never turn a successful save into `save-failed` because the following sweep failed.
- One shared decoder per engine; serialized decode calls, reference-counted leases, cancellation-safe acquisition, no whole-recording array. A normal run acquires once, releases before diarization and releases on every other exit. Do not assume release of one handle unloads a decoder still serving live work. Pause final processing at a safe chunk boundary while live work needs memory; measure remaining coexistence.
- Run after Stop at `.utility`, live at `.userInitiated`. The single ModelAdmission coordinator covers setup loads/warm-up as well as live and final residency. Processing holds `beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason:)`, ended via `defer` on success, failure and cancellation. Do not hold it while waiting for a model. Recording retains capture's separate `.userInitiated` activity. FluidAudio's internally elevated tasks are measured and disclosed, never described as efficiency-core-only execution.
- Store and observable events carry note id, recording generation where applicable, run/language revision and sequence captured **before** asynchronous work. Check them before persistence and after every suspension. A stale task may clean up only its own lease; it cannot save over a new run, language choice or recording.
- A failing test precedes each implementation change. Swift Testing only. Rule tags are `// spec: <spec> R<n>`. Fixture replay rejects unknown/missing keys and variants, wrong types, missing required fixture files, empty required cases/traces and omitted nullable fields; optional fields are only those the fixture format permits. Never remove a pending entry on a partial replay.
- Every behavioral commit includes current-state docs: `# Title`, one scope line naming real code paths, no plans/tasks/handoffs/history. Regenerate `docs/README.md`. Every hardware test is opt-in with `DELIA_HW_TESTS=1` and has its own row in `docs/development/hardware-tests.md`. Skips do not pass an acceptance gate.
- Before **each** commit, including docs/merge cleanup, both `python3 tools/delia.py check` and `apps/mac/scripts/check-all.sh` must pass. Use small imperative commit subjects, no trailers, no `--no-verify`, no force push. Implementation branch `mac/phase-1-transcription`; finish with `--no-ff` and delete that branch locally and on origin. Drafting runs none of those branch commands.
- LF on text, including generators. Named measurement artifacts go under `_prive/transcription/<tested-SHA>/`; the evidence index contains tested SHAs, config/model fingerprints, artifact hashes, commands, hardware and pass/fail/not-run. It never embeds call content. Public-fixture debugging data stays under `_prive/`, not in product logs.

## Review Focus

1. **A download is safe to load only after verification:** `rangeResumeAndOutsideRedirectAndVerifiedRenameRepair`, `wrongRangeNeverAppends`, `verifiedRenameFailureSurvivesRetry`, `nestedPathsRejectAliasesAndSymlinks`.
2. **A failed or obsolete run cannot destroy the note:** `missingRecordedSourcePreservesTranscript`, `languageSaveFailsBeforeUse`, `staleRunCannotSave`, `saveBeforeSweepAndDeleteFailureStaysReady`.
3. **Exactly the intended inference work runs:** `autoDecodesEachChunkOnceAndAcquiresOneDecoderPerRun` (including release before diarization), `activityEndsOnEveryExit`, plus hardware AMI/two-voices criteria.
4. **Live lines and position survive asynchronous updates:** `liveUsesAbsoluteOffsetsAndStableIDs`, `followOnlyIfPreviouslyAtBottomAndFinalAnchorsByTime`, `finalReplacementRemovesLiveIDsAndOthersAndAnchorsByTime`.
5. **The first record and full system work:** `recordDoesNotAwaitModels`, `installEventRunsPendingNotesOnce`, `liveBothSourcesLatency`, `stopToReadyAndTwoHourTranscript`, owner full-run energy comparison.

## Prerequisite contracts and additions

The implementation base is **f3cd8120bdd0eaf450ecd3ec0265302526e5e78c**, branch `mac/phase-1-capture`, PR 16. Plan 2 is code-complete with clean reviews; only the owner's hands-on gate remains open. Its plan prose is not an API reference. Every baseline below was read from `git show f3cd812:<path>`; compile probes use an archive of that exact commit. Earlier drafting measurements below remain historical evidence, not proof that an older scratch controller matches this base. Implementation acceptance waits for the owner gate and complete engine evidence, not merely a decision field.

| Owner / existing files at f3cd812 | Exact contract and preserved behavior |
|---|---|
| `DeliaCore/{Rate,Words,Chunks,Cut,Text,CaptureTypes,SetupRunner}.swift` | `sampleRate`, `samples`, `seconds`, `TimedWord`, `Chunk`, `ChunkPlan`, `planChunks`, `quietest`, text helpers; `NoteHeader`, `NoteBody`, `StoredNote`, capture/source/permission rules and `retentionOrder`; `SetupRunner`, `SetupEvent`, `StepState`. Existing types stay; add only the explicitly named contracts below. |
| `DeliaAudio/{Wav,WavWriter,CaptureBuffers,CaptureWriter,CaptureSession}.swift` | `readWav`, `wavSampleCount`, strict `recordedSampleCount`, `reconcileRecordedWav`; `LiveSlice { start, samples }`, `CaptureSession.live(_:) async throws`, `stop(at:) async throws -> CaptureResult { samples, sources, isComplete }`, `resume() async throws -> Bool`, `didWake() async throws`. Keep bounded drains, exact cutoff, listener/source leases, no-follow WAV creation and incomplete finalization. `WavWriter` and `LiveTail` are internal; measurement access is explicitly isolated in Task 10. |
| `DeliaAudio/{HALDevice,PermissionProbe}.swift`, `DeliaAudioRT`, `DeliaAudioControl` | Keep source occupied/broken health, deferred cleanup, atomics/mailbox/probe flags and all existing tests. No transcription logic enters IOProc, rings, device listeners or the writer. |
| `DeliaSpeech/{Engine,SpeechConfig,ParakeetEngine}.swift` | `SpeechEngine: Sendable`, `chunkPlan`, `decode(_:at:) async -> [TimedWord]?`, reader-based `transcribe`, `warmUp`; `SpeechConfig(json:)`, `withParakeet(version:)`, `parakeetVariant`, `chunkPlan`, `minDecodeSamples`; `ModelManifest(json:)`, `files(of:)`; `ParakeetEngine.load(modelsDir:config:manifest:)`, `silenceFluidAudio()`. Ultra is already selected; no product GigaAM engine exists. |
| `DeliaStore/{NoteCodec,NoteStore,AtomicWrite,DataDir,SetupState,Clock,Disk}.swift` | `update/load/folder/audioKept`, `recover(length:reconcile:) throws -> [ResumeCandidate]`; `sweep` and `saveReadyThenSweep` return **RetentionResult { changed, failures }**, failures carry id/code/source. Keep checked recovery arithmetic and save-error propagation, serial mutation listing, full-body validation before deletion, and ready state on retention failure. `writeAtomic` already uses exclusive no-follow creation and full-sync fallback; leave it unchanged. |
| App `RecordingController.swift`, `PermissionController.swift`, `SetupController.swift` | Keep generation/sequence guards and throwing wake/resume; `launch` logs retention failure codes; `record` calls permission start/end hooks and retries incomplete cleanup before opening sources. `finish` queues only a durably saved `.processing` result with **isComplete** and all recorded WAV lengths. Add callbacks at these transitions, never replace the controllers. |
| App `DeliaApp.swift`, `StartupChecks.swift`, `SingleInstance.swift`, `CaptureRunCheck.swift` | Preserve validated test-data path before any data access, symlink containment, Release refusal, instance timeout, RunCheckReport first-failure semantics, cancellation/configuration reports and capture-check exit status. Only append transcription composition after store/setup/controller construction. |
| `project.yml`, `scripts/check-all.sh`, `scripts/check-capture-controller.py`, `Tests/StartupTests.swift`, `AppTests/*` | Add product dependencies/resources through the existing project groups; keep the StartupTests target and both configurations. The controller script owns an isolated SwiftPM test host; extend its source/dependency inventory, not an invented `DeliaAppIntegration` module. Preserve all existing test files and capture checks. |
| `DeliaSpeechBench/main.swift`, `scripts/speech-energy.sh`, `tools/delialib/energy.py` | Keep meeting modes, strict WAV reading, resource metrics, terminal sampler handshake, bounded child/root-owned sampler shutdown and process-name-aware parse/report/medians. The new bench is separate. Tests import `delialib` after inserting the `tools` directory, as ordinary discovery does. |

Swift package path abbreviations in this table resolve to `apps/mac/Packages/<package>/Sources/<module>/`. App paths resolve to `apps/mac/App/`; scripts to `apps/mac/scripts/`. Files explicitly marked “create”/“complete new file” below are additions, not APIs asserted to exist at f3cd812.

Doc anchors checked at that commit: `docs/specs/recording.md` Rules R1–R36 (Mac paragraphs at R13–R17, R22, R25, R30, R31 and R36); `note.md#mac-envelope` and R1–R9; `setup.md` R1–R20 (Mac R21/R22 are new here); `speech.md` R1–R11; `voice-prints.md` R1–R6; `models.md` R1–R6. Shared rules often describe Windows; append explicit Mac behavior, never silently replace Windows prose. `docs/platforms/mac.md`, architecture/{configuration,dependencies,overview,privacy,repository,storage}, operations/{build,ci}, development/{hardware-tests,strings,tools,writing-docs} and generated `docs/README.md` exist. `plans/delia-mac-design.md` and `plans/2026-11-04-phase-1-mac-capture.md` are tracked at f3cd812. Design §§4 (Speech), 6 (Look and presence), 7 (Power), 11 (What changes elsewhere, and when) and 12 (First run with no setup) exist. Their older alternatives and capture-plan listings do not override the landed code or the owner rulings retained here.

### Compile and commit order

| Commit | Contracts/implementation owned by the commit | Configuration/project ownership |
|---|---|---|
| 1–2 | Pipeline/Auto, then transcript/voice rules and complete fixture readers | Existing configs; fixtures/pending and same-commit docs |
| 3 | DeliaNet download/catalog plus tests | `Package.swift`, `net.json` Mac buffer field; app product dependencies wait for Task 7 |
| 4 | **ModelAdmission/ModelAvailabilityError first**, common diarizer contracts, rejected Fluid diagnostic | `Package.swift` Diarizer trait, lockfile if resolver changes it, dependency/NOTICE docs |
| 4B | sherpa adapter/build/tests | Create `sherpa-diarizer-mac.json` and complete `transcription-mac.json` before the smoke test; `models-mac.json`, `Package.swift`, ignore/build/NOTICE entries |
| 5 | v2 optional fields, store additions and dequeue/retention tests; unchanged recovery/atomic/startup code | Mac-only fixtures/pending; future-schema regression advances to 3 |
| 6 | Pool/runner/progress **and LiveRules/LiveWorker/TranscriptModel before settings**; runner tests only | Consume Task 4B's existing `transcription-mac.json` unchanged; Core/Kit manifests; no app imports yet |
| 7 | ModelWorkQueue/TranscriptionQueue, coordinator, Setup bridge/visible Retry, incremental app wiring and queue/controller regressions | `model-steps-mac.json`, `project.yml`, controller-check script, catalog/generated accessors |
| 8 | Remaining visibility/follow regressions, fixture registration and measured candidate work | Same-commit current-state docs and design amendments |
| 9 | Verify Ultra/Parakeet-only ruling; no routing code/commit | No new engine configuration |
| 10 | Both visibility modes, other bench modes, fake tests and energy wrapper | `transcription-bench-mac.json`, `Package.swift`, measurement build flag and wrapper tests |
| 11 | Strict system evidence validator, negative tests and actual results | `tools/delialib/transcription_evidence.py`, ordinary-discovery test import, docs |

At implementation, build/test **each row before its commit**, not just the final combined tree: Core after 1/2, Net after 3, Speech after 4/4B, Store after 5, Notes after 6, controller host plus Debug/Release app and StartupTests after 7, live regressions after 8, measurement executable/tests after 10, validator/ordinary Python discovery after 11. Run the repository's two full gates before each actual commit. Stage every path named in that row, run `git diff --cached --check` and inspect `git diff --cached --name-only`; the following row may not supply missing compile dependencies. This drafting revision makes no commits.

This plan adds, with tests rather than pretending capture already provides them:

- **Store:** optional run and language revision fields in Mac schema 2, v1 read/upgrade support, `beginRun`, `finishRun`, `failRun`, `replaceLive`, `setLanguage` and a save-only finalization operation. Generation checks and `myNotes` preservation are store tests. Keep `saveReadyThenSweep` for existing callers; the runner uses save-only followed by the pipeline's separate sweep effect.
- **Store test seam:** inject the atomic-write function into `NoteStore.init`, defaulting to the real `writeAtomic`; tests can fail a precise save without permissions, desktop input or damage to user data.
- **Capture/controller:** callbacks `captureStarted(id:generation:read:)`, `captureFinished(_:)`, `capturePaused(_:)`, and access to a closure wrapping `session.live(_:)`; no public mutable session. Stop calls `live.stopAccepting` synchronously after taking the cutoff, then releases live's lease asynchronously. Add controller tests proving model waits and late loads cannot delay Stop or revive stopped live work.
- **Speech:** a leased decoder pool, `DiarizationEngine` reader interface, local model initialization and the eligible Windows CAM++ extractor on the selected sherpa path. Never change `SpeechEngine.decode` into a second, incompatible API.
- **Config:** a typed transcription config reading current transcript/Auto/voice/live fields; new Mac-specific knobs for asset scheduling, diarizer acceptance/configuration, activity reason and system measurements. Shared numeric values remain unchanged unless a Mac-specific rule explicitly replaces them.
- **Observable state:** `TranscriptModel`, `TranscriptDelta`, `ViewportAnchor` and `FollowAction`; no SwiftUI view dependency.

## Earlier drafting evidence and retained decisions

Earlier drafting probes live in `scratchpad/transcription-fix/` and `scratchpad/transcription-live/` beneath the supplied controller scratchpad. This reconciliation uses only `scratchpad/transcription-reconcile/`. These are drafting measurements, not a clean-SHA product acceptance. That earlier scratch repo used capture/store/controller interfaces rechecked through `a0090b1` (2026-11-05); it is not this reconciliation's base. The f3cd812 contract inventory and verification ledger supersede its interface claims. Tasks 8–10 of plan 1 landed the speech bench and energy machinery: reuse `load_settings`, bounded sampler shutdown, terminal task attribution and FIFO acknowledgement; `energy.parse(..., terminal_process=...)` and `medians(..., process=...)` already support the new executable. Preserve its meeting modes and existing measurement tests. Current speech config selects only Ultra, set `parakeet-ultra-coreml`; do not resurrect v3 or confuse the CLI engine label with the manifest set.

**Bounded diarizer experiment, completed in the earlier draft:** baseline plus the full 2×2×2×2×2 grid: threshold .30/.15, Fa .04/.12, Fb .30/.80, segmentation step .10/.20, embedding minimum .40/1.00 seconds. All 33 configurations ran on two-voices, AMI ES2004a, and held-out AMI EN2005a (789.36 s, four speakers; original AMI annotations offset by 68.33 s). No num/min/max speaker count was set. Every configuration was scored before and after Delia fragment merging. `sweep-grid-scores.json` uses the Windows 10 ms grid, best one-to-one mapping on single-speaker speech; interval-exact diagnostics are retained separately. Candidate 25 is the measured short-meeting winner: threshold .15, Fa .12, Fb .30, step .10, embedding minimum .40, batch sizes 8, overlaps retained.

| Fixture | Raw people / correct | Merged people / correct | Mixed people | Overlap retained / truth |
|---|---:|---:|---:|---:|
| two-voices | 2 / 95.277% | 2 / 95.277% | 0 | 0 / 0 s |
| AMI ES2004a | 4 / 81.914% | 4 / 81.914% | 2 | 9.17 / 18.40 s |
| held-out EN2005a | 6 / 80.320% | 5 / 80.335% | 0 | 41.01 / 65.10 s after merge; 42.48 s raw |

Per-turn prints here are the pinned WeSpeaker 256-dimensional `embedSpans` output, never cluster centroids or ineligible CAM++ v2. The composite Windows cross-part fixture, split at 60 s, gives 95.409% English attribution and one linked person per English reader for tested link thresholds .20–.70; peak footprint 471,597,800 bytes. **The candidate is rejected overall:** the separate, untuned real AMI TS3003b boundary replay (2210.304 s, two ≤1800 s parts, four real speakers) produces six people at .20/.30 and seven at .40–.70, 82.859% correct, with 33.77/150.79 s overlap retained. Peak footprint 740,738,008 bytes on M3/16 GB does not qualify an 8 GB Mac. No threshold in that calibration fixes the count. The one bounded FluidAudio experiment is finished; do not run an unbounded search or constrain the speaker count. **The selected implementation path is therefore Task 4B's sherpa pyannote + Windows CAM++, independently of Russian.** Keep its acceptance flag false until the identical quality/link/overlap/memory gates pass.

**Owner/controller ruling, 2026-11-05 — Phase 1 ships visibility-gated cheap pause-cut live transcription.** Live decoding runs only while the recording note page has its transcript inspector open or the island hover card is visible. Plan 4 builds these views and supplies their combined visibility through `setLiveViewVisible(Bool)`; default is false. With neither visible, capture keeps filling plan 2's 30 s buffer and complete WAVs, but no live timer, buffer read, model load/warm or decode starts. Opening a view immediately decodes the newest unconsumed tail (at most the measured 6 s maximum) of each source, first source first: the first line needs one decode, not a new 4–6 s accumulation wait or a burst through the entire 30 s history. Then the same pause-cut policy resumes. The intentionally unshown older hidden interval remains in the WAV; R35 still produces the full final transcript after Stop. Closing the last view cancels queued work and rejects late publications; an already executing non-cancellable Core ML call may finish, then releases its lease without starting another call.  The previous rolling 1 s prototype measured microphone/system p95 **3.393/3.452 s** and baseline-adjusted AC aggregate energy **4.013 Wh per recording hour (about 4 W)**. The owner chose lower energy and roughly 4–6 s delayed lines instead. The Phase 1 per-word p95 gate is **≤6 s on each source**, not the streaming experiment's ≤2 s gate. There is no overlapping successful-window decoding, provisional tail or overlap text deduplication. Each source's audio second is normally decoded once; silent windows skip inference and a blank may invoke the bounded recovery described in Task 8. Core ML's fixed-shape encoder still incurs a full pass for a short window, so decode cadence and maximum must be measured, not extrapolated from offline throughput.

**Cheap-mode measurements, 2026-11-05:** Release scratch build on Apple M3 / 16 GiB / macOS 27.0.1, AC. The same held-out AMI EN2005a file was fed at real time to the actual `runLive` worker and serial decoder pool, twice (system offset +0.5 s), with a 30 s source buffer and 2 s terminal silence. The three 180 s pilots compare maximums 4/5/6 s; full replays check the selected **6 s maximum**, first with early pause closure, then with the selected **4 s minimum window age** to amortize fixed-shape passes. The 6 s cap had the fewest pilot API decodes, lowest pilot process CPU time and p95 below the **6 s** ceiling. The minimum is elapsed recording time, not 4 s of voiced speech: a short utterance followed by silence can close at 4 s, while continuous speech must close by 6 s. Earlier pauses do not trigger inference. Model load/warm precedes the publication clock, but is included in energy and separately reported whole-process CPU. This agent ran no build/download/other speech probe during a measured run. Concurrent app/repository work and desktop/system background activity mean this was not an isolated idle host.

| Maximum / recording length | Word p95, mic / system, s | Decode API calls | Replay CPU s | CPU s / recording h | Net aggregate Wh / recording h | CPU+ANE Wh / recording h |
|---|---:|---:|---:|---:|---:|---:|
| 4 s / 180 s | 3.603 / 3.630 | 156 | 7.841 | 156.8 | -3.080 | -3.021 |
| 5 s / 180 s | 4.321 / 4.346 | 146 | 8.039 | 160.8 | -0.372 | -0.446 |
| 6 s / 180 s | 5.062 / 5.093 | 140 | 7.117 | 142.3 | 0.601 | 0.869 |
| 6 s / 789.36 s, early pauses | 5.264 / 5.261 | 570 | 27.748 | 126.5 | 2.702 | 2.701 |
| 6 s / 789.36 s, minimum window 4 s | 5.337 / 5.328 | 306 | 26.011 | 118.6 | 1.316 | 1.272 |

The selected full replay took **791.512 s** after load/warm, **26.193 s whole-process CPU**, and published 1764/1762 timed words. Its baseline-adjusted AC estimate is **1.316 Wh per recording hour (the same numeric average W)**; raw aggregate is 2.845 Wh/h. Signed net CPU/GPU/ANE are 956.003/34.702/48.198 J over 792.620 s, after a 60.306 s baseline. Keep the signed GPU result and CPU+ANE subtotal; never let a negative component create an acceptance pass. The first two pilots' negative net estimates expose baseline drift, not negative ASR power. A read-only process snapshot during the pilots found unrelated app/system activity. All raw rows remain in scratch.

**Matched after-Stop comparison:** the same 789.36 s file, two equal-duration source timelines, Ultra loaded/warmed once, bounded 14.96 s chunks on `.utility`: **11.635 decode-loop CPU s (53.1 CPU s/h)**, **0.224 net aggregate Wh/h**, **0.224 CPU+ANE Wh/h**, raw 0.257 Wh/h. Cheap live uses 2.24× that measured CPU time. This is an ASR-only comparison, not final diarization/capture/persistence energy. The earlier accepted one-source after-Stop battery baseline (195.8 J per hour file) is a different experiment; it is not substituted for this matched AC run. **Always-visible live decoding is not near-zero cost:** 1.316 Wh/h versus 0.224 Wh/h after Stop does not satisfy the owner's cheap-mode intent. The ruling now removes live inference while hidden; its energy gate is matching recording alone. The 6 s maximum and all other pause-cut parameters remain unchanged while visible; the 5.337/5.328 s p95 is not a catch-up-from-hidden latency. Fixed-shape short-window passes and real-time scheduling explain why roughly-once audio decoding does not imply equal cost.

Full replay live WER (the repository's Unicode normalization, all insertions/deletions/substitutions) is **18.27% / 18.32%**. Reference-timed coverage is 81.03% / 80.98%; unmatched reference words 382/383. Reference-matched p95 5.338/5.327 s is diagnostic only; the acceptance metric above includes all emitted timed words. Normalized WER words can split punctuation/contractions differently from the engine's timed-word count. This is one English meeting, not EN/ES/RU live-quality acceptance. The feeder stops after 2 s of terminal silence; a residual that has not reached the minimum window age is left for the final run, as on Stop. Such unshown words count as deletions in live WER, not as published words with invented latency.

The worker requested 2 exceptional blank recoveries; 8.153 source-seconds remained blank and were explicitly reported, with 0.000 s of buffer-overrun gaps. These are unrecovered blank intervals (potential non-speech or missing live text), not proof of lost capture samples; the complete WAV remains available to R35's final run. Successful windows never overlap. Total API input, including recovery silence, is 1.006× the two source timelines; skipped silence explains ratios below one. FluidAudio's bounded internal blank attempts are included in CPU/energy but not counted as separate API calls. The measured probe combined unrecovered blanks and buffer overruns in its diagnostic counter; the saved adjacent retry records separate them here. The final worker/bench interfaces now separate blank diagnostics from expired-buffer gaps, with regression tests. That accounting-only revision does not alter the measured segmentation, decoding or publication algorithm. Real-capture/system qualification remains open.

Artifacts are in `scratchpad/transcription-live/_prive/`: `cheap-{4,5,6}-pilot{,-summary,-quality}.json`, `cheap-selected-full{,-summary,-quality}.json`, `cheap-batched-full{,-summary,-quality}.json`, `offline-utility-full{,-summary}.json`, per-run `*-baseline.jsonl`, `*-energy.jsonl`, `*-ac.txt`, and `provenance.json`; the experiment scripts and measured executable digest are retained beside them. Input SHA-256: `e083b86cfb82a856f602f09b051aedbcbf1d97e15ca5a8b4dc56a2937ea8499e`. These are drafting observations, not three repeated battery runs or clean-SHA product acceptance.

**Visibility measurements, 2026-11-05:** Release scratch build, same M3/16 GiB/macOS 27.0.1 on AC. The attached production coordinator is default-hidden, with explicit Setup of the actual local Ultra model completed and ready **before** either recording arm; Setup loads/decodes are counted separately, then counters reset. No real microphone/tap or UI input is used.

- **Full one-hour timeline, accelerated bench:** the actual plan-2 `WavWriter` and `LiveTail` receive the same 20 ms audio blocks on two sources for 3600 s of audio. Hidden: **5.363 process CPU s**, versus recording alone **5.375 CPU s** (difference -0.012 s per recording hour); wall 5.409/5.421 s. **0 live model loads, 0 live decodes, 0 live-buffer reads and 0 publications** while hidden. Each source has 57,600,000 samples / 115,200,044 WAV bytes, identical SHA-256 in both arms; each live tail holds 480,000 samples / 30 s. This proves hidden-work/data behavior, not an elapsed hour of battery energy.
- **Energy, three paired 60 s real-time bench recordings:** alternate arm order, run the same writer/ring workload and report the signed hidden-minus-recording IOReport/AppleCLPC aggregate estimate normalized to an hour. The raw sampler includes matched process Setup/load/warm in both arms; process CPU below covers recording only. Median aggregate difference **+1.519 Wh per recording hour**, median CPU+ANE difference **+1.518 Wh/h**. Individual pairs and raw rows remain visible below. Concurrent repository/app activity and variable system CPU power prevent process attribution. **This energy result is inconclusive for matching recording alone; it does not qualify near-zero battery cost.** No negative pair is clipped to zero or counted as a pass. Task 10 requires full-hour paired hardware runs with adequate precision; no live inference was observed here, but that is not a measured zero-W assertion.

| Pair | Recording-only process CPU s/h | Hidden process CPU s/h | Aggregate difference Wh/h | CPU+ANE difference Wh/h |
|---|---:|---:|---:|---:|
| 1 | 78.166 | 80.980 | -0.413 | -0.399 |
| 2 | 83.221 | 71.342 | +1.574 | +1.535 |
| 3 | 93.538 | 73.798 | +1.519 | +1.518 |

**Opening catch-up:** six speech positions in held-out EN2005a, 30 s buffered per source; each opening immediately decodes the latest 6 s tail through the production worker and serial pool, then `NoteStore.replaceLive` durably saves the line. ContinuousClock begins before acquisition/load; the publication callback is timestamped after save. Each first source publishes after **one API decode**, both sources after two, with no pause or tick wait before that first decode. The identical tail is supplied to both source slots to measure serial contention. No reference text or call content leaves scratch.

| Model state | Opens | First line p50 / p95 / max, s | Both sources p50 / p95 / max, s |
|---|---:|---:|---:|
| Released / reloaded; existing compiled cache | 6 | 0.174 / 0.542 / 0.542 | 0.235 / 0.597 / 0.597 |
| Resident / warmed | 6 | 0.084 / 0.091 / 0.091 | 0.153 / 0.160 / 0.160 |

The 0.542 s reload p95 includes the first process load; subsequent reload first lines are 0.173–0.189 s. “Reloaded” uses existing Core ML compiled files: it is not a cache-deleted cold-compilation claim. The resident comparison deliberately retains an engine for the benchmark; the product releases the hidden live lease, so normal reopen may reload. This measures durable bench publication, not SwiftUI delivery/paint; Plan 4 measures those views. Silent tails cannot promise a line, and blank recovery is separately diagnosed. The **5.34 s visible steady-state p95 and all measured pause-cut parameters remain unchanged**; opening latency is a separate metric.

Artifacts: `visibility-ready-hour-{recording,hidden}.json`, `visibility-ready-summary.json`, `visibility-ready-energy-*-{recording,hidden}{,-energy,-ac}.*`, `visibility-wav-equality.json`, `visibility-catchup.json`, and their logs under `transcription-live/_prive/`; source and measurement scripts remain beside them. The earlier `visibility-hour-*` / `visibility-energy-*` pilot did not establish model readiness and is excluded from visibility qualification; it is retained for audit. Catch-up used probe SHA-256 `8e8c8ad37bc1719de90b82e2379656ca9dc331e621c780db2e7ef42d2b29668c`; the corrected hidden-energy probe is `eb94b9d98eec0703dd5bc72a0760572f97dec98e752bc0e7bb8b536c18ae0b3a`. Only its hidden-work readiness instrumentation changed; catch-up/worker/core/coordinator code is identical. No builds or other speech probes ran alongside either energy series.

**Design amendment step — §6 and §7, landing with Task 8:** under this single-file drafting limit, record the exact design amendments here; apply them to `plans/delia-mac-design.md` in Task 8's implementation commit alongside Mac R34. Plan 4 only connects the actual views. This ruling overrides older unconditional live/preload wording; do not edit the design file during this revision.

> **§6, Live lines:** Phase 1 uses cheap pause-cut transcription only while the recording note page's transcript inspector or the island hover card is visible. Plan 4 drives the OR of these states through `setLiveViewVisible(Bool)`; selecting a note, displaying the island strip or opening another window alone does not count. Hidden recording keeps the 30 s capture buffer and full WAVs, with no live decode or live timer. On opening, immediately decode the newest unconsumed buffered tail (at most 6 s per source), publish the first line after one successful decode, then continue pause-cut: 4 s minimum window age, 6 s maximum, .4 s pause, 250 ms inspection tick, .25 s cut search/progress, .1 s cut window and .3 s input/recovery padding. While visible, measured per-word p95 is 5.34 s; the gate remains ≤6 s on each source. Silent tails produce no fabricated line. Keep disjoint successful windows, bounded blank recovery, stable ids and insertion by start time (Mac R34). Follow only from a previously bottom viewport; preserve an earlier reader's time/offset anchor; “Jump to live” returns. R35's durably saved final transcript covers the whole WAV and replaces all live lines and temporary speakers, preserving that anchor; a failed final save keeps live text. Plan 3 retains streaming measurements: adoption requires ≤2 s per-word p95 on each source, clearly <1 W added CPU+ANE power with owner powermetrics confirmation, eligible pinned model files, and acceptable English/Spanish/Russian live WER on the same meeting set. Only a qualified result may lead to a replacement task.

> **§7, Recording / live power:** Capture continues regardless of live visibility. Live `.userInitiated` decoding, its timer and its decoder lease exist only while recording, unpaused and a live view is visible. Closing the last view cancels pending work and suppresses late results; one already running Core ML call may drain, with no following inference. Do not preload or warm ASR merely because Record was clicked with all live views hidden. Model readiness from explicit Setup remains separate. Measure three paired one-hour recordings with both views hidden against recording alone, reporting signed CPU/GPU/ANE energy, process CPU and uncertainty, plus zero live loads/decodes/timer wakes. Measure visibility-on to first published line and both sources separately, with model load/cache state stated. Hidden recording must match recording-alone energy within a sufficiently precise measurement; catch-up must begin immediately and publish after its first successful tail decode. Visible pause-cut and R35 after-Stop energy remain separately reported workloads, not near-zero claims. Keep the existing owner battery/powermetrics procedure and quiet-after-completion checks.

**Streaming first measurement / eligibility, checked 2026-11-05:**

- **Nemotron Unified: not run, no eligible model commit.** The [complete Hugging Face history](https://huggingface.co/api/models/FluidInference/nemotron-labs-unified-asr-0.6b-coreml/commits/main) has four commits, all October 28. Initial commit `0d0761e2cb9f3d8f195e123c3023fe30f562f10c` is 19:44:15 UTC; the first weights are `680ef6e806eb02058e690c71d9113554dd9f4e0b` at **2026-10-28 19:46:28 UTC**, eligible no earlier than **2026-11-11 19:46:28 UTC**. Candidate snapshot `bd13ddde81d3134719c520845346b3252daf3175` (config added at 21:19:08 UTC) becomes eligible November 11 at 21:19:08 UTC. The earlier draft reports checking the complete upstream history (four commits, no next page); this reconciliation preserves that dated evidence without a new model download or eligibility exception. Schedule the re-test at or after **2026-11-11 21:19:08 UTC** for the complete `bd13ddde81d3134719c520845346b3252daf3175` snapshot, then recheck eligibility and pin/hash every required file; no under-age weights were downloaded. Its [model card](https://huggingface.co/FluidInference/nemotron-labs-unified-asr-0.6b-coreml/blob/bd13ddde81d3134719c520845346b3252daf3175/README.md) lists EN/ES/RU, but there is **no measured live WER, latency or power** for this Mac. The pinned FluidAudio API construction/load-from-directory path for `StreamingUnifiedAsrManager`, 70/7/7, `.nemotronMultilingual(language)`, int8 CPU+ANE, compiled in scratch; model loading/inference did not run.
- **Parakeet EOU: measured, not adopted.** Pin `FluidInference/parakeet-realtime-eou-120m-coreml` at **`40a23f4c0b333aa17ad8c0f2ea47ec2347f2f355`, 2026-03-14 21:36:27 UTC**. Its [pinned model card](https://huggingface.co/FluidInference/parakeet-realtime-eou-120m-coreml/blob/40a23f4c0b333aa17ad8c0f2ea47ec2347f2f355/README.md) declares **English only**, so ES/RU coverage fails regardless of speed. Downloaded and verified 16 files / 224,238,270 bytes (320 ms encoder, decoder, joint, vocabulary), checked HF LFS SHA-256 or Git blob object ids plus sizes, and wrote local SHA-256 manifest `eou-model-manifest.json`. `StreamingEouAsrManager`, `.ms320`, `.cpuAndNeuralEngine`, offline model hub, real-time 80 ms feed of the first 180 s of EN2005a plus 1 s final silence: wall **181.011 s**, load **0.181 s**, process CPU during feed **6.592 s** (**131.8 CPU s/h**, whole process 6.724 s). First-publication word p95 **0.587 s**, reference-matched p95 **0.856 s** at 77.51% timed coverage; **live WER 20.29%**, final WER 20.29%. EOU word end is the last native token frame +80 ms; publication is when that word's last token first appears, not token-only latency or a batch RTF. Timed reference diagnostics and unmatched words (92) expose this timestamp approximation. Baseline-adjusted aggregate energy **2.829 Wh/h**, CPU+ANE **2.805 Wh/h**, raw aggregate 3.926 Wh/h. This successful one-source rerun follows a failed scratch collector: `finish()` clears EOU token arrays, so the original collector trapped after the feed. That failed run is retained as `eou-320-failed-collector-*` and is excluded from results. The corrected collector retains timings during the feed and scores final text separately; here live and final normalized WER agree. This is not three repetitions, dual-source contention, or owner-confirmed <1 W. Artifacts: `eou-320-first{,-summary,-quality}.json`, raw power rows, `StreamingProbe.swift`, model history/manifest and fetch script, all under transcription-live.

**Streaming adoption is not qualified.** Nemotron fails today's age requirement; EOU fails required language coverage, its 20.29% English live WER exceeds the matching cheap pilot's 15.89% + 2 points, and its CPU+ANE estimate does not demonstrate <1 W; the remaining multilingual/system gates are not waived. Plan 3 retains measurement work only. No live-path swap task is written.

The earlier scratch draft reported compilation of its Core/Notes/Net/Speech/bench code with real capture C/Swift modules, plus the actual RecordingController, SetupController, model bridge and app composition. Tests exercise shared admission, the real Parakeet missing-model race, generation progress, schema migration, short-window/clock behavior, closed-window append and final replacement, downloader prefixes/206 and absence handling. The revised energy wrapper runs the landed lifecycle failure suite with an unprivileged Python process emulator; no sudo command is executed. The evidence validator has executable negative/threshold tests. The current f3cd812 reconciliation outcomes and limits are recorded in the verification ledger below.

**Selected fallback smoke, from the earlier draft:** the actual 1.13.8 static XCFramework and production SherpaDiarizationEngine ran both references with the Windows pyannote/CAM++ rows: two-voices 2 people / 94.974%, ES2004a 4 / 82.553% (interval-exact diagnostic scoring), finite 192-dimensional turn prints. This is not the remaining raw/merged 10 ms held-out/boundary/link/memory qualification. The named smoke test passed in 23.19 s.

**Not accepted/not run:** owner battery repetitions, real microphone+tap live measurements, full one-hour Stop-to-ready/system energy, two-hour full inference/open, 10-minute idle qualification, 8 GB/macOS 26 hardware, and UI acceptance. No desktop input, permission-dialog interaction, branch switch, commit, push or exclude edit is part of this revision.

Primary pins: [FluidAudio 0.18.2](https://github.com/FluidInference/FluidAudio/tree/e396cf780c4abf8e395087467c0585d3b0d17f68), [eligible offline model snapshot, 2026-10-12](https://huggingface.co/FluidInference/speaker-diarization-coreml/tree/7eab74f3463c736418d0eb10296261ae581146c9), [sherpa-onnx v1.13.8, published 2026-09-10](https://github.com/k2-fsa/sherpa-onnx/releases/tag/v1.13.8). The newer 2.0.0 (2026-10-23) is not 14 days old on this plan date. Per the controller's conservative date rule, 2.0.1 published 2026-10-27 is eligible only from **2026-11-10**. CAM++ v2 is beta and under-age and is excluded entirely; age alone would not resolve beta status.

## Task 1 [Mac]: Strict pipeline and Auto rules

**Files:** create `DeliaCore/Sources/DeliaCore/Pipeline.swift`, `AutoLanguage.swift`, and `DeliaCore/Tests/DeliaCoreTests/PipelineInitialTests.swift` under `apps/mac/Packages/`; modify `docs/specs/recording.md`, `docs/architecture/overview.md`. Keep capture's `CaptureTypes.swift` and `retentionOrder`.

**Interfaces — Consumes:** capture's `NoteStatus`, `RetainedAudio`, committed `TimedWord`; the recording fixtures. **Produces:** `Pipeline`, events/effects/stages, `heardEnough`, `soundsRussian`, `autoLabel`. No I/O or engine acquisition in these rules.

**Rules restated:** R1/R9 mark processing before preparing, Retry starts every chunk again. R2 microphone then system, in time order; R3 exact zero chunks skipped. R4 diarize or save even after all-silent sources. R5 only a successful ready save permits sweep. R6/R7 any prepare/decode/diarization/save failure stops subsequent effects and retains audio; R8 sweep failure leaves ready. R10 no recorded source is audio-missing. R11 saved status chooses initial stage; R12 invalid/late events do nothing. R29's first-word-relative 20 s/Cyrillic threshold uses shared config and shared cases; quiet leading time never consumes its word window. Mac source selection additionally uses system words if the microphone has no word in the first autoDetectSeconds of the recording; if system is empty, retain microphone speech. Add Mac tests for this design §12 rule; shared heardEnough/soundsRussian fixtures keep their original meaning. R31 only ready audio, oldest/id order; stuck files do not prevent trying later notes. Mac Auto normally never switches engines. Its language result is Russian or undetermined by this rule; it does not falsely label all non-Cyrillic text English.

- [ ] **1. Verify prerequisites and create the implementation branch.** Later implementation only:

```bash
git status --short
python3 - <<'CHECK'
import json,pathlib
x=json.loads(pathlib.Path('_prive/gate/evidence.json').read_text())
assert x['decision']['russian'] == 'parakeet'
assert x['decision']['variant'] == 'ultra'
print('Decision present; verify all indexed engine acceptance artifacts before proceeding')
CHECK
git switch main
git pull --ff-only
git switch -c mac/phase-1-transcription
```

Expected: clean tree, accepted engine artifacts verified by SHA/hash and capture changes present, then a new branch. An unrelated dirty tree is preserved and stops branch setup. Do not run this while drafting.

- [ ] **2. Write the tests first.** Use the inline pure transition test below. The complete recording/voice fixture reader lands in Task 2 with both pending-entry removals, after its transcript/voice dependencies exist. Run:

```bash
swift test --package-path apps/mac/Packages/DeliaCore --filter pipelineOrdersSourcesAndOnlyDeletesAfterSaving
```

Expected red: `Pipeline`, `PipelineEvent`, `PipelineEffect`, `heardEnough` and `soundsRussian` are missing. Do not fix the test by reading fewer fixtures. The `one-source.json` case means exactly one **recorded** source, not permission to omit a missing member of `header.recorded`; completeness belongs at the I/O boundary.

- [ ] **3. Add the complete rules.**

```swift
public enum PipelineStage: Equatable, Sendable {
    case recording, preparing, transcribing(Int, Int), diarizing, saving, deletingAudio, done, failed
}
public enum PipelineEvent: Equatable, Sendable {
    case stop, retry, audioPrepared([[Bool]], diarize: Bool), chunkDone(Int, Int)
    case diarized, saved, audioDeleted, stepFailed(String, String)
}
public enum PipelineEffect: Equatable, Sendable {
    case markProcessing, prepareAudio, decode(Int, Int), diarize, saveReady, deleteAudio
    case markFailed(String, String)
}
public struct Pipeline: Sendable {
    public private(set) var stage: PipelineStage
    private var flags: [[Bool]] = []
    private var needsDiarization = false
    public init(status: NoteStatus) {
        switch status {
        case .recording, .processing: stage = .recording
        case .ready: stage = .done
        case .failed: stage = .failed
        }
    }
    public mutating func handle(_ event: PipelineEvent) -> [PipelineEffect] {
        switch (stage, event) {
        case (.recording, .stop), (.failed, .retry):
            stage = .preparing; return [.markProcessing, .prepareAudio]
        case (.preparing, .audioPrepared(let flags, let diarize)):
            guard !flags.isEmpty else { stage = .failed; return [.markFailed("audio-missing", "")] }
            self.flags = flags; needsDiarization = diarize; return next(after: nil)
        case (.transcribing(let source, let chunk), .chunkDone(let s, let c)) where source == s && chunk == c:
            return next(after: (s,c))
        case (.diarizing, .diarized): stage = .saving; return [.saveReady]
        case (.saving, .saved): stage = .deletingAudio; return [.deleteAudio]
        case (.deletingAudio, .audioDeleted), (.deletingAudio, .stepFailed): stage = .done; return []
        case (.preparing, .stepFailed(let code, let detail)), (.transcribing, .stepFailed(let code, let detail)),
             (.diarizing, .stepFailed(let code, let detail)), (.saving, .stepFailed(let code, let detail)):
            stage = .failed; return [.markFailed(code, detail)]
        default: return []
        }
    }
    private mutating func next(after: (Int,Int)?) -> [PipelineEffect] {
        for s in flags.indices {
            for c in flags[s].indices where !flags[s][c] && (after == nil || (s,c) > after!) {
                stage = .transcribing(s,c); return [.decode(s,c)]
            }
        }
        stage = needsDiarization ? .diarizing : .saving
        return [needsDiarization ? .diarize : .saveReady]
    }
}
```

```swift
public func heardEnough(_ words: [TimedWord], detectSeconds: Double) -> Bool {
    guard let first = words.first, let last = words.last else { return false }
    return last.end - first.start >= detectSeconds
}
public func soundsRussian(_ words: [TimedWord], detectSeconds: Double, cyrillicShare: Double) -> Bool {
    guard let first = words.first else { return false }
    var letters = 0, cyrillic = 0
    for word in words where word.start < first.start + detectSeconds {
        for scalar in word.text.unicodeScalars where scalar.properties.isAlphabetic {
            letters += 1
            if (0x400...0x4ff).contains(scalar.value) { cyrillic += 1 }
        }
    }
    return letters > 0 && Double(cyrillic) / Double(letters) >= cyrillicShare
}
/// This labels only the supported Russian-vs-unspecified decision; it never calls non-Cyrillic text English.
public enum DetectedLanguage: String, Codable, Sendable { case ru, und }
public func autoLabel(microphone: [TimedWord], system: [TimedWord], detectSeconds: Double, cyrillicShare: Double) -> DetectedLanguage {
    let chosen = microphone.contains(where: { $0.start < detectSeconds }) || system.isEmpty ? microphone : system
    return soundsRussian(chosen, detectSeconds: detectSeconds, cyrillicShare: cyrillicShare) ? .ru : .und
}
```

The inline Task 1 test follows. Task 2 supplies the complete file-scoped fixture reader, including exact filename inventories and nullable/type checks; no test JSON parser enters the product.

```swift
import Testing
@testable import DeliaCore
// spec: recording R1 R2 R3 R5 R8 R12
@Test func pipelineOrdersSourcesAndOnlyDeletesAfterSaving() {
    var p=Pipeline(status:.recording)
    #expect(p.handle(.saved).isEmpty)
    #expect(p.handle(.stop)==[.markProcessing,.prepareAudio])
    #expect(p.handle(.audioPrepared([[true,false],[false]],diarize:false))==[.decode(0,1)])
    #expect(p.handle(.chunkDone(1,0)).isEmpty)
    #expect(p.handle(.chunkDone(0,1))==[.decode(1,0)])
    #expect(p.handle(.chunkDone(1,0))==[.saveReady])
    #expect(p.handle(.saved)==[.deleteAudio])
    #expect(p.handle(.stepFailed("delete-failed","")).isEmpty)
    #expect(p.stage == .done)
}
```

- [ ] **4. Keep this commit at the pure-rule boundary.** Run the inline transition test above. The complete fixture reader is supplied in Task 2 because it also consumes transcript/voice rules. Do not land a partial recognized fixture reader or remove either Mac pending entry here.

- [ ] **5. Update current-state docs with these pure rules only.** Document effect ordering, Auto decisions and retention ordering. The I/O runner's complete-source checks, transactional saves and retention notifications land with Task 6, which creates them. Keep Windows behavior verbatim.

- [ ] **Verify and commit.** Regenerate the docs index, run both full gates, then stage only this task's paths. Expected: both commands exit 0; the commit succeeds with no trailer. A failed gate stops the commit.

```bash
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaCore docs/specs/recording.md docs/architecture/overview.md docs/README.md
git commit -m 'Add Mac transcription pipeline rules'
```

## Task 2 [Mac]: Transcript, nearby-word echo and voice-print rules

**Files:** create `DeliaCore/Sources/DeliaCore/Transcript.swift` and `Voice.swift`; create `DeliaCore/Tests/DeliaCoreTests/TranscriptionTests.swift`; create `shared/fixtures/mac-transcript/`; modify `docs/specs/recording.md`, `docs/specs/voice-prints.md`, `docs/specs/note.md`, pending fixtures and Mac design §11. Paths are under `apps/mac/Packages/` for the Swift files.

**Interfaces — Consumes:** `TimedWord`, capture's `NoteLine`, `NoteSpeaker`, `StoredVoicePrint`, transcript/voice settings. **Produces:** `BuiltTranscript`, `VoiceTurn`, merge/link/centroid/q15 rules, `liveLines` with monotonic stable ids. Names are injected from generated strings.

**Rules restated:** R18 joins consecutive same-speaker words only below both pause/line limits. R19 assigns by midpoint, then nearest within the configured distance, else Others; room mode uses the nearest voice without the distance bound. Preserve overlapping turns; overlapping midpoint ties use greatest word overlap, then earliest turn, then lexical voice id. R20 compares microphone-line words with **individual system words near that line**, never all words of a long overlapping system line. Single-word echo uses the tighter margin. R21 sorts final lines by time with deterministic ties, `l1…`, Me first where applicable, others numbered by first occurrence; R24 empty speech produces only Me. R33 chooses system if ≥callWords, else microphone if ≥roomWords and more than one voice; otherwise no diarization. Voice R1 uses a turn's first min(maximum,length), rejects too-short/nonfinite prints; R2 merges fragments against solid centroids or nearest time without changing times; R3 duration-weighted unit centroid; R4 q15 half-away-from-zero, never Me; R5 no turn-to-turn matching; R6 most-alike-first one-to-one per part against accumulated centroids, names break ties. Stored fingerprints are Mac/model-specific.

- [ ] **1. Append the transcript/voice tests from Task 1 before adding their implementation.** Run:

```bash
swift test --package-path apps/mac/Packages/DeliaCore --filter 'everyVoicePrintFixture|echoUsesNearbyWords'
```

Expected red: missing builder/voice functions. Add Mac fixture cases before the code: near echo removed; a matching word at 0 s in a 30 s system line must not erase microphone “yes” at 25 s; exactly-at-margin preserved; a room recording has Person 1 and no Me; all-silent has Me only; overlapping-turn tie deterministic; R18 equality at each limit splits; both sources share the final time ordering. New cases declare Windows pending, because corrected echo/overlap rules differ.

- [ ] **2. Implement the complete builder and voice rules.**

```swift
import Foundation
public struct TranscriptParameters: Decodable, Sendable {
    public let pauseSeconds: Double, maxLineSeconds: Double, assignWithinSeconds: Double
    public let echoMarginSeconds: Double, echoMarginOneWordSeconds: Double, echoShare: Double
    public init(pauseSeconds: Double, maxLineSeconds: Double, assignWithinSeconds: Double,
                echoMarginSeconds: Double, echoMarginOneWordSeconds: Double, echoShare: Double) {
        self.pauseSeconds=pauseSeconds; self.maxLineSeconds=maxLineSeconds; self.assignWithinSeconds=assignWithinSeconds
        self.echoMarginSeconds=echoMarginSeconds; self.echoMarginOneWordSeconds=echoMarginOneWordSeconds; self.echoShare=echoShare
    }
}
public func liveSpeakers(me:String,others:String)->[NoteSpeaker] {
    [NoteSpeaker(id:"me",name:me,color:0,isMe:true,voicePrint:nil),NoteSpeaker(id:"others",name:others,color:1,isMe:false,voicePrint:nil)]
}
public struct BuiltTranscript: Sendable {
    public init(speakers:[NoteSpeaker],lines:[NoteLine]){self.speakers=speakers;self.lines=lines}
    public var speakers: [NoteSpeaker]
    public var lines: [NoteLine]
}
struct LineDraft { var voice: String; var start: Double; var end: Double; var text: String }
func draftLines(_ words: [(String,TimedWord)], _ p: TranscriptParameters) -> [LineDraft] {
    var lines: [LineDraft] = []
    for (voice,w) in words {
        if let last = lines.last, last.voice == voice, w.start-last.end < p.pauseSeconds, w.end-last.start < p.maxLineSeconds {
            lines[lines.count-1].end=w.end; lines[lines.count-1].text += " " + w.text
        } else { lines.append(LineDraft(voice:voice,start:w.start,end:w.end,text:w.text)) }
    }
    return lines
}
func assignedVoice(_ word: TimedWord, turns: [VoiceTurn], within: Double) -> String {
    let midpoint=(word.start+word.end)/2
    // Keep all overlapping turns. A word has one label: longest overlap, then earliest turn and lexical id.
    let ranked=turns.sorted { a,b in
        let da=turnDistance(midpoint,a), db=turnDistance(midpoint,b)
        if da != db { return da < db }
        let oa=max(0,min(word.end,a.end)-max(word.start,a.start)), ob=max(0,min(word.end,b.end)-max(word.start,b.start))
        return oa == ob ? (a.start,a.speaker) < (b.start,b.speaker) : oa > ob
    }
    guard let turn=ranked.first else { return "others" }
    let distance=turnDistance(midpoint,turn)
    return distance == 0 || distance < within ? turn.speaker : "others"
}
func isEcho(_ line: LineDraft, otherWords: [TimedWord], p: TranscriptParameters) -> Bool {
    let mine=normalizedWords(line.text)
    guard !mine.isEmpty else { return false }
    let margin=mine.count == 1 ? p.echoMarginOneWordSeconds : p.echoMarginSeconds
    let near=Set(otherWords.filter { $0.start < line.end+margin && line.start < $0.end+margin }.flatMap { normalizedWords($0.text) })
    let shared=mine.filter { near.contains($0) }.count
    return mine.count == 1 ? shared == 1 : Double(shared)/Double(mine.count) >= p.echoShare
}
public func buildTranscript(microphone: [TimedWord], system: [TimedWord], turns: [VoiceTurn], room: Bool,
                            parameters: TranscriptParameters, fingerprint: String, meName: String,
                            personName: (Int)->String) -> BuiltTranscript {
    let mine=draftLines(microphone.map { (room ? assignedVoice($0,turns:turns,within:.infinity) : "me",$0) },parameters)
    let others=draftLines(system.map { (room ? "others" : assignedVoice($0,turns:turns,within:parameters.assignWithinSeconds),$0) },parameters)
    let kept=mine.filter { !isEcho($0,otherWords:system,p:parameters) }
    let all=(kept+others).enumerated().sorted { a,b in a.element.start == b.element.start ? a.offset < b.offset : a.element.start < b.element.start }.map(\.element)
    var speakers: [NoteSpeaker] = []
    if !room && (!kept.isEmpty || system.isEmpty) { speakers.append(NoteSpeaker(id:"me",name:meName,color:0,isMe:true,voicePrint:nil)) }
    var ids: [String:String] = [:]
    var lines: [NoteLine] = []
    for draft in all {
        let id: String
        if draft.voice == "me", !room { id="me" }
        else if let known=ids[draft.voice] { id=known }
        else {
            let number=ids.count+(room ? 1 : 2);id="p\(number)";ids[draft.voice]=id
            speakers.append(NoteSpeaker(id:id,name:personName(number),color:number-1,isMe:false,
                voicePrint:storedPrint(turns,speaker:draft.voice,fingerprint:fingerprint,isMe:false)))
        }
        lines.append(NoteLine(id:"l\(lines.count+1)",speaker:id,startMs:Int64((draft.start*1000).rounded()),endMs:Int64((draft.end*1000).rounded()),text:draft.text))
    }
    // R24 is independent of call-vs-room inference.
    if lines.isEmpty { speakers=[NoteSpeaker(id:"me",name:meName,color:0,isMe:true,voicePrint:nil)] }
    return BuiltTranscript(speakers:speakers,lines:lines)
}
public func liveLines(_ words: [TimedWord], source: CaptureSource, nextID: inout Int,
                      parameters: TranscriptParameters) -> [NoteLine] {
    draftLines(words.map { (source == .microphone ? "me" : "others",$0) },parameters).map { d in
        nextID += 1
        return NoteLine(id:"live-\(nextID)",speaker:d.voice,startMs:Int64((d.start*1000).rounded()),endMs:Int64((d.end*1000).rounded()),text:d.text)
    }
}
public func liveSpeakers(meName: String, othersName: String) -> [NoteSpeaker] {
    [NoteSpeaker(id:"me",name:meName,color:0,isMe:true,voicePrint:nil),NoteSpeaker(id:"others",name:othersName,color:1,isMe:false,voicePrint:nil)]
}
```

```swift
import Foundation
public struct VoiceTurn: Sendable, Equatable {
    public var speaker: String
    public var start: Double
    public var end: Double
    public var print: [Float]?
    public init(speaker: String, start: Double, end: Double, print: [Float]? = nil) {
        self.speaker = speaker; self.start = start; self.end = end; self.print = print
    }
}
public struct FragmentParameters: Sendable {
    public let longest: Double, total: Double, share: Double
    public init(longest: Double, total: Double, share: Double) { self.longest = longest; self.total = total; self.share = share }
}
public func voiceUnit(_ values: [Float]) -> [Float] {
    let norm = sqrt(values.reduce(0.0) { $0 + Double($1)*Double($1) })
    return norm == 0 ? values : values.map { Float(Double($0)/norm) }
}
public func printOf(_ values: [Float]) -> [Float]? { values.allSatisfy(\.isFinite) ? voiceUnit(values) : nil }
public func printSpan(_ turn: VoiceTurn, minimum: Double, maximum: Double) -> Range<Double>? {
    guard turn.end - turn.start >= minimum else { return nil }
    return turn.start..<min(turn.end, turn.start + maximum)
}
public func voiceCentroid(_ turns: [VoiceTurn], speaker: String) -> [Float]? {
    var sum: [Double]?
    for t in turns where t.speaker == speaker {
        guard let p = t.print else { continue }
        if sum == nil { sum = Array(repeating: 0, count: p.count) }
        guard sum!.count == p.count else { return nil }
        for i in p.indices { sum![i] += Double(p[i])*max(0,t.end-t.start) }
    }
    return sum.map { voiceUnit($0.map(Float.init)) }
}
public func voiceCosine(_ a: [Float], _ b: [Float]) -> Double? {
    guard a.count == b.count, !a.isEmpty, a.allSatisfy(\.isFinite), b.allSatisfy(\.isFinite) else { return nil }
    return zip(voiceUnit(a), voiceUnit(b)).reduce(0) { $0 + Double($1.0)*Double($1.1) }
}
public func turnDistance(_ time: Double, _ turn: VoiceTurn) -> Double { max(0, turn.start-time, time-turn.end) }
public func mergingFragments(_ turns: [VoiceTurn], parameters p: FragmentParameters) -> [VoiceTurn] {
    let names = Set(turns.map(\.speaker)).sorted()
    let speech = turns.reduce(0) { $0 + max(0,$1.end-$1.start) }
    let solid = names.filter { name in
        let durations = turns.filter { $0.speaker == name }.map { max(0,$0.end-$0.start) }
        return (durations.max() ?? 0) >= p.longest || durations.reduce(0,+) >= max(p.total,p.share*speech)
    }
    guard !solid.isEmpty, solid.count < names.count else { return turns }
    let centers = Dictionary(uniqueKeysWithValues: solid.compactMap { name in voiceCentroid(turns,speaker:name).map { (name,$0) } })
    return turns.map { turn in
        guard !solid.contains(turn.speaker) else { return turn }
        var moved = turn
        if let print = turn.print, centers.count == solid.count {
            var ranked: [(String,Double)] = []
            for name in solid { if let score = voiceCosine(print,centers[name]!) { ranked.append((name,score)) } }
            ranked.sort { a,b in a.1 == b.1 ? a.0 < b.0 : a.1 > b.1 }
            if let first = ranked.first { moved.speaker = first.0; return moved }
        }
        let midpoint = (turn.start+turn.end)/2
        if let near = turns.enumerated().filter({solid.contains($0.element.speaker)}).min(by: {
            let a = turnDistance(midpoint,$0.element), b = turnDistance(midpoint,$1.element)
            return a == b ? $0.offset < $1.offset : a < b
        }) { moved.speaker = near.element.speaker }
        return moved
    }
}
public func linkingParts(_ parts: [[VoiceTurn]], similarity: Double) -> [VoiceTurn] {
    var all: [VoiceTurn] = []
    for (index,part) in parts.enumerated() {
        let names = Set(part.map(\.speaker)).sorted(), earlier = Set(all.map(\.speaker)).sorted()
        var pairs: [(score: Double,voice: String,prior: String)] = []
        for name in names {
            guard let c = voiceCentroid(part,speaker:name) else { continue }
            for prior in earlier {
                if let p = voiceCentroid(all,speaker:prior), let score = voiceCosine(c,p), score >= similarity { pairs.append((score,name,prior)) }
            }
        }
        pairs.sort { a,b in a.score == b.score ? (a.voice,a.prior) < (b.voice,b.prior) : a.score > b.score }
        var joined: [String:String] = [:], taken: Set<String> = []
        for p in pairs where joined[p.voice] == nil && !taken.contains(p.prior) { joined[p.voice] = p.prior; taken.insert(p.prior) }
        all += part.map { t in var t = t; t.speaker = joined[t.speaker] ?? "\(index):\(t.speaker)"; return t }
    }
    return all
}
public func quantizeQ15(_ values: [Float]) -> [Int] { values.map { Int(max(-32767,min(32767,(Double($0)*32767).rounded(.toNearestOrAwayFromZero)))) } }
public func storedPrint(_ turns: [VoiceTurn], speaker: String, fingerprint: String, isMe: Bool) -> StoredVoicePrint? {
    guard !isMe, let p = voiceCentroid(turns,speaker:speaker), p.allSatisfy(\.isFinite) else { return nil }
    return StoredVoicePrint(model:fingerprint,q15:quantizeQ15(p))
}
```

- [ ] **3. Complete the shared-fixture replay.** Replay all 13 voice-print files with exact expected order and a 1e-6 tolerance only for floating vectors. Require every filename, nonempty cases and valid nonempty rule arrays; reject dimensional mismatches at the production embedding boundary. Re-run the malformed-fixture matrix from Task 1 for every nested voice schema. The production adapter additionally requires exactly 192 finite CAM++ values; the pure shared fixtures legitimately use 2 dimensions. Never require a 256-vector to match a CAM++ print.

- [ ] **4. Land the spec changes.** Add a Mac R20 line describing word-local echo, and a Mac R19 line specifying overlapping-turn tie resolution. Add to Mac design §11: Windows' echo filter currently searches all words of an overlapping line; preserve a distant repeated word in a regression before fixing it on Windows. Voice-print docs distinguish pure shared math from the Mac embedding model and measured threshold; no claim of cross-platform print interchangeability. Remove only completed `recording`/`voice-prints` Mac pending entries; speech accuracy and note-format pending coverage are separate.

### Complete fixture replay and registration in this commit

The full `DeliaCore/Tests/DeliaCoreTests/TranscriptionTests.swift` below contains contiguous literal `shared/fixtures/recording` and `shared/fixtures/voice-prints` paths and exact required filename inventories. Missing any fixture fails. Land the entire replay with both pure rule files, and remove both Mac pending entries in this same commit. Keeping a recognized reader alongside its pending entry also fails the repository checker.

```swift
import Foundation
import Testing
@testable import DeliaCore
private let fixtureRoot = (0..<7).reduce(URL(filePath:#filePath)) { p,_ in p.deletingLastPathComponent() }
private enum BadFixture: Error { case shape }
private struct J {
    let value: Any
    init(_ value: Any) { self.value=value }
    func object(_ keys: Set<String>, optional: Set<String> = []) throws -> [String:J] {
        guard let d=value as? [String:Any], keys.isSubset(of:Set(d.keys)), Set(d.keys).isSubset(of:keys.union(optional)) else {throw BadFixture.shape}
        return d.mapValues(J.init)
    }
    func array() throws -> [J] {guard let a=value as? [Any] else {throw BadFixture.shape};return a.map(J.init)}
    func string() throws -> String {guard let s=value as? String else {throw BadFixture.shape};return s}
    func bool() throws -> Bool {guard let n=value as? NSNumber, CFGetTypeID(n)==CFBooleanGetTypeID() else {throw BadFixture.shape};return n.boolValue}
    func number() throws -> Double {guard let n=value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {throw BadFixture.shape};return n.doubleValue}
    func integer() throws -> Int {let n=try number();guard n.rounded(.towardZero)==n, n>=Double(Int.min), n<Double(Int.max) else {throw BadFixture.shape};return Int(n)}
    var null: Bool {value is NSNull}
}
import CoreFoundation
private func read(_ file: URL) throws -> J {
    let raw=try JSONSerialization.jsonObject(with:Data(contentsOf:file))
    guard let d=raw as? [String:Any],let rules=d["rules"] as? [String],!rules.isEmpty,
          rules.allSatisfy({(1...36).map{"R\($0)"}.contains($0)}) else {throw BadFixture.shape}
    return J(raw)
}
private func stage(_ j:J) throws -> PipelineStage {
    guard let d=j.value as? [String:Any],let t=d["type"] as? String else {throw BadFixture.shape}
    let o=try j.object(t=="transcribing" ? ["type","source","chunk"] : ["type"])
    switch t {
    case "recording":return .recording
    case "preparing":return .preparing
    case "transcribing":return try .transcribing(o["source"]!.integer(),o["chunk"]!.integer())
    case "diarizing":return .diarizing
    case "saving":return .saving
    case "deletingAudio":return .deletingAudio
    case "done":return .done
    case "failed":return .failed
    default:throw BadFixture.shape
    }
}
private func event(_ j:J) throws -> PipelineEvent {
    guard let d=j.value as? [String:Any],let t=d["type"] as? String else {throw BadFixture.shape}
    let keys:Set<String>
    switch t {case "audioPrepared":keys=["type","silent","diarize"];case "chunkDone":keys=["type","source","chunk"];case "stepFailed":keys=["type","code","detail"];default:keys=["type"]}
    let o=try j.object(keys)
    switch t {
    case "stop":return .stop
    case "retry":return .retry
    case "audioPrepared":return try .audioPrepared(o["silent"]!.array().map {try $0.array().map {try $0.bool()}},diarize:o["diarize"]!.bool())
    case "chunkDone":return try .chunkDone(o["source"]!.integer(),o["chunk"]!.integer())
    case "diarized":return .diarized
    case "saved":return .saved
    case "audioDeleted":return .audioDeleted
    case "stepFailed":return try .stepFailed(o["code"]!.string(),o["detail"]!.string())
    default:throw BadFixture.shape
    }
}
private func effect(_ j:J) throws -> PipelineEffect {
    guard let d=j.value as? [String:Any],let t=d["type"] as? String else {throw BadFixture.shape}
    let o=try j.object(t=="decode" ? ["type","source","chunk"] : t=="markFailed" ? ["type","code","detail"] : ["type"])
    switch t {
    case "markProcessing":return .markProcessing
    case "prepareAudio":return .prepareAudio
    case "decode":return try .decode(o["source"]!.integer(),o["chunk"]!.integer())
    case "diarize":return .diarize
    case "saveReady":return .saveReady
    case "deleteAudio":return .deleteAudio
    case "markFailed":return try .markFailed(o["code"]!.string(),o["detail"]!.string())
    default:throw BadFixture.shape
    }
}
private func words(_ j:J) throws -> [TimedWord] {
    try j.array().map {let o=try $0.object(["text","start","end"]);return try TimedWord(text:o["text"]!.string(),start:o["start"]!.number(),end:o["end"]!.number())}
}
// spec: recording R1 R2 R3 R4 R5 R6 R7 R8 R9 R10 R11 R12 R29 R31
@Test func everyRecordingFixture() throws {
    let files=try FileManager.default.contentsOfDirectory(at:fixtureRoot.appending(path:"shared/fixtures/recording"),includingPropertiesForKeys:nil).filter{$0.pathExtension=="json"}
    #expect(files.count >= 18)
    var seen:Set<String>=[]
    for file in files {
        seen.insert(file.lastPathComponent);let root=try read(file)
        if file.lastPathComponent=="auto-language.json" {
            let o=try root.object(["rules","detectSeconds","cyrillicShare","cases"]);let cases=try o["cases"]!.array();#expect(!cases.isEmpty)
            for c in cases {let c=try c.object(["name","words","enough","russian"]);let w=try words(c["words"]!);#expect(try heardEnough(w,detectSeconds:o["detectSeconds"]!.number())==c["enough"]!.bool());#expect(try soundsRussian(w,detectSeconds:o["detectSeconds"]!.number(),cyrillicShare:o["cyrillicShare"]!.number())==c["russian"]!.bool())}
        } else if file.lastPathComponent=="start-stages.json" {
            let o=try root.object(["rules","cases"]);let cases=try o["cases"]!.array();#expect(!cases.isEmpty)
            for c in cases {let c=try c.object(["status","stage"]);let status=try #require(NoteStatus(rawValue:c["status"]!.string()));#expect(try Pipeline(status:status).stage==stage(c["stage"]!))}
        } else if file.lastPathComponent=="retention.json" {
            let o=try root.object(["rules","cases"]);let cases=try o["cases"]!.array();#expect(!cases.isEmpty)
            for c in cases {
                let c=try c.object(["name","budget","notes","swept"])
                let notes=try c["notes"]!.array().map {n in let n=try n.object(["id","startMs","status","bytes"],optional:["stuck"]);return try RetainedAudio(id:n["id"]!.string(),startMs:Int64(n["startMs"]!.integer()),status:#require(NoteStatus(rawValue:n["status"]!.string())),bytes:Int64(n["bytes"]!.integer()),stuck:n["stuck"]?.bool() ?? false)}
                #expect(try retentionOrder(notes,budget:Int64(c["budget"]!.integer()))==c["swept"]!.array().map{try $0.string()})
            }
        } else {
            let o=try root.object(["rules","status","start","trace"]);var p=try Pipeline(status:#require(NoteStatus(rawValue:o["status"]!.string())))
            #expect(try p.stage==stage(o["start"]!));let trace=try o["trace"]!.array();#expect(!trace.isEmpty)
            for entry in trace {let e=try entry.object(["event","effects","stage"]);#expect(try p.handle(event(e["event"]!))==e["effects"]!.array().map(effect));#expect(try p.stage==stage(e["stage"]!))}
        }
    }
    #expect(Set(["all-silent-diarize.json","all-silent.json","auto-language.json","delete-fails.json","diarize.json","failed-chunk.json","failed-diarize.json","failed-prepare.json","failed-save.json","happy-path.json","muted-start.json","no-audio.json","one-source.json","retention.json","retry.json","silence.json","start-stages.json","stray-events.json"])==seen)
}
// spec: recording R20 R21 R24 R29
@Test func echoUsesNearbyWordsAndAutoDoesNotInventEnglish() {
    let p=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
    let mine=[TimedWord(text:"yes",start:25,end:25.2)]
    let system=[TimedWord(text:"yes",start:0,end:0.2)]+(1...30).map {TimedWord(text:"word",start:Double($0),end:Double($0)+0.2)}
    let result=buildTranscript(microphone:mine,system:system,turns:[],room:false,parameters:p,fingerprint:"",meName:"Me",personName:{"Person \($0)"})
    #expect(result.lines.contains{$0.speaker=="me" && $0.text=="yes"})
    #expect(autoLabel(microphone:[],system:[TimedWord(text:"hola",start:0,end:1)],detectSeconds:20,cyrillicShare:0.6) == .und)
}
// spec: recording R12
@Test func fixtureSchemaRejectsUnknownMissingAndWrongTypes() {
    #expect(throws:BadFixture.self) {try J(["type":"stop","extra":0]).object(["type"])}
    #expect(throws:BadFixture.self) {try J(["type":"decode"]).object(["type","source","chunk"])}
    #expect(throws:BadFixture.self) {try J(true).number()}
    #expect(throws:BadFixture.self) {try J(1).bool()}
    #expect(throws:BadFixture.self) {try J(1.5).integer()}
}
private func vector(_ j:J) throws -> [Float]? {j.null ? nil : try j.array().map{Float(try $0.number())}}
private func turns(_ j:J) throws -> [VoiceTurn] {
    try j.array().map {let t=try $0.object(["speaker","start","end","print"]);return try VoiceTurn(speaker:t["speaker"]!.string(),start:t["start"]!.number(),end:t["end"]!.number(),print:vector(t["print"]!))}
}
private func close(_ a:[Float]?,_ b:[Float]?) -> Bool {
    guard let a,let b else {return a==nil && b==nil}
    return a.count==b.count && zip(a,b).allSatisfy{abs($0-$1)<=1e-6}
}
// spec: voice-prints R1 R2 R3 R4 R5 R6
@Test func everyVoicePrintFixture() throws {
    let files=try FileManager.default.contentsOfDirectory(at:fixtureRoot.appending(path:"shared/fixtures/voice-prints"),includingPropertiesForKeys:nil).filter{$0.pathExtension=="json"}
    #expect(files.count>=13);var seen:Set<String>=[]
    for file in files {
        let j=try read(file);let name=file.lastPathComponent;seen.insert(name)
        switch name {
        case "prints.json":
            let o=try j.object(["rules","params","spans","embeddings"]),p=try o["params"]!.object(["min_print_s","print_max_s"])
            let spans=try o["spans"]!.array(),embeddings=try o["embeddings"]!.array();#expect(!spans.isEmpty && !embeddings.isEmpty)
            for span in spans {
                let s=try span.object(["start","end","span"]),t=try VoiceTurn(speaker:"a",start:s["start"]!.number(),end:s["end"]!.number())
                let actual=try printSpan(t,minimum:p["min_print_s"]!.number(),maximum:p["print_max_s"]!.number())
                if s["span"]!.null {#expect(actual==nil)} else {let expected=try s["span"]!.array().map{try $0.number()};guard expected.count==2 else {throw BadFixture.shape};#expect(actual?.lowerBound==expected[0] && actual?.upperBound==expected[1])}
            }
            for embedding in embeddings {
                let e=try embedding.object(["embedding","print"])
                let values=try e["embedding"]!.array().map{$0.null ? Float.nan : Float(try $0.number())}
                #expect(try close(printOf(values),vector(e["print"]!)))
            }
        case "centroid.json":
            let o=try j.object(["rules","cases"]);let cases=try o["cases"]!.array();#expect(!cases.isEmpty)
            for c in cases {let c=try c.object(["speaker","turns","expected"]);#expect(try close(voiceCentroid(turns(c["turns"]!),speaker:c["speaker"]!.string()),vector(c["expected"]!)))}
        case "q15.json":
            let o=try j.object(["rules","cases"]);let cases=try o["cases"]!.array();#expect(!cases.isEmpty)
            for c in cases {let c=try c.object(["unit","q15"]);let v=try #require(try vector(c["unit"]!));#expect(try quantizeQ15(v)==c["q15"]!.array().map{try $0.integer()})}
        default:
            if name.hasPrefix("link-") {
                let o=try j.object(["rules","min_similarity","parts","expected"])
                let parts=try o["parts"]!.array().map(turns);#expect(!parts.isEmpty)
                #expect(try linkingParts(parts,similarity:o["min_similarity"]!.number()).map(\.speaker)==o["expected"]!.array().map{try $0.string()})
            } else {
                let o=try j.object(["rules","params","turns","expected"]),p=try o["params"]!.object(["longest_s","total_s","share"])
                let parameters=try FragmentParameters(longest:p["longest_s"]!.number(),total:p["total_s"]!.number(),share:p["share"]!.number())
                #expect(try mergingFragments(turns(o["turns"]!),parameters:parameters).map(\.speaker)==o["expected"]!.array().map{try $0.string()})
            }
        }
    }
    #expect(Set(["centroid.json","link-centroid-so-far.json","link-new-voices.json","link-one-per-part.json","link-same-voices.json","merge-by-centroid.json","merge-by-print.json","merge-by-time.json","merge-solid-by-total.json","merge-without-centroid.json","no-solid-voice.json","prints.json","q15.json"])==seen)
}
```

```python
import json
from pathlib import Path
p=Path("shared/fixtures/pending.json")
value=json.loads(p.read_text())
for family in ("recording","voice-prints"):
    if "mac" in value.get(family,[]):
        value[family].remove("mac")
        if not value[family]:del value[family]
p.write_text(json.dumps(value,indent=2)+"\n")
```

Mutate isolated fixture copies to exercise missing/unknown keys/events, wrong types, omitted nullable fields and empty required traces, then rerun the unmodified family. Run `swift test --package-path apps/mac/Packages/DeliaCore` and `python3 tools/delia.py check` with the pending changes present before the commit.

- [ ] **Verify and commit.** Regenerate the docs index, run both full gates, then stage only this task's paths. Expected: both commands exit 0; the commit succeeds with no trailer. A failed gate stops the commit.

```bash
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaCore shared/fixtures docs/specs/recording.md docs/specs/voice-prints.md docs/specs/note.md plans/delia-mac-design.md docs/README.md
git commit -m 'Build Mac transcripts and voice prints'
```

## Task 3 [Mac]: DeliaNet verified resumable downloads

**Files:** create `DeliaKit/Sources/DeliaNet/ModelDownloader.swift`, `ModelCatalog.swift`, `DeliaKit/Tests/DeliaNetTests/DownloadTests.swift`, `loopback.py`; add the `DeliaNet` library/test targets in `DeliaKit/Package.swift`; modify `shared/config/net.json`, models spec, privacy/storage/dependency/overview docs and fixture pending. Swift paths are under `apps/mac/Packages/`.

**Interfaces — Consumes:** immutable manifest bytes, net/storage config, a model root. **Produces:** full `DownloadRow` validation, `ModelDownloader.install(_:progress:)`, repair/resume, a set-installed event only after every row verifies and promotes. `DeliaSpeech.ModelManifest` remains the compatible size-only loader view; do not give speech ownership of URLSession.

**Rules restated:** models R1 HTTPS commit-pinned initial URLs; R2 manual redirects only, HTTPS/allowed host, one-leading-slash relative paths only, wildcard domain boundaries and configured maximum; R3 bounded `.part`, exact size and SHA-256; R4 verify existing files, repair damaged files, atomic promotion. Mac R5 overrides Windows restart behavior: resume a useful prefix with Range; server 200 restarts safely, malformed 206 never appends, incomplete transport leaves a resumable prefix, bad full content is deleted. Verified rename failure preserves bytes for later retry. R6 every file of a set must be installed; a half Core ML folder is unavailable. No cookies, credentials, call data or automatic redirect handling. Nested paths reject traversal, NFC/case-fold aliases, staging collisions, symlinks and nonregular files. Only active transfers have timeouts; no idle polling.

- [ ] **1. Add red network tests and the target graph.** `DeliaNet` depends only on `DeliaCore`/`DeliaStore` as needed; neither imports it merely for tests. Add only the package library/test targets here. DeliaNotes depends on this product in Task 6; all app product dependencies and the project regeneration belong to Task 7. Add `net.mac.writeBufferBytes: 65536`; bounded rename retries use `storage.heldAttempts` / `heldRetryMs`, not new constants. URLSession's first-response deadline uses connectTimeoutSeconds, body inactivity uses readTimeoutSeconds; document the Mac distinction from separate Windows DNS/connect deadlines.

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter DeliaNetTests
```

Expected red: missing downloader/catalog. The test server binds 127.0.0.1 with an ephemeral port, writes the port into its isolated test directory, records requests there and terminates in test cleanup. No external-network permission is needed. The production initializer exposes no HTTP mode; only the internal test initializer can substitute a loopback origin.

| Test | Server/injected behavior | Required assertion |
|---|---|---|
| `rangeResumeAndOutsideRedirect` | Start with 1536/4096 bytes; return correct 206; second route redirects to `https://outside.invalid/model` | Range exactly `bytes=1536-`; full hash; zero requests to redirect host. |
| `wrongRangeNeverAppends` | Wrong start/end/total, missing or malformed Content-Range, 206 without matching range | No appended bytes, no final file, error code only. |
| `ignoredRangeRestartsAtZero` | Range request receives 200 full body | Old prefix truncated; exact final bytes, not prefix+whole body. |
| `range416AndOversizeNeverInstall` | 416, excessive Content-Length, or chunked body one byte over size | Bounded staging; no installed file; retry can restart. |
| `truncatedTransferResumesAndCancellationCloses` | Close after one saved buffer, then retry; cancel midstream | Prefix retained; no active URLSession/task/descriptor after completion. |
| `checksumMismatchRemovesPart` | Correct size, wrong bytes | Both final and invalid `.part` absent. |
| `verifiedRenameFailureSurvivesRetry` | All bounded renames fail, next invocation permits rename | Verified `.part` survives; second invocation performs no GET and succeeds. |
| `existingGoodFileAndDamagedSet` | Good installed file; then corrupt one nested file | Good file no GET; damaged row repaired; set event only after full success. |
| `nestedPathsRejectAliasesAndSymlinks` | `..`, absolute, backslash, `a.`/`a `, NFC/casefold twins, `.part` collision, symlink parent/leaf | Refused before writes; external sentinel untouched. |
| `everyModelRedirectFixture` | Replay `shared/fixtures/models/redirects.json` strictly | Every host/hop, including credentials, `//`, suffix trick and HTTP, exact expected result. |

`shared/config/net.json` (Task 3; preserve all four existing fields, add only the Mac object):

```json
{
  "connectTimeoutSeconds": 20,
  "readTimeoutSeconds": 60,
  "maxRedirects": 2,
  "userAgent": "Delia",
  "mac": {
    "writeBufferBytes": 65536
  }
}
```

The app constructs `DownloadConfig` from this object plus the existing `storage.heldAttempts` and `storage.heldRetryMs`; no new rename constants or edits to Windows readers.

- [ ] **2. Implement the downloader.** The following complete Swift implementation compiled in scratch; its actual resume, rename-failure repair and external redirect were exercised. The implementation removes invalid complete content, retains incomplete transport prefixes, traverses nested parents with held `openat(..., O_DIRECTORY|O_NOFOLLOW)` descriptors, and promotes with renameat. Construct ModelCatalog before any transfer so cross-row aliases/collisions are validated before writes. The data-directory owner creates the model root; the downloader does not follow a symlink root. The tests above pin the remaining failure cases.

```swift
import Foundation
import CryptoKit
import Darwin
public enum ModelDownloadError: String, Error { case manifest, path, redirect, response, range, checksum, download, rename }
public struct DownloadRow: Codable, Sendable {
    public let name: String, url: URL, sha256: String
    public let size: Int
    public let license: String, origin: String
    public let allowedRedirectHosts: [String]
}
public struct DownloadConfig: Sendable {
    public let connectSeconds: Double, readSeconds: Double
    public let redirects: Int, bufferBytes: Int, renameAttempts: Int, renameRetryMs: Int
    public let userAgent: String
    public init(connectSeconds: Double, readSeconds: Double, redirects: Int, bufferBytes: Int,
                renameAttempts: Int, renameRetryMs: Int, userAgent: String) {
        self.connectSeconds=connectSeconds;self.readSeconds=readSeconds;self.redirects=redirects
        self.bufferBytes=bufferBytes;self.renameAttempts=renameAttempts;self.renameRetryMs=renameRetryMs;self.userAgent=userAgent
    }
}
public func allowedModelHost(_ host: String, _ allowed: [String]) -> Bool {
    let host=host.lowercased()
    return allowed.contains { pattern in
        let p=pattern.lowercased()
        if p.hasPrefix("*.") {let domain=String(p.dropFirst(2));return host==domain || host.hasSuffix("."+domain)}
        return host==p
    }
}
public func modelRedirect(from: URL, location: String, allowed: [String]) -> URL? {
    let url: URL?
    if location.hasPrefix("/"), !location.hasPrefix("//") {url=URL(string:location,relativeTo:from)?.absoluteURL}
    else if location.lowercased().hasPrefix("https://") {url=URL(string:location)}
    else {return nil}
    guard let url, url.scheme=="https", url.user==nil, url.password==nil, let host=url.host,
          allowedModelHost(host,allowed) else {return nil}
    return url
}
public func validateDownloadRows(_ rows: [DownloadRow]) throws {
    var names: Set<String>=[]
    func folded(_ s:String)->String {s.precomposedStringWithCanonicalMapping.folding(options:.caseInsensitive,locale:Locale(identifier:"en_US_POSIX"))}
    for row in rows {
        let parts=row.name.split(separator:"/",omittingEmptySubsequences:false)
        guard parts.count>=2, !row.name.contains("\\"), !row.name.contains(":"), !row.name.contains("\0"),
              parts.allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasSuffix(".") && !$0.hasSuffix(" ")}),
              row.url.scheme=="https", row.url.user==nil, row.url.password==nil,
              row.url.path.split(separator:"/").contains(where:{$0.count==40 && $0.allSatisfy{$0.isASCII && $0.isHexDigit}}),
              row.size>0, row.sha256.count==64, row.sha256.allSatisfy({("0"..."9").contains($0) || ("a"..."f").contains($0)}),
              names.insert(folded(row.name)).inserted else {throw ModelDownloadError.manifest}
    }
    let destinations=rows.flatMap{[folded($0.name),folded($0.name+".part")]}.sorted()
    guard Set(destinations).count==destinations.count else {throw ModelDownloadError.manifest}
    let occupied=Set(destinations)
    for child in destinations {
        let components=child.split(separator:"/")
        for length in 1..<components.count where occupied.contains(components.prefix(length).joined(separator:"/")) {
            throw ModelDownloadError.manifest
        }
    }
}
private final class RefuseAutomaticRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?)->Void) {completionHandler(nil)}
}
public actor ModelDownloader {
    private let root: URL, config: DownloadConfig
    private let move: (@Sendable (URL,URL)throws->Void)?
    private var jobs: [String:Task<Void,Error>]=[:]
    private let testOrigin: URL?
    public init(root:URL,config:DownloadConfig) {
        self.root=root;self.config=config;testOrigin=nil
        move=nil
    }
    // Test-target-only seam: no product caller can enable HTTP or replace a destination.
    init(root:URL,config:DownloadConfig,testOrigin:URL,move:@escaping @Sendable(URL,URL)throws->Void) {
        self.root=root;self.config=config;self.testOrigin=testOrigin;self.move=move
    }
    public func install(_ row:DownloadRow, progress:@escaping @Sendable(Int) async->Void = {_ in}) async throws {
        if let job=jobs[row.name] {try await job.value;return}
        let job=Task(priority:.utility) {try await self.download(row,progress:progress)}
        jobs[row.name]=job
        defer{jobs[row.name]=nil}
        try await job.value // The installation owner cancels explicitly; one observer cannot cancel other waiters.
    }
    public func cancel(_ name:String) {jobs[name]?.cancel()}
    private final class Destination: @unchecked Sendable {
        let fd:Int32,name:String,target:URL
        var part:String {name+".part"}
        init(root:URL,name:String) throws {
            var dir=Darwin.open(root.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
            guard dir>=0 else {throw ModelDownloadError.path}
            do {
                let parts=name.split(separator:"/").map(String.init)
                for item in parts.dropLast() {
                    if mkdirat(dir,item,0o700) != 0 && errno != EEXIST {throw ModelDownloadError.path}
                    let next=openat(dir,item,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
                    guard next>=0 else {throw ModelDownloadError.path}
                    close(dir);dir=next
                }
                fd=dir;self.name=parts.last!;target=root.appending(path:name)
            } catch {close(dir);throw error}
        }
        deinit {close(fd)}
        func openFile(_ name:String,write:Bool=false) throws -> FileHandle? {
            let descriptor=openat(fd,name,(write ? O_CREAT|O_RDWR : O_RDONLY)|O_NOFOLLOW,0o600)
            if descriptor<0 {if !write && errno==ENOENT {return nil};throw ModelDownloadError.path}
            var info=stat()
            guard fstat(descriptor,&info)==0,(info.st_mode & S_IFMT)==S_IFREG else {close(descriptor);throw ModelDownloadError.path}
            return FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
        }
        func removePart() throws {if unlinkat(fd,part,0) != 0 && errno != ENOENT {throw ModelDownloadError.path}}
    }
    private func verified(_ d:Destination,_ name:String,_ row:DownloadRow) throws -> Bool {
        guard let file=try d.openFile(name) else {return false};defer{try? file.close()}
        guard try file.seekToEnd()==UInt64(row.size) else {return false}
        try file.seek(toOffset:0);var hash=SHA256()
        while let data=try file.read(upToCount:config.bufferBytes),!data.isEmpty {hash.update(data:data)}
        return hash.finalize().map{String(format:"%02x",$0)}.joined()==row.sha256
    }
    private func promote(_ d:Destination) async throws {
        for attempt in 0..<config.renameAttempts {
            do {
                if let move {try move(d.target.appendingPathExtension("part"),d.target)}
                else {guard renameat(d.fd,d.part,d.fd,d.name)==0 else {throw ModelDownloadError.rename}}
                _=fsync(d.fd);return
            } catch {
                if attempt+1==config.renameAttempts {throw ModelDownloadError.rename}
                try await Task.sleep(for:.milliseconds(config.renameRetryMs))
            }
        }
        throw ModelDownloadError.rename
    }
    private func download(_ row:DownloadRow,progress:@escaping @Sendable(Int) async->Void) async throws {
        try validateDownloadRows([row])
        guard config.bufferBytes>0,config.renameAttempts>0,config.connectSeconds>0,config.readSeconds>0,config.connectSeconds.isFinite,config.readSeconds.isFinite,config.redirects>=0,config.renameRetryMs>=0 else {throw ModelDownloadError.manifest}
        let d=try Destination(root:root,name:row.name)
        if try verified(d,d.name,row) {await progress(row.size);return}
        if try verified(d,d.part,row) {try await promote(d);await progress(row.size);return}
        guard let file=try d.openFile(d.part,write:true) else {throw ModelDownloadError.path};defer{try? file.close()}
        var offset=Int(try file.seekToEnd())
        if offset>=row.size {try file.truncate(atOffset:0);offset=0}
        let sessionConfig=URLSessionConfiguration.ephemeral
        sessionConfig.urlCache=nil;sessionConfig.httpCookieStorage=nil;sessionConfig.urlCredentialStorage=nil
        sessionConfig.waitsForConnectivity=false;sessionConfig.timeoutIntervalForRequest=config.readSeconds
        let session=URLSession(configuration:sessionConfig,delegate:RefuseAutomaticRedirects(),delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        var current=testOrigin.map{$0.appendingPathComponent(row.url.lastPathComponent)} ?? row.url
        var hops=0
        while true {
            try Task.checkCancellation()
            var request=URLRequest(url:current);request.setValue(config.userAgent,forHTTPHeaderField:"User-Agent")
            request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
            if offset>0 {request.setValue("bytes=\(offset)-",forHTTPHeaderField:"Range")}
            let deadline=Task {try await Task.sleep(for:.seconds(config.connectSeconds));session.invalidateAndCancel()}
            let response:(URLSession.AsyncBytes,URLResponse)
            do {response=try await session.bytes(for:request);deadline.cancel()}
            catch {deadline.cancel();throw ModelDownloadError.download}
            guard let http=response.1 as? HTTPURLResponse else {throw ModelDownloadError.response}
            if [301,302,303,307,308].contains(http.statusCode) {
                guard hops<config.redirects,let location=http.value(forHTTPHeaderField:"Location"),
                      let next=modelRedirect(from:current,location:location,allowed:row.allowedRedirectHosts) else {throw ModelDownloadError.redirect}
                hops+=1;current=next;continue
            }
            guard http.value(forHTTPHeaderField:"Content-Encoding").map({$0.lowercased()=="identity"}) ?? true else {throw ModelDownloadError.response}
            if http.statusCode==200 {try file.truncate(atOffset:0);try file.seek(toOffset:0);offset=0}
            else if http.statusCode==206 {
                guard offset>0,request.value(forHTTPHeaderField:"Range") != nil else {throw ModelDownloadError.range}
                let expected="bytes \(offset)-\(row.size-1)/\(row.size)"
                guard http.value(forHTTPHeaderField:"Content-Range")==expected else {throw ModelDownloadError.range}
            } else if http.statusCode==416 {
                try file.truncate(atOffset:0);throw ModelDownloadError.range
            } else {throw ModelDownloadError.response}
            if let n=http.value(forHTTPHeaderField:"Content-Length") {
                guard let n=Int(n),n>=0,n<=row.size-offset else {throw ModelDownloadError.response}
            }
            var buffer=Data();buffer.reserveCapacity(config.bufferBytes)
            do {
                for try await byte in response.0 {
                    guard offset+buffer.count<row.size else {throw ModelDownloadError.checksum}
                    buffer.append(byte)
                    if buffer.count==config.bufferBytes {
                        try Task.checkCancellation();try file.write(contentsOf:buffer);offset+=buffer.count
                        buffer.removeAll(keepingCapacity:true);await progress(offset)
                    }
                }
                if !buffer.isEmpty {try file.write(contentsOf:buffer);offset+=buffer.count}
                try file.synchronize()
                guard offset==row.size else {throw ModelDownloadError.download}
                guard try verified(d,d.part,row) else {throw ModelDownloadError.checksum}
            } catch ModelDownloadError.checksum {
                try file.close();try d.removePart();throw ModelDownloadError.checksum
            }
            // Do not put this inside a cleanup catch: verified bytes survive a failed rename.
            try await promote(d);await progress(row.size);return
        }
    }
}
```

```swift
import Foundation
import CryptoKit
public actor ModelCatalog {
    public enum Event:Sendable {case installed(set:String,fingerprint:String,sequence:Int)}
    private let rows:[DownloadRow],downloader:ModelDownloader,root:URL
    private var jobs:[String:Task<Void,Error>]=[:],sequence=0
    private let onInstalled:@Sendable(Event)async->Void
    public init(json:Data,root:URL,downloader:ModelDownloader,installed:@escaping @Sendable(Event)async->Void) throws {
        rows=try JSONDecoder().decode([DownloadRow].self,from:json);try validateDownloadRows(rows)
        self.root=root;self.downloader=downloader;self.onInstalled=installed
    }
    public func files(of set:String)->[DownloadRow] {rows.filter{$0.name.split(separator:"/",maxSplits:1).first.map(String.init)==set}}
    public func installed(set:String) throws -> Bool {
        let selected=files(of:set);guard !selected.isEmpty else {return false}
        for row in selected {
            var path=root
            let components=row.name.split(separator:"/")
            for (index,component) in components.enumerated() {
                path.appendPathComponent(String(component))
                guard let attributes=try? FileManager.default.attributesOfItem(atPath:path.path) else {return false}
                let last=index==components.count-1
                guard attributes[.type] as? FileAttributeType == (last ? .typeRegular : .typeDirectory) else {return false}
                if last && (attributes[.size] as? NSNumber)?.intValue != row.size {return false}
            }
        }
        return true // A cheap presence hint only; first load follows verifyAndInstall's full hashes.
    }
    public func verifyAndInstall(set:String,progress:@escaping @Sendable(Int,Int)async->Void) async throws {
        if let existing=jobs[set] {try await existing.value;return}
        let selected=files(of:set);guard !selected.isEmpty else {throw ModelDownloadError.manifest}
        let total=try selected.reduce(0) {value,row in
            let (sum,overflow)=value.addingReportingOverflow(row.size)
            guard !overflow else {throw ModelDownloadError.manifest};return sum
        }
        let downloader=downloader
        let job=Task(priority:.utility) {
            var done=0
            for row in selected {
                try Task.checkCancellation();let base=done
                try await downloader.install(row,progress:{await progress(base+$0,total)})
                done+=row.size
            }
        }
        jobs[set]=job
        do {try await job.value;jobs[set]=nil;sequence+=1;let canonical=selected.sorted{$0.name<$1.name}.map{$0.name+":"+$0.sha256}.joined(separator:"\n")
            let fingerprint=SHA256.hash(data:Data(canonical.utf8)).map{String(format:"%02x",$0)}.joined()
            await onInstalled(.installed(set:set,fingerprint:fingerprint,sequence:sequence))}
        catch {jobs[set]=nil;throw error}
    }
    public func cancel(set:String) async {
        jobs[set]?.cancel()
        for row in files(of:set) {await downloader.cancel(row.name)}
    }
}
```

Use this loopback server and end-to-end test as the executable baseline, then extend its routes/assertions with the rest of the table. Exclude loopback.py from SwiftPM source compilation; start it via Process from the test folder and terminate it in cleanup. The endpoint exception stays internal to the test module.

```python
"""Loopback-only downloader fixture. argv: isolated output directory."""
import http.server, json, pathlib, re, sys, time
root = pathlib.Path(sys.argv[1]); root.mkdir(parents=True, exist_ok=True)
body = bytes(range(256)) * 16
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        with (root / 'requests.jsonl').open('a') as stream:
            stream.write(json.dumps({'route': self.path, 'range': self.headers.get('Range')}) + '\n')
        mode = self.path.removeprefix('/')
        if mode == 'redirect':
            self.send_response(302); self.send_header('Location', 'https://outside.invalid/model'); self.end_headers(); return
        match = re.fullmatch(r'bytes=(\d+)-', self.headers.get('Range', 'bytes=0-'))
        if not match:
            self.send_response(400); self.end_headers(); return
        start = int(match[1]); ranged = 'Range' in self.headers
        if mode == '416' or start >= len(body):
            self.send_response(416); self.end_headers(); return
        if mode == 'unsolicited': ranged = True
        if mode == 'ignore': start = 0; ranged = False
        payload = (b'x' * len(body) if mode == 'bad' else body)[start:]
        if mode == 'oversize': payload += b'x'
        self.send_response(206 if ranged else 200)
        if ranged:
            reported = start + 1 if mode == 'wrong-range' else start
            self.send_header('Content-Range', f'bytes {reported}-{len(body)-1}/{len(body)}')
        self.send_header('Content-Length', str(len(payload))); self.end_headers()
        try:
            if mode == 'truncate':
                self.wfile.write(payload[:1024]); self.wfile.flush(); self.close_connection = True; return
            if mode == 'slow': time.sleep(2)
            self.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError): pass
server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
(root / 'port.txt').write_text(str(server.server_port))
server.serve_forever()
```

```swift
import Foundation
import CryptoKit
import Testing
@testable import DeliaNet
private struct Loopback {
    let root:URL,process:Process,origin:URL
    init() async throws {
        root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        process=Process();process.executableURL=URL(fileURLWithPath:"/usr/bin/env")
        let script=URL(fileURLWithPath:#filePath).deletingLastPathComponent().appending(path:"loopback.py")
        process.arguments=["python3",script.path,root.path];process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
        try process.run()
        let clock=ContinuousClock(),deadline=clock.now.advanced(by:.seconds(5))
        let file=root.appending(path:"port.txt")
        while !FileManager.default.fileExists(atPath:file.path) {
            if !process.isRunning || clock.now>=deadline {if process.isRunning {process.terminate()};throw ModelDownloadError.download}
            try await Task.sleep(for:.milliseconds(10))
        }
        let port=try String(contentsOf:file,encoding:.utf8)
        origin=try #require(URL(string:"http://127.0.0.1:\(port)"))
    }
    func close() {if process.isRunning {process.terminate();process.waitUntilExit()};try? FileManager.default.removeItem(at:root)}
}
// spec: models R2 R3 R4 R5 R6
@Test func rangeResumeAndOutsideRedirectAndVerifiedRenameRepair() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=server.root.appending(path:"models")
    try FileManager.default.createDirectory(at:root.appending(path:"set/nested"),withIntermediateDirectories:true)
    let bytes=Data((0..<4096).map{UInt8($0%256)}),hash=SHA256.hash(data:Data((0..<4096).map{UInt8($0%256)})).map{String(format:"%02x",$0)}.joined()
    let config=DownloadConfig(connectSeconds:2,readSeconds:2,redirects:2,bufferBytes:1024,renameAttempts:2,renameRetryMs:1,userAgent:"fixture")
    func row(_ route:String)->DownloadRow {
        DownloadRow(name:"set/nested/"+route,url:URL(string:"https://huggingface.co/a/resolve/0123456789012345678901234567890123456789/"+route)!,
            sha256:hash,size:4096,license:"MIT",origin:"fixture",allowedRedirectHosts:["huggingface.co"])
    }
    let model=row("model"),part=root.appending(path:model.name+".part")
    try bytes.prefix(1536).write(to:part)
    let failing=ModelDownloader(root:root,config:config,testOrigin:server.origin,move:{_,_ in throw ModelDownloadError.rename})
    do {try await failing.install(model);Issue.record("expected rename failure")}catch ModelDownloadError.rename{}
    #expect(try Data(contentsOf:part)==bytes)
    let before=try String(contentsOf:server.root.appending(path:"requests.jsonl"),encoding:.utf8)
    let working=ModelDownloader(root:root,config:config,testOrigin:server.origin,move:{a,b in try FileManager.default.moveItem(at:a,to:b)})
    try await working.install(model)
    #expect(try Data(contentsOf:root.appending(path:model.name))==bytes)
    #expect(try String(contentsOf:server.root.appending(path:"requests.jsonl"),encoding:.utf8)==before)
    #expect(before.contains("bytes=1536-"))
    do {try await working.install(row("redirect"));Issue.record("redirect should fail")}catch ModelDownloadError.redirect{}
    do {try await working.install(row("bad"));Issue.record("checksum should fail")}catch ModelDownloadError.checksum{}
    #expect(!FileManager.default.fileExists(atPath:root.appending(path:"set/nested/bad.part").path))
    do {try await working.install(row("unsolicited"));Issue.record("unsolicited 206 should fail")}catch ModelDownloadError.range{}
    #expect(!FileManager.default.fileExists(atPath:root.appending(path:"set/nested/unsolicited").path))
    let requests=try String(contentsOf:server.root.appending(path:"requests.jsonl"),encoding:.utf8)
    #expect(requests.contains("\"route\": \"/unsolicited\", \"range\": null"))
    let wrong=row("wrong-range"),wrongPart=root.appending(path:wrong.name+".part")
    try bytes.prefix(1536).write(to:wrongPart)
    do {try await working.install(wrong);Issue.record("range should fail")}catch ModelDownloadError.range{}
    #expect(try Data(contentsOf:wrongPart)==bytes.prefix(1536))
}

// spec: models R4 R6
@Test func normalizedDestinationAndStagingPrefixesFailBeforeWrites() throws {
    func row(_ name:String)->DownloadRow {
        DownloadRow(name:name,url:URL(string:"https://huggingface.co/a/resolve/0123456789012345678901234567890123456789/x")!,
        sha256:String(repeating:"a",count:64),size:1,license:"MIT",origin:"fixture",allowedRedirectHosts:["huggingface.co"])
    }
    for pair in [["set/a","set/a/b"],["set/a","set/a.part/b"],["SET/É","set/e\u{301}/b"],["set/A.PART","set/a"]] {
        #expect(throws:ModelDownloadError.manifest){try validateDownloadRows(pair.map(row))}
    }
    try validateDownloadRows([row("set/a"),row("set/ab/b")])
}
```

- [ ] **3. ModelCatalog and readiness.** Decode the complete manifest once; run `validateDownloadRows` on all rows before creating any directories. Its `files(of:)` selects `name.split(separator: "/", maxSplits: 1)[0]` exactly. Its `installed(set:)` requires a nonempty set and every leaf to be a regular nonsymlink file of the manifest size (R6). Its `verifyAndInstall(set:)` calls the downloader for each row, accumulating progress by **bytes**, including already verified files, then emits one monotonically sequenced `.installed(set,fingerprint)` event. A cancelled or failed set emits no installed event. A shared set request joins one installation job; cancellation of one observer must not cancel another owner's request. A successful file is never deleted to repair a different row.

- [ ] **4. Test the protocol and docs.** Add the actual server routes from the table, including denied-host redirect and malicious size/range cases; do not use URLProtocol as a substitute for the loopback network test. Replay shared redirect fixtures with Task 1's strict JSON style. Mac models R1 explicitly names models-mac.json; R5 describes Range and verified rename retention; Windows R5 remains unchanged. Document the only model hosts from the manifest, macOS system TLS/proxy behavior without claiming Windows environment-proxy semantics, and ephemeral sessions. Logs contain only the mapped `model-*` codes.

- [ ] **Verify and commit.** Regenerate the docs index, run both full gates, then stage only this task's paths. Expected: both commands exit 0; the commit succeeds with no trailer. A failed gate stops the commit.

```bash
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaKit shared/config/net.json shared/fixtures/pending.json docs/specs/models.md docs/architecture docs/README.md
git commit -m 'Download and resume verified Mac models'
```

## Task 4 [Mac]: Close the bounded FluidAudio experiment

**Files:** create `DeliaSpeech/ModelAdmission.swift` with shared availability/admission contracts first, then diagnostic-only `FluidDiarization.swift`, `AbsenceTests.swift`; no beta model rows. **Consumes:** the already-pinned 21-file / 21,599,417-byte offline snapshot and reader/chunk/voice rules. **Produces:** the measured rejection above and the common `DiarizationEngine`/parameter/fingerprint contracts used by Task 4B.

**Rules restated:** R33 bounds parts and preserves overlap; voice-prints R1–R6 use first ≤10 s of turns ≥1.5 s, duration-weighted normalized centroids, fragment merge without moving boundaries, q15 rounding, fingerprint isolation and one-to-one links. On a qualifying Fluid path only, use 256-dimensional WeSpeaker via `embedSpans`, with a distinct fingerprint covering model hashes and preprocessing/version, and measured link calibration. On the selected sherpa path use the Windows 192-dimensional CAM++. Never substitute embeddings into another backend's PLDA tensors. `noSpeechDetected` yields an empty part; nonfinite embeddings yield `print:nil`, preserving temporal fallback; actual inference failures remain fatal.

- [ ] **1. Add the absence regressions first; then add the complete diagnostic adapter.** `swift test --package-path apps/mac/Packages/DeliaKit --filter 'noiseAbsence|nonfinite'` must initially fail without the helper and pass after it. Keep the existing exact FluidAudio pin, enable its Diarizer trait for this diagnostic source, and use only direct local MLModel initialization. No FluidAudio downloader is permitted.

### Shared admission and availability contract (first in Task 4)

Create `DeliaSpeech/ModelAdmission.swift` in this commit, before either diarizer or decoder pool consumes it. It depends only on Foundation.

`ModelAdmission.swift` (complete file):

```swift
import Foundation
public enum ModelUse:Sendable,Equatable {
    case asr(String,live:Bool),diarizer(String)
    var key:String {switch self {case .asr(let k,_),.diarizer(let k):return k}}
}
public struct Admission:Sendable {let id:UUID;let use:ModelUse}
public actor ModelAdmission {
    private struct Waiter {let id:UUID,use:ModelUse,continuation:CheckedContinuation<Admission,Error>}
    private var owners:[UUID:ModelUse]=[:],waiting:[Waiter]=[]
    private var recording=false
    public init() {}
    public func recordingChanged(_ value:Bool) {recording=value;pump()}
    public func acquire(_ use:ModelUse) async throws->Admission {
        try Task.checkCancellation();let id=UUID()
        let result=try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append(Waiter(id:id,use:use,continuation:continuation));pump()
            }
        } onCancel:{Task{await self.cancel(id)}}
        do {try Task.checkCancellation();return result} catch {release(result);throw error}
    }
    public func release(_ value:Admission) {owners[value.id]=nil;pump()}
    private func cancel(_ id:UUID) {
        if let i=waiting.firstIndex(where:{$0.id==id}) {waiting.remove(at:i).continuation.resume(throwing:CancellationError())}
    }
    private func allowed(_ use:ModelUse)->Bool {
        switch use {
        case .diarizer:return !recording && owners.isEmpty
        case .asr(let key,_):
            return owners.values.allSatisfy {if case .asr(let k,_)=$0 {return k==key};return false}
        }
    }
    private func pump() {
        // Recording blocks *all* optional diarizer first loads, including after a completed download.
        while let index=waiting.firstIndex(where:{allowed($0.use)}) {
            let next=waiting.remove(at:index);owners[next.id]=next.use
            next.continuation.resume(returning:Admission(id:next.id,use:next.use))
        }
    }
    public func occupancy()->[ModelUse] {Array(owners.values)}
}
public enum ModelAvailabilityError:Error,Equatable,Sendable {
    case unavailable(String),loadFailed(String)
    public var set:String {switch self {case .unavailable(let s),.loadFailed(let s):return s}}
}
```

`AbsenceTests.swift` (complete file):

```swift
import Testing
import FluidAudio
@testable import DeliaSpeech
import DeliaCore
// spec: recording R4 R6 voice-prints R1 R2
@Test func noSpeechIsAnEmptyPartButInferenceFailureIsFatal() async throws {
    let result:[VoiceTurn]?=try await optionalSpeechPart {throw OfflineDiarizationError.noSpeechDetected}
    #expect(result==nil)
    do {let _:Int?=try await optionalSpeechPart{throw SpeechError.loadFailed("inference")};Issue.record("expected inference failure")}
    catch SpeechError.loadFailed {}
}
// spec: voice-prints R1 R2
@Test func nonfinitePrintRetainsTheTurnForTemporalFallback() throws {
    var turn=VoiceTurn(speaker:"fragment",start:1,end:3)
    turn.print=try checkedEmbedding([Float](repeating:.nan,count:256),dimensions:256)
    #expect(turn.print==nil);#expect(turn.start==1 && turn.end==3)
    let merged=mergingFragments([VoiceTurn(speaker:"solid",start:0,end:4),turn],parameters:.init(longest:3,total:20,share:0.1))
    #expect(merged.count==2);#expect(merged[1].speaker=="solid")
}
```

`FluidDiarization.swift` (complete file):

```swift
import Foundation
import CoreML
import CryptoKit
import FluidAudio
import DeliaCore
public struct DiarizationParameters: Decodable, Sendable {
    public let partSeconds: Double, minSeconds: Double, minPrintSeconds: Double, printMaxSeconds: Double
    public let fragmentLongestSeconds: Double, fragmentTotalSeconds: Double, fragmentShare: Double, linkSimilarity: Double
    public let segmentationBatch: Int, embeddingBatch: Int
    public let clusteringThreshold: Double, warmStartFa: Double, warmStartFb: Double
    public let embeddingMinimum: Double, segmentationStepRatio:Double, reembedZeroVotes: Bool
    public let quietWindowSeconds: Double, cutSearchSeconds: Double
}
public func embeddingFingerprint(rows: [(path:String,sha256:String)], pipelineVersion: String) -> String {
    let canonical=pipelineVersion+"\n"+rows.sorted{$0.path<$1.path}.map{$0.path+":"+$0.sha256}.joined(separator:"\n")+"\n"
    return SHA256.hash(data:Data(canonical.utf8)).map{String(format:"%02x",$0)}.joined()
}
func loadOfflineModels(_ root: URL) throws -> OfflineDiarizerModels {
    func model(_ name: String, cpu: Bool = false) throws -> MLModel {
        let c=MLModelConfiguration();c.computeUnits=cpu ? .cpuOnly : .all
        return try MLModel(contentsOf:root.appending(path:name+".mlmodelc"),configuration:c)
    }
    let raw=try JSONSerialization.jsonObject(with:Data(contentsOf:root.appending(path:"plda-parameters.json")))
    guard let json=raw as? [String:Any],let tensors=json["tensors"] as? [String:Any],let psi=tensors["psi"] as? [String:Any],
          let base64=psi["data_base64"] as? String,let data=Data(base64Encoded:base64),!data.isEmpty,data.count%4==0 else {throw SpeechError.loadFailed("diarizer-parameters")}
    let values=data.withUnsafeBytes { b in stride(from:0,to:b.count,by:4).map {
        Double(Float(bitPattern:UInt32(littleEndian:b.loadUnaligned(fromByteOffset:$0,as:UInt32.self))))
    }}
    guard values.allSatisfy(\.isFinite) else {throw SpeechError.loadFailed("diarizer-parameters")}
    return try OfflineDiarizerModels(segmentationModel:model("Segmentation"),fbankModel:model("FBank",cpu:true),
        embeddingModel:model("Embedding"),pldaRhoModel:model("PldaRho"),pldaPsi:values,compilationDuration:0)
}
/// A single invocation owns its manager. The residency coordinator admits at most one such invocation.
/// The caller verifies both complete sets first and passes a reader of a closed, reconciled WAV.
@concurrent public func diarizeWithFluid(total:Int,read:@Sendable(Int,Int)throws->[Float],
    offlineDirectory:URL,set:String,parameters p:DiarizationParameters,
    progress:@Sendable(Int,Int) async->Void) async throws -> [VoiceTurn] {
    let plan=ChunkPlan(maxSamples:samples(p.partSeconds),quietWindow:samples(p.quietWindowSeconds),search:samples(p.cutSearchSeconds))
    let chunks=try planChunks(total:total,plan:plan,read:read)
    if chunks.allSatisfy(\.silent) {return []}
    ParakeetEngine.silenceFluidAudio()
    let models:OfflineDiarizerModels
    do {models=try loadOfflineModels(offlineDirectory)} catch {throw ModelAvailabilityError.loadFailed(set)}
    var config=OfflineDiarizerConfig.default
    config.segmentation.stepRatio=p.segmentationStepRatio
    config.segmentation.batchSize=p.segmentationBatch;config.embedding.batchSize=p.embeddingBatch
    config.clustering.threshold=p.clusteringThreshold;config.clustering.warmStartFa=p.warmStartFa;config.clustering.warmStartFb=p.warmStartFb
    config.embedding.minSegmentDurationSeconds=p.embeddingMinimum
    config.postProcessing.exclusiveSegments=false;config.zeroVoteReembed.enabled=p.reembedZeroVotes
    let manager=OfflineDiarizerManager(config:config);manager.initialize(models:models)
    var parts:[[VoiceTurn]]=[]
    for chunk in chunks {
        try Task.checkCancellation()
        guard !chunk.silent,seconds(chunk.count)>=p.minSeconds else {await progress(chunk.offset+chunk.count,total);continue}
        let audio=try read(chunk.offset,chunk.count)
        guard audio.count==chunk.count else {throw SpeechError.loadFailed("audio-unreadable")}
        guard let result=try await optionalSpeechPart({try await manager.process(audio:audio)}) else {await progress(chunk.offset+chunk.count,total);continue}
        var turns:[VoiceTurn]=[]
        for segment in result.segments {
            let start=max(0,Double(segment.startTimeSeconds)),end=min(seconds(chunk.count),Double(segment.endTimeSeconds))
            guard start.isFinite,end.isFinite,end>start else {continue}
            var turn=VoiceTurn(speaker:segment.speakerId,start:start,end:end)
            if let span=printSpan(turn,minimum:p.minPrintSeconds,maximum:p.printMaxSeconds) {
                let lo=max(0,samples(span.lowerBound)),hi=min(audio.count,samples(span.upperBound))
                guard hi>lo else {throw SpeechError.loadFailed("diarize-failed")}
                let vector=try await manager.embedSpans(audioSource:ArrayAudioSampleSource(samples:audio),spans:[span])[0]
                turn.print=try checkedEmbedding(vector,dimensions:256) // Nonfinite/zero prints are absent; the turn survives for temporal fallback.
            }
            turn.start+=seconds(chunk.offset);turn.end+=seconds(chunk.offset);turns.append(turn)
        }
        parts.append(mergingFragments(turns,parameters:.init(longest:p.fragmentLongestSeconds,total:p.fragmentTotalSeconds,share:p.fragmentShare)))
        await progress(chunk.offset+chunk.count,total)
    }
    return linkingParts(parts,similarity:p.linkSimilarity)
}

public protocol DiarizationEngine:Sendable {
    func diarize(total:Int,read:@Sendable(Int,Int)throws->[Float],progress:@Sendable(Int,Int)async->Void) async throws->[VoiceTurn]
}
public struct FluidDiarizationEngine:DiarizationEngine {
    public let modelsDir:URL,manifest:ModelManifest,set:String,parameters:DiarizationParameters
    public init(modelsDir:URL,manifest:ModelManifest,set:String,parameters:DiarizationParameters) {
        self.modelsDir=modelsDir;self.manifest=manifest;self.set=set;self.parameters=parameters
    }
    @concurrent public func prepare() async throws {
        let directory:URL
        do {directory=try setDir(modelsDir,set:set,manifest:manifest)} catch {throw ModelAvailabilityError.unavailable(set)}
        do {_ = try loadOfflineModels(directory)} catch {throw ModelAvailabilityError.loadFailed(set)}
    }
    public func diarize(total:Int,read:@Sendable(Int,Int)throws->[Float],progress:@Sendable(Int,Int)async->Void) async throws->[VoiceTurn] {
        let directory:URL
        do {directory=try setDir(modelsDir,set:set,manifest:manifest)}
        catch {throw ModelAvailabilityError.unavailable(set)}
        return try await diarizeWithFluid(total:total,read:read,offlineDirectory:directory,set:set,parameters:parameters,progress:progress)
    }
}
public func optionalSpeechPart<T:Sendable>(_ operation:()async throws->T) async throws->T? {
    do {return try await operation()} catch OfflineDiarizationError.noSpeechDetected {return nil}
}
public func checkedEmbedding(_ vector:[Float],dimensions:Int) throws->[Float]? {
    guard vector.count==dimensions else {throw SpeechError.loadFailed("diarize-failed")}
    return printOf(vector)
}
```

- [ ] **2. Record the completed sweep and decision.** The 33 configurations, raw/merged scores on all three references, held-out annotations, composite links and real boundary output above are required artifacts. The chosen short-meeting configuration still fails the boundary count, so proceed to Task 4B without another owner-approval round. Do not set accepted=true or reuse the eligible FluidAudio exception for beta weights.

- [ ] **3. Land diagnostic docs with the diagnostic code.** Document current measurements and rejection, attribution/license for any distributed diagnostic models, and hardware rows. This does not publish an accepted speaker feature.

```bash
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaKit docs NOTICE.md
git commit -m 'Record the bounded Mac diarizer qualification'
```

## Task 4B [Mac] + [Owner]: Build and qualify sherpa pyannote plus CAM++

**Files:** create `shared/config/sherpa-diarizer-mac.json`, `shared/config/transcription-mac.json`, `apps/mac/scripts/build-sherpa-diarizer.py`, generated `DeliaKit/Frameworks/SherpaDiarizationC.xcframework`, `DeliaSpeech/SherpaDiarization.swift`, adapter tests; append the two Windows model rows to `models-mac.json`; update Package.swift, the existing manifest assertion in SpeechTests.swift, configuration/dependency/model/voice/recording/Mac/build/hardware docs and NOTICE. The framework/build receipt are generated outputs, ignored by git. **Consumes:** the common reader/VoiceTurn interface and shared admission. **Produces:** a separately linked Mac diarizer. This task is unconditional for this revision and independent of the Ultra-only ASR checkpoint in Task 9.

**Exact release:** sherpa-onnx **1.13.8**, published **2026-09-10**, eligible **2026-09-24**, newest stable release at least 14 days old on 2026-11-05. The static arm64 no-TTS archive and matching C header are checked by byte count/SHA-256 below. Never use the moving xcframework tag or 2.0.1 before 2026-11-10. ONNX Runtime and other constituent archives come from this same pinned release, not unrelated locally installed libraries. Re-check release eligibility if implementation occurs later, update exact pins and rerun tests together.

- [ ] **1. Create the shared configuration, then fail missing models/dimension/overlap tests.** Create the complete JSON below before adding or running the hardware adapter smoke test, which reads its `diarization` object. It includes the later runner/live/measurement settings so later tasks consume the same file. Missing model is typed unavailable; failed initialization is typed load-failed. The hardware test is a smoke test, not quality acceptance. Ordinary execution must skip it. Retain absence/finite-print tests and all R1–R6 shared fixtures.

`shared/config/transcription-mac.json` (complete new file, Task 4B):

```json
{
  "variant": "ultra",
  "diarizerSet": "diarizer-pyannote3-campplus",
  "fingerprint": "dd9fe6d2329d8c40bbef328c8df1273bc844af207fa61e4eabb556331c9051f3",
  "activityReason": "Transcribing a recording",
  "threads": 4,
  "clusterDistance": 0.9,
  "live": {
    "intervalMs": 250,
    "pauseSeconds": 0.4,
    "minimumProgressSeconds": 0.25,
    "cutSearchSeconds": 0.25,
    "cutWindowSeconds": 0.1,
    "quietPeak": 0.01,
    "minimumInputSeconds": 0.3,
    "keepSeconds": 30,
    "maximumSeconds": 6,
    "blankRecoverySeconds": 0.3,
    "maximumLatencySeconds": 6,
    "minimumWindowSeconds": 4
  },
  "diarization": {
    "partSeconds": 1800,
    "minSeconds": 2,
    "minPrintSeconds": 1.5,
    "printMaxSeconds": 10,
    "fragmentLongestSeconds": 3,
    "fragmentTotalSeconds": 20,
    "fragmentShare": 0.1,
    "linkSimilarity": 0.5,
    "segmentationBatch": 8,
    "embeddingBatch": 8,
    "clusteringThreshold": 0.15,
    "warmStartFa": 0.12,
    "warmStartFb": 0.3,
    "embeddingMinimum": 0.4,
    "segmentationStepRatio": 0.1,
    "reembedZeroVotes": false,
    "quietWindowSeconds": 0.1,
    "cutSearchSeconds": 8
  },
  "retentionBytes": 2147483648,
  "diarizerAccepted": false,
  "measurement": {
    "captureSeconds": 3600,
    "scaleSeconds": 7200,
    "copyBytes": 65536
  }
}
```

Document this file's keys and the adapter smoke-test reader in `docs/architecture/configuration.md` in this same commit; identify the runner/live/measurement fields as currently unused. In `docs/development/hardware-tests.md`, list this checked-in config alongside the local models as a prerequisite for the smoke test. Keep `diarizerAccepted:false` until the qualification gates pass; creating the config or passing the smoke test does not establish acceptance.

`SherpaAdapterTests.swift` (complete file):

```swift
import Foundation
import Testing
import DeliaCore
import DeliaAudio
@testable import DeliaSpeech
// spec: recording R33 voice-prints R1 R6; hardware: explicitly opt in, no audio playback.
@Test(.enabled(if:ProcessInfo.processInfo.environment["DELIA_HW_TESTS"]=="1"))
func sherpaAdapterReadsBothReferencesWithLocalWindowsModels() async throws {
    let root=(0..<7).reduce(URL(filePath:#filePath)) {p,_ in p.deletingLastPathComponent()}
    let raw=try Data(contentsOf:root.appending(path:"shared/config/transcription-mac.json"))
    let json=try JSONSerialization.jsonObject(with:raw) as! [String:Any]
    let parameters=try JSONDecoder().decode(DiarizationParameters.self,from:JSONSerialization.data(withJSONObject:json["diarization"]!))
    let manifest=try ModelManifest(json:Data(contentsOf:root.appending(path:"shared/config/models-mac.json")))
    let modelPath=try #require(ProcessInfo.processInfo.environment["DELIA_MODELS_DIR"])
    let engine=SherpaDiarizationEngine(modelsDir:URL(filePath:modelPath),manifest:manifest,set:"diarizer-pyannote3-campplus",parameters:parameters,threads:4,clusterDistance:0.9)
    try await engine.prepare()
    var rows:[[String:Any]]=[]
    for name in ["two-voices","ami-es2004a"] {
        let file=root.appending(path:"shared/fixtures/speech/"+name+".wav"),total=try wavSampleCount(file)
        let turns=try await engine.diarize(total:total,read:{try readWav(file,offset:$0,count:$1)},progress:{_,_ in})
        #expect(!turns.isEmpty);#expect(turns.compactMap(\.print).allSatisfy{$0.count==192 && $0.allSatisfy(\.isFinite)})
        rows.append(["fixture":name,"turns":turns.map{["speaker":$0.speaker,"start":$0.start,"end":$0.end,"print":$0.print as Any]}])
    }
    if let path=ProcessInfo.processInfo.environment["DELIA_PROBE_OUTPUT"] {
        try JSONSerialization.data(withJSONObject:rows,options:.sortedKeys).write(to:URL(filePath:path))
    }
}
```

- [ ] **2. Build the separately named XCFramework from the checked release.** Place the following config and script at the named paths. The script refuses an existing output; subsequent builds reuse the generated framework only after checking its receipt hashes. Rebuild explicitly after a pin change. Run it before SwiftPM resolves the binary target, including a fresh checkout's check-all prerequisite.

`shared/config/sherpa-diarizer-mac.json` (complete file):

```json
{
  "version": "1.13.8",
  "published": "2026-09-10",
  "eligible": "2026-09-24",
  "folder": "sherpa-onnx-v1.13.8-osx-arm64-static-no-tts-lib",
  "archive": {
    "name": "sherpa-static.tar.bz2",
    "url": "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.13.8/sherpa-onnx-v1.13.8-osx-arm64-static-no-tts-lib.tar.bz2",
    "size": 19756929,
    "sha256": "3d7f9b8a496694af13d9802c33b8133231e397bdef302f543d19468765e83136"
  },
  "header": {
    "name": "c-api.h",
    "url": "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v1.13.8/sherpa-onnx/c-api/c-api.h",
    "size": 167657,
    "sha256": "2a1b95084be8fd1deb3228fcad2fd3f7f0258b64582f7402281ec174c7b7f4ce"
  },
  "libraries": [
    "libkaldi-decoder-core.a",
    "libkaldi-native-fbank-core.a",
    "libkissfft-float.a",
    "libonnxruntime.a",
    "libsherpa-onnx-c-api.a",
    "libsherpa-onnx-core.a",
    "libsherpa-onnx-cxx-api.a",
    "libsherpa-onnx-fst.a",
    "libsherpa-onnx-fstfar.a",
    "libsherpa-onnx-kaldifst-core.a",
    "libsherpa-onnx-portaudio_static.a",
    "libssentencepiece_core.a"
  ]
}
```

`apps/mac/scripts/build-sherpa-diarizer.py` (complete file):

```python
"""Build a Mac arm64 XCFramework from checked upstream release bytes; no privileged operations."""
from pathlib import Path
import hashlib,json,subprocess,tarfile,tempfile,urllib.request,sys,shutil
root=Path(sys.argv[1]).resolve();config=json.loads((root/'shared/config/sherpa-diarizer-mac.json').read_text())
out=root/'apps/mac/Packages/DeliaKit/Frameworks/SherpaDiarizationC.xcframework'
if out.exists():raise SystemExit('framework-exists: verify or explicitly remove the generated framework before rebuilding')
cache=Path(sys.argv[2]).resolve();cache.mkdir(parents=True,exist_ok=True)
for key in ('archive','header'):
 row=config[key];path=cache/row['name']
 if not path.exists():
  with urllib.request.urlopen(row['url'],timeout=60) as response,path.open('xb') as dest:shutil.copyfileobj(response,dest)
 if path.stat().st_size!=row['size'] or hashlib.sha256(path.read_bytes()).hexdigest()!=row['sha256']:raise SystemExit('artifact-mismatch')
with tempfile.TemporaryDirectory(dir=cache) as temporary:
 work=Path(temporary)
 with tarfile.open(cache/config['archive']['name']) as archive:archive.extractall(work,filter='data')
 libs=sorted((work/config['folder']/'lib').glob('*.a'))
 if {p.name for p in libs}!=set(config['libraries']):raise SystemExit('unexpected-libraries')
 headers=work/'headers';headers.mkdir();shutil.copy2(cache/config['header']['name'],headers/'c-api.h')
 (headers/'module.modulemap').write_text('module SherpaDiarizationC { header "c-api.h" export * }\n')
 library=work/'libSherpaDiarizationC.a'
 subprocess.run(['xcrun','libtool','-static','-o',str(library),*map(str,libs)],check=True)
 out.parent.mkdir(parents=True,exist_ok=True)
 subprocess.run(['xcodebuild','-create-xcframework','-library',str(library),'-headers',str(headers),'-output',str(out)],check=True)
 files={str(p.relative_to(out)):hashlib.sha256(p.read_bytes()).hexdigest() for p in out.rglob('*') if p.is_file()}
 (out.parent/'sherpa-diarizer-build.json').write_text(json.dumps(dict(version=config['version'],files=files),sort_keys=True)+'\n')
```

```bash
python3 apps/mac/scripts/build-sherpa-diarizer.py "$PWD" "$PWD/_prive/sherpa-diarizer-build"
```

Add `.binaryTarget(name:"SherpaDiarizationC",path:"Frameworks/SherpaDiarizationC.xcframework")`. Add that target to DeliaSpeech dependencies and linker settings `.linkedLibrary("c++")`, `.linkedFramework("Accelerate")`, `.linkedFramework("Foundation")`. Preserve the existing speech bench and Parakeet APIs. There is no product Russian transducer in f3cd812; this linkage serves only the selected diarizer.

Append these exact model rows, stopping on any collision; they are copied from Windows, whose manifest remains unchanged:

```json
[
  {
    "name": "diarizer-pyannote3-campplus/segmentation.int8.onnx",
    "url": "https://huggingface.co/csukuangfj/sherpa-onnx-pyannote-segmentation-3-0/resolve/9403a6902bb58e3d5ae8c7e77c3422de279db2e0/model.int8.onnx",
    "sha256": "d582f4b4c6b48205de7e0643c57df0df5615a3c176189be3fc461e9d18827b5d",
    "size": 1540506,
    "license": "MIT",
    "origin": "segmentation-3.0 by pyannote, Copyright (c) 2022 CNRS, https://huggingface.co/pyannote/segmentation-3.0, converted to ONNX and quantized to int8 for sherpa-onnx",
    "allowedRedirectHosts": [
      "huggingface.co",
      "*.hf.co"
    ]
  },
  {
    "name": "diarizer-pyannote3-campplus/embedding.onnx",
    "url": "https://huggingface.co/csukuangfj/speaker-embedding-models/resolve/0743f301363dec56491a490f6d6cbc9d67f9a3bf/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx",
    "sha256": "aa3cfc16963a10586a9393f5035d6d6b57e98d358b347f80c2a30bf4f00ceba2",
    "size": 28281164,
    "license": "Apache-2.0",
    "origin": "CAM++ speech_campplus_sv_zh_en_16k-common_advanced by the 3D-Speaker project of Alibaba, https://www.modelscope.cn/models/iic/speech_campplus_sv_zh_en_16k-common_advanced, converted to ONNX for sherpa-onnx",
    "allowedRedirectHosts": [
      "huggingface.co",
      "*.hf.co"
    ]
  }
]
```

Update `theEngineFilesAreInTheModelManifest` to permit exactly the selected Ultra set and this diarizer set, and separately assert both diarizer leaf names, hashes and sizes. No other extra set is allowed. Regenerate NOTICE from these model licenses. Do not add FluidAudio's beta CAM++ model.

- [ ] **3. Add the adapter below.** CPU provider and thread count come from config, speaker count is unset (`num_clusters=-1`), threshold initially uses Windows' .9. Each part owns and releases its native handles; the outer admission permit spans the complete diarization operation. All-silent parts avoid model construction. Empty segmentation yields an empty part. Per-turn CAM++ extraction uses the Windows artifacts and 192 dimensions, with an independently versioned Mac pipeline fingerprint. Failed inference is not reclassified as silence. Validate paths/hash-complete installation before C API entry; test diagnostics with corrupt assets and keep all library output free of home paths/content before release.

`SherpaDiarization.swift` (complete file):

```swift
import Foundation
import DeliaCore
import SherpaDiarizationC
public struct SherpaDiarizationEngine:DiarizationEngine {
    public let modelsDir:URL,manifest:ModelManifest,set:String,parameters:DiarizationParameters,threads:Int,clusterDistance:Double
    public init(modelsDir:URL,manifest:ModelManifest,set:String,parameters:DiarizationParameters,threads:Int,clusterDistance:Double) {
        self.modelsDir=modelsDir;self.manifest=manifest;self.set=set;self.parameters=parameters;self.threads=threads;self.clusterDistance=clusterDistance
    }
    private func directory() throws->URL {
        do{return try setDir(modelsDir,set:set,manifest:manifest)}catch{throw ModelAvailabilityError.unavailable(set)}
    }
    private func handles(_ body:(OpaquePointer,OpaquePointer)throws->Void) throws {
        let root=try directory()
        try root.appending(path:"segmentation.int8.onnx").path.withCString {seg in
            try root.appending(path:"embedding.onnx").path.withCString {emb in
                try "cpu".withCString {cpu in
                    var c=SherpaOnnxOfflineSpeakerDiarizationConfig()
                    c.segmentation.pyannote.model=seg;c.segmentation.num_threads=Int32(threads);c.segmentation.provider=cpu
                    c.embedding.model=emb;c.embedding.num_threads=Int32(threads);c.embedding.provider=cpu
                    c.clustering.num_clusters = -1;c.clustering.threshold=Float(clusterDistance)
                    c.min_duration_on=0;c.min_duration_off=0
                    guard let d=SherpaOnnxCreateOfflineSpeakerDiarization(&c) else{throw ModelAvailabilityError.loadFailed(set)}
                    defer{SherpaOnnxDestroyOfflineSpeakerDiarization(d)}
                    guard let e=SherpaOnnxCreateSpeakerEmbeddingExtractor(&c.embedding) else{throw ModelAvailabilityError.loadFailed(set)}
                    defer{SherpaOnnxDestroySpeakerEmbeddingExtractor(e)}
                    guard SherpaOnnxSpeakerEmbeddingExtractorDim(e)==192,SherpaOnnxOfflineSpeakerDiarizationGetSampleRate(d)==sampleRate else{throw ModelAvailabilityError.loadFailed(set)}
                    try body(d,e)
                }
            }
        }
    }
    @concurrent public func prepare() async throws {try handles{_,_ in}}
    @concurrent private func part(_ audio:[Float]) async throws->[VoiceTurn] {
        var turns:[VoiceTurn]=[]
        try handles {d,e in
            let result=audio.withUnsafeBufferPointer{SherpaOnnxOfflineSpeakerDiarizationProcess(d,$0.baseAddress,Int32($0.count))}
            guard let result else{throw SpeechError.loadFailed("diarize-failed")}
            defer{SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result)}
            let count=Int(SherpaOnnxOfflineSpeakerDiarizationResultGetNumSegments(result))
            guard count>=0 else{throw SpeechError.loadFailed("diarize-failed")};if count==0{return}
            guard let segments=SherpaOnnxOfflineSpeakerDiarizationResultSortByStartTime(result) else{throw SpeechError.loadFailed("diarize-failed")}
            defer{SherpaOnnxOfflineSpeakerDiarizationDestroySegment(segments)}
            for i in 0..<count {
                let segment=segments[i]
                var turn=VoiceTurn(speaker:String(segment.speaker),start:Double(segment.start),end:Double(segment.end))
                guard turn.start.isFinite,turn.end.isFinite,turn.start>=0,turn.end>turn.start,turn.end<=seconds(audio.count) else{throw SpeechError.loadFailed("diarize-failed")}
                if let span=printSpan(turn,minimum:parameters.minPrintSeconds,maximum:parameters.printMaxSeconds) {
                    guard let stream=SherpaOnnxSpeakerEmbeddingExtractorCreateStream(e) else{throw SpeechError.loadFailed("diarize-failed")}
                    defer{SherpaOnnxDestroyOnlineStream(stream)}
                    let lo=samples(span.lowerBound),hi=min(audio.count,samples(span.upperBound))
                    audio.withUnsafeBufferPointer{SherpaOnnxOnlineStreamAcceptWaveform(stream,Int32(sampleRate),$0.baseAddress!.advanced(by:lo),Int32(hi-lo))}
                    SherpaOnnxOnlineStreamInputFinished(stream)
                    if SherpaOnnxSpeakerEmbeddingExtractorIsReady(e,stream)==1 {
                        guard let vector=SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(e,stream) else{throw SpeechError.loadFailed("diarize-failed")}
                        defer{SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(vector)}
                        turn.print=try checkedEmbedding(Array(UnsafeBufferPointer(start:vector,count:192)),dimensions:192)
                    }
                }
                turns.append(turn)
            }
        }
        return turns
    }
    public func diarize(total:Int,read:@Sendable(Int,Int)throws->[Float],progress:@Sendable(Int,Int)async->Void) async throws->[VoiceTurn] {
        let p=parameters,plan=ChunkPlan(maxSamples:samples(p.partSeconds),quietWindow:samples(p.quietWindowSeconds),search:samples(p.cutSearchSeconds))
        let chunks=try planChunks(total:total,plan:plan,read:read)
        var parts:[[VoiceTurn]]=[]
        for chunk in chunks {
            try Task.checkCancellation()
            if !chunk.silent,seconds(chunk.count)>=p.minSeconds {
                let audio=try read(chunk.offset,chunk.count);guard audio.count==chunk.count else{throw SpeechError.loadFailed("audio-unreadable")}
                var turns=try await part(audio)
                for i in turns.indices{turns[i].start+=seconds(chunk.offset);turns[i].end+=seconds(chunk.offset)}
                parts.append(mergingFragments(turns,parameters:.init(longest:p.fragmentLongestSeconds,total:p.fragmentTotalSeconds,share:p.fragmentShare)))
            }
            await progress(chunk.offset+chunk.count,total)
        }
        return linkingParts(parts,similarity:p.linkSimilarity)
    }
}
```

Keep `SpeechTests.swift` and extend only its manifest whitelist to admit the two selected diarizer rows; the discarded ASR variants stay forbidden:

```diff
--- a/apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift
+++ b/apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift
@@ -95,7 +95,8 @@
     struct Row: Decodable { let name: String }
     let rows = try JSONDecoder().decode([Row].self, from: Data(contentsOf: checkout.appending(path: "shared/config/models-mac.json")))
     #expect(!rows.isEmpty)
-    #expect(rows.allSatisfy { $0.name.hasPrefix(retained.set + "/") }, "the discarded variant has no manifest rows")
+    #expect(rows.allSatisfy { $0.name.hasPrefix(retained.set + "/") || $0.name.hasPrefix("diarizer-pyannote3-campplus/") }, "only the retained ASR and selected diarizer have manifest rows")
+    #expect(manifest.files(of: "diarizer-pyannote3-campplus").count == 2)
     for (version, variant) in config.engines.mac.parakeetVariants {
         let parakeet = manifest.files(of: variant.set).map(\.path)
         #expect(parakeet.count == (version == "v3" ? 21 : 18), "\(version) has \(parakeet.count) rows")
```

- [ ] **4. Run the same acceptance gates.** two-voices: exactly 2 / ≥90%; ES2004a and held-out four-person meeting: 4–5 / ≥80% single-speaker one-to-one 10 ms attribution. Score raw and merged, missed/false speech, mixed persons, overlap recall/false overlap separately. Fake overlapping turns must remain untrimmed. Calibrate links on the 60 s public composite: ≥85% English attribution, each English reader one person, no Russian reader joined to it. Freeze threshold/fingerprint before the separate real ≤1800 s boundary check; require its four-person 4–5 count and ≥80% attribution too. Use the same memory/swap/exclusive-residency gates and explicitly qualify 8 GB before approving that platform. Do not copy Windows' historical 96% as a Mac result. A failing gate leaves `diarizerAccepted:false` and blocks system acceptance; it does not trigger further FluidAudio searches or model-absent treatment.

```bash
DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter sherpaAdapterReadsBothReferencesWithLocalWindowsModels
python3 tools/delia.py notice
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaKit apps/mac/scripts shared/config/sherpa-diarizer-mac.json shared/config/transcription-mac.json shared/config/models-mac.json docs NOTICE.md .gitignore
git commit -m 'Add the Mac sherpa diarizer'
```

Expected: ordinary tests and static linkage pass; actual hardware gates determine acceptance. Add each measured gate and owner memory run to the hardware table. Current docs describe the selected backend and measured limitations with this implementation; only a subsequent passing result commit changes its accepted status.

## Task 5 [Mac]: Atomic run admission, language and recovery

**Files:** extend `DeliaCore/CaptureTypes.swift`, `DeliaStore/NoteCodec.swift` and `NoteStore.swift`; extend the existing `DeliaKit/Tests/DeliaStoreTests/NoteTests.swift` and `StoreTests.swift`, and create `DequeueTests.swift`; add `shared/fixtures/mac-note-v2/`, pending entry, note/recording/storage docs. Swift paths are relative to `apps/mac/Packages/` and their existing Sources/Tests directories.

**Interfaces — Consumes:** capture's header/body, durable `recorded` set, exact `stopSamples`, `recordedSampleCount`, `recover(length:reconcile:)`, atomic `update`. **Produces:** schema 2; compare-and-save `RunToken`, `RunPurpose`, `setLanguage`, `beginRun`, `runIsCurrent`, `finishRun`, `failRun`, `replaceLive`. All header/body mutations remain serialized by NoteStore.

**Rules restated:** R22 reconciles all recorded WAVs to the persisted Stop cutoff before queueing processing notes; an interrupted recording without a cutoff uses capture's recovered longest timeline and silence-pads shorter participating WAVs. A missing participating file fails recovery, never fabricates a lost source. R9 Retry runs the complete audio again. R32 accepts re-transcription only for ready notes with a complete valid retained set and installed/loadable engine; recheck at dequeue. R29 persists the language and revision before publishing it, invalidating live work or selecting an engine. R5/R31 save ready first, sweep separately, protect processing/failed/pending audio. R35 successful final save replaces lines and speakers as a unit, keeping My notes/title/warnings. Stale generation/revision/sequence events do nothing. No body reads while listing headers.

- [ ] **1. Add failing store tests.** Use isolated `DataDir.at` roots and capture's test WAV writer; never use the real data folder. Add `languageSaveFailsBeforeUse`, `missingRecordedSourcePreservesTranscript`, `missingSourceAtDequeueCannotPublish`, `staleRunCannotSave`, `liveAfterStopCannotAppend`, `finalPreservesConcurrentMyNotes`, `schemaTwoReadsOneAndRejectsFuture`, `recoverUsesEveryRecordedSource`, `saveFailureDoesNotSweep`, `partialLeftoversStillCountTowardBudget`. Inject an atomic writer that fails exactly once after the old bytes have been saved; assert old bytes and the controller's language are unchanged. For a ready note, removing system.wav while mic.wav remains must leave the old ready transcript untouched on re-transcription rejection. Use `recorded: [.microphone,.system]` with silent `received:false` to pin participation.

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter 'dequeueAudioLoss|languageSaveFailsBeforeUse|missingRecordedSourcePreservesTranscript'
```

Expected red: new store methods absent. Add future-version and malformed-header tests before changing schema validation.

- [ ] **2. Extend the header without breaking v1 decode.** Add optional fields (not default-valued nonoptional Codable fields): `languageRevision: Int?`, `runGeneration: String?`, `runSequence: Int?`, `liveSequence: Int?`, `detectedLanguage: DetectedLanguage?`. New headers use schemaVersion 2. Decode 1 and 2, reject >2 as `NoteFileError.newer` **before quarantine**, and reject v1 carrying v2-only fields. Validate nonnegative revisions/sequences and bounded generation strings; default a missing revision/sequence to zero only in runtime comparisons. Keep JSONGuard's duplicate/type/unknown-key checks and header limit. v1 is upgraded on the next successful write, not on read/list; Windows readers are irrelevant.

Change `NoteStore.save` to normalize a local copy's schemaVersion to 2 before encoding; `update` normalizes its own copy to 2 before calling save and returning it. Add `private let atomicWrite: @Sendable(Data,URL)throws->Void`; extend the initializer with `atomicWrite: @escaping @Sendable(Data,URL)throws->Void = { try writeAtomic($0,to:$1) }`, assign it, and call `try atomicWrite(bytes, destination)` in save. The additional `removeRetainedFile` closure injects unlink failures for retention tests only; both default closures keep the existing production operations, including exclusive no-follow atomic replacement. A failure never mutates the caller/controller's cached state.

- [ ] **3. Append these methods to NoteStore.swift.** Keeping the extension in that file deliberately permits its existing private header reader. `beginRun` contains no suspension between validation and save; engine readiness is checked immediately before it by the coordinator.

```swift
// Append to NoteStore.swift so the actor's private header reader is available.
public struct RunToken: Sendable, Equatable {
    public let id: String, generation: String
    public let languageRevision: Int
    public init(id:String,generation:String,languageRevision:Int) {self.id=id;self.generation=generation;self.languageRevision=languageRevision}
}
public enum RunPurpose: Sendable {case stopped, retry, retranscribe(MeetingLanguage)}
public enum RunStoreError: Error {case stale, unavailable, invalidState, revisionOverflow}
public struct RunExpectation: Sendable {
    public let revision:Int, generation:String?
    public init(_ header:NoteHeader) {revision=header.languageRevision ?? 0;generation=header.runGeneration}
}
public struct RetentionUpdate: Sendable {
    public let availability:[AudioAvailability], failures:[RetentionFailure]
    public init(availability:[AudioAvailability]=[],failures:[RetentionFailure]=[]) {
        self.availability=availability;self.failures=failures
    }
}
public struct AudioAvailability:Sendable,Equatable {
    public let id:String,audioKept:Bool
    public init(id:String,audioKept:Bool){self.id=id;self.audioKept=audioKept}
}
extension NoteStore {
    public func recordProgress(_ token:RunToken,sequence:Int) throws->Bool {
        guard try runIsCurrent(token) else {return false}
        let current=try load(token.id)
        guard sequence>(current.header.runSequence ?? 0) else {return false}
        _=try update(token.id){$0.header.runSequence=sequence};return true
    }
    public func availability(after result: RetentionResult) throws -> [AudioAvailability] {
        try result.changed.map { id in
            let note = try load(id)
            return AudioAvailability(id:id,audioKept:try audioKept(note.header))
        }
    }
    public func sweepAvailability(budget:Int64) throws -> RetentionUpdate {
        let result = try sweep(budget:budget)
        return RetentionUpdate(availability:try availability(after:result),failures:result.failures)
    }
    public func setLanguage(_ id:String,expectedRevision:Int,to language:MeetingLanguage) throws -> StoredNote {
        try update(id) { note in
            guard (note.header.languageRevision ?? 0)==expectedRevision else {throw RunStoreError.stale}
            guard note.header.status == .recording || note.header.status == .failed else {throw RunStoreError.invalidState}
            guard expectedRevision>=0,expectedRevision<Int.max else {throw RunStoreError.revisionOverflow}
            note.header.schemaVersion=2
            note.header.language=language;note.header.languageRevision=expectedRevision+1
            note.header.detectedLanguage=nil
        }
    }
    public func beginRun(_ id:String,generation:String,purpose:RunPurpose,
        length:@Sendable(URL)throws->Int,expected:RunExpectation?=nil) throws -> (RunToken,StoredNote) {
        var note=try load(id)
        if let expected {
            guard (note.header.languageRevision ?? 0)==expected.revision,
                  note.header.runGeneration==expected.generation else {throw RunStoreError.stale}
        }
        switch purpose {
        case .stopped:guard note.header.status == .processing, note.header.endMs != nil else {throw RunStoreError.invalidState}
        case .retry:guard note.header.status == .failed else {throw RunStoreError.invalidState}
        case .retranscribe:guard note.header.status == .ready else {throw RunStoreError.invalidState}
        }
        // Validation and the failure save are one actor turn. Never persist an old snapshot after an await.
        var audioFailure:String?
        if !(try audioKept(note.header)) {audioFailure="audio-missing"}
        else if let samples=note.header.stopSamples {
            let directory=try folder(id)
            do {
                for source in note.header.recorded {
                    if try length(directory.appending(path:source.file)) != samples {audioFailure="audio-unreadable";break}
                }
            } catch {audioFailure="audio-unreadable"}
        } else {audioFailure="audio-unreadable"}
        if let audioFailure {
            // Acceptance of a ready re-transcription remains nonmutating on failure.
            if case .stopped=purpose {
                note.header.status = .failed;note.body.error=NoteFailure(code:audioFailure)
                try save(note) // Outside WAV catches: propagate a save failure unchanged.
            }
            throw RunStoreError.unavailable
        }
        if case .retranscribe(let language)=purpose {
            let revision=note.header.languageRevision ?? 0
            guard revision>=0,revision<Int.max else {throw RunStoreError.revisionOverflow}
            note.header.language=language;note.header.languageRevision=revision+1
        }
        note.header.schemaVersion=2
        note.header.status = .processing;note.header.runGeneration=generation;note.header.runSequence=0
        note.body.error=nil
        try save(note)
        return (RunToken(id:id,generation:generation,languageRevision:note.header.languageRevision ?? 0),note)
    }
    public func runIsCurrent(_ token:RunToken) throws -> Bool {
        let h=try readHeader(folder(token.id))
        return h.status == .processing && h.runGeneration==token.generation && (h.languageRevision ?? 0)==token.languageRevision
    }
    public func finishRun(_ token:RunToken,transcript:BuiltTranscript,detected:DetectedLanguage) throws -> StoredNote {
        guard try runIsCurrent(token) else {throw RunStoreError.stale}
        return try update(token.id) { note in
            note.header.schemaVersion=2
            note.header.status = .ready;note.header.detectedLanguage=detected
            note.body.lines=transcript.lines;note.body.speakers=transcript.speakers;note.body.error=nil
            // Load/change/save sees current myNotes, title, warnings and source participation. Never copy an old snapshot over them.
        }
    }
    public func failRun(_ token:RunToken,code:String) throws -> StoredNote? {
        guard try runIsCurrent(token) else {return nil}
        return try update(token.id) { $0.header.status = .failed;$0.body.error=NoteFailure(code:code) }
    }
    public func replaceLive(_ id:String,captureGeneration:String,languageRevision:Int,sequence:Int,
        source:CaptureSource,lines:[NoteLine],speakers:[NoteSpeaker]) throws->StoredNote? {
        var note=try load(id)
        guard note.header.status == .recording,note.header.endMs==nil,
              note.header.captureGeneration==captureGeneration,(note.header.languageRevision ?? 0)==languageRevision,
              sequence>(note.header.liveSequence ?? 0) else {return nil}
        let prefix="live-"+source.rawValue+"-"
        guard Set(lines.map(\.id)).count==lines.count,lines.allSatisfy({$0.id.hasPrefix(prefix)}) else {throw RunStoreError.invalidState}
        note.header.schemaVersion=2;note.header.liveSequence=sequence;note.body.speakers=speakers
        note.body.lines.removeAll{$0.id.hasPrefix(prefix)}
        note.body.lines=(note.body.lines+lines).sorted{($0.startMs,$0.id)<($1.startMs,$1.id)}
        try save(note);return note
    }
}
```

`apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/DequeueTests.swift` (Task 5):

```swift
import Foundation
import Testing
import DeliaCore
import DeliaStore
// spec: recording R6 R9 R12 R22 R32
@Test func dequeueAudioLossIsDurableAndStaleRequestsCannotFailANewerRun() async throws {
    for unreadable in [false,true] {
        let root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:root)}
        let store=try NoteStore(dir:DataDir.at(root),headerLimit:65536)
        var note=try await store.create(startMs:1,title:"kept",startLocal:"")
        note.header.status = .processing;note.header.recorded=CaptureSource.allCases
        note.header.endMs=2;note.header.stopSamples=1;note.header.runGeneration="current";note.header.languageRevision=2
        note.body.myNotes="kept";note.body.speakers=[NoteSpeaker(id:"me",name:"Me",color:0,isMe:true)]
        note.body.lines=[NoteLine(id:"old",speaker:"me",startMs:0,endMs:1,text:"kept")]
        try await store.save(note)
        let folder=try store.folder(note.header.id),remaining=folder.appending(path:CaptureSource.microphone.file)
        try Data(repeating:0,count:46).write(to:remaining)
        if unreadable {try Data(repeating:0,count:46).write(to:folder.appending(path:CaptureSource.system.file))}
        var stale=note.header;stale.runGeneration="old"
        do {_=try await store.beginRun(note.header.id,generation:"next",purpose:.stopped,length:{_ in 0},expected:RunExpectation(stale));Issue.record("stale accepted")}
        catch RunStoreError.stale {}
        #expect(try await store.load(note.header.id)==note)
        do {_=try await store.beginRun(note.header.id,generation:"next",purpose:.stopped,length:{_ in 0},expected:RunExpectation(note.header));Issue.record("bad audio accepted")}
        catch RunStoreError.unavailable {}
        let saved=try await store.load(note.header.id)
        #expect(saved.header.status == .failed);#expect(saved.body.error?.code == (unreadable ? "audio-unreadable":"audio-missing"))
        #expect(saved.body.lines==note.body.lines);#expect(saved.body.speakers==note.body.speakers);#expect(saved.body.myNotes==note.body.myNotes)
        #expect(try Data(contentsOf:remaining)==Data(repeating:0,count:46))
    }
}
```

Keep the existing newer-schema regression, changing its future-version fixture from 2 to 3 when schema 2 lands; retain its fractional/unknown-body preservation assertions. Keep the v1 fixtures byte-identical and replay them explicitly as schema 1. Add v2 fixtures separately.

- [ ] **4. Wire acceptance and crash recovery.** `RecordingController.launch` retains capture's `recover(length: recordedSampleCount, reconcile: reconcileRecordedWav)` and sweep order, then sends each returned ResumeCandidate to the transcription queue exactly once. Its Stop path takes the cutoff, synchronously stops accepting live updates, retains the existing capture close/finalization checks, saves `.processing` only for complete audio, then queues; it never waits for model readiness. Pending status is derived from processing + unavailable engine, not an invented fifth persisted status.

For Retry/re-transcription, first check readiness and `audioKept` for presentation; on the click, call `beginRun` with `.retry`/`.retranscribe(language)` and `recordedSampleCount`. This persists the chosen override and `.processing` before enqueueing. On success queue `(id, languageRevision, engineSet)`; the run worker loads the current header again, rejects a different revision, and calls NoteRunner with `.stopped` because admission already saved processing. A second beginRun replaces only the run generation, never the selected language. Failure at acceptance leaves a ready note unchanged; failure after accepted work began preserves its old text, marks failed and keeps WAVs. A no-longer-current request is dropped without marking the new run failed.

For language changes while recording, await `store.setLanguage(id,expectedRevision:to:)`, then replace the controller's cached note, cancel the old live generation and restart from its per-source checkpoint using the new saved revision. On write failure expose a catalog error and keep the old language/live path. This applies even when both choices use Parakeet. After Stop use the re-transcription route; never mutate language in memory first.

The runner uses `finishRun` then `sweepAvailability` (which carries both `.changed`-derived availability and all `.failures`), never capture's combined `saveReadyThenSweep` catch. Keep that method for other callers. Tests inject sweep failures, partial source deletion and a large failed note; only ready leftovers count toward and are eligible for the existing budget. Current docs describe these transactions, schema 2 and Mac-only Auto label; no references to implementation steps.

- [ ] **Verify and commit.** Regenerate the docs index, run both full gates, then stage only this task's paths. Expected: both commands exit 0; the commit succeeds with no trailer. A failed gate stops the commit.

```bash
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaCore apps/mac/Packages/DeliaKit/Sources/DeliaStore apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests shared/fixtures docs/specs/note.md docs/specs/recording.md docs/architecture/storage.md docs/README.md
git commit -m 'Persist Mac transcription runs atomically'
```

### Complete schema and store files for Task 5

`DeliaCore/CaptureTypes.swift`: add optional v2 fields; keep every capture type and rule (patch against f3cd812):

```diff
--- a/apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift
+++ b/apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift
@@ -22,7 +22,12 @@
 public enum NoteStatus: String, Codable, Sendable { case recording, processing, ready, failed }
 public enum MeetingLanguage: String, Codable, Sendable { case auto, ru }
 public struct NoteHeader: Codable, Sendable, Equatable, Identifiable {
-    public var schemaVersion = 1
+    public var schemaVersion = 2
+    public var languageRevision:Int?
+    public var runGeneration:String?
+    public var runSequence:Int?
+    public var liveSequence:Int?
+    public var detectedLanguage:DetectedLanguage?
     public var id: String
     public var title: String
     public var startMs: Int64
```

`DeliaStore/NoteCodec.swift`: extend version validation in place; keep the complete-note validator and JSONGuard (patch):

```diff
--- a/apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteCodec.swift
+++ b/apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteCodec.swift
@@ -43,14 +43,19 @@
     }
     private static func checkVersion(_ data: Data) throws {
         if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
-           let header = root["header"] as? [String: Any], let version = header["schemaVersion"] as? Int, version > 1 {
+           let header = root["header"] as? [String: Any], let version = header["schemaVersion"] as? Int, version > 2 {
             throw NoteFileError.newer
         }
     }
     public static func validate(_ n: StoredNote) throws {
         let h = n.header
-        if h.schemaVersion > 1 { throw NoteFileError.newer }
-        guard h.schemaVersion == 1, validID(h.id), h.startMs >= 0,
+        if h.schemaVersion > 2 { throw NoteFileError.newer }
+        let v2Empty=h.languageRevision==nil && h.runGeneration==nil && h.runSequence==nil && h.liveSequence==nil && h.detectedLanguage==nil
+        guard h.schemaVersion != 1 || v2Empty else {throw NoteFileError.invalid}
+        guard [h.languageRevision,h.runSequence,h.liveSequence].allSatisfy({$0.map{$0>=0} ?? true}),
+              h.runGeneration.map({(1...64).contains($0.utf8.count) && $0.utf8.allSatisfy{(48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0==45}}) ?? true
+        else {throw NoteFileError.invalid}
+        guard (1...2).contains(h.schemaVersion), validID(h.id), h.startMs >= 0,
               h.endMs.map({ $0 >= h.startMs }) ?? true,
               h.stopSamples.map({ $0 >= 0 }) ?? true,
               h.captureSequence.map({ $0 >= 0 }) ?? true,
```

`DeliaStore/NoteStore.swift`: apply only these schema/test-seam changes, then append the run extension above once. Do not replace recovery, listing, quarantine or retention (patch):

```diff
--- a/apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift
+++ b/apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift
@@ -29,7 +29,12 @@
 public actor NoteStore {
     public let root: URL
     private let limit: Int
-    public init(dir: DataDir, headerLimit: Int) throws {
+    private let atomicWrite: @Sendable (Data, URL) throws -> Void
+    private let removeRetainedFile: @Sendable (URL) throws -> Void
+    public init(dir: DataDir, headerLimit: Int,
+        atomicWrite: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) },
+        removeRetainedFile: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) throws {
+        self.atomicWrite = atomicWrite; self.removeRetainedFile = removeRetainedFile
         root = dir.root.appending(path: "notes", directoryHint: .isDirectory); limit = headerLimit
         try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
         for folder in try folders() { removeStaleTemps(in: folder) }
@@ -62,12 +67,13 @@
         }
     }
     public func save(_ note: StoredNote) throws {
+        var note = note; note.header.schemaVersion = 2
         let bytes = try NoteCodec.encode(note, limit: limit)
         _ = try NoteCodec.decode(bytes)
-        try writeAtomic(bytes, to: folder(note.header.id).appending(path: "note.json"))
+        try atomicWrite(bytes, folder(note.header.id).appending(path: "note.json"))
     }
     public func update(_ id: String, _ change: @Sendable (inout StoredNote) throws -> Void) throws -> StoredNote {
-        var note = try load(id); try change(&note); try save(note); return note
+        var note = try load(id); try change(&note); note.header.schemaVersion = 2; try save(note); return note
     }
     public func load(_ id: String) throws -> StoredNote {
         let url = try folder(id).appending(path: "note.json")
@@ -255,7 +261,7 @@
             var removed = false, failed = false
             for source in CaptureSource.allCases {
                 let url = dir.appending(path: source.file)
-                do { try FileManager.default.removeItem(at: url); removed = true }
+                do { try removeRetainedFile(url); removed = true }
                 catch CocoaError.fileNoSuchFile {}
                 catch {
                     failed = true
```

## Task 6 [Mac]: Serialized decoders and the DeliaNotes pipeline

**Files:** create `DeliaSpeech/DecoderPool.swift`; create the `DeliaNotes` target with `PipelineDriver.swift`, `NoteRunner.swift`, `Progress.swift`, `LiveWorker.swift`, `TranscriptModel.swift`, `TranscriptionSettings.swift`; add `DeliaCore/LiveRules.swift`; consume the complete `shared/config/transcription-mac.json` created in Task 4B without recreating it; create `Tests/DeliaNotesTests/RunnerTests.swift`; modify Package.swift and configuration/overview/recording/speech/Mac docs; app/project composition belongs to Task 7. Paths are under `apps/mac/Packages/DeliaKit/Sources` unless specified.

**Interfaces — Consumes:** SpeechEngine, ChunkPlan, reader functions, NoteStore run transactions, transcript/voice rules, selected manifest sets. **Produces:** DecoderPool/DecoderLease/DecoderLane, PipelineServices, NoteRunner, RunParameters/RunIO, safe activity scopes. `DeliaNotes` may depend on DeliaAudio, DeliaSpeech, DeliaStore and DeliaNet; those modules do not depend back on Notes. Only the app supplies generated localized strings.

**Rules restated:** R1–R12 drive ordered effects: persist processing → bounded prepare → microphone chunks then system chunks → optional diarize → durable ready save → sweep. Exact zero chunks skip decode; decode failures are not empty text. Auto normally labels cached words and never decodes again. A nonsilent run acquires one decoder for the selected engine, once (an all-zero run needs none), and releases it before diarization and on all exits. Cancellation/stale work cannot overwrite a newer run. R18 joins only same-voice words strictly below pause/line limits; R19 uses midpoint then nearest within the assignment limit (room mode unbounded), retaining overlapping turns; R20 compares nearby system words against microphone-line words, with the tighter one-word margin; R21 sorts lines by time and assigns final lN/person ids by first appearance; R24 no words leaves only Me. R22 resumes complete reconciled sources after a crash. R33 uses system at ≥5 words, else microphone at ≥20 with multiple voices, else unsplit text, with bounded parts, CAM++ prints and no live-ASR residency during diarization. R35 final save removes every live id and temporary Others entry. `.utility` final work holds an activity allowing idle sleep, paired on every path; no activity while waiting for models.

- [ ] **1. Add runner fakes before implementation.** The complete baseline tests below include acquisition/decode accounting, release-before-diarizer, final replacement, My notes retention, save-before-sweep, missing-source rejection and time-based follow. All tests in this block belong to Task 6: `LiveRules` and its follow function land in this same commit. Queue-dependent `RevisionTests` belongs to Task 7. Add table-driven failure injection at prepare/decode/diarize/save/sweep and cancellation at load/decode/save boundaries. Assert no subsequent inference after failure, exactly one activity end per begin, no sweep after save failure, and lease count zero. Add a semaphore-controlled stale generation test and assert no durable/published overwrite.

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter 'DeliaNotesTests|oneDecoderAcquisitionPerRun|activityEndsOnEveryExit'
```

Expected red: Notes target/pool/runner absent. The fake engine counts actual production calls, not a copied imitation of the effect reducer.

```swift
import Foundation
import Testing
import Synchronization
@testable import DeliaNotes
import DeliaCore
import DeliaStore
import DeliaSpeech

private final class Counts:Sendable {
    struct Value:Sendable {var acquired=0,decoded=0,alive=0,begun=0,ended=0,swept=0;var releasedBeforeDiarize=false}
    let state=Mutex(Value())
}
private final class FakeDecoder:SpeechEngine,Sendable {
    let count:Counts
    let chunkPlan=ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)
    init(_ count:Counts){self.count=count;count.state.withLock{$0.acquired+=1;$0.alive+=1}}
    deinit {count.state.withLock{$0.alive-=1}}
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
        count.state.withLock{$0.decoded+=1}
        return [TimedWord(text:"hello",start:offset+0.1,end:offset+0.4)]
    }
}
private let transcriptParameters=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,
    echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
private func parameters(diarize:Bool)->RunParameters {
    RunParameters(engineKey:"fixture",chunkPlan:.init(maxSamples:16000,quietWindow:160,search:1600),
        transcript:transcriptParameters,autoSeconds:20,cyrillicShare:0.6,callWords:1,roomWords:20,
        fingerprint:String(repeating:"a",count:64),meName:"Me",activityReason:"test",personName:{"Person \($0)"},needsDiarization:diarize)
}
private func fixtureStore() async throws ->(NoteStore,URL,String) {
    let root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    let store=try NoteStore(dir:DataDir.at(root),headerLimit:65536)
    let note=try await store.create(startMs:1,title:"fixture",startLocal:"fixture")
    let folder=try store.folder(note.header.id)
    for source in CaptureSource.allCases {try Data(repeating:0,count:44).write(to:folder.appending(path:source.file))}
    _=try await store.update(note.header.id) {n in
        n.header.status = .processing;n.header.endMs=3001;n.header.stopSamples=40000;n.header.recorded=CaptureSource.allCases
        n.body.myNotes="owner notes";var next=0
        n.body.lines=liveLines([TimedWord(text:"old",start:0,end:1)],source:.system,nextID:&next,parameters:transcriptParameters)
        n.body.speakers=liveSpeakers(meName:"Me",othersName:"Others")
    }
    return(store,root,note.header.id)
}
// spec: recording R2 R29 R33 R35
@Test func autoDecodesEachChunkOnceAndAcquiresOneDecoderPerRun() async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    let count=Counts(),pool=DecoderPool(factory:{_ in FakeDecoder(count)})
    let reader:@Sendable(URL,Int,Int)throws->[Float]={_,_,n in [Float](repeating:0.2,count:n)}
    let chunks=try planChunks(total:40000,plan:parameters(diarize:true).chunkPlan,read:{_,n in [Float](repeating:0.2,count:n)})
    let io=RunIO(length:{_ in 40000},read:reader,diarize:{_,_,_ in
        count.state.withLock{$0.releasedBeforeDiarize = $0.alive==0}
        return [VoiceTurn(speaker:"a",start:0,end:3)]
    },sweep:{count.state.withLock{$0.swept+=1};return RetentionUpdate()},publish:{_ in})
    let hooks=ActivityHooks(begin:{count.state.withLock{$0.begun+=1};return UUID()},end:{_ in count.state.withLock{$0.ended+=1}})
    try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:true),io:io,activity:hooks)
    let v=count.state.withLock{$0}
    #expect(v.acquired==1);#expect(v.decoded==chunks.count*2);#expect(v.releasedBeforeDiarize)
    #expect(v.begun==1 && v.ended==1 && v.swept==1)
    let saved=try await store.load(id)
    #expect(saved.header.status == .ready);#expect(saved.body.myNotes=="owner notes")
    #expect(saved.body.lines.allSatisfy{!$0.id.hasPrefix("live-")})
    #expect(!saved.body.speakers.contains{$0.id=="others"})
}
// spec: recording R5 R8 R31
@Test func saveBeforeSweepAndDeleteFailureStaysReady() async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    let pool=DecoderPool(factory:{_ in FakeDecoder(Counts())})
    let io=RunIO(length:{_ in 40000},read:{_,_,n in [Float](repeating:0,count:n)},diarize:{_,_,_ in []},sweep:{
        let saved=try await store.load(id);#expect(saved.header.status == .ready)
        throw RunnerFailure("delete-failed")
    },publish:{_ in})
    try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:false),io:io)
    let saved=try await store.load(id);#expect(saved.header.status == .ready)
}
// spec: recording R32
@Test func missingRecordedSourcePreservesTranscript() async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    _=try await store.update(id){$0.header.status = .ready}
    let before=try await store.load(id)
    try FileManager.default.removeItem(at:store.folder(id).appending(path:CaptureSource.system.file))
    do {_=try await store.beginRun(id,generation:"g",purpose:.retranscribe(.ru),length:{_ in 40000});Issue.record("expected missing source")}
    catch RunStoreError.unavailable {}
    #expect(try await store.load(id)==before)
}
// spec: recording R34 R35
@Test func followOnlyIfPreviouslyAtBottomAndFinalAnchorsByTime() {
    var next=0
    let lines=liveLines([TimedWord(text:"a",start:1,end:2),TimedWord(text:"b",start:10,end:11)],
        source:.microphone,nextID:&next,parameters:transcriptParameters)
    #expect(followAction(wasAtBottom:true,anchor:nil,lines:lines) == .bottom)
    #expect(followAction(wasAtBottom:false,anchor:.init(timeMs:10500,offset:7),lines:lines) == .anchor(lineID:lines[1].id,offset:7))
}
// spec: recording R5 R31; one failed unlink still reports the affected note and disables re-transcription.
@Test func partialRetentionPublishesAffectedIDWithoutUndoingReady() async throws {
    let root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    defer{try? FileManager.default.removeItem(at:root)}
    let store=try NoteStore(dir:DataDir.at(root),headerLimit:65536,removeRetainedFile:{url in
        if url.lastPathComponent==CaptureSource.system.file {throw RunnerFailure("delete-failed")}
        try FileManager.default.removeItem(at:url)
    })
    var note=try await store.create(startMs:1,title:"",startLocal:"")
    note.header.recorded=CaptureSource.allCases;note.header.status = .ready;note.header.endMs=2;note.header.stopSamples=0
    try await store.save(note)
    let folder=try store.folder(note.header.id)
    for source in CaptureSource.allCases {try Data(repeating:0,count:44).write(to:folder.appending(path:source.file))}
    let events=try await store.sweepAvailability(budget:0)
    #expect(events.availability==[AudioAvailability(id:note.header.id,audioKept:false)])
    #expect(events.failures.count==1);#expect(events.failures.first?.code=="delete-failed")
    #expect(try await store.load(note.header.id).header.status == .ready)
    #expect(FileManager.default.fileExists(atPath:folder.appending(path:CaptureSource.system.file).path))
    #expect(!FileManager.default.fileExists(atPath:folder.appending(path:CaptureSource.microphone.file).path))
}
```

- [ ] **2. Add the pool and effect executor.** Serial tail tasks are necessary: an actor alone becomes reentrant while `decode` awaits. One engine can serve multiple lease owners, but each call is serialized; the shared ModelAdmission introduced in Task 4 prevents final diarization coexisting with live ASR. A lease does not expose its engine. Do not retain the released lease in an outer Task or callback.

```swift
import Foundation
import DeliaCore
public actor DecoderLane {
    private let engine:any SpeechEngine
    private var tail:Task<Void,Never>?
    public nonisolated let chunkPlan:ChunkPlan
    init(_ engine:any SpeechEngine){self.engine=engine;chunkPlan=engine.chunkPlan}
    func decode(_ samples:[Float],at offset:Double,priority:TaskPriority) async throws->[TimedWord] {
        let previous=tail,engine=engine
        let job=Task.detached(priority:priority) {
            await previous?.value;try Task.checkCancellation()
            guard let result=await engine.decode(samples,at:offset) else {throw SpeechError.loadFailed("decode-failed")}
            return result
        }
        tail=Task{_ = try? await job.value}
        return try await withTaskCancellationHandler {try await job.value} onCancel:{job.cancel()}
    }
    func drain() async {await tail?.value;tail=nil}
}
public struct DecoderLease:Sendable {public let key:String;let id:UUID}
public actor DecoderPool {
    private struct Entry {let load:Task<DecoderLane,Error>;var users:[UUID:Admission]}
    private var entries:[String:Entry]=[:]
    public let admission:ModelAdmission
    private let factory:@Sendable(String)throws->any SpeechEngine
    public init(admission:ModelAdmission=ModelAdmission(),factory:@escaping @Sendable(String)throws->any SpeechEngine) {
        self.admission=admission;self.factory=factory
    }
    public func acquire(_ key:String,priority:TaskPriority,live:Bool=false) async throws->DecoderLease {
        let permit=try await admission.acquire(.asr(key,live:live)),id=UUID()
        if entries[key]==nil {
            let factory=factory
            entries[key]=Entry(load:Task.detached(priority:priority){
                do {return DecoderLane(try factory(key))}
                catch SpeechError.modelMissing {throw ModelAvailabilityError.unavailable(key)}
                catch {throw ModelAvailabilityError.loadFailed(key)}
            },users:[:])
        }
        entries[key]!.users[id]=permit
        let load=entries[key]!.load
        do {_ = try await load.value;try Task.checkCancellation();return DecoderLease(key:key,id:id)}
        catch {await release(DecoderLease(key:key,id:id));throw error}
    }
    public func decode(_ lease:DecoderLease,_ audio:[Float],at offset:Double,priority:TaskPriority) async throws->[TimedWord] {
        guard let entry=entries[lease.key],entry.users[lease.id] != nil else {throw CancellationError()}
        let lane=try await entry.load.value
        return try await lane.decode(audio,at:offset,priority:priority)
    }
    public func warm(_ key:String,minimum:Int) async throws {
        let lease=try await acquire(key,priority:.utility)
        do {_ = try await decode(lease,[Float](repeating:0.001,count:minimum),at:0,priority:.utility);await release(lease)}
        catch {await release(lease);throw ModelAvailabilityError.loadFailed(key)}
    }
    public func release(_ lease:DecoderLease) async {
        if let permit=await retire(lease) {await admission.release(permit)}
    }
    private func retire(_ lease:DecoderLease) async->Admission? {
        guard let loading=entries[lease.key]?.load else {return nil}
        if let lane=try? await loading.value {await lane.drain()}
        guard var entry=entries[lease.key],let permit=entry.users.removeValue(forKey:lease.id) else {return nil}
        if entry.users.isEmpty {entries[lease.key]=nil} else {entries[lease.key]=entry}
        return permit // All local references die before admission.release can grant the diarizer.
    }
}
```

```swift
import Foundation
import DeliaCore
import DeliaStore
import DeliaSpeech
public struct RunnerFailure: Error,Sendable {public let code:String;public init(_ code:String){self.code=code}}
public struct PipelineServices: Sendable {
    public var markProcessing:@Sendable()async throws->Void
    public var prepare:@Sendable()async throws->([[Bool]],Bool)
    public var decode:@Sendable(Int,Int)async throws->Void
    public var diarize:@Sendable()async throws->Void
    public var save:@Sendable()async throws->Void
    public var sweep:@Sendable()async throws->Void
    public var fail:@Sendable(String)async throws->Void
    public init(markProcessing:@escaping @Sendable()async throws->Void,prepare:@escaping @Sendable()async throws->([[Bool]],Bool),
                decode:@escaping @Sendable(Int,Int)async throws->Void,diarize:@escaping @Sendable()async throws->Void,
                save:@escaping @Sendable()async throws->Void,sweep:@escaping @Sendable()async throws->Void,
                fail:@escaping @Sendable(String)async throws->Void) {
        self.markProcessing=markProcessing;self.prepare=prepare;self.decode=decode;self.diarize=diarize
        self.save=save;self.sweep=sweep;self.fail=fail
    }
}
@concurrent public func drivePipeline(status:NoteStatus,services s:PipelineServices) async throws {
    var pipeline=Pipeline(status:status)
    var pending=pipeline.handle(status == .failed ? .retry : .stop)
    while !pending.isEmpty {
        try Task.checkCancellation()
        let effect=pending.removeFirst()
        do {
            let next:PipelineEvent?
            switch effect {
            case .markProcessing:try await s.markProcessing();next=nil
            case .prepareAudio:let (flags,diarize)=try await s.prepare();next = .audioPrepared(flags,diarize:diarize)
            case .decode(let source,let chunk):try await s.decode(source,chunk);next = .chunkDone(source,chunk)
            case .diarize:try await s.diarize();next = .diarized
            case .saveReady:try await s.save();next = .saved
            case .deleteAudio:try await s.sweep();next = .audioDeleted
            case .markFailed(let code,_):try await s.fail(code);return
            }
            if let next {pending+=pipeline.handle(next)}
        } catch is CancellationError {throw CancellationError()}
        catch let error as ModelAvailabilityError {throw error}
        catch RunStoreError.stale {throw RunStoreError.stale}
        catch {
            if case .markFailed=effect {throw error}
            let code=(error as? RunnerFailure)?.code ?? {
                switch effect {
                case .markProcessing,.saveReady:return "save-failed"
                case .prepareAudio:return "audio-unreadable"
                case .decode:return "decode-failed"
                case .diarize:return "diarize-failed"
                case .deleteAudio:return "delete-failed"
                case .markFailed:return "save-failed"
                }
            }()
            // Discard earlier queued effects after failure (especially prepare after markProcessing fails).
            pending=pipeline.handle(.stepFailed(code,""))
        }
    }
}
public struct ActivityHooks: Sendable {
    public let begin:@Sendable()->UUID
    public let end:@Sendable(UUID)->Void
    public init(begin:@escaping @Sendable()->UUID,end:@escaping @Sendable(UUID)->Void) {self.begin=begin;self.end=end}
}
/// Used by fakes; production begins a ProcessInfo activity in the run worker's same lexical scope.
@concurrent public func withProcessingActivity<T:Sendable>(_ hooks:ActivityHooks,
    operation:@Sendable()async throws->T) async rethrows -> T {
    let token=hooks.begin();defer{hooks.end(token)}
    return try await operation()
}
@concurrent public func withSystemProcessingActivity<T:Sendable>(reason:String,
    operation:@Sendable()async throws->T) async rethrows -> T {
    let token=ProcessInfo.processInfo.beginActivity(options:.userInitiatedAllowingIdleSystemSleep,reason:reason)
    defer{ProcessInfo.processInfo.endActivity(token)}
    return try await operation()
}
```

- [ ] **3. Add the actual NoteRunner.** The shared `transcribe(total:with:read:)` already does one pass; this executor follows the same chunk/offset contract while exposing chunk effects and cancellation checks. Never call it *and* decode these same chunks. Its reader returns exactly the requested count or throws. RunIO's production length function is `recordedSampleCount`, not merely FileManager.size; its reader is `readWav(_:offset:count:)`. `sweep` returns affected IDs/audio availability, including partial deletions; a dedicated retention event publishes them after the durable ready save. `publish` is a generation-checked observer callback after the store transaction. `diarize` calls the accepted local adapter with a WAV reader and its complete manifest sets.

```swift
import Foundation
import DeliaCore
import DeliaStore
import DeliaSpeech

public struct RunParameters: Sendable {
    public let engineKey:String, chunkPlan:ChunkPlan, transcript:TranscriptParameters
    public let autoSeconds:Double, cyrillicShare:Double, callWords:Int, roomWords:Int
    public let fingerprint:String, meName:String, activityReason:String
    public let personName:@Sendable(Int)->String
    public var needsDiarization:Bool
    public init(engineKey:String,chunkPlan:ChunkPlan,transcript:TranscriptParameters,
        autoSeconds:Double,cyrillicShare:Double,callWords:Int,roomWords:Int,fingerprint:String,
        meName:String,activityReason:String,personName:@escaping @Sendable(Int)->String,needsDiarization:Bool) {
        self.engineKey=engineKey;self.chunkPlan=chunkPlan;self.transcript=transcript
        self.autoSeconds=autoSeconds;self.cyrillicShare=cyrillicShare;self.callWords=callWords;self.roomWords=roomWords
        self.fingerprint=fingerprint;self.meName=meName;self.activityReason=activityReason;self.personName=personName;self.needsDiarization=needsDiarization
    }
}
public struct RunIO: Sendable {
    public let length:@Sendable(URL)throws->Int
    public let read:@Sendable(URL,Int,Int)throws->[Float]
    public let diarize:@Sendable(URL,Int,@Sendable(Int,Int)async->Void)async throws->[VoiceTurn]
    public let sweep:@Sendable()async throws->RetentionUpdate
    public let publish:@Sendable(StoredNote)async->Void
    public let started:@Sendable(RunToken)async->Void
    public let progress:@Sendable(RunProgress)async->Void
    public let retention:@Sendable(RetentionUpdate)async->Void
    public init(length:@escaping @Sendable(URL)throws->Int,read:@escaping @Sendable(URL,Int,Int)throws->[Float],
        diarize:@escaping @Sendable(URL,Int,@Sendable(Int,Int)async->Void)async throws->[VoiceTurn],sweep:@escaping @Sendable()async throws->RetentionUpdate,
        publish:@escaping @Sendable(StoredNote)async->Void,started:@escaping @Sendable(RunToken)async->Void = {_ in},progress:@escaping @Sendable(RunProgress)async->Void = {_ in},retention:@escaping @Sendable(RetentionUpdate)async->Void = {_ in}) {
        self.length=length;self.read=read;self.diarize=diarize;self.sweep=sweep;self.publish=publish;self.started=started;self.progress=progress;self.retention=retention
    }
}
/// One context per admitted run. The outer queue admits one final run at a time.
private actor RunContext {
    let store:NoteStore,pool:DecoderPool,token:RunToken,note:StoredNote,p:RunParameters,io:RunIO,directory:URL
    let sources:[CaptureSource]
    var sequence=0
    var plans:[[Chunk]]=[],words:[[TimedWord]]=[],lease:DecoderLease?,turns:[VoiceTurn]=[],room=false
    init(store:NoteStore,pool:DecoderPool,token:RunToken,note:StoredNote,p:RunParameters,io:RunIO) throws {
        self.store=store;self.pool=pool;self.token=token;self.note=note;self.p=p;self.io=io
        directory=try store.folder(token.id)
        sources=CaptureSource.allCases.filter{note.header.recorded.contains($0)}
    }
    func current() async throws {
        try Task.checkCancellation()
        guard try await store.runIsCurrent(token) else {throw RunStoreError.stale}
    }
    func emit(_ stage:PipelineStage,completed:Int=0,total:Int=0) async throws {
        sequence+=1
        let event=RunProgress(token:token,sequence:sequence,stage:stage,completed:completed,total:total)
        guard try await store.recordProgress(token,sequence:sequence) else {throw RunStoreError.stale}
        try await current();await io.progress(event)
    }
    func prepare() async throws -> ([[Bool]],Bool) {
        try await current()
        try await emit(.preparing)
        let expected=note.header.stopSamples!
        // Validate the complete recorded set again at dequeue; never choose whichever files survive.
        for source in sources {
            let url=directory.appending(path:source.file)
            guard try io.length(url)==expected else {throw RunnerFailure("audio-unreadable")}
            let read=io.read
            plans.append(try planChunks(total:expected,plan:p.chunkPlan,read:{try read(url,$0,$1)}))
        }
        words=plans.map{_ in []}
        return (plans.map{$0.map(\.silent)},p.needsDiarization)
    }
    func decode(_ source:Int,_ index:Int) async throws {
        try await current()
        if lease==nil {lease=try await pool.acquire(p.engineKey,priority:.utility)}
        try await current()
        let chunk=plans[source][index],url=directory.appending(path:sources[source].file)
        let audio=try io.read(url,chunk.offset,chunk.count)
        guard audio.count==chunk.count else {throw RunnerFailure("audio-unreadable")}
        let decoded=try await pool.decode(lease!,audio,at:seconds(chunk.offset),priority:.utility)
        try await current();words[source]+=decoded
        try await emit(.transcribing(source,index),completed:index+1,total:plans[source].count)
    }
    func release() async {
        if let old=lease {lease=nil;await pool.release(old)}
    }
    func collected(_ source:CaptureSource)->[TimedWord] {
        sources.firstIndex(of:source).map{words[$0]} ?? []
    }
    func diarize() async throws {
        await release();try await current()
        let mic=collected(.microphone),system=collected(.system)
        let source:CaptureSource
        if system.count>=p.callWords {source = .system}
        else if mic.count>=p.roomWords {source = .microphone}
        else {return}
        try await emit(.diarizing)
        let permit=try await pool.admission.acquire(.diarizer(p.fingerprint))
        do {
            turns=try await io.diarize(directory.appending(path:source.file),note.header.stopSamples!) {done,total in
                try? await self.emit(.diarizing,completed:done,total:total)
            }
            await pool.admission.release(permit)
        } catch {await pool.admission.release(permit);throw error}
        try await emit(.diarizing,completed:note.header.stopSamples!,total:note.header.stopSamples!)
        try await current()
        if source == .microphone {
            room=Set(turns.map(\.speaker)).count>1
            if !room {turns=[]}
        }
    }
    func save() async throws {
        await release();try await current()
        let mic=collected(.microphone),system=collected(.system)
        try await emit(.saving)
        let built=buildTranscript(microphone:mic,system:system,turns:turns,room:room,parameters:p.transcript,
            fingerprint:p.fingerprint,meName:p.meName,personName:p.personName)
        let detected:DetectedLanguage=note.header.language == .ru ? .ru :
            autoLabel(microphone:mic,system:system,detectSeconds:p.autoSeconds,cyrillicShare:p.cyrillicShare)
        let saved=try await store.finishRun(token,transcript:built,detected:detected)
        await io.publish(saved) // The observer validates its own selection/revision after this suspension.
    }
    func fail(_ code:String) async throws {
        await release()
        if let saved=try await store.failRun(token,code:code) {await io.publish(saved)}
    }
    nonisolated func services()->PipelineServices {
        PipelineServices(markProcessing:{try await self.current()},prepare:{try await self.prepare()},
            decode:{try await self.decode($0,$1)},diarize:{try await self.diarize()},save:{try await self.save()},
            sweep:{let changes=try await self.io.sweep();await self.io.retention(changes)},fail:{try await self.fail($0)})
    }
}
public struct NoteRunner: Sendable {
    let store:NoteStore,pool:DecoderPool
    public init(store:NoteStore,pool:DecoderPool) {self.store=store;self.pool=pool}
    /// Call only after model availability and exclusive final-run admission. No model waits inside the activity.
    @concurrent public func run(id:String,purpose:RunPurpose,parameters:RunParameters,io:RunIO,
        activity:ActivityHooks?=nil,expected:RunExpectation?=nil) async throws {
        let (token,note)=try await store.beginRun(id,generation:UUID().uuidString,purpose:purpose,length:io.length,expected:expected)
        await io.started(token)
        let context=try RunContext(store:store,pool:pool,token:token,note:note,p:parameters,io:io)
        let operation:@Sendable()async throws->Void = {
            do {try await drivePipeline(status:.processing,services:context.services());await context.release()}
            catch {await context.release();throw error}
        }
        if let activity {try await withProcessingActivity(activity,operation:operation)}
        else {try await withSystemProcessingActivity(reason:parameters.activityReason,operation:operation)}
    }
}
```

- [ ] **4. Decode and validate configuration at composition.** Read speech.transcript, speech.auto, speech.diarizer, recording.live, storage audio budget and the selected Mac engine from bundled config. Validate every duration finite/positive, shares in [0,1], word thresholds nonnegative, chunk maximum within the engine's committed limit, and every named set present. `RunParameters.chunkPlan` must equal the pool engine's plan; test a mismatch as a configuration error before enqueue. Core names come from literal typed S accessors. Add `recording.mac.transcriptionActivityReason` to config and pass it to RunParameters; it is a fixed non-content reason, not a title/path.

With an installed and qualified diarizer, needsDiarization is true and R33's word thresholds choose whether it actually runs. A deliberately skipped/uninstalled optional diarizer sets it false and produces unsplit Others. A rejected/failed installed adapter is an error requiring Retry/qualification, not permission to pretend it is absent. A transient ASR load failure invalidates the set's ready state and exposes Retry download/first load without an automatic retry loop. `RunnerFailure` codes map to known note failure codes; never persist error.localizedDescription.

- [ ] **5. Re-run the fakes and update current docs.** Explain stage ordering, all-source checks, activity lifetime and the optional-separation distinction. Extend `docs/architecture/configuration.md` with the typed `TranscriptionSettings` decoder and the runner/live consumers of the existing `transcription-mac.json`; its measurement fields remain unused until the measurement harness lands. Task 7 creates the app queue/runner once and adds its XcodeGen product dependencies; this commit has no app imports or project changes. The draft's scratch run of four baseline runner/follow tests passed; that is not a substitute for the complete failure/cancellation matrix in this task.

- [ ] **Verify and commit.** Regenerate the docs index, run both full gates, then stage only this task's paths. Expected: both commands exit 0; the commit succeeds with no trailer. A failed gate stops the commit.

```bash
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaCore apps/mac/Packages/DeliaKit docs/architecture/configuration.md docs/architecture/overview.md docs/specs/recording.md docs/specs/speech.md docs/platforms/mac.md docs/README.md
git commit -m 'Run Mac transcription through DeliaNotes'
```

### Complete admission, progress, configuration and regression code for Task 6

`Progress.swift` (complete file):

```swift
import Foundation
import Observation
import DeliaCore
import DeliaStore
public struct RunProgress:Sendable,Equatable {
    public let token:RunToken,sequence:Int,stage:PipelineStage,completed:Int,total:Int
    public init(token:RunToken,sequence:Int,stage:PipelineStage,completed:Int,total:Int) {
        self.token=token;self.sequence=sequence;self.stage=stage;self.completed=completed;self.total=total
    }
}
@MainActor @Observable public final class ProgressModel {
    public private(set) var value:RunProgress?
    private var expected:RunToken?
    public init() {}
    public func expect(_ token:RunToken){expected=token;value=nil}
    public func receive(_ event:RunProgress) {
        guard expected==event.token,event.sequence>(value?.sequence ?? 0),event.completed>=0,event.total>=event.completed else {return}
        value=event
    }
}
```

### Live contracts and workers (Task 6)

These files land with the pool and runner, before their first consumers. `LiveRules` and its follow types belong to DeliaCore; the worker/model belong to DeliaNotes. Task 7 adds the app coordinator and queue-dependent tests; Task 8 extends visibility regressions and measurements.

`apps/mac/Packages/DeliaCore/Sources/DeliaCore/LiveRules.swift` (complete new file, Task 6):

```swift
import Foundation
public struct LiveParameters: Codable, Sendable {
    public let intervalMs: Int
    public let maximumSeconds: Double, minimumWindowSeconds: Double, maximumLatencySeconds: Double, pauseSeconds: Double
    public let minimumProgressSeconds: Double, cutSearchSeconds: Double, cutWindowSeconds: Double
    public let quietPeak: Float, minimumInputSeconds: Double, keepSeconds: Double, blankRecoverySeconds: Double
    public init(intervalMs:Int,maximumSeconds:Double,minimumWindowSeconds:Double,maximumLatencySeconds:Double,pauseSeconds:Double,
        minimumProgressSeconds:Double,cutSearchSeconds:Double,cutWindowSeconds:Double,quietPeak:Float,
        minimumInputSeconds:Double,keepSeconds:Double,blankRecoverySeconds:Double) {
        self.intervalMs=intervalMs;self.maximumSeconds=maximumSeconds;self.minimumWindowSeconds=minimumWindowSeconds;self.maximumLatencySeconds=maximumLatencySeconds;self.pauseSeconds=pauseSeconds
        self.minimumProgressSeconds=minimumProgressSeconds
        self.cutSearchSeconds=cutSearchSeconds;self.cutWindowSeconds=cutWindowSeconds;self.quietPeak=quietPeak
        self.minimumInputSeconds=minimumInputSeconds;self.keepSeconds=keepSeconds;self.blankRecoverySeconds=blankRecoverySeconds
    }
    public func validate() throws {
        let values=[maximumSeconds,minimumWindowSeconds,maximumLatencySeconds,pauseSeconds,minimumProgressSeconds,cutSearchSeconds,
                    cutWindowSeconds,minimumInputSeconds,keepSeconds,blankRecoverySeconds]
        guard values.allSatisfy({$0.isFinite && $0>0}),intervalMs==250,
              (0.3...0.5).contains(pauseSeconds),(4...6).contains(maximumSeconds),minimumWindowSeconds>=4,minimumWindowSeconds<=maximumSeconds,maximumLatencySeconds==6,
              minimumProgressSeconds>=0.25,minimumProgressSeconds<=pauseSeconds,minimumInputSeconds==0.3,
              cutSearchSeconds<=0.25,cutWindowSeconds<=cutSearchSeconds,keepSeconds==30,
              blankRecoverySeconds==0.3,quietPeak.isFinite,quietPeak>0 else {throw LiveRuleError.config}
    }
}
public enum LiveRuleError:Error {case config}
public struct LiveDecision:Sendable {
    public let start:Int,end:Int,silent:Bool
    public init(start:Int,end:Int,silent:Bool){self.start=start;self.end=end;self.silent=silent}
    public var count:Int {end-start}
}
/// Disjoint closed windows: cursor is the first unconsumed sample. A tick alone never requests inference.
public func liveDecision(start:Int,audio:[Float],cursor:Int,config:LiveParameters,flush:Bool=false)->LiveDecision? {
    let available=start+audio.count,from=max(cursor,start),progress=samples(config.minimumProgressSeconds)
    guard start>=0,from>=start,available>from,!audio.isEmpty,audio.count<=samples(config.keepSeconds),
          flush || available-from>=progress else {return nil}
    let limit=min(available,from+samples(config.maximumSeconds)),tail=samples(config.pauseSeconds)
    // Find the first completed pause in unconsumed input, even if decode of the other source delayed this tick.
    var quiet=0,pauseEnd:Int?
    for i in from..<limit {
        quiet = abs(audio[i-start])<config.quietPeak ? quiet+1:0
        if quiet>=tail && i+1-from>=samples(config.minimumWindowSeconds) {pauseEnd=i+1;break}
    }
    guard flush || pauseEnd != nil || limit-from>=samples(config.maximumSeconds) else {return nil}
    var cut=pauseEnd ?? limit
    if pauseEnd==nil && cut-from>=samples(config.maximumSeconds) {
        let lo=max(from+progress,cut-samples(config.cutSearchSeconds))
        let suffix=Array(audio[(lo-start)..<(cut-start)])
        if suffix.count>=samples(config.cutWindowSeconds) {
            cut=max(from+progress,lo+quietest(suffix,window:samples(config.cutWindowSeconds),search:suffix.count))
        }
    }
    let part=audio[(from-start)..<(cut-start)]
    return LiveDecision(start:from,end:cut,silent:part.allSatisfy{abs($0)<config.quietPeak})
}
public struct LiveWord:Sendable,Equatable {
    public let id:Int
    public let word:TimedWord
    public let lineStart:Bool
    public init(id:Int,word:TimedWord,lineStart:Bool=false){self.id=id;self.word=word;self.lineStart=lineStart}
}
/// Closed-window words append once. Blank recovery happens before acceptance; there is no mutable hypothesis tail.
public struct LiveTranscript:Sendable {
    public private(set) var words:[LiveWord]=[]
    private var nextID=0
    private var acceptedEnd=0
    public init() {}
    public mutating func accept(_ incoming:[TimedWord],window:LiveDecision)->[LiveWord] {
        guard window.start>=acceptedEnd,window.end>acceptedEnd else {return words}
        acceptedEnd=window.end
        var first=true
        for word in incoming where word.start>=seconds(window.start) && word.start<seconds(window.end) {
            let clipped=TimedWord(text:word.text,start:word.start,end:min(word.end,seconds(window.end)))
            words.append(LiveWord(id:nextID,word:clipped,lineStart:first));nextID+=1;first=false
        }
        return words
    }
}
public func liveLines(_ words:[LiveWord],source:CaptureSource,parameters p:TranscriptParameters)->[NoteLine] {
    var lines:[NoteLine]=[]
    for item in words {
        let w=item.word,start=Int64((w.start*1000).rounded()),end=Int64((w.end*1000).rounded())
        if !item.lineStart,let last=lines.last,Double(start-last.endMs)/1000<p.pauseSeconds,Double(end-last.startMs)/1000<p.maxLineSeconds {
            lines[lines.count-1].endMs=end;lines[lines.count-1].text += " "+w.text
        } else {
            lines.append(NoteLine(id:"live-"+source.rawValue+"-"+String(item.id),speaker:source == .microphone ? "me":"others",startMs:start,endMs:end,text:w.text))
        }
    }
    return lines
}
public struct ViewportAnchor:Sendable,Equatable {
    public let timeMs:Int64,offset:Double
    public init(timeMs:Int64,offset:Double){self.timeMs=timeMs;self.offset=offset}
}
public enum FollowAction:Sendable,Equatable {case none,bottom,anchor(lineID:String,offset:Double)}
public func followAction(wasAtBottom:Bool,anchor:ViewportAnchor?,lines:[NoteLine])->FollowAction {
    if wasAtBottom {return .bottom}
    guard let anchor,!lines.isEmpty else {return .none}
    let line=lines.last(where:{$0.startMs<=anchor.timeMs}) ?? lines[0]
    return .anchor(lineID:line.id,offset:anchor.offset)
}
```

`apps/mac/Packages/DeliaKit/Sources/DeliaNotes/LiveWorker.swift` (complete new file, Task 6):

```swift
import Foundation
import DeliaCore
import DeliaSpeech
public struct TranscriptionSlice:Sendable {public let start:Int,samples:[Float]
    public init(start:Int,samples:[Float]){self.start=start;self.samples=samples}}
public struct LiveClock:Sendable {
    public let now:@Sendable()->Double
    public let sleepUntil:@Sendable(Double)async throws->Void
    public init(now:@escaping @Sendable()->Double,sleepUntil:@escaping @Sendable(Double)async throws->Void){self.now=now;self.sleepUntil=sleepUntil}
    public static func continuous()->Self {
        let clock=ContinuousClock(),origin=ContinuousClock.now
        return Self(now:{let d=origin.duration(to:clock.now).components;return Double(d.seconds)+Double(d.attoseconds)/1e18},
            sleepUntil:{try await clock.sleep(until:origin.advanced(by:.seconds($0)))})
    }
}
public struct LiveInputs:Sendable {
    public let read:@Sendable(CaptureSource)async throws->TranscriptionSlice
    public let current:@Sendable()async->Bool
    public let publish:@Sendable(CaptureSource,[NoteLine])async throws->Void
    public let observed:@Sendable(CaptureSource,[LiveWord],Double)async->Void
    public let gap:@Sendable(CaptureSource,Int)async->Void
    public let blank:@Sendable(CaptureSource,Int)async->Void
    public init(read:@escaping @Sendable(CaptureSource)async throws->TranscriptionSlice,
        current:@escaping @Sendable()async->Bool,publish:@escaping @Sendable(CaptureSource,[NoteLine])async throws->Void,
        gap:@escaping @Sendable(CaptureSource,Int)async->Void,observed:@escaping @Sendable(CaptureSource,[LiveWord],Double)async->Void = {_,_,_ in},
        blank:@escaping @Sendable(CaptureSource,Int)async->Void = {_,_ in}) {self.read=read;self.current=current;self.publish=publish;self.gap=gap;self.observed=observed;self.blank=blank}
}
public actor LiveProgress {
    private var cursors:[CaptureSource:Int]=[:],text:[CaptureSource:LiveTranscript]=[:]
    public init() {}
    public func cursor(_ source:CaptureSource)->Int {cursors[source] ?? 0}
    public func snapshot(_ source:CaptureSource)->[LiveWord]{text[source]?.words ?? []}
    public func consumed(_ source:CaptureSource,_ end:Int){cursors[source]=max(cursors[source] ?? 0,end)}
    public func accept(_ words:[TimedWord],source:CaptureSource,window:LiveDecision,config:LiveParameters,
        transcript:TranscriptParameters)->[NoteLine] {
        var state=text[source] ?? LiveTranscript()
        let snapshot=state.accept(words,window:window);text[source]=state
        return liveLines(snapshot,source:source,parameters:transcript)
    }
}
@concurrent public func runLive(pool:DecoderPool,key:String,sources:[CaptureSource],config:LiveParameters,
    transcript:TranscriptParameters,progress:LiveProgress,inputs:LiveInputs,clock:LiveClock = .continuous(),catchUp:Bool=false) async throws {
    try config.validate()
    try Task.checkCancellation();guard await inputs.current() else {return}
    let lease=try await pool.acquire(key,priority:.userInitiated,live:true)
    do {
        var deadline=clock.now(),catchUpSources=catchUp ? Set(sources):[]
        while !Task.isCancelled {
            guard await inputs.current() else {break}
            for source in sources {
                try Task.checkCancellation();let slice=try await inputs.read(source)
                guard await inputs.current() else {throw CancellationError()}
                let old=await progress.cursor(source)
                let decision:LiveDecision?
                if catchUpSources.contains(source),!slice.samples.isEmpty {
                    // Latest bounded tail first, not a burst through all 30 seconds. Hidden history stays in WAV.
                    let end=slice.start+slice.samples.count,from=max(old,slice.start,end-samples(config.maximumSeconds))
                    catchUpSources.remove(source)
                    if from<end {
                        let part=slice.samples[(from-slice.start)...]
                        decision=LiveDecision(start:from,end:end,silent:part.allSatisfy{abs($0)<config.quietPeak})
                    } else {decision=nil}
                } else {
                    if old<slice.start {await inputs.gap(source,slice.start-old);await progress.consumed(source,slice.start)}
                    decision=liveDecision(start:slice.start,audio:slice.samples,cursor:max(old,slice.start),config:config)
                }
                guard let window=decision else {continue}
                if !window.silent {
                    let from=window.start-slice.start,audio=Array(slice.samples[from..<(from+window.count)])
                    var words=try await pool.decode(lease,padded(audio,to:samples(config.minimumInputSeconds)),at:seconds(window.start),priority:.userInitiated)
                    try Task.checkCancellation();guard await inputs.current() else {throw CancellationError()}
                    // One exceptional recovery of this still-unpublished closed window; never a rolling re-decode.
                    // Preserve the engine's native bounded blank recovery. Added silence cannot publish beyond the cut.
                    if words.isEmpty {
                        let recovery=padded(audio+[Float](repeating:0,count:samples(config.blankRecoverySeconds)),to:samples(config.minimumInputSeconds))
                        words=try await pool.decode(lease,recovery,at:seconds(window.start),priority:.userInitiated)
                        try Task.checkCancellation();guard await inputs.current() else {throw CancellationError()}
                        if words.isEmpty {await inputs.blank(source,window.count)}
                    }
                    if !words.isEmpty {
                        let lines=await progress.accept(words,source:source,window:window,config:config,transcript:transcript)
                        try await inputs.publish(source,lines)
                        await inputs.observed(source,await progress.snapshot(source),clock.now())
                    }
                }
                await progress.consumed(source,window.end)
            }
            deadline=max(deadline+Double(config.intervalMs)/1000,clock.now())
            try await clock.sleepUntil(deadline)
        }
        await pool.release(lease)
    } catch {await pool.release(lease);throw error}
}
```

`apps/mac/Packages/DeliaKit/Sources/DeliaNotes/TranscriptModel.swift` (complete new file, Task 6):

```swift
import Foundation
import Observation
import DeliaCore
public struct TranscriptStamp:Sendable,Equatable {
    public let noteID:String,epoch:UUID,sequence:Int
    public init(noteID:String,epoch:UUID,sequence:Int){self.noteID=noteID;self.epoch=epoch;self.sequence=sequence}
}
public enum TranscriptDelta:Sendable {case append([NoteLine],[NoteSpeaker]),live(CaptureSource,[NoteLine],[NoteSpeaker]),replace(BuiltTranscript)}
@MainActor @Observable public final class TranscriptModel {
    public private(set) var noteID:String?
    public private(set) var epoch=UUID()
    public private(set) var lines:[NoteLine]=[]
    public private(set) var speakers:[NoteSpeaker]=[]
    public private(set) var follow:FollowAction = .none
    public private(set) var followRevision=0
    public private(set) var transcriptionPending=false
    public private(set) var failureCode:String?
    private var sequence=0
    public init() {}
    @discardableResult public func select(_ note:StoredNote)->UUID {
        noteID=note.header.id;epoch=UUID();sequence=0;lines=note.body.lines;speakers=note.body.speakers
        follow = .none;transcriptionPending=false;failureCode=note.body.error?.code;return epoch
    }
    public func expect(epoch:UUID,noteID:String) {
        guard self.noteID==noteID else {return}
        self.epoch=epoch;sequence=0
    }
    public func pending(_ value:Bool,stamp:TranscriptStamp) {
        guard valid(stamp) else {return};sequence=stamp.sequence;transcriptionPending=value
    }
    public func failure(_ code:String?,stamp:TranscriptStamp) {
        guard valid(stamp) else {return};sequence=stamp.sequence;failureCode=code
    }
    public func apply(_ delta:TranscriptDelta,stamp:TranscriptStamp,wasAtBottom:Bool,anchor:ViewportAnchor?) {
        guard valid(stamp) else {return}
        switch delta {
        case .append(let incoming,let people):
            let existing=Set(lines.map(\.id))
            guard Set(incoming.map(\.id)).count==incoming.count,!incoming.contains(where:{existing.contains($0.id)}) else {return}
            lines=(lines+incoming).enumerated().sorted{a,b in
                a.element.startMs==b.element.startMs ? a.offset<b.offset : a.element.startMs<b.element.startMs
            }.map(\.element);speakers=people
        case .live(let source,let incoming,let people):
            let prefix="live-"+source.rawValue+"-"
            guard incoming.allSatisfy({$0.id.hasPrefix(prefix)}),Set(incoming.map(\.id)).count==incoming.count else{return}
            lines=(lines.filter{!$0.id.hasPrefix(prefix)}+incoming).sorted{a,b in a.startMs==b.startMs ? a.id<b.id:a.startMs<b.startMs}
            speakers=people
        case .replace(let transcript):lines=transcript.lines;speakers=transcript.speakers;transcriptionPending=false;failureCode=nil
        }
        sequence=stamp.sequence;follow=followAction(wasAtBottom:wasAtBottom,anchor:anchor,lines:lines);followRevision+=1
    }
    private func valid(_ stamp:TranscriptStamp)->Bool {noteID==stamp.noteID && epoch==stamp.epoch && stamp.sequence>sequence}
}
```

`TranscriptionSettings.swift` (complete file):

```swift
import Foundation
import DeliaCore
import DeliaSpeech
public struct TranscriptionSettings:Decodable,Sendable {
    public struct Measurement:Decodable,Sendable {public let captureSeconds:Int,scaleSeconds:Int,copyBytes:Int}
    public let measurement:Measurement
    public let variant:String,diarizerSet:String,fingerprint:String,activityReason:String
    public let live:LiveParameters,diarization:DiarizationParameters
    public let threads:Int,clusterDistance:Double
    public let retentionBytes:Int64,diarizerAccepted:Bool
    private struct SpeechFields:Decodable {
        struct Auto:Decodable{let detectSeconds:Double,cyrillicShare:Double}
        struct Diarizer:Decodable{let callWords:Int,roomWords:Int}
        let transcript:TranscriptParameters,`auto`:Auto,diarizer:Diarizer
    }
    public func parameters(speechData:Data,me:String,person:@escaping @Sendable(Int)->String) throws->RunParameters {
        try live.validate()
        let d=diarization
        guard (1...Int(Int32.max)).contains(threads),clusterDistance.isFinite,clusterDistance>0,
            [d.partSeconds,d.minSeconds,d.minPrintSeconds,d.printMaxSeconds,d.fragmentLongestSeconds,d.fragmentTotalSeconds,d.quietWindowSeconds,d.cutSearchSeconds].allSatisfy({$0.isFinite && $0>0}),
            d.partSeconds<=1800,d.printMaxSeconds>=d.minPrintSeconds,(0...1).contains(d.fragmentShare),(-1...1).contains(d.linkSimilarity),
            d.segmentationBatch>0,d.embeddingBatch>0,d.segmentationStepRatio>0,d.segmentationStepRatio<=1,
            measurement.captureSeconds>=3600,measurement.scaleSeconds>=7200,measurement.copyBytes>0 else{throw LiveRuleError.config}
        let config=try SpeechConfig(json:speechData).withParakeet(version:variant),fields=try JSONDecoder().decode(SpeechFields.self,from:speechData)
        guard let selected=config.parakeetVariant,variant=="ultra",retentionBytes>=0,
              fields.auto.detectSeconds.isFinite,fields.auto.detectSeconds>0,(0...1).contains(fields.auto.cyrillicShare),
              fields.diarizer.callWords>=0,fields.diarizer.roomWords>=0,diarizerAccepted else {throw LiveRuleError.config}
        return RunParameters(engineKey:selected.set,chunkPlan:config.chunkPlan(.parakeet),transcript:fields.transcript,
            autoSeconds:fields.auto.detectSeconds,cyrillicShare:fields.auto.cyrillicShare,callWords:fields.diarizer.callWords,
            roomWords:fields.diarizer.roomWords,fingerprint:fingerprint,meName:me,activityReason:activityReason,personName:person,needsDiarization:true)
    }
}
```

Use the complete `shared/config/transcription-mac.json` created in Task 4B. This task requires no additional keys and must not recreate or overwrite the file. If implementation needs additional keys, extend the existing file and its configuration docs in the same commit, add the changed config to this task's staging list, and preserve the qualified values and acceptance state.

The settings are a measured candidate: `diarizerAccepted:false` deliberately prevents composing an accepted product pipeline until Task 4B passes. Its separate cheap-live ≤6 s gate and energy qualification must also pass; changing the flag never waives them. The optional streaming experiment retains its independent ≤2 s / clearly <1 W gate. Keep timings/limits in shared config, bundle them through the existing shared/config resource group, and load with the typed decoder.

## Task 7 [Mac]: Model setup, first load and pending-note wakeup

**Files:** create `DeliaNotes/ModelWorkQueue.swift`, `TranscriptionQueue.swift`, setup/queue tests; extend `App/SetupController.swift`, `RecordingController.swift`, composition and bundled config; add Mac-only catalog entries and generated Swift strings; update setup/models/recording/Mac docs. No first-run screen, note page or download UI redesign.

**Interfaces — Consumes:** existing `SetupRunner(steps:maxParallel:saved:)`, `SetupEvent`, `SetupEffect.startStep`, `SetupState`, ModelCatalog, decoder pool, recording callbacks and ResumeCandidate. **Produces:** byte progress + ModelState, prioritized model work, Retry download action, processing/pending flag and one event-driven final queue. Existing setup maxParallel and pure shared fixture semantics remain unchanged.

**Rules restated:** setup R1/R2 starts eligible automatic steps in definition order up to maxParallel and advances only after dependencies are done; R3 user-waiting steps use no slot; R4 failure frees a slot and Retry resets only that failed step; R5 skip propagates to dependents; R6 rerun resets dependencies/dependents but refuses a reset touching running work; R7 restores only done/skipped and preserves an unreadable saved-state file; R8 all done/skipped is complete; R9 invalid/unknown events do nothing; R10 rejects duplicate ids, missing dependencies, cycles and maxParallel below one; R11 compares validated dotted numeric OS versions; R12 disk preflight; R14 exposes Retry/Skip/Run again actions; R15 revalidates missing installed sets before start; R16 remains the capture permission/probe rule. Add Mac R21 for verified model installation plus first load, and Mac R22 for pending-note wakeup/model-independent Record; do not renumber the shared rules. Design §12 step 3 downloads the active note's engine first; step 6 Record never waits. Processing notes waiting for models keep all audio and automatically run after the needed engine becomes loadable. Retry download is a click, not an idle reconnect loop. R22 startup recovery requeues valid pending notes once. Every event/async callback is checked against its captured note/revision/generation. Live takes priority over final work without blocking capture or Stop.

- [ ] **1. Write failing scheduler/controller tests.** Add `recordDoesNotAwaitModels` with a suspended model promise, `currentEngineDownloadsBeforeOptionalSets`, `installedButLoadFailedIsNotReady`, `retryDownloadResumesAndThenLoads`, `installEventRunsPendingNotesOnce`, `launchRebuildsPendingQueue`, `staleLanguageInstallDoesNotSelectEngine`, `recordPreemptsFinalAndReleasesBeforeLive`, and `noTimerWhileWaitingForModel`. Fake model completion/order and await explicit continuations, not wall-clock sleeps. Start Record and Stop while the download remains suspended; assert capture start/Stop cutoff/saved processing happen and no ASR activity begins. Repeat the same installed event twice; count one admitted run.

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter 'ModelWorkQueueTests|TranscriptionQueueTests'
apps/mac/scripts/check-all.sh
```

Expected red before wiring: no queue or readiness state. Add host-controller tests using the capture plan's test target; no desktop input.

- [ ] **2. Add model work and final work scheduling.** Downloads are serialized here to give the note's required engine the whole first slot; generic SetupRunner may still run up to the configured number of independent steps. A new preferred engine preempts an optional transfer, retaining its Range prefix. First load checks cancellation before and after Core ML's synchronous construction, then releases its lease. `.ready` means both verified installation and successful first load. Catalog `.installed` alone never calls TranscriptionQueue.modelReady.

```swift
import Foundation
import DeliaSpeech
public enum ModelState:Sendable,Equatable {case queued,downloading,loading,ready,failed(String)}
public actor ModelWorkQueue {
    public typealias Action = @Sendable(String)async throws->Void
    private var pending:[String]=[],ready:Set<String>=[],versions:[String:Int]=[:],active:(String,UUID,Task<Void,Never>)?
    private var preferred:String?
    private let download:Action,load:Action,cancelDownload:@Sendable(String)async->Void
    private let changed:@Sendable(String,Int,ModelState)async->Void
    public init(download:@escaping Action,load:@escaping Action,cancelDownload:@escaping @Sendable(String)async->Void,
        changed:@escaping @Sendable(String,Int,ModelState)async->Void) {
        self.download=download;self.load=load;self.cancelDownload=cancelDownload;self.changed=changed
    }
    public func request(_ set:String) {
        guard !ready.contains(set),active?.0 != set,!pending.contains(set) else {return}
        pending.append(set);startNext()
    }
    public func prioritize(_ set:String) async {
        preferred=set
        if !ready.contains(set),active?.0 != set,!pending.contains(set) {pending.insert(set,at:0)}
        if let current=active,current.0 != set,!ready.contains(set) {current.2.cancel();await cancelDownload(current.0)}
        startNext()
    }
    @discardableResult public func invalidate(_ set:String)->Int {
        ready.remove(set);versions[set,default:0]+=1
        if active?.0==set {active?.2.cancel()}
        pending.removeAll{$0==set}
        return versions[set]!
    }
    private func startNext() {
        guard active==nil,!pending.isEmpty else {return}
        let index=preferred.flatMap{pending.firstIndex(of:$0)} ?? 0,set=pending.remove(at:index),ticket=UUID()
        versions[set,default:0]+=1;let generation=versions[set]!
        let task=Task(priority:.utility) {
            do {
                await changed(set,generation,.downloading);try await download(set);try Task.checkCancellation()
                await changed(set,generation,.loading);try await load(set);try Task.checkCancellation()
                await finished(set,ticket:ticket,generation:generation,result:.ready,preempted:false)
            } catch {
                let cancelled=Task.isCancelled || error is CancellationError
                await finished(set,ticket:ticket,generation:generation,result:.failed("model-load-or-download"),preempted:cancelled)
            }
        }
        active=(set,ticket,task)
    }
    private func finished(_ set:String,ticket:UUID,generation:Int,result:ModelState,preempted:Bool) async {
        guard active?.1==ticket else {return};active=nil
        guard versions[set]==generation else {startNext();return}
        if preempted {if !pending.contains(set) {pending.append(set)}}
        else {if result == .ready {ready.insert(set)};await changed(set,generation,result)}
        startNext()
    }
}
/// The only setup-load composition: ASR warm-up traverses DecoderPool's shared lane;
/// optional diarizer initialization requires the same coordinator as final diarization.
public struct ModelLoader:Sendable {
    public let pool:DecoderPool
    public let minimum:@Sendable(String)->Int
    public let isDiarizer:@Sendable(String)->Bool
    public let firstDiarizerLoad:@Sendable(String)async throws->Void
    public init(pool:DecoderPool,minimum:@escaping @Sendable(String)->Int,isDiarizer:@escaping @Sendable(String)->Bool,
        firstDiarizerLoad:@escaping @Sendable(String)async throws->Void) {
        self.pool=pool;self.minimum=minimum;self.isDiarizer=isDiarizer;self.firstDiarizerLoad=firstDiarizerLoad
    }
    public func load(_ set:String) async throws {
        if !isDiarizer(set) {try await pool.warm(set,minimum:minimum(set));return}
        let permit=try await pool.admission.acquire(.diarizer(set))
        do {try Task.checkCancellation();try await firstDiarizerLoad(set);try Task.checkCancellation();await pool.admission.release(permit)}
        catch {await pool.admission.release(permit);throw error}
    }
}
```

```swift
import Foundation
import DeliaSpeech
public struct ModelReady:Sendable,Equatable {public let set:String,generation:Int
    public init(set:String,generation:Int){self.set=set;self.generation=generation}}
public struct PendingTranscription:Sendable,Equatable {
    public let id:String,revision:Int,engineSet:String
    public init(id:String,revision:Int,engineSet:String){self.id=id;self.revision=revision;self.engineSet=engineSet}
}
public actor TranscriptionQueue {
    private var waitingFor:[String:Set<String>]=[:]
    private var pending:[PendingTranscription]=[],ready:[String:Int]=[:],blocked:[String:Int]=[:],completed=Set<String>(),liveActive=false
    private var active:(PendingTranscription,UUID,Task<Void,Never>)?
    private let run:@Sendable(PendingTranscription)async throws->Void
    private let failed:@Sendable(PendingTranscription,String)async->Void
    private let unavailable:@Sendable(PendingTranscription,ModelAvailabilityError)async->Int
    public init(run:@escaping @Sendable(PendingTranscription)async throws->Void,
        failed:@escaping @Sendable(PendingTranscription,String)async->Void,
        unavailable:@escaping @Sendable(PendingTranscription,ModelAvailabilityError)async->Int) {
        self.run=run;self.failed=failed;self.unavailable=unavailable
    }
    private func key(_ item:PendingTranscription)->String {item.id+":"+String(item.revision)}
    public func enqueue(_ request:PendingTranscription) {
        guard !completed.contains(key(request)),active?.0 != request,!pending.contains(request) else {return}
        pending.removeAll{$0.id==request.id};pending.append(request);startNext()
    }
    public func retry(_ request:PendingTranscription) {completed.remove(key(request));enqueue(request)}
    public func modelReady(_ event:ModelReady) {
        guard event.generation>(blocked[event.set] ?? -1),event.generation>(ready[event.set] ?? -1) else {return}
        ready[event.set]=event.generation;startNext()
    }
    public func modelUnavailable(_ set:String,generation:Int) {ready[set]=nil;blocked[set]=max(blocked[set] ?? -1,generation)}
    public func recordingChanged(active:Bool) {liveActive=active;if active {self.active?.2.cancel()} else {startNext()}}
    public func waitForFinalRelease() async {let task=active?.2;await task?.value}
    private func startNext() {
        guard active==nil,!liveActive,let index=pending.firstIndex(where:{Set([$0.engineSet]).union(waitingFor[key($0)] ?? []).allSatisfy{ready[$0] != nil}}) else {return}
        let item=pending.remove(at:index),ticket=UUID()
        let task=Task.detached(priority:.utility) {
            var requeue=false,done=false
            do {try await self.run(item);done=true}
            catch let error as ModelAvailabilityError {
                // Remove this cache *before* awaiting the second cache's invalidation.
                await self.park(item,set:error.set)
                let generation=await self.unavailable(item,error)
                await self.modelUnavailable(error.set,generation:generation);requeue=true
            } catch {
                if Task.isCancelled || error is CancellationError {requeue=true}
                else {await self.failed(item,"transcription-failed")}
            }
            await self.finished(item,ticket:ticket,requeue:requeue,done:done)
        }
        active=(item,ticket,task)
    }
    private func park(_ item:PendingTranscription,set:String) {ready[set]=nil;waitingFor[key(item),default:[]].insert(set)}
    private func finished(_ item:PendingTranscription,ticket:UUID,requeue:Bool,done:Bool) {
        guard active?.1==ticket else {return};active=nil
        if done {completed.insert(key(item))}
        if requeue,!pending.contains(where:{$0.id==item.id}) {pending.insert(item,at:0)}
        startNext()
    }
}
```

### Queue and worker regressions (Task 7, after both queue types exist)

`RevisionTests.swift` (complete file):

```swift
import Foundation
import Testing
import Synchronization
@testable import DeliaCore
@testable import DeliaNotes
import DeliaSpeech
import DeliaStore
private actor Signal {
    var open=false
    var waiters:[CheckedContinuation<Void,Never>]=[]
    func wait() async {if open{return};await withCheckedContinuation{waiters.append($0)}}
    func release(){open=true;let all=waiters;waiters=[];for w in all{w.resume()}}
}
private actor Counter {
    var value=0
    func increment(){value+=1}
}
// spec: recording R33 R34 setup R21
@Test func optionalDownloadCannotLoadDiarizerDuringRecording() async throws {
    let admission=ModelAdmission(),downloaded=Signal(),loaded=Counter()
    await admission.recordingChanged(true)
    let pool=DecoderPool(admission:admission,factory:{_ in TestDecoder()})
    let loader=ModelLoader(pool:pool,minimum:{_ in 4800},isDiarizer:{_ in true},firstDiarizerLoad:{_ in await loaded.increment()})
    let models=ModelWorkQueue(download:{_ in await downloaded.release()},load:{try await loader.load($0)},cancelDownload:{_ in},changed:{_,_,_ in})
    await models.request("diarizer");await downloaded.wait()
    let live=try await pool.acquire("ultra",priority:.userInitiated,live:true)
    #expect(await loaded.value==0)
    #expect(await admission.occupancy()==[.asr("ultra",live:true)])
    await pool.release(live);#expect(await loaded.value==0)
    await admission.recordingChanged(false)
    for _ in 0..<10000 {if await loaded.value==1{break};await Task.yield()}
    #expect(await loaded.value==1)
}
private final class TestDecoder:SpeechEngine,Sendable {
    let chunkPlan=ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)
    func decode(_ samples:[Float],at offset:Double) async->[TimedWord]? {[]}
}
// spec: setup R15 R21 R22 recording R22
@Test func parakeetDisappearingAfterReadyParksAndFreshReadyResumesExactlyOnce() async throws {
    let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let c=try SpeechConfig(json:Data(contentsOf:root.appending(path:"shared/config/speech.json")))
    let manifest=try ModelManifest(json:Data(contentsOf:root.appending(path:"shared/config/models-mac.json")))
    let installed=Mutex(false),attempts=Counter(),runs=Counter(),parked=Signal(),done=Signal(),invalidations=Counter()
    let empty=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    let pool=DecoderPool(factory:{_ in
        if installed.withLock({$0}) {return TestDecoder()}
        return try ParakeetEngine.load(modelsDir:empty,config:c,manifest:manifest)
    })
    let q=TranscriptionQueue(run:{_ in
        await attempts.increment()
        let lease=try await pool.acquire("parakeet-ultra-coreml",priority:.utility)
        await pool.release(lease);await runs.increment();await done.release()
    },failed:{_,_ in Issue.record("model missing was mapped to generic failure")},unavailable:{_,error in
        #expect(error == .unavailable("parakeet-ultra-coreml"));await invalidations.increment();await parked.release();return 2
    })
    let item=PendingTranscription(id:"1",revision:0,engineSet:"parakeet-ultra-coreml")
    await q.modelReady(ModelReady(set:item.engineSet,generation:1));await q.enqueue(item);await parked.wait()
    await q.waitForFinalRelease()
    await q.modelReady(ModelReady(set:item.engineSet,generation:1));await q.enqueue(item)
    #expect(await attempts.value==1);#expect(await runs.value==0)
    installed.withLock{$0=true}
    await q.modelReady(ModelReady(set:item.engineSet,generation:3));await q.modelReady(ModelReady(set:item.engineSet,generation:3))
    await done.wait();await q.waitForFinalRelease();await q.enqueue(item)
    #expect(await runs.value==1);#expect(await invalidations.value==1)
}
// spec: recording R12 R29 R35
@Test @MainActor func progressRejectsStaleGenerationAndSequence() {
    let model=ProgressModel(),a=RunToken(id:"1",generation:"old",languageRevision:0),b=RunToken(id:"1",generation:"new",languageRevision:1)
    model.expect(b)
    model.receive(RunProgress(token:a,sequence:99,stage:.diarizing,completed:10,total:10));#expect(model.value==nil)
    model.receive(RunProgress(token:b,sequence:2,stage:.transcribing(0,1),completed:2,total:3))
    model.receive(RunProgress(token:b,sequence:1,stage:.preparing,completed:0,total:0))
    #expect(model.value?.sequence==2)
}
private let lp=LiveParameters(intervalMs:250,maximumSeconds:6,minimumWindowSeconds:4,maximumLatencySeconds:6,pauseSeconds:0.4,minimumProgressSeconds:0.25,
    cutSearchSeconds:0.25,cutWindowSeconds:0.1,quietPeak:0.01,minimumInputSeconds:0.3,keepSeconds:30,blankRecoverySeconds:0.3)
// spec: recording R34 R35 speech R4
@Test func closedWindowsBoundedCutsAndResidualPadding() throws {
    try lp.validate()
    let speech=[Float](repeating:0.2,count:samples(6))
    #expect(liveDecision(start:0,audio:Array(speech.prefix(samples(5))),cursor:0,config:lp)==nil)
    let first=try #require(liveDecision(start:0,audio:speech,cursor:0,config:lp))
    #expect(first.start==0);#expect(first.end>=samples(5.75));#expect(first.end<=samples(6))
    let next=try #require(liveDecision(start:0,audio:speech+speech,cursor:first.end,config:lp))
    #expect(next.start==first.end);#expect(next.count<=samples(6))
    var transcript=LiveTranscript()
    let early=transcript.accept([TimedWord(text:"meeting",start:1,end:1.3)],window:first)
    #expect(transcript.accept([TimedWord(text:"duplicate",start:1,end:1.3)],window:first)==early)
    let later=transcript.accept([TimedWord(text:"today",start:7,end:7.3)],window:next)
    #expect(later.count==2);#expect(later[0]==early[0]);#expect(later[1].id>later[0].id)
    let noise=try #require(liveDecision(start:0,audio:[Float](repeating:0.002,count:samples(4)),cursor:0,config:lp));#expect(noise.silent)
    #expect(liveDecision(start:0,audio:[Float](repeating:0.2,count:samples(1))+[Float](repeating:0,count:samples(0.4)),cursor:0,config:lp)==nil)
    let pause=try #require(liveDecision(start:0,audio:[Float](repeating:0.2,count:samples(1))+[Float](repeating:0,count:samples(3)),cursor:0,config:lp));#expect(pause.end==samples(4))
    let residual=try #require(liveDecision(start:0,audio:[Float](repeating:0.2,count:50),cursor:0,config:lp,flush:true))
    #expect(residual.count==50);#expect(padded([Float](repeating:0.2,count:50),to:samples(lp.minimumInputSeconds)).count==4800)
}
// spec: note R2 recording R29
@Test func schemaTwoReadsOneRejectsExtensionsAndPreservesFutureBytes() throws {
    var n=StoredNote(header:NoteHeader(id:"1",title:"t",startMs:0,startLocal:"t"));n.header.schemaVersion=1
    let old=try NoteCodec.encode(n,limit:262144);#expect(try NoteCodec.decode(old)==n)
    n.header.languageRevision=0
    #expect(throws:NoteFileError.self){try NoteCodec.encode(n,limit:262144)}
    n.header.schemaVersion=2;n.header.runGeneration="ABC-def";n.header.runSequence=0
    #expect(try NoteCodec.decode(NoteCodec.encode(n,limit:262144))==n)
    n.header.languageRevision = -1;#expect(throws:NoteFileError.self){try NoteCodec.encode(n,limit:262144)}
    let future=Data(#"{"header":{"schemaVersion":3,"unknown":0.5},"body":[]}"#.utf8)
    #expect(throws:NoteFileError.newer){try NoteCodec.decode(future)}
}
// spec: recording R34 R35; no wall-clock sleeps, real worker + serialized decoder lane.
@Test func injectedClockWaitsForMaximumAndStopsWithoutLatePublication() async throws {
    let time=Mutex(0.0),published=Mutex(0)
    final class ClockDecoder:SpeechEngine,Sendable {
        let chunkPlan=ChunkPlan(maxSamples:100800,quietWindow:1600,search:4000)
        let calls=Mutex([Int]())
        func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {calls.withLock{$0.append(audio.count)};return [TimedWord(text:"meeting",start:offset,end:offset+0.2)]}
    }
    let decoder=ClockDecoder(),pool=DecoderPool(factory:{_ in decoder})
    let clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=deadline}})
    let inputs=LiveInputs(read:{_ in let count=samples(time.withLock{$0});return TranscriptionSlice(start:0,samples:[Float](repeating:0.2,count:count))},
        current:{time.withLock{$0}<6.1},publish:{_,_ in published.withLock{$0+=1}},gap:{_,_ in Issue.record("unexpected gap")})
    let p=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
    try await runLive(pool:pool,key:"ultra",sources:[.microphone,.system],config:lp,transcript:p,progress:LiveProgress(),inputs:inputs,clock:clock)
    #expect(published.withLock{$0}==2);#expect(decoder.calls.withLock{$0.allSatisfy{$0>=4800 && $0<=96000}})
    #expect(await pool.admission.occupancy().isEmpty)
}

// spec: recording R34 speech R4
@Test func blankRecoveryIsOneClosedWindowRetryAndThenProgresses() async throws {
    let time=Mutex(0.0),published=Mutex(0),gaps=Mutex(0)
    final class BlankDecoder:SpeechEngine,Sendable {
        let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000)
        let calls=Mutex([(Int,Double)]())
        func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
            let n=calls.withLock{$0.append((audio.count,offset));return $0.count}
            return n==2 ? [TimedWord(text:"recovered",start:offset,end:offset+0.2)]:[]
        }
    }
    let decoder=BlankDecoder(),pool=DecoderPool(factory:{_ in decoder})
    let clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=deadline}})
    let inputs=LiveInputs(read:{_ in TranscriptionSlice(start:0,samples:[Float](repeating:0.2,count:samples(time.withLock{$0})))},
        current:{time.withLock{$0}<12.1},publish:{_,_ in published.withLock{$0+=1}},gap:{_,_ in Issue.record("blank is not a buffer overrun")},blank:{_,n in gaps.withLock{$0+=n}})
    let p=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
    let progress=LiveProgress()
    try await runLive(pool:pool,key:"ultra",sources:[.microphone],config:lp,transcript:p,progress:progress,inputs:inputs,clock:clock)
    let calls=decoder.calls.withLock{$0}
    #expect(calls.count==4);#expect(calls[0].1==calls[1].1);#expect(calls[2].1==calls[3].1)
    #expect(calls[1].0-calls[0].0==4800);#expect(calls[2].1>=Double(calls[0].0)/16000)
    #expect(published.withLock{$0}==1);#expect(gaps.withLock{$0}>0);#expect(await progress.cursor(.microphone)>samples(11))
}
```

- [ ] **3. Wire exact step effects with the complete code below.** `model-steps-mac.json` contains the selected set IDs and download/load step mapping. Keep capture's permission steps. ModelWorkQueue owns installation then first load; SetupModelBridge buffers a result until its step has actually started, rejects older generations and clears a previous failed result on Retry. A `.ready` event means both verified download and admitted first load. ASR warm-up always uses DecoderPool.decode's serialized lane; an optional diarizer first load waits for the same shared admission as final diarization. The suspended-download regression proves that recording blocks that residency even after download completes.

At launch revalidate previously completed model steps once; rerun missing sets through the existing SetupRunner events. During recording, request/prioritize the saved note's engine, not the UI locale. Missing/load-failed outcomes invalidate ModelWorkQueue and TranscriptionQueue readiness, retain processing and audio, expose a Retry click, and accept only a fresh successful generation. The normal Parakeet regression deletes/misses its model between ready and acquire and counts exactly one resumed run. No retry timer or automatic failed-load loop is added.

- [ ] **4. Integrate capture without exposing its mutable session.** Add callbacks at existing state transitions: after successful Record enrollment, call `captureStarted(id:generation:read:)`; its implementation stores only `@Sendable (CaptureSource) async throws -> TranscriptionSlice`, copying `start`/`samples` from `session.live`. On Pause/Resume call `capturePaused(Bool)`. In Stop, capture the existing continuous-clock cutoff first, synchronously invalidate the live generation, then await capture.finish as before; call `captureFinished(ResumeCandidate)` only after its processing save. Callbacks may schedule work; Record/Stop never await model work.

While recording is active, TranscriptionQueue cancels a final worker and waits for its existing decode to return and lease to release **before** loading live models; recording itself continues into WAV/live buffer. Cancellation preserves processing and requeues the run from the start after Stop. During a recording this version defers other final runs rather than loading ASR and a diarizer together; document this Mac resource policy and measure it. `waitForFinalRelease` is called only by the live-start task, never by the capture start/Stop path. Before that wait and after every await, check capture generation plus persisted language revision; a late model load cannot revive stopped live work.

The queue's run closure reloads the note, compares request.revision, verifies all WAVs and readiness again, then runs `.stopped`. If engine files disappeared, call modelUnavailable, keep the note processing/pending and wait for a **new** verified ready event; do not repeatedly enqueue a failing load. If a recorded WAV disappeared after admission, mark the current processing note failed/audio-missing, preserve old lines, retain surviving WAVs and offer only appropriate recovery. A stale request is discarded. Failed callbacks never mark a newer revision failed.

- [ ] **5. Save docs and strings with behavior.** Setup docs give current Mac download/load step definitions and pending/retry flow. Recording docs state model-independent capture and deferred final work while recording. Privacy docs list only model transfers. Regenerate strings with capture's Mac-only scopes and assert `git diff -- apps/windows` is empty. No calendar/provider setup steps are introduced.

- [ ] **Verify and commit.** Regenerate the docs index, run both full gates, then stage only this task's paths. Expected: both commands exit 0; the commit succeeds with no trailer. A failed gate stops the commit.

```bash
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaKit apps/mac/App apps/mac/AppTests apps/mac/project.yml apps/mac/scripts/check-capture-controller.py shared/config/setup.json shared/config/model-steps-mac.json shared/strings/catalog.json apps/mac/App/Generated docs/architecture/configuration.md docs/specs/setup.md docs/specs/recording.md docs/specs/models.md docs/platforms/mac.md docs/architecture/privacy.md docs/README.md
git commit -m 'Resume pending Mac notes after model setup'
```

### Complete capture/setup/application wiring for Task 7

These are additions to commit **f3cd812**, not replacements from plan 2 text. Keep the current permission steps, `willStart`/`didFinishStarting`/`didBecomeIdle` hooks, deferred rechecks, `incompleteSessions` cleanup retry, `stopCapture` ownership and `CaptureResult.isComplete` gating. Preserve every current capture, store, startup and probe test. The app creates one shared DecoderPool/admission and injects it into setup, live and final work.

`TranscriptionCoordinator.swift` (complete file):

```swift
import Foundation
import DeliaCore
import DeliaAudio
import DeliaSpeech
import DeliaStore
/// App-owned composition; callbacks do no model work on the Record/Stop stack.
@MainActor public final class TranscriptionCoordinator {
    public let store:NoteStore,pool:DecoderPool
    private var parameters:RunParameters
    private let liveConfig:LiveParameters,budget:Int64
    private let download:ModelWorkQueue.Action,cancelDownload:@Sendable(String)async->Void,loader:ModelLoader
    private let diarizer:@Sendable()throws->any DiarizationEngine
    private let speakerNames:[NoteSpeaker]
    private let saved:@MainActor (StoredNote)->Void,progress:@MainActor (RunProgress)->Void
    private let retained:@MainActor (RetentionUpdate)->Void,modelState:@MainActor (String,Int,ModelState)->Void
    private let liveClock:LiveClock
    private var liveDrain:Task<Void,Never>?
    private var transition:Task<Void,Never>?
    private var liveTask:Task<Void,Never>?,epoch=UUID(),recordingID:String?,captureGeneration="",revision=0
    private var reader:(@Sendable(CaptureSource)async throws->TranscriptionSlice)?
    public var runStarted:@MainActor (RunToken)->Void = {_ in}
    public var liveGap:@MainActor (CaptureSource,Int)->Void = {_,_ in}
    private var liveViewVisible=false,acceptsLive=false
    private var checkpoint=LiveProgress(),liveSequence=0,paused=false,ready=Set<String>()
    public lazy var queue=TranscriptionQueue(run:{[weak self] request in
        guard let self else {throw CancellationError()};try await self.process(request)
    },failed:{[weak self] request,_ in
        guard let self else{return};await self.noteFailed(request)
    },unavailable:{[weak self] request,error in
        guard let self else{return 0};return await self.invalidate(request,error:error)
    })
    public lazy var models=ModelWorkQueue(download:download,load:{[loader] in try await loader.load($0)},cancelDownload:cancelDownload,
        changed:{[weak self] set,generation,state in await self?.modelChanged(set,generation:generation,state:state)})
    public init(store:NoteStore,pool:DecoderPool,parameters:RunParameters,live:LiveParameters,budget:Int64,
        download:@escaping ModelWorkQueue.Action,cancelDownload:@escaping @Sendable(String)async->Void,loader:ModelLoader,
        diarizer:@escaping @Sendable()throws->any DiarizationEngine,speakerNames:[NoteSpeaker],
        saved:@escaping @MainActor (StoredNote)->Void,progress:@escaping @MainActor (RunProgress)->Void,
        retained:@escaping @MainActor (RetentionUpdate)->Void,modelState:@escaping @MainActor (String,Int,ModelState)->Void,liveClock:LiveClock = .continuous()) {
        self.liveClock=liveClock
        self.store=store;self.pool=pool;self.parameters=parameters;liveConfig=live;self.budget=budget
        self.download=download;self.cancelDownload=cancelDownload;self.loader=loader;self.diarizer=diarizer
        self.speakerNames=speakerNames;self.saved=saved;self.progress=progress;self.retained=retained;self.modelState=modelState
    }
    public var waiting:@MainActor (String,Bool)->Void = {_,_ in}
    /// Plan 4 sends the OR of recording-note inspector visibility and island hover-card visibility.
    /// Default false; opening a window or selecting a note alone is not live demand.
    public func setLiveViewVisible(_ visible:Bool) {
        guard liveViewVisible != visible else {return}
        liveViewVisible=visible;cancelLive()
        if visible {requestLive()}
    }
    private func requestLive() {
        guard let id=recordingID else {return};let expected=epoch
        Task {
            await transition?.value
            guard current(expected,id:id) else {return};await restartLive()
        }
    }
    public func separationEnabled(_ value:Bool){parameters.needsDiarization=value}
    public func recovered(_ values:[ResumeCandidate]) {for value in values {captureFinished(value)}}
    public func captureRequested() {
        stopAccepting();changeRecording(true)
    }
    private func changeRecording(_ active:Bool) {
        let previous=transition
        transition=Task {await previous?.value;await pool.admission.recordingChanged(active);await queue.recordingChanged(active:active)}
    }
    public func captureStarted(id:String,generation:String,read:@escaping @Sendable(CaptureSource)async throws->TranscriptionSlice) {
        stopAccepting();recordingID=id;captureGeneration=generation;reader=read;checkpoint=LiveProgress();liveSequence=0;paused=false
        acceptsLive=true;requestLive()
    }

    /// Called synchronously after the capture controller reads its Stop tick.
    public func stopAccepting(){acceptsLive=false;cancelLive()}
    private func cancelLive(){
        epoch=UUID();let previous=liveDrain,task=liveTask;task?.cancel();liveTask=nil
        if task != nil {liveDrain=Task{await previous?.value;await task?.value}}
    }
    public func drainLive() async {await liveDrain?.value}
    public func captureEnded() {
        stopAccepting();recordingID=nil;reader=nil
        changeRecording(false)
    }
    public func captureFinished(_ value:ResumeCandidate) {
        waiting(value.id,!ready.contains(parameters.engineKey))
        Task {
            guard let note=try? await store.load(value.id),note.header.status == .processing else{return}
            await queue.enqueue(PendingTranscription(id:value.id,revision:note.header.languageRevision ?? 0,engineSet:parameters.engineKey))
            await models.prioritize(parameters.engineKey)
        }
    }
    public func capturePaused(_ value:Bool){paused=value;cancelLive();if !value {requestLive()}}
    public func retryModels(_ set:String){Task{await models.request(set)}}
    public func setLanguage(id:String,to language:MeetingLanguage) async throws {
        let note=try await store.load(id)
        let updated=try await store.setLanguage(id,expectedRevision:note.header.languageRevision ?? 0,to:language)
        saved(updated)
        if recordingID==id {revision=updated.header.languageRevision ?? 0;cancelLive();requestLive()}
    }
    public func accept(id:String,purpose:RunPurpose) async throws {
        guard ready.contains(parameters.engineKey) else {throw ModelAvailabilityError.unavailable(parameters.engineKey)}
        let (_,note)=try await store.beginRun(id,generation:UUID().uuidString,purpose:purpose,length:{try recordedSampleCount($0)})
        saved(note)
        await queue.retry(PendingTranscription(id:id,revision:note.header.languageRevision ?? 0,engineSet:parameters.engineKey))
    }
    private func modelChanged(_ set:String,generation:Int,state:ModelState) async {
        modelState(set,generation,state)
        if state == .ready {ready.insert(set);await queue.modelReady(ModelReady(set:set,generation:generation));await restartLive()}
        else {ready.remove(set)}
    }
    private func invalidate(_ request:PendingTranscription,error:ModelAvailabilityError) async->Int {
        waiting(request.id,true);ready.remove(error.set);let generation=await models.invalidate(error.set)
        modelState(error.set,generation,.failed(error == .unavailable(error.set) ? "model-unavailable":"model-load-failed"))
        return generation
    }
    private func noteFailed(_ request:PendingTranscription) async {
        guard let note=try? await store.load(request.id),(note.header.languageRevision ?? 0)==request.revision else{return}
        // NoteRunner persists actual pipeline failures. A stale/deleted request never damages another revision.
        saved(note)
    }
    private func process(_ request:PendingTranscription) async throws {
        let note=try await store.load(request.id)
        waiting(request.id,false)
        guard (note.header.languageRevision ?? 0)==request.revision else{return}
        let io=RunIO(length:{try recordedSampleCount($0)},read:{try readWav($0,offset:$1,count:$2)},diarize:{[diarizer] url,total,progress in
            let engine=try diarizer()
            return try await engine.diarize(total:total,read:{try readWav(url,offset:$0,count:$1)},progress:progress)
        },sweep:{[store,budget] in try await store.sweepAvailability(budget:budget)},publish:{[weak self] note in
            await self?.publishCurrent(note)
        },started:{[weak self] token in await self?.runStarted(token)},progress:{[weak self] value in await self?.publishProgress(value)},retention:{[weak self] values in await self?.retained(values)})
        try await NoteRunner(store:store,pool:pool).run(id:request.id,purpose:.stopped,parameters:parameters,io:io,expected:RunExpectation(note.header))
    }
    private func publishCurrent(_ note:StoredNote) async {
        guard let latest=try? await store.load(note.header.id),latest.header.runGeneration==note.header.runGeneration,
              latest.header.languageRevision==note.header.languageRevision else{return};saved(latest)
    }
    private func publishProgress(_ event:RunProgress) async {
        guard (try? await store.runIsCurrent(event.token))==true else{return};progress(event)
    }
    private func current(_ expected:UUID,id:String)->Bool {epoch==expected && recordingID==id && !paused && acceptsLive && liveViewVisible}
    private func restartLive() async {
        if let id=recordingID {waiting(id,!ready.contains(parameters.engineKey))}
        guard liveTask==nil,liveViewVisible,acceptsLive,!paused,ready.contains(parameters.engineKey),let id=recordingID,let reader else{return}
        let expected=epoch,capture=captureGeneration
        guard let note=try? await store.load(id),current(expected,id:id),liveTask==nil else{return}
        revision=note.header.languageRevision ?? 0;let language=revision,checkpoint=checkpoint
        let inputs=LiveInputs(read:reader,current:{[weak self] in await self?.current(expected,id:id) ?? false},publish:{[weak self] source,lines in
            guard let self else {throw CancellationError()}
            try await self.publishLive(lines,source:source,expected:expected,id:id,capture:capture,language:language)
        },gap:{[weak self] source,count in await self?.liveGap(source,count)})
        liveTask=Task(priority:.userInitiated) {
            await queue.waitForFinalRelease()
            guard current(expected,id:id) else{return}
            do {try await runLive(pool:pool,key:parameters.engineKey,sources:CaptureSource.allCases,config:liveConfig,
                transcript:parameters.transcript,progress:checkpoint,inputs:inputs,clock:liveClock,catchUp:true)}
            catch is CancellationError {}
            catch let error as ModelAvailabilityError {_ = await invalidate(PendingTranscription(id:id,revision:language,engineSet:parameters.engineKey),error:error)}
            catch {modelState(parameters.engineKey,language,.failed("live-decode-failed"))}
            if epoch==expected {liveTask=nil}
        }
    }
    private func publishLive(_ lines:[NoteLine],source:CaptureSource,expected:UUID,id:String,capture:String,language:Int) async throws {
        guard current(expected,id:id),revision==language else {throw CancellationError()}
        liveSequence+=1;let sequence=liveSequence
        let note=try await store.replaceLive(id,captureGeneration:capture,languageRevision:language,sequence:sequence,
            source:source,lines:lines,speakers:speakerNames)
        guard current(expected,id:id),revision==language,let note else{return};saved(note)
    }
}
```

`RecordingController.swift`: incremental patch against f3cd812; all unshown code and tests stay:

```diff
--- a/apps/mac/App/RecordingController.swift
+++ b/apps/mac/App/RecordingController.swift
@@ -1,6 +1,7 @@
 import DeliaAudio
 import DeliaCore
 import DeliaStore
+import DeliaNotes
 import Foundation
 import Observation
 import Darwin
@@ -9,7 +10,7 @@
 @MainActor @Observable final class RecordingController {
     enum State { case idle, starting, recording, stopping }
     private(set) var state: State = .idle {
-        didSet { if state == .idle && oldValue != .idle { didBecomeIdle?() } }
+        didSet { if state == .idle && oldValue != .idle { didBecomeIdle?(); captureEnded() } }
     }
     var didBecomeIdle: (() -> Void)?
     var willStart: (() -> Void)?
@@ -21,6 +22,7 @@
     private var note: StoredNote?
     private var session: CaptureSession?
     private var incompleteSessions: [CaptureSession] = []
+    private var explicitlyPaused=false
     private var stopTick: UInt64?
     private(set) var generation = ""
     private var sequence = 0
@@ -28,6 +30,14 @@
     let store: NoteStore
     let config: CaptureConfig
     let name: String
+    var captureRequested:()->Void = {}
+    var captureStarted:(String,String,@escaping @Sendable(CaptureSource)async throws->TranscriptionSlice)->Void = {_,_,_ in}
+    var captureFinished:(ResumeCandidate)->Void = {_ in}
+    var captureEnded:()->Void = {}
+    var capturePaused:(Bool)->Void = {_ in}
+    var stopAccepting:()->Void = {}
+    var recovered:([ResumeCandidate])->Void = {_ in}
+    var retentionChanged:([AudioAvailability])->Void = {_ in}
     var allowed: () -> Set<CaptureSource> = { [] }
     // Injectable boundaries let tests hold a successful close or a store reply, without desktop input.
     var configure: @Sendable (CaptureSession) async -> Void = { _ in }
@@ -45,13 +55,16 @@
         let codes = Set(retention.failures.map(\.code)).sorted()
         for code in codes { log.error("\(code, privacy: .public)") }
         if !codes.isEmpty { message = S.errorUnexpected(codes.joined(separator: ", ")) }
+        retentionChanged(try await store.availability(after: retention))
+        recovered(pending)
     }
     func record() {
         guard state == .idle else { return }
         let clock = CaptureClock(), startMs = nowMs(), token = UUID().uuidString
         generation = token; sequence = 0; note = nil; snapshots = []
-        state = .starting; message = ""; stopTick = nil
+        state = .starting; message = ""; stopTick = nil; explicitlyPaused=false
         willStart?()
+        captureRequested()
         Task { await begin(clock: clock, startMs: startMs, token: token) }
     }
     private func current(_ token: String, id: String? = nil) -> Bool {
@@ -98,7 +111,13 @@
                 guard current(token, id: id), state != .stopping else { return }
                 session = nil; note = nil; lastID = nil; state = .idle; message = S.captureNoSource(); return
             }
-            if let tick = stopTick { await finish(at: tick) } else { state = .recording }
+            if let tick = stopTick { await finish(at: tick) } else {
+                state = .recording
+                captureStarted(id, token, { source in
+                    let value = try await capture.live(source)
+                    return TranscriptionSlice(start:value.start,samples:value.samples)
+                })
+            }
         } catch {
             guard current(token) else { return }
             if let session { _ = try? await stopCapture(session, at: stopTick ?? mach_continuous_time()) }
@@ -125,6 +144,7 @@
     func stop() {
         let tick = mach_continuous_time() // spec: recording R13: before any wait
         guard state == .starting || state == .recording else { return }
+        stopAccepting()
         stopTick = tick
         if session != nil { state = .stopping; Task { await finish(at: tick) } }
     }
@@ -166,22 +186,25 @@
             }
             guard current(token, id: id) else { return }
             note = saved; lastID = saved.header.id
-            if saved.header.status == .processing { pending.append(ResumeCandidate(id: id, endMs: end)) }
+            if saved.header.status == .processing { let candidate = ResumeCandidate(id: id, endMs: end); pending.append(candidate); captureFinished(candidate) }
             message = complete ? S.capturePending() : S.captureSaveFailed()
         } catch { if current(token, id: id) { message = S.captureSaveFailed() } }
         guard current(token, id: id) else { return }
         session = nil; state = .idle
     }
     func permissionsChanged(_ sources: Set<CaptureSource>) { if let session { Task { await session.setPermissions(sources) } } }
-    func willSleep() { if let session { Task { await session.willSleep() } } }
+    func willSleep() { capturePaused(true); if let session { Task { await session.willSleep() } } }
     func didWake() {
         guard let session else { return }
         let token = generation
         Task {
-            do { try await session.didWake() }
+            do { try await session.didWake(); if current(token), self.session === session, !explicitlyPaused { capturePaused(false) } }
             catch { if current(token), self.session === session { message = S.captureSaveFailed() } }
         }
     }
-    func pauseForCheck() async { await session?.pause() }
-    func resumeForCheck() async throws { try await session?.resume() }
+    func pauseForCheck() async { explicitlyPaused=true; capturePaused(true); await session?.pause() }
+    func resumeForCheck() async throws {
+        guard let capture=session else {return};let token=generation
+        if try await capture.resume(), current(token), session === capture {explicitlyPaused=false;capturePaused(false)}
+    }
 }
```

`SetupModelBridge.swift` (complete file):

```swift
import Foundation
import DeliaCore
import DeliaNotes
public struct ModelStep:Decodable,Sendable {public let id:String,set:String,load:Bool}
@MainActor public final class SetupModelBridge {
    private let availability:@MainActor (String,ModelState)->Void
    private let steps:[ModelStep],request:@MainActor (String)->Void,event:@MainActor (SetupEvent)->Void
    private var latest:[String:(Int,ModelState)]=[:],running:Set<String>=[]
    public init(steps:[ModelStep],request:@escaping @MainActor (String)->Void,event:@escaping @MainActor (SetupEvent)->Void,availability:@escaping @MainActor (String,ModelState)->Void = {_,_ in}) {
        self.steps=steps;self.request=request;self.event=event;self.availability=availability
    }
    public func start(_ id:String)->Bool {
        guard let step=steps.first(where:{$0.id==id}) else{return false}
        if case .failed = latest[step.set]?.1 {latest.removeValue(forKey:step.set)}
        running.insert(id);request(step.set);flush(step.set);return true
    }
    public func changed(_ set:String,generation:Int,state:ModelState) {
        guard generation >= (latest[set]?.0 ?? -1) else{return}
        latest[set]=(generation,state);availability(set,state);flush(set)
    }
    private func flush(_ set:String) {
        guard let (_,state)=latest[set] else{return}
        for step in steps where step.set==set && running.contains(step.id) {
            let result:SetupEvent?
            switch state {
            case .ready:result = .finished(step.id)
            case .loading where !step.load:result = .finished(step.id)
            case .failed(let code):result = .failed(step.id,S.setupFailDownload(code))
            default:result=nil
            }
            if let result {running.remove(step.id);event(result)}
        }
    }
}
```

`SetupController.swift`: incremental patch against f3cd812; all unshown code and tests stay:

```diff
--- a/apps/mac/App/SetupController.swift
+++ b/apps/mac/App/SetupController.swift
@@ -1,6 +1,7 @@
 // The guided setup's executor (docs/specs/setup.md, design 7.11): the Mac's step list, what each step does and saving
 // the state after every event. `SetupRunner` decides which step starts; this runs it and reports back.
 
+import DeliaNotes
 import DeliaAudio
 import DeliaCore
 import DeliaStore
@@ -25,7 +26,7 @@
 @Observable
 final class SetupController {
     /// Every Mac step in definition order; a new step goes here and into `run`.
-    private static let steps = [
+    private static let baseSteps = [
         StepDef(id: "os-version", needsUser: false, dependsOn: []),
         StepDef(id: "disk-space", needsUser: false, dependsOn: []),
         StepDef(id: "mic-test", needsUser: true, dependsOn: []),
@@ -35,6 +36,9 @@
     /// Whether setup was complete at launch, before any step ran: if not, the window opens on Setup (R13).
     let completeAtLaunch: Bool
     private var runner: SetupRunner
+    private let modelSteps:[ModelStep]
+    private var modelHealth:[String:ModelState]=[:]
+    var modelRetry:((String)->Void)?
     private let dir: DataDir
     private let config: SetupConfig
     /// False when the saved state could not be read at launch: saving would lose its done and skipped steps, so this
@@ -42,7 +46,7 @@
     private let writable: Bool
 
     /// The runner over the saved state (R7); it fails only on an invalid step list (R10).
-    init(dir: DataDir, config: SetupConfig) throws {
+    init(dir: DataDir, config: SetupConfig, modelSteps: [ModelStep] = []) throws {
         var saved: [String: StepState] = [:]
         var writable = true
         do {
@@ -52,19 +56,36 @@
             log.error("could not read the setup state, so this launch does not save it: \(code, privacy: .public)")
             writable = false
         }
-        let runner = try SetupRunner(steps: Self.steps, maxParallel: config.maxParallel, saved: saved)
+        let steps = Self.baseSteps + modelSteps.map { step in
+            StepDef(id:step.id,needsUser:false,dependsOn:step.load ? modelSteps.filter{$0.set==step.set && !$0.load}.map(\.id):["disk-space"])
+        }
+        let runner = try SetupRunner(steps: steps, maxParallel: config.maxParallel, saved: saved)
         completeAtLaunch = runner.isComplete
+        self.modelSteps=modelSteps
         self.runner = runner
         self.dir = dir
         self.config = config
         self.writable = writable
     }
 
-    var states: [(String, StepState)] { runner.states }
-    var isComplete: Bool { runner.isComplete }
+    func modelAvailability(_ set:String,state:ModelState) {modelHealth[set]=state}
+    var states: [(String, StepState)] {
+        runner.states.map { id,state in
+            guard let set=modelSteps.first(where:{$0.id==id})?.set,let health=modelHealth[set] else {return (id,state)}
+            switch health {
+            case .failed(let code):return (id,.failed(S.setupFailDownload(code)))
+            case .downloading,.loading,.queued:
+                return (id,state == .done ? .running:state)
+            case .ready:return (id,state)
+            }
+        }
+    }
+    var isComplete: Bool { states.allSatisfy { $0.1 == .done || $0.1 == .skipped } }
     /// The steps that are done or skipped (R8).
-    var done: Int { runner.states.count(where: { $0.1 == .done || $0.1 == .skipped }) }
+    var done: Int { states.count(where: { $0.1 == .done || $0.1 == .skipped }) }
 
+    var modelStart: ((String)->Bool)?
+    func modelEvent(_ event:SetupEvent){apply(event)}
     var permissionCheck: (() -> Void)?
     func permissionChanged(_ source: CaptureSource, state: PermissionController.State) {
         let id = source == .microphone ? "mic-test" : "system-audio-test"
@@ -76,8 +97,16 @@
         }
     }
     func start() { apply(.start) }
-    func retry(_ id: String) { apply(.retry(id)) }
-    func skip(_ id: String) { apply(.userSkipped(id)) }
+    func retry(_ id: String) {
+        if let set=modelSteps.first(where:{$0.id==id})?.set,case .failed = modelHealth[set] {
+            modelHealth[set] = .queued
+            // Reset a failed *initial* step; completed steps keep their durable history.
+            apply(.retry(id));modelRetry?(set);return
+        }
+        apply(.retry(id))
+    }
+    var modelSkipped:((String)->Void)?
+    func skip(_ id: String) { apply(.userSkipped(id));modelSkipped?(id) }
     func rerun(_ id: String) {
         apply(.rerun(id))
         if id == "mic-test" || id == "system-audio-test" { permissionCheck?() }
@@ -95,6 +124,7 @@
             }
         }
         for case .startStep(let id) in effects {
+            if modelStart?(id)==true {continue}
             Task { apply(await Self.run(id, dir: dir, config: config)) }
         }
     }
```

`TranscriptionApp.swift` (complete file):

```swift
import Foundation
import Observation
import DeliaCore
import DeliaStore
import DeliaAudio
import DeliaSpeech
import DeliaNet
import DeliaNotes
struct ModelStepConfig:Decodable {let steps:[ModelStep]}
struct StorageSettings:Decodable {let heldAttempts:Int,heldRetryMs:Int}
struct TransferSettings:Decodable {
    struct Mac:Decodable {let writeBufferBytes:Int}
    let connectTimeoutSeconds:Double,readTimeoutSeconds:Double,maxRedirects:Int,userAgent:String
    let mac:Mac
    func config(storage:StorageSettings)->DownloadConfig {
        .init(connectSeconds:connectTimeoutSeconds,readSeconds:readTimeoutSeconds,redirects:maxRedirects,
              bufferBytes:mac.writeBufferBytes,renameAttempts:storage.heldAttempts,renameRetryMs:storage.heldRetryMs,userAgent:userAgent)
    }
}
@MainActor @Observable final class TranscriptionApp {
    let coordinator:TranscriptionCoordinator
    let transcript=TranscriptModel(),progress=ProgressModel()
    private(set) var retentionFailures:[String]=[]
    private(set) var availability:[String:Bool]=[:]
    private(set) var gaps:[CaptureSource:Int]=[:]
    private var bridge:SetupModelBridge?
    private var lastSequence=0
    var atBottom=true
    var anchor:ViewportAnchor?
    init(store:NoteStore,models:URL,settings:TranscriptionSettings,speech:Data,manifestData:Data,
        transfer:TransferSettings,storage:StorageSettings,steps:[ModelStep],recording:RecordingController,setup:SetupController) throws {
        let config=try SpeechConfig(json:speech).withParakeet(version:settings.variant)
        let manifest=try ModelManifest(json:manifestData),me=S.notesSpeakerMe(),others=S.notesSpeakerOthers()
        let parameters=try settings.parameters(speechData:speech,me:me,person:{S.notesSpeakerPerson(String($0))})
        let pool=DecoderPool(factory:{_ in try ParakeetEngine.load(modelsDir:models,config:config,manifest:manifest)})
        try FileManager.default.createDirectory(at:models,withIntermediateDirectories:true)
        let downloader=ModelDownloader(root:models,config:transfer.config(storage:storage))
        let catalog=try ModelCatalog(json:manifestData,root:models,downloader:downloader,installed:{_ in})
        let engine=SherpaDiarizationEngine(modelsDir:models,manifest:manifest,set:settings.diarizerSet,parameters:settings.diarization,threads:settings.threads,clusterDistance:settings.clusterDistance)
        let loader=ModelLoader(pool:pool,minimum:{_ in samples(settings.live.minimumInputSeconds)},isDiarizer:{$0==settings.diarizerSet},
            firstDiarizerLoad:{_ in try await engine.prepare()})
        // A relay breaks initialization cycles without giving model actors ownership of the app.
        let relay=AppRelay()
        coordinator=TranscriptionCoordinator(store:store,pool:pool,parameters:parameters,live:settings.live,budget:settings.retentionBytes,
            download:{set in try await catalog.verifyAndInstall(set:set,progress:{_,_ in})},cancelDownload:{await catalog.cancel(set:$0)},
            loader:loader,diarizer:{engine},speakerNames:liveSpeakers(me:me,others:others),
            saved:{relay.owner?.receive($0)},progress:{relay.owner?.receive($0)},retained:{relay.owner?.retention($0.availability);relay.owner?.retentionFailures=$0.failures.map(\.code)},
            modelState:{set,generation,state in relay.owner?.bridge?.changed(set,generation:generation,state:state)})
        relay.owner=self
        bridge=SetupModelBridge(steps:steps,request:{[weak self] in self?.coordinator.retryModels($0)},event:{[weak setup] in setup?.modelEvent($0)},
            availability:{[weak setup] set,state in setup?.modelAvailability(set,state:state)})
        setup.modelRetry={[weak self] in self?.coordinator.retryModels($0)}
        setup.modelStart={[weak self] in self?.bridge?.start($0) ?? false}
        recording.captureRequested={[weak self] in self?.coordinator.captureRequested()}
        recording.captureStarted={[weak self] id,generation,read in self?.coordinator.captureStarted(id:id,generation:generation,read:read)}
        recording.stopAccepting={[weak self] in self?.coordinator.stopAccepting()}
        recording.captureFinished={[weak self] in self?.coordinator.captureFinished($0)}
        recording.captureEnded={[weak self] in self?.coordinator.captureEnded()}
        recording.capturePaused={[weak self] in self?.coordinator.capturePaused($0)}
        recording.recovered={[weak self] in self?.coordinator.recovered($0)}
        recording.retentionChanged={[weak self] in self?.retention($0)}
        coordinator.waiting={[weak self] id,value in
            guard let self,self.transcript.noteID==id else{return};self.lastSequence+=1
            self.transcript.pending(value,stamp:.init(noteID:id,epoch:self.transcript.epoch,sequence:self.lastSequence))
        }
        setup.modelSkipped={[weak self] id in
            if steps.contains(where:{$0.id==id && $0.set==settings.diarizerSet}) {self?.coordinator.separationEnabled(false)}
        }
        if steps.contains(where:{step in step.set==settings.diarizerSet && setup.states.contains{$0.0==step.id && $0.1 == .skipped}}) {
            coordinator.separationEnabled(false)
        }
        Task { [weak self,weak setup] in
            guard let self,let setup else{return}
            for step in steps where !step.load && setup.states.contains(where:{$0.0==step.id && $0.1 == .done}) {
                if (try? await catalog.installed(set:step.set)) != true {setup.rerun(step.id)}
                else {self.coordinator.retryModels(step.set)}
            }
        }
        coordinator.runStarted={[weak self] token in guard let self,self.transcript.noteID==token.id else{return};self.progress.expect(token)}
        coordinator.liveGap={[weak self] source,count in self?.gaps[source,default:0]+=count}
    }
    // Plan 4 aggregates the two visible surfaces and calls this on visibility transitions.
    func setLiveViewVisible(_ visible:Bool){coordinator.setLiveViewVisible(visible)}
    func select(_ note:StoredNote){transcript.select(note);lastSequence=0;refreshAvailability(note)}
    private func refreshAvailability(_ note:StoredNote) {
        Task {let kept=(try? await coordinator.store.audioKept(note.header)) ?? false;availability[note.header.id]=kept}
    }
    private func retention(_ values:[AudioAvailability]){for value in values{availability[value.id]=value.audioKept}}
    private func receive(_ event:RunProgress) {
        guard transcript.noteID==event.token.id else{return}
        progress.receive(event)
    }
    private func receive(_ note:StoredNote) {
        refreshAvailability(note)
        guard transcript.noteID==note.header.id else{return}
        lastSequence+=1
        let stamp=TranscriptStamp(noteID:note.header.id,epoch:transcript.epoch,sequence:lastSequence)
        if note.header.status == .ready {
            transcript.apply(.replace(BuiltTranscript(speakers:note.body.speakers,lines:note.body.lines)),stamp:stamp,wasAtBottom:atBottom,anchor:anchor)
        } else {
            for source in CaptureSource.allCases {
                lastSequence+=1
                transcript.apply(.live(source,note.body.lines.filter{$0.id.hasPrefix("live-"+source.rawValue+"-")},note.body.speakers),
                    stamp:TranscriptStamp(noteID:note.header.id,epoch:transcript.epoch,sequence:lastSequence),wasAtBottom:atBottom,anchor:anchor)
            }
            lastSequence+=1
            transcript.failure(note.body.error?.code,stamp:TranscriptStamp(noteID:note.header.id,epoch:transcript.epoch,sequence:lastSequence))
        }
    }
}
@MainActor private final class AppRelay {weak var owner:TranscriptionApp?}
```

`DeliaApp.swift`: incremental patch against f3cd812; all unshown code and tests stay:

```diff
--- a/apps/mac/App/DeliaApp.swift
+++ b/apps/mac/App/DeliaApp.swift
@@ -2,6 +2,7 @@
 import DeliaAudio
 import DeliaCore
 import DeliaStore
+import DeliaNotes
 import SwiftUI
 
 func bundled<T: Decodable>(_ name: String) throws -> T {
@@ -15,8 +16,10 @@
     let gate: SingleInstance
     let setup: SetupController
     let permissions: PermissionController
+    let transcription: TranscriptionApp
     let recording: RecordingController
-    private init(gate: SingleInstance, setup: SetupController, permissions: PermissionController, recording: RecordingController) {
+    private init(gate: SingleInstance, setup: SetupController, permissions: PermissionController, recording: RecordingController, transcription: TranscriptionApp) {
+        self.transcription = transcription
         self.gate = gate; self.setup = setup; self.permissions = permissions; self.recording = recording
     }
     private static func make() -> AppRuntime {
@@ -34,7 +37,8 @@
             else { dir = try DataDir.system(identifier: app.identifier) }
             let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
             let permissions = PermissionController(config: config, name: app.displayName)
-            let setup = try SetupController(dir: dir, config: bundled("setup"))
+            let modelSteps: ModelStepConfig = try bundled("model-steps-mac")
+            let setup = try SetupController(dir: dir, config: bundled("setup"), modelSteps:modelSteps.steps)
             let recording = RecordingController(store: store, config: config, name: app.displayName)
             recording.allowed = { permissions.allowed }
             recording.willStart = { permissions.recordingWillStart() }
@@ -45,7 +49,15 @@
                 recording.permissionsChanged(permissions.allowed)
             }
             setup.permissionCheck = { Task { await permissions.firstLaunch() } }
-            return AppRuntime(gate: gate, setup: setup, permissions: permissions, recording: recording)
+            let settings: TranscriptionSettings = try bundled("transcription-mac")
+            let transfer: TransferSettings = try bundled("net")
+            let storage: StorageSettings = try bundled("storage")
+            guard let speechURL = Bundle.main.url(forResource:"speech",withExtension:"json"),
+                  let manifestURL = Bundle.main.url(forResource:"models-mac",withExtension:"json") else { throw StartupFailure.checkConfiguration }
+            let transcription = try TranscriptionApp(store:store,models:dir.root.appending(path:"models"),settings:settings,
+                speech:Data(contentsOf:speechURL),manifestData:Data(contentsOf:manifestURL),transfer:transfer,storage:storage,
+                steps:modelSteps.steps,recording:recording,setup:setup)
+            return AppRuntime(gate: gate, setup: setup, permissions: permissions, recording: recording, transcription:transcription)
         } catch {
             let failure = error as? StartupFailure ?? .startupFailed
             RunCheckReport.shared.fail(failure)
```

`SingleInstance.swift` and `StartupChecks.swift`: **no edit**. f3cd812 already extracts the Sendable token, throws `StartupFailure.instanceTimeout`, validates Debug containment and every symlink component, refuses `-DeliaCheckData` in Release, and preserves first-failure run-check reporting. Keep `Tests/StartupTests.swift`, both Debug/Release runs in check-all and the `StartupTests` project target.

`IntegrationTests.swift` (complete file):

```swift
import Foundation
import Testing
@testable import DeliaCore
import DeliaNotes
import DeliaStore
// Compiled in the existing CaptureControllerTests host harness; no DeliaAppIntegration module.
// spec: setup R21 R22 recording R34 R35
@Test @MainActor func setupRetryDoesNotReplayAnOldFailureAndLoadCanFinishBeforeItsStepStarts() throws {
    let steps=try JSONDecoder().decode([ModelStep].self,from:Data(#"[{"id":"download","set":"engine","load":false},{"id":"load","set":"engine","load":true}]"#.utf8))
    var events:[String]=[],requests=0
    let bridge=SetupModelBridge(steps:steps,request:{_ in requests+=1},event:{event in
        switch event {case .finished(let id):events.append("done:"+id);case .failed(let id,_):events.append("failed:"+id);default:break}
    })
    #expect(bridge.start("download"));bridge.changed("engine",generation:1,state:.failed("model-unavailable"))
    #expect(events==["failed:download"]);#expect(bridge.start("download"));#expect(events.count==1)
    bridge.changed("engine",generation:2,state:.ready);#expect(events.last=="done:download")
    #expect(bridge.start("load"));#expect(events.last=="done:load");#expect(requests==3)
}
// spec: recording R34 R35
@Test @MainActor func closedLiveLinesKeepIDsAndFinalRemovesOthers() throws {
    let model=TranscriptModel(),note=StoredNote(header:NoteHeader(id:"1",title:"",startMs:0,startLocal:""))
    let epoch=model.select(note),p=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
    var transcript=LiveTranscript()
    for (i,text) in ["meeting","today"].enumerated() {
        let window=LiveDecision(start:i*16000,end:(i+1)*16000,silent:false)
        let words=transcript.accept([TimedWord(text:text,start:Double(i)+0.2,end:Double(i)+0.5)],window:window)
        model.apply(.live(.microphone,liveLines(words,source:.microphone,parameters:p),liveSpeakers(me:"m",others:"o")),stamp:.init(noteID:"1",epoch:epoch,sequence:i+1),wasAtBottom:false,anchor:nil)
    }
    #expect(model.lines.count==2);#expect(model.lines[0].text=="meeting");#expect(model.lines[0].id=="live-microphone-0")
    model.apply(.replace(.init(speakers:[],lines:[])),stamp:.init(noteID:"1",epoch:epoch,sequence:3),wasAtBottom:true,anchor:nil)
    #expect(model.lines.isEmpty);#expect(model.speakers.isEmpty)
}
```

The existing Home page reads `setup.isComplete`, so model invalidation makes its Setup link visible again; Settings always renders StepList. StepList's failed state already renders the Retry button calling `setup.retry(id)`. Keep these view behaviors. Add literal names for all four model rows, plus Mac-only `setup.step.load-parakeet` (English: “Loading the speech model”; Russian: “Загрузка модели речи в память”) and `setup.step.load-diarizer` (English: “Loading speaker separation”; Russian: “Загрузка разделения голосов в память”) catalog entries and regenerate accessors in this commit. The existing model-download names and Retry label are reused.

```diff
--- a/apps/mac/App/Pages/StepList.swift
+++ b/apps/mac/App/Pages/StepList.swift
@@ -38,6 +38,10 @@
         switch id {
         case "os-version": S.setupStepOsVersion()
         case "disk-space": S.setupStepDiskSpace()
+        case "model-parakeet": S.setupStepModelParakeet()
+        case "load-parakeet": S.setupStepLoadParakeet()
+        case "model-diarizer": S.setupStepModelDiarizer()
+        case "load-diarizer": S.setupStepLoadDiarizer()
         case "mic-test": S.setupStepMicTest()
         case "system-audio-test": S.setupStepSystemAudioTest()
         default: id
```

`apps/mac/AppTests/TranscriptionIntegrationTests.swift` (Task 7). The regression starts from a fully completed persisted Setup, removes availability between ready and acquisition, checks the failed row shown by StepList, invokes that row's Retry action, and counts exactly one resumed run. Keep all existing app-controller tests.

```swift
import Foundation
import Testing
import Synchronization
import DeliaCore
import DeliaNotes
import DeliaSpeech
import DeliaStore
private actor IntegrationSignal {
    private var released=false,waiters:[CheckedContinuation<Void,Never>]=[]
    func wait() async {if released{return};await withCheckedContinuation{waiters.append($0)}}
    func release(){released=true;let all=waiters;waiters=[];for waiter in all{waiter.resume()}}
}
@MainActor private final class IntegrationModelRelay {var models:ModelWorkQueue?;func invalidate() async->Int {await models!.invalidate("ultra")}}
private struct IntegrationDecoder:SpeechEngine {
    let chunkPlan=ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {[]}
}
// spec: setup R14 R15 R21 R22 recording R22
@Test @MainActor func completedSetupMissingModelVisibleRetryResumesExactlyOnce() async throws {
    let dir=try DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString))
    defer{try? FileManager.default.removeItem(at:dir.root)}
    let steps=try JSONDecoder().decode([ModelStep].self,from:Data(#"[{"id":"model-parakeet","set":"ultra","load":false},{"id":"load-parakeet","set":"ultra","load":true}]"#.utf8))
    try saveSetupState(dir,["os-version","disk-space","mic-test","system-audio-test","model-parakeet","load-parakeet"].map{($0,StepState.done)})
    let setup=try SetupController(dir:dir,config:SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0")),modelSteps:steps)
    #expect(setup.completeAtLaunch && setup.isComplete)
    let installed=Mutex(true),attempts=Mutex(0),runs=Mutex(0),downloads=Mutex(0),parked=IntegrationSignal(),done=IntegrationSignal(),ready=IntegrationSignal()
    let pool=DecoderPool(factory:{_ in
        guard installed.withLock({$0}) else{throw SpeechError.modelMissing("fixture")};return IntegrationDecoder()
    })
    let relay=IntegrationModelRelay()
    let bridge=SetupModelBridge(steps:steps,request:{_ in},event:{setup.modelEvent($0)},availability:{setup.modelAvailability($0,state:$1)})
    let queue=TranscriptionQueue(run:{_ in
        attempts.withLock{$0+=1};let lease=try await pool.acquire("ultra",priority:.utility)
        await pool.release(lease);runs.withLock{$0+=1};await done.release()
    },failed:{_,_ in Issue.record("unexpected pipeline failure")},unavailable:{_,_ in
        let generation=await relay.invalidate()
        await bridge.changed("ultra",generation:generation,state:.failed("model-unavailable"));await parked.release();return generation
    })
    let models=ModelWorkQueue(download:{_ in downloads.withLock{$0+=1};installed.withLock{$0=true}},load:{try await pool.warm($0,minimum:4800)},cancelDownload:{_ in},changed:{set,generation,state in
        await bridge.changed(set,generation:generation,state:state)
        if state == .ready {await queue.modelReady(ModelReady(set:set,generation:generation));await ready.release()}
    })
    relay.models=models
    let work=models
    setup.modelRetry={set in Task{await work.request(set)}}
    setup.start();await models.request("ultra");await ready.wait();installed.withLock{$0=false};downloads.withLock{$0=0}
    let request=PendingTranscription(id:"1",revision:0,engineSet:"ultra")
    await queue.enqueue(request);await parked.wait();await queue.waitForFinalRelease()
    #expect(!setup.isComplete)
    #expect(setup.states.contains{if case .failed=$0.1{return $0.0=="model-parakeet"};return false})
    #expect(downloads.withLock{$0}==0) // No automatic reconnect while the failed row exposes Retry.
    setup.retry("model-parakeet") // Exactly the action used by the visible StepList button.
    await done.wait();await queue.waitForFinalRelease()
    await queue.modelReady(ModelReady(set:"ultra",generation:3));await queue.enqueue(request)
    #expect(setup.isComplete);#expect(runs.withLock{$0}==1);#expect(attempts.withLock{$0}==2);#expect(downloads.withLock{$0}==1)
}
```

Extend `apps/mac/scripts/check-capture-controller.py` in this same commit to copy the new bridge and both integration test files, and link DeliaNotes/DeliaSpeech. Do not create a replacement test target:

```diff
--- a/apps/mac/scripts/check-capture-controller.py
+++ b/apps/mac/scripts/check-capture-controller.py
@@ -11,7 +11,8 @@
     package = Path(temporary)
     tests = package / 'Tests'; tests.mkdir()
     for relative in ['apps/mac/App/RecordingController.swift', 'apps/mac/App/PermissionController.swift',
-                     'apps/mac/App/SetupController.swift', 'apps/mac/App/CaptureRunCheck.swift',
+                     'apps/mac/App/SetupController.swift', 'apps/mac/App/CaptureRunCheck.swift', 'apps/mac/App/SetupModelBridge.swift',
+                     'apps/mac/AppTests/TranscriptionIntegrationTests.swift', 'apps/mac/AppTests/IntegrationTests.swift',
                      'apps/mac/App/Generated/Strings.swift', 'apps/mac/AppTests/RecordingControllerTests.swift',
                      'apps/mac/AppTests/CaptureRunCheckTests.swift']:
         shutil.copyfile(repo / relative, tests / Path(relative).name)
@@ -26,6 +27,8 @@
     targets: [.testTarget(name: "CaptureControllerTests", dependencies: [
         .product(name: "DeliaCore", package: "DeliaCore"),
         .product(name: "DeliaAudio", package: "DeliaKit"),
-        .product(name: "DeliaStore", package: "DeliaKit")], path: "Tests")])
+        .product(name: "DeliaStore", package: "DeliaKit"),
+        .product(name: "DeliaNotes", package: "DeliaKit"),
+        .product(name: "DeliaSpeech", package: "DeliaKit")], path: "Tests")])
 '''.replace('CORE', core).replace('KIT', kit))
     subprocess.run(['swift', 'test', '--package-path', str(package)], check=True)
```

`model-steps-mac.json` (complete file):

```json
{
  "steps": [
    {
      "id": "model-parakeet",
      "set": "parakeet-ultra-coreml",
      "load": false
    },
    {
      "id": "load-parakeet",
      "set": "parakeet-ultra-coreml",
      "load": true
    },
    {
      "id": "model-diarizer",
      "set": "diarizer-pyannote3-campplus",
      "load": false
    },
    {
      "id": "load-diarizer",
      "set": "diarizer-pyannote3-campplus",
      "load": true
    }
  ]
}
```

`project.yml`: incremental patch against f3cd812; all unshown code and tests stay:

```diff
--- a/apps/mac/project.yml
+++ b/apps/mac/project.yml
@@ -37,6 +37,12 @@
         product: DeliaStore
       - package: DeliaKit
         product: DeliaAudio
+      - package: DeliaKit
+        product: DeliaNet
+      - package: DeliaKit
+        product: DeliaSpeech
+      - package: DeliaKit
+        product: DeliaNotes
     info:
       path: Info.plist
       properties:
```

## Task 8 [Mac]: Live chunks and an observable transcript model

**Files:** extend the Task 6 live rules/worker/model tests and add `shared/fixtures/mac-live/`; extend recording/controller composition, recording/voice/Mac docs and hardware table. No SwiftUI view work.

**Interfaces — Consumes:** capture's LiveSlice absolute start and ≤30 s samples, private-session reader closure, DecoderPool, generated speaker names, store.replaceLive, capture/language generations, and `TranscriptionApp.setLiveViewVisible(Bool)` forwarding to the coordinator (default false). **Qualifies the Task 6/7 contracts:** LiveProgress, runLive, LiveInputs, TranscriptModel/Delta/Stamp, ViewportAnchor/FollowAction and the coordinator visibility transitions. Plan 4 supplies viewport feedback, renders updates and drives visibility as `(recordingNoteSelected && notePageVisible && inspectorOpen) || islandHoverCardVisible`. It sends the aggregate on every transition, including minimization, closure and selection changes; one surface closing must not cancel the other visible surface. The strip without its card is not a live view.

**Rules restated:** Mac R34 requires visibility before any live work. The default-hidden coordinator never starts a timer, reads live snapshots or acquires/warms a decoder for live work. Record, model-ready, Resume and language changes all respect this gate. Visibility-on catches up immediately from the latest unconsumed tail, at most 6 s per source from the 30 s capture buffer, without waiting for the 4 s minimum or another pause. Publish the first source before decoding the second. Intentionally skipped hidden history is not a capture-overrun warning and remains available to R35; catch-up does not promise a complete transcript while recording. If that tail is silent, wait for speech; if blank, retain the existing single recovery and diagnostics. Continuous visible operation then keeps R34's per-word audio-to-publication p95 ≤6 s on each source, normally about 4–6 s behind, with measured p95 5.34 s. A 250 ms tick only inspects newly available audio: inference runs when a .4 s pause closes the unconsumed window or the measured maximum is reached. To amortize the fixed-shape pass, a pause closes a window only once it contains at least 4 s of the recording timeline; earlier pauses remain inside the unconsumed window. Quiet-only windows still skip inference. The selected maximum is in `maximumSeconds` in transcription-mac.json. Search only the final .25 s before a forced cut; guarantee ≥.25 s progress; keep the residual for the next disjoint window and pad inputs shorter than .3 s. Quiet windows advance without inference. A nonsilent blank retains that unpublished closed window for one immediate recovery with .3 s trailing silence, in addition to FluidAudio's existing bounded native recovery; clip times to the real cut, publish once, then advance. A second blank reports unrecovered blank audio through a separate diagnostic and advances: no retry loop, lost WAV samples or recurring overlap. Count recovery passes separately when checking the roughly-once decode budget. No provisional tail or overlap deduplication is needed. Capture retains its bounded 30 s buffer. These are Mac-specific settings; Windows values remain unchanged. Both source offsets are Record-relative, including pause/sleep/silence. Each closed window starts a line, with stable monotonic live ids, Me/Others labels and insertion by start time; labels remain unverified. Follow only if the viewport was at bottom **before** the update; do not jump a reader of earlier text. R35 successful final persistence replaces live lines/speakers, removes temporary Others and anchors the same time/within-line offset; a failed final save leaves live text. Live runs at .userInitiated only while recording, unpaused and visible; hiding the last view, Pause and Stop invalidate the live epoch, cancel timers/queued calls and reject late publications. Reopen/Resume reuses cursors and stable ids, starts a fresh visibility epoch and catches up. Stop additionally disables live admission so a late visibility-on cannot restart it. An executing native call may drain; release only its lease, preserving other engine consumers. No idle poll/model reload loop.

- [ ] **1. Add pure and fake-worker tests first.** Replay minimum/maximum/equality/residual/quiet cases; assert no inference before closure, disjoint successful windows, one bounded blank retry, and progress after repeated blanks; `liveUsesAbsoluteOffsetsAndStableIDs` feeds two interleaved sources, then pause/resume with a nonzero buffer start. Assert offsets added once, ids never reused after a failed publication, no duplicate cursor consumption, and sorted ties deterministic. Add `liveOverrunSkipsOnlyExpiredLiveAudio` (lag >30 s emits a gap and advances to buffer.start, WAV remains intact), `liveStoppedDuringLoadDoesNotPublish`, `liveLateAppendAfterFinalIsIgnored`, `followOnlyIfPreviouslyAtBottom`, `finalReplacementRemovesLiveIDsAndOthersAndAnchorsByTime` and `selectingAnotherNoteRejectsOldDeltas`.

```bash
swift test --package-path apps/mac/Packages/DeliaCore --filter 'live|follow'
swift test --package-path apps/mac/Packages/DeliaKit --filter 'LiveTests|TranscriptModelTests'
```

Expected red: missing new visibility behavior or assertions (the worker/contracts already compile from Task 6). Inject a clock/sleep closure into the worker for deterministic tick tests; production uses ContinuousClock. No real-time sleeps in ordinary tests. Add the following visibility regressions (first red, then green in scratch); also cover an empty/silent tail, <.3 s padding, both-source catch-up, repeated same-value visibility, overlapping view ownership, Resume while hidden, model-ready while hidden and hide/reopen during load. Hidden elapsed timeline does not constitute a catch-up word-latency failure; measure visibility-to-line separately.

`DeliaNotesTests/VisibilityTests.swift`:

```swift
import Foundation
import Testing
import Synchronization
import DeliaCore
import DeliaSpeech
import DeliaStore
@testable import DeliaNotes
private let config=LiveParameters(intervalMs:250,maximumSeconds:6,minimumWindowSeconds:4,maximumLatencySeconds:6,pauseSeconds:0.4,minimumProgressSeconds:0.25,cutSearchSeconds:0.25,cutWindowSeconds:0.1,quietPeak:0.01,minimumInputSeconds:0.3,keepSeconds:30,blankRecoverySeconds:0.3)
private let transcript=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
private final class Decoder:SpeechEngine,Sendable {
 let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000)
 let calls=Mutex([(Double,Int)]())
 func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
  calls.withLock{$0.append((offset,audio.count))}
  return [TimedWord(text:"tail",start:offset,end:offset+0.1)]
 }
}
// spec: recording R34 R35
@Test func visibilityCatchUpDecodesNewestTailBeforeSleeping() async throws {
 let decoder=Decoder(),pool=DecoderPool(factory:{_ in decoder}),done=Mutex(false),progress=LiveProgress()
 let inputs=LiveInputs(read:{_ in .init(start:samples(3570),samples:[Float](repeating:0.2,count:samples(30)))},current:{!done.withLock{$0}},publish:{_,_ in done.withLock{$0=true}},gap:{_,_ in Issue.record("hidden interval is intentional, not capture loss")})
 let clock=LiveClock(now:{0},sleepUntil:{_ in #expect(done.withLock{$0})})
 try await runLive(pool:pool,key:"test",sources:[.microphone],config:config,transcript:transcript,progress:progress,inputs:inputs,clock:clock,catchUp:true)
 let calls=decoder.calls.withLock{$0}
 #expect(calls.count==1);#expect(calls.first?.0==3594);#expect(calls.first?.1==96000)
 #expect(await progress.cursor(.microphone)==samples(3600))
 #expect(await pool.admission.occupancy().isEmpty)
}
// spec: recording R34 R35
@Test func invisibleWorkerDoesNotLoadModel() async throws {
 let loads=Mutex(0),pool=DecoderPool(factory:{_ in loads.withLock{$0+=1};return Decoder()})
 let inputs=LiveInputs(read:{_ in Issue.record("hidden read");return .init(start:0,samples:[])},current:{false},publish:{_,_ in Issue.record("hidden publish")},gap:{_,_ in})
 try await runLive(pool:pool,key:"test",sources:[.microphone],config:config,transcript:transcript,progress:LiveProgress(),inputs:inputs,catchUp:true)
 #expect(loads.withLock{$0}==0)
}
private actor Gate {
 var open=false,waiters:[CheckedContinuation<Void,Never>]=[]
 func wait() async {if open{return};await withCheckedContinuation{waiters.append($0)}}
 func release(){open=true;let all=waiters;waiters=[];for w in all{w.resume()}}
}
// spec: recording R34 R35
@Test @MainActor func visibilityCoordinatorIgnoresHiddenHourAndRejectsLateDecode() async throws {
 let root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
 defer{try? FileManager.default.removeItem(at:root)}
 let store=try NoteStore(dir:DataDir.at(root),headerLimit:65536),note=try await store.create(startMs:1,title:"test",startLocal:"test")
 _=try await store.beginCapture(note.header.id,generation:"test")
 let started=Gate(),release=Gate(),ready=Gate(),block=Mutex(false),reads=Mutex(0),pubs=Mutex(0),loads=Mutex(0)
 final class HeldDecoder:SpeechEngine,Sendable {
  let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000)
  let started:Gate,release:Gate
  let blocked:@Sendable()->Bool
  init(_ a:Gate,_ b:Gate,_ c:@escaping @Sendable()->Bool){started=a;release=b;blocked=c}
  func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
   if blocked() {await started.release();await release.wait()}
   return [TimedWord(text:"tail",start:offset,end:offset+0.1)]
  }
 }
 let decoder=HeldDecoder(started,release,{block.withLock{$0}}),pool=DecoderPool(factory:{_ in loads.withLock{$0+=1};return decoder})
 let parameters=RunParameters(engineKey:"test",chunkPlan:decoder.chunkPlan,transcript:transcript,autoSeconds:20,cyrillicShare:0.6,callWords:1,roomWords:20,fingerprint:String(repeating:"a",count:64),meName:"Me",activityReason:"test",personName:{"Person \($0)"},needsDiarization:false)
 let coordinator=TranscriptionCoordinator(store:store,pool:pool,parameters:parameters,live:config,budget:0,download:{_ in},cancelDownload:{_ in},loader:ModelLoader(pool:pool,minimum:{_ in 4800},isDiarizer:{_ in false},firstDiarizerLoad:{_ in}),diarizer:{throw CancellationError()},speakerNames:liveSpeakers(me:"Me",others:"Others"),saved:{_ in pubs.withLock{$0+=1}},progress:{_ in},retained:{_ in},modelState:{_,_,state in if state == .ready {Task{await ready.release()}}})
 // Explicit Setup load precedes recording; hidden recording must never start another one.
 await coordinator.models.request("test");await ready.wait();let before=loads.withLock{$0}
 coordinator.captureRequested();coordinator.captureStarted(id:note.header.id,generation:"test",read:{_ in reads.withLock{$0+=1};return .init(start:samples(3570),samples:[Float](repeating:0.2,count:samples(30)))})
 for _ in 0..<3600 {await Task.yield()}
 coordinator.capturePaused(true);coordinator.capturePaused(false)
 for _ in 0..<100 {await Task.yield()}
 #expect(reads.withLock{$0}==0);#expect(loads.withLock{$0}==before)
 block.withLock{$0=true};coordinator.setLiveViewVisible(true);await started.wait()
 coordinator.setLiveViewVisible(false);await release.release()
 for _ in 0..<10000 {if await pool.admission.occupancy().isEmpty{break};await Task.yield()}
 #expect(pubs.withLock{$0}==0);#expect(await pool.admission.occupancy().isEmpty)
 block.withLock{$0=false};coordinator.setLiveViewVisible(true)
 for _ in 0..<10000 {if pubs.withLock({$0})>0{break};await Task.yield()}
 #expect(pubs.withLock{$0}>0)
 coordinator.stopAccepting();let after=reads.withLock{$0}
 coordinator.setLiveViewVisible(false);coordinator.setLiveViewVisible(true)
 for _ in 0..<100 {await Task.yield()}
 #expect(reads.withLock{$0}==after)
 coordinator.captureEnded()
}

// spec: recording R34 R35
@Test func visibilityCatchUpPadsShortTailAndThenKeepsDisjointPauseCuts() async throws {
 let decoder=Decoder(),pool=DecoderPool(factory:{_ in decoder}),time=Mutex(0.1),publications=Mutex(0)
 let inputs=LiveInputs(read:{_ in .init(start:0,samples:[Float](repeating:0.2,count:samples(time.withLock{$0})))},current:{publications.withLock{$0}<2},publish:{_,_ in publications.withLock{$0+=1}},gap:{_,_ in})
 let clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=deadline}})
 try await runLive(pool:pool,key:"test",sources:[.microphone],config:config,transcript:transcript,progress:LiveProgress(),inputs:inputs,clock:clock,catchUp:true)
 let calls=decoder.calls.withLock{$0}
 #expect(calls.count==2);#expect(calls[0].0==0);#expect(calls[0].1==4800)
 #expect(calls[1].0==0.1);#expect(calls[1].1<=96000)
}
// spec: recording R34
@Test func visibilityCatchUpSkipsSilentTailWithoutInference() async throws {
 let decoder=Decoder(),pool=DecoderPool(factory:{_ in decoder}),active=Mutex(true),progress=LiveProgress()
 let inputs=LiveInputs(read:{_ in .init(start:samples(30),samples:[Float](repeating:0,count:samples(30)))},current:{active.withLock{$0}},publish:{_,_ in Issue.record("silent line")},gap:{_,_ in Issue.record("intentional hidden history")})
 let clock=LiveClock(now:{0},sleepUntil:{_ in active.withLock{$0=false}})
 try await runLive(pool:pool,key:"test",sources:[.microphone],config:config,transcript:transcript,progress:progress,inputs:inputs,clock:clock,catchUp:true)
 #expect(decoder.calls.withLock{$0.isEmpty});#expect(await progress.cursor(.microphone)==samples(60))
}
```

- [ ] **2. Add the rules, worker and model below.** LiveProgress is owned by the recording coordinator and survives Pause/Resume; reset it only for a different recording. A language-change restart retains source cursors and id allocation. Its id reservation is monotonic even when a write fails. `publish` either fails before save or returns after a successful store.replaceLive; an observer failure after durable save must not be reported as a failed save. Stop prevents new accepts before awaiting the worker's release. `.current` checks both recording generation and saved language revision.

The production implementation is in Task 6, before `TranscriptionSettings` and app composition consume it.

The production implementation is in Task 6, before `TranscriptionSettings` and app composition consume it.

The production implementation is in Task 6, before `TranscriptionSettings` and app composition consume it.

- [ ] **3. Connect persistence and observation.** Each live publication captures note id, capture generation, saved language revision and a strictly increasing live sequence; call replaceLive with both injected speaker labels, then emit only if it returns a current note. One publication failure stops the live worker with a code-only warning; capture/WAV continues. Buffer overrun is a live-gap flag, not a missing-WAV failure. On Resume use the same LiveProgress and new live-operation epoch. At launch recovered live lines need no continuing live ids because recording does not resume; R22 runs the complete WAV.

For selected-note observation, `select` returns a fresh selection epoch. A current run/live coordinator binds its epoch before work begins with `expect`; every delta carries that captured epoch and a monotonically increasing publication sequence. Never obtain `model.epoch` after an await to bless an old result. The publisher snapshots `wasAtBottom` and the first visible line's **time**, plus offset, immediately before apply; the consumer responds to followRevision so equal repeated bottom actions still scroll. A durable final result uses `.replace`, never concatenation or line-id mapping. The final builder's new Person N may still be an unsplit group when diarization was skipped; the temporary id `others` itself must disappear.

**Current-state text for the Mac R34 paragraph in `docs/specs/recording.md`:** `TranscriptionCoordinator.setLiveViewVisible(Bool)` is the visibility input and defaults to false. The app exposes it through `TranscriptionApp`; no current view sets it true. Hidden recording therefore keeps complete WAVs and the existing 30 s capture buffer without live timers, model loads, buffer reads or decoding. When an explicit consumer sets visibility true during an unpaused recording, the coordinator immediately decodes the newest unconsumed tail (at most 6 s per source), publishes after its first successful decode, and continues the configured pause-cut mode. Hiding, Pause and Stop invalidate pending work and suppress late publication; one running native call can drain without another pass. The final pass covers each complete recorded WAV after Stop. The observable model preserves stable live ids and the reader's time/offset anchor; ready persistence replaces live text, while failure preserves it.

Keep docs limited to these implemented behaviors and measured results. Add descriptions of the transcript inspector and hover-card aggregation when actual view wiring lands; do not name future plans in current-state docs. Apply the design §6/§7 amendments above and the §4 visibility-on preload correction in this Task 8 commit; the design plan may describe those future views. Preserve the Windows follow-up in design §11 without changing Windows behavior.


- [ ] **4. Qualify the cheap live path with the opt-in live harness.** Use a meeting file fed in real time, with a second source shifted .5 s, monotonically fed samples, the configured 30 s buffer, production LiveWorker and the selected engine loaded/warmed once. Repeat ≥3 times without competing builds. Keep the measured parameters (4 s minimum / 6 s maximum / .4 s pause and the other bounds above); explicitly hold live visibility true for this steady-state latency workload. Re-measure them over the whole meeting and the English/Spanish/Russian set; do not infer multilingual live quality from offline WER. Each short window is a full fixed-shape encoder pass, so audio decoded once is not proof of offline-like energy.

Record each window's closed/start/end/decode/publish times, every word end/publication, first-publication reference-match coverage, live WER, max buffer, recovery attempts and explicit gaps. Report nearest-rank p50/p95/max over **all emitted words**, plus reference-matched diagnostics and unmatched reference words; filtering to correctly recognized words cannot turn latency failure into success. Check no successfully decoded audio overlaps. Keep cold-load and warmed timing separate, and retain load/warm cost in whole-process energy. Add `liveFileReplayLatency` to hardware docs and run:

```bash
DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter liveFileReplayLatency
```

Write `_prive/transcription/<SHA>/live/file-replay-<variant>-<run>.json`. AC drafting measurements use bench process CPU time plus the same unprivileged IOReport/AppleCLPC CPU/GPU/ANE aggregate estimate as the rolling run: signed baseline-subtracted components, raw totals, interval lengths and AC snapshots, normalized by recording time (Wh/h is average added W). Show CPU+ANE separately so a drifting negative GPU baseline cannot create a power pass. Pair an after-Stop decode of the identical file/source count with the same method. These estimates do not establish process-attributed power or replace the owner's later powermetrics/battery qualification. This file replay does not replace Task 10's real microphone+tap test. Preserve and report the always-visible 1.316 Wh/h versus after-Stop 0.224 Wh/h comparison. The hidden-recording gate is equality with recording alone, not equality with after-Stop ASR; Task 10 adds paired hidden-hour energy and visibility-on catch-up checks. Never label a larger-than-offline result “near” without the numbers.

- [ ] **5. Measure FluidAudio streaming in Plan 3; do not change the live engine.** Benchmark **Nemotron Unified via `StreamingUnifiedAsrManager`** on this Mac at or after **2026-11-11 21:19:08 UTC**, when the complete candidate snapshot becomes 14 days old; verify upstream again on that date. Test the pinned exports with their matching `UnifiedConfig` dimensions (70/7/7 first; 70/2/5 if needed); never relabel the encoder's fixed attention shape. Default 70/13/13 has 2.08 s theoretical latency, so it is not evidence for the ≤2 s gate. The Unified encoder itself re-encodes its left/chunk/right context; “streaming” is not proof of cheap compute. Also measure **`StreamingEouAsrManager`** at 320 ms when its pinned model/API fit; record missing languages as a failed adoption condition, not a benchmark skip that counts as success.

Before downloading, inspect the complete Hugging Face commit history, pin a stable commit at least 14 days old **on the measurement date**, and enumerate/hash/size-check every required encoder/decoder/joint/vocabulary file at that revision. Never use `main` for a weight download or the manager's auto-downloader; load verified scratch-local files with the hub offline. The FluidAudio 0.18.2 package exception does not exempt model files. Record the commit UTC timestamp, earliest eligibility and artifact manifest. If no eligible snapshot exists, record **not-run: model age**, retain the measurement task and do not fetch under-age weights.

Use an actual real-time feeder and ContinuousClock publication callbacks; report per-word p50/p95/max, final/live WER with all insertions/deletions/substitutions, reference coverage/misses, process CPU seconds, and baseline-paired AC CPU+ANE energy per recording hour. Record token-to-word timestamp semantics and right-context/word-completion delays; token latency or batch RTF cannot substitute for word latency. Measure EN/ES/RU on the pinned meeting set, with live WER no more than 2 percentage points worse per language than the cheap path on the identical set, retaining the existing speech quality guards. Record partial first-publication and final hypotheses separately if they differ. Test serial dual-source contention before adoption; a one-source first probe is preliminary only.

**All adoption conditions are conjunctive:** (1) per-word p95 ≤2 s on each source, (2) clearly under 1 W added CPU+ANE power — target ≤0.8 W across three baseline-paired runs, with baseline uncertainty still below 1 W — and later confirmation by the owner's powermetrics run, (3) eligible pinned model files, and (4) supported English, Spanish and Russian with the preceding acceptable live-WER checks. Report each failed/unmeasured condition. Only after every condition passes may a new follow-up task to swap the live path be written. No such swap task is pre-written or authorized here; cheap live mode remains Phase 1.


- [ ] **Verify and commit.** Regenerate the docs index, run both full gates, then stage only this task's paths. Expected: both commands exit 0; the commit succeeds with no trailer. A failed gate stops the commit.

```bash
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaCore apps/mac/Packages/DeliaKit apps/mac/App shared/fixtures docs/specs/recording.md docs/specs/voice-prints.md docs/platforms/mac.md docs/development/hardware-tests.md plans/delia-mac-design.md docs/README.md
git commit -m 'Expose stable live Mac transcripts'
```

## Task 9 [Mac]: Preserve the selected ASR decision

This is a verification checkpoint, not a code commit or a routing branch. **Parakeet Ultra is the only product ASR for English, Spanish, Russian and Auto.** `autoLabel` labels cached words; it never triggers another engine or another transcription pass. Require `decision.variant == "ultra"`, `decision.russian == "parakeet"` and `decision.diarizer == "sherpa-camplus"` and `decision.diarizerVersion == "1.13.8"` at system acceptance. The Python GigaAM reference in f3cd812 is not a product adapter; do not add `SherpaTransducerEngine`, GigaAM model steps, manifests or routing. Streaming remains only the Task 8 measured candidate with its separate age/language/latency/power gates. A different ASR decision requires a separate owner decision and plan.

## Task 10 [Mac] + [Owner]: The system speech gate and two-hour scale

**Files:** add `DeliaKit/Sources/DeliaTranscriptionBench/`, executable product `delia-transcription-bench`, `Tests/DeliaTranscriptionBenchTests/`; extend app's existing run-check hook without desktop automation; add `apps/mac/scripts/transcription-energy.sh`, `shared/config/transcription-bench-mac.json`, `tools/tests/test_transcription_energy_capture.py`; update hardware/Mac/build/tools/configuration docs. Reuse the gate's tested energy parser and capture's hardware harness. Measurements stay under `_prive/`, not in git.

**Interfaces — Consumes:** actual CaptureSession/controller, live worker, NoteRunner, store, accepted diarizer, selected ASR, existing `footprint`/`cpuSeconds`/`swapUsed`/priority and terminal-sample handshake from DeliaSpeechBench. **Produces:** system-stage result JSON, timing distributions, full-run energy medians, two-hour observable-load measurements and evidence index. The benchmark is a separate executable the product never links.

**Rules restated:** all live latency workloads explicitly set live visibility true; hidden-hour energy and visibility-to-first-line are separate required checks, never folded into word latency. Design §4's engine gate is necessary but the system gate measures the assembled capture/live/final/diarization path. R27 reference playback/capture and the exact Stop cutoff remain capture's contract; no model load may delay Stop. Both-source live uses .userInitiated, final uses .utility and an activity allowing idle sleep; report actual task/QoS at decode boundaries. Complete audio is validated; final ready implies durable transcript/prints before retention. Energy covers the whole run including diarization, median three battery runs with per-run quiet baselines; subsystem energy is an estimate, not exclusive ANE use. Initial two-hour note-open target is 1 s; no regression >20% without a recorded reason. Hardware tests opt in explicitly, no skip is a pass, no desktop input or automatic permission answer.

- [ ] **1. Add failing harness/parser tests.** Before extending the executable, test: no hardware flag → skip ordinary hardware tests; missing/invalid model, permission, WAV or expected source → explicit failure/not-run; a rejected diarizer prevents an accepted system result; missing/out-of-order/duplicate marker → invalid trace; decoder or final-save failure → no success JSON; wrong observed QoS → failure; cancelled run cleans activity/model/session; a two-hour command refuses <7200 s; empty arrays cannot yield latency percentiles; no process/power samples or failed bench cannot become energy evidence. Use synthetic times and fake process output, not real audio for these tests.

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter 'DeliaTranscriptionBenchTests|systemTrace'
python3 -m unittest discover -s tools/tests
```

Expected red: missing system bench/parser contracts. Ordinary tests must not construct a tap or request microphone permission.

- [ ] **2. Build one Release harness over the production services.** Add modes `file-run`, `live-file`, `live-capture`, `hidden-recording`, `live-catch-up`, `scale`, all taking `--checkout`, `--models`, `--work`, `--output`, and mode-specific `--microphone`, `--system`/`--seconds` arguments. Require absolute paths, fresh isolated work/output paths, valid numeric values, and a clean measured checkout. Reuse the gate's strict argument/parser/result helpers; do not copy its old whole source over current meeting modes. `file-run` creates a new isolated StoredNote with both participating WAVs and exact equal-length timeline, calls the production queue/NoteRunner, observes durable ready, and closes all activity/model references. It must not silently zero-pad a corrupt user WAV; test fixtures are prepared with equal lengths ahead of time.

`live-file` feeds by ContinuousClock into a bounded fake CaptureSession reader, using the production LiveWorker rather than a second segmentation implementation. `live-capture` uses capture's actual HAL microphone + process tap and reference playback helper, reading only its live snapshots. Preflight already-granted permissions; if an OS permission prompt would be necessary, stop with a not-run artifact and leave that prerequisite to the owner. Do not answer it. Record continuous-clock timestamps for Record request, first source sample, each chunk availability/decode start/end, each publication, Stop cutoff, capture close, ASR release, diarizer start/end, ready save and sweep completion. Stop-to-ready ends at **ready save**, with sweep separately reported.

Use these data/summary functions in the bench (tests supply exact synthetic arrays). They contain no call text or paths:

```swift
import Foundation
import Darwin
import DeliaCore
import DeliaAudio
import DeliaSpeech
import DeliaStore
import DeliaNotes
public enum MetricError:Error {case invalid}
public struct Distribution:Codable,Equatable,Sendable {
    public let count:Int,p50:Double,p95:Double,maximum:Double
    public init(_ values:[Double]) throws {
        guard !values.isEmpty,values.allSatisfy({$0.isFinite && $0>=0}) else {throw MetricError.invalid}
        let s=values.sorted();count=s.count;p50=s[Int(ceil(Double(count)*0.5))-1]
        p95=s[Int(ceil(Double(count)*0.95))-1];maximum=s.last!
    }
}
public struct WordPublication:Codable,Sendable {
    public let source:String,id:Int,start:Double,end:Double,published:Double
}
public actor LiveTrace {
    private var seen:[CaptureSource:Set<Int>]=[:],rows:[WordPublication]=[]
    private var gaps=0,blankSamples=0
    public init() {}
    public func observe(_ source:CaptureSource,_ words:[LiveWord],at:Double) {
        for item in words where !(seen[source] ?? []).contains(item.id) {
            seen[source,default:[]].insert(item.id)
            rows.append(WordPublication(source:source.rawValue,id:item.id,start:item.word.start,end:item.word.end,published:at))
        }
    }
    public func gap(_ samples:Int){gaps+=samples}
    public func blank(_ samples:Int){blankSamples+=samples}
    public func report() throws->LiveReport {
        guard gaps==0 else {throw MetricError.invalid}
        let summaries=try CaptureSource.allCases.map {source in
            let values=rows.filter{$0.source==source.rawValue}.map{max(0,$0.published-$0.end)}
            return try SourceLatency(source:source.rawValue,latency:Distribution(values))
        }
        return LiveReport(words:rows,sources:summaries,droppedSamples:gaps,unrecoveredBlankSamples:blankSamples)
    }
}
public struct SourceLatency:Codable,Sendable {public let source:String,latency:Distribution}
public struct LiveReport:Codable,Sendable {
    public let words:[WordPublication],sources:[SourceLatency],droppedSamples:Int,unrecoveredBlankSamples:Int
    public init(words:[WordPublication],sources:[SourceLatency],droppedSamples:Int,unrecoveredBlankSamples:Int=0) {
        self.words=words;self.sources=sources;self.droppedSamples=droppedSamples;self.unrecoveredBlankSamples=unrecoveredBlankSamples
    }
}
public func requireLiveLatency(_ report:LiveReport,maximumSeconds:Double) throws {
    guard maximumSeconds.isFinite,maximumSeconds>0,report.sources.count==2,
          Set(report.sources.map(\.source))==Set(CaptureSource.allCases.map(\.rawValue)),
          report.sources.allSatisfy({$0.latency.p95<=maximumSeconds}) else {throw MetricError.invalid}
}
public actor RunTrace {
    private var token:RunToken?,sequence=0,events:[RunProgress]=[],ready:StoredNote?
    public init() {}
    public func bind(_ value:RunToken){token=value;sequence=0;events=[];ready=nil}
    public func progress(_ event:RunProgress) throws {
        guard event.token==token,event.sequence>sequence,event.completed>=0,event.total>=event.completed else {throw MetricError.invalid}
        sequence=event.sequence;events.append(event)
    }
    public func saved(_ note:StoredNote){if note.header.runGeneration==token?.generation{ready=note}}
    public func result() throws->StoredNote {
        guard let ready,ready.header.status == .ready,!events.isEmpty else {throw MetricError.invalid};return ready
    }
}
public struct SystemHarness:Sendable {
    public let store:NoteStore,pool:DecoderPool,parameters:RunParameters
    public let diarize:@Sendable(URL,Int,@Sendable(Int,Int)async->Void)async throws->[VoiceTurn]
    public let budget:Int64
    public init(store:NoteStore,pool:DecoderPool,parameters:RunParameters,budget:Int64,
        diarize:@escaping @Sendable(URL,Int,@Sendable(Int,Int)async->Void)async throws->[VoiceTurn]) {
        self.store=store;self.pool=pool;self.parameters=parameters;self.budget=budget;self.diarize=diarize
    }
    public func fileRun(microphone:URL,system:URL) async throws->StoredNote {
        let total=try recordedSampleCount(microphone)
        guard try recordedSampleCount(system)==total else {throw MetricError.invalid}
        var note=try await store.create(startMs:nowMs(),title:"",startLocal:"")
        let folder=try store.folder(note.header.id)
        try FileManager.default.copyItem(at:microphone,to:folder.appending(path:CaptureSource.microphone.file))
        try FileManager.default.copyItem(at:system,to:folder.appending(path:CaptureSource.system.file))
        note.header.recorded=CaptureSource.allCases;note.header.stopSamples=total
        note.header.endMs=note.header.startMs+Int64(ceil(seconds(total)*1000));note.header.status = .processing
        try await store.save(note)
        let trace=RunTrace()
        let io=RunIO(length:{try recordedSampleCount($0)},read:{try readWav($0,offset:$1,count:$2)},diarize:diarize,
            sweep:{try await store.sweepAvailability(budget:budget)},publish:{await trace.saved($0)},started:{await trace.bind($0)},
            progress:{try? await trace.progress($0)})
        try await NoteRunner(store:store,pool:pool).run(id:note.header.id,purpose:.stopped,parameters:parameters,io:io)
        let result=try await trace.result()
        guard try await store.load(result.header.id)==result else {throw MetricError.invalid}
        return result
    }
    public func liveFile(microphone:URL,system:URL,config:LiveParameters) async throws->LiveReport {
        let total=try recordedSampleCount(microphone)
        guard try recordedSampleCount(system)==total else {throw MetricError.invalid}
        let clock=LiveClock.continuous(),trace=LiveTrace(),progress=LiveProgress()
        let inputs=LiveInputs(read:{source in
            let end=min(total,samples(clock.now())),start=max(0,end-samples(config.keepSeconds))
            let url=source == .microphone ? microphone:system
            return TranscriptionSlice(start:start,samples:try readWav(url,offset:start,count:end-start))
        },current:{clock.now()<seconds(total)},publish:{_,_ in},gap:{_,n in await trace.gap(n)},
            observed:{source,words,time in await trace.observe(source,words,at:time)},blank:{_,n in await trace.blank(n)})
        try await runLive(pool:pool,key:parameters.engineKey,sources:CaptureSource.allCases,config:config,
            transcript:parameters.transcript,progress:progress,inputs:inputs,clock:clock)
        let report=try await trace.report()
        try requireLiveLatency(report,maximumSeconds:config.maximumLatencySeconds)
        return report
    }
    /// No microphone/tap preflight is hidden here. The caller must run capture's authorization checks first.
    public func liveCapture(session:CaptureSession,seconds duration:Double,config:LiveParameters) async throws->(CaptureResult,LiveReport) {
        guard duration.isFinite,duration>0 else {throw MetricError.invalid}
        let clock=LiveClock.continuous(),trace=LiveTrace(),progress=LiveProgress()
        guard await session.start() else {throw MetricError.invalid}
        let inputs=LiveInputs(read:{source in let v=try await session.live(source);return TranscriptionSlice(start:v.start,samples:v.samples)},
            current:{clock.now()<duration},publish:{_,_ in},gap:{_,n in await trace.gap(n)},observed:{s,w,t in await trace.observe(s,w,at:t)},blank:{_,n in await trace.blank(n)})
        do {
            try await runLive(pool:pool,key:parameters.engineKey,sources:CaptureSource.allCases,config:config,
                transcript:parameters.transcript,progress:progress,inputs:inputs,clock:clock)
            let cutoff=mach_continuous_time(),result=try await session.stop(at:cutoff),report=try await trace.report()
            try requireLiveLatency(report,maximumSeconds:config.maximumLatencySeconds)
            return (result,report)
        } catch {_ = try? await session.stop(at:mach_continuous_time());throw error}
    }
    @MainActor public func scale(_ note:StoredNote,minimumSeconds:Double) async throws->Double {
        guard let samples=note.header.stopSamples,seconds(samples)>=minimumSeconds else {throw MetricError.invalid}
        let clock=ContinuousClock(),start=clock.now
        let read=try await store.load(note.header.id),model=TranscriptModel();model.select(read)
        _=followAction(wasAtBottom:false,anchor:ViewportAnchor(timeMs:Int64(minimumSeconds*500),offset:0),lines:model.lines)
        let elapsed=start.duration(to:clock.now).components
        return Double(elapsed.seconds)+Double(elapsed.attoseconds)/1e18
    }
}
```

The result additionally includes tested SHA, OS/chip/RAM, battery/power state, variant, manifest/config/fingerprint hashes, input hashes, actual source durations, words/lines/people counts, processing stages, quiet-gap/drop counts, peak `phys_footprint`, swap before/after and total CPU/wall seconds. Full transcript text is not logged or embedded in the evidence index. Private meeting note files remain only in the isolated ignored work directory. Use code-only `.public` log statements; no `print(error)`.

- [ ] **3. Add and run these individual opt-in tests; each gets its own hardware-table row.** Config holds durations (including 0.2 s Stop), repetitions, initial scale target and regression allowance; the code has no hidden thresholds.

| Hardware test | Fixture/action and required result | Artifact under `<SHA>/system/` |
|---|---|---|
| `modelHostHTTPSThroughDeliaNet` | One small pinned manifest file via product client, exact SHA/size, allowed HTTPS redirects; opt-in external GET with no call content | `https.json` |
| `liveBothSourcesLatency` | With a live view explicitly visible, two actual capture sources with scheduled known reference/tone onset; ordered offset-correct live lines, no silent loss, require per-word p95 ≤6 s on each source and report p50/p95/max | `live-both-<run>.json` |
| `stopWhileLiveLoadsKeepsCutoff` | With live visibility true, Stop 0.2 s after Record while load is deliberately held; note end within 500 ms of cutoff, neither WAV extends past it, late loader publishes nothing | `short-stop.json` |
| `stopToReadyAndTwoHourTranscript` | Full English/Russian hour runs include ASR, accepted diarizer/prints and durable save; scale uses 2 h note; complete-source and retention invariants hold | `english-<run>.json`, `russian-<run>.json`, `scale-2h-<run>.json` |
| `liveHiddenRecordingHour` | Three matched one-hour two-source capture/bench recordings: recording alone versus attached live coordinator with both views hidden; same WAV/ring workload, zero live loads/decodes/buffer reads/timer wakes, complete WAVs and 30 s tail; signed paired energy must match recording alone within measured uncertainty | `hidden-recording-<run>.json` plus raw paired energy |
| `liveViewCatchUpFirstLine` | Open after >30 s hidden on speech, time visibility-on through load, first decode, durable publication/observable delivery; first line after first successful tail decode, second source measured separately; cold/reloaded and resident trials, close/reopen/Stop races | `live-catch-up-<run>.json` |
| `transcriptionQuietAfterCompletion` | After all jobs end, 10-minute quiet observation: no Delia-owned periodic timer/thread wake, no remaining activity or model worker | `quiet-<run>.json` plus owner sample files |

For `liveHiddenRecordingHour`, keep the production coordinator attached and visibility false throughout; use the same sources, capture/WAV/ring settings and machine state in its recording-alone control. Record sample counts, tail capacity, live factory/decode/read counters and owned timer wakes, process CPU s/h and signed paired CPU/GPU/ANE J and Wh per recording hour. Alternate order across ≥3 pairs, include load costs if any, retain raw rows, estimate the paired uncertainty and report any concurrent activity. Hardware qualification uses full real-time one-hour pairs; an accelerated 3600 s file replay proves data/call-count behavior only. Short paired AC replays normalized to an hour are explicitly bench estimates, not an observed hour on battery. Require no extra live calls/wakes and energy consistent with recording alone; use a predeclared precision budget in `shared/config/transcription-bench-mac.json` (initial maximum paired uncertainty .05 Wh/h). A wide/noisy interval is inconclusive, never a zero-cost pass. Keep the existing 10-minute post-completion quiet test separate.

For `liveViewCatchUpFirstLine`, retain the 30 s ring while hidden; reveal on known speech at several positions, with both sources ready. Timestamp visibility-on before any load or source read, first nonempty line after durable save and observable delivery, and each source independently. Report count/p50/p95/max, model/compiled-cache state, load time and passes before first line. Cover resident and released/reloaded models (including genuinely cold compilation when available), silent/missing/blank tails, already consumed tail, late completion after hide/Stop and immediate close/reopen. The first successful tail decode must publish without waiting for the pause/timer; blank recovery remains bounded and is reported separately. Continue a visible segment afterward to confirm the unchanged pause-cut latency. Plan 4 later adds actual rendering timing; bench model publication is not a measured UI paint.

The complete `VisibilityHarness.swift` below implements both modes with the production coordinator. `CaptureReplay.swift` is measurement support over the unchanged `WavWriter` and `LiveTail`; it is compiled only in Debug or with `-DDELIA_MEASUREMENTS`, and is absent from the shipped Release app. No scratch source or developer path is required. Both arms perform explicit Setup to ready and reset counters before recording. The control arm leaves the live coordinator detached; the hidden arm attaches it with visibility false. The CLI always uses a real-time full hour; accelerated duration overrides exist only on the internal test seam and cannot qualify energy. Catch-up records each source after durable store publication, counts successful decodes and timer wakes before publication, and drains cancelled live work before recording late-publication counts. Resident trials retain a pool lease; reloaded trials retain only the compiled cache, never a decoder outside the pool.

Run `hidden-recording` twice per pair with `--control true` and `--control false`, fresh work/output paths and identical source files; alternate arm order for three pairs. Pass each command to the existing owner-only `sample`/terminal-handshake procedure, retain the two raw power captures, and derive signed hidden-minus-control energy without clipping negatives. The harness writes CPU/wall/counters, source sample counts, full-WAV hashes and tail capacity; `live-catch-up` writes each trial, per-source timing, loads/decodes, successful-pass counts, wakes before publication, late counts and aggregate distributions. Hash these raw reports in the evidence index. Raw artifacts alone never assert qualification: the validator additionally requires full-hour pairs and their measured uncertainty. The config below declares the precision budget before measurement.

Diarizer tests and `liveFileReplayLatency` have the separate rows required by their tasks; Russian uses the ordinary Parakeet system workload. The real-time two-source test can reuse capture's R27 playback fixture/harness; no keyboard/mouse automation is involved. Hostile network behavior remains loopback-only ordinary tests, independent of this HTTPS smoke test.

```bash
swift build --package-path apps/mac/Packages/DeliaKit -c release -Xswiftc -DDELIA_MEASUREMENTS --product delia-transcription-bench
DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter 'modelHostHTTPSThroughDeliaNet|liveBothSourcesLatency|stopWhileLiveLoadsKeepsCutoff|stopToReadyAndTwoHourTranscript|transcriptionQuietAfterCompletion|liveHiddenRecordingHour|liveViewCatchUpFirstLine'
```

Expected: selected tests run, source/cutoff/quality assertions pass, and all named result files exist. Permission/model/quality prerequisites that prevent execution are recorded as not-run and leave the system gate open. Cheap live must meet ≤6 s per-word p95 on both sources, including words recovered from blanks; report unmatched reference words as well as latency. Stop-to-ready has its separately measured baseline. The 20% regression rule never relaxes the live limit.

- [ ] **4. Exercise two-hour scale independently of real-time recording.** Create a 2 h fixture by block-copying the existing hour reference twice, updating its RIFF/data lengths; use a streaming writer and preserve source offsets rather than building 115.2 million Floats in memory. Run full ASR/diarization for it, save the resulting note, then repeatedly construct the selected TranscriptModel from that note. Separately synthesize a dense 2 h note (config-driven line/word density) with valid speaker/time/id relationships to stress worst-case body size. Measure cold body-read/decode plus observable selection and first time-anchor lookup, and warm repeats. Initial target ≤1 s for this **data-to-model** open; actual window rendering belongs to app work and must not be claimed tested here. Confirm listing 10,000 header-only entries still does not decode those bodies (capture's scale test). Record peak memory and elapsed times; store only a selected note in memory. Rebase the target only with the measured result and a documented reason, not by silently relaxing the test.

- [ ] **5. Commit the measuring implementation after both gates; measure its clean SHA.**

```bash
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaKit apps/mac/App apps/mac/scripts/transcription-energy.sh shared/config/transcription-bench-mac.json tools/tests/test_transcription_energy_capture.py docs/architecture/configuration.md docs/development docs/operations/build.md docs/platforms/mac.md docs/README.md
git commit -m 'Measure the complete Mac transcription pipeline'
```

Expected: checks exit 0, clean measured implementation. Required ordinary fake tests pass even while the explicitly documented diarizer/owner gate is open; this commit alone does not accept the feature.

- [ ] **6. Owner-only full-run energy; never run this while drafting.** Extend the existing proven terminal-sample/FIFO protocol into transcription-energy.sh. Parameterize the existing parser's process name as `delia-transcription-bench`, using its existing `report(..., process=...)`/`medians` argument, not a new regex that reads the wrong CPU column. The script builds before measurement, requires a clean tree, uses three runs and a distinct 60 s quiet baseline immediately before each, records CPU/GPU/ANE joules integrated over each actual sample interval, captures the final partial interval before acknowledging the bench, checks bench/sampler exit status, and cleans up on every path. It calls only `sudo -n`; unavailable owner authorization stops it. It must not print a suggestion to run an interactive sudo command. Include full ASR + diarization + ready persistence, with retention measured separately; no model/network download occurs inside an energy run.

Owner commands, only after the implementation and diarizer are accepted for measurement:

```bash
sudo -n true
DELIA_HW_TESTS=1 apps/mac/scripts/transcription-energy.sh english _prive/hour/english-hour.wav
DELIA_HW_TESTS=1 apps/mac/scripts/transcription-energy.sh russian _prive/hour/russian-hour.wav
```

The script derives selected engine and model paths from the validated config/index (optional explicit models argument); creates equal-length isolated microphone/system fixture WAVs and records that these are a reproducible workload, not a natural echo-free meeting. It also has a `capture` mode for the design's full 1-hour two-source recording plus final run, using the already-authorized capture harness and private reference work directory. Run three capture repetitions as well; publication may contain only aggregate measurements. The 10-minute quiet mode samples the app's own CPU and wakeups after all processing completes, labeling notification-driven work separately. Add one hardware-table row for `transcriptionFullRunEnergy` and one for `transcriptionCaptureEnergy` with these exact commands and authorization prerequisite.

Expected per workload: three paired successful baseline/run captures, CPU/GPU/ANE raw/baseline/net joules, median net total, process CPU, wall, peak footprint and maximum swap delta. Missing subsystem/process/terminal sample, failed or truncated run, or absent required diarization invalidates the measurement. Index them under `_prive/transcription/<full tested SHA>/energy/<workload>/`; compare to the engine-only gate as a decomposition, never demand the full pipeline consume no more energy than ASR alone. Compare later full-pipeline changes against this full baseline. A >20% increase requires an explanation supported by measurements.

- [ ] **7. Record only actual results.** Mac docs state date/hardware/power state, accepted variant/backend, tested SHA for each measurement, limits, sample counts, actual overlap/quality, live latency, Stop-to-ready, memory/swap, 2 h open, quiet and energy. Leave unexecuted cells explicitly not-run; do not put predicted values in the baseline. Document that 8 GB residency and macOS 26 are unverified unless actually measured. No UI acceptance is implied. Save the result documentation in Task 11's separate commit so its SHA is not mistaken for the implementation that produced the numbers.

### Complete bench/energy implementation for Task 10

Use a separate executable target depending on DeliaNotes, DeliaCore, DeliaSpeech, DeliaStore and DeliaAudio. The earlier SystemHarness block is its complete worker implementation. Add these files and tests; the resource helpers match the landed plan-1 functions. No app target links the bench.

`BenchMain.swift` (complete file):

```swift
import Foundation
import AVFoundation
import Darwin
import CryptoKit
import DeliaCore
import DeliaAudio
import DeliaSpeech
import DeliaStore
import DeliaNotes
struct BenchArguments {
    let mode:String,options:[String:String]
    init(_ args:[String]) throws {
        guard let first=args.first,["file-run","live-file","live-capture","hidden-recording","live-catch-up","scale"].contains(first),(args.count-1)%2==0 else {throw MetricError.invalid}
        mode=first;var values:[String:String]=[:]
        let allowed=Set(["--checkout","--models","--work","--output","--microphone","--system","--seconds","--energy-ready","--permissions-already-granted","--control"])
        for i in stride(from:1,to:args.count,by:2) {guard allowed.contains(args[i]),values[args[i]]==nil else {throw MetricError.invalid};values[args[i]]=args[i+1]}
        for key in ["--checkout","--models","--work","--output"] {guard values[key]?.hasPrefix("/")==true else {throw MetricError.invalid}}
        for key in ["--microphone","--system","--energy-ready"] {if let v=values[key],!v.hasPrefix("/"){throw MetricError.invalid}}
        if let control=values["--control"] {guard first=="hidden-recording",["true","false"].contains(control) else {throw MetricError.invalid}}
        if ["hidden-recording","live-catch-up"].contains(first) {
            guard values["--microphone"] != nil,values["--system"] != nil,values["--seconds"]==nil else {throw MetricError.invalid}
        }
        options=values
    }
    func url(_ key:String) throws->URL {guard let p=options[key] else {throw MetricError.invalid};return URL(fileURLWithPath:p)}
}
func requireNew(_ url:URL) throws {guard !FileManager.default.fileExists(atPath:url.path) else {throw MetricError.invalid}}
func writeResult(_ data:Data,to output:URL,ready:URL?) throws {
    try requireNew(output);if let ready {try requireNew(ready)}
    try data.write(to:output,options:.atomic)
    if let ready {
        try Data("ready\n".utf8).write(to:ready,options:.atomic)
        guard readLine()=="sampled" else {throw MetricError.invalid}
    }
}
func repeatWav(_ input:URL,to output:URL,seconds duration:Int,minimum:Int,copyBytes:Int) throws {
    guard duration>=minimum else {throw MetricError.invalid}
    let count=try recordedSampleCount(input);guard count>0 else {throw MetricError.invalid}
    let source=try FileHandle(forReadingFrom:input);defer{try? source.close()}
    var header=try source.read(upToCount:44)!;guard header.count==44 else {throw MetricError.invalid}
    let total=duration*sampleRate,bytes=total*2
    func put(_ value:UInt32,_ offset:Int){var v=value.littleEndian;withUnsafeBytes(of:&v){header.replaceSubrange(offset..<offset+4,with:$0)}}
    put(UInt32(bytes+36),4);put(UInt32(bytes),40);try requireNew(output)
    try header.write(to:output);let target=try FileHandle(forWritingTo:output);defer{try? target.close()};try target.seekToEnd()
    var left=bytes
    while left>0 {
        try source.seek(toOffset:44);var part=min(left,count*2)
        while part>0 {guard let data=try source.read(upToCount:min(part,copyBytes)),!data.isEmpty else {throw MetricError.invalid};try target.write(contentsOf:data);part-=data.count;left-=data.count}
    }
    try target.synchronize()
}
@main struct TranscriptionBench {
    static func main() async {
        do {try await execute(BenchArguments(Array(CommandLine.arguments.dropFirst())))}
        catch {FileHandle.standardError.write(Data("transcription-bench-failed\n".utf8));exit(1)}
    }
    static func execute(_ a:BenchArguments) async throws {
        guard ProcessInfo.processInfo.environment["DELIA_HW_TESTS"]=="1" else {throw MetricError.invalid}
        let checkout=try a.url("--checkout"),models=try a.url("--models"),work=try a.url("--work"),output=try a.url("--output")
        try requireNew(work);try requireNew(output)
        let configRoot=checkout.appending(path:"shared/config")
        let speechData=try Data(contentsOf:configRoot.appending(path:"speech.json"))
        let settings=try JSONDecoder().decode(TranscriptionSettings.self,from:Data(contentsOf:configRoot.appending(path:"transcription-mac.json")))
        let config=try SpeechConfig(json:speechData).withParakeet(version:settings.variant)
        let manifest=try ModelManifest(json:Data(contentsOf:configRoot.appending(path:"models-mac.json")))
        let parameters=try settings.parameters(speechData:speechData,me:"me",person:{"person-\($0)"})
        let captureConfig=try JSONDecoder().decode(CaptureConfig.self,from:Data(contentsOf:configRoot.appending(path:"recording.json")))
        let identity=try JSONSerialization.jsonObject(with:Data(contentsOf:configRoot.appending(path:"app.json"))) as? [String:Any]
        guard let displayName=identity?["displayName"] as? String else{throw MetricError.invalid}
        let store=try NoteStore(dir:DataDir.at(work),headerLimit:captureConfig.mac.headerLimitBytes)
        let pool=DecoderPool(factory:{_ in try ParakeetEngine.load(modelsDir:models,config:config,manifest:manifest)})
        let engine=SherpaDiarizationEngine(modelsDir:models,manifest:manifest,set:settings.diarizerSet,parameters:settings.diarization,threads:settings.threads,clusterDistance:settings.clusterDistance)
        let harness=SystemHarness(store:store,pool:pool,parameters:parameters,budget:settings.retentionBytes,
            diarize:{url,total,progress in try await engine.diarize(total:total,read:{try readWav(url,offset:$0,count:$1)},progress:progress)})
        let cpuBefore=try cpuSeconds(),swapBefore=try swapUsed()
        let began=Date(),encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let data:Data
        switch a.mode {
        case "hidden-recording","live-catch-up":
            let visibility=try JSONDecoder().decode(VisibilitySettings.self,from:Data(contentsOf:configRoot.appending(path:"transcription-bench-mac.json")))
            try visibility.validate()
            let harness=VisibilityHarness(store:store,parameters:parameters,live:settings.live,settings:visibility,
                factory:{try ParakeetEngine.load(modelsDir:models,config:config,manifest:manifest)})
            let input:[CaptureSource:URL] = [.microphone:try a.url("--microphone"),.system:try a.url("--system")]
            if a.mode=="hidden-recording" {data=try await encoder.encode(harness.hidden(input:input,control:a.options["--control"]=="true"))}
            else {data=try await encoder.encode(harness.catchUp(input:input))}
        case "live-file":data=try await encoder.encode(harness.liveFile(microphone:a.url("--microphone"),system:a.url("--system"),config:settings.live))
        case "live-capture":
            guard a.options["--permissions-already-granted"]=="true",let duration=a.options["--seconds"].flatMap(Double.init) else {throw MetricError.invalid}
            let capture=try JSONDecoder().decode(CaptureConfig.self,from:Data(contentsOf:configRoot.appending(path:"recording.json")))
            let folder=work.appending(path:"capture")
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let reference=try a.url("--microphone")
            guard seconds(try recordedSampleCount(reference))>=duration else {throw MetricError.invalid}
            let player=try AVAudioPlayer(contentsOf:reference);guard player.prepareToPlay(),player.play() else {throw MetricError.invalid}
            defer{player.stop()}
            let session=try CaptureSession(folder:folder,clock:CaptureClock(),config:capture,name:displayName,permitted:Set(CaptureSource.allCases)) {_ in}
            let (captured,report)=try await harness.liveCapture(session:session,seconds:duration,config:settings.live)
            guard captured.isComplete,captured.sources.count==2 else {throw MetricError.invalid}
            _=try await harness.fileRun(microphone:folder.appending(path:CaptureSource.microphone.file),system:folder.appending(path:CaptureSource.system.file))
            data=try encoder.encode(report)
        case "file-run","scale":
            var mic=try a.url("--microphone"),system=try a.url("--system")
            if a.mode=="scale" {
                let m=work.appending(path:"microphone-2h.wav"),s=work.appending(path:"system-2h.wav")
                try repeatWav(mic,to:m,seconds:settings.measurement.scaleSeconds,minimum:settings.measurement.scaleSeconds,copyBytes:settings.measurement.copyBytes);try repeatWav(system,to:s,seconds:settings.measurement.scaleSeconds,minimum:settings.measurement.scaleSeconds,copyBytes:settings.measurement.copyBytes);mic=m;system=s
            }
            let note=try await harness.fileRun(microphone:mic,system:system)
            let opened=a.mode=="scale" ? try await harness.scale(note,minimumSeconds:Double(settings.measurement.scaleSeconds)):0
            data=try JSONSerialization.data(withJSONObject:["status":"ready","wallSeconds":Date().timeIntervalSince(began),"openSeconds":opened,
                "words":note.body.lines.reduce(0){$0+normalizedWords($1.text).count},"people":note.body.speakers.count,"sources":note.header.recorded.count],options:[.sortedKeys])
        default:throw MetricError.invalid
        }
        let use=try footprint(),qos=priority()
        let envelope=try JSONSerialization.data(withJSONObject:["result":JSONSerialization.jsonObject(with:data),
            "resources":["wallSeconds":Date().timeIntervalSince(began),"cpuSeconds":try cpuSeconds()-cpuBefore,
            "peakBytes":use.peak,"footprintBytes":use.now,"swapBeforeBytes":swapBefore,"swapAfterBytes":try swapUsed(),"qos":qos.qos,"taskPriority":qos.task]],options:.sortedKeys)
        try writeResult(envelope,to:output,ready:a.options["--energy-ready"].map{URL(fileURLWithPath:$0)})
    }
}
```

`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/CaptureReplay.swift` (complete new file, Task 10):

```swift
#if DEBUG || DELIA_MEASUREMENTS
// Measurement support only; absent from the shipped Release app. Reuses the actual writer and tail.
import Foundation
import DeliaCore
@_spi(Measurement) public actor CaptureReplay {
    private var writers:[CaptureSource:WavWriter]=[:],tails:[CaptureSource:LiveTail]=[:]
    public init(folder:URL,capacity:Int) throws {
        guard capacity>0 else {throw CaptureRuleError.invalid}
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for source in CaptureSource.allCases {
            writers[source]=try WavWriter(folder.appending(path:source.file));tails[source]=LiveTail(capacity:capacity)
        }
    }
    public func append(_ audio:[Float],source:CaptureSource) throws {
        try writers[source]!.append(audio);tails[source]!.append(audio)
    }
    public func snapshot(_ source:CaptureSource)->LiveSlice {tails[source]!.snapshot()}
    public func finish() throws {for source in CaptureSource.allCases {try writers[source]!.end(at:tails[source]!.end)}}
}
#endif
```

`apps/mac/Packages/DeliaKit/Sources/DeliaTranscriptionBench/VisibilityHarness.swift` (complete new file, Task 10):

```swift
import Foundation
import CryptoKit
import Synchronization
import DeliaCore
@_spi(Measurement) import DeliaAudio
import DeliaSpeech
import DeliaStore
import DeliaNotes
struct VisibilitySettings:Codable,Sendable {
    let recordSeconds:Int,blockSeconds:Double,hiddenSeconds:Int,catchUpPositions:[Int]
    let timeoutSeconds:Double,checkMs:Int,maximumUncertaintyWhPerHour:Double
    func validate() throws {
        guard recordSeconds>=3600,blockSeconds.isFinite,blockSeconds>0,blockSeconds<=0.1,
              hiddenSeconds>30,catchUpPositions.count>=6,catchUpPositions.allSatisfy({$0>=hiddenSeconds}),
              timeoutSeconds.isFinite,timeoutSeconds>0,checkMs>0,
              maximumUncertaintyWhPerHour>0,maximumUncertaintyWhPerHour<=0.05 else {throw MetricError.invalid}
    }
}
final class VisibilityCounters:Sendable {
    struct Value:Sendable {var loads=0,decodes=0,successful=0,reads=0,wakes=0}
    let value=Mutex(Value())
    func reset(){value.withLock{$0=Value()}}
}
private struct CountedEngine:SpeechEngine {
    let base:any SpeechEngine,counters:VisibilityCounters
    var chunkPlan:ChunkPlan {base.chunkPlan}
    func decode(_ samples:[Float],at offset:Double) async->[TimedWord]? {
        counters.value.withLock{$0.decodes+=1}
        let result=await base.decode(samples,at:offset)
        if let result,!result.isEmpty {counters.value.withLock{$0.successful+=1}}
        return result
    }
}
struct HiddenReport:Codable {
    let arm:String,modelReady:Bool,recordSeconds:Double,wallSeconds:Double,cpuSeconds:Double,realtime:Bool
    let setupLoads:Int,setupDecodes:Int,liveLoads:Int,liveDecodes:Int,liveReads:Int,liveTimerWakes:Int,publications:Int
    let samples:[String:Int],wavSHA256:[String:String],tailSeconds:Double,completeWAVs:Bool
}
struct CatchUpTrial:Codable {
    let resident:Bool,position:Int,perSourceSeconds:[String:Double],successfulAtPublication:[String:Int]
    let wakesBeforePublication:[String:Int]
    let loads:Int,decodes:Int,firstLineSeconds:Double,bothSourcesSeconds:Double,latePublications:Int
}
struct CatchUpReport:Codable {
    let trials:[CatchUpTrial],firstLine:Distribution,bothSources:Distribution
    let firstSuccessfulDecodePublishes:Bool,waitedForPause:Bool,coldOrReloaded:Bool,resident:Bool
    let cacheState:String // Reloaded preserves the existing compiled cache; no cold-compilation claim.
}
@MainActor private final class VisibilityObservation {
    var ready=false,failure=false,publications=0,start:Double?,first:[String:Double]=[:],successful:[String:Int]=[:]
    var wakes:[String:Int]=[:]
    var onBoth:(()->Void)?
    func receive(_ note:StoredNote,now:Double,counters:VisibilityCounters) {
        publications+=1
        guard let start else{return}
        for source in CaptureSource.allCases where first[source.rawValue]==nil {
            if note.body.lines.contains(where:{$0.id.hasPrefix("live-"+source.rawValue+"-") && !$0.text.isEmpty}) {
                wakes[source.rawValue]=counters.value.withLock{$0.wakes}
                first[source.rawValue]=now-start;successful[source.rawValue]=counters.value.withLock{$0.successful}
            }
        }
        if first.count==2 {onBoth?()}
    }
}
private struct ReplaySource {
    let url:URL,total:Int,capacity:Int
    private var start=0,cache:[Float]=[]
    init(url:URL,capacity:Int) throws {
        self.url=url;self.capacity=capacity;total=try recordedSampleCount(url)
        guard total>0,capacity>0 else {throw MetricError.invalid}
    }
    mutating func read(cursor:Int,count:Int) throws->[Float] {
        var result:[Float]=[]
        while result.count<count {
            let position=(cursor+result.count)%total
            if cache.isEmpty || position<start || position>=start+cache.count {
                start=position;cache=try readWav(url,offset:start,count:min(capacity,total-start))
                guard !cache.isEmpty else {throw MetricError.invalid}
            }
            let n=min(count-result.count,start+cache.count-position)
            result+=cache[(position-start)..<(position-start+n)]
        }
        return result
    }
}
@MainActor struct VisibilityHarness {
    let store:NoteStore,parameters:RunParameters,live:LiveParameters,settings:VisibilitySettings
    let factory:@Sendable()throws->any SpeechEngine
    private func wait(_ condition:()->Bool) async throws {
        let began=ContinuousClock.now
        while !condition() {
            guard began.duration(to:.now) < .seconds(settings.timeoutSeconds) else {throw MetricError.invalid}
            try await Task.sleep(for:.milliseconds(settings.checkMs))
        }
    }
    private func composition(_ counters:VisibilityCounters,_ observed:VisibilityObservation,_ clock:LiveClock)->(TranscriptionCoordinator,DecoderPool) {
        let pool=DecoderPool(factory:{_ in
            counters.value.withLock{$0.loads+=1}
            return CountedEngine(base:try factory(),counters:counters)
        })
        let measuredClock=LiveClock(now:clock.now,sleepUntil:{deadline in
            try await clock.sleepUntil(deadline);counters.value.withLock{$0.wakes+=1}
        })
        let coordinator=TranscriptionCoordinator(store:store,pool:pool,parameters:parameters,live:live,budget:0,
            download:{_ in},cancelDownload:{_ in},loader:ModelLoader(pool:pool,minimum:{_ in samples(live.minimumInputSeconds)},isDiarizer:{_ in false},firstDiarizerLoad:{_ in}),
            diarizer:{throw MetricError.invalid},speakerNames:liveSpeakers(me:"me",others:"others"),
            saved:{observed.receive($0,now:clock.now(),counters:counters)},progress:{_ in},retained:{_ in},
            modelState:{_,_,state in
                if state == .ready {observed.ready=true}
                if case .failed=state {observed.failure=true}
            },liveClock:measuredClock)
        return (coordinator,pool)
    }
    private func prepared(_ coordinator:TranscriptionCoordinator,_ observation:VisibilityObservation) async throws {
        await coordinator.models.request(parameters.engineKey)
        try await wait{observation.ready || observation.failure}
        guard observation.ready,!observation.failure else {throw MetricError.invalid}
    }
    private func recording(_ position:Int,input:[CaptureSource:URL]) async throws->(StoredNote,CaptureReplay) {
        let note=try await store.create(startMs:Int64(position+1),title:"benchmark",startLocal:"")
        _=try await store.beginCapture(note.header.id,generation:"measurement")
        for source in CaptureSource.allCases {try await store.participate(note.header.id,generation:"measurement",source:source)}
        return (note,try CaptureReplay(folder:store.folder(note.header.id),capacity:samples(live.keepSeconds)))
    }
    private func feed(_ replay:CaptureReplay,input:[CaptureSource:URL],duration:Int,realtime:Bool) async throws {
        guard duration>0,Set(input.keys)==Set(CaptureSource.allCases) else {throw MetricError.invalid}
        var streams:[CaptureSource:ReplaySource]=[:]
        for source in CaptureSource.allCases {streams[source]=try ReplaySource(url:input[source]!,capacity:samples(live.keepSeconds))}
        let total=samples(Double(duration)),block=max(1,samples(settings.blockSeconds)),clock=LiveClock.continuous()
        var cursor=0
        while cursor<total {
            try Task.checkCancellation();let n=min(block,total-cursor)
            for source in CaptureSource.allCases {
                let part=try streams[source]!.read(cursor:cursor,count:n);try await replay.append(part,source:source)
            }
            cursor+=n
            if realtime {try await clock.sleepUntil(seconds(cursor))}
        }
    }
    func hidden(input:[CaptureSource:URL],control:Bool,realtime:Bool=true,duration:Int?=nil) async throws->HiddenReport {
        let counters=VisibilityCounters(),observed=VisibilityObservation(),clock=LiveClock.continuous()
        let (coordinator,_)=composition(counters,observed,clock)
        try await prepared(coordinator,observed)
        let setup=counters.value.withLock{$0};counters.reset()
        let (note,replay)=try await recording(0,input:input)
        if !control {
            coordinator.captureRequested();coordinator.captureStarted(id:note.header.id,generation:"measurement",read:{source in
                counters.value.withLock{$0.reads+=1};let slice=await replay.snapshot(source)
                return TranscriptionSlice(start:slice.start,samples:slice.samples)
            })
            coordinator.setLiveViewVisible(false)
        }
        let duration=duration ?? settings.recordSeconds,start=clock.now(),cpu=try cpuSeconds()
        do {try await feed(replay,input:input,duration:duration,realtime:realtime);try await replay.finish()}
        catch {coordinator.captureEnded();await coordinator.drainLive();throw error}
        coordinator.captureEnded();await coordinator.drainLive()
        let use=counters.value.withLock{$0}
        var counts:[String:Int]=[:],hashes:[String:String]=[:]
        for source in CaptureSource.allCases {
            let url=try store.folder(note.header.id).appending(path:source.file)
            counts[source.rawValue]=try recordedSampleCount(url);hashes[source.rawValue]=try fileSHA256(url,blockBytes:max(1,samples(settings.blockSeconds)*2))
        }
        let tail=await replay.snapshot(.microphone)
        return HiddenReport(arm:control ? "recording-alone":"hidden-recording",modelReady:observed.ready,
            recordSeconds:Double(duration),wallSeconds:clock.now()-start,cpuSeconds:try cpuSeconds()-cpu,realtime:realtime,
            setupLoads:setup.loads,setupDecodes:setup.decodes,liveLoads:use.loads,liveDecodes:use.decodes,liveReads:use.reads,
            liveTimerWakes:use.wakes,publications:observed.publications,samples:counts,wavSHA256:hashes,
            tailSeconds:seconds(tail.samples.count),completeWAVs:counts.values.allSatisfy{$0==samples(Double(duration))})
    }
    func catchUp(input:[CaptureSource:URL],positions:[Int]?=nil) async throws->CatchUpReport {
        var rows:[CatchUpTrial]=[]
        for resident in [false,true] {
            for position in positions ?? settings.catchUpPositions {
                let counters=VisibilityCounters(),observed=VisibilityObservation(),clock=LiveClock.continuous()
                let (coordinator,pool)=composition(counters,observed,clock)
                try await prepared(coordinator,observed)
                let held=resident ? try await pool.acquire(parameters.engineKey,priority:.userInitiated):nil
                let (note,replay)=try await recording(position,input:input)
                do {
                    try await feed(replay,input:input,duration:position,realtime:false);try await replay.finish()
                    coordinator.captureRequested();coordinator.captureStarted(id:note.header.id,generation:"measurement",read:{source in
                        counters.value.withLock{$0.reads+=1};let value=await replay.snapshot(source)
                        return TranscriptionSlice(start:value.start,samples:value.samples)
                    })
                    counters.reset();observed.start=clock.now()
                    observed.onBoth={coordinator.setLiveViewVisible(false)}
                    coordinator.setLiveViewVisible(true)
                    try await wait{observed.first.count==2 || observed.failure}
                    guard !observed.failure,observed.first.count==2 else {throw MetricError.invalid}
                    let publications=observed.publications
                    coordinator.stopAccepting();coordinator.captureEnded();await coordinator.drainLive()
                    if let held {await pool.release(held)}
                    let count=counters.value.withLock{$0}
                    rows.append(CatchUpTrial(resident:resident,position:position,perSourceSeconds:observed.first,
                        successfulAtPublication:observed.successful,wakesBeforePublication:observed.wakes,loads:count.loads,decodes:count.decodes,
                        firstLineSeconds:observed.first.values.min()!,bothSourcesSeconds:observed.first.values.max()!,
                        latePublications:observed.publications-publications))
                } catch {
                    coordinator.captureEnded();await coordinator.drainLive();if let held {await pool.release(held)};throw error
                }
            }
        }
        let immediate=rows.allSatisfy {Array($0.successfulAtPublication.values).sorted()==[1,2] && $0.latePublications==0 && $0.wakesBeforePublication.values.allSatisfy{$0==0}}
        guard immediate else {throw MetricError.invalid}
        return CatchUpReport(trials:rows,firstLine:try Distribution(rows.map(\.firstLineSeconds)),bothSources:try Distribution(rows.map(\.bothSourcesSeconds)),
            firstSuccessfulDecodePublishes:immediate,waitedForPause:rows.contains{$0.wakesBeforePublication.values.contains{$0>0}},coldOrReloaded:rows.contains{!$0.resident},resident:rows.contains{$0.resident},cacheState:"existing-compiled-cache")
    }
}
func fileSHA256(_ url:URL,blockBytes:Int) throws->String {
    let file=try FileHandle(forReadingFrom:url);defer{try? file.close()};var hash=SHA256()
    while let data=try file.read(upToCount:blockBytes),!data.isEmpty {hash.update(data:data)}
    return hash.finalize().map{String(format:"%02x",$0)}.joined()
}
```

`shared/config/transcription-bench-mac.json` (complete new file, Task 10):

```json
{
  "recordSeconds": 3600,
  "blockSeconds": 0.02,
  "hiddenSeconds": 60,
  "catchUpPositions": [60, 120, 180, 240, 300, 360],
  "timeoutSeconds": 30,
  "checkMs": 10,
  "maximumUncertaintyWhPerHour": 0.05
}
```

`apps/mac/Packages/DeliaKit/Tests/DeliaTranscriptionBenchTests/VisibilityHarnessTests.swift` (complete new file, Task 10):

```swift
import Foundation
import Testing
import DeliaCore
import DeliaSpeech
import DeliaStore
import DeliaNotes
@testable import DeliaTranscriptionBench
// spec: recording R34 R35
@Test func visibilityModesRejectMissingInputsAndInvalidConfiguration() throws {
    let common=["--checkout","/tmp/c","--models","/tmp/m","--work","/tmp/w","--output","/tmp/o"]
    for mode in ["hidden-recording","live-catch-up"] {
        #expect(throws:MetricError.self){try BenchArguments([mode]+common)}
        let args=try BenchArguments([mode]+common+["--microphone","/tmp/a","--system","/tmp/b"])
        #expect(args.mode==mode)
    }
    let bad=VisibilitySettings(recordSeconds:60,blockSeconds:0.02,hiddenSeconds:60,catchUpPositions:[60],timeoutSeconds:1,checkMs:1,maximumUncertaintyWhPerHour:0.05)
    #expect(throws:MetricError.self){try bad.validate()}
}
private struct FixtureDecoder:SpeechEngine {
    let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000)
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {[TimedWord(text:"tail",start:offset,end:offset+0.1)]}
}
// spec: recording R34 R35; uses the real coordinator, file writer, live ring, pool and store.
@Test @MainActor func visibilityHarnessRequiresReadyMatchesWAVsAndPublishesBothSourcesOnFirstDecode() async throws {
    let root=(0..<7).reduce(URL(filePath:#filePath)){p,_ in p.deletingLastPathComponent()}
    let work=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    defer{try? FileManager.default.removeItem(at:work)}
    let store=try NoteStore(dir:DataDir.at(work),headerLimit:262144)
    let speech=try Data(contentsOf:root.appending(path:"shared/config/speech.json"))
    var json=try #require(JSONSerialization.jsonObject(with:Data(contentsOf:root.appending(path:"shared/config/transcription-mac.json"))) as? [String:Any])
    json["diarizerAccepted"]=true // Fixture composition only, never a qualification artifact.
    let t=try JSONDecoder().decode(TranscriptionSettings.self,from:JSONSerialization.data(withJSONObject:json))
    var p=try t.parameters(speechData:speech,me:"me",person:{"person-\($0)"});p.needsDiarization=false
    let settings=VisibilitySettings(recordSeconds:3600,blockSeconds:0.02,hiddenSeconds:60,catchUpPositions:[60,120,180,240,300,360],timeoutSeconds:3,checkMs:1,maximumUncertaintyWhPerHour:0.05)
    let harness=VisibilityHarness(store:store,parameters:p,live:t.live,settings:settings,factory:{FixtureDecoder()})
    let wav=root.appending(path:"shared/fixtures/speech/two-voices.wav"),inputs:[CaptureSource:URL]=[.microphone:wav,.system:wav]
    let hidden=try await harness.hidden(input:inputs,control:false,realtime:false,duration:31)
    let control=try await harness.hidden(input:inputs,control:true,realtime:false,duration:31)
    #expect(hidden.modelReady && control.modelReady);#expect(hidden.setupLoads==1 && hidden.setupDecodes==1)
    #expect(hidden.liveLoads==0 && hidden.liveDecodes==0 && hidden.liveReads==0 && hidden.liveTimerWakes==0 && hidden.publications==0)
    #expect(hidden.wavSHA256==control.wavSHA256);#expect(hidden.completeWAVs && hidden.tailSeconds==30)
    let report=try await harness.catchUp(input:inputs,positions:[31])
    #expect(report.trials.count==2);#expect(report.firstSuccessfulDecodePublishes && !report.waitedForPause)
    #expect(report.trials.allSatisfy{$0.latePublications==0 && $0.perSourceSeconds.count==2})
    let failing=VisibilityHarness(store:store,parameters:p,live:t.live,settings:settings,factory:{throw SpeechError.modelMissing("fixture")})
    do {_=try await failing.hidden(input:inputs,control:false,realtime:false,duration:1);Issue.record("not-ready measurement accepted")}
    catch MetricError.invalid {}
}
```

`BenchResources.swift` (complete file):

```swift
import Foundation
import Darwin
struct BenchError: Error, CustomStringConvertible {
    let description: String
}

/// The process's memory footprint in bytes, as Activity Monitor counts it: `phys_footprint` now and its lifetime
/// peak, from `proc_pid_rusage`.
func footprint() throws -> (now: UInt64, peak: UInt64) {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    guard ok == 0 else { throw BenchError(description: "proc_pid_rusage failed; no memory numbers") }
    return (info.ri_phys_footprint, info.ri_lifetime_max_phys_footprint)
}

/// The process's CPU time so far, user plus system, in seconds, from `getrusage`.
func cpuSeconds(read: (UnsafeMutablePointer<rusage>) -> Int32 = { getrusage(RUSAGE_SELF, $0) }) throws -> Double {
    var usage = rusage()
    guard read(&usage) == 0 else { throw BenchError(description: "getrusage failed; no CPU numbers") }
    func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
}

/// Swap in use in bytes, from `sysctl vm.swapusage`; a failed read fails the run.
func swapUsed(read: (UnsafeMutableRawPointer, UnsafeMutablePointer<Int>) -> Int32 = { sysctlbyname("vm.swapusage", $0, $1, nil, 0) }) throws -> UInt64 {
    var usage = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    guard withUnsafeMutablePointer(to: &usage, { read($0, &size) }) == 0, size == MemoryLayout<xsw_usage>.size else {
        throw BenchError(description: "sysctl vm.swapusage failed; no swap numbers")
    }
    return usage.xsu_used
}

/// The priority the current task runs at: the QoS class of the thread and Swift's task priority. The measurement
/// is valid only at utility.
func priority() -> (qos: String, task: String) {
    let qos: String = switch qos_class_self() {
    case QOS_CLASS_USER_INTERACTIVE: "userInteractive"
    case QOS_CLASS_USER_INITIATED: "userInitiated"
    case QOS_CLASS_DEFAULT: "default"
    case QOS_CLASS_UTILITY: "utility"
    case QOS_CLASS_BACKGROUND: "background"
    default: "unspecified"
    }
    let task: String = switch Task.currentPriority {
    case .userInitiated: "userInitiated"
    case .utility: "utility"
    case .background: "background"
    default: "other(\(Task.currentPriority.rawValue))"
    }
    return (qos, task)
}

func now() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1e9
}
```

`SystemHarnessTests.swift` (complete file):

```swift
import DeliaSpeech
import DeliaNotes
import Foundation
import Testing
@testable import DeliaTranscriptionBench
import DeliaCore
import DeliaStore
// spec: recording R34
@Test func perWordMetricsRejectMissingSourcesAndEnforceTheBoundary() async throws {
    #expect(throws:MetricError.self){try Distribution([])}
    #expect(throws:MetricError.self){try Distribution([.nan])}
    #expect(try Distribution([0,1,2]).p95==2)
    let trace=LiveTrace()
    await trace.observe(.microphone,[LiveWord(id:0,word:TimedWord(text:"x",start:0,end:1))],at:2)
    do {_ = try await trace.report();Issue.record("missing system accepted")}catch MetricError.invalid{}
    await trace.observe(.system,[LiveWord(id:0,word:TimedWord(text:"x",start:0,end:1))],at:3)
    await trace.blank(64000)
    #expect(try await trace.report().sources.count==2)
    #expect(try await trace.report().droppedSamples==0)
    #expect(try await trace.report().unrecoveredBlankSamples==64000)
    let atBoundary=LiveReport(words:[],sources:try CaptureSource.allCases.map{SourceLatency(source:$0.rawValue,latency:try Distribution([6]))},droppedSamples:0)
    try requireLiveLatency(atBoundary,maximumSeconds:6)
    let above=LiveReport(words:[],sources:try CaptureSource.allCases.map{SourceLatency(source:$0.rawValue,latency:try Distribution([6.001]))},droppedSamples:0)
    #expect(throws:MetricError.self){try requireLiveLatency(above,maximumSeconds:6)}
}
// spec: recording R12 R35
@Test func systemTraceRejectsOutOfOrderAndUnsavedRuns() async throws {
    let trace=RunTrace(),token=RunToken(id:"1",generation:"g",languageRevision:0)
    await trace.bind(token)
    let value=RunProgress(token:token,sequence:1,stage:.preparing,completed:0,total:0)
    try await trace.progress(value)
    do {try await trace.progress(value);Issue.record("duplicate accepted")}catch MetricError.invalid{}
    do {_ = try await trace.result();Issue.record("unsaved run accepted")}catch MetricError.invalid{}
}
// spec: recording R35
@Test func terminalHandshakeCannotOverwriteAndArgumentsAreStrict() throws {
    #expect(throws:MetricError.self){try BenchArguments(["file-run","--work","relative"])}
    let root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    defer{try? FileManager.default.removeItem(at:root)}
    let output=root.appending(path:"report.json")
    try writeResult(Data("{}".utf8),to:output,ready:nil)
    #expect(throws:MetricError.self){try writeResult(Data("bad".utf8),to:output,ready:nil)}
    #expect(try Data(contentsOf:output)==Data("{}".utf8))
}
// spec: recording R2 R5 R33 R35; exercise actual closed-WAV/store/runner composition without a model.
@Test @MainActor func fileHarnessSavesBothSourcesAndOpensItsResult() async throws {
    final class Decoder:SpeechEngine,Sendable {
        let chunkPlan=ChunkPlan(maxSamples:32000,quietWindow:1600,search:4000)
        func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {[TimedWord(text:"hello",start:offset,end:offset+0.2)]}
    }
    let root=(0..<7).reduce(URL(filePath:#filePath)){p,_ in p.deletingLastPathComponent()}
    let work=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString);defer{try? FileManager.default.removeItem(at:work)}
    let store=try NoteStore(dir:DataDir.at(work),headerLimit:262144),decoder=Decoder(),pool=DecoderPool(factory:{_ in decoder})
    let p=RunParameters(engineKey:"fake",chunkPlan:decoder.chunkPlan,transcript:.init(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6),autoSeconds:20,cyrillicShare:0.6,callWords:5,roomWords:20,fingerprint:String(repeating:"a",count:64),meName:"me",activityReason:"test",personName:{"p\($0)"},needsDiarization:true)
    let harness=SystemHarness(store:store,pool:pool,parameters:p,budget:Int64.max,diarize:{_,total,progress in await progress(total,total);return []})
    let audio=root.appending(path:"shared/fixtures/speech/two-voices.wav")
    let result=try await harness.fileRun(microphone:audio,system:audio)
    #expect(result.header.status == .ready);#expect(result.header.recorded.count==2)
    #expect(try await harness.scale(result,minimumSeconds:50)>=0)
    #expect(await pool.admission.occupancy().isEmpty)
}
```

`transcription-energy.sh` (complete file):

```bash
#!/bin/bash
# Owner-only battery acceptance. Sourcing defines functions without running hardware.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/speech-energy.sh"
validate_capture() {
    python3 - "$1" "$2" <<'PYTHON'
import sys
from pathlib import Path
sys.path.insert(0,"tools")
from delialib.energy import parse
parse(Path(sys.argv[1]).read_text(),terminal_process="delia-transcription-bench" if sys.argv[2]=="bench" else None)
PYTHON
}
transcription_main() {
cd "$(dirname "${BASH_SOURCE[0]}")/../../.."
[ "${DELIA_HW_TESTS:-}" = 1 ] || fail "hardware-opt-in-required"
[ -z "$(git status --porcelain)" ] || fail "dirty-checkout"
workload=$1
case "$workload" in english|russian) mode=file-run ;; capture) mode=live-capture ;; *) fail "invalid-workload" ;; esac
wav=$(python3 -c 'import pathlib,sys;print(pathlib.Path(sys.argv[1]).resolve(strict=True))' "$2")
load_settings "$PWD"
models=${3:-${DELIA_MODELS_DIR:-$HOME/Library/Application Support/$identifier/models}}
sudo -n true 2>/dev/null || fail "owner-authorization-unavailable"
pmset -g batt | grep -q "Battery Power" || fail "battery-required"
swift build --package-path apps/mac/Packages/DeliaKit -c release -Xswiftc -DDELIA_MEASUREMENTS --product delia-transcription-bench
bench="$(swift build --package-path apps/mac/Packages/DeliaKit -c release -Xswiftc -DDELIA_MEASUREMENTS --show-bin-path)/delia-transcription-bench"
[ -z "$(git status --porcelain)" ] || fail "build-changed-checkout"
gate="$PWD/_prive/transcription/$(git rev-parse HEAD)/energy/$workload"
[ ! -e "$gate" ] || fail "evidence-already-exists"
mkdir -p "$gate"
samplers=cpu_power,gpu_power,ane_power,tasks
capture_seconds=$(python3 -I -c 'import json;print(json.load(open("shared/config/transcription-mac.json"))["measurement"]["captureSeconds"])')
initialize_capture
pairs=()
for run in $(seq 1 "$runs"); do
    baseline="$gate/baseline-$run.txt"; capture="$gate/run-$run.txt"
    sample baseline "$baseline" sleep "$seconds_baseline"
    args=("$mode" --checkout "$PWD" --models "$models" --work "$gate/work-$run" --output "$gate/result-$run.json")
    if [ "$mode" = file-run ]; then args+=(--microphone "$wav" --system "$wav")
    else args+=(--seconds "$capture_seconds" --permissions-already-granted true --microphone "$wav")
    fi
    sample bench "$capture" "$bench" "${args[@]}"
    pairs+=("$capture" "$baseline")
done
python3 - "$gate" "${pairs[@]}" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0,'tools')
from delialib.energy import medians
lines,errors=medians(list(zip(sys.argv[2::2],sys.argv[3::2])),process='delia-transcription-bench')
if errors:raise SystemExit('transcription-energy-invalid')
Path(sys.argv[1],'energy.txt').write_text('\n'.join(lines)+'\n')
PY

}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then transcription_main "$@"; fi
```

`test_transcription_energy_capture.py` (complete file):

```python
"""Exercise the sampler/child handshake without root, models or hardware."""
import json
import os
import signal
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "apps/mac/scripts/transcription-energy.sh"

SAMPLER = r'''
import os, pathlib, signal, sys, time
capture, events, mode = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
def sample(*_):
    if mode == "dead":
        sys.exit(7)
    with capture.open("a") as out:
        out.write("*** Sampled system activity (test) (500.00ms elapsed) ***\n")
        if mode != "missing-tasks":
            out.write("*** Running tasks ***\nName ID CPU ms/s samp ms/s User%\n")
            name = "other-process" if mode == "missing-bench" else "delia-transcription-bench"
            out.write(f"{name} 4242 100 100 95\n")
        out.write("**** Processor usage ****\nCPU Power: 100 mW\n")
        out.flush()
        if mode == "truncated":
            return
        time.sleep(0.2)
        out.write("GPU Power: 0 mW\nANE Power: 50 mW\n")
        with events.open("a") as event:
            event.write("complete\n")
        out.write("Combined Power (CPU + GPU + ANE): 150 mW\n")
        out.flush()
signal.signal(signal.SIGUSR1, sample)
signal.signal(signal.SIGINT, lambda *_: sys.exit(0))
pathlib.Path(os.environ["TEST_ROOT"], "sampler.pid").write_text(str(os.getpid()))
while True:
    signal.pause()
'''

CHILD = r'''
import pathlib, sys
mode, capture, events, output = sys.argv[1:5]
if mode == "failed-child":
    sys.exit(7)
ready = pathlib.Path(sys.argv[sys.argv.index("--energy-ready") + 1])
print('{"complete": true}', flush=True)
ready.write_text("ready\n")
ack = sys.stdin.readline()
with pathlib.Path(events).open("a") as event:
    event.write("ack\n")
assert ack == "sampled\n"
assert pathlib.Path(capture).read_text().rstrip().endswith("Combined Power (CPU + GPU + ANE): 150 mW")
if mode == "failed-after-ready":
    sys.exit(7)
pathlib.Path(output).write_text('{"complete": true}\n')
'''

# PATH fakes exercise the real sudo command boundary and a separate sudo/child PID.
SUDO = r'''
import os, pathlib, signal, subprocess, sys
root = pathlib.Path(os.environ["TEST_ROOT"])
assert sys.argv[1] == "-n", "sudo must never prompt"
args = sys.argv[2:]
if args[0] == "powermetrics":
    root.joinpath("sudo.pid").write_text(str(os.getpid()))
    child = subprocess.Popen([sys.executable, str(root / "sampler.py"), str(root / "capture.txt"),
                              str(root / "events.txt"), os.environ["TEST_MODE"]])
    signal.signal(signal.SIGINT, lambda *_: child.send_signal(signal.SIGINT))
    sys.exit(child.wait())
assert args[0] == "kill"
with root.joinpath("signals.txt").open("a") as stream:
    stream.write(" ".join(args[1:]) + "\n")
if os.environ["TEST_MODE"] == "shutdown-refused" and args[1] in ("-INT", "-KILL"):
    sys.exit(1)
if os.environ["TEST_MODE"] == "shutdown-stuck" and args[1] == "-INT":
    sys.exit(0)
sig = {"-INFO": signal.SIGUSR1, "-INT": signal.SIGINT, "-KILL": signal.SIGKILL}[args[1]]
try:
    os.kill(int(args[2]), sig)
except ProcessLookupError:
    sys.exit(1)
'''

HARNESS = r'''
source "$1"
initialize_capture
kill() {
    if [ "$TEST_MODE" = root-owned ] && [ "$1" = -0 ]; then
        for file in "$TEST_ROOT/sudo.pid" "$TEST_ROOT/sampler.pid"; do
            if [ -f "$file" ] && [ "$2" = "$(cat "$file")" ]; then
                echo "kill: ($2) - Operation not permitted (EPERM)" >&2
                return 1
            fi
        done
    fi
    builtin kill "$@"
}
find_sampler() {
    [ "$TEST_MODE" != discovery-failed ] || return 1
    [ -f "$TEST_ROOT/sampler.pid" ] && cat "$TEST_ROOT/sampler.pid"
}
samplers=cpu_power,gpu_power,ane_power,tasks
sample_interval=0.05
poll_interval=0.02
timeout_seconds=2
sample bench "$TEST_ROOT/capture.txt" "$TEST_PYTHON" "$TEST_ROOT/child.py" "$TEST_MODE" "$TEST_ROOT/capture.txt" "$TEST_ROOT/events.txt" "$TEST_ROOT/result.json"
'''


class SpeechEnergyCapture(unittest.TestCase):
    def run_capture(self, mode):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        (root / "sampler.py").write_text(SAMPLER)
        (root / "child.py").write_text(CHILD)
        sudo = root / "sudo"
        sudo.write_text(f"#!{sys.executable}\n" + SUDO)
        sudo.chmod(0o755)
        env = dict(os.environ, TEST_ROOT=str(root), TEST_MODE=mode, TEST_PYTHON=sys.executable,
                   PATH=str(root) + os.pathsep + os.environ["PATH"])
        # A deliberately unterminated child must not keep communicate()'s pipes open after the script exits.
        with (root / "stdout.txt").open("w") as out, (root / "stderr.txt").open("w") as err:
            process = subprocess.Popen(["bash", "-c", HARNESS, "test", str(SCRIPT)], cwd=ROOT,
                                       env=env, stdout=out, stderr=err, start_new_session=True)
            try:
                process.wait(timeout=15)
                result = subprocess.CompletedProcess(process.args, process.returncode,
                    (root / "stdout.txt").read_text(), (root / "stderr.txt").read_text())
                if mode != "shutdown-refused":
                    for pid_file in (root / "sudo.pid", root / "sampler.pid"):
                        if pid_file.exists():
                            with self.assertRaises(ProcessLookupError, msg=f"live process: {pid_file.name}"):
                                os.kill(int(pid_file.read_text()), 0)
            except subprocess.TimeoutExpired:
                self.fail("capture/cleanup did not finish within 15 seconds")
            finally:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait(timeout=5)
        capture = root / "capture.txt"
        self.assertTrue(capture.exists(), result.stderr)
        return root, result, capture.read_text()

    # spec: speech R1; hardware-tests.md bounded sampler shutdown contract.
    def test_root_owned_sampler_is_stopped_when_kill_zero_returns_eperm(self):
        root, result, capture = self.run_capture("root-owned")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("DELIA_CAPTURE_OK", capture)
        self.assertIn("-INT " + (root / "sampler.pid").read_text(), (root / "signals.txt").read_text())

    def test_discovery_failure_stops_sudo_without_a_sampler_pid(self):
        root, result, capture = self.run_capture("discovery-failed")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DELIA_CAPTURE_FAILED", capture)
        self.assertIn("-INT " + (root / "sudo.pid").read_text(), (root / "signals.txt").read_text())

    def test_shutdown_timeout_escalates_to_kill_and_rejects_the_capture(self):
        root, result, capture = self.run_capture("shutdown-stuck")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DELIA_CAPTURE_FAILED", capture)
        self.assertNotIn("DELIA_CAPTURE_OK", capture)
        self.assertIn("-KILL " + (root / "sampler.pid").read_text(), (root / "signals.txt").read_text())
        self.assertIn("did not terminate", result.stderr)

    def test_shutdown_signal_failure_is_reported_and_cannot_wait_forever(self):
        _, result, capture = self.run_capture("shutdown-refused")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DELIA_CAPTURE_FAILED", capture)
        self.assertIn("termination failed", result.stderr)

    def test_complete_power_without_tasks_or_terminal_bench_never_acknowledges(self):
        for mode in ("missing-tasks", "missing-bench"):
            with self.subTest(mode=mode):
                root, result, capture = self.run_capture(mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("DELIA_CAPTURE_FAILED", capture)
                self.assertFalse((root / "result.json").exists())
                self.assertNotIn("ack", (root / "events.txt").read_text())

    def test_measurement_settings_and_identity_come_from_config(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            config = root / "shared/config"
            config.mkdir(parents=True)
            (config / "app.json").write_text(json.dumps({"identifier": "example.energy-test"}))
            (config / "speech.json").write_text(json.dumps({"energy": {
                "runs": 5, "baselineSeconds": 7, "sampleIntervalSeconds": 0.4,
                "pollIntervalSeconds": 0.03, "timeoutSeconds": 2}}))
            result = subprocess.run(["bash", "-c",
                'source "$1"; load_settings "$2"; printf "%s\\n" "$identifier" "$runs" "$seconds_baseline" '
                '"$sample_interval" "$poll_interval" "$timeout_seconds"', "test", str(SCRIPT), str(root)],
                capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.splitlines(), ["example.energy-test", "5", "7", "0.4", "0.03", "2"])

    def test_acknowledgement_waits_for_a_complete_terminal_sample(self):
        root, result, capture = self.run_capture("complete")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((root / "events.txt").read_text().splitlines(), ["complete", "ack"])
        self.assertTrue((root / "result.json").exists())
        self.assertTrue(capture.rstrip().endswith("DELIA_CAPTURE_OK"))

    def test_a_failed_child_is_rejected_before_and_after_ready(self):
        for mode in ("failed-child", "failed-after-ready"):
            with self.subTest(mode=mode):
                root, result, capture = self.run_capture(mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("DELIA_CAPTURE_FAILED", capture)
                self.assertNotIn("DELIA_CAPTURE_OK", capture)
                self.assertFalse((root / "result.json").exists())

    def test_a_dead_sampler_never_acknowledges_the_child(self):
        self.assert_sampler_failure("dead")

    def test_a_truncated_terminal_sample_never_acknowledges_the_child(self):
        self.assert_sampler_failure("truncated")

    def assert_sampler_failure(self, mode):
        root, result, capture = self.run_capture(mode)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("DELIA_CAPTURE_FAILED", capture)
        self.assertNotIn("DELIA_CAPTURE_OK", capture)
        self.assertFalse((root / "result.json").exists())
        self.assertFalse((root / "events.txt").exists(), "no acknowledgement before a complete sample")


if __name__ == "__main__":
    unittest.main()
```

## Task 11 [Mac] + [Owner]: Evidence, current documentation and acceptance

**Files:** update `docs/platforms/mac.md`, `docs/specs/recording.md`, `voice-prints.md`, `setup.md`, `models.md`, `speech.md`, `note.md`, architecture/dependency/privacy/storage docs and hardware-test rows; `docs/README.md` generated. Add the evidence validator to `tools/delialib/transcription_evidence.py` and its tests if not already introduced with the harness. Evidence JSON and raw artifacts remain in `_prive/transcription/`.

**Interfaces — Consumes:** clean tested implementation SHA, engine gate index, every named hardware artifact, config/model fingerprints, ordinary check logs. **Produces:** an auditable system-stage decision and actual current-state docs. No declaration of system acceptance based solely on build/download/API availability.

**Rules restated:** all prerequisites and required hardware cases must actually pass; AMI/two-voices limits cannot be lowered to fit the candidate. Eligible model provenance and calibrated linking remain explicit gates. System measurements include diarization and both audio sources. A skipped owner measurement is not zero energy or a pass. A change affecting measured code/config invalidates the affected evidence; a docs-only SHA may cite older measured SHAs with an explicit justification. Logs/index never contain call content/home paths/URLs/secrets. Docs describe current behavior with their code scope line, not plan/task history. No UI or Windows acceptance is claimed here.

- [ ] **1. Add failing evidence-validator tests.** Missing file, wrong digest, path traversal, nonfinite metrics, an empty measurement list, `status:not-run`, missing source count, unaccepted diarizer, missing energy run 3, mismatched model fingerprint, or a stale test SHA without a documented equivalence reason must all reject acceptance. Public fixture scores exactly at thresholds pass. Place unit-test artifacts in temporary directories; no installed models needed.

```bash
python3 -m unittest discover -s tools/tests -p 'test_transcription_evidence.py'
```

Expected red before the validator. Use this minimum acceptance schema and digest validation; the code includes the workload-specific checks in the table below. Record failure/not-run rows too; `accepted` is computed, not set by hand.

```python
"""Validate complete Mac transcription evidence. No network, no assertions removable by python -O."""
from pathlib import Path
from datetime import date
import hashlib,json,math,re
class EvidenceError(ValueError): pass
def require(value,code):
    if not value: raise EvidenceError(code)
def obj(value,keys,optional=()):
    require(type(value) is dict and set(keys)<=value.keys() and value.keys()<=set(keys)|set(optional),'schema')
    return value
def number(value,minimum=0,maximum=None):
    require(type(value) in (int,float) and math.isfinite(value) and value>=minimum and (maximum is None or value<=maximum),'number')
    return value
def digest(value): require(type(value) is str and re.fullmatch('[0-9a-f]{64}',value),'digest')
def sha(value): require(type(value) is str and re.fullmatch('[0-9a-f]{40}',value),'sha')
def unique(pairs):
    out={}
    for k,v in pairs:
        require(k not in out,'duplicate-key');out[k]=v
    return out
def read(path):
    return json.loads(path.read_text(),object_pairs_hook=unique,parse_constant=lambda _:(_ for _ in ()).throw(EvidenceError('nonfinite')))
REQUIRED={'two-voices','ami','held-out','overlap','cross-parts','real-boundary','memory','live-file','live-both','live-hidden','live-catch-up','short-stop',
          'english-ready','russian-ready','scale-2h','quiet','https','english-energy','russian-energy','capture-energy'}
def metrics(kind,m):
    if kind in {'two-voices','ami','held-out','real-boundary'}:
        obj(m,['people','correct','rawPeople','rawCorrect','mixed','overlapTruthSeconds','overlapDetectedSeconds'] + (['recordSeconds','boundarySeconds','crossesBoundary'] if kind=='real-boundary' else []))
        for k,v in m.items():
            if k!='crossesBoundary':number(v)
        if kind=='real-boundary':
            number(m['boundarySeconds'],1,1800);number(m['recordSeconds'],1801)
            require(m['crossesBoundary'] is True,'real-boundary')
        require(type(m['people']) is int and type(m['rawPeople']) is int,'people')
        require(m['people']==2 if kind=='two-voices' else 4<=m['people']<=5,'speaker-count')
        number(m['correct'],.9 if kind=='two-voices' else .8,1);number(m['rawCorrect'],0,1)
        require(m['overlapDetectedSeconds']<=m['overlapTruthSeconds'],'overlap')
    elif kind=='cross-parts':
        obj(m,['englishCorrect','oneToOne','fingerprint','threshold','sameMinimum','differentMaximum','realBoundarySeconds'])
        number(m['englishCorrect'],.85,1);require(m['oneToOne'] is True,'one-to-one');digest(m['fingerprint'])
        number(m['threshold'],-1,1);number(m['sameMinimum'],-1,1);number(m['differentMaximum'],-1,1)
        number(m['realBoundarySeconds'],1800)
    elif kind=='overlap':
        obj(m,['untrimmed','temporalFallback','noiseEmpty','inferenceFailureFatal'])
        require(all(v is True for v in m.values()),'overlap-regression')
    elif kind in {'live-file','live-both'}:
        obj(m,['sources','droppedSamples','unrecoveredBlankSamples','maximumInputSeconds','stableIDs','replacement','recordSeconds'])
        require(type(m['sources']) is list and {x['source'] for x in m['sources']}=={'microphone','system'} and len(m['sources'])==2,'sources')
        for x in m['sources']:
            obj(x,['source','words','p95Seconds','maximumSeconds','referenceCoverage','unmatchedReferenceWords'])
            require(type(x['words']) is int and x['words']>0,'no-words');number(x['p95Seconds'],0,6)
            number(x['maximumSeconds'],x['p95Seconds']);number(x['referenceCoverage'],0,1);number(x['unmatchedReferenceWords'])
        require(m['droppedSamples']==0 and type(m['droppedSamples']) is int,'dropped')
        require(type(m['unrecoveredBlankSamples']) is int and m['unrecoveredBlankSamples']>=0,'blank-samples')
        number(m['maximumInputSeconds'],0,6.3);number(m['recordSeconds'],1)
        require(m['stableIDs'] is True and m['replacement'] is True,'live-identity')
    elif kind=='live-hidden':
        obj(m,['recordSeconds','sources','liveLoads','liveDecodes','liveReads','liveTimerWakes','completeWAVs','tailSeconds','runs'])
        number(m['recordSeconds'],3600);require(type(m['sources']) is int and m['sources']==2,'sources')
        for k in ('liveLoads','liveDecodes','liveReads','liveTimerWakes'):require(type(m[k]) is int and m[k]==0,'hidden-work')
        require(m['completeWAVs'] is True,'hidden-wavs');number(m['tailSeconds'],30,30)
        require(type(m['runs']) is list and len(m['runs'])==3,'hidden-pairs')
        for i,r in enumerate(m['runs'],1):
            obj(r,['number','recordSeconds','controlSeconds','deltaWhPerHour','uncertaintyWhPerHour'])
            require(type(r['number']) is int and r['number']==i,'run-number')
            number(r['recordSeconds'],3600);number(r['controlSeconds'],3600)
            number(r['uncertaintyWhPerHour'],0,.05);number(r['deltaWhPerHour'],-1e6,1e6)
            require(abs(r['deltaWhPerHour'])<=r['uncertaintyWhPerHour'],'hidden-energy')
    elif kind=='live-catch-up':
        obj(m,['firstLineSeconds','bothSourcesSeconds','firstSuccessfulDecodePublishes','waitedForPause','coldOrReloaded','resident','latePublications','hiddenSeconds','trials'])
        number(m['firstLineSeconds']);number(m['bothSourcesSeconds'],m['firstLineSeconds'])
        require(m['firstSuccessfulDecodePublishes'] is True and m['waitedForPause'] is False,'catch-up-delay')
        require(m['coldOrReloaded'] is True and m['resident'] is True,'catch-up-load-state')
        require(type(m['latePublications']) is int and m['latePublications']==0,'late-publication')
        number(m['hiddenSeconds'],30);require(type(m['trials']) is int and m['trials']>=6,'catch-up-trials')
    elif kind=='memory':
        obj(m,['ramBytes','peakBytes','swapDeltaBytes','limitBytes','exclusiveResidency'])
        for k in ('ramBytes','peakBytes','swapDeltaBytes','limitBytes'):number(m[k])
        require(m['peakBytes']<=m['limitBytes'] and m['exclusiveResidency'] is True,'residency')
    elif kind=='short-stop':
        obj(m,['cutoffErrorMs','sources','latePublicationCount','savedProcessing'])
        number(m['cutoffErrorMs'],0,500);require(m['sources']==2 and m['latePublicationCount']==0 and m['savedProcessing'] is True,'stop')
    elif kind in {'english-ready','russian-ready'}:
        obj(m,['sources','recordSeconds','stopToReadySeconds','diarized','durable','allRecordedSources'])
        number(m['recordSeconds'],3600);number(m['stopToReadySeconds'])
        require(m['sources']==2 and all(m[k] is True for k in ('diarized','durable','allRecordedSources')),'ready')
    elif kind=='scale-2h':
        obj(m,['seconds','openSeconds','headers','headerOnly','rendered'])
        number(m['seconds'],7200);number(m['openSeconds'],0,1)
        require(m['headers']>=10000 and m['headerOnly'] is True and m['rendered'] is False,'scale')
    elif kind=='quiet':
        obj(m,['seconds','ownedTimers','activities','loadedModels'])
        number(m['seconds'],600);require(all(m[k]==0 and type(m[k]) is int for k in ('ownedTimers','activities','loadedModels')),'idle')
    elif kind=='https':
        obj(m,['hashVerified','allowedRedirects','installedComplete']);require(all(v is True for v in m.values()),'https')
    elif kind.endswith('-energy'):
        obj(m,['runs','regressionRatio','regressionReason'])
        require(type(m['runs']) is list and len(m['runs'])==3,'energy-runs')
        for r in m['runs']:
            obj(r,['number','power','recordSeconds','sampleSeconds','baselineSeconds','terminalSample','processSamples','exitCode','cpuJ','gpuJ','aneJ','baselineCpuJ','baselineGpuJ','baselineAneJ'])
            require(r['power']=='battery' and r['terminalSample'] is True and r['exitCode']==0,'energy-capture')
            for k in ('sampleSeconds','baselineSeconds','processSamples'):number(r[k],1)
            number(r['recordSeconds'],3600)
            for k in ('cpuJ','gpuJ','aneJ','baselineCpuJ','baselineGpuJ','baselineAneJ'):number(r[k])
        require({r['number'] for r in m['runs']}=={1,2,3},'energy-run-ids')
        number(m['regressionRatio']);require(m['regressionRatio']<=1.2 or bool(m['regressionReason'].strip()),'energy-regression')
    else: raise EvidenceError('unknown-kind')
def validate(root:Path,index:dict)->None:
    obj(index,['schema','implementationSHA','codeFingerprint','configFingerprint','modelFingerprint','decision','eligibility','hardware','measurements'],['equivalentSHAs'])
    require(index['schema']==2 and type(index['schema']) is int,'schema-version');sha(index['implementationSHA'])
    for k in ('codeFingerprint','configFingerprint','modelFingerprint'):digest(index[k])
    obj(index['decision'],['variant','russian','diarizer','diarizerVersion'])
    require(index['decision']['variant']=='ultra' and index['decision']['russian']=='parakeet' and index['decision']['diarizer']=='sherpa-camplus' and index['decision']['diarizerVersion']=='1.13.8','decision')
    obj(index['eligibility'],['checked','artifacts']);checked=date.fromisoformat(index['eligibility']['checked'])
    require(bool(index['eligibility']['artifacts']),'no-models')
    for a in index['eligibility']['artifacts']:
        obj(a,['name','published','stable']);require(a['stable'] is True,'beta')
        require((checked-date.fromisoformat(a['published'])).days>=14,'model-age')
    obj(index['hardware'],['chip','os','ramBytes']);require(bool(index['hardware']['chip']) and bool(index['hardware']['os']),'hardware');number(index['hardware']['ramBytes'],1)
    rows=index['measurements'];require(type(rows) is list and bool(rows),'no-measurements')
    expected=REQUIRED
    require({r['kind'] for r in rows}==expected and len(rows)==len(expected),'missing-or-duplicate-workload')
    for row in rows:
        obj(row,['kind','status','testedSHA','codeFingerprint','configFingerprint','modelFingerprint','artifacts','metrics'])
        require(row['status']=='pass','incomplete');sha(row['testedSHA'])
        if row['testedSHA']!=index['implementationSHA']:
            reason=index.get('equivalentSHAs',{}).get(row['testedSHA']);require(type(reason) is str and bool(reason.strip()),'stale-sha')
        for k in ('codeFingerprint','configFingerprint','modelFingerprint'):require(row[k]==index[k],'fingerprint')
        require(type(row['artifacts']) is list and bool(row['artifacts']),'artifacts')
        for a in row['artifacts']:
            obj(a,['path','sha256']);digest(a['sha256']);relative=Path(a['path'])
            require(not relative.is_absolute() and '..' not in relative.parts,'path')
            path=root/relative
            require(not path.is_symlink(),'symlink');path=path.resolve(strict=True)
            require(path.is_relative_to(root.resolve()) and path.is_file(),'path')
            require(hashlib.sha256(path.read_bytes()).hexdigest()==a['sha256'],'artifact-digest')
        metrics(row['kind'],row['metrics'])
        if row['kind']=='cross-parts':require(row['metrics']['fingerprint']==index['modelFingerprint'],'embedding-fingerprint')
if __name__=='__main__':
    import sys
    try:validate(Path(sys.argv[1]),read(Path(sys.argv[2])))
    except (EvidenceError,ValueError,OSError,KeyError,TypeError):print('transcription-evidence-invalid',file=sys.stderr);raise SystemExit(1)
    print('transcription-evidence-valid')
```

The supplied validator additionally requires `live-hidden` and `live-catch-up` evidence. Hidden evidence rejects any live load/decode/read/timer wake, incomplete WAV or short (<1 h) qualification pair; signed hidden-minus-control differences must be within measured uncertainty, with uncertainty no more than the initial .05 Wh/h precision budget. Catch-up evidence requires both resident and cold/reloaded trials, first-successful-decode publication without a pause wait, and no late publication. Short/noisy drafting AC rows remain not-run/inconclusive for the hardware gate. The supplied validator requires three successful baseline-paired runs for each energy workload, explicit hardware/OS/power state, no missing CPU/GPU/ANE or terminal/process sample, the current embedding fingerprint, stable ids/time offsets/cutoff outcomes, and a decision explanation for each >20% regression. It requires the exact Ultra/Parakeet/sherpa decision and the independent `real-boundary` result: actual audio crossing 1800 s, 4–5 people and ≥80% attribution. Alternate-backend, six-speaker, sub-80%, missing-field and missing-workload tests must fail. Distinguish measured implementation SHA from documentation SHA and capture SHA. Use a strict JSON decoder rejecting unknown/missing fields and booleans where numeric metrics are expected; checks above are explicit validation errors in the CLI so `python -O` cannot disable acceptance.

- [ ] **2. Audit semantic completeness against the design/specs.** Read the final diff and test names without relying on the drafting narrative. Check the following coverage map:

| Requirement | Required proof before acceptance |
|---|---|
| Download integrity + repair | Loopback failure matrix, denied redirect, full-set first load, no FluidAudio download path |
| Record without models | Suspended-download Record/Stop test, pending display state, automatic one-time wakeup |
| Pipeline/R22/R9/R32 | Complete-source admission/dequeue/recovery, full rerun, stale-result rejection, saved language first |
| R5/R31 | Atomic ready before sweep; failed/pending audio protected; partial leftovers counted |
| R18–R21/R29 | Strict fixtures, word-local echo, cached Auto, default all-language Parakeet |
| R33 + voice prints | Measured two-voices/AMI/overlap, CAM++ provenance/eligibility/fingerprint, parts + calibrated links |
| R34/R35 | Visibility default false; no hidden live work; immediate bounded tail catch-up; dual-source offsets, stable live ids, old-bottom follow, full-WAV durable replacement/time anchor |
| Priorities/activity | Fake all-exit cleanup, observed priorities, no waits holding processing activity |
| System gate | Real visible live, hidden-hour paired energy, view-open catch-up latency, short Stop, full ready times, quiet/energy, 2 h scale and explicit UI limit |

Any fix starts with a failing test, runs both checks before its own plain imperative commit and reruns the measurements affected by it on the new clean SHA. Do not commission background agents or alter another branch as part of this draft. If quality/eligibility/owner energy is still unresolved, publish a truthful draft implementation with those gates open; do not advance to acceptance/merge.

- [ ] **3. Write the current docs and evidence decision.** Each updated doc retains its scope line naming actual modules. The Mac baseline table distinguishes engine-only and full-system measurements, files vs live capture, data-to-model scale vs UI open, cold vs warm and measured vs not-run. Specs carry the explicit Mac overrides; Windows text stays as-is, and §11 only lists follow-ups. Every hardware test has a row with fixture, environment flag, command and thresholds. Remove pending fixture entries only for complete strict families. Record the default offline and legacy fallback failures as current limitations if no replacement qualified; never print their numbers as an accepted baseline.

Do not embed this document's task numbers or planning language in current docs. `python3 tools/delia.py docs --write` regenerates the index. Then both checks and a results commit:

- [ ] **Verify and commit.** Regenerate the docs index, run both full gates, then stage only this task's paths. Expected: both commands exit 0; the commit succeeds with no trailer. A failed gate stops the commit.

```bash
python3 tools/delia.py docs --write
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add docs tools/delialib/transcription_evidence.py tools/tests/test_transcription_evidence.py shared/fixtures/pending.json docs/README.md
git commit -m 'Record the Mac transcription system baseline'
```

### Complete validator tests for Task 11

`test_transcription_evidence.py` (complete file):

```python
import unittest,tempfile,json,hashlib,copy
from pathlib import Path
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from delialib.transcription_evidence import validate,EvidenceError,REQUIRED,read
class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup);self.root=Path(self.temp.name)
        (self.root/'result').write_text('observed');artifact={'path':'result','sha256':hashlib.sha256(b'observed').hexdigest()}
        fp='a'*64;sha='b'*40
        self.index=dict(schema=2,implementationSHA=sha,codeFingerprint=fp,configFingerprint=fp,modelFingerprint=fp,
            decision=dict(variant='ultra',russian='parakeet',diarizer='sherpa-camplus',diarizerVersion='1.13.8'),
            eligibility=dict(checked='2026-11-05',artifacts=[dict(name='weights',published='2026-10-12',stable=True)]),
            hardware=dict(chip='fixture',os='26.0',ramBytes=16*1024**3),measurements=[])
        for kind in sorted(REQUIRED):
            if kind in ('two-voices','ami','held-out','real-boundary'):
                m=dict(people=2 if kind=='two-voices' else 4,correct=.9 if kind=='two-voices' else .8,
                       rawPeople=4,rawCorrect=.8,mixed=0,overlapTruthSeconds=2,overlapDetectedSeconds=1)
            elif kind=='cross-parts':m=dict(englishCorrect=.85,oneToOne=True,fingerprint=fp,threshold=.5,sameMinimum=.7,differentMaximum=.3,realBoundarySeconds=1800)
            elif kind=='overlap':m=dict(untrimmed=True,temporalFallback=True,noiseEmpty=True,inferenceFailureFatal=True)
            elif kind in ('live-file','live-both'):
                m=dict(sources=[dict(source=s,words=100,p95Seconds=6,maximumSeconds=7,referenceCoverage=.9,unmatchedReferenceWords=10) for s in ('microphone','system')],droppedSamples=0,unrecoveredBlankSamples=64000,maximumInputSeconds=6.3,stableIDs=True,replacement=True,recordSeconds=300)
            elif kind=='live-hidden':
                m=dict(recordSeconds=3600,sources=2,liveLoads=0,liveDecodes=0,liveReads=0,liveTimerWakes=0,completeWAVs=True,tailSeconds=30,runs=[dict(number=n,recordSeconds=3600,controlSeconds=3600,deltaWhPerHour=.01,uncertaintyWhPerHour=.02) for n in (1,2,3)])
            elif kind=='live-catch-up':
                m=dict(firstLineSeconds=.5,bothSourcesSeconds=.6,firstSuccessfulDecodePublishes=True,waitedForPause=False,coldOrReloaded=True,resident=True,latePublications=0,hiddenSeconds=60,trials=12)
            elif kind=='memory':m=dict(ramBytes=16*1024**3,peakBytes=2*1024**3,swapDeltaBytes=0,limitBytes=3*1024**3,exclusiveResidency=True)
            elif kind=='short-stop':m=dict(cutoffErrorMs=500,sources=2,latePublicationCount=0,savedProcessing=True)
            elif kind in ('english-ready','russian-ready'):m=dict(sources=2,recordSeconds=3600,stopToReadySeconds=90,diarized=True,durable=True,allRecordedSources=True)
            elif kind=='scale-2h':m=dict(seconds=7200,openSeconds=1,headers=10000,headerOnly=True,rendered=False)
            elif kind=='quiet':m=dict(seconds=600,ownedTimers=0,activities=0,loadedModels=0)
            elif kind=='https':m=dict(hashVerified=True,allowedRedirects=True,installedComplete=True)
            else:
                run=dict(power='battery',recordSeconds=3600,sampleSeconds=90,baselineSeconds=60,terminalSample=True,processSamples=90,exitCode=0,cpuJ=100,gpuJ=50,aneJ=50,baselineCpuJ=10,baselineGpuJ=1,baselineAneJ=0)
                m=dict(runs=[dict(run,number=n) for n in (1,2,3)],regressionRatio=1,regressionReason='')
            if kind=='real-boundary':m.update(recordSeconds=3600,boundarySeconds=1800,crossesBoundary=True)
            self.index['measurements'].append(dict(kind=kind,status='pass',testedSHA=sha,codeFingerprint=fp,configFingerprint=fp,modelFingerprint=fp,artifacts=[dict(artifact)],metrics=m))
    def test_limits_and_every_missing_workload(self):
        validate(self.root,self.index)
        for i in range(len(self.index['measurements'])):
            bad=copy.deepcopy(self.index);del bad['measurements'][i]
            with self.assertRaises(EvidenceError):validate(self.root,bad)
    def test_bad_evidence_never_accepts(self):
        def mutate(path,value):
            bad=copy.deepcopy(self.index);at=bad
            for part in path[:-1]:at=at[part]
            at[path[-1]]=value
            with self.assertRaises((EvidenceError,OSError)):validate(self.root,bad)
        i=next(i for i,r in enumerate(self.index['measurements']) if r['kind']=='live-both')
        for path,value in [(['schema'],True),(['measurements'],[]),(['eligibility','artifacts',0,'stable'],False),
             (['eligibility','artifacts',0,'published'],'2026-11-01'),(['measurements',0,'status'],'not-run'),
             (['measurements',0,'testedSHA'],'c'*40),(['measurements',0,'modelFingerprint'],'c'*64),
             (['measurements',0,'artifacts',0,'path'],'../outside'),(['measurements',0,'artifacts',0,'sha256'],'0'*64),
             (['measurements',0,'artifacts'],[]),(['measurements',i,'metrics','sources'],[]),
             (['measurements',i,'metrics','unrecoveredBlankSamples'],-1),(['measurements',i,'metrics','unrecoveredBlankSamples'],True),(['measurements',i,'metrics','sources',0,'p95Seconds'],6.01),(['measurements',i,'metrics','sources',0,'p95Seconds'],float('nan'))]:
            mutate(path,value)
        energy=next(i for i,r in enumerate(self.index['measurements']) if r['kind']=='english-energy')
        mutate(['measurements',energy,'metrics','runs'],[])
        mutate(['measurements',energy,'metrics','runs',2,'terminalSample'],False)
        mutate(['measurements',energy,'metrics','runs',1,'power'],'AC')
        (self.root/'result').unlink()
        with self.assertRaises(OSError):validate(self.root,self.index)
    def test_visibility_evidence_rejects_work_noise_and_delayed_publication(self):
        for kind,key,value in [('live-hidden','liveLoads',1),('live-hidden','liveDecodes',1),('live-hidden','liveReads',1),('live-hidden','liveTimerWakes',1),('live-hidden','completeWAVs',False),('live-hidden','recordSeconds',60),('live-catch-up','waitedForPause',True),('live-catch-up','firstSuccessfulDecodePublishes',False),('live-catch-up','resident',False),('live-catch-up','latePublications',1),('live-catch-up','trials',0)]:
            bad=copy.deepcopy(self.index)
            next(r for r in bad['measurements'] if r['kind']==kind)['metrics'][key]=value
            with self.assertRaises(EvidenceError):validate(self.root,bad)
        for key,value in [('uncertaintyWhPerHour',.06),('deltaWhPerHour',.1),('recordSeconds',60)]:
            bad=copy.deepcopy(self.index)
            next(r for r in bad['measurements'] if r['kind']=='live-hidden')['metrics']['runs'][0][key]=value
            with self.assertRaises(EvidenceError):validate(self.root,bad)
    def test_ruling_and_real_boundary_are_mandatory(self):
        for field,value in [('diarizer','fluid-wespeaker'),('russian','gigaam'),('variant','v3'),('diarizerVersion','2.0.1')]:
            bad=copy.deepcopy(self.index);bad['decision'][field]=value
            with self.assertRaises(EvidenceError):validate(self.root,bad)
        for field,value in [('people',6),('people',3),('people',True),('correct',.799999),('crossesBoundary',False),('boundarySeconds',1801),('recordSeconds',1800)]:
            bad=copy.deepcopy(self.index)
            next(r for r in bad['measurements'] if r['kind']=='real-boundary')['metrics'][field]=value
            with self.assertRaises(EvidenceError):validate(self.root,bad)
        for field in ('people','correct','crossesBoundary'):
            bad=copy.deepcopy(self.index)
            del next(r for r in bad['measurements'] if r['kind']=='real-boundary')['metrics'][field]
            with self.assertRaises(EvidenceError):validate(self.root,bad)
    def test_duplicate_keys(self):
        (self.root/'bad.json').write_text('{"x":1,"x":2}')
        with self.assertRaises(EvidenceError):read(self.root/'bad.json')
if __name__=='__main__':unittest.main()
```

Run `python3 -m unittest discover -s tools/tests -p test_transcription_evidence.py`, then `python3 tools/delialib/transcription_evidence.py _prive/transcription _prive/transcription/evidence.json`. Invalid, failed or not-run evidence exits nonzero; an unavailable owner run is never a successful empty row.

## Task 12 [Mac]: Integrate with a merge commit and remove the branch

**Files:** no new behavior; generated docs only if a verified merge changes their index. The merge contains the reviewed transcription branch. Do not remove or edit the speech-gate/capture/app plans.

**Interfaces — Consumes:** accepted system decision, complete tested branch, explicit repository merge authorization at execution. **Produces:** `main` containing the `--no-ff` merge, matching origin/main, and no local/remote transcription branch. These commands are **not run during drafting**.

**Rules restated:** no merge while diarization quality/eligibility/required owner measurements are open; checks on the exact merge tree, no force-push/no-verify/trailers; small corrective commits are tested first. Preserve unrelated work. Evidence attaches to tested code/config, not merely a green build. The requested branch lifecycle is merge then delete both copies.

- [ ] **1. Reconfirm clean tree, evidence and the remote branch.** Push the implementation branch only as part of authorized execution; a push is not acceptance. Verify the remote ref equals its local SHA. Read the final complete diff and current evidence. A failed or absent criterion stops here.

```bash
git status --short
git diff --check
git diff --stat main...mac/phase-1-transcription
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git push -u origin mac/phase-1-transcription
git rev-parse mac/phase-1-transcription
git ls-remote origin refs/heads/mac/phase-1-transcription
```

Expected: clean status, no whitespace errors, both gates exit 0, local/remote SHAs equal, evidence accepted. If main advanced, prepare its merge into the feature branch with `--no-commit`, fix conflicts, run both required checks before committing and re-evaluate affected evidence; never force-push or reuse obsolete measurements without justification.

- [ ] **2. Prepare the no-fast-forward merge, test it, then commit.** `--no-commit` permits both required gates on the merge tree before creating its commit. If conflicts arise, resolve narrowly and repeat; do not delete the branch before the remote main verification.

```bash
git switch main
git pull --ff-only
git merge --no-ff --no-commit mac/phase-1-transcription
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git diff --cached --check
git commit -m 'Merge Mac transcription'
git push origin main
git rev-parse main
git ls-remote origin refs/heads/main
```

Expected: checks exit 0 and origin/main equals local main. Keep the result/evidence summary in the review record; the imperative commit subject has no trailer. A remote mismatch stops deletion.

- [ ] **3. Delete only this merged branch.**

```bash
git branch -d mac/phase-1-transcription
git push origin --delete mac/phase-1-transcription
git branch --list mac/phase-1-transcription
git ls-remote --heads origin mac/phase-1-transcription
```

Expected: both listings empty. Preserve other branches and the other phase documents. If normal repository plan retirement is requested, remove only this completed plan in a separate docs change with both checks before `git commit -m 'Retire the completed Mac transcription plan'`; it is not a prerequisite to claim the branch was merged.

## Reconciliation verification ledger

The current revision changes only this plan in the active checkout. Scratch source comes from `git archive f3cd812`; the compile probe adds the proposed contracts and applies only the incremental patches printed above. No worktree was added, so none needs removal. No checkout build/check, branch switch, commit, push, sudo, desktop input, permission answer or local-exclude edit is part of this revision.

Verified on 2026-11-05 under `scratchpad/transcription-reconcile/`:

- Eight isolated source stages compiled against the f3cd812 archive: Core after 1 and 2; Net after 3; common contracts/Fluid after 4; sherpa after 4B; Store after 5; Notes with all live types after 6; queues/coordinator after 7. `stage-summary.log` and `stage-builds/` retain the outputs. The separate `stage-test-summary.log` also records compilation of each stage's test targets, with later files absent.
- `DELIA_HW_TESTS=0` package runs passed: 24 Core tests and 163 Kit tests across eight test-target runs, including all existing store/capture/audio tests and the new dequeue/visibility cases. The final bounded replay feeder rerun passed all six bench tests. The unchanged newer-schema fixture advances from version 2 to 3 only because 2 is now supported.
- The existing isolated controller harness, extended with the real bridge and integration files, passed all 12 tests. This includes completed Setup → missing-model invalidation → visible Retry state → explicit download/load → exactly one resumed run, plus the original permission, cleanup, incomplete-finalization and probe regressions. Generated strings and the incremental StepList patch compile in the actual app.
- The full unsigned Xcode Debug app build and the Release `delia-transcription-bench` build with `-DDELIA_MEASUREMENTS` succeeded. They used the real pinned FluidAudio package and the previously verified sherpa 1.13.8 static XCFramework; no model inference or hardware capture was run. The printed new code and existing-file patches were taken from this compile probe.
- The evidence validator's five ordinary-discovery tests passed, including rejected backend/version/ASR and invalid or absent real-boundary results. `python3 tools/delia.py check` passed from the pristine archive with this revised plan copied in; this is the requested shared check, not a claim that a partly implemented probe tree has finished all docs/fixture registration.
- Startup code and tests remain byte-identical to f3cd812. All four Release startup tests passed. Debug ran seven tests, with two failures in valid-path acceptance: Foundation resolves an existing `/private/tmp/...` checkout anchor to `/tmp/...` while standardizing the not-yet-created candidate back to `/private/tmp/...`. A compiler prefix-map rerun and an isolated SwiftPM host reproduce the mismatch. Keep the containment check and tests unchanged; this scratch-location limitation prevents claiming a green full `check-all.sh` run. Recheck the unchanged Debug gate in the ordinary `/Users/...` implementation workspace after the owner's session, and investigate separately if it also fails there.

Earlier `transcription-fix`/`transcription-live` measurements above are retained historical evidence and were not rerun for this reconciliation. The owner capture hands-on gate, sherpa held-out/real-boundary/link/memory qualification, full-hour paired hidden energy, full system battery/latency/two-hour/idle gates, 8 GB/macOS 26 coverage and actual UI rendering remain open. The compiled fake workloads do not qualify those gates.
