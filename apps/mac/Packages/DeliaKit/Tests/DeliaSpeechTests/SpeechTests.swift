// The Mac speech module without models: the config, the manifest, the thread cap, a set that is not present and the
// transcription of a recording through a fake engine (docs/specs/speech.md R1, R2, R3, R4, R6, R8).

import DeliaCore
import FluidAudio
import Foundation
import Testing
@testable import DeliaSpeech

/// The checkout: this file is `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift`.
let checkout = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }

/// `shared/config/speech.json` of the checkout.
func speechConfig() throws -> SpeechConfig {
    try SpeechConfig(json: Data(contentsOf: checkout.appending(path: "shared/config/speech.json")))
}

/// `shared/config/models-mac.json` of the checkout.
func modelManifest() throws -> ModelManifest {
    try ModelManifest(json: Data(contentsOf: checkout.appending(path: "shared/config/models-mac.json")))
}

/// Both supported version mappings, independent of the model set retained in the repository.
private func configWithBothParakeetVariants() throws -> SpeechConfig {
    try SpeechConfig(json: Data(#"{"threads": 4, "minDecodeSeconds": 0.25, "lastWordSeconds": 0.25, "cut": {"quietWindowSeconds": 0.1, "searchSeconds": 8}, "chinese": {"set": "c", "frameSeconds": 0.02, "pauseSeconds": 0.3, "quietShare": 0.1, "quietLevel": 0.004, "sure": 0.8, "minSeconds": 0.4, "marginSeconds": 0.1, "minLetters": 2, "lettersPerSecond": 2.5}, "engines": {"mac": {"parakeet": {"version": "v3", "maxChunkSeconds": 14.96, "minDecodeSeconds": 0.3}, "parakeetVariants": {"v3": {"set": "parakeet-tdt-0.6b-v3-coreml"}, "ultra": {"set": "parakeet-ultra-coreml"}}, "gigaam": {"set": "gigaam-v3-e2e-rnnt", "maxChunkSeconds": 20}}}}"#.utf8))
}

func tempDir(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "delia-speech-\(getpid())-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Writes every file of `set` under `dir` with its manifest size, as empty space: `truncate` costs no write.
func writeSet(_ set: String, in dir: URL, manifest: ModelManifest) throws {
    for file in manifest.files(of: set) {
        let url = dir.appending(path: set).appending(path: file.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        guard truncate(url.path(percentEncoded: false), off_t(file.size)) == 0 else { throw POSIXError(.EIO) }
    }
}

// spec: speech R2 R4 R8
@Test func theConfigReadsTheMacEngineKeys() throws {
    let synthetic = try configWithBothParakeetVariants()
    #expect(synthetic.parakeetVariant?.version == "v3" && synthetic.parakeetVariant?.set == "parakeet-tdt-0.6b-v3-coreml")
    #expect(synthetic.withParakeet(version: "ultra").parakeetVariant?.set == "parakeet-ultra-coreml")
    #expect(synthetic.withParakeet(version: "v2").parakeetVariant == nil)

    let config = try speechConfig()
    let retained = try #require(config.parakeetVariant)
    #expect(config.engines.mac.parakeetVariants.count == 1, "only the selected variant is retained")
    #expect(config.engines.mac.parakeet.version == retained.version)
    #expect(synthetic.withParakeet(version: retained.version).parakeetVariant?.set == retained.set)
    #expect(config.engine(.gigaam).set == "gigaam-v3-e2e-rnnt")
    // FluidAudio's input window is 15 s; 14.96 s is 187 encoder frames of 1280 samples, avoiding its chunker.
    #expect(config.chunkPlan(.parakeet).maxSamples == 239_360)
    #expect(config.chunkPlan(.gigaam).maxSamples == 320_000)
    #expect(config.chunkPlan(.parakeet).quietWindow == 1_600 && config.chunkPlan(.parakeet).search == 128_000)
    #expect(config.minDecodeSamples(.parakeet) == 4_800, "FluidAudio rejects audio under 0.3 s")
    #expect(config.minDecodeSamples(.gigaam) == 4_000, "the shared minDecodeSeconds")
    #expect(config.threads == 4)
    #expect(config.lastWordSeconds == 0.25)
    #expect(config.engine(.gigaam).set == "gigaam-v3-e2e-rnnt" && config.engine(.gigaam).version == nil)
}

/// The Parakeet variant comes from the config: only `v3` and `ultra` are FluidAudio versions, and the version must
/// name a variant with a set.
// spec: speech R1
@Test func theParakeetVariantComesFromTheConfig() throws {
    let config = try configWithBothParakeetVariants()
    #expect(try ParakeetEngine.variant(config.withParakeet(version: "v3")) == (.v3, "parakeet-tdt-0.6b-v3-coreml"))
    #expect(try ParakeetEngine.variant(config.withParakeet(version: "ultra")) == (.ultra, "parakeet-ultra-coreml"))
    #expect(throws: SpeechError.loadFailed("engines.mac.parakeet.version names no entry of engines.mac.parakeetVariants")) {
        try ParakeetEngine.variant(config.withParakeet(version: "v2"))
    }
}

// spec: speech R1
@Test func threadsAreCappedByTheCpu() {
    #expect(threads(configured: 4, available: 8) == 4)
    #expect(threads(configured: 4, available: 2) == 2)
    #expect(threads(configured: 0, available: 2) == 1)
    #expect(threads(configured: 4, available: 0) == 1)
}

/// Every file each engine loads is a row, or a folder of rows, of `shared/config/models-mac.json`, under its set, and
/// every row of the set is one the engine loads.
// spec: speech R6
@Test func theEngineFilesAreInTheModelManifest() throws {
    let manifest = try modelManifest()
    let config = try speechConfig()
    let retained = try #require(config.parakeetVariant)
    struct Row: Decodable { let name: String }
    let rows = try JSONDecoder().decode([Row].self, from: Data(contentsOf: checkout.appending(path: "shared/config/models-mac.json")))
    #expect(!rows.isEmpty)
    let optional = try fastSpeakerRules()
    try optional.validate(manifest: manifest)
    #expect(manifest.files(of: optional.set).count == 6)
    let allowed = Set([retained.set, "diarizer-pyannote3-campplus", optional.set])
    #expect(Set(rows.map { String($0.name.prefix { $0 != "/" }) }) == allowed)
    struct Setup: Decodable {
        struct Step: Decodable { let set: String }
        let steps: [Step]
    }
    let plan = try JSONDecoder().decode(Setup.self, from: Data(contentsOf: checkout.appending(path: "shared/config/model-steps-mac.json")))
    #expect(Set(plan.steps.map(\.set)) == allowed.subtracting([optional.set]), "setup must never request the optional speaker set")
    #expect(manifest.files(of: "diarizer-pyannote3-campplus").count == 2)
    // The Windows diarizer's two files, copied from shared/config/models.json.
    struct Pinned: Decodable, Equatable { let name: String, sha256: String, size: Int }
    let pinned = try JSONDecoder().decode([Pinned].self, from: Data(contentsOf: checkout.appending(path: "shared/config/models-mac.json")))
    #expect(pinned.filter { $0.name.hasPrefix("diarizer-pyannote3-campplus/") } == [
        Pinned(name: "diarizer-pyannote3-campplus/segmentation.int8.onnx", sha256: "d582f4b4c6b48205de7e0643c57df0df5615a3c176189be3fc461e9d18827b5d", size: 1_540_506),
        Pinned(name: "diarizer-pyannote3-campplus/embedding.onnx", sha256: "aa3cfc16963a10586a9393f5035d6d6b57e98d358b347f80c2a30bf4f00ceba2", size: 28_281_164),
    ])
    for (version, variant) in config.engines.mac.parakeetVariants {
        let parakeet = manifest.files(of: variant.set).map(\.path)
        #expect(parakeet.count == (version == "v3" ? 21 : 18), "\(version) has \(parakeet.count) rows")
        for file in ParakeetEngine.files {
            #expect(parakeet.contains { $0 == file || $0.hasPrefix(file + "/") }, "\(version): \(file) has no row")
        }
        for path in parakeet {
            #expect(ParakeetEngine.files.contains { path == $0 || path.hasPrefix($0 + "/") }, "\(path) is a row the engine never loads")
        }
    }
    #expect(manifest.files(of: "no-such-set").isEmpty)
}

// spec: speech R6
@Test func aSetIsPresentOnlyWithEveryFileAtItsManifestSize() throws {
    let tmp = try tempDir("present")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let manifest = try modelManifest()
    let config = try speechConfig()
    let set = try #require(config.parakeetVariant?.set)
    #expect(throws: SpeechError.modelMissing(set), "an empty folder") {
        try setDir(tmp, set: set, manifest: manifest)
    }
    try writeSet(set, in: tmp, manifest: manifest)
    #expect(try setDir(tmp, set: set, manifest: manifest).lastPathComponent == set)
    // A missing nested file.
    let weights = tmp.appending(path: set).appending(path: "Encoder.mlmodelc/weights/weight.bin")
    try FileManager.default.removeItem(at: weights)
    #expect(throws: SpeechError.modelMissing(set), "a missing nested file") { try setDir(tmp, set: set, manifest: manifest) }
    // The wrong size.
    try Data("x".utf8).write(to: weights)
    #expect(throws: SpeechError.modelMissing(set), "a wrong size") { try setDir(tmp, set: set, manifest: manifest) }
    // A folder in place of a file.
    try FileManager.default.removeItem(at: weights)
    try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
    #expect(throws: SpeechError.modelMissing(set), "a folder in place of a file") { try setDir(tmp, set: set, manifest: manifest) }
    #expect(throws: SpeechError.modelMissing("no-such-set"), "a set with no rows") {
        try setDir(tmp, set: "no-such-set", manifest: manifest)
    }
}

// spec: speech R6
@Test func missingModelIsModelMissing() throws {
    let tmp = try tempDir("missing")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let config = try speechConfig()
    let manifest = try modelManifest()
    let retained = try #require(config.parakeetVariant)
    #expect(throws: SpeechError.modelMissing(retained.set)) {
        try ParakeetEngine.load(modelsDir: tmp, config: config, manifest: manifest)
    }
    for (version, variant) in config.engines.mac.parakeetVariants {
        #expect(throws: SpeechError.modelMissing(variant.set)) {
            try ParakeetEngine.load(modelsDir: tmp, config: config.withParakeet(version: version), manifest: manifest)
        }
    }
}

/// FluidAudio's logger is silenced before any FluidAudio call, and stays so.
// spec: speech R1
@Test func fluidAudioLoggingIsSilenced() {
    ParakeetEngine.silenceFluidAudio()
    #expect(ParakeetEngine.fluidAudioIsSilenced)
}

/// A fresh process keeps other tests from initializing FluidAudio before these concurrent callers.
// spec: speech R1
@Test func fluidAudioSetupIsReadyForConcurrentCallers() async {
    await #expect(processExitsWith: .success) {
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            ParakeetEngine.silenceFluidAudio()
            #expect(AppLogger.minimumLevel == .fault)
            #expect(!AppLogger.mirrorsToConsole)
            #expect(ModelHub.offlineMode)
        }
    }
}

private enum LoaderProbe: Error { case stop }

/// Observe the globals at the first dependency call in a fresh process, without loading a Core ML model.
// spec: speech R1 R6
@Test func fluidAudioIsSetUpBeforeTheLoaderCall() async {
    await #expect(processExitsWith: .success) {
        let tmp = try tempDir("loader-boundary")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let config = try speechConfig()
        let manifest = try modelManifest()
        let set = try #require(config.parakeetVariant?.set)
        let expectedVersion = try ParakeetEngine.variant(config).0
        try writeSet(set, in: tmp, manifest: manifest)
        var observed: (level: AppLogger.Level, mirrors: Bool, offline: Bool)?
        var calls = 0
        #expect(throws: SpeechError.self) {
            try ParakeetEngine.load(modelsDir: tmp, config: config, manifest: manifest, loadModels: { dir, version in
                observed = (AppLogger.minimumLevel, AppLogger.mirrorsToConsole, ModelHub.offlineMode)
                calls += 1
                #expect(dir == tmp.appending(path: set, directoryHint: .isDirectory))
                #expect(version == expectedVersion)
                throw LoaderProbe.stop
            })
        }
        #expect(calls == 1)
        let settings = try #require(observed)
        #expect(settings.level == .fault)
        #expect(!settings.mirrors)
        #expect(settings.offline)
    }
}

/// FluidAudio's recovery trims the tail, so its returned token times still start at the chunk's origin.
// spec: speech R5
@Test func parakeetReturnedTokenTimesKeepTheChunkOrigin() throws {
    let lastWord = try speechConfig().lastWordSeconds
    let recovered = [
        TokenTiming(token: "▁first", tokenId: 1, startTime: 0, endTime: 0.08, confidence: 1),
        TokenTiming(token: "▁last", tokenId: 2, startTime: 2.72, endTime: 2.8, confidence: 1),
    ]
    let words = ParakeetEngine.words(from: recovered, at: 10, length: 3.04, lastWord: lastWord)
    #expect(words == [
        TimedWord(text: "first", start: 10, end: 10 + lastWord),
        TimedWord(text: "last", start: 12.72, end: 12.72 + lastWord),
    ], "tail recovery adds no head offset; R5 uses returned starts and the recording offset once")
    let padded = [TokenTiming(token: "▁short", tokenId: 3, startTime: 0.24, endTime: 0.32, confidence: 1)]
    #expect(ParakeetEngine.words(from: padded, at: 10, length: 0.1, lastWord: lastWord) == [
        TimedWord(text: "short", start: 10.1, end: 10.1),
    ], "the real length bounds the word, even when inference saw padding")
}

/// An engine that answers from a closure and records where each chunk starts.
private struct FakeEngine: SpeechEngine {
    let chunkPlan: ChunkPlan
    let answer: @Sendable ([Float], Double) -> [TimedWord]?

    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        answer(samples, offset)
    }
}

// spec: speech R3
@Test func transcribeSkipsSilentChunksAndFailsOnAFailedChunk() async throws {
    // 2 s chunks: speech, silence, speech.
    var samples = [Float](repeating: 0.1, count: 32_000)
    samples += [Float](repeating: 0, count: 32_000)
    samples += [Float](repeating: 0.1, count: 16_000)
    // No search before the limit, so the chunks fall exactly at 2 s and 4 s.
    let plan = ChunkPlan(maxSamples: 32_000, quietWindow: 1_600, search: 0)
    let engine = FakeEngine(chunkPlan: plan) { chunk, offset in
        [TimedWord(text: "\(chunk.count)", start: offset, end: offset + Double(chunk.count) / 16_000)]
    }
    let words = await transcribe(samples, with: engine)
    #expect(words?.map(\.text) == ["32000", "16000"], "the silent chunk is never decoded")
    #expect(words?.map(\.start) == [0, 4])
    let failing = FakeEngine(chunkPlan: plan) { _, offset in offset == 0 ? [] : nil }
    #expect(await transcribe(samples, with: failing) == nil, "a failed chunk fails the whole transcription")
    #expect(await transcribe([], with: failing) == [])
    // Through a reader: the same words, the audio read one chunk at a time and never whole, a short read an error.
    var reads: [Int] = []
    let through = try await transcribe(total: samples.count, with: engine) { offset, count in
        reads.append(count)
        return Array(samples[offset..<offset + count])
    }
    #expect(through == words)
    #expect(reads.allSatisfy { $0 <= 32_000 } && reads.count >= 3, "\(reads)")
    await #expect(throws: ShortReadError.self) {
        try await transcribe(total: samples.count, with: engine) { offset, count in Array(samples[offset..<offset + count / 2]) }
    }
    // A read that is whole while planning but short when the chunk is read again for decoding: no transcript.
    var calls: [Int: Int] = [:]
    let shrinking = try await transcribe(total: samples.count, with: engine) { offset, count in
        calls[offset, default: 0] += 1
        return Array(samples[offset..<offset + (calls[offset] == 1 ? count : count / 2)])
    }
    #expect(shrinking == nil, "a recording that shrank between planning and decoding gives nil")
}

/// Records every warm-up decode without loading a model.
private actor WarmUpEngine: SpeechEngine {
    nonisolated let chunkPlan: ChunkPlan
    private(set) var calls: [(count: Int, offset: Double)] = []

    init(chunkPlan: ChunkPlan) {
        self.chunkPlan = chunkPlan
    }

    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        calls.append((samples.count, offset))
        return []
    }
}

// spec: speech R3 R4
@Test func warmUpFailsWhenTheFirstDecodeGivesNoResult() async throws {
    let config = try speechConfig()
    let minDecodeSeconds = try #require(config.engine(.parakeet).minDecodeSeconds)
    let plan = ChunkPlan(maxSamples: 32_000, quietWindow: 1_600, search: 0)
    let ready = WarmUpEngine(chunkPlan: plan)
    await #expect(throws: Never.self) { try await warmUp(ready, minDecodeSamples: config.minDecodeSamples(.parakeet)) }
    let calls = await ready.calls
    #expect(calls.count == 1)
    let call = try #require(calls.first)
    #expect(call.count == Int(minDecodeSeconds * 16_000))
    #expect(call.count == 4_800)
    #expect(call.offset == 0)
    let broken = FakeEngine(chunkPlan: plan) { _, _ in nil }
    await #expect(throws: SpeechError.loadFailed("the first decode gave no result")) {
        try await warmUp(broken, minDecodeSamples: config.minDecodeSamples(.parakeet))
    }
}

// spec: speech R13: with no set, or a damaged one, the model that reads Chinese answers nothing, so the engine's words stay;
// sherpa-onnx, which ends the process on a damaged file, never opens one
@Test func theModelThatReadsChineseAnswersNothingWithoutItsVerifiedSet() async throws {
    let models = try tempDir("chinese")
    defer { try? FileManager.default.removeItem(at: models) }
    let config = try speechConfig(), set = config.chinese.set
    let shared = try ModelManifest(json: Data(contentsOf: checkout.appending(path: "shared/config/models.json")))
    #expect(shared.files(of: set).map(\.path) == ["model.int8.onnx", "tokens.txt"], "the files the engine opens")
    let sound = [Float](repeating: 0.1, count: 16_000)
    #expect(await SenseVoice(modelsDir: models, config: config, manifest: shared).read(sound) == nil, "not installed yet")

    let rows = shared.files(of: set).map { #"{"name": "\#(set)/\#($0.path)", "size": 3, "sha256": "\#($0.sha256)"}"# }
    let small = try ModelManifest(json: Data("[\(rows.joined(separator: ","))]".utf8))
    try writeSet(set, in: models, manifest: small)
    let damaged = SenseVoice(modelsDir: models, config: config, manifest: small)
    #expect(await damaged.read(sound) == nil, "right sizes, wrong bytes")
    #expect(await damaged.read(sound) == nil, "and it stays so")
}
