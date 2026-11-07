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
    init() {}
    private enum CodingKeys: String, CodingKey {
        case version, recordShortcut, launchAtLoginRegistered, microphone, recordCallSound, tipHeadphonesDismissed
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
    }
}

@MainActor @Observable final class AppSettings {
    private(set) var value: MacSettings
    private let file: URL
    private let writable: Bool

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
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try writeAtomic(try encoder.encode(next) + Data("\n".utf8), to: file)
        value = next
    }
}
