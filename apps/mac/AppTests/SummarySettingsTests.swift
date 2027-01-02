// Settings' Summaries and Templates (docs/specs/summary.md R9, R12, R13, R16, R19, R20), shown in a window of the test process
// and driven through their own fields, pop-ups and buttons: a field's own editor takes the text, a button is pressed and a
// pop-up's menu item chosen through accessibility, and no input is sent to the desktop. A stand-in engine answers.
import AppKit
import DeliaCore
import DeliaStore
import Foundation
import SwiftUI
import Testing

/// The drafts the page shown holds, which a test shares with it.
@MainActor private var shownDrafts = SummaryDrafts()
@MainActor private func showSettings(_ runtime: AppRuntime) async throws -> NSWindow {
    shownDrafts = SummaryDrafts()
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 1000), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Form { SummariesSection(runtime: runtime, drafts: shownDrafts); TemplatesSection(runtime: runtime) }
        .formStyle(.grouped).frame(width: 480))
    window.orderFrontRegardless() // a window of the test process, shown briefly, with no input
    NSApp.finishLaunching(); askOwnAccessibility() // the test process's app answers its own accessibility client once launched
    try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), S.summaryTemplatesHeading()) }
    return window
}
/// Waits until no Settings action runs and the page has drawn what was typed, as a person's click comes after both (R16).
@MainActor private func idle(_ runtime: AppRuntime) async throws {
    await runtime.settingsWork.settle()
    try await waitUntil { !runtime.engines.busy }
    for _ in 0..<5 {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try await Task.sleep(for: .milliseconds(10))
    }
}
/// Chooses engine `id` through "Written by"'s own selection binding, the one its pop-up takes, on the page shown; no check
/// opens a menu, as menu tracking is modal and takes the keyboard and the pointer.
@MainActor private func pick(_ runtime: AppRuntime, _ id: String) { SummariesSection(runtime: runtime, drafts: shownDrafts).engineChoice.wrappedValue = id }
@MainActor private func shows(_ window: NSWindow, _ text: String) -> Bool { UIRunCheckRules.shows(accessibilityNodes(window), text) }
/// The value of the button labelled `label`, nil when there is none: Advanced's and the folded message's say whether they
/// are open.
@MainActor private func button(_ window: NSWindow, _ label: String) -> String? {
    accessibilityNodes(window).first { $0.role == "AXButton" && $0.label == label }?.value
}
/// The value of the text field labelled `label`, nil when there is none.
@MainActor private func field(_ window: NSWindow, _ label: String) -> String? {
    accessibilityNodes(window).first { $0.role == "AXTextField" && $0.label == label }?.value
}

/// One window at a time: each opens its own pop-up menus, which the others must not see.
@MainActor @Suite(.serialized) struct SummarySettingsWindowTests {
    // spec: summary R12 R13: an old blank model is visible and can be filled without a request or a save.
    @Test(.timeLimit(.minutes(1))) func aBlankHostedModelOffersThePresetAsAnEdit() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        try await runtime.appSettings.update { $0.summaryEngine = "openai" }
        let window = try await showSettings(runtime); defer { window.close() }
        let use = S.summaryUseModel("gpt-6-luna")
        try await waitUntil { shows(window, use) && field(window, S.summaryModelMac()) == "" }
        try await idle(runtime)
        #expect(shows(window, S.summaryOpenaiOptions()) && shows(window, S.summaryOpenaiCost()))
        #expect(pressAccessibilityElement(window, label: use))
        try await waitUntil { field(window, S.summaryModelMac()) == "gpt-6-luna" }
        #expect(runtime.engines.chosen.model.isEmpty && engine.sent.isEmpty)
    }

    // spec: summary R9 R12 R13 R16: the engine is chosen in its pop-up; "Requests go to" and whether a key is saved follow the
    // address in the field, under Advanced, before anything is saved; the one Save saves that address and AI, then the key
    // typed, trimmed, for its host, and empties the field; Check sends to the address shown; Remove key removes it
    @Test(.timeLimit(.minutes(1))) func theSummaryFieldsAndButtonsDriveTheEngine() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (200, "OK") }, runtime = try summaryRuntime(dir, engine: engine), engines = runtime.engines
        let window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "openai")
        try await waitUntil { engines.chosen.id == "openai" && shows(window, S.summaryAdvancedMac()) }
        try await idle(runtime)
        #expect(button(window, S.summaryAdvancedMac()) == S.settingsCollapsedMac(), "VoiceOver hears that it is closed")
        #expect(pressAccessibilityElement(window, label: S.summaryAdvancedMac()))
        try await waitUntil { shows(window, S.summaryEndpoint("https://api.openai.com/v1/responses")) }
        #expect(button(window, S.summaryAdvancedMac()) == S.settingsExpandedMac())
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "https://gateway.example.com/v1"))
        try await waitUntil { shows(window, S.summaryEndpoint("https://gateway.example.com/v1/chat/completions")) }
        #expect(runtime.appSettings.value.summaryEngines["openai"] == EngineSetting(baseUrl: "https://api.openai.com/v1", model: "gpt-6-luna"),
                "typing leaves the first choice in place until a click")
        #expect(!shows(window, S.summaryKeyGet()), "a custom host must not suggest the provider's key")
        #expect(typeIntoField(window, label: S.summaryModelMac(), "gpt-5"))
        #expect(typeIntoField(window, label: S.summaryKey(), " sk-typed \n"))
        #expect(!shows(window, S.summaryKeySavedMac()))
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summarySave()))
        try await waitUntil { (try? engines.keys("openai").read())?.host == "gateway.example.com" && shows(window, S.summaryKeySavedMac()) }
        try await idle(runtime)
        #expect(try engines.keys("openai").read()?.address == "sk-typed")
        #expect(runtime.appSettings.value.summaryEngines["openai"] == EngineSetting(baseUrl: "https://gateway.example.com/v1", model: "gpt-5"))
        #expect(field(window, S.summaryKey())?.isEmpty == true, "the key typed goes once saved, and a saved key is never shown")
        // Another host typed: no key is saved for it, and the page says so before anything is saved.
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "https://other.example.com/v1"))
        try await waitUntil { !shows(window, S.summaryKeySavedMac()) && shows(window, S.summaryEndpoint("https://other.example.com/v1/chat/completions")) }
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "https://gateway.example.com/v1"))
        try await waitUntil { shows(window, S.summaryKeySavedMac()) }
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryCheckNamedMac(S.summaryEngineOpenai())))
        try await waitUntil { engines.answer == "OK" && shows(window, S.summaryCheckOkMac(S.summaryEngineOpenai())) }
        #expect(!shows(window, "OK."), "never the AI's own word")
        try await idle(runtime)
        #expect(engine.sent.last?.url.absoluteString == "https://gateway.example.com/v1/chat/completions")
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryKeyRemove()))
        try await waitUntil { (try? engines.keys("openai").read()) == nil && !shows(window, S.summaryKeySavedMac()) }
    }

    // spec: summary R12 R16: for ChatGPT, what it gets names it, the key has its hint and Get a key, which opens its key page
    // only on its click, and the address and AI wait under Advanced, closed, which a problem with them opens; for a server
    // the user runs on this Mac Advanced is open, what it gets names "the AI server on this Mac", and Save saves the AI typed
    // with no key; Test with no key says to paste it above
    @Test(.timeLimit(.minutes(1))) func claudeAndChatGPTKeepTheAddressUnderAdvanced() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (404, "no such model") }, runtime = try summaryRuntime(dir, engine: engine), engines = runtime.engines
        let window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "openai")
        try await waitUntil { engines.chosen.id == "openai" && shows(window, S.summaryKeyHintMac(S.summaryEngineOpenai())) }
        try await idle(runtime)
        #expect(shows(window, S.summaryAutoSendsMac(S.summaryEngineOpenai())), "choosing it is consent: it gets each call by itself")
        #expect(field(window, S.summaryBaseUrlMac()) == nil, "Advanced starts closed")
        #expect(runtime.opened.isEmpty)
        #expect(pressAccessibilityElement(window, label: S.summaryKeyGet()))
        try await waitUntil { runtime.opened.map(\.absoluteString) == ["https://platform.openai.com/api-keys"] }
        // Test with no key: paste it above, never "add it in Settings", said in Settings itself.
        #expect(pressAccessibilityElement(window, label: S.summaryCheckNamedMac(S.summaryEngineOpenai())))
        try await waitUntil { engines.message == S.summaryErrorNoKeySettingsMac(S.summaryEngineOpenai()) && shows(window, engines.message) }
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryKey(), UUID().uuidString))
        let saveAndCheck = S.summaryCheckWithKeyNamedMac(S.summaryEngineOpenai())
        try await waitUntil { shows(window, saveAndCheck) }
        try await idle(runtime)
        #expect(field(window, S.summaryBaseUrlMac()) == nil)
        #expect(pressAccessibilityElement(window, label: saveAndCheck))
        try await waitUntil { engines.problem == .engine(.notFound, detail: "no such model") && field(window, S.summaryBaseUrlMac()) == "https://api.openai.com/v1" }
        #expect(shows(window, S.summaryKeySavedMac()) && field(window, S.summaryKey())?.isEmpty == true)
        #expect(shows(window, S.summaryCheckNamedMac(S.summaryEngineOpenai())) && engine.sent.count == 1)
        pick(runtime, "ollama")
        try await waitUntil { engines.chosen.id == "ollama" && field(window, S.summaryBaseUrlMac()) == "http://localhost:11434/v1" }
        try await idle(runtime)
        #expect(shows(window, S.summaryAutoSendsThisMacMac()) && !shows(window, S.summaryAutoSendsMac("localhost")), "this Mac, not its host")
        #expect(!shows(window, S.summaryKeyGet()))
        #expect(typeIntoField(window, label: S.summaryModelMac(), "llama3"))
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summarySave()))
        try await waitUntil { runtime.appSettings.value.summaryEngines["ollama"]?.model == "llama3" }
        #expect(try engines.keys("ollama").read() == nil && runtime.opened.count == 1)
        pick(runtime, "openai")
        try await waitUntil { engines.chosen.id == "openai" && shows(window, S.summaryKeyGet()) }
        try await idle(runtime)
        #expect(field(window, S.summaryBaseUrlMac()) == "https://api.openai.com/v1", "open again: ChatGPT's latest Test failed on its AI")
    }

    // spec: summary R13: Test says what it sends, shows that it runs, and says the engine is working, never its word; why not
    // is one sentence with the service's own message folded under it; with Apple Intelligence, Settings' own sentence says
    // why it cannot write, with Open Apple Intelligence settings while it is off, and no Test until it can
    @Test(.timeLimit(.minutes(1))) func testSaysWhatItSendsAndWhetherTheEngineWorks() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let refuse = Shared(false)
        let engine = FakeEngine { _ in refuse.value ? (401, "invalid key") : (200, "OK") }, model = FakeTextModel(state: .off)
        let runtime = try summaryRuntime(dir, model: model, engine: engine), engines = runtime.engines
        let window = try await showSettings(runtime); defer { window.close() }
        try await waitUntil { shows(window, S.summaryAppleOffSettingsMac()) }
        let apple = S.summaryCheckNamedMac(S.summaryEngineApple())
        #expect(!shows(window, S.summaryAppleStays()) && button(window, apple) == nil)
        #expect(pressAccessibilityElement(window, label: S.summaryAppleOpenSettings()))
        try await waitUntil { runtime.opened.map(\.absoluteString) == [engines.appleSettingsURL] }
        model.set(.downloading)
        try await waitUntil { shows(window, S.summaryAppleDownloadingSettingsMac()) }
        #expect(!shows(window, S.summaryAppleOpenSettings()) && button(window, apple) == nil)
        model.set(.unsupportedMac)
        try await waitUntil { shows(window, S.summaryAppleUnsupportedSettingsMac()) && button(window, apple) == nil }
        model.set(.ready)
        try await waitUntil { shows(window, S.summaryAppleStays()) && button(window, apple) != nil }
        #expect(!shows(window, S.summaryCheckSends()), "nothing is sent")
        #expect(button(window, S.summaryCheckMac()) == nil, "VoiceOver hears what Test tests")
        #expect(pressAccessibilityElement(window, label: apple))
        try await waitUntil { shows(window, S.summaryCheckOkMac(S.summaryEngineApple())) }
        await engines.choose("ollama")
        try await waitUntil { engines.chosen.id == "ollama" && shows(window, S.summaryCheckSends()) }
        try await idle(runtime)
        let ollama = S.summaryCheckNamedMac(S.summaryEngineOllama())
        engine.hold()
        #expect(pressAccessibilityElement(window, label: ollama))
        try await waitUntil { shows(window, S.summaryCheckingMac()) }
        engine.release()
        try await waitUntil { shows(window, S.summaryCheckOkMac(S.summaryEngineOllama())) && !shows(window, S.summaryCheckingMac()) }
        refuse.value = true
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: ollama))
        try await waitUntil { engines.detail == "invalid key" && shows(window, S.summaryCheckDetailMac()) }
        #expect(shows(window, S.summaryErrorUnauthorizedMac(S.summaryEngineOllama())), "what to do, naming who refused")
        #expect(!shows(window, "invalid key") && !shows(window, S.summaryCheckOkMac(S.summaryEngineOllama())), "folded")
        #expect(button(window, S.summaryCheckDetailMac()) == S.settingsCollapsedMac())
        #expect(pressAccessibilityElement(window, label: S.summaryCheckDetailMac()))
        try await waitUntil { shows(window, "invalid key") && button(window, S.summaryCheckDetailMac()) == S.settingsExpandedMac() }
        // A server on this Mac that does not answer: check that it runs, never the internet.
        engines.send = { _, _, _, _, _ in .failure(.network) }
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: ollama))
        try await waitUntil { engines.message == S.summaryErrorNetworkThisMacMac() && shows(window, engines.message) }
    }

    // spec: summary R16: a switch of engine that cannot be saved keeps the address typed, so it can be corrected, and empties the
    // key typed, so it is never saved for another engine; a switch that is saved lets the drafts go
    @Test(.timeLimit(.minutes(1))) func aRefusedSwitchKeepsTheTypedAddressAndEmptiesTheKey() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let failing = Shared(false)
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { data, url in
            if failing.value { throw CocoaError(.fileWriteNoPermission) }
            try writeAtomic(data, to: url)
        })
        let engines = runtime.engines
        await engines.choose("openai")
        let window = try await showSettings(runtime); defer { window.close() }
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryAdvancedMac()))
        try await waitUntil { field(window, S.summaryBaseUrlMac()) != nil }
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "https://gateway.example.com/v1"))
        #expect(typeIntoField(window, label: S.summaryModelMac(), "gpt-5"))
        #expect(typeIntoField(window, label: S.summaryKey(), "sk-draft"))
        failing.value = true
        pick(runtime, "ollama")
        await runtime.settingsWork.settle()
        try await waitUntil { engines.message == S.captureChoiceNotSaved() }
        try await idle(runtime)
        #expect(engines.chosen.id == "openai" && field(window, S.summaryBaseUrlMac()) == "https://gateway.example.com/v1")
        #expect(field(window, S.summaryModelMac()) == "gpt-5")
        failing.value = false
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summarySave()))
        await runtime.settingsWork.settle()
        #expect(try engines.keys("openai").read() == nil, "the key typed went with the switch asked for")
        pick(runtime, "ollama")
        try await waitUntil { engines.chosen.id == "ollama" }
        try await idle(runtime)
        pick(runtime, "openai")
        try await waitUntil { engines.chosen.id == "openai" && shows(window, S.summaryAdvancedMac()) }
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryAdvancedMac()))
        try await waitUntil { field(window, S.summaryBaseUrlMac()) == "https://gateway.example.com/v1" } // Save took the address, never the key
    }

    // spec: summary R13 recording R28: Check's click is a settings change Quit waits for at once, before the main actor runs
    // anything else, until the address and AI shown are saved; Quit does not wait for the request after it
    @Test(.timeLimit(.minutes(1))) func quitWaitsFromTheClickOfCheck() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (200, "OK") }, runtime = try summaryRuntime(dir, engine: engine), engines = runtime.engines
        await engines.choose("ollama")
        let window = try await showSettings(runtime); defer { window.close() }
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryModelMac(), "llama3"))
        try await idle(runtime)
        engine.hold()
        #expect(!quitMustWait(runtime))
        #expect(pressAccessibilityElement(window, label: S.summaryCheckNamedMac(S.summaryEngineOllama())))
        #expect(quitMustWait(runtime), "from the click, before the main actor yields")
        try await waitUntil { engine.sent.count == 1 }
        // The engine holds the request: Quit's wait, which ends in a turn of its own after the save, ends without its answer.
        try await waitUntil { !quitMustWait(runtime) }
        #expect(runtime.appSettings.value.summaryEngines["ollama"]?.model == "llama3")
        engine.release()
        try await waitUntil { engines.answer == "OK" }
    }

    // spec: summary R13 R25. A slow test must not delay turning off the saved server.
    @Test(.timeLimit(.minutes(1))) func theAutomaticSwitchStaysAvailableDuringATest() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (200, "OK") }, runtime = try summaryRuntime(dir, engine: engine)
        await runtime.engines.choose("ollama")
        let window = try await showSettings(runtime); defer { window.close() }
        try await idle(runtime)
        let target = "gpu.example.net"
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "https://\(target)/v1"))
        try await idle(runtime)
        engine.hold()
        defer { engine.release() }
        #expect(pressAccessibilityElement(window, label: S.summaryCheckNamedMac(S.summaryEngineOllama())))
        try await waitUntil { engine.sent.count == 1 && shows(window, S.summaryAutoSendsMac(target)) }
        try #require(autoSwitch(window)?.enabled == true)
        #expect(pressAccessibilityElement(window, label: S.summaryAutoMac()))
        try await waitUntil { runtime.appSettings.value.autoChoice("ollama")?.on == false }
        #expect(!runtime.engines.auto(runtime.engines.chosen))
        #expect(runtime.engines.answer == nil && runtime.engines.busy)
        engine.release()
        try await waitUntil { runtime.engines.answer == "OK" && !runtime.engines.busy }
        #expect(!runtime.engines.auto(runtime.engines.chosen))
    }

    // spec: summary R13 R25. A rejected opt-out stays visible independently of the test result.
    @Test(.timeLimit(.minutes(1))) func retryingAFailedSwitchDuringATestClearsOnlyTheSwitchFailure() async throws {
        for retryFirst in [true, false] {
            let dir = try launchedBefore(tempDir()); defer { try? FileManager.default.removeItem(at: dir.root) }
            let failing = Shared(false)
            let engine = FakeEngine { _ in (404, "Unknown AI") }
            let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { data, url in
                if failing.value { throw CocoaError(.fileWriteNoPermission) }
                try writeAtomic(data, to: url)
            })
            let service = runtime.engines
            service.send = engine.send
            #expect(await service.choose("ollama"))
            let window = try await showSettings(runtime); defer { window.close() }
            try await idle(runtime)
            engine.hold(); defer { engine.release() }
            let check = service.check("ollama", base: service.chosen.base, model: "local")
            try await waitUntil { engine.sent.count == 1 }
            failing.value = true
            #expect(await !service.setAuto("ollama", on: false))
            try await waitUntil { shows(window, S.captureChoiceNotSaved()) }
            #expect(service.auto(service.chosen))
            if !retryFirst {
                engine.release(); await check.value
                #expect(service.problem != nil)
                try await waitUntil { shows(window, service.message) }
                #expect(shows(window, S.captureChoiceNotSaved()))
            }
            failing.value = false
            #expect(await service.setAuto("ollama", on: false))
            #expect(!service.auto(service.chosen))
            if retryFirst {
                await Task.yield()
                #expect(service.message.isEmpty)
                engine.release(); await check.value
            }
            try await waitUntil { !shows(window, S.captureChoiceNotSaved()) }
            #expect(service.problem != nil)
            #expect(!service.message.isEmpty && shows(window, service.message))
        }
    }

    // spec: summary R12 R14: when the chosen engine's latest run failed on its address or AI, as a note's card says before its
    // Open Settings, Settings shows Advanced open around them; once a run with it works, Advanced starts closed again
    @Test(.timeLimit(.minutes(1))) func aRunThatFailedOnTheAddressOpensAdvancedInSettings() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let works = Shared(false)
        let engine = FakeEngine { _ in works.value ? (200, "Summary.") : (404, "no such model") }
        let runtime = try summaryRuntime(dir, engine: engine), engines = runtime.engines
        #expect(await engines.saveKey("openai", "sk-typed", base: "https://api.openai.com/v1", model: "gpt-typo"))
        #expect(await engines.choose("openai"))
        let id = try await readySummaryNote(runtime)
        runtime.summaries.write(id, template: "general"); await runtime.summaries.runs[id]?.value
        #expect(runtime.summaries.problems[id] == .engine(.notFound, detail: "no such model"))
        let window = try await showSettings(runtime)
        try await idle(runtime)
        #expect(field(window, S.summaryModelMac()) == "gpt-typo", "opened by itself, around what needs fixing")
        window.close()
        works.value = true
        runtime.summaries.write(id, template: "general"); await runtime.summaries.runs[id]?.value
        #expect(runtime.summaries.problems[id] == nil)
        let again = try await showSettings(runtime); defer { again.close() }
        try await idle(runtime)
        #expect(field(again, S.summaryModelMac()) == nil, "closed for ChatGPT once it works")
    }

    // spec: summary R12: each engine keeps whether its own latest run failed on its address or AI: Claude's failure leaves
    // ChatGPT's Advanced open when Settings shows ChatGPT again, and closing it there still wins
    @Test(.timeLimit(.minutes(1))) func oneEnginesAddressFailureLeavesAnothersAlone() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (404, "no such model") }
        let runtime = try summaryRuntime(dir, engine: engine), engines = runtime.engines
        #expect(await engines.saveKey("openai", "sk-typed", base: "https://api.openai.com/v1", model: "gpt-typo"))
        #expect(await engines.saveKey("anthropic", "sk-ant", base: "https://api.anthropic.com", model: "claude-typo"))
        let id = try await readySummaryNote(runtime)
        for chosen in ["openai", "anthropic"] {
            #expect(await engines.choose(chosen))
            runtime.summaries.write(id, template: "general"); await runtime.summaries.runs[id]?.value
            #expect(runtime.summaries.problems[id] == .engine(.notFound, detail: "no such model"))
        }
        #expect(await engines.choose("openai"))
        let window = try await showSettings(runtime); defer { window.close() }
        try await idle(runtime)
        #expect(field(window, S.summaryModelMac()) == "gpt-typo", "ChatGPT's own failure still opens it")
        #expect(pressAccessibilityElement(window, label: S.summaryAdvancedMac()))
        try await waitUntil { field(window, S.summaryModelMac()) == nil } // closing it wins
    }

    // spec: summary R5 R12 R16. Pick with Advanced closed. The model and endpoint are drafts until Save.
    @Test(.timeLimit(.minutes(1))) func directModelChoicesAppearBeforeAdvancedAndNeverSend() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (200, "OK") }, runtime = try summaryRuntime(dir, engine: engine), engines = runtime.engines
        let window = try await showSettings(runtime); defer { window.close() }
        for (id, title, hint, initial, choice, endpoint) in [
            ("anthropic", S.summaryClaudeOptions(), S.summaryClaudeCost(), "claude-opus-5-5", "claude-haiku-5-5", "https://api.anthropic.com/v1/messages"),
            ("openai", S.summaryOpenaiOptions(), S.summaryOpenaiCost(), "gpt-6-luna", "gpt-6.2-sol", "https://api.openai.com/v1/responses")
        ] {
            pick(runtime, id)
            try await waitUntil { engines.chosen.id == id && shows(window, hint) }
            try await idle(runtime)
            #expect(shows(window, title) && field(window, S.summaryBaseUrlMac()) == nil)
            let selection = SummariesSection(runtime: runtime, drafts: shownDrafts).modelChoice(engines.chosen)
            #expect(selection.wrappedValue == initial)
            selection.wrappedValue = choice
            try await waitUntil { shows(window, S.summaryModelUnsaved()) }
            #expect(engines.chosen.model == initial && engine.sent.isEmpty)
            #expect(pressAccessibilityElement(window, label: S.summaryAdvancedMac()))
            try await waitUntil { field(window, S.summaryModelMac()) == choice && shows(window, S.summaryEndpoint(endpoint)) }
            try await idle(runtime)
            #expect(typeIntoField(window, label: S.summaryModelMac(), ""))
            try await waitUntil { field(window, S.summaryModelMac()) == "" && !shows(window, S.summaryModelUnsaved()) }
            selection.wrappedValue = choice
            try await waitUntil { field(window, S.summaryModelMac()) == choice && shows(window, S.summaryModelUnsaved()) }
            try await idle(runtime)
            #expect(pressAccessibilityElement(window, label: S.summarySave()))
            try await waitUntil { engines.chosen.model == choice && !shows(window, S.summaryModelUnsaved()) }
            try await idle(runtime)
            let custom = String(repeating: "unlisted-name", count: 16)
            #expect(typeIntoField(window, label: S.summaryModelMac(), custom))
            try await waitUntil { selection.wrappedValue == custom }
            #expect(pressAccessibilityElement(window, label: S.summaryAdvancedMac()))
            try await waitUntil { field(window, S.summaryModelMac()) == nil && shows(window, custom) }
            #expect(pressAccessibilityElement(window, label: S.summaryAdvancedMac()))
            try await waitUntil { field(window, S.summaryModelMac()) == custom }
            try await idle(runtime)
            #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "https://gateway.example.com/v1"))
            try await waitUntil { !shows(window, title) && !shows(window, hint) }
            #expect(engines.chosen.model == choice && engine.sent.isEmpty)
        }
    }

    // spec: recording R33 models R5. Only the in-memory stand-in receives these off-screen accessibility actions.
    @Test(.timeLimit(.minutes(1))) func fastSpeakersShowProgressStopAndRemoveAtNarrowWidth() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let held = HeldOnThisMac(), model = heldSpeakerLabels(held, AppSettings(dir: dir))
        await model.settle()
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Form { FastSpeakerSection(model: model) }.formStyle(.grouped))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless()
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        try await waitUntil { button(window, S.settingsVoicesDownload()) != nil }
        #expect(held.steps.isEmpty)
        try #require(pressAccessibilityElement(window, label: S.settingsVoicesDownload()))
        try await waitUntil { held.downloading && button(window, S.settingsVoicesStop()) != nil }
        #expect(model.activity == .downloading(40))
        try #require(pressAccessibilityElement(window, label: S.settingsVoicesStop()))
        try await waitUntil { !held.downloading && button(window, S.settingsVoicesDownload()) != nil }
        try #require(pressAccessibilityElement(window, label: S.settingsVoicesDownload()))
        try await waitUntil { held.downloading }
        held.land()
        try await waitUntil { model.enabled && button(window, S.settingsVoicesRemove()) != nil }
        try #require(pressAccessibilityElement(window, label: S.settingsVoicesRemove()))
        try await waitUntil { !model.enabled && button(window, S.settingsVoicesDownload()) != nil }
        #expect(held.steps == ["download", "cancel", "download", "remove"])
    }

    // spec: summary R13 webhook R3 setup R14: in the whole Settings, VoiceOver hears each Test by what it tests, and
    // Troubleshooting opens through an accessibility press, as VoiceOver's; nothing is pressed but through accessibility
    @Test(.timeLimit(.minutes(1))) func settingsNamesEachTestAndTroubleshootingOpensByAPress() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false)
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        // Tall enough for every section's rows to be built.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 4000), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsPage(runtime: runtime))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        try await waitUntil { shows(window, S.settingsTroubleshooting()) && button(window, S.summaryCheckNamedMac(S.summaryEngineApple())) != nil }
        #expect(button(window, S.settingsWebhookTestNamedMac()) != nil && button(window, S.summaryCheckMac()) == nil)
        // Wait for both the launch file check and the resulting SwiftUI accessibility update.
        await runtime.transcription.fastSpeakers.settle()
        #expect(runtime.transcription.fastSpeakers.files == .absent && runtime.transcription.fastSpeakers.issue == nil)
        try await waitUntil { button(window, S.settingsVoicesDownload()) != nil }
        #expect(!shows(window, S.setupStepOsVersion()), "closed")
        #expect(pressAccessibilityElement(window, label: S.settingsTroubleshooting()))
        try await waitUntil { shows(window, S.setupStepOsVersion()) }
        #expect(button(window, S.settingsTroubleshooting()) == S.settingsExpandedMac())
    }

    // spec: summary R19 R20: Add template's fields and Save save what is typed; the default is chosen in its pop-up; Edit's Save
    // renames; Delete says first what deleting keeps, and its Delete removes the template and the default goes back to the
    // first built in; one line names the three built in, and each Edit and Delete is labelled with its template's name
    @Test(.timeLimit(.minutes(1))) func theTemplateControlsSaveWhatIsTyped() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), templates = runtime.templates
        _ = await templates.load().value
        let window = try await showSettings(runtime); defer { window.close() }
        let heading = S.summaryTemplatesHeading()
        let builtIn = S.summaryTemplatesBuiltInMac(S.summaryTemplateGeneral(), S.summaryTemplateOneOnOneMac(), S.summaryTemplateStandup())
        try await idle(runtime)
        #expect(shows(window, builtIn) && accessibilityNodes(window).contains { $0.role == "AXPopUpButton" && $0.label == S.summaryTemplatesDefaultMac() })
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesAdd()))
        try await waitUntil { field(window, S.summaryTemplatesName()) != nil && shows(window, S.summaryTemplatesHintMac()) }
        #expect(typeIntoField(window, label: S.summaryTemplatesName(), "Sales call"))
        #expect(typeIntoField(window, label: S.summaryTemplatesInstructionsMac(), "List the next steps."))
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesSave(), after: heading))
        try await waitUntil { templates.mine.map(\.name) == ["Sales call"] && field(window, S.summaryTemplatesName()) == nil }
        #expect(templates.instructions("custom-1") == "List the next steps.")
        TemplatesSection(runtime: runtime).defaultTemplateChoice.wrappedValue = "custom-1" // the pop-up's own selection binding
        try await waitUntil { runtime.appSettings.value.summaryTemplate == "custom-1" }
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesEditNamedMac("Sales call"), after: heading))
        try await waitUntil { field(window, S.summaryTemplatesName()) == "Sales call" }
        #expect(typeIntoField(window, label: S.summaryTemplatesName(), "Sales"))
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesSave(), after: heading))
        try await waitUntil { templates.mine.map(\.name) == ["Sales"] }
        #expect(templates.instructions("custom-1") == "List the next steps.")
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesDeleteNamedMac("Sales"), after: heading))
        try await waitUntil { shows(window, S.summaryTemplatesDeleteNoteMac("Sales")) }
        #expect(templates.mine.count == 1, "Delete says first what it keeps")
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesDelete(), after: heading))
        try await waitUntil { templates.mine.isEmpty && shows(window, builtIn) }
        #expect(templates.chosenDefault == "general")
    }
}

/// The automatic summary's switch on the page shown: whether it is on, and whether it can be changed.
@MainActor private func autoSwitch(_ window: NSWindow, label: String = S.summaryAutoMac()) -> (on: Bool, enabled: Bool)? {
    var state: (on: Bool, enabled: Bool)?
    _ = accessibilityNodes(window, stop: { node, object in
        guard node.role == "AXCheckBox", node.label == label else { return false }
        state = (node.value == "1", object.value(forKey: "accessibilityEnabled") as? Bool ?? false); return true
    })
    return state
}
/// The host the host's queue sent a new note's summary to by itself, once it was written.
@MainActor private func sentByItself(_ runtime: AppRuntime, _ engine: FakeEngine) async throws -> String? {
    runtime.auto.begin()
    let note = try await autoNote(runtime), before = engine.sent.count
    madeReady(runtime.auto, note)
    try await waitUntil { runtime.summaries.saved[note.header.id] == 1 && runtime.auto.current == nil }
    return engine.sent.dropFirst(before).first?.url.host()
}
/// A settings file from before this version: `engine` chosen at `base`, with no entry of the switch.
private func legacy(_ dir: DataDir, _ engine: String, _ base: String) throws {
    try Data(#"{"version": 1, "launchAtLoginRegistered": false, "mcpServer": true, "summaryEngine": "\#(engine)", "summaryEngines": {"\#(engine)": {"baseUrl": "\#(base)", "model": "llama3"}}}"#.utf8)
        .write(to: dir.root.appending(path: "settings.json"))
}

/// The automatic summary in Settings: the caption under the picker, what goes by itself and to whom, from the saved engine, the
/// switch under Test and a pause's lines; one window at a time.
@MainActor @Suite(.serialized) struct AutomaticSummarySettingsTests {
    // spec: summary R30: On this Mac's file, whose download starts with no click, is removed from Settings also halfway: pressed
    // while it downloads, Remove stops it, deletes what came and chooses Apple Intelligence, which is saved
    @Test(.timeLimit(.minutes(1))) func removeInSettingsEndsADownloadHalfway() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false)
        runtime.onThisMac.listed = true
        await runtime.onThisMac.load()
        try await waitUntil { runtime.heldOnThisMac.downloading }
        let window = try await showSettings(runtime); defer { window.close() }
        try await waitUntil { shows(window, onThisMacSentence(runtime.onThisMac)) && button(window, S.summaryLocalRemove()) != nil }
        #expect(pressAccessibilityElement(window, label: S.summaryLocalRemove(), after: S.summarySettingsHeadingMac()))
        try await waitUntil { runtime.heldOnThisMac.steps.last == "open" && !runtime.heldOnThisMac.downloading }
        #expect(runtime.heldOnThisMac.steps.contains("cancel") && runtime.heldOnThisMac.steps.contains("remove"))
        #expect(runtime.appSettings.value.summaryEngine == SummaryEngines.apple && !runtime.onThisMac.asked)
        try await waitUntil { shows(window, S.summaryAppleStays()) && button(window, S.summaryLocalRemove()) == nil }
    }

    // spec: summary R25: the switch shows for every engine, on for Apple's model, a preference for a server with no address
    @Test(.timeLimit(.minutes(1))) func theSwitchShowsForEveryEngineAndIsOnForApplesModel() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), window = try await showSettings(runtime); defer { window.close() }
        try await waitUntil { autoSwitch(window).map { $0.on && $0.enabled } == true }
        pick(runtime, "anthropic")
        try await waitUntil { runtime.engines.chosen.id == "anthropic" && autoSwitch(window).map { $0.on && $0.enabled } == true }
        pick(runtime, "custom")
        try await waitUntil { runtime.engines.chosen.id == "custom" && autoSwitch(window, label: S.summaryAutoAfterSave()).map { $0.on && $0.enabled } == true }
        try await idle(runtime)
        #expect(runtime.appSettings.value.autoChoice("custom") == nil)
    }

    // spec: summary R25: the caption under "Written by" is always there and says the one chosen gets each new call
    @Test(.timeLimit(.minutes(1))) func theCaptionUnderThePickerIsAlwaysThereAndSaysCallsAreSent() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), window = try await showSettings(runtime); defer { window.close() }
        for id in ["apple", "anthropic", "ollama", "custom"] {
            pick(runtime, id)
            try await waitUntil { runtime.engines.chosen.id == id && shows(window, S.summaryAutoChoiceMac()) }
        }
    }

    // spec: summary R25: a server on this Mac says it gets each call by itself, named as the server on this Mac
    @Test(.timeLimit(.minutes(1))) func aServerOnThisMacSaysItGetsEachCallByItself() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "ollama")
        try await waitUntil { shows(window, S.summaryAutoSendsThisMacMac()) && !shows(window, S.summarySettingsDetailThisMacMac()) }
    }

    // spec: summary R25: a service at its own address is named, one at another address is named by its host, and the runs go there
    @Test(.timeLimit(.minutes(1))) func aServiceAtItsOwnAddressIsNamedAndOneAtAnotherAddressIsNamedByItsHost() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), engines = runtime.engines
        let window = try await showSettings(runtime); defer { window.close() }
        #expect(await engines.saveKey("openai", "sk-1", base: "https://api.openai.com/v1", model: "gpt-5"))
        pick(runtime, "openai")
        try await waitUntil { shows(window, S.summaryAutoSendsMac(S.summaryEngineOpenai())) }
        #expect(try await sentByItself(runtime, engine) == "api.openai.com")
        #expect(await engines.save("openai", base: "https://gateway.example.com/v1", model: "gpt-5"))
        #expect(await engines.saveKey("openai", "sk-1", base: "https://gateway.example.com/v1", model: "gpt-5"))
        try await waitUntil { shows(window, S.summaryAutoSendsMac("gateway.example.com")) }
        #expect(try await sentByItself(runtime, engine) == "gateway.example.com")
    }

    // spec: summary R25: turned off, the page says calls go only on a click
    @Test(.timeLimit(.minutes(1))) func turnedOffItSaysOnlyOnAClick() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "ollama")
        try await waitUntil { shows(window, S.summaryAutoSendsThisMacMac()) }
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryAutoMac()))
        try await waitUntil { shows(window, S.summarySettingsDetailThisMacMac()) && !shows(window, S.summaryAutoSendsThisMacMac()) }
        #expect(autoSwitch(window)?.on == false && runtime.appSettings.value.autoChoice("ollama")?.on == false)
    }

    // spec: summary R25: another computer typed over a saved one: the page still names the saved one, and the runs go there
    @Test(.timeLimit(.minutes(1))) func anotherComputerTypedOverASavedOneStillNamesAndSendsToTheSavedOne() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        let window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "ollama")
        #expect(await runtime.engines.save("ollama", base: "http://192.168.1.5:11434/v1", model: "llama3"))
        try await waitUntil { shows(window, S.summaryAutoSendsMac("192.168.1.5")) }
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "http://192.168.1.9:11434/v1"))
        try await waitUntil { shows(window, S.summaryAutoUnsavedMac("192.168.1.5")) && shows(window, S.summaryAutoSendsMac("192.168.1.5")) }
        #expect(try await sentByItself(runtime, engine) == "192.168.1.5")
    }

    // spec: summary R25: this Mac typed over a saved other computer: the page names the saved one, and the runs go there
    @Test(.timeLimit(.minutes(1))) func thisMacTypedOverASavedOtherComputerStillNamesAndSendsToTheSavedOne() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        let window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "ollama")
        #expect(await runtime.engines.save("ollama", base: "http://192.168.1.5:11434/v1", model: "llama3"))
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "http://localhost:11434/v1"))
        try await waitUntil { shows(window, S.summaryAutoUnsavedMac("192.168.1.5")) && shows(window, S.summaryAutoSendsMac("192.168.1.5")) }
        #expect(!shows(window, S.summaryAutoSendsThisMacMac()))
        #expect(try await sentByItself(runtime, engine) == "192.168.1.5")
    }

    // spec: summary R25: another computer typed over a saved server on this Mac gets nothing until Save
    @Test(.timeLimit(.minutes(1))) func anotherComputerTypedOverASavedServerOnThisMacSendsNothingThereUntilSave() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        let window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "ollama")
        try await waitUntil { shows(window, S.summaryAutoSendsThisMacMac()) }
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "http://192.168.1.5:11434/v1"))
        try await waitUntil { shows(window, S.summaryAutoUnsavedThisMacMac()) && shows(window, S.summaryAutoSendsThisMacMac()) }
        #expect(try await sentByItself(runtime, engine) == "localhost")
    }

    // spec: summary R25: for an engine elsewhere chosen before this version, the switch turned on with another address typed
    // turns it on for the saved address, and the runs go only there
    @Test(.timeLimit(.minutes(1))) func turningTheSwitchOnForALegacyEngineElsewhereWithAnotherAddressTypedTurnsItOnForTheSavedOneAndSendsOnlyThere() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        try legacy(dir, "ollama", "http://192.168.1.5:11434/v1")
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        let window = try await showSettings(runtime); defer { window.close() }
        try await waitUntil { autoSwitch(window)?.on == false && shows(window, S.summarySettingsDetailNamedMac("192.168.1.5")) }
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "http://192.168.1.9:11434/v1"))
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryAutoMac()))
        try await waitUntil { autoSwitch(window)?.on == true && shows(window, S.summaryAutoSendsMac("192.168.1.5")) }
        #expect(runtime.appSettings.value.autoChoice("ollama").map { $0.host == "192.168.1.5" && $0.on } == true)
        #expect(field(window, S.summaryBaseUrlMac()) == "http://192.168.1.9:11434/v1" && runtime.engines.chosen.base == "http://192.168.1.5:11434/v1")
        #expect(try await sentByItself(runtime, engine) == "192.168.1.5")
    }

    // spec: summary R25: the switch turned on with this Mac typed over a saved other computer sends to the saved one
    @Test(.timeLimit(.minutes(1))) func turningTheSwitchOnWithThisMacTypedOverASavedOtherComputerSendsToTheSavedOne() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        try legacy(dir, "ollama", "http://192.168.1.5:11434/v1")
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        let window = try await showSettings(runtime); defer { window.close() }
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "http://localhost:11434/v1"))
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryAutoMac()))
        try await waitUntil { autoSwitch(window)?.on == true && shows(window, S.summaryAutoSendsMac("192.168.1.5")) }
        #expect(runtime.appSettings.value.autoChoice("ollama").map { $0.host == "192.168.1.5" && $0.on } == true)
        #expect(try await sentByItself(runtime, engine) == "192.168.1.5")
    }

    // spec: summary R25: with no address saved, one typed names no host and says nothing is sent by itself
    @Test(.timeLimit(.minutes(1))) func anAddressTypedWithNoneSavedNamesNoHostAndSaysNothingIsSent() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "custom")
        try await waitUntil { runtime.engines.chosen.id == "custom" }
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "https://gpu.example.net/v1"))
        let label = S.summaryAutoAfterSave()
        try await waitUntil { shows(window, S.summaryAutoUnsavedNoneMac()) && autoSwitch(window, label: label)?.on == true }
        #expect(!runtime.engines.auto(runtime.engines.chosen))
        #expect(pressAccessibilityElement(window, label: label))
        try await waitUntil { runtime.appSettings.value.autoChoice("custom")?.on == false }
        #expect(runtime.engines.chosen.host == nil && field(window, S.summaryBaseUrlMac()) == "https://gpu.example.net/v1")
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryCheckNamedMac(engineName("custom"))))
        try await waitUntil { runtime.engines.chosen.host == "gpu.example.net" && autoSwitch(window)?.on == false }
        #expect(!runtime.engines.auto(runtime.engines.chosen))
    }

    // spec: summary R25: after a Test of a typed address, which saves it, Settings names that host and it gets calls by itself
    @Test(.timeLimit(.minutes(1))) func afterATestOfATypedAddressSettingsNamesThatHost() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (200, "OK") }, runtime = try summaryRuntime(dir, engine: engine)
        let window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "custom")
        try await waitUntil { runtime.engines.chosen.id == "custom" }
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "https://gpu.example.net/v1"))
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryCheckNamedMac(engineName("custom"))))
        try await waitUntil { runtime.engines.answer == "OK" && shows(window, S.summaryAutoSendsMac("gpu.example.net")) && autoSwitch(window)?.on == true }
    }

    // spec: summary R25: the switch turned off with an address typed saves the switch alone
    @Test(.timeLimit(.minutes(1))) func turningTheSwitchOffWithAnAddressTypedSavesOnlyTheSwitch() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "ollama")
        try await waitUntil { autoSwitch(window)?.on == true }
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "http://example.com/v1"))
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryAutoMac()))
        try await waitUntil { autoSwitch(window)?.on == false }
        #expect(runtime.appSettings.value.autoChoice("ollama").map { $0.host == "localhost" && !$0.on } == true)
        #expect(runtime.appSettings.value.summaryEngines["ollama"] == nil && field(window, S.summaryBaseUrlMac()) == "http://example.com/v1")
    }

    // spec: summary R26: while paused, Settings says why under the switch, and that it goes on once that is fixed
    @Test(.timeLimit(.minutes(1))) func aPauseSaysWhyAndThatItGoesOnOnceFixed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: titling(state: .unsupportedMac)), window = try await showSettings(runtime); defer { window.close() }
        runtime.auto.begin()
        madeReady(runtime.auto, try await autoNote(runtime))
        try await waitUntil { shows(window, S.summaryAppleUnsupportedMac()) && shows(window, S.summaryAutoPausedMac()) }
        runtime.engines.pauseMoved()
        try await waitUntil { !shows(window, S.summaryAutoPausedMac()) }
    }

    // spec: summary R25 R16: with the switch off, the sentence names the saved address, never the one typed, and a click's
    // summary goes there
    @Test(.timeLimit(.minutes(1))) func withTheSwitchOffTheSentenceNamesTheSavedAddressNotTheOneTyped() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine)
        let window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "ollama")
        #expect(await runtime.engines.save("ollama", base: "http://192.168.1.5:11434/v1", model: "llama3"))
        #expect(await runtime.engines.setAuto("ollama", on: false))
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryBaseUrlMac(), "http://localhost:11434/v1"))
        try await waitUntil { shows(window, S.summaryAutoUnsavedMac("192.168.1.5")) }
        try await idle(runtime)
        #expect(shows(window, S.summarySettingsDetailNamedMac("192.168.1.5")) && !shows(window, S.summarySettingsDetailThisMacMac()))
        let id = try await autoNote(runtime).header.id
        runtime.summaries.write(id, template: "general"); await runtime.summaries.runs[id]?.value
        #expect(engine.sent.last?.url.host() == "192.168.1.5")
    }

    // spec: summary R25 R26: every new text is one sentence in plain words in each of the three languages
    @Test func everyNewTextIsOneSentenceInThreeLanguages() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let catalog = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/strings/catalog.json"))) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        let plain = try JSONDecoder().decode(PlainWords.self, from: Data(contentsOf: root.appending(path: "shared/config/plain-language.json")))
        for key in ["summary.auto-mac", "summary.auto.choice-mac", "summary.auto.sends-this-mac-mac", "summary.auto.sends-mac", "summary.auto.unsaved-mac",
                    "summary.auto.unsaved-this-mac-mac", "summary.auto.unsaved-none-mac", "summary.auto.paused-mac", "summary.auto.after-save",
                    "summary.settings.detail-named-mac", "summary.settings.detail-this-mac-mac", "summary.check.sends"] {
            let entry = try #require(strings[key], "\(key)")
            for language in ["en", "ru", "es"] {
                let text = try #require(entry[language] as? String, "\(key) \(language)").replacingOccurrences(of: "{0}", with: "Claude")
                #expect(UIRunCheckRules.problems(text, plain).isEmpty, "\(key) \(language)")
                #expect(!text.split(separator: " ").contains { $0.contains("-") && $0.first?.isLowercase == true }, "\(key) \(language): a hyphenated word")
            }
        }
    }
}
