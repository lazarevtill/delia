// The cut, the chunks, the words and the word comparison (docs/specs/speech.md R2 to R5, R7), on the same cases
// as the Rust tests in apps/windows/crates/delia-core and delia-speech.

import DeliaCore
import Foundation
import Testing

private let rate = sampleRate

/// The chunk plan of `shared/config/speech.json`: a 0.1 s window searched over the last 8 s.
private func plan(maxSeconds: Double) -> ChunkPlan {
    ChunkPlan(maxSamples: Int(maxSeconds * Double(rate)), quietWindow: rate / 10, search: rate * 8)
}

private func tone(_ seconds: Double) -> [Float] {
    (0..<Int(Double(rate) * seconds)).map { i in
        Float(sin(2 * Double.pi * 300 * Double(i) / Double(rate))) * 0.5
    }
}

/// Speech-like noise whose loudness changes every 0.37 s, so every cut lands somewhere different.
private func noise(_ count: Int) -> [Float] {
    var seed: UInt32 = 20_261_102
    return (0..<count).map { i in
        seed = seed &* 1_664_525 &+ 1_013_904_223
        let level = 0.05 + Float((i / (rate * 37 / 100)) % 7) * 0.05
        return Float(seed >> 8) / Float(1 << 24) * 2 * level - level
    }
}

private func close(_ a: Double, _ b: Double) -> Bool {
    abs(a - b) < 1e-6
}

// spec: speech R2
@Test func theCutFallsInTheMiddleOfTheQuietestWindowOfTheSearch() {
    var part = [Float](repeating: 0.5, count: 100)
    part.replaceSubrange(70..<80, with: [Float](repeating: 0, count: 10))
    #expect(quietest(part, window: 10, search: 40) == 75)
    // A quiet window before the search span does not count.
    var early = [Float](repeating: 0.5, count: 100)
    early.replaceSubrange(10..<20, with: [Float](repeating: 0, count: 10))
    #expect(quietest(early, window: 10, search: 40) == 65, "the first of equally loud windows")
    #expect(quietest([0.5, 0.5, 0.5], window: 10, search: 40) == 3, "no window fits")
}

// spec: speech R2
@Test func longAudioIsCutInTheQuiet() {
    var samples = tone(25)
    samples += [Float](repeating: 0, count: rate)  // a pause from 25 s to 26 s
    samples += tone(20)
    let parts = planChunks(samples, plan: plan(maxSeconds: 28))
    #expect(parts.count == 2)
    let cut = Double(parts[1].offset) / Double(rate)
    #expect((25.0...26.0).contains(cut), "cut at \(cut)")
    #expect(parts.map(\.count).reduce(0, +) == samples.count)
    #expect(planChunks(Array(samples[..<1000]), plan: plan(maxSeconds: 28)) == [Chunk(offset: 0, count: 1000, silent: false)])
}

// spec: speech R2
@Test func chunksCoverTheAudioExactly() {
    let samples = noise(rate * 100)
    // The Rust cases, then the Mac's 14.96 s.
    for maxSeconds in [28.0, 20.0, 15.0, 14.96] {
        let parts = planChunks(samples, plan: plan(maxSeconds: maxSeconds))
        #expect(parts.count >= Int((100 / maxSeconds).rounded(.up)))
        var next = 0
        for part in parts {
            #expect(part.offset == next, "no gap and no overlap at \(maxSeconds) s")
            #expect(part.count > 0 && part.count <= Int(maxSeconds * Double(rate)), "\(part.count) samples at \(maxSeconds) s")
            next = part.offset + part.count
        }
        #expect(next == samples.count)
    }
    #expect(planChunks([], plan: plan(maxSeconds: 28)).isEmpty)
    #expect(planChunks(Array(samples[..<(rate * 28)]), plan: plan(maxSeconds: 28)) == [Chunk(offset: 0, count: rate * 28, silent: false)])
}

// spec: speech R2 R3
@Test func chunksPlannedThroughAReaderMatchAndReadOneChunkAtATime() throws {
    var samples = noise(rate * 100)
    samples.replaceSubrange(rate * 30..<rate * 90, with: [Float](repeating: 0, count: rate * 60))
    // The Rust cases are the Windows engines, 28 s and 20 s; the Mac's Parakeet is 14.96 s.
    for maxSeconds in [28.0, 20.0, 14.96] {
        let most = Int(maxSeconds * Double(rate))
        var reads: [Int] = []
        let planned = try planChunks(total: samples.count, plan: plan(maxSeconds: maxSeconds)) { offset, count in
            reads.append(count)
            return Array(samples[offset..<offset + count])
        }
        #expect(planned == planChunks(samples, plan: plan(maxSeconds: maxSeconds)))
        #expect(planned.contains { $0.silent })
        #expect(reads.allSatisfy { $0 <= most }, "\(reads)")
    }
    // A read that comes back short, as from a WAV that shrank, is an error and not a shorter plan: the Rust case
    // with Windows' Parakeet at 28 s, then the Mac's 14.96 s.
    let short = #expect(throws: ShortReadError.self) {
        try planChunks(total: samples.count, plan: plan(maxSeconds: 28)) { offset, count in
            Array(samples[offset..<offset + count / 2])
        }
    }
    #expect(short?.offset == 0 && short?.wanted == 448_000 && short?.got == 224_000, "\(String(describing: short))")
    let shortMac = #expect(throws: ShortReadError.self) {
        try planChunks(total: samples.count, plan: plan(maxSeconds: 14.96)) { offset, count in
            Array(samples[offset..<offset + count / 2])
        }
    }
    #expect(shortMac?.wanted == 239_360 && shortMac?.got == 119_680, "\(String(describing: shortMac))")
}

// spec: speech R3
@Test func onlyExactDigitalSilenceIsSilent() {
    var samples = [Float](repeating: 0, count: rate * 80)
    // Quiet audio at the very end must still reach the recognizer.
    let tail = samples.count - rate
    samples.replaceSubrange(tail..., with: [Float](repeating: 0.00001, count: rate))
    // The Rust case is Windows' Parakeet, 28 s; the Mac's is 14.96 s.
    for maxSeconds in [28.0, 14.96] {
        let chunks = planChunks(samples, plan: plan(maxSeconds: maxSeconds))
        #expect(chunks.count >= 3)
        let last = chunks[chunks.count - 1]
        #expect(chunks.dropLast().allSatisfy { $0.silent }, "\(chunks)")
        #expect(!last.silent)
        #expect(last.offset < tail && last.offset + last.count == samples.count)
    }
    #expect(planChunks([0, 0.00001, 0], plan: plan(maxSeconds: 28)) == [Chunk(offset: 0, count: 3, silent: false)])
    #expect(planChunks([0, -0.0, 0], plan: plan(maxSeconds: 28)) == [Chunk(offset: 0, count: 3, silent: true)])
}

// spec: speech R4
@Test func aShortFinalStretchIsPaddedNotDropped() {
    // The quietest window sits just before the end, so the cut leaves a 0.15 s tail.
    var samples = [Float](repeating: 0.1, count: rate * 28 + rate / 10)
    samples.replaceSubrange(rate * 28 - rate / 10..<rate * 28, with: [Float](repeating: 0, count: rate / 10))
    let chunks = planChunks(samples, plan: plan(maxSeconds: 28))
    #expect(chunks.count == 2)
    let tail = chunks[1]
    #expect(!tail.silent && tail.count < rate / 4, "\(tail)")
    let audio = Array(samples[tail.offset..<tail.offset + tail.count])
    let input = padded(audio, to: rate / 4)
    #expect(input.count == rate / 4)
    #expect(Array(input[..<audio.count]) == audio)
    #expect(input[audio.count...].allSatisfy { $0 == 0 })
    let long = [Float](repeating: 0.1, count: rate)
    #expect(padded(long, to: rate / 4) == long)
}

// spec: speech R5
@Test func tokensMakeWordsWithTheirTimes() {
    var words = wordsFromTokens(
        [" Ne", " vous", " dem", "ande", "z", " pas", "."], times: [0, 0.16, 0.32, 0.4, 0.56, 0.72, 0.8],
        offset: 10, length: 2, lastWord: 0.25)
    #expect(words.map(\.text) == ["Ne", "vous", "demandez", "pas."])
    let starts = [10.0, 10.16, 10.32, 10.72]
    let ends = [10.16, 10.32, 10.72, 11.05]  // each word ends where the next starts; the last 0.25 s after its token
    for (w, (start, end)) in zip(words, zip(starts, ends)) {
        #expect(close(w.start, start) && close(w.end, end), "\(w)")
    }

    // The last word ends within the chunk; `▁` starts a word like a space, also when it stands alone.
    words = wordsFromTokens(["▁It", "▁", "5", "▁wor", "ld"], times: [0, 0.32, 0.4, 0.56, 0.8], offset: 3, length: 0.9, lastWord: 0.25)
    #expect(words.map(\.text) == ["It", "5", "world"])
    #expect(close(words[0].end, 3.25) && close(words[1].start, 3.32) && close(words[1].end, 3.56))
    #expect(close(words[2].start, 3.56) && close(words[2].end, 3.9), "\(words[2])")

    // A bare space at the end starts no word: the word before it is the last word.
    words = wordsFromTokens([" a", " "], times: [0, 0.5], offset: 0, length: 2, lastWord: 0.25)
    #expect(words.count == 1)
    #expect(close(words[0].end, 0.25), "\(words)")

    #expect(wordsFromTokens([], times: [], offset: 0, length: 1, lastWord: 0.25).isEmpty)
}

// spec: speech R5: `shared/fixtures/words/tokens.json`: a pause after a word is none of it, and `<unk>` is no text
@Test func tokensReplayEveryFixtureCase() throws {
    struct Word: Decodable, Equatable {
        let text: String, start: Double, end: Double
        init(from decoder: any Decoder) throws {
            var list = try decoder.unkeyedContainer()
            text = try list.decode(String.self); start = try list.decode(Double.self); end = try list.decode(Double.self)
        }
    }
    struct Case: Decodable { let name: String, tokens: [String], times: [Double], offset, length, tail: Double, words: [Word] }
    struct Fixture: Decodable { let rules: [String], cases: [Case] }
    let url = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared/fixtures/words/tokens.json")
    let shape = Shape.object(["rules": .list(.string), "cases": .list(.object([
        "name": .string, "tokens": .list(.string), "times": .list(.number), "offset": .number, "length": .number, "tail": .number, "words": .list(.list(.any)),
    ]))])
    let fixture = try JSONDecoder().decode(Fixture.self, from: shaped(Data(contentsOf: url), shape, "tokens.json"))
    #expect(fixture.rules == ["R5"] && !fixture.cases.isEmpty)
    for c in fixture.cases {
        let words = wordsFromTokens(c.tokens, times: c.times, offset: c.offset, length: c.length, lastWord: c.tail)
        #expect(words.map(\.text) == c.words.map(\.text), "\(c.name)")
        #expect(zip(words, c.words).allSatisfy { close($0.start, $1.start) && close($0.end, $1.end) }, "\(c.name): \(words)")
    }
}

// spec: speech R5
@Test func emptyWordsDoNotEndThePreviousWord() {
    let words = wordsFromTokens(["▁a", "▁", "▁b"], times: [0, 0.2, 0.4], offset: 0, length: 1, lastWord: 0.25)
    #expect(words.map(\.text) == ["a", "b"])
    #expect(words.map(\.start) == [0, 0.4])
    #expect(words.map(\.end) == [0.25, 0.65])
}

// spec: speech R5
@Test func aTokenInThePaddingIsClampedToTheRealAudio() {
    // A 0.1 s tail chunk at 14.96 s, padded to 0.3 s for the model, whose one token the model places at 0.24 s:
    // the word lies inside the real audio, which ends at 15.06 s.
    let words = wordsFromTokens(["▁yes"], times: [0.24], offset: 14.96, length: 0.1, lastWord: 0.25)
    #expect(words.count == 1)
    #expect(close(words[0].start, 15.06) && close(words[0].end, 15.06), "\(words)")
    // A token before the chunk, a negative time, is clamped to its start.
    let early = wordsFromTokens(["▁a", "▁b"], times: [-0.5, 0.05], offset: 10, length: 0.1, lastWord: 0.25)
    #expect(close(early[0].start, 10) && close(early[0].end, 10.05) && close(early[1].end, 10.1), "\(early)")
}

// spec: speech R5
@Test func tokensAreTrimmedAndComparedByScalar() {
    // A combining mark right after the marker stays in the piece, as the Rust keeps it after trimming the char.
    let words = wordsFromTokens(["▁e", "\u{301}", "▁x"], times: [0, 0.1, 0.2], offset: 0, length: 1, lastWord: 0.25)
    #expect(words.map(\.text) == ["e\u{301}", "x"])
    // Canonically equal strings with different scalars are two different words, as bytes differ in Rust.
    #expect(wordDistance(["é"], ["e\u{301}"]) == 1)
    #expect(wordDistance(["é"], ["é"]) == 0)
}

// spec: speech R7
@Test func normalizedWordsFollowTheSpike() {
    #expect(normalizedWords("Ёлка, DON'T—stop!") == ["елка", "don", "t", "stop"])
    #expect(normalizedWords("  Twenty-1 \n") == ["twenty", "1"])
    #expect(normalizedWords(" .,— ").isEmpty)
}

// spec: speech R7
@Test func wordDistanceCountsEdits() {
    func words(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }
    #expect(wordDistance(words("a b c"), words("a b c")) == 0)
    #expect(wordDistance(words("a b c"), words("a x c")) == 1)
    #expect(wordDistance(words("a b c"), words("a c")) == 1)
    #expect(wordDistance(words("a b c"), words("a b b c d")) == 2)
    #expect(wordDistance(words("a b c"), []) == 3)
    #expect(wordDistance([], words("a b")) == 2)
    #expect(wordDistance(words("the cat sat"), words("cat sat the")) == 2)
}
