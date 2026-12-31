// Spec: docs/specs/marks.md
// A note's highlights, `notes/<id>/marks.json` (R1): the transcript lines the user highlighted, each by its id and start,
// with an optional comment; read, checked and changed here, written whole by the store (R2).

import Foundation

/// R1: a highlighted line, by its id and start, and the user's comment on it.
public struct Mark: Codable, Sendable, Equatable {
    public var line: String
    public var startMs: Int64
    public var comment: String?
    public init(line: String, startMs: Int64, comment: String?) { self.line = line; self.startMs = startMs; self.comment = comment }
    private enum CodingKeys: String, CodingKey { case line, startMs, comment }
    // A key this version does not know makes the file one it cannot read, as on Windows.
    public init(from decoder: any Decoder) throws {
        try requireKnownKeys(decoder, ["line", "startMs", "comment"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        line = try c.decode(String.self, forKey: .line)
        startMs = try c.decode(Int64.self, forKey: .startMs)
        comment = try c.decodeIfPresent(String.self, forKey: .comment)
    }
    // A mark without a comment is written with `"comment": null`.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(line, forKey: .line); try c.encode(startMs, forKey: .startMs); try c.encode(comment, forKey: .comment)
    }
}

/// A highlight follows the line with both the saved id and the saved start (marks R2, R3).
public struct MarkTarget: Hashable, Sendable {
    public let line: String
    public let startMs: Int64
    public init(_ line: String, _ startMs: Int64) { self.line = line; self.startMs = startMs }
}

extension Mark {
    public static func byTarget(_ marks: [Mark]) -> [MarkTarget: Mark] {
        Dictionary(marks.lazy.map { (MarkTarget($0.line, $0.startMs), $0) }, uniquingKeysWith: { first, _ in first })
    }
}

extension NoteLine {
    public var markTarget: MarkTarget { MarkTarget(id, startMs) }
}

/// `shared/config/marks.json`.
public struct MarkLimits: Codable, Sendable, Equatable {
    public var maxMarks: Int
    public var maxCommentChars: Int
    public init(maxMarks: Int, maxCommentChars: Int) { self.maxMarks = maxMarks; self.maxCommentChars = maxCommentChars }
}

/// R2: why a change of the marks is refused: a comment too long, one mark too many, the line clicked no longer in the
/// note by its id and start, or a file a newer version wrote.
public enum MarkError: String, Error, Equatable { case commentLong = "comment-long", full, lineGone = "line-gone", newer }

public enum Marks {
    /// The version this app writes and reads (R1).
    public static let version = 1

    /// R1: the marks as this version reads them; nil when the file is not valid.
    public static func parse(_ data: Data, limits: MarkLimits) -> [Mark]? {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == version, valid(file.marks, limits: limits) else { return nil }
        return file.marks
    }

    /// R1: the file's version, when it is a JSON object with a whole-number `version`, so a newer one is left as it is.
    public static func version(_ data: Data) -> Int? {
        struct Versioned: Decodable { let version: Int }
        return try? JSONDecoder().decode(Versioned.self, from: data).version
    }

    /// R1: indented JSON with a final newline.
    public static func encode(_ marks: [Mark]) -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // A `File` always encodes.
        return (try! encoder.encode(File(version: version, marks: marks))) + Data("\n".utf8)
    }

    /// R1: at most `maxMarks`, each of a line id that is not blank and marked once, a start of zero or more, and a comment
    /// that is none or text that is not blank, has no white space at either end and is at most `maxCommentChars` long.
    public static func valid(_ marks: [Mark], limits: MarkLimits) -> Bool {
        var lines = Set<String>()
        return marks.count <= limits.maxMarks && marks.allSatisfy { mark in
            !trimmed(mark.line).isEmpty && lines.insert(mark.line).inserted && mark.startMs >= 0
                && mark.comment.map { !$0.isEmpty && trimmed($0) == $0 && $0.unicodeScalars.count <= limits.maxCommentChars } ?? true
        }
    }

    /// R2: the marks with `line`, which starts at `startMs`, highlighted with `comment`, trimmed and none when blank, in
    /// place of its mark when it has one, else last; or without it when `marked` is false.
    public static func changed(_ marks: [Mark], line: String, startMs: Int64, marked: Bool, comment: String?,
                               limits: MarkLimits) throws(MarkError) -> [Mark] {
        var after = marks
        let at = after.firstIndex { $0.line == line }
        guard marked else { if let at { after.remove(at: at) }; return after }
        let comment = comment.map(trimmed).flatMap { $0.isEmpty ? nil : $0 }
        if let comment, comment.unicodeScalars.count > limits.maxCommentChars { throw .commentLong }
        let mark = Mark(line: line, startMs: startMs, comment: comment)
        if let at { after[at] = mark } else {
            guard after.count < limits.maxMarks else { throw .full }
            after.append(mark)
        }
        return after
    }

    private struct File: Codable {
        let version: Int
        let marks: [Mark]
        init(version: Int, marks: [Mark]) { self.version = version; self.marks = marks }
        init(from decoder: any Decoder) throws {
            try requireKnownKeys(decoder, ["version", "marks"])
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int.self, forKey: .version); marks = try c.decode([Mark].self, forKey: .marks)
        }
    }
    /// The text without white space at either end, as Rust's `trim` takes it.
    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Fails the decode when the object holds a key outside `known`.
func requireKnownKeys(_ decoder: any Decoder, _ known: Set<String>) throws {
    struct AnyKey: CodingKey {
        let stringValue: String
        init(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }
    let keys = try decoder.container(keyedBy: AnyKey.self).allKeys
    if let unknown = keys.first(where: { !known.contains($0.stringValue) }) {
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath + [unknown], debugDescription: "unknown key"))
    }
}
