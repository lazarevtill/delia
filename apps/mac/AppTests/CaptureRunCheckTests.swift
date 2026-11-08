import Foundation
import Testing
import DeliaStore
import DeliaCore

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

/// A clock that moves only when the check sleeps, and the note the check reads after each step.
@MainActor private final class CheckRig {
    var time = 0.0, recordAt: Double?, stopAt: Double?, loads = 0, cpu = 0.0, wakeups: UInt64 = 0
    var status: NoteStatus = .ready, endMs: Int64 = 200, samples = 3200, readyAfterLoads = 2, quietCpu = 0.0, quietWakeups: UInt64 = 2
    let config = TranscriptionCheckConfig(stopAfterSeconds: 0.2, stopLimitMs: 500, readyTimeoutSeconds: 5, checkMs: 100,
                                          quietSeconds: 600, quietMaximumWakeups: 30, quietMaximumCpuSeconds: 0.05)
    func note() -> StoredNote {
        loads += 1
        var header = NoteHeader(id: "1", title: "", startMs: 1_000, startLocal: "")
        header.status = loads >= readyAfterLoads ? status : .processing; header.endMs = 1_000 + endMs; header.stopSamples = samples
        header.recorded = CaptureSource.allCases
        return StoredNote(header: header)
    }
    func run() async throws -> String {
        try await TranscriptionRunCheck.check(record: { self.recordAt = self.time }, stop: { self.stopAt = self.time },
            idle: { self.stopAt != nil }, lastID: { "1" }, load: { _ in self.note() }, wavSamples: { _ in [self.samples, self.samples] },
            usage: { TranscriptionRunCheck.Usage(cpuSeconds: self.cpu, wakeups: self.wakeups) }, now: { self.time },
            sleep: { seconds in self.time += seconds; if seconds >= 600 { self.cpu += self.quietCpu; self.wakeups += self.quietWakeups } },
            config: config)
    }
}
// spec: recording R13 R30; the app's own check: Stop at the click, the saved note durably ready, then quiet.
@MainActor @Test func theTranscriptionCheckReadsTheSavedReadyNoteThenItsQuiet() async throws {
    let line = try await CheckRig().run()
    #expect(line.hasPrefix("PASS transcription") && line.contains("quiet 2 wakeups"))
    let failures: [(CheckRig) -> Void] = [{ $0.status = .failed }, { $0.readyAfterLoads = 1_000 }, { $0.endMs = 900 },
        { $0.quietWakeups = 31 }, { $0.quietCpu = 0.06 }]
    for change in failures {
        let rig = CheckRig(); change(rig)
        do { _ = try await rig.run(); Issue.record("a failing transcription check passed") } catch {}
    }
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "_prive")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    let passed = await CaptureRunCheck.execute(report: root, pass: { "PASS transcription numbers\n" }, fail: "FAIL transcription check\n") {}
    #expect(try String(contentsOf: passed.report, encoding: .utf8) == "PASS transcription numbers\n")
    let failed = await CaptureRunCheck.execute(report: root, pass: { "PASS\n" }, fail: "FAIL transcription check\n") { throw POSIXError(.EIO) }
    #expect(try String(contentsOf: failed.report, encoding: .utf8) == "FAIL transcription check\n")
}
