import Foundation
import Testing
import DeliaStore

// spec: recording R13 R17
@MainActor @Test func everyCaptureCheckHasAFreshResultEvenAfterAPass() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "_prive")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    let requested = root.appending(path: "capture")
    let first = await CaptureRunCheck.execute(report: requested) {}
    #expect(first.exitStatus == 0)
    #expect(try String(contentsOf: first.report, encoding: .utf8).hasPrefix("PASS "))
    let unwritable = await CaptureRunCheck.execute(report: requested, write: { _, _ in throw POSIXError(.ENOSPC) }) {}
    #expect(unwritable.report != first.report)
    #expect(unwritable.exitStatus != 0)
    #expect(!FileManager.default.fileExists(atPath: unwritable.report.path))
    let second = await CaptureRunCheck.execute(report: requested) { throw POSIXError(.EIO) }
    #expect(second.report != first.report)
    #expect(second.exitStatus != 0)
    #expect(try String(contentsOf: second.report, encoding: .utf8) == "FAIL capture check\n")
    #expect(try String(contentsOf: first.report, encoding: .utf8).hasPrefix("PASS "))
    #expect(unwritable.report != second.report)
}

// spec: recording R13 R17
@MainActor @Test(arguments: [false, true]) func failedFinalCaptureReportLeavesNoPassAndReturnsFailure(checkPasses: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "_prive")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    var writes = 0
    let outcome = await CaptureRunCheck.execute(report: root.appending(path: "capture"), write: { data, url in
        writes += 1
        if writes == 2 { throw POSIXError(.ENOSPC) }
        try writeAtomic(data, to: url)
    }) { if !checkPasses { throw POSIXError(.EIO) } }
    #expect(writes == 2)
    #expect(outcome.exitStatus != 0)
    #expect(try String(contentsOf: outcome.report, encoding: .utf8) == "RUNNING capture check\n")
}
