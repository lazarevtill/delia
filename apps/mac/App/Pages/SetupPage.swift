import SwiftUI

/// The guided setup page (design 7.11): automatic steps run on their own; the page shows how far they are (setup R13).
struct SetupPage: View {
    let setup: SetupController

    var body: some View {
        Form {
            Section(S.setupProgress(String(setup.done), String(setup.states.count))) {
                StepList(setup: setup)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(S.setupTitle())
    }
}
