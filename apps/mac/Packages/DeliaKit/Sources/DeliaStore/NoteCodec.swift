import DeliaCore
import Foundation

public enum NoteFileError: Error { case invalid, newer, tooLarge }
/// The Mac envelope is one JSON object. Its first line is the complete header followed by a comma.
/// Reading a list stops at that newline; it never decodes the body or retains a transcript.
public enum NoteCodec {
    public static func encode(_ note: StoredNote, limit: Int) throws -> Data {
        try validate(note)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let header = try encoder.encode(note.header)
        guard header.count + 12 <= limit else { throw NoteFileError.tooLarge }
        let data = Data("{\"header\":".utf8) + header + Data(",\n\"body\":".utf8)
            + (try encoder.encode(note.body)) + Data("}\n".utf8)
        try JSONGuard.check(data)
        return data
    }
    /// Its JSONSerialization objects are autoreleased: its own pool frees them before it returns, as a Swift
    /// concurrency thread drains only when it runs out of work.
    public static func decode(_ data: Data) throws -> StoredNote { try autoreleasepool { try decoded(data) } }
    private static func decoded(_ data: Data) throws -> StoredNote {
        try checkVersion(data)
        try JSONGuard.check(data)
        let note = try JSONDecoder().decode(StoredNote.self, from: data)
        try validate(note)
        // Synthesized Codable omits nils. Re-encoding also gives a structural schema for unknown keys.
        let encoder = JSONEncoder()
        let expected = try JSONSerialization.jsonObject(with: encoder.encode(note))
        let actual = try JSONSerialization.jsonObject(with: data)
        guard sameKeys(actual, expected) else { throw NoteFileError.invalid }
        return note
    }
    public static func header(_ data: Data) throws -> NoteHeader { try autoreleasepool { try headerOf(data) } }
    private static func headerOf(_ data: Data) throws -> NoteHeader {
        guard data.last == 44 else { throw NoteFileError.invalid }
        let wrapped = data.dropLast() + Data("}".utf8)
        try checkVersion(wrapped)
        try JSONGuard.check(wrapped)
        struct Envelope: Decodable { let header: NoteHeader }
        let h = try JSONDecoder().decode(Envelope.self, from: wrapped).header
        try validate(StoredNote(header: h))
        let e = JSONEncoder()
        let expected: [String: Any] = ["header": try JSONSerialization.jsonObject(with: e.encode(h))]
        guard sameKeys(try JSONSerialization.jsonObject(with: wrapped), expected) else { throw NoteFileError.invalid }
        return h
    }
    private static func checkVersion(_ data: Data) throws {
        if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let header = root["header"] as? [String: Any], let version = header["schemaVersion"] as? Int, version > 2 {
            throw NoteFileError.newer
        }
    }
    public static func validate(_ n: StoredNote) throws {
        let h = n.header
        if h.schemaVersion > 2 { throw NoteFileError.newer }
        let runFieldsAbsent = h.languageRevision == nil && h.runGeneration == nil && h.runSequence == nil
            && h.liveSequence == nil && h.detectedLanguage == nil
        guard (1...2).contains(h.schemaVersion), h.schemaVersion == 2 || runFieldsAbsent,
              [h.languageRevision, h.runSequence, h.liveSequence].allSatisfy({ $0.map { $0 >= 0 } ?? true }),
              h.runGeneration.map(validGeneration) ?? true, validID(h.id), h.startMs >= 0,
              h.endMs.map({ $0 >= h.startMs }) ?? true,
              h.stopSamples.map({ $0 >= 0 }) ?? true,
              h.captureSequence.map({ $0 >= 0 }) ?? true,
              Set(h.recorded).count == h.recorded.count,
              Set(h.sources.map(\.kind)).count == h.sources.count,
              h.sources.allSatisfy({ (0...1000).contains($0.peakPermille) }),
              Set(n.body.speakers.map(\.id)).count == n.body.speakers.count,
              n.body.speakers.allSatisfy({ $0.color >= 0 && ($0.voicePrint?.q15.allSatisfy { (-32767...32767).contains($0) } ?? true) }),
              n.body.lines.allSatisfy({ line in
                  line.startMs >= 0 && line.endMs >= line.startMs && n.body.speakers.contains { $0.id == line.speaker }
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
    private static func sameKeys(_ a: Any, _ b: Any) -> Bool {
        if let a = a as? [String: Any], let b = b as? [String: Any] {
            return Set(a.keys) == Set(b.keys) && a.allSatisfy { sameKeys($0.value, b[$0.key]!) }
        }
        if let a = a as? [Any], let b = b as? [Any] {
            return a.count == b.count && zip(a, b).allSatisfy(sameKeys)
        }
        return true
    }
}
/// Reject duplicates at every depth and non-integer numeric tokens before JSONDecoder can discard them.
private struct JSONGuard {
    var bytes: [UInt8]
    var i = 0
    static func check(_ data: Data) throws {
        guard String(data: data, encoding: .utf8) != nil else { throw NoteFileError.invalid }
        var p = Self(bytes: Array(data)); try p.value(); p.space()
        guard p.i == p.bytes.count else { throw NoteFileError.invalid }
    }
    mutating func space() { while i < bytes.count && [9, 10, 13, 32].contains(bytes[i]) { i += 1 } }
    mutating func eat(_ byte: UInt8) -> Bool {
        space(); if i < bytes.count && bytes[i] == byte { i += 1; return true }; return false
    }
    mutating func string() throws -> String {
        space(); let start = i
        guard eat(34) else { throw NoteFileError.invalid }
        while i < bytes.count {
            let c = bytes[i]; i += 1
            if c == 92 { guard i < bytes.count else { throw NoteFileError.invalid }; i += 1 }
            else if c == 34 { return try JSONDecoder().decode(String.self, from: Data(bytes[start..<i])) }
        }
        throw NoteFileError.invalid
    }
    mutating func value() throws {
        space(); guard i < bytes.count else { throw NoteFileError.invalid }
        if eat(123) {
            var keys = Set<String>()
            if eat(125) { return }
            repeat {
                guard keys.insert(try string()).inserted, eat(58) else { throw NoteFileError.invalid }
                try value()
                if eat(125) { return }
            } while eat(44)
            throw NoteFileError.invalid
        }
        if eat(91) {
            if eat(93) { return }
            repeat { try value(); if eat(93) { return } } while eat(44)
            throw NoteFileError.invalid
        }
        if bytes[i] == 34 { _ = try string(); return }
        for literal in ["true", "false", "null"] {
            let token = Array(literal.utf8)
            if bytes[i...].starts(with: token) { i += token.count; return }
        }
        let start = i
        _ = eat(45)
        guard i < bytes.count, (48...57).contains(bytes[i]) else { throw NoteFileError.invalid }
        if bytes[i] == 48 { i += 1 }
        else { while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 } }
        guard Int64(String(decoding: bytes[start..<i], as: UTF8.self)) != nil else { throw NoteFileError.invalid }
    }
}
