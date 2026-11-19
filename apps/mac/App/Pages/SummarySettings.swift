// Spec: docs/specs/summary.md
// Settings' Summaries (R12, R13, R16): who writes summaries, Apple Intelligence on this Mac first, then the seven engines;
// for Apple's model, that nothing is sent and its state when it is not ready; for another, its address and AI, where its
// requests go, its key, which is never shown back, Save key, Remove key; and Check. The address, the AI's name, the
// endpoint, the engine's word and its message are external text (`external.`).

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
                ForEach(engines.list, id: \.id) { Text(engineName($0.id)).tag($0.id) }
            }
            .disabled(engines.busy)
            if chosen.onDevice {
                Text(S.summaryAppleStays()).fixedSize(horizontal: false, vertical: true)
                switch apple {
                case .ready: EmptyView()
                case .off:
                    Text(S.summaryAppleOff()).font(.caption).fixedSize(horizontal: false, vertical: true)
                    Button(S.summaryAppleOpenSettings()) {
                        if let url = URL(string: engines.appleSettingsURL) { NSWorkspace.shared.open(url) }
                    }
                case .downloading: Text(S.summaryAppleDownloading()).font(.caption).fixedSize(horizontal: false, vertical: true)
                case .unsupportedMac: Text(S.summaryAppleUnsupportedMac()).font(.caption)
                }
            } else {
                server(chosen)
            }
            Button(S.summaryCheck()) {
                let shown = fields(chosen)
                engines.check(chosen.id, base: shown.base, model: shown.model)
            }
            .disabled(engines.busy)
            if let answer = engines.answer {
                Text(S.summaryCheckOk(answer)).accessibilityIdentifier("external.check-answer")
            }
            if !engines.message.isEmpty { Text(engines.message).font(.caption).fixedSize(horizontal: false, vertical: true) }
            if let detail = engines.detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("external.check-detail")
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
        .onChange(of: chosen.id) { drafts.typed = nil }
    }

    /// A server engine: its address and AI, where its requests go, and its key.
    @ViewBuilder private func server(_ engine: EngineView) -> some View {
        // Where requests would go, and whether a key is saved, for the address and AI shown, typed or saved (R16).
        let engines = runtime.engines, shown = fields(engine), preview = engines.view(engine.id, base: shown.base, model: shown.model)
        Group {
            Text(S.summarySettingsDetailMac()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(S.summaryBaseUrl(), text: Binding(get: { fields(engine).base }, set: { drafts.typed = (engine.id, $0, fields(engine).model) }))
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("external.address")
            TextField(S.summaryModelMac(), text: Binding(get: { fields(engine).model }, set: { drafts.typed = (engine.id, fields(engine).base, $0) }))
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("external.model")
            if !preview.endpoint.isEmpty {
                Text(S.summaryEndpoint(preview.endpoint)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("external.endpoint")
            }
            Button(S.summarySave()) {
                let now = fields(engine) // as typed at the click
                runtime.settingsWork.run { if await engines.save(engine.id, base: now.base, model: now.model) { drafts.typed = nil } }
            }
            .disabled(shown.base == engine.base && shown.model == engine.model)
            // Never shows a saved key: the field is only what is typed now.
            SecureField(S.summaryKey(), text: Binding(get: { drafts.keys[engine.id] ?? "" }, set: { drafts.keys[engine.id] = $0 }))
                .textFieldStyle(.roundedBorder)
            Text(preview.keySaved ? S.summaryKeySaved() : S.summaryKeyNone()).font(.caption)
            HStack {
                Button(S.summaryKeySave()) {
                    let key = drafts.keys[engine.id] ?? "", now = fields(engine) // as typed at the click
                    runtime.settingsWork.run {
                        if await engines.saveKey(engine.id, key, base: now.base, model: now.model) { drafts.typed = nil; drafts.keys[engine.id] = nil }
                    }
                }
                .disabled(whiteSpaceTrimmed(drafts.keys[engine.id] ?? "").isEmpty)
                if preview.keySaved { Button(S.summaryKeyRemove()) { runtime.settingsWork.run { await engines.removeKey(engine.id) } } }
            }
        }
        .disabled(engines.busy)
    }
    /// The address and AI the page shows for `engine`: as typed for it, else as saved.
    private func fields(_ engine: EngineView) -> (base: String, model: String) {
        if let typed = drafts.typed, typed.id == engine.id { (typed.base, typed.model) } else { (engine.base, engine.model) }
    }
}
