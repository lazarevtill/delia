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
/// The value of the text field labelled `label`, nil when there is none.
@MainActor private func field(_ window: NSWindow, _ label: String) -> String? {
    accessibilityNodes(window).first { $0.role == "AXTextField" && $0.label == label }?.value
}

/// One window at a time: each opens its own pop-up menus, which the others must not see.
@MainActor @Suite(.serialized) struct SummarySettingsWindowTests {
    // spec: summary R9 R12 R13 R16: the engine is chosen in its pop-up; "Requests go to" and whether a key is saved follow the
    // address in the field, before anything is saved; Save key saves that address and AI, then the key typed, trimmed, for its
    // host, and empties the field; Check sends to the address shown; Remove key removes it
    @Test(.timeLimit(.minutes(1))) func theSummaryFieldsAndButtonsDriveTheEngine() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine { _ in (200, "OK") }, runtime = try summaryRuntime(dir, engine: engine), engines = runtime.engines
        let window = try await showSettings(runtime); defer { window.close() }
        pick(runtime, "openai")
        try await waitUntil { engines.chosen.id == "openai" && shows(window, S.summaryEndpoint("https://api.openai.com/v1/chat/completions")) }
        try await idle(runtime)
        #expect(typeIntoField(window, label: S.summaryBaseUrl(), "https://gateway.example.com/v1"))
        try await waitUntil { shows(window, S.summaryEndpoint("https://gateway.example.com/v1/chat/completions")) }
        #expect(runtime.appSettings.value.summaryEngines["openai"] == nil, "nothing is saved until a click")
        #expect(typeIntoField(window, label: S.summaryModelMac(), "gpt-5"))
        #expect(typeIntoField(window, label: S.summaryKey(), " sk-typed \n"))
        try await waitUntil { shows(window, S.summaryKeyNone()) }
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryKeySave()))
        try await waitUntil { (try? engines.keys("openai").read())?.host == "gateway.example.com" && shows(window, S.summaryKeySaved()) }
        try await idle(runtime)
        #expect(try engines.keys("openai").read()?.address == "sk-typed")
        #expect(runtime.appSettings.value.summaryEngines["openai"] == EngineSetting(baseUrl: "https://gateway.example.com/v1", model: "gpt-5"))
        #expect(field(window, S.summaryKey())?.isEmpty == true, "the key typed goes once saved, and a saved key is never shown")
        // Another host typed: no key is saved for it, and the page says so before anything is saved.
        #expect(typeIntoField(window, label: S.summaryBaseUrl(), "https://other.example.com/v1"))
        try await waitUntil { shows(window, S.summaryKeyNone()) && shows(window, S.summaryEndpoint("https://other.example.com/v1/chat/completions")) }
        #expect(typeIntoField(window, label: S.summaryBaseUrl(), "https://gateway.example.com/v1"))
        try await waitUntil { shows(window, S.summaryKeySaved()) }
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryCheck()))
        try await waitUntil { engines.answer == "OK" && shows(window, S.summaryCheckOk("OK")) }
        try await idle(runtime)
        #expect(engine.sent.last?.url.absoluteString == "https://gateway.example.com/v1/chat/completions")
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryKeyRemove()))
        try await waitUntil { (try? engines.keys("openai").read()) == nil && shows(window, S.summaryKeyNone()) }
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
        #expect(typeIntoField(window, label: S.summaryBaseUrl(), "https://gateway.example.com/v1"))
        #expect(typeIntoField(window, label: S.summaryModelMac(), "gpt-5"))
        #expect(typeIntoField(window, label: S.summaryKey(), "sk-draft"))
        failing.value = true
        pick(runtime, "ollama")
        await runtime.settingsWork.settle()
        try await waitUntil { engines.message == S.captureChoiceNotSaved() }
        try await idle(runtime)
        #expect(engines.chosen.id == "openai" && field(window, S.summaryBaseUrl()) == "https://gateway.example.com/v1")
        #expect(field(window, S.summaryModelMac()) == "gpt-5")
        failing.value = false
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryKeySave()))
        await runtime.settingsWork.settle()
        #expect(try engines.keys("openai").read() == nil, "the key typed went with the switch asked for")
        pick(runtime, "ollama")
        try await waitUntil { engines.chosen.id == "ollama" }
        try await idle(runtime)
        pick(runtime, "openai")
        try await waitUntil { engines.chosen.id == "openai" && field(window, S.summaryBaseUrl()) == "https://api.openai.com/v1" }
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
        #expect(pressAccessibilityElement(window, label: S.summaryCheck()))
        #expect(quitMustWait(runtime), "from the click, before the main actor yields")
        try await waitUntil { engine.sent.count == 1 }
        #expect(!quitMustWait(runtime), "the engine's answer is no settings change")
        #expect(runtime.appSettings.value.summaryEngines["ollama"]?.model == "llama3")
        engine.release()
        try await waitUntil { engines.answer == "OK" }
    }

    // spec: summary R19 R20: Add template's fields and Save save what is typed; the default is chosen in its pop-up; Edit's Save
    // renames; Delete asks first, and its question's Delete removes the template and the default goes back to the first built in
    @Test(.timeLimit(.minutes(1))) func theTemplateControlsSaveWhatIsTyped() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), templates = runtime.templates
        _ = await templates.load().value
        let window = try await showSettings(runtime); defer { window.close() }
        let heading = S.summaryTemplatesHeading()
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesAdd()))
        try await waitUntil { field(window, S.summaryTemplatesName()) != nil }
        #expect(typeIntoField(window, label: S.summaryTemplatesName(), "Sales call"))
        #expect(typeIntoField(window, label: S.summaryTemplatesInstructions(), "List the next steps."))
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesSave(), after: heading))
        try await waitUntil { templates.mine.map(\.name) == ["Sales call"] && field(window, S.summaryTemplatesName()) == nil }
        #expect(templates.instructions("custom-1") == "List the next steps.")
        TemplatesSection(runtime: runtime).defaultTemplateChoice.wrappedValue = "custom-1" // the pop-up's own selection binding
        try await waitUntil { runtime.appSettings.value.summaryTemplate == "custom-1" }
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesEdit(), after: heading))
        try await waitUntil { field(window, S.summaryTemplatesName()) == "Sales call" }
        #expect(typeIntoField(window, label: S.summaryTemplatesName(), "Sales"))
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesSave(), after: heading))
        try await waitUntil { templates.mine.map(\.name) == ["Sales"] }
        #expect(templates.instructions("custom-1") == "List the next steps.")
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesDelete(), after: heading))
        try await waitUntil { shows(window, S.summaryTemplatesDeleteConfirmMac("Sales")) }
        #expect(templates.mine.count == 1, "Delete asks first")
        try await idle(runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryTemplatesDelete(), after: heading))
        try await waitUntil { templates.mine.isEmpty && shows(window, S.summaryTemplatesNone()) }
        #expect(templates.chosenDefault == "general")
    }
}
