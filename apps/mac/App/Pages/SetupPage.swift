import AppKit
import SwiftUI

/// The guided setup page (design 7.11): the wordmark, then the automatic steps, which run on their own; the page
/// shows how far they are (setup R13).
struct SetupPage: View {
    let setup: SetupController
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Form {
            if let art = wordmark(dark: scheme == .dark) {
                Image(nsImage: art).resizable().scaledToFit().frame(maxWidth: 240).accessibilityLabel(S.appName())
            }
            Section(S.setupProgress(String(setup.done), String(setup.states.count))) {
                StepList(setup: setup)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(S.setupTitle())
    }
}

/// The horizontal wordmark for a dark or light background, bundled straight from `shared/brand/wordmarks/`.
@MainActor func wordmark(dark: Bool) -> NSImage? { NSImage(named: dark ? "delia-horizontal-dark" : "delia-horizontal-light") }
