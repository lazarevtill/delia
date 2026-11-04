import SwiftUI

/// Settings, with its Setup section (setup R14).
struct SettingsPage: View {
    let setup: SetupController

    var body: some View {
        Form {
            Section(S.pageSetup()) {
                StepList(setup: setup)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(S.pageSettings())
    }
}
