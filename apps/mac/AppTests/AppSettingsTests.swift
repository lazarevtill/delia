import AppKit
import Carbon.HIToolbox
import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Synchronization
import Testing

/// A fresh data folder under the temporary directory; the caller removes it.
func tempDir() throws -> DataDir { try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)) }
/// `dir` with a settings file as an earlier launch saved it, so a test that holds the settings writer sees only its own
/// saves, not the AI apps switch a first launch saves (mcp R1).
func launchedBefore(_ dir: DataDir) throws -> DataDir {
    try Data(#"{"version": 1, "launchAtLoginRegistered": false, "mcpServer": true}"#.utf8).write(to: dir.root.appending(path: "settings.json"))
    return dir
}

// spec: recording R28
@MainActor @Test func settingsAreSavedBeforeTakenAndABadFileIsQuarantined() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let fresh = AppSettings(dir: dir)
    #expect(fresh.value == MacSettings())
    let shortcut = Shortcut(keyCode: 15, modifiers: ["command", "shift"], key: "R")
    try await fresh.update { $0.recordShortcut = shortcut }
    #expect(AppSettings(dir: dir).value.recordShortcut == shortcut)
    #expect(shortcut.display == "⇧⌘R" && shortcut.carbonModifiers == 768 && shortcut.isGlobal)
    #expect(!Shortcut(keyCode: 15, modifiers: ["shift"], key: "R").isGlobal)
    #expect(shortcut.sameKeys(as: Shortcut(keyCode: 15, modifiers: ["shift", "command"], key: "r")))
    try Data("{".utf8).write(to: dir.root.appending(path: "settings.json"))
    let recovered = AppSettings(dir: dir)
    var defaults = MacSettings(); defaults.retentionUnknown = true // the audio choices the bad file held are unknown (R43)
    defaults.mcpServer = false // and AI apps get nothing until the user turns them on (mcp R1)
    defaults.summaryEngine = "apple" // nor is the engine it held known, so Apple's model writes until one is chosen (summary R12)
    #expect(recovered.value == defaults)
    #expect(FileManager.default.fileExists(atPath: dir.root.appending(path: "settings.json.bad").path))
}

// "Detect meetings" is on and "Record meetings automatically" off by default, also in a file written before them; each
// is saved before it is taken, and one that cannot be saved changes nothing.
// spec: detection R6
@MainActor @Test func theMeetingSwitchesHaveTheirDefaultsAndAreSavedBeforeTaken() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    try Data(#"{"version": 1, "launchAtLoginRegistered": true}"#.utf8).write(to: dir.root.appending(path: "settings.json"))
    let older = AppSettings(dir: dir)
    #expect(older.value.launchAtLoginRegistered && older.value.detectMeetings && !older.value.recordMeetings)
    try await older.update { $0.recordMeetings = true }
    #expect(AppSettings(dir: dir).value.recordMeetings && AppSettings(dir: dir).value.detectMeetings)
    let held = AppSettings(dir: dir, write: { _, _ in throw POSIXError(.EIO) })
    await #expect(throws: POSIXError.self) { try await held.update { $0.detectMeetings = false } }
    #expect(held.value.detectMeetings && AppSettings(dir: dir).value.detectMeetings)
}

// "Hide filler words in transcripts" is on by default, also in a file written before it, and saved before it is taken; one
// that cannot be saved changes nothing.
// spec: fillers R2
@MainActor @Test func hideFillersIsOnByDefaultAndSavedBeforeTaken() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    try Data(#"{"version": 1, "launchAtLoginRegistered": true}"#.utf8).write(to: dir.root.appending(path: "settings.json"))
    let older = AppSettings(dir: dir)
    #expect(older.value.hideFillers)
    let held = AppSettings(dir: dir, write: { _, _ in throw POSIXError(.EIO) })
    await #expect(throws: POSIXError.self) { try await held.update { $0.hideFillers = false } }
    #expect(held.value.hideFillers && AppSettings(dir: dir).value.hideFillers)
    try await older.update { $0.hideFillers = false }
    #expect(!AppSettings(dir: dir).value.hideFillers)
}

// spec: recording R28
@MainActor @Test func anUnreadableSettingsFileIsLeftAloneAndRefusesSaves() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    try await AppSettings(dir: dir).update { $0.launchAtLoginRegistered = true }
    let file = dir.root.appending(path: "settings.json")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
    let held = AppSettings(dir: dir)
    var off = MacSettings(); off.mcpServer = false // AI apps get nothing from a file that cannot be read (mcp R1)
    off.summaryEngine = "apple" // and Apple's model writes, as the engine it holds is unknown (summary R12)
    #expect(held.value == off)
    await #expect(throws: CocoaError.self) { try await held.update { $0.launchAtLoginRegistered = true } }
    #expect(!FileManager.default.fileExists(atPath: dir.root.appending(path: "settings.json.bad").path))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    #expect(AppSettings(dir: dir).value.launchAtLoginRegistered)
}

// spec: recording R28
@MainActor @Test func aBadFileThatCannotBeQuarantinedIsKeptAndRefusesSaves() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data("{".utf8).write(to: file)
    try FileManager.default.createDirectory(at: dir.root.appending(path: "settings.json.bad"), withIntermediateDirectories: false)
    let settings = AppSettings(dir: dir)
    var off = MacSettings(); off.mcpServer = false // AI apps get nothing from a bad file (mcp R1)
    off.summaryEngine = "apple" // and Apple's model writes, as the engine it held is unknown (summary R12)
    #expect(settings.value == off)
    await #expect(throws: CocoaError.self) { try await settings.update { $0.launchAtLoginRegistered = true } }
    #expect(try Data(contentsOf: file) == Data("{".utf8))
}

// Mac design 12: a hot key is exclusive, an unchanged setting is a no-op, replacement is rollback-safe
@MainActor @Test func hotKeyReplacementRegistersBeforeReleasingAndKeepsTheOldOneOnFailure() async throws {
    _ = NSApplication.shared
    let registry = HotKey.Registry { }
    let a = Shortcut(keyCode: 15, modifiers: ["command", "shift", "option", "control"], key: "R")
    #expect(registry.use(a) == nil && registry.current?.shortcut == a)
    #expect(registry.use(Shortcut(keyCode: 15, modifiers: ["control", "option", "shift", "command"], key: "r")) == nil && registry.current?.shortcut == a)
    let holder = try HotKey(Shortcut(keyCode: 14, modifiers: ["command", "shift", "option", "control"], key: "E")) { }
    let error = registry.use(holder.shortcut)
    #expect(error != nil && registry.current?.shortcut == a && registry.failure == error)
    let b = Shortcut(keyCode: 11, modifiers: ["command", "shift", "option", "control"], key: "B")
    #expect(await registry.use(b, persist: { throw POSIXError(.EIO) }) == .persist)
    #expect(registry.current?.shortcut == a)
    #expect(registry.use(b) == nil && registry.current?.shortcut == b)
    _ = holder
}

// recording R28: a new shortcut is reserved while its save runs, but does nothing until it is saved; a failed save
// leaves only the old one working. Presses are handed to the dispatch directly: no keyboard event is sent.
@MainActor @Test(.timeLimit(.minutes(1))) func anUnsavedShortcutIsReservedButOnlyTheSavedOneWorks() async throws {
    _ = NSApplication.shared
    var presses = 0
    let registry = HotKey.Registry { presses += 1 }
    let all = ["command", "shift", "option", "control"]
    let old = Shortcut(keyCode: 3, modifiers: all, key: "F"), next = Shortcut(keyCode: 5, modifiers: all, key: "G")
    #expect(registry.use(old) == nil)
    let oldID = try #require(registry.current?.id)
    let unhandled = OSStatus(eventNotHandledErr)
    func press(_ id: UInt32?) -> OSStatus { HotKey.dispatch(EventHotKeyID(signature: HotKey.signature, id: id ?? 0)) }
    var reserved = false, during: [OSStatus] = []
    let refused = await registry.use(next, persist: {
        reserved = registry.pending != nil; during = [press(registry.pending?.id), press(oldID)]; throw POSIXError(.EIO)
    })
    #expect(refused == .persist && reserved && during == [unhandled, noErr] && presses == 1)
    #expect(registry.current?.id == oldID && registry.pending == nil)
    reserved = false; during = []
    #expect(await registry.use(next, persist: { reserved = registry.pending != nil; during = [press(registry.pending?.id), press(oldID)] }) == nil)
    #expect(reserved && during == [unhandled, noErr] && presses == 2)
    #expect(registry.current?.shortcut == next && press(registry.current?.id) == noErr && presses == 3)
    #expect(press(oldID) == unhandled) // the old one is released once the new one is saved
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
    // ⌃⌥⌘R by default: ⇧⌘R is Safari's Reader, which must never start a recording.
    #expect(runtime.shortcuts.recordStop.mac == Shortcut(keyCode: 15, modifiers: ["control", "option", "command"], key: "R"))
    #expect(runtime.shortcuts.recordStop.mac.display == "⌃⌥⌘R")
    #expect(runtime.recordShortcut == runtime.shortcuts.recordStop.mac)
    var holder: HotKey? = try HotKey(Shortcut(keyCode: 16, modifiers: ["command", "shift", "option", "control"], key: "Y")) { }
    let taken = try #require(holder?.shortcut)
    try await runtime.appSettings.update { $0.recordShortcut = taken }
    runtime.installHotKey()
    #expect(runtime.hotKeys.current == nil && runtime.appSettings.value.recordShortcut == taken)
    if case .taken? = runtime.hotKeys.failure {} else { Issue.record("expected .taken, got \(String(describing: runtime.hotKeys.failure))") }
    holder = nil
    let saved = Shortcut(keyCode: 17, modifiers: ["command", "shift", "option", "control"], key: "T")
    try await runtime.appSettings.update { $0.recordShortcut = saved }
    #expect(runtime.recordShortcut == saved)
    runtime.installHotKey()
    let key = try #require(runtime.hotKeys.current)
    #expect(key.shortcut == saved)
    let press = EventHotKeyID(signature: HotKey.signature, id: key.id)
    #expect(HotKey.dispatch(press) == noErr && runtime.recording.state == .starting)
    #expect(HotKey.dispatch(press) == noErr)
    while runtime.recording.state != .idle { try await Task.sleep(for: .milliseconds(10)) }
    // The note of a start with no source becomes a draft, never removed (note R16).
    let notes = try await runtime.recording.store.list().notes
    #expect(notes.count == 1 && notes.allSatisfy { $0.header.isDraft })
}

// A settings file from before the microphone choice keeps its values and reads as Automatic, with the call's sound on;
// Automatic is saved as `"microphone": null`.
// spec: recording R28 R41
@MainActor @Test func anOlderSettingsFileReadsAsAutomaticAndTheChoiceRoundTrips() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data(#"{"launchAtLoginRegistered": true, "version": 1}"#.utf8).write(to: file)
    let older = AppSettings(dir: dir)
    #expect(older.value.launchAtLoginRegistered && older.value.microphone == nil && older.value.recordCallSound && !older.value.tipHeadphonesDismissed)
    #expect(!FileManager.default.fileExists(atPath: file.path + ".bad"))
    try await older.update { $0.recordCallSound = false }
    let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    #expect(saved["microphone"] is NSNull && saved["recordCallSound"] as? Bool == false)
    let chosen = ChosenMicrophone(uid: "F0-B3-EC-77-88-99:input", name: "Anna's AirPods Pro")
    try await older.update { $0.microphone = chosen; $0.tipHeadphonesDismissed = true }
    let again = AppSettings(dir: dir).value
    #expect(again.microphone == chosen && again.tipHeadphonesDismissed && !again.recordCallSound && again.launchAtLoginRegistered)
}

// spec: setup R13: a settings file from before the welcome screen reads as not welcomed, and Get started's mark is kept
// for the next launch
@MainActor @Test(.timeLimit(.minutes(1))) func theWelcomeIsShownUntilGetStartedAndRemembered() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data(#"{"launchAtLoginRegistered": false, "version": 1}"#.utf8).write(to: file)
    let older = AppSettings(dir: dir)
    #expect(!older.value.welcomed)
    older.keep { $0.welcomed = true }
    for _ in 0..<200 where !((try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self).contains("\"welcomed\" : true") } ?? false) {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(older.value.welcomed && AppSettings(dir: dir).value.welcomed)
}

// The choice as a person sees it: Automatic with what it uses now, then plain names and symbols, at most the limit;
// the composition hands the choice and the call's sound to the recording and the microphone test.
// spec: recording R41
@MainActor @Test(.timeLimit(.minutes(1))) func theMicrophoneChoiceShowsPlainNamesAndReachesRecording() async throws {
    let devices = [AudioDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", transport: "bltn", inputStreams: 1, aggregate: false),
                   AudioDevice(uid: "zoom", name: "ZoomAudioDevice", transport: "virt", inputStreams: 1, aggregate: false),
                   AudioDevice(uid: "phone", name: "Anna's iPhone Microphone", transport: "ccwl", inputStreams: 1, aggregate: false),
                   AudioDevice(uid: "pods", name: "Anna's AirPods Pro", transport: "blea", inputStreams: 1, aggregate: false)]
    let speakers = AudioDevice(uid: "BuiltInSpeakerDevice", name: "MacBook Pro Speakers", transport: "bltn", inputStreams: 0, aggregate: false)
    let list = MicrophoneList(limit: 2, read: { AudioDevices(all: devices, defaultInput: devices[0], defaultOutput: speakers) })
    await list.refresh()
    #expect(list.options == [MicrophoneOption(uid: "BuiltInMicrophoneDevice", name: S.microphoneMacbook(), symbol: "laptopcomputer"),
                             MicrophoneOption(uid: "pods", name: "Anna's AirPods Pro", symbol: "airpods")])
    #expect(list.automatic?.name == S.microphoneMacbook())
    #expect(list.headphonesTip(chosen: nil) && !list.headphonesTip(chosen: "pods"))
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir)
    #expect(runtime.recording.preferredMicrophone() == nil && runtime.recording.recordsCallSound())
    await runtime.choose { $0.microphone = ChosenMicrophone(uid: "pods", name: "Anna's AirPods Pro"); $0.recordCallSound = false }
    #expect(runtime.recording.preferredMicrophone() == "pods" && !runtime.recording.recordsCallSound())
    #expect(AppSettings(dir: dir).value.microphone?.uid == "pods")
}

// Mac design 12: with the shortcut field focused, a menu's key equivalent such as ⌘Q is recorded, not run: AppKit offers
// it to the key window's views before the menu. The event is made in-process and handed to the view; nothing is posted.
@MainActor @Test func aMenuShortcutPressedInTheFieldIsRecordedNotRun() throws {
    _ = NSApplication.shared
    defer { HotKey.suspended = false }
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let field = ShortcutRecorder.RecorderView()
    var recorded: [Shortcut] = []
    field.changed = { recorded.append($0) }
    window.contentView?.addSubview(field)
    let quit = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12))
    #expect(!field.performKeyEquivalent(with: quit) && recorded.isEmpty) // unfocused, the field leaves it to the menu
    #expect(window.makeFirstResponder(field))
    #expect(field.performKeyEquivalent(with: quit))
    #expect(recorded == [Shortcut(keyCode: 12, modifiers: ["command"], key: "Q")] && window.firstResponder !== field)
}

// A choice that cannot be saved changes nothing, and the controls and Settings say so in one plain sentence.
// spec: recording R28 R41
@MainActor @Test func aChoiceThatCannotBeSavedChangesNothingAndSaysSo() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try await AppSettings(dir: dir).update { $0.launchAtLoginRegistered = true }
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
    let runtime = try AppRuntime(dir: dir)
    await runtime.choose { $0.recordCallSound = false }
    #expect(runtime.appSettings.value.recordCallSound && runtime.recording.notice == .choiceNotSaved)
}

// What the choice shows is only what a person would recognise: Automatic alone when the default input is a device
// apps make; a chosen microphone beyond the list's limit is connected, not "not connected"; the line while the choice
// is missing names the microphone actually recording, by its plain name, or none.
// spec: recording R41
@MainActor @Test(.timeLimit(.minutes(1))) func theChoiceShowsOnlyNamesAPersonWouldRecognise() async throws {
    let builtIn = AudioDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", transport: "bltn", inputStreams: 1, aggregate: false)
    let pods = AudioDevice(uid: "pods", name: "Anna's AirPods Pro", transport: "blea", inputStreams: 1, aggregate: false)
    let aggregate = AudioDevice(uid: "agg", name: "Aggregate Device", transport: "grup", inputStreams: 2, aggregate: true)
    let list = MicrophoneList(limit: 1, read: { AudioDevices(all: [builtIn, pods, aggregate], defaultInput: aggregate) })
    await list.refresh()
    #expect(list.automatic == nil)
    #expect(list.options.map(\.uid) == ["BuiltInMicrophoneDevice"] && list.option("pods")?.name == "Anna's AirPods Pro")
    #expect(list.option("agg") == nil && list.option("gone") == nil)
    #expect(list.standIn("BuiltInMicrophoneDevice") == S.microphoneMacbook() && list.standIn("agg") == nil && list.standIn(nil) == nil)
}

// The headphones tip shows once per note, also across launches: the notes that saw it are kept in settings.json, saved
// off the main thread, and only while they can still show controls (a draft or the recording).
// spec: recording R41
@MainActor @Test(.timeLimit(.minutes(1))) func theHeadphonesTipShowsOncePerNoteAcrossLaunches() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir)
    let draft = try await runtime.recording.store.create(startMs: 1, title: "d", startLocal: "2026-11-06 09:00", status: .ready)
    await runtime.library.reload()
    let id = draft.header.id
    runtime.tipAppeared("gone"); #expect(runtime.ui.tipNote == "gone")
    runtime.tipDisappeared("gone"); #expect(runtime.ui.tipNote == nil)
    runtime.tipAppeared(id); #expect(runtime.ui.tipNote == id)
    runtime.tipDisappeared("other"); #expect(runtime.ui.tipNote == id)
    runtime.tipDisappeared(id)
    runtime.tipAppeared(id); #expect(runtime.ui.tipNote == nil) // once per note
    var saved: [String] = []
    for _ in 0..<1000 { saved = AppSettings(dir: dir).value.tipHeadphonesNotes; if saved == [id] { break }; try await Task.sleep(for: .milliseconds(2)) }
    #expect(saved == [id]) // "gone" is no draft, so it was dropped when the draft saw the tip
    let relaunched = try AppRuntime(dir: dir)
    relaunched.tipAppeared(id); #expect(relaunched.ui.tipNote == nil)
}

// The controls' warnings and the muted microphone are plain and the Mac's own: no device, disk or Windows. Each source's
// warning names that source, the microphone or the computer's sound, and never the other one.
// spec: recording R25 R41
@MainActor @Test func theControlsWarningsArePlainAndTheMacsOwn() {
    for source in CaptureSource.allCases {
        let own = source == .microphone ? ["microphone", "микрофон"] : ["computer", "компьютер"]
        let other = source == .microphone ? ["computer", "компьютер"] : ["microphone", "микрофон"]
        for warning in CaptureWarning.allCases {
            let text = warningText(warning, source: source)
            #expect(own.contains { text.localizedCaseInsensitiveContains($0) } && !other.contains { text.localizedCaseInsensitiveContains($0) },
                    "\(source) \(warning): \(text)")
        }
    }
    let texts = CaptureSource.allCases.flatMap { source in CaptureWarning.allCases.map { warningText($0, source: source) } } + [S.captureMicMuted()]
    for text in texts {
        #expect(["device", "disk", "Windows", "устройств", "диск"].allSatisfy { !text.localizedCaseInsensitiveContains($0) }, "\(text)")
    }
}

// A choice saved after a failed one clears the failure's notice.
// spec: recording R28 R41
@MainActor @Test func aChoiceSavedAfterAFailedOneClearsItsNotice() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.root.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.root.path) }
    await runtime.choose { $0.recordCallSound = false }
    #expect(runtime.recording.notice == .choiceNotSaved && runtime.appSettings.value.recordCallSound)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.root.path)
    await runtime.choose { $0.recordCallSound = false }
    #expect(runtime.recording.notice == nil && !runtime.appSettings.value.recordCallSound)
}

/// Holds the first settings write until released (or for two seconds, so a blocked main thread fails the test rather
/// than hangs it), and fails the writes asked to fail.
final class FlushGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var released = false, holding = false, held = false, failing = false
    var isHolding: Bool { condition.withLock { holding } }
    func write(_ data: Data, _ url: URL) throws {
        condition.lock()
        if !held {
            held = true; holding = true
            let deadline = Date(timeIntervalSinceNow: 2)
            while !released && condition.wait(until: deadline) {}
            holding = false
        }
        let fail = failing
        condition.unlock()
        if fail { throw POSIXError(.EIO) }
        try writeAtomic(data, to: url)
    }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
    func fail(_ on: Bool) { condition.withLock { failing = on } }
}

// Every settings save runs on one worker off the main actor, in order: while a background save is held in its flush,
// the main actor runs on, and a change of the user's waits its turn and is not taken before it is saved; then both are
// saved, in order; a save that fails changes nothing.
// spec: recording R28
@MainActor @Test(.timeLimit(.minutes(1))) func settingsSavesRunOffTheMainActorInOrder() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let gate = FlushGate(); defer { gate.release() }
    let settings = AppSettings(dir: dir, write: { try gate.write($0, $1) })
    settings.keep { $0.tipHeadphonesNotes = ["a"] }
    while !gate.isHolding { try await Task.sleep(for: .milliseconds(2)) }
    let started = ContinuousClock.now
    let user = Task { try await settings.update { $0.recordCallSound = false } }
    try await Task.sleep(for: .milliseconds(50)) // the main actor runs while the flush is held
    #expect(started.duration(to: .now) < .milliseconds(1000))
    #expect(settings.value.recordCallSound) // not taken before it is saved
    gate.release()
    try await user.value
    let saved = AppSettings(dir: dir).value
    #expect(saved.tipHeadphonesNotes == ["a"] && !saved.recordCallSound && !settings.value.recordCallSound)
    gate.fail(true)
    await #expect(throws: POSIXError.self) { try await settings.update { $0.launchAtLoginRegistered = true } }
    #expect(!settings.value.launchAtLoginRegistered && !AppSettings(dir: dir).value.launchAtLoginRegistered)
}

// recording R28: Quit waits for a settings change a click started to be saved and applied, then lets Delia go
@MainActor @Test(.timeLimit(.minutes(1))) func quitWaitsForASettingsChangeToBeSavedAndApplied() async throws {
    let dir = try launchedBefore(tempDir()); defer { try? FileManager.default.removeItem(at: dir.root) }
    let held = Mutex(false), release = DispatchSemaphore(value: 0)
    // The settings file's write is held on its worker, as a slow disk would hold it.
    let runtime = try AppRuntime(dir: dir, settingsWrite: { data, url in
        held.withLock { $0 = true }; release.wait(); try writeAtomic(data, to: url)
    })
    #expect(!quitMustWait(runtime))
    runtime.settingsWork.run { await runtime.choose { $0.recordCallSound = false } } // the switch, as Settings starts it
    #expect(quitMustWait(runtime))
    var finished = false
    let quitting = Task { let allowed = await settleBeforeQuit(runtime: runtime) { Issue.record("asked about My notes"); return .quitAnyway }; finished = true; return allowed }
    while !held.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(!finished) // Quit waits while the change is being saved
    release.signal()
    #expect(await quitting.value && finished)
    let saved = try JSONDecoder().decode(MacSettings.self, from: Data(contentsOf: dir.root.appending(path: "settings.json")))
    #expect(!saved.recordCallSound && !runtime.appSettings.value.recordCallSound && !runtime.recording.recordsCallSound() && !quitMustWait(runtime))
}

// The engine, each engine's address and AI, and the default template round-trip; a file without them reads with none, and
// one that holds them in another shape reads as none, never set aside.
// spec: summary R12 R20
@MainActor @Test func theSummarySettingsRoundTripAndAnOlderFileReads() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data(#"{"launchAtLoginRegistered": true, "version": 1}"#.utf8).write(to: file)
    let older = AppSettings(dir: dir)
    #expect(older.value.summaryEngine == nil && older.value.summaryEngines.isEmpty && older.value.summaryTemplate == nil)
    try await older.update {
        $0.summaryEngine = "ollama"; $0.summaryTemplate = "custom-2"
        $0.summaryEngines = ["ollama": EngineSetting(baseUrl: "http://localhost:11434/v1", model: "llama3"), "anthropic": EngineSetting(model: "claude-opus-5-5")]
    }
    let again = AppSettings(dir: dir).value
    #expect(again == older.value && again.summaryEngines["anthropic"]?.baseUrl == nil && again.launchAtLoginRegistered)
    try Data(#"{"version": 1, "launchAtLoginRegistered": false, "summaryEngine": 7, "summaryEngines": "x", "summaryTemplate": ["general"]}"#.utf8).write(to: file)
    let odd = AppSettings(dir: dir).value
    #expect(odd.summaryEngine == nil && odd.summaryEngines.isEmpty && odd.summaryTemplate == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path + ".bad"))
}

/// What `settings.json` in `dir` holds as the AI apps switch, nil for none.
private func savedSwitch(_ dir: DataDir) -> Bool? {
    (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.root.appending(path: "settings.json"))) as? [String: Any])?["mcpServer"] as? Bool
}

// "Let AI apps read my calls" is on at a first launch and in a file written before it (owner, 2026-11-19), saved so at
// once, and off once saved off; one that cannot be saved changes nothing.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func theAiAppsSwitchIsOnUntilTurnedOff() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    #expect(AppSettings(dir: dir).value.mcpServer)
    try await waitUntil { savedSwitch(dir) == true }
    try Data(#"{"version": 1, "launchAtLoginRegistered": true}"#.utf8).write(to: file)
    let older = AppSettings(dir: dir)
    #expect(older.value.mcpServer && older.value.launchAtLoginRegistered)
    try await waitUntil { savedSwitch(dir) == true }
    let held = AppSettings(dir: dir, write: { _, _ in throw POSIXError(.EIO) })
    await #expect(throws: POSIXError.self) { try await held.update { $0.mcpServer = false } }
    #expect(held.value.mcpServer && AppSettings(dir: dir).value.mcpServer)
    try await older.update { $0.mcpServer = false }
    #expect(!AppSettings(dir: dir).value.mcpServer && savedSwitch(dir) == false)
}

// The helper takes only a saved true: nothing before the first launch, on once it saved the default, as Settings saves
// it after; and after a bad file, off for both until the user turns it on.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func theHelperReadsTheSwitchAsSettingsSavedIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    #expect(!mcpServerOn(root: dir.root))
    let settings = AppSettings(dir: dir)
    try await waitUntil { mcpServerOn(root: dir.root) }
    try await settings.update { $0.mcpServer = false }
    #expect(!mcpServerOn(root: dir.root))
    try await settings.update { $0.mcpServer = true }
    #expect(mcpServerOn(root: dir.root))
    try Data("{".utf8).write(to: dir.root.appending(path: "settings.json"))
    let recovered = AppSettings(dir: dir)
    #expect(!recovered.value.mcpServer && !mcpServerOn(root: dir.root))
    try await recovered.update { $0.welcomed = true }
    #expect(!mcpServerOn(root: dir.root) && savedSwitch(dir) == false)
}

// A first launch, or a file from before the switch, whose save of it fails shows it off, as the helper reads it, so
// turning it on is a real save that can fail and say so.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aSwitchThatCannotBeSavedAtLaunchShowsAsTheHelperReadsIt() async throws {
    for older in [false, true] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        if older { try Data(#"{"version": 1, "launchAtLoginRegistered": true}"#.utf8).write(to: dir.root.appending(path: "settings.json")) }
        let failing = AppSettings(dir: dir, write: { _, _ in throw POSIXError(.EIO) })
        try await waitUntil { !failing.value.mcpServer }
        await #expect(throws: POSIXError.self) { try await failing.update { $0.mcpServer = true } }
        #expect(!failing.value.mcpServer && !mcpServerOn(root: dir.root), "\(older)")
    }
}

// A switch of another shape reads as off, and the file is never set aside.
// spec: mcp R1
@MainActor @Test func aSwitchOfAnotherShapeIsOffAndTheFileStays() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    for odd in [#""yes""#, "1", "null", "[true]", #"{"on": true}"#] {
        try Data(#"{"version": 1, "launchAtLoginRegistered": true, "mcpServer": \#(odd)}"#.utf8).write(to: file)
        let read = AppSettings(dir: dir)
        #expect(!read.value.mcpServer && read.value.launchAtLoginRegistered && read.writable, "\(odd)")
        #expect(!FileManager.default.fileExists(atPath: file.path + ".bad"), "\(odd)")
    }
}

/// Engine `id`'s switch as the settings read it, as a value a test compares.
private func auto(_ settings: MacSettings, _ id: String) -> AutoChoice? { settings.autoChoice(id).map { AutoChoice(host: $0.host, on: $0.on) } }
/// `summaryAuto` as `settings.json` in `dir` holds it, parsed.
private func savedAuto(_ dir: DataDir) throws -> NSDictionary? {
    (try JSONSerialization.jsonObject(with: Data(contentsOf: dir.root.appending(path: "settings.json"))) as? NSDictionary)?["summaryAuto"] as? NSDictionary
}

// spec: summary R25: each engine's switch is saved by its id with the host it was set for, null for Apple's model, and read
// back as saved
@MainActor @Test func theSwitchIsSavedByEngineAndReadBack() async throws {
    let dir = try launchedBefore(tempDir()); defer { try? FileManager.default.removeItem(at: dir.root) }
    let settings = AppSettings(dir: dir)
    #expect(settings.value.summaryAuto.isEmpty && settings.value.autoChoice("apple") == nil)
    try await settings.update { $0.setAuto("apple", AutoChoice(host: nil, on: false)); $0.setAuto("openai", AutoChoice(host: "api.openai.com", on: true)) }
    let again = AppSettings(dir: dir).value
    var saved = settings.value; saved.summaryEngine = "apple" // an entry of Apple's model with no engine reads as Apple's model chosen
    #expect(again == saved)
    #expect(auto(again, "apple") == AutoChoice(host: nil, on: false) && auto(again, "openai") == AutoChoice(host: "api.openai.com", on: true))
    #expect(try savedAuto(dir) == ["apple": ["host": NSNull(), "on": false], "openai": ["host": "api.openai.com", "on": true]] as NSDictionary)
}

// spec: summary R25: an entry of another shape is kept as the value it parsed to through a save of something else and a
// relaunch, and the valid entries beside it stay, an off among them
@MainActor @Test func aMixedDictionaryKeepsItsValidOffAndItsUnknownEntryThroughAnUnrelatedSaveAndARelaunch() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    let entries = #"{"apple": {"host": null, "on": false}, "ollama": {"on": "yes", "host": 7, "later": [1, 2.5, null, {"x": true}, "é"]}, "lmstudio": 3}"#
    try Data(#"{"version": 1, "launchAtLoginRegistered": false, "mcpServer": true, "summaryAuto": \#(entries)}"#.utf8).write(to: file)
    let settings = AppSettings(dir: dir)
    #expect(auto(settings.value, "apple") == AutoChoice(host: nil, on: false))
    try await settings.update { $0.hideFillers = false }
    let relaunched = AppSettings(dir: dir)
    #expect(relaunched.value == settings.value && !relaunched.value.hideFillers)
    try await relaunched.update { $0.welcomed = true }
    let expected = try JSONSerialization.jsonObject(with: Data(entries.utf8)) as? NSDictionary
    #expect(try savedAuto(dir) == expected && auto(relaunched.value, "apple") == AutoChoice(host: nil, on: false))
    #expect(!FileManager.default.fileExists(atPath: file.path + ".bad"))
}

// spec: summary R25: the switch set for an engine whose entry has another shape replaces it with a valid one
@MainActor @Test func theSwitchReplacesAnEntryOfAnotherShape() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    try Data(#"{"version": 1, "launchAtLoginRegistered": false, "mcpServer": true, "summaryAuto": {"ollama": {"on": 1}}}"#.utf8)
        .write(to: dir.root.appending(path: "settings.json"))
    let settings = AppSettings(dir: dir)
    #expect(auto(settings.value, "ollama") == AutoChoice(host: nil, on: false))
    try await settings.update { $0.setAuto("ollama", AutoChoice(host: "localhost", on: true)) }
    #expect(auto(settings.value, "ollama") == AutoChoice(host: "localhost", on: true))
    #expect(try savedAuto(dir) == ["ollama": ["host": "localhost", "on": true]] as NSDictionary)
    #expect(AppSettings(dir: dir).value == settings.value)
}

// spec: summary R25: an entry that cannot be read counts as off for its engine, never as on, Apple's model too
@MainActor @Test func anEntryThatCannotBeReadCountsAsOff() async throws {
    for odd in [#"{"on": "true"}"#, #"{"host": null}"#, #"{"host": null, "on": true, "x": 1}"#, #"{"host": 3, "on": true}"#, "null", "true", "[]"] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        try Data(#"{"version": 1, "launchAtLoginRegistered": false, "mcpServer": true, "summaryAuto": {"apple": \#(odd)}}"#.utf8)
            .write(to: dir.root.appending(path: "settings.json"))
        let settings = AppSettings(dir: dir).value
        #expect(auto(settings, "apple") == AutoChoice(host: nil, on: false), "\(odd)")
        #expect(!autoOn(onThisMac: true, host: nil, chosen: settings.autoChoice("apple")), "\(odd)")
    }
}

// spec: summary R12 R25: before On this Mac was the default, choosing Apple Intelligence, as Remove did, saved no engine but Apple's
// entry, so a file with that entry, on, off or of another shape, and no engine reads as Apple's model chosen, saved with the next
// save; one with no such entry has nothing chosen, and an engine chosen stays
@MainActor @Test func anEntryOfApplesModelWithNoEngineReadsAsItsChoice() async throws {
    func read(_ fields: String) throws -> (AppSettings, DataDir) {
        let dir = try tempDir()
        try Data("{\"version\": 1, \"launchAtLoginRegistered\": false, \"mcpServer\": true\(fields)}".utf8).write(to: dir.root.appending(path: "settings.json"))
        return (AppSettings(dir: dir), dir)
    }
    let entries = [#"{"host": null, "on": true}"#, #"{"host": null, "on": false}"#, "3"]
    for fields in entries.flatMap({ [#", "summaryAuto": {"apple": \#($0)}"#, #", "summaryEngine": null, "summaryAuto": {"delia": {"host": null, "on": true}, "apple": \#($0)}"#] }) {
        let (settings, dir) = try read(fields); defer { try? FileManager.default.removeItem(at: dir.root) }
        #expect(settings.value.summaryEngine == "apple", "\(fields)")
        try await settings.update { $0.welcomed = true }
        #expect(try savedSettings(dir)["summaryEngine"] as? String == "apple", "\(fields)")
    }
    // A file an earlier version wrote after it had set one aside: what that one held is unknown.
    let (lost, lostDir) = try read(#", "retentionUnknown": true"#); defer { try? FileManager.default.removeItem(at: lostDir.root) }
    #expect(lost.value.summaryEngine == "apple")
    for (fields, engine) in [("", nil), (#", "summaryAuto": {"delia": {"host": null, "on": false}}"#, nil),
                             (#", "summaryEngine": "openai", "summaryAuto": {"apple": {"host": null, "on": true}}"#, "openai")] as [(String, String?)] {
        let (other, dir) = try read(fields); defer { try? FileManager.default.removeItem(at: dir.root) }
        #expect(other.value.summaryEngine == engine, "\(fields)")
    }
}

/// `settings.json` in `dir`, parsed.
private func savedSettings(_ dir: DataDir) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: dir.root.appending(path: "settings.json"))) as? [String: Any])
}

// spec: summary R24: a settings file without `summaryAutoWaiting` reads as none and is written back with its other fields as
// they were and still none; a list is kept in its order across a relaunch, none is written once it is empty, and a value of
// another shape reads as none, never a file set aside
@MainActor @Test func theNotesAppleStillOwesAreKeptInOrderAndAnOlderFileReadsAsNone() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data(#"{"version": 1, "launchAtLoginRegistered": true, "mcpServer": true, "hideFillers": false, "summaryTemplate": "standup"}"#.utf8).write(to: file)
    let older = AppSettings(dir: dir)
    #expect(older.value.summaryAutoWaiting.isEmpty)
    try await older.update { $0.welcomed = true }
    var saved = try savedSettings(dir)
    #expect(saved["summaryAutoWaiting"] == nil && saved["launchAtLoginRegistered"] as? Bool == true && saved["mcpServer"] as? Bool == true)
    #expect(saved["hideFillers"] as? Bool == false && saved["summaryTemplate"] as? String == "standup" && saved["welcomed"] as? Bool == true)
    try await older.update { $0.summaryAutoWaiting = ["note-b", "note-a"] }
    #expect(try savedSettings(dir)["summaryAutoWaiting"] as? [String] == ["note-b", "note-a"])
    let relaunched = AppSettings(dir: dir)
    #expect(relaunched.value == older.value && relaunched.value.summaryAutoWaiting == ["note-b", "note-a"])
    try await relaunched.update { $0.summaryAutoWaiting = [] }
    saved = try savedSettings(dir)
    #expect(saved["summaryAutoWaiting"] == nil && saved["welcomed"] as? Bool == true)
    for odd in [#""note-a""#, "7", #"{"a": 1}"#, "null"] {
        try Data(#"{"version": 1, "launchAtLoginRegistered": false, "summaryAutoWaiting": \#(odd)}"#.utf8).write(to: file)
        let read = AppSettings(dir: dir)
        #expect(read.value.summaryAutoWaiting.isEmpty && read.writable, "\(odd)")
        #expect(!FileManager.default.fileExists(atPath: file.path + ".bad"), "\(odd)")
    }
}
