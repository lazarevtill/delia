// Spec: docs/specs/mcp.md
// One switch and its consequences before any setup actions. Rows distinguish a detected app from a
// completed setup. A command can replace an existing entry only on a separate click after a failed add.

import SwiftUI

struct AiAppsSection: View {
    static let id = "ai-apps"
    let apps: AiApps
    let work: SettingsWork
    var body: some View {
        Section(S.mcpHeading()) {
            VStack(alignment: .leading, spacing: 5) {
                Toggle(S.mcpSwitch(), isOn: Binding(get: { apps.on }, set: { on in work.run { await apps.setSwitch(on) } }))
                    .disabled(!apps.canChange || apps.switchingOff || (!apps.on && !apps.helperReady))
                Text(apps.on ? S.mcpAccessOn() : S.mcpAccessOff()).font(.callout).fontWeight(.medium)
                if apps.notSaved { Text(S.mcpNotSaved()) }
                Text(S.mcpAssistantsIntro())
                Text(S.mcpSeparateSummaryEngine()).foregroundStyle(.secondary)
                Text(S.mcpReadOnlyScope())
                Text(S.mcpProvider())
                Text(S.mcpRevokeDetail()).foregroundStyle(.secondary)
                if !apps.on && !apps.mustMove && apps.helperReady {
                    Text(S.mcpSetupEnablesAccess()).fontWeight(.medium)
                }
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            if apps.mustMove {
                Text(S.mcpMoveFirst()).fixedSize(horizontal: false, vertical: true)
                Button(S.mcpShowInFinder()) { apps.revealApp() }
            } else if !apps.helperReady {
                Text(S.mcpHelperMissing()).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(apps.rows, id: \.id) { AiAppRow(apps: apps, client: $0) }
            }
        }
        .onAppear { apps.refresh() }
    }
}

private struct AiAppRow: View {
    let apps: AiApps
    let client: AiClient
    private var name: String { aiAppName(client.id) }
    private var outcome: AiAppOutcome? { apps.outcomes[client.id] }
    private var running: Bool { apps.running.contains(client.id) }
    private var message: String? {
        if running { return apps.copying.contains(client.id) ? S.mcpCopying(name) : S.mcpConnecting(name) }
        switch outcome {
        case .added: return S.mcpAdded(name)
        case .finishIn: return client.kind == .prompt ? S.mcpSendIn(name) : S.mcpFinishIn(name)
        case .failed: return S.mcpFailed(name)
        case .removed: return S.mcpRemoved(name)
        case .slow: return S.mcpSlow(name)
        case .notFound: return S.mcpNotFound(name)
        case .copied:
            if client.kind == .prompt { return S.mcpPasteChat(name) }
            return client.copiesAnEntry ? S.mcpPasteSettings(name) : S.mcpPasteTerminal()
        case .copiedEntry: return S.mcpManual()
        case .copyFailed: return S.mcpCopyFailed(name)
        case nil: return nil
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack { title; Spacer(); actions }
                VStack(alignment: .leading, spacing: 6) { title; actions }
            }
            if let message { line(message) }
            if !running {
                if client.kind == .command && (outcome == .notFound || outcome == .failed || outcome == .slow || outcome == .removed) {
                    Button(S.mcpChoose()) { apps.chooseProgram(client.id) }
                        .accessibilityLabel(S.mcpChooseLabel(name))
                }
                if outcome == .failed && client.before != nil {
                    line(S.mcpReplaceWarning())
                    Button(S.mcpReplace(), role: .destructive) { apps.connect(client.id, replace: true) }
                        .accessibilityLabel(S.mcpReplaceLabel(name))
                }
                if client.kind == .prompt && outcome != nil {
                    Button(S.mcpCopyEntry()) { apps.copySetup(client.id, entry: true) }
                        .accessibilityLabel(S.mcpCopyEntryLabel(name))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(apps.switchingOff)
        .onChange(of: message) { _, text in
            if let text { apps.announce(text) }
        }
    }
    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
            if apps.found.contains(client.id) { Text(S.mcpDetected()).font(.caption).foregroundStyle(.secondary) }
        }
    }
    private var actions: some View {
        HStack {
            if running { ProgressView().controlSize(.small).accessibilityHidden(true) }
            Button(S.mcpConnect()) { apps.connect(client.id) }
                .accessibilityLabel(S.mcpConnectLabel(name))
            Button(outcome == .copied ? S.mcpCopied() : S.mcpCopy()) { apps.copySetup(client.id) }
                .accessibilityLabel(S.mcpCopyLabel(name))
        }
        .disabled(running)
    }
    private func line(_ text: String) -> some View { Text(text).font(.callout).fixedSize(horizontal: false, vertical: true) }
}
