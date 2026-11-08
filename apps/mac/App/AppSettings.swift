// The Mac app's own settings file, `settings.json` in the data folder (recording R28 for its save-before-take rule).

import DeliaStore
import Foundation
import Observation
import os

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "settings")

struct MacSettings: Codable, Equatable, Sendable {
    var version = 1
    var recordShortcut: Shortcut?
    var launchAtLoginRegistered = false
    /// The chosen microphone, nil for Automatic, and whether the call's sound is recorded (recording R41).
    var microphone: ChosenMicrophone?
    var recordCallSound = true
    var tipHeadphonesDismissed = false
    /// The notes that have shown the headphones tip, kept only while they are drafts or being recorded (recording R41).
    var tipHeadphonesNotes: [String] = []
    init() {}
    private enum CodingKeys: String, CodingKey {
        case version, recordShortcut, launchAtLoginRegistered, microphone, recordCallSound, tipHeadphonesDismissed, tipHeadphonesNotes
    }
    // A file from before a key existed keeps its other values and takes that key's default.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        recordShortcut = try c.decodeIfPresent(Shortcut.self, forKey: .recordShortcut)
        launchAtLoginRegistered = try c.decode(Bool.self, forKey: .launchAtLoginRegistered)
        microphone = try c.decodeIfPresent(ChosenMicrophone.self, forKey: .microphone)
        recordCallSound = try c.decodeIfPresent(Bool.self, forKey: .recordCallSound) ?? true
        tipHeadphonesDismissed = try c.decodeIfPresent(Bool.self, forKey: .tipHeadphonesDismissed) ?? false
        tipHeadphonesNotes = try c.decodeIfPresent([String].self, forKey: .tipHeadphonesNotes) ?? []
    }
    // Automatic is written as `"microphone": null`.
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(recordShortcut, forKey: .recordShortcut)
        try c.encode(launchAtLoginRegistered, forKey: .launchAtLoginRegistered)
        try c.encode(microphone, forKey: .microphone)
        try c.encode(recordCallSound, forKey: .recordCallSound)
        try c.encode(tipHeadphonesDismissed, forKey: .tipHeadphonesDismissed)
        try c.encode(tipHeadphonesNotes, forKey: .tipHeadphonesNotes)
    }
}

@MainActor @Observable final class AppSettings {
    private(set) var value: MacSettings
    private let file: URL
    private let writable: Bool
    private let disk = SettingsDisk()
    private var sequence = 0

    /// A missing file is the defaults. An invalid one is renamed `.bad` and the defaults apply. One that cannot be
    /// read, or an invalid one that cannot be renamed, is left alone; the defaults apply and saves are refused for
    /// this launch (R28).
    init(dir: DataDir) {
        file = dir.root.appending(path: "settings.json")
        var loaded = MacSettings(), writable = true
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let data = try Data(contentsOf: file)
                do {
                    let parsed = try JSONDecoder().decode(MacSettings.self, from: data)
                    guard parsed.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
                    loaded = parsed
                } catch {
                    log.error("settings-invalid")
                    // An original that could not be set aside must never be overwritten.
                    if rename(file.path, file.path + ".bad") != 0 {
                        let code = errno
                        log.error("settings-quarantine \(code, privacy: .public)")
                        writable = false
                    }
                }
            } catch {
                log.error("settings-unreadable \((error as NSError).code, privacy: .public)")
                writable = false
            }
        }
        value = loaded; self.writable = writable
    }
    /// Saved before it is taken; a failed save leaves the setting as it was.
    func update(_ change: (inout MacSettings) -> Void) throws {
        var next = value; change(&next)
        guard next != value else { return }
        guard writable else { throw CocoaError(.fileWriteNoPermission) }
        sequence += 1
        try disk.write(next, sequence: sequence, to: file)
        value = next
    }
    /// Delia's own bookkeeping, not the user's choice: taken at once and saved off the main thread; a save that fails is
    /// logged, and the next save writes it.
    func keep(_ change: (inout MacSettings) -> Void) {
        var next = value; change(&next)
        guard next != value else { return }
        value = next
        guard writable else { return }
        sequence += 1
        let disk = disk, file = file, sequence = sequence
        Task.detached(priority: .utility) {
            do { try disk.write(next, sequence: sequence, to: file) } catch { log.error("settings-keep-failed") }
        }
    }
}

/// The file's writes, one at a time and never older than the last one written, so a save off the main thread never
/// puts back a value a later save replaced.
private final class SettingsDisk: @unchecked Sendable {
    private let lock = NSLock()
    private var written = 0
    func write(_ settings: MacSettings, sequence: Int, to file: URL) throws {
        try lock.withLock {
            guard sequence > written else { return }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try writeAtomic(try encoder.encode(settings) + Data("\n".utf8), to: file)
            written = sequence
        }
    }
}
