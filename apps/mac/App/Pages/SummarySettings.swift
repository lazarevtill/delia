// Spec: docs/specs/summary.md
// Settings' Summaries (R12, R13, R16, R25, R26): who writes summaries, Apple Intelligence on this Mac first, then Claude and ChatGPT,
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
    /// Apple's model's state while Settings shows.
    @State private var apple: TextModelState = .ready
    /// Advanced as the user left it for the engine shown; nil is its start, open for a server the user runs and closed for
    /// Claude and ChatGPT. Never saved.
    @State private var advanced: Bool?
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
            Picker(S.summaryEngineMac(), selection: engineChoice) {
                ForEach(engines.list.filter { !$0.ownServer }, id: \.id) { Text(engineName($0.id)).tag($0.id) }
                Divider()
                Section(S.summaryEngineSectionOwnMac()) {
                    ForEach(engines.list.filter(\.ownServer), id: \.id) { Text(engineName($0.id)).tag($0.id) }
                }
            }
            .disabled(engines.busy)
            Text(S.summaryAutoChoiceMac()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if chosen.onDevice {
                // While Apple's model cannot write, why, in Settings' own words, in place of what it does.
                switch apple {
                case .ready: Text(S.summaryAppleStays()).fixedSize(horizontal: false, vertical: true)
                case .off:
                    Text(S.summaryAppleOffSettingsMac()).fixedSize(horizontal: false, vertical: true)
                    Button(S.summaryAppleOpenSettings()) {
                        if let url = URL(string: engines.appleSettingsURL) { runtime.noteSummary.openLink(url) }
                    }
                case .downloading: Text(S.summaryAppleDownloadingSettingsMac()).fixedSize(horizontal: false, vertical: true)
                case .unsupportedMac: Text(S.summaryAppleUnsupportedSettingsMac()).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                server(chosen)
            }
            // R13: Test, with Apple's model only while it can write, as the sentence above is the answer otherwise.
            if !chosen.onDevice || apple == .ready {
                HStack {
                    Button(S.summaryCheckMac()) {
                        let shown = fields(chosen), test = engines.check(chosen.id, base: shown.base, model: shown.model)
                        testing = true
                        Task { await test.value; testing = false }
                    }
                    .disabled(engines.busy)
                    .accessibilityLabel(S.summaryCheckNamedMac(engineName(chosen.id))) // Webhook has a Test of its own
                    if testing {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text(S.summaryCheckingMac())
                    }
                }
                if !chosen.onDevice { Text(S.summaryCheckSendsMac()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            if engines.answer != nil { Text(S.summaryCheckOkMac(engineName(chosen.id))) } // never the AI's own word
            if !engines.message.isEmpty { Text(engines.message).fixedSize(horizontal: false, vertical: true) }
            if let detail = engines.detail {
                Unfold(title: S.summaryCheckDetailMac(), open: saidOpen) { saidOpen.toggle() }
                if saidOpen {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("external.check-detail")
                }
            }
            // R25: the saved engine's switch, under Test and its answer, saved alone; off and disabled for a server with no usable saved address.
            Toggle(S.summaryAutoMac(), isOn: Binding(get: { engines.auto(engines.chosen) }, set: { on in
                let id = engines.chosen.id
                runtime.settingsWork.run { _ = await engines.setAuto(id, on: on) }
            }))
            .disabled(engines.busy || !(chosen.onDevice || chosen.host != nil))
            .accessibilityLabel(S.summaryAutoMac())
            // R26: why automatic runs are paused, and that they go on once it is fixed.
            if let paused = runtime.auto.paused {
                Text(paused.problem.words(engineName(paused.writer.engine), onThisMac: paused.writer.onThisMac).text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(S.summaryAutoPausedMac()).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: chosen.onDevice) {
            // Apple's model's state, followed only while Settings shows Apple Intelligence.
            guard chosen.onDevice else { return }
            for await state in engines.model.states { apple = state }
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

    /// A server engine: what it gets and when, its address and AI under Advanced with where its requests go, and its key with
    /// one Save, which saves the address and AI too.
    @ViewBuilder private func server(_ engine: EngineView) -> some View {
        // Where requests would go, and whether a key is saved, for the address and AI shown, typed or saved (R16).
        let engines = runtime.engines, shown = fields(engine), preview = engines.view(engine.id, base: shown.base, model: shown.model)
        let typed = whiteSpaceTrimmed(drafts.keys[engine.id] ?? "")
        Group {
            // R25: what goes by itself, and to whom, or only on a click, both from the saved engine, never from what is typed.
            if engines.auto(engine) {
                Text(engine.onThisMac ? S.summaryAutoSendsThisMacMac() : S.summaryAutoSendsMac(engines.autoTarget(engine.id)))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(engine.onThisMac ? S.summarySettingsDetailThisMacMac() : S.summarySettingsDetailNamedMac(engineTarget(engine)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let unsaved = unsaved(engine, typed: shown.base) { Text(unsaved).fixedSize(horizontal: false, vertical: true) }
            // Open for a server the user runs, and around an address or AI its latest Test or run went wrong on.
            let open = advanced ?? (engine.ownServer || engines.addressFailed.contains(engine.id))
            Unfold(title: S.summaryAdvancedMac(), open: open) { advanced = !open }
            if open {
                TextField(S.summaryBaseUrlMac(), text: Binding(get: { fields(engine).base }, set: { drafts.typed = (engine.id, $0, fields(engine).model) }))
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("external.address")
                TextField(S.summaryModelMac(), text: Binding(get: { fields(engine).model }, set: { drafts.typed = (engine.id, fields(engine).base, $0) }))
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("external.model")
                if !preview.endpoint.isEmpty {
                    Text(S.summaryEndpoint(preview.endpoint)).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("external.endpoint")
                }
            }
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
            if engine.needsKey {
                HStack(alignment: .firstTextBaseline) {
                    Text(S.summaryKeyHintMac(engineName(engine.id))).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    if let page = engines.keyPages[engine.id].flatMap(URL.init(string:)) {
                        Button(S.summaryKeyGetMac()) { runtime.noteSummary.openLink(page) } // the service's own page, on this click only
                    }
                }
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
        guard let host = engine.host else { return S.summaryAutoUnsavedNoneMac() }
        return engine.onThisMac ? S.summaryAutoUnsavedThisMacMac() : S.summaryAutoUnsavedMac(host)
    }
    /// The address and AI the page shows for `engine`: as typed for it, else as saved.
    private func fields(_ engine: EngineView) -> (base: String, model: String) {
        if let typed = drafts.typed, typed.id == engine.id { (typed.base, typed.model) } else { (engine.base, engine.model) }
    }
}
