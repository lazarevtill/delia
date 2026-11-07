import SwiftUI

/// Settings, with its Setup section (setup R14).
struct SettingsPage: View {
    let runtime: AppRuntime
    var body: some View {
        Form { Section(S.pageSetup()) { StepList(setup: runtime.setup) } }
            .formStyle(.grouped)
            .navigationTitle(S.pageSettings())
    }
}
