// Settings › AI apps (docs/specs/mcp.md R1): the texts Copy gives and the links Connect opens, and the flows, with fake
// programs and a fake shell written into a temporary folder. No real AI app, login shell or link is ever run or opened.
import AppKit
import DeliaStore
import Foundation
import Testing

/// The checkout's `mcp-mac.json`, as the host copies it.
func aiAppsConfig() throws -> AiAppsConfig {
    let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/config/mcp-mac.json")
    return try JSONDecoder().decode(AiAppsConfig.self, from: Data(contentsOf: file))
}
private func client(_ config: AiAppsConfig, _ id: String) throws -> AiClient { try #require(config.clients.first { $0.id == id }) }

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
    #expect(config.clients.map(\.id) == ["claude-code", "codex", "claude-desktop", "cursor", "vscode"])
    for id in ["claude-code", "codex"] {
        let row = try client(config, id), text = setupText(row, helper: helper)
        #expect(shellWords(text) == row.copy.split(separator: " ").map { $0 == "{0}" ? helper : String($0) }, "\(id)")
    }
    for id in ["claude-desktop", "cursor"] {
        #expect(try command(setupText(client(config, id), helper: helper), ["mcpServers", "delia"]) == helper, "\(id)")
    }
    let code = shellWords(setupText(try client(config, "vscode"), helper: helper))
    #expect(code.count == 3 && code.prefix(2) == ["code", "--add-mcp"])
    #expect(try command(code.last ?? "") == helper)
    let cursor = try #require(installLink(client(config, "cursor"), helper: helper))
    let encoded = try #require(URLComponents(url: cursor, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "config" }?.value)
    #expect(try command(String(decoding: #require(Data(base64Encoded: encoded)), as: UTF8.self)) == helper)
    let vscode = try #require(installLink(client(config, "vscode"), helper: helper))
    #expect(try command(#require(vscode.query(percentEncoded: false))) == helper)
    // Only the apps that have a link make one.
    #expect(try installLink(client(config, "claude-code"), helper: helper) == nil)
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
