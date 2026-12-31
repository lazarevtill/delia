// The main window (Mac design 6, 12): the welcome screen until Get started, then a sidebar with Home, Meetings and Notes, and the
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
                    Sidebar(library: library, transcription: runtime.transcription, search: runtime.search, collections: runtime.collections, ui: runtime.ui,
                            updates: runtime.updates)
                        .navigationSplitViewColumnWidth(min: sidebarWidth.min, ideal: sidebarWidth.ideal, max: sidebarWidth.max)
                } detail: {
                    Group {
                        switch library.selection ?? .page(.home) {
                        case .page(.home): HomePage(runtime: runtime, library: library)
                        case .page(.notes): NotesPage(runtime: runtime, library: library, search: runtime.search, collections: runtime.collections,
                                                       recording: runtime.feed.summary?.noteID, importer: runtime.importer,
                                                       transcription: runtime.transcription)
                        case .page(.meetings): MeetingsPage(runtime: runtime, library: library)
                        case .note: NotePage(runtime: runtime, library: library)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationSplitViewColumnWidth(min: pageSmallestWidth, ideal: pageSmallestWidth) // whole whatever the sidebar's width
                    .scrollContentBackground(.hidden) // the pages' lists sit on the brand background too
                    .background(hexColor(mode.bg)).backgroundStyle(hexColor(mode.bg)) // and what a bar over them is drawn on (`.background`)
                    .safeAreaInset(edge: .bottom, spacing: 0) { TrashNotice(library: library, ui: runtime.ui) }
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar) // the page's own background, up to the top
                }
                // Files dropped on any page join the imports (import R1).
                .dropDestination(for: URL.self) { urls, _ in runtime.importer.add(urls); return !urls.isEmpty }
            } else {
                WelcomePage(runtime: runtime).background(hexColor(mode.bg)).ignoresSafeArea()
            }
        }
        // The window's smallest content size: the hosting view writes it from this at each layout, adding the bars' height.
        .frame(minWidth: mainWindowSmallest.width, minHeight: mainWindowSmallest.height)
        .tint(hexColor(mode.accent))
        // ⌘N works on every page, so a New note that could not be saved says so whichever screen started it.
        .alert(S.appName(), isPresented: $library.newNoteFailed) {} message: { Text(S.noteNewFailed()) }
        .alert(S.appName(), isPresented: Binding(get: { library.trashProblem != nil }, set: { if !$0 { library.trashProblem = nil } })) {} message: {
            Text(library.trashProblem ?? "")
        }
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

/// Note R17: the notice at the window's foot while notes wait to go to the Trash, saying how many, with Undo, which ⌘Z is too
/// while no text has the cursor. The pointer over it holds it; it takes no focus, and VoiceOver hears each delete once.
struct TrashNotice: View {
    let library: NotesLibrary
    let ui: UIState
    var body: some View {
        let count = library.pending.notes.count
        if count > 0 {
            let text = trashNoticeText(count)
            HStack(spacing: 14) {
                Text(text)
                Button(S.notesNoticeUndo()) { undoTrash(library, ui: ui) }
            }
            .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(.separator))
            .onHover { library.holdNotice($0) }
            .onDisappear { library.holdNotice(false) }
            .onChange(of: count, initial: true) { ui.announce(text) }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 14)
        }
    }
}
/// The notice's words for `count` notes (note R17).
func trashNoticeText(_ count: Int) -> String { count == 1 ? S.notesNoticeTrashedMac() : S.notesNoticeTrashedManyMac(String(count)) }
/// Note R17: Undo, the notice's or Edit ▸ Undo Move to Trash's (⌘Z): the notes back in the list, and VoiceOver hears how many
/// once, as it hears the notice.
@MainActor func undoTrash(_ library: NotesLibrary, ui: UIState) {
    let back = library.undoTrash()
    if back > 0 { ui.announce(back == 1 ? S.notesNoticeRestoredMac() : S.notesNoticeRestoredManyMac(String(back))) }
}

/// Whether a window other than `closing` still keeps Delia in the Dock: any visible or minimized titled window that is
/// not a panel, which is the main window or Settings (the island and the menu-bar item are not).
@MainActor func windowKeepsDock(_ windows: [NSWindow], closing: NSWindow?) -> Bool {
    windows.contains { $0 !== closing && !($0 is NSPanel) && $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) }
}

/// `shared/config/window-mac.json`, the Mac's alone: the main window's first size, the sidebar's narrowest, first and widest width
/// (the narrowest in which every label of it is whole in Russian and Spanish), the page's narrowest width and height under the
/// bars, and the Meetings column's widest (docs/platforms/mac.md, The main window). An invalid file is a configuration fault.
struct WindowMacConfig: Decodable, Equatable {
    var firstPageWidth: CGFloat, firstHeight: CGFloat, sidebarMin: CGFloat, sidebarIdeal: CGFloat, sidebarMax: CGFloat
    var pageMinWidth: CGFloat, pageMinHeight: CGFloat, meetingsMaxWidth: CGFloat
    /// A short quiet period after the Settings form changes size before revealing a section.
    var settingsLayoutMs: Int, settingsRevealAttempts: Int
    func validate() throws {
        guard firstPageWidth > 0, firstHeight > 0, sidebarMin > 0, sidebarMin <= sidebarIdeal, sidebarIdeal <= sidebarMax, pageMinWidth > 0,
              pageMinHeight > 0, meetingsMaxWidth > 0, settingsLayoutMs > 0, settingsRevealAttempts > 0 else { throw CocoaError(.fileReadCorruptFile) }
    }
    /// The smallest size of the main window's content under its title bar and toolbar: the sidebar's narrowest beside the page's.
    var smallest: NSSize { NSSize(width: sidebarMin + pageMinWidth, height: pageMinHeight) }
}
/// The bundled file, checked at launch (`AppRuntime.make`) before any window is made; a test host without the app's bundle gives its own (`windowSizesGiven`).
nonisolated(unsafe) var windowSizesGiven: WindowMacConfig?
var windowSizes: WindowMacConfig { windowSizesGiven ?? windowSizesBundled }
private let windowSizesBundled: WindowMacConfig = {
    do {
        guard let url = Bundle.main.url(forResource: "window-mac", withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
        let config = try JSONDecoder().decode(WindowMacConfig.self, from: Data(contentsOf: url)); try config.validate(); return config
    } catch { fatalError("window-mac.json: \(error)") }
}()
var sidebarWidth: (min: CGFloat, ideal: CGFloat, max: CGFloat) { (windowSizes.sidebarMin, windowSizes.sidebarIdeal, windowSizes.sidebarMax) }
var pageSmallestWidth: CGFloat { windowSizes.pageMinWidth }
/// The smallest size of the main window's content under its title bar and toolbar, 735 by 560 points on the pages with the
/// toolbar, half a 13-inch MacBook Air's screen, and 735 by 540 on the welcome screen.
var mainWindowSmallest: NSSize { windowSizes.smallest }

/// The main window as Delia makes it (Mac design 6): `firstPageWidth` beside the sidebar's first width by `firstHeight`, 1156 by 700 points,
/// wide enough for the transcript inspector beside a note; full-size content under a clear title bar, so every page starts right
/// under the toolbar the split view owns.
@MainActor func makeMainWindow(_ content: NSView) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: windowSizes.sidebarIdeal + windowSizes.firstPageWidth, height: windowSizes.firstHeight),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.title = S.appName(); window.titlebarAppearsTransparent = true; window.isReleasedWhenClosed = false
    window.contentView = content
    return window
}
