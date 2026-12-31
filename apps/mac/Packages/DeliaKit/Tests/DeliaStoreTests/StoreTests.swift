// The data folder, atomic writes, the clock, the saved setup state and the free space (docs/architecture/storage.md).

import DeliaCore
@testable import DeliaAudio
import Foundation
import Synchronization
import Testing
@testable import DeliaStore

/// A fresh folder under the system temp folder; the test removes it.
private func tempDir(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "delia-store-\(getpid())-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func names(_ folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
}

@Test func dataDirUnderAFileIsAnError() throws {
    let tmp = try tempDir("data-dir-file")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let file = tmp.appending(path: "a-file")
    try Data("x".utf8).write(to: file)
    #expect(throws: (any Error).self) { try DataDir.at(file.appending(path: "data")) }
}

@Test func systemDirIsTheIdentifierUnderItsBaseWithStaleTempsRemoved() throws {
    let tmp = try tempDir("data-dir-system")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let root = tmp.appending(path: "x.example.app")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: root.appending(path: "setup-state.json.4242.7.tmp"))
    let dir = try DataDir.system(identifier: "x.example.app", under: tmp)
    #expect(dir.root.standardizedFileURL == root.standardizedFileURL)
    #expect(try names(dir.root) == [])
}

@Test func atomicWriteReplacesWholeFile() throws {
    let tmp = try tempDir("atomic")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let file = tmp.appending(path: "note.json")
    try writeAtomic(Data("a long first version".utf8), to: file)
    try writeAtomic(Data("short".utf8), to: file)
    #expect(try Data(contentsOf: file) == Data("short".utf8))
    #expect(try names(tmp) == ["note.json"], "no temp file is left behind")
}

// spec: note R3
// spec: setup R7
@Test func atomicWriteRefusesAPrecreatedTempSymlink() throws {
    let tmp = try tempDir("atomic-symlink")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let file = tmp.appending(path: "note.json"), target = tmp.appending(path: "unrelated")
    let predicted = tmp.appending(path: "note.json.\(getpid()).0.\(UUID().uuidString).tmp")
    let original = Data("original note".utf8), untouched = Data("unrelated contents".utf8)
    try original.write(to: file); try untouched.write(to: target)
    try FileManager.default.createSymbolicLink(at: predicted, withDestinationURL: target)
    // Supply the exact candidate to test exclusive creation independently of name randomness.
    #expect(throws: POSIXError.self) { try writeAtomic(Data("replacement".utf8), to: file, temp: predicted) }
    #expect(try Data(contentsOf: target) == untouched)
    #expect(try Data(contentsOf: file) == original)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: predicted.path) == target.path)
}

// spec: note R3
@Test func atomicWriteCreatesAPrivateFileAndCleansUpAfterRenameFailure() throws {
    let tmp = try tempDir("atomic-permissions")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let file = tmp.appending(path: "note.json")
    try writeAtomic(Data("note".utf8), to: file)
    #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    let directory = tmp.appending(path: "directory")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    #expect(throws: POSIXError.self) { try writeAtomic(Data("replacement".utf8), to: directory) }
    #expect(try names(tmp) == ["directory", "note.json"])
}

// spec: note R3
// spec: setup R7
@Test func staleRandomTempFilesAreRemovedWithoutFollowingLinks() throws {
    let tmp = try tempDir("atomic-random-stale")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let regular = "note.json.4242.7.\(UUID().uuidString).tmp"
    let link = "setup-state.json.4242.8.\(UUID().uuidString).tmp"
    let unrelated = "note.json.4242.7.not-a-uuid.tmp"
    let target = tmp.appending(path: "unrelated")
    try Data("stale".utf8).write(to: tmp.appending(path: regular))
    try Data("keep".utf8).write(to: tmp.appending(path: unrelated))
    try Data("untouched".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: tmp.appending(path: link), withDestinationURL: target)
    removeStaleTemps(in: tmp)
    #expect(try names(tmp) == [unrelated, link, "unrelated"].sorted())
    #expect(try Data(contentsOf: target) == Data("untouched".utf8))
}

@Test func atomicWriteIntoAMissingFolderIsAnErrorAndLeavesNothing() throws {
    let tmp = try tempDir("atomic-missing")
    defer { try? FileManager.default.removeItem(at: tmp) }
    #expect(throws: (any Error).self) { try writeAtomic(Data("x".utf8), to: tmp.appending(path: "no-such/f")) }
    #expect(try names(tmp) == [])
}

@Test func staleTempFilesOfAKilledWriteAreRemoved() throws {
    let tmp = try tempDir("atomic-stale")
    defer { try? FileManager.default.removeItem(at: tmp) }
    for name in ["note.json.4242.7.tmp", "settings.json.1.0.tmp", "note.json", "model.onnx.part", "x.tmp", ".1.2.tmp"] {
        try Data("x".utf8).write(to: tmp.appending(path: name))
    }
    removeStaleTemps(in: tmp)
    #expect(try names(tmp) == [".1.2.tmp", "model.onnx.part", "note.json", "x.tmp"])
}

@Test func nowMsCountsMilliseconds() {
    // 2023-11-14 in milliseconds; seconds would be a thousand times smaller.
    #expect(nowMs() > 1_700_000_000_000)
}

@Test func savesOnlyDoneAndSkippedAndReloadsThem() throws {
    let tmp = try tempDir("state-roundtrip")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let dir = try DataDir.at(tmp.appending(path: "data"))
    try saveSetupState(dir, [
        ("a", .done), ("b", .skipped), ("c", .pending), ("d", .running), ("e", .waitingForUser), ("f", .failed("boom")),
    ])
    #expect(try loadSetupState(dir) == ["a": .done, "b": .skipped])
    let text = try String(contentsOf: dir.root.appending(path: "setup-state.json"), encoding: .utf8)
    #expect(!text.contains("\r"), "LF only")
    #expect(text.hasSuffix("}\n"))
    #expect(try names(dir.root) == ["setup-state.json"])
}

@Test func missingFileIsAnEmptyMap() throws {
    let tmp = try tempDir("state-missing")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let dir = try DataDir.at(tmp)
    #expect(try loadSetupState(dir).isEmpty)
    #expect(try names(dir.root) == [])
}

// spec: setup R7
@Test func corruptStateIsMovedAsideAndSetupStartsFresh() throws {
    let tmp = try tempDir("state-corrupt")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let dir = try DataDir.at(tmp)
    try Data("an earlier bad file".utf8).write(to: dir.root.appending(path: "setup-state.json.bad"))
    try Data("{".utf8).write(to: dir.root.appending(path: "setup-state.json"))
    #expect(try loadSetupState(dir).isEmpty)
    #expect(try names(dir.root) == ["setup-state.json.bad"])
    #expect(try Data(contentsOf: dir.root.appending(path: "setup-state.json.bad")) == Data("{".utf8), "replaces the earlier .bad")
}

// spec: setup R7
@Test(arguments: [
    #"{"version": 2, "steps": {"a": "done"}}"#,
    #"{"steps": {"a": "done"}}"#,
    #"{"version": 1}"#,
    #"{"version": 1, "steps": {"a": "pending"}}"#,
    #"{"version": 1, "steps": {"a": 1}}"#,
    "[]",
])
func validJSONOfTheWrongShapeIsMovedAside(text: String) throws {
    let tmp = try tempDir("state-shape")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let dir = try DataDir.at(tmp)
    try Data(text.utf8).write(to: dir.root.appending(path: "setup-state.json"))
    #expect(try loadSetupState(dir).isEmpty)
    #expect(try names(dir.root) == ["setup-state.json.bad"])
}

// spec: setup R7
@Test func unreadableStateIsMovedAside() throws {
    let tmp = try tempDir("state-binary")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let dir = try DataDir.at(tmp)
    try Data([0xff, 0xfe, 0x00]).write(to: dir.root.appending(path: "setup-state.json"))
    #expect(try loadSetupState(dir).isEmpty)
    #expect(try names(dir.root) == ["setup-state.json.bad"])
}

// spec: setup R7
@Test func aStateThatCannotBeReadIsAnErrorAndLeftAsItIs() throws {
    let tmp = try tempDir("state-no-access")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let dir = try DataDir.at(tmp)
    try saveSetupState(dir, [("a", .skipped)])
    let file = dir.root.appending(path: "setup-state.json")
    let before = try Data(contentsOf: file)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path(percentEncoded: false))
    #expect(throws: (any Error).self, "unreadable is not the same as no state") { try loadSetupState(dir) }
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path(percentEncoded: false))
    #expect(try Data(contentsOf: file) == before)
    #expect(try names(dir.root) == ["setup-state.json"])
}

// spec: setup R12
@Test func freeBytesOfDataFolderIsPositive() throws {
    let tmp = try tempDir("disk")
    defer { try? FileManager.default.removeItem(at: tmp) }
    #expect(try freeBytes(DataDir.at(tmp.appending(path: "data")).root) > 0)
}

// spec: setup R12
@Test func freeBytesOfAMissingPathIsAnError() throws {
    let tmp = try tempDir("disk-missing")
    defer { try? FileManager.default.removeItem(at: tmp) }
    #expect(throws: (any Error).self) { try freeBytes(tmp.appending(path: "no-such")) }
}

/// A note recorded from both sources, with capture's WAVs of the given sizes (44 + 2 × samples bytes) for the listed ones.
private func readyAudio(_ store: NoteStore, startMs: Int64, status: NoteStatus = .ready,
                        bytes: [CaptureSource: Int]) async throws -> String {
    var note = try await store.create(startMs: startMs, title: "test", startLocal: "test")
    note.header.status = status; note.header.recorded = [.microphone, .system]
    note.header.stopSamples = 1; note.header.endMs = startMs + 1
    if status == .failed { note.body.error = NoteFailure(code: "decode-failed") }
    try await store.save(note)
    for (source, count) in bytes {
        let url = try store.folder(note.header.id).appending(path: source.file)
        try writeWav(url, samples: (count - 44) / 2)
        #expect(try Data(contentsOf: url).count == count)
    }
    return note.header.id
}

// spec: recording R5 R31
@Test func saveFailureDoesNotSweep() async throws {
    let tmp = try tempDir("save-failure-sweep")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let failures = WriteFailures()
    let store = try NoteStore(dir: DataDir.at(tmp), headerLimit: 262144, atomicWrite: failures.write)
    let older = try await readyAudio(store, startMs: 1, bytes: [.microphone: 100, .system: 100])
    let id = try await readyAudio(store, startMs: 2, status: .processing, bytes: [.microphone: 46, .system: 46]) // one sample each
    let (token, running) = try await store.beginRun(id, generation: "run", purpose: .stopped, length: recordedSampleCount)
    let built = BuiltTranscript(speakers: [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)], lines: [])
    failures.remaining.withLock { $0 = 1 }
    await #expect(throws: POSIXError.self) { try await store.finishRun(token, transcript: built, detected: .und) }
    #expect(try await store.load(id) == running, "a failed final save leaves the run processing")
    for note in [older, id] { #expect(try names(store.folder(note)).contains("mic.wav"), "nothing is swept after a failed save") }
    let saved = try await store.finishRun(token, transcript: built, detected: .und)
    #expect(saved.header.status == .ready)
    #expect(try names(store.folder(older)) == ["mic.wav", "note.json", "system.wav"], "the save alone sweeps nothing")
    let swept = try await store.sweepAvailability(budget: 0)
    #expect(swept.availability == [AudioAvailability(id: older, audioKept: false), AudioAvailability(id: id, audioKept: false)])
    #expect(swept.failures.isEmpty)
}

// spec: recording R31
@Test func partialLeftoversStillCountTowardBudget() async throws {
    let tmp = try tempDir("partial-leftovers")
    defer { try? FileManager.default.removeItem(at: tmp) }
    final class Blocked: Sendable { let url = Mutex<URL?>(nil) }
    let blocked = Blocked()
    let store = try NoteStore(dir: DataDir.at(tmp), headerLimit: 262144, removeRetainedFile: { url in
        if url == blocked.url.withLock({ $0 }) { throw POSIXError(.EPERM) }
        try FileManager.default.removeItem(at: url)
    })
    // Counted alone, the oldest complete note is within budget; the newer partial leftover takes the total over it.
    let complete = try await readyAudio(store, startMs: 1, bytes: [.microphone: 100, .system: 100])
    let partial = try await readyAudio(store, startMs: 2, bytes: [.microphone: 1000])
    let failed = try await readyAudio(store, startMs: 0, status: .failed, bytes: [.microphone: 100_000, .system: 100_000])
    let processing = try await readyAudio(store, startMs: 3, status: .processing, bytes: [.microphone: 100_000, .system: 100_000])
    #expect(try await !store.audioKept(store.load(partial).header))
    let untouched = try await store.sweepAvailability(budget: 1200)
    #expect(untouched.availability.isEmpty && untouched.failures.isEmpty, "only ready audio counts: 1200 bytes")
    blocked.url.withLock { $0 = try? store.folder(complete).appending(path: CaptureSource.system.file) }
    let swept = try await store.sweepAvailability(budget: 500)
    #expect(swept.availability == [AudioAvailability(id: complete, audioKept: false), AudioAvailability(id: partial, audioKept: false)])
    #expect(swept.failures.map(\.id) == [complete] && swept.failures.map(\.code) == ["delete-failed"])
    #expect(swept.failures.map(\.source) == [.system])
    #expect(try names(store.folder(complete)) == ["note.json", "system.wav"])
    #expect(try names(store.folder(partial)) == ["note.json"])
    for id in [failed, processing] { #expect(try names(store.folder(id)) == ["mic.wav", "note.json", "system.wav"]) }
}

// spec: recording R31 R43. Only regular WAV files count against the budget and can be
// removed, even if another kind of entry has a source's name.
@Test func theSweepLeavesDirectoriesAndLinksAtAudioNames() async throws {
    let tmp = try tempDir("sweep-plain-files")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let store = try NoteStore(dir: DataDir.at(tmp), headerLimit: 262144)
    let id = try await readyAudio(store, startMs: 1, bytes: [:])
    let folder = try store.folder(id)
    let directory = folder.appending(path: "mic.wav", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let marker = directory.appending(path: "kept")
    try Data([1]).write(to: marker)
    let link = folder.appending(path: "system.wav")
    let other = try await readyAudio(store, startMs: 2, bytes: [.system: 100])
    let source = try store.folder(other).appending(path: "system.wav")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
    #expect(try await store.sweep(budget: 100).changed.isEmpty)
    #expect(try await store.sweep(budget: 0).changed == [other])
    #expect(try Data(contentsOf: marker) == Data([1]))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == source.path)
    #expect(!store.audioFilesLeft(id))
}

// spec: recording R31 R43 R47. The second note starts being copied after the sweep has
// selected its first note. The first note still has one source when the delete fails.
@Test func aNewHoldAndAPartialFailureStillCountAgainstTheSameBudget() async throws {
    let tmp = try tempDir("sweep-hold")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let owner = Mutex<NoteStore?>(nil)
    let store = try NoteStore(dir: DataDir.at(tmp), headerLimit: 262144, removeRetainedFile: { url in
        if url.deletingLastPathComponent().lastPathComponent == "1" && url.lastPathComponent == "mic.wav" {
            owner.withLock { $0?.holdAudio("2") }
            throw POSIXError(.EPERM)
        }
        try FileManager.default.removeItem(at: url)
    })
    owner.withLock { $0 = store }
    defer { owner.withLock { $0 = nil } }
    for id in 1...4 {
        _ = try await readyAudio(store, startMs: Int64(id), bytes: [.microphone: 100, .system: 100])
    }
    let sweep = try await store.sweep(budget: 600, before: 2)
    #expect(sweep.changed == ["1", "3"])
    #expect(sweep.failures.map(\.id) == ["1"])
    #expect(try names(store.folder("1")) == ["mic.wav", "note.json"])
    #expect(try names(store.folder("3")) == ["note.json"])
    for id in ["2", "4"] { #expect(try names(store.folder(id)) == ["mic.wav", "note.json", "system.wav"]) }
}

// spec: recording R31
@Test func aReloadFailureKeepsTheRestOfTheSweep() async throws {
    let tmp = try tempDir("sweep-reload")
    defer { try? FileManager.default.removeItem(at: tmp) }
    final class Hooks: Sendable { let blocked = Mutex<URL?>(nil), poisoned = Mutex<URL?>(nil) }
    let hooks = Hooks()
    let store = try NoteStore(dir: DataDir.at(tmp), headerLimit: 262144, removeRetainedFile: { url in
        if url == hooks.blocked.withLock({ $0 }) { throw POSIXError(.EPERM) }
        try FileManager.default.removeItem(at: url)
        // Deleting this WAV also makes its note.json unreadable, so the reload after the sweep throws.
        if url == hooks.poisoned.withLock({ $0 }) {
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.deletingLastPathComponent().appending(path: "note.json").path)
        }
    })
    var ids: [String] = []
    for startMs in Int64(1)...3 { ids.append(try await readyAudio(store, startMs: startMs, bytes: [.microphone: 100, .system: 100])) }
    let unreadable = try store.folder(ids[1]).appending(path: "note.json")
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
    hooks.poisoned.withLock { $0 = try? store.folder(ids[1]).appending(path: CaptureSource.microphone.file) }
    hooks.blocked.withLock { $0 = try? store.folder(ids[2]).appending(path: CaptureSource.system.file) }
    let swept = try await store.sweepAvailability(budget: 0)
    #expect(swept.availability == [AudioAvailability(id: ids[0], audioKept: false), AudioAvailability(id: ids[2], audioKept: false)])
    #expect(swept.failures.map(\.id) == [ids[2], ids[1]])
    #expect(swept.failures.map(\.code) == ["delete-failed", "note-unreadable"])
    #expect(swept.failures.map(\.source) == [.system, nil])
    #expect(try names(store.folder(ids[1])) == ["note.json"], "the sweep itself finished")
}
