// Spec: docs/specs/mcp.md
// Settings › AI apps (R1): one switch, "Let AI apps read my calls", with what it does; then, on or off, that an app can
// send what it reads to its own provider, and one row per AI app, found ones first: its name, Connect (none for Claude,
// which is set up by Copy and its steps), Copy, and under it one line, or one card with one button. Every control names
// its app for VoiceOver. A Delia that runs from a disk image, or from where macOS moved it, shows one card instead.

import SwiftUI

struct AiAppsSection: View {
    let apps: AiApps
    /// Where the switch's save runs, so Quit waits for it; Connect, Choose… and Copy save theirs there too.
    let work: SettingsWork
    var body: some View {
        Section(S.mcpHeading()) {
            // Saved before it is taken; while settings take no change, it shows what the helper reads and is disabled.
            Toggle(S.mcpSwitch(), isOn: Binding(get: { apps.on }, set: { on in work.run { await apps.setSwitch(on) } }))
                .disabled(!apps.canChange)
            Text(S.mcpDetailMac()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if apps.notSaved { Text(S.mcpNotSaved()).fixedSize(horizontal: false, vertical: true) }
            Text(S.mcpProvider()).fixedSize(horizontal: false, vertical: true)
            if apps.mustMove {
                Text(S.mcpMoveFirst()).fixedSize(horizontal: false, vertical: true)
                Button(S.mcpShowInFinder()) { apps.revealApp() }
            } else {
                ForEach(apps.rows, id: \.id) { AiAppRow(apps: apps, client: $0, work: work) }
            }
        }
        .onAppear { apps.refresh() }
    }
}

private struct AiAppRow: View {
    let apps: AiApps
    let client: AiClient
    let work: SettingsWork
    var body: some View {
        let name = aiAppName(client.id), outcome = apps.outcomes[client.id], running = apps.running.contains(client.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).frame(maxWidth: .infinity, alignment: .leading)
                if running { ProgressView().controlSize(.small).accessibilityHidden(true) }
                // A Connect runs until the app answers or its time limit; Quit waits for its switch's save, never for the app.
                if client.kind != .copy {
                    Button(S.mcpConnect()) { Task { await apps.connect(client.id) } }
                        .disabled(running).accessibilityLabel(S.mcpConnectLabel(name))
                }
                Button(outcome == .copied ? S.mcpCopied() : S.mcpCopy()) { Task { await apps.copySetup(client.id) } }
                    .accessibilityLabel(S.mcpCopyLabel(name))
            }
            switch outcome {
            case .added?: line(S.mcpAdded(name))
            case .finishIn?: line(S.mcpFinishIn(name))
            case .failed?: line(S.mcpFailed(name))
            case .slow?: line(S.mcpSlow(name))
            case .notFound?:
                line(S.mcpNotFound(name))
                if client.kind == .command {
                    Button(S.mcpChoose()) { Task { await apps.chooseProgram(client.id) } }
                        .disabled(running).accessibilityLabel(S.mcpChooseLabel(name))
                }
            case .copied?:
                if client.kind == .copy {
                    // Claude's own steps, one sentence each.
                    ForEach(Array([S.mcpClaudeStep1(), S.mcpClaudeStep2(), S.mcpClaudeStep3(), S.mcpClaudeStep4()].enumerated()), id: \.offset) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(step.offset + 1).").monospacedDigit()
                            line(step.element)
                        }
                    }
                } else {
                    line(client.copiesAnEntry ? S.mcpPasteSettings(name) : S.mcpPasteTerminal())
                }
            case nil: EmptyView()
            }
        }
    }
    private func line(_ text: String) -> some View { Text(text).font(.callout).fixedSize(horizontal: false, vertical: true) }
}
