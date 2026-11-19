// Spec: docs/specs/mcp.md
// The local MCP server's reads of the data folder (R2, R7): its switch, its ready calls and their summaries, read without
// creating, renaming or setting aside anything, as Windows' `NoteStore::existing` and `mcp_server_on`.
import DeliaCore
import Foundation

/// R2: whether `settings.json` in `root` turns the server on: an object of version 1 whose `mcpServer` is true, read as the
/// app's settings read it. No file, a file that cannot be read or one of another shape reads as off, and stays as it is.
public func mcpServerOn(root: URL) -> Bool {
    struct Switch: Decodable { let version: Int, mcpServer: Bool }
    guard let data = try? Data(contentsOf: root.appending(path: "settings.json")),
          let file = try? JSONDecoder().decode(Switch.self, from: data) else { return false }
    return file.version == 1 && file.mcpServer
}
