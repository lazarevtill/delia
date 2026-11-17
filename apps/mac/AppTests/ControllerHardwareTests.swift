// Opt-in: Stop through the real RecordingController and CaptureSession while a live model load is held, measured from
// the click to the durable ready note and read from that saved note (docs/development/hardware-tests.md). Run by
// apps/mac/scripts/check-capture-controller.py with DELIA_HW_TESTS=1; DELIA_CHECKOUT names the measured checkout.
import Foundation
import Testing
import Synchronization
import Darwin
import DeliaCore
import DeliaAudio
import DeliaSpeech
import DeliaStore
import DeliaNotes

private let environment = ProcessInfo.processInfo.environment
private func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
private func git(_ checkout: URL, _ arguments: [String]) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/git"); process.arguments = ["-C", checkout.path] + arguments
    process.standardOutput = pipe; try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    while process.isRunning { usleep(1000) }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
/// The short Stop as a user's click: at `deadline`, whatever the loader is doing, never waiting for it; whether the
/// live load was held at that moment comes back with the click's time.
@MainActor func clickStop(at deadline: Double, now: () -> Double, sleep: (Double) async throws -> Void, held: () -> Bool,
                          stop: () -> Void) async throws -> (click: Double, held: Bool) {
    try await sleep(max(0, deadline - now()))
    let click = now(), wasHeld = held()
    stop()
    return (click, wasHeld)
}
@MainActor private final class States { var ready = Set<String>(), failed = false }
private struct ShortStopReport: Codable {
    let status: String, failure: String?, clickAfterRecordSeconds: Double, savedEndAfterStartMs: Int64, stopSamples: Int
    let wavSamples: [Int], liveSequence: Int, loadHeldAtStop: Bool, clickToIdleSeconds: Double, clickToReadySeconds: Double?
}

@Suite(.serialized, .enabled(if: environment["DELIA_HW_TESTS"] == "1")) @MainActor struct ControllerHardwareTests {
    // spec: recording R13 R34
    @Test(.timeLimit(.minutes(10))) func stopWhileLiveLoadsKeepsCutoff() async throws {
        let checkout = URL(filePath: try #require(environment["DELIA_CHECKOUT"])), models = URL(filePath: try #require(environment["DELIA_MODELS_DIR"]))
        try #require(environment["DELIA_PERMISSIONS_ALREADY_GRANTED"] == "1", "not-run: the owner grants microphone and system audio first")
        func config(_ name: String) throws -> Data { try Data(contentsOf: checkout.appending(path: "shared/config/" + name)) }
        struct Bench: Decodable { let stopAfterSeconds: Double; let stopLimitMs: Int64; let readyTimeoutSeconds: Double; let checkMs: Int }
        let bench = try JSONDecoder().decode(Bench.self, from: config("transcription-bench-mac.json"))
        let capture = try JSONDecoder().decode(CaptureConfig.self, from: config("recording.json"))
        let settings = try JSONDecoder().decode(TranscriptionSettings.self, from: config("transcription-mac.json"))
        let speech = try config("speech.json"), manifestData = try config("models-mac.json")
        let speechConfig = try SpeechConfig(json: speech).withParakeet(version: settings.variant), manifest = try ModelManifest(json: manifestData)
        let parameters = try settings.parameters(speechData: speech, manifestData: manifestData, me: "me", person: { "person-\($0)" })
        let sha = try git(checkout, ["rev-parse", "HEAD"])
        try #require(try git(checkout, ["status", "--porcelain"]).isEmpty, "the measured checkout must be clean")
        let dir = checkout.appending(path: "_prive/transcription/\(sha)/system")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try NoteStore(dir: DataDir.at(dir.appending(path: "work-short-stop-" + UUID().uuidString)), headerLimit: capture.mac.headerLimitBytes)
        // The next live load is held from its start until Stop has saved the note; every exit lets it go first.
        let gate = DispatchSemaphore(value: 0), holding = Mutex(false), entered = Mutex(false), released = Mutex(false)
        let release = { if !released.withLock({ let was = $0; $0 = true; return was }) { holding.withLock { $0 = false }; gate.signal() } }
        defer { release() }
        let pool = DecoderPool(plans: [parameters.engineKey: speechConfig.chunkPlan(.parakeet)], factory: { _ in
            if holding.withLock({ $0 }) { entered.withLock { $0 = true }; gate.wait() }
            return try ParakeetEngine.load(modelsDir: models, config: speechConfig, manifest: manifest)
        })
        let diarizer = SherpaDiarizationEngine(modelsDir: models, manifest: manifest, set: settings.diarizerSet, parameters: settings.diarization,
            threads: settings.threads, clusterDistance: settings.clusterDistance)
        let states = States(), readyAt = Mutex<Double?>(nil)
        let coordinator = TranscriptionCoordinator(store: store, pool: pool, parameters: parameters, live: settings.live, budget: capture.audioRetentionBytes,
            download: { _ in }, cancelDownload: { _ in },
            loader: ModelLoader(pool: pool, minimum: { _ in samples(settings.live.minimumInputSeconds) }, isDiarizer: { $0 == settings.diarizerSet },
                firstDiarizerLoad: { _ in try await diarizer.prepare() }), diarizerSet: settings.diarizerSet,
            diarizer: { diarizer }, speakerNames: liveSpeakers(me: "me", others: "others"),
            saved: { note in if note.header.status == .ready { readyAt.withLock { $0 = $0 ?? elapsed() } } }, progress: { _ in }, retained: { _ in },
            modelState: { set, _, state in if state == .ready { states.ready.insert(set) }; if case .failed = state { states.failed = true } })
        func wait(_ seconds: Double, _ done: () async throws -> Bool) async throws {
            let limit = elapsed() + seconds
            while try await !done() {
                try #require(elapsed() < limit, "timed out")
                try await Task.sleep(for: .milliseconds(bench.checkMs))
            }
        }
        // Setup's load to ready, as before any recording; then a live view is visible.
        await coordinator.models.request(parameters.engineKey); await coordinator.models.request(settings.diarizerSet)
        try await wait(bench.readyTimeoutSeconds) { states.ready.isSuperset(of: [parameters.engineKey, settings.diarizerSet]) || states.failed }
        try #require(!states.failed)
        struct App: Decodable { let displayName: String }
        let controller = RecordingController(store: store, config: capture, name: try JSONDecoder().decode(App.self, from: config("app.json")).displayName)
        controller.allowed = { Set(CaptureSource.allCases) }; controller.transcription = coordinator
        coordinator.setLiveViewVisible(true)
        holding.withLock { $0 = true }
        let recordAt = elapsed(); controller.record()
        // The click comes `stopAfterSeconds` after Record, never later; the scenario needs the live load held by then.
        let (click, heldAtStop) = try await clickStop(at: recordAt + bench.stopAfterSeconds, now: elapsed,
            sleep: { try await Task.sleep(for: .seconds($0)) }, held: { entered.withLock { $0 } }, stop: { controller.stop() })
        try await wait(bench.readyTimeoutSeconds) { controller.state == .idle }
        let idle = elapsed()
        release()
        let id = try #require(controller.lastID)
        try await wait(bench.readyTimeoutSeconds) { try await store.load(id).header.status != .processing }
        let saved = try await store.load(id), folder = try store.folder(id)
        let wavs = try saved.header.recorded.map { try recordedSampleCount(folder.appending(path: $0.file)) }
        let end = (saved.header.endMs ?? 0) - saved.header.startMs, ready = readyAt.withLock { $0 }
        let report = ShortStopReport(status: saved.header.status.rawValue, failure: saved.body.error?.code, clickAfterRecordSeconds: click - recordAt,
            savedEndAfterStartMs: end, stopSamples: saved.header.stopSamples ?? -1, wavSamples: wavs, liveSequence: saved.header.liveSequence ?? 0,
            loadHeldAtStop: heldAtStop, clickToIdleSeconds: idle - click, clickToReadySeconds: ready.map { $0 - click })
        let output = (1...).lazy.map { dir.appending(path: "short-stop-\($0).json") }.first { !FileManager.default.fileExists(atPath: $0.path) }!
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output, options: .withoutOverwriting)
        #expect(heldAtStop, "the 0.2 s scenario needs the live load held when Stop is clicked; it was not")
        #expect(saved.header.status == .ready && ready != nil)
        #expect(abs(Double(end) - (click - recordAt) * 1000) <= Double(bench.stopLimitMs), "the saved end is the click's cutoff")
        #expect(!wavs.isEmpty && wavs.allSatisfy { $0 == saved.header.stopSamples }, "no WAV extends past the cutoff")
        #expect(saved.header.liveSequence == nil, "the late load published nothing")
    }
}

// spec: recording R13; the short Stop clicks at its own time, whatever the loader is doing, and says if the load was held.
@MainActor @Test func theShortStopClicksAtItsTimeWhateverTheLoader() async throws {
    var time = 0.0, stops: [Double] = []
    let late = try await clickStop(at: 0.2, now: { time }, sleep: { time += $0 }, held: { time >= 1 }, stop: { stops.append(time) })
    #expect(late.click == 0.2 && !late.held && stops == [0.2])
    time = 0; stops = []
    let early = try await clickStop(at: 0.2, now: { time }, sleep: { time += $0 }, held: { time >= 0.1 }, stop: { stops.append(time) })
    #expect(early.click == 0.2 && early.held && stops == [0.2])
}
