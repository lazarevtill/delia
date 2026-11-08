import DeliaCore
import SwiftUI

/// The first launch's one screen (setup R13): the mascot, what Delia does, that nothing leaves the Mac, and Get started.
/// While macOS asks for each permission, one line says why; a denial is Home's card, never a blocked screen.
struct WelcomePage: View {
    let runtime: AppRuntime
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let mode = runtime.mascot.colours.mode(scheme)
        VStack(spacing: 0) {
            MascotView(art: runtime.mascot.art, colours: runtime.mascot.colours, presence: runtime.mascot.presence, state: .idle,
                       visible: runtime.ui.windowOnScreen, label: S.appName())
                .frame(width: 128, height: 128)
            Text(S.welcomeTitle()).font(.system(size: 26, weight: .semibold)).multilineTextAlignment(.center).padding(.top, 32)
            Text(S.welcomePrivate()).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 10)
            Group {
                switch runtime.ui.welcomeStep {
                case .intro:
                    Button(S.welcomeStart()) { Task { await runtime.startFromWelcome() } }
                        .buttonStyle(PillButtonStyle(fill: hexColor(mode.accent), ink: hexColor(scheme == .dark ? mode.bg : mode.surface)))
                        .keyboardShortcut(.defaultAction)
                case .microphone: Text(S.welcomeMicrophone())
                case .callSound: Text(S.welcomeCallSound())
                }
            }
            .font(.title3).multilineTextAlignment(.center)
            .frame(minHeight: 52).padding(.top, 40)
        }
        .frame(maxWidth: 560).padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(S.appName())
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}

/// Get started (setup R13, R16): macOS's own dialog for the microphone, then for the call's sound, each after one line
/// saying why, then the app. A second click while it asks starts nothing.
@MainActor func getStarted(_ ui: UIState, ask: (CaptureSource) async -> Void, finish: () -> Void) async {
    guard ui.welcomeStep == .intro else { return }
    ui.welcomeStep = .microphone
    await ask(.microphone)
    ui.welcomeStep = .callSound
    await ask(.system)
    finish()
}

extension AppRuntime {
    /// The welcome screen's Get started; the UI check's runtime asks macOS for nothing. The mark is Delia's own
    /// bookkeeping, so a save that fails only shows the welcome screen again next time.
    func startFromWelcome() async {
        await getStarted(ui, ask: { [permissions, synthetic] source in if !synthetic { await permissions.ask(source) } },
                         finish: { appSettings.keep { $0.welcomed = true } })
    }
}
