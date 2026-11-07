// Long audio cut into the chunks a model takes at once (docs/specs/speech.md R2), the chunks of digital silence
// (R3), and a short chunk padded for the model (R4). The audio is read one chunk's worth at a time through a
// closure, so a long recording is never held whole.

/// A stretch of the recording, in samples. `silent` when every sample is exactly 0.0.
public struct Chunk: Equatable, Sendable {
    public let offset: Int
    public let count: Int
    public let silent: Bool

    public init(offset: Int, count: Int, silent: Bool) {
        self.offset = offset
        self.count = count
        self.silent = silent
    }
}

/// How chunks are cut: at most `maxSamples` each, at the middle of the quietest `quietWindow`-sample window in the
/// last `search` samples before the limit (R2).
public struct ChunkPlan: Equatable, Sendable {
    public let maxSamples: Int
    public let quietWindow: Int
    public let search: Int

    public init(maxSamples: Int, quietWindow: Int, search: Int) {
        self.maxSamples = maxSamples
        self.quietWindow = quietWindow
        self.search = search
    }
}

/// A read that came back short, as from a WAV that shrank.
public struct ShortReadError: Error, Equatable {
    public let offset: Int
    public let wanted: Int
    public let got: Int
}

/// R2, R3: the chunks of `total` samples that `read(offset, count)` gives, each read once, with the silent ones
/// marked. A read that comes back short is an error, not a shorter plan.
public func planChunks(
    total: Int, plan: ChunkPlan, read: (_ offset: Int, _ count: Int) throws -> [Float]
) throws -> [Chunk] {
    let maxSamples = max(plan.maxSamples, 1)
    var out: [Chunk] = []
    var start = 0
    while start < total {
        let want = min(maxSamples, total - start)
        let part = try read(start, want)
        guard part.count == want else {
            throw ShortReadError(offset: start, wanted: want, got: part.count)
        }
        let count = total - start <= maxSamples
            ? want
            : quietest(part, window: plan.quietWindow, search: plan.search)
        // Only exact digital silence: a threshold would also drop quiet speech.
        out.append(Chunk(offset: start, count: count, silent: part[..<count].allSatisfy { $0 == 0 }))
        start += count
    }
    return out
}

/// R2, R3: the chunks of `samples`, held whole.
public func planChunks(_ samples: [Float], plan: ChunkPlan) -> [Chunk] {
    // A slice reads whole, so the read never throws.
    try! planChunks(total: samples.count, plan: plan) { offset, count in Array(samples[offset..<offset + count]) }
}

/// R4: a chunk shorter than `minSamples`, padded with digital silence to that length. A few samples would abort
/// the process inside the model, which needs at least one feature frame.
public func padded(_ chunk: [Float], to minSamples: Int) -> [Float] {
    chunk.count >= minSamples ? chunk : chunk + [Float](repeating: 0, count: minSamples - chunk.count)
}
