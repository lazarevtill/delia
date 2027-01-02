// The Mac app's own settings file, `settings.json` in the data folder (recording R28 for its save-before-take rule).

import DeliaCore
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
    /// The user finished the welcome screen by opening assistant setup or skipping it (setup R13).
    var welcomed = false
    /// "Detect meetings" and "Record meetings automatically" (detection R6).
    var detectMeetings = true
    var recordMeetings = false
    /// "Show a notification when notes are ready" (recording R44).
    var readyNotification = true
    var fastSpeakers = false
    /// "Hide filler words in transcripts" (fillers R2).
    var hideFillers = true
    /// The most audio kept in gigabytes and the days a ready note's audio is kept, nil for `audioRetentionBytes` and for
    /// no limit (recording R43); a value Settings does not offer counts as nil (`retentionLimits`).
    var audioBudgetGb: Int?
    var keepAudioDays: Int?
    /// Keep up to's No limit, the Mac's own, by which the budget sweeps nothing; `audioBudgetGb` is nil beside it (recording R43).
    var audioBudgetUnlimited = false
    /// The folder each recorded call's audio is also saved to, as a bookmark of it, nil for none (recording R47).
    var audioCopyFolder: Data?
    /// The notes whose copy is owed, in the order asked for, kept across a quit or a crash; written only while there is one (R47).
    var audioCopiesOwed: [String] = []
    /// This install's mark in the names of its unfinished copies, saved with the first folder chosen (R47).
    var audioCopyWriter: String?
    /// A file that could not be read was set aside, so the audio choices it held are unknown: nothing is swept until the
    /// user saves them again in Settings (recording R43). Written at once, and taken again from a set-aside file with no
    /// `settings.json` beside it, so a later launch keeps it also when that write failed.
    var retentionUnknown = false
    /// The webhook's format, nil for JSON (webhook R1); never its address, which only the Keychain holds.
    var webhookFormat: WebhookFormat?
    /// "Update Delia automatically" (updates R5).
    var autoUpdate = true
    /// The engine summaries are written by, nil until one is chosen: On this Mac where it is listed, else Apple's on-device model
    /// (summary R12, `SummaryEngines`).
    var summaryEngine: String?
    /// Each server engine's address and AI as the user set them, by its id; one not set is the config's (summary R12).
    var summaryEngines: [String: EngineSetting] = [:]
    /// The default template, nil for the first built in (summary R20).
    var summaryTemplate: String?
    /// "Let AI apps read my calls" starts off. The helper requires a saved true (mcp R1, R2).
    var mcpServer = false
    /// Whether each engine writes a ready note's summary by itself, by its id, Apple's model as `apple`, with the host its
    /// address had when it was set (summary R25); an engine with no entry takes the default of `autoOn`.
    private(set) var summaryAuto: [String: AutoChoice] = [:]
    /// The entries of `summaryAuto` this version cannot read, as the JSON they parsed to: written back with that value through
    /// every save and off for their engine, until `setAuto` replaces one.
    private(set) var summaryAutoHeld: [String: HeldJSON] = [:]
    /// The ready notes Apple's model or On this Mac still owes an automatic summary, in their queue order, kept across a quit; written only
    /// while there is one (summary R24, `SummaryAuto`).
    var summaryAutoWaiting: [String] = []
    init() {}
    /// R25: engine `id`'s entry: its host and switch, off for an entry this version cannot read, nil for none.
    func autoChoice(_ id: String) -> (host: String?, on: Bool)? {
        if let choice = summaryAuto[id] { return (choice.host, choice.on) }
        return summaryAutoHeld[id] == nil ? nil : (nil, false)
    }
    /// R25: engine `id`'s entry set, replacing one of another shape.
    mutating func setAuto(_ id: String, _ choice: AutoChoice) { summaryAuto[id] = choice; summaryAutoHeld[id] = nil }
    private enum CodingKeys: String, CodingKey {
        case version, recordShortcut, launchAtLoginRegistered, microphone, recordCallSound, tipHeadphonesDismissed, tipHeadphonesNotes, welcomed
        case detectMeetings, recordMeetings, readyNotification, fastSpeakers, hideFillers, audioBudgetGb, keepAudioDays, audioBudgetUnlimited, audioCopyFolder, audioCopiesOwed, audioCopyWriter, retentionUnknown, webhookFormat
        case autoUpdate, summaryEngine, summaryEngines, summaryTemplate, mcpServer, summaryAuto, summaryAutoWaiting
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
        welcomed = try c.decodeIfPresent(Bool.self, forKey: .welcomed) ?? false
        detectMeetings = try c.decodeIfPresent(Bool.self, forKey: .detectMeetings) ?? true
        recordMeetings = try c.decodeIfPresent(Bool.self, forKey: .recordMeetings) ?? false
        fastSpeakers = try c.decodeIfPresent(Bool.self, forKey: .fastSpeakers) ?? false
        readyNotification = try c.decodeIfPresent(Bool.self, forKey: .readyNotification) ?? true
        hideFillers = try c.decodeIfPresent(Bool.self, forKey: .hideFillers) ?? true
        // Not a whole number this version reads: the default, as on Windows, never a file set aside.
        audioBudgetGb = (try? c.decodeIfPresent(Int.self, forKey: .audioBudgetGb)) ?? nil
        keepAudioDays = (try? c.decodeIfPresent(Int.self, forKey: .keepAudioDays)) ?? nil
        audioBudgetUnlimited = (try? c.decodeIfPresent(Bool.self, forKey: .audioBudgetUnlimited)) ?? false
        audioCopyFolder = (try? c.decodeIfPresent(Data.self, forKey: .audioCopyFolder)) ?? nil
        audioCopiesOwed = (try? c.decodeIfPresent([String].self, forKey: .audioCopiesOwed)) ?? []
        audioCopyWriter = (try? c.decodeIfPresent(String.self, forKey: .audioCopyWriter)) ?? nil
        retentionUnknown = try c.decodeIfPresent(Bool.self, forKey: .retentionUnknown) ?? false
        // A format this version does not know is JSON, never a file set aside.
        webhookFormat = (try? c.decodeIfPresent(WebhookFormat.self, forKey: .webhookFormat)) ?? nil
        autoUpdate = try c.decodeIfPresent(Bool.self, forKey: .autoUpdate) ?? true
        // A value of another shape is the default, never a file set aside.
        summaryEngine = (try? c.decodeIfPresent(String.self, forKey: .summaryEngine)) ?? nil
        summaryEngines = (try? c.decodeIfPresent([String: EngineSetting].self, forKey: .summaryEngines)) ?? [:]
        summaryTemplate = (try? c.decodeIfPresent(String.self, forKey: .summaryTemplate)) ?? nil
        // Off when absent or invalid; preserve an explicitly saved Boolean, without setting the file aside.
        mcpServer = (try? c.decode(Bool.self, forKey: .mcpServer)) ?? false
        // Entry by entry: one of another shape is held as it parsed, never read as on; a value that is no object is none.
        for (id, value) in (try? c.decodeIfPresent([String: HeldJSON].self, forKey: .summaryAuto)) ?? [:] {
            if let choice = AutoChoice(value) { summaryAuto[id] = choice } else { summaryAutoHeld[id] = value }
        }
        // A value of another shape is none, never a file set aside.
        summaryAutoWaiting = (try? c.decodeIfPresent([String].self, forKey: .summaryAutoWaiting)) ?? []
        // R12: before On this Mac was the default, choosing Apple Intelligence, as Remove did, saved no engine but Apple's entry, and
        // so did its switch: a file with that entry and no engine keeps Apple's model, saved with the next save.
        if summaryEngine == nil, autoChoice(SummaryEngines.apple) != nil { summaryEngine = SummaryEngines.apple }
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
        try c.encode(welcomed, forKey: .welcomed)
        try c.encode(detectMeetings, forKey: .detectMeetings)
        try c.encode(recordMeetings, forKey: .recordMeetings)
        try c.encode(fastSpeakers, forKey: .fastSpeakers)
        try c.encode(readyNotification, forKey: .readyNotification)
        try c.encode(hideFillers, forKey: .hideFillers)
        try c.encode(audioBudgetGb, forKey: .audioBudgetGb)
        try c.encode(keepAudioDays, forKey: .keepAudioDays)
        if audioBudgetUnlimited { try c.encode(audioBudgetUnlimited, forKey: .audioBudgetUnlimited) }
        try c.encodeIfPresent(audioCopyFolder, forKey: .audioCopyFolder)
        if !audioCopiesOwed.isEmpty { try c.encode(audioCopiesOwed, forKey: .audioCopiesOwed) }
        try c.encodeIfPresent(audioCopyWriter, forKey: .audioCopyWriter)
        if retentionUnknown { try c.encode(retentionUnknown, forKey: .retentionUnknown) }
        try c.encode(webhookFormat, forKey: .webhookFormat)
        try c.encode(autoUpdate, forKey: .autoUpdate)
        try c.encode(summaryEngine, forKey: .summaryEngine)
        try c.encode(summaryEngines, forKey: .summaryEngines)
        try c.encode(summaryTemplate, forKey: .summaryTemplate)
        try c.encode(mcpServer, forKey: .mcpServer)
        try c.encode(summaryAutoHeld.merging(summaryAuto.mapValues(\.json)) { $1 }, forKey: .summaryAuto)
        if !summaryAutoWaiting.isEmpty { try c.encode(summaryAutoWaiting, forKey: .summaryAutoWaiting) }
    }
}

/// R25: whether an engine writes a ready note's summary by itself, and the host its saved address had when that was set;
/// written as `{"host": <string or null>, "on": <bool>}`.
struct AutoChoice: Codable, Equatable, Sendable {
    var host: String?
    var on: Bool
    init(host: String?, on: Bool) { self.host = host; self.on = on }
    /// The entry `value` is, when it has exactly that shape.
    init?(_ value: HeldJSON) {
        guard case .object(let fields) = value, Set(fields.keys) == ["host", "on"], case .bool(let on)? = fields["on"] else { return nil }
        switch fields["host"] {
        case .string(let host)?: self.host = host
        case .null?: host = nil
        default: return nil
        }
        self.on = on
    }
    var json: HeldJSON { .object(["host": host.map(HeldJSON.string) ?? .null, "on": .bool(on)]) }
}

/// A JSON value as it parsed, so a setting this version cannot read is written back meaning the same.
enum HeldJSON: Codable, Equatable, Sendable {
    case null, bool(Bool), int(Int64), number(Double), string(String), list([HeldJSON]), object([String: HeldJSON])
    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Int64.self) { self = .int(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode([HeldJSON].self) { self = .list(value) }
        else { self = .object(try c.decode([String: HeldJSON].self)) }
    }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .int(let value): try c.encode(value)
        case .number(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .list(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }
}

/// A server engine's address and AI as the user set them; nil is the config's (summary R12).
struct EngineSetting: Codable, Equatable, Sendable {
    var baseUrl: String?
    var model: String?
}

@MainActor @Observable final class AppSettings {
    private(set) var value: MacSettings
    private let file: URL
    /// False while `settings.json` could not be read, or set aside, at launch: saves are refused, and no audio is swept,
    /// as the choices it holds may keep more than the defaults (recording R43).
    let writable: Bool
    /// Every save runs on this one worker, off the main actor; the main actor never waits on the file.
    private let disk: SettingsDisk
    /// Saves take turns, in the order they were asked for, each starting from the setting the one before left.
    private var saving = false
    private var turns: [CheckedContinuation<Void, Never>] = []
    /// The saves `keep` asked for that have not ended, so Quit waits for them.
    @ObservationIgnored private var keeps: [UUID: Task<Void, Never>] = [:]
    /// Whether a save `keep` asked for has not ended yet.
    var keeping: Bool { !keeps.isEmpty }
    /// Told each saved setting the moment it is taken, on the main actor, before `update` returns (detection R6).
    @ObservationIgnored var saved: @MainActor (MacSettings) -> Void = { _ in }
    /// Invalidate the old input's probe before detection reads the new settings.
    @ObservationIgnored var microphoneChanged: (@MainActor () -> Void)?

    /// A missing file is the defaults. An invalid one is renamed `.bad` and the defaults apply. One that cannot be
    /// read, or an invalid one that cannot be renamed, is left alone; the defaults apply and saves are refused for
    /// this launch (R28). After such a file, the AI apps switch is off until the user turns it on; a first launch, or a
    /// file from before the switch, saves it off, its default, so the helper, which takes only a saved `true`, reads it
    /// (mcp R1). `write` is `writeAtomic` unless a test holds it.
    init(dir: DataDir, write: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) }) {
        file = dir.root.appending(path: "settings.json")
        disk = SettingsDisk(write: write)
        var loaded = MacSettings(), writable = true, saveSwitch = false
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let data = try Data(contentsOf: file)
                do {
                    let parsed = try JSONDecoder().decode(MacSettings.self, from: data)
                    guard parsed.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
                    loaded = parsed
                    saveSwitch = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["mcpServer"] == nil
                } catch {
                    log.error("settings-invalid")
                    loaded.mcpServer = false
                    // An original that could not be set aside must never be overwritten.
                    if rename(file.path, file.path + ".bad") != 0 {
                        let code = errno
                        log.error("settings-quarantine \(code, privacy: .public)")
                        writable = false
                    } else {
                        loaded.retentionUnknown = true
                    }
                }
            } catch {
                log.error("settings-unreadable \((error as NSError).code, privacy: .public)")
                writable = false; loaded.mcpServer = false
            }
        } else if FileManager.default.fileExists(atPath: file.path + ".bad") {
            // A file was set aside and the save saying so never landed, as when it failed or Delia quit first: its audio
            // choices are still unknown. With neither file, this is a first launch, and the defaults hold.
            loaded.retentionUnknown = true; loaded.mcpServer = false
        } else {
            saveSwitch = true
        }
        // Which engine a lost file held is unknown, On this Mac's removal included, so none of its download starts unasked: Apple's
        // model until the user chooses (summary R12, R30).
        if loaded.summaryEngine == nil, loaded.retentionUnknown || !writable { loaded.summaryEngine = SummaryEngines.apple }
        value = loaded; self.writable = writable
        // Before any sweep can read it: the defaults with the audio choices unknown, so no later launch sweeps by the
        // defaults a broken file never chose.
        if loaded.retentionUnknown || saveSwitch {
            Task {
                await turn(); defer { done() }
                do { try await disk.write(value, to: file) } catch {
                    log.error("settings-keep-failed")
                    // Unsaved, the switch is what the helper reads, so turning it on is a real save that can fail.
                    value.mcpServer = mcpServerOn(root: file.deletingLastPathComponent())
                }
            }
        }
    }
    private func turn() async {
        if !saving { saving = true; return }
        await withCheckedContinuation { turns.append($0) }
    }
    private func done() { if turns.isEmpty { saving = false } else { turns.removeFirst().resume() } }
    /// Saved before it is taken, in its turn, on the settings worker: the caller awaits it, and a failed save leaves the
    /// setting as it was.
    func update(forceSave: Bool = false, _ change: (inout MacSettings) -> Void) async throws {
        await turn(); defer { done() }
        var next = value; change(&next)
        guard next != value || forceSave else { return }
        guard writable else { throw CocoaError(.fileWriteNoPermission) }
        try await disk.write(next, to: file, enablingAccess: next.mcpServer && !value.mcpServer)
        let changedInput = value.microphone?.uid != next.microphone?.uid
        value = next
        if changedInput { microphoneChanged?() }
        saved(next)
    }
    /// Delia's own bookkeeping, not the user's choice: taken and saved in its turn, with nobody waiting; a save that
    /// fails is logged, and the next save writes it.
    func keep(_ change: @escaping (inout MacSettings) -> Void) {
        let id = UUID()
        keeps[id] = Task {
            defer { keeps[id] = nil }
            await turn(); defer { done() }
            var next = value; change(&next)
            guard next != value else { return }
            value = next
            guard writable else { return }
            do { try await disk.write(next, to: file) } catch { log.error("settings-keep-failed") }
        }
    }
    /// Returns once every save `keep` asked for before it has ended, written or failed; never waits for one asked for later,
    /// so Quit's wait ends (summary R24).
    func settle() async { for save in Array(keeps.values) { await save.value } }
}

/// The settings file's one writer, off the main actor.
private actor SettingsDisk {
    private let write: @Sendable (Data, URL) throws -> Void
    init(write: @escaping @Sendable (Data, URL) throws -> Void) { self.write = write }
    func write(_ settings: MacSettings, to file: URL, enablingAccess: Bool = false) throws {
        // Mcp R1. Do not enable access over settings that became unreadable after the page opened.
        // No previous file means Off. An explicit revocation can still save the last loaded settings.
        if enablingAccess {
            do {
                let saved = try JSONDecoder().decode(MacSettings.self, from: Data(contentsOf: file))
                guard saved.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {}
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try write(try encoder.encode(settings) + Data("\n".utf8), file)
    }
}

/// The settings changes a click started (the microphone, the call's sound, launch at login, the shortcut), from the
/// click until they are saved and applied; Quit waits for them, so a change is never cut short (recording R28).
@MainActor final class SettingsWork {
    private var running: [UUID: Task<Void, Never>] = [:]
    var isEmpty: Bool { running.isEmpty }
    /// Starts `work` at once and keeps it until it ends.
    func run(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        running[id] = Task { await work(); self.running[id] = nil }
    }
    /// Returns once every change started so far, and any started meanwhile, has ended.
    func settle() async { while let next = running.values.first { await next.value } }
}
