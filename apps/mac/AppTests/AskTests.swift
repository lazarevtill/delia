// Ask anything on the Mac (docs/specs/ask.md R2 to R4, R6): the runner over a temporary store, the stand-in model or Apple's
// adapter over stand-ins, and a recorded send, so nothing is generated and no socket opens.
import AppKit
import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import FoundationModels
import SwiftUI
import Synchronization
import Testing

/// The package root, where check-capture-controller.py puts `shared/config/`.
private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
private let apple = RunWriter(engine: SummaryEngines.apple, onThisMac: false)

/// A runner over `runtime`'s engines, notes and saves, whose log goes to `log`.
@MainActor private func runner(_ runtime: AppRuntime, config: AskConfig? = nil, log: Shared<[String]> = Shared([])) -> AskRunner {
    AskRunner(engines: runtime.engines, library: runtime.library, store: runtime.recording.store, saver: runtime.saver, people: runtime.people,
              collections: runtime.collections, summaries: runtime.summaries, config: config ?? runtime.ask.config, limits: runtime.people.limits,
              log: { log.value.append($0) })
}

/// A runner that keeps nothing of what ranking reads (ask R7), so a test counts each ranking by the calls it reads.
@MainActor private func keepingNothing(_ runtime: AppRuntime) -> AskRunner {
    var config = runtime.ask.config
    config.rankCacheBytes = 0
    return runner(runtime, config: config)
}

/// A call, ready unless `status` says otherwise, its id `startMs` and its place newest first, a minute long, with Me saying
/// `lines` a second apart, its summary saved, and its people; listed as the store saved it.
@MainActor @discardableResult private func call(_ runtime: AppRuntime, _ title: String, at startMs: Int64, lines: [String] = ["We ship on Friday."],
                                                 myNotes: String = "", summary: String? = nil, people: [String] = [],
                                                 status: NoteStatus = .ready) async throws -> String {
    let store = runtime.recording.store
    var note = try await store.create(startMs: startMs, title: title, startLocal: "2026-11-18 09:00", status: status)
    note.header.recorded = [.microphone]; note.header.endMs = startMs + 60000; note.body.myNotes = myNotes
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = lines.enumerated().map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: $1) }
    let saved = try await store.save(note), id = saved.header.id
    if let summary {
        _ = try await store.saveAnswer(id, slot: .summary, answer: SummaryAnswer(text: summary, template: "general", preset: "apple", model: "", createdMs: 1),
                                       readWith: saved, people: [], agenda: nil, limits: runtime.people.limits, edits: runtime.saver.gate.count(id),
                                       gate: runtime.saver.gate)
    }
    if !people.isEmpty { _ = try await store.changePeople(id, limits: runtime.people.limits) { _ in MeetingFile(attendees: people) } }
    runtime.library.noteChanged(saved)
    return id
}
/// `count` lines of a long call, each about seventy characters as the request writes it.
private func longLines(_ count: Int) -> [String] { Array(repeating: "We talked about the launch and the budget for a while.", count: count) }

/// Holds a step until the test opens it, and counts who waits.
private final class Gate: Sendable {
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

/// Apple's on-device model's limits as shipped.
func shippedAppleLimits() throws -> SummaryMacConfig.Apple {
    try JSONDecoder().decode(SummaryMacConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary-mac.json"))).apple
}
/// A 4096-token model that accepts every language Delia uses for a brief, so these tests reach the context limit.
/// `counts` gives the instruction and request sizes. Each counted write yields `parts` before any overflow.
func appleOperations(counts: (Int?, Int?), parts: [String] = ["Friday."], overflow: Bool = false, writes: Shared<Int>) -> AppleTextModel.Operations {
    AppleTextModel.Operations(
        availability: { .available }, availabilities: { AsyncStream { $0.yield(.available) } }, contextSize: { 4096 },
        languages: { Set(S.each { S.appLanguage() }) },
        count: { _, _, _ in (counts.0, counts.1, nil) },
        write: { _, _ in
            writes.value += 1
            return AsyncThrowingStream { continuation in
                for part in parts { continuation.yield(part) }
                continuation.finish(throwing: overflow ? LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "")) : nil)
            }
        },
        notes: { _, _, _, _ in AsyncThrowingStream { $0.finish() } })
}

/// One test at a time: each makes a whole runtime on the main actor, and the forty of them at once held it from the other
/// tests of the full run for seconds.
@MainActor @Suite(.serialized) struct AskRunnerTests {
    // MARK: The plan (R2)

    // spec: ask R2: the plan names the newest calls whose blocks fit, newest first, and counts every call from the first that does not
    @MainActor @Test(.timeLimit(.minutes(1))) func thePlanNamesTheNewestCallsThatFitAndCountsTheRest() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: FakeTextModel(maxRequestChars: 1000)), ask = runner(runtime)
        for (i, title) in ["Oldest", "Older", "Newer", "Newest"].enumerated() {
            try await call(runtime, title, at: Int64(i + 1) * 1000, summary: String(repeating: "s", count: 350))
        }
        let plan = await ask.plan(.calls, question: "")
        #expect(plan.ids == ["4000", "3000"] && plan.titles == ["Newest", "Newer"] && plan.left == 2 && plan.target == .onThisMac && plan.blocked == nil)
        #expect(plan.user.hasPrefix("Question: ?\n\nCall 1: Newest (2026-11-18 09:00, 1 min)\nSummary:\nsss") && plan.user.contains("\n\nCall 2: Newer"))
        #expect(plan.user.unicodeScalars.count <= 900)
    }

    // spec: ask R2: a call with a summary goes by it, never by its transcript
    @MainActor @Test(.timeLimit(.minutes(1))) func aSummaryGoesInPlaceOfItsTranscript() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        try await call(runtime, "Planning", at: 1000, lines: ["Never sent: it has a summary."], summary: "## Summary\nShip on Friday.")
        let plan = await ask.plan(.calls, question: " When? ")
        #expect(plan.user == "Question: When?\n\nCall 1: Planning (2026-11-18 09:00, 1 min)\nSummary:\n## Summary\nShip on Friday.")
    }

    // spec: ask R2: a call with neither a summary, My notes nor a line is passed over, and not counted
    @MainActor @Test(.timeLimit(.minutes(1))) func aCallWithNothingToSayIsPassedOver() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        try await call(runtime, "Hiring", at: 1000, lines: [], myNotes: "Hire two")
        try await call(runtime, "Empty", at: 2000, lines: [], myNotes: " \n ")
        let plan = await ask.plan(.calls, question: "Who?")
        #expect(plan.ids == ["1000"] && plan.left == 0 && plan.user.hasSuffix("Call 1: Hiring (2026-11-18 09:00, 1 min)\nMy notes:\nHire two"))
    }

    // spec: ask R2: a call that cannot be read now, or whose summary file cannot, stays out and is counted with the calls left
    // out, and is never said to have nothing to ask about
    @MainActor @Test(.timeLimit(.minutes(1))) func aCallThatCannotBeReadIsCountedNotCalledEmpty() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime), store = runtime.recording.store
        let newer = Data(#"{"version": 99, "summary": null, "followUps": {}}"#.utf8)
        let fine = try await call(runtime, "Sync", at: 1000, summary: "Budget stays."), unread = try await call(runtime, "Planning", at: 2000)
        try newer.write(to: store.folder(unread).appending(path: "summary.json"))
        let plan = await ask.plan(.calls, question: "When?")
        #expect(plan.ids == [fine] && plan.left == 1 && plan.blocked == nil)
        try newer.write(to: store.folder(fine).appending(path: "summary.json"))
        let none = await ask.plan(.calls, question: "When?")
        #expect(none.ids.isEmpty && none.blocked == .unreadable && none.left == 2)
        let words = askBlockWords(try #require(none.blocked), scope: .calls, engine: runtime.engines.chosen)
        #expect(words.text == S.askUnreadableMac() && words.text != S.askNone())
        #expect(askBlockWords(.unreadable, scope: .call(unread), engine: runtime.engines.chosen).text == S.askCallUnreadableMac())
    }

    // spec: ask R2: on a Mac whose model takes 5,000 characters, a question carries what fits 4,500 of them, and no more
    @MainActor @Test(.timeLimit(.minutes(1))) func applesModelCarriesOnlyWhatFitsItsWindow() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(maxRequestChars: 5000), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        for i in 1...3 { try await call(runtime, "Call \(i)", at: Int64(i) * 1000, summary: String(repeating: "s", count: 2000)) }
        let plan = await ask.plan(.calls, question: "When?")
        #expect(plan.ids == ["3000", "2000"] && plan.left == 1 && plan.user.unicodeScalars.count <= 4500)
        await ask.send(.calls, question: "When?", named: plan)
        #expect(model.requests.count == 1 && model.requests[0].user == plan.user)
    }

    // spec: ask R2: a newest call whose summary does not fit even alone is passed over and counted, and the older calls go
    @MainActor @Test(.timeLimit(.minutes(1))) func aCallTooLongAloneIsLeftOutAndTheNextGoes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        try await call(runtime, "Sync", at: 1000, summary: "Budget stays.")
        try await call(runtime, "Retro", at: 2000, summary: "Ship Friday.")
        try await call(runtime, "Quarterly planning", at: 3000, summary: String(repeating: "s", count: 4400))
        let plan = await ask.plan(.calls, question: "What did we decide about the launch?")
        #expect(plan.ids == ["2000", "1000"] && plan.left == 1 && plan.blocked == nil && !plan.user.contains("Quarterly"))
    }

    // spec: ask R2: a newest call with no summary whose transcript does not fit, but whose title, people, agenda and My notes do,
    // stops the list and is named with what to do
    @MainActor @Test(.timeLimit(.minutes(1))) func aCallWithNoSummaryThatDoesNotFitIsNamedWithWhatToDo() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        try await call(runtime, "Sync", at: 1000, summary: "Budget stays.")
        try await call(runtime, "Retro", at: 2000, summary: "Ship Friday.")
        try await call(runtime, "Long call", at: 3000, lines: longLines(120), myNotes: "Venue", people: ["Ana Ruiz"])
        let plan = await ask.plan(.calls, question: "When?")
        #expect(plan.ids.isEmpty && plan.blocked == .needsSummary(title: "Long call") && plan.left == 3)
        let words = askBlockWords(try #require(plan.blocked), scope: .calls, engine: runtime.engines.chosen)
        #expect(words.text == S.askNeedsSummaryMac("Long call") && words.fix == nil && words.text != S.askNone())
    }

    // spec: ask R2: a newest call with no summary whose My notes alone do not fit is passed over and counted, never named with
    // "write its summary", and the older calls go
    @MainActor @Test(.timeLimit(.minutes(1))) func aCallWithNoSummaryWhoseMyNotesAloneAreTooLongIsLeftOutAndTheNextGoes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        try await call(runtime, "Sync", at: 1000, summary: "Budget stays.")
        try await call(runtime, "Retro", at: 2000, lines: ["Ship Friday."])
        try await call(runtime, "Notes", at: 3000, myNotes: String(repeating: "n", count: 5000))
        let plan = await ask.plan(.calls, question: "When?")
        #expect(plan.ids == ["2000", "1000"] && plan.left == 1 && plan.blocked == nil)
    }

    // spec: ask R2: when every call is too long alone, the newest is named, with the button that opens Settings
    @MainActor @Test(.timeLimit(.minutes(1))) func whenEveryCallIsTooLongAloneTheNewestIsNamedWithTheSettingsButton() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        try await call(runtime, "Older", at: 1000, summary: String(repeating: "s", count: 5000))
        try await call(runtime, "Newest", at: 2000, summary: String(repeating: "s", count: 5000))
        let plan = await ask.plan(.calls, question: "When?")
        #expect(plan.ids.isEmpty && plan.blocked == .callTooLong(title: "Newest") && plan.left == 2)
        let words = askBlockWords(try #require(plan.blocked), scope: .calls, engine: runtime.engines.chosen)
        #expect(words.text == S.askTooLongMac("Newest", S.summaryEngineApple()) && words.fix == .settings)
    }

    // spec: ask R2: a call that fits alone but not after the calls carried stops the list, and no older call goes
    @MainActor @Test(.timeLimit(.minutes(1))) func aCallThatFitsAloneButNotAfterTheOthersStopsTheList() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        try await call(runtime, "C", at: 1000, summary: "Short.")
        try await call(runtime, "B", at: 2000, summary: String(repeating: "b", count: 4300))
        try await call(runtime, "A", at: 3000, summary: String(repeating: "a", count: 200))
        let plan = await ask.plan(.calls, question: "When?")
        #expect(plan.ids == ["3000"] && plan.left == 2 && plan.blocked == nil)
    }

    // spec: ask R3 R7: the plan is read with its task: a new keystroke cancels it, and the read stops between calls, here in the
    // ranking, as the question "W" has a word to rank by
    @MainActor @Test(.timeLimit(.minutes(1))) func aNewKeystrokeStopsTheReadBetweenCalls() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime), gate = Gate(), reads = Shared<[String]>([])
        for i in 1...3 { try await call(runtime, "Call \(i)", at: Int64(i) * 1000) }
        let read = ask.readCall
        ask.readCall = { id in
            reads.value.append(id)
            if id == "2000" { await gate.wait() }
            return await read(id)
        }
        let planning = Task { await ask.plan(.calls, question: "W") }
        try await waitUntil { gate.waiting == 1 }
        planning.cancel()
        gate.open()
        _ = await planning.value
        #expect(reads.value == ["3000", "2000"])
    }

    // MARK: The click (R3, R4)

    // spec: ask R3 R8: a click sends the question with exactly the calls the page named, asking for its sources, and the answer
    // shows with them
    @MainActor @Test(.timeLimit(.minutes(1))) func aClickSendsOnlyTheCallsThePageNamed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(reply: { _, _ in .success("Friday, from **Planning**.") }), runtime = try summaryRuntime(dir, model: model)
        let ask = runner(runtime)
        try await call(runtime, "Sync", at: 1000, summary: "Budget stays.")
        try await call(runtime, "Planning", at: 2000, summary: "Ship Friday.")
        let named = await ask.plan(.calls, question: "When do we ship?")
        await ask.send(.calls, question: "When do we ship?", named: named)
        #expect(model.requests.count == 1 && model.requests[0].system == ask.config.sourcesSystem && model.requests[0].user == named.user)
        let answer = try #require(ask.answers[.calls])
        #expect(answer.text == "Friday, from **Planning**." && answer.titles == ["Planning", "Sync"] && !answer.rows.isEmpty)
        #expect(ask.problems[.calls] == nil && ask.asking == nil)
    }

    // spec: ask R3: a call that finished transcribing between the line and the click sends nothing, and the page names it
    @MainActor @Test(.timeLimit(.minutes(1))) func aCallThatBecameReadyMeanwhileSendsNothingAndIsNamedAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        try await call(runtime, "Retro", at: 2000, status: .processing)
        let named = await ask.plan(.calls, question: "When?")
        #expect(named.ids == ["1000"])
        runtime.library.noteChanged(try await runtime.recording.store.update("2000") { $0.header.status = .ready })
        await ask.send(.calls, question: "When?", named: named)
        #expect(model.requests.isEmpty && ask.problems[.calls] == .changed && ask.plans[.calls]?.ids == ["2000", "1000"])
        #expect(askWords(.changed, writer: apple).text == S.askErrorChangedContent())
    }

    // spec: ask R3: the plan of an empty field names the calls and where they go; a click on it asks nothing and says so
    @MainActor @Test(.timeLimit(.minutes(1))) func aBlankQuestionNamesTheCallsAndSendsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let named = await ask.plan(.calls, question: " \n ")
        #expect(named.ids == ["1000"] && named.target == .onThisMac && named.blocked == nil)
        await ask.send(.calls, question: " \n ", named: named)
        #expect(model.requests.isEmpty && ask.problems[.calls] == .blank && askWords(.blank, writer: apple).text == S.askErrorBlank())
    }

    // spec: ask R3 R4: the plan named Apple's model and Settings then chose a server: nothing is sent, to either
    @MainActor @Test(.timeLimit(.minutes(1))) func anEngineChangedMeanwhileSendsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine), ask = runner(runtime)
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let named = await ask.plan(.calls, question: "When?")
        #expect(named.target == .onThisMac)
        #expect(await runtime.engines.choose("ollama"))
        await ask.send(.calls, question: "When?", named: named)
        #expect(engine.sent.isEmpty && model.requests.isEmpty && ask.problems[.calls] == .changed && ask.plans[.calls]?.target == .thisMacServer)
    }

    // spec: ask R3 R4: a click while My notes are saving, then Settings choosing another server the line names alike, sends
    // nothing; nor does a click after the server's AI changed
    @MainActor @Test(.timeLimit(.minutes(1))) func anEngineTheLineNamesAlikeSendsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), ask = runner(runtime), store = runtime.recording.store
        #expect(await runtime.engines.choose("ollama"))
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let named = await ask.plan(.call(id), question: "Who?"), gate = Gate()
        #expect(named.target == .thisMacServer)
        runtime.saver.write = { id, text in await gate.wait(); return try await store.update(id) { $0.body.myNotes = text } }
        runtime.saver.typed(id: id, text: "Budget")
        let asking = Task { await ask.send(.call(id), question: "Who?", named: named) }
        try await waitUntil { gate.waiting == 1 }
        #expect(await runtime.engines.choose("litellm"))
        gate.open()
        await asking.value
        #expect(engine.sent.isEmpty && ask.problems[.call(id)] == .changed && ask.plans[.call(id)]?.target == .thisMacServer)
        #expect(ask.plans[.call(id)]?.engine?.preset == "litellm" && named.engine?.preset == "ollama")
        #expect(await runtime.engines.choose("ollama"))
        let again = await ask.plan(.calls, question: "When?"), shown = runtime.engines.chosen
        #expect(await runtime.engines.save("ollama", base: shown.base, model: "another-ai"))
        await ask.send(.calls, question: "When?", named: again)
        #expect(engine.sent.isEmpty && ask.problems[.calls] == .changed)
    }

    // spec: ask R3: the sentence a click shows when what goes changed since the line holds for each reason it shows for: the
    // calls, the engine or its AI, so it names none of them
    @MainActor @Test func theChangedSentenceFitsEveryReason() {
        let text = askWords(.changed, writer: apple).text.lowercased()
        #expect(!["calls", "call", "engine", "ai", "apple"].contains { text.split(whereSeparator: { !$0.isLetter }).contains(Substring($0)) }, "\(text)")
    }

    // spec: ask R3: the Mac's Ask speaks the Mac's words: in Russian the summary is «итоги», as the Mac's summary keys say,
    // never «сводка», and in Spanish «resumen»; and its count of the calls left out reads plainly in Russian
    @MainActor @Test func askSpeaksTheMacsWordsForTheSummary() throws {
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/strings/catalog.json"))) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        let mac = strings.filter { $0.key.hasPrefix("ask.") && ($0.value["platforms"] as? [String])?.contains("mac") == true }
        #expect(mac.count >= 30)
        for (key, value) in mac {
            let en = (value["en"] as? String ?? "").lowercased(), ru = (value["ru"] as? String ?? "").lowercased(), es = (value["es"] as? String ?? "").lowercased()
            #expect(!ru.contains("сводк"), "\(key)")
            if en.contains("summary") { #expect(ru.contains("итог") && es.contains("resumen"), "\(key)") }
        }
        #expect(strings["ask.left-mac"]?["ru"] as? String == "Не вошло звонков: {0}.")
    }

    // spec: ask R2: the count of the calls left out gives no reason, as some stay out for their size and some as they cannot be
    // read now, in every language
    @MainActor @Test func theCountOfCallsLeftOutGivesNoReason() throws {
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/strings/catalog.json"))) as? [String: Any])
        let left = try #require((catalog["strings"] as? [String: [String: Any]])?["ask.left-mac"])
        for (language, reason) in [("en", "fit"), ("ru", "помест"), ("es", "cab")] {
            let text = try #require(left[language] as? String).lowercased()
            #expect(!text.contains(reason) && text.contains("{0}"), "\(language): \(text)")
        }
    }

    // spec: ask R4 R5: with Apple's model a question and a brief are answered on this Mac, and the recorded send sees nothing
    @MainActor @Test(.timeLimit(.minutes(1))) func withApplesModelNothingReachesTheNetwork() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.", people: ["Ana Ruiz"])
        let brief = AskScope.brief(meeting(ask).id)
        await ask.send(.calls, question: "When?", named: await ask.plan(.calls, question: "When?"))
        await ask.send(.call(id), question: "Who?", named: await ask.plan(.call(id), question: "Who?"))
        await ask.send(brief, question: "", named: await ask.plan(brief, question: ""))
        #expect(model.requests.count == 3 && ask.answers[.calls] != nil && ask.answers[.call(id)] != nil && ask.answers[brief] != nil)
        #expect(engine.sent.isEmpty)
    }

    // spec: ask R3 R4 R8: a server gets the system text and the user text the page named, with the key saved for its host, and
    // nothing of a call left out
    @MainActor @Test(.timeLimit(.minutes(1))) func aServerGetsTheQuestionAndTheNamedCallsWithItsKeyBoundToItsHost() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime), seen = Shared<[(url: URL, headers: [String: String], body: Data)]>([])
        let answer = Data(#"{"choices":[{"message":{"content":"Friday."},"finish_reason":"stop"}]}"#.utf8)
        runtime.engines.send = { url, headers, body, _, _ in seen.value.append((url, headers, body)); return .success((200, answer)) }
        #expect(await runtime.engines.choose("litellm"))
        let shown = runtime.engines.chosen
        #expect(await runtime.engines.saveKey("litellm", "sk-ask-check", base: shown.base, model: shown.model))
        try await call(runtime, "Old call", at: 1000, summary: String(repeating: "o", count: 22000))
        try await call(runtime, "Planning", at: 2000, summary: "Ship Friday.")
        let named = await ask.plan(.calls, question: "When?")
        #expect(named.ids == ["2000"] && named.left == 1 && named.target == .thisMacServer)
        await ask.send(.calls, question: "When?", named: named)
        let sent = try #require(seen.value.first)
        #expect(seen.value.count == 1 && sent.url.host() == "localhost" && sent.headers["authorization"] == "Bearer sk-ask-check")
        let messages = try #require((try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])?["messages"] as? [[String: String]])
        #expect(messages.compactMap { $0["content"] } == [ask.config.sourcesSystem, named.user])
        let body = String(decoding: sent.body, as: UTF8.self)
        #expect(!body.contains("Old call") && !body.contains("oooo") && ask.answers[.calls]?.text == "Friday.")
    }

    // spec: ask R3: one question at a time in the whole app, about one call or across calls
    @MainActor @Test(.timeLimit(.minutes(1))) func oneQuestionAtATime() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let named = await ask.plan(.calls, question: "When?"), one = await ask.plan(.call(id), question: "Who?")
        model.hold()
        let first = Task { await ask.send(.calls, question: "When?", named: named) }
        try await waitUntil { model.requests.count == 1 }
        #expect(ask.asking == .calls)
        await ask.send(.call(id), question: "Who?", named: one)
        #expect(ask.problems[.call(id)] == .running && model.requests.count == 1)
        #expect(askWords(.running, writer: apple).text == S.askErrorRunningMac())
        model.release()
        await first.value
        #expect(ask.answers[.calls] != nil && ask.asking == nil && ask.problems[.calls] == nil)
    }

    // spec: ask R3: Cancel ends the question at once; an answer that comes after it is dropped, and nothing shows as a failure
    @MainActor @Test(.timeLimit(.minutes(1))) func aCancelledQuestionShowsNoAnswerAndNoFailure() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine)
        let logged = Shared<[String]>([]), ask = runner(runtime, log: logged)
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        model.hold()
        let named = await ask.plan(.calls, question: "When?")
        let first = Task { await ask.send(.calls, question: "When?", named: named) }
        try await waitUntil { model.requests.count == 1 }
        ask.cancel()
        #expect(ask.asking == nil)
        await first.value
        model.release()
        #expect(ask.answers[.calls] == nil && ask.problems[.calls] == nil)
        // A server that answers after the Cancel, as one that ignores it would.
        #expect(await runtime.engines.choose("ollama"))
        engine.hold(cancellable: false)
        let server = await ask.plan(.calls, question: "When?")
        let second = Task { await ask.send(.calls, question: "When?", named: server) }
        try await waitUntil { engine.sent.count == 1 }
        ask.cancel()
        engine.release()
        await second.value
        #expect(ask.answers[.calls] == nil && ask.problems[.calls] == nil && ask.asking == nil && logged.value.isEmpty)
    }

    // spec: ask R6: the line said the transcript stays out, and My notes shortened while they save let it fit: the click sends
    // nothing, the line says the transcript goes, and a new click is needed
    @MainActor @Test(.timeLimit(.minutes(1))) func aTranscriptTheLineLeftOutIsNotSentWhenItFitsMeanwhile() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime), store = runtime.recording.store
        let id = try await call(runtime, "Planning", at: 1000, lines: longLines(45), myNotes: String(repeating: "n", count: 2000), summary: "Ship Friday.")
        let named = await ask.plan(.call(id), question: "Who?"), gate = Gate()
        #expect(named.ids == [id] && named.withoutTranscript)
        runtime.saver.write = { id, text in await gate.wait(); return try await store.update(id) { $0.body.myNotes = text } }
        runtime.saver.typed(id: id, text: "Hi")
        let asking = Task { await ask.send(.call(id), question: "Who?", named: named) }
        try await waitUntil { gate.waiting == 1 }
        gate.open()
        await asking.value
        #expect(model.requests.isEmpty && ask.problems[.call(id)] == .changed)
        #expect(ask.plans[.call(id)]?.withoutTranscript == false && ask.plans[.call(id)]?.user.contains("Transcript:") == true)
    }

    // spec: ask R3 R4: an AI, or an address, that differs from the one the line was read for only in how an accent is written
    // is another engine: the click sends nothing
    @MainActor @Test(.timeLimit(.minutes(1))) func anEngineThatDiffersOnlyInHowAnAccentIsWrittenSendsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), ask = runner(runtime), engines = runtime.engines
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        #expect(await engines.choose("ollama"))
        let base = engines.chosen.base
        #expect(await engines.save("ollama", base: base, model: "caf\u{E9}"))
        let byModel = await ask.plan(.calls, question: "When?")
        // Through another AI, as a save of one Swift holds equal changes nothing.
        #expect(await engines.save("ollama", base: base, model: "other"))
        #expect(await engines.save("ollama", base: base, model: "cafe\u{301}"))
        #expect(engines.chosen.model.unicodeScalars.elementsEqual("cafe\u{301}".unicodeScalars))
        await ask.send(.calls, question: "When?", named: byModel)
        #expect(engine.sent.isEmpty && ask.problems[.calls] == .changed)
        #expect(await engines.save("ollama", base: "http://localhost:11434/caf\u{E9}/v1", model: "llama3"))
        let byPath = await ask.plan(.calls, question: "When?")
        #expect(await engines.save("ollama", base: "http://localhost:11434/other/v1", model: "llama3"))
        #expect(await engines.save("ollama", base: "http://localhost:11434/cafe\u{301}/v1", model: "llama3"))
        await ask.send(.calls, question: "When?", named: byPath)
        #expect(engine.sent.isEmpty && ask.problems[.calls] == .changed, "\(String(describing: byPath.engine)) \(engines.chosen.base)")
    }

    // spec: ask R3: leaving a page ends its question as Cancel does: an answer that comes after is dropped, no failure shows,
    // another page can ask at once, and nothing of the page stays, its plan included; the window closed leaves every page
    @MainActor @Test(.timeLimit(.minutes(1))) func leavingThePageEndsItsQuestionAndKeepsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        #expect(await runtime.engines.choose("ollama"))
        engine.hold(cancellable: false) // a server that answers after it is let go
        let named = await ask.plan(.calls, question: "When?")
        ask.plans[.calls] = named // as the page shows it
        let asking = Task { await ask.send(.calls, question: "When?", named: named) }
        try await waitUntil { engine.sent.count == 1 }
        ask.leave(.calls)
        #expect(ask.asking == nil && ask.plans[.calls] == nil)
        engine.release()
        await asking.value
        #expect(ask.answers[.calls] == nil && ask.problems[.calls] == nil && engine.sent.count == 1)
        let one = await ask.plan(.call(id), question: "Who?")
        await ask.send(.call(id), question: "Who?", named: one)
        #expect(ask.answers[.call(id)] != nil && ask.problems[.call(id)] == nil)
        ask.plans[.call(id)] = one
        ask.leaveAll()
        #expect(ask.plans.isEmpty && ask.answers.isEmpty && ask.asking == nil)
    }

    // spec: ask R3: a failure is said in the summary's words, naming who was asked
    @MainActor @Test(.timeLimit(.minutes(1))) func aFailureIsShownInTheSummarysWords() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(reply: { _ in (500, "boom") }), runtime = try summaryRuntime(dir, engine: engine), ask = runner(runtime)
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        #expect(await runtime.engines.choose("ollama"))
        await ask.send(.calls, question: "When?", named: await ask.plan(.calls, question: "When?"))
        #expect(ask.problems[.calls] == .failed(.engine(.server, detail: "boom")) && ask.answers[.calls] == nil)
        let words = askWords(try #require(ask.problems[.calls]), writer: try #require(ask.writers[.calls]))
        #expect(words.text == S.summaryErrorServerMac(S.summaryEngineOllama()) && words.fix == .settings)
    }

    // spec: ask R2 R3: Apple's count refusing the request before it writes is too much for it to read at once, with the button
    // that opens Settings, and nothing is written
    @MainActor @Test(.timeLimit(.minutes(1))) func applesCountRefusingTheRequestSaysItWasTooMuchWithTheSettingsButton() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let writes = Shared(0), model = AppleTextModel(limits: try shippedAppleLimits(), operations: appleOperations(counts: (215, 3000), writes: writes))
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model), ask = runner(runtime)
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        await ask.send(.calls, question: "When?", named: await ask.plan(.calls, question: "When?"))
        #expect(ask.problems[.calls] == .appleTooMuch && ask.answers[.calls] == nil && writes.value == 0)
        let words = askWords(.appleTooMuch, writer: apple)
        #expect(words.text == S.askAppleTooMuchMac() && words.fix == .settings)
    }

    // spec: ask R2 R3: with no count, the request goes by its characters; the model running out of its window after part of the
    // answer is the size refusal, with nothing of the partial answer shown and nothing asked again
    @MainActor @Test(.timeLimit(.minutes(1))) func withNoCountAModelRunningOutAfterItBeganEndsTheRunWithNoPartialAnswerAndNoRetry() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let writes = Shared(0)
        let model = AppleTextModel(limits: try shippedAppleLimits(), operations: appleOperations(counts: (nil, nil), parts: ["Ship on"], overflow: true, writes: writes))
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model), ask = runner(runtime)
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        await ask.send(.calls, question: "When?", named: await ask.plan(.calls, question: "When?"))
        #expect(ask.problems[.calls] == .appleTooMuch && ask.answers[.calls] == nil && writes.value == 1)
        #expect(askWords(.appleTooMuch, writer: apple).fix == .settings)
    }

    // spec: ask R2 R3: a question about one call refused for size names that call as too long, with the Settings button
    @MainActor @Test(.timeLimit(.minutes(1))) func oneCallRefusedForSizeIsNamedAsTooLong() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let writes = Shared(0), model = AppleTextModel(limits: try shippedAppleLimits(), operations: appleOperations(counts: (215, 3000), writes: writes))
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        await ask.send(.call(id), question: "Who?", named: await ask.plan(.call(id), question: "Who?"))
        #expect(ask.problems[.call(id)] == .callTooLong(title: "Planning") && writes.value == 0)
        let words = askWords(.callTooLong(title: "Planning"), writer: apple)
        #expect(words.text == S.askTooLongMac("Planning", S.summaryEngineApple()) && words.fix == .settings)
    }

    // spec: ask R3: Apple Intelligence turned off while it answers ends the question in Ask's words, never the summary's promise,
    // and nothing is asked again once it is back
    @MainActor @Test(.timeLimit(.minutes(1))) func aModelTurnedOffDuringAQuestionSaysSoInAsksWordsAndAsksNothingAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let off = Shared(false), model = FakeTextModel(reply: { _, _ in off.value ? .failure(.off) : .success("Friday.") })
        let runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let named = await ask.plan(.calls, question: "When?")
        model.hold()
        let asking = Task { await ask.send(.calls, question: "When?", named: named) }
        try await waitUntil { model.requests.count == 1 }
        model.set(.off); off.value = true
        model.release()
        await asking.value
        #expect(ask.problems[.calls] == .failed(.model(.off)))
        let words = askWords(try #require(ask.problems[.calls]), writer: apple)
        #expect(words.text == S.askAppleOffMac() && words.text != S.summaryAppleOff() && words.fix == .appleSettings)
        model.set(.ready); off.value = false
        #expect(await ask.plan(.calls, question: "When?").blocked == nil)
        #expect(model.requests.count == 1)
    }

    // spec: ask R3: Apple's model not ready holds Ask with Ask's own sentence and its one button; a language it does not write is
    // said the same way; nothing waits for it
    @MainActor @Test(.timeLimit(.minutes(1))) func applesModelNotReadyHoldsAskWithAsksOwnSentenceAndItsOneButton() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(reply: { _, _ in .failure(.unsupportedLanguage) }), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let states: [(TextModelState, String, SummaryFix?)] = [(.off, S.askAppleOffMac(), .appleSettings), (.downloading, S.askAppleDownloadingMac(), nil),
                                                               (.unsupportedMac, S.askAppleUnsupportedMac(), .settings)]
        for (state, text, fix) in states {
            model.set(state)
            let plan = await ask.plan(.calls, question: "When?")
            #expect(plan.blocked == .model(state) && plan.ids.isEmpty, "\(state)")
            let words = askBlockWords(try #require(plan.blocked), scope: .calls, engine: runtime.engines.chosen)
            #expect(words.text == text && words.fix == fix, "\(state)")
            await ask.send(.calls, question: "When?", named: plan)
            #expect(ask.problems[.calls] == nil, "\(state): the line says it")
        }
        #expect(model.requests.isEmpty)
        model.set(.ready)
        await ask.send(.calls, question: "¿Cuándo?", named: await ask.plan(.calls, question: "¿Cuándo?"))
        let words = askWords(try #require(ask.problems[.calls]), writer: apple)
        #expect(words.text == S.askAppleLanguageMac() && words.text != S.summaryAppleLanguage() && words.fix == .settings)
    }

    // spec: ask R3: the log keeps a question's duration or its failure's code, never the question, the answer, a title or a name
    @MainActor @Test(.timeLimit(.minutes(1))) func nothingIsLoggedButADurationOrACode() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let fail = Shared(false), model = FakeTextModel(reply: { _, _ in fail.value ? .failure(.refused) : .success("Secret answer.") })
        let logged = Shared<[String]>([]), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime, log: logged)
        let id = try await call(runtime, "Secret title", at: 1000, summary: "Secret summary.", people: ["Secret Person"])
        await ask.send(.calls, question: "Secret question?", named: await ask.plan(.calls, question: "Secret question?"))
        fail.value = true
        await ask.send(.call(id), question: "Secret question?", named: await ask.plan(.call(id), question: "Secret question?"))
        #expect(logged.value.count == 2)
        #expect(logged.value[0].wholeMatch(of: /ask-ms \d+/) != nil && logged.value[1] == "ask-failed model-refused")
        #expect(!logged.value.contains { $0.contains("Secret") })
    }

    // MARK: Sources (R7, R8)

    // spec: ask R7: a question across calls offers first the calls its words are in, a collection's name read as a title is, and
    // a call that cannot be read now last; a question with no word and no day keeps them newest first and reads no call to rank
    @MainActor @Test(.timeLimit(.minutes(1))) func aQuestionAcrossCallsOffersFirstTheCallsItsWordsAreIn() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime), store = runtime.recording.store, reads = Shared(0)
        let budget = try await call(runtime, "Budget review", at: 1000, summary: "Prices go up in March.")
        let standup = try await call(runtime, "Standup", at: 2000, summary: "Shipped the build.")
        let retro = try await call(runtime, "Retro", at: 3000, summary: "Keep the demos short.")
        let unread = try await call(runtime, "Planning", at: 4000, summary: "Plan the budget.")
        try Data(#"{"version": 99, "summary": null, "followUps": {}}"#.utf8).write(to: store.folder(unread).appending(path: "summary.json"))
        #expect(await runtime.collections.change(.add(name: "Budget")).value)
        #expect(await runtime.collections.change(.move(note: retro, collection: "collection-1")).value)
        let read = ask.readCall
        ask.readCall = { reads.value += 1; return await read($0) }
        let plan = await ask.plan(.calls, question: "What about the budget?")
        #expect(plan.ids == [retro, budget, standup] && plan.titles == ["Retro", "Budget review", "Standup"] && plan.left == 1 && plan.blocked == nil)
        #expect(plan.starts == Array(repeating: "2026-11-18 09:00", count: 3) && plan.user.contains("\n\nCall 1: Retro (2026-11-18 09:00, 1 min)"))
        reads.value = 0
        let blank = await ask.plan(.calls, question: " ? ")
        #expect(blank.ids == [retro, standup, budget] && blank.left == 1 && reads.value == 4)
    }

    // spec: ask R3 R7: the click keeps the order the line was ranked in while the ready calls, the question and the engine are
    // the same, so it reads only the calls it offers; a call ready meanwhile ranks them again, and nothing is sent; its runner
    // keeps nothing of what ranking reads, so each ranking reads every call
    @MainActor @Test(.timeLimit(.minutes(1))) func theClickKeepsTheLinesOrderWhileTheReadyCallsAreTheSame() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = keepingNothing(runtime), reads = Shared(0)
        for (i, title) in ["Budget", "Retro", "Standup"].enumerated() { try await call(runtime, title, at: Int64(i + 1) * 1000, summary: "Notes on \(title).") }
        let read = ask.readCall
        ask.readCall = { reads.value += 1; return await read($0) }
        let named = await ask.plan(.calls, question: "budget?")
        #expect(named.ids == ["1000", "3000", "2000"] && reads.value == 6)
        reads.value = 0
        await ask.send(.calls, question: "budget?", named: named)
        #expect(reads.value == 3 && model.requests.count == 1 && model.requests[0].user == named.user)
        try await call(runtime, "Budget again", at: 4000, summary: "More budget.")
        reads.value = 0
        await ask.send(.calls, question: "budget?", named: named)
        #expect(reads.value == 8 && model.requests.count == 1 && ask.problems[.calls] == .changed)
    }

    // spec: ask R3 R7: a click for another question than the line's ranks the calls again; its runner keeps nothing of what
    // ranking reads, so the ranking reads every call
    @MainActor @Test(.timeLimit(.minutes(1))) func theClickRanksAgainForAnotherQuestion() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = keepingNothing(runtime), reads = Shared(0)
        for (i, title) in ["Budget", "Retro", "Standup"].enumerated() { try await call(runtime, title, at: Int64(i + 1) * 1000, summary: "Notes on \(title).") }
        let read = ask.readCall
        ask.readCall = { reads.value += 1; return await read($0) }
        let named = await ask.plan(.calls, question: "budget?")
        reads.value = 0
        await ask.send(.calls, question: "budget now?", named: named)
        #expect(reads.value == 6 && model.requests.count == 1)
    }

    // spec: ask R3 R7: a click after Settings chose another engine than the line's ranks the calls again, and sends nothing; its
    // runner keeps nothing of what ranking reads, so the ranking reads every call
    @MainActor @Test(.timeLimit(.minutes(1))) func theClickRanksAgainForAnotherEngine() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), engine = FakeEngine(), runtime = try summaryRuntime(dir, model: model, engine: engine)
        let ask = keepingNothing(runtime), reads = Shared(0)
        for (i, title) in ["Budget", "Retro", "Standup"].enumerated() { try await call(runtime, title, at: Int64(i + 1) * 1000, summary: "Notes on \(title).") }
        let read = ask.readCall
        ask.readCall = { reads.value += 1; return await read($0) }
        let named = await ask.plan(.calls, question: "budget?")
        #expect(await runtime.engines.choose("ollama"))
        reads.value = 0
        await ask.send(.calls, question: "budget?", named: named)
        #expect(reads.value == 6 && model.requests.isEmpty && engine.sent.isEmpty && ask.problems[.calls] == .changed)
    }

    // spec: ask R3: Ask and Return act on the plan the page drew them with: drawn while the line was still being read, they send
    // nothing although a plan was published since, and the page says the line is still being read; an empty field then says
    // nothing; once the page shows the line, a click sends the calls it names
    @MainActor @Test(.timeLimit(.minutes(1))) func askSendsOnlyThePlanThePageShowed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runtime.ask
        try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        ask.plans[.calls] = await ask.plan(.calls, question: "When?") // published after the page drew Ask and Return
        for _ in 0..<2 { await askClick(runtime, .calls, question: "When?", shown: nil)?.value } // Ask's action, then Return's
        #expect(model.requests.isEmpty && ask.asking == nil && ask.answers[.calls] == nil && ask.problems[.calls] == .planning)
        ask.problems[.calls] = nil
        await askClick(runtime, .calls, question: " ", shown: nil)?.value
        #expect(model.requests.isEmpty && ask.problems[.calls] == nil)
        let shown = try #require(ask.plans[.calls]) // drawn again, the page shows the line
        await askClick(runtime, .calls, question: "When?", shown: shown)?.value
        #expect(model.requests.count == 1 && model.requests.first?.user == shown.user && ask.answers[.calls] != nil)
    }

    // spec: ask R3 R7: the plan of a question across calls is read again when a ready call's collection is renamed or deleted,
    // as the ranking reads its name
    @MainActor @Test(.timeLimit(.minutes(1))) func aCollectionRenamedOrDeletedReadsThePlanAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), id = try await call(runtime, "Retro", at: 1000, summary: "Went well.")
        #expect(await runtime.collections.change(.add(name: "Budget")).value)
        #expect(await runtime.collections.change(.move(note: id, collection: "collection-1")).value)
        runtime.ui.windowOpen = true
        func key() -> AskPlanKey? { askPlanKey(runtime, .calls, question: "budget", model: .ready) }
        let moved = try #require(key())
        #expect(await runtime.collections.change(.rename(id: "collection-1", name: "Demos")).value)
        let renamed = try #require(key())
        #expect(renamed != moved)
        #expect(await runtime.collections.change(.delete(id: "collection-1")).value)
        #expect(key() != renamed && key() != nil)
    }

    // spec: ask R3 R7: a click after a ready call's collection was renamed or deleted ranks the calls again, as its name ranked
    // them, and sends nothing when the order changed
    @MainActor @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func theClickRanksAgainAfterACollectionChanges(deleted: Bool) async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime), reads = Shared(0)
        let budget = try await call(runtime, "Budget review", at: 1000, summary: "Prices go up in March.")
        let standup = try await call(runtime, "Standup", at: 2000, summary: "Shipped the build.")
        let retro = try await call(runtime, "Retro", at: 3000, summary: "Keep the demos short.")
        #expect(await runtime.collections.change(.add(name: "Budget")).value)
        #expect(await runtime.collections.change(.move(note: retro, collection: "collection-1")).value)
        let read = ask.readCall
        ask.readCall = { reads.value += 1; return await read($0) }
        let named = await ask.plan(.calls, question: "budget?")
        #expect(named.ids == [retro, budget, standup])
        let change: CollectionChange = deleted ? .delete(id: "collection-1") : .rename(id: "collection-1", name: "Demos")
        #expect(await runtime.collections.change(change).value)
        reads.value = 0
        await ask.send(.calls, question: "budget?", named: named)
        #expect(reads.value == 3 && model.requests.isEmpty && ask.problems[.calls] == .changed && ask.plans[.calls]?.ids == [budget, retro, standup])
    }

    // spec: ask R7: the local day a question's today and yesterday name is written as a note's start is, in the Mac's zone
    @MainActor @Test func theLocalDayIsWrittenAsANotesStartIs() throws {
        let instant = Date(timeIntervalSince1970: 1_772_323_200) // 2026-03-01 00:00 UTC
        #expect(localDay(instant, zone: try #require(TimeZone(identifier: "UTC"))) == "2026-03-01")
        #expect(localDay(instant, zone: try #require(TimeZone(identifier: "America/New_York"))) == "2026-02-28")
    }

    // spec: ask R7: what ranking reads of each call is kept by the call's version, so a later plan reads only the calls that
    // changed, and the order is the one a plan that kept nothing gives: after a note's change, a rename, a summary or people
    // saved, a collection's change and a call trashed; the window's close lets it go
    @MainActor @Test(.timeLimit(.minutes(1))) func theRankingKeepsWhatItReadAndOrdersAsAPlanThatKeptNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(reply: { _, _ in .success("Ana moves the launch to March.") })
        let runtime = try summaryRuntime(dir, model: model), store = runtime.recording.store, ask = runner(runtime), reads = Shared(0)
        let budget = try await call(runtime, "Budget review", at: 1000, summary: "Prices go up in March.", people: ["Ana Ruiz"])
        let standup = try await call(runtime, "Standup", at: 2000, lines: ["The budget is fine."])
        let retro = try await call(runtime, "Retro", at: 3000, myNotes: "launch notes")
        let launch = try await call(runtime, "Launch", at: 4000, summary: "We launch in May.")
        let read = ask.readCall
        ask.readCall = { reads.value += 1; return await read($0) }
        let question = "budget launch march ana?"
        /// The order this runner ranks now, how many calls it read to rank, beyond the calls it offers, and the order a runner
        /// that kept nothing ranks now.
        func ranked() async -> (order: [String], reads: Int, uncached: [String]) {
            reads.value = 0
            let plan = await ask.plan(.calls, question: question)
            #expect(plan.left == 0 && plan.blocked == nil, "every call is offered, and read once to be offered")
            return (plan.order?.order ?? [], reads.value - plan.ids.count, await runner(runtime).plan(.calls, question: question).order?.order ?? [])
        }
        let first = await ranked()
        #expect(first.order == [budget, launch, retro, standup] && first.uncached == first.order && first.reads == 4)
        let again = await ranked()
        #expect(again.order == first.order && again.uncached == again.order && again.reads == 0, "nothing changed, so nothing is read to rank")
        runtime.library.noteChanged(try await store.update(standup) { $0.body.myNotes = "March launch with Ana" })
        let changed = await ranked()
        #expect(changed.order == [budget, standup, launch, retro] && changed.uncached == changed.order && changed.reads == 1)
        runtime.library.noteChanged(try await store.update(retro) { $0.header.title = "Budget March" })
        let renamed = await ranked()
        #expect(renamed.order == [budget, retro, standup, launch] && renamed.uncached == renamed.order && renamed.reads == 1)
        runtime.summaries.write(launch, template: "general")
        await runtime.summaries.runs[launch]?.value
        let summarised = await ranked()
        #expect(summarised.order == [budget, launch, retro, standup] && summarised.uncached == summarised.order && summarised.reads == 1)
        #expect(await runtime.people.add(standup, "Budget Lead").value)
        let people = await ranked()
        #expect(people.order == [standup, budget, launch, retro] && people.uncached == people.order && people.reads == 1)
        #expect(await runtime.collections.change(.add(name: "Ana's launch")).value)
        #expect(await runtime.collections.change(.move(note: retro, collection: "collection-1")).value)
        let collected = await ranked()
        #expect(collected.order == [retro, standup, launch, budget] && collected.uncached == collected.order && collected.reads == 0)
        // Moved to the Trash, as `NotesLibrary.trash` tells the app, with its folder kept out of the real Trash.
        runtime.library.didTrash(budget); runtime.library.noteRemoved(budget)
        let trashed = await ranked()
        #expect(trashed.order == [retro, standup, launch] && trashed.uncached == trashed.order && trashed.reads == 0)
        ask.leaveAll()
        #expect(await ranked().reads == 3, "the window closed let what was kept go")
    }

    // spec: ask R7: the window closed while a plan still reads to rank lets what ranking kept go, and what that plan reads after
    // is not kept either
    @MainActor @Test(.timeLimit(.minutes(1))) func theWindowClosedWhileAPlanReadsKeepsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime), gate = Gate(), reads = Shared(0)
        for i in 1...3 { try await call(runtime, "Call \(i)", at: Int64(i) * 1000, summary: "Budget \(i).") }
        let read = ask.readCall
        ask.readCall = { id in
            reads.value += 1
            if id == "2000" { await gate.wait() }
            return await read(id)
        }
        let planning = Task { await ask.plan(.calls, question: "budget?") }
        try await waitUntil { gate.waiting == 1 } // the ranking read the newest call and holds on the next
        ask.leaveAll()
        gate.open()
        _ = await planning.value
        reads.value = 0
        let plan = await ask.plan(.calls, question: "budget?")
        #expect(plan.left == 0 && reads.value - plan.ids.count == 3, "every call read to rank again: nothing stayed kept with the window closed")
    }

    // spec: ask R7: what ranking keeps never passes `rankCacheBytes`: the newest calls that fit are kept, the others read again at
    // each plan, and the order stays a plan's that kept nothing
    @MainActor @Test(.timeLimit(.minutes(1))) func theRankingKeepsNoMoreThanItsBudget() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), store = runtime.recording.store
        for i in 1...4 { try await call(runtime, "Call \(i)", at: Int64(i) * 1000, summary: "Budget \(i).") }
        var config = runtime.ask.config
        config.rankCacheBytes = ["4000", "3000"].compactMap { store.readAskCall($0, limits: runtime.people.limits).map { AskRanking.Text($0).bytes } }.reduce(0, +)
        let ask = runner(runtime, config: config), reads = Shared<[String]>([]), read = ask.readCall
        ask.readCall = { reads.value.append($0); return await read($0) }
        let first = await ask.plan(.calls, question: "budget?")
        reads.value = []
        let second = await ask.plan(.calls, question: "budget?")
        #expect(reads.value == ["2000", "1000", "4000", "3000", "2000", "1000"], "the two older calls read to rank, then every call offered")
        let uncached = await runner(runtime).plan(.calls, question: "budget?")
        #expect(second == first && second.order?.order == uncached.order?.order)
    }

    // spec: ask R7: a plan across 300 ready calls, each with a 200-line transcript, a summary and its people, read and ranked,
    // then a second plan, which reads none of them to rank; their times printed for docs/platforms/mac.md; it runs in check-all's
    // timing pass, after the rest
    @MainActor @Test(.timeLimit(.minutes(3))) func aPlanAcrossThreeHundredCallsIsTimed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        for i in 1...300 {
            try await call(runtime, "Call \(i)", at: Int64(i) * 1000, lines: longLines(200), summary: "We talked about the launch in week \(i).",
                           people: ["Ana Ruiz", "Person \(i)"])
        }
        func ms(_ took: Duration) -> Int64 { took.components.seconds * 1000 + took.components.attoseconds / 1_000_000_000_000_000 }
        let question = "What did we decide about the budget and the launch?"
        let began = ContinuousClock.now
        let plan = await ask.plan(.calls, question: question)
        let took = ContinuousClock.now - began, again = ContinuousClock.now
        let second = await ask.plan(.calls, question: question)
        print("ask-plan-ms \(ms(took)) second \(ms(ContinuousClock.now - again)) over 300 calls")
        #expect(plan.blocked == nil && !plan.ids.isEmpty && second == plan)
    }

    // spec: ask R8: a question across calls goes with `sourcesSystem`, asking for its sources; a question about one call and a
    // brief go with `system`
    @MainActor @Test(.timeLimit(.minutes(1))) func onlyAQuestionAcrossCallsAsksForItsSources() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.", people: ["Ana Ruiz"])
        let brief = AskScope.brief(meeting(ask).id)
        await ask.send(.calls, question: "When?", named: await ask.plan(.calls, question: "When?"))
        await ask.send(.call(id), question: "Who?", named: await ask.plan(.call(id), question: "Who?"))
        await ask.send(brief, question: "", named: await ask.plan(brief, question: ""))
        #expect(model.requests.map(\.system) == [ask.config.sourcesSystem, ask.config.system, ask.config.system])
        #expect(ask.config.sourcesSystem != ask.config.system && ask.config.sourcesSystem.contains("[2]"))
    }

    // spec: ask R8: an answer across calls shows each mark of a call it was asked with as a source, with the time its sentence
    // gives, and then no list of the calls; one with no such mark lists them; a question about one call and a brief show none
    @MainActor @Test(.timeLimit(.minutes(1))) func anAnswersMarksAreItsSourcesAndOnlyAnAnswerWithNoneListsItsCalls() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let reply = Shared("Ship on Friday (0:01) [1]. Budget stays [2].")
        let model = FakeTextModel(reply: { _, _ in .success(reply.value) }), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        let sync = try await call(runtime, "Sync", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        let planning = try await call(runtime, "Planning", at: 2000, summary: "Ship Friday.")
        func sources(_ scope: AskScope) -> [AskSource] {
            (ask.answers[scope]?.rows ?? []).flatMap { row -> [AskSource] in if case .paragraph(let runs) = row.kind { runs.compactMap(\.source) } else { [] } }
        }
        await ask.send(.calls, question: "When?", named: await ask.plan(.calls, question: "When?"))
        let answer = try #require(ask.answers[.calls])
        #expect(answer.cites && answer.ids == [planning, sync] && answer.titles == ["Planning", "Sync"] && answer.starts.count == 2)
        #expect(sources(.calls) == [AskSource(call: 1, time: "0:01", ms: 1000), AskSource(call: 2)])
        reply.value = "Nothing in the notes says so [3]."
        await ask.send(.calls, question: "Why?", named: await ask.plan(.calls, question: "Why?"))
        #expect(ask.answers[.calls]?.cites == false && sources(.calls).isEmpty)
        reply.value = "Friday (0:01) [1]."
        await ask.send(.call(planning), question: "When?", named: await ask.plan(.call(planning), question: "When?"))
        let brief = AskScope.brief(meeting(ask).id)
        await ask.send(brief, question: "", named: await ask.plan(brief, question: ""))
        #expect(ask.answers[.call(planning)]?.cites == false && sources(.call(planning)).isEmpty)
        #expect(ask.answers[brief]?.cites == false && sources(brief).isEmpty)
    }

    // spec: ask R3 R7: the line names the calls a question across calls carries by their titles and starts, one to a line, in
    // the request's order, which ranking can make other than newest first, apart from Delia's own sentence, wherever they go
    @MainActor @Test func theLineNamesTheCallsByTheirTitlesAndStarts() {
        var plan = AskPlan(ids: ["2000", "3000", "1000"], titles: ["Sync, weekly", "Planning", "Review"], left: 1, user: "", target: .onThisMac,
                           blocked: nil, engine: nil, starts: ["2026-11-17 10:30", "2026-11-18 09:00", "2026-11-16 15:00"])
        #expect(askNames(plan) == "Sync, weekly (" + startShown("2026-11-17 10:30") + ")\nPlanning (" + startShown("2026-11-18 09:00") + ")\nReview ("
                + startShown("2026-11-16 15:00") + ")")
        #expect(askLine(plan, scope: .calls) == [S.askStaysMac("3"), S.askLeftMac("1")])
        plan.target = .thisMacServer
        #expect(askLine(plan, scope: .calls) == [S.askSendsThisMacMac("3"), S.askLeftMac("1")])
        plan.target = .named("Claude")
        #expect(askLine(plan, scope: .calls) == [S.askSendsChosen("3", "Claude"), S.askLeftMac("1")])
    }

    // spec: ask R8: a source opens its call on the Notes page, at the line of its time in the transcript when its sentence gives
    // one, and VoiceOver names it by its number, its call's title and start, and that time
    @MainActor @Test(.timeLimit(.minutes(1))) func aSourceOpensItsCallAtItsMomentAndIsNamedByIt() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir)
        let id = try await call(runtime, "Planning", at: 1000, lines: ["Hello.", "We ship on Friday.", "Bye."])
        runtime.library.selection = .page(.home)
        await openSource(id, at: 1000, runtime: runtime)
        #expect(runtime.library.selection == .note(id) && runtime.ui.shownLine?.note == id && runtime.ui.shownLine?.line == "l1" && runtime.ui.showTranscript)
        runtime.library.selection = .page(.home); runtime.ui.shownLine = nil
        await openSource(id, at: nil, runtime: runtime)
        #expect(runtime.library.selection == .note(id) && runtime.ui.shownLine == nil)
        let start = startShown("2026-11-18 09:00")
        #expect(askSourceName(AskSource(call: 2, time: "0:01", ms: 1000), title: "Planning", start: "2026-11-18 09:00") == S.askSourceTime("2", "Planning", start, "0:01"))
        #expect(askSourceName(AskSource(call: 1), title: "Sync", start: "2026-11-18 09:00") == S.askSource("1", "Sync", start))
    }

    // spec: ask R8: a source with a time opens its call at that line also when it is the call last viewed, whose transcript kept
    // another place: the place restored as its transcript opens is the cited line, as the transcript opens after the click; a
    // source of another call opens at its line too
    @MainActor @Test(.timeLimit(.minutes(1))) func aTimedSourceOpensTheLastViewedCallAtItsLine() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), viewport = runtime.viewport, said = (0..<6).map { "Line \($0)." }
        let a = try await call(runtime, "Planning", at: 1000, lines: said), b = try await call(runtime, "Retro", at: 2000, lines: said)
        await runtime.library.select(a)
        let lines = try #require(runtime.library.selected?.body.lines)
        viewport.open(a, lines: lines); viewport.keep(a, at: lines[5]) // A read to its end, then Home
        runtime.library.selection = .page(.home)
        await openSource(a, at: 1000, runtime: runtime)
        viewport.open(a, lines: lines) // A's transcript appears, as its view does
        #expect(viewport.noteID == a && viewport.anchor?.timeMs == 1000 && viewport.pending == .anchor(lineID: "l1", offset: 0))
        runtime.library.selection = .page(.home)
        await openSource(b, at: 2000, runtime: runtime)
        viewport.open(b, lines: lines)
        #expect(viewport.noteID == b && viewport.anchor?.timeMs == 2000 && viewport.pending == .anchor(lineID: "l2", offset: 0))
    }

    // spec: ask R2 R8: with Apple's model a question across calls, `sourcesSystem` and the share of the request it may fill, is no
    // longer than a summary's request Apple's model already takes, the general template's system text and the whole request
    @MainActor @Test func aQuestionWithItsSourcesIsNoLongerThanASummaryApplesModelTakes() throws {
        let ask: AskConfig = try JSONDecoder().decode(AskConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/ask.json")))
        let summary = try JSONDecoder().decode(SummaryConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary.json")))
        let apple = try shippedAppleLimits(), general = try #require(summary.prompt.templates.first { $0.id == "general" })
        let question = ask.sourcesSystem.unicodeScalars.count + Int(Double(apple.maxRequestChars) * ask.share)
        #expect(question <= summary.prompt.systemText(general.instructions).unicodeScalars.count + apple.maxRequestChars)
    }

    // MARK: One call (R6)

    // spec: ask R6: a question about one call carries its summary and then its transcript when they fit
    @MainActor @Test(.timeLimit(.minutes(1))) func aQuestionAboutOneCallCarriesItsSummaryAndItsTranscriptWhenTheyFit() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        try await call(runtime, "Newer", at: 2000, summary: "Not this one.")
        let plan = await ask.plan(.call(id), question: "Who said Friday?")
        #expect(plan.ids == [id] && plan.titles == ["Planning"] && plan.left == 0 && plan.blocked == nil)
        #expect(plan.user == "Question: Who said Friday?\n\nCall 1: Planning (2026-11-18 09:00, 1 min)\nSummary:\nShip Friday.\nTranscript:\nMe (0:00): We ship on Friday.")
        await ask.send(.call(id), question: "Who said Friday?", named: plan)
        #expect(model.requests.count == 1 && model.requests[0].user == plan.user && ask.answers[.call(id)]?.titles == ["Planning"])
    }

    // spec: ask R6: a call too long with its transcript goes by its summary alone
    @MainActor @Test(.timeLimit(.minutes(1))) func aCallTooLongWithItsTranscriptGoesByItsSummaryAlone() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, lines: longLines(120), summary: "Ship Friday.")
        let plan = await ask.plan(.call(id), question: "When?")
        #expect(plan.ids == [id] && plan.user.hasSuffix("Summary:\nShip Friday.") && !plan.user.contains("Transcript:"))
    }

    // spec: ask R6: the line under a question about one call says what goes: its notes, summary and transcript, or, when only
    // its summary fits, its notes and summary without its transcript
    @MainActor @Test(.timeLimit(.minutes(1))) func theOneCallLineSaysWhenOnlyTheSummaryGoes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        #expect(await runtime.engines.save("custom", base: "https://ai.example.com/v1", model: "llama3"))
        #expect(await runtime.engines.choose("custom"))
        let long = try await call(runtime, "Planning", at: 1000, lines: longLines(400), summary: "Ship Friday.")
        let short = try await call(runtime, "Retro", at: 2000, summary: "Went well.")
        let cut = await ask.plan(.call(long), question: "Who?"), whole = await ask.plan(.call(short), question: "Who?")
        #expect(cut.ids == [long] && !cut.user.contains("Transcript:") && whole.user.contains("Transcript:"))
        #expect(askLine(cut, scope: .call(long)) == [S.askCallSendsNoTranscript("ai.example.com")])
        #expect(askLine(whole, scope: .call(short)) == [S.askCallSends("ai.example.com")])
    }

    // spec: ask R6: wherever it goes, the line under a question about one call names the call as a whole, never a list of its
    // parts that leaves out its people and agenda or promises a summary it does not have, and says when its transcript stays out
    @MainActor @Test(.timeLimit(.minutes(1))) func theOneCallLineNamesTheCallWhole() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime), engines = runtime.engines
        let full = try await call(runtime, "Planning", at: 1000, myNotes: "Venue", summary: "Ship Friday.")
        _ = try await runtime.recording.store.changePeople(full, limits: runtime.people.limits) { _ in MeetingFile(attendees: ["Ana Ruiz"], agenda: "Ship date") }
        let bare = try await call(runtime, "Retro", at: 2000)
        let cut = try await call(runtime, "Launch", at: 3000, lines: longLines(400), summary: "Ship Friday.")
        #expect(await engines.save("custom", base: "https://ai.example.com/v1", model: "llama3"))
        for (engine, whole, shortened) in [
            ("apple", S.askCallStaysMac(), S.askCallStaysNoTranscriptMac()),
            ("ollama", S.askCallSendsThisMacMac(), S.askCallSendsThisMacNoTranscriptMac()),
            ("custom", S.askCallSends("ai.example.com"), S.askCallSendsNoTranscript("ai.example.com"))
        ] {
            #expect(await engines.choose(engine))
            for id in [full, bare] {
                let plan = await ask.plan(.call(id), question: "Who?")
                #expect(plan.ids == [id] && !plan.withoutTranscript, "\(engine) \(id)")
                #expect(askLine(plan, scope: .call(id)) == [whole])
                let english = try #require(S.each { askLine(plan, scope: .call(id)) }.first?.first)
                #expect(!english.contains("summary") && !english.contains("notes") && !english.contains("transcript"))
            }
            let plan = await ask.plan(.call(cut), question: "Who?")
            #expect(plan.withoutTranscript && askLine(plan, scope: .call(cut)) == [shortened])
            let english = try #require(S.each { askLine(plan, scope: .call(cut)) }.first?.first)
            #expect(english.hasSuffix("without its transcript.") && !english.contains("summary"))
        }
    }

    // spec: ask R6: a click first waits for the My notes typed and the people changes still saving, and sends them
    @MainActor @Test(.timeLimit(.minutes(1))) func aQuestionAboutOneCallWaitsForMyNotesAndThePeopleStillSaving() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime), store = runtime.recording.store
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let named = await ask.plan(.call(id), question: "Who?")
        let notes = Gate(), people = Gate(), save = runtime.people.save
        runtime.saver.write = { id, text in await notes.wait(); return try await store.update(id) { $0.body.myNotes = text } }
        runtime.people.save = { id, limits, change in await people.wait(); return try await save(id, limits, change) }
        runtime.saver.typed(id: id, text: "Budget")
        runtime.people.add(id, "Ana Ruiz")
        let asking = Task { await ask.send(.call(id), question: "Who?", named: named) }
        try await waitUntil { notes.waiting == 1 && people.waiting == 1 }
        #expect(model.requests.isEmpty)
        notes.open()
        try await waitUntil { runtime.saver.failed.isEmpty && !runtime.saver.hasPending }
        #expect(model.requests.isEmpty, "the people are still saving")
        people.open()
        await asking.value
        #expect(model.requests.count == 1)
        let user = try #require(model.requests.first?.user)
        #expect(user.contains("People: Ana Ruiz") && user.contains("My notes:\nBudget"))
    }

    // spec: ask R6: My notes that could not be saved ask nothing and say so, the people saving well
    @MainActor @Test(.timeLimit(.minutes(1))) func aFailedMyNotesSaveAsksNothingAndSaysMyNotes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        runtime.saver.write = { _, _ in throw CocoaError(.fileWriteNoPermission) }
        runtime.saver.typed(id: id, text: "Budget")
        #expect(await runtime.people.add(id, "Ana Ruiz").value)
        await ask.send(.call(id), question: "Who?", named: await ask.plan(.call(id), question: "Who?"))
        #expect(ask.problems[.call(id)] == .unsavedNotes && model.requests.isEmpty)
        #expect(askWords(.unsavedNotes, writer: apple).text == S.askUnsavedNotesMac())
    }

    // spec: ask R6: people that could not be saved ask nothing and say so, My notes saving well
    @MainActor @Test(.timeLimit(.minutes(1))) func aFailedPeopleSaveAsksNothingAndSaysThePeople() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        runtime.people.save = { _, _, _ in throw CocoaError(.fileWriteNoPermission) }
        #expect(await runtime.people.add(id, "Ana Ruiz").value == false)
        runtime.saver.typed(id: id, text: "Budget")
        await ask.send(.call(id), question: "Who?", named: await ask.plan(.call(id), question: "Who?"))
        #expect(ask.problems[.call(id)] == .unsavedPeople && model.requests.isEmpty)
        #expect(try await runtime.recording.store.load(id).body.myNotes == "Budget")
        #expect(askWords(.unsavedPeople, writer: apple).text == S.peopleUnsavedMac())
    }

    // spec: ask R6: a call that does not fit even by its summary is named as too long, with the Settings button
    @MainActor @Test(.timeLimit(.minutes(1))) func aCallThatDoesNotFitEvenByItsSummaryIsNamedAsTooLong() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, summary: String(repeating: "s", count: 5000))
        let plan = await ask.plan(.call(id), question: "Who?")
        #expect(plan.ids.isEmpty && plan.blocked == .callTooLong(title: "Planning"))
        let words = askBlockWords(try #require(plan.blocked), scope: .call(id), engine: runtime.engines.chosen)
        #expect(words.text == S.askTooLongMac("Planning", S.summaryEngineApple()) && words.fix == .settings)
    }

    // spec: ask R6: a call that carries nothing says so, and Ask sends nothing
    @MainActor @Test(.timeLimit(.minutes(1))) func aCallThatCarriesNothingSaysSo() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        let id = try await call(runtime, "Planning", at: 1000, lines: [])
        let plan = await ask.plan(.call(id), question: "Who?")
        #expect(plan.ids.isEmpty && plan.blocked == AskBlock.none)
        #expect(askBlockWords(.none, scope: .call(id), engine: runtime.engines.chosen).text == S.askCallNoneMac())
        await ask.send(.call(id), question: "Who?", named: plan)
        #expect(model.requests.isEmpty)
    }

    // MARK: When the plan is read (R3, Ruling 12)

    // spec: ask R3: the plan is read again when a call becomes ready or goes, a summary is saved or people are, and not while
    // nothing it reads changes
    @MainActor @Test(.timeLimit(.minutes(1))) func thePlanIsReadAgainWhenACallBecomesReadyOrGoes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), store = runtime.recording.store
        runtime.ui.windowOpen = true
        let id = try await call(runtime, "Planning", at: 1000)
        try await call(runtime, "Retro", at: 2000, status: .processing)
        func key() -> AskPlanKey? { askPlanKey(runtime, .calls, question: "When?", model: .ready) }
        let before = try #require(key())
        #expect(key() == before && before.calls.map(\.[0]) == ["1000"])
        runtime.library.noteChanged(try await store.update("2000") { $0.header.status = .ready })
        let ready = try #require(key())
        #expect(ready != before && ready.calls.map(\.[0]) == ["2000", "1000"])
        runtime.library.noteRemoved(id)
        let gone = try #require(key())
        #expect(gone != ready && gone.calls.map(\.[0]) == ["2000"])
        runtime.summaries.write("2000", template: "general")
        await runtime.summaries.runs["2000"]?.value
        let summarised = try #require(key())
        #expect(summarised != gone && summarised.summaries["2000"] == 1)
        #expect(await runtime.people.add("2000", "Ana Ruiz").value)
        #expect(key() != summarised && key()?.people["2000"] == 1)
        #expect(askPlanKey(runtime, .calls, question: "When?", model: .off) != key(), "Apple's model's state too")
    }

    // spec: ask R3: a call renamed reads the line again, on Home and on its page, as the line can name its title
    @MainActor @Test(.timeLimit(.minutes(1))) func aRenameReadsTheLineAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), store = runtime.recording.store
        runtime.ui.windowOpen = true
        let id = try await call(runtime, "Planning", at: 1000)
        let calls = askPlanKey(runtime, .calls, question: "When?", model: .ready), one = askPlanKey(runtime, .call(id), question: "Who?", model: .ready)
        runtime.library.noteChanged(try await store.update(id) { $0.header.title = "Launch planning" })
        #expect(askPlanKey(runtime, .calls, question: "When?", model: .ready) != calls)
        #expect(askPlanKey(runtime, .call(id), question: "Who?", model: .ready) != one)
    }

    // spec: ask R3 R6: a transcript line's words, or a speaker's name, saved as the note page saves them, read the line again,
    // on the call's page and across calls: a call too long with its transcript then goes
    @MainActor @Test(.timeLimit(.minutes(1))) func aSavedTranscriptOrSpeakerChangeReadsTheLineAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime), store = runtime.recording.store
        runtime.ui.windowOpen = true
        func keys() -> [AskPlanKey?] { [askPlanKey(runtime, .call("1000"), question: "Who?", model: .ready), askPlanKey(runtime, .calls, question: "Who?", model: .ready)] }
        let id = try await call(runtime, "Planning", at: 1000, lines: [String(repeating: "word ", count: 120)] + longLines(60))
        #expect(await ask.plan(.call(id), question: "Who?").blocked == .callTooLong(title: "Planning"))
        var before = keys()
        #expect(await runtime.saver.change { try await store.editLine(id, line: "l0", text: "Short.") }.value != nil)
        #expect(keys()[0] != before[0] && keys()[1] != before[1])
        #expect(await ask.plan(.call(id), question: "Who?").ids == [id])
        runtime.library.noteChanged(try await store.renameSpeaker(id, speaker: "me", to: "Me, with a name long enough to grow every line"))
        #expect(await ask.plan(.call(id), question: "Who?").blocked == .callTooLong(title: "Planning"))
        before = keys()
        #expect(await runtime.saver.change { try await store.renameSpeaker(id, speaker: "me", to: "Ana") }.value != nil)
        #expect(keys()[0] != before[0] && keys()[1] != before[1])
        #expect(await ask.plan(.call(id), question: "Who?").ids == [id])
    }

    // spec: ask R3 R6: My notes shortened and saved read the one call's plan again, and the call that did not fit goes
    @MainActor @Test(.timeLimit(.minutes(1))) func savedMyNotesThatChangeTheFitPlanTheOneCallAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        runtime.ui.windowOpen = true
        let id = try await call(runtime, "Planning", at: 1000, lines: [], myNotes: String(repeating: "n", count: 5000))
        await runtime.library.select(id)
        let before = try #require(askPlanKey(runtime, .call(id), question: "Who?", model: .ready))
        #expect(await ask.plan(.call(id), question: "Who?").blocked == .callTooLong(title: "Planning"))
        runtime.saver.typed(id: id, text: "Ana books the venue.")
        #expect(askPlanKey(runtime, .call(id), question: "Who?", model: .ready) == before, "typing alone reads nothing")
        await runtime.saver.flush()
        let after = try #require(askPlanKey(runtime, .call(id), question: "Who?", model: .ready))
        #expect(after != before && after.notes == "Ana books the venue.")
        #expect(await ask.plan(.call(id), question: "Who?").ids == [id])
    }

    // spec: ask R3: a recording's changes, or a transcription's, read no plan
    @MainActor @Test(.timeLimit(.minutes(1))) func aRecordingsChangesPlanNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), store = runtime.recording.store
        runtime.ui.windowOpen = true
        let id = try await call(runtime, "Planning", at: 1000)
        var live = try await store.create(startMs: 5000, title: "Live", startLocal: "2026-11-18 10:00", status: .recording)
        runtime.library.noteChanged(live)
        let calls = askPlanKey(runtime, .calls, question: "When?", model: .ready), one = askPlanKey(runtime, .call(id), question: "Who?", model: .ready)
        for status in [NoteStatus.recording, .processing] {
            live.header.status = status; live.header.title = "Live \(status)"
            live.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
            live.body.lines.append(NoteLine(id: "l\(live.body.lines.count)", speaker: "me", startMs: 0, endMs: 900, text: "A live line."))
            live = try await store.save(live)
            runtime.library.noteChanged(live)
            #expect(askPlanKey(runtime, .calls, question: "When?", model: .ready) == calls, "\(status)")
            #expect(askPlanKey(runtime, .call(id), question: "Who?", model: .ready) == one, "\(status)")
        }
    }

    // MARK: The brief (R5)

    /// The meeting a brief is for, as the calendar's last read holds it, wired to `ask`.
    @discardableResult private func meeting(_ ask: AskRunner, _ title: String = "Weekly sync", people: [String] = ["Ana Ruiz", "Bob Lee"],
                                            agenda: String = "") -> CalendarEvent {
        let meeting = meetingEvent("sync:1", title, start: 1_000_000, end: 2_000_000, attendees: people, agenda: agenda)
        ask.meetings = { [meeting] }
        return meeting
    }

    // spec: ask R5: a brief's calls are the ready calls whose meeting file has a name the meeting has, in any case, newest
    // first; the others are no earlier calls and are not counted
    @MainActor @Test(.timeLimit(.minutes(1))) func aBriefCarriesOnlyTheCallsThatShareAPersonWithTheMeeting() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        let id = AskScope.brief(meeting(ask).id)
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        try await call(runtime, "Hiring", at: 2000, summary: "Two hires.", people: ["Cleo Diaz"])
        try await call(runtime, "Budget", at: 3000, summary: "Lisbon first.", people: ["ANA RUIZ"])
        try await call(runtime, "Alone", at: 4000, summary: "Nothing.")
        let plan = await ask.plan(id, question: "")
        #expect(plan.ids == ["3000", "1000"] && plan.titles == ["Budget", "Sync with Ana"] && plan.left == 0 && plan.blocked == nil)
        #expect(plan.user.contains("Call 1: Budget") && plan.user.contains("Call 2: Sync with Ana") && !plan.user.contains("Hiring"))
        #expect(askLine(plan, scope: id) == [S.briefStaysMac("2")])
        #expect(askNames(plan).split(separator: "\n").count == 2, "each call named, one to a line, before Send")
    }

    // spec: ask R5: a brief's question is `brief.question` in Delia's language, then the meeting's title, people and agenda,
    // each on its own line, and Send carries it with the calls the row named
    @MainActor @Test(.timeLimit(.minutes(1))) func itsQuestionIsTheMeetingsTitlePeopleAndAgendaInDeliasLanguage() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime), labels = ask.config.labels
        let id = AskScope.brief(meeting(ask, agenda: "  Pricing page\n").id)
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        let plan = await ask.plan(id, question: "")
        #expect(plan.user == labels.question + ": " + S.briefQuestion() + "\n" + S.briefMeeting() + ": Weekly sync\n" + labels.people
                + ": Ana Ruiz, Bob Lee\n" + labels.agenda + ":\nPricing page\n\nCall 1: Sync with Ana (2026-11-18 09:00, 1 min)\n"
                + labels.people + ": Ana Ruiz\n" + labels.summary + ":\nBudget stays.")
        await ask.send(id, question: "", named: plan)
        #expect(model.requests.count == 1 && model.requests[0].system == ask.config.system && model.requests[0].user == plan.user)
        #expect(ask.answers[id] != nil && ask.problems[id] == nil)
    }

    // spec: ask R5: a meeting with no people has no earlier calls, says so, and reads no call's meeting file to find it out
    @MainActor @Test(.timeLimit(.minutes(1))) func aMeetingWithNoPeopleHasNoEarlierCalls() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runner(runtime)
        let id = AskScope.brief(meeting(ask, people: []).id), reads = Shared(0), read = ask.readPeople
        ask.readPeople = { reads.value += 1; return await read($0) }
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        let plan = await ask.plan(id, question: "")
        #expect(plan.ids.isEmpty && plan.blocked == AskBlock.none && plan.left == 0)
        #expect(reads.value == 0, "no meeting file is read for a meeting with no people")
        #expect(askBlockWords(.none, scope: id, engine: runtime.engines.chosen).text == S.briefNone())
    }

    // spec: ask R5: a brief's row has Send and no field, so its sentences name Send and the brief, never Ask or a question
    @MainActor @Test func aBriefsSentencesNameItsOwnRow() throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let brief = AskScope.brief("sync:1"), engine = try summaryRuntime(dir).engines.chosen
        #expect(askWords(.changed, writer: apple, brief: true).text == S.briefErrorChangedMac())
        #expect(askWords(.running, writer: apple, brief: true).text == S.briefErrorRunningMac())
        #expect(askWords(.failed(.model(.off)), writer: apple, brief: true).text == S.briefAppleOffMac())
        #expect(askWords(.failed(.model(.downloading)), writer: apple, brief: true).text == S.briefAppleDownloadingMac())
        #expect(askBlockWords(.unreadable, scope: brief, engine: engine).text == S.briefUnreadableMac())
        #expect(askBlockWords(.needsSummary(title: "Sync"), scope: brief, engine: engine).text == S.briefNeedsSummaryMac("Sync"))
        #expect(askBlockWords(.model(.off), scope: brief, engine: engine).text == S.briefAppleOffMac())
        #expect(askBlockWords(.model(.downloading), scope: brief, engine: engine).text == S.briefAppleDownloadingMac())
        // A question's own words stay its own.
        #expect(askWords(.changed, writer: apple).text == S.askErrorChangedContent() && askBlockWords(.unreadable, scope: .calls, engine: engine).text == S.askUnreadableMac())
    }

    // spec: ask R5: a meeting no longer among the calendar's last read is refused, before the click and at it, with nothing sent
    @MainActor @Test(.timeLimit(.minutes(1))) func aMeetingGoneFromTheCalendarIsRefused() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        let id = AskScope.brief(meeting(ask).id)
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        let named = await ask.plan(id, question: "")
        #expect(named.ids == ["1000"])
        ask.meetings = { [] }
        await ask.send(id, question: "", named: named)
        #expect(model.requests.isEmpty && ask.plans[id]?.blocked == .gone && ask.problems[id] == nil && ask.answers[id] == nil)
        let gone = askBlockWords(.gone, scope: id, engine: runtime.engines.chosen)
        #expect(gone.text == S.briefErrorGone() && gone.fix == nil)
    }

    // spec: ask R5 R3: Send carries only the calls the row named: an earlier call with the meeting's people that became ready
    // meanwhile sends nothing, and the row names the calls again
    @MainActor @Test(.timeLimit(.minutes(1))) func sendCarriesOnlyTheCallsTheRowNamed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        let id = AskScope.brief(meeting(ask).id)
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        let named = await ask.plan(id, question: "")
        try await call(runtime, "Retro", at: 2000, summary: "Went well.", people: ["Bob Lee"])
        await ask.send(id, question: "", named: named)
        #expect(model.requests.isEmpty && ask.problems[id] == .changed && ask.plans[id]?.ids == ["2000", "1000"])
        #expect(askWords(.changed, writer: apple, brief: true).text == S.briefErrorChangedMac(), "the row's own Send, and no field")
        let again = try #require(ask.plans[id])
        await ask.send(id, question: "", named: again)
        #expect(model.requests.count == 1 && model.requests[0].user == again.user && ask.answers[id]?.titles == ["Retro", "Sync with Ana"])
    }

    // spec: ask R5 R2: with Apple's model, 4,500 characters, the brief carries the newest earlier calls that fit, and counts the
    // ones with the meeting's people that stay out, never the others
    @MainActor @Test(.timeLimit(.minutes(1))) func applesModelCarriesTheNewestThatFit() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: FakeTextModel(maxRequestChars: 5000)), ask = runner(runtime)
        let id = AskScope.brief(meeting(ask).id)
        for i in 1...3 { try await call(runtime, "Call \(i)", at: Int64(i) * 1000, summary: String(repeating: "s", count: 1800), people: ["Ana Ruiz"]) }
        try await call(runtime, "Other", at: 500, summary: "Nothing of theirs.", people: ["Cleo Diaz"])
        let plan = await ask.plan(id, question: "")
        #expect(plan.ids == ["3000", "2000"] && plan.left == 1 && plan.user.unicodeScalars.count <= 4500)
        #expect(askLine(plan, scope: id) == [S.briefStaysMac("2"), S.askLeftMac("1")])
    }

    // spec: ask R5: a brief's question is bounded only by the engine's size, not `maxQuestionChars`: one that alone is exactly the
    // size goes on to its calls, and one character more says the meeting's details are too long, with Settings, never the typed
    // question's "make it shorter"
    @MainActor @Test(.timeLimit(.minutes(1))) func aBriefWhoseQuestionAloneIsExactlyTheSizeGoesAndOneCharacterMoreSaysTheDetailsAreTooLong() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: FakeTextModel(maxRequestChars: 5000)), ask = runner(runtime), labels = ask.config.labels
        let brief = BriefLabels(brief: S.briefQuestion(), meeting: S.briefMeeting(), people: labels.people, agenda: labels.agenda)
        let base = (labels.question + ": " + briefQuestion(labels: brief, title: "Weekly sync", people: ["Ana Ruiz", "Bob Lee"], agenda: "a")).unicodeScalars.count - 1
        let fits = String(repeating: "a", count: 4500 - base)
        #expect(fits.unicodeScalars.count > ask.config.maxQuestionChars)
        let id = AskScope.brief(meeting(ask, agenda: fits).id)
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        let exact = await ask.plan(id, question: "")
        #expect(exact.blocked == .callTooLong(title: "Sync with Ana"), "the question goes; only the call is too long after it")
        meeting(ask, agenda: fits + "a")
        let over = await ask.plan(id, question: "")
        #expect(over.blocked == .briefTooLong)
        let words = askBlockWords(.briefTooLong, scope: id, engine: runtime.engines.chosen)
        #expect(words.text == S.briefTooLongMac(S.summaryEngineApple()) && words.fix == .settings && words.text != S.askErrorTooLongMac())
    }

    // spec: ask R5 R2: a first earlier call that would fit once summarised is named with what to do, and earlier calls passed
    // over as too long name the newest, never that there are none
    @MainActor @Test(.timeLimit(.minutes(1))) func aFirstMatchingCallThatCannotFitIsNamedNeverSaidToBeNone() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: FakeTextModel(maxRequestChars: 5000)), ask = runner(runtime)
        let id = AskScope.brief(meeting(ask, people: ["Ana Ruiz"]).id)
        try await call(runtime, "Long call", at: 1000, lines: longLines(120), people: ["Ana Ruiz"])
        try await call(runtime, "Huge summary", at: 2000, summary: String(repeating: "s", count: 6000), people: ["Bob Lee"])
        let unsummarised = await ask.plan(id, question: "")
        #expect(unsummarised.blocked == .needsSummary(title: "Long call") && unsummarised.left == 1)
        meeting(ask, people: ["Bob Lee"])
        let passed = await ask.plan(id, question: "")
        #expect(passed.blocked == .callTooLong(title: "Huge summary") && passed.left == 1)
        for plan in [unsummarised, passed] {
            #expect(askBlockWords(try #require(plan.blocked), scope: id, engine: runtime.engines.chosen).text != S.briefNone())
        }
        #expect(askBlockWords(.needsSummary(title: "Long call"), scope: id, engine: runtime.engines.chosen).text == S.briefNeedsSummaryMac("Long call"))
    }

    // spec: ask R5 R2: an earlier call whose My notes alone are too long is passed over and counted, and the next goes
    // It cannot fail first: the brief reads its calls through the question's own Ruling 7, which Ask's tests pinned already.
    @MainActor @Test(.timeLimit(.minutes(1))) func aMatchingCallWhoseMyNotesAloneAreTooLongIsLeftOutAndTheNextGoes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: FakeTextModel(maxRequestChars: 5000)), ask = runner(runtime)
        let id = AskScope.brief(meeting(ask).id)
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        try await call(runtime, "Notes call", at: 2000, myNotes: String(repeating: "n", count: 5000), people: ["Bob Lee"])
        let plan = await ask.plan(id, question: "")
        #expect(plan.ids == ["1000"] && plan.left == 1 && plan.blocked == nil)
        #expect(askLine(plan, scope: id) == [S.briefStaysMac("1"), S.askLeftMac("1")])
    }

    // spec: ask R5 R2: Apple's model running out of its window after part of a brief's answer is the brief's size refusal, with
    // the Settings button and no partial answer
    @MainActor @Test(.timeLimit(.minutes(1))) func applesCutAfterPartOfABriefIsTheBriefsSizeRefusal() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let writes = Shared(0)
        let model = AppleTextModel(limits: try shippedAppleLimits(), operations: appleOperations(counts: (nil, nil), parts: ["You discussed"], overflow: true, writes: writes))
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model), ask = runner(runtime)
        let id = AskScope.brief(meeting(ask).id)
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        await ask.send(id, question: "", named: await ask.plan(id, question: ""))
        #expect(ask.problems[id] == .briefTooLong && ask.answers[id] == nil && writes.value == 1)
        let words = askWords(.briefTooLong, writer: apple)
        #expect(words.text == S.briefTooLongMac(S.summaryEngineApple()) && words.fix == .settings)
    }

    // spec: ask R5 R2: a brief Apple's count refuses for size shows no partial answer, writes nothing and is not asked again
    @MainActor @Test(.timeLimit(.minutes(1))) func aBriefRefusedForSizeShowsNoPartialAnswerAndIsNotAskedAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let writes = Shared(0), model = AppleTextModel(limits: try shippedAppleLimits(), operations: appleOperations(counts: (215, 3000), writes: writes))
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model), ask = runner(runtime)
        let id = AskScope.brief(meeting(ask).id)
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        await ask.send(id, question: "", named: await ask.plan(id, question: ""))
        #expect(ask.problems[id] == .briefTooLong && ask.answers[id] == nil && writes.value == 0 && ask.asking == nil)
    }

    // spec: ask R5 R3: one question or brief at a time in the whole app
    // It cannot fail first: a brief is sent through the one `asking` every question shares, so it was held from its first line.
    @MainActor @Test(.timeLimit(.minutes(1))) func oneQuestionOrBriefAtATime() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runner(runtime)
        let id = AskScope.brief(meeting(ask).id)
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        let question = await ask.plan(.calls, question: "When?"), brief = await ask.plan(id, question: "")
        model.hold()
        let first = Task { await ask.send(.calls, question: "When?", named: question) }
        try await waitUntil { model.requests.count == 1 }
        await ask.send(id, question: "", named: brief)
        #expect(ask.problems[id] == .running && model.requests.count == 1)
        #expect(askWords(.running, writer: apple, brief: true).text == S.briefErrorRunningMac())
        model.release()
        await first.value
        await ask.send(id, question: "", named: brief)
        #expect(ask.answers[id] != nil && model.requests.count == 2)
        // A brief under way holds a question the same way.
        model.hold()
        let second = Task { await ask.send(id, question: "", named: brief) }
        try await waitUntil { model.requests.count == 3 }
        await ask.send(.calls, question: "When?", named: question)
        #expect(ask.problems[.calls] == .running && ask.asking == id)
        model.release()
        await second.value
    }

    // spec: ask R5: the brief's plan is read again when its meeting as read changes, never for a calendar read that leaves it
    // as it was, and when a Send starts and ends; nothing while the window is closed
    @MainActor @Test(.timeLimit(.minutes(1))) func theBriefsPlanKeyFollowsItsMeetingAndItsSend() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model), ask = runtime.ask, now = nowMs()
        try await call(runtime, "Sync with Ana", at: 1000, summary: "Budget stays.", people: ["Ana Ruiz"])
        func sync(_ people: [String]) -> RawEvent {
            calendarMeeting("sync", "Weekly sync", start: now + calendarHour, end: now + 2 * calendarHour, people: people)
        }
        try await allowCalendar(runtime, [sync(["Ana Ruiz"])])
        let id = AskScope.brief(try #require(runtime.calendar.events.first).id)
        runtime.ui.windowOpen = true
        func key() -> AskPlanKey? { askPlanKey(runtime, id, question: "", model: .ready) }
        let first = try #require(key())
        runtime.calendarSource.set(events: [sync(["Ana Ruiz"]), calendarMeeting("other", "Other", start: now + 3 * calendarHour, end: now + 4 * calendarHour)])
        runtime.calendarSource.change()
        try await waitUntil { runtime.calendar.events.count == 2 }
        #expect(key() == first, "a read that leaves the meeting as it was reads nothing")
        runtime.calendarSource.set(events: [sync(["Ana Ruiz", "Bob Lee"])])
        runtime.calendarSource.change()
        try await waitUntil { runtime.calendar.events.first?.attendees.count == 2 }
        let changed = try #require(key())
        #expect(changed != first && changed.meeting?.attendees == ["Ana Ruiz", "Bob Lee"])
        model.hold()
        let named = await ask.plan(id, question: "")
        let sending = Task { await ask.send(id, question: "", named: named) }
        try await waitUntil { model.requests.count == 1 }
        #expect(key()?.sending == true && key() != changed)
        model.release()
        await sending.value
        #expect(key() == changed)
        runtime.ui.windowOpen = false
        #expect(key() == nil)
    }

    // spec: ask R3: while the window is closed the plan is not read, and its return reads it
    @MainActor @Test(.timeLimit(.minutes(1))) func nothingIsPlannedWhileTheWindowIsClosed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir)
        let id = try await call(runtime, "Planning", at: 1000)
        runtime.ui.windowOpen = false
        #expect(askPlanKey(runtime, .calls, question: "When?", model: .ready) == nil && askPlanKey(runtime, .call(id), question: "Who?", model: .ready) == nil)
        runtime.ui.windowOpen = true
        #expect(askPlanKey(runtime, .calls, question: "When?", model: .ready) != nil && askPlanKey(runtime, .call(id), question: "Who?", model: .ready) != nil)
    }
}

// MARK: The page (R3, R6), one window at a time

/// The main window on note `id`, the window open as the app opens it, off screen, with no input.
@MainActor private func noteWindow(_ runtime: AppRuntime, _ id: String) async throws -> NSWindow {
    runtime.appSettings.keep { $0.welcomed = true } // the window opens on its pages, not the welcome screen
    runtime.ui.windowOpen = true
    await runtime.library.select(id)
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: runtime, library: runtime.library)))
    window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
    NSApp.finishLaunching(); askOwnAccessibility()
    return window
}
/// Waits until the window shows every one of `texts`, its tree read every 50 ms so the walks leave the main actor to the
/// tests beside this one; at most 10 s.
@MainActor private func untilShown(_ window: NSWindow, line: Int = #line, _ texts: String...) async throws {
    let limit = ContinuousClock.now + .seconds(10)
    while !(texts.allSatisfy { UIRunCheckRules.shows(accessibilityNodes(window), $0) }) {
        guard ContinuousClock.now < limit else { throw WaitTimedOut(line: line) }
        try await Task.sleep(for: .milliseconds(50))
    }
}

/// Waits until `condition` holds, the window's tree read every 50 ms, as an off-screen window runs its views' changes only when
/// it is drawn or read; at most 10 s.
@MainActor private func untilDrawn(_ window: NSWindow, line: Int = #line, _ condition: () -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < limit else { throw WaitTimedOut(line: line) }
        _ = accessibilityNodes(window)
        try await Task.sleep(for: .milliseconds(50))
    }
}
/// Whether the button labelled `label` can be pressed.
@MainActor private func enabled(_ window: NSWindow, _ label: String) -> Bool {
    var on = false
    _ = accessibilityNodes(window, stop: { node, object in
        guard node.role == "AXButton", node.label == label else { return false }
        on = object.value(forKey: "accessibilityEnabled") as? Bool ?? false; return true
    })
    return on
}

extension FocusedPageTests {
    // spec: ask R3: Home's Ask reads its plan `planDelayMs` after it shows, shows no line while the plan is read, and Ask then says
    // nothing for an empty field and, for a question, that the line is still being read, sending nothing, the sentence going
    // once the line is read; it reads nothing while the window is closed; open again, it reads it again
    @Test(.timeLimit(.minutes(1))) func asksViewReadsItsPlanAfterTheDelaySaysSoWhenAskedMeanwhileAndReadsNothingWhileClosed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), ask = runtime.ask, gate = Gate()
        let id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let reads = Shared<[ContinuousClock.Instant]>([]), read = ask.readCall
        ask.readCall = { id in
            reads.value.append(.now)
            await gate.wait()
            return await read(id)
        }
        let window = try await noteWindow(runtime, id); defer { window.close() }
        let shown = ContinuousClock.now
        runtime.library.selection = .page(.home)
        try await untilDrawn(window) { gate.waiting == 1 }
        let first = try #require(reads.value.first)
        #expect(first - shown >= .milliseconds(ask.config.planDelayMs), "read \(first - shown) after Home showed")
        #expect(ask.plans[.calls] == nil && !UIRunCheckRules.shows(accessibilityNodes(window), S.askStaysMac("1")))
        #expect(pressAccessibilityElement(window, label: S.askButton()) && ask.problems[.calls] == nil, "an empty field says nothing")
        #expect(typeIntoField(window, label: S.askPlaceholder(), "When?"))
        try await untilDrawn(window) { gate.waiting == 2 } // the question's own read, held
        #expect(pressAccessibilityElement(window, label: S.askButton()))
        try await untilShown(window, S.askPlanningMac())
        #expect(ask.asking == nil && ask.answers[.calls] == nil)
        gate.open()
        try await untilDrawn(window) {
            ask.plans[.calls]?.ids == [id] && enabled(window, S.askButton()) && !UIRunCheckRules.shows(accessibilityNodes(window), S.askPlanningMac())
        }
        try await untilShown(window, S.askStaysMac("1"))
        runtime.ui.windowOpen = false
        try await untilDrawn(window) { ask.plans[.calls] == nil }
        let count = reads.value.count
        runtime.library.noteChanged(try await runtime.recording.store.update(id) { $0.header.title = "Launch planning" })
        // Nothing can show that a read did not happen, so the window is read for three times the delay, then the reads counted.
        let until = ContinuousClock.now + .milliseconds(3 * ask.config.planDelayMs)
        try await untilDrawn(window) { ContinuousClock.now >= until }
        #expect(reads.value.count == count && ask.plans[.calls] == nil)
        runtime.ui.windowOpen = true
        try await untilDrawn(window) { reads.value.count > count && ask.plans[.calls]?.ids == [id] }
    }

    // spec: ask R6: on a call whose summary file a newer Delia wrote, Ask about this call keeps its row and its fold when
    // opened, and says in its own words why the call is left out
    @Test(.timeLimit(.minutes(1))) func askOnACallWhoseSummaryIsNewerKeepsItsRowAndSaysWhy() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), id = try await call(runtime, "Planning", at: 1000)
        try Data(#"{"version": 99, "summary": null, "followUps": {}}"#.utf8).write(to: runtime.recording.store.folder(id).appending(path: "summary.json"))
        let window = try await noteWindow(runtime, id); defer { window.close() }
        try await waitUntil { runtime.noteSummary.file(id) == .newer }
        try await untilShown(window, S.askCallHeading())
        #expect(pressAccessibilityElement(window, label: S.askCallHeading()))
        try await waitUntil { runtime.library.askOpen == id && runtime.ask.plans[.call(id)] != nil }
        #expect(runtime.ask.plans[.call(id)]?.blocked == .unreadable)
        try await untilShown(window, S.askCallHeading(), S.askCallPlaceholder(), S.askCallUnreadableMac())
        #expect(pressAccessibilityElement(window, label: S.askCallHeading()))
        try await waitUntil { runtime.library.askOpen == nil }
    }

    // spec: ask R6: Ask about this call folds again for each note: open on A, B shows it folded, and A shown again too
    @Test(.timeLimit(.minutes(1))) func askAboutThisCallFoldsAgainForEachNote() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), a = try await call(runtime, "Planning", at: 1000), b = try await call(runtime, "Retro", at: 2000)
        let window = try await noteWindow(runtime, a); defer { window.close() }
        try await untilShown(window, S.askCallHeading())
        #expect(pressAccessibilityElement(window, label: S.askCallHeading()))
        try await waitUntil { runtime.library.askOpen == a }
        try await untilShown(window, S.askCallPlaceholder())
        await runtime.library.select(b)
        #expect(runtime.library.askOpen == nil)
        try await untilShown(window, "Retro", S.askCallHeading())
        await runtime.library.select(a)
        try await untilShown(window, "Planning", S.askCallHeading())
        #expect(runtime.library.askOpen == nil && !UIRunCheckRules.shows(accessibilityNodes(window), S.askCallPlaceholder()))
    }

    // spec: ask R3: a call's title inside Ask's own sentences, on the line and in the card, marks its node as not Delia's
    // words, as the plain-words rule reads around it
    @Test(.timeLimit(.minutes(1))) func aTitleInAsksSentencesIsMarkedAsNotDeliasWords() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), title = "Long call-review"
        let id = try await call(runtime, title, at: 1000, lines: longLines(120))
        let window = try await noteWindow(runtime, id); defer { window.close() }
        runtime.library.selection = .page(.home)
        try await waitUntil { runtime.ask.plans[.calls]?.blocked == .needsSummary(title: title) }
        runtime.ask.problems[.calls] = .callTooLong(title: title)
        let line = S.askNeedsSummaryMac(title), card = S.askTooLongMac(title, S.summaryEngineApple())
        try await untilShown(window, line, card)
        let nodes = accessibilityNodes(window).filter { $0.label == line || $0.value == line || $0.label == card || $0.value == card }
        #expect(!nodes.isEmpty && nodes.allSatisfy { $0.identifier.hasPrefix("external.") }, "\(nodes)")
    }

    // spec: ask R3 R8. The answer still belongs to its original question after the field changes. Both
    // jumps are local navigation, including in a view too short to show the answer and the controls at once.
    @Test(.timeLimit(.minutes(1))) func aLongAnswerKeepsItsQuestionAndBothWaysBack() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let answer = "Friday (0:01) [1].\n\n" + String(repeating: "- Plan the next update.\n", count: 90) + "- Last point."
        let model = FakeTextModel(reply: { _, _ in .success(answer) })
        let runtime = try summaryRuntime(dir, model: model), ask = runtime.ask
        let id = try await call(runtime, "Planning", at: 1000, lines: ["Hello.", "We ship on Friday."], summary: "Ship Friday.")
        let window = try await noteWindow(runtime, id); defer { window.close() }
        runtime.library.selection = .page(.home)
        try await untilShown(window, S.askStaysMac("1"), S.askButton())
        let original = "What day will we ship?"
        await ask.send(.calls, question: original, named: try #require(ask.plans[.calls]))
        try await untilDrawn(window) { ask.answers[.calls] != nil }
        #expect(typeIntoField(window, label: S.askPlaceholder(), "What comes next?"))
        try await untilShown(window, S.askShowAnswer(), S.askReturnQuestion(), original)
        let title = accessibilityNodes(window).filter { $0.value == original || $0.label == original }
        #expect(!title.isEmpty && title.allSatisfy { $0.identifier.hasPrefix("external.") })
        func visible(_ words: String) -> Bool {
            var found = false
            _ = accessibilityNodes(window, stop: { node, object in
                guard node.label == words || node.value == words,
                      let frame = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else { return false }
                found = window.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
                return found
            })
            return found
        }
        try #require(pressAccessibilityElement(window, label: S.askShowAnswer()))
        try await untilDrawn(window) { visible(original) }
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        let content = try #require(window.contentView)
        let home = try #require(scrolls(content).max { a, b in
            (a.documentView?.frame.height ?? 0) < (b.documentView?.frame.height ?? 0)
        })
        try await untilDrawn(window) {
            let clip = home.contentView
            clip.scroll(to: NSPoint(x: 0, y: max(0, (home.documentView?.frame.height ?? 0) - clip.bounds.height)))
            home.reflectScrolledClipView(clip)
            return visible(S.askReturnQuestion()) && !visible(S.askButton())
        }
        try #require(pressAccessibilityElement(window, label: S.askReturnQuestion()))
        try await untilDrawn(window) { visible(S.askButton()) }
        #expect(model.requests.count == 1)
        #expect(ask.answers[.calls]?.text == answer)
        // The old answer is the only copy. Keep it until a replacement succeeds. While asking, the
        // field is disabled so neither link should promise to move focus to or from it.
        let question = "What comes next?", named = await ask.plan(.calls, question: question)
        model.hold()
        let next = Task { await ask.send(.calls, question: question, named: named) }
        defer { model.release() }
        try await untilShown(window, S.summaryCancel())
        #expect(ask.answers[.calls]?.question == original)
        #expect(!UIRunCheckRules.shows(accessibilityNodes(window), S.askReturnQuestion()))
        try #require(pressAccessibilityElement(window, label: S.summaryCancel()))
        await next.value
        #expect(ask.answers[.calls]?.text == answer)
        #expect(ask.problems[.calls] == nil)
        try await untilShown(window, S.askShowAnswer(), S.askReturnQuestion(), original)
        model.release()
        await ask.send(.calls, question: question, named: named)
        #expect(ask.answers[.calls]?.question == question)
        ask.leave(.calls)
        #expect(ask.answers[.calls] == nil)
    }

    // spec: ask R7 R8: on Home the line names the calls by title and start, marked as not Delia's words; an answer's mark is a
    // link in its text and its VoiceOver action, named by its call and time, which opens the call at that moment, and with a
    // mark shown the list of the calls does not show
    @Test(.timeLimit(.minutes(1))) func homesAnswerNamesItsCallsAndOpensItsSource() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let text = "We ship on Friday (0:01) [1].", model = FakeTextModel(reply: { _, _ in .success(text) })
        let runtime = try summaryRuntime(dir, model: model), ask = runtime.ask
        let id = try await call(runtime, "Planning", at: 1000, lines: ["Hello.", "We ship on Friday."], summary: "Ship Friday.")
        let window = try await noteWindow(runtime, id); defer { window.close() }
        runtime.library.selection = .page(.home)
        let start = startShown("2026-11-18 09:00"), names = "Planning (" + start + ")"
        try await untilShown(window, S.askStaysMac("1"), names)
        let named = accessibilityNodes(window).filter { $0.label == names || $0.value == names }
        #expect(!named.isEmpty && named.allSatisfy { $0.identifier.hasPrefix("external.") }, "\(named)")
        await ask.send(.calls, question: "When?", named: try #require(ask.plans[.calls]))
        // The first row may be outside the lazy stack's visible area on a short Home.
        try await untilShown(window, S.askShowAnswer())
        try #require(pressAccessibilityElement(window, label: S.askShowAnswer()))
        try await untilShown(window, text, S.askCopy())
        #expect(!UIRunCheckRules.shows(accessibilityNodes(window), S.askFrom("Planning")))
        #expect(performAccessibilityAction(window, label: text, action: S.askSourceTime("1", "Planning", start, "0:01")))
        try await untilDrawn(window) { runtime.library.selection == .note(id) && runtime.ui.shownLine?.note == id && runtime.ui.shownLine?.line == "l1" }
    }

    // spec: ask R3: Home left while its question is held by the server ends it; another page asks at once, and the late
    // answer shows nothing and logs no failure
    @Test(.timeLimit(.minutes(1))) func leavingHomeEndsItsQuestion() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let window = try await noteWindow(runtime, id); defer { window.close() }
        runtime.library.selection = .page(.home)
        try await leftWhileHeld(runtime, window, .calls, other: .call(id)) { runtime.library.selection = .note(id) }
    }

    // spec: ask R3 R6: another note opened while a question about one call is held ends it, and nothing is sent after
    @Test(.timeLimit(.minutes(1))) func openingAnotherNoteEndsTheQuestionAboutOneCall() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let other = try await call(runtime, "Retro", at: 2000, summary: "Went well.")
        let window = try await noteWindow(runtime, id); defer { window.close() }
        runtime.library.askOpen = id
        try await leftWhileHeld(runtime, window, .call(id), other: .calls) { await runtime.library.select(other) }
    }

    // spec: ask R6: Ask about this call folded while its question is held ends it
    @Test(.timeLimit(.minutes(1))) func foldingAskAboutThisCallEndsItsQuestion() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let window = try await noteWindow(runtime, id); defer { window.close() }
        runtime.library.askOpen = id
        try await leftWhileHeld(runtime, window, .call(id), other: .calls) {
            #expect(pressAccessibilityElement(window, label: S.askCallHeading()))
        }
    }

    // spec: ask R3: the window closed, its content let go as the app lets it go, while a question is held ends it
    @Test(.timeLimit(.minutes(1))) func closingTheWindowEndsItsQuestion() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), id = try await call(runtime, "Planning", at: 1000, summary: "Ship Friday.")
        let window = try await noteWindow(runtime, id); defer { window.close() }
        runtime.library.selection = .page(.home)
        try await leftWhileHeld(runtime, window, .calls, other: .call(id)) { window.contentView = nil }
    }
}

/// Asks `scope` on the page `window` shows, once its line is read, through a server that holds the first request handed to it
/// also when cancelled, as one that ignores a Cancel would, then leaves the page by `leave`: the question ends at once, a second
/// scope, `other`, asks and is answered while the first is still held, and the first, let go, shows nothing and logs no failure.
@MainActor private func leftWhileHeld(_ runtime: AppRuntime, _ window: NSWindow, _ scope: AskScope, other: AskScope,
                                      leave: () async throws -> Void) async throws {
    let ask = runtime.ask, gate = Gate(), sent = Shared(0), logged = Shared<[String]>([])
    let answer = Data(#"{"choices":[{"message":{"content":"Friday."},"finish_reason":"stop"}]}"#.utf8)
    runtime.engines.send = { _, _, _, _, _ in
        sent.value += 1
        if sent.value == 1 { await gate.wait() }
        return .success((200, answer))
    }
    ask.log = { logged.value.append($0) }
    #expect(await runtime.engines.choose("ollama"))
    try await untilDrawn(window) { ask.plans[scope]?.target == .thisMacServer && ask.plans[scope]?.blocked == nil }
    let named = try #require(ask.plans[scope])
    let first = Task { await ask.send(scope, question: "When?", named: named) }
    try await waitUntil { gate.waiting == 1 } // handed to the server
    try await leave()
    try await untilDrawn(window) { ask.asking == nil }
    let second = await ask.plan(other, question: "Who?")
    await ask.send(other, question: "Who?", named: second)
    #expect(ask.answers[other]?.text == "Friday." && sent.value == 2 && gate.waiting == 1, "the first still held")
    gate.open()
    await first.value
    #expect(ask.answers[scope] == nil && ask.problems[scope] == nil && ask.asking == nil)
    #expect(logged.value.count == 1 && logged.value.allSatisfy { $0.hasPrefix("ask-ms ") }, "\(logged.value)")
}

