import AppKit
import DeliaCore
import DeliaStore
import SwiftUI

func bundled<T: Decodable>(_ name: String) throws -> T {
    guard let url = Bundle.main.url(forResource: name, withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
}
struct AppConfig: Decodable { let identifier: String; let displayName: String }

@MainActor final class AppRuntime {
    static let shared = make()
    let gate: SingleInstance
    let setup: SetupController
    let config: CaptureConfig
    private init(gate: SingleInstance, setup: SetupController, config: CaptureConfig) {
        self.gate = gate; self.setup = setup; self.config = config
    }
    private static func make() -> AppRuntime {
        do {
            let candidate = try checkDataURL(UserDefaults.standard.string(forKey: "DeliaCheckData"),
                supplied: ProcessInfo.processInfo.arguments.contains("-DeliaCheckData"))
            let app: AppConfig = try bundled("app")
            let config: CaptureConfig
            do { config = try bundled("recording"); try config.validate() }
            catch { throw StartupFailure.checkConfiguration }
            guard let gate = try SingleInstance.acquire(identifier: app.identifier, config: config) else { exit(0) }
            // Application data is opened or created only after path validation and the instance lease.
            let dir: DataDir
            if let candidate {
                dir = try DataDir.at(candidate)
            } else { dir = try DataDir.system(identifier: app.identifier) }
            let setup = try SetupController(dir: dir, config: bundled("setup"))
            return AppRuntime(gate: gate, setup: setup, config: config)
        } catch {
            let failure = error as? StartupFailure ?? .startupFailed
            RunCheckReport.shared.fail(failure)
            if failure == .checkDataRelease || failure == .checkDataInvalid || failure == .instanceTimeout
                || UserDefaults.standard.string(forKey: "DeliaRunCheck") != nil
                || UserDefaults.standard.string(forKey: "DeliaCheckData") != nil
                || UserDefaults.standard.bool(forKey: "DeliaInstanceCheck") { exit(1) }
            NSApp.activate()
            let alert = NSAlert(); alert.messageText = S.appName()
            alert.informativeText = S.errorUnexpected(error.localizedDescription); alert.runModal(); exit(1)
        }
    }
}
@main struct DeliaApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    init() { _ = AppRuntime.shared }
    var body: some Scene {
        MenuBarExtra {
            Button(S.trayOpen()) { delegate.showWindow() }
            Button(S.trayQuit()) { NSApp.terminate(nil) }
        } label: { Image(nsImage: trayIcon) }
    }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var instanceCheckTask: Task<Void, Never>?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let runtime = AppRuntime.shared
        runtime.gate.install { [weak self] in self?.showWindow() }
        runtime.setup.start()
        if !runtime.setup.completeAtLaunch { showWindow() }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DeliaInstanceCheck") {
            instanceCheckTask = Task {
                defer { instanceCheckTask = nil }
                await prepareInstanceCheck(config: runtime.config, close: { window?.performClose(nil) },
                    fail: { RunCheckReport.shared.fail($0) })
            }
        }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let instanceCheckTask {
            // Termination may exit before the cancelled task gets another turn.
            RunCheckReport.shared.fail(.checkCancelled)
            instanceCheckTask.cancel()
        }
    }

    func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = S.appName(); w.isReleasedWhenClosed = false; w.delegate = self
            w.contentView = NSHostingView(rootView: MainWindow(setup: AppRuntime.shared.setup))
            w.center(); window = w
        }
        NSApp.setActivationPolicy(.regular); NSApp.unhide(nil); window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil; window = nil; NSApp.hide(nil); NSApp.setActivationPolicy(.accessory)
    }

}
@MainActor private let trayIcon: NSImage = {
    guard let image = NSImage(named: "delia-tray-solid-18") else { preconditionFailure("tray resource missing") }
    image.size = NSSize(width: 18, height: 18); image.isTemplate = true; return image
}()
