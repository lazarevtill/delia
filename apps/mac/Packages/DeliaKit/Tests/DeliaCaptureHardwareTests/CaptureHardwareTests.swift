@testable import DeliaAudio
import DeliaCore
import DeliaSpeech
import DeliaStore
import Foundation
import Testing
import Darwin

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
private struct Checks: Decodable, Sendable {
    let delayedTeardownSeconds: Double
    let stopAfterSeconds: Double
    let stopLimitMs: Int64
    let pauseSeconds: Double
    let timeoutSeconds: Double
    let pollMs: Int
    let toneLeadSeconds: Double
    let toneSeconds: Double
    let toneTailSeconds: Double
    let toneHz: Double
    let toneAmplitude: Double
    let toneToleranceSeconds: Double
    let werMargin: Double
    let referenceWav: String
    let referenceText: String
}
private func config() throws -> (CaptureConfig, Checks) {
    let decoder = JSONDecoder()
    return (try decoder.decode(CaptureConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/recording.json"))),
        try decoder.decode(Checks.self, from: Data(contentsOf: root.appending(path: "shared/config/mac-capture-checks.json"))))
}
private func folder(_ name: String) throws -> URL {
    let url = root.appending(path: "_prive/capture/" + name + "-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url
}
private func appName() throws -> String {
    struct App: Decodable { let displayName: String }
    return try JSONDecoder().decode(App.self, from: Data(contentsOf: root.appending(path: "shared/config/app.json"))).displayName
}
private func play(_ url: URL) throws -> Process {
    let process = Process(); process.executableURL = URL(filePath: "/usr/bin/afplay"); process.arguments = [url.path]
    try process.run(); return process
}
private func wave(_ samples: [Float], to url: URL) throws {
    var data = Data("RIFF".utf8)
    func u32(_ v: UInt32) { data += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    func u16(_ v: UInt16) { data += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    u32(UInt32(36 + samples.count * 2)); data += Data("WAVEfmt ".utf8); u32(16)
    u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
    data += Data("data".utf8); u32(UInt32(samples.count * 2))
    for s in samples { u16(UInt16(bitPattern: Int16(max(-32768, min(32767, Int(s * 32768)))))) }
    try data.write(to: url)
}
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DELIA_HW_TESTS"] == "1"))
struct CaptureHardwareTests {
    // spec: recording R13 R15 R17 R25
    @Test func twoSourcesKeepSilenceBeforeTheExternalTone() async throws {
        let (config, checks) = try config(), dir = try folder("dual")
        try #require(await requestMicrophone(), "Microphone permission is required for this process; the owner must resolve it before this check")
        let clock = CaptureClock()
        let session = try CaptureSession(folder: dir, clock: clock, config: config, name: appName()) { _ in }
        do {
            try #require(await session.start())
            let initial = try await session.snapshot()
            try #require(initial.filter(\.connected).count == 2, "Both real sources must open; resolve system-audio permission and device availability")
            try await Task.sleep(for: .seconds(checks.toneLeadSeconds))
            let tone = (0..<Int(checks.toneSeconds * Double(sampleRate))).map { n -> Float in
                let t = Double(n) / Double(sampleRate)
                return Float(checks.toneAmplitude * sin(2 * .pi * checks.toneHz * t))
            }
            let toneURL = dir.appending(path: "tone.wav"); try wave(tone, to: toneURL)
            let toneAt = clock.position(mach_continuous_time())
            let player = try play(toneURL)
            // waitUntilExit can wait on the run loop of the thread that called run(); isRunning needs none.
            while player.isRunning { try await Task.sleep(for: .milliseconds(checks.pollMs)) }
            try #require(player.terminationStatus == 0)
            try await Task.sleep(for: .seconds(checks.toneTailSeconds))
            let click = mach_continuous_time()
            let result = try await reportCaptureStop({ try await session.stop(at: click) }).get()
            try #require(result.sources.allSatisfy { $0.info.received && $0.packets > 0 },
                "Both sources must supply actual packets; check permissions/devices: \(sourceState(result.sources))")
            try requireCaptured(result, at: clock.position(click))
            let system = try readWav(dir.appending(path: "system.wav"))
            let silentUntil = max(0, toneAt - Int(checks.toneToleranceSeconds * Double(sampleRate)))
            try #require(system.prefix(silentUntil).allSatisfy { $0 == 0 }, "close other sound sources before the test")
            try #require(system.contains { abs($0) > Float(checks.toneAmplitude / 10) })
            try #require(result.sources.allSatisfy { $0.info.received })
            for source in CaptureSource.allCases { try #require(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
            try Data("PASS two-source alignment\n".utf8).write(to: dir.appending(path: "result.txt"))
        } catch {
            try await cleanupAfterFailure(error, stop: { try await session.stop(at: mach_continuous_time()) })
        }
    }
    // spec: recording R13
    @Test func stopAtPointTwoSecondsEndsAtTheClick() async throws {
        let (config, checks) = try config(), dir = try folder("stop")
        try #require(await requestMicrophone(), "Microphone permission is required for this process; the owner must resolve it before this check")
        let clock = CaptureClock()
        let session = try CaptureSession(folder: dir, clock: clock, config: config, name: appName()) { _ in }
        do {
            await session.useClosing { handle in
                Thread.sleep(forTimeInterval: checks.delayedTeardownSeconds); return handle.close()
            }
            let starting = Task { await session.start() }
            try await Task.sleep(for: .seconds(checks.stopAfterSeconds))
            let click = mach_continuous_time()
            let result = try await reportCaptureStop({ try await session.stop(at: click) }).get()
            try #require(await starting.value)
            try #require(result.sources.allSatisfy { $0.info.received && $0.packets > 0 },
                "Both sources must supply actual packets; check permissions/devices: \(sourceState(result.sources))")
            try requireCaptured(result, at: clock.position(click))
            let endMs = (Int64(result.samples) * 1000 + Int64(sampleRate) - 1) / Int64(sampleRate)
            try #require(endMs <= checks.stopLimitMs)
            try #require(result.samples == clock.position(click))
            for source in CaptureSource.allCases { try #require(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
            try Data("PASS stop at click\n".utf8).write(to: dir.appending(path: "result.txt"))
        } catch {
            try await cleanupAfterFailure(error, stop: { try await session.stop(at: mach_continuous_time()) })
        }
    }
    // spec: recording R34 R36
    @Test func realDevicesPauseAndResumeOnTheSameTimeline() async throws {
        let (config, checks) = try config(), dir = try folder("pause")
        try #require(await requestMicrophone(), "Microphone permission is required for this process; the owner must resolve it before this check")
        let clock = CaptureClock(), session = try CaptureSession(folder: dir, clock: clock, config: config, name: appName()) { _ in }
        do {
            try #require(await session.start())
            try await Task.sleep(for: .seconds(checks.toneTailSeconds))
            let before = try await session.snapshot()
            try #require(before.allSatisfy { $0.connected && $0.packets > 0 },
                "Both sources must open and supply actual packets; check permissions/devices: \(sourceState(before))")
            try await session.pause(at: mach_continuous_time())
            try #require(try await session.snapshot().allSatisfy { !$0.connected })
            var pauseStarts: [CaptureSource: Int] = [:]
            for source in CaptureSource.allCases {
                let start = try await session.live(source)
                pauseStarts[source] = start.start + start.samples.count
            }
            try await Task.sleep(for: .seconds(checks.pauseSeconds))
            var pauseIntervals: [CaptureSource: Range<Int>] = [:]
            for source in CaptureSource.allCases {
                let paused = try await session.live(source)
                let start = try #require(pauseStarts[source])
                let end = paused.start + paused.samples.count
                try #require(end > start)
                let interval = start..<end
                try requirePauseSilence(paused, in: interval)
                pauseIntervals[source] = interval
            }
            try #require(await session.resume())
            let deadline = ContinuousClock.now + .seconds(checks.timeoutSeconds)
            var after = try await session.snapshot()
            while !after.allSatisfy({ $0.connected && $0.packets > 0 }) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(checks.pollMs)); after = try await session.snapshot()
            }
            try #require(zip(before, after).allSatisfy { $1.connected && $1.packets > 0 && $1.generation > $0.generation })
            let click = mach_continuous_time(), result = try await reportCaptureStop({ try await session.stop(at: click) }).get()
            try #require(result.sources.allSatisfy { $0.info.received && $0.packets > 0 },
                "Both sources must supply actual packets; check permissions/devices: \(sourceState(result.sources))")
            try requireCaptured(result, at: clock.position(click))
            for source in CaptureSource.allCases { try #require(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
            try requireFinalizedPauseSilence(dir, intervals: pauseIntervals)
            try Data("PASS real Pause Resume\n".utf8).write(to: dir.appending(path: "result.txt"))
        } catch {
            try await cleanupAfterFailure(error, stop: { try await session.stop(at: mach_continuous_time()) })
        }
    }
    // spec: recording R27
    @Test func loopbackWERIsWithinThreePointsOfTheSameEngineOnFile() async throws {
        let (config, checks) = try config(), dir = try folder("loopback")
        try #require(await requestMicrophone(), "Microphone permission is required for this process; the owner must resolve it before this check")
        let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: config, name: appName()) { _ in }
        do {
            try #require(await session.start())
            try #require(try await session.snapshot().first { $0.info.kind == .system }?.connected == true)
            let player = try play(root.appending(path: checks.referenceWav))
            // waitUntilExit can wait on the run loop of the thread that called run(); isRunning needs none.
            while player.isRunning { try await Task.sleep(for: .milliseconds(checks.pollMs)) }
            try #require(player.terminationStatus == 0)
            try await Task.sleep(for: .seconds(checks.toneTailSeconds))
            let result = try await reportCaptureStop({ try await session.stop(at: mach_continuous_time()) }).get()
            try #require(result.isComplete, "Stop must finalize both WAVs and close every hardware resource")
            let modelRoot = try #require(ProcessInfo.processInfo.environment["DELIA_MODELS_DIR"])
            let speech = try SpeechConfig(json: Data(contentsOf: root.appending(path: "shared/config/speech.json")))
            let manifest = try ModelManifest(json: Data(contentsOf: root.appending(path: "shared/config/models-mac.json")))
            let variant = try #require(speech.parakeetVariant)
            let engine = try ParakeetEngine.load(modelsDir: URL(filePath: modelRoot), config: speech, manifest: manifest)
            try await warmUp(engine, minDecodeSamples: speech.minDecodeSamples(.parakeet))
            let reference = normalizedWords(try String(contentsOf: root.appending(path: checks.referenceText), encoding: .utf8))
            try #require(!reference.isEmpty)
            let fileRate = try await scoreFile(root.appending(path: checks.referenceWav), reference: reference, engine: engine)
            let capturedRate = try await scoreFile(dir.appending(path: "system.wav"), reference: reference, engine: engine)
            try #require(capturedRate <= fileRate + checks.werMargin)
            try JSONSerialization.data(withJSONObject: ["variant": variant.version, "set": variant.set,
                "fileWER": fileRate, "systemWER": capturedRate, "margin": checks.werMargin], options: [.sortedKeys])
                .write(to: dir.appending(path: "wer.json"))
        } catch {
            try await cleanupAfterFailure(error, stop: { try await session.stop(at: mach_continuous_time()) })
        }
    }
}
private func sourceState(_ sources: [SourceSnapshot]) -> String {
    sources.map { "\($0.info.kind.rawValue): connected=\($0.connected), packets=\($0.packets), received=\($0.info.received)" }
        .joined(separator: "; ")
}
// The acceptance gate is shared with the deterministic failed-open regression below.
private func requireCaptured(_ result: CaptureResult, at samples: Int) throws {
    guard result.isComplete, result.samples == samples, result.sources.count == CaptureSource.allCases.count,
          Set(result.sources.map { $0.info.kind }) == Set(CaptureSource.allCases),
          result.sources.allSatisfy({ !$0.info.devices.isEmpty && $0.info.received && $0.packets > 0 })
    else { throw CaptureRuleError.invalid }
}
private func scoreFile(_ url: URL, reference: [String], engine: some SpeechEngine) async throws -> Double {
    guard !reference.isEmpty else { throw CaptureRuleError.invalid }
    let words = try await transcribe(total: recordedSampleCount(url), with: engine,
        read: { try readWav(url, offset: $0, count: $1) })
    let hypothesis = normalizedWords(try #require(words).map(\.text).joined(separator: " "))
    return Double(wordDistance(reference, hypothesis)) / Double(reference.count)
}
private struct ScoringEngine: SpeechEngine {
    let chunkPlan = ChunkPlan(maxSamples: sampleRate, quietWindow: 1, search: 0)
    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        [TimedWord(text: "DON'T", start: offset, end: offset + 0.1)]
    }
}
// spec: recording R13 R25
@Test func precreatedSilentFilesDoNotSatisfyTheStopProof() {
    let sources = CaptureSource.allCases.map { SourceSnapshot(info: SourceInfo($0), connected: false, level: 0) }
    #expect(throws: CaptureRuleError.self) { try requireCaptured(CaptureResult(samples: 3200, sources: sources), at: 3200) }
}
// spec: speech R7 recording R27
@Test func loopbackScoringUsesTheSharedWordRules() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "score.wav")
    try wave(Array(repeating: 0.25, count: 1600), to: url)
    #expect(try await scoreFile(url, reference: normalizedWords("don t"), engine: ScoringEngine()) == 0)
}
// spec: recording R14 R27
@Test func loopbackScoringRejectsTheWrongWavFormat() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "wrong-format.wav")
    try wave(Array(repeating: 0.25, count: 1600), to: url)
    var data = try Data(contentsOf: url)
    data[22] = 2 // A stereo header must not be interpreted as mono samples.
    try data.write(to: url)
    await #expect(throws: CocoaError.self) {
        try await scoreFile(url, reference: normalizedWords("don t"), engine: ScoringEngine())
    }
}

// spec: recording R13 R17 R25
@Test func receivedPacketsDoNotMakeIncompleteStopAcceptable() throws {
    let sources = CaptureSource.allCases.map { source in
        var info = SourceInfo(source); info.devices = ["Synthetic"]; info.received = true
        return SourceSnapshot(packets: 1, info: info, connected: false, level: 0)
    }
    var result = CaptureResult(samples: 3200, sources: sources)
    try requireCaptured(result, at: 3200)
    result.finalization = .incomplete([.system])
    #expect(throws: CaptureRuleError.self) { try requireCaptured(result, at: 3200) }
    result.finalization = .complete
    result.cleanupPendingSources = [.microphone]
    #expect(throws: CaptureRuleError.self) { try requireCaptured(result, at: 3200) }
}

// Every Stop reports its own outcome before the caller checks it or retries cleanup.
private func reportCaptureStop(_ stop: () async throws -> CaptureResult,
                               report: (String) -> Void = { Issue.record(Comment(rawValue: $0)) }) async -> Result<CaptureResult, any Error> {
    do {
        let result = try await stop()
        for source in result.sources {
            for failure in source.cleanupFailures {
                report("capture.cleanup.hal source=\(source.info.kind.rawValue) operation=\(failure.operation.rawValue) object=\(failure.object) status=\(failure.status)")
            }
        }
        for source in result.cleanupPendingSources { report("capture.cleanup.pending source=\(source.rawValue)") }
        if case .incomplete(let sources) = result.finalization {
            report("capture.finalization.incomplete")
            for source in sources { report("capture.finalization.pending source=\(source.rawValue)") }
        }
        return .success(result)
    } catch {
        // Do not interpolate an NSError, its domain, userInfo or localized description.
        report("capture.cleanup.stop.failed")
        return .failure(error)
    }
}
private func cleanupAfterFailure(_ original: any Error, stop: () async throws -> CaptureResult,
                                 report: (String) -> Void = { Issue.record(Comment(rawValue: $0)) }) async throws -> Never {
    // The returned outcome has already been reported, independently of the primary failure.
    _ = await reportCaptureStop(stop, report: report)
    throw original
}
private enum HardwareTestFailure: Error { case original, stop }

// spec: recording R17 R36
@Test func cleanupReportsThrownStopWithoutReplacingTheOriginalFailure() async {
    var codes: [String] = [], attempts = 0
    do {
        try await cleanupAfterFailure(HardwareTestFailure.original, stop: {
            attempts += 1
            throw HardwareTestFailure.stop
        }, report: { codes.append($0) })
    } catch {
        #expect(error as? HardwareTestFailure == .original)
    }
    #expect(attempts == 1)
    #expect(codes == ["capture.cleanup.stop.failed"])
}

// spec: recording R17 R36
@Test func cleanupReportsEveryIncompleteResultWithoutReplacingTheOriginalFailure() async {
    var source = SourceSnapshot(info: SourceInfo(.microphone), connected: false, level: 0)
    source.cleanupFailures = [HALCleanupFailure(operation: .destroyIOProc, object: 17, status: -50),
                              HALCleanupFailure(operation: .removeListener, object: 18, status: -51)]
    let result = CaptureResult(finalization: .incomplete([.system, .microphone]),
        cleanupPendingSources: [.microphone, .system], samples: 3200, sources: [source])
    var codes: [String] = [], attempts = 0
    do {
        try await cleanupAfterFailure(HardwareTestFailure.original, stop: {
            attempts += 1
            return result
        }, report: { codes.append($0) })
    } catch {
        #expect(error as? HardwareTestFailure == .original)
    }
    #expect(attempts == 1)
    #expect(codes == [
        "capture.cleanup.hal source=microphone operation=destroyIOProc object=17 status=-50",
        "capture.cleanup.hal source=microphone operation=removeListener object=18 status=-51",
        "capture.cleanup.pending source=microphone", "capture.cleanup.pending source=system",
        "capture.finalization.incomplete", "capture.finalization.pending source=system",
        "capture.finalization.pending source=microphone",
    ])
}

// spec: recording R17 R36
@Test func completeCleanupPreservesTheOriginalFailureWithoutExtraIssues() async {
    var codes: [String] = []
    do {
        try await cleanupAfterFailure(HardwareTestFailure.original,
            stop: { CaptureResult(samples: 3200, sources: []) }, report: { codes.append($0) })
    } catch {
        #expect(error as? HardwareTestFailure == .original)
    }
    #expect(codes.isEmpty)
}

private func requirePauseSilence(_ slice: LiveSlice, in interval: Range<Int>) throws {
    guard !interval.isEmpty, interval.lowerBound >= slice.start,
          interval.upperBound <= slice.start + slice.samples.count,
          slice.samples[(interval.lowerBound - slice.start)..<(interval.upperBound - slice.start)].allSatisfy({ $0 == 0 })
    else { throw CaptureRuleError.invalid }
}

// spec: recording R34 R36
@Test func pauseSilenceRejectsNonzeroSamplesOnEitherSource() throws {
    for source in CaptureSource.allCases {
        let interval = 12..<15
        let silent = LiveSlice(start: 10, samples: [0.25, -0.25, 0, 0, 0, 0.5])
        try requirePauseSilence(silent, in: interval)
        for index in interval {
            for nonzero: Float in [0.25, -0.25, .nan] {
                var samples = silent.samples
                samples[index - silent.start] = nonzero
                #expect(throws: CaptureRuleError.self, "source=\(source.rawValue)") {
                    try requirePauseSilence(LiveSlice(start: silent.start, samples: samples), in: interval)
                }
            }
        }
    }
}

// spec: recording R34 R36
@Test func pauseSilenceRequiresTheEntireNonemptyInterval() {
    let silent = LiveSlice(start: 12, samples: [0, 0, 0])
    for interval in [11..<15, 12..<16, 12..<12] {
        #expect(throws: CaptureRuleError.self) { try requirePauseSilence(silent, in: interval) }
    }
}

private func requireFinalizedPauseSilence(_ dir: URL, intervals: [CaptureSource: Range<Int>]) throws {
    for source in CaptureSource.allCases {
        guard let interval = intervals[source] else { throw CaptureRuleError.invalid }
        let samples = try readWav(dir.appending(path: source.file), offset: interval.lowerBound, count: interval.count)
        try requirePauseSilence(LiveSlice(start: interval.lowerBound, samples: samples), in: interval)
    }
}

// spec: recording R34 R36
@Test func pauseSilenceRejectsNonzeroOrShortFinalizedWavsForEitherSource() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let intervals: [CaptureSource: Range<Int>] = [.microphone: 2..<5, .system: 3..<6]
    func writeSilentIntervals() throws {
        try wave([0.25, 0.25, 0, 0, 0, 0.25], to: dir.appending(path: CaptureSource.microphone.file))
        try wave([0.25, 0.25, 0.25, 0, 0, 0, 0.25], to: dir.appending(path: CaptureSource.system.file))
    }
    try writeSilentIntervals()
    try requireFinalizedPauseSilence(dir, intervals: intervals)
    for source in CaptureSource.allCases {
        let interval = try #require(intervals[source])
        for index in interval {
            try writeSilentIntervals()
            let url = dir.appending(path: source.file)
            var samples = try readWav(url)
            samples[index] = 0.25
            try wave(samples, to: url)
            #expect(throws: CaptureRuleError.self, "source=\(source.rawValue)") {
                try requireFinalizedPauseSilence(dir, intervals: intervals)
            }
        }
        try writeSilentIntervals()
        try wave(Array(repeating: 0, count: interval.upperBound - 1), to: dir.appending(path: source.file))
        #expect(throws: CaptureRuleError.self, "source=\(source.rawValue)") {
            try requireFinalizedPauseSilence(dir, intervals: intervals)
        }
    }
}
