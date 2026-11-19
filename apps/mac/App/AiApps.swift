// Spec: docs/specs/mcp.md
// Settings › AI apps (R1): the texts Copy gives and the links Connect opens for each AI app, with the full path of the
// helper beside the app's executable, from `shared/config/mcp-mac.json`.

import Foundation

/// `shared/config/mcp-mac.json`: the helper's name, the time limits, the shells Delia asks, the folders it looks in, and
/// each AI app's setup, in the order Settings lists them.
struct AiAppsConfig: Decodable, Sendable {
    var helper: String
    var shellSeconds: Double
    var commandSeconds: Double
    var shells: [String]
    var shellLine: String
    var folders: [String]
    var clients: [AiClient]
}

/// One AI app: a `command` Delia runs, a `link` it opens, or a `copy` the user pastes. `{0}` in each text is the helper.
struct AiClient: Decodable, Sendable {
    enum Kind: String, Decodable, Sendable { case command, copy, link }
    enum Encoding: String, Decodable, Sendable { case base64, percent }
    let id: String
    let kind: Kind
    let copy: String
    var program: String?
    var before: [String]?
    var arguments: [String]?
    var bundleIds: [String]?
    var link: String?
    var payload: String?
    var encoding: Encoding?
    /// Its Copy gives an entry for the app's own settings, not a line for Terminal.
    var copiesAnEntry: Bool { copy.hasPrefix("{") }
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

/// What Copy gives for `client`: `{0}` is the JSON string of the path in an entry, the shell-quoted path in a command, and
/// the shell-quoted payload in a link app's command.
func setupText(_ client: AiClient, helper: String) -> String {
    let filled = client.copiesAnEntry ? jsonString(helper) : client.kind == .command ? shellQuoted(helper) : shellQuoted(payload(client, helper: helper))
    return client.copy.replacingOccurrences(of: "{0}", with: filled)
}

/// The link Connect opens for a link app: its payload with the path as a JSON string, then base64 with `+`, `/` and `=`
/// percent-encoded, or percent-encoded whole; nil for an app without a link.
func installLink(_ client: AiClient, helper: String) -> URL? {
    guard let link = client.link, let encoding = client.encoding else { return nil }
    let text = payload(client, helper: helper)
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
