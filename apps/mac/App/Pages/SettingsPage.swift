import ServiceManagement
import SwiftUI

/// Settings: launch at login (setup R19), the Record/Stop shortcut, the microphone and the call's sound (recording R41),
/// and the Setup section (setup R14).
struct SettingsPage: View {
    let runtime: AppRuntime
    /// What the last change of the shortcut, or its registration, ran into.
    @State private var problem: String?
    var body: some View {
        Form {
            LaunchAtLoginSection(login: runtime.login, work: runtime.settingsWork)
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
                                                            set: { on in runtime.settingsWork.run { await runtime.choose { $0.recordCallSound = on } } }))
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
            problem = runtime.installHotKey() ? nil : S.settingsShortcutInUse(runtime.recordShortcut.display)
        }
    }
    /// Registered first, saved while both registrations exist, then the old one is released (recording R28).
    private func change(_ shortcut: Shortcut) {
        runtime.settingsWork.run {
            switch await runtime.hotKeys.use(shortcut, persist: { try await runtime.appSettings.update { $0.recordShortcut = shortcut } }) {
            case nil: problem = nil
            case .persist?: problem = S.settingsShortcutNotSaved()
            case .taken?, .handler?: problem = S.settingsShortcutInUse(shortcut.display)
            }
        }
    }
}

/// The launch-at-login switch shows macOS's own status, read again each time it shows, with one quiet line naming it.
/// While macOS waits for the user's approval in Login Items, the switch is off and disabled, and a card opens Login Items.
struct LaunchAtLoginSection: View {
    let login: LaunchAtLogin
    /// Where the switch's change runs, so Quit waits for it.
    let work: SettingsWork
    var body: some View {
        Section {
            // The change is saved before it is taken, on the settings worker; the switch shows the status it leaves.
            Toggle(S.settingsLaunchAtLogin(), isOn: Binding(get: { login.isOn }, set: { on in work.run { await login.set(on) } }))
                .disabled(login.requiresApproval)
            Text(S.settingsLaunchAtLoginStatus(loginStatusText(login.status))).font(.caption).foregroundStyle(.secondary)
            if login.requiresApproval {
                Text(S.settingsLaunchAtLoginMacOff())
                Button(S.settingsLaunchAtLoginOpenLoginItems()) { login.openLoginItems() }
            }
            if login.registrationFailed { Text(S.settingsLaunchAtLoginFailed()).font(.caption) }
        }
        .onAppear { login.refresh() }
    }
}

/// What macOS has for Delia at login, in plain words; `.notFound` is not an ordinary Off.
func loginStatusText(_ status: SMAppService.Status) -> String {
    switch status {
    case .enabled: S.settingsLaunchAtLoginEnabled()
    case .requiresApproval: S.settingsLaunchAtLoginApproval()
    case .notFound: S.settingsLaunchAtLoginNotFound()
    default: S.settingsLaunchAtLoginOff()
    }
}
