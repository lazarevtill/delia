// Spec: docs/specs/mcp.md
// One switch and its consequences before any setup actions. Rows distinguish a detected app from a
// completed setup. A command can replace an existing entry only on a separate click after a failed add.

import SwiftUI

struct AiAppsSection: View {
    let apps: AiApps
    let work: SettingsWork
    let ui: UIState
    var scroller: ScrollViewProxy?
    var focus: SettingsFocus?
    var body: some View {
        Section(S.mcpHeading()) {
            VStack(alignment: .leading, spacing: 5) {
                Toggle(S.mcpSwitch(), isOn: Binding(get: { apps.on }, set: { on in work.run { await apps.setSwitch(on) } }))
                    .disabled(!apps.canChange || apps.switchingOff || (!apps.on && !apps.helperReady))
                    .settingsTarget(.aiApps, focus)
                Text(apps.on ? S.mcpAccessOn() : S.mcpAccessOff()).font(.callout).fontWeight(.medium)
                if apps.notSaved { Text(S.mcpNotSaved()) }
                Text(S.mcpAssistantsIntro())
                HStack(alignment: .firstTextBaseline) {
                    Text(S.mcpSeparateSummaryEngineMac()).foregroundStyle(.secondary)
                    Button(S.mcpSummarySettingsMac()) { ui.settingsRequest = .init(section: .summaries) }
                        .buttonStyle(.link).fixedSize().accessibilityIdentifier("assistant-summary-settings")
                }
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
                ForEach(apps.rows, id: \.id) { client in
                    AiAppRow(apps: apps, client: client, scroller: scroller).id(client.id)
                }
            }
        }
        .onAppear { apps.refresh() }
    }
}

private struct AiAppRow: View {
    let apps: AiApps
    let client: AiClient
    let scroller: ScrollViewProxy?
    @State private var visible = false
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
            if client.kind == .copy { return S.mcpPasteOther() }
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
            if client.kind == .copy { line(S.mcpOtherHint()) }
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
        .onScrollVisibilityChange(threshold: 0.05) { visible = $0 }
        .onChange(of: message) { _, text in
            guard let text else { return }
            apps.announce(text)
            // Reveal the next step after the row grows, unless the user already scrolled away.
            guard !running, visible, let scroller else { return }
            Task {
                await Task.yield()
                if visible, message == text { scroller.scrollTo(client.id) }
            }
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
            if client.kind == .copy {
                Button(S.mcpCopyEntry()) { apps.copySetup(client.id) }
                    .accessibilityLabel(S.mcpCopyEntryLabel(name))
                    .accessibilityHint(apps.on ? S.mcpOtherHint() : S.mcpSetupEnablesAccess())
            } else {
                Button(S.mcpConnect()) { apps.connect(client.id) }
                    .accessibilityLabel(S.mcpConnectLabel(name))
                    .accessibilityHint(Text(S.mcpSetupEnablesAccess()), isEnabled: !apps.on)
                Button(outcome == .copied ? S.mcpCopied() : S.mcpCopy()) { apps.copySetup(client.id) }
                    .accessibilityLabel(S.mcpCopyLabel(name))
                    .accessibilityHint(Text(S.mcpSetupEnablesAccess()), isEnabled: !apps.on)
            }
        }
        .disabled(running)
    }
    private func line(_ text: String) -> some View { Text(text).font(.callout).fixedSize(horizontal: false, vertical: true) }
}
