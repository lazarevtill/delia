import SwiftUI

/// Home: how far setup is until it is complete, then "Ready" until the next launch (Mac design 12), and the shared
/// capture controls.
struct HomePage: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    var body: some View {
        Form {
            SetupSummary(setup: runtime.setup, library: library)
            CaptureControls(runtime: runtime, library: library, visible: runtime.ui.windowOnScreen)
        }
        .formStyle(.grouped)
        .navigationTitle(S.pageHome())
    }
}

/// Setup's progress as a link to the Setup page while setup is not complete; "Ready" once it completes during this
/// launch; nothing when it was complete at launch (setup R13).
struct SetupSummary: View {
    let setup: SetupController
    let library: NotesLibrary
    var body: some View {
        if !setup.isComplete {
            Button(S.setupProgress(String(setup.done), String(setup.states.count))) { library.selection = .page(.setup) }.buttonStyle(.link)
        } else if !setup.completeAtLaunch {
            Text(S.setupReady())
        }
    }
}
