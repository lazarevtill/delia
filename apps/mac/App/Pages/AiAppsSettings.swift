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
                if apps.canChange {
                    Toggle(S.mcpSwitch(), isOn: Binding(get: { apps.on }, set: { on in work.run { await apps.setSwitch(on) } }))
                        .disabled(apps.switchingOff || (!apps.on && !apps.helperReady))
                        .settingsTarget(.aiApps, focus)
                } else {
                    Text(S.mcpSettingsRestart()).focusable().settingsTarget(.aiApps, focus)
                }
                if let label = apps.accessLabel { Text(label).font(.callout).fontWeight(.medium) }
                if apps.saveFailure == .toggle { Text(S.mcpNotSaved()) }
                Text(S.mcpAssistantsIntro())
                HStack(alignment: .firstTextBaseline) {
                    Text(S.mcpSeparateSummaryEngineMac()).foregroundStyle(.secondary)
                    Button(S.mcpSummarySettingsMac()) { ui.settingsRequest = .init(section: .summaries) }
                        .buttonStyle(.link).fixedSize().accessibilityIdentifier("assistant-summary-settings")
                }
                Text(S.mcpReadOnlyScope())
                Text(S.mcpProvider())
                Text(S.mcpRevokeDetail()).foregroundStyle(.secondary)
                if apps.canChange && !apps.on && !apps.mustMove && apps.helperReady {
                    Text(S.mcpSetupEnablesAccess()).fontWeight(.medium)
                }
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            if apps.mustMove {
                Text(S.mcpMoveFirst()).fixedSize(horizontal: false, vertical: true)
                Button(S.mcpShowInFinder()) { apps.revealApp() }
            } else if !apps.helperReady {
                Text(S.mcpHelperMissing()).fixedSize(horizontal: false, vertical: true)
            } else if apps.canChange {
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
    @State private var reveal: String?
    private var name: String { aiAppName(client.id) }
    private var outcome: AiAppOutcome? { apps.outcomes[client.id] }
    private var removed: Bool { apps.removedEntries.contains(client.id) }
    private var running: Bool { apps.running.contains(client.id) }
    private var plugin: Bool { client.pluginManifest != nil }
    private var setupHint: String? {
        if client.id == "antigravity" { return S.mcpAntigravityList() + " " + S.mcpAntigravityHint() }
        if client.id == "codex" { return S.mcpCodexHint() }
        if client.id == "copilot" { return S.mcpCopilotHint() + " " + S.mcpCopilotShell() }
        if client.id == "vscode" { return S.mcpVscodeHint() }
        if client.kind == .prompt { return S.mcpDraftHint() }
        if client.kind == .copy { return plugin ? S.mcpPluginHint() : S.mcpOtherHint() }
        return nil
    }
    private var actionHint: String {
        [apps.on ? nil : S.mcpSetupEnablesAccess(), setupHint].compactMap { $0 }.joined(separator: " ")
    }
    private var manualHint: String { client.id == "antigravity" ? S.mcpPasteAntigravity() : S.mcpManual() }
    private var paste: String {
        if client.settingsFile != nil { return S.mcpPasteFileMac() }
        if client.kind == .copy { return plugin ? S.mcpPastePlugin() : S.mcpPasteOther() }
        if client.kind == .prompt { return S.mcpPasteChat(name) }
        return client.copiesAnEntry ? S.mcpPasteSettings(name) : client.withConnectionCheck(S.mcpPasteTerminal())
    }
    @ViewBuilder private var pasteHelp: some View {
        line(paste)
        if let file = client.settingsFile {
            Text(verbatim: file).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("external.assistant-file")
            if client.id == "vscode" { line(S.mcpCopilotHome()) }
        }
    }
    private var message: String? {
        if running {
            if apps.copying.contains(client.id) { return S.mcpCopying(name) }
            return client.kind == .prompt ? S.mcpOpeningDraft(name) : S.mcpConnecting(name)
        }
        if apps.saveFailure == .setup(client.id) { return S.mcpNotSaved() }
        return result
    }
    // Access was saved before setup. Keep that fact visible even if the switch has scrolled out of view.
    private var showAccess: Bool {
        guard !running, apps.canChange, apps.on, apps.saveFailure != .setup(client.id) else { return false }
        if case .copyFailed = outcome { return true }
        return outcome?.offersRecovery == true
    }
    private var result: String? {
        switch outcome {
        case .added: return client.withConnectionCheck(S.mcpAdded(name))
        case .existing: return client.id == "copilot" ? S.mcpCopilotExisting() + " " + S.mcpCopilotMoved() : S.mcpCodexExisting()
        case .finishIn: return client.kind == .prompt ? S.mcpSendIn(name) : S.mcpFinishIn(name)
        case .failed: return client.id == "copilot" ? client.withConnectionCheck(S.mcpFailed(name)) : S.mcpFailed(name)
        case .removed: return S.mcpRemoved(name)
        case .slow: return S.mcpSlow(name)
        case .notFound: return S.mcpNotFound(name)
        case .copied: return S.mcpCopied()
        case .copiedEntry: return client.manual == nil ? manualHint : S.mcpCopied() + ". " + manualHint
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
            if let setupHint { line(setupHint) }
            if let message {
                line(message)
                if !running && outcome == .copied && apps.saveFailure != .setup(client.id) { pasteHelp }
            }
            if removed && (outcome != .removed || running) { line(S.mcpRemoved(name)) }
            if showAccess { line(S.mcpAccessOn()) }
            if !running {
                if apps.saveFailure == .setup(client.id), outcome?.offersRecovery == true, let result {
                    line(result)
                }
                if case let .copyFailed(text, entry) = outcome, apps.on {
                    Text(S.mcpSetupText(name)).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: text).font(.system(.caption, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if entry { line(manualHint) } else { pasteHelp }
                }
                if client.kind == .command && (outcome?.offersRecovery == true || removed) {
                    Button(S.mcpChoose()) { apps.chooseProgram(client.id) }
                        .accessibilityLabel(S.mcpChooseLabel(name))
                }
                if client.canReplace(outcome) && !removed {
                    if client.before != nil { line(S.mcpReplaceWarning()) }
                    Button(S.mcpReplace(), role: .destructive) { apps.connect(client.id, replace: true) }
                        .accessibilityLabel(S.mcpReplaceLabel(name))
                        .accessibilityHint(client.lookup == nil ? S.mcpReplaceWarning() : S.mcpCodexExisting())
                }
                if client.kind == .prompt && outcome != nil {
                    Button(S.mcpCopyEntry()) { apps.copySetup(client.id, entry: true) }
                        .accessibilityLabel(S.mcpCopyEntryLabel(name))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(apps.switchingOff)
        .onScrollVisibilityChange(threshold: 0.05) { shown in
            visible = shown
            if !shown { reveal = nil }
        }
        .onChange(of: message) { _, text in
            reveal = !running && visible ? text : nil
            guard let text else { return }
            // The controller announces a failed save even if its row has scrolled away.
            if running || apps.saveFailure != .setup(client.id) {
                var announcement = text
                if !running && outcome == .copied {
                    announcement += ". " + paste
                    if let file = client.settingsFile { announcement += " " + file }
                    if client.id == "vscode" { announcement += " " + S.mcpCopilotHome() }
                }
                apps.announce(showAccess ? announcement + " " + S.mcpAccessOn() : announcement)
            }
        }
        .task(id: reveal) {
            guard let text = reveal, let scroller else { return }
            do { try await Task.sleep(for: .milliseconds(windowSizes.settingsLayoutMs)) } catch { return }
            guard !Task.isCancelled, visible, message == text else { return }
            scroller.scrollTo(client.id)
            reveal = nil
        }
    }
    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
            if apps.found.contains(client.id) {
                Text(client.copiesAnEntry ? S.mcpDetected() : S.mcpCommandFound()).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var actions: some View {
        HStack {
            if running { ProgressView().controlSize(.small).accessibilityHidden(true) }
            ViewThatFits(in: .horizontal) {
                HStack { setupButtons }.fixedSize()
                VStack(alignment: .leading) { setupButtons }
            }
        }
        .disabled(running)
    }

    @ViewBuilder private var setupButtons: some View {
        if client.manual != nil {
            let hint = apps.on ? manualHint : S.mcpSetupEnablesAccess() + " " + manualHint
            Button(S.mcpCopyEntry()) { apps.copySetup(client.id, entry: true) }
                .accessibilityLabel(S.mcpCopyEntryLabel(name))
                .accessibilityHint(Text(hint))
                .help(hint)
        }
        if client.id == "vscode" { copyButton }
        if let connect = client.connectButton {
            // Only running the copied command can skip the existing-entry check.
            let hint = client.id == "codex" ? (apps.on ? "" : S.mcpSetupEnablesAccess()) : actionHint
            Button(connect.title) { apps.connect(client.id) }
                .accessibilityLabel(connect.label)
                .help(apps.on ? connect.label : S.mcpSetupEnablesAccess())
                .accessibilityHint(Text(hint), isEnabled: !hint.isEmpty)
        }
        if client.id != "vscode" { copyButton }
    }
    private var copyButton: some View {
        let copy = client.copyButton
        return Button(copy.title) { apps.copySetup(client.id) }
            .accessibilityLabel(copy.label)
            .help(actionHint.isEmpty ? copy.label : actionHint)
            .accessibilityHint(Text(actionHint), isEnabled: !actionHint.isEmpty)
    }
    private func line(_ text: String) -> some View { Text(text).font(.callout).fixedSize(horizontal: false, vertical: true) }
}
