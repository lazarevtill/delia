// The local MCP server over a data folder (docs/specs/mcp.md R2 to R10): the switch, the ready calls and their summaries,
// read without changing anything, and `shared/fixtures/mcp/protocol.json` and `mcp-cache/protocol.json` replayed over the Mac's own note files, as
// Windows' `protocol_fixtures.rs` replays it over its own.
import DeliaCore
import DeliaStore
import Foundation
import Synchronization
import Testing

private let shared = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared")

private func config() throws -> McpConfig {
    try JSONDecoder().decode(McpConfig.self, from: Data(contentsOf: shared.appending(path: "config/mcp.json")))
}

/// The bundled header limit, as the app reads it.
private func headerLimit() throws -> Int {
    try JSONDecoder().decode(CaptureConfig.self, from: Data(contentsOf: shared.appending(path: "config/recording.json"))).mac.headerLimitBytes
}

private let english = ExportLabels(transcript: "Transcript", minutes: "min", myNotes: "My notes", summary: "Summary")
private let modern = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

/// A new temporary folder and its cleanup.
private func temporaryFolder() throws -> (URL, () -> Void) {
    let root = FileManager.default.temporaryDirectory.appending(path: "delia-mcp-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return (root, { try? FileManager.default.removeItem(at: root) })
}

private func setSwitch(_ root: URL, _ on: Bool) throws {
    try Data("{\"version\": 1, \"mcpServer\": \(on)}".utf8).write(to: root.appending(path: "settings.json"))
}

/// Every file's bytes and every folder under `root`, by its path there.
private func snapshot(_ root: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
        let url = root.appending(path: path)
        files[path] = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true ? Data("folder".utf8) : Data(contentsOf: url)
    }
    return files
}

/// A note in the Mac's format, saved as the store writes it.
private func write(_ note: StoredNote, in root: URL) throws {
    let folder = root.appending(path: "notes/\(note.header.id)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try NoteCodec.encode(note, limit: headerLimit()).write(to: folder.appending(path: "note.json"))
}

private func summary(_ text: String, for id: String, in root: URL) throws {
    let file = SummaryFile(summary: SummaryAnswer(text: text, template: "general", preset: "custom", model: "local", createdMs: 1))
    try #require(file.encoded()).write(to: root.appending(path: "notes/\(id)/summary.json"))
}

/// A Windows note fixture as the Mac writes the same call: a draft in the Mac's draft shape, a ready call with what it
/// recorded, and every field the protocol reads kept.
private func macNote(_ windows: Data) throws -> StoredNote {
    struct Speaker: Decodable { let id, name: String; let color: Int; let isMe: Bool }
    struct Line: Decodable { let id, speaker: String; let startMs, endMs: Int64; let text: String }
    struct Note: Decodable {
        let id, title, startLocal, status, myNotes: String; let startMs: Int64; let endMs: Int64?; let speakers: [Speaker]; let lines: [Line]
    }
    let n = try JSONDecoder().decode(Note.self, from: windows)
    var note = StoredNote(header: NoteHeader(id: n.id, title: n.title, startMs: n.startMs, startLocal: n.startLocal))
    note.header.endMs = n.endMs
    note.header.status = n.status == "draft" ? .ready : try #require(NoteStatus(rawValue: n.status))
    if n.status == "ready" { note.header.recorded = [.microphone, .system] }
    note.body.myNotes = n.myNotes
    note.body.speakers = n.speakers.map { NoteSpeaker(id: $0.id, name: $0.name, color: $0.color, isMe: $0.isMe) }
    note.body.lines = n.lines.map { NoteLine(id: $0.id, speaker: $0.speaker, startMs: $0.startMs, endMs: $0.endMs, text: $0.text) }
    #expect(note.header.isDraft == (n.status == "draft"), "\(n.id)")
    return note
}

/// The data folder `protocol.json` names: its notes, summaries and broken summary files.
private func fixtureFolder(_ fixture: [String: Any], in root: URL) throws {
    for name in try #require(fixture["notes"] as? [String]) {
        try write(macNote(Data(contentsOf: shared.appending(path: "fixtures").appending(path: name))), in: root)
    }
    for (id, text) in try #require(fixture["summaries"] as? [String: String]) { try summary(text, for: id, in: root) }
    for id in try #require(fixture["broken"] as? [String]) { try Data("not json".utf8).write(to: root.appending(path: "notes/\(id)/summary.json")) }
}

private func isBoolean(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

/// JSON values equal as Windows compares them: a boolean is no number, and text is compared by its bytes.
private func same(_ a: Any, _ b: Any) -> Bool {
    switch (a, b) {
    case let (a as [String: Any], b as [String: Any]): a.count == b.count && a.allSatisfy { key, value in b[key].map { same(value, $0) } ?? false }
    case let (a as [Any], b as [Any]): a.count == b.count && zip(a, b).allSatisfy(same)
    case let (a as NSNumber, b as NSNumber): isBoolean(a) == isBoolean(b) && a == b
    case let (a as String, b as String): Data(a.utf8) == Data(b.utf8)
    case (is NSNull, is NSNull): true
    default: false
    }
}

/// A reply as the fixture writes it: a `result` with `structuredContent` and no `content` expects one text item holding that
/// value as JSON.
private func matches(_ reply: Any, _ expected: Any) -> Bool {
    guard let result = (expected as? [String: Any])?["result"] as? [String: Any], let value = result["structuredContent"],
          result["content"] == nil else { return same(reply, expected) }
    guard var reply = reply as? [String: Any], var got = reply["result"] as? [String: Any],
          let content = got.removeValue(forKey: "content") as? [[String: Any]], content.count == 1, content[0]["type"] as? String == "text",
          let text = content[0]["text"] as? String,
          let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)), same(parsed, value) else { return false }
    reply["result"] = got
    return same(reply, expected)
}

/// Each case of `protocol.json`: its switch written, then its lines sent to a new server over `root`; what did not match, and
/// any change the server made to the folder. Without `hints`, R4's caching hints are left out of the replies compared, as
/// `mcp/protocol.json` names none; `mcp-cache/protocol.json` pins them.
private func replay(_ fixture: [String: Any], root: URL, hints: Bool = false) throws -> [String] {
    let config = try config(), labels = try #require(fixture["labels"] as? [String: String])
    let words = ExportLabels(transcript: labels["transcript"]!, minutes: labels["minutes"]!, myNotes: labels["myNotes"]!, summary: labels["summary"]!)
    var problems: [String] = []
    for c in try #require(fixture["cases"] as? [[String: Any]]) {
        let name = try #require(c["name"] as? String)
        try setSwitch(root, try #require(c["switch"] as? Bool))
        let before = try snapshot(root)
        var server = McpServer(config: config, library: ReadOnlyLibrary(root: root, headerLimit: try headerLimit()),
                               version: try #require(fixture["serverVersion"] as? String), labels: words)
        let messages = try #require(c["messages"] as? [Any]), replies = try #require(c["replies"] as? [Any])
        if messages.count != replies.count { problems.append("\(name): \(messages.count) lines, \(replies.count) replies") }
        for (i, (message, expected)) in zip(messages, replies).enumerated() {
            let line = try message as? String ?? String(decoding: JSONSerialization.data(withJSONObject: message), as: UTF8.self)
            let reply = server.handle(line)
            if reply?.contains("\n") == true { problems.append("\(name) #\(i): a reply is one line") }
            var got = try reply.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) } ?? NSNull()
            if !hints, var bare = got as? [String: Any], var result = bare["result"] as? [String: Any],
               ["server/discover", "tools/list"].contains((message as? [String: Any])?["method"] as? String), result["resultType"] != nil {
                result["ttlMs"] = nil; result["cacheScope"] = nil; bare["result"] = result; got = bare
            }
            if !matches(got, expected) { problems.append("\(name) #\(i):\n got \(reply ?? "null")\nwant \(expected)") }
        }
        if try snapshot(root) != before { problems.append("\(name): the folder changed") }
    }
    return problems
}

private func protocolFixture(_ area: String = "fixtures/mcp") throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: shared.appending(path: "\(area)/protocol.json"))) as? [String: Any])
}

/// The text and `isError` of a tool call's result.
private func call(_ server: inout McpServer, _ tool: String) throws -> (String, Bool) {
    let line = server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{\#(tool),\#(modern)}}"#)
    let text = try #require(line)
    let reply = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let result = try #require(reply["result"] as? [String: Any]), content = try #require(result["content"] as? [[String: Any]])
    return (try #require(content.first?["text"] as? String), try #require(result["isError"] as? Bool))
}

// spec: mcp R2 R3 R4 R5 R6 R7 R8 R9 R10
@Test func protocolFixturesMatch() throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let fixture = try protocolFixture()
    try fixtureFolder(fixture, in: root)
    let problems = try replay(fixture, root: root)
    #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
}

// spec: mcp R4 R6: a modern server/discover and tools/list say how long their answer may be kept; no other reply does
@Test func cacheFixturesMatch() throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let fixture = try protocolFixture("fixtures/mcp-cache")
    try fixtureFolder(fixture, in: root)
    let problems = try replay(fixture, root: root, hints: true)
    #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
}

// spec: mcp R2
@Test func nothingInTheFolderChanges() throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let fixture = try protocolFixture()
    try fixtureFolder(fixture, in: root)
    let broken = root.appending(path: "notes/1762500000000", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: broken.appending(path: "note.json"))
    let problems = try replay(fixture, root: root)
    #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    let config = try config()
    var server = McpServer(config: config, library: ReadOnlyLibrary(root: root, headerLimit: try headerLimit()), version: "1", labels: english)
    let (text, refused) = try call(&server, #""name":"read_call","arguments":{"id":"1762500000000"}"#)
    #expect(refused && text.hasPrefix(config.messages.unreadable.replacingOccurrences(of: "{0}", with: "")))
    try Data("not json".utf8).write(to: root.appending(path: "settings.json"))
    let before = try snapshot(root)
    let (off, refusedOff) = try call(&server, #""name":"list_calls""#)
    #expect(refusedOff && off == config.messages.off)
    #expect(try snapshot(root) == before)
    let names = try FileManager.default.subpathsOfDirectory(atPath: root.path)
    #expect(!names.contains { $0.hasSuffix(".bad") } && !names.contains { $0.contains(".tmp") }, "\(names)")
}

// spec: mcp R2
@Test func aFolderThatIsNotThereHoldsNoCallsAndIsNotMade() throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let config = try config(), absent = root.appending(path: "absent", directoryHint: .isDirectory)
    var server = McpServer(config: config, library: ReadOnlyLibrary(root: absent, headerLimit: try headerLimit()), version: "1", labels: english)
    let (off, refused) = try call(&server, #""name":"list_calls""#)
    #expect(refused && off == config.messages.off, "no settings file reads as off")
    #expect(!FileManager.default.fileExists(atPath: absent.path), "nothing is created")
    // A data folder without a notes folder holds no calls, and none is made.
    try setSwitch(root, true)
    server = McpServer(config: config, library: ReadOnlyLibrary(root: root, headerLimit: try headerLimit()), version: "1", labels: english)
    let (list, listRefused) = try call(&server, #""name":"list_calls""#)
    let (search, searchRefused) = try call(&server, #""name":"search_calls","arguments":{"query":"friday"}"#)
    let (read, readRefused) = try call(&server, #""name":"read_call","arguments":{"id":"1"}"#)
    #expect(!listRefused && list == #"{"calls":[]}"# && !searchRefused && search == #"{"calls":[]}"#)
    #expect(readRefused && read == config.messages.notFound.replacingOccurrences(of: "{0}", with: "1"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["settings.json"])
}

// spec: mcp R2
@Test func withoutADataFolderTheSwitchIsOff() throws {
    let config = try config()
    let library = ReadOnlyLibrary(root: nil, headerLimit: try headerLimit())
    var server = McpServer(config: config, library: library, version: "1", labels: english)
    let (text, refused) = try call(&server, #""name":"read_call","arguments":{"id":"1"}"#)
    let calls = try library.calls()
    #expect(refused && text == config.messages.off && !library.switchOn() && calls.isEmpty)
}

/// A ready call with one line of `text`.
private func readyCall(_ id: String, _ text: String, startMs: Int64) -> StoredNote {
    var note = StoredNote(header: NoteHeader(id: id, title: "Call \(id)", startMs: startMs, startLocal: "2026-11-19 10:00"))
    note.header.status = .ready; note.header.recorded = [.microphone]; note.header.endMs = startMs + 60000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 900, text: text)]
    return note
}

// spec: mcp R7, note R6. The notes directory may also contain a regular file and
// links, including one whose target has gone. None can name a note.
@Test func onlyDirectNoteFoldersAreRead() async throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let store = try NoteStore(dir: DataDir.at(root), headerLimit: headerLimit())
    let library = ReadOnlyLibrary(root: root, headerLimit: try headerLimit())
    let other = root.appending(path: "other")
    try write(readyCall("1", "Real", startMs: 1), in: root)
    try write(readyCall("2", "Linked", startMs: 2), in: other)
    let notes = root.appending(path: "notes")
    let manager = FileManager.default
    try manager.createSymbolicLink(at: notes.appending(path: "2"), withDestinationURL: other.appending(path: "notes/2"))
    try manager.createSymbolicLink(at: notes.appending(path: "3"), withDestinationURL: other.appending(path: "gone"))
    try Data().write(to: notes.appending(path: "4"))
    #expect(try library.calls().map(\.id) == ["1"])
    #expect(try library.call("2") == nil)
    #expect(throws: NoteFileError.invalid) { try store.folder("3") }
    let listing = try await store.list()
    #expect(listing.notes.map(\.header.id) == ["1"] && listing.unreadable == 0)
}

// spec: mcp R11
@Test func cancellationStopsTheScanBetweenEntriesWithoutReturningAPartialList() throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let library = ReadOnlyLibrary(root: root, headerLimit: try headerLimit())
    for index in 1...4 { try write(readyCall(String(index), "test", startMs: Int64(index)), in: root) }
    let checked = Mutex(0)
    #expect(throws: CancellationError.self) {
        _ = try library.calls { checked.withLock { $0 += 1; return $0 == 2 } }
    }
    #expect(checked.withLock { $0 } == 2)
    #expect(try library.calls().map(\.id) == ["4", "3", "2", "1"])
}

// spec: mcp R7, note R6. A mixed directory in arbitrary completion order still gives
// both readers the same ready calls, including ties, and neither repairs a damaged file.
@Test func independentHeaderReadsAgreeOnCallsAndLeaveUnreadableNotesInPlace() async throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let store = try NoteStore(dir: DataDir.at(root), headerLimit: headerLimit())
    let library = ReadOnlyLibrary(root: root, headerLimit: try headerLimit())
    var expected: [String] = []
    for index in (1...96).reversed() {
        let id = String(index)
        var note = readyCall(id, "test", startMs: Int64(index / 8))
        if index.isMultiple(of: 3) { note.header.status = .processing }
        try write(note, in: root)
        if index.isMultiple(of: 8) {
            try Data("{".utf8).write(to: store.folder(id).appending(path: "note.json"))
        } else if note.header.status == .ready { expected.append(id) }
    }
    let before = try snapshot(root)
    for _ in 0..<3 {
        async let listing = store.list()
        #expect(try library.calls().map(\.id) == expected)
        let result = try await listing
        #expect(result.notes.count == 84 && result.unreadable == 12)
        #expect(result.notes.filter { $0.header.status == .ready }.map(\.id) == expected)
        #expect(result.notes.allSatisfy { !$0.audioKept })
    }
    #expect(try snapshot(root) == before)
}

// spec: mcp R2
@Test func turningTheSwitchOffStopsTheNextCall() throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let config = try config()
    try write(readyCall("1", "Ship on Friday", startMs: 1), in: root)
    try setSwitch(root, true)
    var server = McpServer(config: config, library: ReadOnlyLibrary(root: root, headerLimit: try headerLimit()), version: "1", labels: english)
    let (on, refused) = try call(&server, #""name":"read_call","arguments":{"id":"1"}"#)
    #expect(!refused && on.contains("Ship on Friday"))
    try setSwitch(root, false)
    let (off, refusedOff) = try call(&server, #""name":"read_call","arguments":{"id":"1"}"#)
    #expect(refusedOff && off == config.messages.off)
}

// spec: mcp R7
@Test func aDraftAndANoteBeingRecordedAreNoCalls() throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let config = try config()
    try write(readyCall("1", "Budget review", startMs: 1), in: root)
    // A draft as the Mac saves one: ready, nothing recorded and no end, with My notes typed before the call.
    var draft = StoredNote(header: NoteHeader(id: "2", title: "Budget draft", startMs: 2, startLocal: "2026-11-19 11:00"))
    draft.header.status = .ready; draft.body.myNotes = "Budget secret agenda"
    #expect(draft.header.isDraft)
    try write(draft, in: root)
    for (id, status) in [("3", NoteStatus.recording), ("4", .processing), ("5", .failed)] {
        var note = readyCall(id, "Budget talk", startMs: Int64(id)!); note.header.status = status
        try write(note, in: root)
    }
    try setSwitch(root, true)
    var server = McpServer(config: config, library: ReadOnlyLibrary(root: root, headerLimit: try headerLimit()), version: "1", labels: english)
    let (list, _) = try call(&server, #""name":"list_calls""#)
    let calls = try #require((try JSONSerialization.jsonObject(with: Data(list.utf8)) as? [String: Any])?["calls"] as? [[String: Any]])
    #expect(calls.map { $0["id"] as? String } == ["1"])
    let (found, _) = try call(&server, #""name":"search_calls","arguments":{"query":"budget"}"#)
    #expect(found.contains(#""id":"1""#) && !found.contains("secret") && !found.contains("talk"))
    for id in ["2", "3", "4", "5"] {
        let (text, refused) = try call(&server, #""name":"read_call","arguments":{"id":"\#(id)"}"#)
        #expect(refused && text == config.messages.notFound.replacingOccurrences(of: "{0}", with: id), "\(id)")
    }
}

// spec: mcp R6
@Test func aCallThatCannotBeReadIsRefusedWithWhy() throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let config = try config()
    try write(readyCall("1", "Ship on Friday", startMs: 1), in: root)
    // The header line stays whole, so the list names the call; its body cannot be read.
    let file = root.appending(path: "notes/1/note.json")
    let bytes = try Data(contentsOf: file)
    let header = try #require(bytes.firstIndex(of: 10))
    try (bytes[...header] + Data("\"body\":{\"lines\":[}\n".utf8)).write(to: file)
    try setSwitch(root, true)
    let before = try snapshot(root)
    var server = McpServer(config: config, library: ReadOnlyLibrary(root: root, headerLimit: try headerLimit()), version: "1", labels: english)
    let (text, refused) = try call(&server, #""name":"read_call","arguments":{"id":"1"}"#)
    #expect(refused && text == config.messages.unreadable.replacingOccurrences(of: "{0}", with: "NSCocoaErrorDomain 3840"), "\(text)")
    #expect(!text.contains(root.path) && !text.contains("/"))
    #expect(try snapshot(root) == before)
}

// spec: mcp R6
@Test func aNotesFolderThatCannotBeListedIsRefusedWithWhy() throws {
    let (root, done) = try temporaryFolder(); defer { done() }
    let config = try config()
    try write(readyCall("1", "Ship on Friday", startMs: 1), in: root)
    try setSwitch(root, true)
    let before = try snapshot(root), notes = root.appending(path: "notes").path
    #expect(chmod(notes, 0) == 0)
    defer { chmod(notes, 0o755) }
    var server = McpServer(config: config, library: ReadOnlyLibrary(root: root, headerLimit: try headerLimit()), version: "1", labels: english)
    let why = config.messages.unreadable.replacingOccurrences(of: "{0}", with: "NSCocoaErrorDomain 257")
    for tool in [#""name":"list_calls""#, #""name":"search_calls","arguments":{"query":"friday"}"#, #""name":"read_call","arguments":{"id":"1"}"#] {
        let (text, refused) = try call(&server, tool)
        #expect(refused && text == why, "\(tool): \(text)")
    }
    chmod(notes, 0o755)
    #expect(try snapshot(root) == before)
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
