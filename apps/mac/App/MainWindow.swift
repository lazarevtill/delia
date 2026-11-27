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
                NavigationSplitView(columnVisibility: Binding(get: { runtime.ui.sidebarColumns }, set: { runtime.ui.sidebarColumns = $0 })) {
                    Sidebar(library: library, transcription: runtime.transcription, search: runtime.search, collections: runtime.collections, ui: runtime.ui)
                } detail: {
                    Group {
                        switch library.selection ?? .page(.home) {
                        case .page(.home): HomePage(runtime: runtime, library: library)
                        case .page(.notes): NotesPage(runtime: runtime, library: library, search: runtime.search, collections: runtime.collections,
                                                       recording: runtime.feed.summary?.noteID, importer: runtime.importer,
                                                       transcription: runtime.transcription)
                        case .note: NotePage(runtime: runtime, library: library)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scrollContentBackground(.hidden) // the pages' lists sit on the brand background too
                    .background(hexColor(mode.bg))
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar) // the page's own background, up to the top
                }
                // Files dropped on any page join the imports (import R1).
                .dropDestination(for: URL.self) { urls, _ in runtime.importer.add(urls); return !urls.isEmpty }
            } else {
                WelcomePage(runtime: runtime).background(hexColor(mode.bg)).ignoresSafeArea()
            }
        }
        .tint(hexColor(mode.accent))
        // ⌘N works on every page, so a New note that could not be saved says so whichever screen started it.
        .alert(S.appName(), isPresented: $library.newNoteFailed) {} message: { Text(S.noteNewFailed()) }
        // Move to Trash, from any list, page or the menu bar, asks once (note R17).
        .alert(library.trashAsked.map { S.noteTrashAsk($0.header.title) } ?? "",
               isPresented: Binding(get: { library.trashAsked != nil }, set: { if !$0 { library.trashAsked = nil } }),
               presenting: library.trashAsked) { row in
            Button(S.noteTrash(), role: .destructive) { Task { await library.trash(row.id) } }
            Button(S.noteCancel(), role: .cancel) {}
        } message: { _ in Text(S.noteTrashDetail()) }
        .alert(S.appName(), isPresented: $library.trashFailed) {} message: { Text(S.noteTrashFailed()) }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear {
            RunCheckReport.shared.write("closed")
        }
        // With the launch argument `-DeliaRunCheck <file>`, what the window shows goes to `<file>` (docs/platforms/mac.md,
        // The run check).
        .onChange(of: windowReport(welcomed: welcomed, selection: library.selection), initial: true) { RunCheckReport.shared.write($1) }
    }
}

/// Whether a window other than `closing` still keeps Delia in the Dock: any visible or minimized titled window that is
/// not a panel, which is the main window or Settings (the island and the menu-bar item are not).
@MainActor func windowKeepsDock(_ windows: [NSWindow], closing: NSWindow?) -> Bool {
    windows.contains { $0 !== closing && !($0 is NSPanel) && $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) }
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
