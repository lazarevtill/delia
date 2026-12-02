// Why a note's recording stopped by itself, `stop.json` beside its note file (docs/specs/note.md R25): read without
// changing anything, written whole and never over a newer file, and gone when its note is a draft again or takes a new
// capture, replaying `shared/fixtures/auto-stop/file/` and the quiet stop's `shared/fixtures/quiet/file/quiet.json`.
import DeliaCore
import DeliaStore
import Foundation
import Synchronization
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private func fixtures(_ sub: String) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: shared.appending(path: "fixtures/auto-stop/file").appending(path: sub), includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
}
private let newer = shared.appending(path: "fixtures/auto-stop/file/newer.json")
private let quietFile = shared.appending(path: "fixtures/quiet/file/quiet.json")

/// A store over a fresh folder with one recorded note, its stop file's URL, and the clean-up; `write` and `remove` are the
/// store's seams.
private func recorded(write: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) },
                      remove: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) })
    async throws -> (NoteStore, String, URL, () -> Void) {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    let store = try NoteStore(dir: dir, headerLimit: 262144, atomicWrite: write, removeRetainedFile: remove)
    var note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-27 09:00")
    note.header.recorded = [.microphone]; note.header.endMs = 90000; note.header.status = .processing
    try await store.save(note)
    let id = note.header.id
    return (store, id, try store.folder(id).appending(path: "stop.json"), { try? FileManager.default.removeItem(at: dir.root) })
}
private func listing(_ file: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path(percentEncoded: false)).sorted()
}

// spec: note R25: the valid file reads as a stop at its call's end, and the one file the store writes is it, byte for byte
@Test func everyValidFileReadsAndIsWrittenByteForByte() async throws {
    let (store, id, file, done) = try await recorded(); defer { done() }
    #expect(store.readStop(id) == .none)
    let valid = try fixtures("valid")
    #expect(!valid.isEmpty)
    for url in valid {
        let bytes = try Data(contentsOf: url)
        try bytes.write(to: file)
        #expect(store.readStop(id) == .callEnded, "\(url.lastPathComponent)")
        try FileManager.default.removeItem(at: file)
        try await store.saveStop(id)
        #expect(try Data(contentsOf: file) == bytes, "\(url.lastPathComponent)")
        #expect(store.readStop(id) == .callEnded)
    }
}

// spec: note R25 recording R34: the quiet stop's file reads as one, and the one the store writes for it is it, byte for byte
@Test func theQuietFileReadsAndIsWrittenByteForByte() async throws {
    let (store, id, file, done) = try await recorded(); defer { done() }
    let bytes = try Data(contentsOf: quietFile)
    try bytes.write(to: file)
    #expect(store.readStop(id) == .quiet)
    try FileManager.default.removeItem(at: file)
    try await store.saveStop(id, quiet: true)
    #expect(try Data(contentsOf: file) == bytes && store.readStop(id) == .quiet)
}

// spec: note R25: each file this version cannot read gives no line and is left as it is, every byte and the folder's listing
@Test func aFileThisVersionCannotReadGivesNoLineAndStaysAsItIs() async throws {
    let (store, id, file, done) = try await recorded(); defer { done() }
    let invalid = try fixtures("invalid")
    #expect(invalid.count >= 7)
    for url in invalid {
        let bytes = try Data(contentsOf: url)
        try bytes.write(to: file)
        let before = try listing(file)
        #expect(store.readStop(id) == .unreadable, "\(url.lastPathComponent)")
        #expect(try Data(contentsOf: file) == bytes && listing(file) == before, "\(url.lastPathComponent)")
    }
}

// spec: note R25: a file a newer version wrote is newer, gives no line, and is never written over
@Test func newerJsonIsNewerAndNeverReplaced() async throws {
    let (store, id, file, done) = try await recorded(); defer { done() }
    let bytes = try Data(contentsOf: newer)
    try bytes.write(to: file)
    #expect(store.readStop(id) == .newer)
    await #expect(throws: StopFileError.self) { try await store.saveStop(id) }
    #expect(try Data(contentsOf: file) == bytes)
}

// spec: note R25: a newer file holding what this version's strict reader refuses, a fraction, is still newer and kept
@Test func aNewerFileWithAFractionIsNewerAndKeptByteForByte() async throws {
    let (store, id, file, done) = try await recorded(); defer { done() }
    let bytes = Data(#"{"version": 2, "reason": "call-ended", "confidence": 0.5}"#.utf8)
    try bytes.write(to: file)
    #expect(store.readStop(id) == .newer)
    await #expect(throws: StopFileError.self) { try await store.saveStop(id) }
    #expect(try Data(contentsOf: file) == bytes)
}

// spec: note R25: the file is written whole through the store's atomic write, so a write that fails leaves none
@Test func aWriteTheSeamFailsLeavesNoFile() async throws {
    let wrote = Mutex<[String]>([])
    let (store, id, file, done) = try await recorded(write: { data, url in
        wrote.withLock { $0.append(url.lastPathComponent) }
        if url.lastPathComponent == "stop.json" { throw CocoaError(.fileWriteNoPermission) }
        try writeAtomic(data, to: url)
    }); defer { done() }
    await #expect(throws: (any Error).self) { try await store.saveStop(id) }
    #expect(wrote.withLock { $0.last } == "stop.json", "the store's own seam wrote it")
    #expect(!FileManager.default.fileExists(atPath: file.path) && store.readStop(id) == .none)
}

// spec: note R25: a note made a draft again, by either rollback, or given a new capture loses its version 1 stop file, of either
// reason, in the same turn as its save, so a later recording into it shows no stale line; a newer file, or one this version
// cannot read, stays as it is
@Test func aDraftAgainOrANewCaptureLosesItsStopFileAndKeepsANewerOne() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let lost = [try Data(contentsOf: shared.appending(path: "fixtures/auto-stop/file/valid/call-ended.json")), try Data(contentsOf: quietFile)]
    let kept = [try Data(contentsOf: newer), Data(#"{"version": 1, "reason": "some-later-reason"}"#.utf8)]
    for content in lost + kept {
        let left: Data? = lost.contains(content) ? nil : content, name = String(decoding: content, as: UTF8.self)
        // A draft given a new capture.
        let draft = try await store.create(startMs: 1, title: "New note", startLocal: "2026-11-27 09:00", status: .ready)
        let id = draft.header.id, file = try store.folder(id).appending(path: "stop.json")
        try content.write(to: file)
        let attached = try await store.attachCapture(id, startMs: 2, startLocal: "2026-11-27 09:01", title: "Zoom", untitled: "New note",
                                                     generation: "g1", ownTitle: true)
        #expect(attached.header.status == .recording)
        #expect((try? Data(contentsOf: file)) == left, "attach: \(name)")
        // That capture undone: the draft it was.
        try content.write(to: file)
        let reverted = try await store.revertUnstarted(id, to: draft.header, recordingTitle: "Zoom")
        #expect(reverted.header.status == .ready && reverted.header.recorded.isEmpty)
        #expect((try? Data(contentsOf: file)) == left, "revert: \(name)")
        // A note Record made, undone: a new draft.
        let made = try await store.create(startMs: 3, title: "Zoom", startLocal: "2026-11-27 09:02")
        let madeFile = try store.folder(made.header.id).appending(path: "stop.json")
        try content.write(to: madeFile)
        let drafted = try await store.draftUnstarted(made.header.id, title: "New note", recordingTitle: "Zoom")
        #expect(drafted.header.status == .ready)
        #expect((try? Data(contentsOf: madeFile)) == left, "draft: \(name)")
    }
}

// spec: note R25: a stop file that cannot be removed stays, and the Record and the rollback succeed as they do today
@Test func aStopFileThatCannotBeRemovedLeavesTheRecordAndTheRollbackAsToday() async throws {
    let tried = Mutex(0)
    let (store, _, _, done) = try await recorded(remove: { url in
        if url.lastPathComponent == "stop.json" { tried.withLock { $0 += 1 }; throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.removeItem(at: url)
    }); defer { done() }
    let draft = try await store.create(startMs: 1, title: "New note", startLocal: "2026-11-27 09:00", status: .ready)
    let id = draft.header.id
    try await store.saveStop(id)
    let attached = try await store.attachCapture(id, startMs: 2, startLocal: "2026-11-27 09:01", title: "Zoom", untitled: "New note",
                                                 generation: "g1", ownTitle: true)
    #expect(attached.header.status == .recording && store.readStop(id) == .callEnded)
    let reverted = try await store.revertUnstarted(id, to: draft.header, recordingTitle: "Zoom")
    #expect(reverted.header.status == .ready && reverted.header.title == "New note" && store.readStop(id) == .callEnded)
    let made = try await store.create(startMs: 3, title: "Zoom", startLocal: "2026-11-27 09:02")
    try await store.saveStop(made.header.id)
    let drafted = try await store.draftUnstarted(made.header.id, title: "New note", recordingTitle: "Zoom")
    #expect(drafted.header.status == .ready && store.readStop(made.header.id) == .callEnded)
    #expect(tried.withLock { $0 } == 3, "each tried to remove it")
    let (first, second) = (try await store.load(id), try await store.load(made.header.id))
    #expect(first.header.status == .ready && second.header.status == .ready)
}
