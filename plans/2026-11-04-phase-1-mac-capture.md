# Delia Mac Phase 1: capture and the note store implementation plan

> For the implementer: follow the checked steps in order using the repository's docs and tools. This is a plan, not permission to execute it during drafting. No skill or subagent is required or used.

**Goal:** Record and Stop in the Mac app produce a recoverable note and aligned microphone/system WAVs. Capture supports Pause/Resume, independent device recovery, bounded live audio, permissions and a single instance. Storage supplies headers-only listing, atomic mutation, launch recovery and save-before-sweep. The English loopback proof finishes the capture portion of the system speech gate.

**Architecture:** `DeliaCore` owns value types and pure timeline/retention rules. `DeliaAudio` gains HAL capture backed by the plain-C `DeliaAudioRT` target, one preallocated SPSC ring per open source generation, one writer thread per recording, persistent converters and a crash-readable WAV writer. `DeliaStore` owns note mutation through one actor. The app owns permission orchestration and Record/Stop; its instance lease is acquired before any data-directory access. The audio module never imports storage, speech, SwiftUI or AppKit. A separate hardware-test target may compose audio, storage and the committed `DeliaSpeech` reader-based transcription.

**Tech Stack:** the installed Swift 6.4.2 / Xcode 27.2, Swift 6 strict concurrency, macOS 26+ on Apple Silicon; CoreAudio, AVFoundation, Accelerate, C11 stdatomic, Darwin, Foundation, AppKit, SwiftUI and Swift Testing. XcodeGen stays at the repository's exact pin. No new third-party dependency or lockfile change is introduced here.

**Spec:** `plans/delia-mac-design.md` §§3, 6–12 wins for Mac; `docs/specs/recording.md` R5, R13–R17, R22–R27, R30–R31, R34 and new R36; `docs/specs/note.md`; `docs/specs/setup.md`; `docs/platforms/mac.md`; Windows single-instance semantics in `docs/platforms/windows.md`. The owner's 2026-11-04 decisions in this brief supersede cross-platform compatibility wording.

**Status:** accepted implementation plan, reconciled on 2026-11-05 against `main` at `f59718c` (the engine stage landed through PR 15, merge `a72f61c`). The selected engine is Parakeet Ultra through FluidAudio/Core ML; capture implementation is still pending. The denied-system-audio permission matrix in Task 6 is a mandatory acceptance gate, not a claim this draft has proved denial detection. No transcription, model download implementation, real note page, editor, island, mascot, shortcut, detection or launch-at-login work is included.

## Global Constraints

- All implementation and verification run on the owner's Mac. No macOS CI, sudo by an agent, desktop input, dialog automation, secrets, telemetry or external audio transfer. Owner-only powermetrics commands below are instructions for the owner, not commands run while drafting.
- During this reconciliation, change only this plan in the repository, commit it on `main` and push `main` as requested. Compile and test prospective implementation changes only under `/private/tmp/claude-501/-Users-lazarevtill-Documents-GitHub-delia/51c4aa50-2f79-4a62-bc50-50e7446f72e1/scratchpad/capture-reconcile/`. Preserve other agents' files, including locally excluded drafts. The later implementation commands below are not part of reconciliation.
- During later implementation, use `mac/phase-1-capture`, small imperative commits, no trailers, no force push and no `--no-verify`. Finish with `--no-ff`, push main and immediately delete the feature branch locally and on origin. The final task gives the exact commands.
- Identity and display name come from bundled `shared/config/app.json`. Mac data stays in Application Support, under that identifier. Limits/timings/settings URLs come from shared config. `sampleRate` is already declared in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Rate.swift`; do not redeclare it.
- Never modify a Windows source or generated Windows file. Task 1 adds platform-scoped catalog entries so Mac-only strings do not change Windows outputs. Existing catalog entries remain byte-for-byte compatible with the generator.
- Mac files need no Windows compatibility. The Mac note is still a single UTF-8 JSON object but uses a header/body envelope. The first line is sufficient for listing; there is no index and no full-note cache. Nil fields are omitted on Mac. `myNotes` is required in the body and initially empty. The spec gets explicit platform lines; existing Windows fixtures stay unchanged.
- Source audio counts as kept only if every expected recorded source has a regular, nonsymlink WAV of at least 44 bytes. Open-but-silent counts as recorded. Physical leftovers count against ready-note retention even when one source is missing.
- All user text uses literal generated accessors. Permission descriptions are generated into localized InfoPlist.strings from the same catalog. Error logs, if added, contain codes only; no title, transcript, home path or raw NSError reaches a logger.
- Only the writer touches converter state, WAVs and live buffers. The IOProc and all property callbacks are C functions; the IOProc copies bytes/timestamps into owned preallocated storage, and overload/abnormal-stop callbacks only set C11 atomic flags; no conversion, file I/O, lock, allocation, dispatch or Task in it. Hardware handles outlive callbacks, including late opens after Stop. A mandatory Debug and Release `nm -u -j` check rejects every undefined symbol outside the explicit allowlist in every object of the dedicated real-time C target. Control-thread allocation and destruction compile in a separate C target; the real-time target contains no dynamically supplied function pointers.
- Listeners and retries are recording-scoped. Each source has at most one in-flight open and one cancellable delayed retry. A timeout does not permit another thread while the timed-out OS call is still outstanding. The delay begins after completion, not at the beginning of an attempt.
- `mach_continuous_time` is read at Record and synchronously at Stop. Each packet carries a contemporaneous absolute/continuous pair, so sleep does not remap already queued packets. WAV sample counts use the click; integral `endMs` rounds upward by at most one millisecond so a WAV never exceeds the note's duration.
- Pause closes both devices, removes listeners, cancels retries and parks the writer; Resume uses the original clock and note. Stop works during opening, pause and recovery. A FIFO transition gate serializes operations across suspension points; each source keeps its opening/attached/closing generation, and cleanup matches the actual handle. Sleep/wake preserves the explicit paused state.
- Tests precede implementation; tags use `// spec: <spec> R<n>`. Shared fixtures are read relative to `#filePath`. The partial retention replay does not claim the complete recording family; its pending entry remains until the final transcription pipeline is implemented. Mac-only fixture families are explicitly marked unimplemented on Windows, not a promise of format compatibility.
- Every behavioural commit includes its current-state docs and regenerates `docs/README.md`. Docs describe current consumers and interfaces only; they never mention plans, tasks or handoffs. Do not change dependency pins while applying it. Extend the committed `apps/mac/Packages/DeliaKit/Package.swift` selectively, retaining the speech bench and both speech test targets as well as the pinned FluidAudio dependency.
- Every task ends with `python3 tools/delia.py check` and `apps/mac/scripts/check-all.sh` passing before its commit, including documentation-only cleanup. The controller runs reviews; no implementer review step is required.
- Every status envelope contains recording id, recording generation and monotonic sequence; each source snapshot also contains its source generation. Reject stale envelopes before persistence and again after every suspension.
- Measurements and checks produce named artifacts under `_prive/capture/`; fixture audio is synthetic or the approved public reference. App checks use the app's actions and isolated data, never keyboard/mouse input or the owner's notes.

## Review Focus

1. **Stop, pause and clock drift:** `timelineCrashPartialWriteAndBoundedLiveTail`, `hostMappingUsesEachPacketsArrivalPair`, `stopAtPointTwoSecondsEndsAtTheClick`, and the app capture run check.
2. **Real-time ownership and late opens:** `check-audio-rt.py` in Debug/Release (including its bad-variant rejection), `successfulOpenBlockedCloseSerializesPauseResumeAndStop`, `defaultChangeDuringOpenRejectsTheOldBindingAndRetries`, `aTimedOutOpenNeverStartsAnotherWorkerAndStopCancelsRecovery`; owner unplug/AirPods/sleep checks.
3. **No loss through persistence:** `macNoteRoundTripsAndListsHeadersWithoutReadingTheBody`, `macNoteFixturesAreStrictAndCanonical`, `recoveryNeverShrinksParticipationOrInfersItFromFiles`, `recoveryReconcilesEveryParticipatingFileToTheExactStopSample`, `newerFractionalAndDifferentSchemasAreNeverQuarantined`, and `lateSnapshotsAndStoreRepliesCannotReplaceANewRecord`.
4. **Startup and permission boundaries:** `instance-check.py` proves secondary exit/focus/no data access; Task 6's allow/deny/revoke matrix proves no probe clock runs during a dialog and exactly one denied-source card appears.
5. **Local capture quality and quiet power:** `twoSourcesKeepSilenceBeforeTheExternalTone`, `loopbackWERIsWithinThreePointsOfTheSameEngineOnFile`; three named 10-minute quiet measurements and owner timer/wakeup attribution.

## Evidence, dependencies and rulings

### What was actually checked while drafting

The first draft's probes remain under `scratchpad/capture-draft/`. The revision was compiled and run in a fresh copy under `/private/tmp/claude-501/-Users-lazarevtill-Documents-GitHub-delia/51c4aa50-2f79-4a62-bc50-50e7446f72e1/scratchpad/capture-fix/`; no implementation source was written in the repo.

The scoped re-review fix was compiled and tested in a fresh copy under `scratchpad/capture-fix2/`. Its evidence supersedes the previous branch-parser result:

- `capture-fix2/_prive/rt-check.txt` and `rt/`: the actual SwiftPM `DeliaAudioRT` target passes the per-object undefined-symbol allowlist in Debug and Release. The `malloc`, external-helper `musttail`, and Swift-export call variants each exit 1 in both configurations. Every inspected object, its `nm` output and each negative checker result are retained. The tail assembly shows a `b` relocation to the helper; the separately compiled Swift object exports the invoked C symbol. No branch parser decides acceptance.
- `capture-fix2/_prive/permission-red.txt` records six failed expectations on the prior implementation, including a capture open admitted while the system probe was unresolved. `permission-green.txt` passes all four permission tests after the fix, including no second capture open during late cleanup and retained authorization through unavailable health. `package-tests.txt` and `controller-tests.txt` cover the revised packages and app controller.

The following earlier evidence remains under `capture-fix/`:
- `_prive/core-tests.txt`, `_prive/package-tests.txt`, `_prive/controller-tests.txt` and `_prive/app-typecheck.txt`: the committed speech/WAV/Core interfaces plus the revised capture/store C and Swift sources compiled; pure/package tests and the actual controller's late-snapshot test ran. Hardware-test code compiled against the committed speech engine and Parakeet adapter; the ordinary scorer regression exercised the real reader/transcribe seam with a synthetic engine.
- `_prive/red-storage-timeline.txt`, `mutation-summary.txt`, `controller-red-summary.txt` and `red-02.txt` through `red-16.txt` (the code findings only) preserve failing-first/mutant evidence. Reintroducing stale detach, wrong layout acceptance, lost open-time default changes, unbounded probe waits, permission/health conflation, participation loss, rounded-only recovery, premature schema validation, ignored rollback, pre-origin shifting, a stationary live tail, an empty-capture PASS or the apostrophe tokenizer makes its named regression fail. Restored sources pass.
- `_prive/hardware-first-observed.txt` records an earlier tool-observed dual-source run: actual packets, successful Pause/Resume and exact Stop lengths. The final rebuild was refused microphone access (`hardware-final-mic-denied.txt`), so it is not a final dual-source proof. `_prive/hardware-real.txt` runs the final code on the authorized system source, including Pause/Resume and a 0.2 s Stop with 0.75 s injected teardown delay and exact lengths. The failed microphone gate remains explicit. No agent answered a dialog or sent desktop input.
- **Not run as acceptance:** the production app/run check or two-process lease check, the external-tone leading-silence test, full model-backed R27 loopback WER, the 10,000-note scale measurement, denial/revocation matrix, unplug/AirPods/sleep or power measurements. The ordinary tests' opt-in skips are not acceptance. The owner gates below remain mandatory. Those earlier probe sessions ran no sudo, commit, push or branch switch; the current reconciliation delivery is authorized separately above.

### Reconciliation evidence on main

On 2026-11-05, a fresh `git archive` of `f59718c8c0049682716c9af73270c3367bfd422c` was expanded to `/private/tmp/claude-501/-Users-lazarevtill-Documents-GitHub-delia/51c4aa50-2f79-4a62-bc50-50e7446f72e1/scratchpad/capture-reconcile/repo/`. The plan's code blocks were extracted in task order into that copy; no implementation file was changed in the working checkout. Evidence paths below are relative to `capture-reconcile/`.

- `logs/task-1-shared.txt` through `task-8-shared.txt` and `logs/task-1-check-all.txt` through `task-8-check-all.txt`, with matching `.exit` files: both required commands exit 0 at every simulated task boundary. This includes the intermediate Task 2 shell, final app build, controller regression, C objects in Debug/Release and all six negative checker cases. Task 8 also removes the plan and its plans-index entry in the scratch copy. The documentation overlays exercise each boundary's module names, R36, configuration paths and regenerated index; the full prose instructions and anchors were separately checked against main's current sections. They are instructions for future doc edits, not claims that capture docs or measurements have landed.
- The baseline tool suite passes 132 tests; each task replay passes 133 after adding test_mac_strings.py. All tracked Windows bytes and DeliaKit's dependency lock remain unchanged. The final Debug bundle contains both localized InfoPlist.strings resources. The real-time checker deliberately selects SwiftPM's native object layout; Swift 6.4.2 warns that this build-system option is deprecated, but the checker and its negative cases pass. A later migration must retain the per-object checks.
- `logs/task-2-check-all-before-fix.txt` records the Swift 6 compile error when Notification crosses into MainActor.assumeIsolated. The reconciled SingleInstance snippet extracts its Sendable String token before that boundary; the subsequent full Task 2 check passes. One retry encountered an unchanged main bench test stuck in Foundation Process.waitUntilExit (`logs/testing-helper-sample.txt`, `logs/task-2-existing-bench-wait.txt`); that test process was terminated, and the same full check passed on retry without changing the bench.
- Task 7 compiles the complete R27 hardware target against main's actual DeliaSpeech/FluidAudio dependency. Its ordinary word-normalization and wrong-WAV-format scorer tests pass. `logs/scorer-format-red.txt` shows the wrong-format regression failing when only the scorer is temporarily reverted to the permissive wavSampleCount call; the strict scorer is restored and passes again in Task 8. `logs/syntax-and-reference-format.json` records shell/Python/JSON snippet parsing; the committed English reference also matches the fixed PCM16 format used by recordedSampleCount.
- No real capture, permission dialog, model-backed R27, scale or power acceptance was run for this reconciliation. Hardware and scale opt-ins were unset for the replay. The app was built but not launched; no sudo, keyboard or mouse input was used. The owner gates remain required during implementation.

### Committed main contract

Checked against the tracked files at `main` commit `f59718c` on 2026-11-05. Paths below are relative to `apps/mac/Packages/`; these are existing declarations, not additions to make during capture implementation.

```swift
// DeliaCore/Sources/DeliaCore/Rate.swift and Text.swift:
// public let sampleRate = 16_000
// public func normalizedWords(_ s: String) -> [String]
// public func wordDistance(_ reference: [String], _ hypothesis: [String]) -> Int
// DeliaKit/Sources/DeliaAudio/Wav.swift:
// public func readWav(_ url: URL) throws -> [Float]
// public func readWav(_ url: URL, offset: Int, count: Int) throws -> [Float]
// public func wavSampleCount(_ url: URL) throws -> Int
// DeliaKit/Sources/DeliaSpeech/Engine.swift:
// public protocol SpeechEngine: Sendable {
//     var chunkPlan: ChunkPlan { get }
//     func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]?
// }
// public func transcribe(total: Int, with engine: some SpeechEngine,
//     read: (_ offset: Int, _ count: Int) throws -> [Float]) async throws -> [TimedWord]?
// public func warmUp(_ engine: some SpeechEngine, minDecodeSamples: Int) async throws(SpeechError)
// DeliaKit/Sources/DeliaSpeech/ParakeetEngine.swift:
// public static func load(modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) throws -> ParakeetEngine
// DeliaKit/Sources/DeliaSpeech/SpeechConfig.swift:
// public init(json: Data) throws // SpeechConfig and ModelManifest
// public var parakeetVariant: (version: String, set: String)? { get }
// public func minDecodeSamples(_ kind: EngineKind) -> Int
// public func files(of set: String) -> [ModelFile] // ModelManifest
```

`readWav(_:offset:count:)` rejects negative offset/count with `CocoaError(.fileReadInvalidFileName)` before range arithmetic. Both WAV reader entry points require at least 44 bytes and RIFF, otherwise `CocoaError(.fileReadCorruptFile)`; they read whole samples to physical EOF and do not validate the remaining format fields. Other I/O errors propagate. Reader-based chunk planning throws `DeliaCore.ShortReadError` on a short read; a decode-time short read or a nil engine result returns nil. A thrown read error propagates even during decoding. `warmUp` decodes near-silence once at the supplied floor and throws `SpeechError.loadFailed` if that decode returns nil. `SpeechError.modelMissing(String)` maps to `model-missing`; `SpeechError.loadFailed(String)` maps to `decode-failed`. Capture stores only the defined note error codes and never logs the associated model/path details.

`shared/config/speech.json` selects `engines.mac.parakeet.version = "ultra"`; `engines.mac.parakeetVariants` contains only `ultra`, whose `set` is `parakeet-ultra-coreml`. Its maximum chunk is 14.96 s and padding/warm-up floor is 0.3 s (4,800 samples). `shared/config/models-mac.json` contains the 18 Ultra rows only. `engines.mac.gigaam` still describes reference chunking, but there is no product GigaAM engine or GigaAM set in the Mac manifest. The adapter retains support for a v3 version value; that does not make v3 an installed or selectable set in the committed configuration. Do not restore a variant, override the configured selection or add sherpa for R27.

`ParakeetEngine.load` is synchronous and throwing. It selects `config.parakeetVariant`, checks every manifest file's size, initializes FluidAudio's offline hub and silenced logger once through its static initializer, and calls `AsrModels.loadLocal`. The capture test must not rewrite process-wide FluidAudio settings. Load one engine, then `try await warmUp(engine, minDecodeSamples: speech.minDecodeSamples(.parakeet))`, and reuse it for both file and captured-WAV scoring. Hash validation belongs to `python3 tools/delia.py models <set> --dir <models-root>`; the loader's presence check is size-based.

Task 4's `recordedSampleCount` additionally checks Delia's fixed recording format and refuses symlinks. Task 7 uses it before the general reader, then the exact argument order `transcribe(total:with:read:)`, `normalizedWords` and `wordDistance`. The bench's strict single-file WAV parser in `DeliaSpeechBench/main.swift` is private to that executable; it is not a `DeliaAudio` API to import or copy into capture. Keep the existing bench tests, `apps/mac/scripts/speech-energy.sh`, `tools/gigaam-meetings.py`, `tools/meetings-fetch.sh`, their configs and measured results intact. The speech acceptance and energy evidence are in `docs/platforms/mac.md#speech-baseline` and `docs/platforms/mac.md#retained-engine-acceptance`; measurement commands are in `docs/development/hardware-tests.md`.

### Coucou comparison

Read, never built or ran, `NotchBuddy/Sources/App/NoteAudio.swift` and `NoteTaker.swift` in the supplied Coucou clone.

- Adopt the **last-buffer selection only for the aggregate tap**, never the microphone, when the aggregate includes a headset's inputs. Delia calculates explicit buffer indices during open, checks each channel count and byte layout, and copies those buffers in C. The microphone uses the selected input stream's starting channel and virtual format.
- Adopt **reverse-order, idempotent cleanup** on partial setup failure: stop, destroy IOProc, destroy aggregate, destroy tap. A retained handle owns its ring until callback teardown finishes.
- Adopt the **start-in-progress guard** against two Record clicks. Extend it to Stop while opening, with the click time carried through completion.
- Adopt **per-source files and graceful one-source recording**; make it symmetric so a working system source can record when the microphone is denied.
- Keep Coucou's idea of an incremental live-audio buffer, but make capacity fixed at the configured 30 s and retain the complete WAV.
- Reject its microphone AVAudioEngine tap and global system tap for this design; use HAL input and a default-output-bound tap. Reject tapautostart=true, own-sound capture, conversion/allocation/locking in callbacks, one-time arrival alignment, swallowed write failures, full-note listing and AVAudioFile's close-dependent header.
- Reject checking only mic.wav for retained audio and using file modification time as the recovered end. Preserve durable source participation even if a WAV disappears; use the exact saved Stop sample or, for a crash before Stop, the longest participating physical WAV. Reconcile all expected WAVs before returning resume work. No cloud correction, network summary or model gate enters capture.

The output audio device is an **audio main subdevice**, not an `AudioClockDevice`: use `kAudioAggregateDeviceMainSubDeviceKey` and include its UID in the subdevice list. Do not put an audio-device UID into `kAudioAggregateDeviceClockDeviceKey`. There is only one tap; the output subdevice supplies its clock. This is why the last-buffer rule is necessary. The installed Apple SDK documents this distinction; see also [Apple's tap sample](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) and [tapautostart](https://developer.apple.com/documentation/coreaudio/kaudioaggregatedevicetapautostartkey).

**Permission ruling:** use public APIs only. Microphone permission has an explicit completion callback. System audio has an attempted tap/aggregate/start and OSStatus, not a public equivalent of AVCaptureDevice.authorizationStatus. The code reports a permission denial when Core Audio returns `kAudioDevicePermissionsError`; other failures are unavailable, and a silent successful source is not declared denied. The owner must prove the deny/revoke behaviour on the release floor as well as this Mac. If denial returns silent successful buffers or the dialog remains pending after Start returns, Task 6 fails acceptance: do not label permission granted from silence, add a private TCC call, ask for Screen Recording, or quietly count dialog time. Bring that concrete result back for a controller ruling before calling the feature complete.

### Checks at each implementation commit

The main docs checker discovers 15 modules, including DeliaSpeechBench. Tasks 1–3 keep 15; Task 4 adds DeliaAudioRT and DeliaAudioControl for 17; Tasks 5–8 keep 17. Test targets do not count as Sources modules. Keep all existing module rows and add each new module in specs/architecture in the same commit as its directory. No MODULE_GLOBS change is needed. `tools/tests/test_docs.py`'s synthetic-tree error-count assertions (including four in `Check.test_check_exit_codes_and_one_error_per_line`) are unrelated to the repository module total and stay unchanged. The baseline has 132 Python tests; Task 1 adds one, so 133 is the expected count until further tool tests are deliberately added. `check-all.sh` only requires nonzero Swift tests; never replace that guard with a guessed fixed count.

| Task boundary | Additional prerequisites for both required checks |
|---|---|
| 1 | Add only mac-capture/windows to pending; retain recording/mac and note/mac. Keep R36 out of tests/fixtures until Task 5. Document the twelfth JSON config and scoped strings, preserve generated Windows bytes. |
| 2 | Build the intermediate AppRuntime/SingleInstance shell against existing MainWindow/SetupController. Keep the `-DeliaRunCheck` page/closed contract and update the isolated recipe. |
| 3 | Add only mac-note/windows to pending; no rewrite of Windows note fixtures. Document the envelope, store APIs and platform-qualified rules. |
| 4 | Add both C target rows and dependency edges before docs generation; keep all four existing DeliaKit products and both speech test targets. Run the C checker after package tests, with six negative cases. |
| 5 | Add R36 and its fixture/test tags together. Document module capture separately from the still-unwired app. |
| 6 | Generate accessors and localized privacy resources before checks, add DeliaAudio to the app, and run the controller checker after the C checker. Preserve energy/meeting tooling and measured speech docs. |
| 7 | Append only DeliaCaptureHardwareTests to the manifest. Pure scoring/format tests run normally; all device/model and scale checks remain opt-in. |
| 8 | Final interface docs and eventual plan/index cleanup introduce no module or rule changes. Both checks remain required for each commit. |

Every documentation edit below targets the current section named, preserves the surrounding Windows and speech/energy text, and updates the scope line only with paths that exist in that task's commit. Run `python3 tools/delia.py docs --write` after the prose edits; do not hand-edit the generated index or adjust a failing checker count to hide a missing module.

## Task 1 [Mac]: Contracts, platform rules, config and catalog scoping

**Rules restated:** Mac and Windows storage/settings need not match. `sampleRate` comes from the committed DeliaCore Rate.swift. Pure rules use shared fixtures, invalid config fails startup, platform-only strings must not change Windows output. The pure timeline and retention contracts are added here; the capture, setup and app behaviours and their docs land in their implementing tasks below.

**Files:** create `CaptureTypes.swift`, `CaptureRuleTests.swift`, `shared/fixtures/mac-capture/timeline.json`, `shared/config/mac-capture-checks.json`, `tools/tests/test_mac_strings.py`; modify `shared/config/recording.json`, `shared/fixtures/pending.json`, `tools/delialib/strings.py`, the recording config documentation, the Mac design's Windows follow-ups, strings/tools/configuration/overview/repository docs and generated docs index. Do not change Windows files.

- [ ] **1. Establish the implementation branch from main.** These commands are for the implementer, never the drafting session.

```bash
git status --short
git switch main
git pull --ff-only
git switch -c mac/phase-1-capture
```

Expected: a clean tree before switching, fast-forward or already up to date, and `Switched to a new branch 'mac/phase-1-capture'`. If other work is present, preserve it and stop this branch setup; never stash or discard another agent's draft automatically. Confirm `docs/platforms/mac.md#speech-baseline` still selects Ultra and the committed interfaces above build. Preserve the locally excluded transcription draft; a clean `git status` does not imply no ignored files exist.

- [ ] **2. Add the failing pure tests and catalog test.**

`apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/CaptureRuleTests.swift`:

```swift
import DeliaCore
import Foundation
import Testing

private let checkout = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
// spec: recording R13
@Test func sharedCaptureTimelineCases() throws {
    let folder = checkout.appending(path: "shared/fixtures/mac-capture")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["timeline.json"])
    let raw = try Data(contentsOf: folder.appending(path: "timeline.json"))
    let root = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
    #expect(Set(root.keys) == ["rules", "cases"])
    #expect(root["rules"] as? [String] == ["R13"])
    let cases = try #require(root["cases"] as? [[String: Int]])
    #expect(!cases.isEmpty)
    for c in cases {
        #expect(Set(c.keys) == ["end", "at", "count", "tolerance", "silence", "drop"])
        let result = alignedWrite(end: try #require(c["end"]), at: try #require(c["at"]), count: try #require(c["count"]), tolerance: try #require(c["tolerance"]))
        #expect(result.silence == c["silence"] && result.drop == c["drop"])
    }
}
// spec: recording R31
@Test func sharedRetentionCases() throws {
    // A subset, not the complete recording family. Keep recording/mac pending until the pipeline replay lands.
    let path = checkout.appending(path: "shared").appending(path: "fixtures").appending(path: "recording").appending(path: "retention.json")
    let data = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
    #expect(Set(data.keys) == ["rules", "cases"] && data["rules"] as? [String] == ["R31"])
    let cases = try #require(data["cases"] as? [[String: Any]])
    #expect(!cases.isEmpty)
    for c in cases {
        #expect(Set(c.keys) == ["name", "budget", "notes", "swept"])
        let entries = try #require(c["notes"] as? [[String: Any]])
        let notes = try entries.map { n in
            #expect(Set(n.keys).isSubset(of: ["id", "startMs", "status", "bytes", "stuck"]))
            let rawStatus = try #require(n["status"] as? String)
            let status = try #require(NoteStatus(rawValue: rawStatus))
            return RetainedAudio(id: try #require(n["id"] as? String), startMs: try #require(n["startMs"] as? Int64),
                status: status,
                bytes: try #require(n["bytes"] as? Int64), stuck: n["stuck"] as? Bool ?? false)
        }
        #expect(retentionOrder(notes, budget: try #require(c["budget"] as? Int64)) == (c["swept"] as? [String]))
    }
}
```

`tools/tests/test_mac_strings.py`:

```python
import copy
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from delialib import strings

class MacStrings(unittest.TestCase):
    def test_mac_only_entry_keeps_both_windows_outputs_unchanged(self):
        catalog = {'languages': ['en', 'ru'], 'strings': {'record.start': {'en': 'Record', 'ru': 'Записать'}}}
        before = strings._render(catalog)
        extended = copy.deepcopy(catalog)
        extended['strings']['capture.mic-usage'] = {'en': 'Microphone', 'ru': 'Микрофон', 'platforms': ['mac']}
        self.assertEqual(strings._problems(extended), [])
        after = strings._render(extended)
        self.assertEqual(after[strings.RUST], before[strings.RUST])
        self.assertEqual(after[strings.TS], before[strings.TS])
        self.assertIn('captureMicUsage', after[strings.SWIFT])
```

`shared/fixtures/mac-capture/timeline.json`:

```json
{
  "rules": ["R13"],
  "cases": [
    {"end": 0, "at": 32000, "count": 1600, "tolerance": 320, "silence": 32000, "drop": 0},
    {"end": 1600, "at": 1760, "count": 160, "tolerance": 320, "silence": 0, "drop": 0},
    {"end": 1760, "at": 960, "count": 1000, "tolerance": 320, "silence": 0, "drop": 800},
    {"end": 16000, "at": 64000, "count": 1600, "tolerance": 320, "silence": 48000, "drop": 0},
    {"end": 10000, "at": 0, "count": 1000, "tolerance": 320, "silence": 0, "drop": 1000},
    {"end": 0, "at": -2, "count": 4, "tolerance": 5, "silence": 0, "drop": 2}
  ]
}
```

Add `"mac-capture": ["windows"]` to the existing object in `shared/fixtures/pending.json`; leave every existing entry as it is. This is a distinct Mac capture family. The retained R31 replay deliberately does not announce completion of the whole recording family.

```bash
swift test --package-path apps/mac/Packages/DeliaCore --filter 'sharedCaptureTimelineCases|sharedRetentionCases'
python3 -m unittest discover -s tools/tests -p test_mac_strings.py
```

Expected: Swift fails with `cannot find 'alignedWrite' in scope` / `RetainedAudio`; Python fails because `platforms` is treated as an unknown language and Windows output gains the extra accessor.

- [ ] **3. Add the complete pure contracts.**

`apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift`:

```swift
import Foundation

public enum CaptureSource: String, Codable, Sendable, CaseIterable {
    case microphone, system
    public var file: String { self == .microphone ? "mic.wav" : "system.wav" }
}
public enum CaptureWarning: String, Codable, Sendable, CaseIterable {
    case interrupted, disconnected, unavailable, overrun
    case writeFailed = "write-failed"
}
public struct SourceInfo: Codable, Sendable, Equatable {
    public var kind: CaptureSource
    public var devices: [String] = []
    public var received = false
    public var peakPermille = 0
    public var warnings: [CaptureWarning] = []
    public init(_ kind: CaptureSource) { self.kind = kind }
    public mutating func warn(_ warning: CaptureWarning, limit: Int) {
        if !warnings.contains(warning) && warnings.count < limit { warnings.append(warning) }
    }
}
public enum NoteStatus: String, Codable, Sendable { case recording, processing, ready, failed }
public enum MeetingLanguage: String, Codable, Sendable { case auto, ru }
public struct NoteHeader: Codable, Sendable, Equatable, Identifiable {
    public var schemaVersion = 1
    public var id: String
    public var title: String
    public var startMs: Int64
    public var endMs: Int64?
    public var stopSamples: Int?
    public var captureGeneration: String?
    public var captureSequence: Int?
    public var startLocal: String
    public var status: NoteStatus = .recording
    public var language: MeetingLanguage = .auto
    public var sources = CaptureSource.allCases.map(SourceInfo.init)
    /// Successful opens, including a silent source; never inferred from `received`.
    public var recorded: [CaptureSource] = []
    public init(id: String, title: String, startMs: Int64, startLocal: String) {
        self.id = id; self.title = title; self.startMs = startMs; self.startLocal = startLocal
    }
}
public struct NoteFailure: Codable, Sendable, Equatable {
    public var code: String
    public var detail: String
    public init(code: String, detail: String = "") { self.code = code; self.detail = detail }
}
public struct StoredVoicePrint: Codable, Sendable, Equatable {
    public var model: String
    public var q15: [Int]
}
public struct NoteSpeaker: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var color: Int
    public var isMe: Bool
    public var voicePrint: StoredVoicePrint?
}
public struct NoteLine: Codable, Sendable, Equatable {
    public var id: String
    public var speaker: String
    public var startMs: Int64
    public var endMs: Int64
    public var text: String
}
public struct NoteBody: Codable, Sendable, Equatable {
    public var myNotes = ""
    public var error: NoteFailure?
    public var speakers: [NoteSpeaker] = []
    public var lines: [NoteLine] = []
    public init() {}
}
public struct StoredNote: Codable, Sendable, Equatable {
    public var header: NoteHeader
    public var body: NoteBody
    public init(header: NoteHeader, body: NoteBody = NoteBody()) { self.header = header; self.body = body }
}
public struct CaptureConfig: Decodable, Sendable {
    public struct Live: Decodable, Sendable { public let keepSeconds: Double }
    public struct Mac: Decodable, Sendable {
        public let ringFrames: Int
        public let ringChannels: Int
        public let writerPollMs: Int
        public let headerLimitBytes: Int
        public let instanceWaitMs: Int
        public let instanceRetryMs: Int
        public let microphoneSettings: String
        public let systemAudioSettings: String
        public let activityReason: String
    }
    public let reopenAfterMs: Int
    public let deviceAnswerMs: Int
    public let writerQueue: Int
    public let alignToleranceMs: Int
    public let maxCaptureLatencyMs: Int
    public let maxWarningsPerSource: Int
    public let monitorIntervalMs: Int
    public let probeSeconds: Double
    public let audioRetentionBytes: Int64
    public let live: Live
    public let mac: Mac
    public func validate() throws {
        guard writerQueue > 1, mac.ringFrames > 0, mac.ringChannels > 0,
              mac.writerPollMs > 0, mac.headerLimitBytes > 0, mac.instanceWaitMs > 0,
              mac.instanceRetryMs > 0, reopenAfterMs > 0, deviceAnswerMs > 0,
              maxCaptureLatencyMs > 0, alignToleranceMs >= 0, maxWarningsPerSource > 0,
              monitorIntervalMs > 0, probeSeconds > 0, live.keepSeconds > 0,
              audioRetentionBytes >= 0 else { throw CaptureRuleError.invalid }
    }
}
public enum CaptureRuleError: Error { case invalid }
public struct RetainedAudio: Sendable {
    public var id: String
    public var startMs: Int64
    public var status: NoteStatus
    public var bytes: Int64
    public var stuck: Bool
    public init(id: String, startMs: Int64, status: NoteStatus, bytes: Int64, stuck: Bool = false) {
        self.id = id; self.startMs = startMs; self.status = status; self.bytes = bytes; self.stuck = stuck
    }
}
// spec: recording R31
public func retentionOrder(_ notes: [RetainedAudio], budget: Int64) -> [String] {
    let ready = notes.filter { $0.status == .ready }
    var total = ready.reduce(Int64(0)) { $0 + $1.bytes }
    var result: [String] = []
    for n in ready.sorted(by: { ($0.startMs, $0.id) < ($1.startMs, $1.id) }) where total > budget && n.bytes > 0 && !n.stuck {
        result.append(n.id); total -= n.bytes
    }
    return result
}
// spec: recording R13
public func alignedWrite(end: Int, at: Int, count: Int, tolerance: Int) -> (silence: Int, drop: Int) {
    let gap = end == 0 || at > end + tolerance ? max(0, at - end) : 0
    let prefix = at < 0 ? min(count, -at) : 0
    return (gap, max(prefix, end > at + tolerance ? min(count, end - at) : 0))
}
```

- [ ] **4. Extend config without changing existing keys.** Add the following `mac` member to `shared/config/recording.json`; the surrounding keys keep their current values. Create the separate check config exactly as shown.

`shared/config/recording.json`:

```json
{
  "mac": {
    "ringFrames": 4096,
    "ringChannels": 8,
    "writerPollMs": 10,
    "headerLimitBytes": 262144,
    "instanceWaitMs": 10000,
    "instanceRetryMs": 100,
    "microphoneSettings": "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
    "systemAudioSettings": "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
    "activityReason": "recording"
  }
}
```

`shared/config/mac-capture-checks.json`:

```json
{
  "stopAfterSeconds": 0.2,
  "stopLimitMs": 500,
  "timeoutSeconds": 15,
  "pollMs": 10,
  "pauseSeconds": 0.5,
  "toneLeadSeconds": 0.5,
  "toneSeconds": 2,
  "toneTailSeconds": 0.5,
  "toneHz": 440,
  "toneAmplitude": 0.002,
  "toneToleranceSeconds": 0.1,
  "werMargin": 0.03,
  "referenceWav": "shared/fixtures/speech/librispeech-6930-75918.wav",
  "referenceText": "shared/fixtures/speech/librispeech-6930-75918.txt",
  "scaleNotes": 10000,
  "scaleLines": 14400,
  "scaleLineMs": 500,
  "scaleSeconds": 1,
  "quietSamples": 600,
  "quietIntervalMs": 1000,
  "delayedTeardownSeconds": 0.75
}
```

- [ ] **5. Scope generated strings.** In `tools/delialib/strings.py`, inside `_problems`, replace the existing `unknown language` check with this complete block (at the same indentation):

```python
        platforms = entry.get("platforms", ["windows", "mac"])
        if (not isinstance(platforms, list) or not platforms
                or any(not isinstance(p, str) for p in platforms)
                or len(set(platforms)) != len(platforms)
                or any(p not in ("windows", "mac") for p in platforms)):
            errors.append(f"{key}: platforms must be a non-empty unique list of windows and mac")
        errors += [f"{key}: unknown language {lang}" for lang in sorted(set(entry) - set(LANGUAGES) - {"platforms"})]
```

Replace `_render` with this entire function:

```python
def _render(catalog):
    """Render only each platform's entries; unscoped entries retain their old byte-for-byte output."""
    def items(platform):
        return [(key, entry["en"], entry["ru"], len(_holes(entry["en"])))
                for key, entry in catalog["strings"].items()
                if platform in entry.get("platforms", ["windows", "mac"])]
    outputs = ((TS, _ts(items("windows"))), (RUST, _rust(items("windows"))),
               (SWIFT, _swift(items("mac"))))
    return {path: "\n".join(lines) + "\n" for path, lines in outputs}
```

- [ ] **6. Document only the contracts implemented in this commit.**

In `docs/specs/recording.md#settings-and-defaults`, append a separate **Mac configuration contracts** table after the existing Windows defaults table. List every new `mac` key from Step 4, including `activityReason`, with the exact defaults. State that `CaptureConfig.validate()` checks positive numeric bounds (writerQueue > 1, nonnegative alignment/retention), while the Settings URLs and activity reason are decoded strings, not URL-validated. No runtime capture consumer exists in this commit. Under `#code`, name `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift` and its `CaptureRuleTests.swift` test path. Under `#fixtures`, keep the complete recording family pending on Mac and distinguish the partial retention replay from the new `shared/fixtures/mac-capture` family.

In `docs/development/strings.md#the-catalog`, add optional `platforms`, a nonempty unique list drawn from `windows` and `mac`, defaulting to both, while retaining the English/Russian requirement. Under `#the-accessors`, describe filtering and byte-identical Windows generation for Mac-only additions. In `docs/development/tools.md#the-strings-check`, amend the unknown-language bullet to allow `platforms` and describe its validation. Do not claim platform-specific use scanning: `_unused` still scans literal accessor names across apps. Localized InfoPlist generation lands in Task 6.

In `docs/architecture/configuration.md#files-and-readers`, extend the recording.json row with `CaptureConfig`'s supplied-byte contract, and add `shared/config/mac-capture-checks.json` with its complete Step 4 defaults and **no runtime reader yet**. Add consumers only in the task that creates them: instance-check.py in Task 2; CaptureRunCheck.swift in Task 6; CaptureHardwareTests.swift and NoteScaleTests.swift in Task 7. The quiet measurement shell commands use its `quietSamples` and `quietIntervalMs` in Task 7. The app still reads only app.json/setup.json until Task 2 adds recording.json for its lease. Preserve all speech, energy, meeting and model rows.

In `docs/architecture/overview.md#mac-modules`, extend the DeliaCore row with CaptureTypes.swift and its pure rules/tests. In `docs/architecture/repository.md#shared-data`, replace the stale “Ten JSON files” with **twelve JSON files**, counted on current main (eleven) plus mac-capture-checks.json. Add the Mac capture fixture row with Windows pending and retain every existing family. In `#tools-and-automation`, replace “The eleven files in tools/tests/” with “The Python tests in tools/tests/”; do not carry a stale count into the new test file's commit. Regenerate the docs index.

Keep capture and setup behaviour out of Task 1's current-state docs. The storage rules are added in Task 3, the buffer/converter/WAV APIs in Task 4, the device/lifecycle rules in Task 5, and the permission/setup/Record/Stop rules in Task 6, in each implementing commit. R36 and its test/fixture annotations are introduced together in Task 5; earlier pure timeline tests name the existing R13 only.

Append under the Mac design's §11 Windows follow-ups: `Windows retains its present format and behaviour. Pending behavioural fixes include stop-at-click review, all-recorded-sources audio retention, retry delay measured from attempt completion, model-independent Record and Pause/Resume. No Windows source change is part of the Mac capture work.`

```bash
python3 -m unittest discover -s tools/tests
swift test --package-path apps/mac/Packages/DeliaCore --filter 'sharedCaptureTimelineCases|sharedRetentionCases'
python3 tools/delia.py docs --write
python3 tools/delia.py check
git diff --exit-code -- apps/windows
```

Expected: Python `OK`; the two named Swift tests pass; shared checks exit 0; Windows diff is empty. The full recording/note pending entries remain.


```bash
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
```

Expected: both exit 0 before this task's commit. The controller runs the reviews.

- [ ] **7. Commit.** Stage only the files in this task (including generated docs index). `git commit -m "Define Mac capture contracts and platform rules"`; expected successful commit, no Windows path in `git show --stat --oneline HEAD`.

## Task 2 [Mac]: Acquire the instance lease before the data folder

**Rules restated:** the second process must show/restore/recreate the primary window, then exit 0 before data-folder access. Simultaneous cold launches need atomic exclusion. No desktop input; the app creates/closes its own windows. Only test launches may override the data directory, and only under `_prive`. A primary waiting on startup must not acknowledge a request before it can show its window.

**Files:** create `apps/mac/App/SingleInstance.swift`, `apps/mac/scripts/instance-check.py`; replace `apps/mac/App/DeliaApp.swift` with the intermediate shell below; update Mac, overview, repository and configuration docs and the generated index. The existing MainWindow, setup controller and pages remain unchanged in this task.

- [ ] **1. Add the two-process check and its complete isolated shell.** This shell intentionally references the instance gate before that type exists. The first failure is a build failure, so the check cannot accidentally launch Phase 0 against the owner's data.

`apps/mac/scripts/instance-check.py`:

```python
#!/usr/bin/env python3
"""Two real processes, isolated data, app actions only; never sends desktop input."""
import json
import os
from pathlib import Path
import signal
import subprocess
import time
import uuid

root = Path(__file__).resolve().parents[3]
app = root / 'apps/mac/DerivedData/Build/Products/Debug/Delia.app/Contents/MacOS/Delia'
config = json.loads((root / 'shared/config/mac-capture-checks.json').read_text())
if subprocess.run(['pgrep', '-x', 'Delia'], stdout=subprocess.DEVNULL).returncode == 0:
    raise SystemExit('Close Delia before the instance check')
folder = root / '_prive/capture/instance' / str(uuid.uuid4())
folder.mkdir(parents=True)
report = folder / 'window.txt'
trap = folder / 'second-must-not-exist'
first = subprocess.Popen([str(app), '-DeliaCheckData', str(folder / 'first'), '-DeliaRunCheck', str(report), '-DeliaInstanceCheck', 'YES'])
def wait_for(text):
    deadline = time.monotonic() + config['timeoutSeconds']
    while time.monotonic() < deadline:
        if report.exists() and report.read_text().strip() == text:
            return
        if first.poll() is not None:
            raise AssertionError('first process exited')
        time.sleep(config['pollMs'] / 1000)
    raise AssertionError('window report deadline')
try:
    wait_for('closed')
    second = subprocess.run([str(app), '-DeliaCheckData', str(trap)], timeout=config['timeoutSeconds'], check=True)
    wait_for('setup')
    assert not trap.exists(), 'second process touched its data folder'
    (folder / 'result.json').write_text(json.dumps({'secondExit': second.returncode, 'dataUntouched': True, 'window': 'setup'}) + '\n')
    print('PASS secondary exit 0, data untouched, primary window reopened')
finally:
    if first.poll() is None:
        os.kill(first.pid, signal.SIGTERM)
        first.wait(timeout=config['timeoutSeconds'])
```

`apps/mac/App/DeliaApp.swift`:

```swift
import AppKit
import DeliaCore
import DeliaStore
import SwiftUI

func bundled<T: Decodable>(_ name: String) throws -> T {
    guard let url = Bundle.main.url(forResource: name, withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
}
struct AppConfig: Decodable { let identifier: String; let displayName: String }

@MainActor final class AppRuntime {
    static let shared = make()
    let gate: SingleInstance
    let setup: SetupController
    private init(gate: SingleInstance, setup: SetupController) {
        self.gate = gate; self.setup = setup
    }
    private static func make() -> AppRuntime {
        do {
            let app: AppConfig = try bundled("app")
            let config: CaptureConfig = try bundled("recording"); try config.validate()
            guard let gate = try SingleInstance.acquire(identifier: app.identifier, config: config) else { exit(0) }
            // This is the first data-folder operation in the process, after the instance lease.
            let dir: DataDir
            #if DEBUG
            if let path = UserDefaults.standard.string(forKey: "DeliaCheckData") {
                let candidate = URL(filePath: path).standardizedFileURL
                guard candidate.pathComponents.contains("_prive") else { throw CaptureRuleError.invalid }
                dir = try DataDir.at(candidate)
            } else { dir = try DataDir.system(identifier: app.identifier) }
            #else
            dir = try DataDir.system(identifier: app.identifier)
            #endif
            let setup = try SetupController(dir: dir, config: bundled("setup"))
            return AppRuntime(gate: gate, setup: setup)
        } catch {
            NSApp.activate()
            let alert = NSAlert(); alert.messageText = S.appName()
            alert.informativeText = S.errorUnexpected(error.localizedDescription); alert.runModal(); exit(1)
        }
    }
}
@main struct DeliaApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    init() { _ = AppRuntime.shared }
    var body: some Scene {
        MenuBarExtra {
            Button(S.trayOpen()) { delegate.showWindow() }
            Button(S.trayQuit()) { NSApp.terminate(nil) }
        } label: { Image(nsImage: trayIcon) }
    }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let runtime = AppRuntime.shared
        runtime.gate.install { [weak self] in self?.showWindow() }
        runtime.setup.start()
        if !runtime.setup.completeAtLaunch { showWindow() }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DeliaInstanceCheck") {
            Task {
                let config: CaptureConfig? = try? bundled("recording")
                if let config { try? await Task.sleep(for: .milliseconds(config.mac.instanceRetryMs)) }
                window?.performClose(nil)
            }
        }
        #endif
    }

    func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = S.appName(); w.isReleasedWhenClosed = false; w.delegate = self
            w.contentView = NSHostingView(rootView: MainWindow(setup: AppRuntime.shared.setup))
            w.center(); window = w
        }
        NSApp.setActivationPolicy(.regular); NSApp.unhide(nil); window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil; window = nil; NSApp.hide(nil); NSApp.setActivationPolicy(.accessory)
    }

}
@MainActor private let trayIcon: NSImage = {
    guard let image = NSImage(named: "delia-tray-solid-18") else { preconditionFailure("tray resource missing") }
    image.size = NSSize(width: 18, height: 18); image.isTemplate = true; return image
}()
```

```bash
xcodegen --spec apps/mac/project.yml
xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build
```

Expected: build fails because `SingleInstance` is not in scope. Do not run instance-check.py against an older executable.

- [ ] **2. Implement the process lease and acknowledged activation.**

`apps/mac/App/SingleInstance.swift`:

```swift
import AppKit
import DeliaCore
import Foundation
import Darwin

@MainActor final class SingleInstance {
    private let descriptor: Int32
    private var observer: NSObjectProtocol?
    private var pending = false
    private var tokens: [String] = []
    private var show: (() -> Void)?
    private let name: Notification.Name
    private init(descriptor: Int32, identifier: String) {
        self.descriptor = descriptor
        name = Notification.Name(identifier + ".show")
        observer = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
            // Notification is not Sendable; extract its String payload before entering the main actor.
            let token = notification.object as? String
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = true
                if let token { self.tokens.append(token) }
                self.deliver()
            }
        }
    }
    private func deliver() {
        guard let show, pending else { return }
        show(); pending = false
        for token in tokens {
            DistributedNotificationCenter.default().postNotificationName(Notification.Name(token), object: nil, userInfo: nil, deliverImmediately: true)
        }
        tokens.removeAll()
    }
    func install(_ action: @escaping () -> Void) { show = action; deliver() }
    static func acquire(identifier: String, config: CaptureConfig) throws -> SingleInstance? {
        // An atomic advisory lock outside the data folder also covers two simultaneous first launches.
        let lock = FileManager.default.temporaryDirectory.appending(path: identifier + ".instance")
        let fd = Darwin.open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return SingleInstance(descriptor: fd, identifier: identifier) }
        let lockError = errno; Darwin.close(fd)
        guard lockError == EWOULDBLOCK else { throw POSIXError(POSIXErrorCode(rawValue: lockError) ?? .EIO) }
        let token = identifier + ".shown." + UUID().uuidString
        final class Reply: @unchecked Sendable { var received = false }
        let reply = Reply()
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: Notification.Name(token), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { reply.received = true }
        }
        defer { center.removeObserver(observer) }
        let deadline = Date(timeIntervalSinceNow: Double(config.mac.instanceWaitMs) / 1000)
        repeat {
            center.postNotificationName(Notification.Name(identifier + ".show"), object: token, userInfo: nil, deliverImmediately: true)
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: identifier) where app.processIdentifier != getpid() {
                app.activate(options: [])
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: Double(config.mac.instanceRetryMs) / 1000))
        } while !reply.received && Date() < deadline
        return nil
    }
    // Process lifetime lease: the OS releases flock even on a crash. Never unlink the inode while it may be locked.
}
```

```bash
xcodegen --spec apps/mac/project.yml
xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build
python3 apps/mac/scripts/instance-check.py
```

Expected: build exits 0; check prints `PASS secondary exit 0, data untouched, primary window reopened`. `_prive/capture/instance/<run UUID>/result.json` contains exit 0, dataUntouched true and window setup. The UUID is generated by the code, not a value to fill in. If another Delia runs, the check refuses before launching anything; the owner closes it first.


- [ ] **3. Document and commit.** In `docs/platforms/mac.md`, extend the scope with `apps/mac/App/SingleInstance.swift` and `apps/mac/scripts/instance-check.py`. In `#data-folder`, change “created at startup” to “created after acquiring the instance lease”; describe the Debug-only `-DeliaCheckData` override restricted to `_prive`. Replace the existing startup-alert promise that it always names the data folder with the intermediate shell's generic localized error alert and exit 1; the old Launch/errorDataFolder path is replaced. Under `#the-main-window`, replace the named SwiftUI `main` window description with one delegate-owned NSWindow that is recreated on demand; retain setup-first launch, Dock/hide and run-check behaviour. Add this section before `## The menu-bar icon`:

```markdown
## Single instance

Before opening the data folder, Delia takes a process-lifetime flock on its own file in the per-user temporary directory. The inode is never unlinked while another launcher may have it open. A losing process posts a distributed show request to the primary, activates its NSRunningApplication and waits for the primary to acknowledge showing its window, up to recording.mac.instanceWaitMs. It then exits 0 without reading, cleaning or creating application data. The primary recreates a closed window and restores a minimized one. No polling remains in the running primary.

The isolated check is `python3 apps/mac/scripts/instance-check.py`, after a Debug build, with no other Delia running. It launches two actual processes, proves the secondary did not create its requested data folder, and checks the primary's own window report. Artifacts are under `_prive/capture/instance/`. Debug-only DeliaCheckData requires an `_prive` path and is rejected in Release. It never changes the owner's setup file.
```

In `docs/architecture/overview.md#mac-modules`, update the App row for the instance lease and delegate-owned window; its dependency graph stays DeliaCore/DeliaStore. In repository's Mac table, add instance-check.py and update the App description. In configuration's Files and readers, add instance-check.py as a mac-capture-checks.json consumer and the app as a recording.json consumer for the lease; update the paragraph that currently says the app decodes only app.json/setup.json. No capture consumer exists yet. Keep `docs/platforms/mac.md#the-run-check` and its page/closed reporting contract, but replace its real Application Support setup-state deletion recipe with an isolated Debug launch using `-DeliaCheckData` under `_prive`; all state removal in that recipe must be confined to that test folder.

Run `python3 tools/delia.py docs --write`, `python3 tools/delia.py check`, then `apps/mac/scripts/check-all.sh`. Expected exit 0. Stage this task's files and `git commit -m "Guard Mac startup with a single instance lease"`. Do not add a timer to the primary to service activation requests.

## Task 3 [Mac]: The strict note codec and serial note store

**Rules restated:** Mac format is independent of Windows. Header/body are a single JSON object, required myNotes is additive, nil is omitted, duplicate/unknown/non-integer data is rejected. Invalid saves leave the previous file unchanged. Listing reads headers only, orders newest first and reports failures. Current-version malformed full notes get `.bad` only after a successful read; newer or unreadable files remain untouched. Create uses startMs with atomic mkdir collision increments. Recording is persisted before audio opens. Recovery persists processing before returning work. Sweep sees only ready notes and runs only after a successful final save. audioKept requires all recorded source WAVs; partial leftovers still consume the budget.

**Files:** create `NoteCodec.swift`, `NoteStore.swift`, `NoteTests.swift`, `shared/fixtures/mac-note/valid.json`, `duplicate.json`; modify pending.json, note/recording specs, storage/overview/repository/Mac docs and docs index. The app does not instantiate this store until Task 6, after Task 2's lease.

- [ ] **1. Add the tests and the Mac fixtures first.**

`apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteTests.swift`:

```swift
import DeliaCore
import DeliaStore
import Foundation
import Testing

// spec: note R1 R3 R5 R6 R7 R8
@Test func macNoteRoundTripsAndListsHeadersWithoutReadingTheBody() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "Синхронизация", startLocal: "2026-11-04 10:00")
    note.body.myNotes = "Мои заметки\n😀"
    try await store.save(note)
    #expect(try await store.load("1") == note)
    let newer = try await store.create(startMs: 1, title: "Second", startLocal: "2026-11-04 10:00")
    #expect(newer.header.id == "2")
    let url = try store.folder("1").appending(path: "note.json")
    var bytes = try Data(contentsOf: url)
    let newline = bytes.firstIndex(of: 10)!
    bytes = bytes[...newline] + Data("body deliberately unreadable".utf8)
    try bytes.write(to: url)
    #expect(try await store.list().notes.map(\.id) == ["2", "1"], "listing never parses body")
    await #expect(throws: NoteFileError.self) { try await store.load("1") }
    #expect(FileManager.default.fileExists(atPath: url.path + ".bad"))
    #expect(try await store.list().unreadable == 1)
    var invalid = newer; invalid.header.id = "../escape"
    await #expect(throws: NoteFileError.self) { try await store.save(invalid) }
    let data = try NoteCodec.encode(newer, limit: 262144)
    let duplicate = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"myNotes\":\"\"", with: "\"myNotes\":\"\",\"myNotes\":\"repeat\"")
    #expect(throws: NoteFileError.self) { try NoteCodec.decode(Data(duplicate.utf8)) }
}
// spec: recording R5 R22 R25 R31
@Test func recoveryPersistsBeforeReturningAndAudioRequiresEverySource() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1000, title: "Synthetic", startLocal: "2026-11-04 10:00")
    note.header.recorded = [.microphone, .system]
    try await store.save(note)
    let folder = try store.folder(note.header.id)
    try Data(repeating: 0, count: 44).write(to: folder.appending(path: "mic.wav"))
    #expect(try await !store.audioKept(note.header))
    try Data(repeating: 0, count: 44).write(to: folder.appending(path: "system.wav"))
    #expect(try await store.audioKept(note.header))
    let pending = try await store.recover(length: { _ in 32000 }, reconcile: { _, _ in })
    #expect(pending.count == 1 && pending[0].endMs == 3000)
    note = try await store.load(note.header.id)
    #expect(note.header.status == .processing && note.header.endMs == 3000)
    #expect(try await store.sweep(budget: 0).isEmpty)
    note.header.status = .ready
    var invalid = note; invalid.body.error = NoteFailure(code: "delete-failed")
    await #expect(throws: NoteFileError.self) { try await store.saveReadyThenSweep(invalid, budget: 0) }
    #expect(try await store.audioKept(note.header))
    #expect(try await store.saveReadyThenSweep(note, budget: 0) == [note.header.id])
    #expect(try await !store.audioKept(note.header))
}

// spec: note R1 R2 R3
@Test func macNoteFixturesAreStrictAndCanonical() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let folder = root.appending(path: "shared/fixtures/mac-note")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["duplicate.json", "valid.json"])
    let valid = try Data(contentsOf: folder.appending(path: "valid.json"))
    #expect(try NoteCodec.encode(NoteCodec.decode(valid), limit: 262144) == valid)
    #expect(throws: NoteFileError.self) { try NoteCodec.decode(Data(contentsOf: folder.appending(path: "duplicate.json"))) }
}

// spec: recording R22 R31
@Test func recoveryNeverShrinksParticipationOrInfersItFromFiles() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 5, title: "test", startLocal: "test")
    note.header.recorded = [.microphone, .system]; try await store.save(note)
    let folder = try store.folder(note.header.id)
    try Data(repeating: 0, count: 48).write(to: folder.appending(path: "mic.wav"))
    let pending = try await store.recover(length: { url in
        let bytes = try Data(contentsOf: url); return (bytes.count - 44) / 2
    }, reconcile: { _, _ in })
    #expect(pending.isEmpty)
    let missing = try await store.load(note.header.id)
    #expect(missing.header.recorded == [.microphone, .system])
    #expect(missing.body.error?.code == "audio-missing")
    #expect(try await !store.audioKept(missing.header))
    let empty = try await store.create(startMs: 6, title: "test", startLocal: "test")
    for source in CaptureSource.allCases {
        try Data(repeating: 0, count: 44).write(to: store.folder(empty.header.id).appending(path: source.file))
    }
    _ = try await store.recover(length: { _ in 0 }, reconcile: { _, _ in })
    #expect(try await store.load(empty.header.id).header.recorded.isEmpty)
}
// spec: recording R13 R22
@Test func recoveryReconcilesEveryParticipatingFileToTheExactStopSample() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 7, title: "test", startLocal: "test")
    note.header.recorded = [.microphone, .system]; note.header.stopSamples = 3211; note.header.endMs = 208
    try await store.save(note)
    for (source, count) in [(CaptureSource.microphone, 4000), (.system, 17)] {
        try Data(repeating: 0, count: 44 + count * 2).write(to: store.folder(note.header.id).appending(path: source.file))
    }
    let pending = try await store.recover(length: { (try Data(contentsOf: $0).count - 44) / 2 }, reconcile: { url, n in
        let file = try FileHandle(forUpdating: url); defer { try? file.close() }
        try file.truncate(atOffset: UInt64(44 + n * 2))
    })
    #expect(pending.count == 1)
    for source in CaptureSource.allCases {
        #expect(try Data(contentsOf: store.folder(note.header.id).appending(path: source.file)).count == 44 + 3211 * 2)
    }
}
// spec: note R2
@Test func newerFractionalAndDifferentSchemasAreNeverQuarantined() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await store.create(startMs: 8, title: "test", startLocal: "test")
    let url = try store.folder(note.header.id).appending(path: "note.json")
    let bytes = Data(#"{"header":{"schemaVersion":2,"newField":0.5},"body":[1.25,null]}"#.utf8)
    try bytes.write(to: url)
    do { _ = try await store.load(note.header.id); Issue.record("newer must throw") }
    catch NoteFileError.newer {} catch { Issue.record("wrong error: \(error)") }
    #expect(try Data(contentsOf: url) == bytes)
    #expect(!FileManager.default.fileExists(atPath: url.path + ".bad"))
}
```

`shared/fixtures/mac-note/valid.json`:

```json
{"header":{"id":"1","language":"auto","recorded":[],"schemaVersion":1,"sources":[],"startLocal":"2026-11-04 10:00","startMs":1,"status":"recording","title":"Пример"},
"body":{"lines":[],"myNotes":"Мои заметки","speakers":[]}}
```

`shared/fixtures/mac-note/duplicate.json`:

```json
{"header":{"id":"1","language":"auto","recorded":[],"schemaVersion":1,"sources":[],"startLocal":"2026-11-04 10:00","startMs":1,"status":"recording","title":"Пример"},
"body":{"myNotes":"","myNotes":"x","speakers":[],"lines":[]}}
```

Add `"mac-note": ["windows"]` to pending.json without changing other entries. These are explicitly Mac-format fixtures; the existing Windows note family is unchanged and its Mac pending entry remains until the applicable semantic/export replay lands. Do not claim Windows reads the Mac envelope.

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter 'macNote|recovery|newerFractional'
```

Expected: build fails with `cannot find 'NoteStore' in scope` / `NoteCodec` / `NoteFileError`.

- [ ] **2. Implement the codec and store.** Phase 0 supplies `DataDir`, `writeAtomic`, `removeStaleTemps` and `nowMs`; do not replace their implementations.

`apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteCodec.swift`:

```swift
import DeliaCore
import Foundation

public enum NoteFileError: Error { case invalid, newer, tooLarge }
/// The Mac envelope is one JSON object. Its first line is the complete header followed by a comma.
/// Reading a list stops at that newline; it never decodes the body or retains a transcript.
public enum NoteCodec {
    public static func encode(_ note: StoredNote, limit: Int) throws -> Data {
        try validate(note)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let header = try encoder.encode(note.header)
        guard header.count + 12 <= limit else { throw NoteFileError.tooLarge }
        let data = Data("{\"header\":".utf8) + header + Data(",\n\"body\":".utf8)
            + (try encoder.encode(note.body)) + Data("}\n".utf8)
        try JSONGuard.check(data)
        return data
    }
    public static func decode(_ data: Data) throws -> StoredNote {
        try checkVersion(data)
        try JSONGuard.check(data)
        let note = try JSONDecoder().decode(StoredNote.self, from: data)
        try validate(note)
        // Synthesized Codable omits nils. Re-encoding also gives a structural schema for unknown keys.
        let encoder = JSONEncoder()
        let expected = try JSONSerialization.jsonObject(with: encoder.encode(note))
        let actual = try JSONSerialization.jsonObject(with: data)
        guard sameKeys(actual, expected) else { throw NoteFileError.invalid }
        return note
    }
    public static func header(_ data: Data) throws -> NoteHeader {
        guard data.last == 44 else { throw NoteFileError.invalid }
        let wrapped = data.dropLast() + Data("}".utf8)
        try checkVersion(wrapped)
        try JSONGuard.check(wrapped)
        struct Envelope: Decodable { let header: NoteHeader }
        let h = try JSONDecoder().decode(Envelope.self, from: wrapped).header
        try validate(StoredNote(header: h))
        let e = JSONEncoder()
        let expected: [String: Any] = ["header": try JSONSerialization.jsonObject(with: e.encode(h))]
        guard sameKeys(try JSONSerialization.jsonObject(with: wrapped), expected) else { throw NoteFileError.invalid }
        return h
    }
    private static func checkVersion(_ data: Data) throws {
        if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let header = root["header"] as? [String: Any], let version = header["schemaVersion"] as? Int, version > 1 {
            throw NoteFileError.newer
        }
    }
    public static func validate(_ n: StoredNote) throws {
        let h = n.header
        if h.schemaVersion > 1 { throw NoteFileError.newer }
        guard h.schemaVersion == 1, validID(h.id), h.startMs >= 0,
              h.endMs.map({ $0 >= h.startMs }) ?? true,
              h.stopSamples.map({ $0 >= 0 }) ?? true,
              h.captureSequence.map({ $0 >= 0 }) ?? true,
              Set(h.recorded).count == h.recorded.count,
              Set(h.sources.map(\.kind)).count == h.sources.count,
              h.sources.allSatisfy({ (0...1000).contains($0.peakPermille) }),
              Set(n.body.speakers.map(\.id)).count == n.body.speakers.count,
              n.body.speakers.allSatisfy({ $0.color >= 0 && ($0.voicePrint?.q15.allSatisfy { (-32767...32767).contains($0) } ?? true) }),
              n.body.lines.allSatisfy({ line in
                  line.startMs >= 0 && line.endMs >= line.startMs && n.body.speakers.contains { $0.id == line.speaker }
              }), n.body.error.map({ ["audio-missing", "audio-unreadable", "model-missing", "decode-failed", "diarize-failed", "save-failed"].contains($0.code) }) ?? true
        else { throw NoteFileError.invalid }
    }
    public static func validID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }
    }
    private static func sameKeys(_ a: Any, _ b: Any) -> Bool {
        if let a = a as? [String: Any], let b = b as? [String: Any] {
            return Set(a.keys) == Set(b.keys) && a.allSatisfy { sameKeys($0.value, b[$0.key]!) }
        }
        if let a = a as? [Any], let b = b as? [Any] {
            return a.count == b.count && zip(a, b).allSatisfy(sameKeys)
        }
        return true
    }
}
/// Reject duplicates at every depth and non-integer numeric tokens before JSONDecoder can discard them.
private struct JSONGuard {
    var bytes: [UInt8]
    var i = 0
    static func check(_ data: Data) throws {
        guard String(data: data, encoding: .utf8) != nil else { throw NoteFileError.invalid }
        var p = Self(bytes: Array(data)); try p.value(); p.space()
        guard p.i == p.bytes.count else { throw NoteFileError.invalid }
    }
    mutating func space() { while i < bytes.count && [9, 10, 13, 32].contains(bytes[i]) { i += 1 } }
    mutating func eat(_ byte: UInt8) -> Bool {
        space(); if i < bytes.count && bytes[i] == byte { i += 1; return true }; return false
    }
    mutating func string() throws -> String {
        space(); let start = i
        guard eat(34) else { throw NoteFileError.invalid }
        while i < bytes.count {
            let c = bytes[i]; i += 1
            if c == 92 { guard i < bytes.count else { throw NoteFileError.invalid }; i += 1 }
            else if c == 34 { return try JSONDecoder().decode(String.self, from: Data(bytes[start..<i])) }
        }
        throw NoteFileError.invalid
    }
    mutating func value() throws {
        space(); guard i < bytes.count else { throw NoteFileError.invalid }
        if eat(123) {
            var keys = Set<String>()
            if eat(125) { return }
            repeat {
                guard keys.insert(try string()).inserted, eat(58) else { throw NoteFileError.invalid }
                try value()
                if eat(125) { return }
            } while eat(44)
            throw NoteFileError.invalid
        }
        if eat(91) {
            if eat(93) { return }
            repeat { try value(); if eat(93) { return } } while eat(44)
            throw NoteFileError.invalid
        }
        if bytes[i] == 34 { _ = try string(); return }
        for literal in ["true", "false", "null"] {
            let token = Array(literal.utf8)
            if bytes[i...].starts(with: token) { i += token.count; return }
        }
        let start = i
        _ = eat(45)
        guard i < bytes.count, (48...57).contains(bytes[i]) else { throw NoteFileError.invalid }
        if bytes[i] == 48 { i += 1 }
        else { while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 } }
        guard Int64(String(decoding: bytes[start..<i], as: UTF8.self)) != nil else { throw NoteFileError.invalid }
    }
}
```

`apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift`:

```swift
import DeliaCore
import Foundation

public struct NoteListing: Sendable {
    public var notes: [ListedNote]
    public var unreadable: Int
}
public struct ListedNote: Sendable, Identifiable {
    public let header: NoteHeader
    public let audioKept: Bool
    public var id: String { header.id }
}
public struct ResumeCandidate: Sendable {
    public let id: String
    public let endMs: Int64
    public init(id: String, endMs: Int64) { self.id = id; self.endMs = endMs }
}
/// One serial owner of every note mutation. Recording and note consumers call these methods, never write note.json directly.
public actor NoteStore {
    public let root: URL
    private let limit: Int
    public init(dir: DataDir, headerLimit: Int) throws {
        root = dir.root.appending(path: "notes", directoryHint: .isDirectory); limit = headerLimit
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for folder in try folders() { removeStaleTemps(in: folder) }
    }
    private nonisolated func folders() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]).filter {
            let v = try $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return v.isDirectory == true && v.isSymbolicLink != true && NoteCodec.validID($0.lastPathComponent)
        }
    }
    public nonisolated func folder(_ id: String) throws -> URL {
        guard NoteCodec.validID(id) else { throw NoteFileError.invalid }
        let url = root.appending(path: id, directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: url.path), try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            throw NoteFileError.invalid
        }
        return url
    }
    public func create(startMs: Int64, title: String, startLocal: String) throws -> StoredNote {
        var number = startMs
        while true {
            let id = String(number), directory = try folder(String(number))
            if mkdir(directory.path, 0o700) == 0 {
                let note = StoredNote(header: NoteHeader(id: id, title: title, startMs: startMs, startLocal: startLocal))
                do { try save(note); return note }
                catch { try? FileManager.default.removeItem(at: directory); throw error }
            }
            guard errno == EEXIST, number < Int64.max else { throw POSIXError(.EIO) }
            number += 1
        }
    }
    public func save(_ note: StoredNote) throws {
        let bytes = try NoteCodec.encode(note, limit: limit)
        _ = try NoteCodec.decode(bytes)
        try writeAtomic(bytes, to: folder(note.header.id).appending(path: "note.json"))
    }
    public func update(_ id: String, _ change: @Sendable (inout StoredNote) throws -> Void) throws -> StoredNote {
        var note = try load(id); try change(&note); try save(note); return note
    }
    public func load(_ id: String) throws -> StoredNote {
        let url = try folder(id).appending(path: "note.json")
        let data = try Data(contentsOf: url) // I/O failures never rename a file.
        do {
            let note = try NoteCodec.decode(data)
            guard note.header.id == id else { throw NoteFileError.invalid }
            return note
        } catch NoteFileError.newer { throw NoteFileError.newer }
        catch {
            // If quarantine fails, preserve the original and report the error; never overwrite it with defaults.
            guard rename(url.path, url.path + ".bad") == 0 else { throw POSIXError(.EIO) }
            throw NoteFileError.invalid
        }
    }
    private func readHeader(_ folder: URL) throws -> NoteHeader {
        let file = try FileHandle(forReadingFrom: folder.appending(path: "note.json"))
        defer { try? file.close() }
        var bytes = Data()
        while bytes.count <= limit {
            guard let block = try file.read(upToCount: min(4096, limit + 1 - bytes.count)), !block.isEmpty else { throw NoteFileError.invalid }
            if let newline = block.firstIndex(of: 10) {
                bytes += block[..<newline]
                let h = try NoteCodec.header(bytes)
                guard h.id == folder.lastPathComponent else { throw NoteFileError.invalid }
                return h
            }
            bytes += block
        }
        throw NoteFileError.tooLarge
    }
    public func list() throws -> NoteListing {
        var entries: [ListedNote] = []; var unreadable = 0
        for folder in try folders() {
            do {
                let h = try readHeader(folder)
                entries.append(ListedNote(header: h, audioKept: try audioKept(h)))
            } catch { unreadable += 1 }
        }
        entries.sort {
            if $0.header.startMs != $1.header.startMs { return $0.header.startMs > $1.header.startMs }
            let a = $0.id, b = $1.id
            return a.count == b.count ? a > b : a.count > b.count
        }
        return NoteListing(notes: entries, unreadable: unreadable)
    }
    public func audioKept(_ h: NoteHeader) throws -> Bool {
        guard !h.recorded.isEmpty else { return false }
        let dir = try folder(h.id)
        return h.recorded.allSatisfy { source in
            let v = try? dir.appending(path: source.file).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            return v?.isRegularFile == true && v?.isSymbolicLink != true && (v?.fileSize ?? 0) >= 44
        }
    }
    /// Persist processing before returning the queue. No model, task or timer starts here.
    public func recover(length: @Sendable (URL) throws -> Int,
                        reconcile: @Sendable (URL, Int) throws -> Void) throws -> [ResumeCandidate] {
        var pending: [ResumeCandidate] = []
        for entry in try list().notes where entry.header.status == .recording || entry.header.status == .processing {
            var note = try load(entry.id)
            let dir = try folder(entry.id)
            // Participation is durable enrollment, never the set of files which happened to survive.
            guard try audioKept(note.header) else {
                note.header.status = .failed; note.body.error = NoteFailure(code: "audio-missing")
                try save(note); continue
            }
            do {
                let longest = try note.header.recorded.map { try length(dir.appending(path: $0.file)) }.max() ?? 0
                let target = note.header.stopSamples ?? longest
                note.header.stopSamples = target
                note.header.endMs = note.header.startMs + (Int64(target) * 1000 + Int64(sampleRate) - 1) / Int64(sampleRate)
                // Persist the exact boundary before reconciling; a second crash repeats the same work.
                try save(note)
                for source in note.header.recorded { try reconcile(dir.appending(path: source.file), target) }
                note.header.status = .processing; note.body.error = nil
                try save(note)
                pending.append(ResumeCandidate(id: entry.id, endMs: note.header.endMs!))
            } catch {
                note.header.status = .failed; note.body.error = NoteFailure(code: "audio-unreadable")
                try save(note)
            }
        }
        return pending
    }
    public func beginCapture(_ id: String, generation: String) throws -> StoredNote {
        try update(id) { $0.header.captureGeneration = generation; $0.header.captureSequence = 0 }
    }
    public func participate(_ id: String, generation: String, source: CaptureSource) throws {
        _ = try update(id) { note in
            guard note.header.captureGeneration == generation, note.header.endMs == nil,
                  note.header.status == .recording else { throw NoteFileError.invalid }
            if !note.header.recorded.contains(source) { note.header.recorded.append(source) }
        }
    }
    public func captureStatus(_ id: String, generation: String, sequence: Int,
                              sources: [SourceInfo]) throws -> StoredNote? {
        var note = try load(id)
        guard note.header.captureGeneration == generation, sequence > (note.header.captureSequence ?? 0),
              note.header.endMs == nil, note.header.status == .recording else { return nil }
        note.header.captureSequence = sequence; note.header.sources = sources
        try save(note); return note
    }
    public func removeUnstarted(_ id: String) throws {
        let note = try load(id)
        guard note.header.recorded.isEmpty && note.header.status == .recording else { throw NoteFileError.invalid }
        try FileManager.default.removeItem(at: folder(id))
    }
    public func saveReadyThenSweep(_ note: StoredNote, budget: Int64) throws -> [String] {
        guard note.header.status == .ready else { throw NoteFileError.invalid }
        try save(note)
        return try sweep(budget: budget)
    }
    public func sweep(budget: Int64) throws -> [String] {
        var changed: [String] = []
        var rows: [RetainedAudio] = []
        for entry in try list().notes where entry.header.status == .ready {
            let dir = try folder(entry.id)
            // Partial leftovers still occupy the budget even though audioKept is false.
            let bytes = CaptureSource.allCases.reduce(Int64(0)) { sum, s in
                sum + Int64((try? dir.appending(path: s.file).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            rows.append(RetainedAudio(id: entry.id, startMs: entry.header.startMs, status: .ready, bytes: bytes))
        }
        while let id = retentionOrder(rows, budget: budget).first {
            let dir = try folder(id)
            var left: Int64 = 0
            for source in CaptureSource.allCases {
                let url = dir.appending(path: source.file)
                do { try FileManager.default.removeItem(at: url) }
                catch CocoaError.fileNoSuchFile {}
                catch { left += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            }
            let index = rows.firstIndex { $0.id == id }!
            rows[index].bytes = left; rows[index].stuck = left > 0
            changed.append(id)
        }
        return changed
    }
}
```

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter 'macNote|recovery|newerFractional'
```

Expected: all note, recovery and newer-version regressions pass; invalid save does not remove audio, a corrupt body is quarantined only on load, and a missing system WAV makes audioKept false even with mic.wav present.


- [ ] **3. Put the format and storage contract in the current docs.**
In `docs/specs/note.md`, extend the scope line with `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaStore` and `shared/fixtures/mac-note/`. Replace “Mac has no note store or export implementation. The rules below describe Windows.” with “The Mac package provides the note codec and store described below; its app does not yet use them and has no export implementation. User-facing behaviour and the unqualified schema/rules below describe Windows.” Keep `## Schema` as the anchor; label its existing table Windows and append a `### Mac envelope` subsection after the existing schema explanation:

```markdown
On the Mac, note.json is a single JSON object with header and body. The header holds schemaVersion, id, title, startMs, optional endMs and exact stopSamples, startLocal, status, language, sources and recorded (the explicitly enrolled source kinds). Optional captureGeneration and captureSequence identify status updates. The body holds required myNotes (plain text, initially empty), optional error, speakers and lines. Shared field meanings and enum spellings in the Windows table apply except for the explicit Mac differences here. Mac nil values are omitted. Windows keeps its existing schema and has no compatibility requirement with this format.

Mac R1 uses compact JSON with sorted keys within header and body, unescaped non-ASCII and slashes, LF, and a final newline. The first line is {"header": followed by the complete encoded header and a comma; the second line is "body": followed by the body and the outer closing brace. Header size is bounded by recording.mac.headerLimitBytes. Mac R2 replays shared/fixtures/mac-note; Windows keeps shared/fixtures/note. Mac R3 rejects duplicate keys at every depth, unknown fields, non-integer numbers and the same invalid values listed above; myNotes is required. The envelope version is inspected before current-version integer/schema validation. A newer schema version with fractional fields or a different body is preserved and reported separately.

Mac R6: listing reads only the first line and reports unreadable headers; selecting a note validates its body. A malformed current-version full note is moved to note.json.bad, replacing an older .bad, only after it has been read successfully. An I/O failure, a newer version or a failed quarantine never permits a replacement with defaults. Listing itself never moves files. A body error can therefore be discovered on selection after its valid header appeared in the list.
```


In note's Rules, explicitly qualify the existing R1 canonical format and R2/R3 fixture paths as Windows; point to `#mac-envelope` for Mac R1–R3 and R6 rather than adding duplicate rule numbers. Add the Mac fixture/codec/test paths under Fixtures and Code while retaining the existing note/mac pending entry and Windows exports. Do not claim that a good header proves a valid body.

In `docs/architecture/storage.md`, extend the scope with NoteCodec.swift/NoteStore.swift. Under Data folder, replace the Mac “It holds setup-state.json” sentence with the setup-state and notes layouts, while retaining the following model-tool paragraph and its default/override paths. Under Writes, extend the Mac atomic-write paragraph to notes and per-note temp cleanup after the lease; retain the Windows retry details. Scope the current Save boundaries/retention paragraphs to Windows. Add:

```markdown
## Mac notes

DeliaStore owns notes through a serial NoteStore actor. Each notes/id folder contains note.json and the capture WAVs. A save validates the complete note, writes a same-directory temporary file, flushes and atomically renames it with writeAtomic. Only owned stale temp files are cleaned after the instance lease. The Mac envelope and quarantine rules are in [Note file](../specs/note.md).

list returns ListedNote headers and audioKept, never transcripts, speaker arrays or My notes. load reads one full note. update is an available mutation API that reads the latest note and atomically applies the supplied change under the store actor, preserving other fields. create persists the recording before returning its id. participate durably enrolls each prepared source before its IOProc starts. captureStatus accepts only the recording generation and a newer sequence while the note is still recording. recover(length:reconcile:) preserves participation, persists the exact target, reconciles every expected WAV, persists processing and returns ResumeCandidate(id:endMs:); missing audio is recorded as failed instead. The caller supplies both WAV functions, so storage has no audio-module dependency.

saveReadyThenSweep saves first and invokes retention only on success. sweep counts bytes of ready-note WAVs, including partial leftovers, deletes oldest first and continues when deletion fails. It returns affected ids for list invalidation. Recording, processing and failed audio is never budget-deleted. audioKept requires every recorded source, including a silent open source. A full-note parse error discovered during recovery is surfaced rather than silently losing that note.
```

In `docs/specs/recording.md#rules`, insert the two Mac paragraphs below immediately after R22 and R31 respectively, retaining each existing Windows rule and all its qualifications. These describe the implemented store APIs; app wiring is documented when it lands. Extend the introduction from WAV-reader-only package coverage to WAV reader plus note-store APIs, while retaining that the Mac app has no recording/transcription pipeline.

```markdown
  Mac: R22 preserves the explicitly enrolled source set. Missing expected audio is audio-missing, never a smaller complete recording. Recovery persists an exact target (the saved stopSamples, or the longest participating physical WAV after a crash before Stop), reconciles every expected WAV to it, and only then persists processing and returns the note id/end in a resume queue. Finding that queue does not itself start a decoder. A processing or failed note's audio is never swept.

  Mac: R31 exposes audioKept only when every recorded source has its WAV, including a source that opened but remained silent. Partial ready-note leftovers still count toward the retention budget. Save the ready note before deleting any audio. Report each affected id even when only one file was removed.
```

In `docs/architecture/overview.md#mac-modules`, extend the DeliaStore table row with NoteCodec.swift, NoteStore.swift, NoteTests.swift and actor ownership; there is no “Mac package paragraph” to replace. Its dependency graph remains DeliaStore → DeliaCore. Extend repository's DeliaKit row and add the mac-note fixture row with Windows pending. In recording's Code section add the store R5/R22/R25/R31 implementation/test paths and scope, preserving its existing WAV-reader and speech-module links. In the Mac doc add a **Note store module** section describing these package APIs; retain the statement that the app does not instantiate a note store or recorder until Task 6. Regenerate docs, then rerun `python3 tools/delia.py check` and `apps/mac/scripts/check-all.sh`; both exit 0 before the commit. Commit `Add the Mac note codec and recoverable note store`.

## Task 4 [Mac]: The bounded audio path, timeline and WAV writer

**Rules restated:** R13 keeps both sources on the continuous Record-to-Stop timeline, fills gaps and drops overlap outside tolerance; R14 requires a flushed header before the first sample and a reader to physical EOF; R17 keeps a warning after a partial write and recovers to a whole-sample boundary; R34 holds only the newest configured 30 s in memory. Conversion is off the callback thread, equal-weight mono first, one persistent converter per source generation, with buffered output anchored to the first input position and capped at its true duration.

**Files:** create `CaptureBuffers.swift`, `WavWriter.swift`, `SourceConverter.swift`, the timeline/ring regression tests in `CaptureTests.swift`, `Sources/DeliaAudioRT/DeliaAudioRT.c`, `Sources/DeliaAudioRT/include/DeliaAudioRT.h`, the C-only layout header and explicit module map, `Sources/DeliaAudioControl/DeliaAudioControl.c` and its public header, and `apps/mac/scripts/check-audio-rt.py`; add DeliaAudioRT and DeliaAudioControl as DeliaAudio dependencies and DeliaCore to DeliaAudioTests, plus recording/Mac/overview/dependencies/repository/configuration/build docs and index. Keep the committed `Wav.swift`, its negative-range regressions, and all speech/bench tests.

- [ ] **1. Add the failing tests.** Replace the existing DeliaAudioTests target entry with `.testTarget(name: "DeliaAudioTests", dependencies: ["DeliaAudio", "DeliaCore"]),`, preserving every other target. The test file at this point is exactly:

`apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/CaptureTests.swift`:

```swift
@testable import DeliaAudio
import CoreAudio
import DeliaCore
import Foundation
import Testing

private let checkout = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
func captureConfig() throws -> CaptureConfig {
    try JSONDecoder().decode(CaptureConfig.self, from: Data(contentsOf: checkout.appending(path: "shared/config/recording.json")))
}
func testFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); return dir
}
// spec: recording R13 R14 R17 R34
@Test func timelineCrashPartialWriteAndBoundedLiveTail() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let config = try captureConfig()
    let file = try TimelineFile(url: dir.appending(path: "mic.wav"), config: config)
    #expect(try Data(contentsOf: dir.appending(path: "mic.wav")).count == 44)
    try file.append(Array(repeating: 0.5, count: sampleRate), at: sampleRate)
    try file.append(Array(repeating: 0.25, count: sampleRate), at: 4 * sampleRate)
    try file.append(Array(repeating: 1, count: sampleRate), at: 0) // late overlapping packet is dropped
    #expect(try recordedSampleCount(dir.appending(path: "mic.wav")) == 5 * sampleRate)
    let before = try readWav(dir.appending(path: "mic.wav"))
    #expect(before.count == 5 * sampleRate)
    #expect(before[..<sampleRate].allSatisfy { $0 == 0 })
    #expect(before[(2 * sampleRate)..<(4 * sampleRate)].allSatisfy { $0 == 0 })
    try file.end(at: 4 * sampleRate + sampleRate / 2)
    #expect(try readWav(dir.appending(path: "mic.wav")).count == 4 * sampleRate + sampleRate / 2)
    var tail = LiveTail(capacity: 30 * sampleRate)
    tail.append(Array(repeating: 1, count: sampleRate)); tail.silence(120 * sampleRate)
    #expect(tail.snapshot().start == 91 * sampleRate)
    #expect(tail.snapshot().samples.count == 30 * sampleRate)
    #expect(tail.snapshot().samples.allSatisfy { $0 == 0 })
    var fail = true
    let broken = try WavWriter(dir.appending(path: "partial.wav")) { handle, bytes in
        if fail { try handle.write(contentsOf: bytes.prefix(3)); fail = false; throw POSIXError(.ENOSPC) }
        try handle.write(contentsOf: bytes)
    }
    #expect(throws: POSIXError.self) { try broken.append([0.5, 0.5, 0.5]) }
    #expect(try Data(contentsOf: dir.appending(path: "partial.wav")).count == 44)
    try broken.append([0.25]); try broken.end(at: 1)
    #expect(try readWav(dir.appending(path: "partial.wav")) == [0.25])
}
// spec: recording R13 R17
@Test func hostMappingUsesEachPacketsArrivalPair() {
    let clock = CaptureClock(origin: 1000)
    let stamp = PacketStamp(host: 500, hostValid: true, arrivalHost: 510,
        arrivalContinuous: 1010, frames: 10, formatNumber: 1)
    #expect(clock.position(stamp, maxLatencyMs: 1000) == 0)
    var afterSleep = stamp; afterSleep.arrivalContinuous += 24_000_000_000
    #expect(clock.position(afterSleep, maxLatencyMs: 1000) > 0)
    var invalid = afterSleep; invalid.hostValid = false
    #expect(clock.position(invalid, maxLatencyMs: 1000) == clock.position(invalid.arrivalContinuous))
}
// spec: recording R13 R16
@Test func converterRetainsTheFirstPositionAndCutsItsDrainTail() throws {
    let asbd = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 8,
        mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    let converter = try SourceConverter(asbd)
    let input = (0..<960).map { Float($0 % 2 == 0 ? 0.5 : -0.5) }
    var chunks: [(Int, [Float])] = []
    for n in 0..<100 {
        try input.withUnsafeBytes { bytes in
            chunks += try converter.feed(PacketStamp(frames: 480), raw: bytes.baseAddress!, stride: 3840, at: 1000 + n * 160)
        }
    }
    chunks += try converter.finish()
    #expect(chunks.first?.0 == 1000)
    #expect(chunks.flatMap(\.1).count == sampleRate)
    #expect(chunks.flatMap(\.1).allSatisfy { abs($0) < 1e-6 }, "explicit stereo cancellation")
    for pair in zip(chunks, chunks.dropFirst()) { #expect(pair.1.0 == pair.0.0 + pair.0.1.count) }
}
// spec: recording R17
@Test func ringPublishesMetadataAndRejectsOverflow() throws {
    let format = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
        mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    let ring = PacketRing(slots: 2, frames: 4, format: format, number: 7)
    ring.enable(true)
    var sample: Float = 0.5
    var time = AudioTimeStamp(); time.mHostTime = 123; time.mFlags = .hostTimeValid
    withUnsafeMutablePointer(to: &sample) { p in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 4, mData: p))
        ring.push(&list, &time); ring.push(&list, &time); ring.push(&list, &time)
    }
    #expect(ring.takeFlags() == 1)
    for _ in 0..<2 {
        let popped = ring.pop { stamp, raw, _ in
            #expect(stamp.host == 123 && stamp.hostValid && stamp.frames == 1 && stamp.formatNumber == 7)
            #expect(raw.load(as: Float.self) == 0.5)
        }
        #expect(popped)
    }
    #expect(!ring.pop { _, _, _ in Issue.record("empty ring") })
}







// spec: recording R13 R14
@Test func rollbackFailureBlocksAppendsAndFinalizationTruncatesPhysicalEOF() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    var failWrite = true, failRollback = true
    let url = dir.appending(path: "dirty.wav")
    let wav = try WavWriter(url, write: { file, data in
        if failWrite { failWrite = false; try file.write(contentsOf: data); throw POSIXError(.ENOSPC) }
        try file.write(contentsOf: data)
    }, truncate: { file, size in
        if failRollback { throw POSIXError(.EIO) }; try file.truncate(atOffset: size)
    })
    #expect(throws: POSIXError.self) { try wav.append([0.5, 0.5, 0.5]) }
    #expect(throws: POSIXError.self) { try wav.append([0.25]) }
    #expect(wav.count == 0)
    failRollback = false
    try wav.append([0.25]); try wav.end(at: 1)
    #expect(try readWav(url) == [0.25])
    #expect(try Data(contentsOf: url).count == 46)
}

// spec: recording R13
@Test func packetStraddlingRecordDropsItsPreOriginPrefix() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let timeline = try TimelineFile(url: dir.appending(path: "straddle.wav"), config: captureConfig())
    try timeline.append([0.25, 0.5, 0.75, 1], at: -2)
    #expect(try readWav(dir.appending(path: "straddle.wav")) == [0.75, Float(32767)/32768])
    let clock = CaptureClock(origin: mach_continuous_time() + 24_000_000)
    #expect(clock.position(mach_continuous_time()) < 0)
}

// spec: recording R34
@Test func confirmedSilenceAndFinalizationAdvanceTheBoundedLiveTimeline() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let config = try captureConfig()
    let timeline = try TimelineFile(url: dir.appending(path: "live.wav"), config: config)
    try timeline.append([0.5], at: 0)
    try timeline.advanceSilence(to: 31 * sampleRate)
    #expect(timeline.live.snapshot().start == sampleRate)
    #expect(timeline.live.snapshot().samples.count == 30 * sampleRate)
    #expect(timeline.live.snapshot().samples.allSatisfy { $0 == 0 })
    try timeline.end(at: 32 * sampleRate)
    #expect(timeline.live.snapshot().start == 2 * sampleRate)
    try timeline.end(at: 1)
    #expect(timeline.live.snapshot().start == 0 && timeline.live.snapshot().samples.count == 1)
    #expect(timeline.live.snapshot().samples == [0.5])
}

// spec: recording R15 R16 R17
@Test func sourceSpecificMappingsValidateChannelsAndBytes() throws {
    var format = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
        mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    #expect(try bufferMapping(source: .microphone, format: format, layout: [1, 2]) == [0])
    #expect(throws: CaptureRuleError.self) { try bufferMapping(source: .system, format: format, layout: [1, 2]) }
    format.mChannelsPerFrame = 2; format.mBytesPerFrame = 8; format.mBytesPerPacket = 8
    #expect(try bufferMapping(source: .system, format: format, layout: [1, 2]) == [1])
    format.mBytesPerFrame = 4
    #expect(throws: CaptureRuleError.self) { try bufferMapping(source: .system, format: format, layout: [1, 2]) }
}

// spec: recording R13 R14 R22
@Test func recoveryTrimsAndPadsTheRealPhysicalWav() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "recovered.wav"), wav = try WavWriter(dir.appending(path: "recovered.wav"))
    try wav.append(Array(repeating: 0.25, count: 10)); try wav.end(at: 10)
    try reconcileRecordedWav(url, samples: 4)
    #expect(try readWav(url) == Array(repeating: 0.25, count: 4))
    let partial = try FileHandle(forWritingTo: url)
    try partial.seekToEnd(); try partial.write(contentsOf: Data([1])); try partial.close()
    try reconcileRecordedWav(url, samples: 8)
    #expect(try readWav(url) == Array(repeating: 0.25, count: 4) + Array(repeating: 0, count: 4))
    #expect(try Data(contentsOf: url).count == 60)
}
```

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter 'timelineCrash|hostMapping|converterRetains|ringPublishes|rollbackFailure|packetStraddling|confirmedSilence|sourceSpecificMappings|recoveryTrimsAndPads'
```

Expected: build fails with missing `TimelineFile`, `PacketRing`, `SourceConverter` and `CaptureClock`.

- [ ] **2. Implement the C boundary and the three Swift files.**

Add `.target(name: "DeliaAudioRT", linkerSettings: [.linkedFramework("CoreAudio")]),` and `.target(name: "DeliaAudioControl", dependencies: ["DeliaAudioRT"]),` to DeliaKit's targets, and replace only the DeliaAudio entry with `.target(name: "DeliaAudio", dependencies: ["DeliaCore", "DeliaAudioRT", "DeliaAudioControl"]),`. Preserve all speech products, dependencies and pins. The real-time target compiles to its own C object files; allocation/destruction live only in DeliaAudioControl's separate objects and run on control threads. Do not merge these compilation units or use cross-target LTO. The explicit module map exposes the opaque public API to Swift, leaving the shared C layout out of the Swift module. IOProc and listener contexts are raw C data pointers, never Swift closures, objects or dynamically supplied function pointers.

`apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT/include/DeliaAudioRT.h`:

```c
#ifndef DELIA_AUDIO_RT_H
#define DELIA_AUDIO_RT_H
#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#pragma clang assume_nonnull begin
typedef struct DeliaRTRing DeliaRTRing;
typedef struct DeliaRTFlags DeliaRTFlags;
typedef struct {
    uint64_t host, arrivalHost, arrivalContinuous;
    uint32_t frames, formatNumber;
    bool hostValid;
} DeliaRTStamp;
void DeliaRTEnable(DeliaRTRing *ring, bool enabled);
DeliaRTFlags *DeliaRTRingFlags(DeliaRTRing *ring);
uint32_t DeliaRTTakeFlags(DeliaRTFlags *flags);
bool DeliaRTPeek(DeliaRTRing *ring, DeliaRTStamp *stamp, const void * _Nullable * _Nonnull data, size_t *stride);
void DeliaRTConsume(DeliaRTRing *ring);
OSStatus DeliaAudioRTIOProc(AudioObjectID device, const AudioTimeStamp * _Nonnull now,
    const AudioBufferList * _Nonnull input, const AudioTimeStamp * _Nonnull inputTime,
    AudioBufferList * _Nonnull output, const AudioTimeStamp * _Nonnull outputTime, void * _Nullable context);
OSStatus DeliaAudioRTChanged(AudioObjectID object, UInt32 count,
    const AudioObjectPropertyAddress * _Nonnull addresses, void * _Nullable context);
OSStatus DeliaAudioRTOverload(AudioObjectID object, UInt32 count,
    const AudioObjectPropertyAddress * _Nonnull addresses, void * _Nullable context);
OSStatus DeliaAudioRTAbnormal(AudioObjectID object, UInt32 count,
    const AudioObjectPropertyAddress * _Nonnull addresses, void * _Nullable context);
#pragma clang assume_nonnull end
#endif
```

`apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT/include/DeliaAudioRTLayout.h`:

```c
#ifndef DELIA_AUDIO_RT_LAYOUT_H
#define DELIA_AUDIO_RT_LAYOUT_H
#include "DeliaAudioRT.h"
#include <stdatomic.h>
// Shared only by the C real-time and control targets; excluded from the Swift module.
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2 && ATOMIC_INT_LOCK_FREE == 2 && ATOMIC_BOOL_LOCK_FREE == 2,
    "The audio path requires native lock-free atomics");
struct DeliaRTFlags { atomic_uint bits; };
struct DeliaRTRing {
    atomic_ullong head, tail;
    atomic_bool enabled;
    DeliaRTFlags flags;
    uint32_t slots, frames, buffers, bytesPerFrame, totalBuffers, formatNumber;
    size_t stride;
    uint32_t *indices, *channels;
    DeliaRTStamp *stamps;
    unsigned char *data;
};
#endif
```

`apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT/include/module.modulemap`:

```text
module DeliaAudioRT {
    header "DeliaAudioRT.h"
    export *
}
```

`apps/mac/Packages/DeliaKit/Sources/DeliaAudioControl/include/DeliaAudioControl.h`:

```c
#ifndef DELIA_AUDIO_CONTROL_H
#define DELIA_AUDIO_CONTROL_H
#include <DeliaAudioRT.h>
#pragma clang assume_nonnull begin
// Control/writer only. No allocation API below is called by an IOProc or listener.
DeliaRTRing * _Nullable DeliaRTCreate(uint32_t slots, uint32_t frames, uint32_t buffers,
    uint32_t bytesPerFrame, uint32_t totalBuffers, const uint32_t *indices,
    const uint32_t *channels, uint32_t formatNumber);
void DeliaRTDestroy(DeliaRTRing * _Nullable ring);
DeliaRTFlags * _Nullable DeliaRTCreateFlags(void);
void DeliaRTDestroyFlags(DeliaRTFlags *flags);
#pragma clang assume_nonnull end
#endif
```

`apps/mac/Packages/DeliaKit/Sources/DeliaAudioControl/DeliaAudioControl.c`:

```c
#include "DeliaAudioControl.h"
#include <DeliaAudioRTLayout.h>
#include <stdlib.h>
#include <string.h>
DeliaRTFlags *DeliaRTCreateFlags(void) {
    DeliaRTFlags *f = calloc(1, sizeof(*f));
    if (f) atomic_init(&f->bits, 0);
    return f;
}
void DeliaRTDestroyFlags(DeliaRTFlags *f) { free(f); }
DeliaRTRing *DeliaRTCreate(uint32_t slots, uint32_t frames, uint32_t buffers,
    uint32_t bytesPerFrame, uint32_t totalBuffers, const uint32_t *indices,
    const uint32_t *channels, uint32_t formatNumber) {
    if (slots < 2 || !frames || !buffers || !bytesPerFrame || !indices || !channels ||
        (uint64_t)frames * bytesPerFrame > SIZE_MAX / buffers / slots) return NULL;
    for (uint32_t b = 0; b < buffers; ++b) if (indices[b] >= totalBuffers || !channels[b]) return NULL;
    DeliaRTRing *r = calloc(1, sizeof(*r));
    if (!r) return NULL;
    r->slots = slots; r->frames = frames; r->buffers = buffers; r->bytesPerFrame = bytesPerFrame;
    r->totalBuffers = totalBuffers; r->formatNumber = formatNumber; r->stride = (size_t)frames * bytesPerFrame;
    atomic_init(&r->head, 0); atomic_init(&r->tail, 0); atomic_init(&r->enabled, false); atomic_init(&r->flags.bits, 0);
    r->indices = calloc(buffers, sizeof(uint32_t)); r->channels = calloc(buffers, sizeof(uint32_t));
    r->stamps = calloc(slots, sizeof(DeliaRTStamp)); r->data = calloc(slots, buffers * r->stride);
    if (!r->indices || !r->channels || !r->stamps || !r->data) { DeliaRTDestroy(r); return NULL; }
    memcpy(r->indices, indices, buffers * sizeof(uint32_t)); memcpy(r->channels, channels, buffers * sizeof(uint32_t));
    return r;
}
void DeliaRTDestroy(DeliaRTRing *r) {
    if (!r) return;
    free(r->indices); free(r->channels); free(r->stamps); free(r->data); free(r);
}
```

`apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT/DeliaAudioRT.c`:

```c
#include "DeliaAudioRTLayout.h"
#include <string.h>
#include <mach/mach_time.h>
DeliaRTFlags *DeliaRTRingFlags(DeliaRTRing *r) { return &r->flags; }
uint32_t DeliaRTTakeFlags(DeliaRTFlags *f) { return atomic_exchange_explicit(&f->bits, 0, memory_order_acq_rel); }
void DeliaRTEnable(DeliaRTRing *r, bool enabled) { atomic_store_explicit(&r->enabled, enabled, memory_order_release); }
// spec: recording R13 R17. Every path below is plain C with fixed owned storage.
OSStatus DeliaAudioRTIOProc(AudioObjectID device, const AudioTimeStamp *now,
    const AudioBufferList *input, const AudioTimeStamp *time,
    AudioBufferList *output, const AudioTimeStamp *outputTime, void *context) {
    DeliaRTRing *r = context;
    if (!r || !atomic_load_explicit(&r->enabled, memory_order_acquire)) return noErr;
    uint64_t continuous = mach_continuous_time(), host = mach_absolute_time();
    unsigned long long h = atomic_load_explicit(&r->head, memory_order_relaxed);
    if (h - atomic_load_explicit(&r->tail, memory_order_acquire) >= r->slots) {
        atomic_fetch_or_explicit(&r->flags.bits, 1, memory_order_relaxed); return noErr;
    }
    if (!input || !time || input->mNumberBuffers != r->totalBuffers) {
        atomic_fetch_or_explicit(&r->flags.bits, 2, memory_order_relaxed); return noErr;
    }
    uint32_t bytes = input->mBuffers[r->indices[0]].mDataByteSize;
    if (!bytes || bytes % r->bytesPerFrame) {
        atomic_fetch_or_explicit(&r->flags.bits, 2, memory_order_relaxed); return noErr;
    }
    if (bytes / r->bytesPerFrame > r->frames) {
        atomic_fetch_or_explicit(&r->flags.bits, 1, memory_order_relaxed); return noErr;
    }
    for (uint32_t b = 0; b < r->buffers; ++b) {
        const AudioBuffer *in = &input->mBuffers[r->indices[b]];
        if (!in->mData || in->mNumberChannels != r->channels[b] || in->mDataByteSize != bytes) {
            atomic_fetch_or_explicit(&r->flags.bits, 2, memory_order_relaxed); return noErr;
        }
    }
    size_t slot = h % r->slots;
    for (uint32_t b = 0; b < r->buffers; ++b)
        memcpy(r->data + (slot * r->buffers + b) * r->stride, input->mBuffers[r->indices[b]].mData, bytes);
    r->stamps[slot] = (DeliaRTStamp){time->mHostTime, host, continuous, bytes / r->bytesPerFrame,
        r->formatNumber, (time->mFlags & kAudioTimeStampHostTimeValid) != 0};
    atomic_store_explicit(&r->head, h + 1, memory_order_release);
    return noErr;
}
bool DeliaRTPeek(DeliaRTRing *r, DeliaRTStamp *stamp, const void **data, size_t *stride) {
    unsigned long long t = atomic_load_explicit(&r->tail, memory_order_relaxed);
    if (t == atomic_load_explicit(&r->head, memory_order_acquire)) return false;
    size_t slot = t % r->slots;
    *stamp = r->stamps[slot]; *data = r->data + slot * r->buffers * r->stride; *stride = r->stride;
    return true;
}
void DeliaRTConsume(DeliaRTRing *r) {
    unsigned long long t = atomic_load_explicit(&r->tail, memory_order_relaxed);
    atomic_store_explicit(&r->tail, t + 1, memory_order_release);
}
OSStatus DeliaAudioRTChanged(AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *addresses, void *context) {
    atomic_fetch_or_explicit(&((DeliaRTFlags *)context)->bits, 4, memory_order_relaxed); return noErr;
}
OSStatus DeliaAudioRTOverload(AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *addresses, void *context) {
    atomic_fetch_or_explicit(&((DeliaRTFlags *)context)->bits, 8, memory_order_relaxed); return noErr;
}
OSStatus DeliaAudioRTAbnormal(AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *addresses, void *context) {
    atomic_fetch_or_explicit(&((DeliaRTFlags *)context)->bits, 16, memory_order_relaxed); return noErr;
}
```

`apps/mac/scripts/check-audio-rt.py`:

```python
#!/usr/bin/env python3
"""Reject every unapproved undefined symbol in every real-time C target object."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

# Mach-O spelling, including the leading underscore. Atomics must remain lock-free/inlined.
# Mach clocks preserve the packet's absolute/continuous arrival pair; memcpy copies bounded bytes.
ALLOWED_UNDEFINED = {'_memcpy', '___memcpy_chk', '_mach_absolute_time', '_mach_continuous_time'}


def inspect(objects, directory):
    directory.mkdir(parents=True, exist_ok=True)
    if not objects:
        raise RuntimeError('no real-time target objects found')
    forbidden = set()
    for index, obj in enumerate(objects):
        shutil.copy2(obj, directory / f'{index}-{obj.name}')
        output = subprocess.check_output(['xcrun', 'nm', '-u', '-j', str(obj)], text=True)
        (directory / f'{index}-{obj.name}.undefined.txt').write_text(output)
        symbols = set(output.splitlines())
        bad = symbols - ALLOWED_UNDEFINED
        if bad:
            print('FAIL ' + str(obj) + ': ' + ', '.join(sorted(bad)))
            forbidden |= bad
        else:
            print('PASS undefined-symbol allowlist: ' + str(obj))
    return forbidden


def build(package, scratch, configuration):
    subprocess.run(['swift', 'build', '--package-path', str(package), '--build-system', 'native',
                    '--scratch-path', str(scratch), '-c', configuration, '--target', 'DeliaAudioRT'], check=True)
    # Inspect all objects in the target, including any later-added C helper, before linking or dead stripping.
    directories = {p.resolve() for p in scratch.glob('**/' + configuration + '/DeliaAudioRT.build')}
    if len(directories) != 1:
        raise RuntimeError('expected exactly one real-time target object directory: ' + repr(directories))
    objects = sorted(next(iter(directories)).rglob('*.o'))
    if not objects:
        raise RuntimeError('real-time target produced no objects')
    return objects


def negative_tests(repo, temporary, artifacts):
    target = repo / 'apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT'
    original = (target / 'DeliaAudioRT.c').read_text()
    marker = '    DeliaRTRing *r = context;'
    assert original.count(marker) == 1
    tail_marker = '    atomic_fetch_or_explicit(&((DeliaRTFlags *)context)->bits, 4, memory_order_relaxed); return noErr;'
    assert original.count(tail_marker) == 1
    variants = {
        'malloc': ('_malloc', '#include <stdlib.h>\n' + original.replace(marker,
            '    static void *volatile escaped; escaped = malloc(16);\n' + marker)),
        'tail-helper': ('_DeliaRTExternalHelper', original.replace(tail_marker,
            '    extern OSStatus DeliaRTExternalHelper(AudioObjectID, UInt32, const AudioObjectPropertyAddress *, void *);\n'
            '    __attribute__((musttail)) return DeliaRTExternalHelper(object, count, addresses, context);')),
        'swift-export': ('_DeliaRTSwiftProbe', original.replace(marker,
            '    extern void DeliaRTSwiftProbe(void); DeliaRTSwiftProbe();\n' + marker)),
    }
    for variant, (expected, source) in variants.items():
        package = temporary / variant
        shutil.copytree(target, package / 'Sources/DeliaAudioRT')
        (package / 'Sources/DeliaAudioRT/DeliaAudioRT.c').write_text(source)
        (package / 'Package.swift').write_text('''// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "RTNegative", platforms: [.macOS(.v26)],
    targets: [.target(name: "DeliaAudioRT", linkerSettings: [.linkedFramework("CoreAudio")])])
''')
        if variant == 'swift-export':
            helper = package / 'SwiftProbe.swift'
            helper.write_text('@_cdecl("DeliaRTSwiftProbe") public func swiftProbe() {}\n')
            obj = package / 'SwiftProbe.o'
            subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-emit-object', str(helper), '-o', str(obj)], check=True)
            symbols = subprocess.check_output(['xcrun', 'nm', '-g', str(obj)], text=True)
            (artifacts / 'swift-helper-symbols.txt').write_text(symbols)
            shutil.copy2(obj, artifacts / 'SwiftProbe.o')
            if ' T _DeliaRTSwiftProbe' not in symbols:
                raise RuntimeError('missing actual Swift C export')
        for configuration in ('debug', 'release'):
            objects = build(package, package / '.build', configuration)
            directory = artifacts / variant / configuration
            command = [sys.executable, __file__, '--artifacts', str(directory)]
            for obj in objects:
                command += ['--object', str(obj)]
            checked = subprocess.run(command, text=True, capture_output=True)
            (directory / 'check.txt').write_text(checked.stdout + checked.stderr)
            if checked.returncode == 0 or expected not in checked.stdout:
                raise RuntimeError(f'{variant}/{configuration}: checker did not reject {expected}')
            # Save assembly as evidence of musttail code generation, never parse it for acceptance.
            if variant == 'tail-helper':
                for index, obj in enumerate(objects):
                    assembly = subprocess.check_output(['xcrun', 'otool', '-tvV', str(obj)], text=True)
                    (directory / f'{index}-tail.asm').write_text(assembly)
                    relocations = subprocess.check_output(['xcrun', 'otool', '-rv', str(obj)], text=True)
                    (directory / f'{index}-tail-relocations.txt').write_text(relocations)
            print(f'PASS negative {variant}/{configuration}: checker exit {checked.returncode}, rejected {expected}')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--artifacts', type=Path)
    parser.add_argument('--self-test', action='store_true')
    parser.add_argument('--object', type=Path, action='append')
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[3]
    artifacts = args.artifacts or repo / '_prive/capture/rt'
    artifacts.mkdir(parents=True, exist_ok=True)
    if args.object:
        if inspect(args.object, artifacts):
            raise RuntimeError('unapproved undefined symbols')
        return
    with tempfile.TemporaryDirectory(prefix='delia-rt-') as temporary:
        temporary = Path(temporary)
        for configuration in ('debug', 'release'):
            objects = build(repo / 'apps/mac/Packages/DeliaKit', temporary / 'real', configuration)
            if inspect(objects, artifacts / configuration):
                raise RuntimeError(configuration + ': unapproved undefined symbols')
        if args.self_test:
            negative_tests(repo, temporary, artifacts)


if __name__ == '__main__':
    main()
```

Immediately after the package tests in `apps/mac/scripts/check-all.sh`, add:

```bash
python3 apps/mac/scripts/check-audio-rt.py --self-test
```

Expected: every object of the real target prints `PASS undefined-symbol allowlist` in both Debug and Release. The exact Mach-O allowlist is `_memcpy`, `___memcpy_chk`, `_mach_absolute_time` and `_mach_continuous_time`: bounded byte copying (including Clang's fortified form) and the required arrival clock pair. C11 atomics are asserted lock-free and compile inline on Apple Silicon; no atomic runtime, allocation, lock, Swift/Objective-C or stack-failure symbol is implicitly allowed. A new compiler-emitted symbol fails closed until explicitly reviewed.

Inspect before linking or dead stripping, with `nm -u -j`, and fail on any undefined symbol outside that allowlist in any target object, including a newly added helper object. Direct calls and tail calls to external functions have undefined symbols regardless of branch spelling or address; `malloc`, `swift_retain` and Swift C exports cannot escape this check. The real-time target never calls the separate allocation target. The check does not parse branch instructions.

`--self-test` is mandatory in check-all: clone the actual real-time sources into separate temporary SwiftPM packages and build each bad variant in Debug and Release. The malloc call escapes through volatile storage so it is not optimized away; `musttail` forces the external-helper tail call; the Swift case also compiles a real `@_cdecl` export. Each runs the same checker as a subprocess and must exit nonzero for its expected symbol. Preserve the six failing checker logs, all objects and `nm` output, plus tail assembly and Swift export symbols under the artifacts directory. Compile/tool errors do not count as a negative pass.

`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/CaptureBuffers.swift`:

```swift
import CoreAudio
import DeliaCore
import Foundation
import DeliaAudioRT
import DeliaAudioControl
import Darwin

struct PacketStamp: Sendable {
    var host: UInt64 = 0
    var hostValid = false
    var arrivalHost: UInt64 = 0
    var arrivalContinuous: UInt64 = 0
    var frames = 0
    var formatNumber = 0
}
/// Control/writer wrapper only. The registered IOProc receives `raw`, never a Swift object.
final class PacketRing: @unchecked Sendable {
    let raw: OpaquePointer
    init(slots: Int, frames: Int, format: AudioStreamBasicDescription, number: Int,
         mapping: [UInt32]? = nil, totalBuffers: Int? = nil) {
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let count = planar ? Int(format.mChannelsPerFrame) : 1
        let indices = mapping ?? Array(0..<UInt32(count))
        let channels = Array(repeating: planar ? UInt32(1) : format.mChannelsPerFrame, count: count)
        precondition(indices.count == count)
        raw = DeliaRTCreate(UInt32(slots), UInt32(frames), UInt32(count), format.mBytesPerFrame,
            UInt32(totalBuffers ?? count), indices, channels, UInt32(number))!
    }
    deinit { DeliaRTDestroy(raw) }
    func enable(_ enabled: Bool) { DeliaRTEnable(raw, enabled) }
    func takeFlags() -> UInt32 { DeliaRTTakeFlags(DeliaRTRingFlags(raw)) }
    // Tests exercise the very same C producer that HAL registers; never register this Swift helper.
    func push(_ input: UnsafePointer<AudioBufferList>, _ time: UnsafePointer<AudioTimeStamp>) {
        var output = AudioBufferList()
        _ = DeliaAudioRTIOProc(0, time, input, time, &output, time, UnsafeMutableRawPointer(raw))
    }
    func pop(_ body: (PacketStamp, UnsafeRawPointer, Int) throws -> Void) rethrows -> Bool {
        var stamp = DeliaRTStamp(), data: UnsafeRawPointer?, stride = 0
        guard DeliaRTPeek(raw, &stamp, &data, &stride) else { return false }
        defer { DeliaRTConsume(raw) }
        try body(PacketStamp(host: stamp.host, hostValid: stamp.hostValid,
            arrivalHost: stamp.arrivalHost, arrivalContinuous: stamp.arrivalContinuous,
            frames: Int(stamp.frames), formatNumber: Int(stamp.formatNumber)), data!, stride)
        return true
    }
}
/// Input stream channel range for mic; only the aggregate tap uses the final buffers.
func bufferMapping(source: CaptureSource, format: AudioStreamBasicDescription,
                   layout: [UInt32], firstChannel: Int = 1) throws -> [UInt32] {
    let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
    let count = planar ? Int(format.mChannelsPerFrame) : 1
    let channels = planar ? UInt32(1) : format.mChannelsPerFrame
    var first = layout.count - count
    if source == .microphone {
        var channel = 1; first = -1
        for (i, n) in layout.enumerated() {
            if channel == firstChannel { first = i; break }; channel += Int(n)
        }
    }
    guard first >= 0, first + count <= layout.count,
          layout[first..<first + count].allSatisfy({ $0 == channels }),
          format.mBitsPerChannel % 8 == 0,
          format.mBytesPerFrame == channels * (format.mBitsPerChannel / 8),
          format.mFramesPerPacket == 1, format.mBytesPerPacket == format.mBytesPerFrame
    else { throw CaptureRuleError.invalid }
    return (first..<first + count).map(UInt32.init)
}
public struct CaptureClock: Sendable {
    public let origin: UInt64
    let nanosPerTick: Double
    public init(origin: UInt64 = mach_continuous_time()) {
        self.origin = origin
        var info = mach_timebase_info_data_t(); mach_timebase_info(&info)
        nanosPerTick = Double(info.numer) / Double(info.denom)
    }
    public func position(_ continuous: UInt64) -> Int {
        let ticks = continuous >= origin ? Double(continuous - origin) : -Double(origin - continuous)
        return Int((ticks * nanosPerTick * Double(sampleRate) / 1e9).rounded(.down))
    }
    func position(_ stamp: PacketStamp, maxLatencyMs: Int) -> Int {
        // Per-packet pairing avoids applying a post-wake offset to packets queued before sleep.
        guard stamp.hostValid, stamp.host <= stamp.arrivalHost else { return position(stamp.arrivalContinuous) }
        let delta = stamp.arrivalHost - stamp.host
        guard Double(delta) * nanosPerTick <= Double(maxLatencyMs) * 1e6,
              delta <= stamp.arrivalContinuous else { return position(stamp.arrivalContinuous) }
        return position(stamp.arrivalContinuous - delta)
    }
}
/// Only the writer mutates it; snapshots are requested through Writer's control mailbox.
struct LiveTail {
    var samples: [Float]
    var end = 0
    init(capacity: Int) { samples = Array(repeating: 0, count: capacity) }
    mutating func append(_ input: [Float]) {
        for sample in input { samples[end % samples.count] = sample; end += 1 }
    }
    mutating func silence(_ count: Int) {
        if count >= samples.count { samples = Array(repeating: 0, count: samples.count); end += count }
        else { for _ in 0..<count { samples[end % samples.count] = 0; end += 1 } }
    }
    func snapshot() -> LiveSlice {
        let start = max(0, end - samples.count)
        return LiveSlice(start: start, samples: (start..<end).map { samples[$0 % samples.count] })
    }
}
public struct LiveSlice: Sendable { public let start: Int; public let samples: [Float] }
```

`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/WavWriter.swift`:

```swift
import DeliaCore
import Foundation
import Darwin

/// A valid 44-byte PCM header is flushed before the constructor returns. All I/O is on the writer thread.
final class WavWriter {
    private let file: FileHandle
    private(set) var count = 0
    private let truncateBytes: (FileHandle, UInt64) throws -> Void
    private var dirtyBoundary: UInt64?
    private let writeBytes: (FileHandle, Data) throws -> Void
    init(_ url: URL, write: @escaping (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) },
         truncate: @escaping (FileHandle, UInt64) throws -> Void = { try $0.truncate(atOffset: $1) }) throws {
        let fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true); writeBytes = write; truncateBytes = truncate
        try file.write(contentsOf: Self.header(0)); try durable()
    }
    deinit { try? file.close() }
    static func header(_ count: Int) -> Data {
        var d = Data("RIFF".utf8)
        func u32(_ v: UInt32) { d += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func u16(_ v: UInt16) { d += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        u32(UInt32(36 + count * 2)); d += Data("WAVEfmt ".utf8); u32(16)
        u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d += Data("data".utf8); u32(UInt32(count * 2)); return d
    }
    private func rollback() throws {
        if let boundary = dirtyBoundary { try truncateBytes(file, boundary); dirtyBoundary = nil }
    }
    func append(_ samples: [Float]) throws {
        try rollback()
        guard count + samples.count <= (Int(UInt32.max) - 36) / 2 else { throw POSIXError(.EFBIG) }
        var d = Data(capacity: samples.count * 2)
        for s in samples {
            let value = s.isFinite ? min(1, max(-1, s)) : 0
            let v = Int16(max(-32768, min(32767, Int((value * 32768).rounded())))).littleEndian
            withUnsafeBytes(of: v) { d.append(contentsOf: $0) }
        }
        do { try file.seek(toOffset: UInt64(44 + count * 2)); try writeBytes(file, d); count += samples.count }
        catch {
            // Discard even a partially successful packet, back to the previous whole-sample boundary.
            dirtyBoundary = UInt64(44 + count * 2)
            try rollback(); throw error
        }
    }
    func end(at target: Int) throws {
        guard target >= 0 else { throw CaptureRuleError.invalid }
        try rollback()
        if count > target { try truncateBytes(file, UInt64(44 + target * 2)); count = target }
        while count < target { try append(Array(repeating: 0, count: min(sampleRate, target - count))) }
        try truncateBytes(file, UInt64(44 + target * 2))
        try file.seek(toOffset: 0); try file.write(contentsOf: Self.header(count)); try durable()
    }
    private func durable() throws {
        if fcntl(file.fileDescriptor, F_FULLFSYNC) != 0 {
            let code = errno
            if [ENOTSUP, EINVAL, ENOTTY].contains(code) { try file.synchronize() }
            else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
    }
}
final class TimelineFile {
    let wav: WavWriter
    let url: URL
    var live: LiveTail
    let tolerance: Int
    init(url: URL, config: CaptureConfig) throws {
        self.url = url
        wav = try WavWriter(url); live = LiveTail(capacity: Int(config.live.keepSeconds * Double(sampleRate)))
        tolerance = config.alignToleranceMs * sampleRate / 1000
    }
    func append(_ samples: [Float], at position: Int) throws {
        let action = alignedWrite(end: wav.count, at: position, count: samples.count, tolerance: tolerance)
        var silence = action.silence
        while silence > 0 {
            let n = min(sampleRate, silence)
            try wav.append(Array(repeating: 0, count: n)); live.silence(n); silence -= n
        }
        let kept = Array(samples.dropFirst(action.drop))
        try wav.append(kept); live.append(kept)
    }
    func advanceSilence(to target: Int) throws {
        while wav.count < target {
            let count = min(sampleRate, target - wav.count)
            try wav.append(Array(repeating: 0, count: count)); live.silence(count)
        }
    }
    func end(at target: Int) throws {
        try wav.end(at: target)
        if target >= live.end { live.silence(target - live.end) }
        else {
            // Stop can trim samples already handed to the writer; rebuild the bounded final tail from disk.
            let capacity = live.samples.count
            let start = max(0, target - capacity)
            live = LiveTail(capacity: capacity); live.end = start
            live.append(try readWav(url, offset: start, count: target - start))
        }
    }
}

/// Counts only this writer's PCM16 mono format, including an unclosed recording's physical samples.
// spec: recording R14 R22
public func recordedSampleCount(_ url: URL) throws -> Int {
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 44,
          let h = try file.read(upToCount: 44), h.count == 44 else { throw CocoaError(.fileReadCorruptFile) }
    func u16(_ i: Int) -> Int { Int(h[i]) | Int(h[i + 1]) << 8 }
    func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
    guard h[0..<4] == Data("RIFF".utf8), h[8..<16] == Data("WAVEfmt ".utf8),
          u32(16) == 16, u16(20) == 1, u16(22) == 1, u32(24) == sampleRate,
          u32(28) == sampleRate * 2, u16(32) == 2, u16(34) == 16,
          h[36..<40] == Data("data".utf8) else { throw CocoaError(.fileReadCorruptFile) }
    return Int((info.st_size - 44) / 2)
}

/// Launch recovery uses the same PCM16 format and physical-EOF rule as the recorder.
// spec: recording R13 R14 R22
public func reconcileRecordedWav(_ url: URL, samples: Int) throws {
    let existing = try recordedSampleCount(url)
    guard samples >= 0, samples <= (Int(UInt32.max) - 36) / 2 else { throw CaptureRuleError.invalid }
    let fd = Darwin.open(url.path, O_RDWR | O_NOFOLLOW)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? file.close() }
    try file.truncate(atOffset: UInt64(44 + min(existing, samples) * 2))
    try file.seekToEnd()
    var remaining = max(0, samples - existing)
    while remaining > 0 {
        let n = min(sampleRate, remaining); try file.write(contentsOf: Data(repeating: 0, count: n * 2)); remaining -= n
    }
    try file.truncate(atOffset: UInt64(44 + samples * 2))
    try file.seek(toOffset: 0); try file.write(contentsOf: WavWriter.header(samples))
    if fcntl(fd, F_FULLFSYNC) != 0 { try file.synchronize() }
}
```

`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/SourceConverter.swift`:

```swift
import Accelerate
import AVFoundation
import CoreAudio
import DeliaCore
import Foundation

/// Persistent per generation; explicit equal-weight mono mix precedes sample-rate conversion.
/// Converter output positions count from the first accepted input sample, including buffered output.
final class SourceConverter {
    let input: AVAudioFormat
    let mono: AVAudioFormat
    let output: AVAudioFormat
    let converter: AVAudioConverter
    private var origin: Int?
    private var inputFrames = 0
    private var outputFrames = 0
    init(_ asbd: AudioStreamBasicDescription) throws {
        var f = asbd
        guard let input = AVAudioFormat(streamDescription: &f), input.channelCount > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: input.sampleRate, channels: 1),
              let output = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1),
              let converter = AVAudioConverter(from: mono, to: output),
              [.pcmFormatFloat32, .pcmFormatFloat64, .pcmFormatInt16, .pcmFormatInt32].contains(input.commonFormat)
        else { throw CaptureRuleError.invalid }
        self.input = input; self.mono = mono; self.output = output; self.converter = converter
        converter.primeMethod = .none
    }
    var expectedPosition: Int? { origin.map { $0 + Int((Double(inputFrames) * Double(sampleRate) / input.sampleRate).rounded()) } }
    func feed(_ stamp: PacketStamp, raw: UnsafeRawPointer, stride: Int, at position: Int) throws -> [(Int, [Float])] {
        if origin == nil { origin = position }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(stamp.frames)) else { throw CaptureRuleError.invalid }
        buffer.frameLength = AVAudioFrameCount(stamp.frames)
        let channels = Int(input.channelCount)
        let bytes = Int(input.streamDescription.pointee.mBitsPerChannel) / 8
        let planar = !input.isInterleaved
        for frame in 0..<stamp.frames {
            var sum: Float = 0
            for channel in 0..<channels {
                let p = raw.advanced(by: planar ? channel * stride + frame * bytes : (frame * channels + channel) * bytes)
                switch input.commonFormat {
                case .pcmFormatFloat32: sum += p.loadUnaligned(as: Float.self)
                case .pcmFormatFloat64: sum += Float(p.loadUnaligned(as: Double.self))
                case .pcmFormatInt16: sum += Float(p.loadUnaligned(as: Int16.self)) / 32768
                case .pcmFormatInt32: sum += Float(Double(p.loadUnaligned(as: Int32.self)) / 2147483648)
                default: throw CaptureRuleError.invalid
                }
            }
            let value = sum / Float(channels)
            buffer.floatChannelData![0][frame] = value.isFinite ? value : 0
        }
        inputFrames += stamp.frames
        return try convert(buffer, final: false)
    }
    func finish() throws -> [(Int, [Float])] { try convert(nil, final: true) }
    func reset() { converter.reset(); origin = nil; inputFrames = 0; outputFrames = 0 }
    private func convert(_ buffer: AVAudioPCMBuffer?, final: Bool) throws -> [(Int, [Float])] {
        guard let origin else { return [] }
        let allowed = Int((Double(inputFrames) * Double(sampleRate) / input.sampleRate).rounded())
        var fed = false; var result: [(Int, [Float])] = []
        while true {
            let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(sampleRate))!
            var error: NSError?
            let state = converter.convert(to: out, error: &error) { _, status in
                if let buffer, !fed { fed = true; status.pointee = .haveData; return buffer }
                status.pointee = final ? .endOfStream : .noDataNow; return nil
            }
            if let error { throw error }
            guard state != .error else { throw CaptureRuleError.invalid }
            let n = min(Int(out.frameLength), max(0, allowed - outputFrames))
            if n > 0 {
                result.append((origin + outputFrames, Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: n))))
                outputFrames += n
            }
            if state == .endOfStream || state == .inputRanDry || out.frameLength == 0 { break }
        }
        return result
    }
}
func levels(_ samples: [Float]) -> (rms: Float, peak: Float) {
    guard !samples.isEmpty else { return (0, 0) }
    var rms: Float = 0, peak: Float = 0
    vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
    vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
    return (rms, peak)
}
```

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter 'timelineCrash|hostMapping|converterRetains|ringPublishes|rollbackFailure|packetStraddling|confirmedSilence|sourceSpecificMappings|recoveryTrimsAndPads'
```

Expected: all timeline, mapping, ring and converter tests pass. The converter test asserts exactly 16,000 samples and contiguous positions, including drain. The partial-write test deliberately writes three bytes then fails, and verifies rollback to the original 44-byte header.


- [ ] **3. Document and commit.** In recording's introduction and Code section extend the existing reader/store package coverage with bounded buffers/conversion/writer APIs and their tests, retaining the existing Wav.swift limitations and the absence of app capture at this stage. In overview's Mac modules table extend DeliaAudio and add separate backticked `DeliaAudioRT` and `DeliaAudioControl` rows **in this commit**; name their headers, C-only layout and module map, the three Swift files, check-audio-rt.py and CaptureTests.swift. The docs check discovers every Sources target; mentioning these only in platforms/mac.md does not satisfy it. State that DeliaAudio depends on DeliaCore, DeliaAudioRT and DeliaAudioControl, and that the two C targets separate real-time operations from control-thread allocation. In `docs/platforms/mac.md`, add a `## Audio capture module` section:

```markdown
The audio path uses preallocated per-generation C11-atomic SPSC rings in DeliaAudioRT. The target provides a plain C IOProc and property callbacks; registration is not wired yet. Swift runs only on the control/writer side, and DeliaAudioControl creates/destroys the preallocated storage. check-audio-rt.py checks every dedicated real-time C object with nm -u -j in Debug and Release against an explicit copy/clock allowlist and proves rejection of malloc, external tail calls and Swift-export calls. Release/acquire publication transfers samples and their host/arrival timestamps to one writer. The writer explicitly averages channels, converts through a persistent AVAudioConverter, fills gaps, drops overlap and owns a 16 kHz mono PCM16 writer. The WAV header is flushed at creation, so an empty crash recording is readable; finalization flushes the header and exact requested length. The live tail holds at most recording.live.keepSeconds and never limits the saved WAV. Converter drain output is capped to the accepted input duration; it is not allowed to extend the note.
```

In dependencies, document these current buffer/WAV consumers as using only the installed Apple SDK frameworks (the repository does not pin the SDK separately), with no new third-party dependency. Document the implemented ring bounds, writer buffer settings and timeline APIs here; HAL device registration, recording lifecycle and app Stop behaviour are documented with their later implementations.

In overview's Dependency graph add `Mac DeliaAudioRT | None` and `Mac DeliaAudioControl | DeliaAudioRT`, and update DeliaAudio's edge; preserve DeliaSpeech, DeliaSpeechBench and their test-only edges. Extend the I/O paragraph from WAV reading to writing. In repository's DeliaKit/scripts rows add the C targets and checker. In configuration name the current buffer/writer consumers of recording.json. In dependencies add the Apple SDK frameworks/C11 tooling as system dependencies, with no new package/pin or third-party notice. In `docs/operations/build.md#mac` insert `python3 apps/mac/scripts/check-audio-rt.py --self-test` after the two package-test commands; describe Debug/Release objects and the six rejected self-test variants. The package tests stay mandatory.

Regenerate the docs index, run the audio tests, then `python3 tools/delia.py check` and `apps/mac/scripts/check-all.sh`; both exit 0 before the commit. Commit `Write aligned Mac WAVs through bounded capture buffers`.

## Task 5 [Mac]: HAL devices, one writer, recovery, Pause and Resume

**Rules restated:** default input via HAL; default output UID-bound tap excluding Delia, unmuted; private aggregate with the output main subdevice as clock, tap drift compensation on, tapautostart off, and the tap's buffers last. Rebuild on output/format changes. Only the writer converts, writes, measures with Accelerate and updates live audio. Default-device, alive, abnormal-stop, sample-rate, stream-format and overload listeners exist only while recording. Source recovery is independent; one in-flight attempt and one retry, late results disposed after Stop. Pause closes devices and parks the writer; wake respects explicit pause. Recording holds a userInitiated activity until Stop, including its logical paused interval. No speech engine or network is involved.

**Files:** create `HALDevice.swift`, `CaptureWriter.swift`, `CaptureSession.swift`; append the lifecycle, listener and successful-open interleaving tests below to CaptureTests.swift; add the R36 annotations to the timeline fixture and CaptureRuleTests in Step 3; update recording/Mac/overview/repository/configuration and hardware docs/index. No additional third-party dependency; HALDevice registers the C target from Task 4.

- [ ] **1. Append the failing lifecycle tests.**

`apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/CaptureTests.swift`:

```swift
// spec: recording R16 R25 R36
@Test func aTimedOutOpenNeverStartsAnotherWorkerAndStopCancelsRecovery() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let data = try Data(contentsOf: checkout.appending(path: "shared/config/recording.json"))
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json["deviceAnswerMs"] = 10; json["reopenAfterMs"] = 10
    let config = try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
    let attempts = CounterForTest()
    let clock = CaptureClock()
    let session = try CaptureSession(folder: dir, clock: clock, config: config, name: "test") { _ in }
    await session.useOpening { _, _, _, _ in
        attempts.increment()
        Thread.sleep(forTimeInterval: 0.15)
        throw CaptureRuleError.invalid
    }
    #expect(await !session.start())
    #expect(attempts.value == 2)
    try await Task.sleep(for: .milliseconds(30))
    #expect(attempts.value == 2, "no repeated worker while the OS call is still blocked")
    await session.pause()
    await session.resume()
    let click = mach_continuous_time()
    let result = try await session.stop(at: click)
    try await Task.sleep(for: .milliseconds(200))
    #expect(attempts.value == 2, "late completions after Stop do not restart devices")
    #expect(result.samples == clock.position(click))
    for source in CaptureSource.allCases { #expect(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
}
final class CounterForTest: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { lock.withLock { stored } }
    func increment() { lock.withLock { stored += 1 } }
}


// spec: recording R16 R17
@Test func listenersFollowTheCaptureDeviceAndRegistrationRevalidates() {
    let watches = captureWatches(source: .system, device: 77, tap: 88, stream: 0)
    #expect(watches.filter { $0.selector == kAudioDeviceProcessorOverload || $0.selector == kAudioDevicePropertyIOStoppedAbnormally }.allSatisfy { $0.id == 77 })
    #expect(watches.contains { $0.id == 88 && $0.selector == kAudioTapPropertyFormat })
    #expect(throws: CaptureRuleError.self) { try validateBinding(false) }
}

final class CloseBarrier: @unchecked Sendable {
    private let condition = NSCondition()
    private var blocked = false
    private var released = false
    var entered: Bool { condition.withLock { blocked } }
    func block() {
        condition.lock(); blocked = true; condition.broadcast()
        while !released { condition.wait() }; condition.unlock()
    }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
}
func fastConfig() throws -> CaptureConfig {
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: checkout.appending(path: "shared/config/recording.json"))) as? [String: Any])
    json["deviceAnswerMs"] = 20; json["reopenAfterMs"] = 10; json["probeSeconds"] = 0.01
    return try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
}
func syntheticHandle(_ source: CaptureSource, closing: @escaping @Sendable () -> Void = {}) -> HALDevice {
    let format = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
        mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    return HALDevice(testSource: source, format: format, ring: PacketRing(slots: 4, frames: 16, format: format, number: 1), closing: closing)
}
func until(_ predicate: () async throws -> Bool) async throws {
    for _ in 0..<1000 {
        if try await predicate() { return }; try await Task.sleep(for: .milliseconds(2))
    }
    throw CaptureRuleError.invalid
}
// spec: recording R13 R16 R36
@Test func successfulOpenBlockedCloseSerializesPauseResumeAndStop() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let barrier = CloseBarrier(), attempts = CounterForTest(), clock = CaptureClock()
    let systemHandle = syntheticHandle(.system)
    let session = try CaptureSession(folder: dir, clock: clock, config: fastConfig(), name: "test") { _ in }
    await session.useOpening { source, _, _, _ in
        attempts.increment()
        if source == .system { return systemHandle }
        return syntheticHandle(source, closing: { barrier.block() })
    }
    try #require(await session.start())
    try #require(try await session.snapshot().allSatisfy(\.connected))
    let pause = Task { await session.pause() }
    try await until { barrier.entered }
    var sample: Float = 0.5, time = AudioTimeStamp()
    withUnsafeMutablePointer(to: &sample) { p in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 4, mData: p))
        systemHandle.ring.push(&list, &time)
    }
    let resume = Task { await session.resume() }
    try await until { await session.queuedTransitionsForTest() >= 1 }
    let click = mach_continuous_time()
    let stop = Task { try await session.stop(at: click) }
    try await until { await session.queuedTransitionsForTest() >= 2 }
    try await Task.sleep(for: .milliseconds(30))
    barrier.release(); await pause.value; await resume.value
    let result = try await stop.value
    #expect(result.samples == clock.position(click))
    #expect(result.sources.first { $0.info.kind == .system }?.packets == 0, "both producers stop before the blocked microphone close")
    #expect(attempts.value == 2)
    for source in CaptureSource.allCases { #expect(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
    #expect(try await session.snapshot().allSatisfy { !$0.connected })
}
// spec: recording R16 R34 R36
@Test func successfulPauseResumeKeepsGenerationAndLiveSilence() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test") { _ in }
    await session.useOpening { source, _, _, _ in syntheticHandle(source) }
    try #require(await session.start())
    let first = try await session.snapshot()
    await session.pause()
    let before = try await session.live(.system)
    try await Task.sleep(for: .milliseconds(20))
    let during = try await session.live(.system)
    #expect(during.start + during.samples.count > before.start + before.samples.count)
    await session.resume()
    try await until { try await session.snapshot().allSatisfy(\.connected) }
    let second = try await session.snapshot()
    #expect(zip(first, second).allSatisfy { $0.generation < $1.generation })
    let result = try await session.stop(at: mach_continuous_time())
    let final = try await session.live(.system)
    #expect(final.start + final.samples.count == result.samples)
}
// spec: recording R16
@Test func staleHandleDetachCannotDetachItsReplacement() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let writer = try CaptureWriter(folder: dir, clock: CaptureClock(), config: captureConfig()); writer.start()
    let old = syntheticHandle(.microphone), replacement = syntheticHandle(.microphone)
    try await writer.attach(old, generation: 1); try await writer.detach(old)
    try await writer.attach(replacement, generation: 2); try await writer.detach(old)
    #expect(try await writer.snapshot(now: mach_continuous_time()).first { $0.info.kind == .microphone }?.generation == 2)
    #expect(try await writer.snapshot(now: mach_continuous_time()).first { $0.info.kind == .microphone }?.connected == true)
    _ = try await writer.finish(at: 0); writer.halt()
}
// spec: recording R15 R17
@Test func callbackRejectsWrongChannelsAndPartialSampleBytes() {
    let handle = syntheticHandle(.microphone); handle.ring.enable(true)
    var time = AudioTimeStamp(), sample: Float = 1
    withUnsafeMutablePointer(to: &sample) { p in
        var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4, mData: p))
        handle.ring.push(&input, &time); #expect(handle.ring.takeFlags() == 2)
        input.mBuffers.mNumberChannels = 1; input.mBuffers.mDataByteSize = 3
        handle.ring.push(&input, &time); #expect(handle.ring.takeFlags() == 2)
        input.mBuffers.mDataByteSize = 17 * 4
        handle.ring.push(&input, &time); #expect(handle.ring.takeFlags() == 1)
    }
    #expect(!handle.ring.pop { _, _, _ in Issue.record("invalid buffer published") })
}

// spec: recording R15 R16
@Test func defaultChangeDuringOpenRejectsTheOldBindingAndRetries() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let barrier = CloseBarrier(), attempts = CounterForTest(), closed = CounterForTest()
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test", permitted: [.system]) { _ in }
    await session.useOpening { source, _, _, _ in
        attempts.increment()
        if attempts.value == 1 { barrier.block() }
        return syntheticHandle(source, closing: { closed.increment() })
    }
    let opening = Task { await session.start() }
    try await until { barrier.entered }
    try await session.defaultChangedForTest()
    barrier.release()
    #expect(await !opening.value)
    try await until { try await session.snapshot().contains { $0.info.kind == .system && $0.connected } }
    #expect(attempts.value == 2 && closed.value == 1)
    _ = try await session.stop(at: mach_continuous_time())
}
```

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter 'aTimedOutOpen|successfulOpenBlockedClose|successfulPauseResume|staleHandleDetach|listenersFollow|callbackRejects|defaultChangeDuringOpen'
```

Expected: build fails with `cannot find 'CaptureSession' in scope`.

- [ ] **2. Implement devices, writer and lifecycle.**

`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/HALDevice.swift`:

```swift
import AVFoundation
import CoreAudio
import DeliaAudioRT
import DeliaAudioControl
import DeliaCore
import Foundation

struct HALFailure: Error { let status: OSStatus }
func halCheck(_ status: OSStatus) throws { if status != noErr { throw HALFailure(status: status) } }
func halRead<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, initial: T) throws -> T {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var value = initial, size = UInt32(MemoryLayout<T>.size)
    try withUnsafeMutablePointer(to: &value) { try halCheck(AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)) }
    return value
}
/// Control-side exclusion only; never called by an IOProc or property callback.
/// A slot is retained through opening, use and the end of close, including timed-out probes.
final class SourceOpenGate: @unchecked Sendable {
    static let shared = SourceOpenGate()
    private let lock = NSLock()
    private var slots: [CaptureSource: Bool] = [:] // true for a permission probe
    func isProbing(_ source: CaptureSource) -> Bool { lock.withLock { slots[source] == true } }
    final class Lease: Sendable {
        let gate: SourceOpenGate
        let source: CaptureSource
        fileprivate init(gate: SourceOpenGate, source: CaptureSource) { self.gate = gate; self.source = source }
        func open(_ opening: () throws -> HALDevice) throws -> HALDevice {
            let handle = try opening()
            // The handle retains the lease until close has finished; errors release it with the worker.
            handle.releaseOpenSlot = { withExtendedLifetime(self) {} }
            return handle
        }
        deinit { gate.release(source) }
    }
    func claim(_ source: CaptureSource, probe: Bool = false) -> Lease? {
        lock.withLock {
            guard slots[source] == nil else { return nil }
            slots[source] = probe
            return Lease(gate: self, source: source)
        }
    }
    private func release(_ source: CaptureSource) { lock.withLock { _ = slots.removeValue(forKey: source) } }
}
/// Owned by one open/close worker. Its ring is shared with the writer and the HAL, never moved or resized.
final class HALDevice: @unchecked Sendable {
    let source: CaptureSource
    let format: AudioStreamBasicDescription
    let name: String
    let ring: PacketRing
    private var device: AudioObjectID
    private var tap: AudioObjectID
    private let closeLock = NSLock()
    private let listeners = HALListeners()
    private var closeAction: (@Sendable () -> Void)?
    fileprivate var releaseOpenSlot: (@Sendable () -> Void)?
    private var closed = false
    private var startAllowed = true
    private var proc: AudioDeviceIOProcID?
    private init(source: CaptureSource, watched: AudioObjectID, format: AudioStreamBasicDescription,
                 name: String, ring: PacketRing, device: AudioObjectID, tap: AudioObjectID) {
        self.source = source; self.format = format
        self.name = name; self.ring = ring; self.device = device; self.tap = tap
    }
    convenience init(testSource: CaptureSource, format: AudioStreamBasicDescription, ring: PacketRing,
                     closing: @escaping @Sendable () -> Void = {}) {
        self.init(source: testSource, watched: 0, format: format, name: "synthetic", ring: ring, device: 0, tap: 0)
        closeAction = closing
    }
    func disable() { closeLock.withLock { startAllowed = false; ring.enable(false) } }
    func start() throws {
        try closeLock.withLock {
            guard startAllowed, !closed else { throw CaptureRuleError.invalid }; ring.enable(true)
        }
        if device != 0 { try halCheck(AudioDeviceStart(device, proc)) }
    }
    static func open(_ source: CaptureSource, config: CaptureConfig, number: Int, name: String) throws -> HALDevice {
        if source == .microphone && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            throw HALFailure(status: kAudioDevicePermissionsError)
        }
        let selector = source == .microphone ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        let current: AudioObjectID = try halRead(AudioObjectID(kAudioObjectSystemObject), selector, initial: UInt32(0))
        guard current != 0 else { throw HALFailure(status: kAudioHardwareBadDeviceError) }
        let deviceName: CFString = try halRead(current, kAudioObjectPropertyName, initial: "" as CFString)
        var tap: AudioObjectID = 0, device = current
        var desc: CATapDescription?
        do {
            let format: AudioStreamBasicDescription
            var stream: AudioStreamID = 0, firstChannel: UInt32 = 1
            if source == .system {
                let uid: CFString = try halRead(current, kAudioDevicePropertyDeviceUID, initial: "" as CFString)
                var pid = getpid(), own: AudioObjectID = 0, size = UInt32(MemoryLayout<AudioObjectID>.size)
                var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                try halCheck(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                    UInt32(MemoryLayout<pid_t>.size), &pid, &size, &own))
                guard own != 0 else { throw HALFailure(status: kAudioHardwareBadObjectError) }
                let description = CATapDescription(excludingProcesses: [own], deviceUID: uid as String, stream: 0)
                description.name = name; description.isPrivate = true; description.muteBehavior = .unmuted
                desc = description
                try halCheck(AudioHardwareCreateProcessTap(description, &tap))
                format = try halRead(tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
                let composition: [String: Any] = [
                    kAudioAggregateDeviceNameKey: name,
                    kAudioAggregateDeviceUIDKey: UUID().uuidString,
                    kAudioAggregateDeviceIsPrivateKey: true,
                    kAudioAggregateDeviceIsStackedKey: false,
                    kAudioAggregateDeviceMainSubDeviceKey: uid,
                    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
                    kAudioAggregateDeviceTapAutoStartKey: false,
                    kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                      kAudioSubTapDriftCompensationKey: true]]
                ]
                device = 0
                try halCheck(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device))
            } else {
                let streams: [AudioStreamID] = try halArray(current, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
                guard let first = streams.first else { throw CaptureRuleError.invalid }; stream = first
                format = try halRead(stream, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
                firstChannel = try halRead(stream, kAudioStreamPropertyStartingChannel, initial: UInt32(1))
            }
            guard format.mSampleRate > 0, format.mChannelsPerFrame > 0,
                  format.mChannelsPerFrame <= config.mac.ringChannels, format.mBytesPerFrame > 0,
                  format.mFormatID == kAudioFormatLinearPCM,
                  format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else { throw CaptureRuleError.invalid }
            _ = try SourceConverter(format) // validate before registering the callback
            let layout = try halLayout(device)
            let mapping = try bufferMapping(source: source, format: format, layout: layout, firstChannel: Int(firstChannel))
            let ring = PacketRing(slots: config.writerQueue, frames: config.mac.ringFrames, format: format, number: number,
                mapping: mapping, totalBuffers: layout.count)
            let handle = HALDevice(source: source, watched: current, format: format, name: deviceName as String,
                ring: ring, device: device, tap: tap)
            // Ownership has transferred: on a start failure the handle cleans itself up exactly once.
            device = 0; tap = 0
            // Device listeners are installed before the IOProc is registered or started. Their C callbacks only set flags.
            for watch in captureWatches(source: source, device: handle.device, tap: handle.tap, stream: stream) {
                try handle.listeners.add(watch.id, watch.selector, scope: watch.scope, kind: watch.kind,
                    flags: DeliaRTRingFlags(ring.raw))
            }
            try halCheck(AudioDeviceCreateIOProcID(handle.device, DeliaAudioRTIOProc, UnsafeMutableRawPointer(ring.raw), &handle.proc))
            // Close both the default-change and format-change races across registration.
            let latest: AudioObjectID = try halRead(AudioObjectID(kAudioObjectSystemObject), selector, initial: UInt32(0))
            let latestFormat: AudioStreamBasicDescription = try source == .system
                ? halRead(handle.tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
                : halRead(stream, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
            try validateBinding(current == latest && sameFormat(format, latestFormat) && layout == halLayout(handle.device))
            guard ring.takeFlags() == 0 else { throw CaptureRuleError.invalid }
            withExtendedLifetime(desc) {}
            return handle
        } catch {
            if source == .system && device != 0 && device != current { AudioHardwareDestroyAggregateDevice(device) }
            if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
            throw error
        }
    }
    func close() {
        closeLock.lock(); defer { closeLock.unlock() }
        guard !closed else { return }; closed = true
        ring.enable(false)
        listeners.remove()
        closeAction?()
        if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
        proc = nil
        if source == .system && device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        device = 0; tap = 0
        releaseOpenSlot?(); releaseOpenSlot = nil
    }
    deinit { close() }
}
struct HALWatch {
    let id: AudioObjectID
    let selector: AudioObjectPropertySelector
    var scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    var kind: Int = 0
}
func captureWatches(source: CaptureSource, device: AudioObjectID, tap: AudioObjectID, stream: AudioStreamID) -> [HALWatch] {
    var result = [HALWatch(id: device, selector: kAudioDevicePropertyDeviceIsAlive),
        HALWatch(id: device, selector: kAudioDevicePropertyIOStoppedAbnormally, kind: 2),
        HALWatch(id: device, selector: kAudioDeviceProcessorOverload, kind: 1),
        HALWatch(id: device, selector: kAudioDevicePropertyNominalSampleRate),
        HALWatch(id: device, selector: kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)]
    if source == .system { result.append(HALWatch(id: tap, selector: kAudioTapPropertyFormat)) }
    else { result.append(HALWatch(id: stream, selector: kAudioStreamPropertyVirtualFormat)) }
    return result
}
func validateBinding(_ unchanged: Bool) throws { if !unchanged { throw CaptureRuleError.invalid } }
func sameFormat(_ a: AudioStreamBasicDescription, _ b: AudioStreamBasicDescription) -> Bool {
    a.mSampleRate == b.mSampleRate && a.mFormatID == b.mFormatID && a.mFormatFlags == b.mFormatFlags &&
        a.mBytesPerPacket == b.mBytesPerPacket && a.mFramesPerPacket == b.mFramesPerPacket &&
        a.mBytesPerFrame == b.mBytesPerFrame && a.mChannelsPerFrame == b.mChannelsPerFrame && a.mBitsPerChannel == b.mBitsPerChannel
}
func halArray<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) throws -> [T] {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0; try halCheck(AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size))
    guard Int(size) % MemoryLayout<T>.stride == 0 else { throw CaptureRuleError.invalid }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: max(1, Int(size)), alignment: MemoryLayout<T>.alignment)
    defer { raw.deallocate() }; try halCheck(AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw))
    return Array(UnsafeBufferPointer(start: raw.assumingMemoryBound(to: T.self), count: Int(size) / MemoryLayout<T>.stride))
}
func halLayout(_ device: AudioObjectID) throws -> [UInt32] {
    var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
        mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0; try halCheck(AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size))
    guard size >= MemoryLayout<AudioBufferList>.size else { throw CaptureRuleError.invalid }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }; try halCheck(AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw))
    return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).map(\.mNumberChannels)
}
/// All property callbacks, including overload and abnormal-stop, are plain C and only set a flag.
final class HALListeners: @unchecked Sendable {
    let flags: OpaquePointer = DeliaRTCreateFlags()!
    private var entries: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerProc, OpaquePointer)] = []
    func add(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
             kind: Int = 0, flags supplied: OpaquePointer? = nil) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        let proc: AudioObjectPropertyListenerProc
        if kind == 1 { proc = DeliaAudioRTOverload }
        else if kind == 2 { proc = DeliaAudioRTAbnormal }
        else { proc = DeliaAudioRTChanged }
        let context = supplied ?? flags
        try halCheck(AudioObjectAddPropertyListener(id, &address, proc, UnsafeMutableRawPointer(context)))
        entries.append((id, address, proc, context))
    }
    func takeFlags() -> UInt32 { DeliaRTTakeFlags(flags) }
    func remove() {
        for (id, var address, proc, context) in entries {
            AudioObjectRemovePropertyListener(id, &address, proc, UnsafeMutableRawPointer(context))
        }
        entries.removeAll()
    }
    deinit { remove(); DeliaRTDestroyFlags(flags) }
}
```

`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/CaptureWriter.swift`:

```swift
import DeliaCore
import Foundation
import Darwin

public struct SourceSnapshot: Sendable {
    public var packets = 0
    public var generation = 0
    public var requiresReopen = false
    public var info: SourceInfo
    public var connected: Bool
    public var level: Float
}
private final class WriterState {
    struct Input { let handle: HALDevice; let converter: SourceConverter }
    let clock: CaptureClock
    let config: CaptureConfig
    var files: [CaptureSource: TimelineFile] = [:]
    var inputs: [CaptureSource: Input] = [:]
    var status = Dictionary(uniqueKeysWithValues: CaptureSource.allCases.map {
        ($0, SourceSnapshot(info: SourceInfo($0), connected: false, level: 0))
    })
    var lastPacket: [CaptureSource: UInt64] = [:]
    init(folder: URL, clock: CaptureClock, config: CaptureConfig) throws {
        self.clock = clock; self.config = config
        for source in CaptureSource.allCases { files[source] = try TimelineFile(url: folder.appending(path: source.file), config: config) }
    }
    func warn(_ source: CaptureSource, _ kind: CaptureWarning) { status[source]!.info.warn(kind, limit: config.maxWarningsPerSource) }
    func write(_ source: CaptureSource, _ chunks: [(Int, [Float])]) {
        for (at, samples) in chunks {
            do { try files[source]!.append(samples, at: at) }
            catch { warn(source, .writeFailed) }
            let measured = levels(samples)
            status[source]!.level = measured.rms
            status[source]!.info.peakPermille = max(status[source]!.info.peakPermille, Int(min(1, measured.peak) * 1000))
        }
    }
    func drain(_ source: CaptureSource) {
        guard let input = inputs[source] else { return }
        let flags = input.handle.ring.takeFlags()
        if flags & 1 != 0 { warn(source, .overrun) }
        if flags & 8 != 0 { warn(source, .interrupted) }
        if flags & (2 | 4 | 16) != 0 { warn(source, .disconnected); status[source]!.requiresReopen = true }
        do {
            while try input.handle.ring.pop({ stamp, raw, stride in
                let at = clock.position(stamp, maxLatencyMs: config.maxCaptureLatencyMs)
                if let expected = input.converter.expectedPosition,
                   abs(at - expected) > config.alignToleranceMs * sampleRate / 1000 {
                    write(source, try input.converter.finish()); input.converter.reset(); warn(source, .interrupted)
                }
                write(source, try input.converter.feed(stamp, raw: raw, stride: stride, at: at))
                status[source]!.packets += 1; status[source]!.info.received = true; lastPacket[source] = stamp.arrivalContinuous
            }) {}
        } catch { warn(source, .interrupted); input.converter.reset() }
    }
    func detach(_ source: CaptureSource, matching handle: HALDevice? = nil) {
        if let handle, inputs[source]?.handle !== handle { return }
        drain(source)
        if let input = inputs.removeValue(forKey: source) {
            do { write(source, try input.converter.finish()) }
            catch { warn(source, .interrupted) }
        }
        status[source]!.connected = false; status[source]!.level = 0
    }
}
/// Exactly one writer thread per recording; its condition is never touched by an IOProc.
/// Timed waits exist only while recording. Pause parks it indefinitely; Stop joins it by continuation.
final class CaptureWriter: @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [@Sendable (WriterState) -> Void] = []
    private var running = true
    private var paused = false
    private let state: WriterState
    private var thread: Thread?
    init(folder: URL, clock: CaptureClock, config: CaptureConfig) throws {
        state = try WriterState(folder: folder, clock: clock, config: config)
    }
    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "Delia audio writer"; thread.qualityOfService = .userInitiated
        self.thread = thread; thread.start()
    }
    private func run() {
        defer { thread = nil }
        while true {
            condition.lock()
            while jobs.isEmpty && running {
                if paused { condition.wait() }
                else { _ = condition.wait(until: Date(timeIntervalSinceNow: Double(state.config.mac.writerPollMs) / 1000)); break }
            }
            let work = jobs; jobs.removeAll(keepingCapacity: true); let more = running
            condition.unlock()
            for job in work { job(state) }
            if !more { return }
            for source in CaptureSource.allCases { state.drain(source) }
        }
    }
    private func submit<T: Sendable>(_ body: @escaping @Sendable (WriterState) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            condition.lock()
            guard running else { condition.unlock(); continuation.resume(throwing: CaptureRuleError.invalid); return }
            jobs.append { state in continuation.resume(with: Result { try body(state) }) }
            condition.signal(); condition.unlock()
        }
    }
    func attach(_ handle: HALDevice, generation: Int) async throws {
        try await submit { state in
            guard state.inputs[handle.source] == nil else { throw CaptureRuleError.invalid }
            try state.files[handle.source]!.advanceSilence(to: max(0, state.clock.position(mach_continuous_time())))
            state.status[handle.source]!.generation = generation
            state.status[handle.source]!.packets = 0
            state.status[handle.source]!.requiresReopen = false
            state.inputs[handle.source] = WriterState.Input(handle: handle, converter: try SourceConverter(handle.format))
            state.status[handle.source]!.connected = true
            if !state.status[handle.source]!.info.devices.contains(handle.name) { state.status[handle.source]!.info.devices.append(handle.name) }
        }
    }
    func detach(_ handle: HALDevice) async throws { try await submit { $0.detach(handle.source, matching: handle) } }
    func warn(_ source: CaptureSource, _ warning: CaptureWarning) async throws { try await submit { $0.warn(source, warning) } }
    func snapshot(now: UInt64) async throws -> [SourceSnapshot] {
        try await submit { state in
            CaptureSource.allCases.map { source in
                if state.inputs[source] == nil {
                    do { try state.files[source]!.advanceSilence(to: max(0, state.clock.position(now))) }
                    catch { state.warn(source, .writeFailed) }
                }
                var snapshot = state.status[source]!
                if let last = state.lastPacket[source], state.clock.position(now) - state.clock.position(last) <= state.config.monitorIntervalMs * sampleRate / 1000 {} else { snapshot.level = 0 }
                return snapshot
            }
        }
    }
    func live(_ source: CaptureSource, now: UInt64) async throws -> LiveSlice {
        try await submit { state in
            if state.inputs[source] == nil { try state.files[source]!.advanceSilence(to: max(0, state.clock.position(now))) }
            return state.files[source]!.live.snapshot()
        }
    }
    func tails() async throws -> [CaptureSource: LiveSlice] {
        try await submit { state in state.files.mapValues { $0.live.snapshot() } }
    }
    func park(_ parked: Bool) { condition.lock(); paused = parked; condition.signal(); condition.unlock() }
    func halt() { condition.lock(); running = false; condition.signal(); condition.unlock() }
    func finish(at position: Int) async throws -> [SourceSnapshot] {
        let result = try await submit { state in
            for source in CaptureSource.allCases {
                state.detach(source)
                do { try state.files[source]!.end(at: position) } catch { state.warn(source, .writeFailed) }
            }
            return CaptureSource.allCases.map { state.status[$0]! }
        }
        return result
    }
}
```

`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/CaptureSession.swift`:

```swift
import CoreAudio
import DeliaAudioRT
import DeliaCore
import Foundation
import Darwin

public struct CaptureSnapshot: Sendable {
    public let recordingID: String
    public let generation: String
    public let sequence: Int
    public let sources: [SourceSnapshot]
    public init(recordingID: String, generation: String, sequence: Int, sources: [SourceSnapshot]) {
        self.recordingID = recordingID; self.generation = generation; self.sequence = sequence; self.sources = sources
    }
}
public struct CaptureResult: Sendable {
    public let samples: Int
    public let sources: [SourceSnapshot]
}
public actor CaptureSession {
    public nonisolated let clock: CaptureClock
    private let config: CaptureConfig
    private let name: String
    private let recordingID: String
    private let generation: String
    private let writer: CaptureWriter
    private let changed: @Sendable (CaptureSnapshot) async -> Void
    private let participating: @Sendable (CaptureSource) async throws -> Void
    private enum Phase { case opening(Int), attached(Int, HALDevice), closing(Int, HALDevice) }
    private var prepared: [CaptureSource: HALDevice] = [:]
    private var phases: [CaptureSource: Phase] = [:]
    private var serial = 0
    private var sequence = 0
    private var epoch = 0
    private var retry: [CaptureSource: Task<Void, Never>] = [:]
    private var deadline: [CaptureSource: Task<Void, Never>] = [:]
    private var waiting: [CaptureSource: CheckedContinuation<Bool, Never>] = [:]
    private var expired = Set<CaptureSource>()
    private var opening: @Sendable (CaptureSource, CaptureConfig, Int, String) throws -> HALDevice = {
        try HALDevice.open($0, config: $1, number: $2, name: $3)
    }
    private var openGate = SourceOpenGate.shared
    private var closing: @Sendable (HALDevice) -> Void = { $0.close() }
    func useClosing(_ value: @escaping @Sendable (HALDevice) -> Void) { precondition(!started); closing = value }
    private var defaults: HALListeners?
    private var watchDefaults = true
    private var permitted: Set<CaptureSource>
    private var active = true
    private var paused = false
    private var suspended = false
    private var started = false
    private var monitor: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var stopped: CaptureResult?
    private var finalTails: [CaptureSource: LiveSlice] = [:]
    // An actor alone is reentrant at await. This FIFO gate serializes complete transitions, including cleanup.
    private var transitioning = false
    private var transitions: [CheckedContinuation<Void, Never>] = []
    func queuedTransitionsForTest() -> Int { transitions.count }
    private func enter() async {
        if !transitioning { transitioning = true; return }
        await withCheckedContinuation { transitions.append($0) }
    }
    private func leave() {
        if transitions.isEmpty { transitioning = false }
        else { transitions.removeFirst().resume() }
    }
    func useOpening(gate: SourceOpenGate = SourceOpenGate(),
                    _ opening: @escaping @Sendable (CaptureSource, CaptureConfig, Int, String) throws -> HALDevice) {
        precondition(!started); self.opening = opening; openGate = gate; watchDefaults = false
    }
    public init(folder: URL, clock: CaptureClock, config: CaptureConfig, name: String,
                recordingID: String = UUID().uuidString, generation: String = UUID().uuidString,
                permitted: Set<CaptureSource> = Set(CaptureSource.allCases),
                participating: @escaping @Sendable (CaptureSource) async throws -> Void = { _ in },
                changed: @escaping @Sendable (CaptureSnapshot) async -> Void) throws {
        try config.validate()
        self.clock = clock; self.config = config; self.name = name; self.changed = changed
        self.recordingID = recordingID; self.generation = generation; self.participating = participating
        self.permitted = permitted; writer = try CaptureWriter(folder: folder, clock: clock, config: config)
    }
    private func installDefaults() throws {
        guard defaults == nil else { return }
        let watch = HALListeners()
        if !watchDefaults { defaults = watch; return }
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            try watch.add(AudioObjectID(kAudioObjectSystemObject), selector)
        }
        defaults = watch // installed before either asynchronous open begins
    }
    func defaultChangedForTest() async throws {
        guard let defaults else { throw CaptureRuleError.invalid }
        var address = AudioObjectPropertyAddress()
        _ = DeliaAudioRTChanged(0, 1, &address, UnsafeMutableRawPointer(defaults.flags))
        await publish()
    }
    public func start() async -> Bool {
        await enter()
        guard active, !started else { leave(); return false }
        started = true; writer.start()
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: config.mac.activityReason)
        do { try installDefaults() } catch { leave(); return false }
        beginMonitor(); leave()
        async let mic = open(.microphone)
        async let system = open(.system)
        let result = await (mic, system)
        return result.0 || result.1
    }
    private func beginMonitor() {
        monitor?.cancel()
        let interval = config.monitorIntervalMs
        monitor = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(interval)) } catch { return }
                await self.publish()
            }
        }
    }
    private func open(_ source: CaptureSource) async -> Bool {
        await enter()
        guard active, !suspended, permitted.contains(source), phases[source] == nil else { leave(); return false }
        guard let lease = openGate.claim(source) else { schedule(source); leave(); return false }
        serial += 1
        let number = serial, current = epoch, config = config, name = name, opening = opening
        phases[source] = .opening(number); expired.remove(source)
        return await withCheckedContinuation { continuation in
            waiting[source] = continuation
            // Dedicated OS worker, never a cooperative executor blocked in a driver.
            Thread.detachNewThread {
                let result = Result { try lease.open { try opening(source, config, number, name) } }
                Task { await self.opened(source, number: number, epoch: current, result: result) }
            }
            deadline[source] = Task {
                do { try await Task.sleep(for: .milliseconds(config.deviceAnswerMs)) } catch { return }
                await self.timedOut(source, number: number)
            }
            leave()
        }
    }
    private func timedOut(_ source: CaptureSource, number: Int) async {
        await enter(); defer { leave() }
        guard case .opening(let openingNumber) = phases[source], openingNumber == number else { return }
        expired.insert(source); waiting.removeValue(forKey: source)?.resume(returning: false)
        if active { try? await writer.warn(source, .unavailable) }
        // Keep the opening generation occupied until its worker actually returns.
    }
    private func opened(_ source: CaptureSource, number: Int, epoch current: Int, result: Result<HALDevice, Error>) async {
        await enter(); defer { leave() }
        guard case .opening(let openingNumber) = phases[source], openingNumber == number else {
            if case .success(let handle) = result { await closeOffThread(handle) }; return
        }
        let acceptable = active && !suspended && epoch == current && !expired.contains(source) && permitted.contains(source)
        switch result {
        case .success(let handle) where acceptable:
            do {
                // Enrollment is durable before the first callback can publish audio.
                try await participating(source)
                try await writer.attach(handle, generation: number)
                prepared[source] = handle
                Thread.detachNewThread {
                    let started = Result { try handle.start() }
                    Task { await self.activated(source, number: number, epoch: current, handle: handle, result: started) }
                }
                return // The open deadline still covers a driver blocked in AudioDeviceStart.

            } catch {
                phases[source] = .closing(number, handle)
                await closeOffThread(handle); try? await writer.detach(handle)
            }
        case .success(let handle):
            phases[source] = .closing(number, handle); await closeOffThread(handle)
        case .failure: break
        }
        deadline.removeValue(forKey: source)?.cancel()
        phases.removeValue(forKey: source); expired.remove(source)
        waiting.removeValue(forKey: source)?.resume(returning: false)
        if active { try? await writer.warn(source, .unavailable) }; schedule(source)
    }
    private func activated(_ source: CaptureSource, number: Int, epoch current: Int,
                           handle: HALDevice, result: Result<Void, Error>) async {
        await enter(); defer { leave() }
        guard case .opening(let openingNumber) = phases[source], openingNumber == number,
              prepared[source] === handle else { await closeOffThread(handle); return }
        prepared.removeValue(forKey: source); deadline.removeValue(forKey: source)?.cancel()
        if case .success = result, active, !suspended, epoch == current,
           !expired.contains(source), permitted.contains(source) {
            phases[source] = .attached(number, handle)
            waiting.removeValue(forKey: source)?.resume(returning: true); return
        }
        phases[source] = .closing(number, handle)
        await closeOffThread(handle)
        if stopped == nil { try? await writer.detach(handle) }
        if case .closing(let closingNumber, let closingHandle) = phases[source],
           closingNumber == number, closingHandle === handle { phases.removeValue(forKey: source) }
        expired.remove(source); waiting.removeValue(forKey: source)?.resume(returning: false)
        if active { try? await writer.warn(source, .unavailable) }; schedule(source)
    }
    private func closeOffThread(_ handle: HALDevice) async {
        let closing = closing
        await withCheckedContinuation { continuation in
            Thread.detachNewThread { closing(handle); continuation.resume() }
        }
    }
    private func closeAttached(_ source: CaptureSource) async {
        guard case .attached(let number, let handle) = phases[source] else { return }
        phases[source] = .closing(number, handle); handle.disable()
        await closeOffThread(handle)
        // Both session and writer require the same generation's actual handle.
        guard case .closing(let closingNumber, let closingHandle) = phases[source],
              closingNumber == number, closingHandle === handle else { return }
        try? await writer.detach(handle); phases.removeValue(forKey: source)
    }
    private func cancelWaiting() {
        for task in retry.values { task.cancel() }; retry.removeAll()
        for task in deadline.values { task.cancel() }; deadline.removeAll()
        for source in waiting.keys { expired.insert(source) }
        for continuation in waiting.values { continuation.resume(returning: false) }; waiting.removeAll()
    }
    private func schedule(_ source: CaptureSource) {
        guard active, !suspended, permitted.contains(source), retry[source] == nil, phases[source] == nil else { return }
        let current = epoch, delay = config.reopenAfterMs
        retry[source] = Task {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            await self.retryNow(source, epoch: current)
        }
    }
    private func retryNow(_ source: CaptureSource, epoch current: Int) async {
        await enter()
        guard epoch == current else { leave(); return }
        retry.removeValue(forKey: source); leave()
        _ = await open(source)
    }
    public func setPermissions(_ allowed: Set<CaptureSource>) async {
        await enter(); defer { leave() }
        let removed = permitted.subtracting(allowed); permitted = allowed
        for source in removed {
            expired.insert(source); retry.removeValue(forKey: source)?.cancel()
            await closeAttached(source)
        }
        for source in allowed { schedule(source) }
    }
    private func suspendLocked() async {
        epoch += 1; suspended = true; monitor?.cancel(); monitor = nil
        defaults?.remove(); defaults = nil; cancelWaiting()
        // Stop both producers before the first potentially blocking close, including pending starts.
        for phase in phases.values { if case .attached(_, let handle) = phase { handle.disable() } }
        for handle in prepared.values { handle.disable() }
        for source in CaptureSource.allCases { await closeAttached(source) }
        writer.park(true)
    }
    public func pause() async {
        await enter(); defer { leave() }
        guard active, !paused else { return }; paused = true; await suspendLocked()
    }
    public func willSleep() async {
        await enter(); defer { leave() }
        if active && !suspended { await suspendLocked() }
    }
    public func resume() async {
        await enter(); defer { leave() }
        guard active, paused else { return }; paused = false; reopenLocked()
    }
    public func didWake() async {
        await enter(); defer { leave() }
        if active && suspended && !paused { reopenLocked() }
    }
    private func reopenLocked() {
        do { try installDefaults() } catch { return }
        suspended = false; writer.park(false); beginMonitor()
        for source in CaptureSource.allCases { schedule(source) }
    }
    public func snapshot() async throws -> [SourceSnapshot] {
        await enter(); defer { leave() }
        if let stopped { return stopped.sources }
        return try await writer.snapshot(now: mach_continuous_time())
    }
    public func live(_ source: CaptureSource) async throws -> LiveSlice {
        await enter(); defer { leave() }
        if let tail = finalTails[source] { return tail }
        return try await writer.live(source, now: mach_continuous_time())
    }
    public func stop(at tick: UInt64) async throws -> CaptureResult {
        await enter(); defer { leave() }
        if let stopped { return stopped }
        if !started { started = true; writer.start() }
        active = false; await suspendLocked()
        let samples = max(0, clock.position(tick))
        let result = CaptureResult(samples: samples, sources: try await writer.finish(at: samples))
        finalTails = try await writer.tails(); writer.halt()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }; activity = nil
        stopped = result; return result
    }
    private func publish() async {
        await enter()
        guard active, !suspended else { leave(); return }
        let changedDefault = (defaults?.takeFlags() ?? 0) != 0
        if changedDefault {
            epoch += 1
            for (source, phase) in phases {
                if case .opening = phase {
                    expired.insert(source); waiting.removeValue(forKey: source)?.resume(returning: false)
                }
            }
        }
        if let values = try? await writer.snapshot(now: mach_continuous_time()) {
            for value in values where changedDefault || value.requiresReopen {
                if case .attached(let number, _) = phases[value.info.kind], number == value.generation {
                    try? await writer.warn(value.info.kind, .disconnected)
                    await closeAttached(value.info.kind); schedule(value.info.kind)
                }
            }
        }
        guard let values = try? await writer.snapshot(now: mach_continuous_time()) else { leave(); return }
        sequence += 1
        let snapshot = CaptureSnapshot(recordingID: recordingID, generation: generation, sequence: sequence, sources: values)
        leave() // Never call application code with the transition gate held.
        await changed(snapshot)
    }
}
```

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter DeliaAudioTests
```

Expected: all listed audio regressions and the existing WAV reader tests pass. The timeout fake permits exactly two blocked calls, one per source; the successful-open tests also block close, interleave Pause/Resume/Stop, replace a handle and inject a default change during opening. The timeout fake observes no new worker before their return and no retry after Stop. No hardware is opened by this test.


- [ ] **3. Add the lifecycle docs in the same commit.** In `docs/specs/recording.md#rules`, insert the following Mac paragraphs immediately after their named R15/R16/R17/R34 Windows rules (R17 after its warning list), and add R36 after R35 before Settings and defaults. Keep the existing rule labels unique:

```markdown
  Mac: R15 selects the default input device and default output device. System capture is a private, unmuted process tap bound to the output UID, excluding Delia. The output is the aggregate's main subdevice, tap drift compensation is on and tapautostart is off. A default-output change rebuilds the tap and aggregate.

  Mac: R16 uses recording-scoped Core Audio property listeners instead of a device polling timer. Each source permits one open in flight and one cancellable retry, scheduled reopenAfterMs after the prior attempt completes. deviceAnswerMs bounds the caller's wait after permissions are resolved; a timed-out driver call retains its resources and prevents another open until it returns. Stop rejects late results.

  Mac: R17 maps processor overload or a timestamp jump to interrupted, device death/change/abnormal stop to disconnected, a full or oversized ring packet to overrun, and disk failure to write-failed. Unopenable sources are unavailable. Warning kinds are deduplicated and capped by maxWarningsPerSource. Failed partial writes retain a dirty boundary until rollback succeeds; no later append can pass that boundary unrepaired. Finalization always truncates physical EOF to its exact sample length. Later timestamps restore the missing interval as silence.

  Mac: R34's capture side exposes LiveSlice(start: samples:) on the WAV timeline, retaining no more than live.keepSeconds. It does not cut speech chunks or run a decoder. Confirmed disconnected/paused intervals advance the live tail on demand, without a pause timer. Finalization advances or trims it to Stop, preserving the absolute offset and capacity bound so a final utterance can observe trailing silence.

- **R36** On the Mac, Pause closes both devices completely, removes their property listeners, cancels retries and parks the writer. The same note and continuous-time origin survive. Resume reopens the current devices; the pause is digital silence. Stop during a pause ends at its own click. Wake never resumes an explicitly paused recording. The UI and detection integration are separate; Windows does not implement this rule yet.
```

Now add R36 to the `shared/fixtures/mac-capture/timeline.json` rules list and the matching `sharedCaptureTimelineCases` assertion, and append R36 to that test and the Task 4 timeline/live-tail tests' spec tags. The fixture inputs and expected results do not change; the rule and annotations land with the lifecycle implementation. In `docs/platforms/mac.md#audio-capture-module` (created in Task 4) add:

```markdown
CaptureSession starts one writer per recording and independently opens microphone and system sources. HALDevice registers the C IOProc with AudioDeviceCreateIOProcID. A shared per-source control-side lease covers opening, active use and completed close; it also excludes permission probes once those are added. It is reserved synchronously before any open worker is spawned and survives timeouts until late cleanup ends. Core Audio callbacks are plain C, copy into fixed storage and atomically mark overflow; they do not allocate, convert, lock or dispatch. HALDevice closes resources in reverse order and keeps the ring alive through IOProc destruction. CaptureSession bounds the caller's open wait, retains an outstanding attempt until the OS returns, rejects late results and schedules only one retry after an attempt ends. Recording-scoped default listeners are installed before opens. Device listeners watch the actual microphone input, or the capture aggregate and tap; bindings and formats are revalidated after IOProc registration. A FIFO transition gate keeps opening, attached and closing generations ordered; writer detach and cleanup require the same handle. Device and format changes close/rebuild the affected source.

Pause removes property listeners, cancels recovery, closes both devices and parks the writer; Resume opens the current devices on the same note and continuous timeline. Workspace sleep/wake notifications use the same suspend/reopen path and never undo an explicit pause. Pause remains a logical recording, so the userInitiated activity ends at Stop. monitorIntervalMs reports levels/status only while recording; it never polls devices and is cancelled at Pause/Stop. The activity, writer, listeners and retry/status tasks are absent after Stop. LiveSlice advances over confirmed silence while disconnected or paused and is finalized to the exact Stop boundary; it is a sample offset plus at most live.keepSeconds samples; the transcription consumer owns its own cursor and chunk decisions.
```

Extend recording's scope/Code and overview's DeliaAudio row with HALDevice.swift, CaptureWriter.swift and CaptureSession.swift; replace the capture-not-implemented sentence for the module, while retaining that the app is not wired yet. In configuration's recording.json row and recording's Settings and defaults, distinguish Mac event-driven device listeners from Windows monitor polling: on Mac monitorIntervalMs reports status only, reopenAfterMs runs from completion, and loopbackIdleMs/live decoding keys are not consumed here. Update repository's audio description. Add a `## Mac capture checks` section at the end of `docs/development/hardware-tests.md`, leaving its existing table and accuracy/bench/meeting/energy recipes intact. Put the following owner-check rows there with status manual/required, not passed:

| Check | Owner action and required result | Artifact |
|---|---|---|
| Unplug/reconnect | Record both sources, unplug the active external device, reconnect or choose a new default. The other WAV continues; the changed source gains disconnected and its gap is silence; devices history records the new name once. Stop during the retry also closes it permanently. | `_prive/capture/manual-unplug.md` with measured gap and warning/result |
| AirPods profile | During a call switch from output-only to the AirPods microphone profile. The format listener replaces the source converter and ring generation, both tracks remain aligned, no stale-frame interpretation or crash. | `_prive/capture/manual-airpods.md` with old/new rates/channels and results |
| Sleep/wake | Record, force sleep, wake, then Stop. Both WAVs include sleep as silence; the note keeps its original start. Repeat while explicitly paused: wake must not reopen either device; Resume reopens on the same note. | `_prive/capture/manual-sleep.md` with observed sleep gap |

Agents never perform those desktop actions. A blocked driver close is a hardware failure to report; it cannot move the saved Stop boundary. Regenerate docs, run audio tests, then `python3 tools/delia.py check` and `apps/mac/scripts/check-all.sh`; both pass before committing `Capture Mac audio with device recovery and pause`.

## Task 6 [Mac] + [Owner]: First-launch permissions and the minimal Record/Stop app

**Rules restated:** ask microphone access with AVCaptureDevice, then actually construct/start the system tap and aggregate. Authorization waiting is distinct from bounded driver opening. Authorized-device probes run on a dedicated worker, allow one outstanding attempt per source, and retain expired results until cleanup. The probe interval begins only after the permission operation has completed; no Delia card precedes the OS dialog. Denial has one Settings card for that source and activation rechecks it. Permission descriptions and Settings URLs are catalog/config data. Authorization and device health are separate: mayRecord requires .authorized; unknown/not-determined never admits capture. A disconnected authorized source remains authorized through .unavailable and eligible for recovery, while an outstanding probe blocks every other open of that source through its late cleanup. Only authorization denial produces a Settings card. Record/Stop on the menu and existing pages share the controller, save before opening, and capture Stop time synchronously even while opening. Stop saves processing for a future transcription consumer, never starts a speech engine. Failed pre-close persistence must still close devices. No note editor, transcript page, island, model download or Pause/Resume UI lands here.

**Files:** create `Tests/DeliaAudioTests/PermissionProbeTests.swift`, `AppTests/RecordingControllerTests.swift`, `apps/mac/scripts/check-capture-controller.py`, `PermissionProbe.swift`, `PermissionController.swift`, `RecordingController.swift`, `CaptureControls.swift`, `CaptureRunCheck.swift`, `apps/mac/scripts/privacy-strings.py` and generated localized InfoPlist.strings; replace `DeliaApp.swift`, `MainWindow.swift`, `SetupController.swift`, `Pages/StepList.swift`; add catalog entries; add the DeliaAudio product to project.yml; modify the Mac/setup/recording/strings/build/hardware/overview/dependencies/repository/configuration/storage docs/index. SingleInstance.swift stays as Task 2 wrote it.

- [ ] **1. Add the run check first.** It calls the same Record/Stop functions as the buttons and checks actual persisted note/WAV results, then uses AppKit actions to close and reopen the app's own window.

`apps/mac/App/CaptureRunCheck.swift`:

```swift
#if DEBUG
import AppKit
import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation

struct CaptureCheckConfig: Decodable {
    let stopLimitMs: Int64
    let stopAfterSeconds: Double
    let timeoutSeconds: Double
    let pollMs: Int
    let pauseSeconds: Double
}
@MainActor enum CaptureRunCheck {
    static func run(runtime: AppRuntime, report: URL, show: () -> Void) async {
        do {
            guard report.standardizedFileURL.pathComponents.contains("_prive") else { throw CaptureRuleError.invalid }
            let config: CaptureCheckConfig = try bundled("mac-capture-checks")
            let capture = runtime.recording
            guard capture.state == .idle else { throw CaptureRuleError.invalid }
            show()
            capture.record()
            try await Task.sleep(for: .seconds(config.stopAfterSeconds))
            capture.stop()
            let limit = ContinuousClock.now + .seconds(config.timeoutSeconds)
            while capture.state != .idle && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(config.pollMs))
            }
            guard capture.state == .idle, let id = capture.lastID else { throw CaptureRuleError.invalid }
            let note = try await capture.store.load(id)
            guard note.header.status == .processing, let end = note.header.endMs,
                  end - note.header.startMs <= config.stopLimitMs, !note.header.recorded.isEmpty, let exact = note.header.stopSamples,
                  note.header.sources.contains(where: { $0.received }) else { throw CaptureRuleError.invalid }
            let folder = try capture.store.folder(id)
            for source in note.header.recorded {
                let samples = try recordedSampleCount(folder.appending(path: source.file))
                guard samples == exact, samples * 1000 <= Int(end - note.header.startMs) * sampleRate else { throw CaptureRuleError.invalid }
            }
            for window in NSApp.windows where window.isVisible { window.performClose(nil) }
            show()
            guard NSApp.windows.contains(where: { $0.isVisible }) else { throw CaptureRuleError.invalid }
            try writeAtomic(Data("PASS Record Stop note WAV close reopen\n".utf8), to: report)
        } catch { try? writeAtomic(Data("FAIL capture check\n".utf8), to: report) }
    }
}
#endif
```

```bash
xcodegen --spec apps/mac/project.yml
xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build
```

Expected: build fails because the intermediate AppRuntime has no `recording` or `permissions`. Do not launch the old binary as evidence for this test.

Add these failing probe/controller tests before the implementations. The app check copies the actual controllers and generated accessors into a temporary SwiftPM test package; it neither launches AppKit nor touches application data. The store reply is held across Stop and a new Record, and an old snapshot is then delivered explicitly. Removing the post-await identity check must fail the new note's sequence assertion.

`apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/PermissionProbeTests.swift`:

```swift
@testable import DeliaAudio
import DeliaCore
import Foundation
import Darwin
import Testing

// spec: setup R16 recording R16
@Test func timedOutAuthorizedProbeAllowsSystemAndCleansUpItsSingleLateHandle() async throws {
    let probes = PermissionProbes(), barrier = CloseBarrier(), attempts = CounterForTest(), closed = CounterForTest()
    let config = try fastConfig()
    await probes.useOpening { source, _, _, _ in
        if source == .microphone { attempts.increment(); barrier.block() }
        return syntheticHandle(source, closing: { if source == .microphone { closed.increment() } })
    }
    let begin = ContinuousClock.now
    #expect(await probes.run(.microphone, config: config, name: "test").state == .unavailable)
    #expect(ContinuousClock.now - begin < .milliseconds(500))
    #expect(await probes.run(.microphone, config: config, name: "test").state == .unavailable)
    #expect(attempts.value == 1)
    #expect(await probes.run(.system, config: config, name: "test").state == .opened)
    barrier.release(); try await until { closed.value == 1 }
}

// spec: recording R25 setup R16
@Test func authorizationSurvivesAnUnavailableDeviceWithoutASettingsCard() {
    var access = SourceAccess(); access.authorization = .authorized
    access.apply(PermissionProbeResult(state: .unavailable, received: false, peak: 0))
    #expect(access.mayRecord && !access.needsSettings && access.authorization == .authorized)
    access.apply(PermissionProbeResult(state: .denied, received: false, peak: 0))
    #expect(!access.mayRecord && access.needsSettings)
}


// spec: recording R25 setup R16
@Test func unknownAuthorizationNeverAdmitsCapture() {
    var access = SourceAccess()
    #expect(!access.mayRecord && !access.needsSettings)
    access.apply(PermissionProbeResult(state: .unavailable, received: false, peak: 0))
    #expect(access.authorization == .unknown && !access.mayRecord)
}

// spec: recording R16 R25 setup R16
@Test func unresolvedProbeBlocksCaptureUntilItsLateCleanupFinishes() async throws {
    let probes = PermissionProbes(), opening = CloseBarrier(), closing = CloseBarrier()
    let attempts = CounterForTest(), captures = CounterForTest(), closed = CounterForTest()
    let config = try fastConfig(), gate = SourceOpenGate()
    await probes.useOpening(gate: gate) { source, _, _, _ in
        attempts.increment(); opening.block()
        return syntheticHandle(source, closing: { closing.block(); closed.increment() })
    }
    // A timed-out system permission operation must not grant authorization.
    var unknown = SourceAccess()
    unknown.apply(await probes.run(.system, config: config, name: "test"))
    #expect(unknown.authorization == .unknown && !unknown.mayRecord)
    #expect(await probes.run(.system, config: config, name: "test").state == .unavailable)
    #expect(attempts.value == 1)
    // Even previously authorized capture must respect the outstanding probe's source slot.
    var authorized = SourceAccess(); authorized.authorization = .authorized
    authorized.apply(PermissionProbeResult(state: .unavailable, received: false, peak: 0))
    #expect(authorized.mayRecord)
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: config,
        name: "test", permitted: authorized.mayRecord ? [.system] : []) { _ in }
    await session.useOpening(gate: gate) { source, _, _, _ in
        captures.increment(); return syntheticHandle(source)
    }
    #expect(await !session.start())
    #expect(captures.value == 0)
    opening.release(); try await until { closing.entered }
    try await Task.sleep(for: .milliseconds(config.reopenAfterMs * 3))
    #expect(captures.value == 0) // Closing a late handle still owns the source slot.
    closing.release(); try await until { closed.value == 1 }
    try await until { captures.value > 0 }
    #expect(captures.value == 1)
    _ = try await session.stop(at: mach_continuous_time())
}
```

`apps/mac/AppTests/RecordingControllerTests.swift`:

```swift
@testable import DeliaAudio
import CoreAudio
import DeliaCore
import DeliaStore
import Foundation
import Testing

private actor ReplyGate {
    var waiting: CheckedContinuation<Void, Never>?
    var entered = false
    func hold() async { entered = true; await withCheckedContinuation { waiting = $0 } }
    func release() { waiting?.resume(); waiting = nil }
}
@MainActor private func waitFor(_ predicate: () async throws -> Bool) async throws {
    for _ in 0..<1000 {
        if try await predicate() { return }; try await Task.sleep(for: .milliseconds(2))
    }
    throw CaptureRuleError.invalid
}
// spec: recording R13 R17 R25
@MainActor @Test func lateSnapshotsAndStoreRepliesCannotReplaceANewRecord() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/config/recording.json"))) as? [String: Any])
    json["monitorIntervalMs"] = 60000
    let config = try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
    let controller = RecordingController(store: store, config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in
        await session.useOpening { source, _, _, _ in
            let f = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
                mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
            return HALDevice(testSource: source, format: f, ring: PacketRing(slots: 4, frames: 16, format: f, number: 1))
        }
    }
    controller.record(); try await waitFor { controller.state == .recording }
    let oldID = try #require(controller.lastID), oldGeneration = controller.generation
    let originalSave = controller.persistStatus, gate = ReplyGate()
    controller.persistStatus = { value in
        let saved = try await originalSave(value); await gate.hold(); return saved
    }
    let old = CaptureSnapshot(recordingID: oldID, generation: oldGeneration, sequence: 1, sources: [])
    let pending = Task { await controller.statusChanged(old) }
    try await waitFor { await gate.entered }
    controller.stop(); try await waitFor { controller.state == .idle }
    controller.persistStatus = originalSave
    controller.record(); try await waitFor { controller.state == .recording }
    let newID = try #require(controller.lastID), newGeneration = controller.generation
    try #require(newID != oldID && newGeneration != oldGeneration)
    await gate.release(); await pending.value
    await controller.statusChanged(CaptureSnapshot(recordingID: oldID, generation: oldGeneration, sequence: 99, sources: []))
    // A fresh valid update must still address the new note after the old store reply arrived.
    await controller.statusChanged(CaptureSnapshot(recordingID: newID, generation: newGeneration, sequence: 2, sources: []))
    #expect(try await store.load(newID).header.captureSequence == 2)
    #expect(try await store.load(oldID).header.captureSequence == 1)
    #expect(try await store.captureStatus(newID, generation: oldGeneration, sequence: 100, sources: []) == nil)
    #expect(try await store.captureStatus(newID, generation: newGeneration, sequence: 1, sources: []) == nil)
    #expect(controller.lastID == newID && controller.state == .recording)
    controller.stop(); try await waitFor { controller.state == .idle }
}
```

`apps/mac/scripts/check-capture-controller.py`:

```python
#!/usr/bin/env python3
"""Run the app controller against its real packages with injected devices, without launching AppKit."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

repo = Path(__file__).resolve().parents[3]
with tempfile.TemporaryDirectory(prefix='delia-controller-') as temporary:
    package = Path(temporary)
    tests = package / 'Tests'; tests.mkdir()
    for relative in ['apps/mac/App/RecordingController.swift', 'apps/mac/App/PermissionController.swift',
                     'apps/mac/App/Generated/Strings.swift', 'apps/mac/AppTests/RecordingControllerTests.swift']:
        shutil.copyfile(repo / relative, tests / Path(relative).name)
    config = package / 'shared/config/recording.json'; config.parent.mkdir(parents=True)
    shutil.copyfile(repo / 'shared/config/recording.json', config)
    core = json.dumps(str(repo / 'apps/mac/Packages/DeliaCore'))
    kit = json.dumps(str(repo / 'apps/mac/Packages/DeliaKit'))
    (package / 'Package.swift').write_text('''// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "CaptureControllerChecks", platforms: [.macOS(.v26)],
    dependencies: [.package(path: CORE), .package(path: KIT)],
    targets: [.testTarget(name: "CaptureControllerTests", dependencies: [
        .product(name: "DeliaCore", package: "DeliaCore"),
        .product(name: "DeliaAudio", package: "DeliaKit"),
        .product(name: "DeliaStore", package: "DeliaKit")], path: "Tests")])
'''.replace('CORE', core).replace('KIT', kit))
    subprocess.run(['swift', 'test', '--package-path', str(package)], check=True)
```

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter 'timedOutAuthorizedProbe|authorizationSurvives|unknownAuthorization|unresolvedProbe'
python3 apps/mac/scripts/check-capture-controller.py
```

Expected before implementation: missing `PermissionProbes`, `SourceAccess` and the recording-status interfaces. With the implementation below, both pass. In `check-all.sh`, after the package tests and C undefined-symbol check, add `python3 apps/mac/scripts/check-capture-controller.py`. The bounded-probe test proves that an authorized microphone's blocked driver does not prevent the system probe, does not spawn a second worker, and closes its late successful handle. Main has no permission-probe implementation to regress yet. The initial missing-type failure is only the interface red. After adding the implementation below, verify the unknown-authorization and unresolved-probe regressions with temporary bad-policy mutations in a scratch copy (admit unknown authorization; release a timed-out probe lease before cleanup); preserve the failed expectations, restore the exact implementation and rerun green. Do not claim a missing-type failure proves those policies. The unresolved-probe test must fail if a capture worker is admitted during either the outstanding open or its late close; after restoration it permits exactly one capture open once cleanup releases the shared source lease. The isolated test hooks share an injected gate; production probes and sessions use the same process-wide gate.

- [ ] **2. Implement the off-thread permission probe and the app controllers.**

`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/PermissionProbe.swift`:

```swift
import AVFoundation
import CoreAudio
import DeliaCore
import Foundation

public struct PermissionProbeResult: Sendable {
    public enum State: Sendable { case opened, muted, denied, unavailable }
    public let state: State
    public let received: Bool
    public let peak: Float
}
public enum SourceAuthorization: Sendable { case unknown, authorized, denied }
public struct SourceAccess: Sendable {
    public var authorization: SourceAuthorization = .unknown
    public var health: PermissionProbeResult.State = .unavailable
    public init() {}
    public var mayRecord: Bool { authorization == .authorized }
    public var needsSettings: Bool { authorization == .denied }
    public mutating func apply(_ result: PermissionProbeResult) {
        health = result.state
        switch result.state {
        case .opened, .muted: authorization = .authorized
        case .denied: authorization = .denied
        case .unavailable: break // A disconnected authorized device stays authorized.
        }
    }
}
public func requestMicrophone() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }
/// Authorization waits happen in the controller. Driver opening has its own deadline and dedicated thread.
actor PermissionProbes {
    private struct Attempt {
        let id: UUID
        var waiter: CheckedContinuation<PermissionProbeResult, Never>?
        let deadline: Task<Void, Never>
    }
    private var attempts: [CaptureSource: Attempt] = [:]
    private var openGate = SourceOpenGate.shared
    var opening: @Sendable (CaptureSource, CaptureConfig, Int, String) throws -> HALDevice = {
        try HALDevice.open($0, config: $1, number: $2, name: $3)
    }
    func useOpening(gate: SourceOpenGate = SourceOpenGate(),
                    _ value: @escaping @Sendable (CaptureSource, CaptureConfig, Int, String) throws -> HALDevice) {
        precondition(attempts.isEmpty); opening = value; openGate = gate
    }
    func run(_ source: CaptureSource, config: CaptureConfig, name: String) async -> PermissionProbeResult {
        guard attempts[source] == nil, let lease = openGate.claim(source, probe: true) else { return Self.unavailable }
        let id = UUID(), opening = opening
        return await withCheckedContinuation { continuation in
            let deadline = Task {
                do { try await Task.sleep(for: .milliseconds(config.deviceAnswerMs)) } catch { return }
                self.timedOut(source, id: id)
            }
            attempts[source] = Attempt(id: id, waiter: continuation, deadline: deadline)
            Thread.detachNewThread {
                let result = Result {
                    let handle = try lease.open { try opening(source, config, 0, name) }
                    try handle.start(); return handle
                }
                Task { await self.opened(source, id: id, config: config, result: result) }
            }
        }
    }
    private static var unavailable: PermissionProbeResult { PermissionProbeResult(state: .unavailable, received: false, peak: 0) }
    private func timedOut(_ source: CaptureSource, id: UUID) {
        guard attempts[source]?.id == id else { return }
        attempts[source]?.waiter?.resume(returning: Self.unavailable); attempts[source]?.waiter = nil
        // Retain the attempt. Another probe cannot spawn another worker while this one is blocked.
    }
    private func opened(_ source: CaptureSource, id: UUID, config: CaptureConfig, result: Result<HALDevice, Error>) async {
        guard let attempt = attempts[source], attempt.id == id else { return }
        attempt.deadline.cancel()
        var answer = Self.unavailable
        if case .success(let handle) = result {
            if attempt.waiter != nil {
                do {
                    let converter = try SourceConverter(handle.format)
                    let begin = ContinuousClock.now // only after authorization and successful device start
                    var received = false, peak: Float = 0
                    while ContinuousClock.now - begin < .seconds(config.probeSeconds) {
                        while try handle.ring.pop({ stamp, raw, stride in
                            received = true
                            for (_, samples) in try converter.feed(stamp, raw: raw, stride: stride, at: 0) {
                                peak = max(peak, levels(samples).peak)
                            }
                        }) {}
                        try await Task.sleep(for: .milliseconds(config.mac.writerPollMs))
                    }
                    answer = PermissionProbeResult(state: source == .microphone && (!received || peak == 0) ? .muted : .opened,
                        received: received, peak: peak)
                } catch let error as HALFailure where error.status == kAudioDevicePermissionsError {
                    answer = PermissionProbeResult(state: .denied, received: false, peak: 0)
                } catch {}
            }
            // Even an expired successful open retains its handle until its late cleanup finishes.
            await withCheckedContinuation { continuation in
                Thread.detachNewThread { handle.close(); continuation.resume() }
            }
        } else if case .failure(let error as HALFailure) = result, error.status == kAudioDevicePermissionsError {
            answer = PermissionProbeResult(state: .denied, received: false, peak: 0)
        }
        guard attempts[source]?.id == id else { return }
        attempts.removeValue(forKey: source)?.waiter?.resume(returning: answer)
    }
}
private let permissionProbes = PermissionProbes()
public func sourceProbeOutstanding(_ source: CaptureSource) -> Bool { SourceOpenGate.shared.isProbing(source) }
public func probeSource(_ source: CaptureSource, config: CaptureConfig, name: String) async -> PermissionProbeResult {
    await permissionProbes.run(source, config: config, name: name)
}
```

`apps/mac/App/PermissionController.swift`:

```swift
import AppKit
import AVFoundation
import DeliaAudio
import DeliaCore
import Observation

@MainActor @Observable final class PermissionController {
    enum State { case pending, checking, available, muted, denied, unavailable }
    private(set) var microphone: State = .pending
    private(set) var system: State = .pending
    private(set) var microphoneAccess = SourceAccess()
    private(set) var systemAccess = SourceAccess()
    private let config: CaptureConfig
    private let name: String
    private var running = false
    var update: ((CaptureSource, State) -> Void)?
    init(config: CaptureConfig, name: String) { self.config = config; self.name = name }
    var allowed: Set<CaptureSource> {
        var result = Set<CaptureSource>()
        if microphoneAccess.mayRecord && !sourceProbeOutstanding(.microphone) { result.insert(.microphone) }
        if systemAccess.mayRecord && !sourceProbeOutstanding(.system) { result.insert(.system) }
        return result
    }
    func firstLaunch() async { await check(request: true) }
    func becameActive() async {
        guard microphone != .pending, system != .pending else { return }
        await check(request: false)
    }
    private func check(request: Bool) async {
        guard !running else { return }; running = true; defer { running = false }
        let auth = AVCaptureDevice.authorizationStatus(for: .audio)
        // Clear stale authorization before any suspension in a not-determined OS request.
        microphoneAccess.authorization = auth == .authorized ? .authorized : (auth == .notDetermined ? .unknown : .denied)
        var granted = auth == .authorized
        if request && auth == .notDetermined { granted = await requestMicrophone() }
        microphoneAccess.authorization = granted ? .authorized : (auth == .notDetermined && !request ? .unknown : .denied)
        if granted {
            microphone = .checking
            let result = await probeSource(.microphone, config: config, name: name)
            microphoneAccess.apply(result); microphone = state(result)
        } else { microphone = microphoneAccess.needsSettings ? .denied : .pending }
        update?(.microphone, microphone)
        system = .checking
        let result = await probeSource(.system, config: config, name: name)
        systemAccess.apply(result); system = state(result)
        update?(.system, system)
    }
    private func state(_ result: PermissionProbeResult) -> State {
        switch result.state { case .opened: .available; case .muted: .muted; case .denied: .denied; case .unavailable: .unavailable }
    }
    func openSettings(_ source: CaptureSource) {
        let text = source == .microphone ? config.mac.microphoneSettings : config.mac.systemAudioSettings
        if let url = URL(string: text) { NSWorkspace.shared.open(url) }
    }
}
```

`apps/mac/App/RecordingController.swift`:

```swift
import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Observation
import Darwin

@MainActor @Observable final class RecordingController {
    enum State { case idle, starting, recording, stopping }
    private(set) var state: State = .idle
    private(set) var message = ""
    private(set) var snapshots: [SourceSnapshot] = []
    private(set) var lastID: String?
    private(set) var pending: [ResumeCandidate] = []
    private var note: StoredNote?
    private var session: CaptureSession?
    private var stopTick: UInt64?
    private(set) var generation = ""
    private var sequence = 0
    let store: NoteStore
    let config: CaptureConfig
    let name: String
    var allowed: () -> Set<CaptureSource> = { [] }
    // Injectable boundaries let tests hold a successful close or a store reply, without desktop input.
    var configure: @Sendable (CaptureSession) async -> Void = { _ in }
    var persistStatus: @Sendable (CaptureSnapshot) async throws -> StoredNote?
    init(store: NoteStore, config: CaptureConfig, name: String) {
        self.store = store; self.config = config; self.name = name
        persistStatus = { value in
            try await store.captureStatus(value.recordingID, generation: value.generation,
                sequence: value.sequence, sources: value.sources.map(\.info))
        }
    }
    func launch() async throws {
        pending = try await store.recover(length: { try recordedSampleCount($0) }, reconcile: { try reconcileRecordedWav($0, samples: $1) })
        _ = try await store.sweep(budget: config.audioRetentionBytes)
    }
    func record() {
        guard state == .idle else { return }
        let clock = CaptureClock(), startMs = nowMs(), token = UUID().uuidString
        generation = token; sequence = 0; note = nil; snapshots = []
        state = .starting; message = ""; stopTick = nil
        Task { await begin(clock: clock, startMs: startMs, token: token) }
    }
    private func current(_ token: String, id: String? = nil) -> Bool {
        generation == token && (id == nil || note?.header.id == id)
    }
    private func begin(clock: CaptureClock, startMs: Int64, token: String) async {
        do {
            let date = Date(timeIntervalSince1970: Double(startMs) / 1000)
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            let local = formatter.string(from: date)
            let created = try await store.create(startMs: startMs, title: S.captureTitle(local), startLocal: local)
            guard current(token) else { return }
            let saved = try await store.beginCapture(created.header.id, generation: token)
            guard current(token) else { return }
            note = saved; lastID = saved.header.id
            let id = saved.header.id, folder = try store.folder(id), config = config, name = name, permitted = allowed(), store = store
            let capture = try await Task.detached(priority: .userInitiated) {
                try CaptureSession(folder: folder, clock: clock, config: config, name: name,
                    recordingID: id, generation: token, permitted: permitted,
                    participating: { source in try await store.participate(id, generation: token, source: source) }) { value in
                        await self.statusChanged(value)
                    }
            }.value
            guard current(token, id: id) else { _ = try? await capture.stop(at: mach_continuous_time()); return }
            await configure(capture)
            guard current(token, id: id) else { _ = try? await capture.stop(at: mach_continuous_time()); return }
            session = capture
            if let tick = stopTick { await finish(at: tick); return }
            let opened = await capture.start()
            guard current(token, id: id), session === capture, state != .stopping else { return }
            guard opened else {
                _ = try await capture.stop(at: stopTick ?? mach_continuous_time())
                guard current(token, id: id), state != .stopping else { return }
                let failed = try await store.load(id)
                guard current(token, id: id), state != .stopping else { return }
                if failed.header.recorded.isEmpty { try await store.removeUnstarted(id) }
                else { _ = try await store.update(id) { $0.header.status = .failed; $0.body.error = NoteFailure(code: "audio-unreadable") } }
                guard current(token, id: id), state != .stopping else { return }
                session = nil; note = nil; lastID = nil; state = .idle; message = S.captureNoSource(); return
            }
            if let tick = stopTick { await finish(at: tick) } else { state = .recording }
        } catch {
            guard current(token) else { return }
            if let session { _ = try? await session.stop(at: stopTick ?? mach_continuous_time()) }
            guard current(token) else { return }
            session = nil; state = .idle; message = S.captureSaveFailed()
        }
    }
    func statusChanged(_ value: CaptureSnapshot) async {
        guard current(value.generation, id: value.recordingID), state == .starting || state == .recording,
              value.sequence > sequence else { return }
        sequence = value.sequence
        do {
            // Store validates the same identity/sequence on its serial owner before writing.
            let updated = try await persistStatus(value)
            guard current(value.generation, id: value.recordingID), value.sequence == sequence,
                  state == .starting || state == .recording, let updated else { return }
            note = updated; snapshots = value.sources
        } catch {
            guard current(value.generation, id: value.recordingID), value.sequence == sequence,
                  state == .starting || state == .recording else { return }
            message = S.captureSaveFailed()
        }
    }
    func stop() {
        let tick = mach_continuous_time() // spec: recording R13: before any wait
        guard state == .starting || state == .recording else { return }
        stopTick = tick
        if session != nil { state = .stopping; Task { await finish(at: tick) } }
    }
    private func finish(at tick: UInt64) async {
        guard let capture = session, let existing = note else { return }
        let token = generation, id = existing.header.id
        state = .stopping
        let samples = max(0, capture.clock.position(tick))
        let end = existing.header.startMs + (Int64(samples) * 1000 + Int64(sampleRate) - 1) / Int64(sampleRate)
        do { _ = try await store.update(id) { $0.header.stopSamples = samples; $0.header.endMs = end } }
        catch { if current(token, id: id) { message = S.captureSaveFailed() } }
        guard current(token, id: id) else { return }
        do {
            let result = try await capture.stop(at: tick)
            guard current(token, id: id) else { return }
            snapshots = result.sources
            let persisted = try await store.load(id)
            guard current(token, id: id) else { return }
            let recorded = persisted.header.recorded
            if recorded.isEmpty {
                try await store.removeUnstarted(id)
                guard current(token, id: id) else { return }
                note = nil; lastID = nil; session = nil; state = .idle; message = S.captureNoSource(); return
            }
            let folder = try store.folder(id)
            let complete = recorded.allSatisfy { (try? recordedSampleCount(folder.appending(path: $0.file))) == result.samples }
            let saved = try await store.update(id) { saved in
                saved.header.stopSamples = result.samples; saved.header.endMs = end
                saved.header.sources = result.sources.map(\.info)
                saved.header.status = complete ? .processing : .failed
                if !complete { saved.body.error = NoteFailure(code: "audio-unreadable") }
            }
            guard current(token, id: id) else { return }
            note = saved; lastID = saved.header.id
            if saved.header.status == .processing { pending.append(ResumeCandidate(id: id, endMs: end)) }
            message = complete ? S.capturePending() : S.captureSaveFailed()
        } catch { if current(token, id: id) { message = S.captureSaveFailed() } }
        guard current(token, id: id) else { return }
        session = nil; state = .idle
    }
    func permissionsChanged(_ sources: Set<CaptureSource>) { if let session { Task { await session.setPermissions(sources) } } }
    func willSleep() { if let session { Task { await session.willSleep() } } }
    func didWake() { if let session { Task { await session.didWake() } } }
    func pauseForCheck() async { await session?.pause() }
    func resumeForCheck() async { await session?.resume() }
}
```

`apps/mac/App/CaptureControls.swift`:

```swift
import DeliaCore
import SwiftUI

struct CaptureControls: View {
    let recording: RecordingController
    let permissions: PermissionController
    var body: some View {
        VStack(alignment: .leading) {
            Button(recording.state == .idle ? S.recordStart() : S.recordStop()) {
                if recording.state == .idle { recording.record() } else { recording.stop() }
            }
            .disabled(recording.state == .stopping)
            if !recording.message.isEmpty { Text(recording.message) }
            ForEach(recording.snapshots, id: \.info.kind) { source in
                Text(S.captureSourceState(source.info.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem(),
                    source.connected ? S.notesStatusRecording() : S.recordSourceOff()))
                ProgressView(value: Double(source.level), total: 1)
                ForEach(source.info.warnings, id: \.self) { Text(warning($0, name: source.info.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem())) }
            }
            if permissions.microphone == .unavailable { Text(S.notesWarningUnavailable(S.recordSourceMicrophone())) }
            if permissions.system == .unavailable { Text(S.notesWarningUnavailable(S.recordSourceSystem())) }
            if permissions.microphone == .muted { Text(S.setupFailMicMuted()) }
            if permissions.microphoneAccess.needsSettings {
                Text(S.captureMicDenied())
                Button(S.captureOpenSettings()) { permissions.openSettings(.microphone) }.help(S.captureMicUsage())
            }
            if permissions.systemAccess.needsSettings {
                Text(S.captureSystemDenied())
                Button(S.captureOpenSettings()) { permissions.openSettings(.system) }.help(S.captureSystemUsage())
            }
        }
    }
    private func warning(_ warning: CaptureWarning, name: String) -> String {
        switch warning {
        case .interrupted: S.notesWarningInterrupted(name)
        case .disconnected: S.notesWarningDisconnected(name)
        case .unavailable: S.notesWarningUnavailable(name)
        case .overrun: S.notesWarningOverrun(name)
        case .writeFailed: S.notesWarningWriteFailed(name)
        }
    }
}
```

- [ ] **3. Wire startup, setup, notifications and the existing pages.** Replace these four complete files. This includes AppKit window ownership so a closed window can be recreated without any desktop input. The launch-argument check remains Debug-only; Release has no data-directory override.

`apps/mac/App/DeliaApp.swift`:

```swift
import AppKit
import DeliaAudio
import DeliaCore
import DeliaStore
import SwiftUI

func bundled<T: Decodable>(_ name: String) throws -> T {
    guard let url = Bundle.main.url(forResource: name, withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
}
struct AppConfig: Decodable { let identifier: String; let displayName: String }

@MainActor final class AppRuntime {
    static let shared = make()
    let gate: SingleInstance
    let setup: SetupController
    let permissions: PermissionController
    let recording: RecordingController
    private init(gate: SingleInstance, setup: SetupController, permissions: PermissionController, recording: RecordingController) {
        self.gate = gate; self.setup = setup; self.permissions = permissions; self.recording = recording
    }
    private static func make() -> AppRuntime {
        do {
            let app: AppConfig = try bundled("app")
            let config: CaptureConfig = try bundled("recording"); try config.validate()
            guard let gate = try SingleInstance.acquire(identifier: app.identifier, config: config) else { exit(0) }
            // This is the first data-folder operation in the process, after the instance lease.
            let dir: DataDir
            #if DEBUG
            if let path = UserDefaults.standard.string(forKey: "DeliaCheckData") {
                let candidate = URL(filePath: path).standardizedFileURL
                guard candidate.pathComponents.contains("_prive") else { throw CaptureRuleError.invalid }
                dir = try DataDir.at(candidate)
            } else { dir = try DataDir.system(identifier: app.identifier) }
            #else
            dir = try DataDir.system(identifier: app.identifier)
            #endif
            let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
            let permissions = PermissionController(config: config, name: app.displayName)
            let setup = try SetupController(dir: dir, config: bundled("setup"))
            let recording = RecordingController(store: store, config: config, name: app.displayName)
            recording.allowed = { permissions.allowed }
            permissions.update = { source, state in
                setup.permissionChanged(source, state: state)
                recording.permissionsChanged(permissions.allowed)
            }
            setup.permissionCheck = { Task { await permissions.firstLaunch() } }
            return AppRuntime(gate: gate, setup: setup, permissions: permissions, recording: recording)
        } catch {
            NSApp.activate()
            let alert = NSAlert(); alert.messageText = S.appName()
            alert.informativeText = S.errorUnexpected(error.localizedDescription); alert.runModal(); exit(1)
        }
    }
}
@main struct DeliaApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    init() { _ = AppRuntime.shared }
    var body: some Scene {
        MenuBarExtra {
            CaptureControls(recording: AppRuntime.shared.recording, permissions: AppRuntime.shared.permissions)
            Divider()
            Button(S.trayOpen()) { delegate.showWindow() }
            Button(S.trayQuit()) { NSApp.terminate(nil) }
        } label: { Image(nsImage: trayIcon) }
    }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let runtime = AppRuntime.shared
        runtime.gate.install { [weak self] in self?.showWindow() }
        runtime.setup.start()
        if !runtime.setup.completeAtLaunch { showWindow() }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DeliaInstanceCheck") {
            Task {
                try? await Task.sleep(for: .milliseconds(runtime.recording.config.mac.instanceRetryMs))
                window?.performClose(nil)
            }
        }
        #endif
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await runtime.permissions.becameActive() }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in runtime.recording.willSleep() }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in runtime.recording.didWake() }
        })
        Task {
            do { try await runtime.recording.launch() }
            catch {
                showWindow()
                let alert = NSAlert(); alert.messageText = S.appName(); alert.informativeText = S.errorUnexpected(error.localizedDescription)
                alert.runModal(); NSApp.terminate(nil); return
            }
            await runtime.permissions.firstLaunch()
            #if DEBUG
            if let file = UserDefaults.standard.string(forKey: "DeliaCaptureCheck") {
                await CaptureRunCheck.run(runtime: runtime, report: URL(filePath: file), show: showWindow)
            }
            #endif
        }
    }
    func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = S.appName(); w.isReleasedWhenClosed = false; w.delegate = self
            w.contentView = NSHostingView(rootView: MainWindow(setup: AppRuntime.shared.setup))
            w.center(); window = w
        }
        NSApp.setActivationPolicy(.regular); NSApp.unhide(nil); window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil; window = nil; NSApp.hide(nil); NSApp.setActivationPolicy(.accessory)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let recording = AppRuntime.shared.recording
        guard recording.state != .idle else { return .terminateNow }
        recording.stop()
        Task {
            while recording.state != .idle { try? await Task.sleep(for: .milliseconds(recording.config.mac.writerPollMs)) }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
@MainActor private let trayIcon: NSImage = {
    guard let image = NSImage(named: "delia-tray-solid-18") else { preconditionFailure("tray resource missing") }
    image.size = NSSize(width: 18, height: 18); image.isTemplate = true; return image
}()
```

`apps/mac/App/MainWindow.swift`:

```swift
// The main window (Mac design 6): a sidebar with Home, Notes, Settings, and Setup until setup is complete. While the
// window is open Delia is a regular app with a Dock icon; once it closes, Delia is only its menu-bar icon again.

import AppKit
import DeliaStore
import SwiftUI
import os

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "window")

enum Page: String, CaseIterable, Identifiable {
    case home, notes, settings, setup

    var id: Self { self }

    var title: String {
        switch self {
        case .home: S.pageHome()
        case .notes: S.pageNotes()
        case .settings: S.pageSettings()
        case .setup: S.pageSetup()
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .notes: "doc.text"
        case .settings: "gearshape"
        case .setup: "checklist"
        }
    }
}

struct MainWindow: View {
    let setup: SetupController
    @State private var page: Page?

    init(setup: SetupController) {
        self.setup = setup
        // If setup was not complete at launch, the window opens on Setup (setup R13). The launch state, not the live
        // one: the steps finish within milliseconds, and the page must not depend on which event SwiftUI handles first.
        _page = State(initialValue: setup.completeAtLaunch ? .home : .setup)
    }

    var body: some View {
        NavigationSplitView {
            List(Page.allCases.filter { $0 != .setup || !setup.completeAtLaunch }, selection: $page) { page in
                Label(page.title, systemImage: page.symbol)
            }
            .accessibilityLabel(S.navLabel())
        } detail: {
            switch page ?? .home {
            case .home: HomePage(setup: setup, page: $page)
            case .notes: NotesPage()
            case .settings: SettingsPage(setup: setup)
            case .setup: SetupPage(setup: setup)
            }
        }
        .safeAreaInset(edge: .bottom) {
            CaptureControls(recording: AppRuntime.shared.recording, permissions: AppRuntime.shared.permissions).padding()
        }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear {
            // Hiding activates the app in line before Delia, so leaving the Dock takes no focus away.
            NSApp.hide(nil)
            NSApp.setActivationPolicy(.accessory)
            report(nil)
        }
        .onChange(of: page, initial: true) { report(page ?? .home) }
    }

    /// With the launch argument `-DeliaRunCheck <file>`, the page the window shows, or `closed`, goes to `<file>`
    /// (docs/platforms/mac.md, The run check).
    private func report(_ page: Page?) {
        guard let file = UserDefaults.standard.string(forKey: "DeliaRunCheck") else { return }
        do {
            try writeAtomic(Data("\(page?.rawValue ?? "closed")\n".utf8), to: URL(filePath: file))
        } catch {
            log.error("could not write the run-check report: \((error as NSError).code, privacy: .public)")
        }
    }
}
```

`apps/mac/App/SetupController.swift`:

```swift
// The guided setup's executor (docs/specs/setup.md, design 7.11): the Mac's step list, what each step does and saving
// the state after every event. `SetupRunner` decides which step starts; this runs it and reports back.

import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Observation
import os

/// `shared/config/setup.json`.
struct SetupConfig: Decodable, Sendable {
    struct MinVersions: Decodable, Sendable {
        let macos: String
    }

    let maxParallel: Int
    let minFreeDiskBytes: Int64
    let minVersions: MinVersions
}

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "setup")

@MainActor
@Observable
final class SetupController {
    /// Every Mac step in definition order; a new step goes here and into `run`.
    private static let steps = [
        StepDef(id: "os-version", needsUser: false, dependsOn: []),
        StepDef(id: "disk-space", needsUser: false, dependsOn: []),
        StepDef(id: "mic-test", needsUser: true, dependsOn: []),
        StepDef(id: "system-audio-test", needsUser: true, dependsOn: []),
    ]

    /// Whether setup was complete at launch, before any step ran: if not, the window opens on Setup (R13).
    let completeAtLaunch: Bool
    private var runner: SetupRunner
    private let dir: DataDir
    private let config: SetupConfig
    /// False when the saved state could not be read at launch: saving would lose its done and skipped steps, so this
    /// launch leaves the file as it is (R7).
    private let writable: Bool

    /// The runner over the saved state (R7); it fails only on an invalid step list (R10).
    init(dir: DataDir, config: SetupConfig) throws {
        var saved: [String: StepState] = [:]
        var writable = true
        do {
            saved = try loadSetupState(dir)
        } catch {
            let code = (error as NSError).code
            log.error("could not read the setup state, so this launch does not save it: \(code, privacy: .public)")
            writable = false
        }
        let runner = try SetupRunner(steps: Self.steps, maxParallel: config.maxParallel, saved: saved)
        completeAtLaunch = runner.isComplete
        self.runner = runner
        self.dir = dir
        self.config = config
        self.writable = writable
    }

    var states: [(String, StepState)] { runner.states }
    var isComplete: Bool { runner.isComplete }
    /// The steps that are done or skipped (R8).
    var done: Int { runner.states.count(where: { $0.1 == .done || $0.1 == .skipped }) }

    var permissionCheck: (() -> Void)?
    func permissionChanged(_ source: CaptureSource, state: PermissionController.State) {
        let id = source == .microphone ? "mic-test" : "system-audio-test"
        switch state {
        case .available: apply(.userCompleted(id))
        case .muted, .denied, .unavailable:
            if runner.states.first(where: { $0.0 == id })?.1 == .done { apply(.rerun(id)) }
        case .pending, .checking: break
        }
    }
    func start() { apply(.start) }
    func retry(_ id: String) { apply(.retry(id)) }
    func skip(_ id: String) { apply(.userSkipped(id)) }
    func rerun(_ id: String) {
        apply(.rerun(id))
        if id == "mic-test" || id == "system-audio-test" { permissionCheck?() }
    }

    /// Applies one event, saves the state, and runs each step the runner starts off the main actor; the step reports
    /// back with `finished` or `failed`.
    private func apply(_ event: SetupEvent) {
        let effects = runner.handle(event)
        if writable {
            do {
                try saveSetupState(dir, runner.states)
            } catch {
                log.error("could not save the setup state: \((error as NSError).code, privacy: .public)")
            }
        }
        for case .startStep(let id) in effects {
            Task { apply(await Self.run(id, dir: dir, config: config)) }
        }
    }

    /// Runs one automatic step; a failure carries the reason the step shows.
    @concurrent
    private nonisolated static func run(_ id: String, dir: DataDir, config: SetupConfig) async -> SetupEvent {
        switch id {
        case "os-version":
            // R11: the running version against the lowest one `os-version` accepts.
            let v = ProcessInfo.processInfo.operatingSystemVersion
            let actual = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
            let min = config.minVersions.macos
            return switch versionAtLeast(actual, min) {
            case true?: .finished(id)
            case false?: .failed(id, S.setupFailOs("macOS", min, actual))
            case nil: .failed(id, S.setupFailOsUnknown(actual))
            }
        case "disk-space":
            // R12: the free bytes on the data folder's volume against the minimum, or what macOS said.
            do {
                let free = try freeBytes(dir.root)
                return enoughDisk(free, config.minFreeDiskBytes)
                    ? .finished(id)
                    : .failed(id, S.setupFailDisk(gigabytesText(config.minFreeDiskBytes), gigabytesText(free)))
            } catch {
                return .failed(id, error.localizedDescription)
            }
        default:
            preconditionFailure("every step in steps has a case in run")
        }
    }

    /// A size as the UI language writes gigabytes, from DeliaCore's rounded-down digits.
    private nonisolated static func gigabytesText(_ bytes: Int64) -> String {
        let g = gigabytes(bytes)
        return S.unitGigabytes(String(g.whole), String(g.tenth))
    }
}
```

`apps/mac/App/Pages/StepList.swift`:

```swift
import DeliaCore
import SwiftUI

/// Every setup step with its state, its reason and its actions (setup R14); the Setup page and Settings both show it.
struct StepList: View {
    let setup: SetupController

    var body: some View {
        ForEach(setup.states, id: \.0) { id, state in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(Self.name(id))
                    Spacer()
                    Text(Self.label(state))
                        .foregroundStyle(.secondary)
                    switch state {
                    case .failed:
                        Button(S.setupActionRetry()) { setup.retry(id) }
                        Button(S.setupActionSkip()) { setup.skip(id) }
                    case .waitingForUser:
                        Button(S.setupActionSkip()) { setup.skip(id) }
                    case .done, .skipped:
                        Button(S.setupActionRunAgain()) { setup.rerun(id) }
                    case .pending, .running:
                        EmptyView()
                    }
                }
                if case .failed(let reason) = state {
                    Text(reason)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The step's name; every step `SetupController` defines has a case here.
    private static func name(_ id: String) -> String {
        switch id {
        case "os-version": S.setupStepOsVersion()
        case "disk-space": S.setupStepDiskSpace()
        case "mic-test": S.setupStepMicTest()
        case "system-audio-test": S.setupStepSystemAudioTest()
        default: id
        }
    }

    private static func label(_ state: StepState) -> String {
        switch state {
        case .pending: S.setupStatePending()
        case .running: S.setupStateRunning()
        case .waitingForUser: S.setupStateWaitingForUser()
        case .done: S.setupStateDone()
        case .failed: S.setupStateFailed()
        case .skipped: S.setupStateSkipped()
        }
    }
}
```

The permission steps are external to SetupRunner's automatic pool. They do not introduce a new pure runner event: waitingForUser is completed only after a successful probe. On denial/mute they remain waiting; the source card supplies Settings, and the muted microphone supplies the existing muted reason. The permitted microphone can record even when muted. Rerun explicitly starts the permission check again. A saved done permission is made waiting again when the current OS check no longer passes.

- [ ] **4. Add catalog entries and generated Info.plist descriptions.** Add only these entries to `strings` in `shared/strings/catalog.json`, keeping all existing entries. The `platforms` property uses Task 1's generator change.

`shared/strings/catalog.json`:

```json
{
  "capture.title": {
    "en": "Meeting · {0}",
    "ru": "Встреча · {0}",
    "platforms": [
      "mac"
    ]
  },
  "capture.pending": {
    "en": "Transcription pending",
    "ru": "Ожидает расшифровки",
    "platforms": [
      "mac"
    ]
  },
  "capture.no-source": {
    "en": "Neither audio source could be opened. Check audio permissions in Settings.",
    "ru": "Не удалось открыть ни один источник звука. Проверьте разрешения в Настройках.",
    "platforms": [
      "mac"
    ]
  },
  "capture.save-failed": {
    "en": "The recording could not be saved completely. Its audio has been kept.",
    "ru": "Запись не удалось сохранить полностью. Аудиофайлы сохранены.",
    "platforms": [
      "mac"
    ]
  },
  "capture.mic-usage": {
    "en": "Delia records your microphone to transcribe your meetings on this Mac.",
    "ru": "Delia записывает микрофон, чтобы расшифровывать встречи на этом Mac.",
    "platforms": [
      "mac"
    ]
  },
  "capture.system-usage": {
    "en": "Delia records the computer’s sound to transcribe your meetings on this Mac.",
    "ru": "Delia записывает звук компьютера, чтобы расшифровывать встречи на этом Mac.",
    "platforms": [
      "mac"
    ]
  },
  "capture.open-settings": {
    "en": "Open System Settings",
    "ru": "Открыть Системные настройки",
    "platforms": [
      "mac"
    ]
  },
  "capture.mic-denied": {
    "en": "Microphone access is off. System Settings → Privacy & Security → Microphone.",
    "ru": "Доступ к микрофону выключен. Системные настройки → Конфиденциальность и безопасность → Микрофон.",
    "platforms": [
      "mac"
    ]
  },
  "capture.system-denied": {
    "en": "System audio is unavailable. System Settings → Privacy & Security → Screen & System Audio Recording.",
    "ru": "Звук компьютера недоступен. Системные настройки → Конфиденциальность и безопасность → Запись экрана и системного аудио.",
    "platforms": [
      "mac"
    ]
  },
  "capture.source-state": {
    "en": "{0}: {1}",
    "ru": "{0}: {1}",
    "platforms": [
      "mac"
    ]
  }
}
```

`apps/mac/scripts/privacy-strings.py`:

```python
#!/usr/bin/env python3
"""Generate InfoPlist strings and usage descriptions from the catalog, never from English in project.yml."""
import json
from pathlib import Path

root = Path(__file__).resolve().parents[3]
catalog = json.loads((root / 'shared/strings/catalog.json').read_text())['strings']
keys = {'NSMicrophoneUsageDescription': 'capture.mic-usage', 'NSAudioCaptureUsageDescription': 'capture.system-usage'}
for language in ('en', 'ru'):
    folder = root / 'apps/mac/App/Generated' / (language + '.lproj')
    folder.mkdir(parents=True, exist_ok=True)
    text = ''.join(json.dumps(key) + ' = ' + json.dumps(catalog[value][language], ensure_ascii=False) + ';\n' for key, value in keys.items())
    with (folder / 'InfoPlist.strings').open('w', encoding='utf-8', newline='\n') as output:
        output.write(text)
project = root / 'apps/mac/project.yml'
text = project.read_text()
lines = text.splitlines()
lines = [line for line in lines if not any(line.strip().startswith(key + ':') for key in keys)]
index = lines.index('        LSUIElement: true') + 1
lines[index:index] = ['        ' + key + ': ' + json.dumps(catalog[value]['en'], ensure_ascii=False) for key, value in keys.items()]
with project.open('w', encoding='utf-8', newline='\n') as output:
    output.write('\n'.join(lines) + '\n')
```

Add this complete dependency entry alongside DeliaStore in `apps/mac/project.yml`:

```yaml
      - package: DeliaKit
        product: DeliaAudio
```

Keep the existing App source folder and shared/config resource folder. Localized Generated/en.lproj and ru.lproj resources are discovered by that existing App source entry. The script writes both usage-description keys under info.properties and both localized resources; do not hand-copy a second English sentence into project.yml. In `apps/mac/scripts/check-all.sh`, immediately before `xcodegen --spec apps/mac/project.yml`, add exactly:

```bash
python3 apps/mac/scripts/privacy-strings.py
```

This is a deterministic build-time resource generator. Include its source and generated resources in the same commit, and document this command after the catalog accessor command.

```bash
python3 tools/delia.py strings
python3 apps/mac/scripts/privacy-strings.py
git diff --exit-code -- apps/windows
xcodegen --spec apps/mac/project.yml
xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath apps/mac/DerivedData -quiet build
```

Expected: all exit 0; the Windows diff is empty; generated Info.plist has NSMicrophoneUsageDescription and NSAudioCaptureUsageDescription, and the bundle contains both localized InfoPlist.strings files. No speech target is added to the app dependencies.

- [ ] **5 [Owner]: Validate the system permission boundary before calling this task done.** Use an installed/signed Debug Delia app, not the terminal probe's TCC identity. The owner changes permissions through System Settings, never an agent and never a TCC database edit. Run every row, including a fresh authorization state on a clean test account when resetting the app's permission would disturb real work.

| State | Required observation | Check artifact |
|---|---|---|
| Both undecided | Microphone OS request first, system-audio OS request second. Hold each dialog open longer than probeSeconds and deviceAnswerMs. Microphone authorization has no driver deadline. A system open that expires while authorization is unresolved remains unresolved, keeps its one outstanding attempt and cleans up its late result; activation after the answer re-probes. It must never report denial or grant from that timeout. After a completed authorized open, the full configured probe interval occurs. No Settings card is in front of either dialog. | `_prive/capture/permission-fresh.md`: answer and first/last probe times, observed OSStatus |
| Mic denied, system allowed | Exactly one mic card, Settings opens the microphone pane, system-only Record works; no mic model gate or second request loop. | `_prive/capture/permission-mic-denied.md` |
| Mic allowed, system denied | Exactly one system card, mic-only Record works; capture must not present silence as proof of permission. Record the actual tap/create/start statuses and whether callbacks occur. | `_prive/capture/permission-system-denied.md` |
| Both denied | Two source-specific cards, no additional modal. Record saves its provisional note before attempted opens, closes resources, then removes that new note when neither opens. No orphan WAV folder. | `_prive/capture/permission-both-denied.md` |
| Permission granted in Settings | Return to Delia; didBecomeActive rechecks automatically. The card disappears on success and the source becomes eligible without Retry. Check both pane URLs and the printed manual paths. | `_prive/capture/permission-regrant.md` |
| Permission revoked | Revoke either permission while recording and while idle. The other source remains usable; returning to Delia updates availability, and the next Record does not falsely report the revoked source as permitted. | `_prive/capture/permission-revoke.md` |

**Acceptance stop:** if system denial yields a successful silent stream, or Start returns while its dialog still waits, the public-API implementation above has not met the permission requirement. Preserve the evidence, do not merge, and request a controller decision about a supported way to distinguish that state. No private TCC API, screen-capture permission, generated mouse/keyboard input or inferred grant from silent samples is an approved fallback. This was not testable without the owner's permission changes during drafting.

- [ ] **6. Run the app check with isolated data.** The owner first ensures permissions are granted to this app and no other Delia is running. The app writes its own result; no one deletes the owner's setup state. Start from the repository root:

```bash
mkdir -p _prive/capture/run-check
app=apps/mac/DerivedData/Build/Products/Debug/Delia.app
open -n "$app" --args -DeliaCheckData "$PWD/_prive/capture/run-check/data" -DeliaCaptureCheck "$PWD/_prive/capture/run-check/result.txt" -DeliaRunCheck "$PWD/_prive/capture/run-check/window.txt"
cat _prive/capture/run-check/result.txt
```

Expected: `PASS Record Stop note WAV close reopen` after the configured check deadline. A read before the app finishes may report file-not-found; wait for this one check, not a permanent polling agent. Any `FAIL` is a failure, not an optional hardware skip. The new note is processing, its end is within 500 ms of Record and neither WAV exceeds that end. The final transcript is intentionally absent.

Quit that test launch through its own menu as an owner action or an Apple-event `osascript -e 'quit app "Delia"'` (not keyboard/mouse input). Then `python3 apps/mac/scripts/instance-check.py` must still pass with the final shell. The instance check refuses if any Delia remains running.


- [ ] **7. Update current docs and commit.** In `docs/platforms/mac.md#setup-on-the-mac` replace “Two steps, both automatic” with two automatic checks plus two external permission probes; document first-launch ordering, activation recheck, manual Settings paths, denial evidence and localized usage descriptions. Under `#the-menu-bar-icon` extend the current Open/Quit-only menu. Under `#the-main-window` add Record/Stop, source status/levels/warnings and pending-transcription text, replacing “Home has no content after setup completes” and the obsolete no-recording/no-note-storage sentence. Keep Notes as its current placeholder page; no Pause UI, editor, transcript runner or export is implemented. Under Data folder describe the now-instantiated note store and launch recovery. Preserve every existing Speech baseline, Energy evidence, Speech reference accuracy and Speech bench measurements section, their measured SHAs and acceptance limits. Add capture measurements separately in Task 7.

Revise `#the-run-check`'s two-step setup expectation: completing os-version/disk-space no longer completes setup without both permission probes. Use the isolated-data app command from Step 6 for capture acceptance and keep `-DeliaRunCheck` for page/closed reports; remove the old claim that a second launch necessarily opens no window after only the automatic checks. The owner resolves permission dialogs; the check never answers one.

In `docs/specs/setup.md#steps`, replace the current Mac two-step paragraph and, under R14/R16, qualify the existing automatic retry controls as Windows and add the external Mac permission behaviour. In particular, specify two automatic steps (os-version, disk-space) and two external permission steps (mic-test, system-audio-test), with no dependencies. They take no automatic worker slot, remain waiting while the OS dialog or missing permission is unresolved, and become done only after the probe passes. A muted microphone remains unresolved and shows setup.fail.mic-muted; it is still available to Record. These external steps replace the automatic-step failure/retry presentation on Mac only. First-launch OS requests start automatically and in microphone-then-system order. Denial shows one Settings card per source; activation rechecks without a timer or Retry. Keep setup R13 scoped to usable, nonmodal setup. A blank first note is a separate Mac design requirement, not part of the current R13; neither it nor app model downloads is implemented here.

In recording's Rules, place the following paragraphs under R13 and under both R25/R30 (split the second paragraph by its named rule); retain the Windows text and do not duplicate rule labels:

```markdown
  Mac: R13 uses mach_continuous_time, which includes sleep. Each packet maps its host time with its own callback-arrival absolute/continuous pair. Invalid, future or over-latency host times use arrival time. Stop reads its tick before asynchronous work and saves stopSamples before teardown; every expected WAV is reconciled to that exact sample in Stop and crash recovery. endMs rounds the duration upward to the next millisecond. Signed packet positions trim the pre-Record prefix, including a packet which straddles Record.

  Mac: R25 and R30 depend only on storage and at least one audio source, never on model installation. The note is saved as recording before WAVs or devices open. One unavailable source produces a warning while the other records. If neither opens, close all resources and remove only the newly created, unstarted note. An existing editor note must be preserved when the note editor is introduced.
```

Document that `mayRecord` requires `.authorized`, unknown/not-determined is ineligible, `.unavailable` preserves prior authorization, and an outstanding probe holds its source lease through late cleanup, preventing all competing opens. Record rechecks eligibility; the shared lease also closes the race between an eligibility snapshot and the worker start. Document the implemented Settings URLs/manual paths, and `monitorIntervalMs` as recording status/level reporting only.

In recording's introduction replace “The Mac app has no recording or transcription pipeline” with its actual Record/Stop capture scope and no transcription runner; explicitly scope What the user sees, Pipeline order, Failure and privacy to Windows except for the Mac additions. In Code name RecordingController, CaptureSession, PermissionProbe and CaptureRunCheck. State that Stop persists exact stopSamples and rounded endMs before teardown, rejects stale status on both sides of suspension, and exposes processing ids without starting a decoder.

In overview's introduction, Mac modules table, dependency graph and I/O paragraph, update the app to DeliaCore/DeliaStore/DeliaAudio, keeping speech and bench unlinked; audio still does not depend on store or speech. In dependencies' Pin boundaries replace the app's old two-package dependency claim with its three product dependencies. Update repository's App/DeliaKit/scripts rows, add the controller/privacy generators, and name generated localized resources. In configuration's scope, recording.json row and bundle-consumer paragraph add the actual app/audio consumers; add CaptureRunCheck.swift as a mac-capture-checks.json reader. Stored user settings still has no Mac preference beyond setup state; a note's language field is not a newly implemented settings UI. In storage replace the “available package API” wording with the actual app recovery/Record/Stop consumers.

In hardware-tests' Mac capture checks section add the app run-check and permission matrix commands, noting no generated desktop input. In `docs/operations/build.md#mac` add the controller checker after the C checker and privacy-strings.py immediately before xcodegen, matching check-all.sh exactly. In build's Both apps paragraph and strings' Adding or changing a string, run `python3 apps/mac/scripts/privacy-strings.py` after accessor generation on Mac and before regenerating Xcode; the generator also updates project.yml. Describe NSMicrophoneUsageDescription/NSAudioCaptureUsageDescription and generated InfoPlist.strings in strings' Accessors section. Extend Mac's Build and run table with these commands. Regenerate the index, run `python3 tools/delia.py check`, `apps/mac/scripts/check-all.sh` and the instance check; all must exit 0. Commit `Connect Mac permissions and Record Stop to the note store` only with the owner matrix passing.

## Task 7 [Mac] + [Owner]: Hardware proof, scale and quiet power

**Rules restated:** hardware tests run only with DELIA_HW_TESTS=1 and must not silently pass when their sources/models are missing. afplay is a separate process because the system tap excludes Delia's process; playing the test tone/reference is permitted, changing system volume or generating input is not. A two-source test proves leading silence until a tone; Stop 0.2 s after Record proves click timing. R27 compares the captured system.wav with the same configured Parakeet Ultra engine on the original file and allows at most 0.03 extra WER. This test does not build the final transcript pipeline. Live latency and Stop-to-ready remain future transcription work. Large-library listing remains headers-only, with no index until measurements justify one. Quiet means all setup, capture and processing work is finished; there must be no wakeup from a Delia timer or worker.

**Files:** create `Tests/DeliaCaptureHardwareTests/CaptureHardwareTests.swift`, `Tests/DeliaStoreTests/NoteScaleTests.swift`; add the hardware test target to DeliaKit/Package.swift; update hardware-tests, Mac, recording, overview, repository and configuration docs/index. No app dependency on DeliaSpeech, no production downloader and no Windows edit.

- [ ] **1. Add the scale acceptance test, then establish its expected failure on the pre-headers implementation if one exists.** The current implementation's deterministic failing-first proof is Task 3's corrupted-body listing test: an eager full-note loader cannot list that header. The scale test itself is a measurement, not an excuse to fabricate a red result or weaken the limit.

`apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteScaleTests.swift`:

```swift
import DeliaCore
import DeliaStore
import Foundation
import Testing

// spec: note R7
@Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_SCALE_TESTS"] == "1"))
func tenThousandHeadersAndOneTwoHourNote() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    struct Limits: Decodable { let scaleNotes: Int; let scaleLines: Int; let scaleLineMs: Int; let scaleSeconds: Double }
    let limits = try JSONDecoder().decode(Limits.self, from: Data(contentsOf: root.appending(path: "shared/config/mac-capture-checks.json")))
    let capture = try JSONDecoder().decode(CaptureConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/recording.json")))
    let folder = root.appending(path: "_prive/capture/scale/" + UUID().uuidString)
    let store = try NoteStore(dir: DataDir.at(folder), headerLimit: capture.mac.headerLimitBytes)
    for index in 1...limits.scaleNotes {
        var note = try await store.create(startMs: Int64(index), title: "Synthetic", startLocal: "2026-11-04 10:00")
        note.header.status = .ready
        if index == limits.scaleNotes {
            let lines = (0..<limits.scaleLines).map { n in
                ["id": "l\(n)", "speaker": "me", "startMs": n * limits.scaleLineMs,
                 "endMs": (n + 1) * limits.scaleLineMs, "text": "Synthetic transcript line"] as [String: Any]
            }
            let body: [String: Any] = ["myNotes": "Synthetic notes", "speakers": [["id": "me", "name": "Synthetic speaker", "color": 0, "isMe": true]], "lines": lines]
            note.body = try JSONDecoder().decode(NoteBody.self, from: JSONSerialization.data(withJSONObject: body))
            note.header.endMs = note.header.startMs + Int64(limits.scaleLines * limits.scaleLineMs)
        }
        try await store.save(note)
    }
    let clock = ContinuousClock()
    let listStart = clock.now
    let list = try await store.list()
    let listDuration = listStart.duration(to: clock.now)
    #expect(list.notes.count == limits.scaleNotes && list.unreadable == 0)
    let readStart = clock.now
    let note = try await store.load(String(limits.scaleNotes))
    let readDuration = readStart.duration(to: clock.now)
    #expect(note.body.lines.count == limits.scaleLines)
    func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
    let result: [String: Any] = ["notes": limits.scaleNotes, "lines": limits.scaleLines,
        "listSeconds": seconds(listDuration), "readSeconds": seconds(readDuration)]
    try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]).write(to: folder.appending(path: "result.json"))
    #expect(seconds(listDuration) <= limits.scaleSeconds)
    #expect(seconds(readDuration) <= limits.scaleSeconds)
}
```

- [ ] **2. Add the hardware tests and target.**

`apps/mac/Packages/DeliaKit/Tests/DeliaCaptureHardwareTests/CaptureHardwareTests.swift`:

```swift
@testable import DeliaAudio
import DeliaCore
import DeliaSpeech
import DeliaStore
import Foundation
import Testing
import Darwin

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
private struct Checks: Decodable, Sendable {
    let delayedTeardownSeconds: Double
    let stopAfterSeconds: Double
    let stopLimitMs: Int64
    let pauseSeconds: Double
    let timeoutSeconds: Double
    let pollMs: Int
    let toneLeadSeconds: Double
    let toneSeconds: Double
    let toneTailSeconds: Double
    let toneHz: Double
    let toneAmplitude: Double
    let toneToleranceSeconds: Double
    let werMargin: Double
    let referenceWav: String
    let referenceText: String
}
private func config() throws -> (CaptureConfig, Checks) {
    let decoder = JSONDecoder()
    return (try decoder.decode(CaptureConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/recording.json"))),
        try decoder.decode(Checks.self, from: Data(contentsOf: root.appending(path: "shared/config/mac-capture-checks.json"))))
}
private func folder(_ name: String) throws -> URL {
    let url = root.appending(path: "_prive/capture/" + name + "-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url
}
private func appName() throws -> String {
    struct App: Decodable { let displayName: String }
    return try JSONDecoder().decode(App.self, from: Data(contentsOf: root.appending(path: "shared/config/app.json"))).displayName
}
private func play(_ url: URL) throws -> Process {
    let process = Process(); process.executableURL = URL(filePath: "/usr/bin/afplay"); process.arguments = [url.path]
    try process.run(); return process
}
private func wave(_ samples: [Float], to url: URL) throws {
    var data = Data("RIFF".utf8)
    func u32(_ v: UInt32) { data += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    func u16(_ v: UInt16) { data += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    u32(UInt32(36 + samples.count * 2)); data += Data("WAVEfmt ".utf8); u32(16)
    u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
    data += Data("data".utf8); u32(UInt32(samples.count * 2))
    for s in samples { u16(UInt16(bitPattern: Int16(max(-32768, min(32767, Int(s * 32768)))))) }
    try data.write(to: url)
}
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DELIA_HW_TESTS"] == "1"))
struct CaptureHardwareTests {
    // spec: recording R13 R15 R17 R25
    @Test func twoSourcesKeepSilenceBeforeTheExternalTone() async throws {
        let (config, checks) = try config(), dir = try folder("dual")
        try #require(await requestMicrophone())
        let clock = CaptureClock()
        let session = try CaptureSession(folder: dir, clock: clock, config: config, name: appName()) { _ in }
        try #require(await session.start())
        let initial = try await session.snapshot()
        try #require(initial.filter(\.connected).count == 2)
        try await Task.sleep(for: .seconds(checks.toneLeadSeconds))
        let tone = (0..<Int(checks.toneSeconds * Double(sampleRate))).map { n -> Float in
            let t = Double(n) / Double(sampleRate)
            return Float(checks.toneAmplitude * sin(2 * .pi * checks.toneHz * t))
        }
        let toneURL = dir.appending(path: "tone.wav"); try wave(tone, to: toneURL)
        let toneAt = clock.position(mach_continuous_time())
        let player = try play(toneURL)
        await Task.detached { player.waitUntilExit() }.value
        try #require(player.terminationStatus == 0)
        try await Task.sleep(for: .seconds(checks.toneTailSeconds))
        let click = mach_continuous_time()
        let result = try await session.stop(at: click)
        let system = try readWav(dir.appending(path: "system.wav"))
        let silentUntil = max(0, toneAt - Int(checks.toneToleranceSeconds * Double(sampleRate)))
        try #require(system.prefix(silentUntil).allSatisfy { $0 == 0 }, "close other sound sources before the test")
        try #require(system.contains { abs($0) > Float(checks.toneAmplitude / 10) })
        try #require(result.sources.allSatisfy { $0.info.received })
        for source in CaptureSource.allCases { try #require(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
        try Data("PASS two-source alignment\n".utf8).write(to: dir.appending(path: "result.txt"))
    }
    // spec: recording R13
    @Test func stopAtPointTwoSecondsEndsAtTheClick() async throws {
        let (config, checks) = try config(), dir = try folder("stop")
        try #require(await requestMicrophone())
        let clock = CaptureClock()
        let session = try CaptureSession(folder: dir, clock: clock, config: config, name: appName()) { _ in }
        await session.useClosing { handle in
            Thread.sleep(forTimeInterval: checks.delayedTeardownSeconds); handle.close()
        }
        let starting = Task { await session.start() }
        try await Task.sleep(for: .seconds(checks.stopAfterSeconds))
        let click = mach_continuous_time()
        let result = try await session.stop(at: click)
        try #require(await starting.value)
        try requireCaptured(result, at: clock.position(click))
        let endMs = (Int64(result.samples) * 1000 + Int64(sampleRate) - 1) / Int64(sampleRate)
        try #require(endMs <= checks.stopLimitMs)
        try #require(result.samples == clock.position(click))
        for source in CaptureSource.allCases { try #require(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
        try Data("PASS stop at click\n".utf8).write(to: dir.appending(path: "result.txt"))
    }
    // spec: recording R34 R36
    @Test func realDevicesPauseAndResumeOnTheSameTimeline() async throws {
        let (config, checks) = try config(), dir = try folder("pause")
        try #require(await requestMicrophone())
        let clock = CaptureClock(), session = try CaptureSession(folder: dir, clock: clock, config: config, name: appName()) { _ in }
        try #require(await session.start())
        try await Task.sleep(for: .seconds(checks.toneTailSeconds))
        let before = try await session.snapshot()
        try #require(before.allSatisfy { $0.connected && $0.packets > 0 })
        await session.pause()
        try #require(try await session.snapshot().allSatisfy { !$0.connected })
        let start = try await session.live(.system)
        try await Task.sleep(for: .seconds(checks.pauseSeconds))
        let paused = try await session.live(.system)
        try #require(paused.start + paused.samples.count > start.start + start.samples.count)
        await session.resume()
        let deadline = ContinuousClock.now + .seconds(checks.timeoutSeconds)
        var after = try await session.snapshot()
        while !after.allSatisfy({ $0.connected && $0.packets > 0 }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(checks.pollMs)); after = try await session.snapshot()
        }
        try #require(zip(before, after).allSatisfy { $1.connected && $1.packets > 0 && $1.generation > $0.generation })
        let click = mach_continuous_time(), result = try await session.stop(at: click)
        try requireCaptured(result, at: clock.position(click))
        for source in CaptureSource.allCases { try #require(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
        try Data("PASS real Pause Resume\n".utf8).write(to: dir.appending(path: "result.txt"))
    }
    // spec: recording R27
    @Test func loopbackWERIsWithinThreePointsOfTheSameEngineOnFile() async throws {
        let (config, checks) = try config(), dir = try folder("loopback")
        try #require(await requestMicrophone())
        let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: config, name: appName()) { _ in }
        try #require(await session.start())
        try #require(try await session.snapshot().first { $0.info.kind == .system }?.connected == true)
        let player = try play(root.appending(path: checks.referenceWav))
        await Task.detached { player.waitUntilExit() }.value
        try #require(player.terminationStatus == 0)
        try await Task.sleep(for: .seconds(checks.toneTailSeconds))
        _ = try await session.stop(at: mach_continuous_time())
        let modelRoot = try #require(ProcessInfo.processInfo.environment["DELIA_MODELS_DIR"])
        let speech = try SpeechConfig(json: Data(contentsOf: root.appending(path: "shared/config/speech.json")))
        let manifest = try ModelManifest(json: Data(contentsOf: root.appending(path: "shared/config/models-mac.json")))
        let variant = try #require(speech.parakeetVariant)
        let engine = try ParakeetEngine.load(modelsDir: URL(filePath: modelRoot), config: speech, manifest: manifest)
        try await warmUp(engine, minDecodeSamples: speech.minDecodeSamples(.parakeet))
        let reference = normalizedWords(try String(contentsOf: root.appending(path: checks.referenceText), encoding: .utf8))
        try #require(!reference.isEmpty)
        let fileRate = try await scoreFile(root.appending(path: checks.referenceWav), reference: reference, engine: engine)
        let capturedRate = try await scoreFile(dir.appending(path: "system.wav"), reference: reference, engine: engine)
        try #require(capturedRate <= fileRate + checks.werMargin)
        try JSONSerialization.data(withJSONObject: ["variant": variant.version, "set": variant.set,
            "fileWER": fileRate, "systemWER": capturedRate, "margin": checks.werMargin], options: [.sortedKeys])
            .write(to: dir.appending(path: "wer.json"))
    }
}
// The acceptance gate is shared with the deterministic failed-open regression below.
private func requireCaptured(_ result: CaptureResult, at samples: Int) throws {
    guard result.samples == samples, result.sources.count == CaptureSource.allCases.count,
          Set(result.sources.map { $0.info.kind }) == Set(CaptureSource.allCases),
          result.sources.allSatisfy({ !$0.info.devices.isEmpty && $0.info.received && $0.packets > 0 })
    else { throw CaptureRuleError.invalid }
}
private func scoreFile(_ url: URL, reference: [String], engine: some SpeechEngine) async throws -> Double {
    guard !reference.isEmpty else { throw CaptureRuleError.invalid }
    let words = try await transcribe(total: recordedSampleCount(url), with: engine,
        read: { try readWav(url, offset: $0, count: $1) })
    let hypothesis = normalizedWords(try #require(words).map(\.text).joined(separator: " "))
    return Double(wordDistance(reference, hypothesis)) / Double(reference.count)
}
private struct ScoringEngine: SpeechEngine {
    let chunkPlan = ChunkPlan(maxSamples: sampleRate, quietWindow: 1, search: 0)
    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        [TimedWord(text: "DON'T", start: offset, end: offset + 0.1)]
    }
}
// spec: recording R13 R25
@Test func precreatedSilentFilesDoNotSatisfyTheStopProof() {
    let sources = CaptureSource.allCases.map { SourceSnapshot(info: SourceInfo($0), connected: false, level: 0) }
    #expect(throws: CaptureRuleError.self) { try requireCaptured(CaptureResult(samples: 3200, sources: sources), at: 3200) }
}
// spec: speech R7 recording R27
@Test func loopbackScoringUsesTheSharedWordRules() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "score.wav")
    try wave(Array(repeating: 0.25, count: 1600), to: url)
    #expect(try await scoreFile(url, reference: normalizedWords("don t"), engine: ScoringEngine()) == 0)
}
// spec: recording R14 R27
@Test func loopbackScoringRejectsTheWrongWavFormat() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "wrong-format.wav")
    try wave(Array(repeating: 0.25, count: 1600), to: url)
    var data = try Data(contentsOf: url)
    data[22] = 2 // A stereo header must not be interpreted as mono samples.
    try data.write(to: url)
    await #expect(throws: CocoaError.self) {
        try await scoreFile(url, reference: normalizedWords("don t"), engine: ScoringEngine())
    }
}
```

Add this one entry to the existing targets array in DeliaKit/Package.swift, preserving every committed pin, product, target and platform:

```swift
.testTarget(name: "DeliaCaptureHardwareTests", dependencies: ["DeliaAudio", "DeliaStore", "DeliaSpeech", "DeliaCore"]),
```

Use the committed main contract above: `SpeechConfig(json:)`, `ModelManifest(json:)`, synchronous `ParakeetEngine.load`, then asynchronous `warmUp` at `speech.minDecodeSamples(.parakeet)`. Both decodes use that one instance and the reader-based `transcribe(total:with:read:)`. The selected variant and set come only from speech.json; the current selection is Ultra. Recheck these declarations if main changes before implementation, without changing model choice as part of capture. The capture test has no dependency on the bench executable or its private WAV validator.

```bash
swift test --package-path apps/mac/Packages/DeliaKit
```

Expected: all ordinary tests pass; the four CaptureHardwareTests tests and the scale test are reported skipped without their opt-in variables. A skip is not hardware acceptance.

```bash
mkdir -p _prive/capture
set -o pipefail
DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter 'twoSourcesKeepSilenceBeforeTheExternalTone|stopAtPointTwoSecondsEndsAtTheClick|realDevicesPauseAndResumeOnTheSameTimeline' 2>&1 | tee _prive/capture/tone-and-stop.txt
```

Expected: all three tests pass. No PASS artifact is written until every throwing assertion succeeds. Artifacts live under their generated `_prive/capture/dual-...` and `stop-...` and `pause-...` run folders: source WAVs and result.txt. If another application plays sound before the test tone, the leading-silence assertion fails; the owner makes the environment quiet and reruns it. Do not lower the assertion to hide competing audio.

- [ ] **3. Run R27 using the selected models already verified for main.** `DELIA_MODELS_DIR` names the models root containing the selected set directory, not the set directory itself. Derive the set from the committed config and use the existing hash-checking models tool (it skips matching local files, and downloads only missing/mismatched model files). No app download or call-audio transfer is involved.

```bash
: "${DELIA_MODELS_DIR:?Set DELIA_MODELS_DIR to the verified models root}"
export DELIA_MODELS_DIR
model_set=$(python3 -c 'import json; m=json.load(open("shared/config/speech.json"))["engines"]["mac"]; print(m["parakeetVariants"][m["parakeet"]["version"]]["set"])')
python3 tools/delia.py models "$model_set" --dir "$DELIA_MODELS_DIR" --manifest shared/config/models-mac.json
mkdir -p _prive/capture
set -o pipefail
DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter loopbackWERIsWithinThreePointsOfTheSameEngineOnFile 2>&1 | tee _prive/capture/loopback.txt
```

Expected: the test passes and `_prive/capture/loopback-.../wer.json` records the configured variant/set (currently ultra/parakeet-ultra-coreml), fileWER, systemWER and margin 0.03. Both WAVs remain local for inspection. No claim about live latency, diarization, transcript lines or Stop-to-ready follows from this result.

- [ ] **4. Measure 10,000 headers and a two-hour note.** Fixture generation is outside the measured region; list and selected-note load are timed separately. Run it once to establish the baseline; do not add an index without this evidence.

```bash
set -o pipefail
DELIA_SCALE_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter tenThousandHeadersAndOneTwoHourNote 2>&1 | tee _prive/capture/scale.txt
```

Expected: the test writes `_prive/capture/scale/<run UUID>/result.json`, with notes=10000 and lines=14400. Each measured operation is at most the configured 1 second. A failure requires a measured storage improvement or an explicit owner-approved baseline revision, not a silent limit increase. These are store timings; the actual notes-list rendering measurement belongs with the app UI.

- [ ] **5 [Owner]: Perform the unplug, AirPods and sleep checks from Task 5.** Their three named Markdown artifacts must contain observed results, not unchecked instructions. Record both sources' WAV sample counts, the warning kinds, the devices/rates involved and whether Stop cancelled recovery. Do not claim these passed merely because the tap probe passed.

- [ ] **6 [Mac]: Take CPU snapshots without privilege.** With the final app quiet, no capture/probe/processing task, no scheduled run check, and no other Delia, run this three times on battery. Each command is an owner-started measurement interval, not an idle product timer:

```bash
mkdir -p _prive/capture/power
pid=$(pgrep -x Delia)
test "$(printf '%s
' "$pid" | wc -l | tr -d ' ')" = 1
quiet_samples=$(python3 -c 'import json; print(json.load(open("shared/config/mac-capture-checks.json"))["quietSamples"])')
quiet_seconds=$(python3 -c 'import json; print(json.load(open("shared/config/mac-capture-checks.json"))["quietIntervalMs"] / 1000)')
for run in 1 2 3; do
  top -l "$quiet_samples" -s "$quiet_seconds" -pid "$pid" -stats pid,cpu,time,idlew > "_prive/capture/power/quiet-$run-top.txt"
done
```

Expected: three 10-minute top artifacts. The app PID remains the same and CPU time is recorded before/after. This is not by itself proof that all wakeups were system-notification-driven. An agent running these long commands must use yielding process tools and continue progress updates; never block the conversation for ten minutes.

- [ ] **7 [Owner only]: Attribute quiet wakeups.** The owner runs these commands in a terminal with their normal privilege flow; no agent runs sudo or answers its prompt:

```bash
mkdir -p _prive/capture/power
quiet_samples=$(python3 -c 'import json; print(json.load(open("shared/config/mac-capture-checks.json"))["quietSamples"])')
quiet_interval_ms=$(python3 -c 'import json; print(json.load(open("shared/config/mac-capture-checks.json"))["quietIntervalMs"])')
for run in 1 2 3; do
  sudo powermetrics --samplers tasks --show-process-samp-norm -i "$quiet_interval_ms" -n "$quiet_samples" > "_prive/capture/power/quiet-$run-powermetrics.txt"
done
```

Expected: three real captures with Delia task samples. The owner inspects any Delia wakeups and, if needed, records a System Trace in Instruments to attribute them. Every wakeup caused by Delia's own timer/worker fails the quiet gate; notifications are reported separately. Missing task samples or an unidentifiable source of wakeups is incomplete evidence, not a zero.

Write `_prive/capture/power/summary.md` with the three CPU-time deltas, three idle-wakeup observations, the median, system-notification attribution, OS/build/configuration and whether each pass was quiet. Put the actual measured baseline and artifact paths into the Mac doc. The owner collects the wakeup evidence; the implementation need not and must not install a privileged helper. One-hour processing/engine energy comparisons remain in the speech/pipeline work.


- [ ] **8. Update the hardware catalog and commit.** Add source paths to its scope line, and merge these rows into the Mac capture checks section created in Task 5 (update the app/owner rows already added, rather than duplicating them). Retain the existing four-column Windows/speech table and every bench/meeting/energy recipe. The capture table has its own four columns:

| Test | Opt-in and prerequisite | What it proves | Output |
|---|---|---|---|
| twoSourcesKeepSilenceBeforeTheExternalTone | DELIA_HW_TESTS=1; both source permissions; quiet playback | both sources, external tone, leading system silence and equal Stop length | `_prive/capture/tone-and-stop.txt`, dual run folder |
| stopAtPointTwoSecondsEndsAtTheClick | DELIA_HW_TESTS=1; permission decisions already resolved | Actual sources opened and supplied packets; exact Stop sample survives configured delayed teardown | stop run folder |
| realDevicesPauseAndResumeOnTheSameTimeline | DELIA_HW_TESTS=1; both permissions | successful closes/reopens, new generations with actual packets, live pause silence and exact Stop | pause run folder |
| loopbackWERIsWithinThreePointsOfTheSameEngineOnFile | DELIA_HW_TESTS=1; DELIA_MODELS_DIR; selected speech engine | system capture WER within 3 percentage points of file decode | loopback log and wer.json |
| tenThousandHeadersAndOneTwoHourNote | DELIA_SCALE_TESTS=1; local synthetic data | headers-only store list and one full note under their targets | scale log and result.json |
| App Record/Stop | Debug launch argument; isolated data; owner-resolved permissions | actual controller, note, WAVs, close/reopen | run-check/result.txt |
| Single instance | no running Delia; instance-check.py | actual second-process exit/focus/no data access | instance result.json |
| Permission matrix | owner only | fresh/deny/regrant/revoke and probe timing | permission Markdown artifacts |
| Unplug / AirPods / sleep | owner only | recovery and continuous timeline on actual devices | manual Markdown artifacts |
| Quiet power | three 10-minute runs on battery; sudo only by owner | CPU baseline and no self-driven idle wakeup | power captures and summary.md |

In Mac docs add a **Capture acceptance** section with actual gate outcomes and scale/quiet-power baselines, preserving all measured speech sections. Do not fill measurements with predicted numbers. In recording R27 add a Mac paragraph explicitly limiting this proof to captured-system-WAV versus file WER; it does not prove the Windows rule's saved transcript, live lines or note-pipeline completion. In overview's Mac modules table describe DeliaCaptureHardwareTests as a nonshipping test target, with test-only dependencies on DeliaAudio/DeliaStore/DeliaSpeech/DeliaCore; app dependencies remain core/store/audio. Update repository's DeliaKit row and configuration's mac-capture-checks.json consumers. No new Sources target is introduced in this task. Regenerate docs, then run `python3 tools/delia.py check` and `apps/mac/scripts/check-all.sh`; both must pass before the commit. Commit `Verify Mac capture on hardware and record its baseline` only after the required measurements/checks are real.

## Task 8 [Mac] + [Owner]: Verify current interfaces and finish the branch

**Rules restated:** no macOS CI substitutes for local checks. The controller owns reviews. Preserve semantic, real-time ownership and cancellation evidence alongside compilation. No Windows changes. No remaining unproved required hardware gate. No deployment, transcription implementation or new product feature enters this finish. The feature branch is merged with --no-ff and deleted on both sides immediately after the main push.

- [ ] **1. Describe the current consumers and interfaces in the docs.**

In storage/Mac docs, record these seams:

| Consumer | Current interface |
|---|---|
| RecordingController launch recovery | NoteStore.recover(length:reconcile:) returns persisted processing ids/endMs only after exact sample reconciliation; it starts no decoder. Missing expected audio is failed and participation is preserved. |
| Capture audio reader | CaptureSession.live(source) returns an absolute sample-offset LiveSlice bounded to keepSeconds, including confirmed disconnected/paused/final silence. |
| Note mutations | load/update/saveReadyThenSweep form the serial mutation boundary; saveReadyThenSweep saves before retention and returns affected ids. |
| Record/Stop app | Record creates a new note; participate enrolls a source before capture starts; Stop saves exact stopSamples before teardown. The app has no note editor or transcript runner. |
| Capture pause | CaptureSession.pause/resume keep the note id and continuous origin; devices and listeners close during pause. The controller exposes this capture interface without Pause/Resume UI. |
| Capture status | CaptureSnapshot contains recording id, generation, sequence and source snapshots (source generation, packets, connected, level, devices, received, peak and bounded warnings). Both store and controller reject stale status; level updates never request list(). |


Document that malformed-body discovery is deferred to selection (header-only tradeoff), the note's higher-version handling, the recorded-source definition and owner-only permission/hardware limitations. Keep the Mac format separate from Windows.

- [ ] **2. Run all required checks on the final tree.**

```bash
mkdir -p _prive/capture
set -o pipefail
python3 tools/delia.py check
apps/mac/scripts/check-all.sh 2>&1 | tee _prive/capture/check-all.txt
python3 apps/mac/scripts/instance-check.py
git diff --exit-code main -- apps/windows
git diff --check
```

Expected: all exit 0. Repeat the app capture run check and required hardware tests when their code has changed since the recorded passing run. No need to rerun unrelated long measurements absent a relevant change. The baseline must correspond to the reviewed code.

- [ ] **3. Remove the temporary plan on the feature branch once it has been carried out.** Remove only this plan, update `plans/README.md` so it has no dangling entry, and preserve every other plan, including locally excluded drafts. `python3 tools/delia.py check`, `apps/mac/scripts/check-all.sh` and `git diff --check` must pass before the cleanup commit. Commit `Remove the completed Mac capture plan`. This cleanup is part of the feature's history; no orphan cleanup branch remains.

- [ ] **4. Merge, verify and immediately delete the feature branch.** The owner's brief authorizes this later delivery sequence; none of it is run while drafting. Abort rather than force-pushing if main or origin has advanced incompatibly. If a merge changes code, rerun the affected evidence before pushing.

```bash
git push -u origin mac/phase-1-capture
git switch main
git pull --ff-only
git merge --no-ff mac/phase-1-capture -m "Merge Mac capture and note storage"
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git push origin main
git branch -d mac/phase-1-capture
git push origin --delete mac/phase-1-capture
git rev-parse HEAD
git ls-remote origin refs/heads/main
git branch --list mac/phase-1-capture
git ls-remote --heads origin mac/phase-1-capture
git status --short
```

Expected: the local HEAD and origin/main SHA match; local/remote feature-branch queries print nothing; status is clean. The merge commit has two parents. No branch is left behind, no force push, no deployment.

- [ ] **5. Report the final state.** State the merged SHA, local checks, actual hardware/permission/power outcomes and the implemented consumer interfaces. If any required acceptance step is still open, do not mark this plan complete or delete it, and do not merge. The current drafting report must instead distinguish compiled/run probes from these future checks.

