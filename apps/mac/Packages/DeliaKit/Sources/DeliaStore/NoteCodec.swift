import CryptoKit
import DeliaCore
import Foundation
import Synchronization

public enum NoteFileError: Error { case invalid, newer, tooLarge }
/// The Mac envelope is one JSON object. Its first line is the complete header followed by a comma.
/// Reading a list stops at that newline; it never decodes the body or retains a transcript.
public enum NoteCodec {
    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
    private static func headerLine(_ value: NoteHeader, limit: Int, using encoder: JSONEncoder) throws -> Data {
        let header = try encoder.encode(value)
        guard header.count + 12 <= limit else { throw NoteFileError.tooLarge }
        return Data("{\"header\":".utf8) + header + Data(",\n".utf8)
    }
    public static func encode(_ note: StoredNote, limit: Int) throws -> Data {
        try validate(note)
        let encoder = encoder()
        // The typed records have fixed keys and integer numbers. JSONEncoder handles every string,
        // including transcript text. Only bytes read from outside this encoder need the strict parser.
        return try headerLine(note.header, limit: limit, using: encoder) + Data("\"body\":".utf8)
            + (try encoder.encode(note.body)) + Data("}\n".utf8)
    }
    /// Only a successful write of our canonical encoding can establish this snapshot. Keep the header
    /// and a digest, never the transcript. Any change on disk requires the ordinary strict reader.
    struct ProgressSnapshot {
        let header: NoteHeader
        let byteCount: Int
        private let digest: SHA256.Digest
        init(header: NoteHeader, saved: Data) {
            self.header = header
            byteCount = saved.count
            digest = SHA256.hash(data: saved)
        }
        func advancing(to sequence: Int, in data: Data, limit: Int) throws -> (NoteHeader, Data)? {
            guard sequence > (header.runSequence ?? 0), data.count == byteCount, SHA256.hash(data: data) == digest,
                  let newline = data.firstIndex(of: 10) else { return nil }
            var next = header
            next.runSequence = sequence
            var bytes = try headerLine(next, limit: limit, using: encoder())
            bytes.append(data.suffix(from: newline + 1))
            return (next, bytes)
        }
    }
    /// A full note and a listed header use the same strict reader. Each owns its pool, as a Swift concurrency
    /// thread drains only when it runs out of work.
    public static func decode(_ data: Data) throws -> StoredNote {
        try autoreleasepool {
            let note = try read(StoredNote.self, data)
            try validate(note)
            return note
        }
    }
    public static func header(_ data: Data) throws -> NoteHeader {
        struct Envelope: Decodable { let header: NoteHeader }
        return try autoreleasepool {
            guard data.last == 44 else { try rejectIncompleteHeader(data) }
            let h = try read(Envelope.self, data.dropLast() + Data("}".utf8)).header
            try validate(StoredNote(header: h))
            return h
        }
    }
    /// Version, fields and unknown keys share one tree. Synthesized Codable reads every key it would encode,
    /// skipping nils, so any unread key is unknown or explicitly null. Neither is a valid saved note.
    private static func read<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let root: Any
        // Even a file outside this schema's grammar may be a newer Delia's. Check that before quarantine.
        do { root = try JSONGuard.tree(data, note: true) } catch { try checkVersion(data); throw error }
        if let version = ((root as? [String: Any])?["header"] as? [String: Any])?["schemaVersion"] as? Int64, version > newest {
            throw NoteFileError.newer
        }
        let ledger = TreeLedger()
        let result = try T(from: TreeDecoder(value: root, ledger: ledger, codingPath: []))
        guard ledger.allRead else { throw NoteFileError.invalid }
        return result
    }
    /// A first line need not be JSON by itself. Still recognize a complete, newer
    /// single-line file. For a broken whole note the reader preserves the JSON error (MCP R6).
    static func rejectIncompleteHeader(_ data: Data) throws -> Never {
        do { try checkVersion(data) }
        catch NoteFileError.newer { throw NoteFileError.newer }
        catch { throw NoteFileError.invalid }
        throw NoteFileError.invalid
    }
    private static func checkVersion(_ data: Data) throws {
        parsed()
        if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let header = root["header"] as? [String: Any], let version = header["schemaVersion"] as? Int, version > newest {
            throw NoteFileError.newer
        }
    }
    /// The newest envelope version this reader takes; a higher one is a newer Delia's.
    public static let newest = 4
    /// The version a note is written in: the oldest that holds it, so a note with no change of the user's to its
    /// transcript stays readable by a Delia that reads only version 2, and one without the mark of a title Delia gave by a
    /// Delia that reads only version 3 (summary R27).
    public static func version(_ n: StoredNote) -> Int { n.header.titleOwn == true ? 4 : n.body.edited == nil ? 2 : 3 }
    public static func validate(_ n: StoredNote) throws {
        let h = n.header
        if h.schemaVersion > newest { throw NoteFileError.newer }
        let runFieldsAbsent = h.languageRevision == nil && h.runGeneration == nil && h.runSequence == nil
            && h.liveSequence == nil && h.detectedLanguage == nil
        let speakers = Set(n.body.speakers.map(\.id))
        guard (1...newest).contains(h.schemaVersion), h.schemaVersion >= 2 || runFieldsAbsent, h.schemaVersion >= 3 || n.body.edited == nil,
              h.titleOwn == nil || (h.titleOwn == true && h.schemaVersion >= 4),
              [h.languageRevision, h.runSequence, h.liveSequence].allSatisfy({ $0.map { $0 >= 0 } ?? true }),
              h.runGeneration.map(validGeneration) ?? true, validID(h.id), h.startMs >= 0,
              h.endMs.map({ $0 >= h.startMs }) ?? true,
              h.stopSamples.map({ $0 >= 0 }) ?? true,
              h.captureSequence.map({ $0 >= 0 }) ?? true,
              Set(h.recorded).count == h.recorded.count,
              Set(h.sources.map(\.kind)).count == h.sources.count,
              h.sources.allSatisfy({ (0...1000).contains($0.peakPermille) }),
              speakers.count == n.body.speakers.count,
              n.body.speakers.allSatisfy({ $0.color >= 0 && ($0.voicePrint?.q15.allSatisfy { (-32767...32767).contains($0) } ?? true) }),
              n.body.lines.allSatisfy({ line in
                  line.startMs >= 0 && line.endMs >= line.startMs && speakers.contains(line.speaker)
              }), n.body.error.map({ ["audio-missing", "audio-unreadable", "model-missing", "decode-failed", "diarize-failed", "save-failed"].contains($0.code) }) ?? true
        else { throw NoteFileError.invalid }
    }
    static func validGeneration(_ generation: String) -> Bool {
        (1...64).contains(generation.utf8.count)
            && generation.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
    }
    public static func validID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }
    }
    /// The JSON parses of note bytes the codec makes, counted only in a test that sets it.
    @TaskLocal static var parses: ParseCount?
    static func parsed() { parses?.add() }
}
/// A count of parses, for a test.
final class ParseCount: Sendable {
    let value = Mutex(0)
    func add() { value.withLock { $0 += 1 } }
}
/// Reject duplicates at every depth and non-integer numeric tokens before JSONDecoder can discard them. `tree` also
/// returns what it read: objects, arrays, strings, Int64 numbers, Bool and NSNull. The meeting file's reads check with it too
/// (people R1), as Windows' serde refuses what it refuses.
struct JSONGuard {
    var bytes: [UInt8]
    var i = 0
    let build: Bool
    static func check(_ data: Data) throws { _ = try read(data, build: false) }
    static func tree(_ data: Data, note: Bool = false) throws -> Any { try read(data, build: true, note: note) }
    private static func read(_ data: Data, build: Bool, note: Bool = false) throws -> Any {
        NoteCodec.parsed()
        guard String(data: data, encoding: .utf8) != nil else { throw NoteFileError.invalid }
        var p = Self(bytes: Array(data), build: build)
        // The deepest path in any note version is root → body → speakers → speaker → voicePrint → q15.
        // Reject deeper containers before descending, including in an unknown field.
        let result = try p.value(containers: note ? 6 : .max)
        p.space()
        guard p.i == p.bytes.count else { throw NoteFileError.invalid }
        return result
    }
    mutating func space() { while i < bytes.count, bytes[i] == 32 || bytes[i] == 10 || bytes[i] == 13 || bytes[i] == 9 { i += 1 } }
    mutating func eat(_ byte: UInt8) -> Bool {
        space(); if i < bytes.count && bytes[i] == byte { i += 1; return true }; return false
    }
    /// A string with no escape is its own UTF-8, which the whole input already is, refused for a control character as
    /// JSONDecoder refuses it; one with an escape is read by JSONDecoder.
    mutating func string() throws -> String {
        space(); let start = i
        guard eat(34) else { throw NoteFileError.invalid }
        var escaped = false
        while i < bytes.count {
            let c = bytes[i]; i += 1
            if c == 92 { guard i < bytes.count else { throw NoteFileError.invalid }; i += 1; escaped = true }
            else if c == 34 {
                if escaped { NoteCodec.parsed(); return try JSONDecoder().decode(String.self, from: Data(bytes[start..<i])) }
                let text = bytes[(start + 1)..<(i - 1)]
                guard !text.contains(where: { $0 < 32 }) else {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "control character in a string"))
                }
                return String(decoding: text, as: UTF8.self)
            }
        }
        throw NoteFileError.invalid
    }
    private static let literals: [[UInt8]] = [Array("true".utf8), Array("false".utf8), Array("null".utf8)]
    mutating func value(containers: Int) throws -> Any {
        space(); guard i < bytes.count else { throw NoteFileError.invalid }
        if eat(123) {
            guard containers > 0 else { throw NoteFileError.invalid }
            var keys = Set<String>(), object: [String: Any] = [:]
            if eat(125) { return object }
            repeat {
                let key = try string()
                guard build ? object[key] == nil : keys.insert(key).inserted, eat(58) else { throw NoteFileError.invalid }
                let item = try value(containers: containers - 1)
                if build { object[key] = item }
                if eat(125) { return object }
            } while eat(44)
            throw NoteFileError.invalid
        }
        if eat(91) {
            guard containers > 0 else { throw NoteFileError.invalid }
            var array: [Any] = []
            if eat(93) { return array }
            repeat { let item = try value(containers: containers - 1); if build { array.append(item) }; if eat(93) { return array } } while eat(44)
            throw NoteFileError.invalid
        }
        if bytes[i] == 34 { return try string() }
        for (n, token) in Self.literals.enumerated() where bytes[i...].starts(with: token) {
            i += token.count
            return n == 2 ? NSNull() : n == 0
        }
        let start = i
        _ = eat(45)
        guard i < bytes.count, (48...57).contains(bytes[i]) else { throw NoteFileError.invalid }
        if bytes[i] == 48 { i += 1 }
        else { while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 } }
        guard let number = Int64(String(decoding: bytes[start..<i], as: UTF8.self)) else { throw NoteFileError.invalid }
        return number
    }
}

/// Count each key and element once, without retaining a closure and a set for every transcript line.
final class TreeLedger {
    var unread = 0
    var allRead: Bool { unread == 0 }
}
/// Decodes the strict reader's tree as JSONDecoder decodes the same bytes: the same types, keys and nulls.
struct TreeDecoder: Decoder {
    let value: Any, ledger: TreeLedger
    var codingPath: [any CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }
    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard let object = value as? [String: Any] else { throw mismatch([String: Any].self, codingPath) }
        ledger.unread += object.count
        return KeyedDecodingContainer(TreeKeyed<Key>(object: object, ledger: ledger, codingPath: codingPath))
    }
    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        guard let array = value as? [Any] else { throw mismatch([Any].self, codingPath) }
        ledger.unread += array.count
        return TreeUnkeyed(array: array, ledger: ledger, codingPath: codingPath)
    }
    func singleValueContainer() throws -> any SingleValueDecodingContainer { TreeSingle(value: value, ledger: ledger, codingPath: codingPath) }
}
private func mismatch(_ type: Any.Type, _ path: [any CodingKey]) -> DecodingError {
    .typeMismatch(type, .init(codingPath: path, debugDescription: "the value is not a \(type)"))
}
private struct TreeIndex: CodingKey {
    let intValue: Int?
    var stringValue: String { "\(intValue ?? 0)" }
    init(_ index: Int) { intValue = index }
    init?(stringValue: String) { return nil }
    init?(intValue: Int) { self.intValue = intValue }
}
private final class TreeReadKeys { var keys = Set<String>() }
private final class TreePosition { var value = 0 }
private struct TreeSingle: SingleValueDecodingContainer {
    let value: Any, ledger: TreeLedger
    var codingPath: [any CodingKey]
    func decodeNil() -> Bool { value is NSNull }
    private func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        guard let number = value as? Int64 else { throw mismatch(type, codingPath) }
        guard let result = T(exactly: number) else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "\(number) does not fit \(type)"))
        }
        return result
    }
    func decode(_ type: Bool.Type) throws -> Bool { guard let b = value as? Bool else { throw mismatch(type, codingPath) }; return b }
    func decode(_ type: String.Type) throws -> String { guard let s = value as? String else { throw mismatch(type, codingPath) }; return s }
    func decode(_ type: Double.Type) throws -> Double { Double(try integer(Int64.self)) }
    func decode(_ type: Float.Type) throws -> Float { Float(try integer(Int64.self)) }
    func decode(_ type: Int.Type) throws -> Int { try integer(type) }
    func decode(_ type: Int8.Type) throws -> Int8 { try integer(type) }
    func decode(_ type: Int16.Type) throws -> Int16 { try integer(type) }
    func decode(_ type: Int32.Type) throws -> Int32 { try integer(type) }
    func decode(_ type: Int64.Type) throws -> Int64 { try integer(type) }
    func decode(_ type: UInt.Type) throws -> UInt { try integer(type) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try integer(type) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try integer(type) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try integer(type) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try integer(type) }
    func decode<T: Decodable>(_ type: T.Type) throws -> T { try T(from: TreeDecoder(value: value, ledger: ledger, codingPath: codingPath)) }
}
private struct TreeKeyed<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let object: [String: Any], ledger: TreeLedger
    var codingPath: [any CodingKey]
    let read = TreeReadKeys()
    var allKeys: [Key] { object.keys.compactMap { Key(stringValue: $0) } }
    func contains(_ key: Key) -> Bool { object[key.stringValue] != nil }
    private func entry(_ key: Key) throws -> Any {
        guard let item = object[key.stringValue] else { throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "")) }
        return item
    }
    private func decoder(_ key: Key) throws -> TreeDecoder {
        let item = try entry(key)
        if read.keys.insert(key.stringValue).inserted { ledger.unread -= 1 }
        return TreeDecoder(value: item, ledger: ledger, codingPath: codingPath + [key])
    }
    func decodeNil(forKey key: Key) throws -> Bool { try entry(key) is NSNull }
    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T { try T(from: decoder(key)) }
    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try T(type, key) }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try T(type, key) }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try T(type, key) }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try T(type, key) }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try T(type, key) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try T(type, key) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try T(type, key) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try T(type, key) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try T(type, key) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try T(type, key) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try T(type, key) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try T(type, key) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try T(type, key) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try T(type, key) }
    private func T<V: Decodable>(_ type: V.Type, _ key: Key) throws -> V { try V(from: decoder(key)) }
    func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws -> KeyedDecodingContainer<NestedKey> {
        try decoder(key).container(keyedBy: type)
    }
    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer { try decoder(key).unkeyedContainer() }
    func superDecoder() throws -> any Decoder { TreeDecoder(value: object, ledger: ledger, codingPath: codingPath) }
    func superDecoder(forKey key: Key) throws -> any Decoder { try decoder(key) }
}
private struct TreeUnkeyed: UnkeyedDecodingContainer {
    let array: [Any], ledger: TreeLedger
    var codingPath: [any CodingKey]
    let index = TreePosition()
    var count: Int? { array.count }
    var isAtEnd: Bool { index.value >= array.count }
    var currentIndex: Int { index.value }
    private func next() throws -> TreeDecoder {
        guard !isAtEnd else { throw DecodingError.valueNotFound(Any.self, .init(codingPath: codingPath, debugDescription: "the array has ended")) }
        defer { advance() }
        return TreeDecoder(value: array[index.value], ledger: ledger, codingPath: codingPath + [TreeIndex(index.value)])
    }
    private func advance() { index.value += 1; ledger.unread -= 1 }
    mutating func decodeNil() throws -> Bool {
        guard !isAtEnd else { throw DecodingError.valueNotFound(Any.self, .init(codingPath: codingPath, debugDescription: "the array has ended")) }
        if array[index.value] is NSNull { advance(); return true }
        return false
    }
    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        guard !isAtEnd else { throw DecodingError.valueNotFound(type, .init(codingPath: codingPath, debugDescription: "the array has ended")) }
        let result = try T(from: TreeDecoder(value: array[index.value], ledger: ledger, codingPath: codingPath + [TreeIndex(index.value)]))
        advance()
        return result
    }
    mutating func decode(_ type: Bool.Type) throws -> Bool { try decode(Wrapped<Bool>.self).value }
    mutating func decode(_ type: String.Type) throws -> String { try decode(Wrapped<String>.self).value }
    mutating func decode(_ type: Double.Type) throws -> Double { try decode(Wrapped<Double>.self).value }
    mutating func decode(_ type: Float.Type) throws -> Float { try decode(Wrapped<Float>.self).value }
    mutating func decode(_ type: Int.Type) throws -> Int { try decode(Wrapped<Int>.self).value }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try decode(Wrapped<Int8>.self).value }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try decode(Wrapped<Int16>.self).value }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try decode(Wrapped<Int32>.self).value }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try decode(Wrapped<Int64>.self).value }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try decode(Wrapped<UInt>.self).value }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try decode(Wrapped<UInt8>.self).value }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try decode(Wrapped<UInt16>.self).value }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try decode(Wrapped<UInt32>.self).value }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try decode(Wrapped<UInt64>.self).value }
    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) throws -> KeyedDecodingContainer<NestedKey> {
        try next().container(keyedBy: type)
    }
    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer { try next().unkeyedContainer() }
    mutating func superDecoder() throws -> any Decoder { try next() }
}
/// A primitive decoded through its single-value container, so the unkeyed overloads share the generic path.
private struct Wrapped<V: Decodable>: Decodable {
    let value: V
    init(from decoder: any Decoder) throws { value = try V(from: decoder) }
}
