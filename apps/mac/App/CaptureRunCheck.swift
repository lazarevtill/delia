#if DEBUG || DELIA_UI_CHECK
import AppKit
import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Darwin
import os

struct CaptureCheckConfig: Decodable {
    let stopLimitMs: Int64
    let stopAfterSeconds: Double
    let timeoutSeconds: Double
    let pollMs: Int
    let pauseSeconds: Double
}
struct CaptureCheckOutcome {
    let report: URL
    let exitStatus: Int32
}
@MainActor enum CaptureRunCheck {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "capture-check")
    static func run(recording capture: RecordingController, report: URL,
                    config loadConfig: () throws -> CaptureCheckConfig, show: () -> Void) async -> CaptureCheckOutcome {
        await execute(report: report) {
            let config = try loadConfig()
            guard capture.state == .idle else { throw CaptureRuleError.invalid }
            show()
            capture.record()
            try await Task.sleep(for: .seconds(config.stopAfterSeconds))
            capture.stop()
            let limit = ContinuousClock.now + .seconds(config.timeoutSeconds)
            while capture.state != .idle && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(config.pollMs))
            }
            guard capture.state == .idle, let id = capture.lastID else { throw CaptureRuleError.invalid }
            let note = try await capture.store.load(id)
            guard note.header.status == .processing, let end = note.header.endMs,
                  end - note.header.startMs <= config.stopLimitMs, !note.header.recorded.isEmpty, let exact = note.header.stopSamples,
                  note.header.sources.contains(where: { $0.received }) else { throw CaptureRuleError.invalid }
            let folder = try capture.store.folder(id)
            for source in note.header.recorded {
                let samples = try recordedSampleCount(folder.appending(path: source.file))
                guard samples == exact, samples * 1000 <= Int(end - note.header.startMs) * sampleRate else { throw CaptureRuleError.invalid }
            }
            for window in NSApp.windows where window.isVisible { window.performClose(nil) }
            show()
            guard NSApp.windows.contains(where: { $0.isVisible }) else { throw CaptureRuleError.invalid }
        }
    }
    static func execute(report directory: URL, write: (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) },
                        pass: () -> String = { "PASS Record Stop note WAV close reopen\n" }, fail: String = "FAIL capture check\n",
                        check: () async throws -> Void) async -> CaptureCheckOutcome {
        let folder = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let report = folder.appending(path: "result.txt")
        do {
            guard directory.standardizedFileURL.pathComponents.contains("_prive") else { throw CaptureRuleError.invalid }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try write(Data("RUNNING capture check\n".utf8), report)
        } catch {
            log.error("capture-check-report-write")
            return CaptureCheckOutcome(report: report, exitStatus: 1)
        }
        let passed: Bool
        do { try await check(); passed = true }
        catch { passed = false; log.error("capture-check-failed") }
        do {
            try write(Data((passed ? pass() : fail).utf8), report)
        } catch {
            log.error("capture-check-report-write")
            return CaptureCheckOutcome(report: report, exitStatus: 1)
        }
        return CaptureCheckOutcome(report: report, exitStatus: passed ? 0 : 1)
    }
}
/// The bundled `transcription-bench-mac.json` values the app's transcription check uses.
struct TranscriptionCheckConfig: Decodable {
    let stopAfterSeconds: Double, stopLimitMs: Int64, readyTimeoutSeconds: Double, checkMs: Int
    let quietSeconds: Int, quietMaximumWakeups: Int, quietMaximumCpuSeconds: Double
}
/// The app's own transcription check (docs/platforms/mac.md): Record and Stop through the controller, the saved note
/// durably ready with its end at the click and every WAV at its Stop length, then `quietSeconds` of this app with
/// nothing to do. It returns the PASS line with its numbers and throws on anything else.
@MainActor enum TranscriptionRunCheck {
    struct Usage { let cpuSeconds: Double; let wakeups: UInt64 }
    static func check(record: () -> Void, stop: () -> Void, idle: () -> Bool, lastID: () -> String?,
                      load: (String) async throws -> StoredNote, wavSamples: (StoredNote) throws -> [Int],
                      usage: () throws -> Usage, now: () -> Double, sleep: (Double) async throws -> Void,
                      config: TranscriptionCheckConfig) async throws -> String {
        let recordAt = now(); record()
        try await sleep(config.stopAfterSeconds)
        let click = now(); stop()
        let limit = click + config.readyTimeoutSeconds
        func wait(_ done: () async throws -> Bool) async throws {
            while try await !done() {
                guard now() < limit else { throw CaptureRuleError.invalid }
                try await sleep(Double(config.checkMs) / 1000)
            }
        }
        try await wait { idle() }
        guard let id = lastID() else { throw CaptureRuleError.invalid }
        var note = try await load(id)
        try await wait { note = try await load(id); return note.header.status != .processing }
        let ready = now()
        guard note.header.status == .ready, let end = note.header.endMs, let samples = note.header.stopSamples,
              abs(Double(end - note.header.startMs) - (click - recordAt) * 1000) <= Double(config.stopLimitMs),
              try wavSamples(note).allSatisfy({ $0 == samples }) else { throw CaptureRuleError.invalid }
        let before = try usage()
        try await sleep(Double(config.quietSeconds))
        let after = try usage(), cpu = after.cpuSeconds - before.cpuSeconds, wakeups = after.wakeups - before.wakeups
        guard cpu <= config.quietMaximumCpuSeconds, wakeups <= UInt64(config.quietMaximumWakeups) else { throw CaptureRuleError.invalid }
        return String(format: "PASS transcription click-to-ready %.3f s note-end %lld ms quiet %llu wakeups %.4f cpu-s\n",
                      ready - click, end - note.header.startMs, wakeups, cpu)
    }
    /// This process's CPU seconds, from `getrusage`, and its idle and interrupt wakeups, from `proc_pid_rusage`.
    static func processUsage() throws -> Usage {
        var usage = rusage(), info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        guard getrusage(RUSAGE_SELF, &usage) == 0, ok == 0 else { throw CaptureRuleError.invalid }
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return Usage(cpuSeconds: seconds(usage.ru_utime) + seconds(usage.ru_stime), wakeups: info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
    }
}
#endif
