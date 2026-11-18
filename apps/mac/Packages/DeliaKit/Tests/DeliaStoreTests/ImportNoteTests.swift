// A note made from an imported file's sound (docs/specs/import.md R3, R4): the store's part.
import DeliaCore
@testable import DeliaAudio
import Foundation
import Testing
import DeliaStore

private func store() throws -> (NoteStore, URL) {
    let root = FileManager.default.temporaryDirectory.appending(path: "delia-import-store-\(UUID().uuidString)")
    return (try NoteStore(dir: DataDir.at(root), headerLimit: 65536), root)
}

// spec: import R3: saved processing with the computer's sound as its one source, the temp WAV moved in, listed by its start
@Test func anImportedNoteIsSavedProcessingWithItsSoundMovedInAndListedByItsStart() async throws {
    let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
    _ = try await store.create(startMs: 5_000, title: "newer", startLocal: "2026-11-18 10:00", status: .ready)
    let temp = store.importTemp(), notes = await store.root
    #expect(temp.deletingLastPathComponent().standardizedFileURL == notes.standardizedFileURL)
    try writeWav(temp, samples: 16001)
    let note = try await store.importNote(title: "Team sync", startMs: 1_000, startLocal: "2026-11-17 09:00", audio: temp, samples: 16001)
    #expect(note.header.status == .processing && note.header.recorded == [.system] && note.header.stopSamples == 16001)
    #expect(note.header.endMs == 2_001 && note.header.title == "Team sync" && note.header.startLocal == "2026-11-17 09:00")
    #expect(try recordedSampleCount(store.folder(note.header.id).appending(path: CaptureSource.system.file)) == 16001)
    #expect(!FileManager.default.fileExists(atPath: temp.path))
    let listing = try await store.list()
    #expect(listing.notes.map(\.header.title) == ["newer", "Team sync"] && listing.unreadable == 0)
    #expect(NoteStore.listedFirst(listing.notes[0].header, listing.notes[1].header))
}

// spec: import R3 R4: a temp file a quit left is removed at the next launch, and a note that cannot be made leaves nothing
@Test func anImportThatFailsOrIsCutShortLeavesNothingBehind() async throws {
    let (store, root) = try store(); defer { try? FileManager.default.removeItem(at: root) }
    let left = store.importTemp(), notes = await store.root
    try Data("half".utf8).write(to: left)
    // Only an exact `import-<UUID>.wav` that is a plain file is Delia's: another name, a folder and a link stay.
    let other = notes.appending(path: "import-client.wav"), folder = notes.appending(path: "import-x.wav")
    let linked = notes.appending(path: "import-\(UUID().uuidString).wav"), target = root.appending(path: "kept.wav")
    let named = notes.appending(path: "import-\(UUID().uuidString).wav")
    try Data("client".utf8).write(to: other); try Data("target".utf8).write(to: target)
    try FileManager.default.createDirectory(at: named, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data("inside".utf8).write(to: folder.appending(path: "inside.txt")); try Data("inside".utf8).write(to: named.appending(path: "inside.txt"))
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: target)
    _ = try NoteStore(dir: DataDir.at(root), headerLimit: 65536)
    #expect(!FileManager.default.fileExists(atPath: left.path))
    #expect(try Data(contentsOf: other) == Data("client".utf8) && (try Data(contentsOf: target)) == Data("target".utf8))
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "inside.txt").path))
    #expect(FileManager.default.fileExists(atPath: named.appending(path: "inside.txt").path))
    #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: linked.path)) != nil)
    for kept in [other, folder, linked, named] { try FileManager.default.removeItem(at: kept) }
    let missing = store.importTemp() // no sound was written: moving it in fails
    await #expect(throws: (any Error).self) {
        try await store.importNote(title: "x", startMs: 1_000, startLocal: "2026-11-17 09:00", audio: missing, samples: 0)
    }
    #expect(try await store.list().notes.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: await store.root.path).isEmpty)
}
