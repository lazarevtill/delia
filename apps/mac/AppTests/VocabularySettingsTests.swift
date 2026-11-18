// Settings' vocabulary over a temporary data folder (docs/specs/vocabulary.md R1, R3).
import DeliaCore
import DeliaStore
import Foundation
import Testing

// spec: vocabulary R1 R3
@MainActor @Test func theVocabularyIsSavedBeforeItIsTakenAndARefusedSaveChangesNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let limits = VocabularyLimits(maxEntries: 2, maxChars: 12), file = dir.root.appending(path: "vocabulary.json")
    // Each hand-over with what the file held at that moment: the rows are on disk before anything takes them.
    var taken: [[VocabularyEntry]] = [], onDisk: [SavedVocabulary?] = []
    let settings = VocabularySettings(dir: dir, limits: limits, taken: { taken.append($0); onDisk.append(try? loadVocabulary(dir, limits: limits)) })
    #expect(taken == [[]] && settings.saved.isEmpty) // the launch hands on none
    #expect(await settings.save([VocabularyEntry(heard: "delia", written: " ")]) == S.vocabularyErrorBlank())
    #expect(await settings.save(Array(repeating: VocabularyEntry(heard: "a", written: "A"), count: 3)) == S.vocabularyErrorFull("2"))
    #expect(taken == [[]] && !FileManager.default.fileExists(atPath: file.path))
    #expect(await settings.save([VocabularyEntry(heard: "  delia   app ", written: " Delia ")]) == nil)
    let kept = [VocabularyEntry(heard: "delia app", written: "Delia")]
    #expect(settings.saved == kept && taken == [[], kept] && onDisk == [SavedVocabulary.none, .file(kept)])
    // The next launch hands the saved rows on before any run.
    var relaunched: [VocabularyEntry]?
    _ = VocabularySettings(dir: dir, limits: limits, taken: { relaunched = $0 })
    #expect(relaunched == kept)
    // A newer Delia's file is left as it is, and a save that cannot be written is never taken.
    let newer = Data(#"{"version": 2, "entries": []}"#.utf8)
    try newer.write(to: file)
    var later: [[VocabularyEntry]] = []
    let newerSettings = VocabularySettings(dir: dir, limits: limits, taken: { later.append($0) })
    #expect(newerSettings.newer && newerSettings.saved.isEmpty && later == [[]])
    #expect(await newerSettings.save(kept) == S.vocabularyNotSaved())
    let afterNewer = try Data(contentsOf: file)
    #expect(later == [[]] && afterNewer == newer)
    // A file that cannot be set aside is kept, Settings says so, and a save neither writes over it nor is taken.
    let invalid = Data(#"{"version": 1, "entries": [{"heard": " x", "written": "y"}]}"#.utf8)
    try invalid.write(to: file)
    try FileManager.default.createDirectory(at: dir.root.appending(path: "vocabulary.json.bad/full"), withIntermediateDirectories: true)
    var stuck: [[VocabularyEntry]] = []
    let stuckSettings = VocabularySettings(dir: dir, limits: limits, taken: { stuck.append($0) })
    #expect(stuckSettings.unreadable && stuck == [[]])
    #expect(await stuckSettings.save(kept) == S.vocabularyNotSaved())
    let afterStuck = try Data(contentsOf: file)
    #expect(stuck == [[]] && stuckSettings.unreadable && afterStuck == invalid)
}
