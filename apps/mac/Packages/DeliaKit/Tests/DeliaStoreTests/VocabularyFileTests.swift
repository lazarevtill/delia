// The user's vocabulary file, `vocabulary.json` in the data folder (docs/specs/vocabulary.md R1).

import DeliaCore
import Foundation
import Testing
import DeliaStore

private let limits = VocabularyLimits(maxEntries: 2, maxChars: 12)

// spec: vocabulary R1
@Test func noVocabularyFileIsNoneASaveReadsBackABadFileIsSetAsideAndANewerOneIsLeftAlone() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "delia-vocabulary-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let dir = try DataDir.at(root), file = root.appending(path: "vocabulary.json")
    #expect(try loadVocabulary(dir, limits: limits) == .none)
    let entries = [VocabularyEntry(heard: "concord", written: "Konkord")]
    try saveVocabulary(dir, entries, limits: limits)
    #expect(try loadVocabulary(dir, limits: limits) == .file(entries))
    // What `vocabularyChecked` would not leave as it is, and keys this version does not know, are set aside.
    for bad in [#"{"version": 1, "entries": [{"heard": " x", "written": "y"}]}"#, #"{"version": 1, "entries": [], "hotwords": true}"#, "{"] {
        try Data(bad.utf8).write(to: file)
        #expect(try loadVocabulary(dir, limits: limits) == .none)
        #expect(FileManager.default.fileExists(atPath: file.path + ".bad") && !FileManager.default.fileExists(atPath: file.path))
    }
    #expect(throws: (any Error).self) { try saveVocabulary(dir, [VocabularyEntry(heard: " x", written: "y")], limits: limits) }
    let newer = Data(#"{"version": 2, "entries": [], "hotwords": true}"#.utf8)
    try newer.write(to: file)
    #expect(try loadVocabulary(dir, limits: limits) == .newer)
    #expect(throws: (any Error).self) { try saveVocabulary(dir, [], limits: limits) }
    #expect(try Data(contentsOf: file) == newer)
}

// spec: vocabulary R1: a file that cannot be set aside is kept: the read fails and a save never writes over it
@Test func aVocabularyFileThatCannotBeSetAsideIsNeverWrittenOver() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "delia-vocabulary-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let dir = try DataDir.at(root), file = root.appending(path: "vocabulary.json")
    let original = Data(#"{"version": 1, "entries": [{"heard": " x", "written": "y"}]}"#.utf8)
    try original.write(to: file)
    try FileManager.default.createDirectory(at: root.appending(path: "vocabulary.json.bad/full"), withIntermediateDirectories: true)
    #expect(throws: (any Error).self) { try loadVocabulary(dir, limits: limits) }
    #expect(throws: (any Error).self) { try saveVocabulary(dir, [VocabularyEntry(heard: "a", written: "A")], limits: limits) }
    #expect(try Data(contentsOf: file) == original)
}
