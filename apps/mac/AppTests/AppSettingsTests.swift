import AppKit
import Carbon.HIToolbox
import DeliaStore
import Foundation
import Testing

/// A fresh data folder under the temporary directory; the caller removes it.
func tempDir() throws -> DataDir { try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)) }

// spec: recording R28
@MainActor @Test func settingsAreSavedBeforeTakenAndABadFileIsQuarantined() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let fresh = AppSettings(dir: dir)
    #expect(fresh.value == MacSettings())
    let shortcut = Shortcut(keyCode: 15, modifiers: ["command", "shift"], key: "R")
    try fresh.update { $0.recordShortcut = shortcut }
    #expect(AppSettings(dir: dir).value.recordShortcut == shortcut)
    #expect(shortcut.display == "⇧⌘R" && shortcut.carbonModifiers == 768 && shortcut.isGlobal)
    #expect(!Shortcut(keyCode: 15, modifiers: ["shift"], key: "R").isGlobal)
    #expect(shortcut.sameKeys(as: Shortcut(keyCode: 15, modifiers: ["shift", "command"], key: "r")))
    try Data("{".utf8).write(to: dir.root.appending(path: "settings.json"))
    let recovered = AppSettings(dir: dir)
    #expect(recovered.value == MacSettings())
    #expect(FileManager.default.fileExists(atPath: dir.root.appending(path: "settings.json.bad").path))
}

// spec: recording R28
@MainActor @Test func anUnreadableSettingsFileIsLeftAloneAndRefusesSaves() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    try AppSettings(dir: dir).update { $0.launchAtLoginRegistered = true }
    let file = dir.root.appending(path: "settings.json")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
    let held = AppSettings(dir: dir)
    #expect(held.value == MacSettings())
    #expect(throws: CocoaError.self) { try held.update { $0.launchAtLoginRegistered = true } }
    #expect(!FileManager.default.fileExists(atPath: dir.root.appending(path: "settings.json.bad").path))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    #expect(AppSettings(dir: dir).value.launchAtLoginRegistered)
}

// spec: recording R28
@MainActor @Test func aBadFileThatCannotBeQuarantinedIsKeptAndRefusesSaves() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data("{".utf8).write(to: file)
    try FileManager.default.createDirectory(at: dir.root.appending(path: "settings.json.bad"), withIntermediateDirectories: false)
    let settings = AppSettings(dir: dir)
    #expect(settings.value == MacSettings())
    #expect(throws: CocoaError.self) { try settings.update { $0.launchAtLoginRegistered = true } }
    #expect(try Data(contentsOf: file) == Data("{".utf8))
}

// Mac design 12: a hot key is exclusive, an unchanged setting is a no-op, replacement is rollback-safe
@MainActor @Test func hotKeyReplacementRegistersBeforeReleasingAndKeepsTheOldOneOnFailure() throws {
    _ = NSApplication.shared
    let registry = HotKey.Registry { }
    let a = Shortcut(keyCode: 15, modifiers: ["command", "shift", "option", "control"], key: "R")
    #expect(registry.use(a) == nil && registry.current?.shortcut == a)
    #expect(registry.use(Shortcut(keyCode: 15, modifiers: ["control", "option", "shift", "command"], key: "r")) == nil && registry.current?.shortcut == a)
    let holder = try HotKey(Shortcut(keyCode: 14, modifiers: ["command", "shift", "option", "control"], key: "E")) { }
    let error = registry.use(holder.shortcut)
    #expect(error != nil && registry.current?.shortcut == a && registry.failure == error)
    let b = Shortcut(keyCode: 11, modifiers: ["command", "shift", "option", "control"], key: "B")
    #expect(registry.use(b, persist: { throw POSIXError(.EIO) }) == .persist && registry.current?.shortcut == a)
    #expect(registry.use(b) == nil && registry.current?.shortcut == b)
    _ = holder
}

// Mac design 12: a press runs the handler only for Delia's own signature and a registered id, and not while suspended.
// The press is handed to the dispatch directly: no keyboard event is sent.
@MainActor @Test func aPressRunsOnlyDeliasOwnRegisteredUnsuspendedHotKey() throws {
    _ = NSApplication.shared
    var presses = 0
    let key = try HotKey(Shortcut(keyCode: 2, modifiers: ["command", "shift", "option", "control"], key: "D")) { presses += 1 }
    let unhandled = OSStatus(eventNotHandledErr)
    #expect(HotKey.dispatch(EventHotKeyID(signature: 0x58585858, id: key.id)) == unhandled)
    #expect(HotKey.dispatch(EventHotKeyID(signature: HotKey.signature, id: key.id &+ 1000)) == unhandled)
    HotKey.suspended = true
    #expect(HotKey.dispatch(EventHotKeyID(signature: HotKey.signature, id: key.id)) == unhandled)
    HotKey.suspended = false
    #expect(presses == 0)
    #expect(HotKey.dispatch(EventHotKeyID(signature: HotKey.signature, id: key.id)) == noErr && presses == 1)
}

// Mac design 12: leaving the window or the app ends a capture, so the shortcuts never stay suspended. The test posts
// AppKit's notifications itself; no window is shown and no input is sent.
@MainActor @Test func captureEndsWhenTheWindowResignsKeyOrTheAppDeactivates() {
    _ = NSApplication.shared
    defer { HotKey.suspended = false }
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let field = ShortcutRecorder.RecorderView()
    window.contentView?.addSubview(field)
    for (name, object) in [(NSWindow.didResignKeyNotification, window as AnyObject), (NSApplication.didResignActiveNotification, NSApp as AnyObject)] {
        #expect(window.makeFirstResponder(field) && HotKey.suspended)
        NotificationCenter.default.post(name: name, object: object)
        #expect(!HotKey.suspended && window.firstResponder !== field, "\(name.rawValue)")
    }
}

// The Record/Stop hot key the app registers at launch: the saved shortcut, else the shared default. A taken one
// registers nothing and keeps the setting; a press of the registered one is Record, the next is Stop. No source is
// permitted in the host, so no device opens, and the press is handed to the dispatch: no keyboard event is sent. Its
// combinations (Y, T) are its own, as the tests run side by side.
// spec: recording R28
@MainActor @Test(.timeLimit(.minutes(1))) func theRecordHotKeyIsTheSavedShortcutElseTheDefaultAndTogglesRecording() async throws {
    _ = NSApplication.shared
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir)
    #expect(runtime.shortcuts.recordStop.mac == Shortcut(keyCode: 15, modifiers: ["command", "shift"], key: "R"))
    #expect(runtime.recordShortcut == runtime.shortcuts.recordStop.mac)
    var holder: HotKey? = try HotKey(Shortcut(keyCode: 16, modifiers: ["command", "shift", "option", "control"], key: "Y")) { }
    let taken = try #require(holder?.shortcut)
    try runtime.appSettings.update { $0.recordShortcut = taken }
    runtime.installHotKey()
    #expect(runtime.hotKeys.current == nil && runtime.appSettings.value.recordShortcut == taken)
    if case .taken? = runtime.hotKeys.failure {} else { Issue.record("expected .taken, got \(String(describing: runtime.hotKeys.failure))") }
    holder = nil
    let saved = Shortcut(keyCode: 17, modifiers: ["command", "shift", "option", "control"], key: "T")
    try runtime.appSettings.update { $0.recordShortcut = saved }
    #expect(runtime.recordShortcut == saved)
    runtime.installHotKey()
    let key = try #require(runtime.hotKeys.current)
    #expect(key.shortcut == saved)
    let press = EventHotKeyID(signature: HotKey.signature, id: key.id)
    #expect(HotKey.dispatch(press) == noErr && runtime.recording.state == .starting)
    #expect(HotKey.dispatch(press) == noErr)
    while runtime.recording.state != .idle { try await Task.sleep(for: .milliseconds(10)) }
    #expect(try await runtime.recording.store.list().notes.isEmpty) // the note of a start with no source is removed
}
