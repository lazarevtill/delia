// The Chinese in a call (docs/specs/speech.md R5, R7, R13) on the cases both apps replay, with the settings the apps ship.

@testable import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")

private func rules() throws -> ChineseRules {
    struct Speech: Decodable { let chinese: ChineseRules }
    return try JSONDecoder().decode(Speech.self, from: Data(contentsOf: shared.appending(path: "config/speech.json"))).chinese
}

private struct Cases: Decodable {
    struct Stretches: Decodable { let name: String, sound: [[Double]], stretches: [[Double]] }
    struct Part: Decodable { let range: [Double], tokens: [Int] }
    struct Unsure: Decodable {
        let name: String, length: Double, stretches: [[Double]], tokens: [String], times: [Double], confidence: [Float], unsure: [Part]
    }
    struct Read: Decodable { let name, language, text: String, seconds: Double, chinese: Bool }
    let stretches: [Stretches], unsure: [Unsure], chinese: [Read]
}

private func cases() throws -> Cases {
    let shape = Shape.object([
        "stretches": .list(.object(["name": .string, "sound": .list(.list(.number)), "stretches": .list(.list(.number))])),
        "unsure": .list(.object([
            "name": .string, "length": .number, "stretches": .list(.list(.number)), "tokens": .list(.string), "times": .list(.number),
            "confidence": .list(.number), "unsure": .list(.object(["range": .list(.number), "tokens": .list(.number)])),
        ])),
        "chinese": .list(.object(["name": .string, "language": .string, "text": .string, "seconds": .number, "chinese": .bool])),
    ])
    return try JSONDecoder().decode(Cases.self, from: shaped(Data(contentsOf: shared.appending(path: "fixtures/chinese/cases.json")), shape, "cases.json"))
}

private func range(_ seconds: [Double]) -> Range<Int> { samples(seconds[0])..<samples(seconds[1]) }

/// `seconds` of a tone of the level `level`.
private func tone(_ seconds: Double, _ level: Double) -> [Float] {
    (0..<samples(seconds)).map { Float(level) * ($0 % 2 == 0 ? 1 : -1) }
}

// spec: speech R13
@Test func aChunkIsPartedAtItsPauses() throws {
    let fixture = try cases().stretches, rules = try rules()
    #expect(!fixture.isEmpty)
    for c in fixture {
        #expect(soundStretches(c.sound.flatMap { tone($0[0], $0[1]) }, rules) == c.stretches.map(range), "\(c.name)")
    }
}

// spec: speech R13
@Test func onlyTheStretchesTheEngineIsUnsureOfAreReadAgain() throws {
    let fixture = try cases().unsure, rules = try rules()
    #expect(!fixture.isEmpty)
    for c in fixture {
        let reading = SpeechReading(tokens: c.tokens, times: c.times, confidence: c.confidence)
        #expect(unsureParts(length: samples(c.length), stretches: c.stretches.map(range), reading: reading, rules)
            == c.unsure.map { UnsurePart(range: range($0.range), tokens: $0.tokens) }, "\(c.name)")
    }
}

// spec: speech R13
@Test func anEmptyTokenGoesOnTheTokenBeforeIt() throws {
    let reading = SpeechReading(tokens: ["▁so", ""], times: [0.5, 3.5], confidence: [0.95, 0.95])
    #expect(unsureParts(length: samples(5), stretches: [range([0, 2]), range([3, 5])], reading: reading, try rules())
        == [UnsurePart(range: range([2.9, 5]), tokens: [])])
}

// spec: speech R13
@Test func onlyDenseChineseTextSaidToBeChineseIsTaken() throws {
    let fixture = try cases().chinese, rules = try rules()
    #expect(!fixture.isEmpty)
    for c in fixture {
        let reading = SpeechReading(language: c.language, text: c.text, tokens: [], times: [])
        #expect(isChinese(reading, length: samples(c.seconds), rules) == c.chinese, "\(c.name)")
    }
}

// spec: speech R13
@Test func theChineseOfAChunkTakesThePlaceOfTheEnginesWords() async throws {
    // A second of sound, a second of silence, and a second of sound again, 10 s into the recording.
    let chunk = tone(1, 0.3) + [Float](repeating: 0, count: samples(1)) + tone(1, 0.3), rules = try rules()
    let engine = SpeechReading(tokens: [" So", " dja", "ka"], times: [0.2, 2.1, 2.5], confidence: [0.99, 0.37, 0.37])
    func words(_ again: SpeechReading?) async -> (words: [String], starts: [Double], asked: [Int]) {
        var asked: [Int] = []
        let words = await wordsWithChinese(engine, chunk: chunk, offset: 10, lastWord: 0.25, rules) { asked.append($0.count); return again }
        return (words.map(\.text), words.map { ($0.start * 10).rounded() / 10 }, asked)
    }
    let read = await words(SpeechReading(language: "<|zh|>", text: "你好吗", tokens: ["你", "好", "吗"], times: [0.1, 0.3, 0.5]))
    #expect(read.words == ["So", "你", "好", "吗"] && read.starts == [10.2, 12, 12.2, 12.4])
    #expect(read.asked == [samples(1.1)], "only the unsure part, once")
    // Another language, and a set that is not installed yet, change nothing.
    for again in [SpeechReading(language: "<|ja|>", text: "はい", tokens: ["は", "い"], times: [0.1, 0.3]), nil] {
        let kept = await words(again)
        #expect(kept.words == ["So", "djaka"] && kept.starts == [10.2, 12.1])
    }
}

// spec: speech R5, R7
@Test func chineseIsWrittenWithNoSpacesAndCountedByCharacter() throws {
    struct Joined: Decodable { let name: String, words: [String], text: String }
    struct Normalized: Decodable { let name: String, text: String, words: [String] }
    struct Fixture: Decodable { let joined: [Joined], normalized: [Normalized] }
    let shape = Shape.object(Dictionary(uniqueKeysWithValues: ["joined", "normalized"].map {
        ($0, .list(.object(["name": .string, "words": .list(.string), "text": .string])))
    }))
    let fixture = try JSONDecoder().decode(Fixture.self, from: shaped(Data(contentsOf: shared.appending(path: "fixtures/words/text.json")), shape, "text.json"))
    #expect(!fixture.joined.isEmpty && !fixture.normalized.isEmpty)
    for c in fixture.joined {
        var text = ""
        for word in c.words { pushWord(&text, word) }
        #expect(text == c.text, "\(c.name)")
        // A line of the note and of the live transcript joins its words so too.
        let timed = c.words.enumerated().map { TimedWord(text: $1, start: Double($0) / 10, end: Double($0 + 1) / 10) }
        #expect(draftLines(timed.map { (.me, $0) }, .init(pauseSeconds: 1, maxLineSeconds: 30, assignWithinSeconds: 1, echoMarginSeconds: 0, echoMarginOneWordSeconds: 0, echoShare: 1)).map(\.text) == [c.text], "\(c.name)")
    }
    for c in fixture.normalized { #expect(normalizedWords(c.text) == c.words, "\(c.name)") }
}
