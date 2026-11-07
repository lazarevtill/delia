import AppKit
import DeliaAudio
import DeliaCore
import DeliaNotes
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
    let permissions: PermissionController
    let recording: RecordingController
    /// The mascot's art, colours and timings, read once here (docs/brand/identity.md).
    let mascot: MascotResources
    let transcription: TranscriptionApp
    /// The notes list (headers only) and what the menu knows of the recording.
    let library: NotesLibrary
    let feed: RecordingFeed
    let ui = UIState()
    /// `settings.json` and the Record/Stop shortcut's default and registration.
    let appSettings: AppSettings
    let shortcuts: ShortcutsConfig
    let microphones: MicrophoneList
    private(set) lazy var hotKeys = HotKey.Registry { [unowned self] in toggleRecording(self, library) }
    private var observations: [Observed] = []
    private init(gate: SingleInstance, setup: SetupController, permissions: PermissionController, recording: RecordingController,
                 mascot: MascotResources, transcription: TranscriptionApp, library: NotesLibrary, feed: RecordingFeed,
                 appSettings: AppSettings, shortcuts: ShortcutsConfig, microphones: MicrophoneList) {
        self.gate = gate; self.setup = setup; self.permissions = permissions; self.recording = recording; self.mascot = mascot
        self.transcription = transcription; self.library = library; self.feed = feed
        self.appSettings = appSettings; self.shortcuts = shortcuts; self.microphones = microphones
    }
    /// Keeps an observation bridge for the life of the app.
    func install(_ observed: Observed) { observations.append(observed) }
    private static func make() -> AppRuntime {
        do {
            let candidate = try checkDataURL(UserDefaults.standard.string(forKey: "DeliaCheckData"),
                supplied: ProcessInfo.processInfo.arguments.contains("-DeliaCheckData"))
            let app: AppConfig = try bundled("app")
            let config: CaptureConfig
            do { config = try bundled("recording"); try config.validate() }
            catch { throw StartupFailure.checkConfiguration }
            let shortcuts: ShortcutsConfig
            do { shortcuts = try bundled("shortcuts") } catch { throw StartupFailure.checkConfiguration }
            let mascot = try MascotResources.load(.main)
            guard let gate = try SingleInstance.acquire(identifier: app.identifier, config: config) else { exit(0) }
            // Application data is opened or created only after path validation and the instance lease.
            let dir: DataDir
            if let candidate { dir = try DataDir.at(candidate) }
            else { dir = try DataDir.system(identifier: app.identifier) }
            let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
            let appSettings = AppSettings(dir: dir)
            let permissions = PermissionController(config: config, name: app.displayName)
            let modelSteps: ModelStepConfig = try bundled("model-steps-mac")
            let setup = try SetupController(dir: dir, config: bundled("setup"), modelSteps: modelSteps.steps)
            let recording = RecordingController(store: store, config: config, name: app.displayName)
            recording.allowed = { permissions.allowed }
            recording.willStart = { permissions.recordingWillStart() }
            recording.didFinishStarting = { permissions.recordingStartFinished() }
            recording.didBecomeIdle = { Task { await permissions.recordingEnded() } }
            permissions.update = { source, state in
                setup.permissionChanged(source, state: state)
                recording.permissionsChanged(permissions.allowed)
            }
            setup.permissionCheck = { Task { await permissions.firstLaunch() } }
            // Transcription comes after capture's composition and reads only bundled settings; Record never waits for it.
            let settings: TranscriptionSettings = try bundled("transcription-mac")
            guard let speech = Bundle.main.url(forResource: "speech", withExtension: "json"),
                  let manifest = Bundle.main.url(forResource: "models-mac", withExtension: "json") else { throw StartupFailure.checkConfiguration }
            let transcription = try TranscriptionApp(store: store, models: dir.root.appending(path: "models", directoryHint: .isDirectory),
                settings: settings, speech: Data(contentsOf: speech), manifestData: Data(contentsOf: manifest), transfer: bundled("net"),
                storage: bundled("storage"), steps: modelSteps.steps, recording: recording, setup: setup)
            let library = NotesLibrary(store: store, load: { try await store.load($0) }), feed = RecordingFeed()
            connectNotes(recording: recording, transcription: transcription, library: library, feed: feed)
            connectMicrophone(settings: appSettings, recording: recording, permissions: permissions)
            return AppRuntime(gate: gate, setup: setup, permissions: permissions, recording: recording, mascot: mascot,
                              transcription: transcription, library: library, feed: feed, appSettings: appSettings, shortcuts: shortcuts,
                              microphones: MicrophoneList(limit: config.mac.microphoneChoices))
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
            // The menu's content exists only while the menu is open.
            CaptureControls(runtime: AppRuntime.shared, library: AppRuntime.shared.library, visible: true, menu: true)
            MicrophonePicker(runtime: AppRuntime.shared)
            Divider()
            Button(S.trayOpen()) { delegate.showWindow() }
            TrayItems(delegate: delegate, library: AppRuntime.shared.library)
            Button(S.trayQuit()) { NSApp.terminate(nil) }
        } label: { TrayLabel(recording: AppRuntime.shared.recording) }
    }
}
/// Open last note and Settings (recording R37).
private struct TrayItems: View {
    let delegate: AppDelegate
    let library: NotesLibrary
    var body: some View {
        let last = library.lastCallID
        Button(S.trayLastNote()) { if let last { delegate.show(.note(last)) } }.disabled(last == nil)
        Button(S.pageSettings()) { delegate.show(.page(.settings)) }
    }
}
/// The solid art at rest and the recording art from Record to Stop, paused or not, as templates (recording R37).
private struct TrayLabel: View {
    let recording: RecordingController
    var body: some View {
        let idle = recording.state == .idle
        Image(nsImage: idle ? trayIcon : trayRecordingIcon).accessibilityLabel(idle ? S.appName() : S.trayLabelRecording())
    }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var instanceCheckTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let runtime = AppRuntime.shared
        runtime.gate.install { [weak self] in self?.showWindow() }
        runtime.setup.start()
        runtime.installHotKey()
        if !runtime.setup.completeAtLaunch { showWindow() }
        runtime.install(Observed { runtime.feed.pauseStateChanged(runtime.recording.pauseState) })
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DeliaInstanceCheck") {
            instanceCheckTask = Task {
                defer { instanceCheckTask = nil }
                await prepareInstanceCheck(config: runtime.recording.config, close: { window?.performClose(nil) },
                    fail: { RunCheckReport.shared.fail($0) })
            }
        }
        #endif
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await runtime.permissions.becameActive() }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in runtime.recording.willSleep() }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in runtime.recording.didWake() }
        })
        Task {
            do { try await runtime.recording.launch() }
            catch {
                showWindow()
                let alert = NSAlert(); alert.messageText = S.appName(); alert.informativeText = S.errorUnexpected(error.localizedDescription)
                alert.runModal(); NSApp.terminate(nil); return
            }
            // One listing, after recovery saved its notes; while setup was not complete at launch and there is no
            // note, a blank note opens (Mac design 12).
            await runtime.library.reload()
            if !runtime.setup.completeAtLaunch { await runtime.library.openFirstLaunchNote() }
            await runtime.permissions.firstLaunch()
            #if DEBUG
            if let file = UserDefaults.standard.string(forKey: "DeliaCaptureCheck") {
                let outcome = await CaptureRunCheck.run(recording: runtime.recording, report: URL(filePath: file),
                    config: { try bundled("mac-capture-checks") }, show: showWindow)
                exit(outcome.exitStatus)
            }
            #endif
        }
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
            w.contentView = NSHostingView(rootView: MainWindow(runtime: AppRuntime.shared, library: AppRuntime.shared.library))
            w.center(); window = w
        }
        NSApp.setActivationPolicy(.regular); NSApp.unhide(nil); window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    /// The window on a page or a note, as a click in its sidebar selects it.
    func show(_ selection: Selection) { showWindow(); AppRuntime.shared.library.selection = selection }
    func windowWillClose(_ notification: Notification) {
        AppRuntime.shared.ui.windowOnScreen = false
        window?.contentView = nil; window = nil; NSApp.hide(nil); NSApp.setActivationPolicy(.accessory)
    }
    // The window is on screen while it is visible and not miniaturized; the elapsed time ticks only then.
    func windowDidChangeOcclusionState(_ notification: Notification) { windowVisibilityChanged() }
    func windowDidMiniaturize(_ notification: Notification) { windowVisibilityChanged() }
    func windowDidDeminiaturize(_ notification: Notification) { windowVisibilityChanged() }
    private func windowVisibilityChanged() {
        AppRuntime.shared.ui.windowOnScreen = window.map { $0.occlusionState.contains(.visible) && !$0.isMiniaturized } ?? false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let recording = AppRuntime.shared.recording
        guard recording.state != .idle else { return .terminateNow }
        recording.stop()
        Task {
            while recording.state != .idle { try? await Task.sleep(for: .milliseconds(recording.config.mac.writerPollMs)) }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
@MainActor private let trayIcon = trayImage("delia-tray-solid-18")
@MainActor private let trayRecordingIcon = trayImage("delia-tray-recording-18")
private func trayImage(_ name: String) -> NSImage {
    guard let image = NSImage(named: name) else { preconditionFailure("tray resource missing") }
    image.size = NSSize(width: 18, height: 18); image.isTemplate = true; return image
}
