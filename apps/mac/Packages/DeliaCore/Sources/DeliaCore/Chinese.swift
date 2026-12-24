// The stretches of a chunk that are Chinese (docs/specs/speech.md R13). Parakeet has no Chinese and writes such a stretch as
// words of a European language it is unsure of, or as nothing; SenseVoice reads each of those again and says what language it
// is. This file holds the rule; DeliaSpeech runs the two models.
import Foundation

/// `chinese` of `shared/config/speech.json` (R13).
public struct ChineseRules: Decodable, Sendable {
    public let set: String
    public let frameSeconds: Double, pauseSeconds: Double
    public let quietShare: Float, quietLevel: Float, sure: Float
    public let minSeconds: Double, marginSeconds: Double
    public let minLetters: Int
    public let lettersPerSecond: Double
}

/// What a model read in a piece of audio: its text, the language it says it is, and its tokens with their times in the piece
/// and, where the model tells them, the probability of each.
public struct SpeechReading: Sendable, Equatable {
    public var language: String, text: String, tokens: [String], times: [Double], confidence: [Float]
    public init(language: String = "", text: String = "", tokens: [String], times: [Double], confidence: [Float] = []) {
        self.language = language; self.text = text; self.tokens = tokens; self.times = times; self.confidence = confidence
    }
}

/// R13: the stretches of sound of `chunk`, in samples, between pauses longer than `pauseSeconds`. A frame of `frameSeconds` is
/// sound when its level is over `quietShare` of the chunk's loud level, its 95th percentile, and over `quietLevel`.
public func soundStretches(_ chunk: [Float], _ rules: ChineseRules) -> [Range<Int>] {
    let frame = samples(rules.frameSeconds)
    let levels = stride(from: 0, to: chunk.count, by: frame).map { start in
        let part = chunk[start..<min(start + frame, chunk.count)]
        return (part.reduce(Float(0)) { $0 + $1 * $1 } / Float(part.count)).squareRoot()
    }
    guard !levels.isEmpty else { return [] }
    let quiet = max(levels.sorted()[levels.count * 95 / 100] * rules.quietShare, rules.quietLevel), pause = samples(rules.pauseSeconds)
    var out: [Range<Int>] = []
    for (i, level) in levels.enumerated() where level > quiet {
        let start = i * frame, end = min(start + frame, chunk.count)
        if let last = out.last, start - last.upperBound <= pause { out[out.count - 1] = last.lowerBound..<end } else { out.append(start..<end) }
    }
    return out
}

/// R13: the stretch each token is said in: the one nearest to its time, or the one of the token before it when it goes on that
/// token's word, so no word is ever split.
private func stretchOfTokens(_ reading: SpeechReading, _ stretches: [Range<Int>]) -> [Int] {
    var out: [Int] = []
    for (i, token) in reading.tokens.enumerated() {
        if let before = out.last, token.unicodeScalars.first != " ", token.unicodeScalars.first != "▁" { out.append(before); continue }
        let at = samples(max(i < reading.times.count ? reading.times[i] : 0, 0))
        func away(_ s: Range<Int>) -> Int { max(s.lowerBound - at, at - s.upperBound, 0) }
        out.append(stretches.indices.min { away(stretches[$0]) < away(stretches[$1]) } ?? 0)
    }
    return out
}

/// A part of a chunk to read again: its samples, and which of the engine's tokens are in it.
public struct UnsurePart: Sendable, Equatable {
    public let range: Range<Int>, tokens: [Int]
}

/// R13: the parts of a chunk of `length` samples the engine is unsure of, neighbouring stretches as one, each with
/// `marginSeconds` around it and at least `minSeconds` of sound: a stretch it gave no token for, or whose tokens' mean
/// log-probability is under that of `sure`. With no probabilities at all, only the stretches without a token.
public func unsureParts(length: Int, stretches: [Range<Int>], reading: SpeechReading, _ rules: ChineseRules) -> [UnsurePart] {
    let at = stretchOfTokens(reading, stretches)
    var runs: [(stretches: Range<Int>, sound: Int)] = []
    for (k, stretch) in stretches.enumerated() {
        let own = at.indices.filter { at[$0] == k }, known = own.filter { $0 < reading.confidence.count }.map { log(reading.confidence[$0]) }
        if !own.isEmpty, known.isEmpty || known.reduce(0, +) / Float(known.count) >= log(rules.sure) { continue }
        if let last = runs.last, last.stretches.upperBound == k {
            runs[runs.count - 1] = (last.stretches.lowerBound..<k + 1, last.sound + stretch.count)
        } else { runs.append((k..<k + 1, stretch.count)) }
    }
    let margin = samples(rules.marginSeconds)
    return runs.filter { $0.sound >= samples(rules.minSeconds) }.map { run in
        let from = stretches[run.stretches.lowerBound].lowerBound, to = stretches[run.stretches.upperBound - 1].upperBound
        return UnsurePart(range: max(from - margin, 0)..<min(to + margin, length), tokens: at.indices.filter { run.stretches.contains(at[$0]) })
    }
}

/// R13: whether what SenseVoice read in `length` samples is Chinese: it says Mandarin or Cantonese, and wrote at least
/// `minLetters` Chinese characters, `lettersPerSecond` or more, as speech does and a noise does not.
public func isChinese(_ reading: SpeechReading, length: Int, _ rules: ChineseRules) -> Bool {
    let letters = reading.text.unicodeScalars.count(where: isCJK)
    return ["<|zh|>", "<|yue|>"].contains(reading.language) && letters >= rules.minLetters
        && Double(letters) >= rules.lettersPerSecond * seconds(length)
}

/// R13: the words of a chunk, `reading` being the engine's, timed from `offset` seconds (R5): each part the engine is unsure of
/// that `readAgain` finds to be Chinese has those words in place of the engine's.
public func wordsWithChinese(_ reading: SpeechReading, chunk: [Float], offset: Double, lastWord: Double, _ rules: ChineseRules,
                             readAgain: ([Float]) async -> SpeechReading?) async -> [TimedWord] {
    var chinese: [TimedWord] = [], replaced: Set<Int> = []
    for part in unsureParts(length: chunk.count, stretches: soundStretches(chunk, rules), reading: reading, rules) {
        guard let again = await readAgain(Array(chunk[part.range])), isChinese(again, length: part.range.count, rules) else { continue }
        chinese += wordsFromTokens(again.tokens, times: again.times, offset: offset + seconds(part.range.lowerBound),
                                   length: seconds(part.range.count), lastWord: lastWord)
        replaced.formUnion(part.tokens)
    }
    let kept = reading.tokens.indices.filter { !replaced.contains($0) }
    let own = wordsFromTokens(kept.map { reading.tokens[$0] }, times: kept.map { $0 < reading.times.count ? reading.times[$0] : 0 },
                              offset: offset, length: seconds(chunk.count), lastWord: lastWord)
    guard !chinese.isEmpty else { return own }
    // Stable, as Rust's sort is: words that start together stay the engine's first.
    return (own + chinese).enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
}
