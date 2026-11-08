import DeliaCore
@testable import DeliaAudio
@testable import DeliaStore
import Foundation
import Synchronization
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

// spec: note R1 R2 R3 R10
@Test func macNoteFixturesAreStrictAndCanonical() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let folder = root.appending(path: "shared/fixtures/mac-note")
    let rejected: [String: NoteFileError] = ["duplicate.json": .invalid, "newer.json": .newer, "v1-run-fields.json": .invalid,
                                             "negative-sequence.json": .invalid, "bad-generation.json": .invalid]
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == (["valid.json", "valid-v2.json", "draft.json"] + rejected.keys).sorted())
    // Schema 1 is replayed as schema 1: reading never upgrades it.
    for (name, version) in [("valid.json", 1), ("valid-v2.json", 2), ("draft.json", 2)] {
        let data = try Data(contentsOf: folder.appending(path: name))
        let note = try NoteCodec.decode(data)
        #expect(note.header.schemaVersion == version)
        #expect(try NoteCodec.header(data[..<data.firstIndex(of: 10)!]) == note.header)
        #expect(try NoteCodec.encode(note, limit: 262144) == data)
    }
    let v2 = try NoteCodec.decode(Data(contentsOf: folder.appending(path: "valid-v2.json"))).header
    #expect(v2.languageRevision == 3 && v2.runGeneration == "0F2B-run" && v2.runSequence == 5 && v2.liveSequence == 4 && v2.detectedLanguage == .ru)
    for (name, error) in rejected {
        let data = try Data(contentsOf: folder.appending(path: name))
        #expect(throws: error, "\(name)") { try NoteCodec.decode(data) }
        let header = data[..<data.firstIndex(of: 10)!]
        // duplicate.json repeats a body key, so only the full reader can see it.
        if name == "duplicate.json" { _ = try NoteCodec.header(header) }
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
    let bytes = Data(#"{"header":{"schemaVersion":3,"newField":0.5},"body":[1.25,null]}"#.utf8)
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
    let newer = Data(String(decoding: v1, as: UTF8.self).replacingOccurrences(of: #""schemaVersion":1"#, with: #""schemaVersion":3"#).utf8)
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
    let attached = try await store.attachCapture(draft.header.id, startMs: 20, startLocal: "2026-11-06 09:01", title: "Meeting", generation: "g1")
    #expect(attached.header.status == .recording && attached.header.startMs == 20 && attached.header.captureGeneration == "g1" && attached.header.title == "Meeting")
    // The unstarted capture's WAVs go with a revert, so the next Record can create them again; a refused revert keeps them.
    let wavs = try CaptureSource.allCases.map { try store.folder(draft.header.id).appending(path: $0.file) }
    for wav in wavs { try Data(repeating: 0, count: 44).write(to: wav) }
    // A source that delivered sound refuses the revert; one that only enrolled and never started does not.
    try await store.participate(draft.header.id, generation: "g1", source: .microphone)
    var heard = SourceInfo(.microphone); heard.received = true
    _ = try await store.captureStatus(draft.header.id, generation: "g1", sequence: 1, sources: [heard, SourceInfo(.system)])
    await #expect(throws: NoteFileError.self) { try await store.revertUnstarted(draft.header.id, to: draft.header) }
    #expect(wavs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    var again = try await store.load(draft.header.id); again.header.sources = CaptureSource.allCases.map(SourceInfo.init); try await store.save(again)
    let reverted = try await store.revertUnstarted(draft.header.id, to: draft.header)
    #expect(!wavs.contains { FileManager.default.fileExists(atPath: $0.path) } && reverted.header.recorded.isEmpty)
    #expect(reverted.header.status == .ready && reverted.header.captureGeneration == nil && reverted.header.endMs == nil)
    #expect(reverted.header.title == "draft" && reverted.header.startMs == 10 && reverted.header.startLocal == "2026-11-06 09:00")
    _ = try await store.attachCapture(draft.header.id, startMs: 30, startLocal: "2026-11-06 09:02", title: "Again", generation: "g2")
    _ = try await store.revertUnstarted(draft.header.id, to: draft.header)
    await #expect(throws: NoteFileError.self) {
        _ = try await store.update(draft.header.id) { $0.header.recorded = [.system] }
        _ = try await store.attachCapture(draft.header.id, startMs: 40, startLocal: "x", title: "y", generation: "g3")
    }
    // The Mac envelope's draft fixture attaches as it is, keeping its id and My notes.
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    try FileManager.default.createDirectory(at: store.folder("3"), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: root.appending(path: "shared/fixtures/mac-note/draft.json"), to: store.folder("3").appending(path: "note.json"))
    let typed = try await store.attachCapture("3", startMs: 50, startLocal: "2026-11-06 09:03", title: "Meeting", generation: "g4")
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
        let draft = try await store.draftUnstarted(id, title: "New note")
        #expect(draft.header.status == .ready && draft.header.recorded.isEmpty && draft.header.endMs == nil && draft.header.title == "New note")
        #expect(draft.header.captureGeneration == nil && draft.header.sources == CaptureSource.allCases.map(SourceInfo.init))
        #expect(!FileManager.default.fileExists(atPath: try store.folder(id).appending(path: CaptureSource.microphone.file).path))
    }
    let listed = try await store.list().notes.count
    #expect(try await store.load(typed).body.myNotes == "Agenda" && listed == 2)
    // A source that enrolled and never started delivered nothing: the note is a draft again, without it.
    let enrolled = try await started(4)
    _ = try await store.participate(enrolled, generation: "g4", source: .microphone)
    let silent = try await store.draftUnstarted(enrolled, title: "New note")
    #expect(silent.header.status == .ready && silent.header.recorded.isEmpty)
    // A note a source delivered sound into is refused, and stays as it was.
    let heard = try await started(5)
    _ = try await store.participate(heard, generation: "g5", source: .microphone)
    var received = SourceInfo(.microphone); received.received = true
    _ = try await store.captureStatus(heard, generation: "g5", sequence: 1, sources: [received, SourceInfo(.system)])
    await #expect(throws: (any Error).self) { try await store.draftUnstarted(heard, title: "New note") }
    #expect(try await store.load(heard).header.status == .recording)
}

/// What reading a header line gave: the header, or the kind of its rejection.
private enum HeaderOutcome: Equatable { case header(NoteHeader), newer, invalid, tooLarge, decoding, other }
private func outcome(_ read: () throws -> NoteHeader) -> HeaderOutcome {
    do { return .header(try read()) }
    catch NoteFileError.newer { return .newer } catch NoteFileError.invalid { return .invalid }
    catch NoteFileError.tooLarge { return .tooLarge } catch is DecodingError { return .decoding } catch { return .other }
}
/// A saved note's header line, as the listing reads it: every kind of field set.
private func headerLine() throws -> String {
    var note = StoredNote(header: NoteHeader(id: "1000", title: "Call", startMs: 1000, startLocal: "2026-11-06 10:00"))
    note.header.endMs = 61_000; note.header.stopSamples = 960_000; note.header.status = .ready; note.header.recorded = [.microphone, .system]
    note.header.sources[0].received = true; note.header.sources[0].devices = ["MacBook"]; note.header.sources[1].warnings = [.interrupted]
    note.header.languageRevision = 1; note.header.runGeneration = "0F2B-run"; note.header.runSequence = 2; note.header.detectedLanguage = .ru
    let data = try NoteCodec.encode(note, limit: 262144)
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
