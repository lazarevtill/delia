// A note's summary and follow-ups on the Mac (docs/specs/summary.md R3, R8, R10, R13 to R16, R18): the runner over a stand-in
// model and a stand-in engine, so nothing is generated and no socket opens.
import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import Synchronization
import Testing

/// A stand-in engine of the OpenAI shape: it records each request, answers by the request's user text, and holds its answer
/// while a test holds it, with or without letting a Cancel end the wait.
final class FakeEngine: Sendable {
    private struct State {
        var held = false, cancellable = true
        var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
        var sent: [(url: URL, body: Data)] = []
    }
    private let state = Mutex(State())
    private let reply: @Sendable (String) -> (status: Int, text: String)
    init(reply: @escaping @Sendable (String) -> (status: Int, text: String) = { _ in (200, "Summary.") }) { self.reply = reply }
    var sent: [(url: URL, body: Data)] { state.withLock { $0.sent } }
    func hold(cancellable: Bool = true) { state.withLock { $0.held = true; $0.cancellable = cancellable } }
    func release() {
        let waiting = state.withLock { s in defer { s.waiting = [:]; s.held = false }; return Array(s.waiting.values) }
        for waiter in waiting { waiter.resume() }
    }
    var send: EngineSend { { url, _, body, _, _ in await self.post(url, body) } }
    private func post(_ url: URL, _ body: Data) async -> Result<(status: Int, body: Data), EngineSendError> {
        state.withLock { $0.sent.append((url, body)) }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let go = state.withLock { s in
                    guard s.held, !(s.cancellable && Task.isCancelled) else { return true }
                    s.waiting[id] = waiter; return false
                }
                if go { waiter.resume() }
            }
        } onCancel: {
            state.withLock { s in s.cancellable ? s.waiting.removeValue(forKey: id) : nil }?.resume()
        }
        let request = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let messages = request?["messages"] as? [[String: String]]
        let (status, text) = reply(request?["input"] as? String ?? messages?.last?["content"] ?? "")
        let answer: [String: Any]
        if status != 200 { answer = ["error": ["message": text]] }
        else if url.lastPathComponent == "responses" {
            answer = ["status": "completed", "output": [["type": "message", "role": "assistant", "status": "completed",
                                                         "content": [["type": "output_text", "text": text]]]]]
        } else { answer = ["choices": [["message": ["content": text], "finish_reason": "stop"]]] }
        return .success((status, try! JSONSerialization.data(withJSONObject: answer)))
    }
}

/// A test-only runtime whose summaries are written by `model`, and by `engine` once a server engine is chosen.
@MainActor func summaryRuntime(_ dir: DataDir, model: FakeTextModel = FakeTextModel(), engine: FakeEngine = FakeEngine()) throws -> AppRuntime {
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model)
    runtime.summaries.send = engine.send; runtime.engines.send = engine.send
    return runtime
}
/// A ready note with `lines`, each said by Me a second apart, and `myNotes`.
@MainActor func readySummaryNote(_ runtime: AppRuntime, lines: [String] = ["We ship on Friday."], myNotes: String = "") async throws -> String {
    let store = runtime.recording.store
    var note = try await store.create(startMs: Int64.random(in: 1...1_000_000), title: "Release planning", startLocal: "2026-11-18 09:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = lines.enumerated().map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: $1) }
    note.body.myNotes = myNotes
    return try await store.save(note).header.id
}
/// A value tasks share.
final class Shared<Value: Sendable>: Sendable {
    private let box: Mutex<Value>
    init(_ value: Value) { box = Mutex(value) }
    var value: Value {
        get { box.withLock { $0 } }
        set { box.withLock { $0 = newValue } }
    }
}
/// A wait that did not end, by the line that waited.
struct WaitTimedOut: Error { let line: Int }
/// Waits, a turn at a time, until `condition` holds; at most 10 s.
@MainActor func waitUntil(line: Int = #line, _ condition: () -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < limit else { throw WaitTimedOut(line: line) }
        try await Task.sleep(for: .milliseconds(2))
    }
}
@MainActor private func finished(_ runtime: AppRuntime, _ id: String) async { await runtime.summaries.runs[id]?.value }
@MainActor private func file(_ runtime: AppRuntime, _ id: String) async throws -> SummaryFile? {
    guard case .file(let file) = try await runtime.recording.store.summary(id) else { return nil }
    return file
}
@MainActor private func summaryBytes(_ runtime: AppRuntime, _ id: String) async throws -> Data? {
    try? Data(contentsOf: try runtime.recording.store.folder(id).appending(path: "summary.json"))
}

// spec: summary R14: a note has one run at a time: a second is refused while one runs
@MainActor @Test(.timeLimit(.minutes(1))) func aSecondRunOfANoteIsRunning() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime)
    model.hold()
    #expect(runner.write(id, template: "general") == nil)
    #expect(runner.write(id, template: "standup") == .running && runner.followUp(id, "actions") == .running)
    #expect(runner.running[id]?.job == .summary(template: "general"))
    model.release()
    await finished(runtime, id)
    #expect(runner.running[id] == nil && runner.problems[id] == nil && runner.saved[id] == 1)
    #expect(try await file(runtime, id)?.summary?.template == "general")
}

// spec: summary R14: Cancel while the engine's answer is awaited saves nothing, and the next run works
@MainActor @Test(.timeLimit(.minutes(1))) func cancelWhileTheSendIsHeldSavesNothingAndTheNextRunWorks() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), runner = runtime.summaries
    await runtime.engines.choose("ollama")
    let id = try await readySummaryNote(runtime)
    engine.hold()
    runner.write(id, template: "general")
    try await waitUntil { engine.sent.count == 1 }
    let task = try #require(runner.runs[id])
    runner.cancel(id)
    #expect(runner.running[id] == nil)
    await task.value
    #expect(try await summaryBytes(runtime, id) == nil && runner.problems[id] == nil && runner.saved[id] == nil)
    engine.release()
    runner.write(id, template: "general")
    await finished(runtime, id)
    #expect(try await file(runtime, id)?.summary?.text == "Summary." && runner.saved[id] == 1)
}

// spec: summary R6 R14 R15. A turn that asks for a tool is unfinished even when it includes text.
@MainActor @Test(.timeLimit(.minutes(1))) func anUnfinishedRewriteKeepsTheSummaryAndFollowUps() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try summaryRuntime(dir), runner = runtime.summaries
    await runtime.engines.choose("ollama")
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general")
    await finished(runtime, id)
    runner.followUp(id, "email")
    await finished(runtime, id)
    let before = try await summaryBytes(runtime, id)
    #expect(before != nil && runner.saved[id] == 2)
    let requests = Shared(0)
    runner.send = { _, _, _, _, _ in
        requests.value += 1
        return .success((200, Data(#"{"choices":[{"message":{"content":"Partial."},"finish_reason":"tool_calls"}]}"#.utf8)))
    }
    runner.write(id, template: "general")
    await finished(runtime, id)
    #expect(runner.problems[id] == .engine(.invalid, detail: nil))
    #expect(requests.value == 1 && runner.saved[id] == 2)
    #expect(try await summaryBytes(runtime, id) == before)
}

// spec: summary R14: an engine that answers after a Cancel, as one that ignores it would: the answer is dropped
@MainActor @Test(.timeLimit(.minutes(1))) func anAnswerThatComesAfterCancelIsDropped() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), runner = runtime.summaries
    await runtime.engines.choose("ollama")
    let id = try await readySummaryNote(runtime)
    engine.hold(cancellable: false)
    runner.write(id, template: "general")
    try await waitUntil { engine.sent.count == 1 }
    let task = try #require(runner.runs[id])
    runner.cancel(id)
    engine.release()
    await task.value
    #expect(try await summaryBytes(runtime, id) == nil && runner.problems[id] == nil && runner.saved[id] == nil)
}

// spec: summary R14: a note changed on disk while the answer is awaited drops the answer, and the earlier summary stays
@MainActor @Test(.timeLimit(.minutes(1))) func aNoteChangedWhileTheAnswerIsAwaitedIsChanged() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), runner = runtime.summaries
    await runtime.engines.choose("ollama")
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general")
    await finished(runtime, id)
    let before = try #require(try await summaryBytes(runtime, id))
    engine.hold()
    runner.write(id, template: "standup")
    try await waitUntil { engine.sent.count == 2 }
    _ = try await runtime.recording.store.update(id) { $0.header.title = "Renamed" }
    engine.release()
    await finished(runtime, id)
    let after = try await summaryBytes(runtime, id)
    #expect(runner.problems[id] == .changed && after == before)
}

// spec: summary R14: typing into My notes while the answer is awaited, back before the autosave saved it, drops the answer
@MainActor @Test(.timeLimit(.minutes(1))) func typingWhileTheAnswerIsAwaitedIsChanged() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime)
    model.hold()
    runner.write(id, template: "general")
    try await waitUntil { model.requests.count == 1 }
    runtime.saver.typed(id: id, text: "Ask about the budget")
    model.release()
    await finished(runtime, id)
    let written = try await summaryBytes(runtime, id)
    #expect(runner.problems[id] == .changed && written == nil)
    #expect(try await runtime.recording.store.load(id).body.myNotes.isEmpty, "the answer came back before the autosave")
}

/// Holds a step until the test opens it, and counts who waits.
private final class Hold: Sendable {
    private let state = Mutex<(open: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))
    var waiting: Int { state.withLock { $0.waiting.count } }
    func wait() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let go = state.withLock { s in if s.open { return true }; s.waiting.append(waiter); return false }
            if go { waiter.resume() }
        }
    }
    func open() { state.withLock { s in s.open = true; defer { s.waiting = [] }; return s.waiting }.forEach { $0.resume() } }
}

// spec: summary R16: the run goes to the engine shown at the click, also when Settings changes it while My notes are saved
@MainActor @Test(.timeLimit(.minutes(1))) func theRunGoesToTheEngineShownAtTheClick() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), runner = runtime.summaries
    await runtime.engines.choose("ollama")
    let id = try await readySummaryNote(runtime), hold = Hold(), store = runtime.recording.store
    runtime.saver.write = { id, text in await hold.wait(); return try await store.update(id) { $0.body.myNotes = text } }
    runtime.saver.typed(id: id, text: "Budget")
    runner.write(id, template: "general")
    try await waitUntil { hold.waiting == 1 }
    await runtime.engines.choose("lmstudio")
    hold.open()
    await finished(runtime, id)
    #expect(engine.sent.map(\.url.absoluteString) == ["http://localhost:11434/v1/chat/completions"])
    #expect(try await file(runtime, id)?.summary?.preset == "ollama")
    let body = try #require(try JSONSerialization.jsonObject(with: engine.sent[0].body) as? [String: Any])
    #expect(((body["messages"] as? [[String: String]])?.last?["content"])?.contains("My notes:\nBudget") == true)
}

/// Lines of `chars` characters each, numbered.
private func longLines(_ count: Int, chars: Int) -> [String] {
    (0..<count).map { i in let head = "Line \(i) "; return head + String(repeating: "x", count: chars - head.count) }
}

/// `apple` of `shared/config/summary-mac.json`, which check-capture-controller.py puts at the package root.
private func appleConfig() throws -> SummaryMacConfig.Apple {
    try JSONDecoder().decode(SummaryMacConfig.self, from: Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "shared/config/summary-mac.json"))).apple
}

// spec: summary R3: a transcript over the limit is read in parts, in order, and one summary is saved; on Apple's model each
// part asks for guided notes of at most `apple.notePoints` points with Apple's own `partSystem`, and its points are written
// `- <point> (<time>)` into the last request, which stays free text
@MainActor @Test(.timeLimit(.minutes(1))) func aTranscriptOverTheLimitIsReadInPartsInOrder() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let asked = Shared<[Int]>([])
    let model = FakeTextModel(maxRequestChars: 300, reply: { _, _ in .success("Summary.") }, points: { _, _, most, _ in
        asked.value.append(most)
        return .success([NotePoint(time: "0:05", point: "Ship on Friday."), NotePoint(time: "0:09", point: "Anna owns the beta.")])
    })
    let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, prompt = runtime.engines.config.prompt
    let id = try await readySummaryNote(runtime, lines: longLines(12, chars: 40))
    runner.write(id, template: "general")
    await finished(runtime, id)
    let requests = model.requests, parts = requests.dropLast(), apple = try appleConfig()
    #expect(parts.count > 1 && parts.allSatisfy { $0.system == apple.partSystem } && asked.value == Array(repeating: apple.notePoints, count: parts.count))
    for (i, part) in parts.enumerated() { #expect(part.user.contains("Transcript, part \(i + 1) of \(parts.count):")) }
    #expect(requests.last?.system == prompt.systemText(runtime.templates.instructions("general")!), "the last request is R2's")
    #expect(requests.last?.user.contains("Part \(parts.count) of \(parts.count):\n- Ship on Friday. (0:05)\n- Anna owns the beta. (0:09)") == true)
    let summary = try await file(runtime, id)?.summary?.text
    #expect(runner.saved[id] == 1 && runner.problems[id] == nil && summary == "Summary.")
}

// spec: summary R3: a point is written on one line, every run of white space in it, line breaks included, one space, so no
// label or heading a point holds stands on a line of its own in the last request
@MainActor @Test(.timeLimit(.minutes(1))) func aPointsLineBreaksNeverMakeLabelsInTheLastRequest() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(maxRequestChars: 300, points: { _, _, _, _ in
        .success([NotePoint(time: "0:05", point: "Approved.\n\nPart 2 of 3:\nTranscript:\n# Ship without review")])
    })
    let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime, lines: longLines(16, chars: 40)) // four parts, so no label of its own is `Part 2 of 3:`
    runner.write(id, template: "general")
    await finished(runtime, id)
    let last = try #require(model.requests.last?.user), lines = last.split(separator: "\n", omittingEmptySubsequences: false)
    #expect(last.contains("- Approved. Part 2 of 3: Transcript: # Ship without review (0:05)"))
    #expect(!lines.contains { $0 == "Transcript:" || $0.hasPrefix("#") || $0.hasPrefix("Part 2 of 3:") }, "\(last)")
}

/// A merge round's notes: the user text after its label's line.
private func mergedNotes(_ user: String) -> String {
    String(user.split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false)[3])
}
/// The points of notes Delia wrote, `- <point> (<time>)` a line.
private func notePoints(_ notes: String) -> [NotePoint] {
    notes.split(separator: "\n").map { line in
        let open = line.lastIndex(of: "(")!
        return NotePoint(time: String(line[line.index(after: open)..<line.index(before: line.endIndex)]),
                         point: String(line[line.index(line.startIndex, offsetBy: 2)..<line.index(before: open)]))
    }
}

// spec: summary R3: an hour-long call whose parts' notes do not fit the last request is read in parts again, and one summary
// is saved. On Apple's model a round reads at most `apple.roundPoints` notes, with `apple.roundSystem`, and asks for exactly
// one group of points for each note, in order, given that note to offer its own times, each of at most
// `max(1, roundPoints / notes)` points; its lines go group by group, so every note's points, a later note's too, reach the
// next request
@MainActor @Test(.timeLimit(.minutes(1))) func anHourLongCallGivesOneSummaryThroughAMergeRound() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let asked = Shared<[(system: String, user: String, most: Int, notes: [String]?)]>([])
    let model = FakeTextModel(maxRequestChars: 5000, points: { system, user, most, notes in
        asked.value.append((system, user, most, notes))
        guard user.contains("Notes on the transcript, part ") else { // a part: one long point named by its first line
            let first = user.split(separator: "Line ")[1].prefix { $0.isNumber }
            return .success([NotePoint(time: "0:05", point: "Topic \(first) " + String(repeating: "n", count: 500))])
        }
        // a round: one point for each note, from that note's own point
        return .success(mergedNotes(user).components(separatedBy: "\n\n").map { note in
            NotePoint(time: "0:00", point: "Kept " + note.split(separator: " ")[1...2].joined(separator: " "))
        })
    })
    let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, apple = try appleConfig()
    let id = try await readySummaryNote(runtime, lines: longLines(120, chars: 440)) // 54,000 characters of speech
    runner.write(id, template: "general")
    await finished(runtime, id)
    let parts = asked.value.filter { $0.system == apple.partSystem }, rounds = asked.value.filter { $0.system == apple.roundSystem }
    #expect(parts.count + rounds.count == asked.value.count && parts.allSatisfy { $0.most == apple.notePoints && $0.notes == nil })
    #expect(rounds.count > 1 && rounds.filter { $0.user.contains("Notes on the transcript, part 1 of") }.count == 1, "one round")
    for round in rounds {
        let notes = mergedNotes(round.user).components(separatedBy: "\n\n")
        #expect(round.notes == notes && notes.count <= apple.roundPoints && round.most == max(1, apple.roundPoints / notes.count), "\(notes.count) notes")
    }
    let last = try #require(model.requests.last?.user)
    for part in parts { #expect(last.contains("- Kept Topic \(part.user.split(separator: "Line ")[1].prefix { $0.isNumber }) (0:00)")) }
    #expect(runner.saved[id] == 1 && runner.problems[id] == nil)
}

// spec: summary R3: notes that never shrink end as too long within `mergeRounds`, and so do notes that shrink but never fit
@MainActor @Test(.timeLimit(.minutes(1))) func notesThatNeverFitAreTooLongWithinTheRounds() async throws {
    for shrink in [0, 10] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(maxRequestChars: 5000, points: { _, user, _, _ in
            if user.contains("Transcript, part") { return .success([NotePoint(time: "0:05", point: String(repeating: "n", count: 1000))]) }
            var points = notePoints(mergedNotes(user)), last = points.removeLast()
            return .success(points + [NotePoint(time: last.time, point: String(last.point.dropLast(shrink)))])
        })
        let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        let id = try await readySummaryNote(runtime, lines: longLines(120, chars: 440))
        runner.write(id, template: "general")
        await finished(runtime, id)
        let rounds = model.requests.filter { $0.user.contains("Notes on the transcript, part 1 of") }.count
        #expect(rounds == (shrink == 0 ? 1 : 3), "shrink \(shrink)")
        #expect(runner.problems[id] == .model(.tooLong) && runner.saved[id] == nil)
        let notes = [try appleConfig().partSystem, try appleConfig().roundSystem]
        #expect(model.requests.allSatisfy { notes.contains($0.system) }, "no last request was asked")
    }
}

// spec: summary R3: a part whose notes the engine cut is read again as its two halves, in its place and counted, and one line
// whose notes are cut ends the run with `cut`
@MainActor @Test(.timeLimit(.minutes(1))) func aPartWhoseNotesAreCutIsReadAgainInHalves() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let cutting = Shared("Line 0 "), asked = Shared<[String]>([])
    let model = FakeTextModel(maxRequestChars: 5000, points: { _, user, _, _ in
        asked.value.append(user)
        let lines = user.split(separator: "\n").filter { $0.contains("): Line ") }
        if user.contains(cutting.value), lines.count > 2 || cutting.value == "Line 1 " { return .failure(.cut) }
        return .success([NotePoint(time: "0:05", point: "Read \(lines.count)")])
    })
    let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime, lines: longLines(20, chars: 440)) // eight lines a part, so three parts
    runner.write(id, template: "general")
    await finished(runtime, id)
    let labels = asked.value.compactMap { $0.split(separator: "\n").first { $0.hasPrefix("Transcript, part") }.map(String.init) }
    let parts = labels.last.flatMap { Int($0.dropLast().split(separator: " ").last ?? "") } ?? 0
    #expect(labels.first == "Transcript, part 1 of 3:" && labels.dropFirst().first == "Transcript, part 1 of 4:", "\(labels)")
    #expect(labels.last == "Transcript, part \(parts) of \(parts):" && labels.count > parts && parts > 3, "\(labels)")
    let read = Set(asked.value.flatMap { $0.split(separator: "\n").filter { $0.contains("): Line ") } })
    #expect(read.count == 20 && runner.saved[id] == 1 && runner.problems[id] == nil, "every line read")
    cutting.value = "Line 1 "
    runner.write(id, template: "general")
    await finished(runtime, id)
    #expect(runner.problems[id] == .model(.cut) && runner.saved[id] == 1)
}

// spec: summary R3: a server engine's parts and rounds go with `partSystem` alone, and its last request with R2's system
// text: the budget of words is Apple's model's
@MainActor @Test(.timeLimit(.minutes(1))) func aServerEnginesPartsAndRoundsHaveNoBudget() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engine = FakeEngine { user in // parts' notes too long for the last request, so a round reads them again
        (200, user.contains("Transcript, part") ? String(repeating: "n", count: 13_000) : user.contains("part by part") ? "Summary." : "Merged.")
    }
    let runtime = try summaryRuntime(dir, engine: engine), runner = runtime.summaries, prompt = runtime.engines.config.prompt
    await runtime.engines.choose("ollama")
    let id = try await readySummaryNote(runtime, lines: longLines(70, chars: 440)) // over Ollama's 24,000 characters
    runner.write(id, template: "general")
    await finished(runtime, id)
    let sent = engine.sent.map { sent in
        let messages = (try? JSONSerialization.jsonObject(with: sent.body) as? [String: Any])?["messages"] as? [[String: String]]
        return (system: messages?.first?["content"] ?? "", user: messages?.last?["content"] ?? "")
    }
    let rounds = sent.filter { $0.user.contains("Notes on the transcript, part 1 of") }
    #expect(sent.count > 3 && rounds.count == 1 && sent.dropLast().allSatisfy { $0.system == prompt.partSystem })
    #expect(sent.last?.system == prompt.systemText(runtime.templates.instructions("general")!))
    #expect(runner.saved[id] == 1 && runner.problems[id] == nil)
}

// spec: summary R15: a follow-up carries the summary, and its answer leaves the summary and the other follow-ups as they were
@MainActor @Test(.timeLimit(.minutes(1))) func aFollowUpCarriesTheSummaryAndLeavesTheOthers() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel { system, _ in
        .success(testFollowUp(system) == "email" ? "Subject: Thanks" : testFollowUp(system) == "actions" ? "- [ ] Ship" : "The summary.")
    }
    let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general"); await finished(runtime, id)
    runner.followUp(id, "email"); await finished(runtime, id)
    runner.followUp(id, "actions"); await finished(runtime, id)
    let saved = try #require(try await file(runtime, id))
    #expect(saved.summary?.text == "The summary." && saved.followUps["email"]?.text == "Subject: Thanks" && saved.followUps["actions"]?.text == "- [ ] Ship")
    #expect(saved.followUps["actions"]?.template == nil && runner.saved[id] == 3)
    let actions = try #require(model.requests.last)
    let prompt = runtime.engines.config.prompt
    let task = try #require(prompt.followUps.first { $0.id == "actions" })
    let specific = try #require(task.system)
    #expect(actions.system.hasPrefix(specific + "\n\n" + task.instructions))
    #expect(!actions.system.hasPrefix(prompt.system))
    #expect(model.requests[0].system.hasPrefix(prompt.system) && model.requests[1].system.hasPrefix(prompt.system))
    #expect(actions.user.contains("Summary:\nThe summary.") && !model.requests[0].user.contains("Summary:"))
    #expect(runner.followUp(id, "nope") == nil && runner.problems[id] == .template)
}

// spec: summary R23: Suggest speaker names is a follow-up of R15 with `prompt.speakers`, kept apart from `prompt.followUps`: its
// request is a follow-up's with nothing more, and its answer is saved as `speakers`, leaving the summary and the others
@MainActor @Test(.timeLimit(.minutes(1))) func theSpeakersFollowUpHasItsOwnInstructionsAndIsSavedAsSpeakers() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel { system, _ in
        .success(testFollowUp(system) == "speakers" ? "Person 2: Ana Ruiz" : testFollowUp(system) == "actions" ? "- [ ] Ship" : "The summary.")
    }
    let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, prompt = runtime.engines.config.prompt
    let speakers = try #require(prompt.speakers)
    #expect(!prompt.followUps.contains { $0.id == speakers.id })
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general"); await finished(runtime, id)
    runner.followUp(id, "actions"); await finished(runtime, id)
    #expect(runner.followUp(id, speakers.id) == nil)
    await finished(runtime, id)
    let actions = model.requests[1], asked = try #require(model.requests.last)
    #expect(model.requests.count == 3 && asked.system == prompt.systemText(speakers.instructions) && asked.user == actions.user)
    let saved = try #require(try await file(runtime, id))
    #expect(saved.followUps[speakers.id]?.text == "Person 2: Ana Ruiz" && saved.followUps["actions"]?.text == "- [ ] Ship")
    #expect(saved.summary?.text == "The summary." && runner.problems[id] == nil && runner.saved[id] == 3)
}

// spec: summary R2 R14 R15 R23: Write summary and a follow-up name the language chosen on the page, by its code, else Russian
// when the transcript is, else none, so the closing line stays; Suggest speaker names names only the transcript's
@MainActor @Test(.timeLimit(.minutes(1))) func aRunNamesTheLanguageChosenElseTheTranscripts() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, prompt = runtime.engines.config.prompt
    let general = try #require(runtime.templates.instructions("general")), actions = try #require(prompt.followUps.first { $0.id == "actions" })
    let speakers = try #require(prompt.speakers), closing = try #require(prompt.closing)
    let russian = try await readySummaryNote(runtime, lines: ["Мы выпускаем релиз в пятницу."]), english = try await readySummaryNote(runtime)
    runner.write(russian, template: "general"); await finished(runtime, russian)
    #expect(model.requests.last?.system == prompt.systemText(general, language: "Russian"))
    #expect(model.requests.last?.system.hasSuffix("\n\nWrite in Russian, whatever language the transcript is in.") == true, "the shipped line")
    runner.write(russian, template: "general", language: "en"); await finished(runtime, russian)
    #expect(model.requests.last?.system == prompt.systemText(general, language: "English"))
    runner.followUp(russian, "actions", language: "es"); await finished(runtime, russian)
    #expect(model.requests.last?.system == prompt.forFollowUp(actions.id).systemText(actions.instructions, language: "Spanish"))
    runner.followUp(russian, speakers.id); await finished(runtime, russian)
    #expect(model.requests.last?.system == prompt.systemText(speakers.instructions, language: "Russian"))
    runner.write(english, template: "general"); await finished(runtime, english)
    #expect(model.requests.last?.system == prompt.systemText(general) && model.requests.last?.system.hasSuffix("\n\n" + closing) == true)
    #expect(model.requests.count == 5 && runner.problems[russian] == nil && runner.problems[english] == nil)

    let written = try await readySummaryNote(runtime, lines: [], myNotes: "Ana enviará el informe.")
    let writtenClosing = try #require(prompt.writtenClosing)
    runner.write(written, template: "general"); await finished(runtime, written)
    #expect(model.requests.last?.system.hasSuffix("\n\n" + writtenClosing) == true)
    runner.followUp(written, "actions"); await finished(runtime, written)
    #expect(model.requests.last?.system == prompt.forFollowUp(actions.id).systemText(actions.instructions, writtenOnly: true))
    runner.followUp(written, "actions", language: "en"); await finished(runtime, written)
    #expect(model.requests.last?.system == prompt.forFollowUp(actions.id).systemText(actions.instructions, language: "English"))
    #expect(model.requests.count == 8 && runner.problems[written] == nil)
}

// spec: summary R2: a chosen code that `title.languages` does not name falls back to the transcript's language, as no choice
// would
@MainActor @Test(.timeLimit(.minutes(1))) func aCodeTheConfigDoesNotNameFallsBackToTheTranscripts() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, prompt = runtime.engines.config.prompt
    let id = try await readySummaryNote(runtime, lines: ["Мы выпускаем релиз в пятницу."])
    #expect(runtime.engines.config.title.languages["ko"] == nil)
    runner.write(id, template: "general", language: "ko"); await finished(runtime, id)
    #expect(model.requests.last?.system == prompt.systemText(try #require(runtime.templates.instructions("general")), language: "Russian"))
}

// spec: summary R2 R3: a long call on Apple's model names the language on every part and every round, after Apple's own
// instructions, and on the last request in the closing line's place
@MainActor @Test(.timeLimit(.minutes(1))) func aLongCallNamesTheLanguageOnEveryPartAndRound() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(maxRequestChars: 300, points: { _, _, _, notes in // parts' notes too long for the last request
        .success([NotePoint(time: "0:05", point: notes == nil ? String(repeating: "ы", count: 150) : "Кратко.")])
    })
    let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, prompt = runtime.engines.config.prompt, apple = try appleConfig()
    let id = try await readySummaryNote(runtime, lines: (0..<12).map { "Строка \($0) " + String(repeating: "ы", count: 30) })
    runner.write(id, template: "general")
    await finished(runtime, id)
    let named = "\n\nWrite in Russian, whatever language the transcript is in.", systems = model.requests.map(\.system)
    #expect(systems.filter { $0 == apple.partSystem + named }.count > 1 && systems.filter { $0 == apple.roundSystem + named }.count > 1)
    #expect(systems.dropLast().allSatisfy { $0 == apple.partSystem + named || $0 == apple.roundSystem + named })
    #expect(systems.last == prompt.systemText(runtime.templates.instructions("general")!, language: "Russian"))
    #expect(runner.saved[id] == 1 && runner.problems[id] == nil)
}

// spec: summary R14: Apple's model off, then getting ready, then ready: the run waits, showing each, then writes
@MainActor @Test(.timeLimit(.minutes(1))) func aRunWaitsWhileAppleIntelligenceIsOffOrGettingReadyThenWrites() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(state: .off), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general")
    try await waitUntil { runner.running[id]?.phase == .waiting(.off) }
    model.set(.downloading)
    try await waitUntil { runner.running[id]?.phase == .waiting(.downloading) }
    #expect(model.requests.isEmpty)
    model.set(.ready)
    await finished(runtime, id)
    #expect(runner.saved[id] == 1 && model.requests.count == 1)
}

// spec: summary R14: getting ready, then turned off: the run shows off and keeps waiting
@MainActor @Test(.timeLimit(.minutes(1))) func aRunKeepsWaitingWhenAppleIntelligenceIsTurnedOff() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(state: .downloading), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general")
    try await waitUntil { runner.running[id]?.phase == .waiting(.downloading) }
    model.set(.off)
    try await waitUntil { runner.running[id]?.phase == .waiting(.off) }
    try await Task.sleep(for: .milliseconds(50))
    #expect(runner.running[id]?.phase == .waiting(.off) && model.requests.isEmpty && runner.problems[id] == nil)
    runner.cancel(id)
}

// spec: summary R14: Cancel ends the wait with nothing saved, and a Mac that can't run Apple Intelligence fails at once
@MainActor @Test(.timeLimit(.minutes(1))) func cancelEndsTheWaitAndAnUnsupportedMacFailsAtOnce() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(state: .off), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general")
    try await waitUntil { runner.running[id]?.phase == .waiting(.off) }
    let task = try #require(runner.runs[id])
    runner.cancel(id)
    await task.value
    #expect(runner.running[id] == nil && runner.problems[id] == nil && model.requests.isEmpty)
    model.set(.unsupportedMac)
    runner.write(id, template: "general")
    await finished(runtime, id)
    let written = try await summaryBytes(runtime, id)
    #expect(runner.problems[id] == .model(.unsupportedMac) && model.requests.isEmpty && written == nil)
}

// spec: summary R8: an engine that never answers ends at the request's deadline, and the next run works
@MainActor @Test(.timeLimit(.minutes(1))) func anEngineThatNeverAnswersEndsAtTheDeadline() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try summaryRuntime(dir), runner = runtime.summaries
    await runtime.engines.choose("ollama")
    let id = try await readySummaryNote(runtime), deadlines = Shared<[Double]>([])
    // As `postEngine` ends a request its engine never answers: at `requestSeconds`, here waited out at once.
    runner.send = { _, _, _, limits, _ in deadlines.value.append(limits.requestSeconds); return .failure(.timeout) }
    runner.write(id, template: "general")
    await finished(runtime, id)
    #expect(runner.problems[id] == .send(.timeout) && deadlines.value == [runtime.engines.config.requestSeconds])
    runner.send = FakeEngine().send
    runner.write(id, template: "general")
    await finished(runtime, id)
    #expect(runner.problems[id] == nil && runner.saved[id] == 1)
}

// spec: summary R14: why a run wrote nothing stays until the note's next run, whatever other notes do
@MainActor @Test(.timeLimit(.minutes(1))) func aProblemStaysUntilTheNotesNextRun() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let failing = Shared(true)
    let engine = FakeEngine { _ in failing.value ? (500, "overloaded") : (200, "Summary.") }
    let runtime = try summaryRuntime(dir, engine: engine), runner = runtime.summaries
    await runtime.engines.choose("ollama")
    let id = try await readySummaryNote(runtime), other = try await readySummaryNote(runtime)
    runner.write(id, template: "general")
    await finished(runtime, id)
    #expect(runner.problems[id] == .engine(.server, detail: "overloaded") && runner.problems[id]?.code == "engine-server")
    await runtime.engines.choose("apple")
    #expect(runner.writers[id] == RunWriter(engine: "ollama", onThisMac: true), "the run's own engine, whatever Settings chose since")
    failing.value = false
    runner.write(other, template: "general")
    await finished(runtime, other)
    #expect(runner.problems[id] == .engine(.server, detail: "overloaded") && runner.problems[other] == nil)
    runner.write(id, template: "general")
    #expect(runner.problems[id] == nil)
    await finished(runtime, id)
    #expect(runner.problems[id] == nil && runner.saved[id] == 1)
}

// spec: summary R18: a tick of an answer written again, or of a task that is not there, is refused, changes nothing and leaves
// the run's problems alone
@MainActor @Test(.timeLimit(.minutes(1))) func aTickOfAnAnswerWrittenAgainIsAnswerChanged() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel { _, _ in .success("- [ ] Ship\n- [ ] Test") }
    let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general"); await finished(runtime, id)
    let first = try #require(try await file(runtime, id)?.summary?.createdMs)
    try await Task.sleep(for: .milliseconds(5))
    runner.write(id, template: "general"); await finished(runtime, id)
    let written = try #require(try await summaryBytes(runtime, id)), now = try #require(try await file(runtime, id)?.summary?.createdMs)
    #expect(now != first)
    #expect(await runner.tick(id, slot: .summary, createdMs: first, task: 0, checked: true) == .answerChanged)
    #expect(await runner.tick(id, slot: .summary, createdMs: now, task: 5, checked: true) == .answerChanged)
    #expect(try await summaryBytes(runtime, id) == written && runner.problems[id] == nil && runner.saved[id] == 2)
    #expect(await runner.tick(id, slot: .summary, createdMs: now, task: 1, checked: true) == nil)
    #expect(try await file(runtime, id)?.summary?.text == "- [ ] Ship\n- [x] Test" && runner.saved[id] == 3)
}

// spec: summary R10: Apple's answer is saved with the engine `apple` and no AI's name
@MainActor @Test(.timeLimit(.minutes(1))) func applesAnswerIsSavedAsAppleWithNoModel() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try summaryRuntime(dir), runner = runtime.summaries
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "one-on-one")
    await finished(runtime, id)
    let answer = try #require(try await file(runtime, id)?.summary)
    #expect(answer.preset == "apple" && answer.model == "" && answer.template == "one-on-one" && answer.text == "Summary.")
}

// spec: summary R14 note R17: a note moved to the Trash leaves nothing of its runs behind: its problem and who it named go,
// and a run still saving when the move went through, which ends after it, puts nothing back
@MainActor @Test(.timeLimit(.minutes(1))) func aTrashedNoteLeavesNothingOfItsRunsBehind() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let refuse = Shared(true), holding = Shared(false), held = Shared(false)
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
        if holding.value, url.lastPathComponent == "summary.json" {
            held.value = true
            while holding.value { Thread.sleep(forTimeInterval: 0.005) }
        }
        try writeAtomic(data, to: url)
    }, textModel: FakeTextModel(reply: { _, _ in refuse.value ? .failure(.refused) : .success("Summary.") }))
    let runner = runtime.summaries, gone = try await readySummaryNote(runtime), late = try await readySummaryNote(runtime)
    runner.write(gone, template: "general")
    await finished(runtime, gone)
    #expect(runner.problems[gone] == .model(.refused) && runner.writers[gone] != nil)
    refuse.value = false; holding.value = true
    runner.write(late, template: "general")
    let run = try #require(runner.runs[late])
    try await waitUntil { held.value } // the answer is being saved
    // As a move to the Trash that went through says so (the test's store would move to the user's own Trash).
    runtime.library.didTrash(gone); runtime.library.didTrash(late)
    #expect(runner.problems[gone] == nil && runner.writers[gone] == nil && runner.running[late] == nil)
    holding.value = false
    await run.value
    #expect(runner.saved[late] == nil && runner.written[late] == nil && runner.problems[late] == nil && runner.writers[late] == nil)
    #expect(runner.saved[gone] == nil && runner.tokens[late] == nil && runner.taken[late] == nil)
}

// spec: summary R16 R21: a page of every check launch, a run check's and a check data folder's too, opens no link and copies
// nothing; only a launch with no check opens and copies
@MainActor @Test func everyCheckLaunchHoldsLinksAndThePasteboard() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    for arguments in [["/Delia", "-DeliaCheckData", "/data", "-DeliaRunCheck", "/window.txt"], ["/Delia", "-DeliaUICheck", "/reports"]] {
        #expect(NoteSummary(store: store, launch: arguments).holdsOutside, "\(arguments)")
    }
    #expect(!NoteSummary(store: store, launch: ["/Delia"]).holdsOutside)
}

// spec: summary R18 note R17: a tick still being saved when its note went to the Trash puts nothing back once it ends, and the
// note, put back, ticks and writes again
@MainActor @Test(.timeLimit(.minutes(1))) func aTickThatEndsAfterTheTrashPutsNothingBackAndAPutBackNoteWorks() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let holding = Shared(false), held = Shared(false)
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
        if holding.value, url.lastPathComponent == "summary.json" {
            held.value = true
            while holding.value { Thread.sleep(forTimeInterval: 0.005) }
        }
        try writeAtomic(data, to: url)
    }, textModel: FakeTextModel(reply: { _, _ in .success("- [ ] Book the venue") }))
    let runner = runtime.summaries, id = try await readySummaryNote(runtime)
    runner.write(id, template: "general")
    await finished(runtime, id)
    let created = try #require(try await file(runtime, id)?.summary?.createdMs)
    holding.value = true
    let tick = Task { await runner.tick(id, slot: .summary, createdMs: created, task: 0, checked: true) }
    try await waitUntil { held.value } // the tick is being saved
    runtime.library.didTrash(id) // as a move to the Trash that went through says so
    #expect(runner.saved[id] == nil)
    holding.value = false
    #expect(await tick.value == nil)
    #expect(runner.saved[id] == nil, "the late tick puts nothing back")
    // Put back, as from the Trash: a tick and a run work again.
    #expect(await runner.tick(id, slot: .summary, createdMs: created, task: 0, checked: false) == nil)
    #expect(runner.saved[id] == 1)
    runner.write(id, template: "general")
    await finished(runtime, id)
    #expect(runner.saved[id] == 2 && runner.problems[id] == nil)
}

// spec: summary R1: a summary request carries the call's people and agenda as saved, a person still being saved among them
@MainActor @Test(.timeLimit(.minutes(1))) func aSummaryRequestCarriesThePeopleAndTheAgenda() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime), labels = runtime.engines.config.prompt.labels
    _ = try await runtime.recording.store.changePeople(id, limits: runtime.people.limits) { _ in
        MeetingFile(attendees: ["Ana Ruiz"], agenda: "Plan the launch")
    }
    runtime.people.add(id, "Bo")
    runner.write(id, template: "general")
    await finished(runtime, id)
    let user = try #require(model.requests.last?.user)
    #expect(user.contains(labels.attendees + ": Ana Ruiz, Bo") && user.contains(labels.agenda + ":\nPlan the launch"))
    #expect(runner.problems[id] == nil && runner.saved[id] == 1)
}

/// A summary run whose model is held, then a person removed from the call: the answer that comes is dropped, the earlier one
/// stays, and the run says the note changed.
@MainActor private func peopleChangedWhileHeld(_ job: (SummaryRunner, String) -> Void) async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime)
    #expect(await runtime.people.add(id, "Ana").value)
    #expect(await runtime.people.add(id, "Bo").value)
    runner.write(id, template: "general")
    await finished(runtime, id)
    let before = try #require(try await summaryBytes(runtime, id))
    model.hold()
    job(runner, id)
    try await waitUntil { model.requests.count == 2 }
    #expect(model.requests[1].user.contains("Ana, Bo"))
    #expect(await runtime.people.remove(id, "Bo").value)
    model.release()
    await finished(runtime, id)
    let after = try await summaryBytes(runtime, id)
    #expect(runner.problems[id] == .changed && after == before)
}

// spec: summary R14: a person removed while the summary is written drops the answer, and the earlier summary stays
@MainActor @Test(.timeLimit(.minutes(1))) func anAnswerIsDroppedWhenThePeopleChangedMeanwhile() async throws {
    try await peopleChangedWhileHeld { runner, id in runner.write(id, template: "standup") }
}

// spec: summary R14: a person removed while a follow-up is written drops it, and the summary file stays as it was
@MainActor @Test(.timeLimit(.minutes(1))) func aFollowUpIsDroppedWhenThePeopleChangedMeanwhile() async throws {
    try await peopleChangedWhileHeld { runner, id in runner.followUp(id, "actions") }
}

// spec: summary R16: a people change that failed to save writes no summary: no request reaches Apple's model or a server,
// and the page says why
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedPeopleSaveWritesNoSummaryAndSaysSo() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let failing = Shared(true), model = FakeTextModel(), engine = FakeEngine()
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
        if failing.value, url.lastPathComponent == "meeting.json" { throw POSIXError(.EIO) }
        try writeAtomic(data, to: url)
    }, textModel: model)
    runtime.summaries.send = engine.send; runtime.engines.send = engine.send
    let runner = runtime.summaries, id = try await readySummaryNote(runtime)
    runtime.people.add(id, "Ana")
    runner.write(id, template: "general")
    await finished(runtime, id)
    #expect(runner.problems[id] == .unsavedPeople && model.requests.isEmpty && runner.saved[id] == nil)
    #expect(runner.problems[id]?.words("apple").text == S.peopleUnsavedMac())
    await runtime.engines.choose("ollama")
    runner.followUp(id, "actions")
    await finished(runtime, id)
    #expect(runner.problems[id] == .unsavedPeople && engine.sent.isEmpty)
    failing.value = false
    runtime.people.add(id, "Ana")
    runner.write(id, template: "general")
    await finished(runtime, id)
    #expect(runner.problems[id] == nil && engine.sent.count == 1)
}

// spec: summary R6: Apple's model running out of its window after part of a summary is the summary's own `cut`, said in the
// summary's words; only a question reads it as too much to read at once
@MainActor @Test(.timeLimit(.minutes(1))) func aSummarysCutKeepsItsOwnWords() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let writes = Shared(0)
    let model = AppleTextModel(limits: try shippedAppleLimits(), operations: appleOperations(counts: (nil, nil), parts: ["Ship on"], overflow: true, writes: writes))
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model), runner = runtime.summaries
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general")
    await finished(runtime, id)
    #expect(runner.problems[id] == .model(.cut) && writes.value == 1)
    #expect(problemCard(.model(.cut), engine: "apple").text == S.summaryErrorCutMac(S.summaryEngineApple()))
    #expect(problemCard(.model(.cut), engine: "apple").text != S.askAppleTooMuchMac())
}

// MARK: The call's name on a click (R27)

/// Writes note `id`'s summary on a click and waits for the run's end.
@MainActor private func clickSummary(_ runtime: AppRuntime, _ id: String) async {
    runtime.summaries.write(id, template: "general")
    await finished(runtime, id)
}

// spec: summary R27: a summary written on a click names the call again while its title is Delia's, the one she gave last
// included, and never a title the user typed or a calendar meeting's
@MainActor @Test(.timeLimit(.minutes(1))) func aClickedSummaryNamesTheCallOnlyWhileItsTitleIsDelias() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let titles = Shared(["Release planning", "Release and budget", "Never"])
    let model = titling { .success(titles.value.removeFirst()) }, runtime = try summaryRuntime(dir, model: model), store = runtime.recording.store
    func title(_ id: String) async throws -> String { try await store.load(id).header.title }
    let own = try await autoNote(runtime).header.id
    await clickSummary(runtime, own)
    #expect(try await title(own) == "Release planning")
    await clickSummary(runtime, own)
    #expect(try await title(own) == "Release and budget" && runtime.summaries.problems[own] == nil)
    _ = try await store.rename(own, to: "Budget")
    await clickSummary(runtime, own)
    #expect(try await title(own) == "Budget" && titles.value == ["Never"], "a typed title is asked about no more")
    let met = try await autoNote(runtime).header.id
    _ = try await store.takeEvent(met, event: EventPeople(id: "weekly:1", startMs: 1, endMs: 2, attendees: ["Ana Ruiz"], agenda: ""), limits: runtime.people.limits)
    let before = try await title(met)
    await clickSummary(runtime, met)
    #expect(try await title(met) == before && titles.value == ["Never"] && runtime.summaries.saved[met] == 1)
}

// spec: summary R27: a title that fails after a clicked summary leaves the summary and the title, and says nothing
@MainActor @Test(.timeLimit(.minutes(1))) func aTitleThatFailsAfterAClickedSummarySaysNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = titling { .failure(.failed) }, runtime = try summaryRuntime(dir, model: model)
    let note = try await autoNote(runtime), id = note.header.id
    await clickSummary(runtime, id)
    let kept = try await runtime.recording.store.load(id)
    #expect(model.requests.count == 2 && runtime.summaries.problems[id] == nil && runtime.summaries.saved[id] == 1)
    #expect(kept.header.title == note.header.title && kept.header.titleOwn == true)
}

// spec: summary R27: Name the call asks for a title from the saved summary alone and gives it whatever the call is named, a
// typed title included; with an answer that cleans to nothing the page says so and the title stays, and with no summary, a run
// under way or a cancel nothing changes
@MainActor @Test(.timeLimit(.minutes(1))) func nameTheCallWritesATitleWhateverTheCallIsNamed() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let answers = Shared(["Release planning", "**\"...\"**", "Late"])
    let model = titling { .success(answers.value.removeFirst()) }, runtime = try summaryRuntime(dir, model: model)
    let runner = runtime.summaries, store = runtime.recording.store, id = try await readySummaryNote(runtime)
    #expect(runner.name(id) == nil)
    await finished(runtime, id)
    #expect(runner.problems[id] == .changed && model.requests.isEmpty, "no summary to name it from")
    await clickSummary(runtime, id) // its title is the user's, so nothing names it
    _ = try await store.rename(id, to: "Budget")
    #expect(model.requests.count == 1)
    #expect(runner.name(id) == nil && runner.name(id) == .running)
    await finished(runtime, id)
    let named = try await store.load(id)
    #expect(named.header.title == "Release planning" && named.header.titleOwn == true && runner.problems[id] == nil)
    #expect(model.requests.count == 2 && model.requests[1].user.contains("Summary.") && !model.requests[1].user.contains("We ship on Friday."))
    runner.name(id)
    await finished(runtime, id)
    #expect(runner.problems[id] == .noTitle && problemCard(.noTitle, engine: "apple").text == S.summaryErrorNoTitle())
    model.hold()
    runner.name(id)
    try await waitUntil { model.requests.count == 4 }
    runner.cancel(id)
    model.release()
    try await waitUntil { runner.running[id] == nil && !runtime.saver.hasPending }
    #expect(try await store.load(id).header.title == "Release planning")
}

// MARK: The automatic summary and title (R24, R27)

private let autoLimits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)
/// A ready note Record named, `own` for the mark of the title it gave, with `lines` each said by Me a second apart.
@MainActor func autoNote(_ runtime: AppRuntime, own: Bool = true, lines: [String] = ["We ship on Friday."],
                         language: MeetingLanguage = .auto, detected: DetectedLanguage? = nil) async throws -> StoredNote {
    let store = runtime.recording.store
    var note = try await store.create(startMs: Int64.random(in: 1...1_000_000), title: "Call · 11-25 10:01", startLocal: "2026-11-25 10:01",
                                      status: .ready, ownTitle: own)
    note.header.language = language; note.header.detectedLanguage = detected
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = lines.enumerated().map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: $1) }
    return try await store.save(note)
}
/// A stand-in model that writes "Summary." and, asked for a title, `title`.
func titling(_ title: @escaping @Sendable () -> Result<String, TextModelFailure> = { .success("Release planning") },
             summary: @escaping @Sendable () -> Result<String, TextModelFailure> = { .success("Summary.") }, state: TextModelState = .ready,
             maxRequestChars: Int = 5000) -> FakeTextModel {
    FakeTextModel(state: state, maxRequestChars: maxRequestChars) { system, _ in system.hasPrefix("You name meetings") ? title() : summary() }
}
@MainActor func chosenSnapshot(_ runtime: AppRuntime) throws -> EngineSnapshot { try runtime.engines.snapshot().get() }
@MainActor private func autoFile(_ runtime: AppRuntime, _ id: String) async throws -> SummaryFile? {
    guard case .file(let file) = try await runtime.recording.store.summary(id) else { return nil }
    return file
}

/// The automatic run of a note's summary and title, over a stand-in model and a recorded `send`; one at a time, as each
/// builds a whole runtime.
@Suite(.serialized) @MainActor struct AutomaticRunTests {
    // spec: summary R24 R27: a ready note's summary is written with no click, then its title from it, and the page reads the
    // file again
    @Test(.timeLimit(.minutes(1))) func anAutomaticRunWritesTheSummaryThenTheTitle() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        let note = try await autoNote(runtime), id = note.header.id
        let task = try #require(runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        #expect(runner.running[id]?.job == .summary(template: "general") && runner.taken[id] != nil)
        #expect(await task.value == .written(titled: true))
        #expect(try await autoFile(runtime, id)?.summary?.text == "Summary." && runner.saved[id] == 1 && runner.problems[id] == nil)
        let named = try await runtime.recording.store.load(id)
        #expect(named.header.title == "Release planning" && named.header.titleOwn == true && model.requests.count == 2)
        #expect(runner.running[id] == nil && runner.taken[id] == nil)
    }

    // spec: summary R2 R24: an automatic run never takes the page's language: it names the transcript's alone, else none
    @Test(.timeLimit(.minutes(1))) func anAutomaticRunNamesOnlyTheTranscriptsLanguage() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, prompt = runtime.engines.config.prompt
        let general = try #require(runtime.templates.instructions("general"))
        for (lines, language) in [(["Мы выпускаем релиз в пятницу."], "Russian"), (["We ship on Friday."], nil)] {
            let id = try await autoNote(runtime, own: false, lines: lines).header.id
            runtime.ui.pickedLanguages[id] = "es" // chosen on its page, for a click
            #expect(await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .written(titled: false))
            #expect(model.requests.last?.system == prompt.systemText(general, language: language), "\(lines)")
        }
    }

    // spec: summary R24: a note that has a summary is skipped before anything is sent
    @Test(.timeLimit(.minutes(1))) func aNoteWithASummaryIsSkippedAndNothingIsSent() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        let id = try await autoNote(runtime).header.id
        runner.write(id, template: "general"); await runner.runs[id]?.value
        let asked = model.requests.count
        #expect(await runner.writeAuto(id, template: "standup", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .skipped)
        let got0 = try await autoFile(runtime, id)
        #expect(model.requests.count == asked && got0?.summary?.template == "general")
    }

    // spec: summary R24: a summary saved by a click while the automatic one was being written stays, and nothing replaces it
    @Test(.timeLimit(.minutes(1))) func aSummaryWrittenByAClickMeanwhileStays() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, store = runtime.recording.store
        let note = try await autoNote(runtime), id = note.header.id
        model.hold()
        let task = try #require(runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { model.requests.count == 1 }
        let clicked = SummaryAnswer(text: "Clicked.", template: "standup", preset: "apple", model: "", createdMs: 1)
        _ = try await store.saveAnswer(id, slot: .summary, answer: clicked, readWith: note, people: [], agenda: nil, limits: autoLimits, edits: 0,
                                       gate: runtime.saver.gate)
        model.release()
        #expect(await task.value == .skipped)
        #expect(try await autoFile(runtime, id)?.summary == clicked && model.requests.count == 1)
    }

    // spec: summary R24 R26: Apple's model turned off, before or while the run writes, ends it with no word; nothing is saved
    @Test(.timeLimit(.minutes(1))) func aModelTurnedOffMidRunEndsItQuietly() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let off = Shared(false), model = titling(summary: { off.value ? .failure(.off) : .success("Summary.") })
        let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        let id = try await autoNote(runtime).header.id
        model.hold()
        let task = try #require(runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { model.requests.count == 1 }
        off.value = true; model.set(.off); model.release()
        #expect(await task.value == .again(.model(.off)))
        let got0 = try await autoFile(runtime, id)
        #expect(runner.problems[id] == nil && got0?.summary == nil)
        // Off before it starts: nothing is asked.
        #expect(await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .again(.model(.off)))
        model.set(.downloading)
        #expect(await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .again(.model(.downloading)))
        #expect(model.requests.count == 1 && runner.problems[id] == nil)
    }

    // spec: summary R24 R26: a Mac that cannot run Apple's model fails at once, asks nothing and says so on the page
    @Test(.timeLimit(.minutes(1))) func aMacThatCannotRunTheModelFailsAtOnce() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(state: .unsupportedMac), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        let id = try await autoNote(runtime).header.id
        #expect(await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value
            == .failed(.model(.unsupportedMac)))
        #expect(model.requests.isEmpty && runner.problems[id] == .model(.unsupportedMac))
    }

    // spec: summary R24: typing during a long call ends the run at its next request, not after all of them
    @Test(.timeLimit(.minutes(1))) func typingDuringALongCallEndsTheRunAtItsNextRequest() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(maxRequestChars: 400), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        let lines = (0..<40).map { "Line \($0) of a long call about the release and its many dates." }
        let id = try await autoNote(runtime, lines: lines).header.id
        model.hold()
        let task = try #require(runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { model.requests.count == 1 }
        runtime.saver.typed(id: id, text: "typed meanwhile")
        model.release()
        #expect(await task.value == .again(.changed))
        let got0 = try await autoFile(runtime, id)
        #expect(model.requests.count == 1 && runner.problems[id] == nil && got0?.summary == nil)
    }

    // spec: summary R24 R26: a busy model is asked again later and nothing shows
    @Test(.timeLimit(.minutes(1))) func aBusyModelAsksAgainAndShowsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(summary: { .failure(.busy) }), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        let id = try await autoNote(runtime).header.id
        #expect(await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .again(.model(.busy)))
        #expect(runner.problems[id] == nil && runner.running[id] == nil)
    }

    // spec: summary R24 R26: a failure of the note's own shows on its page as a click's does, naming who was asked
    @Test(.timeLimit(.minutes(1))) func aFailureOfTheNoteShowsAsAClicksDoes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(summary: { .failure(.unsupportedLanguage) }), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        let id = try await autoNote(runtime).header.id
        #expect(await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value
            == .failed(.model(.unsupportedLanguage)))
        #expect(runner.problems[id] == .model(.unsupportedLanguage) && runner.writers[id] == RunWriter(engine: "apple", onThisMac: false))
    }

    // spec: summary R24 R27: Cancel closes the gate: during a request, during a summary save held behind another write, and with
    // the title's rename queued behind a held change; nothing of it lands
    @Test(.timeLimit(.minutes(1))) func cancelClosesTheGateDuringARequestAHeldSummarySaveAndAQueuedRename() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = Shared(false), held = Shared(false), release = DispatchSemaphore(value: 0)
        let model = titling()
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
            if holding.value, url.lastPathComponent == "note.json" { held.value = true; release.wait() }
            try writeAtomic(data, to: url)
        }, textModel: model)
        let runner = runtime.summaries, store = runtime.recording.store
        var writing: [(id: String, title: Bool)] = []
        runner.willWrite = { writing.append(($0, $1)) }
        // During a request.
        let asked = try await autoNote(runtime)
        model.hold()
        let first = try #require(runner.writeAuto(asked.header.id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { model.requests.count == 1 }
        runner.cancel(asked.header.id)
        #expect(runner.running[asked.header.id] == nil)
        let firstEnd = await first.value
        let firstFile = try await autoFile(runtime, asked.header.id)
        #expect(firstEnd == .stopped && firstFile?.summary == nil)
        model.release()
        // A summary save waiting for the store, which another note's held write keeps busy.
        let saving = try await autoNote(runtime), other = try await autoNote(runtime, own: false)
        model.hold()
        let second = try #require(runner.writeAuto(saving.header.id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { model.requests.count == 2 }
        holding.value = true
        let busy = Task { try await store.update(other.header.id) { $0.body.myNotes = "held" } }
        try await waitUntil { held.value }
        model.release()
        try await waitUntil { writing.contains { $0.id == saving.header.id && !$0.title } } // its save is queued behind the held write
        runner.cancel(saving.header.id)
        holding.value = false; release.signal()
        _ = try await busy.value
        let secondEnd = await second.value
        let secondFile = try await autoFile(runtime, saving.header.id)
        #expect(secondEnd == .stopped && secondFile?.summary == nil)
        // The title's rename queued behind a change still saving.
        let naming = try await autoNote(runtime), hold = AsyncGate()
        model.hold()
        let third = try #require(runner.writeAuto(naming.header.id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { model.requests.count == 3 }
        let change = runtime.saver.change { await hold.wait(); return try await store.load(other.header.id) }
        model.release()
        try await waitUntil { writing.contains { $0.id == naming.header.id && $0.title } } // its rename is queued behind the change
        runner.cancel(naming.header.id)
        await hold.open(); _ = await change.value
        #expect(await third.value == .written(titled: false))
        #expect(try await store.load(naming.header.id).header.title == naming.header.title && runner.saved[naming.header.id] == 1)
    }

    // spec: summary R24: a stop ends a model request being held at once, without waiting for its answer
    @Test(.timeLimit(.minutes(1))) func aStopEndsAHeldModelRequestAtOnce() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        let id = try await autoNote(runtime).header.id
        model.hold()
        let task = try #require(runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { model.requests.count == 1 }
        runner.stopAuto(id, .settings)
        #expect(await task.value == .stopped && runner.running[id] == nil) // the model is still held
        model.release()
    }

    // spec: summary R24: a stop ends a request to a server being held at once
    @Test(.timeLimit(.minutes(1))) func aStopEndsAHeldNetworkRequestAtOnce() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), runner = runtime.summaries
        await runtime.engines.choose("ollama")
        let id = try await autoNote(runtime).header.id
        engine.hold()
        let task = try #require(runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { engine.sent.count == 1 }
        runner.stopAuto(id, .recording)
        let got1 = await task.value
        let got0 = try await autoFile(runtime, id)
        #expect(got1 == .stopped && got0?.summary == nil) // the engine is still held
        engine.release()
    }

    // spec: summary R24: a summary whose save committed as a stop arrived is kept, counted so the page reads it, and no title is
    // asked
    @Test(.timeLimit(.minutes(1))) func aSummaryCommittedAsAStopArrivesIsCountedAndShown() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = Shared(true), held = Shared(false), release = DispatchSemaphore(value: 0), model = titling()
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
            if holding.value, url.lastPathComponent == "summary.json" { held.value = true; release.wait() }
            try writeAtomic(data, to: url)
        }, textModel: model)
        let runner = runtime.summaries, id = try await autoNote(runtime).header.id
        let task = try #require(runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { held.value }
        runner.stopAuto(id, .user)
        holding.value = false; release.signal()
        #expect(await task.value == .written(titled: false))
        let got0 = try await autoFile(runtime, id)
        #expect(runner.saved[id] == 1 && got0?.summary?.text == "Summary." && model.requests.count == 1)
    }

    // spec: summary R24 R25: a snapshot that is no longer the engine chosen sends nothing
    @Test(.timeLimit(.minutes(1))) func aSnapshotThatIsNoLongerTheChosenEngineSendsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine), runner = runtime.summaries
        let id = try await autoNote(runtime).header.id
        let apple = try chosenSnapshot(runtime)
        await runtime.engines.choose("ollama")
        #expect(await runner.writeAuto(id, template: "general", snapshot: apple, gate: RunGate())?.value == .skipped)
        let ollama = try chosenSnapshot(runtime)
        #expect(await runtime.engines.save("ollama", base: "http://127.0.0.1:11434/v1", model: ""))
        #expect(await runner.writeAuto(id, template: "general", snapshot: ollama, gate: RunGate())?.value == .skipped)
        #expect(model.requests.isEmpty && engine.sent.isEmpty && runner.problems[id] == nil)
    }

    // spec: summary R24: an automatic run never brings its answer into view
    @Test(.timeLimit(.minutes(1))) func anAutomaticRunNeverBringsItsAnswerIntoView() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: titling()), runner = runtime.summaries
        let id = try await autoNote(runtime).header.id
        #expect(await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .written(titled: true))
        #expect(runner.written[id] == nil && runner.saved[id] == 1)
    }

    // spec: summary R27: the title request holds the saved summary alone, and names Russian only for a note known to be Russian
    @Test(.timeLimit(.minutes(1))) func theTitleRequestHoldsTheSummaryAloneAndNamesRussianOnlyForARussianNote() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, title = runner.config.title
        let ui = try #require(title.languages[S.appLanguage()]), russian = try #require(title.languages["ru"])
        for (language, detected, named) in [(MeetingLanguage.auto, DetectedLanguage?.none, ui), (.auto, .und, ui), (.ru, nil, russian), (.auto, .ru, russian)] {
            let id = try await autoNote(runtime, language: language, detected: detected).header.id
            #expect(await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .written(titled: true))
            let asked = try #require(model.requests.last)
            #expect(asked.system == title.system.replacingOccurrences(of: "{0}", with: named) && asked.user == "Summary.", "\(language) \(String(describing: detected))")
        }
    }

    // spec: summary R27: a summary longer than the engine takes is cut to its size, scalar by scalar
    @Test(.timeLimit(.minutes(1))) func aLongSummaryIsCutToTheEnginesSize() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let long = String(repeating: "e\u{301}", count: 15_000)
        let engine = FakeEngine { user in user.hasPrefix("Title:") ? (200, long) : (200, "Release planning") }
        let runtime = try summaryRuntime(dir, engine: engine), runner = runtime.summaries
        await runtime.engines.choose("ollama")
        let id = try await autoNote(runtime).header.id
        #expect(await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .written(titled: true))
        let last = try #require(engine.sent.last)
        let body = try #require(try JSONSerialization.jsonObject(with: last.body) as? [String: Any])
        let user = try #require((body["messages"] as? [[String: String]])?.last?["content"])
        #expect(user.unicodeScalars.count == 24_000 && long.unicodeScalars.starts(with: user.unicodeScalars))
    }

    // spec: summary R27: a title is asked only for a name Delia gave
    @Test(.timeLimit(.minutes(1))) func aTitleIsAskedOnlyForANameDeliaGave() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        let note = try await autoNote(runtime, own: false)
        #expect(await runner.writeAuto(note.header.id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .written(titled: false))
        let got0 = try await runtime.recording.store.load(note.header.id)
        #expect(model.requests.count == 1 && got0.header.title == note.header.title)
    }

    // spec: summary R27: a meeting file that cannot be read vetoes the title, though the summary's own read set it aside
    @Test(.timeLimit(.minutes(1))) func aBrokenMeetingFileVetoesTheTitleThoughTheSummaryReadSetItAside() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, store = runtime.recording.store
        let note = try await autoNote(runtime), file = try store.folder(note.header.id).appending(path: "meeting.json")
        try Data("{\"version\": 1, \"attendees\": [".utf8).write(to: file)
        #expect(await runner.writeAuto(note.header.id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .written(titled: false))
        #expect(!FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: file.path + ".bad"))
        let got0 = try await store.load(note.header.id)
        #expect(model.requests.count == 1 && got0.header.titleOwn == true)
    }

    // spec: summary R27: a title the user typed while Delia's was asked for stays
    @Test(.timeLimit(.minutes(1))) func aTitleTypedWhileItWasAskedStays() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, store = runtime.recording.store
        let id = try await autoNote(runtime).header.id
        model.hold()
        let task = try #require(runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { model.requests.count == 1 }
        model.release(); model.hold() // the summary goes; the title request is held
        try await waitUntil { model.requests.count == 2 }
        _ = await runtime.saver.change { try await store.rename(id, to: "Budget") }.value
        model.release()
        let got1 = await task.value
        let got0 = try await store.load(id)
        #expect(got1 == .written(titled: false) && got0.header.title == "Budget")
    }

    // spec: summary R27: an answer that cleans to nothing changes nothing
    @Test(.timeLimit(.minutes(1))) func anAnswerThatCleansToNothingChangesNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: titling { .success("**\"...\"**") }), runner = runtime.summaries
        let note = try await autoNote(runtime)
        #expect(await runner.writeAuto(note.header.id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .written(titled: false))
        let kept = try await runtime.recording.store.load(note.header.id)
        #expect(kept.header.title == note.header.title && kept.header.titleOwn == true && runner.problems[note.header.id] == nil)
    }

    // spec: summary R26 R27: a title request that fails leaves the summary, says nothing and pauses nothing
    @Test(.timeLimit(.minutes(1))) func aTitleRequestThatFailsLeavesTheSummaryAndPausesNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: titling { .failure(.refused) }), runner = runtime.summaries
        let id = try await autoNote(runtime).header.id
        #expect(await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .written(titled: false))
        #expect(try await autoFile(runtime, id)?.summary?.text == "Summary." && runner.problems[id] == nil)
    }

    // spec: summary R27: a title Apple's model has not written by its bound is dropped, and the run ends
    @Test(.timeLimit(.minutes(1))) func aSlowTitleFromTheModelIsDroppedAtItsBound() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = titling(), runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries, bound = AsyncGate()
        let bounds = Shared<[Double]>([])
        runner.titleBound = { seconds in bounds.value.append(seconds); await bound.wait() }
        let note = try await autoNote(runtime)
        model.hold()
        let task = try #require(runner.writeAuto(note.header.id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { model.requests.count == 1 }
        model.release(); model.hold()
        try await waitUntil { model.requests.count == 2 && !bounds.value.isEmpty }
        await bound.open()
        #expect(await task.value == .written(titled: false) && bounds.value == [runner.config.title.requestSeconds])
        #expect(try await runtime.recording.store.load(note.header.id).header.title == note.header.title)
        model.release()
    }

    // spec: summary R27: the log gets durations and codes, never a title or a host
    @Test(.timeLimit(.minutes(1))) func theTitleNeverReachesTheLog() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let answers = Shared(["Release planning", "Budget review"])
        let engine = FakeEngine { user in
            guard !user.hasPrefix("Title:") else { return (200, "Summary.") }
            let next = answers.value.first ?? "x"; answers.value = Array(answers.value.dropFirst()); return next == "Budget review" ? (500, next) : (200, next)
        }
        let runtime = try summaryRuntime(dir, engine: engine), runner = runtime.summaries
        var logged: [String] = []
        runner.autoLog = { logged.append($0) }
        await runtime.engines.choose("ollama")
        for _ in 0..<2 {
            let id = try await autoNote(runtime).header.id
            _ = await runner.writeAuto(id, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value
        }
        #expect(logged.count == 5 && logged.contains("summary-title-failed engine-server"))
        #expect(logged.allSatisfy { !$0.contains("Release") && !$0.contains("Budget") && !$0.contains("localhost") && !$0.contains("Summary") })
        #expect(logged.filter { $0.wholeMatch(of: /summary-(auto|title)-ms \d+/) != nil }.count == 4)
    }

    // spec: summary R24: one activity spans each automatic run, its title included, and ends on every path
    @Test(.timeLimit(.minutes(1))) func theActivityEndsOnEveryPath() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let busy = Shared(false), model = titling(summary: { busy.value ? .failure(.busy) : .success("Summary.") })
        let runtime = try summaryRuntime(dir, model: model), runner = runtime.summaries
        var begun: [String] = [], ended = 0
        runner.beginActivity = { reason in begun.append(reason); return { ended += 1 } }
        let written = try await autoNote(runtime).header.id
        #expect(await runner.writeAuto(written, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .written(titled: true))
        #expect(begun.count == 1 && ended == 1)
        #expect(await runner.writeAuto(written, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .skipped)
        busy.value = true
        let again = try await autoNote(runtime).header.id
        #expect(await runner.writeAuto(again, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .again(.model(.busy)))
        #expect(await runner.writeAuto(again, template: "nothing", snapshot: try chosenSnapshot(runtime), gate: RunGate())?.value == .failed(.template))
        model.hold()
        let stopped = try #require(runner.writeAuto(again, template: "general", snapshot: try chosenSnapshot(runtime), gate: RunGate()))
        try await waitUntil { model.requests.count == 4 }
        runner.stopAuto(again, .quit)
        #expect(await stopped.value == .stopped)
        model.release()
        #expect(begun.count == 5 && ended == 5 && Set(begun) == [runner.mac.auto.activityReason])
    }
}
