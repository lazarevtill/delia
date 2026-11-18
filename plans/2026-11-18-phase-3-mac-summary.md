# Phase 3 on the Mac: summary and follow-ups

**Goal:** a ready note on the Mac gets a summary and one-click follow-ups, on a click only, written by Apple's on-device model unless the user chose another engine, with the user's notes as the backbone (the owner, 2026-11-18: "continue with phase 3 summary on the mac"; auto mode: build, review, merge without asking).

**Spec:** `docs/specs/summary.md` R1 to R22 with `shared/fixtures/summary/` and `shared/config/summary.json`; `docs/specs/collections.md` R4; `docs/specs/marks.md` R3; `docs/specs/note.md` R4; `docs/specs/playback.md` R2. The design is `plans/delia-mac-design.md` §10 (phase 3) and §12 item 8. Windows' plan is `plans/2026-11-17-phase-3-windows-summary.md`.

## Global constraints

- **Only on a click:** a summary, a follow-up, a tick, the engine check and a mail draft. Nothing is sent or written by itself (AGENTS.md anti-goals).
- **What leaves the Mac:** with `apple`, nothing. With another engine: the title, My notes, the transcript and, for a follow-up, the summary, to the address shown before the click, and nothing else. A Mac request has no `Attendees` or `Agenda` part and a mail draft has no recipients until phase 4.
- **Idle:** no timer and no poll. A run that waits for Apple's model reads a stream of its state (`Observations { model.availability }`), and the state again when Delia becomes active; both end with the run.
- **Keys:** only in the login Keychain. Never in `settings.json`, a log, an error, a fixture or a view.
- **The log:** the event, the failure's code, the status and the duration; never an address, a model name, a key, an engine's message or note text.
- **Users are not technical:** one card with one button for a problem; no error code and no engine's message on the note page; every control has a VoiceOver label.
- **Plain words:** Delia's own labels and sentences pass `shared/config/plain-language.json` as the UI check reads it: no "model", no lower-case code with a hyphen, one sentence a text. An answer's text, a field's value (an address, an AI's name such as `claude-opus-5-5`) and an engine's message are external content: each carries an accessibility identifier that starts with `external.`, which the UI check skips. `UIRunCheckTests` tests both ways.
- **Strings** through the catalog, in `en`, `ru` and `es`. A Windows key the Mac uses gains `mac` in `platforms`; a Mac key is added only where the words differ.
- **No new dependency:** FoundationModels, NaturalLanguage, Security and URLSession are system frameworks.
- **Tests:** each names its rule (`spec: summary R<n>`). No test calls a real engine, the real Keychain or real audio. The wire is tested against `loopback.py` on `127.0.0.1`; the runner and the UI check take the send and the model as injected fakes and open no socket.
- **The App tests' host:** `check-all.sh` runs only the App sources, tests and config files that `apps/mac/scripts/check-capture-controller.py` lists, with `apps/mac/AppTests/HostRuntime.swift` as their runtime. Each stage adds its entries to both, and its "Done when" names how many new App tests the output shows ran.
- **Checks before each pull request:** `apps/mac/scripts/check-all.sh` and `apps/mac/scripts/ui-check.sh`, run by the controller under its lock.

## Rulings (the controller's, binding)

1. **In scope:** the engines, the engine check, the summary and the follow-ups (List actions, Follow-up email), ticks, the user's templates and the default template, Open in mail app, times that open the transcript (R22, not Ask's), the export with the summary (R17) and a collection's template (collections R4). **Out:** the local MCP server (its own plan, next), Ask about one call, and anything with people or an agenda (phase 4).
2. **`apple` is a Mac engine and the Mac's default** when `summaryEngine` is not set. It is `SystemLanguageModel`, never `PrivateCloudComputeLanguageModel`. Unavailable, the note says why with one button where one helps. Nothing moves to another engine without the user choosing it. Its limits live in `shared/config/summary-mac.json`, never in `summary.json`'s presets, which Windows reads. The seven presets stay, with R4 to R13 as written.
3. **No MLX.** Ollama and LM Studio cover local models.
4. **Keys:** a generic password, service `summary-<engine>.<identifier of app.json>`, account the host it was saved for. A save deletes every item of the service, then adds; never `SecItemUpdate`. The window learns only whether one is saved for the host shown.
5. **Network** as the Mac webhook sends: an ephemeral `URLSession`, no redirect followed, connect and whole-request bounds and `maxAnswerBytes` from config.
6. **Four stages,** each its own branch, pull request and merge: 1a and 1b in parallel, then 2, then 3. 1a and 1b share one file, `check-capture-controller.py`; 1b merges main after 1a lands.
7. **Owner checks,** not agent runs: a live summary with Apple's model and one with a local Ollama.
8. **Long calls, a Mac rule under R3, for every engine:** when R3's last request does not fit (`tooLong` from `summaryFinal`), the parts' notes are read in parts again. Each note is a unit, never cut, packed by the same `partShare` rule. Each part goes with `prompt.partSystem` and the user text `Title: <title>`, a blank line, the Mac label `labels.notesPart` of `summary-mac.json` and its notes. The answers become the notes the last request takes. At most `mergeRounds` rounds (3); a round whose notes are not shorter than its input stops with `tooLong`. `request.json` is replayed as it is: the pure R3 still says `tooLong`.
9. **A run waits for Apple's model:** `off` and `downloading` both keep the admitted run `waiting`, with the card of the current state and Cancel; it goes on when the state is `ready`. Only `unsupportedMac` fails at once.
10. **No answer cap:** `AppleTextModel` never sets `maximumResponseTokens`. `responseTokens` is only the room kept for the answer. Too long before generating is `tooLong`; the context running out while generating is `cut`, and nothing is saved.
11. **Taken at the click:** a run takes the engine, its destination and the My notes editor's edit count synchronously, before any `await`. A change of Settings after it changes nothing of the run; typing after it drops the answer as `changed`. A Cancel that was taken always wins.
12. **Where Summary shows:** on a ready note with transcript lines or with My notes that hold text, drafts included.

## Evidence: what Apple's model offers (Xcode 27.2, `MacOSX27.2.sdk`, macOS 27.2.1, read 2026-11-18)

From `FoundationModels.swiftmodule/arm64e-apple-macos.swiftinterface` and a probe that generates nothing:

- **Context:** `SystemLanguageModel.contextSize` is back-deployed: 4096 before macOS 27, the model's own from 27. This Mac says 8192 (`variant.displayName` "AFM 3 Core Advanced"). The context holds the instructions, the prompt and the answer.
- **Counting:** `tokenCount(for:)` exists from macOS 26.4 only. Delia's target is 26.0, so the character limit is the rule and the count is a guard.
- **Measured with `tokenCount`:** 6,000 characters of transcript lines are 1,850 tokens in Russian (3.2 characters a token), 1,531 in English, 1,576 in Spanish and 3,133 in Japanese (1.9). The system text is at most 215 tokens (`general`); `partSystem` is 125.
- **Languages:** `supportedLanguages` here has English, Spanish, German, French, Italian, Portuguese, Dutch, Danish, Norwegian, Swedish, Turkish, Vietnamese, Japanese, Korean and Chinese. **Russian is not there:** `supportsLocale(Locale(identifier: "ru_RU"))` is false.
- **Availability:** `.available` or `.unavailable(.deviceNotEligible | .appleIntelligenceNotEnabled | .modelNotReady)`. The model is `Observable`.
- **Options:** `GenerationOptions(samplingMode:temperature:maximumResponseTokens:)`. An answer that reaches `maximumResponseTokens` ends without an error, and only macOS 27 has `Response.usage` to see it, so Delia sets none.
- **Not frozen:** `UnavailableReason` and `LanguageModelError` can gain cases.
- **Errors:** `LanguageModelSession.GenerationError` on 26 (`exceededContextWindowSize`, `assetsUnavailable`, `guardrailViolation`, `unsupportedLanguageOrLocale`, `rateLimited`, `concurrentRequests`, `refusal`); from 27 also `LanguageModelError` (`contextSizeExceeded`, `guardrailViolation`, `refusal`, `unsupportedLanguageOrLocale`, `rateLimited`, `timeout`), `SystemLanguageModel.Error.assetsUnavailable` and `LanguageModelSession.Error.concurrentRequests`. `Response.usage` exists from 27.

**The limit:** `maxRequestChars` 5000 for a context of 4096 tokens, with 1200 tokens (`responseTokens`) kept free for the answer, as room only (ruling 10). At 4096: 215 (system) + 1,542 (5,000 Russian characters) + 1,200 = 2,957, so 28 % of the context is spare for Russian, and Japanese fits too (215 + 2,611 + 1,200 = 4,026). A larger context scales it by whole multiples: 10000 at 8192.

## Stage 1a, `mac/summary-core`: the rules, the files, the send, the keys

No view and no setting. Runs in parallel with 1b; the one file both edit is `check-capture-controller.py`.

1. **The request (R1 to R3)** in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Summary.swift`:
   - `SummaryLine(speaker:startMs:text:)`, `SummaryNote(title:people:agenda:myNotes:lines:summary:)`, `SummaryPrompt` (`system`, `partSystem`, `labels`, decoded from `prompt`), `EngineRequest(system:user:)`.
   - `enum SummaryRequestError: String, Error { case nothing, tooLong }`.
   - `enum SummaryPlan { case single(EngineRequest), parts([EngineRequest]) }`.
   - `func summaryPlan(_ note: SummaryNote, instructions: String, prompt: SummaryPrompt, maxRequestChars: Int, partShare: Double) throws(SummaryRequestError) -> SummaryPlan`.
   - `func summaryFinal(_ note: SummaryNote, instructions: String, prompt: SummaryPrompt, answers: [String], maxRequestChars: Int) throws(SummaryRequestError) -> EngineRequest`.
   - Characters are Unicode scalars. My notes are trimmed by the export's own rule in `Markdown.swift`, made one shared function.
   - The packer is one function over units, `func packed(_ units: [String], maxChars: Int) -> [[String]]`; `summaryPlan` gives it lines.
   - Ruling 8: `func mergeRequests(title: String, notes: [String], prompt: SummaryPrompt, label: String, maxRequestChars: Int, partShare: Double) -> [EngineRequest]`, which gives `packed` the notes.
2. **The wire (R4 to R7, R12)** in `DeliaCore/SummaryWire.swift`:
   - `enum EngineProtocol: String, Codable { case anthropic, openai }`; `SummaryConfig`, decoding `summary.json` whole (`presets`, `anthropic`, `openai`, `partShare`, `detailChars`, `requestSeconds`, `maxAnswerBytes`, `mailto`, `customTemplates`, `check`, `prompt`).
   - `enum EngineURLError: String, Error { case invalid, scheme, userinfo, query, insecure }`; `func engineBase(_ text: String) -> Result<String, EngineURLError>`, with `isLocalHost` of `Webhook.swift`.
   - `func editedBase(before: String, typed: String) -> Result<(base: String, dropKey: Bool), EngineURLError>`.
   - `struct WireRequest { url: String; headers: [String: String]; body: Data }`; `func wireRequest(_ request: EngineRequest, engine: EngineProtocol, base: String, model: String, key: String?, config: SummaryConfig) -> WireRequest`.
   - `enum EngineFailure: String, Error { case refused, cut, empty, invalid, redirect, unauthorized, notFound, rateLimited, server, rejected, timeout, tooLarge, network, insecure }`.
   - `func engineAnswer(status: Int, body: Data, engine: EngineProtocol, key: String?, detailChars: Int) -> Result<String, (EngineFailure, detail: String?)>` (a small error struct `EngineRefusal(failure:detail:)`).
3. **The answer's text (R16, R18, R21, R22)** in `DeliaCore/SummaryText.swift`:
   - `func summaryBlocks(_ text: String) -> [SummaryBlock]`: headings (three levels at most), paragraphs, bulleted and numbered lists, tasks with their number and tick, and runs of plain, bold, emphasis, code and time (`ms`). A tag, a link and an image stay text. Whitespace as JavaScript's `\s`.
   - `func ticked(_ text: String, task: Int, checked: Bool) -> String?` (nil for `noTask`).
   - `func timeParts(_ text: String) -> [SummaryRun]`; `func lineForTime(_ ms: Int64, shown: [NoteLine]) -> NoteLine?` (the last line started by the end of that second, else the first).
   - `func mailDraft(_ text: String, people: [String], subjectLabels: [String], maxChars: Int) -> (url: String, cut: Bool)`.
4. **The files (R10, R11, R19, R20)** in `DeliaCore/SummaryFile.swift`:
   - `SummaryAnswer(text:template:preset:model:createdMs:)` (`template` nil for a follow-up), `SummaryFile(summary:followUps:)` with `static func parse(_ data: Data) -> SummaryFile?`, `static func version(_ data: Data) -> Int?`, `func encoded() -> Data?` (nil for a file R10 refuses; version 2 exactly when an id holds a digit).
   - `UserTemplate(id:name:instructions:)`, `Templates(next:templates:)` with `parse`, `version`, `encoded()`, `TemplateLimits`, `enum TemplateChange { case add(name:instructions:), edit(id:name:instructions:), delete(id:) }`, `enum TemplateError: String, Error { case name, nameLong, nameTaken, instructions, instructionsLong, full, missing, newer, unreadable }`, `func changed(_ change: TemplateChange, limits: TemplateLimits) throws(TemplateError) -> Templates`.
   - `func startTemplate(builtIn: [String], custom: [String], saved: String?, collection: String?, default: String?) -> String`.
5. **The export (R17)** in `DeliaCore/Markdown.swift`: `ExportLabels.summary`, and `markdownExport(…, summary: String? = nil, marks:)` puts `## <summary>` after My notes and before Highlights, its headings moved down as R17 says. `export.summary` gains `mac`, and `apps/mac/App/Export.swift` passes `S.exportSummary()` in its labels, so the app builds; it passes no summary until stage 3.
6. **The stores** in `apps/mac/Packages/DeliaKit/Sources/DeliaStore/`:
   - `NoteStore.swift`, beside the marks: `enum SummaryRead { case file(SummaryFile), newer }`; `enum SummarySlot { case summary, followUp(String) }`; `enum SummaryStoreError: Error { case changed, newer, answerChanged, noTask, invalid }`.
   - `func summary(_ id: String) throws -> SummaryRead`. A file it cannot read is renamed to `summary.json.bad`; a rename that fails throws, so nothing writes over the file.
   - `func saveAnswer(_ id: String, slot: SummarySlot, answer: SummaryAnswer, readWith note: StoredNote, edits: Int, gate: EditGate) throws -> SummaryFile`. In one turn of the actor, inside `gate.ifUnchanged(id, edits)`, it loads the note, refuses `changed` unless the edit count is the one taken and the note is ready with the same title, My notes, speakers and lines, and writes whole. `EditGate` (`DeliaStore/EditGate.swift`, a `Mutex` of counts: `bump`, `count`, `ifUnchanged`) is what typing bumps, so no edit lands between the check and the write.
   - `func tick(_ id: String, slot: SummarySlot, createdMs: Int64, task: Int, checked: Bool) throws -> SummaryFile`.
   - `TemplatesStore.swift`: an actor as `CollectionsStore` is, `init(dir:limits:atomicWrite:)`, `func read() throws -> TemplatesRead` (`.templates(Templates)` or `.newer`), `func change(_ change: TemplateChange) throws -> Templates`.
7. **The send (R8)** in `apps/mac/Packages/DeliaKit/Sources/DeliaNet/Engine.swift`, built as `postWebhook` is:
   - `struct EngineLimits { connectSeconds: Double; requestSeconds: Double; maxAnswerBytes: Int }`; `enum EngineSendError: String, Error { case timeout, tooLarge, network }`.
   - `func postEngine(_ url: URL, headers: [String: String], body: Data, userAgent: String, limits: EngineLimits, direct: Bool) async -> Result<(status: Int, body: Data), EngineSendError>`.
   - The connect bound ends at the first `didSendBodyData`, and its timer is a parameter a test can hold. The whole request is bounded by one deadline, not each read. A cancelled task cancels the session at once.
   - `Tests/DeliaNetTests/loopback.py` gains `engine-ok`, `engine-moved`, `engine-slow`, `engine-large` and `engine-401`.
8. **The keys (R9 as the Mac keeps them)** in `apps/mac/App/SummaryKeys.swift`: `func summaryKeys(engine: String, identifier: String, synthetic: Bool) -> WebhookKeys`, which is `WebhookKeys.keychain(service: "summary-\(engine).\(identifier)")`, or `.memory()` in a check launch; and `func summaryKey(_ keys: WebhookKeys, host: String) throws -> String?`, the key only when it was saved for `host`. `WebhookKeys` is used as it is: its `address` is the key. A key is saved trimmed; an empty one deletes.
9. **Tests,** each fixture read whole and `#expect(!cases.isEmpty)`:
   - `DeliaCoreTests/SummaryTests.swift`: `request.json` (`spec: summary R1`, `R2`, `R3`), `protocol.json` requests and responses (`R4`, `R5`, `R6`), `url.json` (`R7`), `engine.json` (`R12`). Its own cases for `packed` and `mergeRequests` (`R3`): notes packed whole, a note longer than a part alone, the label and the title in each request.
   - `DeliaCoreTests/SummaryTextTests.swift`: `tick.json`, with the rewrite and the count of tasks `summaryBlocks` reads (`R18`); `times.json` (`R22`); `mailto.json` (`R21`); the cases of Windows' `markdown.test.ts` for a tag, a link, an image and a fourth-level heading (`R16`).
   - `DeliaCoreTests/SummaryFileTests.swift`: `file/valid/` byte for byte, `file/invalid/` each refused, `file/newer.json` (`R10`, `R11`); `templates.json` `files`, `changes` and `starts`, the `collection` cases included (`R19`, `R20`, `spec: collections R4`).
   - `DeliaCoreTests/ExportTests.swift`: every case of `summary/export/` byte for byte (`R17`). `MarksTests.swift` replays the marks export with its summary section, no longer taken out.
   - `DeliaStoreTests/SummaryStoreTests.swift`: a save and a read; a `.bad` set aside; a rename that fails leaves the file and throws; `newer.json` never written over; a save after the title, My notes or a line changed is `changed` and leaves the earlier file (`R14`); a tick of an answer written again is `answerChanged` (`R18`). `TemplatesStoreTests.swift` the same for `templates.json` (`R19`).
   - `DeliaNetTests/EnginePostTests.swift`: the body and the headers as sent, the status and the body back; a 302 is never followed; the deadline; the connect bound, with its timer fired before any body byte is sent, is `timeout`; an answer over `maxAnswerBytes`; a closed port (`R8`).
   - `AppTests/SummaryKeysTests.swift`, four tests with `MemoryKeychain`: a save replaces an item another app made; an empty key removes; `summaryKey` gives the key for its host; and gives none for another host (`R9`, `R12`).
10. **The host:** `check-capture-controller.py` gains `apps/mac/App/SummaryKeys.swift` and `apps/mac/AppTests/SummaryKeysTests.swift`. `HostRuntime.swift` needs nothing yet.
11. **Shared data and docs, same commits:** `shared/fixtures/pending.json` loses `summary`'s `mac`. `docs/specs/summary.md`: the scope line, the intro and the Fixtures line name the Mac; a `Mac:` Code entry for each task above; a Mac line under R9 for the Keychain, and one under R3 for ruling 8. `docs/specs/marks.md`: the Mac's fixture note. `docs/architecture/storage.md`: the Mac's `summary.json`, `summary.json.bad` and `templates.json`. `docs/architecture/privacy.md`: the Keychain items `summary-<engine>.cloud.lazarev.delia`.

**Done when:** every file of `shared/fixtures/summary/` is replayed by a Mac test, `python tools/delia.py check` passes with `summary` off the Mac's pending list, and `check-all.sh` passes with 4 new App tests in its output.

## Stage 1b, `mac/summary-apple`: Apple's model behind one protocol

1. **`shared/config/summary-mac.json`:** `{"apple": {"contextTokens": 4096, "maxRequestChars": 5000, "responseTokens": 1200, "settingsUrl": "x-apple.systempreferences:com.apple.Siri-Settings.extension", "settingsPath": "System Settings › Apple Intelligence & Siri"}, "mergeRounds": 3, "labels": {"notesPart": "Notes on the transcript, part {0} of {1}:"}}`. The pane's address is checked on the Mac in this stage by `open`, and corrected here if this macOS names it otherwise.
2. **The protocol** in `apps/mac/App/TextModel.swift`. Stage 2 joins on these names:
   - `enum TextModelState: Equatable, Sendable { case ready, off, downloading, unsupportedMac }`.
   - `enum TextModelFailure: String, Error, Sendable { case off, downloading, unsupportedMac, unsupportedLanguage, tooLong, instructionsTooLong, refused, cut, empty, busy, failed }`.
   - `protocol TextModel: Sendable { var state: TextModelState { get }; var states: AsyncStream<TextModelState> { get }; var maxRequestChars: Int { get }; func answer(system: String, user: String) async -> Result<String, TextModelFailure> }`.
   - `states` yields each state after it changed and ends when its reader is cancelled.
3. **`AppleTextModel`** in `apps/mac/App/AppleTextModel.swift`, the only file that imports FoundationModels:
   - `SystemLanguageModel.default`; a new `LanguageModelSession(model:instructions:)` for each request, so no request sees another's text; no `maximumResponseTokens`, on any macOS (ruling 10).
   - `state` from `availability`: `.appleIntelligenceNotEnabled` is `off`, `.modelNotReady` is `downloading`, `.deviceNotEligible` and a reason this version does not know are `unsupportedMac`. `states` is built on `Observations { model.availability }`, which yields after the change; never on `withObservationTracking`, whose `onChange` runs before it.
   - `maxRequestChars` is the config's, times `contextSize / contextTokens` in whole numbers, at least once.
   - Before it generates, the language, inside `answer`: `NLLanguageRecognizer.dominantLanguage(for:)` of the user text; a language `supportsLocale` refuses is `unsupportedLanguage`, and one it cannot tell goes on.
   - Before it generates, from macOS 26.4: `tokenCount` of the instructions plus `responseTokens` over `contextSize` is `instructionsTooLong`, a template of the user's that is too long; with the prompt's count added and over, it is `tooLong`.
   - Errors: the context exceeded while generating is `cut`; a guardrail violation and a refusal are `refused`; an unsupported language is `unsupportedLanguage`; unavailable assets are `downloading`; rate limited and concurrent requests are `busy`; any other, one this version does not know included, is `failed`. A blank answer is `empty`. A cancelled task stops the generation.
   - It never names `PrivateCloudComputeLanguageModel`; `python tools/delia.py check` or a test greps the Mac sources for that name and fails on one.
4. **`FakeTextModel`** in the same `TextModel.swift`, for tests and check launches: a state a test changes, which `states` then yields, and scripted answers by request, which may be held.
5. **Tests** in `apps/mac/AppTests/TextModelTests.swift`, six, of `TextModel` only, so the stage builds without 1a: the scaling of `maxRequestChars` at 4096, 8192 and a size under 4096; each availability reason's state; each error's failure, built from the SDK's own error values, a context error while generating being `cut` (`spec: summary R6`); the instructions alone too long, and with the prompt too long (`R3`); the fake's `states` yields each change and ends when cancelled; no Mac source file names Private Cloud Compute.
6. **The host:** after merging main with 1a, `check-capture-controller.py` gains `apps/mac/App/TextModel.swift`, `apps/mac/App/AppleTextModel.swift`, `apps/mac/AppTests/TextModelTests.swift` and `shared/config/summary-mac.json`.
7. **Docs, same commits:** `docs/platforms/mac.md` gains "Apple's on-device model": the evidence above and the config table. `docs/architecture/dependencies.md` lists FoundationModels and NaturalLanguage where it lists system frameworks.

**Done when:** `TextModel`, `TextModelState`, `TextModelFailure`, `AppleTextModel` and `FakeTextModel` are on main with those names, and `check-all.sh` passes with 6 new App tests in its output.

## Stage 2, `mac/summary-engines`: the runner and Settings (after 1a and 1b are on main)

1. **Settings' fields (R12, R20)** in `apps/mac/App/AppSettings.swift`: `summaryEngine: String?` (nil is `apple`), `summaryEngines: [String: EngineSetting]` (`baseUrl`, `model`, each optional) and `summaryTemplate: String?`. An id the file holds that no config names reads as nil, never a file set aside; `apple` sends nothing, so that moves nothing off the Mac.
2. **The engines** in `apps/mac/App/SummaryEngines.swift`, `@MainActor @Observable final class SummaryEngines`:
   - `struct EngineView { id, base, model, endpoint: String; host: String?; needsKey, keySaved, onDevice: Bool }`; `var chosen: EngineView`; `var list: [EngineView]` (`apple` first, then the seven presets).
   - `func choose(_ id: String) async`, `func save(base: String, model: String) async -> Bool`, `func saveKey(_ typed: String, base: String, model: String) async -> Bool`, `func removeKey() async`, `func check(base: String, model: String) async`, with `var message` and `var busy` as `WebhookController` has them. Saves take turns, and Quit waits for them (`SettingsWork`).
   - A change of the address to another host deletes the key first; a key that cannot be deleted refuses the change. Save key and Check save the address and model shown first (R16). Choosing another engine empties a key typed but not saved: the typed key is the view's state, keyed by the engine's id.
   - `func snapshot() -> Result<EngineSnapshot, SummaryProblem>`, synchronous: `.apple(any TextModel)` or `.server(id, protocol, base, model, host, needsKey, maxRequestChars)`, with the base taken again by R7.
   - `func key(for snapshot: EngineSnapshot) async -> Result<String?, SummaryProblem>`: `summaryKey` for the snapshot's host, with `noKey` and `keyHost` (R12).
3. **One failure for the pages** in `apps/mac/App/SummaryProblem.swift`: `enum SummaryProblem: Equatable { case engine(EngineFailure, detail: String?), send(EngineSendError), model(TextModelFailure), request(SummaryRequestError), url(EngineURLError), noKey, keyHost, keychain, template, running, changed, answerChanged, gone, newer, unsaved }`, with `var code: String` for the log and `var words: (text: String, fix: SummaryFix?)`, `enum SummaryFix { case appleSettings, settings }`.
4. **The runner (R13 to R15)** in `apps/mac/App/SummaryRunner.swift`, `@MainActor @Observable final class SummaryRunner`:
   - `enum SummaryJob: Equatable { case summary(template: String), followUp(String) }`; `enum RunPhase { case waiting(TextModelState), writing(part: Int, of: Int) }`.
   - `private(set) var running: [String: (job: SummaryJob, phase: RunPhase)]`, `private(set) var problems: [String: SummaryProblem]`, `private(set) var saved: [String: Int]` (counts each save and tick, so a page reads the file again).
   - `func write(_ id: String, template: String)`, `func followUp(_ id: String, _ followUp: String)`, `func cancel(_ id: String)`.
   - `func tick(_ id: String, slot: SummarySlot, createdMs: Int64, task: Int, checked: Bool) async -> SummaryProblem?`: the store's `answerChanged` and `noTask` are `answerChanged`, its `newer` is `newer`. The page shows it beside that answer; it never goes into `problems`.
   - `var send: @Sendable (URL, [String: String], Data, EngineLimits, Bool) async -> Result<(status: Int, body: Data), EngineSendError>`, `postEngine` unless a test or a check launch holds it.
   - **Admission (ruling 11):** `write` and `followUp` take `SummaryEngines.snapshot()` and `gate.count(id)` before any `await`. `NoteSaver.typed` calls `gate.bump(id)` for each change typed into a note; the count is never reset. A bump waits while a save writes `summary.json`, a few milliseconds.
   - **A run:** the My notes typed are saved first (`unsaved` when they cannot be); the note is read; the key is read for the snapshot; R1 to R3's requests go in order, then ruling 8's rounds while the last request is `tooLong`.
   - **Waiting (ruling 9):** with `apple` in `off` or `downloading`, the phase is `waiting` with that state. The run reads `states`, and the state again on `NSApplication.didBecomeActiveNotification`; it goes on at `ready` and fails at `unsupportedMac`.
   - **The save:** in one synchronous stretch on the main actor the run checks `Task.isCancelled` and that `gate.count(id)` is still the count taken, and sets its saving flag; then `NoteStore.saveAnswer` with that count, which checks it again under the gate. Typing since the click, or a note changed on disk, is `changed`, and the earlier summary stays. Apple's answers are saved with `preset` `apple` and `model` `""`; the file's version follows R10 from the whole file.
   - One run a note (`running`). Cancel cancels the task, which cancels the request or the generation at once, and nothing is saved; `cancel` reads the saving flag, and once it is set, Cancel is not taken.
   - The reason of a run that wrote nothing stays in `problems` until the note's next run. The log gets its code alone, and a finished run's duration.
5. **Settings › Summaries** in `apps/mac/App/Pages/SummarySettings.swift`, a `Section` in `SettingsPage.swift` after Webhook:
   - "Written by": Apple Intelligence, then the seven. With `apple`: one line, "Apple Intelligence writes summaries on this Mac, and nothing is sent.", its state when it is not ready in the words the note page's card uses, and Check.
   - With another: Address, the AI's name, "Requests go to …", the key as a `SecureField` that never shows a saved key, "A key is saved for this address." or "No key saved.", Save key, Remove key and Check. While an action waits, the fields are disabled.
   - Check shows the engine's one word, or why not in one plain sentence; an engine's own message shows under it as its own text, here only. The address, the AI's name, the endpoint, the engine's word and its message are marked `external.`.
6. **Settings › Templates** in `apps/mac/App/Pages/TemplateSettings.swift`, with `apps/mac/App/NoteTemplates.swift` (`@MainActor @Observable final class NoteTemplates`, as `NoteCollections` is: `read`, `unreadable`, `message`, `load()`, `change(_:)`, `var all: [(id: String, name: String)]`, `func instructions(_ id: String) -> String?`): the three built in, the user's own with Edit and Delete (which asks first), Add template with a name and instructions, and Default template (`summaryTemplate`, saved before it is taken).
7. **Strings:** `mac` joins the Windows keys that pass the plain-words rule (`summary.engine.*`, `summary.base-url`, `summary.key*`, `summary.endpoint`, `summary.check*`, `summary.settings.heading`, `summary.templates.*`, `summary.template.*` and the `summary.error.*` and `summary.url.*` of one sentence). New Mac keys, each in `en`, `ru` and `es`, where Windows' words fail it or do not fit:
   - `summary.engine.apple` "Apple Intelligence"; `summary.apple.stays` "Apple Intelligence writes summaries on this Mac, and nothing is sent."; `summary.settings.detail-mac` (no people, no agenda); `summary.model-mac` "AI to use"; `summary.template.one-on-one-mac` "One on one"; `summary.keychain` "Delia couldn't save or read the key in your Keychain; try again.".
   - One sentence each for `summary.error.redirect`, `not-found`, `rate-limited`, `server`, `no-key`, `key-host`, `changed`, `answer-changed`, `summary.url.query` and `summary.templates.delete-confirm`, as `…-mac` keys.
   - `summary.apple.off` "Apple Intelligence is turned off on this Mac, and Delia will write the summary once it is on." with `summary.apple.open-settings` "Open Apple Intelligence settings"; `summary.apple.downloading` "Apple Intelligence is still getting ready, and Delia will write the summary when it is."; `summary.apple.unsupported-mac` "This Mac can't run Apple Intelligence."; `summary.apple.language` "Apple Intelligence can't write in this call's language yet."; `summary.apple.too-long` "This call is too long for Apple Intelligence."; `summary.apple.template-long` "This template is too long for Apple Intelligence."; `summary.apple.busy`, `summary.apple.failed`; `summary.choose-other` "Choose another in Settings"; `summary.unsaved-mac` "Delia couldn't save My notes, so no summary was written.".
   - `welcome.private` is corrected, as a webhook or a remote engine can now be chosen: "Your recordings never leave this Mac.".
   - Each key lands with the code that first uses it, as the strings check refuses a Mac key no Swift file uses.
8. **Wiring** in `apps/mac/App/DeliaApp.swift`: `summary.json` and `summary-mac.json` read from the bundle at launch (a bad one is `checkConfiguration`); `AppRuntime.engines`, `.templates`, `.summaries`; a check launch gets `FakeTextModel`, memory keys and a held `send`.
   - **The host:** `HostRuntime.swift` gains the same three services, built on `FakeTextModel`, memory keys and a held `send`. `check-capture-controller.py` gains `shared/config/summary.json`, the App files `SummaryEngines.swift`, `SummaryProblem.swift`, `SummaryRunner.swift`, `NoteTemplates.swift`, `Pages/SummarySettings.swift` and `Pages/TemplateSettings.swift`, and the tests `SummaryRunnerTests.swift`, `SummaryEnginesTests.swift`, `TemplatesTests.swift` and `AppleModelLongCallTests.swift`.
9. **Tests:**
   - `AppTests/SummaryRunnerTests.swift`, 17 tests (`R14` unless named):
     1. a second run is `running`;
     2. Cancel while the send is held saves nothing, and the next run works;
     3. a fake send that ignores cancellation and answers after Cancel: nothing is saved;
     4. a note changed on disk while the send is held is `changed`, and the earlier summary stays;
     5. typing while the send is held, with the answer back before the autosave delay ends, is `changed`;
     6. Settings changes the engine during the My notes flush: the run goes to the engine shown at the click (`R16`);
     7. a transcript over the limit sends R3's parts in order and saves one summary (`R3`);
     8. an hour-long synthetic transcript on the fake model gives one summary through a merge round (`R3`);
     9. a transcript whose notes never shrink is `tooLong` within `mergeRounds` (`R3`);
     10. a follow-up carries the summary and leaves the others (`R15`);
     11. off, then downloading, then ready: the run writes;
     12. downloading, then off: the phase shows `off` and the run keeps waiting;
     13. Cancel ends the wait, and `unsupportedMac` fails at once;
     14. an engine that never answers ends at the deadline, and the next run works (`R8`);
     15. the problem stays until the note's next run;
     16. a tick of an answer written again, and of a task that is not there, is `answerChanged`, the file unchanged and `problems` untouched (`R18`);
     17. Apple's answer is saved with `preset` `apple` and `model` `""` (`R10`).
   - `AppTests/SummaryEnginesTests.swift`, 9 tests: nothing chosen, and an unknown id, are `apple`; a base R7 refuses is refused; a new host drops the key first, and a failed delete refuses the change (`R12`); `noKey` and `keyHost` send nothing (`R12`); Save key saves the address shown first (`R16`); a key pasted for one engine, then another engine chosen, then Save key: nothing is saved for the second (`R16`); the endpoint shown is the one sent to; the check sends only `check.system` and `check.user` (`R13`); a key with spaces and a line break is saved trimmed (`R9`).
   - `AppTests/AppSettingsTests.swift`, 1 more: the three fields round-trip, and a file without them reads (`R12`, `R20`). `AppTests/TemplatesTests.swift`, 3: changes in turn, a refusal's words, the default of a deleted template (`R19`, `R20`). `AppTests/UIRunCheckTests.swift`, 2 more: a text marked `external.` is skipped, and the same text unmarked fails.
   - `AppTests/AppleModelLongCallTests.swift`, one opt-in test, marked `.enabled(if: environment["DELIA_MODEL_TESTS"] == "1", "runs Apple's on-device model; DELIA_MODEL_TESTS=1")`: a synthetic English transcript of 54,000 characters through the runner's requests on `AppleTextModel`; it prints the parts, the rounds, the time and whether it fit. The controller runs it once, no implementer does; it touches no audio and no desktop input. Its result goes into `docs/platforms/mac.md`, and one that does not fit is a finding, not a stop.
   - The UI check opens Settings and reads Summaries and Templates; its screenshots join `docs/platforms/mac.md`'s screens.
10. **Docs, same commits:** `docs/specs/summary.md` (What the user sees on the Mac; Mac lines under R6 for `cut`, R12, R13, R14, R19 and R20; the settings table gains `summary-mac.json`; Code). `docs/architecture/privacy.md`: the summary request and the engine check on the Mac, and that `apple` sends nothing. `docs/architecture/storage.md`: the three settings. `docs/platforms/mac.md`: Settings, the two owner checks as PENDING rows, and the long-call measurement. `docs/development/hardware-tests.md` lists `DELIA_MODEL_TESTS`. `AGENTS.md`: the intro sentence, as stage 3 makes it true, is changed in stage 3.

**Done when:** in a check launch, Settings chooses an engine, saves and removes a key, runs Check against the fakes and edits templates, and `check-all.sh` passes with 32 new App tests in its output and the opt-in one skipped.

## Stage 3, `mac/summary-note`: the note page

1. **Summary under My notes** in `apps/mac/App/Pages/SummaryView.swift`, shown by `NotePage.swift` for a ready note with transcript lines or with My notes that hold text, drafts included (ruling 12):
   - The template picker (`startTemplate`, following its start until the user chooses, R16), Write summary or Write again, and under it "Written on this Mac, and nothing is sent." for `apple`, else `summary.sends-mac` "Sends the title, your notes and the transcript to {0}.".
   - While it runs: "Writing…", the part of a long call, and Cancel. While it waits for Apple's model: the card of the state now, `summary.apple.off` with its button, which opens `settingsUrl` through `NSWorkspace`, or `summary.apple.downloading`, and Cancel.
   - A problem is one card: one sentence and at most one button. `unsupportedLanguage`, `unsupportedMac`, `tooLong`, `instructionsTooLong`, `noKey`, `keyHost` and an engine's failure open Delia's Settings. No code and no engine's message here.
   - **The latest read (R16):** the page's file comes from `apps/mac/App/NoteSummary.swift`, `@MainActor @Observable final class NoteSummary` with `func open(_ id: String)` and `private(set) var read: (id: String, file: SummaryRead)?`. Each read carries the note's id and a generation; a result older than the latest read, or of another note, is dropped. It reads again when `SummaryRunner.saved[id]` changes.
   - A summary file a newer Delia wrote: `summary.error.newer`, and nothing to click. A saved summary and answers show whatever the engine's state.
2. **The text (R16)** in `apps/mac/App/Pages/SummaryText.swift`: `summaryBlocks` drawn as SwiftUI views, never `AttributedString(markdown:)` and never a link, each text marked `external.`. Copy puts the saved text on the pasteboard.
3. **Ticks (R18):** a task's row is a `Toggle` in the checkbox style, labelled with its plain text, and its times are sibling buttons after it, never inside the label. Its click awaits `SummaryRunner.tick`; a refusal shows beside that answer; the box shows what is saved.
4. **Follow-ups (R15, R21):** List actions and Follow-up email under the summary, each answer with Copy; the email with Open in mail app, `mailDraft` with no people, opened by `NSWorkspace.shared.open` only when it starts with `mailto:` and is within `mailto.maxChars`; a draft cut puts the whole text on the pasteboard and says so (`summary.open-mail.long`).
5. **Times (R22):** a time is a button, "Show {0} in the transcript". It opens the transcript, scrolls to `lineForTime` of the lines shown (fillers hidden as the setting says), marks the line and, while the recording is loaded, plays from its start, as `HighlightsView.show` does; that function moves to `NotePage` so both use it.
6. **The export (R17)** in `apps/mac/App/Export.swift`: `ExportSnapshot.summary` from `NoteStore.summary`; a file that cannot be read stops the export with the Mac's own `note.export.failed`; a newer one exports as before.
7. **A collection's template (collections R4):** `CollectionsSettings.swift` gains the picker "Summary template" (`CollectionChange.template`); the note's picker starts at it.
8. **The webhook and the search take the summary:**
   - `apps/mac/App/Webhook.swift`: `WebhookController.body` sends the saved summary (webhook R2). `note.webhook.sends` and `note.webhook.sends-slack` name the summary, in `en`, `ru` and `es`, so the question still names all that goes. `docs/specs/webhook.md`'s Mac line.
   - `DeliaCore/Search.swift`: `Search.fields(_ note: StoredNote, summary: String?)` (search R1). `NoteStore` gains `nonisolated func readSummary(_ id: String) -> String?`, which reads the file and never renames one. `apps/mac/App/NoteSearch.swift` drops its cache of a note when `SummaryRunner.saved[id]` changes and searches again. `docs/specs/search.md`'s Mac line.
9. **Strings:** `mac` joins `summary.heading`, `summary.write`, `summary.rewrite`, `summary.cancel`, `summary.writing`, `summary.template`, `summary.follow-up.actions`, `summary.follow-up.email`, `summary.copy`, `summary.copied`, `summary.open-mail`, `summary.open-mail.long`, `summary.time-show`, `settings.collections-template` and `settings.collections-template-default`. New Mac keys: `summary.sends-mac`, `summary.stays-mac` "Written on this Mac, and nothing is sent.", `summary.writing-part` "Writing part {0} of {1}…". The two webhook keys change.
10. **The host:** `check-capture-controller.py` gains the App files `NoteSummary.swift`, `Pages/SummaryView.swift` and `Pages/SummaryText.swift` and the test `SummaryViewTests.swift`; `HostRuntime.swift` gains `NoteSummary`.
11. **Tests:**
   - `AppTests/SummaryViewTests.swift`, 14 tests, the page in a window of the test process as `TranscriptViewRenderTests` does:
     1. the picker's start and its follow (`R16`, `R20`, `spec: collections R4`);
     2. the line under Write summary for `apple` and for a host;
     3. a draft with My notes only shows Summary, and one with neither does not (`R1`);
     4. each problem's card has one sentence and at most one button;
     5. the waiting card follows the state, off then downloading;
     6. a tag, a link and an image an answer holds are text, and nothing is clickable but tasks and times (`R16`);
     7. a tick rewrites one box and Copy carries it (`R18`);
     8. a refused tick shows beside its answer and the box stays (`R18`);
     9. a click on a task's time shows the line and ticks nothing (`R22`);
     10. a time scrolls to the line and plays only while audio is kept (`R22`);
     11. a mail draft is `mailto:` and has no recipient (`R21`);
     12. an opening read that answers after a save, and after a tick, does not bring the earlier answer back (`R16`);
     13. an opening read of the note shown before does not show on the next note (`R16`);
     14. every control has an accessibility label.
   - `AppTests/NotePageTests.swift`, 2 more: the export with a summary before Highlights, and stopped by an unreadable file (`R17`). `AppTests/WebhookSendTests.swift`, 1 more: the summary goes, and the question names it. `AppTests/NoteSearchTests.swift`, 2 more: a word of the summary finds the note; a summary saved after a search is found by the next, and an unreadable file is not renamed.
   - The UI check, against the fakes: a synthetic ready note, Write summary, the summary on screen, a tick, List actions, Follow-up email, a time, and a second note whose model is `off`, with its card; every text of Delia's own passes the plain-words rule, and the answers, of two sentences each, are skipped as external; screenshots in light and dark.
12. **Docs, same commits:** `docs/specs/summary.md` (Mac lines under R16, R17, R18, R21 and R22; Code), `docs/development/strings.md` (what the plain-words rule skips), `docs/specs/collections.md`, `marks.md`, `note.md`, `webhook.md` and `search.md` (their "no summary yet" lines), `docs/platforms/mac.md` (the note page, the UI check's steps, the screens), `plans/2026-11-17-mac-bluedot-parity.md` (the templates, mailto and times rows done), and `AGENTS.md`'s intro: the Mac writes a note's summary on a click too, on the Mac itself unless the user chose another engine.

**Done when:** in a check launch a ready note gets a summary, ticks, both follow-ups, a mail draft and times that open the transcript; the export holds the summary; and both checks pass, with 19 new App tests in `check-all.sh`'s output.

## Review focus

The five inputs a real user is most likely to hit that no fixture names:

- **A Russian call with nothing chosen.** Apple's model does not write Russian on this macOS. The note says so in one sentence with "Choose another in Settings", before anything is generated, and nothing moves to another engine. Pinned by the error test of `TextModelTests` (stage 1b) and test 4 of `SummaryViewTests` (stage 3).
- **An hour-long call on Apple's model.** It is read in parts of at most 80 % of 5,000 or 10,000 characters; when the parts' notes do not fit the last request they are read in parts again, three rounds at most (ruling 8), and a call that still does not fit says it is too long for Apple Intelligence and offers Settings, never a cut transcript. Pinned by tests 8 and 9 of `SummaryRunnerTests` (stage 2). How a real hour fares is the controller's one run of the opt-in test, written into `docs/platforms/mac.md`.
- **Apple Intelligence off, or still downloading, at the first click.** The run waits without a timer, with the card of the state now (off: its button opens Apple Intelligence's settings) and Cancel, and writes when the model is ready, also after the user comes back from System Settings. Pinned by tests 11 to 13 of `SummaryRunnerTests` (stage 2) and the UI check's `off` note (stage 3).
- **A key pasted with spaces or a line break, and an address pasted with a trailing slash, `/v1` or `/chat/completions`.** The key is saved trimmed and never shown back; the address is taken as R7 writes it, and "Requests go to …" shows the endpoint before the first send. Pinned by the trimmed-key and the endpoint tests of `SummaryEnginesTests` (stage 2).
- **Typing in My notes, or Transcribe Again, while a summary is written.** The answer is dropped, also when the typing is not saved yet, the earlier summary stays, and the note says to write it again. Record never waits for a summary. Pinned by the `changed` test of `SummaryStoreTests` (stage 1a) and tests 4 and 5 of `SummaryRunnerTests` (stage 2).

## Done when

- All four stages are merged, `summary` is off the Mac's entry in `shared/fixtures/pending.json`, and `apps/mac/scripts/check-all.sh` and the UI check pass on main.
- `docs/specs/summary.md`, `docs/platforms/mac.md`, `docs/architecture/privacy.md`, `docs/architecture/storage.md` and `AGENTS.md` describe the Mac as it is.
- The owner's two checks, a live summary with Apple's model and one with a local Ollama, are PENDING rows in `docs/platforms/mac.md` (Owner checks), with the hour-long call and the Russian call named in the first.
- This plan is deleted once the phase lands; the local MCP server has its own plan.
