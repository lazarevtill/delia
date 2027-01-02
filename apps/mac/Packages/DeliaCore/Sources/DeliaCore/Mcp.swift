// Spec: docs/specs/mcp.md
// The local MCP server's protocol (R3 to R11), as Windows' `delia-mcp/src/lib.rs`: one JSON-RPC message in, at most one
// reply out, over the ready calls a library reads without changing anything. Modern requests (per-request `_meta`) are
// served on their own; `initialize` starts the legacy revision for the rest of the process. No I/O.
import Foundation

/// `shared/config/mcp.json`, without the setup texts Windows shows.
public struct McpConfig: Decodable, Sendable {
    public struct Server: Decodable, Sendable { public let name, title: String }
    public struct Versions: Decodable, Sendable {
        public let modern, legacy: [String]
        public let outputSchemaSince: String
    }
    /// R4: how long a client may keep `server/discover`'s and `tools/list`'s answers, and for whom.
    public struct Cache: Decodable, Sendable { public let ttlMs: Int, scope: String }
    public struct Limits: Decodable, Sendable {
        public let pendingRequests: Int
        public let listDefault, listMax, searchDefault, searchMax, queryMaxChars, snippetsPerCall, snippetChars, readChars: Int
    }
    public struct Tool: Decodable, Sendable { public let name, title, description: String }
    public struct Messages: Decodable, Sendable { public let off, notFound, badArguments, unreadable, part, lastPart, noPart: String }
    public struct Errors: Decodable, Sendable {
        public let parse, invalidRequest, methodNotFound, invalidParams, missingMeta, unsupportedVersion, unknownTool: String
    }
    public let server: Server
    public let versions: Versions
    public let cache: Cache
    public let instructions: String
    public let limits: Limits
    public let tools: [Tool]
    public let messages: Messages
    public let errors: Errors
}

/// The data folder as the server reads it (R2, R7). `switchOn` is read again for every tool call. `calls` gives the ready
/// calls, newest first; `call` gives nil for no such ready call; both throw when the notes cannot be read. `summary` is nil
/// for none, also for a summary file that is broken or newer.
public protocol McpLibrary: Sendable {
    func switchOn() -> Bool
    func calls(stoppingIf stopped: @Sendable () -> Bool) throws -> [NoteHeader]
    func call(_ id: String) throws -> StoredNote?
    func summary(_ id: String) -> String?
}

private let versionKey = "io.modelcontextprotocol/protocolVersion"
private let capabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
private let serverInfoKey = "io.modelcontextprotocol/serverInfo"

/// One server process: its library, how it names itself, the export's words and the legacy revision `initialize` chose (R5).
public struct McpServer: Sendable {
    let config: McpConfig, library: any McpLibrary, version: String, labels: ExportLabels
    var legacy: String?
    private var current: McpRequest?
    private var stopped: Bool { current?.stopped == true }

    public init(config: McpConfig, library: any McpLibrary, version: String, labels: ExportLabels) {
        self.config = config; self.library = library; self.version = version; self.labels = labels
    }

    /// R3: the reply to one line of input, as one line, or nil for a blank line or a notification.
    public mutating func handle(_ line: String) -> String? {
        if line.unicodeScalars.allSatisfy(\.properties.isWhitespace) { return nil }
        guard let message = Self.parse(line) else { return Self.parseError(config) }
        return reply(message).map(Self.line)
    }

    static func parse(_ line: String) -> Any? {
        // No JSON holds a NUL byte or starts with a byte order mark, though JSONSerialization would take either as another
        // encoding; and a number past what a reply can write, such as 1e400, is none either, as Windows reads it.
        guard !line.utf8.contains(0), !line.utf8.starts(with: [0xEF, 0xBB, 0xBF]),
              let message = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed),
              JSONSerialization.isValidJSONObject([message]) else { return nil }
        return message
    }

    mutating func process(_ request: McpRequest) -> String? {
        current = request
        defer { current = nil }
        guard !stopped else { return nil }
        return request.message.withLock { value in
            guard let value else { return Self.parseError(config) }
            return reply(value).map(Self.line)
        }
    }

    /// R3: the reply to a line that is not JSON, as one line; also to one that is not UTF-8, which the helper reads.
    public static func parseError(_ config: McpConfig) -> String { line(error(nil, -32700, config.errors.parse)) }

    private mutating func reply(_ message: Any) -> [String: Any]? {
        guard let object = message as? [String: Any] else { return Self.error(nil, -32600, config.errors.invalidRequest) }
        let id = object["id"], usable: Any? = id is String || mcpInteger(id) != nil ? id : nil
        guard object["jsonrpc"] as? String == "2.0", let method = object["method"] as? String else {
            return Self.error(usable, -32600, config.errors.invalidRequest)
        }
        guard id != nil else { return nil } // a notification
        guard let id = usable else { return Self.error(nil, -32600, config.errors.invalidRequest) }
        let params = object["params"], meta = (params as? [String: Any])?["_meta"] as? [String: Any]
        if let asked = meta?[versionKey] { return modern(id, method, params, meta, asked) }
        if method == "initialize" { return initialize(id, params) }
        guard legacy != nil else { return Self.error(id, -32602, config.errors.missingMeta) }
        switch result(method, params, modern: false) {
        case .success(let result): return ["jsonrpc": "2.0", "id": id, "result": result]
        case .failure(let failure): return Self.error(id, failure.code, failure.message)
        }
    }

    /// R4: a request of a per-request revision.
    private func modern(_ id: Any, _ method: String, _ params: Any?, _ meta: [String: Any]?, _ asked: Any) -> [String: Any] {
        guard let asked = asked as? String else { return Self.error(id, -32602, config.errors.invalidParams) }
        guard config.versions.modern.contains(asked) else {
            return Self.error(id, -32022, config.errors.unsupportedVersion, data: ["supported": config.versions.modern, "requested": asked])
        }
        guard meta?[capabilitiesKey] is [String: Any] else { return Self.error(id, -32602, config.errors.missingMeta) }
        switch result(method, params, modern: true) {
        case .success(var result):
            if method == "server/discover" || method == "tools/list" {
                result["ttlMs"] = config.cache.ttlMs; result["cacheScope"] = config.cache.scope
            }
            result["resultType"] = "complete"
            result["_meta"] = [serverInfoKey: serverInfo]
            return ["jsonrpc": "2.0", "id": id, "result": result]
        case .failure(let failure): return Self.error(id, failure.code, failure.message)
        }
    }

    /// R5: the legacy handshake, which serves this process's later legacy requests.
    private mutating func initialize(_ id: Any, _ params: Any?) -> [String: Any] {
        let asked = (params as? [String: Any])?["protocolVersion"] as? String
        let chosen = asked.flatMap { config.versions.legacy.contains($0) ? $0 : nil } ?? config.versions.legacy.first ?? ""
        legacy = chosen
        return ["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": chosen, "capabilities": ["tools": [:] as [String: Any]],
                                                       "serverInfo": serverInfo, "instructions": config.instructions]]
    }

    private var serverInfo: [String: Any] { ["name": config.server.name, "title": config.server.title, "version": version] }

    private struct Failure: Error { let code: Int, message: String }

    /// R4 and R5: server/discover belongs to the modern revision and ping to the legacy handshake.
    private func result(_ method: String, _ params: Any?, modern: Bool) -> Result<[String: Any], Failure> {
        switch method {
        case "server/discover" where modern:
            .success(["supportedVersions": config.versions.modern, "capabilities": ["tools": [:] as [String: Any]],
                      "instructions": config.instructions])
        case "ping" where !modern: .success([:])
        case "tools/list": .success(["tools": toolsList(outputSchemas: modern || (legacy ?? "") >= config.versions.outputSchemaSince)])
        case "tools/call": toolsCall(params)
        default: .failure(Failure(code: -32601, message: config.errors.methodNotFound))
        }
    }

    /// R6: the tools in the config's order, with their schemas and limits.
    private func toolsList(outputSchemas: Bool) -> [[String: Any]] {
        let limits = config.limits
        return config.tools.map { tool in
            let schema: [String: Any] = switch tool.name {
            case "list_calls": ["type": "object", "properties": ["limit": ["type": "integer", "minimum": 1, "maximum": limits.listMax]],
                                "additionalProperties": false]
            case "search_calls": ["type": "object", "properties": [
                "query": ["type": "string", "minLength": 1, "maxLength": limits.queryMaxChars],
                "limit": ["type": "integer", "minimum": 1, "maximum": limits.searchMax]], "required": ["query"], "additionalProperties": false]
            default: ["type": "object", "properties": ["id": ["type": "string"], "part": ["type": "integer", "minimum": 1]],
                      "required": ["id"], "additionalProperties": false]
            }
            var entry: [String: Any] = ["name": tool.name, "title": tool.title, "description": tool.description, "inputSchema": schema,
                                        "annotations": ["readOnlyHint": true, "openWorldHint": false]]
            if outputSchemas { entry["outputSchema"] = outputSchema(tool.name) }
            return entry
        }
    }

    /// R6, R8, R9: the two structured results have the same envelope. read_call returns Markdown only.
    private func outputSchema(_ name: String) -> [String: Any]? {
        func object(_ properties: [String: Any], _ required: [String]) -> [String: Any] {
            ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
        }
        let text = ["type": "string"], limits = config.limits
        var fields: [String: Any] = ["id": text, "title": text, "start": text]
        var required = ["id", "title", "start"]
        let maximum: Int
        switch name {
        case "list_calls":
            maximum = limits.listMax
            fields["minutes"] = ["type": "integer", "minimum": 1] as [String: Any]
            fields["summary"] = ["type": "boolean"]
            required += ["minutes", "summary"]
        case "search_calls":
            maximum = limits.searchMax
            let field: [String: Any] = ["type": "string", "enum": ["title", "myNotes", "summary", "transcript"]]
            let snippet = object(["in": field, "text": text], ["in", "text"])
            fields["snippets"] = ["type": "array", "items": snippet, "maxItems": limits.snippetsPerCall] as [String: Any]
            required.append("snippets")
        default: return nil
        }
        let calls: [String: Any] = ["type": "array", "items": object(fields, required), "maxItems": maximum]
        return object(["calls": calls], ["calls"])
    }

    /// R6: a tool call; a protocol error as a failure, every other outcome as a result.
    private func toolsCall(_ params: Any?) -> Result<[String: Any], Failure> {
        let invalid = Failure(code: -32602, message: config.errors.invalidParams)
        guard let params = params as? [String: Any], let name = params["name"] as? String else { return .failure(invalid) }
        let arguments: [String: Any]
        switch params["arguments"] {
        case nil: arguments = [:]
        case let given as [String: Any]: arguments = given
        default: return .failure(invalid)
        }
        guard config.tools.contains(where: { $0.name == name }) else {
            return .failure(Failure(code: -32602, message: fill(config.errors.unknownTool, name)))
        }
        guard library.switchOn() else { return .success(Self.refused(config.messages.off)) }
        let limits = config.limits
        let outcome: [String: Any]? = switch name {
        case "list_calls": limit(arguments, ["limit"], limits.listDefault, limits.listMax).map(listCalls)
        case "search_calls": query(arguments).flatMap { query in
            limit(arguments, ["query", "limit"], limits.searchDefault, limits.searchMax).map { searchCalls(query, $0) }
        }
        default: readArguments(arguments).map { readCall($0.id, part: $0.part) }
        }
        // R2: access can change while a long scan is reading the library.
        guard !stopped, library.switchOn() else { return .success(Self.refused(config.messages.off)) }
        return .success(outcome ?? Self.refused(config.messages.badArguments))
    }

    /// R8.
    private func listCalls(_ limit: UInt64) -> [String: Any] {
        let calls: [NoteHeader]
        do { calls = try library.calls(stoppingIf: { stopped }) } catch { return unreadable(error) }
        var rows: [[String: Any]] = []
        for call in calls.prefix(Int(limit)) {
            if stopped { break }
            rows.append(["id": call.id, "title": call.title, "start": call.startLocal,
                         "minutes": callMinutes(startMs: call.startMs, endMs: call.endMs),
                         "summary": library.summary(call.id) != nil])
        }
        return Self.structured(["calls": rows])
    }

    /// R9.
    private func searchCalls(_ query: String, _ limit: UInt64) -> [String: Any] {
        let calls: [NoteHeader]
        do { calls = try library.calls(stoppingIf: { stopped }) } catch { return unreadable(error) }
        let words = Search.words(query)
        var found: [[String: Any]] = []
        for header in calls {
            if stopped || found.count == Int(limit) { break }
            // A call whose file cannot be read now is left out, as the notes list leaves it (note R6).
            guard let note = try? library.call(header.id),
                  let snippets = Search.found(Search.Text(note: note, summary: library.summary(header.id)), words: words,
                                              maxChars: config.limits.snippetChars, perCall: config.limits.snippetsPerCall) else { continue }
            found.append(["id": note.header.id, "title": note.header.title, "start": note.header.startLocal,
                          "snippets": snippets.map { ["in": $0.field, "text": $0.text] }])
        }
        return Self.structured(["calls": found])
    }

    /// R10: the call's export with its summary, or the `part` of it that was asked for.
    private func readCall(_ id: String, part: UInt64) -> [String: Any] {
        let note: StoredNote
        do {
            guard let found = try library.call(id) else { return Self.refused(fill(config.messages.notFound, id)) }
            note = found
        } catch { return unreadable(error) }
        guard !stopped else { return [:] } // The transport discards the whole reply.
        let text = markdownExport(title: note.header.title, startLocal: note.header.startLocal, startMs: note.header.startMs,
                                  endMs: note.header.endMs, myNotes: note.body.myNotes, speakers: note.body.speakers,
                                  lines: note.body.lines, labels: labels, summary: library.summary(id))
        let all = mcpParts(text, maxChars: config.limits.readChars), count = String(all.count)
        guard part <= all.count else { return Self.refused(fill(config.messages.noPart, String(part), count)) }
        let chosen = all[Int(part) - 1]
        guard all.count > 1 else { return Self.done(String(chosen)) }
        let marker = part == all.count ? fill(config.messages.lastPart, String(part), count)
            : fill(config.messages.part, String(part), count, String(part + 1))
        var kept = chosen
        while kept.hasSuffix("\n") { kept = kept.dropLast() }
        return Self.done(kept + "\n\n" + marker)
    }

    /// R6: notes that cannot be read, with why: the error's domain and number, never a path or a system sentence.
    private func unreadable(_ error: any Error) -> [String: Any] {
        let error = error as NSError
        return Self.refused(fill(config.messages.unreadable, "\(error.domain) \(error.code)"))
    }

    /// `limit` from 1 to `max`, `default` when absent; nil when it is not, or when a key outside `keys` is there.
    private func limit(_ arguments: [String: Any], _ keys: [String], _ fallback: Int, _ max: Int) -> UInt64? {
        guard arguments.keys.allSatisfy(keys.contains) else { return nil }
        guard let value = arguments["limit"] else { return UInt64(fallback) }
        return whole(value).flatMap { (1...UInt64(max)).contains($0) ? $0 : nil }
    }

    /// R9: the query, when it is text that is not blank and not longer than `limits.queryMaxChars` characters.
    private func query(_ arguments: [String: Any]) -> String? {
        guard let query = arguments["query"] as? String, !query.unicodeScalars.allSatisfy(\.properties.isWhitespace),
              query.unicodeScalars.count <= config.limits.queryMaxChars else { return nil }
        return query
    }

    /// R10: the call's id and the part asked for, 1 when not given; nil when they do not match the schema.
    private func readArguments(_ arguments: [String: Any]) -> (id: String, part: UInt64)? {
        guard arguments.keys.allSatisfy(["id", "part"].contains), let id = arguments["id"] as? String else { return nil }
        guard let value = arguments["part"] else { return (id, 1) }
        return whole(value).flatMap { $0 >= 1 ? (id, $0) : nil }
    }

    private static func error(_ id: Any?, _ code: Int, _ message: String, data: [String: Any]? = nil) -> [String: Any] {
        var error: [String: Any] = ["code": code, "message": message]
        error["data"] = data
        var reply: [String: Any] = ["jsonrpc": "2.0", "error": error]
        reply["id"] = id // An unreadable ID is omitted. MCP does not accept null.
        return reply
    }

    private static func done(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]], "isError": false] }

    private static func refused(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]], "isError": true] }

    private static func structured(_ value: [String: Any]) -> [String: Any] {
        ["content": [["type": "text", "text": line(value)]], "structuredContent": value, "isError": false]
    }

    /// One line of JSON. Every value is one `handle` read and checked, or one built here of text, integers, booleans and
    /// null, so it is always valid JSON, and JSONSerialization escapes every line break inside a string.
    private static func line(_ value: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]), as: UTF8.self)
    }
}

/// R3: a JSON integer, the way Windows reads one: a number that is neither a boolean nor written with a fraction or an
/// exponent, from the least 64-bit signed integer to the greatest unsigned one.
func mcpInteger(_ value: Any?) -> NSNumber? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number) else { return nil }
    return number
}

/// R6: a JSON integer from 0; nil for anything else, a negative number among them.
private func whole(_ value: Any?) -> UInt64? { mcpInteger(value).flatMap { UInt64(exactly: $0) } }

/// `{0}`, `{1}` and `{2}` of a config text filled in one pass, so an argument that holds `{1}` stays as it is.
private func fill(_ text: String, _ args: String...) -> String {
    var out = "", rest = Substring(text)
    while let open = rest.firstIndex(of: "{") {
        out += rest[..<open]; rest = rest[open...]
        if let close = rest.firstIndex(of: "}"), let n = Int(rest[rest.index(after: rest.startIndex)..<close]), args.indices.contains(n) {
            out += args[n]; rest = rest[rest.index(after: close)...]
        } else {
            out += "{"; rest = rest.dropFirst()
        }
    }
    return out + rest
}

/// R10: `text` in parts of at most `maxChars` characters, a character being a Unicode scalar as Windows counts it: as many
/// whole lines as fit, with the line breaks between them, a line longer than `maxChars` cut into pieces of that many
/// characters, each packed as a line. An empty text is one empty part.
/// A part is always a slice of the export. Use the last LF at or before the
/// limit, cutting a line only when it cannot fit even in a part of its own.
/// Keep the slices until the caller picks one, including an empty final line.
public func mcpParts(_ text: String, maxChars: Int) -> [Substring] {
    if text.utf8.count <= maxChars { return [text[...]] }
    var value = text
    let ranges = value.withUTF8 { bytes in
        var ranges: [Range<Int>] = [], start = 0
        while start < bytes.count {
            let size = maxChars > 0 ? maxChars : (bytes[start] == 10 ? 0 : 1)
            let edge = afterScalars(size, in: bytes, from: start)
            if edge == bytes.count { break }
            if let newline = bytes[start...edge].lastIndex(of: 10) {
                ranges.append(start..<newline)
                start = newline + 1
            } else {
                ranges.append(start..<edge)
                start = edge
            }
        }
        ranges.append(start..<bytes.count)
        return ranges
    }
    let bytes = value.utf8, scalars = value.unicodeScalars
    func index(_ offset: Int) -> String.Index { bytes.index(bytes.startIndex, offsetBy: offset) }
    return ranges.map { Substring(scalars[index($0.lowerBound)..<index($0.upperBound)]) }
}

/// Each UTF-8 scalar has one leading byte. At each step the leading bytes
/// consumed plus `left` equal `count`. Read `left` bytes, then another byte
/// for each continuation byte that occupied a place. Finish the last scalar.
private func afterScalars(_ count: Int, in bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int {
    var edge = start, left = count
    while left > 0 {
        guard left < bytes.count - edge else { return bytes.count }
        let next = edge + left
        left = bytes[edge..<next].reduce(0) { $0 &+ ($1 & 0xc0 == 0x80 ? 1 : 0) }
        edge = next
    }
    while edge < bytes.count && bytes[edge] & 0xc0 == 0x80 { edge += 1 }
    return edge
}
