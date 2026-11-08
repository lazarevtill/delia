// A global shortcut (Mac design 12): RegisterEventHotKey needs no permission. Settings can change it.

import AppKit
import Carbon.HIToolbox
import SwiftUI

struct Shortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    /// Any of `command`, `shift`, `option`, `control`.
    var modifiers: [String]
    /// What the key prints, for display only; the key code is what is registered.
    var key: String

    var carbonModifiers: UInt32 {
        var value: UInt32 = 0
        if modifiers.contains("command") { value |= UInt32(cmdKey) }
        if modifiers.contains("shift") { value |= UInt32(shiftKey) }
        if modifiers.contains("option") { value |= UInt32(optionKey) }
        if modifiers.contains("control") { value |= UInt32(controlKey) }
        return value
    }
    var display: String {
        (modifiers.contains("control") ? "⌃" : "") + (modifiers.contains("option") ? "⌥" : "")
            + (modifiers.contains("shift") ? "⇧" : "") + (modifiers.contains("command") ? "⌘" : "") + key
    }
    /// The same combination whatever the modifier order or the displayed key.
    func sameKeys(as other: Shortcut) -> Bool { keyCode == other.keyCode && Set(modifiers) == Set(other.modifiers) }
    /// A global shortcut needs ⌘, ⌥ or ⌃, or it would steal ordinary typing.
    var isGlobal: Bool { !Set(modifiers).isDisjoint(with: ["command", "option", "control"]) }

    @MainActor static func from(_ event: NSEvent) -> Shortcut? {
        var names: [String] = []
        if event.modifierFlags.contains(.control) { names.append("control") }
        if event.modifierFlags.contains(.option) { names.append("option") }
        if event.modifierFlags.contains(.shift) { names.append("shift") }
        if event.modifierFlags.contains(.command) { names.append("command") }
        guard let key = event.charactersIgnoringModifiers, key.count == 1, let scalar = key.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar) else { return nil }
        return Shortcut(keyCode: UInt32(event.keyCode), modifiers: names, key: key.uppercased())
    }
}

/// `shared/config/shortcuts.json`: the Mac reads only `recordStop.mac`.
struct ShortcutsConfig: Decodable, Sendable {
    struct RecordStop: Decodable, Sendable { let mac: Shortcut }
    let recordStop: RecordStop
}

enum HotKeyError: Error, Equatable { case handler(OSStatus), taken(OSStatus), persist }

/// One registered global hot key, exclusive (`kEventHotKeyExclusive`): a combination another program holds fails
/// with `.taken`. It unregisters when released. `Registry` makes a replacement rollback-safe: the new key is
/// registered before the old one is released, and a failure keeps the old one.
@MainActor final class HotKey {
    static let signature: OSType = 0x444c4941 // "DLIA"
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var installed = false
    private static var nextID: UInt32 = 1
    /// While Settings records a new combination, the registered ones do nothing.
    static var suspended = false
    let id: UInt32
    private var reference: EventHotKeyRef?
    let shortcut: Shortcut
    private let handler: () -> Void

    /// `enabled: false` reserves the combination, so no other program takes it, while its presses do nothing until
    /// `enable()`.
    init(_ shortcut: Shortcut, enabled: Bool = true, handler: @escaping () -> Void) throws(HotKeyError) {
        self.shortcut = shortcut; self.handler = handler
        id = Self.nextID; Self.nextID += 1
        let status = Self.installOnce()
        guard status == noErr else { throw .handler(status) }
        var reference: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let registered = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, hotKeyID, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference)
        guard registered == noErr, let reference else { throw .taken(registered) }
        self.reference = reference
        if enabled { Self.handlers[id] = handler }
    }
    /// A reserved registration's presses reach its handler from now on.
    func enable() { Self.handlers[id] = handler }
    isolated deinit {
        if let reference { UnregisterEventHotKey(reference) }
        Self.handlers[id] = nil
    }
    /// One Carbon handler for the process, installed on the first registration; a failed install is tried again at
    /// the next one. Carbon calls it on the main thread.
    private static func installOnce() -> OSStatus {
        if installed { return noErr }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var pressed = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                         MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard read == noErr else { return OSStatus(eventNotHandledErr) }
            let id = pressed
            return MainActor.assumeIsolated { HotKey.dispatch(id) }
        }, 1, &spec, nil, nil)
        installed = status == noErr
        return status
    }
    /// The pressed key's signature and id pick the closure; another program's signature, an unknown id or a
    /// suspension leaves the press unhandled.
    static func dispatch(_ pressed: EventHotKeyID) -> OSStatus {
        guard pressed.signature == signature, !suspended, let handler = handlers[pressed.id] else { return OSStatus(eventNotHandledErr) }
        handler(); return noErr
    }

    /// One hot key and its replacement rule.
    @MainActor final class Registry {
        private(set) var current: HotKey?
        /// The new key while its save runs: registered, so no other program takes it, but its presses do nothing yet.
        private(set) var pending: HotKey?
        private(set) var failure: HotKeyError?
        private let handler: () -> Void
        init(handler: @escaping () -> Void) { self.handler = handler }
        /// An unchanged combination is a no-op. Otherwise the new key is registered first, with its presses doing
        /// nothing, then `persist` runs while both registrations exist; only once it is saved does the new key work and
        /// the old one go. A registration or persistence failure discards the candidate and keeps the old key, which
        /// alone works, and the setting; the error is kept for Settings.
        func use(_ shortcut: Shortcut, persist: () async throws -> Void) async -> HotKeyError? {
            if let current, current.shortcut.sameKeys(as: shortcut) { failure = nil; return nil }
            let next: HotKey
            do { next = try HotKey(shortcut, enabled: false, handler: handler) } catch { failure = error; return error }
            pending = next; defer { if pending === next { pending = nil } }
            do { try await persist() } catch { failure = .persist; return failure }
            next.enable(); current = next; failure = nil; return nil
        }
        /// The same with nothing to save, as at launch.
        func use(_ shortcut: Shortcut) -> HotKeyError? {
            if let current, current.shortcut.sameKeys(as: shortcut) { failure = nil; return nil }
            do { current = try HotKey(shortcut, handler: handler) } catch { failure = error; return error }
            failure = nil; return nil
        }
    }
}

/// The app's Record/Stop hot key; `DeliaApp.swift`'s runtime and the controller host's both have these fields.
extension AppRuntime {
    /// The saved shortcut, else the shared default.
    var recordShortcut: Shortcut { appSettings.value.recordShortcut ?? shortcuts.recordStop.mac }
    /// Registers it, at launch and when Settings shows it unregistered. A taken one registers nothing and keeps the
    /// setting; Settings says so.
    /// Registers the Record/Stop shortcut; false when it could not be. The UI check's runtime registers none.
    @discardableResult func installHotKey() -> Bool {
        guard !synthetic else { return true }
        if let error = hotKeys.use(recordShortcut) {
            if case .taken = error { appLog.error("hot-key-taken") } else { appLog.error("hot-key-failed") }
            return false
        }
        return true
    }
}

/// A field that records the keys pressed while it has focus (Mac design 12, Settings).
struct ShortcutRecorder: NSViewRepresentable {
    let shortcut: Shortcut
    let changed: (Shortcut) -> Void

    func makeNSView(context: Context) -> RecorderView { let v = RecorderView(); v.changed = changed; v.text = shortcut.display; return v }
    func updateNSView(_ view: RecorderView, context: Context) { view.changed = changed; view.text = shortcut.display }

    final class RecorderView: NSView {
        var changed: (Shortcut) -> Void = { _ in }
        var text = "" { didSet { label.stringValue = text; setAccessibilityValue(text) } }
        private let label = NSTextField(labelWithString: "")
        override init(frame: CGRect) {
            super.init(frame: frame)
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: centerXAnchor), label.centerYAnchor.constraint(equalTo: centerYAnchor),
                                         widthAnchor.constraint(greaterThanOrEqualToConstant: 96), heightAnchor.constraint(equalToConstant: 24)])
            wantsLayer = true; layer?.cornerRadius = 6; layer?.borderWidth = 1; layer?.borderColor = NSColor.separatorColor.cgColor
            setAccessibilityElement(true)
            setAccessibilityRole(.textField)
            setAccessibilityLabel(S.settingsShortcut())
            setAccessibilityHelp(S.settingsShortcutHint())
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
        // While the field has focus the registered shortcuts are suspended, so pressing the current one records it.
        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            HotKey.suspended = true; layer?.borderColor = NSColor.controlAccentColor.cgColor; return true
        }
        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            HotKey.suspended = false; layer?.borderColor = NSColor.separatorColor.cgColor; return true
        }
        // AppKit does not ask a focused view to resign when it leaves its window, so the suspension ends here too.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window?.firstResponder === self { HotKey.suspended = false }
            super.viewWillMove(toWindow: newWindow)
        }
        // A window that stops being key, or an app that stops being active, keeps the field focused, so the capture
        // ends then too, or the shortcuts would stay suspended while the user works elsewhere.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            center.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
            guard let window else { return }
            center.addObserver(self, selector: #selector(endCapture), name: NSWindow.didResignKeyNotification, object: window)
            center.addObserver(self, selector: #selector(endCapture), name: NSApplication.didResignActiveNotification, object: nil)
        }
        @objc private func endCapture() {
            if let window, window.firstResponder === self { window.makeFirstResponder(nil) }
        }
        // AppKit offers a menu's key equivalent, as ⌘Q, to the key window's views before the menu, so the focused field
        // records it instead of the menu running it.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
            keyDown(with: event); return true
        }
        override func keyDown(with event: NSEvent) {
            // Escape leaves the field unchanged and Tab moves on, so the keyboard is never trapped in it.
            if event.keyCode == UInt16(kVK_Escape) { window?.makeFirstResponder(nil); return }
            if event.keyCode == UInt16(kVK_Tab) { super.keyDown(with: event); return }
            guard let shortcut = Shortcut.from(event), shortcut.isGlobal else { NSSound.beep(); return }
            changed(shortcut)
            window?.makeFirstResponder(nil)
        }
    }
}
