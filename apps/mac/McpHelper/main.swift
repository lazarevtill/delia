// Spec: docs/specs/mcp.md
// The local MCP server's helper (R2), `Delia.app/Contents/MacOS/delia-mcp`: an AI app starts it and talks to it over
// standard input and output, one JSON-RPC message per line, as Windows' `delia-mcp.rs`. For a program in Contents/MacOS
// the main bundle is the app, so its config, limits and version are the app's own. It blocks on its input, so it uses no
// CPU while it waits, and exits when the input ends. It writes to its standard output only replies, and keeps no log.
import DeliaCore
import DeliaStore
import Foundation

struct AppConfig: Decodable { let identifier: String }

/// The app's bundled `<name>.json`.
func bundled<T: Decodable>(_ name: String) throws -> T {
    guard let url = Bundle.main.url(forResource: name, withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
}

/// All of `text` and a line break to standard output; false once the app stopped reading.
func emit(_ text: String) -> Bool {
    var bytes = Array((text + "\n").utf8)[...]
    while !bytes.isEmpty {
        let written = bytes.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress, $0.count) }
        if written < 0 && errno == EINTR { continue }
        guard written > 0 else { return false }
        bytes = bytes.dropFirst(written)
    }
    return true
}

/// R2, R3: one line in, at most one reply out, until the input ends or the app stops reading. The input is read as bytes
/// split at line feeds: a line that is not UTF-8 is not JSON either, never one repaired as `readLine` would. Each byte is
/// searched for a line feed once, and the lines served leave the buffer once a read, so a long line costs linear work.
func serve(_ server: inout McpServer, parseError: String) {
    var pending: [UInt8] = [], block = [UInt8](repeating: 0, count: 65536), ended = false
    // The next line starts at `start`; the bytes before `searched` hold no line feed after it.
    var start = 0, searched = 0
    while !ended {
        let count = read(STDIN_FILENO, &block, block.count)
        if count < 0 && errno == EINTR { continue }
        guard count >= 0 else { return }
        ended = count == 0
        pending += block[..<count]
        // At the end, a last line without its line break is a line too.
        while let end = pending[searched...].firstIndex(of: 10) ?? (ended && start < pending.count ? pending.endIndex : nil) {
            var line = pending[start..<end]
            while line.last == 13 { line = line.dropLast() }
            // The request's Foundation objects go with its reply, never kept for the whole session.
            let written = autoreleasepool {
                let reply = if let text = String(validating: line, as: UTF8.self) { server.handle(text) } else { parseError }
                return reply.map(emit) ?? true
            }
            start = min(end + 1, pending.endIndex); searched = start
            if !written { return }
        }
        searched = pending.count
        if start > 0 { pending.removeSubrange(..<start); searched -= start; start = 0 }
    }
}

func run() -> Int32 {
    // A check folder is a Debug build's alone: `checkDataURL` also takes one in a build for the UI check, so any other
    // build refuses the argument here, before it reads or writes anything.
    let checkData: URL?
    #if DEBUG
    do {
        checkData = try checkDataURL(UserDefaults.standard.string(forKey: "DeliaCheckData"),
                                     supplied: CommandLine.arguments.contains("-DeliaCheckData"))
    } catch { return 1 }
    #else
    guard !CommandLine.arguments.contains("-DeliaCheckData") else { return 1 }
    checkData = nil
    #endif
    let config: McpConfig, capture: CaptureConfig, app: AppConfig
    do { config = try bundled("mcp"); capture = try bundled("recording"); app = try bundled("app") } catch { return 1 }
    guard let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return 1 }
    // R2: the data folder is found, never made; none reads as the switch off.
    let root = checkData ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        .flatMap { $0.path.hasPrefix("/") ? $0.appending(path: app.identifier, directoryHint: .isDirectory) : nil }
    // A write to an app that stopped reading fails and ends the helper, instead of a signal ending it.
    signal(SIGPIPE, SIG_IGN)
    var server = McpServer(config: config, library: ReadOnlyLibrary(root: root, headerLimit: capture.mac.headerLimitBytes),
                           version: version, labels: readCallLabels())
    serve(&server, parseError: McpServer.parseError(config))
    return 0
}

exit(run())
