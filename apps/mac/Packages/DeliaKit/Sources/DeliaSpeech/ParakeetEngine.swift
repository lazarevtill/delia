// Parakeet TDT 0.6B v3 through FluidAudio's Core ML model (Mac design 4): one transcribe call per chunk of at most
// `maxChunkSeconds`, avoiding FluidAudio's chunker and seam repair. FluidAudio 0.18.2 can retry a qualifying blank
// decode five times: encoderFull, preprocessorFull, trimmedTail, trimmedTail+encoderFull, trimmedTail+preprocessorFull.
// The last three silence the tail (0.2 s, rounded down to an encoder-frame boundary with a 2 s floor), never the
// head. R5 uses the returned attempt's token start times at the unchanged chunk origin, never `buildWordTimings`.

import DeliaCore
import FluidAudio
import Foundation
import os

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "speech")

public actor ParakeetEngine: SpeechEngine {
    /// The Core ML components and the vocabulary FluidAudio 0.18.2 loads for v3 with the `int8` encoder; each
    /// `.mlmodelc` is a folder whose files are rows of the manifest.
    public static let files = [
        "Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc", "parakeet_vocab.json",
    ]

    /// The most samples FluidAudio's Parakeet window takes at once (15 s); a longer chunk would go to its own chunker.
    public static let maxSamples = ASRConstants.maxModelSamples

    public nonisolated let chunkPlan: ChunkPlan
    private let minDecodeSamples: Int
    private let lastWord: Double
    private let manager: AsrManager
    /// R13: what reads Chinese, and when it is asked; none for the benches and the tests of the engine's own set.
    private let chinese: SenseVoice?
    private let chineseRules: ChineseRules

    /// Swift initializes this once, synchronously and thread-safely. These are Delia's only writes to FluidAudio's
    /// process-wide settings; its hub's backing storage is nonisolated(unsafe), so loaders must never rewrite it.
    private static let fluidAudioSetup: Void = {
        ModelHub.offlineMode = true
        AppLogger.minimumLevel = .fault
        AppLogger.mirrorsToConsole = false
    }()

    /// Initializes FluidAudio's offline hub and logger before any loader or decoder call. Its logger otherwise
    /// writes model paths at info level and mirrors to stderr in Debug builds (Mac design 8).
    public static func silenceFluidAudio() {
        _ = fluidAudioSetup
    }

    /// Whether FluidAudio's logger is silenced as `silenceFluidAudio` leaves it.
    public static var fluidAudioIsSilenced: Bool {
        AppLogger.minimumLevel == .fault && !AppLogger.mirrorsToConsole
    }

    /// The FluidAudio model version `engines.mac.parakeet.version` names: `v3` (parakeet-tdt-0.6b-v3, the 6-bit
    /// palettized encoder) or `ultra` (moondream's Parakeet Ultra, the int8-linear encoder). Both share the
    /// tokenizer, the 15 s window and the decoder and joint contract, so nothing else differs.
    static func variant(_ config: SpeechConfig) throws -> (version: AsrModelVersion, set: String) {
        guard let variant = config.parakeetVariant else {
            throw SpeechError.loadFailed("engines.mac.parakeet.version names no entry of engines.mac.parakeetVariants")
        }
        switch variant.version {
        case "v3": return (.v3, variant.set)
        case "ultra": return (.ultra, variant.set)
        default: throw SpeechError.loadFailed("engines.mac.parakeet.version must be v3 or ultra")
        }
    }

    /// Parakeet from `modelsDir/<set>/`, after the set's presence check (R6), loaded with `loadLocal` and
    /// FluidAudio's hub offline, so FluidAudio never downloads. With `chinese`, that model reads the Chinese in a call (R13).
    public static func load(modelsDir: URL, config: SpeechConfig, manifest: ModelManifest, chinese: SenseVoice? = nil) throws -> ParakeetEngine {
        try load(modelsDir: modelsDir, config: config, manifest: manifest, chinese: chinese, loadModels: { dir, version in
            try AsrModels.loadLocal(from: dir, version: version, encoderPrecision: .int8)
        })
    }

    /// The loader seam lets tests observe privacy settings at the dependency boundary without real models.
    static func load(
        modelsDir: URL, config: SpeechConfig, manifest: ModelManifest, chinese: SenseVoice? = nil,
        loadModels: (URL, AsrModelVersion) throws -> AsrModels
    ) throws -> ParakeetEngine {
        let (version, set) = try variant(config)
        let dir = try setDir(modelsDir, set: set, manifest: manifest)
        silenceFluidAudio()
        let models: AsrModels
        do {
            models = try loadModels(dir, version)
        } catch {
            throw SpeechError.loadFailed("FluidAudio could not load the models from \(dir.path(percentEncoded: false)): \(error)")
        }
        return ParakeetEngine(
            manager: AsrManager(config: .default, models: models), chunkPlan: config.chunkPlan(.parakeet),
            minDecodeSamples: config.minDecodeSamples(.parakeet), lastWord: config.lastWordSeconds,
            chinese: chinese, chineseRules: config.chinese)
    }

    private init(manager: AsrManager, chunkPlan: ChunkPlan, minDecodeSamples: Int, lastWord: Double, chinese: SenseVoice?, chineseRules: ChineseRules) {
        self.manager = manager
        self.chunkPlan = chunkPlan
        self.minDecodeSamples = minDecodeSamples
        self.lastWord = lastWord
        self.chinese = chinese
        self.chineseRules = chineseRules
    }

    public func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        guard samples.count <= chunkPlan.maxSamples else {
            // Longer audio would make FluidAudio cut it with its own chunker.
            log.error("a chunk exceeds the Parakeet length limit")
            return nil
        }
        // A fresh decoder state per chunk: each chunk stands alone, as it does on Windows.
        var state = TdtDecoderState.make()
        let result: ASRResult
        do {
            result = try await manager.transcribe(padded(samples, to: minDecodeSamples), decoderState: &state)
        } catch {
            log.error("Parakeet gave no result for a chunk")
            return nil
        }
        let timings = result.tokenTimings ?? []
        guard let chinese else { return Self.words(from: timings, at: offset, length: seconds(samples.count), lastWord: lastWord) }
        let reading = SpeechReading(tokens: timings.map(\.token), times: timings.map(\.startTime), confidence: timings.map(\.confidence))
        return await wordsWithChinese(reading, chunk: samples, offset: offset, lastWord: lastWord, chineseRules) { await chinese.read($0) }
    }

    /// Tail recovery preserves the input origin; no retry offset is added to the returned token times.
    static func words(from timings: [TokenTiming], at offset: Double, length: Double, lastWord: Double) -> [TimedWord] {
        // The real length, not the padded one: no word starts or ends after the audio does.
        wordsFromTokens(timings.map(\.token), times: timings.map(\.startTime), offset: offset, length: length, lastWord: lastWord)
    }
}
