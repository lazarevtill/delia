import DeliaCore
import DeliaStore
import Foundation
import Testing

// spec: note R1 R3 R5 R6 R7 R8
@Test func macNoteRoundTripsAndListsHeadersWithoutReadingTheBody() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "Синхронизация", startLocal: "2026-11-04 10:00")
    note.body.myNotes = "Мои заметки\n😀"
    try await store.save(note)
    #expect(try await store.load("1") == note)
    let newer = try await store.create(startMs: 1, title: "Second", startLocal: "2026-11-04 10:00")
    #expect(newer.header.id == "2")
    let url = try store.folder("1").appending(path: "note.json")
    var bytes = try Data(contentsOf: url)
    let newline = bytes.firstIndex(of: 10)!
    bytes = bytes[...newline] + Data("body deliberately unreadable".utf8)
    try bytes.write(to: url)
    #expect(try await store.list().notes.map(\.id) == ["2", "1"], "listing never parses body")
    await #expect(throws: NoteFileError.self) { try await store.load("1") }
    #expect(FileManager.default.fileExists(atPath: url.path + ".bad"))
    #expect(try await store.list().unreadable == 1)
    var invalid = newer; invalid.header.id = "../escape"
    await #expect(throws: NoteFileError.self) { try await store.save(invalid) }
    let data = try NoteCodec.encode(newer, limit: 262144)
    let duplicate = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"myNotes\":\"\"", with: "\"myNotes\":\"\",\"myNotes\":\"repeat\"")
    #expect(throws: NoteFileError.self) { try NoteCodec.decode(Data(duplicate.utf8)) }
}
// spec: recording R5 R22 R25 R31
@Test func recoveryPersistsBeforeReturningAndAudioRequiresEverySource() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1000, title: "Synthetic", startLocal: "2026-11-04 10:00")
    note.header.recorded = [.microphone, .system]
    try await store.save(note)
    let folder = try store.folder(note.header.id)
    try Data(repeating: 0, count: 44).write(to: folder.appending(path: "mic.wav"))
    #expect(try await !store.audioKept(note.header))
    try Data(repeating: 0, count: 44).write(to: folder.appending(path: "system.wav"))
    #expect(try await store.audioKept(note.header))
    let pending = try await store.recover(length: { _ in 32000 }, reconcile: { _, _ in })
    #expect(pending.count == 1 && pending[0].endMs == 3000)
    note = try await store.load(note.header.id)
    #expect(note.header.status == .processing && note.header.endMs == 3000)
    #expect(try await store.sweep(budget: 0).isEmpty)
    note.header.status = .ready
    var invalid = note; invalid.body.error = NoteFailure(code: "delete-failed")
    await #expect(throws: NoteFileError.self) { try await store.saveReadyThenSweep(invalid, budget: 0) }
    #expect(try await store.audioKept(note.header))
    #expect(try await store.saveReadyThenSweep(note, budget: 0) == [note.header.id])
    #expect(try await !store.audioKept(note.header))
}

// spec: note R1 R2 R3
@Test func macNoteFixturesAreStrictAndCanonical() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let folder = root.appending(path: "shared/fixtures/mac-note")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["duplicate.json", "valid.json"])
    let valid = try Data(contentsOf: folder.appending(path: "valid.json"))
    #expect(try NoteCodec.encode(NoteCodec.decode(valid), limit: 262144) == valid)
    #expect(throws: NoteFileError.self) { try NoteCodec.decode(Data(contentsOf: folder.appending(path: "duplicate.json"))) }
}

// spec: recording R22 R31
@Test func recoveryNeverShrinksParticipationOrInfersItFromFiles() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 5, title: "test", startLocal: "test")
    note.header.recorded = [.microphone, .system]; try await store.save(note)
    let folder = try store.folder(note.header.id)
    try Data(repeating: 0, count: 48).write(to: folder.appending(path: "mic.wav"))
    let pending = try await store.recover(length: { url in
        let bytes = try Data(contentsOf: url); return (bytes.count - 44) / 2
    }, reconcile: { _, _ in })
    #expect(pending.isEmpty)
    let missing = try await store.load(note.header.id)
    #expect(missing.header.recorded == [.microphone, .system])
    #expect(missing.body.error?.code == "audio-missing")
    #expect(try await !store.audioKept(missing.header))
    let empty = try await store.create(startMs: 6, title: "test", startLocal: "test")
    for source in CaptureSource.allCases {
        try Data(repeating: 0, count: 44).write(to: store.folder(empty.header.id).appending(path: source.file))
    }
    _ = try await store.recover(length: { _ in 0 }, reconcile: { _, _ in })
    #expect(try await store.load(empty.header.id).header.recorded.isEmpty)
}
// spec: recording R13 R22
@Test func recoveryReconcilesEveryParticipatingFileToTheExactStopSample() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 7, title: "test", startLocal: "test")
    note.header.recorded = [.microphone, .system]; note.header.stopSamples = 3211; note.header.endMs = 208
    try await store.save(note)
    for (source, count) in [(CaptureSource.microphone, 4000), (.system, 17)] {
        try Data(repeating: 0, count: 44 + count * 2).write(to: store.folder(note.header.id).appending(path: source.file))
    }
    let pending = try await store.recover(length: { (try Data(contentsOf: $0).count - 44) / 2 }, reconcile: { url, n in
        let file = try FileHandle(forUpdating: url); defer { try? file.close() }
        try file.truncate(atOffset: UInt64(44 + n * 2))
    })
    #expect(pending.count == 1)
    for source in CaptureSource.allCases {
        #expect(try Data(contentsOf: store.folder(note.header.id).appending(path: source.file)).count == 44 + 3211 * 2)
    }
}
// spec: note R2
@Test func newerFractionalAndDifferentSchemasAreNeverQuarantined() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await store.create(startMs: 8, title: "test", startLocal: "test")
    let url = try store.folder(note.header.id).appending(path: "note.json")
    let bytes = Data(#"{"header":{"schemaVersion":2,"newField":0.5},"body":[1.25,null]}"#.utf8)
    try bytes.write(to: url)
    do { _ = try await store.load(note.header.id); Issue.record("newer must throw") }
    catch NoteFileError.newer {} catch { Issue.record("wrong error: \(error)") }
    #expect(try Data(contentsOf: url) == bytes)
    #expect(!FileManager.default.fileExists(atPath: url.path + ".bad"))
}
