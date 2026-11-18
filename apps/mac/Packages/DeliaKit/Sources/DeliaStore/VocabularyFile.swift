// Spec: docs/specs/vocabulary.md
// The user's vocabulary, `vocabulary.json` in the data folder (R1): read and checked, and written whole; a file a newer
// version wrote is left as it is.

import DeliaCore
import Foundation

/// R1: what `vocabulary.json` holds.
public enum SavedVocabulary: Equatable, Sendable { case none, file([VocabularyEntry]), newer }

/// The version this app writes and reads (R1).
private let vocabularyVersion = 1

private func vocabularyFile(_ dir: DataDir) -> URL { dir.root.appending(path: "vocabulary.json") }

/// R1: the vocabulary in `dir`. No file is none; a file this version cannot read is renamed `vocabulary.json.bad` first
/// and is none; one a newer version wrote is left as it is. A file that cannot be read at all, or set aside, throws, so a
/// save never writes over it.
public func loadVocabulary(_ dir: DataDir, limits: VocabularyLimits) throws -> SavedVocabulary {
    let url = vocabularyFile(dir)
    let data: Data
    do { data = try Data(contentsOf: url) } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .none }
    let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    if let version = object?["version"] as? Int, version > vocabularyVersion { return .newer }
    if let entries = parsed(object, limits) { return .file(entries) }
    guard rename(url.path(percentEncoded: false), url.path(percentEncoded: false) + ".bad") == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    return .none
}

/// R1: writes the entries whole once they are as `vocabularyChecked` leaves them; one over a newer version's file is
/// refused.
public func saveVocabulary(_ dir: DataDir, _ entries: [VocabularyEntry], limits: VocabularyLimits) throws {
    guard (try? vocabularyChecked(entries, limits: limits)) == entries else { throw CocoaError(.fileWriteUnknown) }
    guard try loadVocabulary(dir, limits: limits) != .newer else { throw CocoaError(.fileWriteNoPermission) }
    struct OnDisk: Encodable { let version: Int; let entries: [VocabularyEntry] }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try writeAtomic(encoder.encode(OnDisk(version: vocabularyVersion, entries: entries)) + Data("\n".utf8), to: vocabularyFile(dir))
}

/// R1: a file of this version, with only the keys it knows, whose entries are as `vocabularyChecked` leaves them.
private func parsed(_ object: [String: Any]?, _ limits: VocabularyLimits) -> [VocabularyEntry]? {
    guard let object, Set(object.keys) == ["version", "entries"], object["version"] as? Int == vocabularyVersion,
          let rows = object["entries"] as? [[String: Any]] else { return nil }
    var entries: [VocabularyEntry] = []
    for row in rows {
        guard Set(row.keys) == ["heard", "written"], let heard = row["heard"] as? String, let written = row["written"] as? String else { return nil }
        entries.append(VocabularyEntry(heard: heard, written: written))
    }
    return (try? vocabularyChecked(entries, limits: limits)) == entries ? entries : nil
}
