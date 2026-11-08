import SwiftUI

/// Settings: the Record/Stop shortcut, the microphone and the call's sound (recording R41), and the Setup section (setup R14).
struct SettingsPage: View {
    let runtime: AppRuntime
    /// What the last change of the shortcut, or its registration, ran into.
    @State private var problem: String?
    var body: some View {
        Form {
            Section(S.settingsShortcut()) {
                // The setting is observed, so a saved change shows at once.
                ShortcutRecorder(shortcut: runtime.recordShortcut) { change($0) }
                Text(S.settingsShortcutDetail()).font(.caption).foregroundStyle(.secondary)
                Text(S.settingsShortcutHint()).font(.caption).foregroundStyle(.secondary)
                if let problem { Text(problem).font(.caption) }
            }
            Section(S.settingsRecording()) {
                MicrophonePicker(runtime: runtime)
                Toggle(S.settingsCallSound(), isOn: Binding(get: { runtime.appSettings.value.recordCallSound },
                                                            set: { on in Task { await runtime.choose { $0.recordCallSound = on } } }))
                if [.choiceNotSaved, .microphoneWatchFailed, .lookupStalled].contains(runtime.recording.notice) {
                    RecordingNotice(recording: runtime.recording).font(.caption)
                }
            }
            Section(S.pageSetup()) { StepList(setup: runtime.setup) }
        }
        .formStyle(.grouped)
        .navigationTitle(S.pageSettings())
        .onAppear {
            // A shortcut that could not be registered is tried again each time Settings shows.
            guard runtime.hotKeys.current == nil else { return }
            runtime.installHotKey()
            problem = runtime.hotKeys.current == nil ? S.settingsShortcutTaken(runtime.recordShortcut.display) : nil
        }
    }
    /// Registered first, saved while both registrations exist, then the old one is released (recording R28).
    private func change(_ shortcut: Shortcut) {
        Task {
            switch await runtime.hotKeys.use(shortcut, persist: { try await runtime.appSettings.update { $0.recordShortcut = shortcut } }) {
            case nil: problem = nil
            case .persist?: problem = S.settingsErrorSave(S.settingsShortcut())
            case .taken?, .handler?: problem = S.settingsShortcutTaken(shortcut.display)
            }
        }
    }
}
