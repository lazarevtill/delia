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
    private init(gate: SingleInstance, setup: SetupController) {
        self.gate = gate; self.setup = setup
    }
    private static func make() -> AppRuntime {
        do {
            let app: AppConfig = try bundled("app")
            let config: CaptureConfig = try bundled("recording"); try config.validate()
            guard let gate = try SingleInstance.acquire(identifier: app.identifier, config: config) else { exit(0) }
            // This is the first data-folder operation in the process, after the instance lease.
            let dir: DataDir
            #if DEBUG
            if let path = UserDefaults.standard.string(forKey: "DeliaCheckData") {
                let candidate = URL(filePath: path).standardizedFileURL
                guard candidate.pathComponents.contains("_prive") else { throw CaptureRuleError.invalid }
                dir = try DataDir.at(candidate)
            } else { dir = try DataDir.system(identifier: app.identifier) }
            #else
            dir = try DataDir.system(identifier: app.identifier)
            #endif
            let setup = try SetupController(dir: dir, config: bundled("setup"))
            return AppRuntime(gate: gate, setup: setup)
        } catch {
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
    private var observers: [NSObjectProtocol] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let runtime = AppRuntime.shared
        runtime.gate.install { [weak self] in self?.showWindow() }
        runtime.setup.start()
        if !runtime.setup.completeAtLaunch { showWindow() }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DeliaInstanceCheck") {
            Task {
                let config: CaptureConfig? = try? bundled("recording")
                if let config { try? await Task.sleep(for: .milliseconds(config.mac.instanceRetryMs)) }
                window?.performClose(nil)
            }
        }
        #endif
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
