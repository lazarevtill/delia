// Settings' vocabulary over a temporary data folder (docs/specs/vocabulary.md R1, R3).
import DeliaCore
import DeliaStore
import Foundation
import Testing

// spec: vocabulary R1 R3
@MainActor @Test func theVocabularyIsSavedBeforeItIsTakenAndARefusedSaveChangesNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var taken: [[VocabularyEntry]] = []
    let limits = VocabularyLimits(maxEntries: 2, maxChars: 12)
    let settings = VocabularySettings(dir: dir, limits: limits, taken: { taken.append($0) })
    #expect(taken == [[]] && settings.saved.isEmpty) // the launch hands on none
    #expect(await settings.save([VocabularyEntry(heard: "delia", written: " ")]) == S.vocabularyErrorBlank())
    #expect(await settings.save(Array(repeating: VocabularyEntry(heard: "a", written: "A"), count: 3)) == S.vocabularyErrorFull("2"))
    #expect(taken == [[]] && !FileManager.default.fileExists(atPath: dir.root.appending(path: "vocabulary.json").path))
    #expect(await settings.save([VocabularyEntry(heard: "  delia   app ", written: " Delia ")]) == nil)
    let kept = [VocabularyEntry(heard: "delia app", written: "Delia")]
    let onDisk = try loadVocabulary(dir, limits: limits)
    #expect(settings.saved == kept && taken.last == kept && onDisk == .file(kept))
    // The next launch hands the saved rows on before any run.
    var relaunched: [VocabularyEntry]?
    _ = VocabularySettings(dir: dir, limits: limits, taken: { relaunched = $0 })
    #expect(relaunched == kept)
    // A newer Delia's file is left as it is and nothing is taken.
    let newer = Data(#"{"version": 2, "entries": []}"#.utf8)
    try newer.write(to: dir.root.appending(path: "vocabulary.json"))
    let later = VocabularySettings(dir: dir, limits: limits, taken: { _ in })
    #expect(later.newer && later.saved.isEmpty)
    #expect(await later.save(kept) == S.vocabularyNotSaved())
    #expect(try Data(contentsOf: dir.root.appending(path: "vocabulary.json")) == newer)
}
