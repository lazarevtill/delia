#if DEBUG
import AppKit
import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation

struct CaptureCheckConfig: Decodable {
    let stopLimitMs: Int64
    let stopAfterSeconds: Double
    let timeoutSeconds: Double
    let pollMs: Int
    let pauseSeconds: Double
}
@MainActor enum CaptureRunCheck {
    static func run(runtime: AppRuntime, report: URL, show: () -> Void) async {
        do {
            guard report.standardizedFileURL.pathComponents.contains("_prive") else { throw CaptureRuleError.invalid }
            let config: CaptureCheckConfig = try bundled("mac-capture-checks")
            let capture = runtime.recording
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
            try writeAtomic(Data("PASS Record Stop note WAV close reopen\n".utf8), to: report)
        } catch { try? writeAtomic(Data("FAIL capture check\n".utf8), to: report) }
    }
}
#endif
