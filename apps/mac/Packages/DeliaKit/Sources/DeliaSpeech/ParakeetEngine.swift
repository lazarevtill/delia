// Parakeet TDT 0.6B v3 through FluidAudio's Core ML model (Mac design 4): one FluidAudio pass per chunk of at most
// `maxChunkSeconds`, so FluidAudio's own chunker and seam repair never run, and the words timed by R5 over the
// tokens' start times, never by FluidAudio's `buildWordTimings`.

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

    public nonisolated let chunkPlan: ChunkPlan
    private let minDecodeSamples: Int
    private let lastWord: Double
    private let manager: AsrManager

    /// FluidAudio's own logger writes model paths at info level to the unified log and, in Debug builds, to stderr.
    /// Delia keeps paths out of logs (Mac design 8), so before any FluidAudio call its logger is raised to `.fault`
    /// and its console mirror turned off. Delia's own error codes are logged as usual.
    public static func silenceFluidAudio() {
        AppLogger.minimumLevel = .fault
        AppLogger.mirrorsToConsole = false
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
    /// FluidAudio's hub offline, so FluidAudio never downloads.
    public static func load(modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) throws -> ParakeetEngine {
        let (version, set) = try variant(config)
        let dir = try setDir(modelsDir, set: set, manifest: manifest)
        silenceFluidAudio()
        ModelHub.offlineMode = true
        let models: AsrModels
        do {
            models = try AsrModels.loadLocal(from: dir, version: version, encoderPrecision: .int8)
        } catch {
            throw SpeechError.loadFailed("FluidAudio could not load the models from \(dir.path(percentEncoded: false)): \(error)")
        }
        return ParakeetEngine(
            manager: AsrManager(config: .default, models: models), chunkPlan: config.chunkPlan(.parakeet),
            minDecodeSamples: config.minDecodeSamples(.parakeet), lastWord: config.lastWordSeconds)
    }

    private init(manager: AsrManager, chunkPlan: ChunkPlan, minDecodeSamples: Int, lastWord: Double) {
        self.manager = manager
        self.chunkPlan = chunkPlan
        self.minDecodeSamples = minDecodeSamples
        self.lastWord = lastWord
    }

    public func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        guard samples.count <= chunkPlan.maxSamples else {
            // Longer audio would make FluidAudio cut it with its own chunker.
            log.error("a chunk is longer than one Parakeet pass")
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
        // The real length, not the padded one: no word starts or ends after the audio does.
        return wordsFromTokens(timings.map(\.token), times: timings.map(\.startTime), offset: offset, length: seconds(samples.count), lastWord: lastWord)
    }
}
