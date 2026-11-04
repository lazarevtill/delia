import SwiftUI

/// Home: how far setup is, until it is complete (docs/specs/setup.md, What the user sees).
struct HomePage: View {
    let setup: SetupController
    @Binding var page: Page?

    var body: some View {
        Form {
            if !setup.isComplete {
                Button(S.setupProgress(String(setup.done), String(setup.states.count))) { page = .setup }
                    .buttonStyle(.link)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(S.pageHome())
    }
}
