#if DEBUG || DELIA_UI_CHECK
import AppKit
import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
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
    /// `label` names what a pass checked, on its PASS line.
    static func execute(report directory: URL, label: String = "Record Stop note WAV close reopen", write: (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) },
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
            try write(Data((passed ? "PASS " + label + "\n" : "FAIL capture check\n").utf8), report)
        } catch {
            log.error("capture-check-report-write")
            return CaptureCheckOutcome(report: report, exitStatus: 1)
        }
        return CaptureCheckOutcome(report: report, exitStatus: passed ? 0 : 1)
    }
}
#endif
