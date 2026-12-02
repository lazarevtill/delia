// Why a note's recording stopped by itself, `stop.json` beside its note file (docs/specs/note.md R25): the one file this
// version writes, and its read, which changes nothing. `NoteStore.saveStop` and `readStop` use them.
import Foundation

/// What a read of a note's stop file found (note R25): no file, a stop at its call's end, one after a long quiet (recording
/// R34), a file this version cannot read, or one a newer version wrote; the last two are left as they are.
public enum StopRead: Equatable, Sendable { case none, callEnded, quiet, unreadable, newer }
/// Why `saveStop` wrote nothing: the note's folder holds a file a newer version wrote, which is never written over.
public enum StopFileError: Error { case newer }

enum StopFile {
    /// The version this app writes and reads.
    static let version = 1
    /// R25: the file this version writes for each reason, indented JSON with a final newline.
    static func bytes(quiet: Bool) -> Data {
        Data("{\n  \"version\": 1,\n  \"reason\": \"\(quiet ? "quiet" : "call-ended")\"\n}\n".utf8)
    }

    /// R25: first the top-level `version`, read permissively as a whole number, as `NoteCodec` reads a note's before its
    /// strict parse, so a newer file is newer whatever else it holds, a fraction included; then version 1 read strictly,
    /// a duplicate key refused: exactly `version` 1 and `reason` "call-ended" or "quiet", else unreadable.
    static func read(_ data: Data) -> StopRead {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let version = root["version"] as? Int,
           version > Self.version { return .newer }
        guard let root = (try? JSONGuard.tree(data)) as? [String: Any], root.count == 2, root["version"] as? Int64 == 1,
              let reason = root["reason"] as? String else { return .unreadable }
        if reason.unicodeScalars.elementsEqual("call-ended".unicodeScalars) { return .callEnded }
        return reason.unicodeScalars.elementsEqual("quiet".unicodeScalars) ? .quiet : .unreadable
    }
}
