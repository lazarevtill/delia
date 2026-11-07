// The Mac `speech` module (Mac design 4): one interface over Parakeet on Core ML and GigaAM through sherpa-onnx,
// and a recording transcribed chunk by chunk (docs/specs/speech.md R3, R4, R5, R6).

import DeliaCore
import Foundation

/// A speech engine. Each holds its loaded model and decodes one chunk at a time.
public protocol SpeechEngine: Sendable {
    /// R2: how a recording is cut into the chunks this engine takes at once.
    var chunkPlan: ChunkPlan { get }
    /// The words of one chunk of 16 kHz mono audio that starts `offset` seconds into the recording, padded to the
    /// engine's floor (R4) and timed on the recording (R5). `nil` when the engine gives no result.
    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]?
}

public enum SpeechError: Error, Equatable {
    /// A file of the set is missing, or not a regular file of its manifest size: `model-missing`. Holds the set.
    case modelMissing(String)
    /// The engine could not be created: `decode-failed`. Holds the reason.
    case loadFailed(String)
}

/// Every chunk of `samples` decoded in order, the silent ones skipped (R3). `nil` if any chunk fails: a failed chunk
/// never becomes a complete transcript.
public func transcribe(_ samples: [Float], with engine: some SpeechEngine) async -> [TimedWord]? {
    // A slice reads whole, so the read never throws.
    try! await transcribe(total: samples.count, with: engine) { offset, count in Array(samples[offset..<offset + count]) }
}

/// The same over a reader, so a long recording is never held whole: `read(offset, count)` gives that stretch of the
/// recording, as `readWav(_:offset:count:)` does. A read that comes back short while planning throws
/// `ShortReadError`; one that comes back short when the chunk is read again for decoding, as from a WAV that shrank
/// meanwhile, gives `nil`, never a shorter transcript.
public func transcribe(
    total: Int, with engine: some SpeechEngine, read: (_ offset: Int, _ count: Int) throws -> [Float]
) async throws -> [TimedWord]? {
    var words: [TimedWord] = []
    for chunk in try planChunks(total: total, plan: engine.chunkPlan, read: read) where !chunk.silent {
        let part = try read(chunk.offset, chunk.count)
        guard part.count == chunk.count, let more = await engine.decode(part, at: seconds(chunk.offset)) else {
            return nil
        }
        words += more
    }
    return words
}

/// Decodes near-silence once at the engine's configured floor, passed as `SpeechConfig.minDecodeSamples(_:)`, so
/// its first real chunk finds it ready (Mac design 4). A first decode that gives no result is `loadFailed`.
public func warmUp(_ engine: some SpeechEngine, minDecodeSamples: Int) async throws(SpeechError) {
    guard await engine.decode([Float](repeating: 0.001, count: minDecodeSamples), at: 0) != nil else {
        throw .loadFailed("the first decode gave no result")
    }
}

/// R6: `modelsDir/<set>` when every file of the set in the manifest is a regular file of its manifest size, else
/// `modelMissing`. A set with no rows is missing too.
package func setDir(_ modelsDir: URL, set: String, manifest: ModelManifest) throws(SpeechError) -> URL {
    let dir = modelsDir.appending(path: set, directoryHint: .isDirectory)
    let files = manifest.files(of: set)
    guard !files.isEmpty else { throw .modelMissing(set) }
    for file in files {
        let path = dir.appending(path: file.path).path(percentEncoded: false)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
            attributes[.type] as? FileAttributeType == .typeRegular,
            (attributes[.size] as? NSNumber)?.intValue == file.size
        else {
            throw .modelMissing(set)
        }
    }
    return dir
}
