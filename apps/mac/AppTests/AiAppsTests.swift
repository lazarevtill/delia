// Settings › AI apps (docs/specs/mcp.md R1): the texts Copy gives and the links Connect opens, and the flows, with fake
// programs and a fake shell written into a temporary folder. No real AI app, login shell or link is ever run or opened.
import AppKit
import DeliaStore
import Foundation
import Synchronization
import Testing

/// The checkout's `mcp-mac.json`, as the host copies it.
func aiAppsConfig() throws -> AiAppsConfig {
    let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/config/mcp-mac.json")
    return try JSONDecoder().decode(AiAppsConfig.self, from: Data(contentsOf: file))
}
private func client(_ config: AiAppsConfig, _ id: String) throws -> AiClient { try #require(config.clients.first { $0.id == id }) }

// spec: mcp R1. Both editors have a JSON fallback.
@MainActor @Test func setupButtonsNameTheActionAndDestinationBeforeEnablingAccess() throws {
    let config = try aiAppsConfig()
    for row in config.clients {
        let name = aiAppName(row.id), copy = row.copyButton
        #expect(copy.label.hasPrefix(copy.title) && copy.label.contains(name))
        switch row.id {
        case "claude-code", "codex", "copilot", "antigravity": #expect(copy.title == S.mcpCopyCommand())
        case "cursor", "vscode", "other-mcp": #expect(copy.title == S.mcpCopyEntry())
        case "claude-desktop", "chatgpt-desktop": #expect(copy.title == S.mcpCopyRequest())
        default: Issue.record("Check the copy action for a new assistant")
        }
        if let button = row.connectButton {
            #expect(row.kind != .copy)
            #expect(button.label.hasPrefix(button.title) && button.label.contains(name))
            if row.id == "vscode" {
                #expect(button.title == S.mcpEditorProfile())
                #expect(button.label == S.mcpEditorProfileLabel(name))
            } else { #expect(button.title == (row.kind == .prompt ? S.mcpOpenDraft() : S.mcpConnect())) }
        } else {
            #expect(row.kind == .copy || row.id == "antigravity")
        }
    }
}

// spec: mcp R1. The check is guidance for command clients only. It never
// becomes part of the command on the clipboard.
@MainActor @Test func onlyCommandAppsOfferTheConnectionCheck() throws {
    for client in try aiAppsConfig().clients {
        let name = aiAppName(client.id)
        let check = client.id == "claude-code" || client.id == "codex"
        for line in [S.mcpAdded(name), S.mcpPasteTerminal()] {
            let shown = client.withConnectionCheck(line)
            #expect(shown.hasPrefix(line))
            #expect(shown.contains("/mcp") == check)
            if client.id == "claude-code" { #expect(shown == line + " " + S.mcpCheckClaude(name)) }
            if check { #expect(shown.contains(name)) }
            else if client.id == "copilot" { #expect(shown.contains("copilot mcp get delia")) }
            else if client.id == "antigravity" { #expect(shown.contains("agy mcp list")) }
            else { #expect(shown == line) }
        }
        #expect(!setupText(client, helper: "/Applications/Delia.app/delia-mcp").contains("/mcp "))
    }
}

/// The words of a line of plain words and single-quoted parts, as a shell splits it.
private func shellWords(_ line: String) -> [String] {
    var words: [String] = [], word: String?, quoted = false, escaped = false
    for character in line {
        if escaped { word = (word ?? "") + String(character); escaped = false }
        else if quoted { if character == "'" { quoted = false } else { word = (word ?? "") + String(character) } }
        else if character == "'" { quoted = true; word = word ?? "" }
        else if character == "\\" { escaped = true }
        else if character == " " { if let done = word { words.append(done) }; word = nil }
        else { word = (word ?? "") + String(character) }
    }
    return words + (word.map { [$0] } ?? [])
}
/// The `command` of a JSON object, at `path` inside it.
private func command(_ json: String, _ path: [String] = []) throws -> String? {
    var object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
    for key in path { object = object?[key] as? [String: Any] }
    return object?["command"] as? String
}

// spec: mcp R1
@Test func aPathWithSpacesQuotesAndCyrillicSurvivesEverySetupText() throws {
    let config = try aiAppsConfig(), helper = #"/Applications/My "Apps"/Делия's/Delia.app/Contents/MacOS/delia-mcp"#
    #expect(config.clients.map(\.id) == ["claude-code", "codex", "copilot", "antigravity", "claude-desktop", "cursor", "vscode", "chatgpt-desktop", "other-mcp"])
    for id in ["claude-code", "codex", "copilot", "antigravity"] {
        let row = try client(config, id), text = setupText(row, helper: helper)
        #expect(shellWords(text) == row.copy.split(separator: " ").map { $0 == "{0}" ? helper : String($0) }, "\(id)")
    }
    #expect(try command(setupText(client(config, "cursor"), helper: helper), ["mcpServers", "delia"]) == helper)
    #expect(try command(setupText(client(config, "vscode"), helper: helper), ["mcpServers", "delia"]) == helper)
    let cursor = try #require(installLink(client(config, "cursor"), helper: helper))
    let encoded = try #require(URLComponents(url: cursor, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "config" }?.value)
    #expect(try command(String(decoding: #require(Data(base64Encoded: encoded)), as: UTF8.self)) == helper)
    let vscode = try #require(installLink(client(config, "vscode"), helper: helper))
    #expect(try command(#require(vscode.query(percentEncoded: false))) == helper)
    // Only the apps that have a link make one.
    #expect(try installLink(client(config, "claude-code"), helper: helper) == nil)
}

// spec: mcp R1
@Test func claudeOpensOnlyTheRequestCopyWouldGive() throws {
    let row = try client(aiAppsConfig(), "claude-desktop")
    let helper = #"/Applications/My "Apps"/Делия's & +%?#/Delia.app/Contents/MacOS/delia-mcp"#
    let text = setupText(row, helper: helper)
    let link = try #require(installLink(row, helper: helper))
    #expect(link.scheme == "claude" && link.host() == "code" && link.path == "/new")
    let items = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(items == [URLQueryItem(name: "q", value: text)])
    #expect(!link.absoluteString.contains("+") && link.fragment == nil)
    #expect(!text.contains("claude_desktop_config.json"))
    #expect(text.contains("Ask me before"))
    #expect(text.contains("local JSON"))
    #expect(text.contains("only success or failure"))
    #expect(text.contains("never show"))
    #expect(S.mcpDraftHint().contains("Anthropic"))
    #expect(S.mcpManual().contains("mcpServers"))
    let entry = row.copy.replacingOccurrences(of: "{0}", with: jsonString(helper))
    #expect(text.contains(entry))
    #expect(try command(entry, ["mcpServers", "delia"]) == helper)
}

// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func failingConnectPreservesTheOriginalEntry() async throws {
    let bench = try Bench(); defer { bench.remove() }
    try bench.program(bench.bin, "claude", bench.records("cli.log") + "\nexit 1")
    await bench.apps.connect("claude-code").value
    #expect(bench.apps.outcomes["claude-code"] == .failed)
    #expect(bench.runs("cli.log").map(\.arguments) == [try bench.words("claude-code", false)])
}

// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func cancellingAccessWhileChoosingStopsSetup() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let file = try bench.program(bench.root, "custom", bench.records("picked.log"))
    await bench.apps.connect("codex").value
    #expect(bench.apps.outcomes["codex"] == .notFound)
    bench.apps.choose = { _ in await bench.apps.setSwitch(false); return file }
    await bench.apps.chooseProgram("codex").value
    #expect(!bench.apps.on && !bench.apps.helperReads())
    #expect(bench.runs("picked.log").isEmpty && bench.apps.outcomes.isEmpty)
}

// spec: mcp R1
@MainActor @Test func aMissingHelperPreventsSetupButCanAlwaysBeSwitchedOff() async throws {
    let bench = try Bench(); defer { bench.remove() }
    bench.apps.helperAvailable = { _ in false }
    bench.apps.refresh()
    #expect(!bench.apps.helperReady)
    await bench.apps.setSwitch(true)
    await bench.apps.connect("claude-desktop").value
    await bench.apps.copySetup("cursor").value
    #expect(!bench.apps.on && bench.opened.isEmpty && bench.copied.isEmpty)
    bench.apps.helperAvailable = { _ in true }
    await bench.apps.setSwitch(true)
    #expect(bench.apps.on)
    bench.apps.helperAvailable = { _ in false }
    await bench.apps.setSwitch(false)
    #expect(!bench.apps.on && !bench.apps.helperReads())
}

// spec: mcp R1
@MainActor @Test func aManualEntryIsJustJSONAndAPasteboardErrorIsVisible() async throws {
    let bench = try Bench(); defer { bench.remove() }
    await bench.apps.copySetup("claude-desktop", entry: true).value
    #expect(try command(#require(bench.copied.first), ["mcpServers", "delia"]) == bench.helper)
    #expect(bench.apps.outcomes["claude-desktop"] == .copiedEntry)
    bench.apps.copy = { _ in false }
    await bench.apps.copySetup("claude-desktop").value
    let claude = try client(bench.apps.config, "claude-desktop")
    #expect(bench.apps.outcomes["claude-desktop"] == .copyFailed(text: setupText(claude, helper: bench.helper), entry: false))
    await bench.apps.copySetup("claude-desktop", entry: true).value
    let entryFailure = try #require(bench.apps.outcomes["claude-desktop"])
    #expect(entryFailure == .copyFailed(text: bench.copied[0], entry: true))
    await bench.apps.setSwitch(false)
    #expect(bench.apps.outcomes["claude-desktop"] == nil)
}

// spec: mcp R1
@MainActor @Test func aRefusedRemovalStopsReplacement() async throws {
    let bench = try Bench(); defer { bench.remove() }
    try bench.program(bench.bin, "claude", bench.records("cli.log") + "\nexit 1")
    await bench.apps.connect("claude-code").value
    await bench.apps.connect("claude-code", replace: true).value
    #expect(bench.apps.outcomes["claude-code"] == .failed)
    #expect(bench.runs("cli.log").map(\.arguments) == [try bench.words("claude-code", false), try bench.words("claude-code", true)])
}

// Cursor's documented link: `cursor://anysphere.cursor-deeplink/mcp/install?name=$NAME&config=$BASE64_ENCODED_CONFIG`, the
// server's own object stringified and then base64 encoded, with `+`, `/` and `=` kept out of the query.
// spec: mcp R1
@Test func cursorsLinkIsItsDocumentedShape() throws {
    let helper = "/Applications/Delia.app/Contents/MacOS/delia-mcp"
    let link = try #require(installLink(client(aiAppsConfig(), "cursor"), helper: helper))
    let parts = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
    #expect(parts.scheme == "cursor" && parts.host == "anysphere.cursor-deeplink" && parts.path == "/mcp/install")
    #expect(parts.queryItems?.map(\.name) == ["name", "config"] && parts.queryItems?.first?.value == "delia")
    let raw = try #require(parts.percentEncodedQuery?.split(separator: "&").last.map(String.init))
    #expect(!raw.dropFirst("config=".count).contains { "+/=".contains($0) })
    let encoded = try #require(parts.queryItems?.last?.value), json = try #require(Data(base64Encoded: encoded))
    let object = try #require(JSONSerialization.jsonObject(with: json) as? [String: String])
    #expect(object == ["command": helper])
}

// VS Code's documented link: `vscode:mcp/install?{json-configuration}`, its configuration stringified and URL encoded.
// spec: mcp R1
@Test func vsCodesLinkIsItsDocumentedShape() throws {
    let helper = "/Applications/Delia.app/Contents/MacOS/delia-mcp"
    let link = try #require(installLink(client(aiAppsConfig(), "vscode"), helper: helper))
    #expect(link.scheme == "vscode")
    #expect(link.absoluteString.hasPrefix("vscode:mcp/install?%7B"))
    let query = try #require(link.query(percentEncoded: false))
    let object = try #require(JSONSerialization.jsonObject(with: Data(query.utf8)) as? [String: String])
    #expect(object == ["name": "delia", "type": "stdio", "command": helper])
    #expect(!(link.query(percentEncoded: true) ?? "").contains { " \"{}:/".contains($0) })
}

// MARK: The flows

// spec: mcp R1. Plugin Creator gets a request and the literal helper path, only when the user chooses Copy.
@MainActor @Test func chatGPTDesktopReceivesNothingUntilTheUserSharesTheRequest() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let apps = bench.apps, id = "chatgpt-desktop"
    let row = try client(apps.config, id)
    #expect(row.kind == .copy && row.program == nil && row.bundleIds == nil && row.link == nil)
    #expect(row.pluginManifest == ".codex-plugin/plugin.json")
    #expect(S.mcpCopyRequestLabel(aiAppName(id)).hasPrefix(S.mcpCopyRequest()))
    await apps.connect(id).value
    await apps.copySetup(id, entry: true).value
    #expect(!apps.on && bench.opened.isEmpty && bench.copied.isEmpty)
    await apps.copySetup(id).value
    #expect(apps.on && apps.outcomes[id] == .copied && bench.opened.isEmpty)
    let request = try #require(bench.copied.first)
    #expect(bench.copied.count == 1 && request.contains(".codex-plugin/plugin.json") && request.contains(".mcp.json"))
    #expect(request.contains(S.mcpPluginPrivacy()) && request.contains(S.mcpPluginPreserve()))
    let entry = try #require(request.components(separatedBy: "\n").last)
    #expect(try command(entry, ["mcpServers", "delia"]) == bench.helper)
    #expect(entry == setupEntry(row, helper: bench.helper))
    apps.copy = { _ in false }
    await apps.copySetup(id).value
    #expect(apps.outcomes[id] == .copyFailed(text: request, entry: false))
    await apps.setSwitch(false)
    #expect(!apps.on && apps.outcomes[id] == nil)
}

// spec: mcp R1. Other apps accepts a settings entry only. It cannot launch an app or enable access through Connect.
@MainActor @Test func otherAppsGetsTheHelperInJSONWithoutOpeningAClient() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let apps = bench.apps, id = "other-mcp"
    apps.refresh()
    let row = try client(apps.config, id)
    #expect(row.kind == .copy && !apps.found.contains(id))
    #expect(installLink(row, helper: bench.helper) == nil)
    await apps.connect(id).value
    #expect(!apps.on && bench.opened.isEmpty && bench.copied.isEmpty)
    await apps.copySetup(id).value
    #expect(apps.on && apps.outcomes[id] == .copied && bench.opened.isEmpty)
    #expect(bench.copied.count == 1)
    let text = try #require(bench.copied.first)
    #expect(try command(text, ["mcpServers", "delia"]) == bench.helper)
}

/// A temporary folder with fake programs in it, and Settings › AI apps over a data folder there, every outside step a
/// fake: no app installed, no shell, links, Finder, the pasteboard and the open panel held, and `folders` only the bench's
/// own two. The helper's path has a space, a quote and Cyrillic in it. No real AI app, shell or link is ever run or opened.
/// Its time limits fire only when the test says (`fire`), so a slow Mac never stops a fake before it is ready.
@MainActor private final class Bench {
    let root: URL, bin: URL, lib: URL, settings: AppSettings, apps: AiApps
    var opened: [URL] = [], copied: [String] = [], revealed: [URL] = []
    /// Each time limit set, in order: its seconds, and what it stops.
    let limits = Shared<[(seconds: Double, stop: @Sendable () -> Void)]>([])
    /// The switch starts saved off, as on a first launch, so each test sees what turns it on (R1).
    init(shellSeconds: Double = 2, commandSeconds: Double = 5, write: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) }) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "delia-ai-apps-" + UUID().uuidString, directoryHint: .isDirectory)
        bin = root.appending(path: "bin", directoryHint: .isDirectory); lib = root.appending(path: "lib", directoryHint: .isDirectory)
        for folder in [bin, lib] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        var config = try aiAppsConfig()
        config.folders = [bin.path, lib.path]; config.shellSeconds = shellSeconds; config.commandSeconds = commandSeconds
        let data = try DataDir.at(root.appending(path: "data"))
        try saveSwitchOff(data.root)
        settings = AppSettings(dir: data, write: write)
        apps = AiApps(settings: settings, config: config, work: SettingsWork(), launch: [], helperReads: { mcpServerOn(root: data.root) })
        apps.helper = root.appending(path: #"My "Apps"/Делия's/Delia.app/Contents/MacOS/delia-mcp"#)
        apps.home = root; apps.helperAvailable = { _ in true }
        apps.announce = { _ in }
        apps.accountShell = { nil }; apps.systemShells = { [] }; apps.appURL = { _ in nil }; apps.onReadOnlyVolume = { _ in false }
        apps.open = { [weak self] in self?.opened.append($0); return true }; apps.reveal = { [weak self] in self?.revealed.append($0) }
        apps.copy = { [weak self] in self?.copied.append($0); return true }; apps.choose = { _ in nil }
        apps.limit = { [limits] seconds, stop in
            limits.value.append((seconds, stop))
            return {}
        }
    }
    /// Fires the `index`th time limit set.
    func fire(_ index: Int) { limits.value[index].stop() }
    func remove() { try? FileManager.default.removeItem(at: root) }
    var helper: String { apps.helper.path }
    /// The config's words for `id`, with `{0}` the helper's path.
    func words(_ id: String, _ before: Bool) throws -> [String] {
        let row = try client(apps.config, id)
        return ((before ? row.before : row.arguments) ?? []).map { $0.replacingOccurrences(of: "{0}", with: helper) }
    }
    /// A program `name` in `folder` that runs `body` with `interpreter`.
    @discardableResult func program(_ folder: URL, _ name: String, _ body: String, interpreter: String = "/bin/sh") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        try Data(("#!" + interpreter + "\n" + body + "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }
    /// The script lines that add one run to `log`: each argument on its line, then its `PATH`, folder and `HOME`, then
    /// `==run==`.
    func records(_ log: String) -> String {
        #"{ for a in "$@"; do printf '%s\n' "$a"; done; printf 'PATH=%s\nPWD=%s\nHOME=%s\n==run==\n' "$PATH" "$(pwd -P)" "$HOME"; } >> '"# + root.appending(path: log).path + "'"
    }
    /// Each run in `log`: its arguments, `PATH`, folder and `HOME`.
    func runs(_ log: String) -> [(arguments: [String], path: String, folder: String, home: String)] {
        let text = (try? String(contentsOf: root.appending(path: log), encoding: .utf8)) ?? ""
        return text.components(separatedBy: "==run==\n").dropLast().map { run in
            var lines = run.components(separatedBy: "\n").dropLast()
            let home = String(lines.removeLast().dropFirst("HOME=".count)), folder = String(lines.removeLast().dropFirst("PWD=".count))
            let path = String(lines.removeLast().dropFirst("PATH=".count))
            return (Array(lines), path, folder, home)
        }
    }
    /// The bench's own folder as `pwd -P` gives it, `/private` included, which every program and shell here runs in as its
    /// home.
    var home: String { realpath(root.path, nil).map { real in defer { free(real) }; return String(cString: real) } ?? root.path }
    /// The process ids a fake wrote to `file`.
    func pids(_ file: String) -> [pid_t] {
        ((try? String(contentsOf: root.appending(path: file), encoding: .utf8)) ?? "").split(separator: "\n").compactMap { pid_t($0) }
    }
}
/// Whether every process in `pids` has ended and been reaped, waiting at most 3 s.
/// A settings file with the AI apps switch saved off.
private func saveSwitchOff(_ root: URL) throws {
    try Data(#"{"version": 1, "launchAtLoginRegistered": false, "mcpServer": false}"#.utf8).write(to: root.appending(path: "settings.json"))
}

private func ended(_ pids: [pid_t]) async throws -> Bool {
    for _ in 0..<300 where pids.contains(where: { kill($0, 0) == 0 }) { try await Task.sleep(for: .milliseconds(10)) }
    return !pids.isEmpty && pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH }
}

// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func connectTurnsTheSwitchOnBeforeAnythingRuns() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let file = bench.root.appending(path: "data/settings.json"), seen = Shared<[Bool]>([])
    let saved: @Sendable () -> Bool = { (try? JSONDecoder().decode(MacSettings.self, from: Data(contentsOf: file)))?.mcpServer == true }
    try bench.program(bench.bin, "claude", "exit 0")
    bench.apps.run = { _, _, _, _, _, _ in seen.value.append(saved()); return .ended(0) }
    #expect(!bench.apps.on)
    await bench.apps.connect("claude-code").value
    #expect(seen.value == [true] && bench.apps.on && bench.apps.outcomes["claude-code"] == .added)
    try await bench.settings.update { $0.mcpServer = false }
    bench.apps.open = { _ in seen.value.append(saved()); return true }
    await bench.apps.connect("cursor").value
    #expect(seen.value == [true, true] && bench.apps.outcomes["cursor"] == .finishIn)
}

// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aSwitchThatCannotBeSavedRunsNothing() async throws {
    let bench = try Bench(write: { _, _ in throw POSIXError(.EIO) }); defer { bench.remove() }
    try bench.program(bench.bin, "claude", bench.records("claude.log"))
    for id in ["claude-code", "cursor"] { await bench.apps.connect(id).value }
    #expect(bench.runs("claude.log").isEmpty && bench.opened.isEmpty && bench.apps.outcomes.isEmpty)
    #expect(bench.apps.saveFailure == .setup("cursor") && !bench.apps.on)
}

// Copy starts connecting its app, so it turns the switch on first, as Connect does; a save that fails copies nothing.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func copyTurnsTheSwitchOnFirst() async throws {
    let bench = try Bench(); defer { bench.remove() }
    #expect(!bench.apps.on)
    await bench.apps.copySetup("claude-desktop").value
    let saved = AppSettings(dir: try DataDir.at(bench.root.appending(path: "data"))).value.mcpServer
    #expect(bench.apps.on && saved)
    #expect(bench.copied == [setupText(try client(bench.apps.config, "claude-desktop"), helper: bench.helper)])
    #expect(bench.apps.outcomes["claude-desktop"] == .copied)
    let refused = try Bench(write: { _, _ in throw POSIXError(.EIO) }); defer { refused.remove() }
    await refused.apps.copySetup("cursor").value
    #expect(refused.copied.isEmpty && refused.apps.saveFailure == .setup("cursor") && refused.apps.outcomes.isEmpty)
}

// A settings file that cannot be read keeps AI apps off, as the helper reads it; Connect and Copy, whose save is refused,
// run, open and copy nothing, and say it was not saved.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func anUnreadableSettingsFileConnectsNothing() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "delia-ai-apps-" + UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = try DataDir.at(root.appending(path: "data")), file = data.root.appending(path: "settings.json")
    try Data(#"{"version": 1, "launchAtLoginRegistered": false, "mcpServer": true}"#.utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
    let settings = AppSettings(dir: data)
    let apps = AiApps(settings: settings, config: try aiAppsConfig(), work: SettingsWork(), launch: [], helperReads: { mcpServerOn(root: data.root) })
    let calls = Shared(0)
    apps.helperAvailable = { _ in true }
    apps.home = root; apps.accountShell = { nil }; apps.isProgram = { $0.lastPathComponent == "claude" }
    apps.run = { _, _, _, _, _, _ in calls.value += 1; return .ended(0) }
    apps.open = { _ in calls.value += 1; return true }; apps.copy = { _ in calls.value += 1; return true }
    #expect(!settings.writable && !settings.value.mcpServer && !apps.on)
    #expect(apps.accessLabel == nil)
    await apps.connect("claude-code").value; await apps.connect("cursor").value; await apps.copySetup("claude-desktop").value
    #expect(calls.value == 0 && apps.saveFailure == .setup("claude-desktop") && !apps.on && apps.outcomes.isEmpty)
    // A previously saved On may become readable during this launch, but Delia still cannot save a revocation.
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    #expect(apps.on && !apps.canChange && apps.accessLabel == S.mcpAccessOn())
    await apps.connect("cursor").value; await apps.copySetup("claude-desktop").value
    #expect(calls.value == 0 && apps.outcomes.isEmpty)
}

// The helper's path, with a space, a quote and Cyrillic in it, is one argument. The add runs in the home folder given, also its `HOME`.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func claudeCodeGetsTheConfigsExactArguments() async throws {
    let bench = try Bench(); defer { bench.remove() }
    try bench.program(bench.bin, "claude", bench.records("claude.log"))
    await bench.apps.connect("claude-code").value
    let runs = bench.runs("claude.log")
    #expect(runs.map(\.arguments) == [try bench.words("claude-code", false)])
    #expect(runs.allSatisfy { $0.folder == bench.home && $0.home == bench.root.path } && runs.count == 1)
    #expect(try bench.words("claude-code", false).last == bench.helper)
    #expect(bench.apps.outcomes["claude-code"] == .added)
}

// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func codexGetsTheConfigsExactArguments() async throws {
    let bench = try Bench(); defer { bench.remove() }
    try bench.program(bench.lib, "codex", bench.records("codex.log") + "\n[ \"$2\" != get ]")
    await bench.apps.connect("codex").value
    let runs = bench.runs("codex.log")
    #expect(runs.map(\.arguments) == [["mcp", "get", "delia"], try bench.words("codex", false)])
    #expect(runs.allSatisfy { $0.folder == bench.home && $0.home == bench.root.path } && runs.count == 2)
    #expect(bench.apps.outcomes["codex"] == .added)
}

// spec: mcp R1. Antigravity's add also replaces. Delia must never run it itself.
@MainActor @Test func antigravityCommandIsOnlyForReviewAndCopy() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let apps = bench.apps
    let row = try client(apps.config, "antigravity")
    #expect(row.program == "agy" && row.connectButton == nil)
    #expect(aiAppName(row.id) == "Google Antigravity")
    try bench.program(bench.lib, "agy", bench.records("agy.log"))
    apps.refresh()
    #expect(apps.found.contains(row.id) && apps.rows.first?.id == row.id)
    await apps.connect(row.id).value
    await apps.connect(row.id, replace: true).value
    #expect(apps.outcomes[row.id] == nil && !apps.on)
    await apps.copySetup(row.id).value
    #expect(apps.outcomes[row.id] == .copied && apps.on)
    let copied = try #require(bench.copied.first)
    #expect(shellWords(copied) == ["agy", "mcp", "add", "--type", "stdio", "delia", "--", bench.helper])
    await apps.copySetup(row.id, entry: true).value
    #expect(apps.outcomes[row.id] == .copiedEntry && bench.copied.count == 2)
    let entry = try #require(bench.copied.dropFirst().first)
    #expect(try command(entry, ["mcpServers", "delia"]) == bench.helper)
    let data = try #require(JSONSerialization.jsonObject(with: Data(entry.utf8)) as? [String: [String: [String: Any]]])
    let tools = try #require(data["mcpServers"]?["delia"]?["enabledTools"] as? [String])
    #expect(tools == ["list_calls", "search_calls", "read_call"])
    apps.copy = { _ in false }
    await apps.copySetup(row.id, entry: true).value
    #expect(apps.outcomes[row.id] == .copyFailed(text: entry, entry: true))
    #expect(bench.runs("agy.log").isEmpty)
}

// spec: mcp R1. A Copilot connection only registers the read-only tools and never replaces another entry.
@MainActor @Test func copilotChecksBeforeAddingAndKeepsAnExistingServer() async throws {
    let config = try aiAppsConfig(), client = try client(config, "copilot")
    #expect(aiAppName(client.id) == "GitHub Copilot")
    #expect(!client.canReplace(.existing) && !client.canReplace(.failed))
    for existing in [true, false] {
        let bench = try Bench(); defer { bench.remove() }
        let status = existing ? "exit 0" : "[ \"$2\" != get ]"
        try bench.program(bench.lib, "copilot", bench.records("copilot.log") + "\n" + status)
        await bench.apps.connect(client.id).value
        await bench.apps.connect(client.id, replace: true).value
        let get = ["mcp", "get", "delia"]
        let add = ["mcp", "add", "--tools", "list_calls,search_calls,read_call", "delia", "--", bench.helper]
        #expect(bench.runs("copilot.log").map(\.arguments) == (existing ? [get] : [get, add]))
        #expect(bench.apps.outcomes[client.id] == (existing ? .existing : .added))
    }
}

// Claude refuses to add a duplicate. Codex overwrites an existing entry on add, and can update without a removal.
// After a move the previous path must survive a second Connect until the user selects Replace.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func replaceUpdatesAnExistingEntryOnlyAfterTheUserAsks() async throws {
    for (id, program) in [("claude-code", "claude"), ("codex", "codex")] {
        let bench = try Bench(); defer { bench.remove() }
        let entry = bench.root.appending(path: "entry").path
        try bench.program(bench.bin, program, """
            for a in "$@"; do last="$a"; done
            case "$2" in
            get) [ '\(program)' = codex ] && [ -f '\(entry)' ] || exit 1;;
            remove) [ '\(program)' = claude ] && [ -f '\(entry)' ] || exit 1; rm '\(entry)';;
            add) [ '\(program)' = claude ] && [ -f '\(entry)' ] && exit 1; printf '%s\\n' "$last" > '\(entry)';;
            *) exit 2;;
            esac
            """)
        let previous = bench.helper
        await bench.apps.connect(id).value
        #expect(bench.apps.outcomes[id] == .added, "\(id)")
        bench.apps.helper = URL(filePath: "/Applications/Delia.app/Contents/MacOS/delia-mcp")
        await bench.apps.connect(id, replace: true).value // no failed add yet
        await bench.apps.connect(id).value
        #expect(bench.apps.outcomes[id] == (program == "codex" ? .existing : .failed))
        #expect(try String(contentsOfFile: entry, encoding: .utf8) == previous + "\n")
        await bench.apps.connect(id, replace: true).value
        #expect(bench.apps.outcomes[id] == .added && (try? String(contentsOfFile: entry, encoding: .utf8)) == bench.helper + "\n", "\(id)")
    }
}

// spec: mcp R1. An update attempt cannot lose a Codex entry to a removal. A timeout cannot authorize a retry.
@MainActor @Test func codexNeverDeletesAnEntryAfterFindingIt() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let apps = bench.apps, calls = Shared<[String]>([])
    apps.isProgram = { _ in true }
    apps.run = { _, words, _, _, _, _ in
        calls.value.append(words[1])
        return words[1] == "get" ? .ended(0) : .ended(1)
    }
    await apps.connect("codex").value
    #expect(apps.outcomes["codex"] == .existing && calls.value == ["get"])
    await apps.connect("codex", replace: true).value
    #expect(apps.outcomes["codex"] == .failed && apps.removedEntries.isEmpty)
    await apps.connect("codex", replace: true).value
    #expect(calls.value == ["get", "add"])
    apps.run = { _, words, _, _, _, _ in calls.value.append(words[1]); return .timedOut }
    await apps.connect("codex").value
    await apps.connect("codex", replace: true).value
    #expect(apps.outcomes["codex"] == .slow && calls.value == ["get", "add", "get"])
}

// spec: mcp R1. A failed lookup or add never authorizes a replacement in Copilot.
@MainActor @Test func copilotStopsOnAnUnexpectedLookupStatusAndPreservesFailedAdds() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let apps = bench.apps, calls = Shared<[String]>([])
    apps.isProgram = { _ in true }
    apps.run = { _, words, _, _, _, _ in calls.value.append(words[1]); return .ended(2) }
    await apps.connect("copilot").value
    #expect(apps.outcomes["copilot"] == .failed && calls.value == ["get"])
    apps.run = { _, words, _, _, _, _ in calls.value.append(words[1]); return .timedOut }
    await apps.connect("copilot").value
    #expect(apps.outcomes["copilot"] == .slow && calls.value == ["get", "get"])
    apps.run = { _, words, _, _, _, _ in calls.value.append(words[1]); return .ended(1) }
    await apps.connect("copilot").value
    await apps.connect("copilot", replace: true).value
    #expect(calls.value == ["get", "get", "get", "add"])
    #expect(apps.outcomes["copilot"] == .failed && apps.removedEntries.isEmpty)
}

// spec: mcp R1. Turning access off while checking for an entry cancels the add.
@MainActor @Test(.timeLimit(.minutes(1)), arguments: ["codex", "copilot"]) func revokingDuringLookupStopsTheAdd(_ id: String) async throws {
    let bench = try Bench(); defer { bench.remove() }
    let apps = bench.apps, calls = Shared<[String]>([]), finish = Shared(false)
    apps.isProgram = { _ in true }
    apps.run = { _, words, _, _, _, _ in
        calls.value.append(words[1])
        while !finish.value { await Task.yield() }
        return .ended(1)
    }
    let task = apps.connect(id)
    try await waitUntil { !calls.value.isEmpty }
    await apps.setSwitch(false)
    finish.value = true
    await task.value
    #expect(calls.value == ["get"] && apps.outcomes.isEmpty && !apps.on)
}

// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedAddAfterTheRemoveShowsOneLineAndCopy() async throws {
    let bench = try Bench(); defer { bench.remove() }
    try bench.program(bench.bin, "claude", #"[ "$2" = remove ] && exit 0; exit 1"#)
    await bench.apps.connect("claude-code").value
    #expect(bench.apps.outcomes["claude-code"] == .failed && !bench.apps.mustMove)
    await bench.apps.connect("claude-code", replace: true).value
    #expect(bench.apps.outcomes["claude-code"] == .removed)
    await bench.apps.copySetup("claude-code").value
    let text = setupText(try client(bench.apps.config, "claude-code"), helper: bench.helper)
    #expect(bench.apps.outcomes["claude-code"] == .copied && bench.copied == [text])
}

// A program that never ends, ignores TERM and leaves a child behind is stopped at its time limit, with
// everything it started; a second click while it runs does nothing.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aProgramThatNeverEndsIsStoppedAtTheTimeLimit() async throws {
    let bench = try Bench(commandSeconds: 20); defer { bench.remove() }
    let pids = bench.root.appending(path: "pids").path
    try bench.program(bench.bin, "claude", "trap '' TERM\necho $$ >> '\(pids)'\nsleep 60 &\necho $! >> '\(pids)'\nsleep 60")
    let first = bench.apps.connect("claude-code")
    try await waitUntil { bench.pids("pids").count == 2 && bench.limits.value.count == 1 } // the add is ready
    await bench.apps.connect("claude-code").value // a second click while it runs
    await bench.apps.copySetup("claude-code").value
    #expect(bench.copied.isEmpty)
    #expect(bench.apps.running == ["claude-code"] && bench.limits.value.count == 1, "the second click started nothing")
    bench.fire(0)
    await first.value
    #expect(bench.limits.value.map(\.seconds) == [20], "the configured limit for add")
    #expect(bench.apps.outcomes["claude-code"] == .slow)
    #expect(try await ended(bench.pids("pids")), "the program and its child have exited")
}

// Once Quit has closed the registry, nothing is started at all: the check, the start and the keeping happen under the
// lock Quit takes. The stand-in start counts its calls and never gives a real process.
// spec: mcp R1
@Test func afterQuitNothingStarts() {
    let groups = ProcessGroups(), starts = Shared(0)
    #expect(groups.start { starts.value += 1; return nil } == nil && starts.value == 1)
    groups.endAll()
    #expect(groups.start { starts.value += 1; return nil } == nil && starts.value == 1)
}

// A program that leaves a child behind, TERM ignored, and ends at once, with success or failure, takes its child with
// it: its whole group gets SIGKILL before Delia reaps it.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aProgramThatEndsAtOnceLeavesNoChildBehind() async throws {
    for (id, program, status, outcome) in [("claude-code", "claude", 0, AiAppOutcome.added), ("codex", "codex", 1, .failed)] {
        let bench = try Bench(); defer { bench.remove() }
        let pids = bench.root.appending(path: "pids").path
        try bench.program(bench.bin, program, "trap '' TERM\nsleep 60 &\necho $! >> '\(pids)'\nexit \(status)")
        await bench.apps.connect(id).value
        #expect(bench.apps.outcomes[id] == outcome && bench.pids("pids").count == (id == "codex" ? 2 : 1), "\(id)")
        #expect(try await ended(bench.pids("pids")), "\(id): the children have exited")
    }
}

// Quit while the login shell is asked, a shell that never answers, ignores TERM and leaves a child: the shell and its
// child are stopped at once, long before `shellSeconds`, and a program started after Quit is stopped as it starts.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func quittingDuringTheShellLookupStopsTheShellAtOnce() async throws {
    let bench = try Bench(shellSeconds: 30); defer { bench.remove() }
    let pids = bench.root.appending(path: "shell-pids").path
    let shell = try bench.program(bench.root.appending(path: "shells"), "zsh", "trap '' TERM\necho $$ >> '\(pids)'\nsleep 60 &\necho $! >> '\(pids)'\nsleep 60")
    bench.apps.accountShell = { shell.path }; bench.apps.systemShells = { [shell.path] }
    try bench.program(bench.bin, "claude", "exit 0")
    let connecting = bench.apps.connect("claude-code")
    try await waitUntil { bench.pids("shell-pids").count == 2 }
    bench.apps.endPrograms() // Quit; the shell's limit never fires here
    #expect(try await ended(bench.pids("shell-pids")), "the shell and its child have exited")
    await connecting.value
    #expect(bench.apps.outcomes["claude-code"] != .added)
}

// spec: mcp R1. The shell can be gone while another writer still holds its output open.
// Exercise both sides of the race with registration, without relying on process scheduling.
@Test(.timeLimit(.minutes(1))) func quitFinishesShellReadsBeforeLateOutputOrEOF() async throws {
    for closed in [false, true] {
        let groups = ProcessGroups(), pipe = Pipe()
        let writer = pipe.fileHandleForWriting
        if closed { groups.endAll() }
        let answer = await groups.readShellOutput(pipe.fileHandleForReading, closing: Data("end".utf8), bytes: 64, seconds: 30) { _, _ in
            groups.endAll()
            try? writer.write(contentsOf: Data("late end".utf8))
            return {}
        }
        try writer.close()
        #expect(answer == nil)
    }
}

// spec: mcp R1. A successful lookup and command must both disarm their clocks even if they finish immediately.
@Test(.timeLimit(.minutes(1))) func completedAssistantWorkDisarmsItsTimeouts() async throws {
    let groups = ProcessGroups(), pipe = Pipe(), cancellations = Mutex(0)
    let clock: TimeLimit = { _, _ in { cancellations.withLock { $0 += 1 } } }
    let bytes = Data("done".utf8)
    try pipe.fileHandleForWriting.write(contentsOf: bytes)
    let text = await groups.readShellOutput(pipe.fileHandleForReading, closing: bytes, bytes: bytes.count, seconds: 30, limit: clock)
    #expect(text == bytes)
    #expect(cancellations.withLock { $0 } == 1)
    let result = await runProgram(URL(filePath: "/usr/bin/true"), [], path: "/usr/bin", folder: FileManager.default.temporaryDirectory,
                                  seconds: 30, limit: clock, groups: groups)
    #expect(result == .ended(0))
    #expect(cancellations.withLock { $0 } == 2)
}

// Quit while a client's command runs, one that never ends, ignores TERM and leaves a child: it and its child are stopped
// at once, long before `commandSeconds`, and the add after it is stopped as it starts.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func quittingDuringAClientCommandStopsItAtOnce() async throws {
    let bench = try Bench(commandSeconds: 30); defer { bench.remove() }
    let pids = bench.root.appending(path: "pids").path
    try bench.program(bench.bin, "codex", "trap '' TERM\necho $$ >> '\(pids)'\nsleep 60 &\necho $! >> '\(pids)'\nsleep 60")
    let connecting = bench.apps.connect("codex")
    try await waitUntil { bench.pids("pids").count == 2 }
    bench.apps.endPrograms() // Quit; the program's limit never fires here
    #expect(try await ended(bench.pids("pids")), "the program and its child have exited")
    await connecting.value
    #expect(bench.apps.outcomes["codex"] == .failed)
    #expect(try await ended(bench.pids("pids")), "nothing started after Quit lives on")
}

// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aProgramThatFailsShowsOneLineAndCopy() async throws {
    let bench = try Bench(); defer { bench.remove() }
    try bench.program(bench.bin, "codex", "exit 3")
    await bench.apps.connect("codex").value
    #expect(bench.apps.outcomes["codex"] == .failed)
    // One that cannot even start, as a script whose interpreter is not there.
    try bench.program(bench.bin, "codex", "", interpreter: "/nonexistent/interpreter")
    await bench.apps.connect("codex").value
    #expect(bench.apps.outcomes["codex"] == .failed)
    await bench.apps.copySetup("codex").value
    #expect(bench.apps.outcomes["codex"] == .copied && bench.copied.count == 1)
}

// A shell that prints a banner first: the `PATH` between the markers counts, and a program only it knows is found and
// runs with its own folder, the `folders`, the shell's `PATH` and Delia's, in that order.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func theLoginShellsPathIsReadBetweenTheMarkers() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let shellBin = bench.root.appending(path: "shell bin", directoryHint: .isDirectory)
    let shell = try bench.program(bench.root.appending(path: "shells"), "zsh", """
        for a in "$@"; do printf '%s\\n' "$a"; done > '\(bench.root.appending(path: "shell-args").path)'
        printf '%s\\n%s\\n' "$(pwd -P)" "$HOME" > '\(bench.root.appending(path: "shell-home").path)'
        echo 'Last login: today on ttys001'
        echo 'PATH=/not/this'
        PATH='\(shellBin.path):/usr/bin:/bin'; export PATH
        eval "$4"
        """)
    bench.apps.accountShell = { shell.path }; bench.apps.systemShells = { ["/bin/zsh", shell.path] }
    try bench.program(shellBin, "claude", bench.records("claude.log"))
    await bench.apps.connect("claude-code").value
    #expect(bench.apps.outcomes["claude-code"] == .added)
    #expect(try String(contentsOf: bench.root.appending(path: "shell-args"), encoding: .utf8) == ["-l", "-i", "-c", bench.apps.config.shellLine].map { $0 + "\n" }.joined())
    #expect(try String(contentsOf: bench.root.appending(path: "shell-home"), encoding: .utf8) == bench.home + "\n" + bench.root.path + "\n")
    let expected = [shellBin.path, bench.bin.path, bench.lib.path, shellBin.path, "/usr/bin", "/bin"].joined(separator: ":") + ":"
    #expect(bench.runs("claude.log").count == 1 && bench.runs("claude.log").allSatisfy { $0.path.hasPrefix(expected) })
}

// A shell that never answers, ignores TERM and leaves a child holding its output is stopped at `shellSeconds` with its
// child; the `folders` still count, and a program that is a `#!/usr/bin/env` script finds its interpreter in one of them.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aShellThatNeverAnswersIsStoppedAndTheFoldersStillCount() async throws {
    let bench = try Bench(shellSeconds: 20); defer { bench.remove() }
    let pids = bench.root.appending(path: "shell-pids").path
    let shell = try bench.program(bench.root.appending(path: "shells"), "bash", """
        trap '' TERM
        echo $$ >> '\(pids)'
        sleep 60 &
        echo $! >> '\(pids)'
        echo 'Welcome'
        sleep 60
        """)
    bench.apps.accountShell = { shell.path }; bench.apps.systemShells = { [shell.path] }
    try bench.program(bench.bin, "claude", "", interpreter: "/usr/bin/env delia-fake-node")
    try bench.program(bench.lib, "delia-fake-node", "shift\n" + bench.records("claude.log"))
    let connecting = bench.apps.connect("claude-code")
    try await waitUntil { bench.pids("shell-pids").count == 2 && bench.limits.value.count == 1 } // the shell is ready
    bench.fire(0)
    await connecting.value
    #expect(bench.limits.value.first?.seconds == 20, "the configured limit")
    #expect(bench.apps.outcomes["claude-code"] == .added)
    #expect(bench.runs("claude.log").map(\.arguments) == [try bench.words("claude-code", false)])
    #expect(bench.pids("shell-pids").count == 2)
    #expect(try await ended(bench.pids("shell-pids")), "the shell and its child have exited")
}

// A shell that floods what it prints past `shellBytes` before its markers is stopped there, its answer dropped; the
// `folders` still count, and a `PATH` it printed after the flood is never used.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aShellThatFloodsItsOutputIsStoppedAndTheFoldersStillCount() async throws {
    let bench = try Bench(shellSeconds: 30); defer { bench.remove() }
    let pids = bench.root.appending(path: "shell-pids").path, shellBin = bench.root.appending(path: "shell bin", directoryHint: .isDirectory)
    let lines = bench.apps.config.shellBytes / 64 * 2 // twice the limit, 64 bytes a line
    let shell = try bench.program(bench.root.appending(path: "shells"), "zsh", """
        trap '' TERM
        echo $$ >> '\(pids)'
        i=0; while [ $i -lt \(lines) ]; do echo 012345678901234567890123456789012345678901234567890123456789012; i=$((i+1)); done
        PATH='\(shellBin.path):/usr/bin:/bin'; export PATH
        eval "$4"
        sleep 60
        """)
    bench.apps.accountShell = { shell.path }; bench.apps.systemShells = { [shell.path] }
    try bench.program(bench.bin, "claude", bench.records("claude.log"))
    await bench.apps.connect("claude-code").value // the shell's limit never fires here: `shellBytes` stops it
    #expect(bench.apps.outcomes["claude-code"] == .added)
    #expect(bench.runs("claude.log").count == 1 && bench.runs("claude.log").allSatisfy { !$0.path.contains(shellBin.path) })
    #expect(try await ended(bench.pids("shell-pids")), "the shell has exited")
}

// fish and tcsh are never asked; the `folders` still count.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aShellDeliaCannotAskIsNotRunAndTheFoldersStillCount() async throws {
    for name in ["tcsh", "fish"] {
        let bench = try Bench(); defer { bench.remove() }
        let shell = try bench.program(bench.root.appending(path: "shells"), name, "touch '\(bench.root.appending(path: "ran").path)'")
        bench.apps.accountShell = { shell.path }; bench.apps.systemShells = { [shell.path] }
        try bench.program(bench.bin, "claude", "exit 0")
        await bench.apps.connect("claude-code").value
        #expect(bench.apps.outcomes["claude-code"] == .added, "\(name)")
        #expect(!FileManager.default.fileExists(atPath: bench.root.appending(path: "ran").path), "\(name)")
    }
}

// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aShellNotInTheSystemsListIsNotRun() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let shell = try bench.program(bench.root.appending(path: "shells"), "zsh", "touch '\(bench.root.appending(path: "ran").path)'")
    bench.apps.accountShell = { shell.path }; bench.apps.systemShells = { ["/bin/zsh", "/bin/bash"] }
    try bench.program(bench.bin, "claude", "exit 0")
    await bench.apps.connect("claude-code").value
    #expect(bench.apps.outcomes["claude-code"] == .added)
    #expect(!FileManager.default.fileExists(atPath: bench.root.appending(path: "ran").path))
}

// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aProgramNotFoundOffersChooseAndRunsTheChosenOne() async throws {
    let bench = try Bench(); defer { bench.remove() }
    await bench.apps.connect("claude-code").value
    #expect(bench.apps.outcomes["claude-code"] == .notFound)
    let chosen = try bench.program(bench.root.appending(path: "somewhere else"), "claude-latest", bench.records("claude.log"))
    let asked = Shared<[String]>([])
    bench.apps.choose = { asked.value.append($0); return chosen }
    await bench.apps.chooseProgram("claude-code").value
    #expect(asked.value == [S.mcpNotFound(S.mcpAppClaudeCode())])
    #expect(bench.apps.outcomes["claude-code"] == .added)
    #expect(bench.runs("claude.log").map(\.arguments) == [try bench.words("claude-code", false)])
    #expect(bench.runs("claude.log").allSatisfy { $0.path.hasPrefix(chosen.deletingLastPathComponent().path + ":") })
    // The next Connect runs the one chosen.
    await bench.apps.connect("claude-code").value
    #expect(bench.runs("claude.log").count == 2)
}

// A check launch's Settings runs no program or shell, opens no link, reveals nothing, chooses nothing and leaves the
// pasteboard alone: stand-ins that record each of those steps, and that find every app, are in place before the check
// launch holds them, so a step the hold misses is recorded, and nothing real could be reached either way.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aCheckLaunchRunsOpensAndCopiesNothing() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "delia-ai-apps-" + UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = try DataDir.at(root.appending(path: "data")), settings = AppSettings(dir: data)
    let calls = Shared<[String]>([]), bin = root.appending(path: "bin", directoryHint: .isDirectory)
    var config = try aiAppsConfig()
    config.folders = [bin.path]
    let apps = AiApps(settings: settings, config: config, work: SettingsWork(), launch: ["Delia", "-DeliaCheckData", root.path], helperReads: { mcpServerOn(root: data.root) },
                      outside: { apps in
        apps.home = root; apps.accountShell = { nil }
        apps.isProgram = { _ in true }; apps.appURL = { _ in URL(filePath: "/Applications/Stand-in.app") }
        apps.run = { _, _, _, _, _, _ in calls.value.append("run"); return .ended(0) }
        apps.open = { _ in calls.value.append("open"); return true }
        apps.reveal = { _ in calls.value.append("reveal") }
        apps.copy = { _ in calls.value.append("copy"); return true }
        apps.choose = { _ in calls.value.append("choose"); return URL(filePath: "/usr/bin/true") }
    })
    apps.refresh()
    #expect(apps.found.isEmpty && !apps.mustMove && apps.rows.map(\.id) == apps.config.clients.map(\.id))
    // Program discovery put back, over fake programs in the test's own folder, so a Connect reaches `run` if the hold
    // missed it.
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    for name in ["claude", "codex", "copilot"] {
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: bin.appending(path: name))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: name).path)
    }
    apps.isProgram = { FileManager.default.isExecutableFile(atPath: $0.path) }
    for row in apps.config.clients {
        await apps.connect(row.id).value; await apps.chooseProgram(row.id).value; await apps.copySetup(row.id).value
    }
    apps.revealApp()
    #expect(apps.outcomes["claude-code"] == .copied && calls.value.isEmpty, "\(calls.value)")
    #expect(apps.on) // the switch is Delia's own file, in the check's own folder
}

// A Delia opened from a disk image, or from where macOS moved it, offers no Connect and no Copy; Show Delia in Finder
// reveals it.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func aDeliaOnAReadOnlyVolumeOffersNoConnect() async throws {
    let bench = try Bench(); defer { bench.remove() }
    try bench.program(bench.bin, "claude", bench.records("claude.log"))
    bench.apps.onReadOnlyVolume = { [app = bench.apps.app] in $0 == app }
    bench.apps.refresh()
    #expect(bench.apps.mustMove)
    for row in bench.apps.config.clients { await bench.apps.connect(row.id).value; await bench.apps.copySetup(row.id).value }
    #expect(bench.runs("claude.log").isEmpty && bench.opened.isEmpty && bench.copied.isEmpty && bench.apps.outcomes.isEmpty && !bench.apps.on)
    bench.apps.revealApp()
    #expect(bench.revealed == [bench.apps.app] && bench.apps.app.lastPathComponent == "Delia.app")
    bench.apps.onReadOnlyVolume = { _ in false }
    bench.apps.helper = URL(filePath: "/private/var/folders/xy/T/AppTranslocation/0A1B/d/Delia.app/Contents/MacOS/delia-mcp")
    bench.apps.refresh()
    #expect(bench.apps.mustMove)
    await bench.apps.connect("claude-code").value
    #expect(bench.runs("claude.log").isEmpty && bench.apps.outcomes.isEmpty)
    bench.apps.helper = URL(filePath: "/Applications/Delia.app/Contents/MacOS/delia-mcp")
    bench.apps.refresh()
    #expect(!bench.apps.mustMove)
}

// Outside a test, programs run in the user's home folder, with it as their `HOME`, and their limits on the wall clock; no
// program is started here.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func programsRunInTheUsersHomeFolder() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "delia-ai-apps-" + UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    var config = try aiAppsConfig()
    config.folders = [root.path]
    let data = try DataDir.at(root.appending(path: "data"))
    let apps = AiApps(settings: AppSettings(dir: data), config: config, work: SettingsWork(), launch: [], helperReads: { mcpServerOn(root: data.root) })
    apps.helperAvailable = { _ in true }
    let folders = Shared<[URL]>([]), clocks = Shared<[TimeLimit]>([])
    apps.accountShell = { nil }; apps.isProgram = { $0.lastPathComponent == "claude" }
    apps.run = { _, _, _, folder, _, limit in folders.value.append(folder); clocks.value.append(limit); return .ended(0) }
    #expect(apps.home == FileManager.default.homeDirectoryForCurrentUser)
    await apps.connect("claude-code").value
    #expect(folders.value == [FileManager.default.homeDirectoryForCurrentUser])
    // The limits' clock is the wall clock: it fires once its seconds have passed, never before.
    let clock = try #require(clocks.value.first), fired = Shared<ContinuousClock.Instant?>(nil), start = ContinuousClock.now
    _ = clock(0.1) { fired.value = .now }
    try await waitUntil { fired.value != nil }
    #expect(try #require(fired.value) - start >= .milliseconds(100))
}

// Quit waits for the switch a Connect saves, as it waits for the switch's own save and Copy's, and never for the app's
// command, which runs after it.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func quitWaitsForConnectsSwitchButNotItsCommand() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    try saveSwitchOff(dir.root)
    let held = Shared(false), release = DispatchSemaphore(value: 0)
    // The settings file's write is held on its worker, as a slow disk would hold it.
    let runtime = try AppRuntime(dir: dir, settingsWrite: { data, url in held.value = true; release.wait(); try writeAtomic(data, to: url) })
    let apps = runtime.aiApps, running = Shared(false), finish = Shared(false)
    apps.home = dir.root; apps.isProgram = { $0.lastPathComponent == "claude" }
    apps.run = { _, _, _, _, _, _ in
        running.value = true
        while !finish.value { try? await Task.sleep(for: .milliseconds(5)) }
        return .ended(0)
    }
    #expect(!quitMustWait(runtime))
    let connecting = apps.connect("claude-code") // the click
    #expect(quitMustWait(runtime), "from the click, before any yield")
    try await waitUntil { held.value }
    #expect(quitMustWait(runtime), "the switch is being saved")
    release.signal()
    try await waitUntil { running.value }
    // Quit's wait leaves Settings' work a turn after the save ends; the command, held below, is still running then.
    try await waitUntil { !quitMustWait(runtime) }
    #expect(running.value && !finish.value, "the app's command runs, and is not waited for")
    finish.value = true
    await connecting.value
    #expect(apps.outcomes["claude-code"] == .added && mcpServerOn(root: dir.root))
}

// Copy and Choose… take Quit's wait at the click too, before any yield, and let it go once their switch is saved.
// spec: mcp R1
@MainActor @Test(.timeLimit(.minutes(1))) func quitWaitsFromTheClickOfCopyAndChoose() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), apps = runtime.aiApps // held: its run and copy do nothing
    apps.home = dir.root; apps.choose = { _ in URL(filePath: "/nonexistent/claude") }
    let clicks: [(String, @MainActor () -> Task<Void, Never>)] = [("copy", { apps.copySetup("claude-desktop") }), ("choose", { apps.chooseProgram("claude-code") })]
    for (name, click) in clicks {
        try await runtime.appSettings.update { $0.mcpServer = false }
        #expect(!quitMustWait(runtime), "\(name)")
        let clicked = click()
        #expect(quitMustWait(runtime), "\(name): from the click, before any yield")
        await clicked.value
        #expect(mcpServerOn(root: dir.root), "\(name)")
        try await waitUntil { !quitMustWait(runtime) }
    }
}

// Found apps come first, each group in the config's order; finding them runs no program.
// spec: mcp R1
@MainActor @Test func foundAppsComeFirst() throws {
    let bench = try Bench(); defer { bench.remove() }
    try bench.program(bench.lib, "codex", bench.records("codex.log"))
    try bench.program(bench.bin, "agy", bench.records("agy.log"))
    bench.apps.appURL = { $0 == "com.todesktop.230313mzl4w4u92" ? URL(filePath: "/Applications/Cursor.app") : nil }
    let original = bench.apps.config.clients.map(\.id)
    #expect(bench.apps.rows.map(\.id) == original)
    bench.apps.refresh()
    let found = ["codex", "antigravity", "cursor"]
    let others = original.filter { !found.contains($0) }
    #expect(bench.apps.rows.map(\.id) == found + others)
    #expect(bench.apps.found == Set(found))
    #expect(bench.runs("codex.log").isEmpty && bench.runs("agy.log").isEmpty)
}

// spec: mcp R1. Access may be withdrawn while the client is removing its old entry.
@MainActor @Test(.timeLimit(.minutes(1))) func interruptedReplacementStillReportsTheRemovedEntry() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let removing = Shared(false), answer = Shared(false), adds = Shared(0)
    bench.apps.isProgram = { _ in true }
    bench.apps.run = { _, words, _, _, _, _ in
        if words.contains("remove") {
            removing.value = true
            while !answer.value { await Task.yield() }
            return .ended(0)
        }
        adds.value += 1
        return .ended(1)
    }
    await bench.apps.connect("claude-code").value
    let task = bench.apps.connect("claude-code", replace: true)
    try await waitUntil { removing.value }
    await bench.apps.setSwitch(false)
    answer.value = true
    await task.value
    #expect(!bench.apps.on && adds.value == 1 && bench.apps.outcomes["claude-code"] == .removed)
    await bench.apps.setSwitch(false)
    #expect(bench.apps.outcomes["claude-code"] == .removed)
}

// spec: mcp R1. An older save coming back cannot let a new action past Off while its write is pending.
@MainActor @Test(.timeLimit(.minutes(1))) func onlyTheOffSaveCanFinishRevocation() async throws {
    let writes = Shared(0), release = DispatchSemaphore(value: 0)
    let bench = try Bench(write: { data, url in
        writes.value += 1
        release.wait()
        try writeAtomic(data, to: url)
    })
    defer { release.signal(); release.signal(); bench.remove() }
    let enabling = Task { await bench.apps.setSwitch(true) }
    try await waitUntil { writes.value == 1 }
    let revoking = Task { await bench.apps.setSwitch(false) }
    try await waitUntil { bench.apps.switchingOff }
    release.signal()
    await enabling.value
    try await waitUntil { writes.value == 2 }
    #expect(bench.apps.switchingOff)
    await bench.apps.copySetup("other-mcp").value
    #expect(bench.copied.isEmpty)
    release.signal()
    await revoking.value
    #expect(!bench.apps.on && !bench.apps.switchingOff)
}

// spec: mcp R1. An app already removed its old entry. A failed retry cannot erase that warning.
@MainActor @Test(.timeLimit(.minutes(1))) func anUnsuccessfulRetryPreservesTheRemovalWarning() async throws {
    let refuse = Shared(false)
    let bench = try Bench(write: { data, file in
        if refuse.value { throw POSIXError(.EIO) }
        try writeAtomic(data, to: file)
    })
    defer { bench.remove() }
    let apps = bench.apps, id = "claude-code"
    apps.isProgram = { _ in true }
    apps.run = { _, words, _, _, _, _ in .ended(words.contains("remove") ? 0 : 1) }
    await apps.connect(id).value
    await apps.connect(id, replace: true).value
    await apps.setSwitch(false)
    #expect(apps.outcomes[id] == .removed)
    refuse.value = true
    await apps.copySetup(id).value
    #expect(bench.copied.isEmpty && apps.outcomes[id] == .removed)
    await apps.connect(id).value
    #expect(apps.saveFailure == .setup(id) && apps.outcomes[id] == .removed)
    refuse.value = false
    let started = Shared(false), finish = Shared(false)
    apps.run = { _, _, _, _, _, _ in
        started.value = true
        while !finish.value { await Task.yield() }
        return .ended(1)
    }
    let retry = apps.connect(id)
    try await waitUntil { started.value }
    await apps.setSwitch(false)
    finish.value = true
    await retry.value
    #expect(!apps.on && apps.outcomes[id] == .removed)
}

// spec: mcp R1. A wrong program may be picked again, and an ordinary retry looks for the app anew.
@MainActor @Test func choosingAgainAfterTheWrongProgramNeverNeedsARelaunch() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let wrong = try bench.program(bench.root, "another-program", "exit 1")
    bench.apps.choose = { _ in wrong }
    await bench.apps.chooseProgram("codex").value
    #expect(bench.apps.outcomes["codex"] == .failed)
    let good = try bench.program(bench.bin, "codex", "[ \"$2\" != get ]")
    await bench.apps.connect("codex").value
    #expect(bench.apps.outcomes["codex"] == .added)
    let missing = bench.root.appending(path: "missing")
    bench.apps.choose = { _ in missing }
    await bench.apps.chooseProgram("codex").value
    #expect(bench.apps.outcomes["codex"] == .notFound)
    bench.apps.choose = { _ in good }
    await bench.apps.chooseProgram("codex").value
    #expect(bench.apps.outcomes["codex"] == .added)
}

// spec: mcp R1. Successful setup supersedes an earlier save failure. VoiceOver hears a new failure.
@MainActor @Test func stepErrorsAreAnnouncedAndASuccessfulRetryClearsTheFailure() async throws {
    let fail = Shared(false)
    let bench = try Bench(write: { data, file in
        if fail.value { throw POSIXError(.EIO) }
        try writeAtomic(data, to: file)
    })
    defer { bench.remove() }
    var notices: [String] = []
    bench.apps.announce = { notices.append($0) }
    await bench.apps.setSwitch(true)
    fail.value = true
    await bench.apps.setSwitch(false)
    #expect(bench.apps.saveFailure == .toggle && notices == [S.mcpNotSaved()])
    fail.value = false
    await bench.apps.connect("cursor").value
    #expect(bench.apps.saveFailure == nil && bench.apps.outcomes["cursor"] == .finishIn)
    bench.apps.helperAvailable = { _ in false }
    await bench.apps.connect("cursor").value
    #expect(notices.last == S.mcpHelperMissing())
}

// spec: mcp R1. Only a confirmed add can retire the warning, even after another failure or a copy.
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyAfterAFailedRetryKeepsTheRemovalWarning() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let apps = bench.apps, id = "claude-code"
    let removals = Shared(0)
    apps.isProgram = { _ in true }
    apps.run = { _, words, _, _, _, _ in
        if words.contains("remove") { removals.value += 1; return .ended(0) }
        return .ended(1)
    }
    await apps.connect(id).value
    await apps.connect(id, replace: true).value
    await apps.connect(id).value
    await apps.connect(id, replace: true).value
    #expect(removals.value == 1)
    await apps.copySetup(id).value
    #expect(apps.outcomes[id] == .copied)
    await apps.setSwitch(false)
    #expect(apps.outcomes[id] == .removed)
    apps.run = { _, _, _, _, _, _ in .ended(0) }
    await apps.connect(id).value
    #expect(apps.outcomes[id] == .added)
    await apps.setSwitch(false)
    #expect(apps.outcomes[id] == nil)
}

// spec: mcp R1 R2. The settings file was readable at launch, then changed under a setup page.
@MainActor @Test(.timeLimit(.minutes(1))) func aStaleSetupCannotOverwriteUnreadableSettingsWithOn() async throws {
    let bench = try Bench(); defer { bench.remove() }
    let apps = bench.apps
    let file = bench.root.appending(path: "data/settings.json")
    try Data("{".utf8).write(to: file)
    await apps.copySetup("other-mcp").value
    await apps.connect("cursor").value
    await apps.setSwitch(true)
    #expect(!apps.on && bench.copied.isEmpty && bench.opened.isEmpty)
    #expect(try Data(contentsOf: file) == Data("{".utf8))
    await apps.setSwitch(false)
    #expect(!apps.on && !apps.helperReads())
    #expect(try JSONDecoder().decode(MacSettings.self, from: Data(contentsOf: file)).mcpServer == false)
    await apps.copySetup("other-mcp").value
    #expect(bench.copied.count == 1 && apps.on && apps.helperReads())
}
