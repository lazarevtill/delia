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
