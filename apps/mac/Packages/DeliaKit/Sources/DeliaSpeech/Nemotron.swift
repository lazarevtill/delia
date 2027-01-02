// Optional local speaker labels (recording R33). The model tracks the same eight slots across inference
// windows. If it uses every slot, repeat the source with the regular engine, which has no fixed speaker count.
import DeliaCore
import FluidAudio
import Foundation

public struct NemotronSettings: Decodable, Sendable {
    public let set, preset: String
    let threshold: Float
    let minBurstFrames, minTurnFrames, gapFrames, paddingFrames: Int

    func configuration() throws -> Nemotron3Config {
        guard let model = Nemotron3Config.preset(named: preset),
              model.sampleRate == sampleRate, model.numSpeakers == UInt8.bitWidth,
              threshold > 0, threshold < 1, minBurstFrames > 0, minTurnFrames >= minBurstFrames,
              paddingFrames >= 0, gapFrames >= 0, paddingFrames <= gapFrames / 2 else {
            throw SpeechError.loadFailed("diarize-failed")
        }
        return model
    }

    /// A byte per 10 ms of audio, independent of how the reader divides the source.
    func append(_ values: [Float], frames: Int, to masks: inout [UInt8]) throws {
        try Task.checkCancellation()
        let width = UInt8.bitWidth
        guard values.count % width == 0, values.count / width == frames else { throw SpeechError.loadFailed("diarize-failed") }
        for frame in 0..<frames {
            var mask: UInt8 = 0
            for slot in 0..<width {
                let probability = values[frame * width + slot]
                guard (0...1).contains(probability) else { throw SpeechError.loadFailed("diarize-failed") }
                if probability > threshold { mask |= 1 << slot }
            }
            masks.append(mask)
        }
    }

    /// Return nil at capacity. A high slot number alone does not mean that all slots were used.
    func turns(_ masks: [UInt8], total: Int) throws -> [VoiceTurn]? {
        try Task.checkCancellation()
        let config = try configuration()
        let fps = Int((1 / config.outputFrameSeconds).rounded())
        // Match FluidAudio's centered mel frames, including the final padded window. A source ending
        // mid-hop can have two frames beyond the last whole hop. Never pad a truncated stream ourselves.
        let mel = AudioMelSpectrogram(preemph: 0)
        let (centered, overflow) = total.addingReportingOverflow(2 * (mel.nFFT / 2) - mel.winLength)
        guard total >= 0, !overflow, mel.hopLength == sampleRate / fps,
              masks.count == (total > 0 ? 1 + centered / mel.hopLength : 0) else {
            throw SpeechError.loadFailed("diarize-failed")
        }
        let duration = seconds(total)
        var result = [VoiceTurn](), people = 0
        for slot in 0..<config.numSpeakers {
            try Task.checkCancellation()
            let bit: UInt8 = 1 << slot
            var start: Int?, pending: Range<Int>?
            let before = result.count
            func emit(_ span: Range<Int>) {
                guard span.count >= minTurnFrames else { return }
                let from = Double(max(0, span.lowerBound - paddingFrames)) / Double(fps)
                let to = min(duration, (Double(span.upperBound) + Double(paddingFrames)) / Double(fps))
                if to > from { result.append(VoiceTurn(speaker: String(slot), start: from, end: to)) }
            }
            // Drop tiny bursts before bridging pauses in one voice. Other voices can overlap it.
            for frame in 0...masks.count {
                if frame < masks.count && masks[frame] & bit != 0 {
                    if start == nil { start = frame }
                } else if let first = start {
                    start = nil
                    guard frame - first >= minBurstFrames else { continue }
                    if let last = pending, first - last.upperBound <= gapFrames {
                        pending = last.lowerBound..<frame
                    } else {
                        if let last = pending { emit(last) }
                        pending = first..<frame
                    }
                }
            }
            if let last = pending { emit(last) }
            if result.count > before { people += 1 }
        }
        guard people < config.numSpeakers else { return nil }
        return result.sorted { $0.start < $1.start }
    }
}

/// Only a failed optional model retriggers the regular engine. Preserve reader, cancellation and print errors.
public enum NemotronError: Error { case unavailable }

extension NemotronSettings {
    /// The loader supports several formats. Only Delia's specific compiled bundle and supporting files may be used.
    public func validate(manifest: ModelManifest) throws {
        let config = try configuration()
        let paths = Set(manifest.files(of: set).map(\.path))
        let bundle = config.modelFileName + "/"
        let files = ["analytics/coremldata.bin", "coremldata.bin", "model.mil", "weights/weight.bin"]
        guard config.splitGraph, paths == ModelNames.Nemotron3.requiredAssets.union(files.map { bundle + $0 }) else {
            throw NemotronError.unavailable
        }
    }

    private func detect(using regular: SherpaDiarizationEngine, total: Int,
                        read: @Sendable (Int, Int) throws -> [Float]) async throws -> [VoiceTurn]? {
        let config = try configuration(), model: Nemotron3Models
        let step = samples(config.chunkSeconds)
        func input(_ offset: Int) throws -> [Float] {
            try Task.checkCancellation()
            let count = min(step, total - offset)
            let audio = try autoreleasepool { try read(offset, count) }
            guard audio.count == count else { throw SpeechError.loadFailed("audio-unreadable") }
            return audio
        }

        // Don't load a model for a silent source. Read each block once, keeping only the first non-silent
        // block. A silent prefix is replayed as zeros to keep the original time grid and encoder context.
        var first = 0, initial = try input(0)
        while initial.allSatisfy({ $0 == 0 }) {
            first += initial.count
            guard first < total else { try Task.checkCancellation(); return [] }
            initial = try input(first)
        }
        do {
            try validate(manifest: regular.manifest)
            let folder = try verifiedSetDir(regular.modelsDir, set: set, manifest: regular.manifest)
            try Task.checkCancellation()
            ParakeetEngine.silenceFluidAudio()
            model = try await Nemotron3Models.load(config: config, directory: folder, computeUnits: .all)
        } catch {
            try Task.checkCancellation()
            throw NemotronError.unavailable
        }
        try Task.checkCancellation()
        let engine = Nemotron3Diarizer(config: config, models: model)
        var masks = [UInt8]()
        func drain(_ finish: Bool) throws {
            try Task.checkCancellation()
            do {
                let frames = try finish ? engine.finishStream() : engine.processBufferedAudio()
                for result in frames {
                    guard result.numSpeakers == config.numSpeakers else { throw NemotronError.unavailable }
                    try append(result.probabilities, frames: result.frameCount, to: &masks)
                }
            } catch {
                try Task.checkCancellation()
                throw NemotronError.unavailable
            }
        }
        let silence = [Float](repeating: 0, count: first > 0 ? step : 0)
        for offset in stride(from: 0, to: total, by: step) {
            try Task.checkCancellation()
            try autoreleasepool {
                if offset < first { engine.appendAudio(silence) }
                else if offset == first { engine.appendAudio(initial) }
                else { engine.appendAudio(try input(offset)) }
                try drain(false)
            }
        }
        try autoreleasepool { try drain(true) }
        do { return try turns(masks, total: total) }
        catch {
            try Task.checkCancellation()
            throw NemotronError.unavailable
        }
    }

    /// Finish detection before the CAM++ pass. At capacity, the caller starts from the beginning with regular
    /// diarization, without reusing labels, prints or progress from this pass.
    @concurrent public func diarize(using regular: SherpaDiarizationEngine, total: Int,
                                    read: @Sendable (Int, Int) throws -> [Float],
                                    progress: @Sendable (Int, Int) async -> Void) async throws -> [VoiceTurn]? {
        try Task.checkCancellation()
        guard total >= 0 else { throw SpeechError.loadFailed("audio-unreadable") }
        let turns: [VoiceTurn]
        if seconds(total) < regular.parameters.minSeconds {
            turns = []
        } else {
            guard let detected = try await detect(using: regular, total: total, read: read) else { return nil }
            turns = detected
        }
        let result = try await regular.printed(turns, total: total, read: read, progress: progress)
        try Task.checkCancellation()
        await progress(total, total)
        try Task.checkCancellation()
        return result
    }
}
