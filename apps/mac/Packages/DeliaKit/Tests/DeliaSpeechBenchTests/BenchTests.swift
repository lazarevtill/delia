// spec: speech R6
// The bench's measurement helpers that can fail: a swap reading that fails, and the engine list.

import DeliaSpeech
import Foundation
import Testing
@testable import DeliaSpeechBench

@Test func aFailedSwapReadingFailsTheRun() throws {
    #expect(try swapUsed() > 0 || (try swapUsed()) == 0, "the real sysctl answers")
    #expect(throws: BenchError.self, "a failed sysctl is an error, never 0") {
        try swapUsed { _, _ in -1 }
    }
    #expect(throws: BenchError.self, "a short answer is an error too") {
        try swapUsed { _, size in
            size.pointee = 0
            return 0
        }
    }
}

@Test func anUnknownEngineIsRefused() throws {
    let config = try SpeechConfig(json: Data(#"{"threads": 4, "minDecodeSeconds": 0.25, "lastWordSeconds": 0.25, "cut": {"quietWindowSeconds": 0.1, "searchSeconds": 8}, "chinese": {"set": "c", "frameSeconds": 0.02, "pauseSeconds": 0.3, "quietShare": 0.1, "quietLevel": 0.004, "sure": 0.8, "minSeconds": 0.4, "marginSeconds": 0.1, "minLetters": 2, "lettersPerSecond": 2.5}, "engines": {"mac": {"parakeet": {"version": "v3", "maxChunkSeconds": 14.96, "minDecodeSeconds": 0.3}, "parakeetVariants": {"v3": {"set": "p"}}, "gigaam": {"set": "g", "maxChunkSeconds": 20}}}}"#.utf8))
    let manifest = try ModelManifest(json: Data("[]".utf8))
    #expect(throws: BenchError.self) { try load("whisper", modelsDir: URL(filePath: "/tmp"), config: config, manifest: manifest) }
}

// spec: speech R2 R3 R4 R7 R9 R10
import DeliaAudio
import DeliaCore

private struct Fixture {
    let root: URL
    var manifest: URL { root.appending(path: "manifest.json") }
    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
    func item(_ id: String, _ language: String, _ reference: String, samples: [Int16] = [1, 2, 3, 4, 5]) throws -> [String: Any] {
        try reference.write(to: root.appending(path: "\(id).txt"), atomically: true, encoding: .utf8)
        var data = Data()
        func ascii(_ s: String) { data.append(contentsOf: s.utf8) }
        func u16(_ n: UInt16) { data.append(UInt8(n & 255)); data.append(UInt8(n >> 8)) }
        func u32(_ n: UInt32) { u16(UInt16(n & 65535)); u16(UInt16(n >> 16)) }
        ascii("RIFF"); u32(UInt32(36 + 2 * samples.count)); ascii("WAVEfmt "); u32(16)
        u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16); ascii("data"); u32(UInt32(2 * samples.count))
        for sample in samples { u16(UInt16(bitPattern: sample)) }
        try data.write(to: root.appending(path: "\(id).wav"))
        return ["id": id, "language": language, "title": id, "sourceUrl": "https://example.org/source",
                "license": "CC0-1.0", "attribution": "test", "startSeconds": 0,
                "endSeconds": seconds(samples.count), "speakers": 1, "referenceKind": "verbatim",
                "words": 999, "seconds": seconds(samples.count)]
    }
    func save(_ rows: [[String: Any]]) throws {
        try JSONSerialization.data(withJSONObject: ["items": rows]).write(to: manifest)
    }
}

private actor FakeBenchEngine: SpeechEngine {
    nonisolated let chunkPlan = ChunkPlan(maxSamples: 4, quietWindow: 1, search: 2)
    var calls: [(samples: [Float], offset: Double)] = []
    var answers: [String?]
    init(_ answers: [String?]) { self.answers = answers }
    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        calls.append((samples, offset))
        guard !answers.isEmpty, let text = answers.removeFirst() else { return nil }
        return text.split(separator: " ").map { TimedWord(text: String($0), start: offset, end: offset) }
    }
}

@Test func everyMeetingUsesDeliasExactChunksAndEveryReferenceIsScored() async throws {
    let f = try Fixture(); defer { f.remove() }
    let pcm: [Int16] = [6, 5, 4, 3, 2, 1, 9]
    try f.save([f.item("a", "en", "one two", samples: pcm), f.item("b", "es", "tres", samples: [0, 0])])
    let set = try MeetingSet.load(f.manifest)
    let engine = FakeBenchEngine(["one", "two", "extra"])
    let scores = try await scoreMeetings(set, engine: engine, checkPriority: {}).scores
    let expected = planChunks(pcm.map { Float($0) / 32768 }, plan: engine.chunkPlan).filter { !$0.silent }
    let calls = await engine.calls
    #expect(calls.count == expected.count)
    for (call, chunk) in zip(calls, expected) {
        #expect(call.offset == seconds(chunk.offset))
        #expect(call.samples == pcm[chunk.offset..<chunk.offset + chunk.count].map { Float($0) / 32768 })
    }
    #expect(scores.items.map(\.id) == ["a", "b"])
    #expect(scores.items[0].manifest.words == 999)
    #expect(scores.items[0].referenceWords == 2)
    #expect(scores.items[1].wordErrors == 1, "silence is scored as deletion, not omitted")
}

@Test func languageRatesAreWordWeightedAndTheThreeLanguagesHaveEqualWeight() throws {
    let f = try Fixture(); defer { f.remove() }
    try f.save([f.item("a", "en", "one"), f.item("b", "en", "one two three"),
                f.item("c", "es", "tres"), f.item("d", "ru", "ёж"),
                f.item("e", "de", "ja"), f.item("f", "fr", "oui")])
    let set = try MeetingSet.load(f.manifest)
    let scores = try scoreTexts(set, texts: ["a": "bad", "b": "one two three", "c": "bad", "d": "ЕЖ!", "e": "", "f": ""])
    #expect(scores.languages["en"]?.wer == 0.25)
    #expect(scores.languages["ru"]?.wer == 0)
    #expect(scores.languages.count == 5)
    #expect(scores.threeLanguageMean == (0.25 + 1.0) / 3)
    #expect(scores.wordWeightedWER == 4.0 / 8)
}

@Test func unicodeScoringUsesTheSharedNormalizerExactly() throws {
    let f = try Fixture(); defer { f.remove() }
    try f.save([f.item("a", "ru", "Ёж, 42! café e\u{301}")])
    let expected = normalizedWords("Ёж, 42! café e\u{301}")
    let actual = normalizedWords("еж 42 CAFÉ é")
    let scores = try scoreTexts(MeetingSet.load(f.manifest), texts: ["a": "еж 42 CAFÉ é"])
    #expect(scores.items[0].wordErrors == wordDistance(expected, actual))
    #expect(scores.items[0].referenceWords == expected.count)
}

@Test func malformedMeetingInputsAreRefusedBeforeDecoding() throws {
    let f = try Fixture(); defer { f.remove() }
    let valid = try f.item("a", "en", "one")
    try f.save([])
    #expect(throws: (any Error).self) { try MeetingSet.load(f.manifest) }
    try f.save([valid, valid])
    #expect(throws: (any Error).self) { try MeetingSet.load(f.manifest) }
    for (key, value) in [("id", "../escape"), ("id", "C:\\escape"), ("id", "a.part"), ("language", "english"),
                         ("title", ""), ("sourceUrl", ""), ("license", ""), ("attribution", ""), ("referenceKind", "")] {
        var bad = valid; bad[key] = value; try f.save([bad])
        #expect(throws: (any Error).self) { try MeetingSet.load(f.manifest) }
    }
    for key in valid.keys {
        var bad = valid; bad.removeValue(forKey: key); try f.save([bad])
        #expect(throws: (any Error).self) { try MeetingSet.load(f.manifest) }
    }
    for (key, value) in [("seconds", 1.0), ("speakers", 0.0), ("words", -1.0), ("startSeconds", -1.0)] {
        var bad = valid; bad[key] = value; try f.save([bad])
        #expect(throws: (any Error).self) { try MeetingSet.load(f.manifest) }
    }
    try f.save([valid])
    try "---".write(to: f.root.appending(path: "a.txt"), atomically: true, encoding: .utf8)
    #expect(throws: (any Error).self) { try MeetingSet.load(f.manifest) }
    try "one".write(to: f.root.appending(path: "a.txt"), atomically: true, encoding: .utf8)
    let wav = f.root.appending(path: "a.wav")
    let original = try Data(contentsOf: wav)
    for index in [0, 8, 12, 16, 20, 22, 24, 28, 32, 34, 36, 40] {
        var bad = original; bad[index] ^= 1; try bad.write(to: wav)
        #expect(throws: (any Error).self) { try MeetingSet.load(f.manifest) }
    }
    try original.dropLast().write(to: wav)
    #expect(throws: (any Error).self) { try MeetingSet.load(f.manifest) }
    try FileManager.default.removeItem(at: wav)
    #expect(throws: (any Error).self) { try MeetingSet.load(f.manifest) }
    try original.write(to: wav)
    try FileManager.default.removeItem(at: f.root.appending(path: "a.txt"))
    #expect(throws: (any Error).self) { try MeetingSet.load(f.manifest) }
}

@Test func failedDecodeLeavesNoOutput() async throws {
    let f = try Fixture(); defer { f.remove() }
    try f.save([f.item("a", "ru", "one")])
    let output = f.root.appending(path: "result.json")
    await #expect(throws: (any Error).self) {
        let scores = try await scoreMeetings(MeetingSet.load(f.manifest), engine: FakeBenchEngine([nil]), checkPriority: {}).scores
        try writeResult(try jsonObject(scores), output: output)
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
    try Data("keep".utf8).write(to: output)
    #expect(throws: (any Error).self) { try writeResult([:], output: output) }
    #expect(try String(contentsOf: output, encoding: .utf8) == "keep")
}

@Test func rawArgumentsRefuseIncompatibleModesAndRelativePaths() throws {
    let base = ["parakeet-coreml", "transcribe", "/models", "/checkout", "/out", "--manifest", "/manifest"]
    _ = try BenchArguments(base)
    for extra in [["--hour"], ["--reference", "/text"], ["--energy-ready", "/ready"], ["--variant", "bogus"],
                  ["--manifest", "/another"], ["--export-chunks", "/jobs"], ["--hypotheses", "/h"]] {
        #expect(throws: BenchError.self) { try BenchArguments(base + extra) }
    }
    for mode in ["load", "placement"] {
        var bad = base; bad[1] = mode
        #expect(throws: BenchError.self) { try BenchArguments(bad) }
    }
    for index in [2, 3, 4, 6] {
        var bad = base; bad[index] = "relative"
        #expect(throws: BenchError.self) { try BenchArguments(bad) }
    }
    let reference = ["gigaam-reference"] + base.dropFirst()
    _ = try BenchArguments(reference + ["--export-chunks", "/jobs"])
    #expect(throws: BenchError.self) { try BenchArguments(reference) }
    #expect(throws: BenchError.self) { try BenchArguments(reference + ["--export-chunks", "/jobs", "--hypotheses", "/h"]) }
    #expect(throws: BenchError.self) { try BenchArguments(reference + ["--hypotheses", "/h", "--variant", "v3"]) }
}

// spec: speech R1
@Test func referencePinsMustBeSingleMatchingStableVersions() throws {
    let f = try Fixture(); defer { f.remove() }
    let config = f.root.appending(path: "speech.json")
    let file = f.root.appending(path: "gigaam-reference-requirements.txt")
    let package = "sherpa-onnx==1.2.3 --hash=sha256:00"
    let core = "sherpa-onnx-core==1.2.3 --hash=sha256:00"
    try "# pins\n\(core)\n\(package)\n".write(to: file, atomically: true, encoding: .utf8)
    #expect(try referenceWheelVersion(configURL: config) == "1.2.3")
    for lines in [[package], [core], [package, core, core], [package, core, "sherpa-onnx== 2.0.0"],
                  [package, "sherpa-onnx-core==1.2.4"], ["sherpa-onnx== 1.2.3", core],
                  ["sherpa-onnx==1.2.3rc1", core], ["sherpa-onnx==", core]] {
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: BenchError.self) { try referenceWheelVersion(configURL: config) }
    }
}

@Test func exportedReferenceChunksUseTheGigaamPlanAndRetainTheLastPartialChunk() throws {
    let f = try Fixture(); defer { f.remove() }
    let pcm = [Int16](repeating: 321, count: 400001)
    try f.save([f.item("ru-a", "ru", "ёж", samples: pcm), f.item("ru-silent", "ru", "тишина", samples: [0, 0]),
                f.item("en-a", "en", "one")])
    let configURL = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../../../shared/config/speech.json").standardizedFileURL
    let config = try SpeechConfig(json: Data(contentsOf: configURL))
    let set = try MeetingSet.load(f.manifest)
    let jobsURL = f.root.appending(path: "jobs.json")
    let jobs = try exportChunks(set, config: config, configURL: configURL, checkout: f.root, jobsURL: jobsURL, testedSHA: String(repeating: "a", count: 40))
    #expect(jobs.items.map(\.id) == ["ru-a", "ru-silent"])
    #expect(jobs.items[1].chunks.isEmpty)
    let expected = planChunks(pcm.map { Float($0) / 32768 }, plan: config.chunkPlan(.gigaam))
    #expect(jobs.items[0].chunks.count == expected.count)
    for (chunk, planned) in zip(jobs.items[0].chunks, expected) {
        #expect(chunk.offset == planned.offset)
        #expect(chunk.samples == planned.count)
        #expect(chunk.minDecodeSamples == config.minDecodeSamples(.gigaam))
        #expect(try strictWavSamples(URL(filePath: chunk.wav)) == planned.count)
        #expect(try fileSHA256(URL(filePath: chunk.wav)) == chunk.sha256)
    }
    #expect(jobs.items[0].chunks.last!.samples < config.chunkPlan(.gigaam).maxSamples)
    let version = try referenceWheelVersion(configURL: configURL)
    let hypotheses: [String: Any] = ["jobs": jobsURL.path, "jobsSha256": try fileSHA256(jobsURL),
        "manifestSha256": jobs.manifestSha256, "inputHashes": jobs.inputHashes, "speechConfigSha256": jobs.speechConfigSha256,
        "testedSHA": jobs.testedSHA, "modelSet": "gigaam-v3-e2e-rnnt", "wheelVersion": version, "coreWheelVersion": version,
        "items": jobs.items.map { item in
            ["id": item.id, "text": item.chunks.map { $0.sequence == 0 ? "еж" : "" }.joined(separator: " "), "chunks": item.chunks.map { chunk in
                ["sequence": chunk.sequence, "offset": chunk.offset, "samples": chunk.samples,
                 "minDecodeSamples": chunk.minDecodeSamples, "sha256": chunk.sha256, "status": "ok", "text": chunk.sequence == 0 ? "еж" : ""] as [String: Any]
            }] as [String: Any]
        }]
    let path = f.root.appending(path: "hypotheses.json")
    func score(_ value: [String: Any]) throws -> MeetingScores {
        try JSONSerialization.data(withJSONObject: value).write(to: path)
        return try scoreHypotheses(set, hypothesesURL: path, configURL: configURL)
    }
    #expect(try score(hypotheses).items.count == 2)
    for key in ["jobsSha256", "manifestSha256", "speechConfigSha256", "testedSHA", "wheelVersion", "coreWheelVersion"] {
        var bad = hypotheses; bad[key] = "wrong"
        #expect(throws: (any Error).self) { try score(bad) }
    }
    let items = hypotheses["items"] as! [[String: Any]]
    for badItems in [Array(items.dropLast()), items + [items[0]], items + [["id": "extra", "text": "", "chunks": []]]] {
        var bad = hypotheses; bad["items"] = badItems
        #expect(throws: (any Error).self) { try score(bad) }
    }
    var failedItems = items
    var chunks = failedItems[0]["chunks"] as! [[String: Any]]
    chunks[0]["status"] = "failed"; failedItems[0]["chunks"] = chunks
    var bad = hypotheses; bad["items"] = failedItems
    #expect(throws: (any Error).self) { try score(bad) }
}

// spec: speech R8
@Test func energyReadyFollowsFlushAndAcknowledgementPrecedesAtomicOutput() throws {
    let f = try Fixture(); defer { f.remove() }
    let output = f.root.appending(path: "result.json"), ready = f.root.appending(path: "ready")
    var flushed = false
    try writeResult(["complete": true], output: output, energyReady: ready, flush: { data in
        #expect(!FileManager.default.fileExists(atPath: ready.path))
        #expect(!data.isEmpty); flushed = true
    }, acknowledge: {
        #expect(flushed)
        #expect(FileManager.default.fileExists(atPath: ready.path))
        #expect(!FileManager.default.fileExists(atPath: output.path))
        return "sampled"
    })
    #expect(FileManager.default.fileExists(atPath: output.path))
    try FileManager.default.removeItem(at: output)
    for answer: String? in [nil, "wrong"] {
        try FileManager.default.removeItem(at: ready)
        #expect(throws: BenchError.self) {
            try writeResult([:], output: output, energyReady: ready, flush: { _ in }, acknowledge: { answer })
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }
}

// A subprocess runs the same tested helper, without a model, special bench CLI, or root sampler.
// spec: speech R8
@Test func energyHandshakeChild() throws {
    guard let directory = ProcessInfo.processInfo.environment["DELIA_TEST_HANDSHAKE_DIRECTORY"] else { return }
    let root = URL(filePath: directory)
    do {
        try writeResult(["complete": true], output: root.appending(path: "result.json"), energyReady: root.appending(path: "ready"))
        exit(0)
    } catch { exit(1) }
}

// waitUntilExit can wait for the exit to reach the run loop of the thread that called run(), which nothing
// spins once an await has moved this test to another thread; isRunning needs no run loop.
private func awaitExit(_ child: Process) { while child.isRunning { usleep(10_000) } }

// spec: speech R8
@Test func energyProcessStaysAliveUntilAcknowledgedAndRejectsEOF() async throws {
    for acknowledgement: String? in ["sampled\n", "wrong\n", nil] {
        let f = try Fixture(); defer { f.remove() }
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(filePath: CommandLine.arguments[0])
        let bundleIndex = try #require(CommandLine.arguments.firstIndex(of: "--test-bundle-path"))
        child.arguments = ["--test-bundle-path", CommandLine.arguments[bundleIndex + 1],
                           "--testing-library", "swift-testing", "--filter", "energyHandshakeChild"]
        var environment = ProcessInfo.processInfo.environment
        environment["DELIA_TEST_HANDSHAKE_DIRECTORY"] = f.root.path
        child.environment = environment
        child.standardInput = input; child.standardOutput = output; child.standardError = FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning { child.terminate(); awaitExit(child) } }
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
        let ready = f.root.appending(path: "ready"), result = f.root.appending(path: "result.json")
        for _ in 0..<500 {
            if FileManager.default.fileExists(atPath: ready.path) || !child.isRunning { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(FileManager.default.fileExists(atPath: ready.path))
        try await Task.sleep(for: .milliseconds(100))
        #expect(child.isRunning, "the result is ready but the terminal sample has not been acknowledged")
        #expect(!FileManager.default.fileExists(atPath: result.path))
        if let acknowledgement { try input.fileHandleForWriting.write(contentsOf: Data(acknowledgement.utf8)) }
        try input.fileHandleForWriting.close()
        for _ in 0..<500 {
            if !child.isRunning { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!child.isRunning)
        if child.isRunning { child.terminate() }
        awaitExit(child)
        #expect(child.terminationStatus == (acknowledgement == "sampled\n" ? 0 : 1))
        #expect(FileManager.default.fileExists(atPath: result.path) == (acknowledgement == "sampled\n"))
        let flushed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(flushed.contains("\"complete\" : true"))
        try output.fileHandleForReading.close()
    }
}

// spec: speech R8
@Test func handshakePathsCannotAliasTheFinalArtifact() throws {
    let f = try Fixture(); defer { f.remove() }
    let output = f.root.appending(path: "result.json")
    let alias = f.root.appending(path: "../\(f.root.lastPathComponent)/result.json")
    #expect(throws: BenchError.self) {
        try writeResult([:], output: output, energyReady: alias, flush: { _ in }, acknowledge: { "wrong" })
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
}

// spec: speech R6 R8
@Test func failedCPUReadingLeavesNoMeasurement() async throws {
    #expect(try cpuSeconds() >= 0)
    #expect(try cpuSeconds(read: { usage in
        usage.pointee.ru_utime.tv_sec = 2
        usage.pointee.ru_stime.tv_usec = 500_000
        return 0
    }) == 2.5)
    let f = try Fixture(); defer { f.remove() }
    try f.save([f.item("a", "en", "one")])
    // Fail both the reading before transcription and the reading after it.
    for failedRead in 1...2 {
        var readings = 0
        let output = f.root.appending(path: "result.json")
        var flushed = false
        await #expect(throws: BenchError.self) {
            let measured = try await scoreMeetings(MeetingSet.load(f.manifest), engine: FakeBenchEngine(["one", ""]),
                checkPriority: {}, cpu: {
                    readings += 1
                    return try cpuSeconds(read: { _ in readings == failedRead ? -1 : 0 })
                })
            try writeResult(try jsonObject(measured.scores), output: output, flush: { _ in flushed = true })
        }
        #expect(!flushed)
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }
}

@Test func meetingDecodeTimingExcludesScoring() async throws {
    let f = try Fixture(); defer { f.remove() }
    try f.save([f.item("a", "en", "one"), f.item("b", "es", "two")])
    var wall = 0.0, cpu = 0.0
    let measured = try await scoreMeetings(MeetingSet.load(f.manifest), engine: FakeBenchEngine(["one", "", "two", ""]),
        checkPriority: {}, wall: { wall += 2; return wall }, cpu: { cpu += 3; return cpu },
        score: { set, texts in
            // Deterministic slow scorer: advance both clocks, including normalization/scoring work.
            wall += 1000; cpu += 1000
            return try scoreTexts(set, texts: texts)
        })
    #expect(wall >= 1000 && cpu >= 1000, "the slow scorer ran")
    #expect(measured.decodeSeconds == 4, "only the two transcription intervals")
    #expect(measured.decodeCpuSeconds == 6, "no scoring or JSON CPU time")
    #expect(measured.scores.items.count == 2)
}

@Test func externalBenchErrorsUseCodesWithoutTheirDescriptions() {
    let privateText = "synthetic transcript and reference sentinel"
    let external = NSError(domain: "com.apple.CoreML", code: 42, userInfo: [NSLocalizedDescriptionKey: privateText])
    #expect(benchDiagnostic(external) == "delia-speech-bench: com.apple.CoreML code=42\n")
    #expect(!benchDiagnostic(SpeechError.loadFailed(privateText)).contains(privateText))
    #expect(benchDiagnostic(BenchError(description: "every path is absolute: relative.wav"))
        == "delia-speech-bench: every path is absolute: relative.wav\n")
}

// spec: speech R2 R6 R8
@Test func singleFileBenchRejectsStereoAndWrongRateBeforeLoading() throws {
    let package = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let checkout = package.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let bench = package.appending(path: ".build/debug/delia-speech-bench")
    for (channels, rate) in [(UInt16(2), UInt32(16000)), (UInt16(1), UInt32(48000)), (UInt16(2), UInt32(48000))] {
        let f = try Fixture(); defer { f.remove() }
        _ = try f.item("input", "en", "one")
        let wav = f.root.appending(path: "input.wav"), output = f.root.appending(path: "result.json")
        var header = Data(try Data(contentsOf: wav).prefix(44))
        func u16(_ offset: Int, _ n: UInt16) { header[offset] = UInt8(n & 255); header[offset + 1] = UInt8(n >> 8) }
        func u32(_ offset: Int, _ n: UInt32) { u16(offset, UInt16(n & 65535)); u16(offset + 2, UInt16(n >> 16)) }
        let bytes = 600 * rate * UInt32(channels) * 2
        u32(4, bytes + 36); u16(22, channels); u32(24, rate)
        u32(28, rate * UInt32(channels) * 2); u16(32, channels * 2); u32(40, bytes)
        try header.write(to: wav)
        let file = try FileHandle(forWritingTo: wav)
        try file.truncate(atOffset: UInt64(bytes) + 44); try file.close()
        for hour in [false, true] {
            let child = Process(), errors = Pipe()
            child.executableURL = bench
            child.arguments = ["parakeet-coreml", "transcribe", wav.path, f.root.appending(path: "missing-models").path,
                               checkout.path, output.path] + (hour ? ["--hour"] : [])
            child.standardOutput = FileHandle.nullDevice; child.standardError = errors
            try child.run()
            let diagnostic = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            child.waitUntilExit()
            #expect(child.terminationStatus == 1)
            #expect(diagnostic.contains("complete canonical 16 kHz mono PCM16"), "format must precede model loading and the hour check: \(diagnostic)")
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }
}
