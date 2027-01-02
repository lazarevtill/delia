import DeliaCore
@testable import DeliaAudio
@testable import DeliaStore
import Foundation
import Synchronization
import Testing

// spec: recording R22
@Test func recoveryReportsAFailedSaveAndGoesOnToTheNextNote() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var notes: [StoredNote] = []
    for startMs in [Int64(1), 2] {
        var note = try await store.create(startMs: startMs, title: "test", startLocal: "test")
        note.header.recorded = [.microphone]
        note.header.stopSamples = 1; note.header.endMs = startMs + 1
        try await store.save(note)
        try Data(repeating: 0, count: 46).write(to: store.folder(note.header.id).appending(path: "mic.wav"))
        notes.append(note)
    }
    // Listed first: a note whose folder cannot be written, so its processing save fails.
    let blocked = try store.folder(notes[1].header.id)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blocked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }
    let result = try await store.recover(length: { _ in 1 }, reconcile: { _, _ in })
    #expect(result.failures.map(\.id) == [notes[1].header.id])
    #expect(result.failures.map(\.code) == ["save-failed"])
    #expect(result.pending.map(\.id) == [notes[0].header.id], "recovery goes on to the next note")
    #expect(try await store.load(notes[1].header.id) == notes[1], "failed persistence must not become an audio error")
    #expect(try await store.load(notes[0].header.id).header.status == .processing)
}

// spec: note R6
// spec: recording R22
@Test func recoveryReportsADamagedNoteAndALaterSaveFailureWithoutThrowing() async throws {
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
    let result = try await store.recover(length: { _ in 1 }, reconcile: { _, _ in })
    #expect(result.failures.map(\.id) == [damaged.header.id, note.header.id])
    #expect(result.failures.map(\.code) == ["note-invalid", "save-failed"])
    #expect(result.pending.isEmpty)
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

// spec: search R1: search reads each note off the store's actor and changes nothing, not even an invalid file
@Test func aSearchReadChangesNothing() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "test", startLocal: "test", status: .ready)
    note.body.myNotes = "budget"; try await store.save(note)
    #expect(try store.read("1").body.myNotes == "budget")
    let file = try store.folder("1").appending(path: "note.json")
    try Data("{".utf8).write(to: file)
    #expect(throws: (any Error).self) { try store.read("1") }
    #expect(throws: (any Error).self) { try store.read("../1") }
    #expect(FileManager.default.fileExists(atPath: file.path) && !FileManager.default.fileExists(atPath: file.path + ".bad"))
}

// spec: recording R43
@Test func theDaysKeptSweepOlderReadyAudioUnderTheBudgetAndNeverTouchARecordingOrATranscription() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    for (start, status) in [(Int64(1), NoteStatus.recording), (2, .processing), (3, .ready), (4, .ready), (20, .ready)] {
        var note = try await store.create(startMs: start, title: "test", startLocal: "test")
        note.header.status = status; note.header.recorded = [.microphone]; note.body.myNotes = "kept"
        try await store.save(note)
        try Data(repeating: 0, count: 46).write(to: store.folder(note.header.id).appending(path: "mic.wav"))
    }
    #expect(try await store.sweep(budget: .max, before: 10).changed == ["3", "4"])
    #expect(try await store.sweepAvailability(budget: .max, before: 10).availability.isEmpty)
    for id in ["1", "2", "3", "4", "20"] {
        #expect(FileManager.default.fileExists(atPath: try store.folder(id).appending(path: "mic.wav").path) == !["3", "4"].contains(id))
        #expect(try await store.load(id).body.myNotes == "kept", "the note and its text always stay")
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
    // Listed after the overflowing note, which must not keep it from being recovered.
    var healthy = try await store.create(startMs: 0, title: "test", startLocal: "test")
    healthy.header.recorded = [.microphone]; healthy.header.stopSamples = 1
    try await store.save(healthy)
    var note = try await store.create(startMs: startMs, title: "test", startLocal: "test")
    note.header.recorded = [.microphone]; note.header.stopSamples = stopSamples
    try await store.save(note)
    let id = note.header.id, folder = try store.folder(id), wav = Data(repeating: 0, count: 46)
    for folder in [try store.folder(healthy.header.id), folder] { try wav.write(to: folder.appending(path: "mic.wav")) }
    let result = try await store.recover(length: { _ in 1 }, reconcile: { url, _ in
        if url.deletingLastPathComponent().lastPathComponent == id { Issue.record("overflow must be rejected before reconciling audio") }
    })
    #expect(result.failures.map(\.id) == [note.header.id])
    #expect(result.failures.map(\.code) == ["note-invalid"])
    #expect(result.pending.map(\.id) == [healthy.header.id], "recovery goes on to the next note")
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
    let count = ParseCount()
    let saved = try await NoteCodec.$parses.withValue(count) { try await store.save(note) }
    #expect(saved == note && count.value.withLock { $0 } == 0)
    var broken = note
    broken.body.lines = [NoteLine(id: "l", speaker: "absent", startMs: 0, endMs: 1, text: "Unassigned")]
    await #expect(throws: NoteFileError.invalid) { try await store.save(broken) }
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
    await #expect(throws: NoteFileError.self) { try await store.save(invalid) }
    #expect(try await store.audioKept(note.header))
    try await store.save(note)
    let swept = try await store.sweep(budget: 0)
    #expect(swept.changed == [note.header.id] && swept.failures.isEmpty)
    #expect(try await !store.audioKept(note.header))
}

// spec: note R1 R2 R3 R10 summary R27
@Test func macNoteFixturesAreStrictAndCanonical() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let folder = root.appending(path: "shared/fixtures/mac-note")
    let rejected: [String: NoteFileError] = ["duplicate.json": .invalid, "newer.json": .newer, "v1-run-fields.json": .invalid,
                                             "negative-sequence.json": .invalid, "bad-generation.json": .invalid, "v2-edited.json": .invalid,
                                             "v3-own-title.json": .invalid, "own-title-false.json": .invalid]
    let valid = ["valid.json", "valid-v2.json", "draft.json", "edited.json", "own-title.json", "own-title-edited.json"]
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == (valid + rejected.keys).sorted())
    // Schema 1 is replayed as schema 1: reading never upgrades it.
    for (name, version) in [("valid.json", 1), ("valid-v2.json", 2), ("draft.json", 2), ("edited.json", 3), ("own-title.json", 4), ("own-title-edited.json", 4)] {
        let data = try Data(contentsOf: folder.appending(path: name))
        let note = try NoteCodec.decode(data)
        #expect(note.header.schemaVersion == version)
        #expect(try NoteCodec.header(data[..<data.firstIndex(of: 10)!]) == note.header)
        #expect(try NoteCodec.encode(note, limit: 262144) == data)
    }
    let v2 = try NoteCodec.decode(Data(contentsOf: folder.appending(path: "valid-v2.json"))).header
    // spec: note R19 R20: a renamed speaker and a fixed line, marked as the user's changes, in version 3.
    let edited = try NoteCodec.decode(Data(contentsOf: folder.appending(path: "edited.json"))).body
    #expect(edited.edited == true && edited.speakers.map(\.name) == ["Анна", "Борис"] && edited.lines[0].text == "Привет всем")
    #expect(v2.languageRevision == 3 && v2.runGeneration == "0F2B-run" && v2.runSequence == 5 && v2.liveSequence == 4 && v2.detectedLanguage == .ru)
    // spec: summary R27: the mark of a title Delia gave, in version 4, beside the user's mark of their changes.
    let own = try NoteCodec.decode(Data(contentsOf: folder.appending(path: "own-title-edited.json")))
    #expect(own.header.titleOwn == true && own.body.edited == true && v2.titleOwn == nil)
    for (name, error) in rejected {
        let data = try Data(contentsOf: folder.appending(path: name))
        #expect(throws: error, "\(name)") { try NoteCodec.decode(data) }
        let header = data[..<data.firstIndex(of: 10)!]
        // duplicate.json repeats a body key and v2-edited.json holds a body key of version 3, so only the full reader can
        // see them.
        if name == "duplicate.json" || name == "v2-edited.json" { _ = try NoteCodec.header(header) }
        else { #expect(throws: error, "\(name)") { try NoteCodec.header(header) } }
    }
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
    let bytes = Data(#"{"header":{"schemaVersion":5,"newField":0.5},"body":[1.25,null]}"#.utf8)
    try bytes.write(to: url)
    do { _ = try await store.load(note.header.id); Issue.record("newer must throw") }
    catch NoteFileError.newer {} catch { Issue.record("wrong error: \(error)") }
    #expect(try Data(contentsOf: url) == bytes)
    #expect(!FileManager.default.fileExists(atPath: url.path + ".bad"))
}

/// An atomic writer that fails the next `remaining` writes, leaving the file on disk as it was.
final class WriteFailures: Sendable {
    let remaining = Mutex(0)
    var write: @Sendable (Data, URL) throws -> Void {
        { [self] data, url in
            if remaining.withLock({ n in defer { n = max(0, n - 1) }; return n > 0 }) { throw POSIXError(.EIO) }
            try writeAtomic(data, to: url)
        }
    }
}

/// A recorded WAV written by capture's writer: `samples` samples of 0.25, ended there unless the recording was cut short.
func writeWav(_ url: URL, samples: Int, ended: Bool = true) throws {
    let wav = try WavWriter(url)
    try wav.append(Array(repeating: 0.25, count: samples))
    if ended { try wav.end(at: samples) }
}

/// A note saved with every source's WAV of `samples` samples, as a Stop leaves it.
func savedNote(_ store: NoteStore, status: NoteStatus, samples: Int = 1, startMs: Int64 = 1) async throws -> StoredNote {
    var note = try await store.create(startMs: startMs, title: "test", startLocal: "test")
    note.header.status = status; note.header.recorded = [.microphone, .system]
    note.header.stopSamples = samples; note.header.endMs = startMs + 1
    note.header.sources[0].received = true; note.header.sources[1].warnings = [.interrupted] // system opened, silent
    note.body.myNotes = "mine"; note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "old", speaker: "me", startMs: 0, endMs: 1, text: "old transcript")]
    try await store.save(note)
    for source in CaptureSource.allCases {
        try writeWav(store.folder(note.header.id).appending(path: source.file), samples: samples)
    }
    return note
}

// spec: recording R29
@Test func languageSaveFailsBeforeUse() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let failures = WriteFailures()
    let store = try NoteStore(dir: dir, headerLimit: 262144, atomicWrite: failures.write)
    var note = try await store.create(startMs: 1, title: "test", startLocal: "test")
    note = try await store.update(note.header.id) { $0.header.detectedLanguage = .ru }
    let file = try store.folder(note.header.id).appending(path: "note.json"), before = try Data(contentsOf: file)
    failures.remaining.withLock { $0 = 1 }
    await #expect(throws: POSIXError.self) { try await store.setLanguage(note.header.id, expectedRevision: 0, to: .ru) }
    #expect(try Data(contentsOf: file) == before, "a failed save leaves the old language and revision")
    #expect(try await store.load(note.header.id) == note)
    let changed = try await store.setLanguage(note.header.id, expectedRevision: 0, to: .ru)
    #expect(changed.header.language == .ru && changed.header.languageRevision == 1 && changed.header.detectedLanguage == nil)
    #expect(try await store.load(note.header.id) == changed)
    do { _ = try await store.setLanguage(note.header.id, expectedRevision: 0, to: .auto); Issue.record("stale revision accepted") }
    catch RunStoreError.stale {}
    for status in [NoteStatus.processing, .ready] {
        let other = try await store.update(note.header.id) { $0.header.status = status }
        do { _ = try await store.setLanguage(note.header.id, expectedRevision: 1, to: .auto); Issue.record("\(status) accepted a language") }
        catch RunStoreError.invalidState {}
        #expect(try await store.load(note.header.id) == other)
    }
    _ = try await store.update(note.header.id) { $0.header.status = .failed; $0.body.error = NoteFailure(code: "decode-failed") }
    #expect(try await store.setLanguage(note.header.id, expectedRevision: 1, to: .auto).header.languageRevision == 2)
}

// spec: recording R29
@Test func languageChangeAfterStopIsRefused() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let created = try await store.create(startMs: 1, title: "test", startLocal: "test")
    // Stop saves its cutoff before teardown, while the status is still recording.
    let stopped = try await store.update(created.header.id) { $0.header.endMs = 2; $0.header.stopSamples = 1 }
    #expect(stopped.header.status == .recording)
    let file = try store.folder(created.header.id).appending(path: "note.json"), before = try Data(contentsOf: file)
    do { _ = try await store.setLanguage(created.header.id, expectedRevision: 0, to: .ru); Issue.record("a stopped recording changed language") }
    catch RunStoreError.invalidState {}
    #expect(try Data(contentsOf: file) == before)
}

// spec: recording R32: a note already queued for re-transcription, or being re-transcribed, is processing, so a second
// Transcribe Again is refused and changes nothing
@Test func aSecondTranscribeAgainOfAQueuedNoteIsRefused() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let id = try await savedNote(store, status: .ready).header.id
    let (_, queued) = try await store.beginRun(id, generation: "first", purpose: .retranscribe(.ru), length: recordedSampleCount)
    do {
        _ = try await store.beginRun(id, generation: "second", purpose: .retranscribe(.auto), length: recordedSampleCount)
        Issue.record("a queued note was accepted again")
    } catch RunStoreError.invalidState {}
    #expect(try await store.load(id) == queued)
}

// spec: recording R32
@Test func missingRecordedSourcePreservesTranscript() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await savedNote(store, status: .ready)
    let folder = try store.folder(note.header.id), file = folder.appending(path: "note.json")
    let system = folder.appending(path: CaptureSource.system.file)
    let before = try Data(contentsOf: file)
    // Missing, a real WAV of the wrong length (only the second recorded source), then bytes that are not a WAV.
    for replace in [nil, { try writeWav(system, samples: 2) }, { try Data(repeating: 0, count: 46).write(to: system) }] as [(() throws -> Void)?] {
        try? FileManager.default.removeItem(at: system)
        try replace?()
        do { _ = try await store.beginRun(note.header.id, generation: "g", purpose: .retranscribe(.ru), length: recordedSampleCount); Issue.record("bad set accepted") }
        catch RunStoreError.unavailable {}
        #expect(try Data(contentsOf: file) == before, "a rejected re-transcription changes nothing")
    }
    try FileManager.default.removeItem(at: system); try writeWav(system, samples: 1)
    let (token, accepted) = try await store.beginRun(note.header.id, generation: "g", purpose: .retranscribe(.ru), length: recordedSampleCount)
    #expect(token == RunToken(id: note.header.id, generation: "g", languageRevision: 1))
    #expect(accepted.header.status == .processing && accepted.header.language == .ru && accepted.header.runSequence == 0)
    #expect(accepted.body == note.body, "the old transcript stays until the run saves its own")
    #expect(try await store.load(note.header.id) == accepted)
}

// spec: recording R35, note R24
@Test func progressPersistsEverySequenceWithoutParsingTheSameSavedTranscriptAgain() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let failures = WriteFailures()
    let store = try NoteStore(dir: dir, headerLimit: 262144, atomicWrite: failures.write)
    let id = try await savedNote(store, status: .ready).header.id
    let (token, _) = try await store.beginRun(id, generation: "again", purpose: .retranscribe(.ru), length: recordedSampleCount)
    var expected = try await store.update(id) {
        $0.header.title = "Edited \"title\"\n中"
        $0.header.titleOwn = true
        $0.body.lines[0].text = "Текст\n\u{0000} with \"quotes\" and a literal ,\\n"
    }
    let file = try store.folder(id).appending(path: "note.json")
    let before = try Data(contentsOf: file)
    failures.remaining.withLock { $0 = 1 }
    await #expect(throws: POSIXError.self) { try await store.recordProgress(token, sequence: 1) }
    #expect(try Data(contentsOf: file) == before)
    let count = ParseCount()
    for sequence in [1, 9, 10, 100, Int.max] {
        let saved = try await NoteCodec.$parses.withValue(count) { try await store.recordProgress(token, sequence: sequence) }
        #expect(saved)
        expected.header.runSequence = sequence
        #expect(try Data(contentsOf: file) == NoteCodec.encode(expected, limit: 262144))
    }
    #expect(count.value.withLock { $0 } == 0)
    #expect(try await store.load(id) == expected)
}

// spec: recording R35, note R24
@Test func progressRechecksAReplacedFileEvenAtTheSameLength() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let id = try await savedNote(store, status: .processing).header.id
    let (token, note) = try await store.beginRun(id, generation: "one", purpose: .stopped, length: recordedSampleCount)
    let file = try store.folder(id).appending(path: "note.json")
    let original = try Data(contentsOf: file)
    var edited = note
    edited.body.lines[0].text = "new transcript"
    let external = try NoteCodec.encode(edited, limit: 262144)
    #expect(external.count == original.count)
    try writeAtomic(external, to: file)
    #expect(try await store.recordProgress(token, sequence: 1))
    #expect(try await store.load(id).body == edited.body)
    edited.header.runGeneration = "two"
    edited.header.runSequence = 1
    let replaced = try NoteCodec.encode(edited, limit: 262144)
    try writeAtomic(replaced, to: file)
    #expect(try await !store.recordProgress(token, sequence: 2))
    #expect(try Data(contentsOf: file) == replaced)
    edited = note
    edited.header.id = "2"
    let misplaced = try NoteCodec.encode(edited, limit: 262144)
    try writeAtomic(misplaced, to: file)
    await #expect(throws: NoteFileError.invalid) { try await store.recordProgress(token, sequence: 2) }
    #expect(try Data(contentsOf: file) == misplaced)
    let newer = Data(#"{"header":{"schemaVersion":5,"extra":0.5},"body":{}}"#.utf8)
    try writeAtomic(newer, to: file)
    await #expect(throws: NoteFileError.newer) { try await store.recordProgress(token, sequence: 3) }
    #expect(try Data(contentsOf: file) == newer)
    let broken = Data(String(decoding: original, as: UTF8.self).replacingOccurrences(of: "old transcript", with: "old\ntranscript").utf8)
    #expect(broken.count == original.count && broken != original)
    try writeAtomic(broken, to: file)
    let stale = RunToken(id: id, generation: "old", languageRevision: 0)
    #expect(try await !store.recordProgress(stale, sequence: 3))
    #expect(try Data(contentsOf: file) == broken)
    await #expect(throws: NoteFileError.invalid) { try await store.recordProgress(token, sequence: 3) }
    #expect(try Data(contentsOf: file.appendingPathExtension("bad")) == broken)
}

// spec: recording R35, note R24
@Test func progressAfterAnAmbiguousWriteOrAnotherNotesRunReadsTheLatestSequence() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let failAfterWrite = Mutex(false)
    let store = try NoteStore(dir: dir, headerLimit: 262144, atomicWrite: { data, file in
        try writeAtomic(data, to: file)
        if failAfterWrite.withLock({ $0 }) { throw POSIXError(.EIO) }
    })
    let id = try await savedNote(store, status: .processing).header.id
    let (one, _) = try await store.beginRun(id, generation: "a", purpose: .stopped, length: recordedSampleCount)
    failAfterWrite.withLock { $0 = true }
    await #expect(throws: POSIXError.self) { try await store.recordProgress(one, sequence: 5) }
    failAfterWrite.withLock { $0 = false }
    #expect(try await !store.recordProgress(one, sequence: 4))
    #expect(try await store.recordProgress(one, sequence: 6))
    let other = try await savedNote(store, status: .processing, startMs: 2).header.id
    let (two, _) = try await store.beginRun(other, generation: "a", purpose: .stopped, length: recordedSampleCount)
    #expect(try await store.recordProgress(one, sequence: 7))
    #expect(try await store.recordProgress(two, sequence: 1))
    #expect(try await store.load(id).header.runSequence == 7)
    #expect(try await store.load(other).header.runSequence == 1)
}

// spec: recording R35, note R2 R24
@Test func aProgressSequenceGrowingByADigitStillChecksTheHeaderLimit() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let initial = try NoteStore(dir: dir, headerLimit: 262144)
    let id = try await savedNote(initial, status: .processing).header.id
    let (token, note) = try await initial.beginRun(id, generation: "one", purpose: .stopped, length: recordedSampleCount)
    let file = try initial.folder(id).appending(path: "note.json")
    let limit = try #require(try Data(contentsOf: file).firstIndex(of: 10)) + 1
    let store = try NoteStore(dir: dir, headerLimit: limit)
    try await store.save(note)
    #expect(try await store.recordProgress(token, sequence: 9))
    await #expect(throws: NoteFileError.tooLarge) { try await store.recordProgress(token, sequence: 10) }
    #expect(try await store.load(id).header.runSequence == 9)
}

// spec: recording R9 R12
@Test func staleRunCannotSave() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await savedNote(store, status: .processing), id = note.header.id
    let built = BuiltTranscript(speakers: note.body.speakers, lines: [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1, text: "new")])
    let (first, _) = try await store.beginRun(id, generation: "first", purpose: .stopped, length: recordedSampleCount)
    let (second, _) = try await store.beginRun(id, generation: "second", purpose: .stopped, length: recordedSampleCount)
    #expect(try await !store.runIsCurrent(first))
    #expect(try await store.runIsCurrent(second))
    #expect(try await !store.runIsCurrent(RunToken(id: id, generation: "second", languageRevision: 1)))
    #expect(try await !store.recordProgress(first, sequence: 1))
    #expect(try await store.recordProgress(second, sequence: 1))
    #expect(try await !store.recordProgress(second, sequence: 1), "a sequence must grow")
    do { _ = try await store.finishRun(first, transcript: built, detected: .und); Issue.record("stale run saved") }
    catch RunStoreError.stale {}
    #expect(try await store.failRun(first, code: "decode-failed") == nil)
    let failed = try #require(try await store.failRun(second, code: "decode-failed"))
    #expect(failed.header.status == .failed && failed.body.lines == note.body.lines, "a failed run keeps the transcript")
    do { _ = try await store.finishRun(second, transcript: built, detected: .und); Issue.record("failed run saved") }
    catch RunStoreError.stale {}
    for purpose in [RunPurpose.stopped, .retranscribe(.ru)] {
        do { _ = try await store.beginRun(id, generation: "x", purpose: purpose, length: recordedSampleCount); Issue.record("wrong status accepted") }
        catch RunStoreError.invalidState {}
    }
    #expect(try await store.load(id) == failed)
    let (retry, running) = try await store.beginRun(id, generation: "retry", purpose: .retry, length: recordedSampleCount)
    #expect(running.header.status == .processing && running.body.error == nil && running.header.runSequence == 0)
    #expect(running.header.language == note.header.language && retry.languageRevision == 0)
    do { _ = try await store.beginRun(id, generation: "x", purpose: .retry, length: recordedSampleCount); Issue.record("retry of a processing note") }
    catch RunStoreError.invalidState {}
    do { _ = try await store.beginRun(id, generation: "bad_generation", purpose: .stopped, length: recordedSampleCount); Issue.record("bad generation saved") }
    catch NoteFileError.invalid {}
    #expect(try await store.finishRun(retry, transcript: built, detected: .und).body.lines == built.lines)
}

// spec: recording R34
@Test func liveAfterStopCannotAppend() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let created = try await store.create(startMs: 1, title: "test", startLocal: "test"), id = created.header.id
    _ = try await store.beginCapture(id, generation: "cap")
    let speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "others", name: "Others", color: 1, isMe: false)]
    func line(_ source: CaptureSource, _ n: Int, _ start: Int64) -> NoteLine {
        NoteLine(id: "live-\(source.rawValue)-\(n)", speaker: source == .microphone ? "me" : "others", startMs: start, endMs: start + 1, text: "w\(n)")
    }
    func live(_ sequence: Int, _ source: CaptureSource, _ lines: [NoteLine], generation: String = "cap", revision: Int = 0) async throws -> StoredNote? {
        try await store.replaceLive(id, captureGeneration: generation, languageRevision: revision, sequence: sequence,
                                    source: source, lines: lines, speakers: speakers)
    }
    _ = try #require(try await live(1, .microphone, [line(.microphone, 1, 10)]))
    _ = try #require(try await live(2, .system, [line(.system, 1, 5)]))
    let replaced = try #require(try await live(3, .microphone, [line(.microphone, 1, 10), line(.microphone, 2, 20)]))
    #expect(replaced.body.lines.map(\.id) == ["live-system-1", "live-microphone-1", "live-microphone-2"])
    #expect(replaced.header.liveSequence == 3 && replaced.body.speakers == speakers)
    #expect(try await live(3, .system, []) == nil, "a sequence must grow")
    #expect(try await live(4, .system, [], generation: "old") == nil)
    #expect(try await live(4, .system, [], revision: 1) == nil, "a language change invalidates live work")
    do { _ = try await live(4, .system, [line(.microphone, 3, 30)]); Issue.record("another source's line accepted") }
    catch RunStoreError.invalidState {}
    do { _ = try await live(4, .system, [line(.system, 1, 5), line(.system, 1, 6)]); Issue.record("duplicate ids accepted") }
    catch RunStoreError.invalidState {}
    #expect(try await store.load(id) == replaced)
    // Stop saves its cutoff while the note is still recording.
    let stopped = try await store.update(id) { $0.header.endMs = 2; $0.header.stopSamples = 1 }
    #expect(try await live(4, .system, []) == nil)
    #expect(try await store.load(id) == stopped)
}

// spec: recording R34: a live line is in the note at once, with nothing read or written, and in its file with the next change of
// the note, as a rename or Stop
@Test func aLiveLineWaitsToBeSavedAndEveryOtherChangeSavesIt() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144, liveSaveSeconds: 3600)
    let id = try await store.create(startMs: 1, title: "test", startLocal: "test").header.id
    let recording = try await store.beginCapture(id, generation: "cap")
    func live(_ count: Int, endingAt end: Int64 = 100) async throws -> StoredNote? {
        let lines = (0..<count).map { NoteLine(id: "live-microphone-\($0)", speaker: "me", startMs: Int64($0), endMs: end, text: "w\($0)") }
        return try await store.replaceLive(id, captureGeneration: "cap", languageRevision: 0, sequence: count, source: .microphone,
                                           lines: lines, speakers: [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)])
    }
    let first = try #require(try await live(1))
    #expect(try await store.load(id) == first && first.body.lines.count == 1)
    #expect(try store.read(id) == recording, "the file has no live line yet")
    let parses = ParseCount()
    let second = try #require(try await NoteCodec.$parses.withValue(parses) { try await live(2) })
    #expect(parses.value.withLock { $0 } == 0 && second.body.lines.count == 2)
    // A line no save would take is refused at once and leaves the note as it was, so Stop can still save it.
    await #expect(throws: NoteFileError.self) { try await live(3, endingAt: 0) }
    #expect(try await store.load(id) == second)
    let renamed = try await store.rename(id, to: "Budget")
    #expect(try renamed.body == second.body && store.read(id) == renamed)
    _ = try await live(4)
    let stopped = try await store.update(id) { $0.header.endMs = 200; $0.header.stopSamples = 1 }
    #expect(try stopped.body.lines.count == 4 && store.read(id) == stopped)
    #expect(try await live(5) == nil)
}

// spec: recording R34: once a line has waited, the next live window saves; one that cannot leaves the note as it was, in memory too
@Test func aLiveSaveThatFailsAddsNothing() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let failing = Mutex(false)
    let store = try NoteStore(dir: dir, headerLimit: 262144, atomicWrite: { data, url in
        if failing.withLock({ $0 }) { throw POSIXError(.ENOSPC) }
        try writeAtomic(data, to: url)
    })
    let id = try await store.create(startMs: 1, title: "test", startLocal: "test").header.id
    _ = try await store.beginCapture(id, generation: "cap")
    func live(_ sequence: Int) async throws -> StoredNote? {
        try await store.replaceLive(id, captureGeneration: "cap", languageRevision: 0, sequence: sequence, source: .microphone,
                                    lines: [NoteLine(id: "live-microphone-0", speaker: "me", startMs: 0, endMs: 1, text: "w\(sequence)")],
                                    speakers: [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)])
    }
    let first = try #require(try await live(1))
    #expect(try store.read(id) == first)
    failing.withLock { $0 = true }
    await #expect(throws: POSIXError.self) { try await live(2) }
    #expect(try await store.load(id) == first)
    failing.withLock { $0 = false }
    #expect(try await live(3)?.body.lines.map(\.text) == ["w3"] && store.read(id).body.lines.map(\.text) == ["w3"])
}

// spec: recording R23 R35
@Test func finalPreservesConcurrentMyNotes() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await savedNote(store, status: .processing), id = note.header.id
    let (token, _) = try await store.beginRun(id, generation: "run", purpose: .stopped, length: recordedSampleCount)
    _ = try await store.update(id) { $0.body.myNotes = "typed during the run"; $0.header.title = "renamed" }
    let built = BuiltTranscript(speakers: [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "p2", name: "Person 2", color: 1, isMe: false)],
                                lines: [NoteLine(id: "l1", speaker: "p2", startMs: 0, endMs: 1, text: "final")])
    let saved = try await store.finishRun(token, transcript: built, detected: .ru)
    #expect(saved.header.status == .ready && saved.header.detectedLanguage == .ru && saved.body.error == nil)
    #expect(saved.body.lines == built.lines && saved.body.speakers == built.speakers)
    #expect(saved.body.myNotes == "typed during the run" && saved.header.title == "renamed")
    #expect(saved.header.sources == note.header.sources && saved.header.recorded == note.header.recorded)
    #expect(try await store.load(id) == saved)
}

// spec: note R2 R3 R10
@Test func schemaTwoReadsOneAndRejectsFuture() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let created = try await store.create(startMs: 1, title: "test", startLocal: "test")
    #expect(created.header.schemaVersion == 2)
    let file = try store.folder(created.header.id).appending(path: "note.json")
    let v1 = Data(#"{"header":{"id":"1","language":"auto","recorded":[],"schemaVersion":1,"sources":[],"startLocal":"test","startMs":1,"status":"recording","title":"test"},"#.utf8)
        + Data("\n\"body\":{\"lines\":[],\"myNotes\":\"\",\"speakers\":[]}}\n".utf8)
    try v1.write(to: file)
    #expect(try await store.list().notes.map(\.header.schemaVersion) == [1])
    #expect(try await store.load("1").header.schemaVersion == 1)
    #expect(try Data(contentsOf: file) == v1, "reading never upgrades")
    let updated = try await store.update("1") { $0.body.myNotes = "x" }
    #expect(updated.header.schemaVersion == 2)
    #expect(try await store.load("1") == updated)
    var old = updated; old.header.schemaVersion = 1
    try await store.save(old)
    #expect(try await store.load("1").header.schemaVersion == 2, "the next write upgrades")
    // A v1 note with a run field is malformed and quarantined; a newer one is reported and kept.
    try Data(String(decoding: v1, as: UTF8.self).replacingOccurrences(of: #""recorded""#, with: #""runSequence":1,"recorded""#).utf8).write(to: file)
    do { _ = try await store.load("1"); Issue.record("v1 with a run field accepted") } catch NoteFileError.invalid {}
    #expect(FileManager.default.fileExists(atPath: file.path + ".bad"))
    let newer = Data(String(decoding: v1, as: UTF8.self).replacingOccurrences(of: #""schemaVersion":1"#, with: #""schemaVersion":5"#).utf8)
    try newer.write(to: file)
    do { _ = try await store.load("1"); Issue.record("newer accepted") } catch NoteFileError.newer {}
    #expect(try await store.list().unreadable == 1)
    #expect(try Data(contentsOf: file) == newer)
}

// spec: recording R13 R22
@Test func recoverUsesEveryRecordedSource() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "test", startLocal: "test")
    note.header.recorded = [.microphone, .system] // the system source opened and stayed silent: received false
    try await store.save(note)
    let folder = try store.folder(note.header.id)
    // A crash before Stop: both WAVs were never ended, so their headers still say no data.
    let mic = folder.appending(path: CaptureSource.microphone.file), system = folder.appending(path: CaptureSource.system.file)
    try writeWav(mic, samples: 100, ended: false); try writeWav(system, samples: 40, ended: false)
    let result = try await store.recover(length: recordedSampleCount, reconcile: reconcileRecordedWav)
    #expect(result.pending.map(\.id) == [note.header.id] && result.failures.isEmpty)
    let saved = try await store.load(note.header.id)
    #expect(saved.header.status == .processing && saved.header.stopSamples == 100 && saved.header.endMs == 8)
    #expect(try readWav(mic) == Array(repeating: 0.25, count: 100), "the longest timeline")
    #expect(try readWav(system) == Array(repeating: 0.25, count: 40) + Array(repeating: 0, count: 60), "the shorter source padded with silence")
    #expect(try await store.audioKept(saved.header))
}

// spec: note R8 R16 recording R25
@Test func draftNotesAreReadyWithoutSourcesAndAttachOrRevertOnRecord() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let draft = try await store.create(startMs: 10, title: "draft", startLocal: "2026-11-06 09:00", status: .ready)
    #expect(draft.header.status == .ready && draft.header.recorded.isEmpty && draft.body.lines.isEmpty)
    #expect(try await store.list().notes.map(\.id) == [draft.header.id])
    #expect(try await store.audioKept(draft.header) == false)
    let attached = try await store.attachCapture(draft.header.id, startMs: 20, startLocal: "2026-11-06 09:01", title: "Meeting", untitled: "draft", generation: "g1", ownTitle: false)
    #expect(attached.header.status == .recording && attached.header.startMs == 20 && attached.header.captureGeneration == "g1" && attached.header.title == "Meeting")
    // The unstarted capture's WAVs go with a revert, so the next Record can create them again; a refused revert keeps them.
    let wavs = try CaptureSource.allCases.map { try store.folder(draft.header.id).appending(path: $0.file) }
    for wav in wavs { try Data(repeating: 0, count: 44).write(to: wav) }
    // A source that delivered sound refuses the revert; one that only enrolled and never started does not.
    try await store.participate(draft.header.id, generation: "g1", source: .microphone)
    var heard = SourceInfo(.microphone); heard.received = true
    _ = try await store.captureStatus(draft.header.id, generation: "g1", sequence: 1, sources: [heard, SourceInfo(.system)])
    await #expect(throws: NoteFileError.self) { try await store.revertUnstarted(draft.header.id, to: draft.header, recordingTitle: "Meeting") }
    #expect(wavs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    var again = try await store.load(draft.header.id); again.header.sources = CaptureSource.allCases.map(SourceInfo.init); try await store.save(again)
    let reverted = try await store.revertUnstarted(draft.header.id, to: draft.header, recordingTitle: "Meeting")
    #expect(!wavs.contains { FileManager.default.fileExists(atPath: $0.path) } && reverted.header.recorded.isEmpty)
    #expect(reverted.header.status == .ready && reverted.header.captureGeneration == nil && reverted.header.endMs == nil)
    #expect(reverted.header.title == "draft" && reverted.header.startMs == 10 && reverted.header.startLocal == "2026-11-06 09:00")
    _ = try await store.attachCapture(draft.header.id, startMs: 30, startLocal: "2026-11-06 09:02", title: "Again", untitled: "draft", generation: "g2", ownTitle: false)
    _ = try await store.revertUnstarted(draft.header.id, to: draft.header, recordingTitle: "Again")
    await #expect(throws: NoteFileError.self) {
        _ = try await store.update(draft.header.id) { $0.header.recorded = [.system] }
        _ = try await store.attachCapture(draft.header.id, startMs: 40, startLocal: "x", title: "y", untitled: "draft", generation: "g3", ownTitle: false)
    }
    // The Mac envelope's draft fixture attaches as it is, keeping its id and My notes.
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    try FileManager.default.createDirectory(at: store.folder("3"), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: root.appending(path: "shared/fixtures/mac-note/draft.json"), to: store.folder("3").appending(path: "note.json"))
    let typed = try await store.attachCapture("3", startMs: 50, startLocal: "2026-11-06 09:03", title: "Meeting", untitled: "Новая заметка", generation: "g4", ownTitle: false)
    #expect(typed.header.id == "3" && typed.header.status == .recording && typed.body.myNotes == "Мои заметки до записи")
}

// spec: note R16 recording R25: a note Record made that no source delivered sound into, enrolled or not, becomes a draft
// with whatever My notes it holds, never removed; a note a source delivered sound into is refused
@Test func anUnstartedNoteBecomesADraftWithItsMyNotes() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    func started(_ ms: Int64) async throws -> String {
        let note = try await store.create(startMs: ms, title: "Meeting", startLocal: "2026-11-08 10:00")
        _ = try await store.beginCapture(note.header.id, generation: "g\(ms)")
        try Data().write(to: store.folder(note.header.id).appending(path: CaptureSource.microphone.file))
        return note.header.id
    }
    let empty = try await started(1), typed = try await started(2)
    _ = try await store.update(typed) { $0.body.myNotes = "Agenda" }
    for id in [empty, typed] {
        let draft = try await store.draftUnstarted(id, title: "New note", recordingTitle: "Meeting")
        #expect(draft.header.status == .ready && draft.header.recorded.isEmpty && draft.header.endMs == nil && draft.header.title == "New note")
        #expect(draft.header.captureGeneration == nil && draft.header.sources == CaptureSource.allCases.map(SourceInfo.init))
        #expect(!FileManager.default.fileExists(atPath: try store.folder(id).appending(path: CaptureSource.microphone.file).path))
    }
    let listed = try await store.list().notes.count
    #expect(try await store.load(typed).body.myNotes == "Agenda" && listed == 2)
    // A source that enrolled and never started delivered nothing: the note is a draft again, without it.
    let enrolled = try await started(4)
    _ = try await store.participate(enrolled, generation: "g4", source: .microphone)
    let silent = try await store.draftUnstarted(enrolled, title: "New note", recordingTitle: "Meeting")
    #expect(silent.header.status == .ready && silent.header.recorded.isEmpty)
    // A note a source delivered sound into is refused, and stays as it was.
    let heard = try await started(5)
    _ = try await store.participate(heard, generation: "g5", source: .microphone)
    var received = SourceInfo(.microphone); received.received = true
    _ = try await store.captureStatus(heard, generation: "g5", sequence: 1, sources: [received, SourceInfo(.system)])
    await #expect(throws: (any Error).self) { try await store.draftUnstarted(heard, title: "New note", recordingTitle: "Meeting") }
    #expect(try await store.load(heard).header.status == .recording)
}

/// What reading a header line gave: the header, or the kind of its rejection.
private enum HeaderOutcome: Equatable { case header(NoteHeader), newer, invalid, tooLarge, decoding, other }
private func outcome(_ read: () throws -> NoteHeader) -> HeaderOutcome {
    do { return .header(try read()) }
    catch NoteFileError.newer { return .newer } catch NoteFileError.invalid { return .invalid }
    catch NoteFileError.tooLarge { return .tooLarge } catch is DecodingError { return .decoding } catch { return .other }
}
private func recordedNote() -> StoredNote {
    var note = StoredNote(header: NoteHeader(id: "1000", title: "Call", startMs: 1000, startLocal: "2026-11-06 10:00"))
    note.header.endMs = 61_000; note.header.stopSamples = 960_000; note.header.status = .ready; note.header.recorded = [.microphone, .system]
    note.header.sources[0].received = true; note.header.sources[0].devices = ["MacBook"]; note.header.sources[1].warnings = [.interrupted]
    note.header.languageRevision = 1; note.header.runGeneration = "0F2B-run"; note.header.runSequence = 2; note.header.detectedLanguage = .ru
    return note
}
/// A saved note's header line, as the listing reads it.
private func headerLine() throws -> String {
    let data = try NoteCodec.encode(recordedNote(), limit: 262144)
    return String(decoding: data[..<data.firstIndex(of: 10)!], as: UTF8.self)
}

// spec: note R1 R3: a listed header's bytes are parsed once
@Test func aListedHeaderIsParsedOnce() throws {
    let line = Data(try headerLine().utf8)
    let count = ParseCount()
    let header = try NoteCodec.$parses.withValue(count) { try NoteCodec.header(line) }
    let parses = count.value.withLock { $0 }
    #expect(header.id == "1000" && parses == 1, "\(parses) parses")
}

// spec: note R1 R2 R3: saving validates typed values without parsing the JSON the encoder just wrote.
@Test func savingDoesNotReparseTheTranscriptAndWritesAReadableEnvelope() throws {
    // Include every optional field so new writes stay within the strict reader's grammar.
    var note = recordedNote()
    note.header.title = "Call\n\"A\" / Б"
    note.header.titleOwn = true
    note.header.captureGeneration = "capture"
    note.header.captureSequence = 1
    note.header.liveSequence = .max
    note.header.status = .failed
    note.body.edited = true
    note.body.error = NoteFailure(code: "decode-failed", detail: "part \"A\"")
    note.body.myNotes = "\u{0}\t\u{8}\r\n👩🏽‍💻"
    note.body.speakers = [NoteSpeaker(id: "a", name: "Аня", color: 0, isMe: false,
                                     voicePrint: StoredVoicePrint(model: "test", q15: [-32767, 0, 32767]))]
    note.body.lines = [NoteLine(id: "l", speaker: "a", startMs: 0, endMs: .max, text: "a\\b \"key\": [1.5] \u{2028}")]
    note.header.schemaVersion = NoteCodec.version(note)
    let count = ParseCount()
    let data = try NoteCodec.$parses.withValue(count) { try NoteCodec.encode(note, limit: 262144) }
    #expect(count.value.withLock { $0 } == 0)
    try JSONGuard.check(data)
    #expect(try NoteCodec.decode(data) == note)
    let line = Data(data.prefix { $0 != 10 })
    #expect(try NoteCodec.header(line) == note.header)
    #expect(try NoteCodec.encode(note, limit: line.count + 1) == data)
    #expect(throws: NoteFileError.tooLarge) { try NoteCodec.encode(note, limit: line.count) }
    note.body.lines[0].speaker = "missing"
    #expect(throws: NoteFileError.invalid) { try NoteCodec.encode(note, limit: 262144) }
}

// spec: note R1 R2 R3: opening a transcript reads one strict envelope, including its body.
@Test func aFullNoteIsParsedOnceAndChecksTheLastLine() throws {
    var note = StoredNote(header: NoteHeader(id: "1000", title: "Call", startMs: 1000, startLocal: "2026-11-06 10:00"))
    note.header.status = .ready
    note.body.speakers = [NoteSpeaker(id: "a", name: "Ana", color: 0, isMe: false,
                                     voicePrint: StoredVoicePrint(model: "test", q15: [-32767, 0, 32767]))]
    note.body.lines = (0..<100).map {
        NoteLine(id: "line\($0)", speaker: "a", startMs: Int64($0), endMs: Int64($0 + 1), text: "Привет \($0)")
    }
    let data = try NoteCodec.encode(note, limit: 262144), count = ParseCount()
    let decoded = try NoteCodec.$parses.withValue(count) { try NoteCodec.decode(data) }
    let parses = count.value.withLock { $0 }
    #expect(decoded == note && parses == 1, "\(parses) parses")
    let text = String(decoding: data, as: UTF8.self)
    for (field, invalid) in [
        (#""id":"line99""#, #""id":"line99","extra":0"#),
        (#""id":"line99""#, #""id":"line99","id":"line98""#),
        (#""startMs":99"#, #""startMs":false"#),
        (#""startMs":99"#, #""startMs":99.0"#),
        (#""myNotes":"""#, #""myNotes":"","edited":null"#),
        (#""model":"test""#, #""model":"test","extra":[] "#),
        (#""speaker":"a""#, #""speaker":"unknown""#),
    ] {
        let changed = text.replacingOccurrences(of: field, with: invalid)
        #expect(changed != text)
        #expect(throws: (any Error).self, "\(invalid)") { try NoteCodec.decode(Data(changed.utf8)) }
    }
}

// spec: note R1 R2 R3: the header reader rejects exactly what the full reader rejects in the same header, the same way
@Test func theHeaderReaderRejectsWhatTheFullReaderRejects() throws {
    let line = try headerLine()
    let body = String(decoding: try JSONEncoder().encode(NoteBody()), as: UTF8.self)
    func swap(_ old: String, _ new: String) -> String { precondition(line.contains(old), old); return line.replacingOccurrences(of: old, with: new) }
    let variants = [line, swap(#""title":"Call""#, #""title":"Call","extra":1"#), swap(#""title":"Call""#, #""title":"Call","endMs":null"#),
        swap(#""title":"Call""#, #""title":"Call","title":"Other""#), swap(#""startMs":1000"#, #""startMs":1000.5"#),
        swap(#""startMs":1000"#, #""startMs":99999999999999999999"#), swap(#""schemaVersion":2"#, #""schemaVersion":3"#),
        swap(#""schemaVersion":2"#, #""schemaVersion":3.0"#), swap(#""schemaVersion":2"#, #""schemaVersion":3,"x":1.5"#),
        swap(#""title":"Call""#, #""title":"C\u0061ll\n\/""#), swap(#""title":"Call""#, "\"title\":\"C\u{1}ll\""),
        swap(#""title":"Call""#, #""title":"C\xll""#), swap(#""title":"Call""#, #""title":"C\ud800ll""#),
        swap(#""startLocal":"2026-11-06 10:00","#, ""), swap(#""title":"Call""#, #""title":5"#), swap(#""startMs":1000"#, #""startMs":true"#),
        swap(#""status":"ready""#, #""status":"weird""#), swap(#""startMs":1000"#, #""startMs":-1"#),
        swap(#""received":true"#, #""received":true,"more":[]"#), swap(#""warnings":["interrupted"]"#, #""warnings":null"#),
        swap(#""recorded":["microphone","system"]"#, #""recorded":["microphone","microphone"]"#),
        swap(#""title":"Call""#, #""title":"Сall""#), swap(#"{"header":"#, #"{"x":1,"header":"#), swap(#"{"header":"#, #"{ "header" :"#),
        String(line.prefix(30)) + ",", "[1,2],", "{},", "\"header\","]
    for text in variants {
        let header = outcome { try NoteCodec.header(Data(text.utf8)) }
        let full = outcome { try NoteCodec.decode(Data((text + "\n\"body\":" + body + "}\n").utf8)).header }
        #expect(header == full, "\(text)")
    }
    var bad = Data(line.utf8); bad[bad.firstIndex(of: UInt8(ascii: "C"))!] = 0xFF
    #expect(outcome { try NoteCodec.header(bad) } == outcome { try NoteCodec.decode(bad + Data(("\n\"body\":" + body + "}\n").utf8)).header })
}

@_silgen_name("objc_autoreleasePoolPush") private func poolPush() -> UnsafeMutableRawPointer
@_silgen_name("objc_autoreleasePoolPop") private func poolPop(_ token: UnsafeMutableRawPointer)

/// How many objects `body` leaves in this thread's autorelease pool: the slots between two pool boundaries on one of
/// the runtime's 16 KB pages, measured again when they fall on two pages.
private func leftAutoreleased(_ body: () throws -> Void) rethrows -> Int {
    for _ in 0..<3 {
        let start = poolPush()
        defer { poolPop(start) }
        try body()
        let end = poolPush()
        poolPop(end)
        if UInt(bitPattern: start) >> 14 == UInt(bitPattern: end) >> 14 { return (Int(bitPattern: end) - Int(bitPattern: start)) / 8 - 1 }
    }
    return .max
}

/// Reading, checking and writing a note leave nothing in the autorelease pool: a run saves its note at every step, and
/// a Swift concurrency thread drains its pool only once it runs out of queued work.
@Test func aNoteReadOrWrittenLeavesNothingAutoreleased() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: root.appending(path: "shared/fixtures/mac-note/valid-v2.json"))
    let note = try NoteCodec.decode(data)
    #expect(try leftAutoreleased { _ = try NoteCodec.decode(data) } == 0)
    #expect(try leftAutoreleased { _ = try NoteCodec.header(data[..<data.firstIndex(of: 10)!]) } == 0)
    #expect(try leftAutoreleased { _ = try NoteCodec.encode(note, limit: 262144) } == 0)
}

/// A store whose Trash is a folder of the test's own, so no test ever fills the user's Trash.
private func trashingStore(_ dir: DataDir, fail: Bool = false) throws -> (NoteStore, URL) {
    let bin = dir.root.appending(path: "trash", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let store = try NoteStore(dir: dir, headerLimit: 262144, trashItem: { url in
        if fail { throw CocoaError(.fileWriteNoPermission) }
        let target = bin.appending(path: url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: target)
        return target
    })
    return (store, bin)
}

// spec: note R17: a note goes whole to the Trash, never while it records or is written; a failed move deletes nothing, and
// a save that lands after the move never brings the folder back
@Test func aNoteMovesWholeToTheTrashAndALateSaveNeverRecreatesIt() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin) = try trashingStore(dir)
    let ready = try await savedNote(store, status: .ready, startMs: 1), id = ready.header.id
    let moved = try #require(try await store.trash(id))
    #expect(moved == bin.appending(path: id) && FileManager.default.fileExists(atPath: moved.appending(path: "note.json").path))
    #expect(FileManager.default.fileExists(atPath: moved.appending(path: CaptureSource.microphone.file).path), "its recording goes too")
    #expect(!FileManager.default.fileExists(atPath: try store.folder(id).path))
    await #expect(throws: (any Error).self) { _ = try await store.update(id) { $0.body.myNotes = "late" } }
    await #expect(throws: (any Error).self) { _ = try await store.rename(id, to: "late") }
    #expect(!FileManager.default.fileExists(atPath: try store.folder(id).path), "a late save never recreates the folder")
    #expect(try await store.list().notes.isEmpty)
    #expect(try await store.sweep(budget: 0).changed.isEmpty)
    #expect(try await store.recover(length: recordedSampleCount, reconcile: reconcileRecordedWav).pending.isEmpty)
    // Refused while it records or is written; a failed note and a draft go.
    for status in [NoteStatus.recording, .processing] {
        let note = try await savedNote(store, status: status, startMs: status == .recording ? 2 : 3)
        await #expect(throws: NoteFileError.self) { _ = try await store.trash(note.header.id) }
        #expect(try await store.load(note.header.id) == note)
    }
    let failed = try await savedNote(store, status: .failed, startMs: 4)
    _ = try await store.trash(failed.header.id)
    let draft = try await store.create(startMs: 5, title: "New note", startLocal: "2026-11-11 09:00", status: .ready)
    _ = try await store.trash(draft.header.id)
    #expect(try await store.list().notes.map(\.id).sorted() == ["2", "3"])
    // A move that fails deletes nothing.
    let (refusing, _) = try trashingStore(dir, fail: true)
    let kept = try await savedNote(refusing, status: .ready, startMs: 6)
    await #expect(throws: CocoaError.self) { _ = try await refusing.trash(kept.header.id) }
    #expect(try await refusing.load(kept.header.id) == kept)
}

/// What a test's Trash was asked for, as `<note id>-<name>`, and the file names it refuses.
private final class AudioBin: Sendable { let asked = Mutex<[String]>([]), refused = Mutex<Set<String>>([]) }
/// A store whose Trash is a folder of the test's own, so no test ever fills the user's Trash: it takes each file as
/// `<note id>-<name>`, and refuses the file names in `refused`.
private func audioTrashingStore(_ dir: DataDir) throws -> (store: NoteStore, bin: URL, seen: AudioBin) {
    let bin = dir.root.appending(path: "trash", directoryHint: .isDirectory), seen = AudioBin()
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let store = try NoteStore(dir: dir, headerLimit: 262144, trashItem: { url in
        let name = url.deletingLastPathComponent().lastPathComponent + "-" + url.lastPathComponent
        seen.asked.withLock { $0.append(name) }
        if seen.refused.withLock({ $0.contains(url.lastPathComponent) }) { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.moveItem(at: url, to: bin.appending(path: name))
        return bin.appending(path: name)
    })
    return (store, bin, seen)
}
private func binned(_ bin: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: bin.path).sorted() }

// spec: recording R31: Delete audio moves each WAV of a ready note that is in its folder to the Trash, and only those: both of a
// whole recording, after which its audio is no longer kept; the one a note still has; none, asking the Trash nothing, for a note
// with none there. The note itself stays as it was.
@Test func deleteAudioMovesEachWavThereOfAReadyNoteToTheTrash() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin, seen) = try audioTrashingStore(dir)
    let whole = try await savedNote(store, status: .ready, startMs: 1)
    #expect(try await store.audioKept(whole.header) && store.audioFilesLeft("1"))
    #expect(try await store.trashAudio("1") == AudioTrashResult(moved: [.microphone, .system], failed: [], left: false, kept: false))
    #expect(try binned(bin) == ["1-mic.wav", "1-system.wav"])
    #expect(try await !store.audioKept(whole.header) && !store.audioFilesLeft("1"))
    #expect(try await store.load("1") == whole, "the note, its transcript and My notes stay")
    let one = try await savedNote(store, status: .ready, startMs: 2)
    try FileManager.default.removeItem(at: store.folder("2").appending(path: CaptureSource.microphone.file)) // as a sweep left it
    #expect(try await store.trashAudio("2") == AudioTrashResult(moved: [.system], failed: [], left: false, kept: false))
    #expect(try binned(bin) == ["1-mic.wav", "1-system.wav", "2-system.wav"])
    let before = seen.asked.withLock { $0 }
    #expect(try await store.trashAudio("2") == AudioTrashResult(moved: [], failed: [], left: false, kept: false))
    let draft = try await store.create(startMs: 3, title: "New note", startLocal: "2026-11-30 09:00", status: .ready)
    #expect(try await store.trashAudio(draft.header.id) == AudioTrashResult(moved: [], failed: [], left: false, kept: false))
    #expect(seen.asked.withLock { $0 } == before, "nothing there asks the Trash nothing")
    #expect(try await store.load("2") == one)
}

// spec: recording R31: a symbolic link at a WAV's name is no WAV of the note: it is never handed to the Trash, never counted as
// left, and the file it points to stays where it is
@Test func deleteAudioLeavesALinkAtAWavsName() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin, seen) = try audioTrashingStore(dir)
    _ = try await savedNote(store, status: .ready, startMs: 1)
    let folder = try store.folder("1"), outside = dir.root.appending(path: "elsewhere.wav")
    try FileManager.default.moveItem(at: folder.appending(path: CaptureSource.system.file), to: outside)
    try FileManager.default.createSymbolicLink(at: folder.appending(path: CaptureSource.system.file), withDestinationURL: outside)
    #expect(try await store.trashAudio("1") == AudioTrashResult(moved: [.microphone], failed: [], left: false, kept: false))
    #expect(try binned(bin) == ["1-mic.wav"] && seen.asked.withLock { $0 } == ["1-mic.wav"])
    #expect(!store.audioFilesLeft("1") && FileManager.default.fileExists(atPath: outside.path))
}

// spec: recording R31: Delete audio is refused while the note records or is written, checked in the turn of its moves, and
// moves nothing
@Test func deleteAudioIsRefusedWhileTheNoteRecordsOrIsWritten() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin, seen) = try audioTrashingStore(dir)
    for (ms, status) in [(Int64(1), NoteStatus.recording), (2, .processing)] {
        let note = try await savedNote(store, status: status, startMs: ms)
        await #expect(throws: RunStoreError.invalidState) { _ = try await store.trashAudio(note.header.id) }
        #expect(try await store.audioKept(note.header))
        #expect(try await store.load(note.header.id) == note)
    }
    #expect(try binned(bin).isEmpty && seen.asked.withLock { $0 }.isEmpty)
}

// spec: recording R31: each WAV is moved on its own: one whose move fails is reported by its source and stays, the other still
// goes, and the result says a WAV is still in the folder; a later Delete audio takes what is left
@Test func deleteAudioMovesEachWavOnItsOwnAndReportsTheOneThatFailed() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let (store, bin, seen) = try audioTrashingStore(dir)
    let note = try await savedNote(store, status: .ready, startMs: 1)
    seen.refused.withLock { $0 = [CaptureSource.microphone.file] }
    #expect(try await store.trashAudio("1") == AudioTrashResult(moved: [.system], failed: [.microphone], left: true, kept: false))
    #expect(try binned(bin) == ["1-system.wav"] && FileManager.default.fileExists(atPath: store.folder("1").appending(path: "mic.wav").path))
    #expect(try await !store.audioKept(note.header) && store.audioFilesLeft("1"))
    seen.refused.withLock { $0 = [] }
    #expect(try await store.trashAudio("1") == AudioTrashResult(moved: [.microphone], failed: [], left: false, kept: false))
    #expect(try binned(bin) == ["1-mic.wav", "1-system.wav"] && !store.audioFilesLeft("1"))
    // Both refused: nothing moves and the audio is still kept.
    _ = try await savedNote(store, status: .ready, startMs: 2)
    seen.refused.withLock { $0 = [CaptureSource.microphone.file, CaptureSource.system.file] }
    #expect(try await store.trashAudio("2") == AudioTrashResult(moved: [], failed: [.microphone, .system], left: true, kept: true))
}

// spec: note R18: a title saved while the recording's and the transcription's saves land: every one survives, in any order
@Test func aTitleAndTheRecordingAndRunSavesNeverUndoEachOther() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    // While it records: a status save and a title save, both kept.
    let recording = try await store.create(startMs: 1, title: "Call 10:00", startLocal: "2026-11-11 10:00")
    _ = try await store.beginCapture(recording.header.id, generation: "g")
    var heard = SourceInfo(.microphone); heard.received = true
    async let status = store.captureStatus(recording.header.id, generation: "g", sequence: 1, sources: [heard, SourceInfo(.system)])
    async let title = store.rename(recording.header.id, to: "Weekly sync")
    _ = try await (status, title)
    let both = try await store.load(recording.header.id)
    #expect(both.header.title == "Weekly sync" && both.header.sources[0].received && both.header.captureSequence == 1)
    // While it is written: the run's final save keeps the title, and the title keeps the transcript.
    let processing = try await savedNote(store, status: .processing, startMs: 2)
    let (token, _) = try await store.beginRun(processing.header.id, generation: "run", purpose: .stopped, length: recordedSampleCount)
    let built = BuiltTranscript(speakers: processing.body.speakers, lines: [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1, text: "final")])
    async let finished = store.finishRun(token, transcript: built, detected: .und)
    async let renamed = store.rename(processing.header.id, to: "Planning")
    _ = try await (finished, renamed)
    let final = try await store.load(processing.header.id)
    #expect(final.header.title == "Planning" && final.header.status == .ready && final.body.lines == built.lines && final.body.myNotes == "mine")
    // A blank title is refused and changes nothing.
    await #expect(throws: NoteFileError.self) { _ = try await store.rename(processing.header.id, to: " \n") }
    #expect(try await store.load(processing.header.id) == final)
}

// spec: note R16 R18: Record's own title saves never undo a title the user typed: a renamed draft keeps its name when Record
// attaches, and a start undone keeps a name typed while it opened
@Test func recordNeverUndoesATitleTheUserTyped() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    // A draft renamed after Record read it: the attach keeps the name; one still untitled takes the recording's title.
    let draft = try await store.create(startMs: 1, title: "New note", startLocal: "2026-11-11 09:00", status: .ready)
    let read = try await store.load(draft.header.id).header
    _ = try await store.rename(draft.header.id, to: "Budget")
    let attached = try await store.attachCapture(draft.header.id, startMs: 2, startLocal: "2026-11-11 09:01", title: "Call 09:01",
                                                 untitled: "New note", generation: "g1", ownTitle: true)
    #expect(attached.header.title == "Budget")
    // Undone, from the draft as Record read it: the name stays, as it is not the one Record gives.
    let reverted = try await store.revertUnstarted(draft.header.id, to: read, recordingTitle: "Call 09:01")
    #expect(reverted.header.title == "Budget" && reverted.header.status == .ready)
    // Untitled, it takes the recording's title, and an undone start gives the draft's own back.
    let other = try await store.create(startMs: 3, title: "New note", startLocal: "2026-11-11 09:02", status: .ready)
    let named = try await store.attachCapture(other.header.id, startMs: 4, startLocal: "2026-11-11 09:03", title: "Call 09:03",
                                              untitled: "New note", generation: "g2", ownTitle: true)
    #expect(named.header.title == "Call 09:03")
    #expect(try await store.revertUnstarted(other.header.id, to: other.header, recordingTitle: "Call 09:03").header.title == "New note")
    // A note Record made: renamed while it opened, it becomes a draft with that name; untouched, "New note".
    for (ms, typed) in [(Int64(10), "Interview" as String?), (11, nil)] {
        let made = try await store.create(startMs: ms, title: "Call 10:00", startLocal: "2026-11-11 10:00")
        _ = try await store.beginCapture(made.header.id, generation: "g\(ms)")
        if let typed { _ = try await store.rename(made.header.id, to: typed) }
        let undone = try await store.draftUnstarted(made.header.id, title: "New note", recordingTitle: "Call 10:00")
        #expect(undone.header.title == (typed ?? "New note") && undone.header.status == .ready)
    }
}

// spec: note R19 R20: a ready note's speaker names and line words change in place, marked as the user's changes; never
// while it records or is written; the next transcript replaces them and the mark
@Test func speakerNamesAndLineWordsChangeOnlyInAReadyNote() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await savedNote(store, status: .ready), id = note.header.id
    #expect(note.body.edited == nil)
    let named = try await store.renameSpeaker(id, speaker: "me", to: "Anna")
    #expect(named.body.speakers[0].name == "Anna" && named.body.speakers[0].id == "me" && named.body.edited == true)
    #expect(named.body.lines == note.body.lines && named.body.myNotes == "mine")
    let fixed = try await store.editLine(id, line: "old", text: "the right words")
    #expect(fixed.body.lines == [NoteLine(id: "old", speaker: "me", startMs: 0, endMs: 1, text: "the right words")])
    #expect(fixed.body.speakers == named.body.speakers && fixed.header == named.header)
    // Written as version 3, the version that holds the mark, and read back as it is.
    let file = try store.folder(id).appending(path: "note.json")
    #expect(named.header.schemaVersion == 3)
    #expect(try NoteCodec.header(Data(contentsOf: file).prefix { $0 != 10 }).schemaVersion == 3)
    #expect(try await store.load(id) == fixed)
    // Refused: an unknown speaker or line, a blank name or text, and a note that is not ready.
    for refused in [{ try await store.renameSpeaker(id, speaker: "p9", to: "x") }, { try await store.editLine(id, line: "l9", text: "x") },
                    { try await store.renameSpeaker(id, speaker: "me", to: "  ") }, { try await store.editLine(id, line: "old", text: "\n") }] {
        await #expect(throws: NoteFileError.self) { _ = try await refused() }
    }
    for status in [NoteStatus.recording, .processing, .failed] {
        let other = try await savedNote(store, status: status, startMs: 10 + Int64(status == .recording ? 0 : status == .processing ? 1 : 2))
        await #expect(throws: NoteFileError.self) { _ = try await store.renameSpeaker(other.header.id, speaker: "me", to: "Anna") }
        await #expect(throws: NoteFileError.self) { _ = try await store.editLine(other.header.id, line: "old", text: "x") }
        #expect(try await store.load(other.header.id) == other)
    }
    // The next transcript replaces the changes and the mark, and the note is version 2 again.
    let (token, _) = try await store.beginRun(id, generation: "again", purpose: .retranscribe(.auto), length: recordedSampleCount)
    let built = BuiltTranscript(speakers: note.body.speakers, lines: [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1, text: "new")])
    let again = try await store.finishRun(token, transcript: built, detected: .und)
    #expect(again.body.edited == nil && again.body.speakers[0].name == "Me" && again.header.schemaVersion == 2)
    #expect(try NoteCodec.header(Data(contentsOf: file).prefix { $0 != 10 }).schemaVersion == 2)
    // Version 1 and 2 notes cannot hold the mark.
    var marked = again; marked.body.edited = true
    for version in [1, 2] {
        marked.header.schemaVersion = version
        if version == 1 { marked.header.languageRevision = nil; marked.header.runGeneration = nil; marked.header.runSequence = nil; marked.header.liveSequence = nil; marked.header.detectedLanguage = nil }
        #expect(throws: NoteFileError.invalid) { try NoteCodec.validate(marked) }
    }
}

// MARK: The mark of a title Delia gave (summary R27) and the automatic summary's guarded save (R24)

private let ownLimits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)
/// A store over a fresh folder, and its cleanup.
private func ownStore() throws -> (NoteStore, () -> Void) {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    return (try NoteStore(dir: dir, headerLimit: 262144), { try? FileManager.default.removeItem(at: dir.root) })
}
/// A ready note Record named, with one line said by Me.
private func ownReady(_ store: NoteStore, title: String = "Call · 11-25 10:01", startMs: Int64 = 1) async throws -> StoredNote {
    var note = try await store.create(startMs: startMs, title: title, startLocal: "2026-11-25 10:01", ownTitle: true)
    note.header.status = .ready; note.header.recorded = [.microphone]; note.header.endMs = startMs + 2000; note.header.stopSamples = 32000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 900, text: "We ship on Friday.")]
    return try await store.save(note)
}
/// The schema version `note.json` of note `id` holds on disk.
private func versionOnDisk(_ store: NoteStore, _ id: String) throws -> Int? {
    let data = try Data(contentsOf: store.folder(id).appending(path: "note.json"))
    return ((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["header"] as? [String: Any])?["schemaVersion"] as? Int
}

// spec: summary R27: the mark is set only where Record names the note itself, in the same write: a note it makes and a draft
// that takes its title; never for a calendar meeting's title, an import or a draft
@Test func theMarkIsSetExactlyWhenRecordNamesTheNote() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let recorded = try await store.create(startMs: 1, title: "Call · 11-25 10:01", startLocal: "2026-11-25 10:01", ownTitle: true)
    #expect(try recorded.header.titleOwn == true && recorded.header.schemaVersion == 4 && versionOnDisk(store, "1") == 4)
    #expect(try await store.load("1").header.titleOwn == true)
    let calendar = try await store.create(startMs: 2, title: "Weekly sync", startLocal: "2026-11-25 10:02")
    #expect(calendar.header.titleOwn == nil && calendar.header.schemaVersion == 2)
    let draft = try await store.create(startMs: 3, title: "New note", startLocal: "2026-11-25 10:03", status: .ready)
    #expect(draft.header.titleOwn == nil)
    let attached = try await store.attachCapture(draft.header.id, startMs: 4, startLocal: "2026-11-25 10:04", title: "Zoom · 11-25 10:04",
                                                 untitled: "New note", generation: "g1", ownTitle: true)
    #expect(attached.header.title == "Zoom · 11-25 10:04" && attached.header.titleOwn == true && attached.header.schemaVersion == 4)
    let other = try await store.create(startMs: 5, title: "New note", startLocal: "2026-11-25 10:05", status: .ready)
    let met = try await store.attachCapture(other.header.id, startMs: 6, startLocal: "2026-11-25 10:06", title: "Weekly sync",
                                            untitled: "New note", generation: "g2", ownTitle: false)
    #expect(met.header.title == "Weekly sync" && met.header.titleOwn == nil)
    let audio = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
    try Data(repeating: 0, count: 46).write(to: audio)
    let imported = try await store.importNote(title: "Call · 11-25 10:01", startMs: 7, startLocal: "2026-11-25 10:07", audio: audio, samples: 1)
    let reread = try await store.load(imported.header.id)
    #expect(imported.header.titleOwn == nil && reread.header.titleOwn == nil)
}

// spec: summary R27: every rename but Delia's own clears the mark: the user's, a calendar meeting's title taken and a start
// undone
@Test func everyRenameButDeliasOwnClearsTheMark() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let user = try await ownReady(store, startMs: 1)
    #expect(try await store.rename(user.header.id, to: "Budget").header.titleOwn == nil)
    let delia = try await ownReady(store, startMs: 2)
    let named = try await store.renameIf(delia.header.id, from: delia.header.title, to: "Release planning", limits: ownLimits, gate: RunGate())
    #expect(named?.header.title == "Release planning" && named?.header.titleOwn == true && named?.header.schemaVersion == 4)
    // A marked draft, as no path makes one, takes a calendar meeting's title and loses the mark in the same write.
    var draft = try await store.create(startMs: 3, title: "New note", startLocal: "2026-11-25 10:03", status: .ready)
    draft.header.titleOwn = true; draft = try await store.save(draft)
    let met = try await store.attachCapture(draft.header.id, startMs: 4, startLocal: "2026-11-25 10:04", title: "Weekly sync",
                                            untitled: "New note", generation: "g1", ownTitle: false)
    #expect(met.header.title == "Weekly sync" && met.header.titleOwn == nil)
    let started = try await store.create(startMs: 5, title: "Call · 11-25 10:05", startLocal: "2026-11-25 10:05", ownTitle: true)
    _ = try await store.beginCapture(started.header.id, generation: "g2")
    let undone = try await store.draftUnstarted(started.header.id, title: "New note", recordingTitle: "Call · 11-25 10:05")
    #expect(undone.header.title == "New note" && undone.header.titleOwn == nil)
    let back = try await store.create(startMs: 7, title: "New note", startLocal: "2026-11-25 10:07", status: .ready)
    let into = try await store.attachCapture(back.header.id, startMs: 8, startLocal: "2026-11-25 10:08", title: "Call · 11-25 10:08",
                                             untitled: "New note", generation: "g3", ownTitle: true)
    #expect(into.header.titleOwn == true)
    let reverted = try await store.revertUnstarted(back.header.id, to: back.header, recordingTitle: "Call · 11-25 10:08")
    #expect(reverted.header.title == "New note" && reverted.header.titleOwn == nil)
}

// spec: summary R27: a draft whose title the user typed keeps it when Record goes into it, and gets no mark
@Test func aDraftWithATypedTitleRecordedIntoIsNotMarkedAndKeepsItsTitle() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let draft = try await store.create(startMs: 1, title: "New note", startLocal: "2026-11-25 10:01", status: .ready)
    _ = try await store.rename(draft.header.id, to: "Budget")
    let attached = try await store.attachCapture(draft.header.id, startMs: 2, startLocal: "2026-11-25 10:02", title: "Call · 11-25 10:02",
                                                 untitled: "New note", generation: "g1", ownTitle: true)
    #expect(attached.header.title == "Budget" && attached.header.titleOwn == nil && attached.header.schemaVersion == 2)
}

// spec: summary R27: a title typed while Record goes into the draft ends typed and unmarked, whichever lands first
@Test func aRenameRacingTheAttachmentLeavesTheTypedTitleUnmarked() async throws {
    for renameFirst in [true, false] {
        let (store, done) = try ownStore(); defer { done() }
        let draft = try await store.create(startMs: 1, title: "New note", startLocal: "2026-11-25 10:01", status: .ready)
        let id = draft.header.id
        let attach = { try await store.attachCapture(id, startMs: 2, startLocal: "2026-11-25 10:02", title: "Call · 11-25 10:02",
                                                     untitled: "New note", generation: "g1", ownTitle: true) }
        if renameFirst { _ = try await store.rename(id, to: "Budget"); _ = try await attach() }
        else { _ = try await attach(); _ = try await store.rename(id, to: "Budget") }
        let note = try await store.load(id)
        #expect(note.header.title == "Budget" && note.header.titleOwn == nil, "rename first: \(renameFirst)")
    }
    // Both asked at once: the store's turns order them, and either order ends the same.
    let (store, done) = try ownStore(); defer { done() }
    let draft = try await store.create(startMs: 1, title: "New note", startLocal: "2026-11-25 10:01", status: .ready)
    async let renamed = store.rename(draft.header.id, to: "Budget")
    async let attached = store.attachCapture(draft.header.id, startMs: 2, startLocal: "2026-11-25 10:02", title: "Call · 11-25 10:02",
                                             untitled: "New note", generation: "g1", ownTitle: true)
    _ = try await (renamed, attached)
    let note = try await store.load(draft.header.id)
    #expect(note.header.title == "Budget" && note.header.titleOwn == nil)
}

/// Note `id` transcribed again over one second of the microphone, to `lines`.
private func transcribedAgain(_ store: NoteStore, _ id: String) async throws -> StoredNote {
    try Data(repeating: 0, count: 46).write(to: store.folder(id).appending(path: "mic.wav"))
    let (token, _) = try await store.beginRun(id, generation: "again-1", purpose: .retranscribe(.auto), length: { _ in 32000 })
    return try await store.finishRun(token, transcript: BuiltTranscript(speakers: [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)],
        lines: [NoteLine(id: "n1", speaker: "me", startMs: 0, endMs: 900, text: "We ship next week.")]), detected: .und)
}

// spec: summary R27: Transcribe Again leaves the header as it is: a mark a rename cleared stays cleared, and one still there
// stays
@Test func aMarkClearedByARenameStaysClearedThroughTranscribeAgain() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let renamed = try await ownReady(store, startMs: 1)
    _ = try await store.rename(renamed.header.id, to: "Call · 11-25 10:01")
    #expect(try await transcribedAgain(store, renamed.header.id).header.titleOwn == nil)
    let kept = try await ownReady(store, startMs: 2)
    let again = try await transcribedAgain(store, kept.header.id)
    #expect(again.header.titleOwn == true && again.header.title == "Call · 11-25 10:01")
}

// spec: summary R27 note R19 R20: a marked note takes a changed line and a speaker's name and stays version 4
@Test func aMarkedNoteTakesAnEditedLineAndStaysVersionFour() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let note = try await ownReady(store)
    let edited = try await store.editLine(note.header.id, line: "l1", text: "We ship on Monday.")
    #expect(edited.body.edited == true && edited.header.titleOwn == true && edited.header.schemaVersion == 4)
    let named = try await store.renameSpeaker(note.header.id, speaker: "me", to: "Anna")
    #expect(try named.header.schemaVersion == 4 && versionOnDisk(store, note.header.id) == 4)
    #expect(try await store.load(note.header.id) == named)
}

// spec: summary R27: once its mark goes, a note is written as version 3 with the user's changes and as version 2 without
@Test func aNoteFallsBackToVersionThreeOrTwoOnceItsMarkIsCleared() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let edited = try await ownReady(store, startMs: 1)
    _ = try await store.editLine(edited.header.id, line: "l1", text: "We ship on Monday.")
    #expect(try await store.rename(edited.header.id, to: "Budget").header.schemaVersion == 3 && (try versionOnDisk(store, edited.header.id)) == 3)
    let plain = try await ownReady(store, startMs: 2)
    let named = try await store.renameIf(plain.header.id, from: plain.header.title, to: "Release planning", limits: ownLimits, gate: RunGate())
    #expect(try named?.header.schemaVersion == 4 && versionOnDisk(store, plain.header.id) == 4, "Delia's own title keeps the mark")
    #expect(try await store.rename(plain.header.id, to: "Budget").header.schemaVersion == 2 && (try versionOnDisk(store, plain.header.id)) == 2)
}

// spec: summary R27: a title the user gives is theirs even when it reads as a default
@Test func aRenameByTheUserClearsTheMarkEvenToAnotherDefault() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let note = try await ownReady(store)
    let renamed = try await store.rename(note.header.id, to: "Звонок · 11-25 10:01")
    #expect(renamed.header.titleOwn == nil)
    #expect(try await store.renameIf(note.header.id, from: "Звонок · 11-25 10:01", to: "Release planning", limits: ownLimits, gate: RunGate()) == nil)
    #expect(try await store.load(note.header.id).header.title == "Звонок · 11-25 10:01")
}

// spec: summary R27: an imported file named like a default has no mark and keeps its name
@Test func anImportedFileNamedLikeADefaultIsNeverRenamed() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let audio = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
    try Data(repeating: 0, count: 46).write(to: audio)
    let imported = try await store.importNote(title: "Call · 11-25 10:01", startMs: 1, startLocal: "2026-11-25 10:01", audio: audio, samples: 1)
    _ = try await store.update(imported.header.id) { $0.header.status = .ready }
    #expect(try await store.renameIf(imported.header.id, from: "Call · 11-25 10:01", to: "Release planning", limits: ownLimits, gate: RunGate()) == nil)
    #expect(try await store.load(imported.header.id).header.title == "Call · 11-25 10:01")
}

// spec: summary R27: a note written before the mark existed is never Delia's to rename
@Test func aNoteFromBeforeTheMarkIsNeverRenamed() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let root = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    try FileManager.default.createDirectory(at: store.folder("2"), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: root.appending(path: "shared/fixtures/mac-note/edited.json"), to: store.folder("2").appending(path: "note.json"))
    let before = try Data(contentsOf: store.folder("2").appending(path: "note.json"))
    #expect(try await store.renameIf("2", from: "Пример", to: "Release planning", limits: ownLimits, gate: RunGate()) == nil)
    #expect(try Data(contentsOf: store.folder("2").appending(path: "note.json")) == before)
}

// spec: summary R27: Delia names the note only while it still has the title read, compared scalar by scalar
@Test func aNameIsGivenOnlyWhileTheTitleIsStillDelias() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let note = try await ownReady(store, title: "Reuni\u{F3}n · 11-25 10:01")
    #expect(try await store.renameIf(note.header.id, from: "Call · 11-25 10:01", to: "Release planning", limits: ownLimits, gate: RunGate()) == nil)
    // The same title to Swift's `==`, another one scalar by scalar.
    #expect("Reunio\u{301}n · 11-25 10:01" == note.header.title)
    #expect(try await store.renameIf(note.header.id, from: "Reunio\u{301}n · 11-25 10:01", to: "Release planning", limits: ownLimits, gate: RunGate()) == nil)
    #expect(try await store.renameIf(note.header.id, from: note.header.title, to: "   ", limits: ownLimits, gate: RunGate()) == nil)
    let named = try await store.renameIf(note.header.id, from: note.header.title, to: "Release planning", limits: ownLimits, gate: RunGate())
    let saved = try await store.load(note.header.id)
    #expect(named?.header.title == "Release planning" && saved == named)
}

// spec: summary R27: a title the user typed after the summary was asked for stays
@Test func aTitleTypedMeanwhileStays() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let note = try await ownReady(store)
    _ = try await store.rename(note.header.id, to: "Budget")
    #expect(try await store.renameIf(note.header.id, from: note.header.title, to: "Release planning", limits: ownLimits, gate: RunGate()) == nil)
    #expect(try await store.load(note.header.id).header.title == "Budget")
}

// spec: summary R27: a note whose meeting file names a calendar meeting keeps its title, marked or not
@Test func aNoteOfACalendarMeetingKeepsItsTitle() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let note = try await ownReady(store)
    _ = try await store.takeEvent(note.header.id, event: EventPeople(id: "event-1", startMs: 1, endMs: 3_600_001, attendees: ["Anna"], agenda: ""),
                                  limits: ownLimits)
    #expect(try await store.renameIf(note.header.id, from: note.header.title, to: "Release planning", limits: ownLimits, gate: RunGate()) == nil)
    #expect(try await store.load(note.header.id).header.title == note.header.title)
}

// spec: summary R27: a meeting file that cannot be read keeps the title, and is left as it is
@Test func anUnreadableMeetingFileKeepsTheTitle() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let note = try await ownReady(store), file = try store.folder(note.header.id).appending(path: "meeting.json")
    for broken in [Data("{\"version\": 1, \"attendees\": [".utf8), Data("{\"version\": 9}".utf8)] {
        try broken.write(to: file)
        #expect(try await store.renameIf(note.header.id, from: note.header.title, to: "Release planning", limits: ownLimits, gate: RunGate()) == nil)
        let kept = try await store.load(note.header.id)
        #expect(try Data(contentsOf: file) == broken && kept.header.titleOwn == true)
    }
}

// spec: summary R27: no meeting file, or one with people and no calendar meeting, is no calendar meeting
@Test func aNoteWithNoMeetingFileCountsAsNoCalendarMeeting() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let alone = try await ownReady(store, startMs: 1)
    #expect(try await store.renameIf(alone.header.id, from: alone.header.title, to: "Release planning", limits: ownLimits, gate: RunGate()) != nil)
    let people = try await ownReady(store, startMs: 2)
    _ = try await store.changePeople(people.header.id, limits: ownLimits) { _ in MeetingFile(attendees: ["Anna"], agenda: "Plan") }
    #expect(try await store.renameIf(people.header.id, from: people.header.title, to: "Release planning", limits: ownLimits, gate: RunGate()) != nil)
}

// spec: summary R27: Delia's name keeps the mark, so a later summary names the call again, and leaves the user's mark of their
// changes as it was
@Test func deliasRenameKeepsTheMarkAndDoesNotSetEdited() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let plain = try await ownReady(store, startMs: 1)
    let named = try await store.renameIf(plain.header.id, from: plain.header.title, to: "Release planning", limits: ownLimits, gate: RunGate())
    #expect(named?.header.titleOwn == true && named?.body.edited == nil && named?.body == plain.body)
    let again = try await store.renameIf(plain.header.id, from: "Release planning", to: "Release and budget", limits: ownLimits, gate: RunGate())
    #expect(again?.header.title == "Release and budget" && again?.header.titleOwn == true)
    let edited = try await ownReady(store, startMs: 2)
    _ = try await store.editLine(edited.header.id, line: "l1", text: "We ship on Monday.")
    let renamed = try await store.renameIf(edited.header.id, from: edited.header.title, to: "Release planning", limits: ownLimits, gate: RunGate())
    #expect(renamed?.header.titleOwn == true && renamed?.body.edited == true && renamed?.header.schemaVersion == 4)
}

// spec: summary R27: Name the call replaces whatever the call is named, a typed title and a calendar meeting's included, and
// the title is Delia's from then on; not a title that changed since it was read, and nothing once Cancel closed the gate
@Test func aTitleTheUserAskedForReplacesAnyTitle() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let id = try await ownReady(store).header.id
    _ = try await store.rename(id, to: "Budget")
    _ = try await store.changePeople(id, limits: ownLimits) { _ in
        MeetingFile(attendees: ["Anna"], agenda: "Plan", event: MeetingEvent(id: "e1", startMs: 1, endMs: 2))
    }
    func ask(_ from: String, _ gate: RunGate = RunGate(), asked: Bool = true) async throws -> StoredNote? {
        try await store.renameIf(id, from: from, to: "Release planning", limits: ownLimits, gate: gate, asked: asked)
    }
    let closed = RunGate(); closed.close()
    #expect(try await ask("Budget", asked: false) == nil)
    #expect(try await ask("Call · 11-25 10:01") == nil)
    #expect(try await ask("Budget", closed) == nil)
    #expect(try await store.load(id).header.title == "Budget")
    let named = try await ask("Budget")
    #expect(named?.header.title == "Release planning" && named?.header.titleOwn == true && named?.body.edited == nil)
}

// spec: note R19: two speakers of a ready note are one person until Undo; both are the user's change, and a note still
// recording, a speaker it does not have and an Undo after the lines changed are refused with nothing written
@Test func mergedSpeakersAreSavedAndUndone() async throws {
    let (store, done) = try ownStore(); defer { done() }
    var note = try await ownReady(store); let id = note.header.id
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "s1", name: "Speaker 1", color: 1, isMe: false),
                          NoteSpeaker(id: "s2", name: "Anna", color: 2, isMe: false)]
    note.body.lines = [("a", "s1"), ("b", "s2"), ("c", "s1")].enumerated().map {
        NoteLine(id: $1.0, speaker: $1.1, startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "Hello.")
    }
    note = try await store.save(note)
    let numbered: @Sendable (NoteSpeaker) -> Bool = { $0.name.hasPrefix("Speaker ") }
    let (merged, undo) = try await store.mergeSpeakers(id, from: "s1", into: "s2", automatic: numbered)
    #expect(merged.body.lines.map(\.speaker) == ["s2", "s2", "s2"] && merged.body.speakers.map(\.id) == ["me", "s2"] && merged.body.edited == true)
    #expect(try await store.load(id) == merged)
    await #expect(throws: NoteFileError.invalid) { try await store.mergeSpeakers(id, from: "s1", into: "s2", automatic: numbered) }
    let back = try await store.unmergeSpeakers(id, undo)
    #expect(back.body.lines == note.body.lines && back.body.speakers == note.body.speakers && back.body.edited == true)
    let (again, stale) = try await store.mergeSpeakers(id, from: "s1", into: "s2", automatic: numbered)
    var replaced = again; replaced.body.speakers = [note.body.speakers[0]]; replaced.body.lines = []
    replaced = try await store.save(replaced)
    await #expect(throws: NoteFileError.invalid) { try await store.unmergeSpeakers(id, stale) }
    #expect(try await store.load(id) == replaced)
    let live = try await store.create(startMs: 9, title: "Call", startLocal: "2026-11-25 10:09")
    await #expect(throws: NoteFileError.invalid) { try await store.mergeSpeakers(live.header.id, from: "s1", into: "s2", automatic: numbered) }
}

// spec: summary R27: a closed gate writes no title
@Test func aClosedGateWritesNoTitle() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let note = try await ownReady(store), gate = RunGate()
    gate.close(); gate.close()
    #expect(!gate.isOpen)
    #expect(try await store.renameIf(note.header.id, from: note.header.title, to: "Release planning", limits: ownLimits, gate: gate) == nil)
    #expect(try await store.load(note.header.id) == note)
}

private let autoAnswer = SummaryAnswer(text: "Ship Friday.", template: "general", preset: "apple", model: "", createdMs: 1763380800000)

// spec: summary R24: an automatic summary is saved only while the note has none, in the same turn as the write; a follow-up
// is no summary
@Test func anAutomaticSummaryIsSavedOnlyWhileThereIsNone() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let note = try await ownReady(store), gate = EditGate(), id = note.header.id
    let follow = SummaryAnswer(text: "- [ ] Send it", template: nil, preset: "apple", model: "", createdMs: 1763380700000)
    _ = try await store.saveAnswer(id, slot: .followUp("actions"), answer: follow, readWith: note, people: [], agenda: nil, limits: ownLimits, edits: 0, gate: gate)
    let saved = try await store.saveAnswer(id, slot: .summary, answer: autoAnswer, readWith: note, people: [], agenda: nil, limits: ownLimits, edits: 0,
                                           gate: gate, onlyIfNone: true, gate: RunGate())
    #expect(saved.summary == autoAnswer && saved.followUps["actions"] == follow)
    let clicked = SummaryAnswer(text: "Clicked.", template: "general", preset: "apple", model: "", createdMs: 1763380900000)
    await #expect(throws: SummaryStoreError.present) {
        try await store.saveAnswer(id, slot: .summary, answer: clicked, readWith: note, people: [], agenda: nil, limits: ownLimits, edits: 0,
                                   gate: gate, onlyIfNone: true, gate: RunGate())
    }
    #expect(try await store.summary(id) == .file(saved))
}

// spec: summary R24: a closed gate saves no summary, and the file stays as it was
@Test func aClosedGateSavesNoSummary() async throws {
    let (store, done) = try ownStore(); defer { done() }
    let note = try await ownReady(store), run = RunGate()
    run.close()
    await #expect(throws: SummaryStoreError.stopped) {
        try await store.saveAnswer(note.header.id, slot: .summary, answer: autoAnswer, readWith: note, people: [], agenda: nil, limits: ownLimits,
                                   edits: 0, gate: EditGate(), onlyIfNone: true, gate: run)
    }
    #expect(!FileManager.default.fileExists(atPath: try store.folder(note.header.id).appending(path: "summary.json").path))
}

// spec: note R1 R6: a later version may change both its first line and the shape of its body.
@Test func aDifferentEnvelopeStillBelongsToTheNewerReader() throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "note.json")
    for body in ["{}", "[[[[[[[1]]]]]]]", "1.5", "true"] {
        let bytes = Data(#"{"header":{"schemaVersion":5},"body":\#(body)}"#.utf8)
        #expect(throws: NoteFileError.newer) { try NoteCodec.decode(bytes) }
        #expect(throws: NoteFileError.newer) { try NoteCodec.header(bytes) }
        for data in [bytes, bytes + Data([10])] {
            try data.write(to: file)
            #expect(throws: NoteFileError.newer) { try readNoteHeader(dir.root, limit: 262144) }
            #expect(try Data(contentsOf: file) == data)
        }
    }
    #expect(throws: NoteFileError.invalid) { try NoteCodec.header(Data("broken".utf8)) }
}
