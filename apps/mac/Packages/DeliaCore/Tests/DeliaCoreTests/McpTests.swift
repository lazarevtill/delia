import DeliaCore
import Foundation
import Synchronization
import Testing

// The local MCP server's protocol (docs/specs/mcp.md R2 to R10) over a library held in memory, and the parts of
// `shared/fixtures/mcp/parts.json`, as Windows' `protocol_fixtures.rs` replays them.
private let shared = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared")

private func config() throws -> McpConfig {
    try JSONDecoder().decode(McpConfig.self, from: Data(contentsOf: shared.appending(path: "config/mcp.json")))
}

private let english = ExportLabels(transcript: "Transcript", minutes: "min", myNotes: "My notes", summary: "Summary")
private let modern = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

/// Calls held in memory, newest first, with a switch a test turns, and how often the switch was read.
private final class Memory: McpLibrary {
    let on: Mutex<Bool>, reads = Mutex(0)
    let notes: [StoredNote]
    let revokeDuringRead: Bool
    init(on: Bool, notes: [StoredNote] = [], revokeDuringRead: Bool = false) {
        self.on = Mutex(on); self.notes = notes; self.revokeDuringRead = revokeDuringRead
    }
    func switchOn() -> Bool { reads.withLock { $0 += 1 }; return on.withLock { $0 } }
    func calls(stoppingIf stopped: @Sendable () -> Bool) throws -> [NoteHeader] { notes.map(\.header) }
    func call(_ id: String) throws -> StoredNote? { notes.first { $0.header.id == id } }
    func summary(_ id: String) -> String? {
        if revokeDuringRead { on.withLock { $0 = false } }
        return nil
    }
}

/// A ready call of `lines` lines of one speaker, ten seconds apart.
private func call(id: String = "1762070400000", lines: Int = 1, text: String = "we agreed to ship the beta on friday") -> StoredNote {
    var note = StoredNote(header: NoteHeader(id: id, title: "Release planning", startMs: 1762070400000, startLocal: "2025-11-02 11:00"))
    note.header.status = .ready; note.header.recorded = [.microphone]; note.header.endMs = 1762070400000 + Int64(lines) * 10000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = (0..<lines).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0) * 10000, endMs: Int64($0) * 10000 + 9000, text: text) }
    return note
}

private func object(_ line: String?) throws -> [String: Any] {
    let line = try #require(line)
    return try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
}

/// The text and `isError` of a tool call's result.
private func toolText(_ line: String?) throws -> (String, Bool) {
    let result = try #require(try object(line)["result"] as? [String: Any])
    let content = try #require(result["content"] as? [[String: Any]])
    return (try #require(content.first?["text"] as? String), try #require(result["isError"] as? Bool))
}

// spec: mcp R10
@Test func partsFixturesMatch() throws {
    struct Case: Decodable { let name: String, text: String, maxChars: Int, parts: [String] }
    struct Fixture: Decodable { let rules: [String], cases: [Case] }
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: shared.appending(path: "fixtures/mcp/parts.json")))
    #expect(fixture.rules == ["R10"] && !fixture.cases.isEmpty)
    for c in fixture.cases {
        // Bytes, not Strings: Swift's String equality holds for canonically equivalent text with other bytes.
        #expect(mcpParts(c.text, maxChars: c.maxChars).map { Data($0.utf8) } == c.parts.map { Data($0.utf8) }, "\(c.name)")
    }
}

// spec: mcp R4 R5 R6 R8 R9
@Test func outputSchemasFollowTheNegotiatedVersionAndDescribeShortCalls() throws {
    struct Handshake: Decodable { let request, reply: String, schemas: Bool }
    struct Duration: Decodable { let start: Int64, end: Int64?, expected: Int }
    struct Fixture: Decodable { let schemaTools: [String], handshakes: [Handshake], minutes: [Duration] }
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: shared.appending(path: "fixtures/mcp/versions.json")))
    var server = McpServer(config: try config(), library: Memory(on: false), version: "1", labels: english)
    func schemaTools(_ metadata: String) throws -> [String] {
        let reply = try object(server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(metadata)}}"#))
        guard let result = reply["result"] as? [String: Any], let tools = result["tools"] as? [[String: Any]] else {
            Issue.record("tools/list did not return tools")
            return []
        }
        #expect(tools.count == 3)
        return tools.filter { $0["outputSchema"] != nil }.compactMap { $0["name"] as? String }
    }
    for row in fixture.handshakes {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"\#(row.request)"}}"#
        let result = try #require(try object(server.handle(line))["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == row.reply)
        let expected = row.schemas ? fixture.schemaTools : []
        #expect(try schemaTools("") == expected)
        #expect(try schemaTools(modern) == fixture.schemaTools)
        #expect(try schemaTools("") == expected)
    }
    for row in fixture.minutes {
        #expect(callMinutes(startMs: row.start, endMs: row.end) == row.expected)
    }
}

// spec: mcp R5
@Test func aLegacyRequestBeforeInitializeIsRefused() throws {
    let config = try config()
    var server = McpServer(config: config, library: Memory(on: true, notes: [call()]), version: "1", labels: english)
    for method in ["ping", "tools/list", "tools/call"] {
        let reply = try object(server.handle(#"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":{"name":"list_calls"}}"#))
        let error = try #require(reply["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32602 && error["message"] as? String == config.errors.missingMeta, "\(method)")
    }
    _ = server.handle(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
    #expect(try object(server.handle(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#))["result"] as? [String: Any] != nil)
}

// spec: mcp R3
@Test func aReplyKeepsTheIdAsItCame() throws {
    var server = McpServer(config: try config(), library: Memory(on: true), version: "1", labels: english)
    for id in ["0", "-7", "9223372036854775807", "18446744073709551615", "1762070400000", #""a b""#, #""""#, #""1.5""#] {
        let line = server.handle(#"{"jsonrpc":"2.0","id":\#(id),"method":"server/discover","params":{\#(modern)}}"#)
        let reply = try #require(line)
        #expect(reply.contains(#""id":\#(id)"#) && !reply.contains("\n"), "\(id): \(reply)")
    }
    for id in ["1.5", "1.0", "1e2", "true", "null", "[1]", "{}", "18446744073709551616"] {
        let reply = try object(server.handle(#"{"jsonrpc":"2.0","id":\#(id),"method":"ping"}"#))
        #expect(reply["id"] == nil && (reply["error"] as? [String: Any])?["code"] as? Int == -32600, "\(id)")
    }
    // A number JSON can hold but no reply could write back is no JSON at all, as Windows reads it.
    let huge = try object(server.handle(#"{"jsonrpc":"2.0","id":1,"method":"ping","params":{"x":-1e400}}"#))
    #expect(huge["id"] == nil && (huge["error"] as? [String: Any])?["code"] as? Int == -32700)
}

// spec: mcp R2
// spec: mcp R6
@Test func everyToolRefusesWhileTheSwitchIsOff() throws {
    let config = try config(), library = Memory(on: false, notes: [call()])
    var server = McpServer(config: config, library: library, version: "1", labels: english)
    let tools = [#""name":"list_calls""#, #""name":"search_calls","arguments":{"query":"friday"}"#,
                 #""name":"read_call","arguments":{"id":"1762070400000"}"#, #""name":"list_calls","arguments":{"limit":0}"#]
    for tool in tools {
        let (text, refused) = try toolText(server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(tool),\#(modern)}}"#))
        #expect(refused && text == config.messages.off, "\(tool)")
    }
    // The switch is read again for every tool call, so turning it on serves the next one.
    library.on.withLock { $0 = true }
    let (text, refused) = try toolText(server.handle(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{\#(tools[0]),\#(modern)}}"#))
    let reads = library.reads.withLock { $0 }
    #expect(!refused && text.contains("1762070400000") && reads == tools.count + 2)
}

// spec: mcp R2 R6
@Test func aToolWhoseAccessEndedWhileReadingReturnsOnlyTheOffMessage() throws {
    let config = try config()
    for tool in [#""name":"list_calls""#, #""name":"search_calls","arguments":{"query":"planning"}"#,
                 #""name":"read_call","arguments":{"id":"1762070400000"}"#] {
        let library = Memory(on: true, notes: [call()], revokeDuringRead: true)
        var server = McpServer(config: config, library: library, version: "1", labels: english)
        let reply = server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(tool),\#(modern)}}"#)
        let (text, refused) = try toolText(reply)
        #expect(refused && text == config.messages.off)
        #expect(reply?.contains("structuredContent") == false)
        #expect(!library.switchOn())
    }
}

// spec: mcp R3 R4 R5 R11
@Test func cancelOnlyRequestsThatArePendingBeforeTheNotification() throws {
    let config = try config()
    let data = try Data(contentsOf: shared.appending(path: "fixtures/mcp/cancellation.json"))
    let fixture = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for row in try #require(fixture["cases"] as? [[String: Any]]) {
        let messages = try #require(row["messages"] as? [[String: Any]])
        try #require(messages.count < config.limits.pendingRequests)
        let inbox = McpInbox(config: config)
        for message in messages {
            inbox.receive(String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self))
        }
        inbox.finish()
        let library = Memory(on: true, notes: [call()])
        var server = McpServer(config: config, library: library, version: "1", labels: english)
        var replies: [String] = []
        inbox.serve(&server) { replies.append($0); return true }
        let ids = try replies.compactMap { try object($0)["id"] }
        let expected = try #require(row["replyIds"] as? [Any])
        // JSON bytes distinguish canonically equivalent strings as well as the two id types.
        let actualBytes = try JSONSerialization.data(withJSONObject: ids)
        let expectedBytes = try JSONSerialization.data(withJSONObject: expected)
        #expect(actualBytes == expectedBytes)
        #expect(library.reads.withLock { $0 } == 0)
    }
}

// spec: mcp R2 R11
@Test func closingTheOutputWithQueuedRequestsReleasesTheInbox() throws {
    let config = try config()
    var server = McpServer(config: config, library: Memory(on: false), version: "1", labels: english)
    weak var released: McpInbox?
    var writes = 0
    do {
        let inbox = McpInbox(config: config)
        released = inbox
        for id in 1...3 {
            inbox.receive(#"{"jsonrpc":"2.0","id":\#(id),"method":"server/discover","params":{\#(modern)}}"#)
        }
        inbox.finish()
        inbox.serve(&server) { _ in writes += 1; return false }
    }
    #expect(writes == 1)
    #expect(released == nil)
}

// spec: mcp R10
@Test func aLongCallIsReadInPartsThatSayWhichToReadNext() throws {
    let config = try config(), text = "we agreed to ship the beta on friday and send the build to qa before the review"
    var server = McpServer(config: config, library: Memory(on: true, notes: [call(lines: 1500, text: text)]), version: "1", labels: english)
    func read(_ arguments: String) throws -> (String, Bool) {
        try toolText(server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"read_call","arguments":\#(arguments),\#(modern)}}"#))
    }
    let (first, refused) = try read(#"{"id":"1762070400000"}"#)
    #expect(!refused)
    let marker = String(try #require(first.components(separatedBy: "\n\n").last))
    let count = try #require(Int(marker.split(separator: " ")[3].dropLast()))
    #expect(count > 1 && marker == "Part 1 of \(count). Read part 2 for the rest of this call.")
    var body = [String(first.dropLast(marker.count + 2))]
    for part in 2...count {
        let (text, refused) = try read(#"{"id":"1762070400000","part":\#(part)}"#)
        let want = part == count ? "Part \(part) of \(count), the last." : "Part \(part) of \(count). Read part \(part + 1) for the rest of this call."
        #expect(!refused && text.hasSuffix("\n\n" + want))
        let kept = String(text.dropLast(want.count + 2))
        #expect(kept.unicodeScalars.count <= config.limits.readChars, "part \(part)")
        body.append(kept)
    }
    #expect(body.joined(separator: "\n").hasSuffix("before the review"), "the parts hold the whole call, in order")
    let (past, refusedPast) = try read(#"{"id":"1762070400000","part":\#(count + 1)}"#)
    #expect(refusedPast && past == "This call has no part \(count + 1); it has \(count).")
}

// spec: mcp R9
@Test func aQueryIsCountedInScalars() throws {
    let config = try config()
    var server = McpServer(config: config, library: Memory(on: true, notes: [call(text: "e\u{301}")]), version: "1", labels: english)
    func search(_ query: String) throws -> (String, Bool) {
        let arguments = String(decoding: try JSONSerialization.data(withJSONObject: ["query": query]), as: UTF8.self)
        return try toolText(server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search_calls","arguments":\#(arguments),\#(modern)}}"#))
    }
    // "é" written as e and a combining accent is one Character and two scalars: 100 of them are 200 characters.
    let fits = String(repeating: "e\u{301}", count: config.limits.queryMaxChars / 2), over = fits + "e"
    #expect(fits.unicodeScalars.count == config.limits.queryMaxChars && over.count < config.limits.queryMaxChars)
    let (found, refused) = try search(fits)
    #expect(!refused && !found.contains(config.messages.badArguments))
    let (text, overRefused) = try search(over)
    #expect(overRefused && text == config.messages.badArguments)
}

// spec: mcp R3: a line in UTF-16, whose ASCII holds NUL bytes, or one starting with a byte order mark is no JSON, as Windows
// reads it, though Foundation would guess its encoding and read it
@Test func aLineInAnotherEncodingOrWithAByteOrderMarkIsNoJson() throws {
    let config = try config()
    var server = McpServer(config: config, library: Memory(on: true), version: "1", labels: english)
    let request = #"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#
    var utf16 = Data(); for unit in request.utf16 { utf16.append(UInt8(unit & 0xFF)); utf16.append(UInt8(unit >> 8)) }
    for line in [String(decoding: utf16, as: UTF8.self), "\u{FEFF}" + request, #"{"jsonrpc":"2.0","id":1,"method":"ping","params":{"x":"\#u{0}"}}"#] {
        let reply = try object(server.handle(line))
        #expect(reply["id"] == nil && (reply["error"] as? [String: Any])?["code"] as? Int == -32700, "\(Array(line.utf8.prefix(8)))")
    }
    #expect(try object(server.handle(request))["result"] != nil)
}
