// The summary templates in the app (docs/specs/summary.md R19, R20): Settings' changes saved in turn with their refusals in
// plain words, and the default template.
import DeliaCore
import DeliaStore
import Foundation
import Testing

// spec: summary R19: changes asked for one after the other are saved in that order, each before it shows, and a new launch
// reads them; Quit waits for them
@MainActor @Test(.timeLimit(.minutes(1))) func templateChangesAreSavedInTurn() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), templates = runtime.templates
    templates.change(.add(name: "Sales call", instructions: "Write the deal's next steps."))
    templates.change(.add(name: "Hiring", instructions: "Write what the candidate said."))
    let last = templates.change(.edit(id: "custom-1", name: " Sales ", instructions: "Write the next steps."))
    #expect(quitMustWait(runtime))
    #expect(await last.value)
    #expect(templates.mine.map(\.name) == ["Sales", "Hiring"] && templates.instructions("custom-1") == "Write the next steps.")
    #expect(templates.all.map(\.id) == ["general", "one-on-one", "standup", "custom-1", "custom-2"])
    #expect(templates.all.map(\.name).prefix(3) == [S.summaryTemplateGeneral(), S.summaryTemplateOneOnOneMac(), S.summaryTemplateStandup()])
    let again = try AppRuntime(dir: dir, reconcileModels: false)
    _ = await again.templates.load().value
    #expect(again.templates.mine == templates.mine)
}

// spec: summary R19: a change refused says why in one plain sentence and changes nothing; a file a newer Delia wrote is shown
// as such and refuses every change
@MainActor @Test(.timeLimit(.minutes(1))) func aRefusedTemplateChangeSaysWhy() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), templates = runtime.templates
    #expect(await templates.change(.add(name: "Sales", instructions: "Next steps.")).value)
    #expect(await !templates.change(.add(name: "  ", instructions: "x")).value && templates.message == S.summaryTemplateErrorName())
    #expect(await !templates.change(.add(name: "sales", instructions: "x")).value && templates.message == S.summaryTemplateErrorNameTaken())
    #expect(await !templates.change(.add(name: String(repeating: "n", count: templates.limits.maxNameChars + 1), instructions: "x")).value)
    #expect(templates.message == S.summaryTemplateErrorNameLong(String(templates.limits.maxNameChars)))
    #expect(await !templates.change(.delete(id: "custom-9")).value && templates.message == S.summaryErrorTemplate())
    #expect(templates.mine.map(\.name) == ["Sales"])
    #expect(await templates.change(.delete(id: "custom-1")).value && templates.message == nil && templates.mine.isEmpty)
    try Data("{\"version\": 2, \"next\": 1, \"templates\": []}\n".utf8).write(to: dir.root.appending(path: "templates.json"))
    let newer = try AppRuntime(dir: dir, reconcileModels: false).templates
    _ = await newer.load().value
    #expect(newer.read == .newer && newer.all.count == 3)
    #expect(await !newer.change(.add(name: "Sales", instructions: "x")).value && newer.message == S.summaryErrorTemplatesNewerMac())
}

// spec: summary R20: the default is the template chosen, saved before it is taken, and the first built in once that template
// is deleted; one that is not there is refused
@MainActor @Test(.timeLimit(.minutes(1))) func theDefaultOfADeletedTemplateIsTheFirstBuiltIn() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), templates = runtime.templates
    _ = await templates.load().value
    #expect(templates.chosenDefault == "general")
    #expect(await templates.change(.add(name: "Sales", instructions: "Next steps.")).value)
    await templates.chooseDefault("custom-1")
    #expect(templates.chosenDefault == "custom-1" && runtime.appSettings.value.summaryTemplate == "custom-1")
    await templates.chooseDefault("custom-9")
    #expect(templates.message == S.summaryErrorTemplate() && runtime.appSettings.value.summaryTemplate == "custom-1")
    #expect(await templates.change(.delete(id: "custom-1")).value)
    #expect(templates.chosenDefault == "general" && runtime.appSettings.value.summaryTemplate == "custom-1")
}
