// The Mac app (design 6.2, Mac design 6 and 8): startup, the menu-bar icon and its menu, and the main window.

import AppKit
import DeliaStore
import SwiftUI

@main
struct DeliaApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarMenu()
        } label: {
            Image(nsImage: trayIcon)
        }
        Window(S.appName(), id: "main") {
            if case .success(let setup) = Launch.setup {
                MainWindow(setup: setup)
            }
        }
        // While setup is not complete the window opens at launch (setup R13); otherwise only the menu-bar icon shows.
        .defaultLaunchBehavior(Launch.opensWindow ? .presented : .suppressed)
        .restorationBehavior(.disabled)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        switch Launch.setup {
        case .success(let setup):
            setup.start()
        case .failure(let failure):
            // Nothing works without the data folder: name it and the OS error, then quit (design 7.11).
            NSApp.activate()
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = S.appName()
            alert.informativeText = failure.text
            alert.runModal()
            exit(1)
        }
    }
}

/// What startup makes, once: the guided setup over the data folder, or the text of the error that stops Delia.
@MainActor
enum Launch {
    struct Failure: Error {
        let text: String
    }

    static let setup = make()
    static var opensWindow: Bool { (try? setup.get())?.completeAtLaunch == false }

    private static func make() -> Result<SetupController, Failure> {
        do {
            let app: AppConfig = try bundled("app")
            let dir: DataDir
            do {
                dir = try DataDir.system(identifier: app.identifier)
            } catch {
                let folder = URL.applicationSupportDirectory.appending(path: app.identifier)
                return .failure(Failure(text: S.errorDataFolder(folder.path(percentEncoded: false), error.localizedDescription)))
            }
            return .success(try SetupController(dir: dir, config: bundled("setup")))
        } catch {
            // A config file missing from the bundle, or a step list the runner rejects (setup R10).
            return .failure(Failure(text: S.errorUnexpected(String(describing: error))))
        }
    }

    /// `shared/config/<name>.json`, which `project.yml` bundles.
    private static func bundled<T: Decodable>(_ name: String) throws -> T {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "\(name).json"])
        }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }
}

/// `shared/config/app.json`.
private struct AppConfig: Decodable {
    let identifier: String
}

/// The brand's solid tray art at 18 pt. `NSImage(named:)` joins the 1x and 2x files into one image; as a template,
/// macOS tints it for the menu bar (docs/brand/identity.md).
@MainActor private let trayIcon: NSImage = {
    guard let image = NSImage(named: "delia-tray-solid-18") else {
        preconditionFailure("project.yml bundles the tray art")
    }
    image.size = NSSize(width: 18, height: 18)
    image.isTemplate = true
    return image
}()

private struct MenuBarMenu: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(S.trayOpen()) {
            NSApp.unhide(nil)  // closing the window hid Delia (MainWindow)
            openWindow(id: "main")
            NSApp.activate()
        }
        Divider()
        Button(S.trayQuit()) {
            NSApp.terminate(nil)
        }
    }
}
