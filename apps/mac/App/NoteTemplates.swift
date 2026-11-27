// Spec: docs/specs/summary.md
// The summary templates on the Mac (R19, R20): the three built in, then the user's own, read once at launch and then taken
// from each change as saved; Settings' changes are saved in turn, one after the other, before they show, and a refusal shows
// what is saved and says why. The default template is a setting, saved before it is taken. Quit waits for the changes
// queued (`SettingsWork`). Nothing runs while no change is asked for.

import DeliaCore
import DeliaStore
import Foundation
import Observation

@MainActor @Observable final class NoteTemplates {
    /// The newest read: the user's templates, or a file a newer Delia wrote; nil until the launch's read ends, or when it
    /// failed.
    private(set) var read: TemplatesRead?
    /// The launch's read failed: none of the user's is shown or changed, and Settings says so.
    private(set) var unreadable = false
    /// What the last change ran into; cleared by the next change saved.
    private(set) var message: String?
    let limits: TemplateLimits
    private let store: TemplatesStore
    private let prompt: SummaryPrompt
    private let settings: AppSettings
    private let work: SettingsWork
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Told once a template or the default was saved changed (summary R26: the pause ends).
    @ObservationIgnored var changed: (() -> Void)?

    init(store: TemplatesStore, limits: TemplateLimits, prompt: SummaryPrompt, settings: AppSettings, work: SettingsWork) {
        self.store = store; self.limits = limits; self.prompt = prompt; self.settings = settings; self.work = work
    }

    /// R19: the user's templates as saved, read once at launch, in turn with the changes; a read is nothing Quit waits for.
    @discardableResult func load() -> Task<Bool, Never> {
        queue(quitWaits: false) { [store] in
            do { self.read = try await store.read(); self.unreadable = false }
            catch { appLog.error("templates-read-failed"); self.unreadable = true }
            return true
        }
    }
    /// R19: one change, queued after every change before it, saved, then shown. True when it was saved.
    @discardableResult func change(_ change: TemplateChange) -> Task<Bool, Never> {
        queue { [store] in
            do {
                self.read = .templates(try await store.change(change)); self.unreadable = false; self.message = nil
                self.changed?()
                return true
            }
            catch { self.failed(error); return false }
        }
    }

    /// The user's own, in their order; none while they cannot be read or a newer Delia wrote them.
    var mine: [UserTemplate] { if case .templates(let t)? = read { t.templates } else { [] } }
    /// R16: the built-in templates in the config's order, then the user's own in theirs, with the names Settings shows.
    var all: [(id: String, name: String)] { prompt.templates.map { ($0.id, builtInName($0.id)) } + mine.map { ($0.id, $0.name) } }
    /// R2: the instructions of template `id`; nil when it is not there.
    func instructions(_ id: String) -> String? {
        prompt.templates.first { $0.id == id }?.instructions ?? mine.first { $0.id == id }?.instructions
    }
    /// R20: the default: the setting while its template is there, else the first built in.
    var chosenDefault: String { start(saved: nil, collection: nil) }
    /// R16, R20, collections R4: where a note's picker starts: its saved summary's template, else its collection's, else the
    /// default, each while it is there, else the first built in.
    func start(saved: String?, collection: String?) -> String {
        startTemplate(builtIn: prompt.templates.map(\.id), custom: mine.map(\.id), saved: saved, collection: collection, default: settings.value.summaryTemplate)
    }
    /// R20: the default template, saved before it is taken; a template that is not there is refused.
    func chooseDefault(_ id: String) async {
        guard instructions(id) != nil else { message = S.summaryErrorTemplate(); return }
        let before = settings.value.summaryTemplate
        do { try await settings.update { $0.summaryTemplate = id }; message = nil; if before != id { changed?() } }
        catch { appLog.error("settings-save-failed"); message = S.captureChoiceNotSaved() }
    }

    /// A change that failed, said in plain words; a file that cannot be read or set aside drops the templates shown, as the
    /// launch's read does, and one a newer Delia wrote shows as such.
    private func failed(_ error: any Error) {
        appLog.error("templates-change-failed")
        message = text(error)
        switch error as? TemplateError {
        case .unreadable?: read = nil; unreadable = true
        case .newer?: read = .newer
        default: break
        }
    }
    @discardableResult private func queue(quitWaits: Bool = true, _ work: @escaping @MainActor () async -> Bool) -> Task<Bool, Never> {
        let previous = saving
        let task = Task { await previous?.value; return await work() }
        saving = Task { _ = await task.value }
        if quitWaits { self.work.run { _ = await task.value } }
        return task
    }
    /// A refused or failed change in one plain sentence.
    private func text(_ error: any Error) -> String {
        switch error as? TemplateError {
        case .name?: S.summaryTemplateErrorName()
        case .nameLong?: S.summaryTemplateErrorNameLong(String(limits.maxNameChars))
        case .nameTaken?: S.summaryTemplateErrorNameTaken()
        case .instructions?: S.summaryTemplateErrorInstructions()
        case .instructionsLong?: S.summaryTemplateErrorInstructionsLong(String(limits.maxInstructionsChars))
        case .full?: S.summaryTemplateErrorFull(String(limits.maxTemplates))
        case .missing?: S.summaryErrorTemplate()
        case .noId?: S.summaryTemplatesNoIdMac()
        case .newer?: S.summaryErrorTemplatesNewerMac()
        case .unreadable?: S.summaryTemplatesUnreadableMac()
        case nil: S.noteChangeFailed()
        }
    }
}

/// A built-in template's name.
func builtInName(_ id: String) -> String {
    switch id {
    case "general": S.summaryTemplateGeneral()
    case "one-on-one": S.summaryTemplateOneOnOneMac()
    case "standup": S.summaryTemplateStandup()
    default: id
    }
}
