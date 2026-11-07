import DeliaCore
import DeliaStore
import Foundation
import Testing

// spec: recording R22
@Test func recoveryPropagatesProcessingSaveFailureWithoutMarkingAudioUnreadable() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let setup = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await setup.create(startMs: 1, title: "test", startLocal: "test")
    note.header.recorded = [.microphone]
    note.header.stopSamples = 1; note.header.endMs = 2
    try await setup.save(note)
    let folder = try setup.folder(note.header.id)
    try Data(repeating: 0, count: 46).write(to: folder.appending(path: "mic.wav"))
    // The exact recording header fits; the longer processing status must fail its save.
    let limit = try JSONEncoder().encode(note.header).count + 12
    let store = try NoteStore(dir: dir, headerLimit: limit)
    do {
        _ = try await store.recover(length: { _ in 1 }, reconcile: { _, _ in })
        Issue.record("recovery must propagate the failed processing save")
    } catch NoteFileError.tooLarge {} catch { Issue.record("wrong error: \(error)") }
    #expect(try await setup.load(note.header.id) == note, "failed persistence must not become an audio error")
}

// spec: note R6
// spec: recording R22
@Test func recoveryContinuesPastADamagedNoteButPropagatesALaterSaveFailure() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let setup = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await setup.create(startMs: 1, title: "test", startLocal: "test")
    note.header.recorded = [.microphone]
    note.header.stopSamples = 1; note.header.endMs = 2
    try await setup.save(note)
    try Data(repeating: 0, count: 46).write(to: setup.folder(note.header.id).appending(path: "mic.wav"))
    // Listed first: a valid header over a body without a required field.
    let damaged = try await setup.create(startMs: 2, title: "test", startLocal: "test")
    let file = try setup.folder(damaged.header.id).appending(path: "note.json")
    let encoded = try String(contentsOf: file, encoding: .utf8)
    try Data(encoded.replacingOccurrences(of: "\"myNotes\":\"\",", with: "").utf8).write(to: file)
    // Both recording headers fit; the healthy note's longer processing status must fail its save.
    let limit = try JSONEncoder().encode(note.header).count + 12
    let store = try NoteStore(dir: dir, headerLimit: limit)
    do {
        _ = try await store.recover(length: { _ in 1 }, reconcile: { _, _ in })
        Issue.record("recovery must propagate the failed processing save")
    } catch NoteFileError.tooLarge {} catch { Issue.record("wrong error: \(error)") }
    #expect(FileManager.default.fileExists(atPath: file.path + ".bad"))
    #expect(try await setup.load(note.header.id) == note)
}

// spec: recording R31
@Test func retentionReportsFailedDeletionAndContinuesThroughThreeNotes() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    for id in 1...3 {
        var note = try await store.create(startMs: Int64(id), title: "test", startLocal: "test")
        note.header.status = .ready; note.header.recorded = [.microphone]
        try await store.save(note)
        try Data(repeating: 0, count: 46).write(to: store.folder(note.header.id).appending(path: "mic.wav"))
    }
    let blocked = try store.folder("1")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blocked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }
    let result = try await store.sweep(budget: 0)
    #expect(result.changed == ["2", "3"], "failed deletion is not a successfully changed note")
    #expect(result.failures.map(\.id) == ["1"])
    #expect(result.failures.map(\.code) == ["delete-failed"])
    #expect(result.failures.map(\.source) == [.microphone])
    for id in 1...3 {
        #expect(FileManager.default.fileExists(atPath: try store.folder(String(id)).appending(path: "mic.wav").path) == (id == 1))
    }
}

// spec: note R3 R6
// spec: recording R31
@Test func retentionPreservesAudioWhenAReadyHeaderHasACorruptBody() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "test", startLocal: "test")
    note.header.status = .ready; note.header.recorded = [.microphone]
    try await store.save(note)
    let folder = try store.folder(note.header.id)
    let audio = folder.appending(path: "mic.wav"), file = folder.appending(path: "note.json")
    let wav = Data(repeating: 0, count: 46)
    try wav.write(to: audio)
    // Valid JSON and header, but a required body field is absent.
    let encoded = try String(contentsOf: file, encoding: .utf8)
    let corrupt = Data(encoded.replacingOccurrences(of: "\"myNotes\":\"\",", with: "").utf8)
    try corrupt.write(to: file)
    #expect(try await store.list().notes.map(\.id) == ["1"])
    let result = try await store.sweep(budget: 0)
    #expect(result.changed.isEmpty)
    #expect(result.failures.map(\.id) == ["1"])
    #expect(result.failures.map(\.code) == ["note-invalid"])
    #expect(result.failures.map(\.source) == [nil])
    #expect(FileManager.default.fileExists(atPath: audio.path), "invalid body must keep its audio")
    #expect(try Data(contentsOf: audio) == wav)
    #expect(FileManager.default.fileExists(atPath: file.path + ".bad"))
}

// spec: recording R13 R22
private func expectRecoveryOverflow(startMs: Int64, stopSamples: Int) async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: startMs, title: "test", startLocal: "test")
    note.header.recorded = [.microphone]; note.header.stopSamples = stopSamples
    try await store.save(note)
    let folder = try store.folder(note.header.id), wav = Data(repeating: 0, count: 46)
    try wav.write(to: folder.appending(path: "mic.wav"))
    do {
        _ = try await store.recover(length: { _ in 1 }, reconcile: { _, _ in
            Issue.record("overflow must be rejected before reconciling audio")
        })
        Issue.record("unrepresentable recovery end must throw")
    } catch let error as POSIXError { #expect(error.code == .EOVERFLOW) }
    catch { Issue.record("wrong error: \(error)") }
    #expect(try await store.load(note.header.id) == note)
    #expect(try Data(contentsOf: folder.appending(path: "mic.wav")) == wav)
}

// spec: recording R13 R22
@Test func recoveryRejectsEndAdditionOverflow() async throws {
    try await expectRecoveryOverflow(startMs: Int64.max, stopSamples: 1)
}

// spec: recording R13 R22
@Test func recoveryRejectsSampleMultiplicationOverflow() async throws {
    try await expectRecoveryOverflow(startMs: 1, stopSamples: Int.max)
}

// spec: recording R13 R22
@Test func recoveryRejectsRoundingAdditionOverflow() async throws {
    try await expectRecoveryOverflow(startMs: 1, stopSamples: Int(Int64.max / 1000))
}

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
    let pending = try await store.recover(length: { _ in 32000 }, reconcile: { _, _ in }).pending
    #expect(pending.count == 1 && pending[0].endMs == 3000)
    note = try await store.load(note.header.id)
    #expect(note.header.status == .processing && note.header.endMs == 3000)
    let untouched = try await store.sweep(budget: 0)
    #expect(untouched.changed.isEmpty && untouched.failures.isEmpty)
    note.header.status = .ready
    var invalid = note; invalid.body.error = NoteFailure(code: "delete-failed")
    await #expect(throws: NoteFileError.self) { try await store.saveReadyThenSweep(invalid, budget: 0) }
    #expect(try await store.audioKept(note.header))
    let swept = try await store.saveReadyThenSweep(note, budget: 0)
    #expect(swept.changed == [note.header.id] && swept.failures.isEmpty)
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
    }, reconcile: { _, _ in }).pending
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
    }).pending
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
