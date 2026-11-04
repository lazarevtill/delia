// The main window (Mac design 6): a sidebar with Home, Notes, Settings, and Setup until setup is complete. While the
// window is open Delia is a regular app with a Dock icon; once it closes, Delia is only its menu-bar icon again.

import AppKit
import DeliaStore
import SwiftUI
import os

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "window")

enum Page: String, CaseIterable, Identifiable {
    case home, notes, settings, setup

    var id: Self { self }

    var title: String {
        switch self {
        case .home: S.pageHome()
        case .notes: S.pageNotes()
        case .settings: S.pageSettings()
        case .setup: S.pageSetup()
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .notes: "doc.text"
        case .settings: "gearshape"
        case .setup: "checklist"
        }
    }
}

struct MainWindow: View {
    let setup: SetupController
    @State private var page: Page?

    init(setup: SetupController) {
        self.setup = setup
        // If setup was not complete at launch, the window opens on Setup (setup R13). The launch state, not the live
        // one: the steps finish within milliseconds, and the page must not depend on which event SwiftUI handles first.
        _page = State(initialValue: setup.completeAtLaunch ? .home : .setup)
    }

    var body: some View {
        NavigationSplitView {
            List(Page.allCases.filter { $0 != .setup || !setup.completeAtLaunch }, selection: $page) { page in
                Label(page.title, systemImage: page.symbol)
            }
            .accessibilityLabel(S.navLabel())
        } detail: {
            switch page ?? .home {
            case .home: HomePage(setup: setup, page: $page)
            case .notes: NotesPage()
            case .settings: SettingsPage(setup: setup)
            case .setup: SetupPage(setup: setup)
            }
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
        .onChange(of: page, initial: true) { report(page ?? .home) }
    }

    /// With the launch argument `-DeliaRunCheck <file>`, the page the window shows, or `closed`, goes to `<file>`
    /// (docs/platforms/mac.md, The run check).
    private func report(_ page: Page?) {
        guard let file = UserDefaults.standard.string(forKey: "DeliaRunCheck") else { return }
        do {
            try writeAtomic(Data("\(page?.rawValue ?? "closed")\n".utf8), to: URL(filePath: file))
        } catch {
            log.error("could not write the run-check report: \((error as NSError).code, privacy: .public)")
        }
    }
}
