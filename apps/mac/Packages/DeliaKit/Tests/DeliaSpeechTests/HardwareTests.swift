// The engine stage's accuracy (Mac design 4), as opt-in hardware tests: each loads a model from the models folder
// and reads a reference of the speech fixtures (docs/development/hardware-tests.md). Model tests run only with
// DELIA_HW_TESTS=1; configuration validation and pure regressions always run. Timing, memory and energy come
// from delia-speech-bench, never from a test.

import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Testing
@testable import DeliaSpeech
@testable import DeliaFluidDiarizer

private let environment = ProcessInfo.processInfo.environment
private let hardware = environment["DELIA_HW_TESTS"] == "1"
/// The speech fixtures.
private let fixtures = checkout.appending(path: "shared/fixtures/speech")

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
private func accuracyVariants(load: () throws -> [String] = {
    try speechConfig().engines.mac.parakeetVariants.keys.sorted()
}) throws -> [String] {
    let variants = try load()
    guard !variants.isEmpty else { throw AccuracyConfigurationError.noVariants }
    return variants
}

private enum AccuracyConfigurationError: Error { case noVariants, unreadable }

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

/// Start offsets of exact matches in a minimum-edit alignment, using R7's normalized words and scalar equality.
/// Break edit-distance ties by the smallest sum of matched words' absolute start offsets. Keep the chosen steps
/// to backtrace across any number of insertions, deletions or substitutions without losing that tie-break.
private func wordTimeOffsets(_ words: [TimedWord], reference: [(text: String, start: Double)]) -> [Double] {
    enum Step { case diagonal, deletion, insertion }
    let decoded = words.flatMap { word in normalizedWords(word.text).map { (text: $0, start: word.start) } }
    var costs = Array(repeating: Array(repeating: (edits: 0, timeOffset: 0.0), count: decoded.count + 1), count: reference.count + 1)
    var steps = Array(repeating: Array(repeating: Step.diagonal, count: decoded.count + 1), count: reference.count + 1)
    for i in 1..<costs.count {
        costs[i][0] = (i, 0)
        steps[i][0] = .deletion
    }
    for j in 1..<costs[0].count {
        costs[0][j] = (j, 0)
        steps[0][j] = .insertion
    }
    for i in reference.indices {
        for j in decoded.indices {
            let same = reference[i].text.unicodeScalars.elementsEqual(decoded[j].text.unicodeScalars)
            var best = (edits: costs[i][j].edits + (same ? 0 : 1),
                        timeOffset: costs[i][j].timeOffset + (same ? abs(decoded[j].start - reference[i].start) : 0))
            var step = Step.diagonal
            let deletion = (edits: costs[i][j + 1].edits + 1, timeOffset: costs[i][j + 1].timeOffset)
            let insertion = (edits: costs[i + 1][j].edits + 1, timeOffset: costs[i + 1][j].timeOffset)
            // Tuple comparison keeps edit distance primary and compares time only when the edit counts tie.
            if deletion < best { best = deletion; step = .deletion }
            if insertion < best { best = insertion; step = .insertion }
            costs[i + 1][j + 1] = best
            steps[i + 1][j + 1] = step
        }
    }

    var i = reference.count
    var j = decoded.count
    var offsets: [Double] = []
    while i > 0 || j > 0 {
        switch steps[i][j] {
        case .diagonal:
            let same = reference[i - 1].text.unicodeScalars.elementsEqual(decoded[j - 1].text.unicodeScalars)
            if same { offsets.append(abs(decoded[j - 1].start - reference[i - 1].start)) }
            i -= 1
            j -= 1
        case .deletion:
            i -= 1
        case .insertion:
            j -= 1
        }
    }
    return offsets.reversed()
}

/// The bounds of individual words; adjacency is checked separately.
private func wordTimesAreValid(_ words: [TimedWord], duration: Double) -> Bool {
    !words.isEmpty && words.allSatisfy {
        $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.start <= $0.end && $0.end <= duration + 1e-9
    }
}

/// Pure regressions for the accuracy checks: these need neither models nor DELIA_HW_TESTS.
struct AccuracyValidationTests {
    // spec: speech R7 R10 R11
    @Test func accuracyConfigurationErrorsAreNotSwallowed() {
        #expect(throws: AccuracyConfigurationError.unreadable) {
            try accuracyVariants { throw AccuracyConfigurationError.unreadable }
        }
        #expect(throws: DecodingError.self) {
            try accuracyVariants { try SpeechConfig(json: Data("{}".utf8)).engines.mac.parakeetVariants.keys.sorted() }
        }
    }

    // spec: speech R7 R10 R11
    @Test func accuracyRejectsAnEmptyVariantList() {
        #expect(throws: AccuracyConfigurationError.noVariants) {
            try accuracyVariants { [] }
        }
    }

    // spec: speech R11
    @Test func wordMatchingRecoversAfterFourMissingInitialWords() throws {
        let fixture = try JSONDecoder().decode(WordFixture.self, from: Data(contentsOf: fixtures.appending(path: "librispeech-6930-75918.words.json")))
        let reference = fixture.words.map { (text: normalizedWords($0.text).joined(), start: Double($0.startMs) / 1000) }
        let words = fixture.words.dropFirst(4).map {
            TimedWord(text: $0.text, start: Double($0.startMs) / 1000, end: Double($0.endMs) / 1000)
        }
        let offsets = wordTimeOffsets(words, reference: reference)
        #expect(offsets.count == 122)
        #expect(offsets.allSatisfy { $0 == 0 }, "the remaining words keep their exact reference starts")
    }

    // spec: speech R7 R11
    @Test func wordMatchingKeepsTheSurvivingRepeatedWordAtItsReferenceTime() throws {
        let fixture = try JSONDecoder().decode(WordFixture.self, from: Data(contentsOf: fixtures.appending(path: "librispeech-6930-75918.words.json")))
        let reference = fixture.words.map { (text: normalizedWords($0.text).joined(), start: Double($0.startMs) / 1000) }
        // Drop words 8–9 (one-based), keeping every surviving word's original timestamps.
        try #require(fixture.words[7...8].map(\.text) == ["tents", "the"])
        let words = fixture.words.enumerated().filter { !(7...8).contains($0.offset) }.map { _, word in
            TimedWord(text: word.text, start: Double(word.startMs) / 1000, end: Double(word.endMs) / 1000)
        }
        #expect(wordDistance(reference.map(\.text), normalizedWords(text(words))) == 2)
        let offsets = wordTimeOffsets(words, reference: reference)
        #expect(offsets.count == 124)
        #expect(offsets.max() == 0, "the surviving repeated word must match its own occurrence")
        #expect(offsets.allSatisfy { $0 == 0 }, "every remaining word keeps its exact reference start")
    }

    // spec: speech R5 R11
    @Test func theFinalWordCannotEndBeforeItStarts() {
        let words = [TimedWord(text: "first", start: 0, end: 1), TimedWord(text: "last", start: 1, end: 0)]
        #expect(!wordTimesAreValid(words, duration: 2))
    }

    // spec: speech R11
    @Test func wordMatchingRecoversAcrossInsertionsAndDeletions() {
        let reference = (0..<10).map { (text: "word\($0)", start: Double($0)) }
        let words = [0, 1, 6, 7, 8, 9].map { TimedWord(text: "word\($0)", start: Double($0), end: Double($0) + 0.5) }
        let inserted = (0..<4).map { TimedWord(text: "extra\($0)", start: 2, end: 2) }
        let offsets = wordTimeOffsets(Array(words.prefix(2)) + inserted + words.dropFirst(2), reference: reference)
        #expect(offsets == Array(repeating: 0, count: 6))
    }

    // spec: speech R7 R11
    @Test func wordMatchingUsesNormalizedWordsAndHandlesEmptyOutput() {
        let reference = [(text: "alpha", start: 0.0), (text: "11", start: 1.0), (text: "35", start: 1.0), (text: "omega", start: 2.0)]
        let words = [TimedWord(text: "ALPHA!", start: 0, end: 1), TimedWord(text: "11:35", start: 1, end: 2), TimedWord(text: "omega", start: 2, end: 3)]
        #expect(wordTimeOffsets(words, reference: reference) == [0, 0, 0, 0])
        #expect(wordTimeOffsets([], reference: reference).isEmpty)
        #expect(wordTimeOffsets(words, reference: []).isEmpty)
    }

    // spec: speech R5 R11
    @Test func everyWordMustHaveFiniteOrderedTimesWithinTheAudio() {
        let invalid = [
            TimedWord(text: "bad", start: .nan, end: 1),
            TimedWord(text: "bad", start: 0, end: .nan),
            TimedWord(text: "bad", start: -.infinity, end: 1),
            TimedWord(text: "bad", start: 0, end: .infinity),
            TimedWord(text: "bad", start: .infinity, end: .infinity),
            TimedWord(text: "bad", start: -1, end: 0),
            TimedWord(text: "bad", start: 1, end: 0),
            TimedWord(text: "bad", start: 1, end: 3),
        ]
        let valid = TimedWord(text: "valid", start: 1, end: 2)
        for word in invalid {
            #expect(!wordTimesAreValid([word], duration: 2), "a single word: \(word)")
            #expect(!wordTimesAreValid([word, valid], duration: 2), "an earlier word: \(word)")
            #expect(!wordTimesAreValid([valid, word], duration: 2), "the final word: \(word)")
        }
        #expect(wordTimesAreValid([TimedWord(text: "first", start: 0, end: 1), valid], duration: 2))
        #expect(wordTimesAreValid([TimedWord(text: "boundary", start: 2, end: 2)], duration: 2))
    }
}

/// Configuration 25 of the bounded FluidAudio search (docs/platforms/mac.md, Diarizer qualification).
private let fluidCandidate = DiarizationParameters(
    partSeconds: 1800, minSeconds: 2, minPrintSeconds: 1.5, printMaxSeconds: 10, fragmentLongestSeconds: 3,
    fragmentLongestShare: 0, fragmentLongestLimitSeconds: 3,
    fragmentTotalSeconds: 20, fragmentShare: 0.1, linkSimilarity: 0.5, mergeSimilarity: 0.85, segmentationBatch: 8, embeddingBatch: 8,
    clusteringThreshold: 0.15, warmStartFa: 0.12, warmStartFb: 0.3, embeddingMinimum: 0.4, segmentationStepRatio: 0.1,
    reembedZeroVotes: false, quietWindowSeconds: 0.1, cutSearchSeconds: 8)

/// One at a time: two Core ML loads at once would share the machine.
@Suite(.serialized)
struct HardwareTests {
    // This runs even without models and without parameterized cases.
    // spec: speech R7 R10 R11
    @Test func accuracyHasConfiguredVariants() throws {
        let configured = try accuracyVariants()
        try #require(!configured.isEmpty, "engines.mac.parakeetVariants must name at least one variant")
    }

    // spec: speech R7
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 47 s English reference; DELIA_HW_TESTS=1"), arguments: try accuracyVariants())
    func parakeetReadsTheReference(version: String) async throws {
        print("Parakeet \(version):")
        let wer = try await wer("librispeech-6930-75918", with: try loadParakeet(version))
        #expect(wer <= 0.06, "\(version): WER \(wer * 100) % is over 6 %")
    }

    // spec: speech R9
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 40 s Russian reference, for the gate's Russian rule; DELIA_HW_TESTS=1"), arguments: try accuracyVariants())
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
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 38 s Spanish reference; DELIA_HW_TESTS=1"), arguments: try accuracyVariants())
    func parakeetReadsTheSpanishReference(version: String) async throws {
        let reference = normalizedWords(try String(contentsOf: fixtures.appending(path: "fleurs-es.txt"), encoding: .utf8))
        #expect(reference.count == 52 && reference.first == "esto" && reference.last == "m", "the Spanish reference as built")
        print("Parakeet \(version):")
        let wer = try await wer("fleurs-es", with: try loadParakeet(version))
        #expect(wer <= 0.10, "\(version): WER \(wer * 100) % is over 10 %")
    }

    // spec: speech R11
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and checks the word times of the English reference; DELIA_HW_TESTS=1"), arguments: try accuracyVariants())
    func parakeetTimesTheWords(version: String) async throws {
        let fixture = try JSONDecoder().decode(WordFixture.self, from: Data(contentsOf: fixtures.appending(path: "librispeech-6930-75918.words.json")))
        let reference = fixture.words.flatMap { word in
            normalizedWords(word.text).map { (text: $0, start: Double(word.startMs) / 1000) }
        }
        #expect(reference.count == 126 && reference.first?.text == "concord" && reference.last?.text == "france", "the fixture as built")
        let samples = try readWav(fixtures.appending(path: "librispeech-6930-75918.wav"))
        let words = try #require(await transcribe(samples, with: try loadParakeet(version)), "every chunk decodes")
        let offsets = wordTimeOffsets(words, reference: reference)
        let matched = offsets.count
        let within = offsets.filter { $0 <= 0.5 }.count
        let worst = offsets.max() ?? 0
        #expect(wordTimesAreValid(words, duration: seconds(samples.count)), "every word has valid times within the audio")
        for (a, b) in zip(words, words.dropFirst()) {
            #expect(a.end <= b.start + 1e-9, "words are in order: \(a) then \(b)")
        }
        print("Parakeet \(version): \(matched) of \(reference.count) reference words matched, \(within) within 0.5 s, worst \(String(format: "%.2f", worst)) s")
        #expect(matched * 10 >= reference.count * 9, "at least 90 % of the reference words are found in order")
        #expect(within == matched, "every matched word starts within 0.5 s of the reference")
    }

    // A call of the English reference and then the Mandarin one.
    // spec: speech R7 R13
    @Test(.enabled(if: hardware, "loads Parakeet and SenseVoice and transcribes 81 s of English and Mandarin; DELIA_HW_TESTS=1"))
    func theChineseInACallIsRead() async throws {
        let models = try modelsDir(), config = try speechConfig()
        let shared = try ModelManifest(json: Data(contentsOf: checkout.appending(path: "shared/config/models.json")))
        let chinese = SenseVoice(modelsDir: models, config: config, manifest: shared)
        let engine = try ParakeetEngine.load(modelsDir: models, config: config, manifest: try modelManifest(), chinese: chinese)
        let english = try readWav(fixtures.appending(path: "librispeech-6930-75918.wav")), turn = seconds(english.count)
        let mandarin = try readWav(fixtures.appending(path: "fleurs-zh.wav"))
        try #require(await chinese.read(Array(mandarin.prefix(samples(5)))) != nil, "the set \(config.chinese.set) is installed and loads")
        let words = try #require(await transcribe(english + mandarin, with: engine), "every chunk decodes")
        for (name, allowed, said) in [("librispeech-6930-75918", 0.06, words.filter { $0.start < turn }), ("fleurs-zh", 0.10, words.filter { $0.start >= turn })] {
            let reference = normalizedWords(try String(contentsOf: fixtures.appending(path: name + ".txt"), encoding: .utf8))
            let share = Double(wordDistance(reference, normalizedWords(text(said)))) / Double(reference.count)
            print(text(said))
            print("\(name): \(String(format: "%.2f", share * 100)) % of \(reference.count) wrong")
            #expect(share <= allowed, "\(name): \(share * 100) % is over \(allowed * 100) %")
        }
    }

    // The rejected diagnostic FluidAudio adapter, from a models folder that holds its snapshot by hand: no manifest
    // row installs it.
    // spec: recording R6 R33 voice-prints R1
    @Test(.enabled(if: hardware, "loads the diagnostic FluidAudio diarizer and diarizes the two short references; DELIA_HW_TESTS=1"))
    func fluidDiagnosticDiarizerTellsTheShortReferencesApart() async throws {
        let set = "diarizer-fluid-coreml"
        let dir = try modelsDir().appending(path: set, directoryHint: .isDirectory)
        _ = try loadOfflineModels(dir)
        struct Injected: Error {}
        #expect(throws: Injected.self, "a failing warm-up prediction fails the load") {
            try loadOfflineModels(dir, predict: { _, _ in throw Injected() })
        }
        for (name, people) in [("two-voices", 2), ("ami-es2004a", 4)] {
            let file = fixtures.appending(path: name + ".wav")
            let turns = try await diarizeWithFluid(
                total: try recordedSampleCount(file), read: { try readWav(file, offset: $0, count: $1) }, offlineDirectory: dir,
                set: set, parameters: fluidCandidate, progress: { _, _ in })
            let prints = turns.compactMap(\.print)
            print("FluidAudio \(name): \(Set(turns.map(\.speaker)).count) people, \(turns.count) turns, \(prints.count) prints")
            #expect(Set(turns.map(\.speaker)).count == people, "\(name): \(people) people")
            #expect(!prints.isEmpty && prints.allSatisfy { $0.count == 256 && $0.allSatisfy(\.isFinite) }, "\(name): finite 256-dimensional prints")
        }
    }
}
