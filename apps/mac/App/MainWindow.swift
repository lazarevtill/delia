// The main window (Mac design 6): a sidebar with Home, the notes grouped by day, Settings, and Setup while setup was
// not complete at launch; the note as the document. While the window is open Delia is a regular app with a Dock icon;
// once it closes, Delia is only its menu-bar icon again.

import AppKit
import DeliaStore
import SwiftUI

struct MainWindow: View {
    let runtime: AppRuntime
    @Bindable var library: NotesLibrary
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationSplitView {
            Sidebar(runtime: runtime, library: library)
        } detail: {
            Group {
                switch library.selection ?? .page(.home) {
                case .page(.home): HomePage(runtime: runtime, library: library)
                case .page(.settings): SettingsPage(runtime: runtime)
                case .page(.setup): SetupPage(setup: runtime.setup)
                case .note: NotePage(runtime: runtime, library: library)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollContentBackground(.hidden) // the pages' forms sit on the brand background too
            .background(hexColor(scheme == .dark ? runtime.mascot.colours.tokens.dark.bg : runtime.mascot.colours.tokens.light.bg))
        }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear {
            // Hiding activates the app in line before Delia, so leaving the Dock takes no focus away.
            NSApp.hide(nil)
            NSApp.setActivationPolicy(.accessory)
            report(nil)
        }
        .onChange(of: library.selection, initial: true) { report(library.selection ?? .page(.home)) }
    }

    /// With the launch argument `-DeliaRunCheck <file>`, the page the window shows (`home`, `settings`, `setup` or
    /// `note`), or `closed`, goes to `<file>` (docs/platforms/mac.md, The run check).
    private func report(_ selection: Selection?) {
        let name: String
        switch selection {
        case .page(let page)?: name = page.rawValue
        case .note?: name = "note"
        case nil: name = "closed"
        }
        RunCheckReport.shared.write(name)
    }
}
