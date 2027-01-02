// Spec: docs/specs/mcp.md
// Settings › AI apps (R1): the switch, and each AI app connected on a click: Connect runs the app's own command or opens
// its own install link, and Copy gives the text to paste, both with the full path of the helper beside the app's
// executable, from `shared/config/mcp-mac.json`. Delia never writes another program's files. Every outside step is a
// closure a test or a check launch holds: a check launch runs, opens, reveals and copies nothing.

import AppKit
import Darwin
import Foundation
import Observation
import Synchronization

/// `shared/config/mcp-mac.json`: the helper's name, the time limits, the shells Delia asks, the folders it looks in, and
/// each AI app's setup, in the order Settings lists them.
struct AiAppsConfig: Decodable, Sendable {
    var helper: String
    var shellSeconds: Double
    var shellBytes: Int
    var commandSeconds: Double
    var shells: [String]
    var shellLine: String
    var folders: [String]
    var clients: [AiClient]
}

/// A command, an install link, a draft the user reviews or a settings entry to copy. `{0}` in each text is the helper.
struct AiClient: Decodable, Sendable {
    enum Kind: String, Decodable, Sendable { case command, terminal, prompt, link, copy }
    enum Encoding: String, Decodable, Sendable { case base64, percent }
    let id: String
    let kind: Kind
    let copy: String
    /// A private plugin request to paste into Plugin Creator. Delia never writes the manifest.
    var pluginManifest: String?
    /// The editor's default personal file, shown for manual setup only.
    var settingsFile: String?
    var program: String?
    /// Check for an existing entry before an add. Discard the program's output.
    var lookup: [String]?
    var before: [String]?
    var arguments: [String]?
    /// Optional settings entry alongside a command for people without that CLI.
    var manual: String?
    var bundleIds: [String]?
    var link: String?
    var payload: String?
    var encoding: Encoding?
    /// Only the command-line clients use a shell. The other templates contain JSON.
    var copiesAnEntry: Bool { kind != .command && kind != .terminal }
    @MainActor var connectButton: (title: String, label: String)? {
        let name = aiAppName(id)
        if id == "vscode" { return (S.mcpEditorProfile(), S.mcpEditorProfileLabel(name)) }
        switch kind {
        case .prompt: return (S.mcpOpenDraft(), S.mcpOpenDraftLabel(name))
        case .command, .link: return (S.mcpConnect(), S.mcpConnectLabel(name))
        case .copy, .terminal: return nil
        }
    }
    @MainActor var copyButton: (title: String, label: String) {
        let name = aiAppName(id)
        if kind == .prompt || pluginManifest != nil { return (S.mcpCopyRequest(), S.mcpCopyRequestLabel(name)) }
        if copiesAnEntry { return (S.mcpCopyEntry(), S.mcpCopyEntryLabel(name)) }
        return (S.mcpCopyCommand(), S.mcpCopyCommandLabel(name))
    }
    func canReplace(_ outcome: AiAppOutcome?) -> Bool {
        guard kind == .command else { return false }
        switch id {
        case "codex": return lookup != nil && outcome == .existing
        case "claude-code": return before != nil && outcome == .failed
        default: return false
        }
    }
    /// /mcp lists servers in a new Claude Code or Codex chat. Keep the hint out of the copied command.
    @MainActor func withConnectionCheck(_ text: String) -> String {
        guard !copiesAnEntry else { return text }
        if id == "antigravity" { return text + " " + S.mcpCheckAntigravity() }
        if id == "copilot" { return text + " " + S.mcpCheckCopilot() }
        if id == "claude-code" { return text + " " + S.mcpCheckClaude(aiAppName(id)) }
        guard id == "codex" else { return text }
        return text + " " + S.mcpCheckConnection(aiAppName(id))
    }
}

private func executableFile(_ file: URL) -> Bool {
    var folder: ObjCBool = false
    return FileManager.default.fileExists(atPath: file.path, isDirectory: &folder) && !folder.boolValue && FileManager.default.isExecutableFile(atPath: file.path)
}

/// The helper beside the app's executable.
func helperURL(_ bundle: Bundle, _ config: AiAppsConfig) -> URL {
    (bundle.executableURL?.deletingLastPathComponent() ?? bundle.bundleURL.appending(path: "Contents/MacOS", directoryHint: .isDirectory))
        .appending(path: config.helper)
}

/// `path` as one word of a shell line: in single quotes, a quote inside as `'\''`.
func shellQuoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

/// `path` as a JSON string, its slashes as they are.
func jsonString(_ path: String) -> String {
    String(decoding: (try? JSONSerialization.data(withJSONObject: path, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
}

/// The command or settings entry before any instructions are added.
func setupEntry(_ client: AiClient, helper: String) -> String {
    let filled = client.copiesAnEntry ? jsonString(helper) : shellQuoted(helper)
    return client.copy.replacingOccurrences(of: "{0}", with: filled)
}

/// A request includes the same entry the user can copy for manual setup.
func setupText(_ client: AiClient, helper: String) -> String {
    let entry = setupEntry(client, helper: helper)
    if let manifest = client.pluginManifest {
        return [S.mcpPluginCreate(), S.mcpPluginLayout(manifest), S.mcpPluginPath(), S.mcpPluginPreserve(),
                S.mcpPluginPrivacy(), S.mcpPluginCheck(), entry].joined(separator: "\n")
    }
    guard client.kind == .prompt else { return entry }
    return [S.mcpRequest(), S.mcpRequestPrivacy(), S.mcpRequestCheck(), S.mcpRequestMerge(),
            S.mcpRequestData(), S.mcpRequestEnd(), entry].joined(separator: "\n")
}

/// The link Connect opens for a link app: its payload with the path as a JSON string, then base64 with `+`, `/` and `=`
/// percent-encoded, or percent-encoded whole; nil for an app without a link.
func installLink(_ client: AiClient, helper: String) -> URL? {
    guard let link = client.link, let encoding = client.encoding else { return nil }
    let text = client.kind == .prompt ? setupText(client, helper: helper) : payload(client, helper: helper)
    let encoded = switch encoding {
    case .base64: Data(text.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "%2B").replacingOccurrences(of: "/", with: "%2F").replacingOccurrences(of: "=", with: "%3D")
    case .percent: text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
    return URL(string: link.replacingOccurrences(of: "{0}", with: encoded))
}
/// What a URL keeps as it is: ASCII letters and digits and `-._~`, never a letter of another alphabet.
private let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
private func payload(_ client: AiClient, helper: String) -> String { (client.payload ?? "").replacingOccurrences(of: "{0}", with: jsonString(helper)) }

/// Stop waiting as soon as the program or shell has finished.
typealias CancelLimit = @Sendable () -> Void
/// Fire `stop` after `seconds` unless the operation cancels its timer first.
typealias TimeLimit = @Sendable (_ seconds: Double, _ stop: @escaping @Sendable () -> Void) -> CancelLimit
/// The app's clock for time limits; a test gives its own, which fires when the test says.
let wallClock: TimeLimit = { seconds, stop in
    let deadline = SuspendingClock.now.advanced(by: .seconds(seconds))
    let timer = Task.detached {
        do { try await Task.sleep(until: deadline, clock: .suspending) }
        catch { return }
        stop()
    }
    return { timer.cancel() }
}

/// How a program Delia ran ended: with its status, or stopped at its time limit.
enum RunEnd: Equatable, Sendable { case ended(Int32), timedOut }

/// The one line, or the one card, under an app's row after a click.
enum AiAppOutcome: Equatable, Sendable {
    case added, finishIn, existing, failed, removed, slow, notFound, copied, copiedEntry
    case copyFailed(text: String, entry: Bool)

    var offersRecovery: Bool {
        switch self {
        case .notFound, .existing, .failed, .slow, .removed: true
        default: false
        }
    }
}

/// The app's name, in the user's language where it has one.
func aiAppName(_ id: String) -> String {
    switch id {
    case "claude-code": S.mcpAppClaudeCode()
    case "codex": S.mcpAppCodex()
    case "copilot": S.mcpAppCopilot()
    case "antigravity": S.mcpAppAntigravity()
    case "claude-desktop": S.mcpAppClaudeDesktop()
    case "chatgpt-desktop": S.mcpAppChatgpt()
    case "cursor": S.mcpAppCursor()
    case "vscode": S.mcpAppVscode()
    case "other-mcp": S.mcpAppOther()
    default: id
    }
}

@MainActor @Observable final class AiApps {
    let config: AiAppsConfig
    private let settings: AppSettings
    /// Quit's wait, which Connect, Choose… and Copy hold from the click until their switch is saved; never their app's command.
    private let work: SettingsWork
    /// The switch as the helper reads it in `settings.json` (R2).
    @ObservationIgnored let helperReads: @MainActor () -> Bool
    /// The helper beside the app's executable; a test moves it.
    @ObservationIgnored var helper: URL
    /// The folder every program and the login shell run in, and their `HOME`: the user's home; a test's own folder.
    @ObservationIgnored var home = FileManager.default.homeDirectoryForCurrentUser
    /// The process groups a Connect started and Delia has not reaped, which Quit stops.
    @ObservationIgnored let groups = ProcessGroups()
    /// Runs a program with its arguments, `PATH`, folder, time limit and the limit's clock (`runProgram`).
    @ObservationIgnored var run: @Sendable (URL, [String], String, URL, Double, @escaping TimeLimit) async -> RunEnd
    /// The clock every time limit runs on: the wall clock; a test's own.
    @ObservationIgnored var limit: TimeLimit = wallClock
    /// The account's shell, and the shells `/etc/shells` lists.
    @ObservationIgnored var accountShell: @MainActor () -> String? = { getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) } }
    @ObservationIgnored var systemShells: @MainActor () -> [String] = {
        ((try? String(contentsOfFile: "/etc/shells", encoding: .utf8)) ?? "").split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }
    /// Discovery and the bundled helper are independent in a check launch.
    @ObservationIgnored var isProgram: @MainActor (URL) -> Bool = executableFile
    @ObservationIgnored var helperAvailable: @MainActor (URL) -> Bool = executableFile
    @ObservationIgnored var announce: @MainActor (String) -> Void = {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: $0, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
    /// Where the app with a bundle id is installed, nil when it is not.
    @ObservationIgnored var appURL: @MainActor (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    /// Whether a file is on a volume that cannot be written, as a disk image is wherever it is mounted.
    @ObservationIgnored var onReadOnlyVolume: @MainActor (URL) -> Bool = { (try? $0.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false }
    /// Opens a link, saying whether an app took it.
    @ObservationIgnored var open: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    /// Shows a file in Finder.
    @ObservationIgnored var reveal: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    /// Puts text on the pasteboard.
    @ObservationIgnored var copy: @MainActor (String) -> Bool = { NSPasteboard.general.clearContents(); return NSPasteboard.general.setString($0, forType: .string) }
    /// An open panel with `message`, giving the program the user chose.
    @ObservationIgnored var choose: @MainActor (String) async -> URL? = { message in
        let panel = NSOpenPanel()
        panel.message = message; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        return await panel.begin() == .OK ? panel.url : nil
    }

    /// The apps, found ones first, each group in the config's order; found is an installed app, or its program in one of
    /// the `folders`, and no program is run to tell.
    private(set) var rows: [AiClient]
    private(set) var found: Set<String> = []
    /// Delia runs from a disk image or from where macOS moved it, so a path given to an app would not last.
    private(set) var mustMove = false
    /// Choose…'s program choosers open now, each a window of its own: macOS's calendar dialog waits for them (calendar R9).
    private(set) var choosing = 0
    private(set) var outcomes: [String: AiAppOutcome] = [:]
    /// A copy, picker or another failed add cannot confirm the client replaced its old entry.
    private(set) var removedEntries = Set<String>()
    /// The rows a click is connecting; a second click on one does nothing.
    private(set) var running: Set<String> = []
    private(set) var copying: Set<String> = []
    private(set) var helperReady = true
    private(set) var switchingOff = false
    /// A click on Off cancels every older setup, even across a picker or a later click on On.
    @ObservationIgnored private var revocation = 0
    /// Keep the failure at the control that needed the switch saved, even at the end of Settings.
    enum SaveFailure: Equatable { case toggle, setup(String) }
    private(set) var saveFailure: SaveFailure?
    /// Reuse a successful choice. Replace uses the exact program that found the entry or refused to add it.
    @ObservationIgnored private var chosen: [String: URL] = [:]
    @ObservationIgnored private var replacementProgram: [String: URL] = [:]
    @ObservationIgnored private var shellPath: String?

    /// `launch` is the launch's arguments: a check launch holds every outside step, also those `outside` sets first, as a
    /// test's own stand-ins.
    init(settings: AppSettings, config: AiAppsConfig, work: SettingsWork, launch: [String], helperReads: @escaping @MainActor () -> Bool,
         outside: (AiApps) -> Void = { _ in }) {
        self.settings = settings; self.config = config; self.work = work; self.helperReads = helperReads
        helper = helperURL(.main, config); rows = config.clients
        run = { [groups] in await runProgram($0, $1, path: $2, folder: $3, seconds: $4, limit: $5, groups: groups) }
        outside(self)
        if isCheckLaunch(launch) { hold() }
    }
    /// Every outside step does nothing: no program or shell runs, no link opens, nothing is revealed, copied or chosen;
    /// no app is found, and a link reads as opened.
    func hold() {
        run = { _, _, _, _, _, _ in .ended(0) }; accountShell = { nil }; systemShells = { [] }; isProgram = { _ in false }
        appURL = { _ in nil }; onReadOnlyVolume = { _ in false }; open = { _ in true }; reveal = { _ in }; copy = { _ in true }; choose = { _ in nil }
        helperAvailable = { _ in true }; announce = { _ in }
    }

    /// The switch as Settings shows it: as saved, or as the helper reads it while settings take no change (R1).
    var on: Bool { settings.writable ? settings.value.mcpServer : helperReads() }
    var canChange: Bool { settings.writable }
    /// If settings were unreadable at launch, the helper can confirm a saved On after recovery.
    /// A refusal alone cannot establish that the user had turned access off.
    var accessLabel: String? {
        if on { return S.mcpAccessOn() }
        return canChange ? S.mcpAccessOff() : nil
    }
    /// `Delia.app`, three folders above the helper.
    var app: URL { helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    /// Finds the apps again, and where Delia runs from.
    func refresh() {
        helperReady = helperAvailable(helper)
        mustMove = helper.path.contains("/AppTranslocation/") || onReadOnlyVolume(app)
        let folders = folders
        found = Set(config.clients.filter { client in
            (client.bundleIds ?? []).contains { appURL($0) != nil }
                || client.program.map { program in folders.contains { isProgram($0.appending(path: program)) } } ?? false
        }.map(\.id))
        rows = config.clients.filter { found.contains($0.id) } + config.clients.filter { !found.contains($0.id) }
    }
    /// Saved before it is taken; a save that fails leaves the switch as it was and says so.
    func setSwitch(_ on: Bool) async {
        guard !switchingOff else { return }
        if on {
            guard checkHelper() else { return }
        } else {
            revocation += 1
            switchingOff = true
        }
        // An earlier On can finish while Off is waiting for its turn on the settings worker.
        defer { if !on { switchingOff = false } }
        do {
            try await settings.update(forceSave: !on) { $0.mcpServer = on }
            saveFailure = nil
            if !on {
                outcomes = Dictionary(uniqueKeysWithValues: removedEntries.map { ($0, .removed) })
                chosen.removeAll(); replacementProgram.removeAll()
            }
        } catch { saveFailed(.toggle) }
    }

    // Take Quit's wait at the click. Release it when the switch is saved or needs no save, before a client command.
    // Only an explicit Replace can ask Claude to remove an entry or update a known Codex entry.
    @discardableResult func connect(_ id: String, replace: Bool = false) -> Task<Void, Never> {
        guard !mustMove, !switchingOff, !running.contains(id), let client = config.clients.first(where: { $0.id == id }),
              client.kind != .copy, client.kind != .terminal,
              !replace || (client.canReplace(outcomes[id]) && !removedEntries.contains(id) && replacementProgram[id] != nil)
        else { return Task {} }
        running.insert(id)
        let saving = quitWaits(), token = revocation
        return Task {
            defer { running.remove(id) }
            if outcomes[id]?.offersRecovery != true { outcomes[id] = nil }
            guard await turnOn(saving, token, for: id) else { return }
            if client.kind != .command {
                outcomes[id] = installLink(client, helper: helper.path).map { open($0) } == true ? .finishIn : .notFound
                return
            }
            let previous = replace ? replacementProgram[id] : chosen[id]
            if previous == nil {
                shellPath = await loginPath()
                guard token == revocation else { return }
            }
            guard let program = previous ?? find(client.program), isProgram(program) else {
                chosen[id] = nil; replacementProgram[id] = nil; outcomes[id] = .notFound; return
            }
            await install(client, program, token: token, replace: replace)
        }
    }
    /// Keep the previous guidance when the picker is cancelled. Do not turn access back on after Off.
    @discardableResult func chooseProgram(_ id: String) -> Task<Void, Never> {
        guard !mustMove, !switchingOff, !running.contains(id),
              let client = config.clients.first(where: { $0.id == id }), client.kind == .command else { return Task {} }
        running.insert(id)
        let saving = quitWaits(), token = revocation
        return Task {
            defer { running.remove(id) }
            guard token == revocation, checkHelper() else { saving.finish(); return }
            choosing += 1
            let name = aiAppName(id)
            let picked = await choose(outcomes[id] == .notFound ? S.mcpNotFound(name) : S.mcpChooseLabel(name))
            choosing -= 1
            guard let program = picked, token == revocation else { saving.finish(); return }
            guard await turnOn(saving, token, for: id) else { return }
            chosen[id] = nil; replacementProgram[id] = nil
            guard isProgram(program) else { outcomes[id] = .notFound; return }
            chosen[id] = program
            await install(client, program, token: token, replace: false)
        }
    }
    /// Give the primary setup text, or the settings entry alone for manual setup.
    @discardableResult func copySetup(_ id: String, entry: Bool = false) -> Task<Void, Never> {
        guard !mustMove, !switchingOff, !running.contains(id), let client = config.clients.first(where: { $0.id == id }),
              !entry || client.kind == .prompt || client.manual != nil else { return Task {} }
        running.insert(id); copying.insert(id)
        let saving = quitWaits(), token = revocation
        return Task {
            defer { running.remove(id); copying.remove(id) }
            if outcomes[id]?.offersRecovery != true { outcomes[id] = nil }
            guard await turnOn(saving, token, for: id) else { return }
            let text: String
            if entry {
                text = client.manual?.replacingOccurrences(of: "{0}", with: jsonString(helper.path))
                    ?? setupEntry(client, helper: helper.path)
            } else {
                text = setupText(client, helper: helper.path)
            }
            outcomes[id] = copy(text) ? (entry ? .copiedEntry : .copied) : .copyFailed(text: text, entry: entry)
        }
    }
    /// Show Delia in Finder, for a Delia that must be moved first.
    func revealApp() { reveal(app) }
    /// Quit, which does not wait for a Connect: the login shell and the apps' programs still running, with what they
    /// started, get SIGKILL now and are reaped, and one that starts later is stopped as it starts.
    func endPrograms() { groups.endAll() }

    /// Saves the switch on unless the helper reads it on already, then lets Quit's wait go; false when that save failed.
    private func turnOn(_ saving: AsyncStream<Never>.Continuation, _ token: Int, for id: String) async -> Bool {
        defer { saving.finish() }
        guard token == revocation, checkHelper() else { return false }
        guard canChange else { saveFailed(.setup(id)); return false }
        if on && helperReads() { saveFailure = nil; return true }
        do {
            try await settings.update { if token == revocation { $0.mcpServer = true } }
            guard token == revocation else { return false }
            guard helperReads() else { saveFailed(.setup(id)); return false }
            saveFailure = nil
            return true
        } catch { if token == revocation { saveFailed(.setup(id)) }; return false }
    }
    private func saveFailed(_ source: SaveFailure) {
        appLog.error("settings-save-failed")
        saveFailure = source
        announce(S.mcpNotSaved())
    }
    private func checkHelper() -> Bool {
        helperReady = helperAvailable(helper)
        if !helperReady { announce(S.mcpHelperMissing()) }
        return helperReady
    }
    /// Quit's wait, taken now and held until the returned end is finished.
    private func quitWaits() -> AsyncStream<Never>.Continuation {
        let (held, saving) = AsyncStream.makeStream(of: Never.self)
        work.run { for await _ in held {} }
        return saving
    }
    private var folders: [URL] { config.folders.map { URL(filePath: NSString(string: $0).expandingTildeInPath) } }
    /// The program in the `folders`, then in the shell's `PATH`; a folder that is not a full path is never looked in.
    private func find(_ program: String?) -> URL? {
        guard let program else { return nil }
        let shell = (shellPath ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }.map { URL(filePath: $0) }
        return (folders + shell).map { $0.appending(path: program) }.first { isProgram($0) }
    }
    /// The account's shell's `PATH`, asked only when its name is one of `shells` and `/etc/shells` lists it (Ruling 12).
    private func loginPath() async -> String? {
        guard let shell = accountShell(), config.shells.contains(URL(filePath: shell).lastPathComponent), systemShells().contains(shell) else { return nil }
        return await readLoginPath(URL(filePath: shell), line: config.shellLine, seconds: config.shellSeconds, limit: limit, bytes: config.shellBytes,
                                   folder: home, groups: groups)
    }
    /// Run in the user's home with the program's own folder first. A failed remove never leads to an add.
    private func install(_ client: AiClient, _ program: URL, token: Int, replace: Bool) async {
        guard token == revocation, checkHelper() else { return }
        let helper = helper.path, home = home
        let path = ([program.deletingLastPathComponent().path] + folders.map(\.path) + [shellPath, ProcessInfo.processInfo.environment["PATH"]].compactMap { $0 })
            .joined(separator: ":")
        func filled(_ words: [String]) -> [String] { words.map { $0.replacingOccurrences(of: "{0}", with: helper) } }
        if !replace, let lookup = client.lookup {
            // Both get commands exit 0 for an existing entry and 1 for no match.
            let status = await run(program, lookup, path, home, config.commandSeconds, limit)
            guard token == revocation else { return }
            guard status == .ended(1) else {
                if status == .ended(0) {
                    replacementProgram[client.id] = client.canReplace(.existing) ? program : nil
                    outcomes[client.id] = .existing
                } else {
                    chosen[client.id] = nil; replacementProgram[client.id] = nil
                    outcomes[client.id] = status == .timedOut ? .slow : .failed
                }
                return
            }
            guard checkHelper() else { return }
        }
        let removing = replace && client.before != nil
        if replace, let before = client.before {
            let removal = await run(program, filled(before), path, home, config.commandSeconds, limit)
            if removal == .ended(0) { removedEntries.insert(client.id) }
            guard token == revocation else {
                if removal == .ended(0) { outcomes[client.id] = .removed }
                return
            }
            guard removal == .ended(0) else {
                outcomes[client.id] = removal == .timedOut ? .slow : .failed
                return
            }
            guard checkHelper() else { outcomes[client.id] = .removed; return }
        }
        let result = await run(program, filled(client.arguments ?? []), path, home, config.commandSeconds, limit)
        if result == .ended(0) {
            removedEntries.remove(client.id)
            if outcomes[client.id] == .removed { outcomes[client.id] = nil }
        }
        guard token == revocation else {
            if removing && result != .ended(0) { outcomes[client.id] = .removed }
            return
        }
        replacementProgram[client.id] = result != .ended(0) && client.canReplace(.failed) ? program : nil
        if result != .ended(0) { chosen[client.id] = nil }
        outcomes[client.id] = switch result {
        case .ended(0): .added
        case .timedOut: removing ? .removed : .slow
        case .ended: removing ? .removed : .failed
        }
    }
}

/// Runs `program` in a process group of its own, kept in `groups`, its input closed and its output dropped, never logged.
/// Once it ends, or at `seconds` on `limit`'s clock, or at Quit, the whole group gets SIGKILL, so nothing it started lives
/// on, and then it is reaped. One that cannot start, or is not started as Quit has come, ends with -1 (Ruling 11).
func runProgram(_ program: URL, _ arguments: [String], path: String, folder: URL, seconds: Double, limit: TimeLimit = wallClock,
                groups: ProcessGroups) async -> RunEnd {
    guard let pid = groups.start({ spawn(program, arguments, path: path, folder: folder, output: nil) }) else { return .ended(-1) }
    let race = Race()
    var cancel: CancelLimit?
    defer { cancel?() }
    return await withCheckedContinuation { continuation in
        race.start(continuation)
        Thread.detachNewThread {
            // Seen ended but not reaped, so its group stays its own until `groups.end` stops it and reaps it. Only the side
            // that wins the race cleans up: once it has lost, `pid` may already be another process's.
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
            race.finish(.ended(info.si_code == CLD_EXITED ? info.si_status : -1)) { groups.end(pid) }
        }
        cancel = limit(seconds) { race.finish(.timedOut) { groups.end(pid) } }
    }
}

/// The `PATH` the login shell prints between the markers of `line`, its first and last quoted words, read until the
/// closing marker, the end of what it prints or `seconds` on `limit`'s clock; then the shell and everything in its group
/// get SIGKILL, and the shell is reaped (Ruling 12). It runs as `<shell> -l -i -c <line>`, with its input closed and its
/// errors dropped. A shell that prints more than `bytes` gives no answer. Its group is kept in `groups`, so Quit stops it.
func readLoginPath(_ shell: URL, line: String, seconds: Double, limit: TimeLimit = wallClock, bytes: Int, folder: URL,
                   groups: ProcessGroups) async -> String? {
    let quoted = line.split(separator: "'", omittingEmptySubsequences: false).enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
    guard let open = quoted.first, let close = quoted.last, quoted.count >= 2 else { return nil }
    var ends: [Int32] = [0, 0]
    guard pipe(&ends) == 0 else { return nil }
    let reader = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true)
    let started = groups.start { spawn(shell, ["-l", "-i", "-c", line], path: nil, folder: folder, output: ends[1]) }
    Darwin.close(ends[1])
    guard let pid = started else { return nil }
    let printed = await groups.readShellOutput(reader, closing: Data(close.utf8), bytes: bytes, seconds: seconds, limit: limit)
    groups.end(pid)
    guard let printed else { return nil }
    let text = String(decoding: printed, as: UTF8.self)
    guard let end = text.range(of: close), let start = text.range(of: open, options: .backwards, range: text.startIndex..<end.lowerBound) else { return nil }
    let path = text[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    return path.isEmpty ? nil : path
}

/// Starts `program` with `arguments` in a process group of its own, in `folder`, with Delia's environment, `folder` as its
/// `HOME` and `path` as its `PATH`, its input closed, its output to `output` or dropped, its errors dropped, no other file of Delia's open, and
/// every signal as a new process has it; nil when it cannot start.
private func spawn(_ program: URL, _ arguments: [String], path: String?, folder: URL, output: Int32?) -> pid_t? {
    var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions); defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawnattr_init(&attributes); defer { posix_spawnattr_destroy(&attributes) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    if let output { posix_spawn_file_actions_adddup2(&actions, output, 1) } else { posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0) }
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addchdir(&actions, folder.path)
    var every = sigset_t(), none = sigset_t()
    sigfillset(&every); sigemptyset(&none)
    posix_spawnattr_setsigdefault(&attributes, &every); posix_spawnattr_setsigmask(&attributes, &none)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    posix_spawnattr_setpgroup(&attributes, 0)
    var environment = ProcessInfo.processInfo.environment
    environment["HOME"] = folder.path
    if let path { environment["PATH"] = path }
    let argv = ([program.path] + arguments).map { strdup($0) } + [nil], envp = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
    defer { (argv + envp).forEach { free($0) } }
    var pid: pid_t = 0
    return posix_spawn(&pid, program.path, &actions, &attributes, argv, envp) == 0 ? pid : nil
}

/// The process groups Delia started for AI apps and has not reaped, including the login shell. A leader is
/// reaped only here, after its group got SIGKILL, so a group id is never another process's. Once Quit ends them all,
/// nothing starts.
final class ProcessGroups: Sendable {
    private struct State {
        var live = Set<pid_t>()
        var readers: [ObjectIdentifier: Reading] = [:]
        var closed = false
    }
    private let state = Mutex(State())

    /// Quit does not have to wait for EOF. Another writer can still have the pipe open after the shell exits.
    func readShellOutput(_ reader: FileHandle, closing: Data, bytes: Int, seconds: Double, limit: TimeLimit) async -> Data? {
        let reading = Reading(closing: closing, limit: bytes), id = ObjectIdentifier(reading)
        var cancel: CancelLimit?
        defer {
            cancel?()
            reader.readabilityHandler = nil
            state.withLock { $0.readers[id] = nil }
        }
        return await withCheckedContinuation { continuation in
            reading.start(continuation)
            let registered = state.withLock { groups in
                guard !groups.closed else { return false }
                groups.readers[id] = reading
                return true
            }
            guard registered else { return reading.add(nil) }
            reader.readabilityHandler = { reading.add($0.availableData) }
            cancel = limit(seconds) { [weak reading] in reading?.add(nil) }
        }
    }
    /// Starts a group with `spawn` and keeps it, under the lock Quit takes, so Quit never comes between the two; nil, with
    /// nothing started, once Quit has, and nil when it cannot start.
    // shortcut: posix_spawn runs under the registry lock, so Quit waits for a spawn that stalls on a hung filesystem; move the exec into a registered launcher child if that is ever seen
    func start(_ spawn: () -> pid_t?) -> pid_t? {
        state.withLock { groups in
            guard !groups.closed, let pid = spawn() else { return nil }
            groups.live.insert(pid); return pid
        }
    }
    /// Stops `pid`'s group with SIGKILL, sent under the lock Quit takes, so Quit never finds a group gone before its kill;
    /// then reaps `pid`. Only the first call for it does anything.
    func end(_ pid: pid_t) {
        let mine = state.withLock { groups in
            guard groups.live.remove(pid) != nil else { return false }
            _ = kill(-pid, SIGKILL); return true
        }
        if mine { reap(pid) }
    }
    /// Quit: every live group gets SIGKILL and the registry closes, under one lock, so nothing starts after; then their
    /// leaders are reaped.
    func endAll() {
        let (ending, readers) = state.withLock { groups in
            groups.closed = true
            for pid in groups.live { _ = kill(-pid, SIGKILL) }
            defer { groups.live = []; groups.readers = [:] }
            return (groups.live, groups.readers.values)
        }
        for reading in readers { reading.add(nil) }
        ending.forEach(reap)
    }
    private func reap(_ pid: pid_t) { var status: Int32 = 0; while waitpid(pid, &status, 0) == -1, errno == EINTR {} }
}

/// The first of a program's end and its time limit.
private final class Race: Sendable {
    private let state = Mutex<(done: Bool, waiting: CheckedContinuation<RunEnd, Never>?)>((false, nil))
    func start(_ continuation: CheckedContinuation<RunEnd, Never>) { state.withLock { $0.waiting = continuation } }
    /// Ends the race with `end` unless it has ended; `first` runs before, under the same lock, only when this ends it.
    func finish(_ end: RunEnd, first: () -> Void = {}) {
        state.withLock { race in
            guard !race.done else { return }
            race.done = true; first()
            race.waiting?.resume(returning: end); race.waiting = nil
        }
    }
}

/// What the login shell printed, until the closing marker, the end of its output (an empty read) or timeout or Quit (nil);
/// nil past `limit` bytes. The marker is looked for only in each new read and the bytes before it that could start it.
private final class Reading: Sendable {
    private let closing: Data, limit: Int
    private let state = Mutex<(printed: Data, waiting: CheckedContinuation<Data?, Never>?)>((Data(), nil))
    init(closing: Data, limit: Int) { self.closing = closing; self.limit = limit }
    func start(_ continuation: CheckedContinuation<Data?, Never>) { state.withLock { $0.waiting = continuation } }
    func add(_ chunk: Data?) {
        state.withLock { read in
            guard let waiting = read.waiting else { return }
            func finish(_ answer: Data?) { waiting.resume(returning: answer); read.waiting = nil }
            guard let chunk else { return finish(nil) }
            guard !chunk.isEmpty else { return finish(read.printed) }
            let from = max(0, read.printed.count - (closing.count - 1))
            read.printed.append(chunk)
            if read.printed.count > limit { finish(nil) }
            else if read.printed.range(of: closing, in: from..<read.printed.count) != nil { finish(read.printed) }
        }
    }
}
