// Who writes summaries on the Mac (docs/specs/summary.md R7, R9, R12, R13, R16): Apple's model unless the user chose another,
// each engine's address and AI saved before they are taken, its key in a memory Keychain, and Check's one fixed line to a
// stand-in engine, so no socket opens.
import DeliaCore
import DeliaStore
import Foundation
import Synchronization
import Testing

/// Each engine's keys in memory, its delete failing while `failDelete` says so, and its add waiting for `release` while
/// `holdAdd` says so, `addHeld` once it does.
private final class Keychains: Sendable {
    let failDelete = Shared(false), holdAdd = Shared(false), addHeld = Shared(false), release = DispatchSemaphore(value: 0)
    private let items = Mutex<[String: MemoryKeychain]>([:])
    func keys(_ id: String) -> WebhookKeys {
        let keychain = items.withLock { $0[id, default: MemoryKeychain()] }
        items.withLock { $0[id] = keychain }
        return keychain.keys { [failDelete, holdAdd, addHeld, release] step in
            if step == "delete" && failDelete.value { throw POSIXError(.EIO) }
            if step == "add" && holdAdd.value { holdAdd.value = false; addHeld.value = true; release.wait() }
        }
    }
}
@MainActor private func engines(_ dir: DataDir, _ engine: FakeEngine = FakeEngine(), keychains: Keychains = Keychains()) throws -> AppRuntime {
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, summaryKeys: keychains.keys)
    runtime.summaries.send = engine.send; runtime.engines.send = engine.send
    return runtime
}
@MainActor private func shown(_ engines: SummaryEngines, _ id: String) throws -> EngineView { try #require(engines.list.first { $0.id == id }) }

// spec: summary R12: with nothing chosen, and with an id no config names, summaries are written by Apple's model on this Mac
@MainActor @Test(.timeLimit(.minutes(1))) func nothingChosenAndAnUnknownIdAreApple() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try engines(dir)
    #expect(runtime.engines.chosen.id == "apple" && runtime.engines.chosen.onDevice)
    #expect(runtime.engines.list.map(\.id) == ["apple", "anthropic", "openai", "litellm", "llamacpp", "ollama", "lmstudio", "custom", "responses"])
    try await runtime.appSettings.update { $0.summaryEngine = "mistral" }
    let again = try engines(dir)
    #expect(again.appSettings.value.summaryEngine == "mistral", "never a file set aside")
    #expect(again.engines.chosen.id == "apple")
    guard case .success(.onDevice(let model)) = again.engines.snapshot(), model.engine == "apple" else { Issue.record("not Apple's model"); return }
}

// spec: summary R7 R12: an address R7 refuses is refused, says why, and changes nothing; one it takes is kept as R7 writes it
@MainActor @Test(.timeLimit(.minutes(1))) func anAddressR7RefusesIsRefused() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engines = try engines(dir).engines
    #expect(await !engines.save("ollama", base: "http://example.com/v1", model: "llama3"))
    #expect(try engines.message == S.summaryErrorInsecure() && shown(engines, "ollama").base == "http://localhost:11434/v1")
    #expect(await !engines.save("ollama", base: "http://localhost:11434/v1?x=1", model: "") && engines.message == S.summaryUrlQueryMac())
    #expect(await engines.save("ollama", base: " HTTP://192.168.1.5:11434/v1/ ", model: " llama3 "))
    #expect(try shown(engines, "ollama").base == "http://192.168.1.5:11434/v1" && shown(engines, "ollama").model == "llama3")
    #expect(engines.message.isEmpty)
}

// spec: summary R12: an address on another host removes the key first, and a key that cannot be removed refuses the change
@MainActor @Test(.timeLimit(.minutes(1))) func aNewHostDropsTheKeyFirstAndAFailedDeleteRefusesTheChange() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let keychains = Keychains(), engines = try engines(dir, keychains: keychains).engines
    #expect(await engines.saveKey("anthropic", "sk-1", base: "https://api.anthropic.com", model: "claude-opus-5-5"))
    #expect(try shown(engines, "anthropic").keySaved)
    #expect(await engines.save("anthropic", base: "https://api.anthropic.com/", model: "claude-sonnet-5-5"), "the same host keeps its key")
    #expect(try engines.keys("anthropic").read()?.address == "sk-1")
    keychains.failDelete.value = true
    #expect(await !engines.save("anthropic", base: "https://proxy.example.com", model: "claude-sonnet-5-5"))
    #expect(try engines.message == S.summaryKeychain() && shown(engines, "anthropic").base == "https://api.anthropic.com")
    #expect(try engines.keys("anthropic").read()?.address == "sk-1")
    keychains.failDelete.value = false
    #expect(await engines.save("anthropic", base: "https://proxy.example.com", model: "claude-sonnet-5-5"))
    #expect(try engines.keys("anthropic").read() == nil && !(try shown(engines, "anthropic").keySaved))
}

// spec: summary R12: an engine that needs a key and has none, and a key saved for another host, send nothing
@MainActor @Test(.timeLimit(.minutes(1))) func noKeyAndAKeyForAnotherHostSendNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engine = FakeEngine(), runtime = try engines(dir, engine), runner = runtime.summaries
    await runtime.engines.choose("anthropic")
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general"); await runner.runs[id]?.value
    #expect(runner.problems[id] == .noKey && engine.sent.isEmpty)
    #expect(await runtime.engines.saveKey("anthropic", "sk-1", base: "https://api.anthropic.com", model: "claude-opus-5-5"))
    // As `settings.json` edited by hand: the address now names another host than the key was saved for.
    try await runtime.appSettings.update { $0.summaryEngines["anthropic"] = EngineSetting(baseUrl: "https://elsewhere.example.com", model: "claude-opus-5-5") }
    runner.write(id, template: "general"); await runner.runs[id]?.value
    #expect(runner.problems[id] == .keyHost && engine.sent.isEmpty)
    await runtime.engines.check("anthropic", base: "https://elsewhere.example.com", model: "claude-opus-5-5").value
    #expect(runtime.engines.message == S.summaryErrorKeyHostMac() && engine.sent.isEmpty)
}

// spec: summary R16: Save key saves the address and AI shown first, so the key is bound to the host on screen
@MainActor @Test(.timeLimit(.minutes(1))) func saveKeySavesTheAddressShownFirst() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try engines(dir), engines = runtime.engines
    #expect(await engines.saveKey("openai", "sk-2", base: "https://gateway.example.com/v1", model: "gpt-5"))
    #expect(runtime.appSettings.value.summaryEngines["openai"] == EngineSetting(baseUrl: "https://gateway.example.com/v1", model: "gpt-5"))
    let saved = try engines.keys("openai").read()
    #expect(try saved?.address == "sk-2" && saved?.host == "gateway.example.com" && shown(engines, "openai").keySaved)
}

// spec: summary R16: a key typed for one engine, then another engine chosen, then Save key: nothing is saved for the second
@MainActor @Test(.timeLimit(.minutes(1))) func aKeyTypedForOneEngineIsNeverSavedForAnother() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engines = try engines(dir).engines
    await engines.choose("anthropic")
    let typedFor = engines.chosen // the page's key field belongs to the engine it was typed for
    await engines.choose("openai")
    #expect(await engines.saveKey(typedFor.id, "sk-3", base: typedFor.base, model: typedFor.model))
    #expect(try engines.keys("openai").read() == nil && engines.keys("anthropic").read()?.address == "sk-3")
    #expect(engines.chosen.id == "openai" && !engines.chosen.keySaved)
}

// spec: summary R12 R25: fill a model on a first choice, never on reading settings or over a saved engine.
@MainActor @Test(.timeLimit(.minutes(1))) func aFirstChatGPTChoiceIncludesAModelAndKeepsAnySavedChoice() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try engines(dir), engines = runtime.engines
    try await runtime.appSettings.update { $0.summaryEngine = "openai" }
    #expect(engines.chosen.model.isEmpty)
    #expect(await engines.choose("openai"))
    #expect(engines.chosen.model == "gpt-6-luna")
    #expect(engines.chosen.endpoint == "https://api.openai.com/v1/responses")
    let models = engines.modelChoices(for: engines.chosen)
    #expect(models == ["gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.3-astra"])
    let gateway = engines.view("openai", base: "https://gateway.example.com/v1", model: "gpt-6.3-astra")
    #expect(engines.modelChoices(for: gateway).isEmpty && gateway.endpoint == "https://gateway.example.com/v1/chat/completions")
    #expect(engines.modelChoices(for: engines.view("openai", base: engines.chosen.base + "/proxy", model: "")).isEmpty)
    guard case .server(_, let wire, _, _, _, _, _) = try engines.snapshot().get() else {
        Issue.record("The selected engine did not produce a server request")
        return
    }
    #expect(wire == .responses)
    #expect(runtime.appSettings.value.summaryEngines["openai"]?.model == engines.chosen.model)
    #expect(await engines.setAuto("openai", on: false))
    let custom = "https://gateway.example.com/v1"
    #expect(await engines.save("openai", base: custom, model: ""))
    #expect(await engines.choose("apple"))
    #expect(await engines.choose("openai"))
    #expect(engines.chosen.base == custom && engines.chosen.model.isEmpty && !engines.auto(engines.chosen))
}

// spec: summary R5 R12. Opening an older settings file must show the endpoint the next request will use.
@MainActor @Test(.timeLimit(.minutes(1))) func aPaddedSavedModelUsesThePreviewedAPIWithoutRewritingSettings() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try engines(dir), service = runtime.engines
    let saved = EngineSetting(baseUrl: "https://api.openai.com/v1/", model: " gpt-6-luna  ")
    try await runtime.appSettings.update { $0.summaryEngine = "openai"; $0.summaryEngines["openai"] = saved }
    #expect(service.chosen.endpoint == "https://api.openai.com/v1/responses")
    guard case .server(_, let wire, _, let model, _, _, _) = try service.snapshot().get() else {
        Issue.record("Missing server")
        return
    }
    #expect(wire == .responses && model == "gpt-6-luna")
    #expect(runtime.appSettings.value.summaryEngines["openai"] == saved)
}

// spec: summary R5 R6 R12 R13. A server with the newer API uses its own settings and only the fixed test text.
@MainActor @Test(.timeLimit(.minutes(1))) func anExplicitResponsesServerChecksOnlyItsOwnAddress() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engine = FakeEngine { _ in (200, "OK") }, service = try engines(dir, engine).engines
    let before = try shown(service, "ollama")
    #expect(await service.choose("responses"))
    #expect(service.chosen.base.isEmpty && !service.chosen.keySaved)
    #expect(await service.save("responses", base: before.base, model: "local"))
    #expect(engine.sent.isEmpty)
    await service.check("responses", base: before.base, model: "local").value
    #expect(service.answer == "OK" && engine.sent.count == 1)
    let request = try #require(engine.sent.first)
    #expect(request.url.absoluteString == before.base + "/responses")
    let body = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
    #expect(Set(body.keys) == ["model", "instructions", "input", "store"])
    #expect(body["store"] as? Bool == false && body["input"] as? String == service.config.check.user)
    #expect(try shown(service, "ollama") == before)
    #expect(try shown(service, "custom").base.isEmpty)
}

// spec: summary R12 R16: "Requests go to" shows the address a request is sent to
@MainActor @Test(.timeLimit(.minutes(1))) func theEndpointShownIsTheOneSentTo() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engine = FakeEngine { _ in (200, "OK") }, engines = try engines(dir, engine).engines
    await engines.choose("openai")
    #expect(await engines.saveKey("openai", "sk-4", base: "https://api.example.com/v1/", model: "gpt-5"))
    #expect(engines.chosen.endpoint == "https://api.example.com/v1/chat/completions")
    await engines.check("openai", base: engines.chosen.base, model: engines.chosen.model).value
    #expect(engine.sent.map(\.url.absoluteString) == [engines.chosen.endpoint] && engines.answer == "OK")
    #expect(try shown(engines, "custom").endpoint.isEmpty, "no address, nowhere to send")
}

// spec: summary R9 R12 R13: Save key and check sends nothing on a failed save, even with an older key.
@MainActor @Test(.timeLimit(.minutes(1))) func aCheckNeverFallsBackToTheOldKeyWhenSavingFails() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engine = FakeEngine { _ in (200, "OK") }, keychains = Keychains()
    let service = try engines(dir, engine, keychains: keychains).engines
    await service.choose("openai")
    let choice = service.chosen
    #expect(await service.saveKey(choice.id, UUID().uuidString, base: choice.base, model: choice.model))
    var cleared = false
    let draft = UUID().uuidString
    await service.check(choice.id, base: " ", model: choice.model, key: draft) { cleared = true }.value
    #expect(!cleared && engine.sent.isEmpty && service.chosen.base == choice.base && service.chosen.keySaved)
    #expect(await !service.saveKey(choice.id, draft, base: " ", model: choice.model))
    #expect(service.chosen.base == choice.base && service.chosen.keySaved)
    keychains.failDelete.value = true
    await service.check(choice.id, base: choice.base, model: choice.model, key: draft) { cleared = true }.value
    #expect(!cleared && engine.sent.isEmpty && service.problem == .keychain)
    keychains.failDelete.value = false
    await service.check(choice.id, base: choice.base, model: choice.model, key: draft) { cleared = true }.value
    #expect(cleared && engine.sent.count == 1 && service.answer == "OK")
    #expect(try keychains.keys(choice.id).read()?.address == draft)
    await service.check(choice.id, base: choice.base, model: choice.model, key: "   ").value
    #expect(engine.sent.count == 2 && service.answer == "OK")
    #expect(try keychains.keys(choice.id).read()?.address == draft)
}

// spec: summary R13: Check sends the engine one fixed line with no call content, and shows its word or why not, with the
// engine's own message under it
@MainActor @Test(.timeLimit(.minutes(1))) func theCheckSendsOnlyTheFixedLine() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let answering = Shared(true)
    let engine = FakeEngine { _ in answering.value ? (200, "OK") : (401, "bad key sk-5") }, engines = try engines(dir, engine).engines
    await engines.choose("ollama")
    await engines.check("ollama", base: engines.chosen.base, model: "llama3").value
    let sent = try #require(engine.sent.last)
    let body = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
    let check = engines.config.check
    #expect(body["messages"] as? [[String: String]] == [["role": "system", "content": check.system], ["role": "user", "content": check.user]])
    #expect(body["model"] as? String == "llama3" && engines.answer == "OK" && engines.message.isEmpty)
    answering.value = false
    await engines.check("ollama", base: engines.chosen.base, model: "llama3").value
    #expect(engines.answer == nil && engines.message == S.summaryErrorUnauthorizedMac(S.summaryEngineOllama()) && engines.detail == "bad key sk-5")
    // Apple's model answers on this Mac: nothing is sent.
    await engines.choose("apple")
    await engines.check("apple", base: "", model: "").value
    #expect(engines.answer == "Summary." && engine.sent.count == 2)
}

// spec: summary R9: a key pasted with spaces and a line break is saved trimmed
@MainActor @Test(.timeLimit(.minutes(1))) func aPastedKeyIsSavedTrimmed() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engines = try engines(dir).engines
    #expect(await engines.saveKey("anthropic", "  sk-6 \n", base: "https://api.anthropic.com", model: "claude-opus-5-5"))
    #expect(try engines.keys("anthropic").read()?.address == "sk-6")
}

// spec: summary R6 R9: a successful answer that holds the request's whole key is refused, never rewritten, shown or kept, by
// Check and by a run: one that the old masking turned back into the key, and a one-letter key in ordinary words; an answer
// without the key passes as it is
@MainActor @Test(.timeLimit(.minutes(1))) func aSuccessfulAnswerThatRepeatsTheKeyIsRefused() async throws {
    for (key, text, refused) in [("sk-***", "sk-sk-***", true), ("a", "Call Sam at noon", true), ("sk-other", "Call Sam at noon", false)] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (200, text) }, runtime = try engines(dir, engine)
        #expect(await runtime.engines.saveKey("openai", key, base: "https://api.openai.com/v1", model: "gpt-5"))
        await runtime.engines.choose("openai")
        await runtime.engines.check("openai", base: "https://api.openai.com/v1", model: "gpt-5").value
        let id = try await readySummaryNote(runtime)
        runtime.summaries.write(id, template: "general"); await runtime.summaries.runs[id]?.value
        let file = try? Data(contentsOf: try runtime.recording.store.folder(id).appending(path: "summary.json"))
        if refused {
            #expect(runtime.engines.answer == nil && runtime.engines.detail == nil && runtime.engines.message == S.summaryErrorKeyInAnswerMac(), "\(key)")
            #expect(runtime.summaries.problems[id] == .keyInAnswer && file == nil, "\(key)")
        } else {
            #expect(runtime.engines.answer == text && runtime.engines.message.isEmpty)
            guard case .file(let saved) = try await runtime.recording.store.summary(id) else { Issue.record("no summary file"); continue }
            #expect(saved.summary?.text == text && runtime.summaries.problems[id] == nil)
        }
    }
}

// spec: summary R6 R9: an engine's message that, masked, still holds the whole key is dropped: Check shows only why, and a run
// keeps only the fixed failure
@MainActor @Test(.timeLimit(.minutes(1))) func aMessageThatStillHoldsTheKeyIsDropped() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let engine = FakeEngine { _ in (401, "sk-sk-***") }, runtime = try engines(dir, engine)
    #expect(await runtime.engines.saveKey("openai", "sk-***", base: "https://api.openai.com/v1", model: "gpt-5"))
    await runtime.engines.choose("openai")
    await runtime.engines.check("openai", base: "https://api.openai.com/v1", model: "gpt-5").value
    #expect(runtime.engines.message == S.summaryErrorUnauthorizedMac(S.summaryEngineOpenai()) && runtime.engines.detail == nil && runtime.engines.answer == nil)
    let id = try await readySummaryNote(runtime)
    runtime.summaries.write(id, template: "general"); await runtime.summaries.runs[id]?.value
    #expect(runtime.summaries.problems[id] == .engine(.unauthorized, detail: nil))
}

// spec: summary R13 recording R28: Check saves the address and AI shown as a settings change Quit waits for, and Quit does not
// wait for the request after it
@MainActor @Test(.timeLimit(.minutes(1))) func quitWaitsForChecksSaveButNotItsRequest() async throws {
    let dir = try launchedBefore(tempDir()); defer { try? FileManager.default.removeItem(at: dir.root) }
    let holding = Shared(false), held = Shared(false), release = DispatchSemaphore(value: 0)
    // The settings file's write is held on its worker, as a slow disk would hold it.
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { data, url in
        if holding.value { held.value = true; release.wait() }
        try writeAtomic(data, to: url)
    })
    let engine = FakeEngine(); runtime.engines.send = engine.send
    await runtime.engines.choose("ollama")
    engine.hold(); holding.value = true
    let checking = runtime.engines.check("ollama", base: "http://localhost:11434/v1", model: "llama3")
    try await waitUntil { held.value }
    #expect(quitMustWait(runtime), "the address and AI shown are being saved")
    holding.value = false; release.signal()
    try await waitUntil { engine.sent.count == 1 }
    #expect(!quitMustWait(runtime), "the engine's answer is no settings change")
    engine.release(); await checking.value
    #expect(runtime.engines.answer == "Summary." && runtime.appSettings.value.summaryEngines["ollama"]?.model == "llama3")
}

/// Engine `id`'s switch as `settings.json` holds it.
@MainActor private func entry(_ runtime: AppRuntime, _ id: String) -> AutoChoice? {
    runtime.appSettings.value.autoChoice(id).map { AutoChoice(host: $0.host, on: $0.on) }
}
/// The pause's, the runs' and the consent's counts (rulings 6, 7, 10).
@MainActor private func counts(_ engines: SummaryEngines) -> [Int] { [engines.moves, engines.stops, engines.consents] }
@MainActor private func plus(_ before: [Int], _ moved: [Int]) -> [Int] { zip(before, moved).map(+) }

/// Whether an engine writes a ready note's summary by itself, its switch and what moves the pause, the runs and the consent
/// (R25, R26); one at a time, as each builds a whole runtime.
@Suite(.serialized) @MainActor struct AutomaticEngineTests {
    // spec: summary R25: Apple's model writes by itself with no entry until its switch is turned off, which a relaunch keeps
    @Test(.timeLimit(.minutes(1))) func applesModelWritesByItselfUntilTurnedOff() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir)
        #expect(runtime.engines.auto(runtime.engines.chosen) && entry(runtime, "apple") == nil)
        #expect(await runtime.engines.setAuto("apple", on: false))
        #expect(!runtime.engines.auto(runtime.engines.chosen) && entry(runtime, "apple") == AutoChoice(host: nil, on: false))
        let again = try engines(dir)
        #expect(!again.engines.auto(again.engines.chosen))
        #expect(await again.engines.setAuto("apple", on: true) && again.engines.auto(again.engines.chosen))
    }

    // spec: summary R25: a server on this Mac writes by itself with no entry, at `localhost` or a loopback address
    @Test(.timeLimit(.minutes(1))) func aServerOnThisMacWritesByItselfWithNoEntry() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir), engines = runtime.engines
        try await runtime.appSettings.update { $0.summaryEngine = "ollama" } // chosen before this version: no entry
        #expect(engines.auto(engines.chosen) && entry(runtime, "ollama") == nil)
        #expect(await engines.save("ollama", base: "http://127.0.0.1:11434/v1", model: "llama3") && engines.auto(engines.chosen))
        #expect(await engines.save("ollama", base: "http://[::1]:11434/v1", model: "llama3") && engines.auto(engines.chosen))
    }

    // spec: summary R25: an engine elsewhere with no entry writes nothing by itself: a service, and a server on the user's network
    @Test(.timeLimit(.minutes(1))) func anEngineElsewhereWithNoEntryWritesNothingByItself() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir), engines = runtime.engines
        try await runtime.appSettings.update { $0.summaryEngine = "anthropic" } // chosen before this version: no entry
        #expect(!engines.auto(engines.chosen))
        try await runtime.appSettings.update { $0.summaryEngine = "ollama"; $0.summaryEngines["ollama"] = EngineSetting(baseUrl: "http://192.168.1.5:11434/v1", model: "") }
        #expect(!engines.auto(engines.chosen) && entry(runtime, "ollama") == nil)
    }

    // spec: summary R25. A preference for a server with no saved host never grants access.
    @Test(.timeLimit(.minutes(1))) func aFirstServerCanStayManualBeforeItsFirstAddressIsSaved() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir), service = runtime.engines
        await service.choose("custom")
        let shown = service.chosen
        #expect(!service.auto(shown) && service.switchOn(shown))
        #expect(await service.setAuto("custom", on: false, shown: shown))
        #expect(entry(runtime, "custom") == AutoChoice(host: nil, on: false))
        #expect(!service.auto(shown) && !service.switchOn(shown))
        let again = try engines(dir)
        let restored = again.engines
        #expect(!restored.switchOn(restored.chosen))
        #expect(await restored.setAuto("custom", on: true))
        #expect(restored.switchOn(restored.chosen) && !restored.auto(restored.chosen))
        #expect(await restored.setAuto("custom", on: false))
        #expect(await restored.save("custom", base: "https://gpu.example.net/v1", model: "test"))
        #expect(!restored.auto(restored.chosen) && !restored.switchOn(restored.chosen))
        #expect(await !restored.setAuto("custom", on: true, shown: shown))
        #expect(!restored.auto(restored.chosen))
        #expect(await restored.setAuto("custom", on: true, shown: restored.chosen))
        #expect(restored.auto(restored.chosen))
    }

    // spec: summary R25: the switch acts on the saved engine alone, so turning it off saves while the address typed is refused
    @Test(.timeLimit(.minutes(1))) func turningTheSwitchOffIsSavedEvenWithAnAddressTypedThatIsRefused() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir), engines = runtime.engines
        await engines.choose("ollama")
        #expect(await !engines.save("ollama", base: "http://example.com/v1", model: "") && engines.message == S.summaryErrorInsecure())
        #expect(await engines.setAuto("ollama", on: false))
        #expect(entry(runtime, "ollama") == AutoChoice(host: "localhost", on: false) && !engines.auto(engines.chosen))
        #expect(engines.chosen.base == "http://localhost:11434/v1" && engines.message.isEmpty)
    }

    // spec: summary R25: the switch writes its entry and nothing else: the address, the AI and the key stay as they were
    @Test(.timeLimit(.minutes(1))) func theSwitchNeverTouchesTheAddressOrTheKey() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir), engines = runtime.engines
        #expect(await engines.saveKey("anthropic", "sk-1", base: "https://api.anthropic.com", model: "claude-opus-5-5"))
        await engines.choose("anthropic")
        let before = runtime.appSettings.value.summaryEngines
        #expect(await engines.setAuto("anthropic", on: true))
        #expect(entry(runtime, "anthropic") == AutoChoice(host: "api.anthropic.com", on: true) && engines.auto(engines.chosen))
        #expect(await engines.setAuto("anthropic", on: false) && !engines.auto(engines.chosen))
        #expect(runtime.appSettings.value.summaryEngines == before && runtime.appSettings.value.summaryEngine == "anthropic")
        #expect(try engines.keys("anthropic").read()?.address == "sk-1" && engines.chosen.keySaved)
    }

    // spec: summary R26: a Test that answers moves the pause alone; one that fails moves nothing
    @Test(.timeLimit(.minutes(1))) func aTestThatAnswersMovesThePauseOnly() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let answering = Shared(true), engine = FakeEngine { _ in answering.value ? (200, "OK") : (401, "no") }
        let engines = try engines(dir, engine).engines
        await engines.choose("ollama")
        var moved: [Bool] = []
        engines.moved = { moved.append($0) }
        let before = counts(engines)
        await engines.check("ollama", base: engines.chosen.base, model: engines.chosen.model).value
        #expect(engines.answer == "OK" && counts(engines) == plus(before, [1, 0, 0]) && moved == [false])
        answering.value = false
        await engines.check("ollama", base: engines.chosen.base, model: engines.chosen.model).value
        #expect(engines.answer == nil && counts(engines) == plus(before, [1, 0, 0]) && moved == [false])
    }

    // spec: summary R25 R26: a Test of a typed address of another host saves it, which stops runs and is consent, once, after the
    // key saved for the old host went, which stops runs too
    @Test(.timeLimit(.minutes(1))) func aTestThatSavesAnotherAddressStopsRuns() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engines = try engines(dir, FakeEngine { _ in (200, "OK") }).engines
        await engines.choose("ollama")
        var moved: [Bool] = []
        engines.moved = { moved.append($0) }
        let before = counts(engines)
        await engines.check("ollama", base: "http://127.0.0.1:11434/v1", model: "llama3").value
        #expect(engines.answer == "OK" && engines.chosen.base == "http://127.0.0.1:11434/v1")
        // The key dropped and the save each stop runs at once, before Test's request; its answer then moves the pause on its own.
        #expect(counts(engines) == plus(before, [3, 2, 1]) && moved == [true, true, false])
    }

    // spec: summary R26: a template saved or the default chosen moves the pause alone, once each
    @Test(.timeLimit(.minutes(1))) func aTemplateChangeMovesThePauseOnly() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir), engines = runtime.engines, templates = runtime.templates
        var changes = 0, moved: [Bool] = []
        templates.changed = { changes += 1; engines.pauseMoved() } // as the app wires it
        engines.moved = { moved.append($0) }
        _ = await templates.load().value
        let before = counts(engines)
        #expect(await templates.change(.add(name: "Deals", instructions: "List the deal's next steps.")).value)
        #expect(await !templates.change(.add(name: "", instructions: "x")).value)
        await templates.chooseDefault("standup")
        #expect(changes == 2 && counts(engines) == plus(before, [2, 0, 0]) && moved == [false, false])
    }

    // spec: summary R25 R26: a key saved or removed moves the pause and the runs and is no consent; the switch, a choice and a
    // saved address or AI are consent too
    @Test(.timeLimit(.minutes(1))) func aKeyMovesNoConsentAndTheSwitchAChoiceAndASavedAddressOrAiEachDo() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engines = try engines(dir).engines
        var before = counts(engines)
        #expect(await engines.saveKey("anthropic", "sk-1", base: "https://api.anthropic.com", model: "claude-opus-5-5"))
        #expect(counts(engines) == plus(before, [1, 1, 0])); before = counts(engines)
        await engines.removeKey("anthropic")
        #expect(counts(engines) == plus(before, [1, 1, 0])); before = counts(engines)
        #expect(await engines.choose("anthropic"))
        #expect(counts(engines) == plus(before, [1, 1, 1])); before = counts(engines)
        #expect(await engines.setAuto("anthropic", on: false))
        #expect(counts(engines) == plus(before, [1, 1, 1])); before = counts(engines)
        #expect(await engines.save("anthropic", base: "https://api.anthropic.com", model: "claude-sonnet-5-5"))
        #expect(counts(engines) == plus(before, [1, 1, 1])); before = counts(engines)
        #expect(await engines.save("anthropic", base: "https://proxy.example.com", model: "claude-sonnet-5-5"))
        #expect(counts(engines) == plus(before, [2, 2, 1])) // another host: the key it drops, then the address
    }

    // spec: summary R25 R26: a change moves the counts once, and only when it took effect: nothing changed, a refusal and a save
    // that failed move nothing; an address of another host and a key saved at once move them three times, each as it takes
    // effect: the key the host drops, the address, the key
    @Test(.timeLimit(.minutes(1))) func everyChangeMovesOnceAndOnlyWhenItTookEffect() async throws {
        let dir = try launchedBefore(tempDir()); defer { try? FileManager.default.removeItem(at: dir.root) }
        let failing = Shared(false)
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { data, url in
            if failing.value { throw CocoaError(.fileWriteNoPermission) }
            try writeAtomic(data, to: url)
        })
        let engines = runtime.engines
        var moved: [Bool] = []
        engines.moved = { moved.append($0) }
        let start = counts(engines)
        #expect(await engines.save("ollama", base: "http://localhost:11434/v1", model: ""))
        #expect(await !engines.save("ollama", base: "ftp://localhost", model: ""))
        #expect(counts(engines) == start && moved.isEmpty)
        #expect(await engines.choose("apple")) // its consent written once
        #expect(counts(engines) == plus(start, [1, 1, 1]))
        #expect(await engines.choose("apple"))
        #expect(await engines.setAuto("apple", on: true))
        #expect(counts(engines) == plus(start, [1, 1, 1]))
        failing.value = true
        #expect(await !engines.choose("ollama"))
        #expect(await !engines.setAuto("apple", on: false))
        #expect(counts(engines) == plus(start, [1, 1, 1]))
        failing.value = false
        #expect(await engines.saveKey("openai", "sk-2", base: "https://gpu.example.com/v1", model: "gpt-5"))
        #expect(counts(engines) == plus(start, [4, 4, 2]) && moved == [true, true, true, true])
    }

    // spec: summary R24 R25: Save key with an address of another host stops runs to the old one as the old key goes and as the
    // address is saved, while the new key's Keychain write is still out; the key moves the runs' count again once it is in
    @Test(.timeLimit(.minutes(1))) func saveKeyWithAnotherAddressMovesTheCountsBeforeTheKeyIsWritten() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let keychains = Keychains(), engines = try engines(dir, keychains: keychains).engines
        var moved: [Bool] = []
        engines.moved = { moved.append($0) }
        let start = counts(engines)
        keychains.holdAdd.value = true
        let saving = Task { await engines.saveKey("openai", "sk-2", base: "https://gpu.example.com/v1", model: "gpt-5") }
        try await waitUntil { keychains.addHeld.value }
        #expect(counts(engines) == plus(start, [2, 2, 1]) && moved == [true, true])
        keychains.release.signal()
        #expect(await saving.value)
        #expect(counts(engines) == plus(start, [3, 3, 1]) && moved == [true, true, true])
    }

    // spec: summary R25: "on this Mac" is one rule for the words, the failures and the automatic runs: a server reached
    // directly at `localhost` or a loopback address, whether it needs a key or not, and never `localhost.` with its root's dot
    @Test(.timeLimit(.minutes(1))) func aKeyNeedingEngineAtLocalhostReadsAsOnThisMacAndLocalhostWithADotDoesNot() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engines = try engines(dir).engines
        await engines.choose("ollama")
        #expect(engines.chosen.onThisMac)
        #expect(await engines.save("ollama", base: "https://localhost.:11434/v1", model: ""))
        #expect(!engines.chosen.onThisMac) // saving that address is consent for its host, so it writes by itself as an engine elsewhere
        guard case .success(let dotted) = engines.snapshot() else { Issue.record("no snapshot"); return }
        #expect(!dotted.writer.onThisMac && !dotted.onThisMac)
        await engines.choose("anthropic")
        #expect(await engines.save("anthropic", base: "http://localhost:4000", model: "claude-opus-5-5"))
        #expect(engines.chosen.onThisMac)
        guard case .success(let proxy) = engines.snapshot() else { Issue.record("no snapshot"); return }
        #expect(proxy.writer.onThisMac && proxy.onThisMac)
        #expect(EngineSnapshot.onDevice(FakeTextModel()).onThisMac)
    }

    // spec: summary R25: choosing an engine turns it on for its saved address's host, in the same save
    @Test(.timeLimit(.minutes(1))) func choosingAnEngineTurnsItOnForItsHostInTheSameSave() async throws {
        let dir = try launchedBefore(tempDir()); defer { try? FileManager.default.removeItem(at: dir.root) }
        let writes = Shared(0)
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { data, url in writes.value += 1; try writeAtomic(data, to: url) })
        let engines = runtime.engines
        await runtime.settingsWork.settle()
        let before = writes.value
        #expect(await engines.choose("anthropic"))
        #expect(writes.value == before + 1 && runtime.appSettings.value.summaryEngine == "anthropic")
        #expect(entry(runtime, "anthropic") == AutoChoice(host: "api.anthropic.com", on: true) && engines.auto(engines.chosen))
        #expect(await engines.choose("apple") && entry(runtime, "apple") == AutoChoice(host: nil, on: true))
        await engines.choose("custom") // no address saved: nothing to turn on
        #expect(entry(runtime, "custom") == nil && !engines.auto(engines.chosen))
    }

    // spec: summary R25: saving an address or AI that changed turns the engine on for that host; one unchanged writes nothing
    @Test(.timeLimit(.minutes(1))) func savingAChangedAddressTurnsItOnForThatHost() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir), engines = runtime.engines
        #expect(await engines.save("custom", base: "https://gpu.example.net/v1", model: "local"))
        #expect(entry(runtime, "custom") == AutoChoice(host: "gpu.example.net", on: true) && runtime.appSettings.value.summaryEngine == nil)
        try await runtime.appSettings.update { $0.setAuto("custom", AutoChoice(host: "other.example.net", on: true)) }
        #expect(await engines.save("custom", base: "https://gpu.example.net/v1", model: "local"))
        #expect(entry(runtime, "custom") == AutoChoice(host: "other.example.net", on: true), "nothing changed, nothing written")
        #expect(await engines.save("custom", base: "https://gpu.example.net/v1", model: "bigger"))
        #expect(entry(runtime, "custom") == AutoChoice(host: "gpu.example.net", on: true))
    }

    // spec: summary R25: a key saved for an engine chosen before this version writes nothing by itself: a key is no consent
    @Test(.timeLimit(.minutes(1))) func aKeySavedForAnEngineChosenBeforeThisVersionWritesNothingByItself() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        try Data(#"{"version": 1, "launchAtLoginRegistered": false, "mcpServer": true, "summaryEngine": "openai", "summaryEngines": {"openai": {"baseUrl": "https://api.openai.com/v1", "model": "gpt-5"}}}"#.utf8)
            .write(to: dir.root.appending(path: "settings.json"))
        let runtime = try engines(dir), engines = runtime.engines
        #expect(engines.chosen.id == "openai" && !engines.auto(engines.chosen))
        #expect(await engines.saveKey("openai", "sk-1", base: "https://api.openai.com/v1", model: "gpt-5"))
        #expect(entry(runtime, "openai") == nil && !engines.auto(engines.chosen))
    }

    // spec: summary R25: an engine turned off stays off when it is chosen again; another with no entry gets its default
    @Test(.timeLimit(.minutes(1))) func offForOneEngineStaysOffWhenItIsChosenAgainAndAnotherWithNoEntryGetsItsDefault() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir), engines = runtime.engines
        await engines.choose("anthropic")
        #expect(await engines.setAuto("anthropic", on: false))
        await engines.choose("ollama")
        #expect(engines.auto(engines.chosen) && entry(runtime, "ollama") == AutoChoice(host: "localhost", on: true))
        await engines.choose("anthropic")
        #expect(!engines.auto(engines.chosen) && entry(runtime, "anthropic") == AutoChoice(host: "api.anthropic.com", on: false))
        await engines.choose("openai")
        #expect(engines.auto(engines.chosen) && entry(runtime, "openai") == AutoChoice(host: "api.openai.com", on: true))
    }

    // spec: summary R25: a change of host replaces an entry turned on and keeps one turned off
    @Test(.timeLimit(.minutes(1))) func aChangeOfHostReplacesAnEntryTurnedOnAndKeepsOneTurnedOff() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir), engines = runtime.engines
        await engines.choose("ollama")
        #expect(await engines.save("ollama", base: "http://192.168.1.5:11434/v1", model: ""))
        #expect(entry(runtime, "ollama") == AutoChoice(host: "192.168.1.5", on: true) && engines.auto(engines.chosen))
        #expect(await engines.setAuto("ollama", on: false))
        #expect(await engines.save("ollama", base: "http://192.168.1.6:11434/v1", model: ""))
        #expect(entry(runtime, "ollama") == AutoChoice(host: "192.168.1.5", on: false) && !engines.auto(engines.chosen))
    }

    // spec: summary R25: a Test of a typed, changed address saves it, which turns it on for that host
    @Test(.timeLimit(.minutes(1))) func aTestOfATypedChangedAddressIsASaveAndTurnsItOnForThatHost() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir, FakeEngine { _ in (200, "OK") }), engines = runtime.engines
        await engines.choose("ollama")
        await engines.check("ollama", base: "http://192.168.1.7:11434/v1", model: "").value
        #expect(engines.answer == "OK" && entry(runtime, "ollama") == AutoChoice(host: "192.168.1.7", on: true) && engines.auto(engines.chosen))
    }

    // spec: summary R25: a Test of the address already saved writes no entry
    @Test(.timeLimit(.minutes(1))) func aTestOfTheSavedAddressWritesNoEntry() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try engines(dir, FakeEngine { _ in (200, "OK") }), engines = runtime.engines
        try await runtime.appSettings.update { $0.summaryEngine = "ollama" } // chosen before this version
        await engines.check("ollama", base: engines.chosen.base, model: engines.chosen.model).value
        #expect(engines.answer == "OK" && entry(runtime, "ollama") == nil)
    }
}
