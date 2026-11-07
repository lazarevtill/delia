# Delia Mac Phase 1: the app implementation plan

> For the implementer: follow the checked steps in order using the repository's docs and tools. This is a plan, not permission to execute it during drafting. No skill or subagent is required or used.

**Goal:** The Mac app becomes usable end to end: a notes list grouped by day, the note as a document with My notes and the transcript, Pause and Resume, Markdown export, the notch island with the mascot, the menu bar states, a global Record/Stop shortcut, the first run of design §12 with launch at login, and a UI check that sends no desktop input.

**Architecture:** `DeliaCore` gains the Markdown export and the day grouping, pure and fixture-replayed. `DeliaStore` gains draft notes. The app owns everything visible: `NotesLibrary` (headers only, one selected note), `NotePage` and `TranscriptView` over plan 3's `TranscriptModel`, `IslandController` over a non-activating `NSPanel`, `MascotView` from the brand SVGs, `HotKey` over `RegisterEventHotKey`, `LaunchAtLogin` over `SMAppService`, and `UIRunCheck`. Views read `@Observable` state on the main actor and never hold a transcript the model does not hold. No new third-party dependency.

**Tech Stack:** the installed Xcode, Swift tools floor 6.4, Swift 6 strict concurrency, SwiftUI, AppKit, Carbon HIToolbox (hot keys only), ServiceManagement, CoreGraphics, Swift Testing, XcodeGen 2.46.0 as pinned. Every dependency is a stable release at least 14 days old, exactly pinned; FluidAudio 0.18.2 is the only exception. This plan adds no package.

**Spec:** `plans/delia-mac-design.md` §§6, 7, 8, 9 and 12 win for the Mac; `docs/specs/note.md` (Mac envelope, `myNotes`, R4, R9), `docs/specs/recording.md` (R25 Mac, R26, R28, R30 Mac, R34 follow rule, R35, R36), `docs/specs/setup.md` (R13, R14), `docs/brand/colours.md`, `identity.md`, `motion.md`. The owner decisions in the brief of 2026-11-06 supersede older shared wording.

**Status:** draft of 2026-11-06, written against `mac/phase-1-capture` at `f3cd812` (plan 2, PR 16) and the plan-3 interfaces named below, which are read from `plans/2026-11-05-phase-1-mac-transcription.md` on `mac/phase-1-transcription` and listed as "from plan 3". Implementation starts after plan 3 has merged; every "from plan 3" name is verified against `main` first (Task 0). What was compiled and run, and nothing more: in scratch copies made with `git archive` of `f3cd812` and of plan 3's branch head `00ee12d` (DeliaCore changes only; plan 3 is at its Task 3), with plan 3's `LiveRules.swift`, `TranscriptModel.swift`, `Progress.swift` (plus plan 4's one-line `clear()`), its `RunToken`/`RunPurpose` store types and its v2 header fields taken verbatim from its plan text into a scratch `DeliaNotes` module, so every view compiles against the real `TranscriptModel`, `ProgressModel`, `RunProgress`, `ViewportAnchor` and `FollowAction` with `import DeliaNotes` kept. Two pieces could not be built from plan 3's text alone and were scratch copies carrying its names and the members this plan uses: `TranscriptionCoordinator` (its real one needs the decoder pool) and `TranscriptionApp` (its real initializer takes the models folder and six configs); `HostRuntime.swift` in Task 3 builds the real one. With that, every task's cumulative controller-host inventory (Tasks 2 to 9, in commit order) compiled and its tests passed, 28 in all at Task 9. Not compiled: `DeliaApp.swift` (`make()`, the delegate, the bridges) and `UIRunCheck.swift`, which need the real runtime; the UI check itself has not run; Task 0 compiles everything against the merged modules before any task starts. The export fixtures replayed byte for byte in DeliaCore; the Markdown export replays all three export fixtures byte for byte; the mascot reader parses the three brand files; the island panel appeared on the notched built-in display, hid itself after `readyHideMs` and wrote its own image and accessibility tree; the hot key registered; `SMAppService.mainApp.status` was read (never registered) from an unbundled executable; the settings file round-tripped.

## Global Constraints

- All implementation, checks, UI checks and measurements run on the owner's MacBook. No macOS CI, no sudo by an agent ever, no keyboard or mouse input to the desktop ever, no XCUITest, no answering of system dialogs, no secrets, no telemetry, nothing sent off the computer. Every task restates this.
- Every dependency, toolchain and action is the latest stable release at least 14 days old, checked upstream and pinned exactly; FluidAudio 0.18.2 is the only exception. This plan adds none.
- Main moved after this plan was drafted: Windows took note R10–R14 (versions 1–3, My notes, drafts), recording R36–R37 and setup R17–R19, and plan 3 takes Mac setup R20–R21. Task 0 renumbers every new Mac rule this plan adds to the next free number in its spec (note R15+, recording R38+), keeps Windows rules as they are, and retags the `spec:` markers to match.
- Implementation branch `mac/phase-1-app`, from `main` after plan 3's merge. Small imperative commits, no trailers, never `--no-verify`, never a force push. Finish with `--no-ff` through a pull request, push `main`, then delete the branch locally and on origin (Task 9).
- Identity `cloud.lazarev.delia`, display name `Delia`, from the bundled `shared/config/app.json`. Data in `~/Library/Application Support/cloud.lazarev.delia/`; this plan adds `settings.json` there. macOS 26.0+, Apple Silicon only. Nothing in `apps/windows/` changes.
- Nothing hardcoded: the presence timings are `shared/config/presence.json`, the default shortcut `shared/config/shortcuts.json`, the UI-check limits `shared/config/mac-capture-checks.json`, the colours `shared/brand/tokens/delia-colours.json`, the mascot `shared/brand/mascot/*.svg`, all bundled through `project.yml` straight from `shared/`. Layout sizes in points live in the views.
- Every visible string is a literal generated accessor from `shared/strings/catalog.json`, English and Russian, Mac-only entries scoped `"platforms": ["mac"]` so the Windows outputs do not change. Regenerate with `python3 tools/delia.py strings`; never hand-edit `Strings.swift`.
- Logging: `os.Logger`, subsystem the bundle identifier, codes and counts only, `.public`. No titles, note text, paths, URLs or raw error descriptions.
- Quiet means quiet: at rest no timer runs. The only schedules this plan adds run while recording and visible (the island's level read every `levelIntervalMs`, the mascot's wave at `waveFps`, the elapsed-time tick, one blink at a time), while the ready animation plays, and while the editor's autosave is pending. Hiding the island removes its view tree.
- Nothing starts without a click (R26): Record, Pause, Resume, Stop, Export, Open, Retry and Re-transcribe are buttons, menu items or the user's shortcut. Launch at login, on by default, is the one registration without a click, and it happens once, after setup completes, never again once the user turns it off.
- Live decoding runs only while a live view is visible: the app sends `TranscriptionApp.setLiveViewVisible(_:)` (from plan 3) the OR of "the recording note's transcript inspector is on screen" and "the island's hover card is on screen". Opening the window or selecting a note alone is not live demand.
- The list holds headers only (`ListedNote`); the full note is read on selection; the day grouping is computed once per change; level ticks never touch the list; no index file.
- The Mac note stays the Mac envelope; `myNotes` is plain text. A draft note (created by New note or the first launch) is `status: ready` with no recorded source, no speakers and no lines; Record attaches to it. Windows has no draft notes and does not change.
- A failing test precedes each implementation change. Swift Testing, `// spec: <spec> R<n>` tags. The app controllers are tested in the isolated host `apps/mac/scripts/check-capture-controller.py` builds, by extending its file inventory, never a new app module.
- Every behavioural commit lands with current-state docs: `# Title`, one scope line naming real code paths, no plans, no history. Regenerate `docs/README.md` with `python3 tools/delia.py docs --write`.
- Before every commit, including docs and the merge: `python3 tools/delia.py check` and `apps/mac/scripts/check-all.sh` both pass.
- LF everywhere. Check artifacts go only under the git-ignored `_prive/`.

## Review Focus

1. **Nothing runs at rest:** `recordingWinsOverReadyAndANewRecordingResetsItsScreen`, `liveVisibilityIsTheOrOfInspectorAndHoverCardWhileTheWindowIsOnScreen`, and the owner's 10-minute quiet measurement with the window closed and the island hidden.
2. **The reader keeps their place:** `viewportAnchorsByTimeAndOffsetAndFollowsOnlyFromTheBottom`, and the UI check's scroll steps through the app's own `TranscriptViewport`.
3. **No note is lost:** `recordAttachesToTheOpenDraftRevertsItAndPauseWinsOverResume`, `autosaveAcknowledgesOnlySuccessfulRevisionsAndKeepsFailedText`, `exportWritesASnapshotThroughATempAndReportsAFailedOverwrite`.
4. **Precedence and ownership on the island:** `recordingWinsOverReadyAndANewRecordingResetsItsScreen`, `islandRendersWithTheMaterialAndWithTheOpaqueFallback`, the owner's full-screen Zoom, Stage Manager and second-display checks.
5. **The first run of §12:** `newNoteIsADraftAtTheFrontAndStaysTheRecordTargetFromHome`, `launchAtLoginRegistersOnceReconcilesStatusAndNeverAfterRevocation`, the owner's clean-account run.

## Prerequisite contracts

The base is `main` after plan 3 merges. These names are consumed as plan 3 defines them; Task 0 verifies each with `grep` before any code is written and stops on a mismatch.

| From plan 3 | Used here as |
|---|---|
| `AppRuntime.shared.transcription: TranscriptionApp` with `transcript: TranscriptModel`, `progress: ProgressModel`, `availability: [String: Bool]`, `atBottom: Bool`, `anchor: ViewportAnchor?`, `select(_ note: StoredNote)`, `setLiveViewVisible(_:)`, `coordinator: TranscriptionCoordinator` | the note page's model, the live-visibility input, selection |
| `TranscriptModel`: `noteID`, `lines: [NoteLine]`, `speakers: [NoteSpeaker]`, `follow: FollowAction`, `followRevision: Int`, `transcriptionPending: Bool`, `failureCode: String?`; `apply(_:stamp:wasAtBottom:anchor:)`, `select(_:)` | `TranscriptView` follows `follow` on each `followRevision`; the UI check drives `apply` with synthetic lines |
| `ProgressModel.value: RunProgress?` with `stage: PipelineStage`, `completed`, `total` | the progress line |
| `FollowAction` (`.none`, `.bottom`, `.anchor(lineID:offset:)`), `ViewportAnchor(timeMs:offset:)` (DeliaCore) | the follow rule |
| `TranscriptionCoordinator.setLanguage(id:to:) async throws`, `accept(id:purpose:) async throws`, `RunPurpose.retry`, `.retranscribe(MeetingLanguage)` | the language picker, Retry, Re-transcribe |
| `RecordingController.capturePaused: (Bool) -> Void`, `explicitlyPaused`, `pauseForCheck()`, `resumeForCheck()`, `captureStarted`, `captureEnded`, `captureFinished`, `recovered`; `TranscriptionSlice` | `pause()`/`resume()` own `pauseState` and call plan 3's hooks; the check entry points route through them; the island reads a `RecordingSummary` keyed by the recording id, never the selected note's model |
| `TranscriptionApp.receive(_ note: StoredNote)` (private) | Task 3 adds a `noteSaved` hook next to it; the recording controller publishes its own durable changes through `noteChanged`, so the library and the island never list the folder |
| `shared/config/transcription-mac.json`, `model-steps-mac.json`, `project.yml` resource and `DeliaNotes` dependency | unchanged; `project.yml` only gains resources here |

If plan 3 merged with different names, the implementer updates this table in the first commit and keeps the behaviour.

### Checks at each implementation commit

The docs checker's module count is plan 3's final count; this plan adds no module directory. `check-all.sh` keeps its nonzero-test guards. Tasks 1–8 each end with both checks green; Task 9 adds the UI check and the scale measurement before the merge.

| Task | What the two checks must see |
|---|---|
| 0 | the plan-3 names above present on `main` |
| 1 | three new DeliaCore tests green; the export fixtures replayed; the new configs documented |
| 2 | the controller host green with the draft, publication and Pause tests; store tests green |
| 3 | the library, feed and observation tests green; the first real note page; the instance check expects `note` |
| 4 | the note page tests green; Markdown export documented in `note.md` Code |
| 5 | the hot key and settings tests green; `settings.json` in `storage.md` |
| 6 | the mascot reader tests green; `identity.md` and `motion.md` state what the app draws |
| 7 | the island tests green; design §6 behaviour in `docs/platforms/mac.md` |
| 8 | the launch-at-login tests green; `setup.md` §12 lines current |
| 9 | the UI check PASS artifact on a synthetic runtime, the list and note timings, both checks after the final staged changes and on the merge tree |

## Task 0 [Mac]: Rebase on plan 3 and compile the host against the real modules

**Rules restated:** plan 4 runs only after plan 3 has merged into `main`; no stand-in may shadow a real type; every host file compiles against the real `DeliaNotes`, `DeliaStore` and `DeliaSpeech` before Task 1; name drift is fixed here, not later. 14-day rule (FluidAudio 0.18.2 the only exception), no sudo, no desktop input.

- [ ] **0. Compile every host file of this plan against the merged modules.** Branch from `main` after plan 3's merge commit. Put the plan's app files (every `apps/mac/App/**/*.swift` this plan creates, in their final form, plus `apps/mac/AppTests/*.swift` and `HostRuntime.swift` with plan 3's real `TranscriptionApp` initializer) into a throwaway copy of the host package that `check-capture-controller.py` builds, linking `DeliaCore`, `DeliaStore`, `DeliaAudio`, `DeliaNotes`, `DeliaSpeech` and `DeliaNet`, with `shared/config/{recording,setup,presence,shortcuts,speech,models-mac,transcription-mac,net,storage,model-steps-mac}.json`, `shared/brand/tokens/delia-colours.json` and the three mascot SVGs copied under `shared/`. Every name in the table above must resolve; a mismatch is corrected in the table and in the affected file before Task 1, in a commit `Align the Mac app plan with the merged transcription names`. Nothing else starts until this build and its tests are green.

- [ ] **1. Branch and verify the plan-3 names.**

```bash
git switch main && git pull --ff-only && git switch -c mac/phase-1-app
grep -n 'func setLiveViewVisible\|var atBottom\|var anchor\|func select(_ note' apps/mac/App/TranscriptionApp.swift
grep -n 'followRevision\|transcriptionPending\|public func apply' apps/mac/Packages/DeliaKit/Sources/DeliaNotes/TranscriptModel.swift
grep -n 'public enum RunPurpose\|public func setLanguage\|public func accept(id' apps/mac/Packages/DeliaKit/Sources/DeliaStore/*.swift apps/mac/App/*.swift apps/mac/Packages/DeliaKit/Sources/DeliaNotes/*.swift
grep -n 'var capturePaused\|func pauseForCheck\|func resumeForCheck' apps/mac/App/RecordingController.swift
python3 tools/delia.py check && apps/mac/scripts/check-all.sh
```

Expected: every grep prints at least one line; both checks exit 0. A missing name stops the plan until the table above is corrected.

## Task 1 [Mac]: Markdown export, day groups, presence and shortcut settings

**Rules restated:** the export is note R4 byte for byte, replayed from `shared/fixtures/note/export/`; the file name rule and `Delia notes.md` fallback are the spec's; no clock in `DeliaCore`; timings in `shared/config/`; strings in the catalog, Mac-scoped. Dependencies at least 14 days old (FluidAudio 0.18.2 the only exception); no sudo; no desktop input.

**Files:** create `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Markdown.swift`, `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/ExportTests.swift`, `shared/config/presence.json`, `shared/config/shortcuts.json`, `apps/mac/App/Presence.swift`; update `docs/specs/note.md`, `docs/architecture/configuration.md`, `docs/README.md` (generated).

**Interfaces — Consumes:** `NoteSpeaker`, `NoteLine` (DeliaCore). **Produces:** `markdownExport(title:startLocal:startMs:endMs:myNotes:speakers:lines:labels:)`, `ExportLabels` (`transcript`, `minutes`, `myNotes`), `clockText(_:)`, `exportFileName(_:fallback:)`, `DayGroup`, `groupByDay(_:)`, `PresenceConfig`, `BrandColours`, `hexColor(_:)`.

- [ ] **1. Write the failing export test.** The export fixtures name Windows note files; the test decodes only the fields the export needs with a test-local decoder, so the Mac codec never reads the Windows format and `pending.json` stays as it is (`note: ["mac"]`, because the Mac does not replay the full family).

`apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/ExportTests.swift`:

```swift
import DeliaCore
import Foundation
import Testing

// The Windows note schema's export inputs; the Mac codec never reads these files, this test does.
private struct WindowsNote: Decodable {
    struct Speaker: Decodable { let id: String; let name: String }
    struct Line: Decodable { let id: String; let speaker: String; let startMs: Int64; let endMs: Int64; let text: String }
    let title: String; let startMs: Int64; let endMs: Int64?; let startLocal: String; let myNotes: String
    let speakers: [Speaker]; let lines: [Line]
}
private struct ExportCase: Decodable {
    struct Labels: Decodable { let transcript: String; let minutes: String; let myNotes: String }
    let rules: [String]; let note: String; let labels: Labels; let markdown: String
}
private let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appending(path: "shared/fixtures/note")

// spec: note R4
@Test func markdownExportReplaysEveryFixtureByteForByte() throws {
    let folder = fixtures.appending(path: "export")
    let cases = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.sorted()
    #expect(cases.count >= 3)
    for name in cases {
        let decoder = JSONDecoder()
        let c = try decoder.decode(ExportCase.self, from: Data(contentsOf: folder.appending(path: name)))
        #expect(c.rules == ["R4"])
        let note = try decoder.decode(WindowsNote.self, from: Data(contentsOf: fixtures.appending(path: c.note)))
        let expected = try String(contentsOf: fixtures.appending(path: c.markdown), encoding: .utf8)
        let out = markdownExport(title: note.title, startLocal: note.startLocal, startMs: note.startMs, endMs: note.endMs, myNotes: note.myNotes,
            speakers: note.speakers.map { NoteSpeaker(id: $0.id, name: $0.name, color: 0, isMe: $0.id == "me") },
            lines: note.lines.map { NoteLine(id: $0.id, speaker: $0.speaker, startMs: $0.startMs, endMs: $0.endMs, text: $0.text) },
            labels: ExportLabels(transcript: c.labels.transcript, minutes: c.labels.minutes, myNotes: c.labels.myNotes))
        #expect(out == expected, "\(name)")
    }
}

// spec: note R4
@Test func exportFileNameKeepsLettersDigitsAndHyphens() {
    #expect(exportFileName("Release planning: v1.2 / final!", fallback: "Delia notes") == "Release planning v1 2 final.md")
    #expect(exportFileName("  ···  ", fallback: "Delia notes") == "Delia notes.md")
    #expect(exportFileName("Встреча · 2025-11-02", fallback: "Delia notes") == "Встреча 2025-11-02.md")
    #expect(clockText(75000) == "1:15" && clockText(3725000) == "1:02:05")
}

@Test func dayGroupsKeepListOrderAndJoinEveryNoteOfADay() {
    let groups = groupByDay([("3", "2026-11-06 10:00"), ("2", "2026-11-06 09:00"), ("1", "2026-11-05 23:59"), ("0", "2026-11-06 08:00")])
    #expect(groups == [DayGroup(day: "2026-11-06", ids: ["3", "2", "0"]), DayGroup(day: "2026-11-05", ids: ["1"])])
    #expect(groupByDay([]).isEmpty)
}
```

```bash
swift test --package-path apps/mac/Packages/DeliaCore --filter 'markdownExport|exportFileName|dayGroups'
```

Expected red: `error: cannot find 'markdownExport' in scope` (and the other three names).

- [ ] **2. Add the rules.**

`apps/mac/Packages/DeliaCore/Sources/DeliaCore/Markdown.swift`:

```swift
import Foundation

/// The words the export needs in the user's language (docs/specs/note.md, Markdown export).
public struct ExportLabels: Sendable, Equatable {
    public var transcript: String
    public var minutes: String
    public var myNotes: String
    public init(transcript: String, minutes: String, myNotes: String) { self.transcript = transcript; self.minutes = minutes; self.myNotes = myNotes }
}

/// `m:ss` under an hour, `h:mm:ss` from one hour (75000 → "1:15", 3725000 → "1:02:05").
public func clockText(_ ms: Int64) -> String {
    let s = ms / 1000
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

// spec: note R4
public func markdownExport(title: String, startLocal: String, startMs: Int64, endMs: Int64?, myNotes: String,
                           speakers: [NoteSpeaker], lines: [NoteLine], labels: ExportLabels) -> String {
    var out = "# " + title + "\n\n"
    let minutes = max(1, (((endMs ?? startMs) - startMs) + 30000) / 60000)
    out += "_" + startLocal + " · " + String(minutes) + " " + labels.minutes + "_"
    if !speakers.isEmpty { out += "\n\n_" + speakers.map(\.name).joined(separator: ", ") + "_" }
    out += "\n"
    // My notes from the start of their first line with a non-whitespace character, right-trimmed; blank lines inside
    // and the first line's indent are kept.
    let rows = myNotes.split(separator: "\n", omittingEmptySubsequences: false)
    let notes = String(rows.drop(while: { $0.allSatisfy(\.isWhitespace) }).joined(separator: "\n").reversed().drop(while: \.isWhitespace).reversed())
    if !notes.isEmpty { out += "\n## " + labels.myNotes + "\n\n" + notes + "\n" }
    if !lines.isEmpty {
        let names = Dictionary(speakers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        out += "\n## " + labels.transcript + "\n\n"
        out += lines.map { "**" + (names[$0.speaker] ?? $0.speaker) + "** (" + clockText($0.startMs) + "): " + $0.text }
            .joined(separator: "\n\n")
        out += "\n"
    }
    return out.split(separator: "\n", omittingEmptySubsequences: false)
        .map { line in String(line.reversed().drop(while: \.isWhitespace).reversed()) }
        .joined(separator: "\n")
}

/// The file name Export suggests: letters, digits and hyphens kept, every other character a space, spaces collapsed
/// and trimmed, then `.md`; an empty result is the fallback name plus `.md`.
public func exportFileName(_ title: String, fallback: String) -> String {
    let kept = title.map { $0.isLetter || $0.isNumber || $0 == "-" ? String($0) : " " }.joined()
    let words = kept.split(separator: " ", omittingEmptySubsequences: true)
    let name = words.joined(separator: " ")
    return (name.isEmpty ? fallback : name) + ".md"
}

/// The notes list grouped by local day (Mac design 6): the key is the `YYYY-MM-DD` prefix of `startLocal`, so no
/// clock or time zone is consulted; every note of a day joins the one section for that day, in list order, and the
/// sections keep the order of their first note, so a backward clock change never makes a second section.
public struct DayGroup: Sendable, Equatable, Identifiable {
    public var day: String
    public var ids: [String]
    public var id: String { day }
    public init(day: String, ids: [String]) { self.day = day; self.ids = ids }
}
public func groupByDay(_ notes: [(id: String, startLocal: String)]) -> [DayGroup] {
    var groups: [DayGroup] = [], index: [String: Int] = [:]
    for note in notes {
        let day = String(note.startLocal.prefix(10))
        if let i = index[day] { groups[i].ids.append(note.id) }
        else { index[day] = groups.count; groups.append(DayGroup(day: day, ids: [note.id])) }
    }
    return groups
}
```

```bash
swift test --package-path apps/mac/Packages/DeliaCore --filter 'markdownExport|exportFileName|dayGroups'
```

Expected (as run in scratch against `f3cd812`): `✔ Test run with 3 tests in 0 suites passed`, with `markdownExportReplaysEveryFixtureByteForByte` covering `ready-call` (with its My notes section), `no-speech-ru` and `trailing-whitespace`; rerun against `origin/main`'s fixtures and labels (`myNotes` in each), all three byte for byte.

- [ ] **3. Add the presence and shortcut settings and their readers.**

`shared/config/presence.json`:

```json
{
  "waveFps": 30,
  "levelIntervalMs": 100,
  "blinkMinMs": 5000,
  "blinkMaxMs": 8000,
  "readySpinMs": 700,
  "readyCheckMs": 850,
  "readyHideMs": 4000,
  "mascotPoints": 24
}
```

`shared/config/shortcuts.json` (`keyCode` 15 is the R key on every ANSI and ISO layout; `key` is only what Settings shows):

```json
{
  "mac": {
    "recordStop": {"keyCode": 15, "modifiers": ["command", "shift"], "key": "R"}
  }
}
```

`apps/mac/App/Presence.swift`:

```swift
import DeliaCore
import Foundation
import SwiftUI

/// `shared/config/presence.json`: the mascot and island timings (Mac design 6).
struct PresenceConfig: Decodable, Sendable {
    let waveFps: Int
    let levelIntervalMs: Int
    let blinkMinMs: Int
    let blinkMaxMs: Int
    let readySpinMs: Int
    let readyCheckMs: Int
    let readyHideMs: Int
    let mascotPoints: Double
    func validate() throws {
        guard waveFps > 0, levelIntervalMs > 0, blinkMinMs > 0, blinkMaxMs >= blinkMinMs, readySpinMs > 0,
              readyCheckMs >= readySpinMs, readyHideMs >= readyCheckMs, mascotPoints > 0 else { throw CaptureRuleError.invalid }
    }
}

/// `shared/brand/tokens/delia-colours.json`: the brand's colour tokens, bundled straight from `shared/`.
struct BrandColours: Decodable, Sendable {
    struct Mode: Decodable, Sendable { let bg, surface, text, muted, recording, success, accent: String }
    struct Brand: Decodable, Sendable { let coral, peach, eyes: String }
    struct Tokens: Decodable, Sendable { let dark: Mode; let light: Mode; let brand: Brand }
    let tokens: Tokens
}

/// `#RRGGBB` to a colour; a token that is not six hex digits is a configuration fault.
func hexColor(_ text: String) -> Color {
    guard text.count == 7, text.hasPrefix("#"), let value = UInt32(text.dropFirst(), radix: 16) else { preconditionFailure("colour token") }
    return Color(red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255, blue: Double(value & 0xff) / 255)
}
```

- [ ] **4. The Mac strings, by task.** Every string lands with its first consumer, so `python3 tools/delia.py check` never sees an unused key. The script below holds all 29 Mac entries grouped by the task that adds them (3, 4, 5, 7 and 8); it lives outside the repository (for example `_prive/catalog-add.py`), and each of those tasks runs `python3 _prive/catalog-add.py . <task>` followed by `python3 tools/delia.py strings` and `python3 apps/mac/scripts/privacy-strings.py`, then commits `catalog.json` and `Strings.swift` with the views. `git diff --stat apps/windows` prints nothing after each run: the Windows outputs do not change. Task 1 adds no string; `git diff shared/strings/catalog.json` after each run shows only the added keys, because the file is already in the generator's format.

```python
"""Append one task's Mac app strings to shared/strings/catalog.json, scoped to mac: python3 catalog-add.py <repo> <task>."""
import json, sys
from pathlib import Path
root, task = Path(sys.argv[1]), int(sys.argv[2])
path = root / 'shared/strings/catalog.json'
catalog = json.loads(path.read_text(encoding='utf-8'))
groups = {
    2: {
        "note.new": ["New note", "Новая заметка"],
    },
    3: {
        "note.status.draft": ["Not recorded yet", "Ещё не записано"],
        "record.pause": ["Pause", "Пауза"],
        "record.resume": ["Resume", "Продолжить"],
        "record.elapsed": ["Recording · {0}", "Запись · {0}"],
        "record.paused": ["Paused · {0}", "Пауза · {0}"],
        "home.ready": ["Ready", "Готово"],
    },
    4: {
        "note.my-notes": ["My notes", "Мои заметки"],
        "note.my-notes.placeholder": ["Type your notes here", "Пишите заметки здесь"],
        "note.jump-to-live": ["Jump to live", "К последним строкам"],
        "note.waiting-model": ["Transcribing · waiting for the speech model", "Расшифровка · ждём речевую модель"],
        "note.transcript.show": ["Transcript", "Расшифровка"],
        "export.default-name": ["Delia notes", "Delia notes"],
        "quit.unsaved.title": ["Couldn't save My notes", "Не удалось сохранить «Мои заметки»"],
        "quit.unsaved.body": ["Your notes could not be written to disk. Retry, or quit and lose the unsaved text.", "Заметки не удалось записать на диск. Повторите попытку или выйдите, потеряв несохранённый текст."],
        "quit.retry": ["Retry", "Повторить"],
        "quit.anyway": ["Quit Anyway", "Всё равно выйти"],
    },
    5: {
        "tray.open-last-note": ["Open last note", "Открыть последнюю заметку"],
        "settings.shortcut": ["Record and stop shortcut", "Сочетание клавиш записи"],
        "settings.shortcut.hint": ["Click, then press the keys", "Нажмите и введите сочетание"],
        "settings.shortcut.taken": ["Another app holds this shortcut.", "Это сочетание занято другим приложением."],
    },
    7: {
        "island.open": ["Open", "Открыть"],
        "island.notes-ready": ["Notes ready", "Заметки готовы"],
        "island.mascot.recording": ["Delia is recording", "Delia записывает"],
        "island.mascot.paused": ["Delia is paused", "Delia на паузе"],
        "island.mascot.ready": ["Delia has your notes ready", "Заметки Delia готовы"],
    },
    8: {
        "settings.launch-at-login": ["Open Delia at login", "Открывать Delia при входе"],
        "settings.launch-at-login.status": ["Status: {0}", "Состояние: {0}"],
        "settings.launch-at-login.enabled": ["On", "Включено"],
        "settings.launch-at-login.off": ["Off", "Выключено"],
        "settings.launch-at-login.approval": ["Needs your approval in Login Items", "Нужно подтверждение в Объектах входа"],
        "settings.launch-at-login.not-found": ["Not set up", "Не настроено"],
        "settings.launch-at-login.open": ["Open Login Items", "Открыть Объекты входа"],
    },
}
for key, (en, ru) in groups[task].items():
    assert key not in catalog['strings'], key
    catalog['strings'][key] = {"en": en, "ru": ru, "platforms": ["mac"]}
path.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n", encoding='utf-8')
print(len(groups[task]), 'added for task', task)
```

- [ ] **5. Docs.** In `docs/specs/note.md`, Code: add `- Mac: the Markdown export (R4), the clock text and the suggested file name in apps/mac/Packages/DeliaCore/Sources/DeliaCore/Markdown.swift, replayed from shared/fixtures/note/export/ by apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/ExportTests.swift with a test-local reader of the Windows note fields.` In the scope line, add the two paths. In `docs/architecture/configuration.md`, add rows for `presence.json` (`waveFps`, `levelIntervalMs`, `blinkMinMs`, `blinkMaxMs`, `readySpinMs`, `readyCheckMs`, `readyHideMs`, `mascotPoints`; the Mac island and mascot; Windows does not read it yet) and `shortcuts.json` (`mac.recordStop`: the default global Record/Stop shortcut, key code, modifier names and the displayed key). Run `python3 tools/delia.py docs --write`.

- [ ] **6. Checks and commit.**

```bash
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaCore apps/mac/App/Presence.swift shared/config/presence.json shared/config/shortcuts.json docs
git commit -m "Add the Mac Markdown export, day groups and presence settings"
```

Expected: both exit 0.

## Task 2 [Mac]: Draft notes, Record into the open note, Pause and Resume, publications

**Rules restated:** Record attaches the recording to the open note (§12.6); an existing editor note is preserved when no source opens (R25 Mac); Pause closes both devices and Resume reopens them on the same note, and Pause wins over a Resume still reopening (R36); Stop reads its tick first; nothing starts without a click; the store stays the one serial owner of note mutation; every durable change to the recording note is published, so no view ever lists the folder to learn about it. Pause tells plan 3's live worker through `capturePaused`/`explicitlyPaused`, each device operation runs exactly once, and a late completion is dropped by its operation generation. Dependencies stay at least 14 days old (FluidAudio 0.18.2 is the only exception); the agent never runs sudo and never sends desktop input.

**Files:** update `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteTests.swift`, `apps/mac/App/RecordingController.swift`, `apps/mac/AppTests/RecordingControllerTests.swift`, the catalog (group 2: `note.new`), `docs/specs/recording.md`, `docs/specs/note.md`, `docs/architecture/storage.md`.

**Interfaces — Consumes:** `NoteStore.create`, `removeUnstarted`, `beginCapture`; `CaptureSession.pause()`, `resume()`, `snapshot()`. **Produces:** `NoteStore.create(startMs:title:startLocal:status:)`, `attachCapture(_:startMs:startLocal:title:generation:)`, `revertUnstarted(_:)`, `ListedNote.init(header:audioKept:)`; `RecordingController.record(into:)`, `pause()`, `resume()`, `pauseState`, `paused`, `readLevels()`, `noteChanged`, `noteRemoved`.

- [ ] **1. Failing store tests.** Append to `NoteTests.swift`:

```swift
// spec: note R8 recording R25
@Test func draftNotesAreReadyWithoutSourcesAndAttachOrRevertOnRecord() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let draft = try await store.create(startMs: 10, title: "draft", startLocal: "2026-11-06 09:00", status: .ready)
    #expect(draft.header.status == .ready && draft.header.recorded.isEmpty && draft.body.lines.isEmpty)
    #expect(try await store.list().notes.map(\.id) == [draft.header.id])
    #expect(try await store.audioKept(draft.header) == false)
    let attached = try await store.attachCapture(draft.header.id, startMs: 20, startLocal: "2026-11-06 09:01", title: "Meeting", generation: "g1")
    #expect(attached.header.status == .recording && attached.header.startMs == 20 && attached.header.captureGeneration == "g1" && attached.header.title == "Meeting")
    try await store.participate(draft.header.id, generation: "g1", source: .microphone)
    await #expect(throws: NoteFileError.self) { try await store.revertUnstarted(draft.header.id) }
    var again = try await store.load(draft.header.id); again.header.recorded = []; try await store.save(again)
    let reverted = try await store.revertUnstarted(draft.header.id)
    #expect(reverted.header.status == .ready && reverted.header.captureGeneration == nil && reverted.header.endMs == nil)
    _ = try await store.attachCapture(draft.header.id, startMs: 30, startLocal: "2026-11-06 09:02", title: "Again", generation: "g2")
    _ = try await store.revertUnstarted(draft.header.id)
    await #expect(throws: NoteFileError.self) {
        _ = try await store.update(draft.header.id) { $0.header.recorded = [.system] }
        _ = try await store.attachCapture(draft.header.id, startMs: 40, startLocal: "x", title: "y", generation: "g3")
    }
}
```

```bash
swift test --package-path apps/mac/Packages/DeliaKit --filter draftNotes
```

Expected red: `extra argument 'status' in call`, `has no member 'attachCapture'`.

- [ ] **2. Extend the store** (the plan-3 branch head carries DeliaCore changes only, so this is plan 2's store; plan 3's seams are merged on `main` by Task 0):

```diff
 public struct ListedNote: Sendable, Identifiable {
     public let header: NoteHeader
     public let audioKept: Bool
     public var id: String { header.id }
+    public init(header: NoteHeader, audioKept: Bool) { self.header = header; self.audioKept = audioKept }
 }
@@
-    public func create(startMs: Int64, title: String, startLocal: String) throws -> StoredNote {
+    public func create(startMs: Int64, title: String, startLocal: String, status: NoteStatus = .recording) throws -> StoredNote {
@@
-                let note = StoredNote(header: NoteHeader(id: id, title: title, startMs: startMs, startLocal: startLocal))
+                var note = StoredNote(header: NoteHeader(id: id, title: title, startMs: startMs, startLocal: startLocal))
+                note.header.status = status
```

Append inside the actor after `removeUnstarted`:

```swift
    /// A draft is a ready note with no enrolled source and no transcript; Record turns it into the recording note
    /// at the click's time, keeping its id and My notes (Mac design 12).
    public func attachCapture(_ id: String, startMs: Int64, startLocal: String, title: String, generation: String) throws -> StoredNote {
        try update(id) { note in
            guard note.header.status == .ready, note.header.recorded.isEmpty, note.body.lines.isEmpty, note.body.speakers.isEmpty else { throw NoteFileError.invalid }
            note.header.startMs = startMs; note.header.startLocal = startLocal; note.header.title = title
            note.header.endMs = nil; note.header.stopSamples = nil; note.header.status = .recording
            note.header.sources = CaptureSource.allCases.map(SourceInfo.init)
            note.header.captureGeneration = generation; note.header.captureSequence = 0
        }
    }
    /// The counterpart of `removeUnstarted` for a note that existed before Record: it becomes a draft again.
    public func revertUnstarted(_ id: String) throws -> StoredNote {
        try update(id) { note in
            guard note.header.recorded.isEmpty && note.header.status == .recording else { throw NoteFileError.invalid }
            note.header.status = .ready; note.header.captureGeneration = nil; note.header.captureSequence = nil
            note.header.endMs = nil; note.header.stopSamples = nil
        }
    }
```

Expected: the test passes; `DeliaStoreTests` stays green (`recover` ignores ready drafts; `sweep` finds no WAV bytes).

- [ ] **3. Failing controller test** (appended to `apps/mac/AppTests/RecordingControllerTests.swift`, next to its private helpers; it ran green in the scratch host against the plan-3 branch head):

```swift
// spec: recording R25 R36
@MainActor @Test func recordAttachesToTheOpenDraftRevertsItAndPauseWinsOverResume() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(), gate = SourceOpenGate()
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    let draft = try await store.create(startMs: 1, title: "private-title", startLocal: "2026-11-06 09:00", status: .ready)
    _ = try await store.update(draft.header.id) { $0.body.myNotes = "typed before Record" }
    let controller = RecordingController(store: store, config: config, name: "test")
    var published: [NoteStatus] = []
    controller.noteChanged = { published.append($0.header.status) }
    controller.allowed = { [] }
    controller.record(into: draft.header.id)
    try await waitFor { controller.state == .idle }
    let reverted = try await store.load(draft.header.id)
    #expect(reverted.header.status == .ready && reverted.header.recorded.isEmpty && reverted.body.myNotes == "typed before Record")
    #expect(published == [.recording, .ready] && controller.lastID == nil)
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source) } }
    let second = try await store.create(startMs: 2, title: "private-title", startLocal: "2026-11-06 09:01", status: .ready)
    controller.record(into: second.header.id)
    try await waitFor { controller.state == .recording }
    #expect(try await store.load(second.header.id).header.status == .recording)
    controller.pause(); #expect(controller.pauseState == .paused)
    controller.resume(); #expect(controller.pauseState == .resuming)
    controller.pause(); #expect(controller.pauseState == .paused) // Pause wins over the Resume in progress
    try await Task.sleep(for: .milliseconds(100))
    #expect(controller.pauseState == .paused)
    controller.resume(); try await waitFor { controller.pauseState == .running }
    controller.stop(); try await waitFor { controller.state == .idle }
    let saved = try await store.load(second.header.id)
    #expect(saved.header.status == .processing && saved.header.recorded == [.microphone])
    #expect(published.last == .processing)
}
```

```bash
python3 apps/mac/scripts/check-capture-controller.py
```

Expected red: `extra argument 'into' in call`, `has no member 'pause'`.

- [ ] **4. The controller.** The complete file, the plan-3 branch's `RecordingController.swift` with this task's additions (`pauseState`, `attached`, `noteChanged`, `record(into:)`, `begin(…draft:)`, the publications after attach, status, failure and finish, `unstarted(_:)`, `pause()`, `resume()`, `readLevels()`, and `pauseForCheck`/`resumeForCheck` routed through them). Plan 3's lines stay exactly where its merge put them: `captureRequested()` in `record(into:)`, `captureStarted` after `state = .recording`, `stopAccepting()` in `stop()`, `captureFinished` in `finish`, `captureEnded()` in `state.didSet`, and its `capturePaused` and `explicitlyPaused` declarations (the two lines marked below as plan 3's are not duplicated). The implementer merges, never replaces, the lines below into that file:

```swift
import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Observation
import Darwin
import os

@MainActor @Observable final class RecordingController {
    enum State { case idle, starting, recording, stopping }
    private(set) var state: State = .idle {
        didSet { if state == .idle && oldValue != .idle { didBecomeIdle?() } }
    }
    /// Pause and Resume (R36): `.resuming` is a Resume still reopening devices; Pause during it wins (plan 2's
    /// capture invalidates the pending reopen). Bound to the session that started it.
    enum PauseState: Equatable { case running, paused, resuming }
    private(set) var pauseState: PauseState = .running
    var paused: Bool { pauseState != .running }
    private var attached: String?
    /// Every durable change to the recording note, for the library and the island (Mac design 6); a removed note
    /// publishes its id so no row outlives it.
    var noteChanged: (StoredNote) -> Void = { _ in }
    var noteRemoved: (String) -> Void = { _ in }
    // Plan 3's transcription pause hooks: its merge supplies these two lines; they are kept, never duplicated.
    var capturePaused: (Bool) -> Void = { _ in }
    private var explicitlyPaused = false
    /// One generation per Pause or Resume operation: a completion from an older operation is dropped.
    private var pauseOperation = 0
    private var pauseTask: Task<Void, Never>?
    var didBecomeIdle: (() -> Void)?
    var willStart: (() -> Void)?
    var didFinishStarting: (() -> Void)?
    private(set) var message = ""
    private(set) var snapshots: [SourceSnapshot] = []
    private(set) var lastID: String?
    private(set) var pending: [ResumeCandidate] = []
    private var note: StoredNote?
    private var session: CaptureSession?
    private var incompleteSessions: [CaptureSession] = []
    private var stopTick: UInt64?
    private(set) var generation = ""
    private var sequence = 0
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "recording")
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
        let retention = try await store.sweep(budget: config.audioRetentionBytes)
        let codes = Set(retention.failures.map(\.code)).sorted()
        for code in codes { log.error("\(code, privacy: .public)") }
        if !codes.isEmpty { message = S.errorUnexpected(codes.joined(separator: ", ")) }
    }
    /// `into` is the open draft note; nil creates a new note (Mac design 12).
    func record(into draft: String? = nil) {
        guard state == .idle else { return }
        let clock = CaptureClock(), startMs = nowMs(), token = UUID().uuidString
        generation = token; sequence = 0; note = nil; snapshots = []; attached = draft; pauseState = .running
        state = .starting; message = ""; stopTick = nil
        willStart?()
        Task { await begin(clock: clock, startMs: startMs, token: token, draft: draft) }
    }
    private func current(_ token: String, id: String? = nil) -> Bool {
        generation == token && (id == nil || note?.header.id == id)
    }
    private func begin(clock: CaptureClock, startMs: Int64, token: String, draft: String?) async {
        defer { didFinishStarting?() }
        do {
            for capture in incompleteSessions {
                _ = try? await stopCapture(capture, at: clock.origin)
            }
            guard current(token) else { return }
            let date = Date(timeIntervalSince1970: Double(startMs) / 1000)
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            let local = formatter.string(from: date)
            let saved: StoredNote
            if let draft {
                let existing = try await store.load(draft)
                guard current(token) else { return }
                let title = existing.header.title == S.noteNew() ? S.captureTitle(local) : existing.header.title
                saved = try await store.attachCapture(draft, startMs: startMs, startLocal: local, title: title, generation: token)
            } else {
                let created = try await store.create(startMs: startMs, title: S.captureTitle(local), startLocal: local)
                guard current(token) else { return }
                saved = try await store.beginCapture(created.header.id, generation: token)
            }
            guard current(token) else { return }
            note = saved; lastID = saved.header.id; noteChanged(saved)
            let id = saved.header.id, folder = try store.folder(id), config = config, name = name, permitted = allowed(), store = store
            let capture = try await Task.detached(priority: .userInitiated) {
                try CaptureSession(folder: folder, clock: clock, config: config, name: name,
                    recordingID: id, generation: token, permitted: permitted,
                    participating: { source in try await store.participate(id, generation: token, source: source) }) { value in
                        await self.statusChanged(value)
                    }
            }.value
            guard current(token, id: id) else { _ = try? await stopCapture(capture, at: mach_continuous_time()); return }
            await configure(capture)
            guard current(token, id: id) else { _ = try? await stopCapture(capture, at: mach_continuous_time()); return }
            session = capture
            if let tick = stopTick { await finish(at: tick); return }
            let opened = await capture.start()
            guard current(token, id: id), session === capture, state != .stopping else { return }
            guard opened else {
                _ = try await stopCapture(capture, at: stopTick ?? mach_continuous_time())
                guard current(token, id: id), state != .stopping else { return }
                let failed = try await store.load(id)
                guard current(token, id: id), state != .stopping else { return }
                if failed.header.recorded.isEmpty { try await unstarted(id) }
                else { noteChanged(try await store.update(id) { $0.header.status = .failed; $0.body.error = NoteFailure(code: "audio-unreadable") }) }
                guard current(token, id: id), state != .stopping else { return }
                session = nil; note = nil; lastID = nil; state = .idle; message = S.captureNoSource(); return
            }
            if let tick = stopTick { await finish(at: tick) } else { state = .recording }
        } catch {
            guard current(token) else { return }
            if let session { _ = try? await stopCapture(session, at: stopTick ?? mach_continuous_time()) }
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
            note = updated; snapshots = value.sources; noteChanged(updated)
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
    private func stopCapture(_ capture: CaptureSession, at tick: UInt64) async throws -> CaptureResult {
        // Keep the retry owner even if Stop throws or a late open still owns its source lease.
        if !incompleteSessions.contains(where: { $0 === capture }) { incompleteSessions.append(capture) }
        let result = try await Task.detached(priority: .userInitiated) { try await capture.stop(at: tick) }.value
        if result.isComplete { incompleteSessions.removeAll { $0 === capture } }
        return result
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
            let result = try await stopCapture(capture, at: tick)
            guard current(token, id: id) else { return }
            snapshots = result.sources
            let persisted = try await store.load(id)
            guard current(token, id: id) else { return }
            let recorded = persisted.header.recorded
            if recorded.isEmpty {
                try await unstarted(id)
                guard current(token, id: id) else { return }
                note = nil; lastID = nil; session = nil; state = .idle; message = S.captureNoSource(); return
            }
            let folder = try store.folder(id)
            let complete = result.isComplete && recorded.allSatisfy { (try? recordedSampleCount(folder.appending(path: $0.file))) == result.samples }
            let saved = try await store.update(id) { saved in
                saved.header.stopSamples = result.samples; saved.header.endMs = end
                saved.header.sources = result.sources.map(\.info)
                saved.header.status = complete ? .processing : .failed
                if !complete { saved.body.error = NoteFailure(code: "audio-unreadable") }
            }
            guard current(token, id: id) else { return }
            note = saved; lastID = saved.header.id; noteChanged(saved)
            if saved.header.status == .processing { pending.append(ResumeCandidate(id: id, endMs: end)) }
            message = complete ? S.capturePending() : S.captureSaveFailed()
        } catch { if current(token, id: id) { message = S.captureSaveFailed() } }
        guard current(token, id: id) else { return }
        session = nil; state = .idle
    }
    func permissionsChanged(_ sources: Set<CaptureSource>) { if let session { Task { await session.setPermissions(sources) } } }
    func willSleep() { if let session { Task { await session.willSleep() } } }
    func didWake() {
        guard let session else { return }
        let token = generation
        Task {
            do { try await session.didWake() }
            catch { if current(token), self.session === session { message = S.captureSaveFailed() } }
        }
    }
    /// A draft that existed before Record stays a draft (published so its row shows it); a note Record created
    /// is removed (R25 Mac).
    private func unstarted(_ id: String) async throws {
        if attached == id { noteChanged(try await store.revertUnstarted(id)) } else { try await store.removeUnstarted(id); noteRemoved(id) }
    }
    /// Pause wins over a Resume in progress: the state flips at once, plan 3's live worker is told, and the session
    /// invalidates the pending reopen. Each device operation runs exactly once.
    func pause() {
        guard state == .recording, pauseState != .paused, let capture = session else { return }
        pauseState = .paused; explicitlyPaused = true; capturePaused(true)
        pauseOperation += 1
        pauseTask = Task { await capture.pause() }
    }
    func resume() {
        guard state == .recording, pauseState == .paused, let capture = session else { return }
        pauseState = .resuming
        pauseOperation += 1
        let token = generation, operation = pauseOperation
        pauseTask = Task {
            var reopened = false, failed = false
            do { reopened = try await capture.resume() } catch { failed = true }
            // A late completion (a newer Pause or Resume ran meanwhile) changes nothing, not even the message.
            guard current(token), self.session === capture, operation == pauseOperation, pauseState == .resuming else { return }
            if failed { message = S.captureSaveFailed() }
            if reopened { pauseState = .running; explicitlyPaused = false; capturePaused(false) } else { pauseState = .paused }
        }
    }
    /// The island reads levels only while it is visible; nothing is cached here.
    func readLevels() async -> [SourceSnapshot] { (try? await session?.snapshot()) ?? [] }
    func pauseForCheck() async { pause(); await pauseTask?.value }
    func resumeForCheck() async throws { resume(); await pauseTask?.value }
}
```

`pause()` flips `pauseState` to `.paused` at once, sets `explicitlyPaused`, tells plan 3 through `capturePaused(true)` and asks the session to pause once; the session invalidates a Resume still reopening (R36). `resume()` moves to `.resuming` and runs `capture.resume()` once; only a `true` with the same session, generation and operation number makes it `.running` (and `capturePaused(false)`); a Pause meanwhile wins because the state and the operation number moved on. `pauseForCheck`/`resumeForCheck` await the one operation. Every durable write of the recording note calls `noteChanged`: attach or create, each persisted status, the failed start, the revert and the finish; a removed new recording calls `noteRemoved`. Expected: the controller host suite passes, including every existing test.

- [ ] **5. Strings (group 2: `note.new`), docs.** `python3 _prive/catalog-add.py . 2`, `python3 tools/delia.py strings`, `python3 apps/mac/scripts/privacy-strings.py`; `git diff shared/strings/catalog.json` shows only the added key. `docs/specs/recording.md`, R25 Mac: "A draft note (ready, no enrolled source, no transcript) is the open note Record attaches to: it becomes the recording note at the click's time and keeps its id and My notes; when neither source opens it becomes a draft again instead of being removed." R36: "The app's Pause and Resume are the note, island and menu actions over this rule; `pauseState` (running, paused, resuming) is observable, Pause wins over a Resume in progress, and the state stays recording." `docs/specs/note.md`, Mac envelope: the draft definition. `docs/architecture/storage.md`, Mac notes: the two store methods and that the controller publishes every durable change of the recording note.

- [ ] **6. Checks and commit.**

```bash
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac/Packages/DeliaKit apps/mac/App/RecordingController.swift apps/mac/App/Generated apps/mac/AppTests shared/strings/catalog.json docs
git commit -m "Attach Mac recording to the open note and add Pause and Resume"
```

## Task 3 [Mac]: The notes library, the sidebar, the shared controls and the blank first note

**Rules restated:** headers only, end to end; the full note is read only when selected, an outstanding read is invalidated by every navigation, and a read that fails ends in an error state, never an endless wait; one stable section per day, however the clock moves; level ticks never touch the list; a removed note loses its row; the first launch opens a blank note with the cursor in it (§12) with setup's progress inline; the Setup row stays until the next launch (R13, R14); Record, Stop and Pause are in the document for a draft and for the recording note; the run check reports the page without input. 14-day rule (FluidAudio 0.18.2 the only exception), no sudo, no desktop input.

**Files:** create `apps/mac/App/Selection.swift`, `AppLog.swift`, `NotesLibrary.swift`, `RecordingFeed.swift`, `Elapsed.swift`, `UIState.swift`, `Observe.swift`, `apps/mac/App/Pages/Sidebar.swift`, `apps/mac/AppTests/NotesLibraryTests.swift`, `ObservedTests.swift`; replace `MainWindow.swift`, `CaptureControls.swift`, `Pages/HomePage.swift`, `Pages/SettingsPage.swift`, `Pages/NotesPage.swift` (deleted) with `Pages/NotePage.swift`; update `DeliaApp.swift`, `TranscriptionApp.swift` (plan 3; two hooks and the per-note restore), `scripts/check-capture-controller.py`, `scripts/instance-check.py`, `project.yml` (`shared/brand/tokens/delia-colours.json`), the catalog (group 3), `docs/platforms/mac.md`, `docs/specs/setup.md`.

**Interfaces — Consumes:** `NoteStore.list()`, `load`, `create(status:)`; `RecordingController.record(into:)`, `noteChanged`, `noteRemoved`, `pauseState`, `pause()`, `resume()`; `TranscriptionApp.select(_:)` and its private `receive(_:)` (plan 3). **Produces:** `Page`, `Selection`, `appLog`, `NotesLibrary` (`rows`, `groups`, `unreadable`, `selected`, `lastNoteID`, `loadFailed`, `selection`, `reload()`, `select(_:)`, `noteChanged(_:)`, `noteRemoved(_:)`, `audioKeptChanged`, `newNote()`, `openFirstLaunchNote()`, `recordTarget`), `isDraft(_:)`, `RecordingSummary`, `RecordingFeed`, `ElapsedText`, `warningText`, `UIState`, `Observed`, `CaptureControls(runtime:library:)`, `toggleRecording`, `MainWindow(runtime:library:)`, `SettingsPage(runtime:)`, `AppRuntime.library`, `feed`, `colours`, `ui`, `presence`, `install(_:)`.

- [ ] **1. Failing tests.** `apps/mac/AppTests/NotesLibraryTests.swift` (self-contained; `tempDir()` and `AsyncGate` are shared by the later test files; ran green in the scratch host):

```swift
import DeliaCore
import DeliaStore
import Foundation
import Testing

/// A fresh data folder for a test; the other AppTests files reuse it.
@MainActor func tempDir() throws -> DataDir { try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)) }
actor AsyncGate { private var opened = false; private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if opened { return }; await withCheckedContinuation { waiters.append($0) } }
    func open() { opened = true; waiters.forEach { $0.resume() }; waiters.removeAll() } }

// spec: note R6 R7 R8
@MainActor @Test func libraryListsHeadersGroupsByDayAndInvalidatesLoadsOnNavigation() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    for (ms, day) in [(1, "2026-11-05 10:00"), (2, "2026-11-06 09:00"), (3, "2026-11-06 11:00")] {
        var note = try await store.create(startMs: Int64(ms), title: "t\(ms)", startLocal: day, status: .ready)
        note.body.myNotes = "body \(ms)"; try await store.save(note)
    }
    try Data("{".utf8).write(to: store.folder("1").appending(path: "note.json"))
    var loads = 0
    let gate = AsyncGate()
    let library = NotesLibrary(store: store, load: { id in loads += 1; await gate.wait(); return try await store.load(id) })
    await library.reload()
    #expect(library.rows.map(\.id) == ["3", "2"] && library.unreadable == 1 && loads == 0)
    #expect(library.groups == [DayGroup(day: "2026-11-06", ids: ["3", "2"])])
    library.selection = .note("2"); await Task.yield(); await Task.yield() // the load is outstanding at the gate
    library.selection = .page(.home)        // navigation invalidates it
    await gate.open()
    try await Task.sleep(for: .milliseconds(50))
    #expect(library.selected == nil && loads == 1 && library.lastNoteID == "2")
    await library.select("3")
    #expect(library.selected?.body.myNotes == "body 3")
    var changed = try await store.load("2"); changed.header.startMs = 9; changed.header.startLocal = "2026-11-07 08:00"; try await store.save(changed)
    library.noteChanged(changed)             // a changed start time re-sorts and regroups
    #expect(library.rows.map(\.id) == ["2", "3"] && library.groups.map(\.day) == ["2026-11-07", "2026-11-06"])
    let before = library.groups; library.noteChanged(changed); #expect(library.groups == before)
    // A missing note ends its read with an error state, never an endless wait; a removal takes its row.
    await library.select("9")
    #expect(library.selected == nil && library.loadFailed == "9")
    library.noteRemoved("3")
    #expect(library.rows.map(\.id) == ["2"] && library.groups.map(\.day) == ["2026-11-07"])
}

// spec: recording R25 R26
@MainActor @Test func newNoteIsADraftAtTheFrontAndStaysTheRecordTargetFromHome() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    await library.reload(); await library.openFirstLaunchNote()
    #expect(library.rows.count == 1 && library.selected?.header.title == S.noteNew() && library.selection == .note(library.rows[0].id))
    await library.openFirstLaunchNote(); #expect(library.rows.count == 1)
    library.selection = .page(.home)
    #expect(library.recordTarget == library.rows[0].id) // the draft stays the target from Home
    let attached = try await store.attachCapture(library.rows[0].id, startMs: 5, startLocal: "x", title: "y", generation: "g")
    library.noteChanged(attached)
    #expect(library.recordTarget == nil)
}

// Mac design 6: the feed follows the recording note and keeps the newest live line by time
@MainActor @Test func feedKeepsTheNewestLineByTimeAndEndsWithTheRecording() {
    let feed = RecordingFeed()
    var note = StoredNote(header: NoteHeader(id: "r", title: "", startMs: 10, startLocal: "2026-11-06 09:00"))
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "others", name: "Others", color: 1, isMe: false)]
    note.body.lines = [NoteLine(id: "live-microphone-0", speaker: "me", startMs: 5000, endMs: 6000, text: "newest"), NoteLine(id: "live-system-0", speaker: "others", startMs: 1000, endMs: 2000, text: "older")]
    feed.noteChanged(note)
    #expect(feed.summary == RecordingSummary(noteID: "r", startMs: 10, pauseState: .running, newestLine: "newest"))
    feed.pauseStateChanged(.resuming); #expect(feed.summary?.paused == false && feed.summary?.pauseState == .resuming)
    feed.pauseStateChanged(.paused); #expect(feed.summary?.paused == true)
    note.header.status = .processing; feed.noteChanged(note); #expect(feed.summary == nil)
}
```

`apps/mac/AppTests/ObservedTests.swift`:

```swift
import DeliaCore
import DeliaStore
import Foundation
import Testing

// The observation bridge re-arms and compares against the previous state
@MainActor @Test func observationBridgeFiresOnEachChangeUntilCancelled() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    var seen: [Int] = [], previous = -1
    let token = Observed { let n = library.rows.count; if n != previous { previous = n; seen.append(n) } }
    library.noteChanged(StoredNote(header: NoteHeader(id: "1", title: "", startMs: 1, startLocal: "2026-11-06 09:00")))
    try await Task.sleep(for: .milliseconds(30))
    library.noteChanged(StoredNote(header: NoteHeader(id: "2", title: "", startMs: 2, startLocal: "2026-11-06 09:00")))
    try await Task.sleep(for: .milliseconds(30))
    token.cancel()
    library.noteChanged(StoredNote(header: NoteHeader(id: "3", title: "", startMs: 3, startLocal: "2026-11-06 09:00")))
    try await Task.sleep(for: .milliseconds(30))
    #expect(seen == [0, 1, 2])
}
```

The host inventory in `check-capture-controller.py` gains, in this commit, `apps/mac/App/Selection.swift`, `AppLog.swift`, `NotesLibrary.swift`, `RecordingFeed.swift`, `Elapsed.swift`, `UIState.swift`, `Observe.swift` and both test files, plus `apps/mac/App/StartupChecks.swift`, `Pages/SetupPage.swift`, `Pages/StepList.swift`, `MainWindow.swift`, `Pages/Sidebar.swift`, `Pages/HomePage.swift`, `Pages/NotePage.swift`, `Pages/SettingsPage.swift`, `CaptureControls.swift`, `Presence.swift` and `shared/config/setup.json`, `shared/config/shortcuts.json`, `shared/brand/tokens/delia-colours.json`, so the views compile where the controllers do. The views need `AppRuntime` and plan 3's `TranscriptionApp`; the host gets `apps/mac/AppTests/HostRuntime.swift`, the test-only runtime below, which builds the real controllers and plan 3's real `TranscriptionApp` over a temporary folder. From this commit the host package links `DeliaNotes`, `DeliaSpeech` and `DeliaNet` (plan 3's `TranscriptionApp.swift` imports them) and copies `shared/config/{speech,models-mac,transcription-mac,net,storage,model-steps-mac}.json` next to the configs above; plan 3's `TranscriptionApp.swift` is copied like any other app file. At Task 3 `HostRuntime.swift` holds the fields up to `presence`; Task 4 appends `saver`, `liveVisibility`, `viewport`, `timings`; Task 5 `appSettings`, `shortcuts`, `hotKeys`; Task 7 `island`, `install(_:)`; Task 8 `login`, each in the same commit as the field's file.

```bash
python3 apps/mac/scripts/check-capture-controller.py
```

Expected red: `cannot find 'NotesLibrary' in scope`.

- [ ] **2. The shared declarations.** `apps/mac/App/Selection.swift`:

```swift
// What the sidebar selects: a page or a note. Shared by the library, the window and the run check.

enum Page: String, CaseIterable, Identifiable {
    case home, settings, setup
    var id: Self { self }
    var title: String {
        switch self {
        case .home: S.pageHome()
        case .settings: S.pageSettings()
        case .setup: S.pageSetup()
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .settings: "gearshape"
        case .setup: "checklist"
        }
    }
}

enum Selection: Hashable {
    case page(Page)
    case note(String)
}
```

`apps/mac/App/AppLog.swift` (named `appLog` so it never shadows the file-private `log` of `SetupController.swift`):

```swift
import Foundation
import os

/// The app-level logger, named so it never shadows a file-private `log` (docs/architecture/privacy.md: codes only).
let appLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "app")
```

`apps/mac/App/Elapsed.swift` (`ElapsedText` pauses its schedule when not visible):

```swift
import DeliaCore
import SwiftUI

/// The elapsed time, ticking once a second only while on screen (`visible` pauses the schedule).
struct ElapsedText: View {
    let startMs: Int64
    let paused: Bool
    let visible: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !visible)) { context in
            let ms = Int64(context.date.timeIntervalSince1970 * 1000) - startMs
            Text(paused ? S.recordPaused(clockText(max(0, ms))) : S.recordElapsed(clockText(max(0, ms))))
                .font(.system(.caption, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

func warningText(_ warning: CaptureWarning, name: String) -> String {
    switch warning {
    case .interrupted: S.notesWarningInterrupted(name)
    case .disconnected: S.notesWarningDisconnected(name)
    case .unavailable: S.notesWarningUnavailable(name)
    case .overrun: S.notesWarningOverrun(name)
    case .writeFailed: S.notesWarningWriteFailed(name)
    }
}
```

`apps/mac/App/UIState.swift` (the window's on-screen state feeds the elapsed text and, in Task 4, live visibility):

```swift
import Observation

/// Window-level view state the commands, the toolbar and the controls share.
@MainActor @Observable final class UIState {
    var showTranscript = true
    /// Visible occlusion state and not miniaturized; false while the window is closed.
    var windowOnScreen = false
}
```

`apps/mac/App/Observe.swift` (the `onChange` callback is `@Sendable` and only hops back to the main actor; each `read` compares against what it saw before):

```swift
import Foundation
import Observation

/// Re-armed observation on the main actor: `read` runs now and after every change to what it read. The returned
/// token stops it. The `onChange` callback is `@Sendable`; it only hops back to the main actor.
@MainActor final class Observed {
    private var active = true
    @discardableResult init(_ read: @escaping @MainActor () -> Void) { arm(read) }
    func cancel() { active = false }
    private func arm(_ read: @escaping @MainActor () -> Void) {
        guard active else { return }
        withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.arm(read) }
        }
    }
}
```

- [ ] **3. The library and the recording feed.** `apps/mac/App/NotesLibrary.swift`:

```swift
// The notes list, headers only (Mac design 6): one listing per change, the body read only for the selected note.

import DeliaCore
import DeliaStore
import Foundation
import Observation

@MainActor @Observable final class NotesLibrary {
    private(set) var rows: [ListedNote] = []
    private(set) var groups: [DayGroup] = []
    private(set) var unreadable = 0
    private(set) var selected: StoredNote?
    /// The last note the user had open: the Record target while it is a draft, whichever page is shown now.
    private(set) var lastNoteID: String?
    /// The id whose read failed (missing, unreadable, quarantined); the page shows `notes.error.gone` for it.
    private(set) var loadFailed: String?
    private var loadTask: Task<Void, Never>?
    var selection: Selection? {
        didSet {
            guard selection != oldValue else { return }
            loadToken = UUID() // every navigation invalidates an outstanding load
            switch selection {
            case .note(let id): lastNoteID = id; loadFailed = nil; if selected?.header.id != id { loadTask = Task { await loadSelected(id) } }
            case .page, nil: selected = nil; loadFailed = nil
            }
        }
    }
    /// Set by the app: the note the page shows is handed to plan 3's transcript model.
    var didSelect: (StoredNote) -> Void = { _ in }
    private let store: NoteStore
    private let load: (String) async throws -> StoredNote
    private var loadToken = UUID()

    init(store: NoteStore, load: @escaping (String) async throws -> StoredNote) { self.store = store; self.load = load }

    func reload() async {
        guard let listing = try? await store.list() else { return }
        rows = listing.notes; unreadable = listing.unreadable
        regroup()
    }
    private func regroup() { groups = groupByDay(rows.map { ($0.id, $0.header.startLocal) }) }

    /// Navigate to a note and wait for its read to end, with a result or a failure; never an endless wait.
    func select(_ id: String) async {
        if selection != .note(id) { selection = .note(id) } else if selected?.header.id != id { loadTask = Task { await loadSelected(id) } }
        await loadTask?.value
    }
    /// The read behind a selection: it stays only while that note is still the selection, before and after the wait.
    private func loadSelected(_ id: String) async {
        guard selection == .note(id) else { return }
        let token = UUID(); loadToken = token
        let note: StoredNote?
        do { note = try await load(id) } catch { note = nil; appLog.error("note-load-failed") }
        guard loadToken == token, selection == .note(id) else { return }
        guard let note else { selected = nil; loadFailed = id; return }
        selected = note
        didSelect(note)
    }
    /// A note the controller removed (a failed new recording): its row goes too.
    func noteRemoved(_ id: String) {
        rows.removeAll { $0.id == id }
        if selected?.header.id == id { selected = nil }
        if lastNoteID == id { lastNoteID = nil }
        regroup()
    }
    /// One changed note, from the recording controller or plan 3's publisher: its row is replaced in place, so a
    /// level tick or a live line never lists the folder. A changed start time re-sorts; a new id goes to the front.
    func noteChanged(_ note: StoredNote) {
        if let index = rows.firstIndex(where: { $0.id == note.header.id }) {
            let previous = rows[index].header
            if previous == note.header { if selected?.header.id == note.header.id { selected = note }; return }
            rows[index] = ListedNote(header: note.header, audioKept: rows[index].audioKept)
            if previous.startMs != note.header.startMs { rows.sort { $0.header.startMs > $1.header.startMs } }
        } else {
            rows.insert(ListedNote(header: note.header, audioKept: false), at: 0)
        }
        if selected?.header.id == note.header.id { selected = note }
        regroup()
    }
    func audioKeptChanged(_ id: String, _ kept: Bool) {
        guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].audioKept != kept else { return }
        rows[index] = ListedNote(header: rows[index].header, audioKept: kept)
    }
    /// A new draft, selected, at the front (R7's "new recordings are inserted at the front").
    @discardableResult func newNote() async -> StoredNote? {
        let now = nowMs()
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let local = formatter.string(from: Date(timeIntervalSince1970: Double(now) / 1000))
        guard let note = try? await store.create(startMs: now, title: S.noteNew(), startLocal: local, status: .ready) else { return nil }
        rows.insert(ListedNote(header: note.header, audioKept: false), at: 0)
        regroup()
        loadToken = UUID()
        selected = note; selection = .note(note.header.id); didSelect(note)
        return note
    }
    /// The first launch's blank note: only when there is no note at all (Mac design 12).
    func openFirstLaunchNote() async {
        guard rows.isEmpty, unreadable == 0 else { return }
        await newNote()
    }
    /// Record goes into the last-opened note while it is a draft, else into a new note.
    var recordTarget: String? {
        guard let id = lastNoteID, let row = rows.first(where: { $0.id == id }), isDraft(row.header) else { return nil }
        return id
    }
}

/// A draft: ready, never recorded (Mac design 12).
func isDraft(_ header: NoteHeader) -> Bool { header.status == .ready && header.recorded.isEmpty && header.endMs == nil }
```

`apps/mac/App/RecordingFeed.swift`:

```swift
// What the menu and the island know about the recording, keyed by its note id (Mac design 6). Fed by the recording
// controller's publications and by plan 3's saved notes; never read from the selected note's model.

import DeliaCore
import DeliaStore
import Observation

struct RecordingSummary: Equatable {
    var noteID: String
    var startMs: Int64
    var pauseState: RecordingController.PauseState = .running
    var newestLine = ""
    var paused: Bool { pauseState == .paused }
}

@MainActor @Observable final class RecordingFeed {
    private(set) var summary: RecordingSummary?
    /// The controller's note publications: a recording note starts or updates the summary; anything else ends it.
    func noteChanged(_ note: StoredNote) {
        if note.header.status == .recording {
            var next = summary?.noteID == note.header.id ? summary! : RecordingSummary(noteID: note.header.id, startMs: note.header.startMs)
            next.startMs = note.header.startMs
            next.newestLine = note.body.lines.filter { $0.id.hasPrefix("live-") }.max(by: { $0.startMs < $1.startMs })?.text ?? next.newestLine
            if next != summary { summary = next }
        } else if summary?.noteID == note.header.id {
            summary = nil
        }
    }
    func pauseStateChanged(_ state: RecordingController.PauseState) { if var s = summary, s.pauseState != state { s.pauseState = state; summary = s } }
    func ended() { summary = nil }
}
```

- [ ] **4. The shared controls, the window, the sidebar and the pages.** `apps/mac/App/CaptureControls.swift` (every control switches on `pauseState`; the meter carries its source's label; the newest live line comes from the feed):

```swift
import DeliaCore
import SwiftUI

/// Record/Stop, Pause/Resume, the elapsed time, each source's state with a labelled meter, the newest live line,
/// warnings and the permission cards; the menu, Home and the note page share it.
struct CaptureControls: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    /// The surface's own visibility: the menu passes true (its content exists only while open); a page passes the
    /// window's on-screen state.
    let visible: Bool
    var body: some View {
        let recording = runtime.recording, permissions = runtime.permissions
        VStack(alignment: .leading) {
            Button(recording.state == .idle ? S.recordStart() : S.recordStop()) { toggleRecording(runtime, library) }
                .disabled(recording.state == .stopping)
            if recording.state == .recording {
                // Every control switches on pauseState: Pause while running or resuming, Resume only while paused.
                Button(recording.pauseState == .paused ? S.recordResume() : S.recordPause()) {
                    if recording.pauseState == .paused { recording.resume() } else { recording.pause() }
                }
                if let summary = runtime.feed.summary {
                    ElapsedText(startMs: summary.startMs, paused: recording.pauseState == .paused, visible: visible)
                    if !summary.newestLine.isEmpty { Text(summary.newestLine).lineLimit(2).font(.callout) }
                }
            }
            if !recording.message.isEmpty { Text(recording.message) }
            ForEach(recording.snapshots, id: \.info.kind) { source in
                let name = source.info.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem()
                Text(S.captureSourceState(name, source.connected ? S.notesStatusRecording() : S.recordSourceOff()))
                ProgressView(value: Double(source.level), total: 1).accessibilityLabel(name)
                ForEach(source.info.warnings, id: \.self) { Text(warningText($0, name: name)) }
            }
            if permissions.microphone == .unavailable { Text(S.notesWarningUnavailable(S.recordSourceMicrophone())) }
            if permissions.system == .unavailable { Text(S.notesWarningUnavailable(S.recordSourceSystem())) }
            if permissions.microphone == .muted { Text(S.setupFailMicMuted()) }
            if permissions.microphoneAccess.needsSettings {
                Text(S.captureMicDenied()); Button(S.captureOpenSettings()) { permissions.openSettings(.microphone) }.help(S.captureMicUsage())
            }
            if permissions.systemAccess.needsSettings {
                Text(S.captureSystemDenied()); Button(S.captureOpenSettings()) { permissions.openSettings(.system) }.help(S.captureSystemUsage())
            }
        }
    }
}

/// One Record/Stop for the buttons, the menu, ⌘R and the global shortcut: Record goes into the last-opened draft.
@MainActor func toggleRecording(_ runtime: AppRuntime, _ library: NotesLibrary) {
    if runtime.recording.state == .idle { runtime.recording.record(into: library.recordTarget) } else { runtime.recording.stop() }
}
```

`apps/mac/App/MainWindow.swift` (`Page` moved to `Selection.swift`; the content uses the brand `bg` token):

```swift
// The main window (Mac design 6): a sidebar with Home, the notes grouped by day, Settings, and Setup until setup is
// complete; the note as the document. While the window is open Delia is a regular app; closed, only the menu bar.

import AppKit
import DeliaStore
import SwiftUI

struct MainWindow: View {
    let runtime: AppRuntime
    @Bindable var library: NotesLibrary
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationSplitView {
            Sidebar(runtime: runtime, library: library)
        } detail: {
            Group {
                switch library.selection ?? .page(.home) {
                case .page(.home): HomePage(runtime: runtime, library: library)
                case .page(.settings): SettingsPage(runtime: runtime)
                case .page(.setup): SetupPage(setup: runtime.setup)
                case .note: NotePage(runtime: runtime, library: library)
                }
            }
            .background(hexColor(scheme == .dark ? runtime.colours.tokens.dark.bg : runtime.colours.tokens.light.bg))
        }
        .onAppear { NSApp.setActivationPolicy(.regular); NSApp.activate() }
        .onDisappear { NSApp.hide(nil); NSApp.setActivationPolicy(.accessory); report(nil) }
        .onChange(of: library.selection, initial: true) { report(library.selection ?? .page(.home)) }
    }
    /// With `-DeliaRunCheck <file>`: `home`, `settings`, `setup`, `note` or `closed` (docs/platforms/mac.md).
    private func report(_ selection: Selection?) {
        let name: String
        switch selection {
        case .page(let page)?: name = page.rawValue
        case .note?: name = "note"
        case nil: name = "closed"
        }
        RunCheckReport.shared.write(name)
    }
}
```

`apps/mac/App/Pages/Sidebar.swift` (`groupByDay` joins every note of a day under one section, so a day never has two; the row lookup is linear per visible row, which Task 9 measures):

```swift
import DeliaCore
import DeliaStore
import SwiftUI

/// Home, the notes by day, Settings and Setup (while setup was not complete at launch).
struct Sidebar: View {
    let runtime: AppRuntime
    @Bindable var library: NotesLibrary
    private var pages: [Page] { Page.allCases.filter { $0 != .setup || !runtime.setup.completeAtLaunch } }

    var body: some View {
        List(selection: $library.selection) {
            Label(Page.home.title, systemImage: Page.home.symbol).tag(Selection.page(.home))
            ForEach(library.groups) { group in
                Section(dayTitle(group.day)) {
                    ForEach(group.ids, id: \.self) { id in
                        if let row = library.rows.first(where: { $0.id == id }) { NoteRow(row: row).tag(Selection.note(id)) }
                    }
                }
            }
            if library.unreadable > 0 { Text(S.notesUnreadable(String(library.unreadable))).font(.caption).foregroundStyle(.secondary) }
            ForEach(pages.filter { $0 != .home }) { page in Label(page.title, systemImage: page.symbol).tag(Selection.page(page)) }
        }
        .accessibilityLabel(S.navLabel())
        .toolbar { Button(S.noteNew(), systemImage: "square.and.pencil") { Task { await library.newNote() } } }
    }
    private func dayTitle(_ day: String) -> String {
        let parser = DateFormatter(); parser.locale = Locale(identifier: "en_US_POSIX"); parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: day) else { return day }
        return date.formatted(date: .long, time: .omitted)
    }
}

struct NoteRow: View {
    let row: ListedNote
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.header.title).lineLimit(1)
            Text(String(row.header.startLocal.suffix(5)) + " · " + statusText(row.header)).font(.caption).foregroundStyle(.secondary)
        }
    }
}

func statusText(_ header: NoteHeader) -> String {
    switch header.status {
    case .recording: S.notesStatusRecording()
    case .processing: S.notesStatusProcessing()
    case .ready: isDraft(header) ? S.noteStatusDraft() : S.notesStatusReady()
    case .failed: S.notesStatusFailed()
    }
}
```

`apps/mac/App/Pages/HomePage.swift`:

```swift
import SwiftUI

/// Home: the setup summary until setup is complete, then "Ready" once (Mac design 12), and the shared controls.
struct HomePage: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    var body: some View {
        Form {
            if !runtime.setup.isComplete {
                Button(S.setupProgress(String(runtime.setup.done), String(runtime.setup.states.count))) { library.selection = .page(.setup) }.buttonStyle(.link)
            } else if !runtime.setup.completeAtLaunch {
                Text(S.homeReady())
            }
            CaptureControls(runtime: runtime, library: library, visible: runtime.ui.windowOnScreen)
        }
        .formStyle(.grouped)
        .navigationTitle(S.pageHome())
    }
}
```

`apps/mac/App/Pages/NotePage.swift`, the first real version (title, date, status, the setup summary and the capture controls; Task 4 grows it):

```swift
import DeliaCore
import DeliaStore
import SwiftUI

/// The note as a document (Mac design 6): title, date, status and the capture controls for a draft or the recording.
/// Task 4 adds My notes, the transcript and the transcription actions to this file.
struct NotePage: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    var body: some View {
        if let note = library.selected {
            VStack(alignment: .leading, spacing: 12) {
                Text(note.header.title).font(.title2).bold().textSelection(.enabled)
                Text(note.header.startLocal + " · " + statusText(note.header)).font(.caption).foregroundStyle(.secondary)
                if !runtime.setup.isComplete {
                    Button(S.setupProgress(String(runtime.setup.done), String(runtime.setup.states.count))) { library.selection = .page(.setup) }.buttonStyle(.link)
                }
                if isDraft(note.header) || runtime.recording.lastID == note.header.id && runtime.recording.state != .idle {
                    CaptureControls(runtime: runtime, library: library, visible: runtime.ui.windowOnScreen)
                }
            }
            .padding()
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle(note.header.title)
        } else if library.loadFailed != nil {
            ContentUnavailableView(S.notesErrorGone(), systemImage: "doc.text")
        } else {
            ContentUnavailableView(S.notesSelect(), systemImage: "doc.text")
        }
    }
}
```

`apps/mac/App/Pages/SettingsPage.swift` takes the runtime now, so the window has one shape from here on:

```swift
import SwiftUI

/// Settings: the Setup section (setup R14); the shortcut (Task 5) and launch at login (Task 8) join it.
struct SettingsPage: View {
    let runtime: AppRuntime
    var body: some View {
        Form { Section(S.pageSetup()) { StepList(setup: runtime.setup) } }
            .formStyle(.grouped)
            .navigationTitle(S.pageSettings())
    }
}
```

Delete `NotesPage.swift` and scope `notes.empty` to `"platforms": ["windows"]`.

- [ ] **5. The runtime and the wiring.** `AppRuntime` gains `let library: NotesLibrary`, `let feed: RecordingFeed`, `let colours: BrandColours`, `let ui = UIState()`, `let presence: PresenceConfig`, `private var observations: [Observed] = []` and `func install(_ observed: Observed) { observations.append(observed) }`. The complete tail of `make()` after plan 3's `transcription` is built (plan 3's `settings: TranscriptionSettings` local keeps its name; this plan's file is `appSettings` from Task 5):

```swift
            let colours: BrandColours = try bundled("delia-colours")
            let presence: PresenceConfig = try bundled("presence")
            do { try presence.validate() } catch { throw StartupFailure.checkConfiguration }
            let library = NotesLibrary(store: store, load: { try await store.load($0) })
            let feed = RecordingFeed()
            library.didSelect = { transcription.select($0) }
            // The controller publishes every durable change of the recording note; plan 3 publishes the rest.
            recording.noteChanged = { note in library.noteChanged(note); feed.noteChanged(note) }
            recording.noteRemoved = { library.noteRemoved($0) }
            transcription.noteSaved = { note in library.noteChanged(note); feed.noteChanged(note) }
            transcription.availabilityChanged = { library.audioKeptChanged($0, $1) }
            let previousEnded = recording.captureEnded
            recording.captureEnded = { previousEnded(); feed.ended() }
            return AppRuntime(gate: gate, setup: setup, permissions: permissions, recording: recording, transcription: transcription,
                              library: library, feed: feed, colours: colours, presence: presence)
```

with the matching `private init(gate:setup:permissions:recording:transcription:library:feed:colours:presence:)`. The `captureEnded` wrap runs after `TranscriptionApp.init` assigned plan 3's closure. The patch to plan 3's `TranscriptionApp.swift` (against its plan text; `ProgressModel` in `DeliaNotes/Progress.swift` gains one line, `public func clear(){expected=nil;value=nil}`):

```diff
     private(set) var gaps:[CaptureSource:Int]=[:]
     private var bridge:SetupModelBridge?
     private var lastSequence=0
+    var noteSaved:(StoredNote)->Void = {_ in}
+    var availabilityChanged:(String,Bool)->Void = {_,_ in}
+    // Per note, so selection restores what is current: the pending flag, the current run's token and its last progress.
+    private var pendingByNote:Set<String>=[]
+    private var tokenByNote:[String:RunToken]=[:]
+    private var progressByNote:[String:RunProgress]=[:]
@@
-        coordinator.waiting={[weak self] id,value in
-            guard let self,self.transcript.noteID==id else{return};self.lastSequence+=1
-            self.transcript.pending(value,stamp:.init(noteID:id,epoch:self.transcript.epoch,sequence:self.lastSequence))
-        }
+        coordinator.waiting={[weak self] id,value in
+            guard let self else{return}
+            if value {self.pendingByNote.insert(id)} else {self.pendingByNote.remove(id)}
+            guard self.transcript.noteID==id else{return};self.lastSequence+=1
+            self.transcript.pending(value,stamp:.init(noteID:id,epoch:self.transcript.epoch,sequence:self.lastSequence))
+        }
@@
-        coordinator.runStarted={[weak self] token in guard let self,self.transcript.noteID==token.id else{return};self.progress.expect(token)}
+        coordinator.runStarted={[weak self] token in
+            guard let self else{return}
+            self.tokenByNote[token.id]=token;self.progressByNote[token.id]=nil // a new run: the note's earlier progress is gone
+            if self.transcript.noteID==token.id {self.progress.expect(token)}
+        }
@@
-    func select(_ note:StoredNote){transcript.select(note);lastSequence=0;refreshAvailability(note)}
+    func select(_ note:StoredNote){
+        transcript.select(note);lastSequence=0;refreshAvailability(note)
+        let id=note.header.id
+        if pendingByNote.contains(id) {lastSequence+=1;transcript.pending(true,stamp:.init(noteID:id,epoch:transcript.epoch,sequence:lastSequence))}
+        if let token=tokenByNote[id] {
+            progress.expect(token)
+            if let cached=progressByNote[id],cached.token==token {progress.receive(cached)}
+        } else {progress.clear()}
+    }
@@
-    private func retention(_ values:[AudioAvailability]){for value in values{availability[value.id]=value.audioKept}}
+    private func retention(_ values:[AudioAvailability]){for value in values{availability[value.id]=value.audioKept;availabilityChanged(value.id,value.audioKept)}}
@@
     private func receive(_ event:RunProgress) {
+        guard tokenByNote[event.token.id]==event.token else{return} // only the current run's events are kept
+        progressByNote[event.token.id]=event
         guard transcript.noteID==event.token.id else{return}
         progress.receive(event)
     }
     private func receive(_ note:StoredNote) {
+        noteSaved(note)
         refreshAvailability(note)
```

`refreshAvailability` also calls `availabilityChanged(note.header.id, kept)` after it sets `availability`. The scratch build compiled the views against this shape (`apps/mac/AppTests/HostRuntime.swift`'s scratch copy carried exactly these members). In `applicationDidFinishLaunching` keep plan 2's synchronous `if !runtime.setup.completeAtLaunch { showWindow() }` and add:

```swift
        runtime.install(Observed { runtime.feed.pauseStateChanged(runtime.recording.pauseState) })
        Task {
            await runtime.library.reload()
            if !runtime.setup.completeAtLaunch { await runtime.library.openFirstLaunchNote() }
        }
```

The menu's call site in `DeliaApp.swift` changes in this commit: `CaptureControls(recording: AppRuntime.shared.recording, permissions: AppRuntime.shared.permissions)` becomes `CaptureControls(runtime: AppRuntime.shared, library: AppRuntime.shared.library, visible: true)` (menu content exists only while the menu is open); Home and the note page pass `runtime.ui.windowOnScreen`. `AppDelegate` feeds `runtime.ui.windowOnScreen` from `NSWindow.didChangeOcclusionStateNotification`, `didMiniaturizeNotification`, `didDeminiaturizeNotification` (`occlusionState.contains(.visible) && !isMiniaturized`) and `windowWillClose` (false); `showWindow()` builds `MainWindow(runtime: AppRuntime.shared, library: AppRuntime.shared.library)`. The run check's first-launch page is now `note`: in `instance-check.py` change `wait_for('setup')` to `wait_for('note')` and the `'window'` result to `'note'`.

`apps/mac/AppTests/HostRuntime.swift`, the test-only runtime (the real `AppRuntime` is built in `DeliaApp.swift`, which the host never compiles; this file mirrors its fields so the views compile against the real controllers and plan 3's real `TranscriptionApp`). The line marked `HOST-INIT` is, at implementation, plan 3's real initializer over the copied configs: `try TranscriptionApp(store: store, models: dir.root.appending(path: "models"), settings: decoder.decode(TranscriptionSettings.self, from: Data(contentsOf: shared.appending(path: "config/transcription-mac.json"))), speech: Data(contentsOf: shared.appending(path: "config/speech.json")), manifestData: Data(contentsOf: shared.appending(path: "config/models-mac.json")), transfer: decoder.decode(TransferSettings.self, from: …net.json), storage: decoder.decode(StorageSettings.self, from: …storage.json), steps: decoder.decode(ModelStepConfig.self, from: …model-steps-mac.json).steps, recording: recording, setup: setup)` with `SetupController(dir:config:modelSteps:)`; the scratch build, which has no plan-3 app code, used `TranscriptionApp()` over its scratch copy. The fields after `presence` are the later tasks' and are added with them:

```swift
// The test-only runtime: the fields `AppRuntime` declares, built over a temporary folder with the real controllers
// (`DeliaApp.swift`'s `make()` is never compiled in the host).
import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import SwiftUI

@MainActor final class AppRuntime {
    let setup: SetupController
    let permissions: PermissionController
    let recording: RecordingController
    let transcription: TranscriptionApp
    let library: NotesLibrary
    let feed: RecordingFeed
    let colours: BrandColours
    let ui = UIState()
    let presence: PresenceConfig
    let saver: NoteSaver
    let liveVisibility: LiveVisibility
    let viewport = TranscriptViewport()
    let timings: AppTimings
    let appSettings: AppSettings
    let shortcuts: ShortcutsConfig
    let hotKeys: HotKey.Registry
    let login: LaunchAtLogin
    let island: IslandController
    private var observations: [Observed] = []
    func install(_ observed: Observed) { observations.append(observed) }
    init(dir: DataDir, store: NoteStore, config: CaptureConfig, shared: URL) throws {
        let decoder = JSONDecoder()
        setup = try SetupController(dir: dir, config: decoder.decode(SetupConfig.self, from: Data(contentsOf: shared.appending(path: "config/setup.json"))))
        permissions = PermissionController(config: config, name: "test")
        recording = RecordingController(store: store, config: config, name: "test")
        transcription = TranscriptionApp() // HOST-INIT
        library = NotesLibrary(store: store, load: { try await store.load($0) })
        feed = RecordingFeed()
        colours = try decoder.decode(BrandColours.self, from: Data(contentsOf: shared.appending(path: "brand/tokens/delia-colours.json")))
        presence = try decoder.decode(PresenceConfig.self, from: Data(contentsOf: shared.appending(path: "config/presence.json")))
        timings = AppTimings(uiAutosaveMs: 600)
        saver = NoteSaver(store: store, delayMs: 600)
        let transcription = self.transcription
        liveVisibility = LiveVisibility { transcription.setLiveViewVisible($0) }
        appSettings = AppSettings(dir: dir)
        shortcuts = try decoder.decode(ShortcutsConfig.self, from: Data(contentsOf: shared.appending(path: "config/shortcuts.json")))
        hotKeys = HotKey.Registry { }
        login = LaunchAtLogin(settings: appSettings)
        island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(EmptyView()) })
    }
}
struct AppTimings: Decodable { let uiAutosaveMs: Int }
```

- [ ] **6. Strings (group 3: `note.status.draft`, `record.pause`, `record.resume`, `record.elapsed`, `record.paused`, `home.ready`), docs.** `git diff shared/strings/catalog.json` shows only the added keys. `docs/platforms/mac.md`, The main window: the sidebar's content, headers only, the body read on selection with the error state, New note creating a draft, the first launch opening a blank note with the setup summary on Home and on the note (replace "it opens on the Setup page"), the capture controls in the document, Pause and Resume, the elapsed time and the newest live line in the menu. Remove "Notes says there are no notes yet" and "Notes remains its placeholder page". `docs/specs/setup.md`: the Mac paragraph under Steps loses "or blank first-note editor" and R13 gains "on the Mac the first launch opens the blank note with the setup summary inline; Setup stays in the sidebar".

- [ ] **7. Checks and commit.**

```bash
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
apps/mac/scripts/instance-check.py
git add apps/mac shared/strings/catalog.json shared/brand docs
git commit -m "List Mac notes by day and open a blank note at first launch"
```

Expected: both checks exit 0; the instance check prints `PASS secondary exit 0, data untouched, primary window reopened` with `note`.

## Task 4 [Mac]: My notes, the transcript, export and the app commands

**Rules restated:** My notes is a plain text editor autosaved into `myNotes`, and typing is never lost: versioned buffers per note, one save at a time, only a successful write acknowledges its revision and updates the selected note, a failed one stays pending and is shown; the editor binding's setter is the only place that records typing; flushed on leaving the note, on window close, at Quit (`.terminateLater`, then "Couldn't save My notes" with Retry and Quit Anyway) and before a check exits; the transcript is a right-hand `.inspector` with a View-menu toggle, inline in a narrow window, with the speakers in the note's colours; live lines keep stable ids, the view follows only from the bottom, the first visible line's time and pixel offset are kept per note and restored only after the replacement rows have reported their geometry, "Jump to live" returns (R34, R35); capture and transcription status are shown independently; export is R4 and R9 through an asynchronous sheet, from a snapshot of the stored note taken after the pending My notes were saved through the one save chain (a failed save shows its message and exports nothing, as R11 and Windows do), on a worker, never changing the note; ⌘N, ⌘R, ⌘E, ⌥⌘T, ⌘, and About are app commands. 14-day rule (FluidAudio 0.18.2 the only exception), no sudo, no desktop input.

**Files:** create `apps/mac/App/NoteSaver.swift`, `LiveVisibility.swift`, `Export.swift`, `TranscriptViewport.swift`, `QuitFlow.swift`, `AppCommands.swift`, `apps/mac/App/Pages/TranscriptView.swift`, `apps/mac/AppTests/NotePageTests.swift`, `apps/mac/AppTests/TranscriptViewRenderTests.swift`; replace `Pages/NotePage.swift`; update `Pages/SetupPage.swift` (the wordmark), `DeliaApp.swift`, `project.yml` (wordmark PNGs), `shared/config/mac-capture-checks.json` (`uiAutosaveMs` 600), the catalog (group 4), `docs/specs/note.md`, `docs/specs/recording.md` R34, `docs/platforms/mac.md`, `docs/architecture/configuration.md`.

**Interfaces — Consumes:** `TranscriptModel`, `ProgressModel`, `TranscriptionApp.atBottom`/`anchor`/`setLiveViewVisible`, `coordinator.setLanguage`/`accept`, `SetupController.retry` for a failed model step (plan 3); `markdownExport`, `exportFileName`; `writeAtomic`. **Produces:** `NoteSaver`, `LiveVisibility`, `TranscriptViewport`, `TranscriptView`, `ExportSnapshot`, `ExportPreparation`, `prepareExport(_:saver:store:)`, `exportNote(_:runtime:window:)`, `exportMarkdown(_:to:)`, `exportWithSheet(_:window:)`, `QuitChoice`, `flushBeforeQuit`, `askAboutUnsavedNotes`, `AppCommands`, `AppRuntime.saver`, `liveVisibility`, `viewport`, `timings`.

- [ ] **1. Failing tests.** `apps/mac/AppTests/NotePageTests.swift` (self-contained; reuses Task 3's `tempDir()`; every expectation below is what the scratch host produced):

```swift
import CoreGraphics
import DeliaCore
import DeliaStore
import Foundation
import Testing

// spec: note R1 (myNotes): versioned buffers, serialized saves, failures kept, successful saves published
@MainActor @Test func autosaveAcknowledgesOnlySuccessfulRevisionsAndKeepsFailedText() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-06 09:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1, text: "kept")]; try await store.save(note)
    _ = try await store.create(startMs: 2, title: "u", startLocal: "2026-11-06 09:00", status: .ready)
    let saver = NoteSaver(store: store, delayMs: 5)
    var published: [String] = []
    saver.saved = { published.append($0.body.myNotes) }
    saver.typed(id: "1", text: "first"); saver.typed(id: "1", text: "second")
    await saver.flush()
    #expect(try await store.load("1").body.myNotes == "second" && !saver.hasPending && published == ["second"])
    let folder = try store.folder("1")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) // the write fails
    saver.typed(id: "1", text: "third"); saver.typed(id: "2", text: "other")
    await saver.flush()
    #expect(saver.failed.contains("1") && saver.hasPending && saver.text(for: "1", stored: "stale") == "third")
    let one = try await store.load("1"), two = try await store.load("2")
    #expect(one.body.myNotes == "second" && two.body.myNotes == "other")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    _ = try await store.update("1") { $0.body.lines.append(NoteLine(id: "l2", speaker: "me", startMs: 2, endMs: 3, text: "live")) }
    async let a: Void = saver.flush()
    async let b: Void = saver.flush() // concurrent flushes are serialized
    _ = await (a, b)
    let saved = try await store.load("1")
    #expect(saved.body.myNotes == "third" && saved.body.lines.count == 2 && saver.failed.isEmpty && !saver.hasPending)
    saver.typed(id: "1", text: "fourth")
    var choices = [QuitChoice.retry, .quitAnyway], asked = 0
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    let mayQuit = await flushBeforeQuit(saver: saver) { asked += 1; return choices.removeFirst() }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    #expect(mayQuit && asked == 2 && saver.hasPending) // Quit Anyway after one Retry; nothing was lost silently
    #expect(await flushBeforeQuit(saver: saver) { Issue.record("asked without a failure"); return .quitAnyway })
    #expect(try await store.load("1").body.myNotes == "fourth")
}

// spec: note R1 (myNotes): three overlapping flushes with typing between them never cross acknowledgements
@MainActor @Test func overlappingFlushesRunInOneChainAndTypingBetweenThemIsSaved() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    _ = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-06 09:00", status: .ready)
    let gate = AsyncGate(), started = AsyncGate(), saver = NoteSaver(store: store, delayMs: 1000)
    var writes: [String] = []
    saver.write = { id, text in writes.append(text); await started.open(); await gate.wait(); return try await store.update(id) { $0.body.myNotes = text } }
    saver.typed(id: "1", text: "a")
    let first = saver.flushTask()
    await started.wait() // the first write is in flight before the next keystroke
    saver.typed(id: "1", text: "b")
    let second = saver.flushTask()
    saver.typed(id: "1", text: "c")
    let third = saver.flushTask()
    try await Task.sleep(for: .milliseconds(20)); await gate.open()
    await first.value; await second.value; await third.value
    #expect(writes == ["a", "c"] && !saver.hasPending) // one chain: a first, then the newest text once, nothing crossed
    #expect(try await store.load("1").body.myNotes == "c")
}

// spec: recording R34
@MainActor @Test func liveVisibilityIsTheOrOfInspectorAndHoverCardWhileTheWindowIsOnScreen() {
    var sent: [Bool] = []
    let live = LiveVisibility { sent.append($0) }
    live.recordingNoteID = "7"
    live.inspector(noteID: "7", presented: true)
    live.window(onScreen: true)                  // true
    live.hoverCard(true)
    live.window(onScreen: false)                 // the card keeps it
    live.hoverCard(false)                        // false
    live.window(onScreen: true)                  // true
    live.inspector(noteID: "8", presented: true) // false: reading another note
    live.inspector(noteID: "7", presented: true) // true
    live.recordingNoteID = nil                   // false
    #expect(sent == [true, false, true, false, true, false])
}

// spec: recording R34: the viewport keeps the first visible line's time and pixel offset across a replacement
@MainActor @Test func viewportAnchorsByTimeAndOffsetAndFollowsOnlyFromTheBottom() {
    let v = TranscriptViewport()
    let lines = (0..<5).map { NoteLine(id: "live-microphone-\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "x") }
    v.open("n", lines: lines)
    for (i, line) in lines.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 40), width: 300, height: 40)) }
    v.viewport(CGRect(x: 0, y: 55, width: 300, height: 100), contentHeight: 200)
    #expect(v.anchor == ViewportAnchor(timeMs: 1000, offset: 15) && !v.atBottom && v.firstVisibleID == "live-microphone-1")
    let final = (0..<6).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "y") }
    v.restore(.anchor(lineID: "l1", offset: 15), lines: final)
    #expect(abs((v.requestedY ?? -1) - 200 / 6) < 0.01 && v.pending != nil && v.frames.isEmpty && v.restoreGeneration == 1) // no frame: its share of the 200-point content; stale frames pruned
    v.viewport(CGRect(x: 0, y: 50, width: 300, height: 100), contentHeight: 300)
    #expect(v.anchor == ViewportAnchor(timeMs: 1000, offset: 15) && v.pending != nil) // the saved anchor stays until the restore completes
    for (i, line) in final.enumerated() { v.rowFrame(line.id, CGFloat(i * 50) == 0 ? CGRect(x: 0, y: 0, width: 300, height: 50) : CGRect(x: 0, y: CGFloat(i * 50), width: 300, height: 50)) }
    #expect(v.requestedY == 65 && v.pending != nil) // the exact y once the row measured; pending until applied
    v.applied(); #expect(v.pending == nil && v.requestedY == nil)
    #expect(v.estimatedY("l5") == 250 && v.estimatedY("l1") == 50) // from the nearest measured row and the mean height
    v.viewport(CGRect(x: 0, y: 100, width: 300, height: 100), contentHeight: 200)
    #expect(v.atBottom && v.anchor == ViewportAnchor(timeMs: 2000, offset: 0))
    v.restore(.bottom, lines: final)
    #expect(v.requestedBottom && v.requestedY == nil)
    v.open("other", lines: []); #expect(v.anchor == nil && v.frames.isEmpty)
    v.open("n", lines: final); #expect(v.anchor == ViewportAnchor(timeMs: 2000, offset: 0) && v.pending == .anchor(lineID: "l2", offset: 0) && v.requestedY == 0) // no frames and no content height after open: the estimate is 0
    // A live line appended below the reader leaves the anchored row's frame unchanged: the restore still completes,
    // from the re-measure the generation forces, and from the geometry pass when the position already matches.
    for (i, line) in final.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 50), width: 300, height: 50)) }
    v.applied()
    v.viewport(CGRect(x: 0, y: 100, width: 300, height: 100), contentHeight: 350)
    let appended = final + [NoteLine(id: "l6", speaker: "me", startMs: 6000, endMs: 6900, text: "live")]
    v.restore(followAction(wasAtBottom: false, anchor: v.anchor, lines: appended), lines: appended)
    #expect(v.pending == .anchor(lineID: "l2", offset: 0) && v.restoreGeneration == 3 && v.requestedY == nil) // the row has a frame: no scroll by estimate
    v.viewport(CGRect(x: 0, y: 100, width: 300, height: 350), contentHeight: 350) // a geometry pass before the re-measure: a stale frame never completes it
    #expect(v.pending != nil)
    v.rowFrame("l2", CGRect(x: 0, y: 100, width: 300, height: 50)) // same frame, re-reported by the generation: in place, complete
    #expect(v.requestedY == nil && v.pending == nil && v.anchor == ViewportAnchor(timeMs: 2000, offset: 0))
    // A line interleaved above the reader moved the anchored row: the stale frame says 100, the re-measure says 150;
    // the restore completes with the re-measured y, never the stale one.
    v.restore(.anchor(lineID: "l2", offset: 0), lines: appended)
    v.viewport(CGRect(x: 0, y: 100, width: 300, height: 100), contentHeight: 400); #expect(v.pending != nil)
    v.rowFrame("l2", CGRect(x: 0, y: 125, width: 300, height: 50)); #expect(v.requestedY == 125 && v.pending != nil)
    v.viewport(CGRect(x: 0, y: 125, width: 300, height: 100), contentHeight: 400); #expect(v.pending == nil && v.anchor == ViewportAnchor(timeMs: 2000, offset: 0))
    // Navigating away during a pending restore installs only the destination's; the destination's scrolling saves.
    v.restore(.anchor(lineID: "l1", offset: 0), lines: appended); #expect(v.pending != nil)
    v.open("other", lines: final); #expect(v.pending == nil)
    for (i, line) in final.enumerated() { v.rowFrame(line.id, CGRect(x: 0, y: CGFloat(i * 50), width: 300, height: 50)) }
    v.viewport(CGRect(x: 0, y: 50, width: 300, height: 100), contentHeight: 300)
    #expect(v.anchor == ViewportAnchor(timeMs: 1000, offset: 0))
}

// spec: note R4 R11: export waits for the My notes save; typing then exporting at once exports the new text
@MainActor @Test func exportAfterTypingWaitsForTheSaveAndExportsTheNewText() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready)
    let saver = NoteSaver(store: store, delayMs: 60_000) // no autosave delay elapses in this test
    saver.typed(id: note.header.id, text: "latest text")
    guard case .ready(let saved) = await prepareExport(note, saver: saver, store: store) else { Issue.record("not ready"); return }
    #expect(saved.body.myNotes == "latest text" && !saver.hasPending)
    let target = dir.root.appending(path: "out.md")
    try await exportMarkdown(ExportSnapshot(saved), to: target)
    #expect(try String(contentsOf: target, encoding: .utf8).contains("## My notes\n\nlatest text\n"))
}

// spec: note R4 R11: a failed My notes save stops the export; nothing is written
@MainActor @Test func exportStopsWhenTheMyNotesSaveFails() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready)
    let saver = NoteSaver(store: store, delayMs: 60_000)
    let folder = try store.folder(note.header.id)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
    saver.typed(id: note.header.id, text: "unsaved")
    guard case .failed(let message) = await prepareExport(note, saver: saver, store: store) else { Issue.record("exported"); return }
    #expect(message == S.settingsErrorSave(S.noteMyNotes()) && saver.hasPending && saver.failed.contains(note.header.id))
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.root.path).filter { $0.hasSuffix(".md") }.isEmpty)
}

// spec: note R4 R9
@MainActor @Test func exportWritesASnapshotThroughATempAndReportsAFailedOverwrite() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 75000, title: "Release planning", startLocal: "2025-11-02 11:00", status: .ready)
    note.header.endMs = 75000 + 63 * 60000 - 20000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 75000, endMs: 76000, text: "Thanks ")]
    note.body.myNotes = "\n  Ship Friday \n\nAsk about beta  \n"
    try await store.save(note)
    let before = try Data(contentsOf: store.folder(note.header.id).appending(path: "note.json"))
    let target = dir.root.appending(path: exportFileName(note.header.title, fallback: S.exportDefaultName()))
    try await exportMarkdown(ExportSnapshot(note), to: target)
    #expect(target.lastPathComponent == "Release planning.md")
    #expect(try String(contentsOf: target, encoding: .utf8) == "# Release planning\n\n_2025-11-02 11:00 · 63 min_\n\n_Me_\n\n## My notes\n\n  Ship Friday\n\nAsk about beta\n\n## Transcript\n\n**Me** (1:15): Thanks\n")
    #expect(try Data(contentsOf: store.folder(note.header.id).appending(path: "note.json")) == before)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.root.path).filter { $0.hasSuffix(".tmp") }.isEmpty)
    let locked = dir.root.appending(path: "locked", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
    await #expect(throws: (any Error).self) { try await exportMarkdown(ExportSnapshot(note), to: locked.appending(path: "x.md")) }
    #expect(try String(contentsOf: target, encoding: .utf8).hasPrefix("# Release planning"))
}
```

`apps/mac/AppTests/TranscriptViewRenderTests.swift` lays the real `TranscriptView` out in a window of the test process, shown briefly while `check-all.sh` runs (no input, the prohibited activation policy): the lazy rows report their frames and re-measure for a restore. A test process has no application run loop, so SwiftUI delivers no scroll geometry there; the scroll paths were run in scratch in an executable probe over the real `TranscriptViewport` with `TranscriptView`'s exact modifiers (`plan4/probe-viewport`: a restore to a far, uncreated row completes by the y estimate and lands at its time and offset; an offset of 7 points at a row survives a live append) and are gated at implementation by the UI check's anchor steps.

```swift
import AppKit
import DeliaAudio
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import SwiftUI
import Testing

/// A window of the test process, shown briefly while `check-all.sh` runs; no desktop input. Pumps the main queue so
/// SwiftUI's geometry callbacks reach the viewport.
@MainActor private func settle() async throws {
    for _ in 0..<25 {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try await Task.sleep(for: .milliseconds(20))
    }
}

// spec: recording R34: a rendered transcript measures its lazy rows and re-measures them for a restore
@MainActor @Test func renderedTranscriptMeasuresItsLazyRows() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let config = try JSONDecoder().decode(CaptureConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/recording.json")))
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    let runtime = try AppRuntime(dir: dir, store: store, config: config, shared: root.appending(path: "shared"))
    var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = (0..<40).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 500), endMs: Int64($0 * 500 + 400), text: "Line \($0)") }
    try await store.save(note)
    runtime.transcription.select(note)
    let model = runtime.transcription.transcript, viewport = runtime.viewport
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: TranscriptView(runtime: runtime, noteID: note.header.id))
    window.orderFrontRegardless() // a window of the test process, shown briefly, with no input
    window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
    try await settle()
    // In a test process (no application run loop) SwiftUI lays the lazy rows out and reports their frames through the
    // generation-stamped measurement, but delivers no scroll geometry; the scroll paths are the UI check's.
    #expect(viewport.frames["l0"] != nil && viewport.frames["l30"] == nil && viewport.estimatedY("l39") > 240)
    viewport.restore(.anchor(lineID: "l0", offset: 0), lines: model.lines)
    try await settle()
    #expect(viewport.frames["l0"] != nil && viewport.restoreGeneration == 1)
    window.close()
}
```

The host inventory gains both test files, `NoteSaver.swift`, `LiveVisibility.swift`, `Export.swift`, `TranscriptViewport.swift`, `QuitFlow.swift`, `AppCommands.swift`, `Pages/TranscriptView.swift` and the new `Pages/NotePage.swift`; `HostRuntime.swift` gains `saver`, `liveVisibility`, `viewport` and `timings`. Expected red: `cannot find 'NoteSaver'`, `'LiveVisibility'`, `'TranscriptViewport'`, `'ExportSnapshot'`, `'prepareExport'`, `'flushBeforeQuit'`.

- [ ] **2. The saver and the quit flow.** `apps/mac/App/NoteSaver.swift`:

```swift
// My notes autosave (docs/specs/note.md, myNotes): versioned per-note buffers, one save at a time, only a successful
// write acknowledges its revision, a failed one stays pending and is shown. Nothing runs when nothing is pending.

import DeliaCore
import DeliaStore
import Foundation
import Observation

@MainActor @Observable final class NoteSaver {
    private struct Buffer { var text: String; var revision: Int; var saved: Int }
    private let store: NoteStore
    private let delayMs: Int
    private var buffers: [String: Buffer] = [:]
    private var timer: Task<Void, Never>?
    /// One chain of saves: every flush appends a task that awaits the one before it, installed before any
    /// suspension, so acknowledgements never cross buffer lifetimes.
    private var saving: Task<Void, Never>?
    /// Injectable for tests; the real one is the store's update.
    var write: (String, String) async throws -> StoredNote
    /// Note ids whose last write failed; the note page shows `settings.error.save` for them until a write succeeds.
    private(set) var failed: Set<String> = []
    /// A successful save, with the note as written, so the library's selected note never goes stale.
    var saved: (StoredNote) -> Void = { _ in }
    init(store: NoteStore, delayMs: Int) {
        self.store = store; self.delayMs = delayMs
        write = { id, text in try await store.update(id) { $0.body.myNotes = text } }
    }

    /// What the editor shows for a note: the unsaved buffer wins over the stored body, so reopening never regresses.
    func text(for id: String, stored: String) -> String { buffers[id]?.text ?? stored }
    var hasPending: Bool { buffers.values.contains { $0.revision != $0.saved } }

    /// A keystroke; hydrating the editor with the stored text is not typing and does not call this.
    func typed(id: String, text: String) {
        var buffer = buffers[id] ?? Buffer(text: text, revision: 0, saved: 0)
        guard buffer.text != text || buffer.revision == 0 else { return }
        buffer.text = text; buffer.revision += 1; buffers[id] = buffer
        timer?.cancel()
        timer = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(self?.delayMs ?? 0))) != nil else { return }
            await self?.flush()
        }
    }
    /// Saves every pending buffer, one after the other, waiting for a save already running. Safe to call any time.
    func flush() async {
        let task = flushTask()
        await task.value
        if saving == task { saving = nil }
    }
    /// The chain link, installed synchronously, so a flush requested before a suspension precedes a later one.
    @discardableResult func flushTask() -> Task<Void, Never> {
        timer?.cancel(); timer = nil
        let previous = saving
        let task = Task { await previous?.value; await self.saveAll() }
        saving = task
        return task
    }
    private func saveAll() async {
        var tried: Set<String> = []
        while let (id, buffer) = buffers.sorted(by: { $0.key < $1.key }).first(where: { $0.value.revision != $0.value.saved && !tried.contains($0.key) }) {
            do {
                let written = try await write(id, buffer.text)
                saved(written)
                guard var now = buffers[id] else { continue }
                now.saved = max(now.saved, buffer.revision); buffers[id] = now
                failed.remove(id)
                if now.saved == now.revision { buffers[id] = nil } else { continue } // typed again meanwhile: save once more
            } catch {
                appLog.error("my-notes-save-failed \((error as NSError).code, privacy: .public)")
                failed.insert(id); tried.insert(id) // keep the buffer; the next keystroke or flush retries
            }
        }
    }
}
```

`apps/mac/App/QuitFlow.swift`:

```swift
import AppKit

enum QuitChoice { case retry, quitAnyway }

/// Quit never silently loses text: every pending My notes buffer is flushed; while one still fails, the user chooses
/// Retry or Quit Anyway. Returns true when the app may terminate.
@MainActor func flushBeforeQuit(saver: NoteSaver, ask: () -> QuitChoice) async -> Bool {
    while true {
        await saver.flush()
        guard saver.hasPending else { return true }
        if ask() == .quitAnyway { return true }
    }
}

/// The alert of `flushBeforeQuit` in the app.
@MainActor func askAboutUnsavedNotes() -> QuitChoice {
    let alert = NSAlert()
    alert.messageText = S.quitUnsavedTitle(); alert.informativeText = S.quitUnsavedBody()
    alert.addButton(withTitle: S.quitRetry()); alert.addButton(withTitle: S.quitAnyway())
    return alert.runModal() == .alertFirstButtonReturn ? .retry : .quitAnyway
}
```

The delay is `uiAutosaveMs` from `shared/config/mac-capture-checks.json`, added now (`"uiAutosaveMs": 600`), decoded at launch as `struct AppTimings: Decodable { let uiAutosaveMs: Int }` through `bundled("mac-capture-checks")` and kept as `AppRuntime.timings`; `saver.saved` is wired to `library.noteChanged` in `make()`. Saves form one chain: `flushTask()` installs, before any suspension, a task that awaits the one before it, so three overlapping flushes with typing between them write the first text and then the newest once (`overlappingFlushesRunInOneChainAndTypingBetweenThemIsSaved`). Flushes: `NotePage` on `onChange(of: note.header.id)` and `onDisappear`; `AppDelegate.windowWillClose`; `applicationShouldTerminate` returns `.terminateLater` whenever a recording runs or `saver.hasPending`, and replies after plan 2's recording wait and `await flushBeforeQuit(saver: runtime.saver, ask: askAboutUnsavedNotes)`; `UIRunCheck` before `exit`.

- [ ] **3. Live visibility, the viewport and export.** `apps/mac/App/LiveVisibility.swift`:

```swift
import Foundation
import Observation

/// Plan 3's live-view visibility input is the OR of the recording note's inspector, while its window is on screen,
/// and the island's hover card (Mac design 6, R34). Any other note's inspector is reading, not live demand.
@MainActor @Observable final class LiveVisibility {
    var recordingNoteID: String? { didSet { send() } }
    private var inspectorNoteID: String?
    private var inspectorPresented = false
    private var windowOnScreen = false
    private var hoverCardVisible = false
    private var last = false
    private let sink: (Bool) -> Void
    init(_ sink: @escaping (Bool) -> Void) { self.sink = sink }
    func inspector(noteID: String?, presented: Bool) { inspectorNoteID = noteID; inspectorPresented = presented; send() }
    /// Visible occlusion state and not miniaturized; false when the window closes.
    func window(onScreen: Bool) { windowOnScreen = onScreen; send() }
    func hoverCard(_ visible: Bool) { hoverCardVisible = visible; send() }
    var value: Bool { recordingNoteID != nil && ((inspectorPresented && windowOnScreen && inspectorNoteID == recordingNoteID) || hoverCardVisible) }
    private func send() { let now = value; guard now != last else { return }; last = now; sink(now) }
}
```

`AppDelegate` forwards `runtime.ui.windowOnScreen` changes to `liveVisibility.window(onScreen:)`; `TranscriptView` feeds `inspector(noteID:presented:)` on appear, disappear and `onChange(of: noteID)`. `apps/mac/App/TranscriptViewport.swift`, the app's own scroll controller, which the UI check drives:

```swift
import CoreGraphics
import DeliaCore
import Foundation
import Observation

/// Where the reader is in the transcript, from measured geometry in the content's own coordinate space: the first
/// line intersecting the viewport, its time and its pixel offset from the top, and whether the view is at the bottom
/// (R34). The anchor is kept per note, so leaving and returning, or moving the transcript inline, restores it.
@MainActor @Observable final class TranscriptViewport {
    private(set) var noteID: String?
    private(set) var frames: [String: CGRect] = [:]
    private(set) var visible = CGRect.zero
    private(set) var contentHeight: CGFloat = 0
    private(set) var atBottom = true
    private(set) var firstVisibleID: String?
    private(set) var anchors: [String: ViewportAnchor] = [:]
    private var times: [String: Int64] = [:]
    /// The anchor still to restore once the rows it needs have reported their frames.
    private(set) var pending: FollowAction?
    /// What the view should scroll to, set here and consumed by the view: a y (an estimate for a row that has no
    /// frame yet, then the exact one once it measured), or the bottom edge. `requestedY` stays until `applied()`.
    var requestedY: CGFloat?
    var requestedBottom = false
    private var awaitingLayout: String?
    /// Bumped by every anchor restore: the rows measure again even when their frame is unchanged, and a pending
    /// restore completes only from a frame measured in the current generation, never from a stale one.
    private(set) var restoreGeneration = 0
    private var measured: [String: Int] = [:]
    private var order: [String] = []
    var anchor: ViewportAnchor? { noteID.flatMap { anchors[$0] } }

    func open(_ id: String, lines: [NoteLine]) {
        // Whatever was being restored belongs to the note being left; only the destination's restore is installed.
        pending = nil; awaitingLayout = nil
        // A new window, a resized one or the inline slot lays rows out again: every old frame is stale.
        frames = [:]; measured = [:]; requestedY = nil; requestedBottom = false
        if noteID != id { visible = .zero; contentHeight = 0; atBottom = anchors[id] == nil; firstVisibleID = nil; noteID = id }
        self.lines(lines)
        // Returning to a note: restore its kept anchor once the rows exist.
        if let kept = anchors[id] { restore(followAction(wasAtBottom: false, anchor: kept, lines: lines), lines: lines) }
    }
    func forget(_ id: String) { anchors[id] = nil; if noteID == id { noteID = nil; frames = [:] } }
    /// New lines: stale frames of ids that are gone are pruned, so a replaced live id never anchors a restore.
    func lines(_ lines: [NoteLine]) {
        times = Dictionary(lines.map { ($0.id, $0.startMs) }, uniquingKeysWith: { a, _ in a })
        order = lines.map(\.id)
        frames = frames.filter { times[$0.key] != nil }; measured = measured.filter { times[$0.key] != nil }
    }
    func rowFrame(_ id: String, _ frame: CGRect) {
        guard times[id] != nil else { return }
        frames[id] = frame; measured[id] = restoreGeneration
        if awaitingLayout == id, case .anchor(_, let offset)? = pending {
            // The row measured in this restore's generation: the exact position. `pending` stays until the view's
            // scroll geometry reached it (`applied`) or already matches (`viewport`).
            awaitingLayout = nil
            let y = frame.minY + CGFloat(offset)
            // Already there (the row re-measured in place, or the last known y was right): complete without a scroll.
            if abs(visible.minY - y) <= 1 { pending = nil; requestedY = nil } else { requestedY = y }
        }
    }
    /// The view's scroll geometry reached `requestedY`: the restore is complete, unless that y was only the estimate
    /// and the row's own measurement is still to come.
    func applied() { guard awaitingLayout == nil else { return }; pending = nil; requestedY = nil }
    /// Where a row with no frame probably is: the nearest measured row's top moved by the index distance times the
    /// mean measured row height; with nothing measured, its share of the content height. The scroll there creates the
    /// rows around it, and the row's own measurement then gives the exact y.
    private func offsetOf(_ action: FollowAction) -> Double { if case .anchor(_, let offset) = action { return offset }; return 0 }
    func estimatedY(_ id: String) -> CGFloat {
        guard let index = order.firstIndex(of: id) else { return 0 }
        let known = order.enumerated().filter { frames[$0.element] != nil }
        guard let nearest = known.min(by: { abs($0.offset - index) < abs($1.offset - index) }), let frame = frames[nearest.element] else {
            return order.isEmpty ? 0 : CGFloat(index) / CGFloat(order.count) * contentHeight
        }
        let mean = known.map { frames[$0.element]!.height }.reduce(0, +) / CGFloat(known.count)
        return max(0, frame.minY + CGFloat(index - nearest.offset) * mean)
    }
    func viewport(_ rect: CGRect, contentHeight: CGFloat) {
        visible = rect; self.contentHeight = max(contentHeight, frames.values.map(\.maxY).max() ?? 0)
        atBottom = contentHeight <= rect.maxY + 4
        let first = frames.filter { $0.value.maxY > rect.minY && $0.value.minY < rect.maxY }.min { $0.value.minY < $1.value.minY }
        firstVisibleID = first?.key
        // A pending restore completes from a geometry pass only with the row's frame of this generation, never a stale
        // one: no scroll when the position already matches (or the view is at its end and cannot go further), else
        // the exact y. An unchanged row (a live line appended below the reader) still re-measures, so it never stays pending.
        if case .anchor(let id, let offset)? = pending, let frame = frames[id], measured[id] == restoreGeneration {
            let y = frame.minY + CGFloat(offset)
            if abs(rect.minY - y) <= 1 || (y > rect.minY && contentHeight <= rect.maxY + 1) { pending = nil; awaitingLayout = nil; requestedY = nil }
            else { requestedY = y }
        }
        // The saved anchor stays until a restoration has completed.
        if pending == nil, let first, let id = noteID { anchors[id] = ViewportAnchor(timeMs: times[first.key] ?? 0, offset: Double(rect.minY - first.value.minY)) }
    }
    /// The y for a follow action over the current frames: the anchored line's top plus the kept offset.
    func restoreY(for action: FollowAction) -> CGFloat? {
        guard case .anchor(let id, let offset) = action, let frame = frames[id] else { return nil }
        return frame.minY + CGFloat(offset)
    }
    /// After a model update: bottom follows at once; an anchor waits for its row's frame (`tryRestore`).
    func restore(_ action: FollowAction, lines: [NoteLine]) {
        self.lines(lines)
        switch action {
        case .bottom: pending = nil; awaitingLayout = nil; requestedY = nil; requestedBottom = true
        case .anchor(let id, _):
            // The generation makes every row measure again, so an unchanged frame also reports and finishes the
            // restore without moving the view; a row with no frame is reached by its estimated y first.
            pending = action; awaitingLayout = id; restoreGeneration += 1
            if let frame = frames[id] {
                // A created row re-measures where it is; a row the lazy stack released is reached by its last known y.
                if !frame.intersects(visible) { requestedY = frame.minY + CGFloat(offsetOf(action)) }
            } else { requestedY = estimatedY(id) }
        case .none: pending = nil; awaitingLayout = nil
        }
    }
}
```

`apps/mac/App/Export.swift`:

```swift
import AppKit
import DeliaCore
import DeliaStore
import Foundation
import UniformTypeIdentifiers

/// An immutable copy of what the export reads, so the worker never touches the note or the model.
struct ExportSnapshot: Sendable {
    let title: String, startLocal: String, startMs: Int64, endMs: Int64?, myNotes: String
    let speakers: [NoteSpeaker], lines: [NoteLine], labels: ExportLabels
    @MainActor init(_ note: StoredNote) {
        title = note.header.title; startLocal = note.header.startLocal; startMs = note.header.startMs; endMs = note.header.endMs
        myNotes = note.body.myNotes; speakers = note.body.speakers; lines = note.body.lines
        labels = ExportLabels(transcript: S.exportTranscript(), minutes: S.exportMinutes(), myNotes: S.exportMyNotes())
    }
}

/// R4 and R9: the Markdown is built and written whole, through a temp beside the target, off the main actor.
func exportMarkdown(_ snapshot: ExportSnapshot, to url: URL) async throws {
    try await Task.detached(priority: .userInitiated) {
        let text = markdownExport(title: snapshot.title, startLocal: snapshot.startLocal, startMs: snapshot.startMs, endMs: snapshot.endMs,
            myNotes: snapshot.myNotes, speakers: snapshot.speakers, lines: snapshot.lines, labels: snapshot.labels)
        try writeAtomic(Data(text.utf8), to: url)
    }.value
}

/// What an export starts from: the note as saved after the pending My notes went to disk, or the save failure.
enum ExportPreparation { case ready(StoredNote), failed(String) }

/// Export waits for the My notes save and stops if it failed (note R11, as Windows does): the pending buffer is
/// flushed through the one save chain, a failure shows the save message and exports nothing, and the snapshot is
/// taken from the stored note the flush published.
@MainActor func prepareExport(_ note: StoredNote, saver: NoteSaver, store: NoteStore) async -> ExportPreparation {
    await saver.flush()
    guard !saver.failed.contains(note.header.id) else { return .failed(S.settingsErrorSave(S.noteMyNotes())) }
    do { return .ready(try await store.load(note.header.id)) }
    catch { appLog.error("export-load-failed \((error as NSError).code, privacy: .public)"); return .failed(S.notesErrorExport(error.localizedDescription)) }
}

/// Export from the toolbar or ⌘E: the flush first, then Save As on the saved note.
@MainActor func exportNote(_ note: StoredNote, runtime: AppRuntime, window: NSWindow?) async -> String? {
    switch await prepareExport(note, saver: runtime.saver, store: runtime.recording.store) {
    case .failed(let message): return message
    case .ready(let saved): return await exportWithSheet(saved, window: window)
    }
}

/// Save As as a sheet on the window (modal without one), which confirms before overwriting; cancelling writes
/// nothing. The result is the message the page shows, nil when cancelled.
@MainActor func exportWithSheet(_ note: StoredNote, window: NSWindow?) async -> String? {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = exportFileName(note.header.title, fallback: S.exportDefaultName())
    panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
    let response: NSApplication.ModalResponse
    if let window { response = await panel.beginSheetModal(for: window) } else { response = panel.runModal() }
    guard response == .OK, let url = panel.url else { return nil }
    let snapshot = ExportSnapshot(note)
    do { try await exportMarkdown(snapshot, to: url); return S.notesExported(url.lastPathComponent) }
    catch {
        appLog.error("export-failed \((error as NSError).code, privacy: .public)")
        return S.notesErrorExport(error.localizedDescription)
    }
}
```

- [ ] **4. The transcript view.** The named coordinate space sits on the `LazyVStack`, so row frames are in the content's own space, the same space as `onScrollGeometryChange`'s `visibleRect`. A restore scrolls by y, never by id (an id scroll neither creates an uncreated row nor reaches one above the viewport): `restore(.anchor)` sets `pending`, `awaitingLayout` and bumps `restoreGeneration`, which every row's `onGeometryChange` value includes, so the anchored row measures again even when its frame is unchanged; a row with no frame is reached first by `estimatedY` (the nearest measured row's top moved by the index distance times the mean row height), a row the lazy stack released by its last known y, a created row not at all. Every measurement is stamped with its generation (`measured`), and a pending restore completes only from a frame of the current generation, never a stale one: the row's own report gives the exact `requestedY` (or completes in place when the view is already there), the view scrolls there and the restore is acknowledged from `onScrollGeometryChange` once the visible rect is within a point of it (`applied()`, which ignores the arrival at a mere estimate). The saved anchor is not rewritten while a restore is pending. `open` clears `pending` unconditionally, discards every old frame and installs only the destination's restore; the bottom follows with `scrollTo(edge: .bottom)` (`requestedBottom`).

```swift
// The transcript with the follow rule (recording R34, R35): follow only from the bottom, keep the first visible line's
// time and offset while reading, "Jump to live" returns, the final transcript keeps the position by time.

import DeliaCore
import DeliaNotes
import SwiftUI

struct TranscriptView: View {
    let runtime: AppRuntime
    let noteID: String
    @State private var position = ScrollPosition()
    /// The y the view last scrolled to for a restore; the restore is acknowledged when the geometry reaches it.
    @State private var targetY: CGFloat?
    @Environment(\.colorScheme) private var scheme

    private var model: TranscriptModel { runtime.transcription.transcript }
    private var viewport: TranscriptViewport { runtime.viewport }
    private var names: [String: NoteSpeaker] { Dictionary(model.speakers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }

    var body: some View {
        ScrollView {
            // The named space is the content's own, so row frames do not move with the scroll offset.
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(model.lines, id: \.id) { line in
                    HStack(alignment: .top, spacing: 8) {
                        Text(clockText(line.startMs)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(names[line.speaker]?.name ?? line.speaker).font(.caption).foregroundStyle(speakerColour(names[line.speaker]?.color ?? 0))
                            Text(line.text).textSelection(.enabled)
                        }
                    }
                    .id(line.id)
                    .onGeometryChange(for: RowMeasure.self) { RowMeasure(frame: $0.frame(in: .named("transcript")), generation: viewport.restoreGeneration) } action: { viewport.rowFrame(line.id, $0.frame) }
                }
                if model.lines.isEmpty { Text(S.notesNoSpeech()).foregroundStyle(.secondary) }
            }
            .padding()
            .coordinateSpace(name: "transcript")
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in viewport.viewport(viewport.visible, contentHeight: height) }
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
            if let targetY, abs(rect.minY - targetY) <= 1 { viewport.applied(); self.targetY = nil }
            viewport.viewport(rect, contentHeight: viewport.contentHeight); publishAnchor()
        }
        .onChange(of: model.followRevision) { viewport.restore(model.follow, lines: model.lines) }
        .onChange(of: model.lines.map(\.id)) { viewport.lines(model.lines) }
        .onChange(of: viewport.requestedY, initial: true) { if let y = viewport.requestedY { position.scrollTo(y: y); targetY = y } }
        .onChange(of: viewport.requestedBottom, initial: true) { if viewport.requestedBottom { position.scrollTo(edge: .bottom); viewport.requestedBottom = false } }
        .safeAreaInset(edge: .bottom) {
            if !viewport.atBottom, runtime.feed.summary?.noteID == noteID {
                Button(S.noteJumpToLive()) { viewport.restore(.bottom, lines: model.lines) }.padding(8)
            }
        }
        .onAppear { viewport.open(noteID, lines: model.lines); runtime.liveVisibility.inspector(noteID: noteID, presented: true) }
        .onChange(of: noteID) { viewport.open(noteID, lines: model.lines); runtime.liveVisibility.inspector(noteID: noteID, presented: true) }
        .onDisappear { runtime.liveVisibility.inspector(noteID: noteID, presented: false) }
    }
    /// A row's frame plus the restore generation, so a restore re-measures unchanged rows too.
    private struct RowMeasure: Equatable { var frame: CGRect; var generation: Int }
    /// The publisher snapshots these right before `apply` (plan 3): the bottom state and the first visible line.
    private func publishAnchor() {
        runtime.transcription.atBottom = viewport.atBottom
        runtime.transcription.anchor = viewport.anchor
    }
    /// The note file's colour index over the brand tokens that pass contrast in both modes (docs/brand/colours.md).
    private func speakerColour(_ index: Int) -> Color {
        let mode = scheme == .dark ? runtime.colours.tokens.dark : runtime.colours.tokens.light
        let palette = [mode.accent, mode.success, mode.recording, mode.muted, mode.text]
        return hexColor(palette[((index % palette.count) + palette.count) % palette.count])
    }
}
```

`AppRuntime` gains `let viewport = TranscriptViewport()`, `let saver: NoteSaver`, `let liveVisibility: LiveVisibility`, `let timings: AppTimings`; `liveVisibility` is built after `transcription` as `LiveVisibility { transcription.setLiveViewVisible($0) }`, and plan 3's `recording.captureStarted`/`captureEnded` closures are wrapped (after `TranscriptionApp.init`) to set `liveVisibility.recordingNoteID`.

- [ ] **5. The note page and the commands.** `apps/mac/App/Pages/NotePage.swift`:

```swift
import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import SwiftUI

/// The note as a document (Mac design 6, Phase 1): title, date, My notes, the transcript in an inspector (inline when
/// the window is narrow), and the capture and transcription status and actions, shown independently.
struct NotePage: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    @State private var text = ""
    @State private var hydratedID: String?
    @State private var message = ""
    @FocusState private var editing: Bool
    @Environment(\.colorScheme) private var scheme

    /// The editor's binding: its setter is the only place that records typing, so hydration never looks like it.
    private func editorText(_ id: String) -> Binding<String> {
        Binding(get: { text }, set: { new in
            text = new
            if hydratedID == id { runtime.saver.typed(id: id, text: new) }
        })
    }

    var body: some View {
        if let note = library.selected {
            GeometryReader { geometry in
                let narrow = geometry.size.width < 700
                VStack(alignment: .leading, spacing: 12) {
                    head(note)
                    capture(note)
                    transcription(note)
                    Text(S.noteMyNotes()).font(.headline)
                    TextEditor(text: editorText(note.header.id))
                        .font(.body).scrollContentBackground(.hidden)
                        .background(hexColor(scheme == .dark ? runtime.colours.tokens.dark.surface : runtime.colours.tokens.light.surface), in: RoundedRectangle(cornerRadius: 8))
                        .focused($editing)
                        .accessibilityLabel(S.noteMyNotes())
                        .overlay(alignment: .topLeading) { if text.isEmpty { Text(S.noteMyNotesPlaceholder()).foregroundStyle(.tertiary).padding(6).allowsHitTesting(false) } }
                    if runtime.saver.failed.contains(note.header.id) { Text(S.settingsErrorSave(S.noteMyNotes())).font(.caption) }
                    if !message.isEmpty { Text(message).font(.caption) }
                    if narrow && runtime.ui.showTranscript { TranscriptView(runtime: runtime, noteID: note.header.id).frame(minHeight: 200) }
                }
                .padding()
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .inspector(isPresented: Binding(get: { !narrow && runtime.ui.showTranscript }, set: { runtime.ui.showTranscript = $0 })) {
                    TranscriptView(runtime: runtime, noteID: note.header.id).inspectorColumnWidth(min: 260, ideal: 340)
                }
            }
            .toolbar {
                Button(S.noteTranscriptShow(), systemImage: "text.quote") { runtime.ui.showTranscript.toggle() }
                Button(S.notesActionExport()) { Task { message = await exportNote(note, runtime: runtime, window: NSApp.keyWindow) ?? "" } }
                    .disabled(note.header.status != .ready || isDraft(note.header))
            }
            .navigationTitle(note.header.title)
            .onChange(of: note.header.id, initial: true) { _, id in
                Task { await runtime.saver.flush() }
                hydratedID = nil
                text = runtime.saver.text(for: id, stored: note.body.myNotes) // hydration, through `text`, never the binding
                hydratedID = id
                editing = note.header.title == S.noteNew() && text.isEmpty
                message = ""
            }
            .onDisappear { Task { await runtime.saver.flush() } }
        } else if let failed = library.loadFailed {
            ContentUnavailableView(S.notesErrorGone(), systemImage: "doc.text").accessibilityValue(failed)
        } else {
            ContentUnavailableView(S.notesSelect(), systemImage: "doc.text")
        }
    }

    private func head(_ note: StoredNote) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(note.header.title).font(.title2).bold().textSelection(.enabled)
            Text(note.header.startLocal + " · " + statusText(note.header)).font(.caption).foregroundStyle(.secondary)
            if !runtime.setup.isComplete {
                Button(S.setupProgress(String(runtime.setup.done), String(runtime.setup.states.count))) { library.selection = .page(.setup) }.buttonStyle(.link)
            }
        }
    }
    /// Capture: the controls for a draft or the recording note, with each source's state and warnings.
    @ViewBuilder private func capture(_ note: StoredNote) -> some View {
        if isDraft(note.header) || runtime.recording.lastID == note.header.id && runtime.recording.state != .idle {
            CaptureControls(runtime: runtime, library: library, visible: runtime.ui.windowOnScreen)
        } else {
            ForEach(note.header.sources, id: \.kind) { source in
                ForEach(source.warnings, id: \.self) { Text(warningText($0, name: source.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem())).font(.caption) }
            }
        }
    }
    /// Transcription: pending, progress, failure with Retry or Retry download, Re-transcribe, and the language.
    @ViewBuilder private func transcription(_ note: StoredNote) -> some View {
        let transcript = runtime.transcription.transcript
        HStack(spacing: 12) {
            if transcript.noteID == note.header.id, transcript.transcriptionPending {
                Text(S.noteWaitingModel())
                if let step = runtime.setup.states.first(where: { if case .failed = $0.1 { return $0.0.hasPrefix("model-") } else { return false } }) {
                    Button(S.setupActionRetry()) { runtime.setup.retry(step.0) }
                }
            } else if note.header.status == .processing {
                ProgressLine(progress: runtime.transcription.progress)
            } else if note.header.status == .failed, let code = note.body.error?.code {
                Text(errorText(code, note.body.error?.detail ?? ""))
                if code != "audio-missing" { Button(S.notesActionRetry()) { act { try await runtime.transcription.coordinator.accept(id: note.header.id, purpose: .retry) } } }
            } else if note.header.status == .ready, !isDraft(note.header), runtime.transcription.availability[note.header.id] == true {
                Menu(S.notesActionRetranscribe()) {
                    Button(S.notesRetranscribeAuto()) { act { try await runtime.transcription.coordinator.accept(id: note.header.id, purpose: .retranscribe(.auto)) } }
                    Button(S.notesRetranscribeRu()) { act { try await runtime.transcription.coordinator.accept(id: note.header.id, purpose: .retranscribe(.ru)) } }
                }
            }
            if note.header.status == .recording || note.header.status == .failed {
                Picker(S.notesLanguage(), selection: Binding(get: { note.header.language }, set: { lang in
                    act { try await runtime.transcription.coordinator.setLanguage(id: note.header.id, to: lang) }
                })) { Text(S.notesRetranscribeAuto()).tag(MeetingLanguage.auto); Text(S.notesRetranscribeRu()).tag(MeetingLanguage.ru) }.frame(width: 220)
            }
        }
    }
    /// Every action shows its failure in words, never `try?`.
    private func act(_ work: @escaping () async throws -> Void) {
        Task { do { try await work(); message = "" } catch { message = S.errorUnexpected(error.localizedDescription) } }
    }
}

struct ProgressLine: View {
    let progress: ProgressModel
    var body: some View {
        if let value = progress.value {
            switch value.stage {
            case .transcribing(let source, _):
                Text(source == 0 ? S.notesStageMicrophone(String(value.completed), String(value.total)) : S.notesStageSystem(String(value.completed), String(value.total)))
            case .diarizing: Text(S.notesStageSpeakers())
            case .saving: Text(S.notesStageSaving())
            default: Text(S.notesStatusProcessing())
            }
        } else { Text(S.notesStatusProcessing()) }
    }
}

func errorText(_ code: String, _ detail: String) -> String {
    switch code {
    case "audio-missing": S.notesErrorAudioMissing()
    case "audio-unreadable": S.notesErrorAudioUnreadable(detail)
    case "model-missing": S.notesErrorModelMissing()
    case "decode-failed": S.notesErrorDecodeFailed(detail)
    case "diarize-failed": S.notesErrorDiarizeFailed(detail)
    default: S.notesErrorSaveFailed(detail)
    }
}
```

`apps/mac/App/AppCommands.swift`, installed in `DeliaApp` as `.commands { AppCommands(runtime: AppRuntime.shared, show: { delegate.showWindow() }) }`:

```swift
import AppKit
import SwiftUI

/// The app's commands (Mac design 6): ⌘N New note, ⌘R Record/Stop, ⌘E Export, ⌥⌘T Transcript, ⌘, Settings, About.
struct AppCommands: Commands {
    let runtime: AppRuntime
    let show: @MainActor () -> Void
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(S.noteNew()) { show(); Task { await runtime.library.newNote() } }.keyboardShortcut("n")
        }
        CommandGroup(after: .saveItem) {
            Button(runtime.recording.state == .idle ? S.recordStart() : S.recordStop()) { toggleRecording(runtime, runtime.library) }.keyboardShortcut("r")
            Button(S.notesActionExport()) {
                if let note = runtime.library.selected, note.header.status == .ready, !isDraft(note.header) {
                    Task { _ = await exportNote(note, runtime: runtime, window: NSApp.keyWindow) }
                }
            }.keyboardShortcut("e")
        }
        CommandGroup(after: .toolbar) {
            Button(S.noteTranscriptShow()) { runtime.ui.showTranscript.toggle() }.keyboardShortcut("t", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .appSettings) {
            Button(S.pageSettings()) { show(); runtime.library.selection = .page(.settings) }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .appInfo) {
            Button(S.appName()) { NSApp.orderFrontStandardAboutPanel(options: NSImage(named: "delia-horizontal-dark").map { [.applicationIcon: $0] } ?? [:]) }
        }
    }
}
```

`SetupPage` gets the wordmark above its form: `Image("delia-horizontal-dark")` or `-light` by colour scheme, from `shared/brand/wordmarks/delia-horizontal-dark.png` and `delia-horizontal-light.png` added to `project.yml` resources, `.frame(maxWidth: 240)`, `.accessibilityLabel(S.appName())`; About shows the same art.

- [ ] **6. Strings (group 4: `note.my-notes`, `note.my-notes.placeholder`, `note.jump-to-live`, `note.waiting-model`, `note.transcript.show`, `export.default-name`, `quit.unsaved.title`, `quit.unsaved.body`, `quit.retry`, `quit.anyway`), docs.** `docs/specs/note.md` What the user sees, a Mac paragraph (My notes autosaved into `myNotes` with versioned buffers, the flushes and the Quit alert, the transcript inspector and inline fallback, speaker colours, Export only for ready, non-draft notes through a sheet); `docs/specs/recording.md` R34 Mac: the inspector is live demand only while on screen for the recording note; the follow rule measures the viewport in the content's space and keeps the anchor per note; `docs/platforms/mac.md` The note page and Keyboard (the commands); `docs/architecture/configuration.md` `uiAutosaveMs`.

- [ ] **7. Checks and commit.**

```bash
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac shared/config/mac-capture-checks.json shared/strings/catalog.json shared/brand docs
git commit -m "Add My notes, the transcript inspector, export and the app commands"
```

## Task 5 [Mac]: Menu bar states and the global shortcut

**Rules restated:** template tray art `solid` at rest and `recording` while recording; the menu holds Record/Stop, Pause/Resume while recording, Open Delia, Open last note, Settings and Quit, and while recording the elapsed time, each source's state and the newest live line; the global shortcut is exclusive through `RegisterEventHotKey`, changed in Settings, saved before taken (R28): the same keys in any modifier order are a no-op, a replacement is registered first, saved while both registrations exist, then the old one is released, and a registration or save failure keeps the old key and setting; it is suspended while a new one is captured; only clicks and the user's shortcut start anything (R26). 14-day rule (FluidAudio 0.18.2 the only exception), no sudo, no desktop input.

**Files:** create `apps/mac/App/HotKey.swift`, `AppSettings.swift`, `apps/mac/AppTests/AppSettingsTests.swift`; replace `Pages/SettingsPage.swift`; update `DeliaApp.swift`, `project.yml` (tray recording PNGs), the catalog (group 5), `docs/platforms/mac.md`, `docs/architecture/storage.md`, `docs/brand/identity.md`.

**Interfaces — Consumes:** `toggleRecording`, `RecordingFeed`, `ShortcutsConfig`. **Produces:** `Shortcut` (`sameKeys(as:)`), `HotKey`, `HotKey.Registry` (`use(_:persist:)`), `HotKeyError`, `ShortcutRecorder`, `MacSettings`, `AppSettings`, `AppRuntime.appSettings`, `shortcuts`, `hotKeys`.

- [ ] **1. Failing tests** (`apps/mac/AppTests/AppSettingsTests.swift`, self-contained; ran green in the scratch host: the exclusive registration, the modifier-order no-op, the rollback on a taken combination and on a failed save):

```swift
import AppKit
import DeliaStore
import Foundation
import Testing

// spec: recording R28
@MainActor @Test func settingsAreSavedBeforeTakenAndABadFileIsQuarantined() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let fresh = AppSettings(dir: dir)
    #expect(fresh.value == MacSettings())
    let shortcut = Shortcut(keyCode: 15, modifiers: ["command", "shift"], key: "R")
    try fresh.update { $0.recordShortcut = shortcut }
    #expect(AppSettings(dir: dir).value.recordShortcut == shortcut)
    #expect(shortcut.display == "⇧⌘R" && shortcut.carbonModifiers == 768 && shortcut.isGlobal)
    #expect(!Shortcut(keyCode: 15, modifiers: ["shift"], key: "R").isGlobal)
    #expect(shortcut.sameKeys(as: Shortcut(keyCode: 15, modifiers: ["shift", "command"], key: "r")))
    try Data("{".utf8).write(to: dir.root.appending(path: "settings.json"))
    let recovered = AppSettings(dir: dir)
    #expect(recovered.value == MacSettings())
    #expect(FileManager.default.fileExists(atPath: dir.root.appending(path: "settings.json.bad").path))
}

// Mac design 12: a hot key is exclusive, an unchanged setting is a no-op, replacement is rollback-safe
@MainActor @Test func hotKeyReplacementRegistersBeforeReleasingAndKeepsTheOldOneOnFailure() throws {
    _ = NSApplication.shared
    let registry = HotKey.Registry { }
    let a = Shortcut(keyCode: 15, modifiers: ["command", "shift", "option", "control"], key: "R")
    #expect(registry.use(a) == nil && registry.current?.shortcut == a)
    #expect(registry.use(Shortcut(keyCode: 15, modifiers: ["control", "option", "shift", "command"], key: "r")) == nil && registry.current?.shortcut == a)
    let holder = try HotKey(Shortcut(keyCode: 14, modifiers: ["command", "shift", "option", "control"], key: "E")) { }
    let error = registry.use(holder.shortcut)
    #expect(error != nil && registry.current?.shortcut == a && registry.failure == error)
    let b = Shortcut(keyCode: 11, modifiers: ["command", "shift", "option", "control"], key: "B")
    #expect(registry.use(b, persist: { throw POSIXError(.EIO) }) == .persist && registry.current?.shortcut == a)
    #expect(registry.use(b) == nil && registry.current?.shortcut == b)
    _ = holder
}
```

The host gains it, `AppSettings.swift` and `HotKey.swift`; `HostRuntime.swift` gains `appSettings`, `shortcuts` and `hotKeys`. Expected red: `cannot find 'AppSettings' in scope`.

- [ ] **2. The settings file and the hot key.** `apps/mac/App/AppSettings.swift`:

```swift
// The Mac app's own settings file, `settings.json` in the data folder (recording R28 for its save-before-take rule).

import DeliaStore
import Foundation
import Observation

struct MacSettings: Codable, Equatable, Sendable {
    var version = 1
    var recordShortcut: Shortcut?
    var launchAtLoginRegistered = false
}

@MainActor @Observable final class AppSettings {
    private(set) var value: MacSettings
    private let file: URL
    private let writable: Bool

    /// A missing file is the defaults. An invalid one is renamed `.bad` and the defaults apply. One that cannot be
    /// read leaves the file alone, applies the defaults and refuses saves for this launch (R28).
    init(dir: DataDir) {
        file = dir.root.appending(path: "settings.json")
        var loaded = MacSettings(), writable = true
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let data = try Data(contentsOf: file)
                do {
                    let parsed = try JSONDecoder().decode(MacSettings.self, from: data)
                    guard parsed.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
                    loaded = parsed
                } catch {
                    appLog.error("settings-invalid")
                    _ = rename(file.path, file.path + ".bad")
                }
            } catch {
                appLog.error("settings-unreadable \((error as NSError).code, privacy: .public)")
                writable = false
            }
        }
        value = loaded; self.writable = writable
    }
    /// Saved before it is taken; a failed save leaves the setting as it was.
    func update(_ change: (inout MacSettings) -> Void) throws {
        var next = value; change(&next)
        guard next != value else { return }
        guard writable else { throw CocoaError(.fileWriteNoPermission) }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try writeAtomic(try encoder.encode(next) + Data("\n".utf8), to: file)
        value = next
    }
}
```

`apps/mac/App/HotKey.swift`:

```swift
// The global Record/Stop shortcut (Mac design 12): RegisterEventHotKey needs no permission. Settings can change it.

import AppKit
import Carbon.HIToolbox
import SwiftUI

struct Shortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    /// Any of `command`, `shift`, `option`, `control`.
    var modifiers: [String]
    /// What the key prints, for display only; the key code is what is registered.
    var key: String

    var carbonModifiers: UInt32 {
        var value: UInt32 = 0
        if modifiers.contains("command") { value |= UInt32(cmdKey) }
        if modifiers.contains("shift") { value |= UInt32(shiftKey) }
        if modifiers.contains("option") { value |= UInt32(optionKey) }
        if modifiers.contains("control") { value |= UInt32(controlKey) }
        return value
    }
    var display: String {
        (modifiers.contains("control") ? "⌃" : "") + (modifiers.contains("option") ? "⌥" : "")
            + (modifiers.contains("shift") ? "⇧" : "") + (modifiers.contains("command") ? "⌘" : "") + key
    }
    /// The same combination whatever the modifier order or the displayed key.
    func sameKeys(as other: Shortcut) -> Bool { keyCode == other.keyCode && Set(modifiers) == Set(other.modifiers) }
    /// A global shortcut needs ⌘, ⌥ or ⌃, or it would steal ordinary typing.
    var isGlobal: Bool { !Set(modifiers).isDisjoint(with: ["command", "option", "control"]) }

    @MainActor static func from(_ event: NSEvent) -> Shortcut? {
        var names: [String] = []
        if event.modifierFlags.contains(.control) { names.append("control") }
        if event.modifierFlags.contains(.option) { names.append("option") }
        if event.modifierFlags.contains(.shift) { names.append("shift") }
        if event.modifierFlags.contains(.command) { names.append("command") }
        guard let key = event.charactersIgnoringModifiers, key.count == 1, let scalar = key.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar) else { return nil }
        return Shortcut(keyCode: UInt32(event.keyCode), modifiers: names, key: key.uppercased())
    }
}

/// `shared/config/shortcuts.json`.
struct ShortcutsConfig: Decodable, Sendable {
    struct Mac: Decodable, Sendable { let recordStop: Shortcut }
    let mac: Mac
}

enum HotKeyError: Error, Equatable { case handler(OSStatus), taken(OSStatus), persist }

/// One registered global hot key, exclusive (`kEventHotKeyExclusive`): a combination another program holds fails
/// with `.taken`. It unregisters when released. `Registry` makes a replacement rollback-safe: the new key is
/// registered before the old one is released, and a failure keeps the old one.
@MainActor final class HotKey {
    private static let signature: OSType = 0x444c4941 // "DLIA"
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var installed: OSStatus?
    private static var nextID: UInt32 = 1
    /// While Settings records a new combination, the registered ones do nothing.
    static var suspended = false
    private let id: UInt32
    private var reference: EventHotKeyRef?
    let shortcut: Shortcut

    init(_ shortcut: Shortcut, handler: @escaping () -> Void) throws {
        self.shortcut = shortcut
        id = Self.nextID; Self.nextID += 1
        let status = Self.installOnce()
        guard status == noErr else { throw HotKeyError.handler(status) }
        var reference: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let registered = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, hotKeyID, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference)
        guard registered == noErr, let reference else { throw HotKeyError.taken(registered) }
        self.reference = reference
        Self.handlers[id] = handler
    }
    isolated deinit {
        if let reference { UnregisterEventHotKey(reference) }
        Self.handlers[id] = nil
    }
    /// One Carbon handler for the process; the pressed key's signature and id pick the closure. Carbon calls it on
    /// the main thread.
    private static func installOnce() -> OSStatus {
        if let installed { return installed }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var pressed = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                         MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard read == noErr, pressed.signature == HotKey.signature else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                guard !HotKey.suspended, let handler = HotKey.handlers[pressed.id] else { return OSStatus(eventNotHandledErr) }
                handler(); return noErr
            }
        }, 1, &spec, nil, nil)
        installed = status
        return status
    }

    /// The app's one Record/Stop hot key and its replacement rule.
    @MainActor final class Registry {
        private(set) var current: HotKey?
        private(set) var failure: HotKeyError?
        private let handler: () -> Void
        init(handler: @escaping () -> Void) { self.handler = handler }
        /// An unchanged combination is a no-op. Otherwise the new key is registered first, then `persist` runs while
        /// both registrations exist; only then is the old one released. A registration or persistence failure
        /// discards the candidate and keeps the old key and setting; the error is kept for Settings.
        func use(_ shortcut: Shortcut, persist: () throws -> Void = {}) -> HotKeyError? {
            if let current, current.shortcut.sameKeys(as: shortcut) { failure = nil; return nil }
            let next: HotKey
            do { next = try HotKey(shortcut, handler: handler) }
            catch let error as HotKeyError { failure = error; return error }
            catch { failure = .handler(-1); return failure }
            do { try persist() } catch { failure = .persist; return failure }
            current = next; failure = nil; return nil
        }
    }
}

/// A field that records the keys pressed while it has focus (Mac design 12, Settings).
struct ShortcutRecorder: NSViewRepresentable {
    let shortcut: Shortcut
    let changed: (Shortcut) -> Void

    func makeNSView(context: Context) -> RecorderView { let v = RecorderView(); v.changed = changed; v.text = shortcut.display; return v }
    func updateNSView(_ view: RecorderView, context: Context) { view.changed = changed; view.text = shortcut.display }

    final class RecorderView: NSView {
        var changed: (Shortcut) -> Void = { _ in }
        var text = "" { didSet { label.stringValue = text } }
        private let label = NSTextField(labelWithString: "")
        override init(frame: CGRect) {
            super.init(frame: frame)
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: centerXAnchor), label.centerYAnchor.constraint(equalTo: centerYAnchor),
                                         widthAnchor.constraint(greaterThanOrEqualToConstant: 96), heightAnchor.constraint(equalToConstant: 24)])
            wantsLayer = true; layer?.cornerRadius = 6; layer?.borderWidth = 1
            setAccessibilityRole(.textField)
            setAccessibilityLabel(S.settingsShortcut())
            setAccessibilityHelp(S.settingsShortcutHint())
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
        // While the field has focus the registered shortcuts are suspended, so pressing the current one records it.
        override func becomeFirstResponder() -> Bool { HotKey.suspended = true; layer?.borderColor = NSColor.controlAccentColor.cgColor; return super.becomeFirstResponder() }
        override func resignFirstResponder() -> Bool { HotKey.suspended = false; layer?.borderColor = NSColor.separatorColor.cgColor; return super.resignFirstResponder() }
        override func keyDown(with event: NSEvent) {
            guard let shortcut = Shortcut.from(event), shortcut.isGlobal else { NSSound.beep(); return }
            changed(shortcut)
            window?.makeFirstResponder(nil)
        }
    }
}
```

- [ ] **3. The menu bar and the hot key.** In `DeliaApp.swift`:

```diff
             Button(S.trayOpen()) { delegate.showWindow() }
+            Button(S.trayOpenLastNote()) { delegate.openNote(AppRuntime.shared.recording.lastID ?? AppRuntime.shared.library.rows.first?.id) }
+            Button(S.pageSettings()) { delegate.showWindow(); AppRuntime.shared.library.selection = .page(.settings) }
             Button(S.trayQuit()) { NSApp.terminate(nil) }
-        } label: { Image(nsImage: trayIcon) }
+        } label: { Image(nsImage: AppRuntime.shared.recording.state == .idle ? trayIcon : trayRecordingIcon) }
```

`trayRecordingIcon` loads `delia-tray-recording-18` (both PNGs join `project.yml`), sized 18 points and `isTemplate = true`, next to `trayIcon`. `AppDelegate.openNote(_ id: String?)` shows the window and `Task { await AppRuntime.shared.library.select(id) }` (a missing note ends in the page's error state). `AppRuntime` gains `let appSettings: AppSettings` (built from `dir` before `recording`), `let shortcuts: ShortcutsConfig` (`bundled("shortcuts")`, `StartupFailure.checkConfiguration` when missing) and `let hotKeys: HotKey.Registry`, built last in `make()` as `HotKey.Registry { toggleRecording(AppRuntime.shared, AppRuntime.shared.library) }`; `applicationDidFinishLaunching` calls `runtime.installHotKey()` except on the synthetic runtime:

```swift
    /// The saved shortcut, else the shared default. A taken combination keeps nothing; Settings shows the failure.
    func installHotKey() {
        if let error = hotKeys.use(appSettings.value.recordShortcut ?? shortcuts.mac.recordStop) {
            if case .taken = error { appLog.error("hot-key-taken") } else { appLog.error("hot-key-failed") }
        }
    }
```

- [ ] **4. Settings.** `apps/mac/App/Pages/SettingsPage.swift` (Task 8 adds launch at login):

```swift
import SwiftUI

/// Settings: the Record shortcut and the Setup section (setup R14); launch at login joins it in Task 8.
struct SettingsPage: View {
    let runtime: AppRuntime
    @State private var message = ""
    var body: some View {
        Form {
            Section(S.settingsShortcut()) {
                ShortcutRecorder(shortcut: runtime.hotKeys.current?.shortcut ?? runtime.appSettings.value.recordShortcut ?? runtime.shortcuts.mac.recordStop) { shortcut in
                    // Registered first, saved while both registrations exist, then the old one is released (R28).
                    switch runtime.hotKeys.use(shortcut, persist: { try runtime.appSettings.update { $0.recordShortcut = shortcut } }) {
                    case nil: message = ""
                    case .persist?: message = S.settingsErrorSave(S.settingsShortcut())
                    case .taken?, .handler?: message = S.settingsShortcutTaken()
                    }
                }
                Text(S.settingsShortcutHint()).font(.caption).foregroundStyle(.secondary)
                if !message.isEmpty { Text(message).font(.caption) }
            }
            Section(S.pageSetup()) { StepList(setup: runtime.setup) }
        }
        .formStyle(.grouped)
        .navigationTitle(S.pageSettings())
    }
}
```

- [ ] **5. Strings (group 5: `tray.open-last-note`, `settings.shortcut`, `settings.shortcut.hint`, `settings.shortcut.taken`), docs.** `docs/platforms/mac.md`: The menu-bar icon (the two template variants, the menu's items, the elapsed time and newest line while the menu is open), Keyboard (the global shortcut's default, exclusivity, the Settings recorder, the "taken" message and the suspension while recording a new one). `docs/architecture/storage.md`: `settings.json` (`version`, `recordShortcut`, `launchAtLoginRegistered`; `.bad` quarantine; unreadable means no saves this launch). `docs/brand/identity.md`: the Mac's two tray variants.

- [ ] **6. Checks and commit.**

```bash
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac shared/strings/catalog.json docs
git commit -m "Add the Mac menu bar states and the Record shortcut"
```

## Task 6 [Mac]: The mascot

**Rules restated:** a small reader of `delia-base.svg` (M L H V C S Q Z, the eye circles, the gradient stops); the wave replaces the body's bottom segment and is never a line inside the body; drawn in a `Canvas` under a `TimelineView` that runs only while visible and moving; the wave at most `waveFps`; one blink at a time, only while visible; Reduce Motion stops every animation and draws static geometry (no wave, no spin); the timeline stops when the ready check has landed; colours from the brand tokens. 14-day rule, no sudo, no desktop input.

**Files:** create `apps/mac/App/Mascot/MascotArt.swift`, `apps/mac/App/Mascot/MascotView.swift`, `apps/mac/AppTests/MascotArtTests.swift`; update `apps/mac/project.yml` (resources `shared/brand/mascot/delia-base.svg`, `delia-recording.svg`, `delia-ready.svg`, `shared/brand/tokens/delia-colours.json`), `docs/brand/identity.md`, `docs/brand/motion.md`.

**Interfaces — Consumes:** `PresenceConfig`, `BrandColours`, `hexColor`. **Produces:** `MascotArt`, `PathCommand`, `bodyWithWave(_:wave:level:)`, `MascotArtSet.load(_:)`, `MascotView`, `MascotState`.

- [ ] **1. Failing reader tests** (`apps/mac/AppTests/MascotArtTests.swift`; add it and `Mascot/MascotArt.swift` to the host inventory, and make the host copy the three SVGs by adding `'shared/brand/mascot/delia-base.svg'`, `'…/delia-recording.svg'`, `'…/delia-ready.svg'` to the files the script copies under `shared/`):

```swift
import CoreGraphics
import Foundation
import Testing

private let brand = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/brand/mascot")
private func art(_ name: String) throws -> MascotArt { try MascotArt.parse(try String(contentsOf: brand.appending(path: name + ".svg"), encoding: .utf8)) }

// docs/brand/identity.md, The mascot
@Test func baseArtHasOneBodyTwoEyesTwoStopsAndTheWaveGuide() throws {
    let base = try art("delia-base")
    #expect(base.viewBox == CGRect(x: 0, y: 0, width: 128, height: 128))
    #expect(base.path(id: "body")?.commands.count == 7 && base.path(id: "bottom-wave")?.commands.count == 4)
    #expect(base.circles.map(\.center) == [CGPoint(x: 48, y: 72), CGPoint(x: 80, y: 72)] && base.circles.allSatisfy { $0.radius == 4.5 })
    #expect(base.stops == [SVGStop(offset: 0, color: "#FF8575"), SVGStop(offset: 1, color: "#FFC49B")])
    #expect(try art("delia-recording").groupTransform == SVGTransform(translate: CGPoint(x: 4, y: 10), scale: 0.9375))
    #expect(try art("delia-ready").path(cls: "check")?.commands.count == 3)
}

// docs/brand/identity.md, Listening: the wave replaces the bottom segment and the shape stays closed
@Test func waveReplacesTheBottomSegmentScaledByLevelAndKeepsTheShapeClosed() throws {
    let base = try art("delia-base")
    let body = base.path(id: "body")!.commands, wave = base.path(id: "bottom-wave")!.commands
    #expect(bodyWithWave(body, wave: wave, level: 0) == body)
    let half = bodyWithWave(body, wave: wave, level: 0.5)
    #expect(half.count == 9 && half.last == .close)
    guard case .cubic(_, _, let first) = half[4], case .cubic(_, _, let middle) = half[5], case .cubic(_, _, let end) = half[6] else { Issue.record("wave order"); return }
    #expect(first == CGPoint(x: 78.23, y: 113) && middle == CGPoint(x: 49.77, y: 107) && end == CGPoint(x: 21.32, y: 110))
    #expect(throws: SVGError.self) { try MascotArt.parse("<svg viewBox=\"0 0 1 1\"><path d=\"m1 1\"/></svg>") }
    #expect(throws: SVGError.self) { try MascotArt.parse("<svg viewBox=\"0 0 1 1\"><path d=\"M1 1 A 1 1 0 0 0 2 2\"/></svg>") }
}
```

Expected red: `cannot find 'MascotArt' in scope`.

- [ ] **2. The reader and the view** (compiled and run in scratch: the three brand files parse to exactly these counts; the island rendered her with the light and the check).

`apps/mac/App/Mascot/MascotArt.swift`:

```swift
// A small reader of the mascot SVGs (docs/brand/identity.md, Mac design 6): absolute path data (M L H V C S Q Z),
// circles and gradient stops. It reads only what the brand files use; anything else is a parse error, never a guess.

import CoreGraphics
import Foundation

enum PathCommand: Equatable, Sendable {
    case move(CGPoint)
    case line(CGPoint)
    case quad(control: CGPoint, to: CGPoint)
    case cubic(control1: CGPoint, control2: CGPoint, to: CGPoint)
    case close
}
struct SVGCircle: Equatable, Sendable { var center: CGPoint; var radius: CGFloat; var fill: String?; var opacity: Double }
struct SVGStop: Equatable, Sendable { var offset: Double; var color: String }
struct SVGPath: Equatable, Sendable { var id: String?; var cls: String?; var commands: [PathCommand]; var fill: String?; var stroke: String?; var strokeWidth: CGFloat? }
struct SVGTransform: Equatable, Sendable { var translate = CGPoint.zero; var scale: CGFloat = 1 }
enum SVGError: Error, Equatable { case syntax(String) }

struct MascotArt: Equatable, Sendable {
    var viewBox: CGRect
    var paths: [SVGPath]
    var circles: [SVGCircle]
    var stops: [SVGStop]
    /// The transform of the first `<g transform=…>`, identity when there is none.
    var groupTransform = SVGTransform()

    func path(id: String) -> SVGPath? { paths.first { $0.id == id } }
    func path(cls: String) -> SVGPath? { paths.first { $0.cls == cls } }

    static func parse(_ svg: String) throws -> MascotArt {
        var art = MascotArt(viewBox: .zero, paths: [], circles: [], stops: [])
        var sawTransform = false
        for chunk in svg.split(separator: "<") {
            let tag = chunk.prefix { !$0.isWhitespace && $0 != ">" && $0 != "/" }
            let attributes = try Self.attributes(String(chunk.dropFirst(tag.count)))
            switch tag {
            case "svg":
                let parts = try Self.numbers(attributes["viewBox"] ?? "")
                guard parts.count == 4 else { throw SVGError.syntax("viewBox") }
                art.viewBox = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
            case "path":
                if attributes["display"] == "none" && attributes["id"] != "bottom-wave" { continue }
                art.paths.append(SVGPath(id: attributes["id"], cls: attributes["class"], commands: try Self.commands(attributes["d"] ?? ""),
                    fill: attributes["fill"], stroke: attributes["stroke"], strokeWidth: try attributes["stroke-width"].map { try Self.number($0) }))
            case "circle":
                art.circles.append(SVGCircle(center: CGPoint(x: try Self.number(attributes["cx"] ?? ""), y: try Self.number(attributes["cy"] ?? "")),
                    radius: try Self.number(attributes["r"] ?? ""), fill: attributes["fill"],
                    opacity: try attributes["opacity"].map { try Self.number($0) } ?? 1))
            case "stop":
                art.stops.append(SVGStop(offset: try attributes["offset"].map { try Self.number($0) } ?? 0, color: attributes["stop-color"] ?? ""))
            case "g":
                if let transform = attributes["transform"], !sawTransform {
                    art.groupTransform = try Self.transform(transform); sawTransform = true
                }
            default: break
            }
        }
        guard !art.paths.isEmpty, art.viewBox.width > 0 else { throw SVGError.syntax("empty") }
        return art
    }

    /// `name="value"` pairs of one tag; single quotes are not used by the brand files.
    static func attributes(_ text: String) throws -> [String: String] {
        var result: [String: String] = [:]
        var rest = Substring(text)
        while let equals = rest.firstIndex(of: "=") {
            let name = rest[..<equals].split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
            rest = rest[rest.index(after: equals)...]
            guard rest.first == "\"", let close = rest.dropFirst().firstIndex(of: "\"") else { throw SVGError.syntax("attribute " + name) }
            result[name] = String(rest[rest.index(after: rest.startIndex)..<close])
            rest = rest[rest.index(after: close)...]
            if rest.hasPrefix(">") || rest.hasPrefix("/>") { break }
        }
        return result
    }
    static func number(_ text: String) throws -> CGFloat {
        guard let value = Double(text.trimmingCharacters(in: .whitespaces)) else { throw SVGError.syntax("number " + text) }
        return CGFloat(value)
    }
    static func numbers(_ text: String) throws -> [CGFloat] {
        try text.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" }).map { try number(String($0)) }
    }
    static func transform(_ text: String) throws -> SVGTransform {
        var result = SVGTransform()
        for part in text.split(separator: ")") {
            let pieces = part.split(separator: "(")
            guard pieces.count == 2 else { continue }
            let values = try numbers(String(pieces[1]))
            switch pieces[0].trimmingCharacters(in: .whitespaces) {
            case "translate": guard values.count == 2 else { throw SVGError.syntax("translate") }; result.translate = CGPoint(x: values[0], y: values[1])
            case "scale": guard values.count == 1 else { throw SVGError.syntax("scale") }; result.scale = values[0]
            default: throw SVGError.syntax("transform")
            }
        }
        return result
    }
    /// Absolute commands only (the brand files use no relative ones); H, V and S are expanded here.
    static func commands(_ d: String) throws -> [PathCommand] {
        var out: [PathCommand] = []
        var current = CGPoint.zero, lastControl: CGPoint?
        var buffer = "", command: Character?
        func flush() throws {
            guard let c = command else { return }
            let v = try numbers(buffer)
            func point(_ i: Int) -> CGPoint { CGPoint(x: v[i], y: v[i + 1]) }
            switch c {
            case "M": guard v.count == 2 else { throw SVGError.syntax("M") }; current = point(0); out.append(.move(current)); lastControl = nil
            case "L": guard v.count == 2 else { throw SVGError.syntax("L") }; current = point(0); out.append(.line(current)); lastControl = nil
            case "H": guard v.count == 1 else { throw SVGError.syntax("H") }; current.x = v[0]; out.append(.line(current)); lastControl = nil
            case "V": guard v.count == 1 else { throw SVGError.syntax("V") }; current.y = v[0]; out.append(.line(current)); lastControl = nil
            case "Q": guard v.count == 4 else { throw SVGError.syntax("Q") }; out.append(.quad(control: point(0), to: point(2))); current = point(2); lastControl = nil
            case "C":
                guard v.count == 6 else { throw SVGError.syntax("C") }
                out.append(.cubic(control1: point(0), control2: point(2), to: point(4))); lastControl = point(2); current = point(4)
            case "S":
                guard v.count == 4 else { throw SVGError.syntax("S") }
                let reflected = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                out.append(.cubic(control1: reflected, control2: point(0), to: point(2))); lastControl = point(0); current = point(2)
            case "Z": guard v.isEmpty else { throw SVGError.syntax("Z") }; out.append(.close); lastControl = nil
            default: throw SVGError.syntax("command " + String(c))
            }
            buffer = ""
        }
        for ch in d {
            if "MLHVCSQZ".contains(ch) { try flush(); command = ch } else { buffer.append(ch) }
        }
        try flush()
        guard out.first.map({ if case .move = $0 { true } else { false } }) == true else { throw SVGError.syntax("start") }
        return out
    }
}

/// A closed body whose straight bottom segment is the wave at `level` 0…1 (identity.md, Listening): the wave's control
/// points move away from the baseline by `level` times their drawn offset. The silhouette stays one closed shape.
func bodyWithWave(_ body: [PathCommand], wave: [PathCommand], level: CGFloat) -> [PathCommand] {
    // The bottom segment is the longest horizontal line; the wave path runs the other way, so it is reversed.
    var longest: (index: Int, length: CGFloat, from: CGPoint, y: CGFloat)?
    var current = CGPoint.zero
    for (i, c) in body.enumerated() {
        switch c {
        case .move(let p): current = p
        case .line(let p):
            if p.y == current.y, abs(p.x - current.x) > (longest?.length ?? 0) { longest = (i, abs(p.x - current.x), current, p.y) }
            current = p
        case .quad(_, let to): current = to
        case .cubic(_, _, let to): current = to
        case .close: break
        }
    }
    guard let segment = longest, level > 0 else { return body }
    var segments: [(c1: CGPoint, c2: CGPoint, to: CGPoint)] = [], points: [CGPoint] = []
    for c in wave {
        switch c {
        case .move(let p): points = [p]
        case .cubic(let c1, let c2, let to): segments.append((c1, c2, to)); points.append(to)
        default: break
        }
    }
    guard segments.count + 1 == points.count, !segments.isEmpty else { return body }
    func lift(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: segment.y + (p.y - segment.y) * level) }
    var replacement: [PathCommand] = []
    for i in segments.indices.reversed() {
        replacement.append(.cubic(control1: lift(segments[i].c2), control2: lift(segments[i].c1), to: lift(points[i])))
    }
    var out = body
    out.replaceSubrange(segment.index...segment.index, with: replacement)
    return out
}

extension CGMutablePath {
    func add(_ commands: [PathCommand], transform t: CGAffineTransform) {
        for c in commands {
            switch c {
            case .move(let p): move(to: p, transform: t)
            case .line(let p): addLine(to: p, transform: t)
            case .quad(let control, let to): addQuadCurve(to: to, control: control, transform: t)
            case .cubic(let c1, let c2, let to): addCurve(to: to, control1: c1, control2: c2, transform: t)
            case .close: closeSubpath()
            }
        }
    }
}
```

`apps/mac/App/Mascot/MascotView.swift`:

```swift
// The mascot in a Canvas under a TimelineView that runs only while she is moving and visible (Mac design 6).

import SwiftUI

enum MascotState: Equatable {
    case idle
    case listening(level: Float)
    case paused
    /// `since` is the moment the spin started; the check appears at `readyCheckMs`.
    case ready(since: Date)
}

/// The three brand files the mascot needs, read once at launch.
struct MascotArtSet: Sendable {
    let base: MascotArt
    let recording: MascotArt
    let ready: MascotArt
    static func load(_ bundle: Bundle) throws -> MascotArtSet {
        func read(_ name: String) throws -> MascotArt {
            guard let url = bundle.url(forResource: name, withExtension: "svg") else { throw CocoaError(.fileNoSuchFile) }
            return try MascotArt.parse(String(contentsOf: url, encoding: .utf8))
        }
        return MascotArtSet(base: try read("delia-base"), recording: try read("delia-recording"), ready: try read("delia-ready"))
    }
}

struct MascotView: View {
    let art: MascotArtSet
    let colours: BrandColours
    let presence: PresenceConfig
    let state: MascotState
    /// False while the panel is occluded; then nothing is scheduled.
    let visible: Bool
    let label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blinkUntil: Date?
    @State private var blinkTask: Task<Void, Never>?

    @State private var readyDone = false
    /// The schedule runs only for the spin and a blink: the listening wave redraws when its sampled level changes
    /// (the Canvas depends on `state`), never on a clock. False always under Reduce Motion.
    private var moving: Bool {
        if reduceMotion { return false }
        switch state {
        case .listening: return false
        case .ready: return !readyDone
        case .idle, .paused: return blinkUntil != nil
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / Double(presence.waveFps), paused: !(visible && moving && !reduceMotion))) { context in
            Canvas { gc, size in draw(&gc, size: size, now: context.date) }
        }
        .onChange(of: state) { readyDone = false; scheduleReadyEnd() }
        .onChange(of: visible) { scheduleReadyEnd() }
        .onAppear { scheduleReadyEnd() }
        .accessibilityLabel(label)
        .accessibilityHidden(false)
        .onChange(of: visible, initial: true) { scheduleBlink() }
        .onChange(of: reduceMotion) { scheduleBlink() }
        .onDisappear { blinkTask?.cancel(); blinkTask = nil; readyTask?.cancel(); readyTask = nil }
    }

    @State private var readyTask: Task<Void, Never>?
    /// The ready animation ends at `readyCheckMs`; then the timeline stops and the still check stays.
    private func scheduleReadyEnd() {
        readyTask?.cancel(); readyTask = nil
        guard case .ready(let since) = state else { return }
        guard visible, !reduceMotion else { readyDone = true; return } // nothing to animate: the still check at once
        let wait = max(0, Int(Double(presence.readyCheckMs) - Date().timeIntervalSince(since) * 1000))
        readyTask = Task { @MainActor in
            guard (try? await Task.sleep(for: .milliseconds(wait))) != nil else { return }
            readyDone = true
        }
    }
    /// One scheduled blink at a time, only while visible and motion is allowed.
    private func scheduleBlink() {
        blinkTask?.cancel(); blinkTask = nil
        guard visible, !reduceMotion else { blinkUntil = nil; return }
        blinkTask = Task { @MainActor in
            let wait = Int.random(in: presence.blinkMinMs...presence.blinkMaxMs)
            guard (try? await Task.sleep(for: .milliseconds(wait))) != nil else { return }
            blinkUntil = Date().addingTimeInterval(0.12)
            guard (try? await Task.sleep(for: .milliseconds(120))) != nil else { return }
            blinkUntil = nil
            scheduleBlink()
        }
    }

    private func draw(_ gc: inout GraphicsContext, size: CGSize, now: Date) {
        let box = art.base.viewBox
        let scale = min(size.width / box.width, size.height / box.height)
        var t = CGAffineTransform(translationX: (size.width - box.width * scale) / 2, y: (size.height - box.height * scale) / 2).scaledBy(x: scale, y: scale)
        var bodyCommands = art.base.path(id: "body")?.commands ?? []
        var light: [SVGCircle] = []
        var check: SVGPath?
        var spinProgress: Double = 0
        switch state {
        case .listening(let level):
            if !reduceMotion { bodyCommands = bodyWithWave(bodyCommands, wave: art.base.path(id: "bottom-wave")?.commands ?? [], level: CGFloat(min(1, max(0, level)))) }
            fallthrough
        case .paused:
            let g = art.recording.groupTransform
            t = t.translatedBy(x: g.translate.x, y: g.translate.y).scaledBy(x: g.scale, y: g.scale)
            light = art.recording.circles.filter { $0.fill != nil && $0.fill != art.base.circles.first?.fill }
        case .ready(let since):
            let elapsed = now.timeIntervalSince(since) * 1000
            spinProgress = reduceMotion ? 1 : min(1, elapsed / Double(presence.readySpinMs))
            if reduceMotion || elapsed >= Double(presence.readyCheckMs) { check = art.ready.path(cls: "check") }
        case .idle: break
        }
        // The spin turns the body about its own centre, once (docs/brand/motion.md).
        if spinProgress > 0 && spinProgress < 1 {
            let centre = CGPoint(x: box.midX, y: box.midY)
            t = t.translatedBy(x: centre.x, y: centre.y).rotated(by: spinProgress * 2 * .pi).translatedBy(x: -centre.x, y: -centre.y)
        }
        let body = CGMutablePath(); body.add(bodyCommands, transform: t)
        let stops = art.base.stops.map { Gradient.Stop(color: hexColor($0.color), location: $0.offset) }
        let bounds = body.boundingBox
        gc.fill(Path(body), with: .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: bounds.minX, y: bounds.minY), endPoint: CGPoint(x: bounds.maxX, y: bounds.maxY)))
        let eyes = hexColor(colours.tokens.brand.eyes)
        for eye in art.base.circles {
            let c = eye.center.applying(t), r = eye.radius * scale * (spinProgress > 0 && spinProgress < 1 ? 1 : 1)
            if blinkUntil.map({ now < $0 }) == true {
                var line = Path(); line.move(to: CGPoint(x: c.x - r, y: c.y)); line.addLine(to: CGPoint(x: c.x + r, y: c.y))
                gc.stroke(line, with: .color(eyes), lineWidth: max(1, r / 2))
            } else {
                gc.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(eyes))
            }
        }
        // The recording light is drawn in the untransformed brand space, as its file places it (identity.md).
        let plain = CGAffineTransform(translationX: (size.width - box.width * scale) / 2, y: (size.height - box.height * scale) / 2).scaledBy(x: scale, y: scale)
        for dot in light {
            let c = dot.center.applying(plain), r = dot.radius * scale
            let colour: Color = state == .paused ? hexColor(colours.tokens.dark.muted) : hexColor(dot.fill ?? colours.tokens.dark.recording)
            gc.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(colour.opacity(dot.opacity)))
        }
        if let check {
            let path = CGMutablePath(); path.add(check.commands, transform: plain)
            gc.stroke(Path(path), with: .color(hexColor(check.stroke ?? colours.tokens.dark.success)), style: StrokeStyle(lineWidth: (check.strokeWidth ?? 4) * scale, lineCap: .round, lineJoin: .round))
        }
    }
}
```

`AppRuntime` loads `MascotArtSet.load(Bundle.main)` and `bundled("delia-colours")` once in `make()` (both are `StartupFailure.checkConfiguration` when missing) and keeps them as `art` and `colours`.

- [ ] **3. Docs.** `docs/brand/identity.md`: the Mac reads `delia-base.svg`, `delia-recording.svg` and `delia-ready.svg` at launch (the reader's exact scope: absolute M L H V C S Q Z, circles, stops, one group transform). Nothing draws her yet; what the app draws is documented in Task 7, where the island shows her.

- [ ] **4. Checks and commit.**

```bash
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac docs
git commit -m "Draw the mascot from the brand SVGs"
```

## Task 7 [Mac]: The notch island

**Rules restated:** a borderless, non-activating `NSPanel` that never becomes key, level `.statusBar`, `hidesOnDeactivate = false`, the five collection behaviours; one screen by display id, the one under the pointer, else the built-in, else the menu-bar display, placed again on `didChangeScreenParametersNotification`; shaped for a notch and for none; hidden at rest with its view tree removed; recording shows the mascot with her light, the time and the wave; hover opens the glass card with the newest live line, each source's state, level and warnings, Stop, Pause/Resume and Open; notes-ready spins, checks and hides, a click opens the note; precedence recording, then notes-ready, then hidden, each pending hide an owned, cancelled task tied to its note; a new recording chooses its display again; the pill's height does not depend on the menu bar's inset; notes-ready is a real button; levels every `levelIntervalMs` only while visible; only clicks act. 14-day rule, no sudo, no desktop input.

**Files:** create `apps/mac/App/Island/IslandPanel.swift`, `IslandController.swift`, `IslandView.swift`, `apps/mac/AppTests/IslandTests.swift`; update `apps/mac/App/DeliaApp.swift`, the catalog (group 7), `docs/platforms/mac.md`, `docs/specs/recording.md` R34.

**Interfaces — Consumes:** `MascotView`, `PresenceConfig`, `RecordingFeed.summary`, `RecordingController` (`state`, `readLevels`, `pause`, `resume`, `stop`), `LiveVisibility.hoverCard`. **Produces:** `IslandController` (`showRecording(_ summary:)`, `showReady(noteID:)`, `hide()`, `phase`, `recording`, `hasPanel`, `hoverCardVisible`, `visible`), `ScreenInfo`, `chooseScreen`, `islandFrame(on:side:pillGap:pillHeight:cardHeight:)`, `Observed`.

- [ ] **1. Failing tests** (`apps/mac/AppTests/IslandTests.swift`, self-contained: placement with negative origins and a flat notch, precedence with display reset and owned hides, and the two renders of the card, with the material and with the opaque fallback; all ran green in the scratch host; the host inventory gains the three island files, `shared/config/presence.json` and the three mascot SVGs, and `HostRuntime.swift` gains `island`):

```swift
import AppKit
import DeliaAudio
import Foundation
import SwiftUI
import Testing

private let notched = ScreenInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: CGRect(x: 656, y: 950, width: 200, height: 32), builtin: true)
private let plain = ScreenInfo(id: 2, frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440), notch: nil, builtin: false)
private let presence = PresenceConfig(waveFps: 30, levelIntervalMs: 10, blinkMinMs: 5000, blinkMaxMs: 8000, readySpinMs: 1, readyCheckMs: 2, readyHideMs: 40, mascotPoints: 24)

// Mac design 6: which screen, and the shape with and without a notch
@Test func placementUsesThePointerThenTheBuiltinThenTheMenuBarDisplay() {
    #expect(islandFrame(on: notched, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 0) == CGRect(x: 580, y: 950, width: 352, height: 32))
    #expect(islandFrame(on: notched, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 132) == CGRect(x: 580, y: 818, width: 352, height: 164))
    #expect(islandFrame(on: plain, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 0) == CGRect(x: 2712, y: 1416, width: 160, height: 24))
    #expect(chooseScreen(pointer: CGPoint(x: 2000, y: 100), screens: [notched, plain])?.id == 2)
    #expect(chooseScreen(pointer: nil, screens: [plain, notched])?.id == 1)
    #expect(chooseScreen(pointer: nil, screens: [plain])?.id == 2)
    #expect(chooseScreen(pointer: nil, screens: []) == nil)
    let negative = ScreenInfo(id: 3, frame: CGRect(x: -2560, y: -300, width: 2560, height: 1440), notch: nil, builtin: false)
    #expect(islandFrame(on: negative, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 0) == CGRect(x: -1360, y: 1116, width: 160, height: 24))
    let flatNotch = ScreenInfo(id: 4, frame: CGRect(x: 0, y: 0, width: 100, height: 100), notch: CGRect(x: 40, y: 100, width: 20, height: 0), builtin: true)
    #expect(islandFrame(on: flatNotch, side: 10, pillGap: 4, pillHeight: 24, cardHeight: 0).height == 24)
    #expect(chooseScreen(pointer: CGPoint(x: -100, y: 100), screens: [negative])?.id == 3)
}

// Mac design 6: precedence, a new recording chooses its screen again, hides own their tasks
@MainActor @Test func recordingWinsOverReadyAndANewRecordingResetsItsScreen() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    var hover: [Bool] = []
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    island.hoverCardChanged = { hover.append($0) }
    island.showReady(noteID: "a"); #expect(island.phase == .ready(noteID: "a") && island.hasPanel)
    island.showRecording(RecordingSummary(noteID: "r1", startMs: 0))
    try await Task.sleep(for: .milliseconds(80))
    #expect(island.recording?.noteID == "r1" && island.hasPanel) // a's hide did not fire into the recording
    island.showRecording(RecordingSummary(noteID: "r1", startMs: 0, newestLine: "hi"))
    #expect(island.recording?.newestLine == "hi")
    island.showReady(noteID: "b"); #expect(island.recording?.noteID == "r1")
    island.hide(); #expect(island.phase == .hidden && !island.hasPanel && !island.visible)
    island.showReady(noteID: "c")
    for _ in 0..<200 where island.phase != .hidden { try await Task.sleep(for: .milliseconds(5)) }
    #expect(island.phase == .hidden && !island.hasPanel)
    #expect(hover.isEmpty)
}

// Mac design 6: the island renders dark with the material, and opaque black under Reduce Transparency and
// Increase Contrast; both are rendered here, not only compiled.
@MainActor @Test func islandRendersWithTheMaterialAndWithTheOpaqueFallback() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let colours = try JSONDecoder().decode(BrandColours.self, from: Data(contentsOf: root.appending(path: "shared/brand/tokens/delia-colours.json")))
    func read(_ name: String) throws -> MascotArt { try MascotArt.parse(try String(contentsOf: root.appending(path: "shared/brand/mascot/\(name).svg"), encoding: .utf8)) }
    let art = MascotArtSet(base: try read("delia-base"), recording: try read("delia-recording"), ready: try read("delia-ready"))
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(EmptyView()) })
    island.showRecording(RecordingSummary(noteID: "r", startMs: 0, newestLine: "line"))
    defer { island.hide() }
    let plain = ImageRenderer(content: IslandView(island: island, art: art, colours: colours).frame(width: 352, height: 164)).cgImage
    let fallback = ImageRenderer(content: IslandView(island: island, art: art, colours: colours, forceOpaque: true).frame(width: 352, height: 164)).cgImage
    #expect(plain != nil && fallback != nil && plain?.width == fallback?.width)
}
```

The precedence test creates a real panel: `present()` touches `NSApplication.shared` first, the test sets `.prohibited`, and nothing activates or receives input. Expected red: `cannot find 'ScreenInfo' in scope`.

- [ ] **2. The panel, the controller, the view and the observation bridge** (run in scratch on the owner's notched display: the panel appeared at the notch, was visible, took its own image and accessibility tree, ignored a ready request while recording, hid with its view tree removed and hid itself `readyHideMs` after notes-ready; the revised files passed the host tests against plan 3's head).

`apps/mac/App/Island/IslandPanel.swift`:

```swift
// The notch island's window (Mac design 6): a borderless, non-activating panel that never becomes key, on every
// Space and over full-screen apps, with its own tracking area so hovering works without the panel being key.

import AppKit
import SwiftUI

final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Hosts the SwiftUI island and reports the pointer entering and leaving, whichever window is key.
final class IslandHostView: NSView {
    var hoverChanged: (Bool) -> Void = { _ in }
    private var tracking: NSTrackingArea?
    init(_ content: NSView) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hoverChanged(true) }
    override func mouseExited(with event: NSEvent) { hoverChanged(false) }
}

/// One screen's geometry, so placement is a pure function of plain values.
struct ScreenInfo: Equatable, Sendable {
    var id: UInt32
    var frame: CGRect
    /// The hardware notch in screen coordinates, from the validated auxiliary top areas; nil without a notch.
    var notch: CGRect?
    var builtin: Bool
}

extension ScreenInfo {
    /// The auxiliary areas are in the screen's own coordinate space, with the same origin as `frame`; both must sit
    /// on the top edge and leave a gap between them, else the screen has no notch.
    @MainActor init?(_ screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let id = number.uint32Value
        var notch: CGRect?
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
           right.minX > left.maxX, left.height > 0, abs(left.maxY - screen.frame.maxY) < 1, abs(right.maxY - screen.frame.maxY) < 1 {
            notch = CGRect(x: left.maxX, y: left.minY, width: right.minX - left.maxX, height: left.height)
        }
        self.init(id: id, frame: screen.frame, notch: notch, builtin: CGDisplayIsBuiltin(id) != 0)
    }
}

/// The screen under the pointer, else the active built-in display, else the menu-bar display (Mac design 6).
func chooseScreen(pointer: CGPoint?, screens: [ScreenInfo]) -> ScreenInfo? {
    if let pointer, let under = screens.first(where: { $0.frame.contains(pointer) }) { return under }
    return screens.first(where: \.builtin) ?? screens.first
}

/// The island's frame: out of the notch sideways by `side` on each side, or a pill of the same width and
/// `pillHeight` hanging from the top centre of a screen without one (whatever the menu bar's inset is);
/// `cardHeight` grows it downward while the hover card is open. Screens with a negative origin work the same.
func islandFrame(on screen: ScreenInfo, side: CGFloat, pillGap: CGFloat, pillHeight: CGFloat, cardHeight: CGFloat) -> CGRect {
    let top: CGRect
    if let notch = screen.notch, notch.height > 0 {
        top = CGRect(x: notch.minX - side, y: notch.minY, width: notch.width + 2 * side, height: notch.height)
    } else {
        top = CGRect(x: screen.frame.midX - side - pillGap / 2, y: screen.frame.maxY - pillHeight, width: 2 * side + pillGap, height: pillHeight)
    }
    return CGRect(x: top.minX, y: top.minY - cardHeight, width: top.width, height: top.height + cardHeight)
}
```

`apps/mac/App/Island/IslandController.swift`:

```swift
// What the island shows and when (Mac design 6): recording, then notes-ready, then hidden with the view tree removed.
// The app feeds it state; it never starts anything by itself (recording R26).

import AppKit
import DeliaAudio
import DeliaCore
import Observation
import SwiftUI

struct IslandActions {
    var stop: () -> Void = {}
    var pause: () -> Void = {}
    var resume: () -> Void = {}
    var open: (String?) -> Void = { _ in }
}

@MainActor @Observable final class IslandController {
    enum Phase: Equatable { case hidden, recording(RecordingSummary), ready(noteID: String) }
    private(set) var phase: Phase = .hidden
    private(set) var hovering = false
    private(set) var visible = false
    private(set) var screen: ScreenInfo?
    var sources: [SourceSnapshot] = []
    private(set) var readySince = Date()
    let presence: PresenceConfig
    let actions: IslandActions
    /// The island's levels, read every `levelIntervalMs` only while it is visible and recording.
    var levels: () async -> [SourceSnapshot] = { [] }
    /// The app ORs this with the transcript inspector for plan 3's live-view visibility input.
    var hoverCardChanged: (Bool) -> Void = { _ in }
    let makeView: (IslandController) -> AnyView
    private var panel: IslandPanel?
    private var host: IslandHostView?
    private var levelTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    // Layout constants of the brand art, in points; the timings are configuration.
    let side: CGFloat = 76, pillGap: CGFloat = 8, pillHeight: CGFloat = 24, cardHeight: CGFloat = 132

    init(presence: PresenceConfig, actions: IslandActions, makeView: @escaping (IslandController) -> AnyView) {
        self.presence = presence; self.actions = actions; self.makeView = makeView
    }
    var hasPanel: Bool { panel != nil }
    var recording: RecordingSummary? { if case .recording(let s) = phase { s } else { nil } }

    /// Recording wins over everything else; its pending hide is cancelled. A new recording chooses its screen again;
    /// the same recording only updates its summary.
    func showRecording(_ summary: RecordingSummary) {
        hideTask?.cancel(); hideTask = nil
        if let current = recording, current.noteID == summary.noteID {
            if current != summary { phase = .recording(summary) }
            return
        }
        sources = []
        phase = .recording(summary)
        screen = nil
        present()
        restartLevels()
    }
    /// Notes-ready shows only when nothing more important is on screen; its hide is tied to this note.
    func showReady(noteID: String) {
        guard recording == nil else { return }
        hideTask?.cancel()
        phase = .ready(noteID: noteID); readySince = Date()
        present()
        hideTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(self?.presence.readyHideMs ?? 0))) != nil, let self else { return }
            guard phase == .ready(noteID: noteID) else { return }
            hide()
        }
    }
    func hide() {
        hideTask?.cancel(); hideTask = nil
        phase = .hidden
        dismiss()
    }
    var hoverCardVisible: Bool { hovering && recording != nil && visible }

    private func present() {
        if panel == nil {
            _ = NSApplication.shared // the host test process has no app object yet; the real app always does
            let panel = IslandPanel()
            let hosting = NSHostingView(rootView: makeView(self))
            hosting.sizingOptions = []
            let host = IslandHostView(hosting)
            host.hoverChanged = { [weak self] inside in self?.setHovering(inside) }
            panel.contentView = host
            self.panel = panel; self.host = host
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in self?.place(keepScreen: true) }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in self?.occlusionChanged() }
            })
        }
        place(keepScreen: screen != nil)
        panel?.orderFrontRegardless()
        occlusionChanged()
    }
    private func dismiss() {
        levelTask?.cancel(); levelTask = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil; host = nil; screen = nil
        if hovering { hovering = false; hoverCardChanged(false) }
        visible = false
    }
    /// One screen per appearance, by display id; placed again when the screens change.
    private func place(keepScreen: Bool) {
        guard let panel else { return }
        let screens = NSScreen.screens.compactMap(ScreenInfo.init)
        var chosen: ScreenInfo?
        if keepScreen, let id = screen?.id { chosen = screens.first { $0.id == id } }
        if chosen == nil { chosen = chooseScreen(pointer: NSEvent.mouseLocation, screens: screens) }
        guard let chosen else { return }
        screen = chosen
        panel.setFrame(islandFrame(on: chosen, side: side, pillGap: pillGap, pillHeight: pillHeight, cardHeight: hoverCardVisible ? cardHeight : 0), display: true)
    }
    private func setHovering(_ inside: Bool) {
        guard hovering != inside else { return }
        hovering = inside
        place(keepScreen: true)
        hoverCardChanged(hoverCardVisible)
    }
    private func occlusionChanged() {
        let now = panel?.occlusionState.contains(.visible) ?? false
        guard now != visible else { return }
        visible = now
        hoverCardChanged(hoverCardVisible)
        restartLevels()
    }
    private func restartLevels() {
        levelTask?.cancel(); levelTask = nil
        guard recording != nil, visible else { return }
        let interval = presence.levelIntervalMs
        levelTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if recording?.paused == false { sources = await levels() }
                guard (try? await Task.sleep(for: .milliseconds(interval))) != nil else { return }
            }
        }
    }
}
```

`apps/mac/App/Island/IslandView.swift` (`ElapsedText` and `warningText` are Task 3's `Elapsed.swift`):


```swift
// The island's content (Mac design 6): the mascot with her light left of the notch, the time right of it, the
// hover card below. Its controls are real buttons outside the mascot's Canvas.

import DeliaCore
import SwiftUI

struct IslandView: View {
    let island: IslandController
    let art: MascotArtSet
    let colours: BrandColours
    /// Tests render the opaque fallback through this; the app reads the accessibility settings.
    var forceOpaque: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var level: Float { island.sources.map(\.level).max() ?? 0 }
    private var mascotState: MascotState {
        switch island.phase {
        case .hidden: .idle
        case .recording(let r): r.paused ? .paused : .listening(level: level)
        case .ready: .ready(since: island.readySince)
        }
    }
    private var mascotLabel: String {
        switch island.phase {
        case .hidden: S.appName()
        case .recording(let r): r.paused ? S.islandMascotPaused() : S.islandMascotRecording()
        case .ready: S.islandMascotReady()
        }
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    MascotView(art: art, colours: colours, presence: island.presence, state: mascotState, visible: island.visible, label: mascotLabel)
                        .frame(width: island.presence.mascotPoints, height: island.presence.mascotPoints)
                    if case .ready(let id) = island.phase {
                        Button(S.islandNotesReady()) { island.actions.open(id); island.hide() }
                            .buttonStyle(.plain).font(.caption).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.primary)
                    }
                }
                .frame(width: island.side, alignment: .trailing)
                Spacer(minLength: island.screen?.notch?.width ?? island.pillGap)
                HStack {
                    if let r = island.recording { ElapsedText(startMs: r.startMs, paused: r.paused, visible: island.visible) }
                }
                .frame(width: island.side, alignment: .leading)
            }
            .frame(height: island.screen?.notch?.height ?? island.pillHeight)
            if island.hoverCardVisible { card.frame(height: island.cardHeight) }
        }
        .background(Color.black, in: shape)
        .contentShape(shape)
        .environment(\.colorScheme, .dark) // the notch is black, so the island is always dark
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: island.hoverCardVisible)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text((island.recording?.newestLine ?? "").isEmpty ? " " : island.recording?.newestLine ?? "").font(.callout).lineLimit(2).foregroundStyle(.primary)
            ForEach(island.sources, id: \.info.kind) { source in
                let name = source.info.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem()
                HStack {
                    Text(S.captureSourceState(name, source.connected ? S.notesStatusRecording() : S.recordSourceOff())).font(.caption)
                    ProgressView(value: Double(source.level), total: 1).frame(width: 60).accessibilityLabel(name)
                    ForEach(source.info.warnings, id: \.self) { Text(warningText($0, name: name)).font(.caption2) }
                }
                .foregroundStyle(.primary)
            }
            HStack {
                Button(S.recordStop()) { island.actions.stop() }
                // Pause is offered while running and while resuming (Pause wins); Resume only while paused.
                Button(island.recording?.pauseState == .paused ? S.recordResume() : S.recordPause()) { island.recording?.pauseState == .paused ? island.actions.resume() : island.actions.pause() }
                Button(S.islandOpen()) { island.actions.open(nil) }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { if forceOpaque ?? (reduceTransparency || contrast == .increased) { Color.black } else { Rectangle().fill(.ultraThinMaterial) } }
    }
}
```

- [ ] **3. Wire it.** In `AppRuntime.make()`:

```swift
            let island = IslandController(presence: presence, actions: IslandActions(
                stop: { AppRuntime.shared.recording.stop() },
                pause: { AppRuntime.shared.recording.pause() },
                resume: { AppRuntime.shared.recording.resume() },
                open: { id in (NSApp.delegate as? AppDelegate)?.openNote(id ?? AppRuntime.shared.recording.lastID) }),
                makeView: { AnyView(IslandView(island: $0, art: art, colours: colours)) })
            island.levels = { await recording.readLevels() }
            island.hoverCardChanged = { liveVisibility.hoverCard($0) }
```

`AppRuntime` keeps `let island: IslandController`. The island is always dark (`.environment(\.colorScheme, .dark)` on its root), its card text is semantic, and under Reduce Transparency or Increase Contrast the card's material is replaced by opaque black; the host test renders both branches. Notes-ready is driven only by a processing→ready publication, never inferred from a load; `lastStatus` is seeded from `runtime.library.rows` after the launch `reload()`, so a note recovered as processing at launch shows the island when it finishes. The island's summary carries `pauseState`: Pause is offered while running and while resuming (Pause wins), Resume only while paused; the mascot shows the paused light only while paused. In `make()`, after the Task 3 wiring, the publication watch wraps the two publishers:

```swift
            var lastStatus: [String: NoteStatus] = [:]
            let publish: (StoredNote) -> Void = { note in
                let previous = lastStatus[note.header.id]; lastStatus[note.header.id] = note.header.status
                if previous == .processing, note.header.status == .ready, island.recording == nil { island.showReady(noteID: note.header.id) }
            }
            let fromController = recording.noteChanged, fromPlan3 = transcription.noteSaved
            recording.noteChanged = { fromController($0); publish($0) }
            transcription.noteSaved = { fromPlan3($0); publish($0) }
```

In `applicationDidFinishLaunching`, the bridges, each comparing against its previous value, installed with `runtime.install(_:)` and skipped on the synthetic runtime:

```swift
        var lastSummary: RecordingSummary?
        runtime.install(Observed {
            let summary = runtime.feed.summary
            guard summary != lastSummary else { return }
            lastSummary = summary
            if let summary { runtime.island.showRecording(summary) } else if runtime.island.recording != nil { runtime.island.hide() }
        })
```

(The paused bridge is Task 3's.) The island never lists notes and never reads the selected transcript: the newest line comes from `RecordingFeed`, which plan 3's `noteSaved` feeds with each live publication of the recording note.

- [ ] **4. Strings (group 7), docs.** `docs/brand/motion.md`: replace "Neither app loads these animations" with what the Mac draws (the listening wave redrawn when the sampled level changes, the 700 ms spin and the check at 850 ms, one blink at a time between `blinkMinMs` and `blinkMaxMs`, all still under Reduce Motion, all paused while the island is occluded); the idle scale loop stays unimplemented. `docs/platforms/mac.md`, new section "The notch island": the panel's properties, the screen rule, the shapes, hidden at rest with the view tree removed, the recording and ready states, the hover card and what it shows, precedence and pending hides, levels every `levelIntervalMs` only while visible, the accessibility labels and system materials. `docs/specs/recording.md` R34 Mac: the hover card is the second live view; the newest live line comes from the transcript model.

- [ ] **5. Owner check** (hands-on, no agent input): record with Zoom full-screen on the built-in display, with Stage Manager on, with an external display as the main display and the pointer on each; the island appears once, on the pointer's screen, over the full-screen app; with the external display as main and the pointer on the built-in display, the island hugs the notch; closing the lid moves it to the external display as a pill. Note the results in the pull request.

- [ ] **6. Checks and commit.**

```bash
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac shared/strings/catalog.json docs
git commit -m "Show the notch island while recording and when notes are ready"
```

Expected: both exit 0.

## Task 8 [Mac]: Launch at login and the first run's last lines

**Rules restated:** launch at login on by default, registered with `SMAppService.mainApp` once setup completes so macOS's notice does not arrive with the permission dialogs; the switch shows `SMAppService.status`, refreshed when Delia becomes active; "requires approval" gets a card that opens Login Items; the policy is evaluated whenever setup is complete, at startup too, after reconciling the real status; a user who turns it off, including `.requiresApproval`, is never re-registered; a failed registration is shown; Home says "Ready" once; setup is a progress summary, never a form. 14-day rule, no sudo, no desktop input.

**Files:** create `apps/mac/App/LaunchAtLogin.swift`, `apps/mac/AppTests/LaunchAtLoginTests.swift`; replace `apps/mac/App/Pages/SettingsPage.swift`; update `apps/mac/App/DeliaApp.swift`, the catalog (group 8), `docs/specs/setup.md`, `docs/platforms/mac.md`, `AGENTS.md` (one line, per design §12).

**Interfaces — Consumes:** `AppSettings`, `SetupController.isComplete`. **Produces:** `LaunchAtLogin` (`status`, `registrationFailed`, `refresh()`, `registerOnceWhenSetupComplete()`, `set(_:)`, `openLoginItems()`).

- [ ] **1. Failing test** (`apps/mac/AppTests/LaunchAtLoginTests.swift`, self-contained; the host gains it and `LaunchAtLogin.swift`, `HostRuntime.swift` gains `login`; the fakes never touch `SMAppService`; it ran green in the scratch host):

```swift
import DeliaStore
import Foundation
import ServiceManagement
import Testing

// Mac design 12: launch at login
@MainActor @Test func launchAtLoginRegistersOnceReconcilesStatusAndNeverAfterRevocation() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let settings = AppSettings(dir: dir), login = LaunchAtLogin(settings: settings)
    var registered = 0, status = SMAppService.Status.notRegistered
    login.register = { registered += 1; status = .enabled }; login.unregister = { status = .notRegistered }; login.readStatus = { status }
    login.registerOnceWhenSetupComplete(); #expect(registered == 1 && login.isOn && settings.value.launchAtLoginRegistered)
    status = .requiresApproval; login.registerOnceWhenSetupComplete(); #expect(registered == 1 && login.requiresApproval)
    status = .notRegistered; login.registerOnceWhenSetupComplete(); #expect(registered == 1)
    let other = AppSettings(dir: try tempDir()), second = LaunchAtLogin(settings: other)
    second.readStatus = { .enabled }; second.register = { Issue.record("registered twice") }
    second.registerOnceWhenSetupComplete(); #expect(other.value.launchAtLoginRegistered)
    let third = LaunchAtLogin(settings: AppSettings(dir: try tempDir()))
    third.readStatus = { .notRegistered }; third.register = { throw POSIXError(.EPERM) }
    third.registerOnceWhenSetupComplete(); #expect(third.registrationFailed)
}
```

Expected red: `cannot find 'LaunchAtLogin' in scope`.

- [ ] **2. The flow** (compiled in scratch; the status was read from an unbundled executable and nothing was registered):

`apps/mac/App/LaunchAtLogin.swift`:

```swift
// Launch at login (Mac design 12): on by default, registered once after setup completes, never re-registered after
// the user turns it off. The switch shows macOS's own status.

import Observation
import ServiceManagement

@MainActor @Observable final class LaunchAtLogin {
    private(set) var status: SMAppService.Status
    private let settings: AppSettings
    /// Injectable for tests: the real one registers this app with macOS.
    var register: () throws -> Void = { try SMAppService.mainApp.register() }
    var unregister: () throws -> Void = { try SMAppService.mainApp.unregister() }
    var readStatus: () -> SMAppService.Status = { SMAppService.mainApp.status }

    init(settings: AppSettings) {
        self.settings = settings
        status = SMAppService.mainApp.status
    }
    func refresh() { status = readStatus() }
    var isOn: Bool { status == .enabled }
    var requiresApproval: Bool { status == .requiresApproval }

    /// Shown in Settings when the one-time registration failed.
    private(set) var registrationFailed = false
    /// The one automatic registration, evaluated whenever setup is complete (at startup too): the actual status is
    /// read first; `.requiresApproval` is the user's revocation and counts as done; a saved flag means it happened.
    func registerOnceWhenSetupComplete() {
        refresh()
        guard !settings.value.launchAtLoginRegistered, status == .notRegistered || status == .notFound else {
            if status == .requiresApproval || status == .enabled, !settings.value.launchAtLoginRegistered { try? settings.update { $0.launchAtLoginRegistered = true } }
            return
        }
        do {
            try settings.update { $0.launchAtLoginRegistered = true }
            try register()
            registrationFailed = false
        } catch { registrationFailed = true; appLog.error("launch-at-login-register \((error as NSError).code, privacy: .public)") }
        refresh()
    }
    /// The user's own switch; both directions count as the user's decision.
    func set(_ on: Bool) throws {
        try settings.update { $0.launchAtLoginRegistered = true }
        if on { try register() } else { try unregister() }
        refresh()
    }
    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
}
```

`AppRuntime` gains `let login: LaunchAtLogin`, built after `settings`. In `applicationDidFinishLaunching` an `Observed` watches `runtime.setup.isComplete` and calls `runtime.login.registerOnceWhenSetupComplete()` whenever it is true, which covers the first run's completion and an existing install that is already complete at startup; the existing `didBecomeActiveNotification` observer also calls `runtime.login.refresh()`. The UI check's synthetic runtime (Task 9) never installs this bridge.

- [ ] **3. Settings.** `apps/mac/App/Pages/SettingsPage.swift`, the final version with the launch-at-login section (compiled in the scratch host):

```swift
import ServiceManagement
import SwiftUI

/// Settings: the Record shortcut, launch at login and the Setup section (setup R14).
struct SettingsPage: View {
    let runtime: AppRuntime
    @State private var message = ""
    var body: some View {
        Form {
            Section(S.settingsShortcut()) {
                ShortcutRecorder(shortcut: runtime.hotKeys.current?.shortcut ?? runtime.appSettings.value.recordShortcut ?? runtime.shortcuts.mac.recordStop) { shortcut in
                    // Registered first, saved while both registrations exist, then the old one is released (R28).
                    switch runtime.hotKeys.use(shortcut, persist: { try runtime.appSettings.update { $0.recordShortcut = shortcut } }) {
                    case nil: message = ""
                    case .persist?: message = S.settingsErrorSave(S.settingsShortcut())
                    case .taken?, .handler?: message = S.settingsShortcutTaken()
                    }
                }
                Text(S.settingsShortcutHint()).font(.caption).foregroundStyle(.secondary)
                if !message.isEmpty { Text(message).font(.caption) }
            }
            Section(S.settingsLaunchAtLogin()) {
                Toggle(S.settingsLaunchAtLogin(), isOn: Binding(get: { runtime.login.isOn }, set: { on in
                    do { try runtime.login.set(on) } catch { message = S.settingsErrorSave(error.localizedDescription) }
                }))
                Text(S.settingsLaunchAtLoginStatus(loginStatusText(runtime.login.status))).font(.caption).foregroundStyle(.secondary)
                if runtime.login.requiresApproval {
                    Text(S.settingsLaunchAtLoginApproval())
                    Button(S.settingsLaunchAtLoginOpen()) { runtime.login.openLoginItems() }
                }
                if runtime.login.registrationFailed { Text(S.settingsErrorSave(S.settingsLaunchAtLogin())).font(.caption) }
            }
            Section(S.pageSetup()) { StepList(setup: runtime.setup) }
        }
        .formStyle(.grouped)
        .navigationTitle(S.pageSettings())
    }
}

func loginStatusText(_ status: SMAppService.Status) -> String {
    switch status {
    case .enabled: S.settingsLaunchAtLoginEnabled()
    case .requiresApproval: S.settingsLaunchAtLoginApproval()
    case .notFound: S.settingsLaunchAtLoginNotFound()
    default: S.settingsLaunchAtLoginOff()
    }
}
```

Its previous body was:

```swift
            Section(S.settingsLaunchAtLogin()) {
                Toggle(S.settingsLaunchAtLogin(), isOn: Binding(get: { runtime.login.isOn }, set: { on in
                    do { try runtime.login.set(on) } catch { message = S.settingsErrorSave(error.localizedDescription) }
                }))
                Text(S.settingsLaunchAtLoginStatus(loginStatusText(runtime.login.status))).font(.caption).foregroundStyle(.secondary)
                if runtime.login.requiresApproval {
                    Text(S.settingsLaunchAtLoginApproval())
                    Button(S.settingsLaunchAtLoginOpen()) { runtime.login.openLoginItems() }
                }
                if runtime.login.registrationFailed { Text(S.settingsErrorSave(S.settingsLaunchAtLogin())).font(.caption) }
            }
```

with

```swift
func loginStatusText(_ status: SMAppService.Status) -> String {
    switch status {
    case .enabled: S.settingsLaunchAtLoginEnabled()
    case .requiresApproval: S.settingsLaunchAtLoginApproval()
    case .notFound: S.settingsLaunchAtLoginNotFound()
    default: S.settingsLaunchAtLoginOff()
    }
}
```

and `import ServiceManagement` at the top. `home.ready` is already shown by Task 3's `HomePage` on the launch that completes setup; nothing persists it, which is "once".

- [ ] **4. Strings (group 8), docs.** `docs/specs/setup.md`: a Mac paragraph under What the user sees (the first launch opens a blank note with the setup summary inline on Home and above the editor; "Ready" once on the launch that completes setup; Setup leaves the sidebar at the next launch; launch at login registered once after setup, the status shown in Settings, the approval card, never re-registered). `docs/platforms/mac.md`, Setup on the Mac: the same, briefly. `AGENTS.md`, Anti-goals, Acting without a click: add "and launch at login, on by default, registered once after setup". `docs/specs/setup.md` R13's Mac line from Task 3 is checked again here. The owner's clean-account run (a new macOS user, the installed Debug app, Allow and Allow, Record, Stop) is noted in the pull request with the clicks counted.

- [ ] **5. Checks and commit.**

```bash
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac shared/strings/catalog.json docs AGENTS.md
git commit -m "Register launch at login after setup and say Ready once"
```

## Task 9 [Mac] + [Owner]: The UI check, the scale targets, final docs and the merge

**Rules restated:** a test launch argument runs a scripted check inside the app on a synthetic runtime (an isolated, validated `-DeliaCheckData` root is required; no first-run draft, no setup steps, no downloads, no permission probes, no login registration, no global hot key); it selects a note through the app's own actions, waits for a line, closes and reopens the window, drives the app's own scroll controller and asserts the real viewport anchors after a live append, the final replacement and a close and reopen, times the open through a rendered-frame barrier, writes Delia's own accessibility tree and window image into `_prive/`, uses only synthetic notes, fails on any step; no XCUITest, no input; 10,000 notes list within 1 s and a 2-hour note opens within 1 s; docs current, plan removed, both checks after the final staged changes, `--no-ff` merge, branch deleted. 14-day rule, no sudo, no desktop input.

**Files:** create `apps/mac/App/WindowSnapshot.swift`, `apps/mac/App/UIRunCheckRules.swift`, `apps/mac/App/UIRunCheck.swift` (never in the host: it needs the real runtime; its launch hook is under `#if DEBUG`), `apps/mac/scripts/ui-check.sh`; create `apps/mac/AppTests/UIRunCheckTests.swift`; update `apps/mac/App/DeliaApp.swift`, `StartupChecks.swift`, `shared/config/mac-capture-checks.json` (`uiNotes` 3, `uiLines` 80, a note tall enough to scroll in the 650-point window; `scaleSeconds` is the existing limit), `apps/mac/scripts/check-all.sh` (no change: the UI check needs the owner's permissions and runs separately, like the capture check), `docs/platforms/mac.md`, `docs/development/hardware-tests.md`, `plans/README.md`.

- [ ] **1. The snapshot helpers** (compiled and run in scratch: SwiftUI's accessibility nodes answer the selectors but not the Swift protocol, so the walk goes through `perform`; the island's tree read `AXUnknown "Delia is recording"` and `AXStaticText "" = Recording · 1:05`).

`apps/mac/App/WindowSnapshot.swift`:

```swift
// Delia's own accessibility tree and window image for the UI check (Mac design 9): rendered in-process, so no other
// program needs Accessibility or Screen Recording access, and no input is sent.

import AppKit
import Foundation

/// `role "label" = value` lines, indented by depth, of the window's accessibility tree. SwiftUI's accessibility nodes
/// answer the NSAccessibility selectors but do not adopt the Swift protocol, so the walk goes through the selectors.
@MainActor func accessibilityTree(_ window: NSWindow) -> String {
    var lines: [String] = []
    func attribute(_ node: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard node.responds(to: selector) else { return nil }
        return node.perform(selector)?.takeUnretainedValue()
    }
    func walk(_ element: Any, depth: Int) {
        guard let node = element as? NSObject, depth < 40 else { return }
        let role = attribute(node, "accessibilityRole") as? String ?? "?"
        let label = attribute(node, "accessibilityLabel") as? String ?? attribute(node, "accessibilityTitle") as? String ?? ""
        let value = attribute(node, "accessibilityValue").map { String(describing: $0) } ?? ""
        lines.append(String(repeating: "  ", count: depth) + role + " \"" + label + "\"" + (value.isEmpty ? "" : " = " + value))
        for child in attribute(node, "accessibilityChildren") as? [Any] ?? [] { walk(child, depth: depth + 1) }
    }
    walk(window, depth: 0)
    return lines.joined(separator: "\n") + "\n"
}

/// The window's content rendered by its own views into PNG bytes.
@MainActor func windowImage(_ window: NSWindow) throws -> Data {
    guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.featureUnsupported) }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.featureUnsupported) }
    return png
}
```

- [ ] **2. Failing cases first.** `apps/mac/AppTests/UIRunCheckTests.swift` (host inventory: this file, `UIRunCheckRules.swift` and `WindowSnapshot.swift`; ran green in the scratch host) pins the check's own assertions with inputs that must fail:

```swift
import DeliaCore
import Foundation
import Testing

// Mac design 9: the check's assertions reject what they must
@MainActor @Test func uiCheckAssertionsRejectWrongAnchorsAndMissingRows() {
    let kept = ViewportAnchor(timeMs: 1000, offset: 15)
    #expect(UIRunCheckRules.anchorKept(before: kept, after: ViewportAnchor(timeMs: 1000, offset: 15)))
    #expect(!UIRunCheckRules.anchorKept(before: kept, after: ViewportAnchor(timeMs: 2000, offset: 15)))
    #expect(!UIRunCheckRules.anchorKept(before: kept, after: ViewportAnchor(timeMs: 1000, offset: 40)))
    #expect(!UIRunCheckRules.anchorKept(before: kept, after: nil))
    #expect(UIRunCheckRules.rendered("AXStaticText \"\" = Synthetic line 0\n", line: "Synthetic line 0"))
    #expect(UIRunCheckRules.rendered("AXStaticText \"Synthetic 3\"\n", line: "Synthetic 3"))
    #expect(!UIRunCheckRules.rendered("AXGroup \"\"\n", line: "Synthetic line 0"))
    #expect(throws: UICheckFailure.notIsolated) { try UIRunCheckRules.requireIsolated(checkData: nil, uiCheck: "/x") }
    #expect(throws: Never.self) { try UIRunCheckRules.requireIsolated(checkData: "/some/_prive/data", uiCheck: "/x") }
}
```

Expected red: `cannot find 'UIRunCheckRules' in scope`. `apps/mac/App/UIRunCheckRules.swift`:

```swift
import DeliaCore
import Foundation

enum UICheckFailure: Error, Equatable { case notIsolated }

/// The UI check's own assertions, kept apart from the app wiring so they are tested in the controller host.
enum UIRunCheckRules {
    /// `-DeliaUICheck` needs a validated isolated data root; without one the launch is refused.
    static func requireIsolated(checkData: String?, uiCheck: String?) throws {
        if uiCheck != nil && checkData == nil { throw UICheckFailure.notIsolated }
    }
    static func anchorKept(before: ViewportAnchor?, after: ViewportAnchor?) -> Bool {
        guard let before, let after else { return false }
        return before.timeMs == after.timeMs && abs(before.offset - after.offset) < 1
    }
    static func rendered(_ tree: String, line: String) -> Bool { tree.contains("= " + line) || tree.contains("\"" + line + "\"") }
}
```

The check itself, `apps/mac/App/UIRunCheck.swift` (not compiled in scratch: it needs `AppRuntime`; it uses only names the host compiled):

```swift
#if DEBUG
import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import os

struct UICheckConfig: Decodable {
    let timeoutSeconds: Double
    let pollMs: Int
    let uiNotes: Int
    let uiLines: Int
    let scaleNotes: Int
    let scaleLines: Int
    let scaleLineMs: Int
    let scaleSeconds: Double
}

/// `-DeliaUICheck <dir>` with a validated `-DeliaCheckData`, on the synthetic runtime: synthetic notes only, the
/// app's own actions only, the window's own image and tree. `-DeliaUIScale YES` adds the 10,000-note timings.
@MainActor enum UIRunCheck {
    static func run(runtime: AppRuntime, report: URL, scale: Bool, config loadConfig: () throws -> UICheckConfig,
                    show: () -> Void, window: () -> NSWindow?) async -> CaptureCheckOutcome {
        await CaptureRunCheck.execute(report: report, label: "UI select line close reopen anchor") {
            let config = try loadConfig()
            let store = runtime.recording.store
            let count = scale ? config.scaleNotes : config.uiNotes
            for index in 1...count {
                var note = try await store.create(startMs: Int64(index) * 1000, title: "Synthetic \(index)", startLocal: "2026-11-06 10:00", status: .ready)
                note.body.speakers = [NoteSpeaker(id: "me", name: "Synthetic", color: 0, isMe: true)]
                let lines = index == count && scale ? config.scaleLines : config.uiLines
                note.body.lines = (0..<lines).map { n in NoteLine(id: "l\(n)", speaker: "me", startMs: Int64(n * config.scaleLineMs), endMs: Int64((n + 1) * config.scaleLineMs), text: "Synthetic line \(n)") }
                note.header.endMs = note.header.startMs + Int64(lines * config.scaleLineMs)
                try await store.save(note)
            }
            let last = String(count * 1000), clock = ContinuousClock()
            let listStart = clock.now
            await runtime.library.reload()
            show()
            // The list counts once the sidebar has rendered its newest row, not when the model holds it.
            try await until(config) { window().map { UIRunCheckRules.rendered(accessibilityTree($0), line: "Synthetic \(count)") } ?? false }
            let listSeconds = seconds(listStart.duration(to: clock.now))
            let openStart = clock.now
            await runtime.library.select(last)
            try await until(config) { runtime.transcription.transcript.noteID == last && !runtime.transcription.transcript.lines.isEmpty }
            try await frame(window)
            try await until(config) { window().map { UIRunCheckRules.rendered(accessibilityTree($0), line: "Synthetic line 0") } ?? false }
            let openSeconds = seconds(openStart.duration(to: clock.now))
            guard let w = window() else { throw CaptureRuleError.invalid }
            try accessibilityTree(w).write(to: report.appending(path: "tree.txt"), atomically: true, encoding: .utf8)
            try windowImage(w).write(to: report.appending(path: "window.png"))
            // The reader scrolls to line 2 with a 15-point offset through the app's own controller; a live line lands;
            // then the final transcript replaces every id. The anchor is kept by time and offset through both.
            let viewport = runtime.viewport, model = runtime.transcription.transcript
            // The note must be long enough to scroll, or every anchor step below would be meaningless.
            guard let w0 = window(), viewport.estimatedY("l\(config.uiLines - 1)") > w0.contentView!.bounds.height + 100, let frameOf2 = viewport.frames["l2"] else { throw CaptureRuleError.invalid }
            viewport.requestedY = frameOf2.minY + 15
            try await until(config) { viewport.anchor?.timeMs == Int64(2 * config.scaleLineMs) && !viewport.atBottom }
            let before = viewport.anchor
            let live = NoteLine(id: "live-microphone-0", speaker: "me", startMs: Int64(20 * config.scaleLineMs), endMs: Int64(21 * config.scaleLineMs), text: "live")
            model.apply(.live(.microphone, [live], model.speakers), stamp: TranscriptStamp(noteID: last, epoch: model.epoch, sequence: 1_000_000), wasAtBottom: viewport.atBottom, anchor: viewport.anchor)
            try await until(config) { viewport.pending == nil && viewport.requestedY == nil }
            try await frame(window)
            guard UIRunCheckRules.anchorKept(before: before, after: viewport.anchor) else { throw CaptureRuleError.invalid }
            let kept = model.lines.filter { !$0.id.hasPrefix("live-") }
            let lastEnd = kept.map(\.endMs).max() ?? 0
            let final = kept.enumerated().map { i, l in NoteLine(id: "f\(i)", speaker: l.speaker, startMs: l.startMs, endMs: l.endMs, text: "final \(i)") }
                + [NoteLine(id: "f\(kept.count)", speaker: "me", startMs: lastEnd, endMs: lastEnd + Int64(config.scaleLineMs), text: "final live")]
            guard Set(final.map(\.id)).count == final.count, zip(final, final.dropFirst()).allSatisfy({ $0.startMs <= $1.startMs }) else { throw CaptureRuleError.invalid }
            model.apply(.replace(BuiltTranscript(speakers: model.speakers, lines: final)), stamp: TranscriptStamp(noteID: last, epoch: model.epoch, sequence: 1_000_001), wasAtBottom: viewport.atBottom, anchor: viewport.anchor)
            try await until(config) { viewport.pending == nil && viewport.frames["f2"] != nil }
            try await frame(window)
            guard UIRunCheckRules.anchorKept(before: before, after: viewport.anchor), viewport.firstVisibleID == "f2" else { throw CaptureRuleError.invalid }
            w.performClose(nil)
            try await until(config) { window() == nil || window()?.isVisible == false }
            show()
            try await until(config) { window()?.isVisible == true && runtime.library.selection == .note(last) && viewport.pending == nil && viewport.frames["f2"] != nil }
            try await frame(window)
            guard UIRunCheckRules.anchorKept(before: before, after: viewport.anchor) else { throw CaptureRuleError.invalid }
            viewport.restore(.bottom, lines: model.lines)
            try await until(config) { viewport.atBottom }
            model.apply(.live(.microphone, [live], model.speakers), stamp: TranscriptStamp(noteID: last, epoch: model.epoch, sequence: 1_000_002), wasAtBottom: true, anchor: viewport.anchor)
            try await frame(window)
            guard model.follow == .bottom, viewport.atBottom else { throw CaptureRuleError.invalid }
            await runtime.saver.flush()
            let result: [String: Any] = ["notes": count, "listSeconds": listSeconds, "openSeconds": openSeconds, "scale": scale]
            try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]).write(to: report.appending(path: "timings.json"))
            if scale { guard listSeconds <= config.scaleSeconds, openSeconds <= config.scaleSeconds else { throw CaptureRuleError.invalid } }
        }
    }
    /// A rendered-frame barrier: the window draws what it has, then one main-queue turn passes.
    private static func frame(_ window: () -> NSWindow?) async throws {
        window()?.contentView?.displayIfNeeded()
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    }
    private static func until(_ config: UICheckConfig, _ condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(config.timeoutSeconds)
        while !condition() {
            guard ContinuousClock.now < limit else { throw CaptureRuleError.invalid }
            try await Task.sleep(for: .milliseconds(config.pollMs))
        }
    }
    private static func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
}
#endif
```

`CaptureRunCheck.execute` gains `label: String = "Record Stop note WAV close reopen"` for its PASS line (the patch is in the scratch copy and compiled). `BuiltTranscript` is DeliaCore's; `TranscriptStamp` and `TranscriptModel.epoch` are plan 3's. The synthetic runtime: `AppRuntime.make()` reads `UserDefaults.standard.string(forKey: "DeliaUICheck")` right after `checkDataURL`, calls `UIRunCheckRules.requireIsolated(checkData:uiCheck:)` and maps `UICheckFailure.notIsolated` to `StartupFailure.checkDataInvalid` (reported and exit 1 like the other test-launch failures), and sets `let synthetic: Bool` on the runtime; `applicationDidFinishLaunching` then skips `setup.start()`, `permissions.firstLaunch()`, `installHotKey()`, the first-run draft, the login bridge and the island bridges, and runs the check after `recording.launch()`:

```swift
            #if DEBUG
            if let file = UserDefaults.standard.string(forKey: "DeliaUICheck") {
                let outcome = await UIRunCheck.run(runtime: runtime, report: URL(filePath: file), scale: UserDefaults.standard.bool(forKey: "DeliaUIScale"),
                    config: { try bundled("mac-capture-checks") }, show: showWindow, window: { self.window })
                exit(outcome.exitStatus)
            }
            #endif
```

The check asserts, before any anchor step, that the note scrolls (`contentHeight > visible.height + 100`), and that the final rows have unique ids in chronological order with the appended line after the latest end time. `check-all.sh` builds Debug and Release at every commit of this plan, so each commit is validated in both configurations in order.

`apps/mac/scripts/ui-check.sh`:

```bash
#!/bin/bash
# The UI check without desktop input (docs/platforms/mac.md, The UI check): isolated data, synthetic notes, the app's
# own actions, its own window image and accessibility tree. `scale` adds the 10,000-note and two-hour timings.
set -euo pipefail
cd "$(dirname "$0")/../../.."
if pgrep -x Delia > /dev/null; then echo "Close Delia before the UI check" >&2; exit 1; fi
mkdir -p _prive/capture/ui-check
run=$(mktemp -d "$PWD/_prive/capture/ui-check/run.XXXXXX")
app=apps/mac/DerivedData/Build/Products/Debug/Delia.app
scale=NO; [ "${1:-}" = "scale" ] && scale=YES
"$app/Contents/MacOS/Delia" -DeliaCheckData "$run/data" -DeliaUICheck "$run/reports" -DeliaUIScale "$scale" -DeliaRunCheck "$run/window.txt" && status=0 || status=$?
cat "$run"/reports/*/result.txt
cat "$run"/reports/timings.json; echo
test "$status" -eq 0
```

- [ ] **3. Run both modes.**

```bash
chmod +x apps/mac/scripts/ui-check.sh
apps/mac/scripts/ui-check.sh
apps/mac/scripts/ui-check.sh scale
```

Expected: `PASS UI select line close reopen anchor` twice; `timings.json` with `listSeconds` and `openSeconds` at or under `scaleSeconds` (1) in scale mode (the store alone measured 0.84 s and 0.50 s on the owner's M3 in plan 2; the list render is on top). If the list misses 1 s, apply the index note in Task 3 step 3 and rerun; record the numbers in `docs/platforms/mac.md`.

- [ ] **4. Owner quiet measurement.** With the window closed and no recording, the 10-minute `top` interval of plan 2's procedure, repeated three times; the expectation is the plan-2 baseline within 20 %. A regression names the timer in the pull request and is fixed before the merge.

- [ ] **5. Docs.** `docs/platforms/mac.md`: a "The UI check" section (arguments, what it does, the artifacts `tree.txt`, `window.png`, `timings.json`, the scale mode and its measured numbers, that it uses the same report writer as the capture check), and the main-window, note-page, island, menu-bar, shortcut and launch-at-login sections already written in Tasks 3–8 reviewed for current state. `docs/development/hardware-tests.md`: one row for the UI check (owner permissions, no input) and one for the quiet measurement with the window closed. Update the scope lines with the new paths. `python3 tools/delia.py docs --write`.

```bash
python3 tools/delia.py check
apps/mac/scripts/check-all.sh
git add apps/mac shared/config/mac-capture-checks.json docs
git commit -m "Check the Mac UI without desktop input"
```

- [ ] **6. Remove the completed plan.** Remove only `plans/2026-11-06-phase-1-mac-app.md` and its line in `plans/README.md`; keep every other plan. The checks run on the staged removal, not before it.

```bash
git rm plans/2026-11-06-phase-1-mac-app.md
python3 tools/delia.py docs --write && git add plans/README.md docs/README.md
python3 tools/delia.py check && apps/mac/scripts/check-all.sh && git diff --cached --check
git commit -m "Remove the completed Mac app plan"
```

The final host inventory in `check-capture-controller.py`: every `apps/mac/App/**/*.swift` except `DeliaApp.swift`, `SingleInstance.swift` and `UIRunCheck.swift`, every `apps/mac/AppTests/*.swift` (`HostRuntime.swift` among them), and under `shared/`: `config/recording.json`, `config/setup.json`, `config/presence.json`, `config/shortcuts.json`, `brand/tokens/delia-colours.json` and the three mascot SVGs. That is the inventory the scratch build compiled and ran, task by task.

- [ ] **7. Pull request, merge and delete the branch.** The pull request body carries the check-all output, the UI check PASS lines and timings, the owner's island, clean-account and quiet results. After review:

```bash
git push -u origin mac/phase-1-app
gh pr create --base main --head mac/phase-1-app --title "Mac Phase 1: the app" --body-file _prive/capture/pr-body.md
git switch main && git pull --ff-only
git merge --no-ff --no-commit mac/phase-1-app
python3 tools/delia.py check && apps/mac/scripts/check-all.sh && git diff --cached --check
git commit -m "Merge Mac app"
git push origin main
git branch -d mac/phase-1-app
git push origin --delete mac/phase-1-app
git branch --list mac/phase-1-app; git ls-remote --heads origin mac/phase-1-app; git status --short
```

Expected: both checks exit 0 on the merge tree; the merge commit has two parents; the last three commands print nothing. If `main` advanced incompatibly, merge `main` into the branch with `--no-commit`, run both checks, then repeat; never force-push.

- [ ] **8. Report.** The merged SHA, the check outputs, the UI check timings, the owner's hands-on results, and anything left open; an open required gate means no merge and no plan removal.
