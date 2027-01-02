// Spec: docs/specs/summary.md
// Settings' Summaries (R12, R13, R16, R25, R26): who writes summaries, On this Mac first where it is listed, Apple Intelligence, then Claude and ChatGPT,
// then the user's own AI servers; for Apple's model, that nothing is sent and its state when it is not ready; for another,
// what it gets and when, its address and AI under Advanced, closed for Claude and ChatGPT, its key, which is never shown
// back, with one Save, Get a key for Claude and ChatGPT, and Remove key; and Test, with what it sends, whether it works or
// why not, and the service's own message folded under it. The address, the AI's name, the endpoint and the service's
// message are external text (`external.`). Under "Written by", that whoever is chosen also writes each new call's summary by
// itself; for an engine elsewhere, what goes by itself and to whom, from the saved engine, never from what is typed; under
// Test, the switch, and while automatic runs are paused, why.

import AppKit
import DeliaCore
import Observation
import SwiftUI

/// What Settings' Summaries holds as typed and not saved, for as long as Settings shows.
@MainActor @Observable final class SummaryDrafts {
    /// The address and AI as typed, for the engine they were typed for; nil shows what is saved.
    var typed: (id: String, base: String, model: String)?
    /// A key typed and not saved, by the engine it was typed for: choosing another engine empties it (R16).
    var keys: [String: String] = [:]
}

struct SummariesSection: View {
    let runtime: AppRuntime
    let drafts: SummaryDrafts
    /// The state of the model on this Mac chosen, Apple's or On this Mac's, while Settings shows it.
    @State private var local: TextModelState = .ready
    /// Advanced as the user left it for the engine shown; nil is its start, open for a server the user runs and closed for
    /// Claude and ChatGPT. Never saved.
    @State private var advanced: Bool?
    @FocusState private var editingModel: Bool
    var focus: SettingsFocus?
    /// Test runs, from its click until its answer or why not.
    @State private var testing = false
    /// The service's own message, folded until opened, and folded again for the next one.
    @State private var saidOpen = false
    /// R12: "Written by"'s selection: the engine chosen, and a choice saved before it is taken, in turn with Settings' other
    /// changes, so Quit waits for it.
    var engineChoice: Binding<String> {
        let engines = runtime.engines, work = runtime.settingsWork
        return Binding(get: { engines.chosen.id }, set: { id in work.run { await engines.choose(id) } })
    }
    var body: some View {
        let engines = runtime.engines, chosen = engines.chosen
        Section(S.summarySettingsHeadingMac()) {
            Explained(S.summaryAutoChoiceMac()) {
                Picker(S.summaryEngineMac(), selection: engineChoice) {
                    ForEach(engines.list.filter { !$0.ownServer }, id: \.id) { Text(engineName($0.id)).tag($0.id) }
                    Divider()
                    Section(S.summaryEngineSectionOwnMac()) {
                        ForEach(engines.list.filter(\.ownServer), id: \.id) { Text(engineName($0.id)).tag($0.id) }
                    }
                }
                .disabled(engines.busy)
                .settingsTarget(.summaries, focus)
            }
            if chosen.id == SummaryEngines.delia {
                // R29, R30: On this Mac: that nothing is sent, then its file's line.
                Text(S.summaryOnThisMacMac()).fixedSize(horizontal: false, vertical: true)
                OnThisMacLine(runtime: runtime, settings: true)
            } else if chosen.onDevice {
                // While Apple's model cannot write, why, in Settings' own words, in place of what it does.
                switch local {
                case .ready: Text(S.summaryAppleStays()).fixedSize(horizontal: false, vertical: true)
                case .off:
                    Text(S.summaryAppleOffSettingsMac()).fixedSize(horizontal: false, vertical: true)
                    Button(S.summaryAppleOpenSettings()) {
                        if let url = URL(string: engines.appleSettingsURL) { runtime.noteSummary.openLink(url) }
                    }
                case .downloading: Text(S.summaryAppleDownloadingSettingsMac()).fixedSize(horizontal: false, vertical: true)
                case .unsupportedMac: Text(S.summaryAppleUnsupportedSettingsMac()).fixedSize(horizontal: false, vertical: true)
                case .call: EmptyView() // never Apple's own state
                }
            } else {
                server(chosen)
            }
            // R13: Test, with a model on this Mac only while it can write, as the sentence above is the answer otherwise.
            if !chosen.onDevice || local == .ready {
                let typed = chosen.onDevice ? "" : whiteSpaceTrimmed(drafts.keys[chosen.id] ?? "")
                let testName = chosen.id == SummaryEngines.delia ? S.summaryCheckNamedLocalMac() : S.summaryCheckNamedMac(engineName(chosen.id))
                HStack {
                    Button(typed.isEmpty ? S.summaryCheckMac() : S.summaryCheckWithKey()) {
                        let shown = fields(chosen)
                        let test = engines.check(chosen.id, base: shown.base, model: shown.model, key: typed) {
                            if whiteSpaceTrimmed(drafts.keys[chosen.id] ?? "") == typed { drafts.keys[chosen.id] = nil }
                        }
                        testing = true
                        Task { await test.value; testing = false }
                    }
                    .disabled(engines.busy || testing)
                    // Webhook has a Test of its own; On this Mac is a place, not who writes.
                    .accessibilityLabel(typed.isEmpty ? testName : S.summaryCheckWithKeyNamedMac(engineName(chosen.id)))
                    if testing {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text(S.summaryCheckingMac())
                    }
                }
                if !chosen.onDevice { Text(S.summaryCheckSends()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            if engines.answer != nil { // never the AI's own word
                Text(chosen.id == SummaryEngines.delia ? S.summaryCheckOkLocalMac() : S.summaryCheckOkMac(engineName(chosen.id)))
            }
            if !engines.message.isEmpty { Text(engines.message).fixedSize(horizontal: false, vertical: true) }
            if let detail = engines.detail {
                Unfold(title: S.summaryCheckDetailMac(), open: saidOpen) { saidOpen.toggle() }
                if saidOpen {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("external.check-detail")
                }
            }
            // With no valid saved address the label describes a preference for the first save.
            let switchTitle = chosen.onDevice || chosen.host != nil ? S.summaryAutoMac() : S.summaryAutoAfterSave()
            Toggle(switchTitle, isOn: Binding(get: { engines.switchOn(chosen) }, set: { on in
                runtime.settingsWork.run { _ = await engines.setAuto(chosen.id, on: on, shown: chosen) }
            }))
            .disabled(engines.saving)
            .accessibilityLabel(switchTitle)
            if engines.switchFailed {
                Text(S.captureChoiceNotSaved()).fixedSize(horizontal: false, vertical: true)
            }
            // R26: why automatic runs are paused, and that they go on once it is fixed.
            if let paused = runtime.auto.paused {
                Text(paused.problem.words(paused.writer.engine, onThisMac: paused.writer.onThisMac).text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(S.summaryAutoPausedMac()).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: chosen.id) {
            // The model's state, followed only while Settings shows Apple Intelligence or On this Mac.
            guard let model = engines.onDevice(chosen.id) else { return }
            local = model.state // never the last engine's state, so no Test shows for a moment
            for await state in model.states { local = state }
        }
        .task { await engines.load() }
        // R16: a key typed for one engine is never saved for another, whether a switch is taken or not; the address and AI
        // typed stay until a switch is saved, so a refused one keeps them to correct.
        .onChange(of: engines.switches) { drafts.keys = [:] }
        .onChange(of: chosen.id) { drafts.typed = nil; advanced = nil }
        // Advanced opens by itself when what went wrong is its address or AI.
        .onChange(of: engines.problem) { if engines.problem?.aboutAddress == true { advanced = true } }
        .onChange(of: engines.detail) { saidOpen = false }
    }

    /// R12 R16: the picker's value is the same draft the text field edits. A pick never saves or sends.
    func modelChoice(_ engine: EngineView) -> Binding<String> {
        Binding(get: { whiteSpaceTrimmed(fields(engine).model) },
                set: { drafts.typed = (engine.id, fields(engine).base, $0) })
    }

    @ViewBuilder private func modelMenu(_ engine: EngineView, preview: EngineView, open: Bool) -> some View {
        let choices = runtime.engines.modelChoices(for: preview)
        if !choices.isEmpty {
            let claude = engine.id == "anthropic"
            let title = claude ? S.summaryClaudeOptions() : S.summaryOpenaiOptions()
            let cost = claude ? S.summaryClaudeCost() : S.summaryOpenaiCost()
            let selection = modelChoice(engine), name = selection.wrappedValue
            Picker(title, selection: selection) {
                if !choices.contains(name) {
                    Text(name.isEmpty ? S.summaryChooseModel() : S.summaryCustomName()).tag(name)
                }
                ForEach(choices, id: \.self) { model in Text(model).tag(model) }
            }
            .accessibilityHint(cost)
            if !open && !name.isEmpty && !choices.contains(name) {
                Text(name).lineLimit(2).truncationMode(.middle).help(name).textSelection(.enabled)
            }
            Text(cost).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !name.isEmpty && name != engine.model {
                Text(S.summaryModelUnsaved()).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A server engine: what it gets and when, its address and AI under Advanced with where its requests go, and its key with
    /// one Save, which saves the address and AI too.
    @ViewBuilder private func server(_ engine: EngineView) -> some View {
        // Where requests would go, and whether a key is saved, for the address and AI shown, typed or saved (R16).
        let engines = runtime.engines, shown = fields(engine), preview = engines.view(engine.id, base: shown.base, model: shown.model)
        let typed = whiteSpaceTrimmed(drafts.keys[engine.id] ?? "")
        Group {
            // R25: what goes by itself, and to whom, or only on a click, both from the saved engine, never from what is typed.
            if engine.host == nil {
                Text(S.summaryAutoUnsavedNoneMac()).fixedSize(horizontal: false, vertical: true)
            } else if engines.auto(engine) {
                Text(engine.onThisMac ? S.summaryAutoSendsThisMacMac() : S.summaryAutoSendsMac(engines.autoTarget(engine.id)))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(engine.onThisMac ? S.summarySettingsDetailThisMacMac() : S.summarySettingsDetailNamedMac(engineTarget(engine)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Open for a server the user runs, and around an address or AI its latest Test or run went wrong on.
            let open = advanced ?? (engine.ownServer || engine.base.isEmpty || engine.model.isEmpty || engines.addressFailed.contains(engine.id))
            Unfold(title: S.summaryAdvancedMac(), open: open) { advanced = !open }
            if open {
                TextField(S.summaryBaseUrlMac(), text: Binding(get: { fields(engine).base }, set: { drafts.typed = (engine.id, $0, fields(engine).model) }))
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("external.address")
                TextField(S.summaryModelMac(), text: Binding(get: { fields(engine).model }, set: { drafts.typed = (engine.id, fields(engine).base, $0) }))
                    .textFieldStyle(.roundedBorder).focused($editingModel).accessibilityIdentifier("external.model")
                if whiteSpaceTrimmed(shown.model).isEmpty, let model = engines.suggestedModel(for: preview) {
                    Button(S.summaryUseModel(model)) {
                        drafts.typed = (engine.id, shown.base, model)
                        editingModel = true
                    }
                }
                if !preview.endpoint.isEmpty {
                    Text(S.summaryEndpoint(preview.endpoint)).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("external.endpoint")
                }
            }
            // Keep changing hints below their fields, so typing an address or model never moves the editor.
            if let unsaved = unsaved(engine, typed: shown.base) { Text(unsaved).fixedSize(horizontal: false, vertical: true) }
            modelMenu(engine, preview: preview, open: open)
            // The key's own row, the field across it, so its prompt is whole in every language.
            VStack(alignment: .leading, spacing: 6) {
                Text(S.summaryKey()).accessibilityHidden(true) // the field below is labelled the same
                HStack {
                    // Never shows a saved key: the field is only what is typed now.
                    SecureField(S.summaryKey(), text: Binding(get: { drafts.keys[engine.id] ?? "" }, set: { drafts.keys[engine.id] = $0 }),
                                prompt: Text(preview.keySaved ? S.summaryKeyPromptSavedMac() : S.summaryKeyPromptMac()))
                        .textFieldStyle(.roundedBorder).labelsHidden()
                    // The key typed, when there is one, and the address and AI shown, as typed at the click; white space alone is
                    // no key, so it never removes one.
                    Button(S.summarySave()) {
                        let key = drafts.keys[engine.id] ?? "", now = fields(engine)
                        runtime.settingsWork.run {
                            if whiteSpaceTrimmed(key).isEmpty {
                                if await engines.save(engine.id, base: now.base, model: now.model) { drafts.typed = nil }
                            } else if await engines.saveKey(engine.id, key, base: now.base, model: now.model) {
                                drafts.typed = nil; drafts.keys[engine.id] = nil
                            }
                        }
                    }
                    .disabled(typed.isEmpty && shown.base == engine.base && shown.model == engine.model)
                }
            }
            if let page = engines.keyPage(for: preview) {
                HStack(alignment: .firstTextBaseline) {
                    Text(S.summaryKeyHintMac(engineName(engine.id))).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    Button(S.summaryKeyGet()) { runtime.noteSummary.openLink(page) } // the service's own page, on this click only
                }
                Text(S.summaryKeyCost()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if preview.keySaved {
                HStack {
                    Text(S.summaryKeySavedMac()).frame(maxWidth: .infinity, alignment: .leading)
                    Button(S.summaryKeyRemove()) { runtime.settingsWork.run { await engines.removeKey(engine.id) } }
                }
            }
        }
        .disabled(engines.busy)
    }
    /// R25: while an address of another host is typed and not saved, where calls still go: the saved host, the server on this
    /// Mac, or nowhere by itself when no usable address is saved.
    private func unsaved(_ engine: EngineView, typed base: String) -> String? {
        let sameHost = switch (engineHost(base), engine.host) {
        case (nil, nil): true
        case (let typed?, let saved?): typed.unicodeScalars.elementsEqual(saved.unicodeScalars)
        default: false
        }
        guard whiteSpaceTrimmed(base) != engine.base, !sameHost else { return nil }
        guard let host = engine.host else { return nil }
        return engine.onThisMac ? S.summaryAutoUnsavedThisMacMac() : S.summaryAutoUnsavedMac(host)
    }
    /// The address and AI the page shows for `engine`: as typed for it, else as saved.
    private func fields(_ engine: EngineView) -> (base: String, model: String) {
        if let typed = drafts.typed, typed.id == engine.id { (typed.base, typed.model) } else { (engine.base, engine.model) }
    }
}

/// R30: On this Mac's line: its sentence, with a progress bar while its file downloads, and Remove, Download or Download
/// anyway, whichever applies, in Settings; a note and Ask show the sentence and Download or Download anyway, or the button
/// alone (`sentence` false).
struct OnThisMacLine: View {
    let runtime: AppRuntime
    var settings = false, sentence = true
    var body: some View {
        let local = runtime.onThisMac, line = local.line
        VStack(alignment: .leading, spacing: 6) {
            if sentence { Text(onThisMacSentence(local)).fixedSize(horizontal: false, vertical: true) }
            if settings, case .running(let done, let total) = line {
                ProgressView(value: Double(done), total: Double(max(total, 1))).accessibilityLabel(onThisMacSentence(local))
            }
            switch line {
            // Also before the file is whole, as its download started unasked and its part can take gigabytes.
            case .ready, .running, .call: if settings { remove }
            case .metered:
                HStack {
                    Button(S.summaryLocalAnyway(anywaySize(local.size))) { local.download(anyway: true) }
                    if settings { remove }
                }
            case .interrupted:
                HStack {
                    Button(S.summaryLocalDownload()) { local.download() }
                    if settings { remove }
                }
            case .idle, .space, .failed, .unsaved: Button(S.summaryLocalDownload()) { local.download() }
            case .waiting: EmptyView()
            }
        }
    }
    private var remove: some View { Button(S.summaryLocalRemove()) { runtime.settingsWork.run { await runtime.onThisMac.remove() } } }
}
