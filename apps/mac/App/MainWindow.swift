// The main window (Mac design 6, 12): the welcome screen until Get started, then a sidebar with Home and Notes, and the
// note as the document. While the window is open Delia is a regular app with a Dock icon; once it closes, Delia is only
// its menu-bar icon again.

import AppKit
import DeliaStore
import SwiftUI

struct MainWindow: View {
    let runtime: AppRuntime
    @Bindable var library: NotesLibrary
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let mode = runtime.mascot.colours.mode(scheme), welcomed = runtime.appSettings.value.welcomed
        Group {
            if welcomed {
                NavigationSplitView {
                    Sidebar(library: library)
                } detail: {
                    Group {
                        switch library.selection ?? .page(.home) {
                        case .page(.home): HomePage(runtime: runtime, library: library)
                        case .page(.notes): NotesPage(library: library)
                        case .note: NotePage(runtime: runtime, library: library)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scrollContentBackground(.hidden) // the pages' lists sit on the brand background too
                    .background(hexColor(mode.bg))
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar) // the page's own background, up to the top
                }
            } else {
                WelcomePage(runtime: runtime).background(hexColor(mode.bg)).ignoresSafeArea()
            }
        }
        .tint(hexColor(mode.accent))
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear {
            // Hiding activates the app in line before Delia, so leaving the Dock takes no focus away.
            NSApp.hide(nil)
            NSApp.setActivationPolicy(.accessory)
            RunCheckReport.shared.write("closed")
        }
        // With the launch argument `-DeliaRunCheck <file>`, what the window shows goes to `<file>` (docs/platforms/mac.md,
        // The run check).
        .onChange(of: windowReport(welcomed: welcomed, selection: library.selection), initial: true) { RunCheckReport.shared.write($1) }
    }
}

/// The main window as Delia makes it (Mac design 6): 1100 by 700 points, wide enough for the transcript inspector beside
/// a note; full-size content under a clear title bar, so every page starts right under the toolbar the split view owns.
@MainActor func makeMainWindow(_ content: NSView) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.title = S.appName(); window.titlebarAppearsTransparent = true; window.isReleasedWhenClosed = false
    window.contentView = content
    return window
}
