// The engine stage's accuracy (Mac design 4), as opt-in hardware tests: each loads a model from the models folder
// and reads a reference of the speech fixtures (docs/development/hardware-tests.md). They run only with
// DELIA_HW_TESTS=1 and are skipped otherwise. Timing, memory and energy come from delia-speech-bench, never from
// a test.

import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Testing
@testable import DeliaSpeech

private let environment = ProcessInfo.processInfo.environment
private let hardware = environment["DELIA_HW_TESTS"] == "1"
/// The speech fixtures. The path is joined, not written whole, because the family stays pending for the Mac until
/// plan 3 replays its diarization fixtures too; the fixtures check reads the whole name from a test only then.
private let fixtures = checkout.appending(path: "shared/fixtures").appending(path: "speech")

/// `DELIA_MODELS_DIR`, else `models/` in the data folder, whose identifier is the one in `shared/config/app.json`.
private func modelsDir() throws -> URL {
    if let dir = environment["DELIA_MODELS_DIR"], !dir.isEmpty {
        return URL(filePath: dir, directoryHint: .isDirectory)
    }
    struct App: Decodable {
        let identifier: String
    }
    let app = try JSONDecoder().decode(App.self, from: Data(contentsOf: checkout.appending(path: "shared/config/app.json")))
    return try DataDir.system(identifier: app.identifier).root.appending(path: "models", directoryHint: .isDirectory)
}

private func text(_ words: [TimedWord]) -> String {
    words.map(\.text).joined(separator: " ")
}

/// Transcribes the reference `name` with `engine`, prints the text and the rate, and returns the WER.
private func wer(_ name: String, with engine: some SpeechEngine) async throws -> Double {
    let samples = try readWav(fixtures.appending(path: name + ".wav"))
    let referenceText = try String(contentsOf: fixtures.appending(path: name + ".txt"), encoding: .utf8)
    let reference = normalizedWords(referenceText)
    try #require(!reference.isEmpty, "\(name).txt holds the reference")
    let words = try #require(await transcribe(samples, with: engine), "every chunk decodes")
    let errors = wordDistance(reference, normalizedWords(text(words)))
    let wer = Double(errors) / Double(reference.count)
    print(text(words))
    print("\(words.count) words, \(errors) errors against \(reference.count) reference words: WER \(String(format: "%.2f", wer * 100)) %")
    return wer
}

/// The Parakeet variants the gate compares: the keys of `engines.mac.parakeetVariants`, sorted.
private let variants = (try? speechConfig().engines.mac.parakeetVariants.keys.sorted()) ?? []

private func loadParakeet(_ version: String) throws -> ParakeetEngine {
    try ParakeetEngine.load(modelsDir: try modelsDir(), config: try speechConfig().withParakeet(version: version), manifest: try modelManifest())
}

/// The word-time fixture, read strictly: a key the format does not define is an error, and so is an empty list.
private struct WordFixture: Decodable {
    struct Word: Decodable {
        let text: String
        let startMs: Int
        let endMs: Int

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            try c.rejectUnknownKeys(["text", "startMs", "endMs"])
            text = try c.decode(String.self, forKey: "text")
            startMs = try c.decode(Int.self, forKey: "startMs")
            endMs = try c.decode(Int.self, forKey: "endMs")
        }
    }
    let source: String
    let words: [Word]

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        try c.rejectUnknownKeys(["source", "words"])
        source = try c.decode(String.self, forKey: "source")
        words = try c.decode([Word].self, forKey: "words")
        guard !words.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: "words", in: c, debugDescription: "no words")
        }
    }
}

/// A coding key for any name, so a decoder can list every key an object holds.
private struct Key: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    init(stringValue: String) { self.stringValue = stringValue }
    init(stringLiteral value: String) { stringValue = value }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer<Key> {
    fileprivate func rejectUnknownKeys(_ defined: Set<String>) throws {
        if let key = allKeys.first(where: { !defined.contains($0.stringValue) }) {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "unknown key \(key.stringValue)")
        }
    }
}

/// One at a time: two Core ML loads at once would share the machine.
@Suite(.serialized)
struct HardwareTests {
    // spec: speech R7
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 47 s English reference; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetReadsTheReference(version: String) async throws {
        print("Parakeet \(version):")
        let wer = try await wer("librispeech-6930-75918", with: try loadParakeet(version))
        #expect(wer <= 0.06, "\(version): WER \(wer * 100) % is over 6 %")
    }

    // spec: speech R9
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 40 s Russian reference, for the gate's Russian rule; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetReadsTheRussianReference(version: String) async throws {
        print("Parakeet \(version):")
        let wer = try await wer("fleurs-ru", with: try loadParakeet(version))
        let russian = ProcessInfo.processInfo.environment["DELIA_RUSSIAN_ENGINE"] ?? "pending"
        #expect(["pending", "parakeet", "gigaam"].contains(russian), "the evidence index supplies the Russian branch")
        if russian == "parakeet" {
            #expect(wer <= 0.12, "\(version): WER \(wer * 100) % is over 12 %")
        }
    }

    // spec: speech R10
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 38 s Spanish reference; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetReadsTheSpanishReference(version: String) async throws {
        let reference = normalizedWords(try String(contentsOf: fixtures.appending(path: "fleurs-es.txt"), encoding: .utf8))
        #expect(reference.count == 52 && reference.first == "esto" && reference.last == "m", "the Spanish reference as built")
        print("Parakeet \(version):")
        let wer = try await wer("fleurs-es", with: try loadParakeet(version))
        #expect(wer <= 0.10, "\(version): WER \(wer * 100) % is over 10 %")
    }

    // spec: speech R11
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and checks the word times of the English reference; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetTimesTheWords(version: String) async throws {
        let fixture = try JSONDecoder().decode(WordFixture.self, from: Data(contentsOf: fixtures.appending(path: "librispeech-6930-75918.words.json")))
        let reference = fixture.words.map { (text: normalizedWords($0.text).joined(), start: Double($0.startMs) / 1000) }
        #expect(reference.count == 126 && reference.first?.text == "concord" && reference.last?.text == "france", "the fixture as built")
        let samples = try readWav(fixtures.appending(path: "librispeech-6930-75918.wav"))
        let words = try #require(await transcribe(samples, with: try loadParakeet(version)), "every chunk decodes")
        // Each decoded word is matched to the next reference word with the same text, looking at most three words
        // ahead, so an inserted or missed word moves the match on instead of losing the rest.
        var next = 0
        var matched = 0
        var within = 0
        var worst = 0.0
        for word in words {
            let text = normalizedWords(word.text).joined()
            guard !text.isEmpty, let k = (next..<min(next + 4, reference.count)).first(where: { reference[$0].text == text }) else { continue }
            matched += 1
            let off = abs(word.start - reference[k].start)
            worst = max(worst, off)
            if off <= 0.5 {
                within += 1
            }
            next = k + 1
        }
        for (a, b) in zip(words, words.dropFirst()) {
            #expect(a.start <= a.end && a.end <= b.start + 1e-9, "words are in order: \(a) then \(b)")
        }
        #expect(words.last.map { $0.end <= seconds(samples.count) + 1e-9 } == true, "the last word ends within the audio")
        print("Parakeet \(version): \(matched) of \(reference.count) reference words matched, \(within) within 0.5 s, worst \(String(format: "%.2f", worst)) s")
        #expect(matched * 10 >= reference.count * 9, "at least 90 % of the reference words are found in order")
        #expect(within == matched, "every matched word starts within 0.5 s of the reference")
    }
}
