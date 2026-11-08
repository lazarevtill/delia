import ServiceManagement
import SwiftUI

/// Settings: launch at login (setup R19) and the Setup section (setup R14).
struct SettingsPage: View {
    let runtime: AppRuntime
    var body: some View {
        Form {
            LaunchAtLoginSection(login: runtime.login)
            Section(S.pageSetup()) { StepList(setup: runtime.setup) }
        }
        .formStyle(.grouped)
        .navigationTitle(S.pageSettings())
    }
}

/// The launch-at-login switch shows macOS's own status, read again each time it shows, with one quiet line naming it.
/// While macOS waits for the user's approval in Login Items, the switch is off and disabled, and a card opens Login Items.
struct LaunchAtLoginSection: View {
    let login: LaunchAtLogin
    var body: some View {
        Section {
            Toggle(S.settingsLaunchAtLogin(), isOn: Binding(get: { login.isOn }, set: { login.set($0) }))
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
