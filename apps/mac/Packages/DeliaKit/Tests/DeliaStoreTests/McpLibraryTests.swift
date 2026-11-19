// The local MCP server's reads of the data folder (docs/specs/mcp.md R2): the switch, read without changing anything.
import DeliaCore
import DeliaStore
import Foundation
import Testing

/// A new temporary folder and its cleanup.
private func temporaryFolder() throws -> (URL, () -> Void) {
    let root = FileManager.default.temporaryDirectory.appending(path: "delia-mcp-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return (root, { try? FileManager.default.removeItem(at: root) })
}

// spec: mcp R2
@Test func aSettingsFileOfAnotherVersionOrShapeReadsAsOff() throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    #expect(!mcpServerOn(root: root), "no settings file")
    let file = root.appending(path: "settings.json")
    for (text, on) in [("{\"version\": 1, \"mcpServer\": true, \"welcomed\": true}", true), ("{\"version\": 1, \"mcpServer\": false}", false),
                       ("{\"version\": 1}", false), ("{\"version\": 2, \"mcpServer\": true}", false),
                       ("{\"version\": 1, \"mcpServer\": \"true\"}", false), ("{\"version\": 1, \"mcpServer\": 1}", false),
                       ("{\"version\": true, \"mcpServer\": true}", false), ("not json", false),
                       ("[{\"version\": 1, \"mcpServer\": true}]", false)] {
        try Data(text.utf8).write(to: file)
        #expect(mcpServerOn(root: root) == on, "\(text)")
        #expect(try Data(contentsOf: file) == Data(text.utf8) && !FileManager.default.fileExists(atPath: file.path + ".bad"), "\(text)")
    }
}
