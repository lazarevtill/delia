// The system stage's opt-in hardware tests (docs/development/hardware-tests.md#mac-transcription-bench). Each writes its
// result under `_prive/transcription/<clean tested SHA>/system/`; a missing prerequisite fails, it never passes as a skip.
// Bench modes run the Release binary named by DELIA_TRANSCRIPTION_BENCH, one measurement per process.
import Foundation
import Testing
import AVFoundation
import DeliaCore
import DeliaAudio
import DeliaSpeech
import DeliaStore
import DeliaNotes
import DeliaNet
@testable import DeliaTranscriptionBench

private let environment = ProcessInfo.processInfo.environment
private let hardware = environment["DELIA_HW_TESTS"] == "1"
private let root = (0..<7).reduce(URL(filePath: #filePath)) { p, _ in p.deletingLastPathComponent() }
private let twoVoices = root.appending(path: "shared/fixtures/speech/two-voices.wav")
private func path(_ key: String) throws -> URL {
    let value = try #require(environment[key], "set \(key) to an absolute path")
    try #require(value.hasPrefix("/"), "\(key) must be absolute"); return URL(filePath: value)
}
/// `_prive/transcription/<SHA>/system/` of the clean checkout under test.
private func evidence() throws -> URL {
    let dir = root.appending(path: "_prive/transcription/\(try cleanCheckoutSHA(root))/system")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); return dir
}
/// `<name>-<n>.json` with the first unused run number.
private func fresh(_ name: String) throws -> URL {
    let dir = try evidence()
    return (1...).lazy.map { dir.appending(path: "\(name)-\($0).json") }.first { !FileManager.default.fileExists(atPath: $0.path) }!
}
private func write(_ value: some Encodable, _ name: String) throws {
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(to: try fresh(name), options: .withoutOverwriting)
}
/// One bench process; it must exit 0. Its JSON's result is returned with its work folder.
@discardableResult private func benchRun(_ mode: String, _ name: String, _ extra: [String]) async throws -> (result: [String: Any], work: URL) {
    let binary = try path("DELIA_TRANSCRIPTION_BENCH"), models = try path("DELIA_MODELS_DIR"), output = try fresh(name)
    let work = output.deletingLastPathComponent().appending(path: "work-" + output.deletingPathExtension().lastPathComponent)
    let process = Process(), errors = Pipe()
    process.executableURL = binary; process.standardError = errors
    process.arguments = [mode, "--checkout", root.path, "--models", models.path, "--work", work.path, "--output", output.path] + extra
    try process.run()
    // waitUntilExit can wait on a run loop nothing spins after an await; isRunning needs none.
    while process.isRunning { try await Task.sleep(for: .milliseconds(200)) }
    let code = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    try #require(process.terminationStatus == 0, "bench \(mode) exited \(process.terminationStatus): \(code)")
    let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any])
    return (try #require(json["result"] as? [String: Any]), work)
}
@discardableResult private func bench(_ mode: String, _ name: String, _ extra: [String]) async throws -> [String: Any] {
    try await benchRun(mode, name, extra).result
}
private func composition() throws -> BenchComposition { try BenchComposition(checkout: root, models: path("DELIA_MODELS_DIR")) }
/// Capture needs both permissions granted beforehand: the owner attests it, and the microphone's status is read without a prompt.
private func capturePermitted() throws {
    let reason = captureNotRun(granted: environment["DELIA_PERMISSIONS_ALREADY_GRANTED"] == "1" ? "true" : nil,
        microphoneAuthorized: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
    try #require(reason == nil, "not-run: \(reason ?? ""); the owner grants both permissions before this test")
}
private struct HTTPSReport: Codable { let file: String, bytes: Int, sha256Verified: Bool, seconds: Double }
private struct HiddenPair: Codable { let kind: String, qualifiesEnergy: Bool, control: HiddenReport, hidden: HiddenReport }

@Suite(.serialized, .enabled(if: hardware)) struct SystemHardwareTests {
    // spec: models R3 R5; one small pinned file through the product's client, nothing of a call.
    @Test(.timeLimit(.minutes(5))) func modelHostHTTPSThroughDeliaNet() async throws {
        let c = try BenchComposition(checkout: root, models: FileManager.default.temporaryDirectory)
        let rows = try JSONDecoder().decode([DownloadRow].self, from: c.manifestData)
        let row = try #require(rows.min { $0.size < $1.size })
        let folder = FileManager.default.temporaryDirectory.appending(path: "delia-https-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = now()
        try await ModelDownloader(root: folder, config: c.download).install(row)
        let size = try #require(try FileManager.default.attributesOfItem(atPath: folder.appending(path: row.name).path)[.size] as? Int)
        #expect(size == row.size)
        try write(HTTPSReport(file: row.name, bytes: size, sha256Verified: try fileSHA256(folder.appending(path: row.name), blockBytes: 1 << 16) == row.sha256,
            seconds: now() - start), "https")
    }
    // spec: recording R27 R34; the reference played through the speakers, heard by the microphone and the process tap.
    @Test(.timeLimit(.minutes(20))) func liveBothSourcesLatency() async throws {
        try capturePermitted()
        let c = try composition(), reference = environment["DELIA_LIVE_REFERENCE"].map { URL(filePath: $0) }
            ?? root.appending(path: "shared/fixtures/speech/librispeech-6930-75918.wav")
        // Its word times, `<name>.words.json` beside it: every reference word is scored on both sources.
        let words = reference.deletingPathExtension().appendingPathExtension("words.json")
        let seconds = c.bench.captureOnsetSeconds + DeliaCore.seconds(try strictWavSamples(reference)) + c.settings.live.maximumSeconds + 2
        for _ in 1...3 {
            let result = try await bench("live-capture", "live-both", ["--microphone", reference.path, "--seconds", String(seconds),
                "--permissions-already-granted", "true", "--reference", words.path])
            #expect((result["reference"] as? [[String: Any]])?.count == 2)
            let live = try #require(result["live"] as? [String: Any]), sources = try #require(live["sources"] as? [[String: Any]])
            #expect(sources.count == 2 && (live["droppedSamples"] as? Int) == 0)
            #expect(((result["final"] as? [String: Any])?["status"] as? String) == "ready")
        }
    }
    // spec: recording R13 R34; Stop keeps its cutoff while a live load is held, and the late load publishes nothing.
    @Test(.timeLimit(.minutes(5))) @MainActor func stopWhileLiveLoadsKeepsCutoff() async throws {
        try capturePermitted()
        let c = try composition(), dir = try evidence(), work = dir.appending(path: "work-short-stop-" + UUID().uuidString)
        let store = try NoteStore(dir: DataDir.at(work), headerLimit: c.capture.mac.headerLimitBytes)
        let config = c.config, manifest = c.manifest, models = c.models
        let harness = VisibilityHarness(store: store, parameters: c.parameters, live: c.settings.live, settings: c.bench,
            factory: { try ParakeetEngine.load(modelsDir: models, config: config, manifest: manifest) })
        let report = try await harness.shortStop(folder: work.appending(path: "capture"), capture: c.capture, name: c.displayName)
        try write(report, "short-stop")
        #expect(report.loadHeldAtStop && report.complete)
        #expect(report.stopSamples == report.cutoffSamples && report.endMs <= Int64(c.bench.stopLimitMs))
        #expect(report.wavSamples.values.allSatisfy { $0 == report.stopSamples } && report.wavSamples.count == 2)
        #expect(report.publications == 0 && report.liveDecodes == 0)
    }
    // spec: recording R2 R12 R33 R35 note R2; the hour runs, then the two-hour note's data-to-model open in a fresh process.
    @Test(.timeLimit(.minutes(120))) func stopToReadyAndTwoHourTranscript() async throws {
        let hour = try path("DELIA_HOUR_DIR"), c = try composition()
        for language in ["english", "russian"] {
            let wav = hour.appending(path: "\(language)-hour.wav").path
            let (result, work) = try await benchRun("file-run", language, ["--microphone", wav, "--system", wav])
            #expect(result["status"] as? String == "ready" && (result["audioKept"] as? Bool) == true)
            #expect(((result["sourceSeconds"] as? [String: Double]) ?? [:]).values.allSatisfy { $0 >= 3600 })
            // Task 6's diagnostic, in its own process on a copy: as many whole-note saves as this run made.
            let saves = try #require(result["progressEvents"] as? Int)
            try await bench("progress-saves", "progress-saves-\(language)", ["--prepared", work.path, "--saves", String(saves)])
        }
        let english = hour.appending(path: "english-hour.wav").path
        let (scale, work) = try await benchRun("scale", "scale-2h", ["--microphone", english, "--system", english])
        #expect(((scale["sourceSeconds"] as? [String: Double]) ?? [:]).values.allSatisfy { $0 == Double(c.settings.measurement.scaleSeconds) })
        let open = try await bench("open", "open-2h", ["--prepared", work.path])
        #expect((open["pass"] as? Bool) == true && (open["notes"] as? [Any])?.count == 2)
    }
    // spec: recording R30 R35; ten quiet minutes after every job ended.
    @Test(.timeLimit(.minutes(20))) func transcriptionQuietAfterCompletion() async throws {
        let result = try await bench("quiet", "quiet", ["--microphone", twoVoices.path, "--system", twoVoices.path])
        #expect(((result["quiet"] as? [String: Any])?["pass"] as? Bool) == true)
    }
    // spec: recording R34 R35; an accelerated hour proves the call counts only. Energy pairs are the owner's
    // transcription-energy.sh hidden workload, in real time.
    @Test(.timeLimit(.minutes(30))) @MainActor func liveHiddenRecordingHour() async throws {
        let c = try composition(), input = try environment["DELIA_HOUR_DIR"].map { _ in try path("DELIA_HOUR_DIR").appending(path: "english-hour.wav") } ?? twoVoices
        let work = try evidence().appending(path: "work-hidden-" + UUID().uuidString)
        let store = try NoteStore(dir: DataDir.at(work), headerLimit: c.capture.mac.headerLimitBytes)
        let config = c.config, manifest = c.manifest, models = c.models
        let harness = VisibilityHarness(store: store, parameters: c.parameters, live: c.settings.live, settings: c.bench,
            factory: { try ParakeetEngine.load(modelsDir: models, config: config, manifest: manifest) })
        let sources: [CaptureSource: URL] = [.microphone: input, .system: input]
        let control = try await harness.hidden(input: sources, control: true, realtime: false)
        let hidden = try await harness.hidden(input: sources, control: false, realtime: false)
        try write(HiddenPair(kind: "accelerated-call-count", qualifiesEnergy: false, control: control, hidden: hidden), "hidden-recording")
        #expect(hidden.liveLoads == 0 && hidden.liveDecodes == 0 && hidden.liveReads == 0 && hidden.liveTimerWakes == 0 && hidden.publications == 0)
        #expect(hidden.wavSHA256 == control.wavSHA256 && hidden.completeWAVs && control.completeWAVs)
        #expect(hidden.tailSeconds == c.settings.live.keepSeconds)
    }
    // spec: recording R34 R35
    @Test(.timeLimit(.minutes(20))) func liveViewCatchUpFirstLine() async throws {
        let input = try path("DELIA_HOUR_DIR").appending(path: "english-hour.wav").path
        let result = try await bench("live-catch-up", "live-catch-up", ["--microphone", input, "--system", input])
        #expect((result["firstSuccessfulDecodePublishes"] as? Bool) == true && (result["waitedForPause"] as? Bool) == false)
    }
    // spec: setup R15 R21; what every launch costs: each set hashed again and loaded once.
    @Test(.timeLimit(.minutes(10))) func launchVerifiesAndReloadsEveryModelSet() async throws {
        let result = try await bench("launch", "launch", [])
        #expect((result["sets"] as? [String: Any])?.count == 2)
    }
}
