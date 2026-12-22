// The automatic summary's queue on the Mac (docs/specs/summary.md R24 to R26): a note saved ready with consent in effect is
// sorted, summarised and named by itself, one at a time, over a stand-in model, a recorded `send` and a stand-in microphone;
// no timer, and a recording, Cancel, the Trash, the switch, Settings and Quit each win. One test at a time, as each builds a
// whole runtime.
import AppKit
import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import Testing

/// The queue over `runtime`, wired as the app wires it: Settings' moves, a template's change, the recording's start and end, and
/// the call detection sees (recording R45); open unless `open` is false, as after the launch's reads.
@MainActor func autoQueue(_ runtime: AppRuntime, keeps: Bool = true, open: Bool = true, templates: NoteTemplates? = nil,
                          collections: NoteCollections? = nil) -> SummaryAuto {
    let transcription = runtime.transcription
    let auto = SummaryAuto(runner: runtime.summaries, engines: runtime.engines, templates: templates ?? runtime.templates,
                           collections: collections ?? runtime.collections, store: runtime.recording.store, settings: runtime.appSettings,
                           call: { transcription.callOn },
                           retries: runtime.engines.config.autoRetries, keeps: keeps)
    runtime.engines.moved = { [weak auto] in auto?.settingsMoved(stops: $0) }
    runtime.templates.changed = { [engines = runtime.engines] in engines.pauseMoved() }
    let ended = runtime.recording.didBecomeIdle, starting = runtime.recording.willStart
    runtime.recording.willStart = { [weak auto] in starting?(); auto?.callStarts() }
    runtime.recording.didBecomeIdle = { [weak auto] in ended?(); auto?.callEnded() }
    connectCall(runtime.detection, transcription: transcription, coordinator: transcription.coordinator, auto: auto, onThisMac: runtime.onThisMac)
    if open { auto.open() }
    return auto
}
/// A meeting app's call as detection sees it (recording R45), on the host's microphone watch, clock and timer: the first listed
/// app holds the microphone until `sustainSeconds` pass.
@MainActor func startCall(_ runtime: AppRuntime) async throws {
    let detection = runtime.detection, clock = runtime.detectionClock
    detection.follow(true)
    runtime.microphoneWatch.tell?([detection.rules.apps[0].processes[0]])
    try await waitUntil { detection.wakeAt == clock.ms + detection.rules.sustainMs && runtime.detectionSleeper.asleep.count == 1 }
    clock.ms += detection.rules.sustainMs; runtime.detectionSleeper.wakeAll()
    try await waitUntil { detection.inCall && runtime.transcription.callOn }
}
/// The call's app lets go of the microphone until `graceSeconds` pass, which ends the call.
@MainActor func endCall(_ runtime: AppRuntime) async throws {
    let detection = runtime.detection, clock = runtime.detectionClock
    runtime.microphoneWatch.tell?([])
    try await waitUntil { detection.wakeAt == clock.ms + detection.rules.graceMs && runtime.detectionSleeper.asleep.count == 1 }
    clock.ms += detection.rules.graceMs; runtime.detectionSleeper.wakeAll()
    try await waitUntil { !detection.inCall && !runtime.transcription.callOn }
}
/// Note `note` saved ready by a run and published: its ticket before the ready save, then its publication with its sorting.
@MainActor func madeReady(_ auto: SummaryAuto, _ note: StoredNote, sorted: Task<Bool, Never> = Task { true }) {
    auto.ticket(note.header.id); auto.ready(note, sorted: sorted)
}
/// A sorting held until the test opens `gate`.
func heldSorting(_ gate: AsyncGate) -> Task<Bool, Never> { Task { await gate.wait(); return true } }
@MainActor private func title(_ runtime: AppRuntime, _ id: String) async throws -> String { try await runtime.recording.store.load(id).header.title }
@MainActor private func summary(_ runtime: AppRuntime, _ id: String) async throws -> SummaryAnswer? {
    guard case .file(let file) = try await runtime.recording.store.summary(id) else { return nil }
    return file.summary
}
/// Waits until the queue has nothing being admitted or written.
@MainActor private func settled(_ auto: SummaryAuto, line: Int = #line) async throws { try await waitUntil(line: line) { auto.current == nil } }
/// A server on the user's network, its switch turned on.
@MainActor private func elsewhere(_ runtime: AppRuntime) async throws {
    await runtime.engines.choose("ollama")
    #expect(await runtime.engines.save("ollama", base: "http://192.168.1.5:11434/v1", model: "llama3"))
    #expect(await runtime.engines.setAuto("ollama", on: true))
}
/// A server engine at `base` chosen, its address saved and its switch turned on.
@MainActor private func server(_ runtime: AppRuntime, _ base: String) async throws {
    await runtime.engines.choose("ollama")
    #expect(await runtime.engines.save("ollama", base: base, model: "llama3"))
    #expect(await runtime.engines.setAuto("ollama", on: true))
}
/// The notes Apple's model still owes, as the settings hold them.
@MainActor private func owed(_ runtime: AppRuntime) -> [String] { runtime.appSettings.value.summaryAutoWaiting }
/// The notes Apple's model still owes, as `settings.json` in `dir` holds them; nil for none written.
private func savedOwed(_ dir: DataDir) -> [String]? {
    (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.root.appending(path: "settings.json"))) as? [String: Any])?["summaryAutoWaiting"] as? [String]
}
/// A note whose user text names it, so a request says which note it is for.
@MainActor private func named(_ runtime: AppRuntime, _ text: String, own: Bool = true) async throws -> StoredNote {
    try await autoNote(runtime, own: own, lines: [text])
}
/// Apple's model whose `states` give only the state read first, as a model that changed while Delia was not in front, and
/// count how far a reader got: `consumed` once it took that first state, `waits` once it asked for the next.
private final class QuietModel: GuidedNotes {
    let inner = FakeTextModel(), consumed = Shared(0), waits = Shared(0)
    var engine: String { inner.engine }
    var state: TextModelState { inner.state }
    var states: AsyncStream<TextModelState> {
        let first = Shared(true), inner = inner, consumed = consumed, waits = waits
        return AsyncStream(unfolding: {
            if first.value { first.value = false; consumed.value += 1; return inner.state }
            waits.value += 1
            try? await Task.sleep(for: .seconds(3600)) // until the reader is cancelled
            return nil
        })
    }
    var maxRequestChars: Int { inner.maxRequestChars }
    func answer(system: String, user: String) async -> Result<String, TextModelFailure> { await inner.answer(system: system, user: user) }
    func notes(system: String, user: String, maxPoints: Int, notes: [String]?) async -> Result<[NotePoint], TextModelFailure> {
        await inner.notes(system: system, user: user, maxPoints: maxPoints, notes: notes)
    }
}

@Suite(.serialized) @MainActor struct SummaryAutoTests {
    // MARK: R24

    // spec: summary R24: a note made ready is sorted first, then summarised, then named, with no click
    @Test(.timeLimit(.minutes(1))) func aNoteThatBecomesReadyIsSortedThenSummarisedThenNamed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), sorting = AsyncGate()
        let note = try await autoNote(runtime), id = note.header.id
        madeReady(auto, note, sorted: heldSorting(sorting))
        #expect(auto.current == id && runtime.summaries.running[id] == nil && model.requests.isEmpty)
        await sorting.open()
        try await waitUntil { runtime.summaries.saved[id] == 1 }
        try await settled(auto)
        let got0 = try await title(runtime, id)
        #expect(try await summary(runtime, id)?.text == "Summary." && got0 == "Release planning")
        #expect(runtime.summaries.written[id] == nil && runtime.summaries.problems[id] == nil)
    }

    // spec: summary R24 collections R4: the automatic summary takes the template of the note's collection
    @Test(.timeLimit(.minutes(1))) func itTakesItsCollectionsTemplate() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: titling()), auto = autoQueue(runtime), collections = runtime.collections
        let note = try await autoNote(runtime), id = note.header.id
        #expect(await collections.change(.add(name: "Standups")).value)
        let collection = try #require(collections.list.first).id
        #expect(await collections.change(.template(id: collection, template: "standup")).value)
        #expect(await collections.change(.move(note: id, collection: collection)).value)
        madeReady(auto, note)
        try await waitUntil { runtime.summaries.saved[id] == 1 }
        #expect(try await summary(runtime, id)?.template == "standup")
    }

    // spec: summary R24: notes run one at a time, in the order they became ready
    @Test(.timeLimit(.minutes(1))) func notesRunOneAtATimeInOrder() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let notes = try await [named(runtime, "First call."), named(runtime, "Second call."), named(runtime, "Third call.")]
        model.hold()
        for note in notes { madeReady(auto, note) }
        try await waitUntil { model.requests.count == 1 }
        #expect(auto.current == notes[0].header.id && auto.waiting == notes.dropFirst().map(\.header.id))
        model.release()
        try await waitUntil { notes.allSatisfy { runtime.summaries.saved[$0.header.id] == 1 } }
        try await settled(auto)
        let summaries = model.requests.filter { !$0.system.hasPrefix("You name meetings") }.map(\.user)
        #expect(summaries.count == 3 && zip(summaries, ["First", "Second", "Third"]).allSatisfy { $0.contains($1) })
    }

    // spec: summary R24: a note that was ready before is never queued, on the host's own queue as the app wires it: not by the
    // listing, not by the queue opening, and not by a later publication of it that is no run's ready save
    @Test(.timeLimit(.minutes(1))) func aNoteReadyAtLaunchIsNeverQueued() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = runtime.auto
        let id = try await autoNote(runtime).header.id
        auto.begin()
        await runtime.library.reload()
        auto.open()
        runtime.saver.typed(id: id, text: "typed after the launch") // a ready note published again, by its My notes' save
        await runtime.saver.flush()
        auto.callEnded()
        for _ in 0..<200 { await Task.yield() }
        #expect(auto.current == nil && auto.waiting.isEmpty && model.requests.isEmpty && runtime.summaries.running[id] == nil)
    }

    // spec: summary R24 R20 collections R4: in the launch's own order (`openAfterLaunchReads`), a note made ready while the notes'
    // listing, the templates' read and the collections' read are each still held waits for all three, then takes the template its
    // saved collection names, a template of the user's
    @Test(.timeLimit(.minutes(1))) func aNoteReadyDuringTheLaunchsReadsWaitsForThemAndTakesTheSavedTemplate() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let listing = AsyncGate(), templatesHeld = AsyncGate(), collectionsHeld = AsyncGate(), model = titling()
        let runtime = try AppRuntime(dir: dir, list: { store in await listing.wait(); return try await store.list() }, reconcileModels: false,
                                     textModel: model)
        let note = try await autoNote(runtime), id = note.header.id, config = runtime.engines.config
        // What an earlier launch saved: a template of the user's, and a collection that names it and holds the note.
        let custom = TemplatesStore(dir: dir, limits: config.customTemplates)
        _ = try await custom.change(.add(name: "Deals", instructions: "List the deal's next steps."))
        let limits = runtime.collections.limits, saved = CollectionsStore(dir: dir, limits: limits)
        _ = try await saved.change(.add(name: "Deals"))
        _ = try await saved.change(.template(id: "collection-1", template: "custom-1"))
        _ = try await saved.change(.move(note: id, collection: "collection-1"))
        // This launch's reads of them, each held; the runner and the queue share the templates, as in the app.
        let templatesRead = Task { await templatesHeld.wait(); return await runtime.templates.load().value }
        let collectionsRead = Task { await collectionsHeld.wait(); return await runtime.collections.load().value }
        let auto = autoQueue(runtime, open: false)
        let opening = Task { await openAfterLaunchReads(auto, listing: { await runtime.library.reload() }, reads: [templatesRead, collectionsRead]) }
        madeReady(auto, note)
        for gate in [listing, templatesHeld, collectionsHeld] {
            for _ in 0..<100 { await Task.yield() }
            #expect(auto.current == nil && model.requests.isEmpty, "a read is still held")
            await gate.open()
        }
        await opening.value
        try await waitUntil { runtime.summaries.saved[id] == 1 }
        #expect(try await summary(runtime, id)?.template == "custom-1")
    }

    // spec: summary R24: nothing starts while a recording runs with an engine on this Mac, and the queue goes on at its end
    @Test(.timeLimit(.minutes(1))) func nothingStartsWhileARecordingRunsWithAnEngineOnThisMac() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        soundingRecording(runtime)
        runtime.recording.record(); try await waitUntil { runtime.recording.state == .recording }
        let note = try await autoNote(runtime)
        madeReady(auto, note)
        #expect(auto.waiting == [note.header.id] && auto.current == nil && model.requests.isEmpty)
        runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
        try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
    }

    // spec: summary R24: a recording that starts stops the run, and its note goes first again
    @Test(.timeLimit(.minutes(1))) func aRecordingThatStartsStopsTheRunAndItsNoteGoesFirstAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        model.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { model.requests.count == 1 }
        soundingRecording(runtime)
        runtime.recording.record()
        try await waitUntil { auto.current == nil && auto.waiting == [first.header.id, second.header.id] }
        try await waitUntil { runtime.recording.state == .recording }
        model.release()
        runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
        try await waitUntil { runtime.summaries.saved[second.header.id] == 1 }
        let summaries = model.requests.filter { !$0.system.hasPrefix("You name meetings") }.map(\.user)
        #expect(summaries.count == 3 && summaries[1].contains("First") && summaries[2].contains("Second"))
    }

    // spec: summary R24: a recording that starts while the summary saves keeps it, asks no title, and a start that then fails
    // brings no title back
    @Test(.timeLimit(.minutes(1))) func aRecordingThatStartsWhileTheSummarySavesKeepsItAndAFailedStartRevivesNoTitle() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = Shared(true), held = Shared(false), release = DispatchSemaphore(value: 0), model = titling()
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
            if holding.value, url.lastPathComponent == "summary.json" { held.value = true; release.wait() }
            try writeAtomic(data, to: url)
        }, textModel: model)
        let auto = autoQueue(runtime), note = try await autoNote(runtime), id = note.header.id
        madeReady(auto, note)
        try await waitUntil { held.value }
        runtime.recording.allowed = { [] } // no source opens: the start is undone
        runtime.recording.record()
        holding.value = false; release.signal()
        try await waitUntil { runtime.recording.state == .idle && runtime.summaries.saved[id] == 1 }
        try await settled(auto)
        let got0 = try await title(runtime, id)
        #expect(try await summary(runtime, id)?.text == "Summary." && got0 == note.header.title)
        #expect(model.requests.count == 1 && auto.waiting.isEmpty)
    }

    // spec: summary R24: a note waiting for its automatic run says what holds it: the notes before it, or a call while its
    // engine writes on this Mac; the note being written says nothing, and nor does any once the queue is done
    @Test(.timeLimit(.minutes(1))) func aWaitingNoteSaysWhatHoldsIt() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        defer { runtime.detection.follow(false) }
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        let a = first.header.id, b = second.header.id
        model.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { model.requests.count == 1 }
        #expect(auto.current == a && auto.wait(a) == nil && auto.wait(b) == .queue)
        try await startCall(runtime)
        try await waitUntil { auto.current == nil && auto.waiting == [a, b] }
        #expect(auto.wait(a) == .call && auto.wait(b) == .call)
        model.release()
        try await endCall(runtime)
        try await waitUntil { runtime.summaries.saved[b] == 1 }
        try await settled(auto)
        #expect(auto.wait(a) == nil && auto.wait(b) == nil)
    }

    // spec: summary R24: while Apple's model cannot write yet, no waiting note says a wait of R24's, a call or not
    @Test(.timeLimit(.minutes(1))) func notesHeldByTheModelSayNoWait() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(state: .off), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        defer { runtime.detection.follow(false) }
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        let a = first.header.id, b = second.header.id
        madeReady(auto, first); madeReady(auto, second)
        #expect(auto.waiting == [a, b] && auto.current == nil && auto.wait(a) == nil && auto.wait(b) == nil)
        try await startCall(runtime)
        #expect(auto.wait(a) == nil && auto.wait(b) == nil)
        model.set(.downloading)
        #expect(auto.wait(a) == nil && auto.wait(b) == nil)
        try await endCall(runtime)
        model.set(.ready)
        try await waitUntil { runtime.summaries.saved[a] == 1 && runtime.summaries.saved[b] == 1 }
    }

    // spec: summary R24: Quit closes the queue, so no note says it waits any more
    @Test(.timeLimit(.minutes(1))) func closingEmptiesTheQueueSoNoNoteSaysItWaits() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        model.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { model.requests.count == 1 }
        #expect(auto.wait(second.header.id) == .queue)
        auto.close()
        #expect(auto.waiting.isEmpty && auto.wait(second.header.id) == nil)
        model.release()
        try await settled(auto)
    }

    // spec: summary R24: a note queued again behind its own run, which is stopping, has no note before it
    @Test(.timeLimit(.minutes(1))) func aNoteQueuedBehindItsOwnStoppingRunSaysNoWait() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let note = try await autoNote(runtime), id = note.header.id
        model.hold()
        madeReady(auto, note)
        try await waitUntil { model.requests.count == 1 }
        auto.notReady(id, status: .processing) // as Transcribe Again does
        madeReady(auto, note)
        #expect(auto.waiting == [id] && auto.current == id && auto.wait(id) == nil)
        model.release()
        try await waitUntil { runtime.summaries.saved[id] == 1 }
    }

    // spec: summary R24: during a call, a note behind another for an engine on another computer waits for the notes before it,
    // not for the call
    @Test(.timeLimit(.minutes(1))) func aNoteForAnEngineOnAnotherComputerNeverWaitsForTheCall() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        try await elsewhere(runtime)
        let auto = autoQueue(runtime)
        defer { runtime.detection.follow(false) }
        try await startCall(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        engine.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { engine.sent.count == 1 }
        #expect(auto.current == first.header.id && auto.wait(first.header.id) == nil && auto.wait(second.header.id) == .queue)
        engine.release()
        try await waitUntil { runtime.summaries.saved[second.header.id] == 1 }
    }

    // spec: summary R24: an engine on another computer keeps writing during a recording
    @Test(.timeLimit(.minutes(1))) func anEngineOnAnotherComputerKeepsWritingDuringARecording() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        try await elsewhere(runtime)
        let auto = autoQueue(runtime)
        soundingRecording(runtime)
        runtime.recording.record(); try await waitUntil { runtime.recording.state == .recording }
        let note = try await autoNote(runtime)
        madeReady(auto, note)
        try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
        #expect(runtime.recording.state == .recording && !engine.sent.isEmpty)
        runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
    }

    // spec: summary R24 recording R45: nothing starts during a call detection sees with an engine on this Mac, and the queue goes
    // on at the call's end
    @Test(.timeLimit(.minutes(1))) func nothingStartsDuringADetectedCallWithAnEngineOnThisMac() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        defer { runtime.detection.follow(false) }
        try await startCall(runtime)
        let note = try await autoNote(runtime)
        madeReady(auto, note)
        #expect(auto.waiting == [note.header.id] && auto.current == nil && model.requests.isEmpty)
        try await endCall(runtime)
        try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
    }

    // spec: summary R24 recording R45: a call detection sees that starts stops the run, and its note goes first again
    @Test(.timeLimit(.minutes(1))) func aDetectedCallThatStartsStopsTheRunAndItsNoteGoesFirstAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        defer { runtime.detection.follow(false) }
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        model.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { model.requests.count == 1 }
        try await startCall(runtime)
        try await waitUntil { auto.current == nil && auto.waiting == [first.header.id, second.header.id] }
        model.release()
        try await endCall(runtime)
        try await waitUntil { runtime.summaries.saved[second.header.id] == 1 }
        let summaries = model.requests.filter { !$0.system.hasPrefix("You name meetings") }.map(\.user)
        #expect(summaries.count == 3 && summaries[1].contains("First") && summaries[2].contains("Second"))
    }

    // spec: summary R24 recording R45: an engine on another computer keeps writing during a call detection sees
    @Test(.timeLimit(.minutes(1))) func anEngineOnAnotherComputerKeepsWritingDuringADetectedCall() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        try await elsewhere(runtime)
        let auto = autoQueue(runtime)
        defer { runtime.detection.follow(false) }
        try await startCall(runtime)
        let note = try await autoNote(runtime)
        madeReady(auto, note)
        try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
        #expect(runtime.transcription.callOn && !engine.sent.isEmpty)
    }

    // spec: summary R24 recording R45: a remote engine's request already going on when a call detection sees starts is neither
    // stopped nor sent again: it completes, while the call stays on
    @Test(.timeLimit(.minutes(1))) func aRemoteRequestGoingOnWhenADetectedCallStartsCompletes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        try await elsewhere(runtime)
        let auto = autoQueue(runtime), note = try await autoNote(runtime), id = note.header.id
        defer { runtime.detection.follow(false) }
        engine.hold()
        madeReady(auto, note)
        try await waitUntil { engine.sent.count == 1 }
        try await startCall(runtime)
        #expect(auto.current == id)
        engine.release()
        try await waitUntil { runtime.summaries.saved[id] == 1 }
        try await settled(auto)
        let summaries = engine.sent.filter { !String(decoding: $0.body, as: UTF8.self).contains("You name meetings") }
        #expect(runtime.transcription.callOn && summaries.count == 1 && auto.waiting.isEmpty && runtime.summaries.problems[id] == nil)
        #expect(try await summary(runtime, id)?.text == "Summary.")
    }

    // spec: summary R24: a paused recording still holds the queue
    @Test(.timeLimit(.minutes(1))) func aPausedRecordingStillHoldsTheQueue() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        soundingRecording(runtime)
        runtime.recording.record(); try await waitUntil { runtime.recording.state == .recording }
        runtime.recording.pause(); try await waitUntil { runtime.recording.pauseState == .paused }
        let note = try await autoNote(runtime)
        madeReady(auto, note)
        auto.callEnded() // an event of its own: still nothing while paused
        #expect(auto.waiting == [note.header.id] && model.requests.isEmpty)
        runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
        try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
    }

    // spec: summary R24: Transcribe Again stops the run; the note is summarised once it is ready again
    @Test(.timeLimit(.minutes(1))) func transcribeAgainStopsTheRun() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let note = try await autoNote(runtime), id = note.header.id
        model.hold()
        madeReady(auto, note)
        try await waitUntil { model.requests.count == 1 }
        auto.notReady(id, status: .processing)
        try await settled(auto)
        #expect(runtime.summaries.running[id] == nil && auto.waiting.isEmpty)
        model.release()
        madeReady(auto, note)
        try await waitUntil { runtime.summaries.saved[id] == 1 }
    }

    // spec: summary R24 note R17: a note moved to the Trash leaves the queue, and its run stops
    @Test(.timeLimit(.minutes(1))) func aNoteMovedToTheTrashLeavesTheQueue() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        model.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { model.requests.count == 1 }
        auto.trashed(second.header.id)
        #expect(auto.waiting.isEmpty)
        runtime.summaries.forget(first.header.id); auto.trashed(first.header.id) // as the library's Trash does
        try await settled(auto)
        model.release()
        let got0 = try await summary(runtime, first.header.id)
        #expect(model.requests.count == 1 && got0 == nil)
    }

    // spec: summary R24: Cancel on the page stops the run at once and the next note goes
    @Test(.timeLimit(.minutes(1))) func cancelOnThePageWaitsForNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        model.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { model.requests.count == 1 }
        runtime.summaries.cancel(first.header.id)
        #expect(runtime.summaries.running[first.header.id] == nil) // with the model still held
        try await waitUntil { model.requests.count == 2 && auto.current == second.header.id }
        model.release()
        try await waitUntil { runtime.summaries.saved[second.header.id] == 1 }
        #expect(try await summary(runtime, first.header.id) == nil && !auto.waiting.contains(first.header.id))
    }

    // spec: summary R24: a note changed meanwhile runs again, last, at most `autoRetries` times, then says so on its page
    @Test(.timeLimit(.minutes(1))) func aNoteChangedMeanwhileRunsAgainAtMostTheConfigsTimes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let note = try await autoNote(runtime), id = note.header.id, runs = runtime.engines.config.autoRetries + 1
        model.hold()
        madeReady(auto, note)
        for run in 1...runs {
            try await waitUntil { model.requests.count == run }
            runtime.saver.typed(id: id, text: "typed \(run)")
            model.release(); model.hold()
        }
        try await waitUntil { runtime.summaries.problems[id] == .changed }
        try await settled(auto)
        let got0 = try await summary(runtime, id)
        #expect(model.requests.count == runs && auto.waiting.isEmpty && got0 == nil)
        model.release()
    }

    // spec: summary R24 R26: a busy note goes first again and is asked again only at the next admission event; no timer
    @Test(.timeLimit(.minutes(1))) func aBusyNoteGoesFirstAndRunsAtTheNextEventWithNoTimer() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let busy = Shared(true), model = titling(summary: { busy.value ? .failure(.busy) : .success("Summary.") })
        let runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        madeReady(auto, first)
        try await waitUntil { auto.current == nil && auto.waiting == [first.header.id] }
        for _ in 0..<200 { await Task.yield() }
        #expect(model.requests.count == 1 && auto.listening != nil)
        busy.value = false
        madeReady(auto, second) // another note becoming ready
        try await waitUntil { runtime.summaries.saved[second.header.id] == 1 }
        let summaries = model.requests.filter { !$0.system.hasPrefix("You name meetings") }.map(\.user)
        #expect(summaries.count == 3 && summaries[1].contains("First") && summaries[2].contains("Second"))
    }

    // spec: summary R26: a model that stays ready and keeps answering busy is asked once for each later event, never in a loop
    @Test(.timeLimit(.minutes(1))) func aModelThatStaysReadyAndBusySendsNothingMoreUntilALaterEvent() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(summary: { .failure(.busy) }), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let note = try await autoNote(runtime)
        madeReady(auto, note)
        try await waitUntil { auto.current == nil && auto.listening != nil }
        model.set(.ready) // no change: the reading's first value
        for _ in 0..<200 { await Task.yield() }
        #expect(model.requests.count == 1)
        auto.callEnded()
        try await waitUntil { model.requests.count == 2 && auto.current == nil && auto.listening != nil }
        for _ in 0..<200 { await Task.yield() }
        #expect(model.requests.count == 2 && auto.waiting == [note.header.id])
    }

    // spec: summary R26: Delia becoming active admits a busy note
    @Test(.timeLimit(.minutes(1))) func becomingActiveAdmitsABusyNote() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let busy = Shared(true), model = titling(summary: { busy.value ? .failure(.busy) : .success("Summary.") })
        let runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), note = try await autoNote(runtime)
        madeReady(auto, note)
        try await waitUntil { auto.current == nil && auto.listening != nil }
        busy.value = false
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
    }

    // spec: summary R24: a recording that starts while the note is being sorted starts no run, and the note goes first again
    @Test(.timeLimit(.minutes(1))) func aRecordingStartingWhileTheNoteIsBeingSortedStartsNoRunAndTheNoteGoesFirstAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), sorting = AsyncGate()
        let note = try await autoNote(runtime)
        madeReady(auto, note, sorted: heldSorting(sorting))
        soundingRecording(runtime)
        runtime.recording.record(); try await waitUntil { runtime.recording.state == .recording }
        await sorting.open()
        try await waitUntil { auto.current == nil && auto.waiting == [note.header.id] }
        #expect(model.requests.isEmpty)
        runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
        try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
    }

    // spec: summary R24: admission closed while the note is being sorted starts no run
    @Test(.timeLimit(.minutes(1))) func admissionClosedWhileTheNoteIsBeingSortedStartsNoRun() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), sorting = AsyncGate()
        madeReady(auto, try await autoNote(runtime), sorted: heldSorting(sorting))
        auto.close()
        await sorting.open()
        try await settled(auto)
        #expect(model.requests.isEmpty && auto.waiting.isEmpty)
    }

    // spec: summary R24: a recording stops a held model request at once, and only a recording's stop puts the note back
    @Test(.timeLimit(.minutes(1))) func aRecordingStopsAHeldModelRequestAndOnlyItsStopPutsTheNoteBack() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let cancelled = try await named(runtime, "First call."), recorded = try await named(runtime, "Second call.")
        model.hold()
        madeReady(auto, cancelled)
        try await waitUntil { model.requests.count == 1 }
        runtime.summaries.cancel(cancelled.header.id)
        madeReady(auto, recorded)
        try await waitUntil { model.requests.count == 2 && auto.current == recorded.header.id }
        soundingRecording(runtime)
        runtime.recording.record()
        try await waitUntil { auto.current == nil && auto.waiting == [recorded.header.id] } // the model still held
        runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
        model.release()
        try await waitUntil { runtime.summaries.saved[recorded.header.id] == 1 }
        #expect(try await summary(runtime, cancelled.header.id) == nil)
    }

    // spec: summary R24: closing twice is closing once, and nothing is kept after it
    @Test(.timeLimit(.minutes(1))) func closingTwiceIsClosingOnce() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        auto.close(); auto.close()
        madeReady(auto, try await autoNote(runtime))
        #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.isEmpty)
    }

    // spec: summary R24 R14: a user's run of another note is never refused for an automatic one; one of the same note is
    @Test(.timeLimit(.minutes(1))) func aUsersRunOfAnotherNoteIsNeverRefused() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        try await elsewhere(runtime)
        let auto = autoQueue(runtime), automatic = try await named(runtime, "First call."), clicked = try await named(runtime, "Second call.")
        engine.hold()
        madeReady(auto, automatic)
        try await waitUntil { engine.sent.count == 1 }
        #expect(runtime.summaries.write(automatic.header.id, template: "general") == .running)
        #expect(runtime.summaries.write(clicked.header.id, template: "general") == nil)
        engine.release()
        try await waitUntil { runtime.summaries.saved[clicked.header.id] == 1 && runtime.summaries.saved[automatic.header.id] == 1 }
    }

    // spec: summary R24: a check launch keeps nothing until the UI check begins the queue, and nothing after it stops it
    @Test(.timeLimit(.minutes(1))) func aCheckLaunchKeepsNothingUntilBegunAndNothingAfterStop() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime, keeps: false)
        let before = try await autoNote(runtime), during = try await autoNote(runtime), after = try await autoNote(runtime)
        madeReady(auto, before)
        #expect(auto.waiting.isEmpty && auto.current == nil)
        auto.begin()
        madeReady(auto, during)
        try await waitUntil { runtime.summaries.saved[during.header.id] == 1 }
        try await settled(auto)
        auto.stop()
        madeReady(auto, after)
        #expect(auto.waiting.isEmpty && auto.current == nil && runtime.summaries.saved[before.header.id] == nil && runtime.summaries.saved[after.header.id] == nil)
    }

    // spec: summary R24 R26: nothing listens while nothing waits for the model
    @Test(.timeLimit(.minutes(1))) func nothingIsArmedWhileTheQueueIsEmpty() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(state: .off), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        #expect(auto.listening == nil)
        let note = try await autoNote(runtime)
        madeReady(auto, note)
        #expect(auto.listening != nil && auto.waiting == [note.header.id])
        auto.trashed(note.header.id)
        #expect(auto.listening == nil && auto.waiting.isEmpty && auto.current == nil)
    }

    // spec: summary R24: Quit during a request stops it and sends no more
    @Test(.timeLimit(.minutes(1))) func quitDuringARequestSendsNoMore() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        model.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { model.requests.count == 1 }
        auto.close()
        try await settled(auto)
        model.release()
        for _ in 0..<200 { await Task.yield() }
        let got0 = try await summary(runtime, first.header.id)
        #expect(model.requests.count == 1 && got0 == nil)
    }

    // spec: summary R24: Quit during a summary's commit keeps it and asks no title
    @Test(.timeLimit(.minutes(1))) func quitDuringASummaryCommitKeepsItAndAsksNoTitle() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = Shared(true), held = Shared(false), release = DispatchSemaphore(value: 0), model = titling()
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
            if holding.value, url.lastPathComponent == "summary.json" { held.value = true; release.wait() }
            try writeAtomic(data, to: url)
        }, textModel: model)
        let auto = autoQueue(runtime), note = try await autoNote(runtime)
        madeReady(auto, note)
        try await waitUntil { held.value }
        auto.close()
        holding.value = false; release.signal()
        try await settled(auto)
        #expect(try await summary(runtime, note.header.id)?.text == "Summary." && model.requests.count == 1)
        #expect(try await title(runtime, note.header.id) == note.header.title)
    }

    // spec: summary R24 R27: Quit with Delia's name queued writes no title, and Quit does not count it
    @Test(.timeLimit(.minutes(1))) func quitWithARenameQueuedWritesNoTitleAndDoesNotWaitForIt() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), store = runtime.recording.store
        let note = try await autoNote(runtime), other = try await autoNote(runtime, own: false), hold = AsyncGate()
        model.hold()
        madeReady(auto, note)
        try await waitUntil { model.requests.count == 1 }
        let change = runtime.saver.change { await hold.wait(); return try await store.load(other.header.id) }
        model.release()
        try await waitUntil { model.requests.count == 2 }
        auto.close()
        #expect(runtime.saver.changes == 1) // the held change alone: Delia's name is no change Quit waits for
        await hold.open(); _ = await change.value
        try await settled(auto)
        #expect(try await title(runtime, note.header.id) == note.header.title)
    }

    // spec: summary R24: a run the user cancelled, its save waiting behind another write, is not put back by a recording that
    // starts before that save returns
    @Test(.timeLimit(.minutes(1))) func aCancelledRunIsNotRevivedByARecordingThatStartsBeforeItEnds() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = Shared(false), held = Shared(false), release = DispatchSemaphore(value: 0), model = titling()
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
            if holding.value, url.lastPathComponent == "note.json" { holding.value = false; held.value = true; release.wait() }
            try writeAtomic(data, to: url)
        }, textModel: model)
        let auto = autoQueue(runtime), note = try await autoNote(runtime), other = try await autoNote(runtime, own: false), id = note.header.id
        var writing: [String] = []
        runtime.summaries.willWrite = { id, _ in writing.append(id) }
        model.hold()
        madeReady(auto, note)
        try await waitUntil { model.requests.count == 1 }
        holding.value = true
        let busy = Task { try await runtime.recording.store.update(other.header.id) { $0.body.myNotes = "held" } }
        try await waitUntil { held.value }
        model.release()
        try await waitUntil { writing == [id] } // its save is queued behind the held write
        runtime.summaries.cancel(id)
        soundingRecording(runtime)
        runtime.recording.record()
        release.signal(); _ = try await busy.value
        try await waitUntil { runtime.recording.state == .recording && auto.current == nil }
        runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
        for _ in 0..<200 { await Task.yield() }
        #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.count == 1)
    }

    // spec: summary R24: a run the user cancelled, its save waiting behind another write, is not put back when a character typed
    // into My notes after Cancel makes that save come back as changed
    @Test(.timeLimit(.minutes(1))) func aCancelledRunWhoseSaveComesBackChangedIsNotPutBack() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = Shared(false), held = Shared(false), release = DispatchSemaphore(value: 0), model = titling()
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
            if holding.value, url.lastPathComponent == "note.json" { holding.value = false; held.value = true; release.wait() }
            try writeAtomic(data, to: url)
        }, textModel: model)
        let auto = autoQueue(runtime), note = try await autoNote(runtime), other = try await autoNote(runtime, own: false), id = note.header.id
        var writing: [String] = []
        runtime.summaries.willWrite = { id, _ in writing.append(id) }
        model.hold()
        madeReady(auto, note)
        try await waitUntil { model.requests.count == 1 }
        holding.value = true
        let busy = Task { try await runtime.recording.store.update(other.header.id) { $0.body.myNotes = "held" } }
        try await waitUntil { held.value }
        model.release()
        try await waitUntil { writing == [id] } // its save is queued behind the held write
        runtime.summaries.cancel(id)
        runtime.saver.typed(id: id, text: "typed after Cancel")
        release.signal(); _ = try await busy.value
        try await waitUntil { auto.current == nil }
        for _ in 0..<200 { await Task.yield() }
        let got = try await summary(runtime, id)
        #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.count == 1 && got == nil)
        await runtime.saver.flush()
    }

    // spec: summary R24 note R17: a note moved to the Trash, then a recording started in the same turn, is not queued again
    @Test(.timeLimit(.minutes(1))) func aTrashedNoteIsNotRevivedByARecordingStartedRightAfter() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let note = try await autoNote(runtime), id = note.header.id
        model.hold()
        madeReady(auto, note)
        try await waitUntil { model.requests.count == 1 }
        soundingRecording(runtime)
        runtime.summaries.forget(id); auto.trashed(id) // as the library's Trash does
        runtime.recording.record()
        try await waitUntil { runtime.recording.state == .recording && auto.current == nil }
        model.release()
        runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
        for _ in 0..<200 { await Task.yield() }
        #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.count == 1)
    }

    // spec: summary R24 R25: a key saved while the note is sorted stops its admission; a recording that starts before the sorting
    // ends does not make it a recording's stop, so the note is not put back
    @Test(.timeLimit(.minutes(1))) func aKeyChangeDuringTheSortingIsNotTakenForARecordingsStop() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), auto = autoQueue(runtime), sorting = AsyncGate()
        await runtime.engines.choose("ollama")
        madeReady(auto, try await autoNote(runtime), sorted: heldSorting(sorting))
        #expect(await runtime.engines.saveKey("ollama", "k-1", base: "http://localhost:11434/v1", model: ""))
        soundingRecording(runtime)
        runtime.recording.record(); try await waitUntil { runtime.recording.state == .recording }
        await sorting.open()
        try await waitUntil { auto.current == nil }
        runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
        for _ in 0..<200 { await Task.yield() }
        #expect(auto.waiting.isEmpty && engine.sent.isEmpty)
    }

    // spec: summary R26: Apple's model answering off or getting ready while its state still reads ready is asked once for each
    // later admission event, never in a loop
    @Test(.timeLimit(.minutes(1))) func aModelAnsweringOffWhileItReadsReadyIsAskedOncePerEvent() async throws {
        for failure in [TextModelFailure.off, .downloading] {
            let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
            let model = titling(summary: { .failure(failure) }), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
            defer { auto.close() }
            madeReady(auto, try await autoNote(runtime))
            try await waitUntil { model.requests.count >= 1 && auto.current == nil }
            for _ in 0..<200 { await Task.yield() }
            #expect(model.requests.count == 1, "\(failure)")
            auto.callEnded()
            try await waitUntil { model.requests.count >= 2 && auto.current == nil }
            for _ in 0..<200 { await Task.yield() }
            #expect(model.requests.count == 2, "\(failure)")
        }
    }

    // MARK: R24 across a quit

    // spec: summary R24: a note queued for Apple's model is kept in `settings.json`, the next after it in its order; the one
    // being written stays until its run ends, an admission event that changes nothing writes nothing, and none is kept once
    // both are written
    @Test(.timeLimit(.minutes(1))) func notesQueuedForApplesModelAreKeptInOrderUntilWritten() async throws {
        let dir = try launchedBefore(tempDir()); defer { try? FileManager.default.removeItem(at: dir.root) }
        let writes = Shared(0), model = titling()
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { writes.value += 1; try writeAtomic($0, to: $1) }, textModel: model)
        let auto = autoQueue(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        let a = first.header.id, b = second.header.id
        model.hold()
        madeReady(auto, first)
        try await waitUntil { model.requests.count == 1 && savedOwed(dir) == [a] }
        madeReady(auto, second)
        try await waitUntil { savedOwed(dir) == [a, b] }
        auto.callEnded()
        for _ in 0..<200 { await Task.yield() }
        #expect(auto.current == a && owed(runtime) == [a, b] && writes.value == 2)
        model.release()
        try await waitUntil { runtime.summaries.saved[b] == 1 }
        try await settled(auto)
        try await waitUntil { owed(runtime).isEmpty && savedOwed(dir) == nil }
        #expect(writes.value == 4)
    }

    // spec: summary R24: Move to Trash, Transcribe Again, a note published no longer ready and Cancel each take their note off
    // the list
    @Test(.timeLimit(.minutes(1))) func theTrashTranscribeAgainNotReadyAndCancelTakeTheNoteOffTheList() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let notes = try await [named(runtime, "First call."), named(runtime, "Second call."), named(runtime, "Third call."),
                                     named(runtime, "Fourth call."), named(runtime, "Fifth call.")]
        let ids = notes.map(\.header.id)
        model.hold()
        for note in notes { madeReady(auto, note) }
        try await waitUntil { model.requests.count == 1 && savedOwed(dir) == ids }
        runtime.summaries.forget(ids[1]); auto.trashed(ids[1]) // as the library's Trash does
        auto.notReady(ids[2], status: .processing) // as Transcribe Again does
        auto.notReady(ids[3], status: .failed)
        try await waitUntil { savedOwed(dir) == [ids[0], ids[4]] }
        runtime.summaries.cancel(ids[0])
        try await waitUntil { auto.current == ids[4] && savedOwed(dir) == [ids[4]] }
        model.release()
        try await waitUntil { runtime.summaries.saved[ids[4]] == 1 }
        try await settled(auto)
        try await waitUntil { savedOwed(dir) == nil }
    }

    // spec: summary R24 R26: a run that fails takes its note off the list, and a failure that pauses takes the notes waiting
    // behind it too
    @Test(.timeLimit(.minutes(1))) func aFailedRunAndTheNotesAPauseDropsLeaveTheList() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let failure = Shared(TextModelFailure.unsupportedLanguage), model = titling(summary: { .failure(failure.value) })
        let runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let notes = try await [named(runtime, "First call."), named(runtime, "Second call."), named(runtime, "Third call.")]
        let ids = notes.map(\.header.id)
        model.hold()
        for note in notes { madeReady(auto, note) }
        try await waitUntil { model.requests.count == 1 && savedOwed(dir) == ids }
        model.release(); model.hold()
        try await waitUntil { runtime.summaries.problems[ids[0]] == .model(.unsupportedLanguage) && model.requests.count == 2 }
        try await waitUntil { savedOwed(dir) == [ids[1], ids[2]] }
        failure.value = .instructionsTooLong
        model.release()
        try await waitUntil { auto.paused != nil }
        try await settled(auto)
        try await waitUntil { savedOwed(dir) == nil }
        #expect(auto.waiting.isEmpty && model.requests.count == 2)
    }

    // spec: summary R24 recording R45: a run a call stops keeps its note on the list, first, as it keeps its place in the queue
    @Test(.timeLimit(.minutes(1))) func aRunACallStopsKeepsItsNoteOnTheList() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        defer { runtime.detection.follow(false) }
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        let a = first.header.id, b = second.header.id
        model.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { model.requests.count == 1 && savedOwed(dir) == [a, b] }
        try await startCall(runtime)
        try await waitUntil { auto.current == nil && auto.waiting == [a, b] }
        for _ in 0..<200 { await Task.yield() }
        #expect(owed(runtime) == [a, b] && savedOwed(dir) == [a, b])
        model.release()
        try await endCall(runtime)
        try await waitUntil { runtime.summaries.saved[b] == 1 }
        try await settled(auto)
        try await waitUntil { savedOwed(dir) == nil }
    }

    // spec: summary R24: Quit keeps the list as it was; at the next launch, once its reads have ended, with Apple's model the
    // engine and its switch on, those notes wait again, first and in their order, before a note made ready during the reads,
    // and are written
    @Test(.timeLimit(.minutes(1))) func quitKeepsTheListAndTheNextLaunchWritesThoseNotesFirstInOrder() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        let a = first.header.id, b = second.header.id
        model.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { model.requests.count == 1 && savedOwed(dir) == [a, b] }
        auto.close()
        model.release()
        try await settled(auto)
        for _ in 0..<200 { await Task.yield() }
        #expect(savedOwed(dir) == [a, b] && owed(runtime) == [a, b] && model.requests.count == 1)
        // The next launch, over the same folder.
        let next = titling(), relaunched = try summaryRuntime(dir, model: next)
        let third = try await named(relaunched, "Third call."), c = third.header.id
        let again = autoQueue(relaunched, open: false)
        next.hold()
        madeReady(again, third)
        #expect(again.waiting == [a, b, c] && again.current == nil)
        await openAfterLaunchReads(again, listing: { await relaunched.library.reload() }, reads: [])
        #expect(again.current == a && again.waiting == [b, c])
        next.release()
        try await waitUntil { [a, b, c].allSatisfy { relaunched.summaries.saved[$0] == 1 } }
        try await settled(again)
        let summaries = next.requests.filter { !$0.system.hasPrefix("You name meetings") }.map(\.user)
        #expect(summaries.count == 3 && zip(summaries, ["First", "Second", "Third"]).allSatisfy { $0.contains($1) })
        try await waitUntil { savedOwed(dir) == nil }
    }

    // spec: summary R24 R25: at a launch with Apple's model's switch off, or another engine chosen, a server on this Mac
    // included, the listed notes get nothing and the list empties; turning Apple's model back on brings none of them back
    @Test(.timeLimit(.minutes(1))) func aLaunchWithTheSwitchOffOrAnotherEngineEmptiesTheList() async throws {
        for chosen in ["off", "http://localhost:11434/v1", "http://192.168.1.5:11434/v1"] {
            let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
            let model = titling(), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine)
            let ids = try await [autoNote(runtime), autoNote(runtime)].map(\.header.id)
            if chosen == "off" { #expect(await runtime.engines.setAuto(SummaryEngines.apple, on: false)) }
            else { try await server(runtime, chosen) }
            try await runtime.appSettings.update { $0.summaryAutoWaiting = ids }
            let auto = autoQueue(runtime)
            try await waitUntil { savedOwed(dir) == nil }
            if chosen == "off" { #expect(await runtime.engines.setAuto(SummaryEngines.apple, on: true)) }
            else { await runtime.engines.choose(SummaryEngines.apple) }
            auto.callEnded()
            for _ in 0..<200 { await Task.yield() }
            #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.isEmpty && engine.sent.isEmpty, "\(chosen)")
            #expect(owed(runtime).isEmpty && savedOwed(dir) == nil, "\(chosen)")
        }
    }

    // spec: summary R24: at the next launch, a listed note gone, an id that names no note or is no note's id, a note not ready,
    // or one with a summary written by a click meanwhile is skipped when its turn comes, sending nothing, and leaves the list;
    // the note after them is written
    @Test(.timeLimit(.minutes(1))) func aListedNoteGoneNotReadyOrSummarisedIsSkippedAndLeavesTheList() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), store = runtime.recording.store
        let gone = try await named(runtime, "Gone call.").header.id
        _ = try await store.trash(gone)
        let notReady = try await store.create(startMs: Int64.random(in: 1...1_000_000), title: "Call · 11-25 10:02", startLocal: "2026-11-25 10:02", status: .processing).header.id
        let summarised = try await named(runtime, "Summarised call.").header.id
        #expect(runtime.summaries.write(summarised, template: "general") == nil)
        try await waitUntil { runtime.summaries.saved[summarised] == 1 && runtime.summaries.running[summarised] == nil }
        let written = try await named(runtime, "Owed call.").header.id, before = model.requests.count
        try await runtime.appSettings.update { $0.summaryAutoWaiting = [gone, "123456789012345", "not/an id", notReady, summarised, written] }
        let auto = autoQueue(runtime)
        try await waitUntil { runtime.summaries.saved[written] == 1 }
        try await settled(auto)
        try await waitUntil { savedOwed(dir) == nil }
        let asked = model.requests.dropFirst(before).filter { !$0.system.hasPrefix("You name meetings") }.map(\.user)
        #expect(asked.count == 1 && asked[0].contains("Owed") && runtime.summaries.saved[summarised] == 1)
    }

    // spec: summary R24: Cancel takes its note off the list as it is accepted, so a Quit before the cancelled run's task
    // ends leaves the list without it, and a new queue over the same settings queues nothing
    @Test(.timeLimit(.minutes(1))) func cancelThenQuitBeforeTheRunEndsLeavesTheNoteOffTheList() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let note = try await autoNote(runtime), id = note.header.id
        model.hold()
        madeReady(auto, note)
        try await waitUntil { model.requests.count == 1 && savedOwed(dir) == [id] }
        runtime.summaries.cancel(id)
        auto.close() // Quit, in the same turn: the cancelled run's task has not ended
        try await waitUntil { owed(runtime).isEmpty && savedOwed(dir) == nil }
        let next = autoQueue(runtime)
        for _ in 0..<200 { await Task.yield() }
        #expect(next.waiting.isEmpty && next.current == nil && model.requests.count == 1)
        model.release()
    }

    // spec: summary R24 R25 recording R45: a run a call stopped first, while its note was being sorted, leaves the list once
    // a later stop takes its note off, here Apple's switch turned off and on again; a Quit before the run's task ends keeps
    // it off, and a new queue over the same settings queues nothing
    @Test(.timeLimit(.minutes(1))) func aLaterStopAfterACallsStopTakesTheNoteOffTheListBeforeQuit() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), sorting = AsyncGate()
        let note = try await autoNote(runtime), id = note.header.id
        madeReady(auto, note, sorted: heldSorting(sorting))
        try await waitUntil { auto.current == id && savedOwed(dir) == [id] }
        auto.callStarts() // as a recording's start or a call detection sees tells it
        #expect(await runtime.engines.setAuto(SummaryEngines.apple, on: false))
        #expect(await runtime.engines.setAuto(SummaryEngines.apple, on: true))
        auto.close() // Quit, with the run's task still waiting for its sorting
        try await waitUntil { owed(runtime).isEmpty && savedOwed(dir) == nil }
        let next = autoQueue(runtime)
        for _ in 0..<200 { await Task.yield() }
        #expect(next.waiting.isEmpty && next.current == nil && model.requests.isEmpty)
        await sorting.open()
    }

    // spec: summary R24 note R17 recording R45: once Move to Trash stops a run a call stopped first, its note leaves the list at
    // once, and the run's end never puts it back
    @Test(.timeLimit(.minutes(1))) func aRunACallStoppedFirstIsNotPutBackOnceTheTrashStopsIt() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), sorting = AsyncGate()
        let note = try await autoNote(runtime), id = note.header.id
        madeReady(auto, note, sorted: heldSorting(sorting))
        try await waitUntil { auto.current == id && savedOwed(dir) == [id] }
        auto.callStarts()
        runtime.summaries.forget(id); auto.trashed(id) // as the library's Trash does
        try await waitUntil { owed(runtime).isEmpty && savedOwed(dir) == nil }
        await sorting.open()
        try await settled(auto)
        for _ in 0..<200 { await Task.yield() }
        #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.isEmpty && owed(runtime).isEmpty)
    }

    // spec: summary R24 R25: a change of consent after Quit still empties the list Quit left: Apple's switch turned off while
    // Quit waits
    @Test(.timeLimit(.minutes(1))) func aChangeOfConsentAfterQuitStillEmptiesTheList() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let note = try await autoNote(runtime), id = note.header.id
        model.hold()
        madeReady(auto, note)
        try await waitUntil { model.requests.count == 1 && savedOwed(dir) == [id] }
        auto.close()
        for _ in 0..<200 { await Task.yield() }
        #expect(savedOwed(dir) == [id])
        #expect(await runtime.engines.setAuto(SummaryEngines.apple, on: false))
        try await waitUntil { owed(runtime).isEmpty && savedOwed(dir) == nil }
        model.release()
    }

    // spec: summary R24: Quit waits for the list's write asked for just before it: held on the settings worker, it makes Quit
    // wait, and it is on disk when Quit's settle returns
    @Test(.timeLimit(.minutes(1))) func quitWaitsForTheListsWriteAskedForJustBeforeIt() async throws {
        let dir = try launchedBefore(tempDir()); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = Shared(false), held = Shared(false), release = DispatchSemaphore(value: 0), model = titling()
        defer { holding.value = false; release.signal() }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { data, url in
            if holding.value { holding.value = false; held.value = true; release.wait() }
            try writeAtomic(data, to: url)
        }, textModel: model)
        let auto = autoQueue(runtime), note = try await autoNote(runtime), id = note.header.id
        model.hold(); holding.value = true
        madeReady(auto, note) // the list's write is asked for, and held on the settings worker
        auto.close()
        #expect(quitMustWait(runtime), "the list's write is pending")
        var finished = false
        let quitting = Task { let allowed = await settleBeforeQuit(runtime: runtime) { Issue.record("asked about My notes"); return .quitAnyway }; finished = true; return allowed }
        try await waitUntil { held.value }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!finished, "Quit waits while the list is being written")
        release.signal()
        #expect(await quitting.value && finished)
        #expect(savedOwed(dir) == [id] && !quitMustWait(runtime))
        model.release()
    }

    // spec: summary R24 R25: a choice made while the launch's reads still go wins: Apple's switch turned off then on, or another
    // engine chosen then Apple's model again, before the queue opens queues none of the listed notes and empties the list
    @Test(.timeLimit(.minutes(1))) func aChoiceBeforeTheQueueOpensWinsOverTheList() async throws {
        for change in ["switch", "engine"] {
            let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
            let model = titling(), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine)
            let ids = try await [autoNote(runtime), autoNote(runtime)].map(\.header.id)
            try await runtime.appSettings.update { $0.summaryAutoWaiting = ids }
            let auto = autoQueue(runtime, open: false)
            if change == "switch" {
                #expect(await runtime.engines.setAuto(SummaryEngines.apple, on: false))
                #expect(await runtime.engines.setAuto(SummaryEngines.apple, on: true))
            } else {
                try await server(runtime, "http://192.168.1.5:11434/v1")
                await runtime.engines.choose(SummaryEngines.apple)
            }
            auto.open()
            try await waitUntil { savedOwed(dir) == nil }
            for _ in 0..<200 { await Task.yield() }
            #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.isEmpty && engine.sent.isEmpty && owed(runtime).isEmpty, "\(change)")
        }
    }

    // spec: summary R24 R25: during a session, Apple's switch turned off, or another engine chosen, empties the list at once,
    // the note being written included, and turning it back on brings none of them back
    @Test(.timeLimit(.minutes(1))) func theSwitchOffOrAnotherEngineEmptiesTheListDuringASession() async throws {
        for change in ["switch", "engine"] {
            let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
            let model = titling(), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine)
            let auto = autoQueue(runtime)
            let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
            model.hold()
            madeReady(auto, first); madeReady(auto, second)
            try await waitUntil { model.requests.count == 1 && savedOwed(dir) == [first.header.id, second.header.id] }
            if change == "switch" { #expect(await runtime.engines.setAuto(SummaryEngines.apple, on: false)) }
            else { try await server(runtime, "http://192.168.1.5:11434/v1") }
            try await waitUntil { owed(runtime).isEmpty && savedOwed(dir) == nil }
            if change == "switch" { #expect(await runtime.engines.setAuto(SummaryEngines.apple, on: true)) }
            else { await runtime.engines.choose(SummaryEngines.apple) }
            auto.callEnded()
            for _ in 0..<200 { await Task.yield() }
            #expect(auto.waiting.isEmpty && owed(runtime).isEmpty && savedOwed(dir) == nil, "\(change)")
            model.release()
            try await settled(auto)
            #expect(model.requests.count == 1 && engine.sent.isEmpty, "\(change)")
        }
    }

    // spec: summary R24: a Quit before the queue opens keeps the list as it was read, and runs none of it
    @Test(.timeLimit(.minutes(1))) func quitBeforeTheQueueOpensKeepsTheListAsRead() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model)
        let ids = try await [autoNote(runtime), autoNote(runtime)].map(\.header.id)
        try await runtime.appSettings.update { $0.summaryAutoWaiting = ids }
        let auto = autoQueue(runtime, open: false)
        auto.close()
        auto.open()
        for _ in 0..<200 { await Task.yield() }
        #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.isEmpty)
        #expect(owed(runtime) == ids && savedOwed(dir) == ids)
    }

    // spec: summary R24: a repeated id in the file is kept once, in its first place
    @Test(.timeLimit(.minutes(1))) func aRepeatedIdInTheFileIsKeptOnceInItsFirstPlace() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model)
        let a = try await named(runtime, "First call.").header.id, b = try await named(runtime, "Second call.").header.id
        try await runtime.appSettings.update { $0.summaryAutoWaiting = [a, b, a] }
        model.hold()
        let auto = autoQueue(runtime)
        #expect(auto.current == a && auto.waiting == [b])
        try await waitUntil { savedOwed(dir) == [a, b] }
        model.release()
        try await waitUntil { runtime.summaries.saved[b] == 1 }
        try await settled(auto)
        try await waitUntil { savedOwed(dir) == nil }
        #expect(model.requests.filter { !$0.system.hasPrefix("You name meetings") }.count == 2)
    }

    // spec: summary R24 R25: a note queued for any other engine, a server on this Mac included, is never kept
    @Test(.timeLimit(.minutes(1))) func aNoteQueuedForAnotherEngineIsNeverKept() async throws {
        for base in ["http://localhost:11434/v1", "http://192.168.1.5:11434/v1"] {
            let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
            let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
            try await server(runtime, base)
            let auto = autoQueue(runtime), note = try await autoNote(runtime)
            engine.hold()
            madeReady(auto, note)
            try await waitUntil { engine.sent.count == 1 && auto.current == note.header.id }
            for _ in 0..<200 { await Task.yield() }
            #expect(owed(runtime).isEmpty && savedOwed(dir) == nil, "\(base)")
            engine.release()
            try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
        }
    }

    // spec: summary R24: a check launch neither reads the list nor writes one, also once the UI check's step begins the queue
    @Test(.timeLimit(.minutes(1))) func aCheckLaunchNeitherReadsNorWritesTheList() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model)
        let listed = try await autoNote(runtime).header.id, during = try await autoNote(runtime)
        try await runtime.appSettings.update { $0.summaryAutoWaiting = [listed] }
        let auto = autoQueue(runtime, keeps: false)
        auto.begin()
        model.hold()
        madeReady(auto, during)
        try await waitUntil { model.requests.count == 1 }
        for _ in 0..<200 { await Task.yield() }
        #expect(auto.waiting.isEmpty && auto.current == during.header.id && owed(runtime) == [listed] && savedOwed(dir) == [listed])
        model.release()
        try await waitUntil { runtime.summaries.saved[during.header.id] == 1 }
        try await settled(auto)
        auto.stop()
        for _ in 0..<200 { await Task.yield() }
        #expect(owed(runtime) == [listed] && savedOwed(dir) == [listed] && runtime.summaries.saved[listed] == nil)
    }

    // MARK: R25

    // spec: summary R25: a Test that saves another address stops the run going to the old one at once, while Test's own request
    // is still out: the consent moves, the run stops, and nothing more goes to the old address
    @Test(.timeLimit(.minutes(1))) func aTestOfAnotherAddressStopsTheOldRunBeforeItsRequestEnds() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), auto = autoQueue(runtime)
        await runtime.engines.choose("ollama")
        let id = try await autoNote(runtime).header.id, consents = runtime.engines.consents
        engine.hold()
        madeReady(auto, try await runtime.recording.store.load(id))
        try await waitUntil { engine.sent.count == 1 }
        let testing = runtime.engines.check("ollama", base: "http://192.168.1.7:11434/v1", model: "")
        try await waitUntil { engine.sent.count == 2 } // Test's request, held
        #expect(engine.sent[1].url.host() == "192.168.1.7" && runtime.engines.consents == consents + 1)
        try await waitUntil { auto.current == nil && runtime.summaries.running[id] == nil }
        for _ in 0..<200 { await Task.yield() }
        #expect(engine.sent.count == 2 && engine.sent.filter { $0.url.host() == "localhost" }.count == 1)
        engine.release(); await testing.value
    }

    /// A runtime writing with Ollama, with the key `key` saved first, each engine's keys opened by `keys` and the settings saved
    /// by `write`, and the automatic run of a ready note whose request `engine` holds.
    private func heldOllamaRun(_ dir: DataDir, _ engine: FakeEngine, key: String? = nil, keys: @escaping (String) -> WebhookKeys = { _ in .memory() },
                               write: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) }) async throws -> (AppRuntime, SummaryAuto, String) {
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: write, summaryKeys: keys)
        runtime.summaries.send = engine.send; runtime.engines.send = engine.send
        let auto = autoQueue(runtime)
        await runtime.engines.choose("ollama")
        if let key { #expect(await runtime.engines.saveKey("ollama", key, base: runtime.engines.chosen.base, model: runtime.engines.chosen.model)) }
        let id = try await autoNote(runtime).header.id
        engine.hold()
        madeReady(auto, try await runtime.recording.store.load(id))
        try await waitUntil { engine.sent.count == 1 }
        return (runtime, auto, id)
    }

    // spec: summary R24 R25: choosing another engine stops the run going to the one before once the choice is saved, while the
    // key read that follows it is still out: the consent moves, the run stops, and nothing more goes to the engine before
    @Test(.timeLimit(.minutes(1))) func choosingAnotherEngineStopsTheOldRunBeforeItsKeyIsRead() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), holding = Shared(false), held = Shared(false), release = DispatchSemaphore(value: 0)
        defer { release.signal(); engine.release() }
        let (runtime, auto, id) = try await heldOllamaRun(dir, engine, keys: { name in MemoryKeychain().keys { step in
            if name == "openai", step == "read", holding.value { holding.value = false; held.value = true; release.wait() }
        } })
        let consents = runtime.engines.consents
        holding.value = true
        let choosing = Task { await runtime.engines.choose("openai") }
        try await waitUntil { held.value } // the choice is saved, its key being read
        #expect(runtime.engines.consents == consents + 1)
        try await waitUntil { auto.current == nil && runtime.summaries.running[id] == nil }
        for _ in 0..<200 { await Task.yield() }
        #expect(engine.sent.count == 1)
        release.signal()
        #expect(await choosing.value)
    }

    // spec: summary R9 R24: an address of another host drops the key saved for the old one, which stops the run going on at
    // once, while the address is still being saved, and nothing more goes to the old address
    @Test(.timeLimit(.minutes(1))) func anAddressOfAnotherHostStopsTheRunOnceItsKeyIsDropped() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), holding = Shared(false), held = Shared(false), release = DispatchSemaphore(value: 0)
        defer { release.signal(); engine.release() }
        let (runtime, auto, id) = try await heldOllamaRun(dir, engine, key: "k-1", write: { data, url in
            if holding.value { holding.value = false; held.value = true; release.wait() }
            try writeAtomic(data, to: url)
        })
        let stops = runtime.engines.stops
        holding.value = true
        let saving = Task { await runtime.engines.save("ollama", base: "http://192.168.1.7:11434/v1", model: "") }
        try await waitUntil { held.value } // the key went, the address being saved
        #expect(runtime.engines.stops == stops + 1)
        try await waitUntil { auto.current == nil && runtime.summaries.running[id] == nil }
        for _ in 0..<200 { await Task.yield() }
        #expect(engine.sent.count == 1)
        release.signal()
        #expect(await saving.value)
    }

    // spec: summary R9 R24: a key replaced for the same host, whose new key could not be added once the old one went, is a key
    // removed: the run going on stops, and nothing more is sent
    @Test(.timeLimit(.minutes(1))) func aKeyReplacementThatLostTheOldKeyStopsTheRun() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), failing = Shared(false)
        defer { engine.release() }
        let (runtime, auto, id) = try await heldOllamaRun(dir, engine, key: "k-1", keys: { _ in MemoryKeychain().keys { step in
            if step == "add", failing.value { throw POSIXError(.EIO) }
        } })
        let stops = runtime.engines.stops, chosen = runtime.engines.chosen
        failing.value = true
        #expect(await !runtime.engines.saveKey("ollama", "k-2", base: chosen.base, model: chosen.model))
        #expect(runtime.engines.problem == .keychain && runtime.engines.stops == stops + 1)
        try await waitUntil { auto.current == nil && runtime.summaries.running[id] == nil }
        for _ in 0..<200 { await Task.yield() }
        #expect(engine.sent.count == 1)
    }

    // spec: summary R25: an autosave of My notes published while the note is still transcribed keeps the ticket taken before the
    // ready save, so the note is summarised
    @Test(.timeLimit(.minutes(1))) func aProcessingPublicationAfterTheTicketKeepsIt() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), store = runtime.recording.store
        runtime.auto.begin()
        var note = try await store.create(startMs: 7, title: "Call · 11-25 10:01", startLocal: "2026-11-25 10:01", status: .processing, ownTitle: true)
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = [NoteLine(id: "l0", speaker: "me", startMs: 0, endMs: 900, text: "We ship on Friday.")]
        note = try await store.save(note)
        runtime.transcription.noteSaved(note) // the run's start
        await runtime.transcription.coordinator.beforeReady(note.header.id)
        runtime.transcription.noteSaved(try await store.update(note.header.id) { $0.body.myNotes = "typed" }) // the autosave, processing
        runtime.transcription.noteSaved(try await store.update(note.header.id) { $0.header.status = .ready })
        try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
    }


    // spec: summary R25: a note ready while the switch is off is never queued, and turning it on later writes nothing
    @Test(.timeLimit(.minutes(1))) func aNoteReadyWhileTheSwitchIsOffIsNeverQueuedAndTurningItOnWritesNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        #expect(await runtime.engines.setAuto("apple", on: false))
        let note = try await autoNote(runtime)
        madeReady(auto, note)
        #expect(auto.waiting.isEmpty && auto.current == nil)
        #expect(await runtime.engines.setAuto("apple", on: true))
        try await settled(auto)
        #expect(model.requests.isEmpty)
    }

    // spec: summary R25: the switch turned on between the ready save and its publication sends nothing
    @Test(.timeLimit(.minutes(1))) func theSwitchTurnedOnBetweenTheReadySaveAndItsHeldPublicationSendsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        #expect(await runtime.engines.setAuto("apple", on: false))
        let note = try await autoNote(runtime)
        auto.ticket(note.header.id)
        #expect(await runtime.engines.setAuto("apple", on: true))
        auto.ready(note, sorted: Task { true })
        #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.isEmpty)
    }

    // spec: summary R25: an engine on another computer chosen between the ready save and its publication gets nothing
    @Test(.timeLimit(.minutes(1))) func anEngineOnAnotherComputerChosenBetweenTheReadySaveAndItsHeldPublicationSendsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine), auto = autoQueue(runtime)
        let note = try await autoNote(runtime)
        auto.ticket(note.header.id)
        try await elsewhere(runtime)
        auto.ready(note, sorted: Task { true })
        try await settled(auto)
        #expect(auto.waiting.isEmpty && model.requests.isEmpty && engine.sent.isEmpty)
    }

    // spec: summary R25: a note published ready with no ticket is dropped
    @Test(.timeLimit(.minutes(1))) func aNotePublishedReadyWithNoTicketIsDropped() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        auto.ready(try await autoNote(runtime), sorted: Task { true })
        #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.isEmpty)
    }

    // spec: summary R25: off then on around a held ready save leaves its ticket dead: the hook taken, the switch off, the save
    // committed, the switch on, then the publication
    @Test(.timeLimit(.minutes(1))) func offThenOnAroundAHeldReadySaveLeavesTheTicketDeadAndNothingIsQueued() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let note = try await autoNote(runtime)
        auto.ticket(note.header.id)
        #expect(await runtime.engines.setAuto("apple", on: false))
        let saved = try await runtime.recording.store.update(note.header.id) { $0.body.myNotes = "the ready save" }
        #expect(await runtime.engines.setAuto("apple", on: true))
        auto.ready(saved, sorted: Task { true })
        #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.isEmpty)
    }

    // spec: summary R25: a change of the saved address or AI kills a ticket not yet published
    @Test(.timeLimit(.minutes(1))) func aChangeOfAddressOrAiKillsATicketNotYetPublished() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), auto = autoQueue(runtime)
        await runtime.engines.choose("ollama")
        let ai = try await autoNote(runtime), address = try await autoNote(runtime)
        auto.ticket(ai.header.id)
        #expect(await runtime.engines.save("ollama", base: "http://localhost:11434/v1", model: "llama3"))
        auto.ready(ai, sorted: Task { true })
        auto.ticket(address.header.id)
        #expect(await runtime.engines.save("ollama", base: "http://127.0.0.1:11434/v1", model: "llama3"))
        auto.ready(address, sorted: Task { true })
        try await settled(auto)
        #expect(auto.waiting.isEmpty && engine.sent.isEmpty)
    }

    // spec: summary R25: a ticket of an earlier consent is dead though everything matches again
    @Test(.timeLimit(.minutes(1))) func aTicketOfAnEarlierConsentIsDeadThoughEverythingMatchesAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let note = try await autoNote(runtime)
        auto.ticket(note.header.id)
        await runtime.engines.choose("ollama"); await runtime.engines.choose("apple")
        auto.ready(note, sorted: Task { true })
        #expect(auto.waiting.isEmpty && auto.current == nil && model.requests.isEmpty)
    }

    // spec: summary R25: a key saved is no change of consent: a ticket not yet published lives
    @Test(.timeLimit(.minutes(1))) func aKeySavedLeavesAnUnpublishedTicketAlive() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), auto = autoQueue(runtime)
        await runtime.engines.choose("ollama")
        let note = try await autoNote(runtime)
        auto.ticket(note.header.id)
        #expect(await runtime.engines.saveKey("ollama", "k-1", base: "http://localhost:11434/v1", model: ""))
        auto.ready(note, sorted: Task { true })
        try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
        #expect(!engine.sent.isEmpty)
    }

    // spec: summary R25: a note trashed while it is being sorted starts no run
    @Test(.timeLimit(.minutes(1))) func aNoteTrashedWhileItIsBeingSortedStartsNoRun() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), sorting = AsyncGate()
        let note = try await autoNote(runtime)
        madeReady(auto, note, sorted: heldSorting(sorting))
        auto.trashed(note.header.id)
        await sorting.open()
        try await settled(auto)
        #expect(model.requests.isEmpty && auto.waiting.isEmpty)
    }

    // spec: summary R25: an engine chosen while the note is being sorted gets nothing, and neither does the one before
    @Test(.timeLimit(.minutes(1))) func anEngineChosenWhileTheNoteIsBeingSortedSendsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine)
        let auto = autoQueue(runtime), sorting = AsyncGate(), note = try await autoNote(runtime)
        madeReady(auto, note, sorted: heldSorting(sorting))
        await runtime.engines.choose("ollama")
        await sorting.open()
        try await settled(auto)
        #expect(model.requests.isEmpty && engine.sent.isEmpty)
    }

    // spec: summary R25: the switch turned off while the note is being sorted sends nothing
    @Test(.timeLimit(.minutes(1))) func theSwitchTurnedOffWhileTheNoteIsBeingSortedSendsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), sorting = AsyncGate()
        madeReady(auto, try await autoNote(runtime), sorted: heldSorting(sorting))
        #expect(await runtime.engines.setAuto("apple", on: false))
        await sorting.open()
        try await settled(auto)
        #expect(model.requests.isEmpty)
    }

    // spec: summary R25: notes waiting for Apple's model are never sent to an engine chosen later
    @Test(.timeLimit(.minutes(1))) func notesWaitingForTheModelAreNeverSentToAnEngineChosenLater() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(state: .off), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine)
        let auto = autoQueue(runtime), note = try await autoNote(runtime)
        madeReady(auto, note)
        #expect(auto.waiting == [note.header.id])
        try await elsewhere(runtime)
        #expect(auto.waiting.isEmpty)
        model.set(.ready)
        try await settled(auto)
        #expect(engine.sent.isEmpty && model.requests.isEmpty)
    }

    // spec: summary R25: a queued note is dropped when its engine's address or AI changes, and the run going on stops
    @Test(.timeLimit(.minutes(1))) func aQueuedNoteIsDroppedWhenItsEnginesAddressOrAiChanges() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), auto = autoQueue(runtime)
        await runtime.engines.choose("ollama")
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        engine.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { engine.sent.count == 1 }
        #expect(await runtime.engines.save("ollama", base: "http://localhost:11434/v1", model: "other"))
        try await settled(auto)
        engine.release()
        let got0 = try await summary(runtime, first.header.id)
        #expect(auto.waiting.isEmpty && engine.sent.count == 1 && got0 == nil)
    }

    // spec: summary R25: a key saved keeps the queued note and stops the run going on
    @Test(.timeLimit(.minutes(1))) func aKeySavedKeepsTheQueuedNoteAndStopsTheRunGoingOn() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), auto = autoQueue(runtime)
        await runtime.engines.choose("ollama")
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        engine.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { engine.sent.count == 1 }
        #expect(await runtime.engines.saveKey("ollama", "k-1", base: "http://localhost:11434/v1", model: ""))
        try await waitUntil { engine.sent.count == 2 && auto.current == second.header.id }
        engine.release()
        try await waitUntil { runtime.summaries.saved[second.header.id] == 1 }
        #expect(try await summary(runtime, first.header.id) == nil)
    }

    // spec: summary R25: the switch turned off stops the run, its title and the queue
    @Test(.timeLimit(.minutes(1))) func turningTheSwitchOffStopsTheRunItsTitleAndTheQueue() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        model.hold()
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { model.requests.count == 1 }
        model.release(); model.hold() // the summary goes; its title request is held
        try await waitUntil { model.requests.count == 2 }
        #expect(await runtime.engines.setAuto("apple", on: false))
        try await settled(auto)
        model.release()
        let got0 = try await title(runtime, first.header.id)
        #expect(auto.waiting.isEmpty && model.requests.count == 2 && got0 == first.header.title)
    }

    // spec: summary R25: a run whose note is admitted as the switch goes off, and on again, sends nothing
    @Test(.timeLimit(.minutes(1))) func aRunAdmittedAsTheSwitchWentOffSendsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), sorting = AsyncGate()
        madeReady(auto, try await autoNote(runtime), sorted: heldSorting(sorting))
        #expect(await runtime.engines.setAuto("apple", on: false))
        #expect(await runtime.engines.setAuto("apple", on: true))
        await sorting.open()
        try await settled(auto)
        #expect(model.requests.isEmpty)
    }

    // MARK: R26

    // spec: summary R26: Apple's model off keeps its notes waiting, in order, and they run once it is ready
    @Test(.timeLimit(.minutes(1))) func theModelOffKeepsItsNotesWaitingAndTheyRunWhenItIsReady() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(state: .off), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        let first = try await named(runtime, "First call."), second = try await named(runtime, "Second call.")
        madeReady(auto, first); madeReady(auto, second)
        #expect(auto.waiting == [first.header.id, second.header.id] && auto.paused == nil)
        model.set(.downloading)
        for _ in 0..<200 { await Task.yield() }
        #expect(model.requests.isEmpty && auto.current == nil)
        model.set(.ready)
        try await waitUntil { runtime.summaries.saved[second.header.id] == 1 && runtime.summaries.saved[first.header.id] == 1 }
    }

    // spec: summary R26: the model's state read again when Delia becomes active admits the note
    @Test(.timeLimit(.minutes(1))) func theModelsStateReadAgainOnBecomingActiveAdmitsTheNote() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = QuietModel(); model.inner.set(.off)
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model), auto = autoQueue(runtime)
        let note = try await autoNote(runtime)
        madeReady(auto, note)
        try await waitUntil { model.consumed.value == 1 && model.waits.value == 1 } // the listener took the state off and waits on
        model.inner.set(.ready) // unheard: the model's readings say nothing
        for _ in 0..<200 { await Task.yield() }
        #expect(auto.waiting == [note.header.id] && model.inner.requests.isEmpty)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await waitUntil { runtime.summaries.saved[note.header.id] == 1 }
    }

    // spec: summary R26: a Mac that cannot run Apple's model pauses at admission and the queue goes
    @Test(.timeLimit(.minutes(1))) func aMacThatCannotRunTheModelPausesAtAdmissionAndDropsTheQueue() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(state: .unsupportedMac), runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        madeReady(auto, try await autoNote(runtime)); madeReady(auto, try await autoNote(runtime))
        #expect(auto.paused?.problem == .model(.unsupportedMac) && auto.waiting.isEmpty && model.requests.isEmpty && auto.listening == nil)
        madeReady(auto, try await autoNote(runtime))
        #expect(auto.waiting.isEmpty)
    }

    // spec: summary R26: a refused key pauses, the queue goes, and a note that becomes ready meanwhile is dropped
    @Test(.timeLimit(.minutes(1))) func aRefusedKeyPausesAndTheNextNoteIsDropped() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (401, "no") }, runtime = try summaryRuntime(dir, engine: engine), auto = autoQueue(runtime)
        await runtime.engines.choose("ollama")
        engine.hold()
        let first = try await autoNote(runtime), second = try await autoNote(runtime)
        madeReady(auto, first); madeReady(auto, second)
        try await waitUntil { engine.sent.count == 1 }
        engine.release()
        try await waitUntil { auto.paused != nil }
        guard case .engine(.unauthorized, _)? = auto.paused?.problem else { Issue.record("not paused for the key"); return }
        #expect(auto.paused?.writer == RunWriter(engine: "ollama", onThisMac: true) && auto.waiting.isEmpty)
        madeReady(auto, try await autoNote(runtime))
        try await settled(auto)
        #expect(engine.sent.count == 1 && auto.waiting.isEmpty)
    }

    // spec: summary R26: a missing key, an unknown address and a template too long pause; so would an insecure address and a
    // broken template, which the queue's own engine and template choice never reach
    @Test(.timeLimit(.minutes(1))) func aMissingKeyAnUnknownAddressAnInsecureOneATemplateTooLongAndABrokenTemplatePause() async throws {
        for problem in [SummaryProblem.engine(.insecure, detail: nil), .url(.insecure), .template, .keyHost, .keychain] { #expect(SummaryAuto.pauses(problem)) }
        for problem in [SummaryProblem.send(.network), .send(.timeout), .model(.unsupportedLanguage), .changed, .model(.busy)] { #expect(!SummaryAuto.pauses(problem)) }
        // A missing key.
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let found = Shared(true), engine = FakeEngine { _ in found.value ? (200, "Summary.") : (404, "no such model") }
        let model = titling(summary: { .failure(.instructionsTooLong) })
        let runtime = try summaryRuntime(dir, model: model, engine: engine), auto = autoQueue(runtime)
        await runtime.engines.choose("anthropic")
        #expect(await runtime.engines.setAuto("anthropic", on: true))
        madeReady(auto, try await autoNote(runtime))
        try await waitUntil { auto.paused?.problem == .noKey }
        // An unknown address.
        await runtime.engines.choose("ollama")
        #expect(auto.paused == nil)
        found.value = false
        madeReady(auto, try await autoNote(runtime))
        try await waitUntil { auto.paused != nil }
        guard case .engine(.notFound, _)? = auto.paused?.problem else { Issue.record("not paused for the address"); return }
        // A template too long for Apple's model.
        await runtime.engines.choose("apple")
        madeReady(auto, try await autoNote(runtime))
        try await waitUntil { auto.paused?.problem == .model(.instructionsTooLong) }
    }

    // spec: summary R26: every change of Settings that took effect, and a Test that answers, ends the pause
    @Test(.timeLimit(.minutes(1))) func everySettingsChangeAndATestThatAnswersEndThePause() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel { system, _ in system.hasPrefix("Answer with") ? .success("OK") : .failure(.instructionsTooLong) }
        let runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime), engines = runtime.engines
        func paused() async throws {
            madeReady(auto, try await autoNote(runtime))
            try await waitUntil { auto.paused != nil }
        }
        try await paused(); await engines.check("apple", base: "", model: "").value
        #expect(auto.paused == nil)
        try await paused(); #expect(await runtime.templates.change(.add(name: "Deals", instructions: "Next steps.")).value)
        #expect(auto.paused == nil)
        try await paused(); #expect(await engines.saveKey("ollama", "k-1", base: "http://localhost:11434/v1", model: ""))
        #expect(auto.paused == nil)
        try await paused(); #expect(await engines.setAuto("apple", on: true))
        #expect(auto.paused == nil)
        try await paused(); #expect(await engines.save("ollama", base: "http://localhost:11434/v1", model: "llama3"))
        #expect(auto.paused == nil)
    }

    // spec: summary R26: a Test that answers during a held summary and a held title drops neither
    @Test(.timeLimit(.minutes(1))) func aTestThatAnswersDuringAHeldSummaryAndAHeldTitleDropsNeither() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { user in user.hasPrefix("Title:") ? (200, "Summary.") : (200, "Release planning") }
        let runtime = try summaryRuntime(dir, model: titling(), engine: engine), auto = autoQueue(runtime)
        await runtime.engines.choose("ollama")
        let note = try await autoNote(runtime), id = note.header.id
        engine.hold()
        madeReady(auto, note)
        try await waitUntil { engine.sent.count == 1 }
        await runtime.engines.check("apple", base: "", model: "").value // answered on this Mac
        engine.release(); engine.hold()
        try await waitUntil { engine.sent.count == 2 }
        await runtime.engines.check("apple", base: "", model: "").value
        engine.release()
        try await settled(auto)
        let got0 = try await title(runtime, id)
        #expect(try await summary(runtime, id)?.text == "Summary." && got0 == "Release planning")
    }

    // spec: summary R26: a run that started before Settings moved and fails after it pauses nothing
    @Test(.timeLimit(.minutes(1))) func aFailureAfterTheSettingsMovedPausesNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (401, "no") }, runtime = try summaryRuntime(dir, engine: engine), auto = autoQueue(runtime)
        await runtime.engines.choose("ollama")
        let note = try await autoNote(runtime)
        engine.hold()
        madeReady(auto, note)
        try await waitUntil { engine.sent.count == 1 }
        runtime.engines.pauseMoved()
        engine.release()
        try await waitUntil { runtime.summaries.problems[note.header.id] != nil }
        try await settled(auto)
        #expect(auto.paused == nil)
    }

    // spec: summary R26: no network, a timeout and the call's language are the note's own: shown on its page, nothing paused,
    // and the next notes run
    @Test(.timeLimit(.minutes(1))) func noNetworkATimeoutAndTheCallsLanguagePauseNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let failures = Shared<[EngineSendError]>([.network, .timeout]), language = Shared(true)
        let model = titling(summary: { language.value ? .failure(.unsupportedLanguage) : .success("Summary.") })
        let runtime = try summaryRuntime(dir, model: model), auto = autoQueue(runtime)
        try await elsewhere(runtime)
        runtime.summaries.send = { _, _, _, _, _ in
            if let failure = failures.value.first { failures.value.removeFirst(); return .failure(failure) }
            return .success((200, try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": "Summary."], "finish_reason": "stop"]]])))
        }
        let notes = try await [autoNote(runtime), autoNote(runtime), autoNote(runtime)]
        for note in notes { madeReady(auto, note) }
        try await waitUntil { runtime.summaries.saved[notes[2].header.id] == 1 }
        #expect(runtime.summaries.problems[notes[0].header.id] == .send(.network) && runtime.summaries.problems[notes[1].header.id] == .send(.timeout))
        #expect(auto.paused == nil)
        await runtime.engines.choose("apple")
        let russian = try await autoNote(runtime), next = try await autoNote(runtime)
        madeReady(auto, russian)
        try await waitUntil { runtime.summaries.problems[russian.header.id] == .model(.unsupportedLanguage) }
        language.value = false
        madeReady(auto, next)
        try await waitUntil { runtime.summaries.saved[next.header.id] == 1 }
        #expect(auto.paused == nil)
    }

    // spec: summary R26: the pause is not saved: a relaunch starts unpaused
    @Test(.timeLimit(.minutes(1))) func thePauseIsNotSaved() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: titling(state: .unsupportedMac)), auto = autoQueue(runtime)
        madeReady(auto, try await autoNote(runtime))
        #expect(auto.paused != nil)
        let again = try summaryRuntime(dir, model: titling()), relaunched = autoQueue(again)
        #expect(relaunched.paused == nil)
    }
}
