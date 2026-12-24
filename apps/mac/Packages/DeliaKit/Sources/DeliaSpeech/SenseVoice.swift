// SenseVoice Small through sherpa-onnx on the CPU, which reads the Chinese in a call (docs/specs/speech.md R13): the Windows
// app's set and settings, over the sherpa-onnx library the Mac diarizer already links.

import DeliaCore
import Foundation
import SherpaDiarizationC
import os

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "speech")

/// Loaded at the first part of a chunk that needs it, so a call with no Chinese never loads it, and freed with the engine
/// that asks it.
public actor SenseVoice {
    /// sherpa-onnx's recognizer, freed with its last reference.
    private final class Recognizer {
        let pointer: OpaquePointer
        init(_ pointer: OpaquePointer) { self.pointer = pointer }
        deinit { SherpaOnnxDestroyOfflineRecognizer(pointer) }
    }
    private enum State { case notLoaded, loaded(Recognizer), failed }

    private let modelsDir: URL, manifest: ModelManifest, set: String, cpuThreads: Int, minDecodeSamples: Int
    private var state = State.notLoaded

    /// `manifest` is `shared/config/models.json`, whose rows name the set `chinese.set`.
    public init(modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) {
        self.modelsDir = modelsDir
        self.manifest = manifest
        set = config.chinese.set
        cpuThreads = threads(configured: config.threads, available: ProcessInfo.processInfo.activeProcessorCount)
        minDecodeSamples = samples(config.minDecodeSeconds)
    }

    /// What it reads in `audio`, 16 kHz mono; nil while its set is not installed, or when it does not load, which is logged
    /// once and leaves the engine's own words.
    func read(_ audio: [Float]) -> SpeechReading? {
        if case .notLoaded = state {
            guard (try? setDir(modelsDir, set: set, manifest: manifest)) != nil else { return nil }
            do { state = .loaded(try load()) } catch {
                log.error("could not load the model that reads Chinese")
                state = .failed
            }
        }
        guard case .loaded(let recognizer) = state, let stream = SherpaOnnxCreateOfflineStream(recognizer.pointer) else { return nil }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        padded(audio, to: minDecodeSamples).withUnsafeBufferPointer {
            SherpaOnnxAcceptWaveformOffline(stream, Int32(sampleRate), $0.baseAddress, Int32($0.count))
        }
        SherpaOnnxDecodeOfflineStream(recognizer.pointer, stream)
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { return nil }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
        let read = result.pointee, count = Int(read.count)
        func text(_ c: UnsafePointer<CChar>?) -> String { c.map { String(cString: $0) } ?? "" }
        return SpeechReading(
            language: text(read.lang), text: text(read.text),
            tokens: read.tokens_arr.map { tokens in (0..<count).map { text(tokens[$0]) } } ?? [],
            times: read.timestamps.map { times in (0..<count).map { Double(times[$0]) } } ?? [])
    }

    /// The recognizer of the verified set, telling the language by itself and writing punctuation and digits.
    private func load() throws -> Recognizer {
        let dir = try verifiedSetDir(modelsDir, set: set, manifest: manifest)
        return try dir.appending(path: "model.int8.onnx").path.withCString { model in
            try dir.appending(path: "tokens.txt").path.withCString { tokens in
                try "auto".withCString { language in
                    try "cpu".withCString { provider in
                        var c = SherpaOnnxOfflineRecognizerConfig()
                        c.model_config.sense_voice.model = model
                        c.model_config.sense_voice.language = language
                        c.model_config.sense_voice.use_itn = 1
                        c.model_config.tokens = tokens
                        c.model_config.num_threads = Int32(cpuThreads)
                        c.model_config.provider = provider
                        guard let pointer = SherpaOnnxCreateOfflineRecognizer(&c) else { throw ModelAvailabilityError.loadFailed(set) }
                        return Recognizer(pointer)
                    }
                }
            }
        }
    }
}
