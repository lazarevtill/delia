// Who writes summaries on the Mac (docs/specs/summary.md R7, R9, R12, R13, R16): Apple's model unless the user chose another,
// each engine's address and AI saved before they are taken, its key in a memory Keychain, and Check's one fixed line to a
// stand-in engine, so no socket opens.
import DeliaCore
import DeliaStore
import Foundation
import Synchronization
import Testing

/// Each engine's keys in memory, its delete failing while `failDelete` says so.
private final class Keychains: Sendable {
    let failDelete = Shared(false)
    private let items = Mutex<[String: MemoryKeychain]>([:])
    func keys(_ id: String) -> WebhookKeys {
        let keychain = items.withLock { $0[id, default: MemoryKeychain()] }
        items.withLock { $0[id] = keychain }
        return keychain.keys { [failDelete] step in if step == "delete" && failDelete.value { throw POSIXError(.EIO) } }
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
    #expect(runtime.engines.list.map(\.id) == ["apple", "anthropic", "openai", "litellm", "llamacpp", "ollama", "lmstudio", "custom"])
    try await runtime.appSettings.update { $0.summaryEngine = "mistral" }
    let again = try engines(dir)
    #expect(again.appSettings.value.summaryEngine == "mistral", "never a file set aside")
    #expect(again.engines.chosen.id == "apple")
    guard case .success(.apple) = again.engines.snapshot() else { Issue.record("not Apple's model"); return }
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
