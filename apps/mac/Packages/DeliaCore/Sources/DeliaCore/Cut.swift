// Where a stretch of speech is cut so that both pieces decode: in the middle of its quietest window
// (docs/specs/speech.md R2, docs/specs/recording.md R34). A cut in the middle of a word can leave the recognizer
// with no words for a whole piece.

/// The middle of the quietest `window`-sample window in the last `search` samples of `part`, stepping half a window
/// at a time; the first of equally quiet windows wins. `part.count` when no window fits. `window` is at least 2, so
/// the cut always falls after the start of `part`.
public func quietest(_ part: [Float], window: Int, search: Int) -> Int {
    let window = max(window, 2)
    let limit = part.count
    var best = limit
    var bestEnergy = Double.greatestFiniteMagnitude
    var at = limit - min(search, limit)
    while at + window <= limit {
        var energy = 0.0
        for s in part[at..<at + window] {
            energy += Double(s) * Double(s)
        }
        if energy < bestEnergy {
            bestEnergy = energy
            best = at + window / 2
        }
        at += window / 2
    }
    return best
}
