// The data folder, atomic writes, the clock, the saved setup state and the free space (docs/architecture/storage.md).

import DeliaCore
import Foundation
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
