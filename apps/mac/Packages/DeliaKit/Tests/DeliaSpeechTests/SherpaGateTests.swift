// The sherpa diarizer's acceptance gates, as opt-in hardware tests (docs/development/hardware-tests.md): it plays
// and records nothing, loads the two models from DELIA_MODELS_DIR and diarizes the speech fixtures, and real meetings
// kept outside the repo. Memory comes from `/usr/bin/time -l` around the test process, never from a test.

@testable import DeliaAudio
import DeliaCore
import Foundation
import Testing
@testable import DeliaSpeech

private let environment = ProcessInfo.processInfo.environment
private let speech = checkout.appending(path: "shared/fixtures/speech")

/// A truth turn: a nonempty speaker and whole milliseconds, `0 <= startMs < endMs`.
private struct Truth {
    let speaker: String, startMs: Int, endMs: Int
    var start: Double { Double(startMs) / 1000 }
    var end: Double { Double(endMs) / 1000 }
}

enum TruthError: Error, Equatable { case keys, empty, turn }

private struct Key: CodingKey {
    let stringValue: String
    init(_ name: String) { stringValue = name }
    init?(stringValue: String) { self.stringValue = stringValue }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

/// Every key of `container` is one of `allowed`.
private func only(_ allowed: Set<String>, _ container: KeyedDecodingContainer<Key>) throws {
    guard Set(container.allKeys.map(\.stringValue)).isSubset(of: allowed) else { throw TruthError.keys }
}

extension Truth: Decodable {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        try only(["speaker", "startMs", "endMs", "utterance"], c)
        _ = try c.decodeIfPresent(String.self, forKey: Key("utterance"))
        self.init(speaker: try c.decode(String.self, forKey: Key("speaker")), startMs: try c.decode(Int.self, forKey: Key("startMs")),
                  endMs: try c.decode(Int.self, forKey: Key("endMs")))
        guard !speaker.isEmpty, startMs >= 0, endMs > startMs else { throw TruthError.turn }
    }
}

/// A truth file, `{"turns": [{"speaker", "startMs", "endMs", "utterance"?}], "source"?}`, the shape of the speech
/// fixtures: any other key, a missing or mistyped one, no turn or an invalid turn fails.
private func truthTurns(_ data: Data) throws -> [Truth] {
    struct File: Decodable {
        let turns: [Truth]
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            try only(["turns", "source"], c)
            _ = try c.decodeIfPresent(String.self, forKey: Key("source"))
            turns = try c.decode([Truth].self, forKey: Key("turns"))
        }
    }
    let turns = try JSONDecoder().decode(File.self, from: data).turns
    guard !turns.isEmpty else { throw TruthError.empty }
    return turns
}

private func truth(_ url: URL) throws -> [Truth] { try truthTurns(Data(contentsOf: url)) }

// spec: recording R33
@Test func aGateTruthMustHaveOnlyItsKeysAndValidTurns() throws {
    func turns(_ json: String) throws -> [Truth] { try truthTurns(Data(json.utf8)) }
    let good = #"{"turns": [{"speaker": "A", "startMs": 0, "endMs": 10, "utterance": "u"}], "source": "s"}"#
    #expect(try turns(good).map(\.endMs) == [10])
    for fixture in ["two-voices", "ami-es2004a"] { #expect(try !truth(speech.appending(path: fixture + ".json")).isEmpty) }
    let malformed: [(String, String)] = [
        (#"{"turns": [{"speaker": "A", "startMs": 0, "endMs": 10}], "words": []}"#, "an unknown file key"),
        (#"{"turns": [{"speaker": "A", "startMs": 0, "endMs": 10, "end": 1}]}"#, "an unknown turn key"),
        (#"{"turns": [{"speaker": "A", "startMs": 0}]}"#, "a missing end"),
        (#"{"source": "s"}"#, "no turns key"),
        (#"{"turns": []}"#, "no turn"),
        (#"{"turns": [{"speaker": "A", "startMs": 10, "endMs": 10}]}"#, "an empty turn"),
        (#"{"turns": [{"speaker": "A", "startMs": 20, "endMs": 10}]}"#, "an end before the start"),
        (#"{"turns": [{"speaker": "A", "startMs": -1, "endMs": 10}]}"#, "a negative start"),
        (#"{"turns": [{"speaker": "", "startMs": 0, "endMs": 10}]}"#, "an empty speaker"),
        (#"{"turns": [{"speaker": 1, "startMs": 0, "endMs": 10}]}"#, "a number for a speaker"),
        (#"{"turns": [{"speaker": "A", "startMs": 0.5, "endMs": 10}]}"#, "a fraction of a millisecond"),
        (#"{"turns": [{"speaker": "A", "startMs": true, "endMs": 10}]}"#, "a boolean time"),
        (#"{"turns": [{"speaker": "A", "startMs": "0", "endMs": 10}]}"#, "a string time"),
        (#"{"turns": [{"speaker": "A", "startMs": 0, "endMs": 10}], "source": 1}"#, "a number for the source"),
        (#"[]"#, "not an object"),
    ]
    for (json, why) in malformed { #expect(throws: (any Error).self, "\(why)") { try turns(json) } }
}

enum GateInputError: Error, Equatable { case folderWithoutMode, unknownMode, noFolder, noRecording, noTruth(String), notPastThePart(String) }

/// The real meetings of a qualification mode, from `DELIA_GATE_MODE` and `DELIA_REAL_CALLS_DIR`: no mode means the
/// fixtures only, and a folder without a mode fails. `held-out` and `boundary` need a folder with at least one
/// `<name>.wav`, each with its `<name>.json`; in `boundary` each recording must be longer than one part.
func gateMeetings(mode: String?, dir: String?, partSamples: Int) throws -> [(wav: URL, truth: URL)] {
    guard let mode, !mode.isEmpty else {
        if let dir, !dir.isEmpty { throw GateInputError.folderWithoutMode }
        return []
    }
    guard mode == "held-out" || mode == "boundary" else { throw GateInputError.unknownMode }
    guard let dir, !dir.isEmpty, let files = try? FileManager.default.contentsOfDirectory(at: URL(filePath: dir, directoryHint: .isDirectory), includingPropertiesForKeys: nil)
    else { throw GateInputError.noFolder }
    let wavs = files.filter { $0.pathExtension == "wav" }.sorted { $0.path < $1.path }
    guard !wavs.isEmpty else { throw GateInputError.noRecording }
    return try wavs.map { wav in
        let name = wav.deletingPathExtension().lastPathComponent, json = wav.deletingPathExtension().appendingPathExtension("json")
        guard FileManager.default.fileExists(atPath: json.path(percentEncoded: false)) else { throw GateInputError.noTruth(name) }
        if mode == "boundary", try recordedSampleCount(wav) <= partSamples { throw GateInputError.notPastThePart(name) }
        return (wav, json)
    }
}

// spec: recording R33
@Test func aQualificationModeNeedsItsMeetings() throws {
    let tmp = try tempDir("gate-modes")
    defer { try? FileManager.default.removeItem(at: tmp) }
    func wav(_ name: String, samples: Int) throws {
        let writer = try WavWriter(tmp.appending(path: name + ".wav")); try writer.append([Float](repeating: 0, count: samples)); try writer.end(at: samples)
    }
    let dir = tmp.path(percentEncoded: false)
    #expect(try gateMeetings(mode: nil, dir: nil, partSamples: 10).isEmpty, "no mode: the fixtures only")
    #expect(throws: GateInputError.folderWithoutMode) { try gateMeetings(mode: nil, dir: dir, partSamples: 10) }
    #expect(throws: GateInputError.unknownMode) { try gateMeetings(mode: "all", dir: dir, partSamples: 10) }
    for mode in ["held-out", "boundary"] {
        #expect(throws: GateInputError.noFolder) { try gateMeetings(mode: mode, dir: nil, partSamples: 10) }
        #expect(throws: GateInputError.noFolder) { try gateMeetings(mode: mode, dir: dir + "/missing", partSamples: 10) }
        #expect(throws: GateInputError.noRecording) { try gateMeetings(mode: mode, dir: dir, partSamples: 10) }
    }
    try wav("short", samples: 10)
    #expect(throws: GateInputError.noTruth("short")) { try gateMeetings(mode: "held-out", dir: dir, partSamples: 10) }
    try Data("{}".utf8).write(to: tmp.appending(path: "short.json"))
    #expect(try gateMeetings(mode: "held-out", dir: dir, partSamples: 10).map(\.wav.lastPathComponent) == ["short.wav"])
    #expect(throws: GateInputError.notPastThePart("short"), "as long as one part") { try gateMeetings(mode: "boundary", dir: dir, partSamples: 10) }
    #expect(try gateMeetings(mode: "boundary", dir: dir, partSamples: 9).count == 1)
}

/// `shared/config/transcription-mac.json`.
func transcriptionConfig() throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: checkout.appending(path: "shared/config/transcription-mac.json"))) as? [String: Any])
}

enum GateConfigError: Error { case invalid }

/// The diarizer's gates, `diarizerGates` of `shared/config/transcription-mac.json`, which the evidence check
/// (`tools/delialib/transcription_evidence.py`) reads and checks the same way: each share a number in 0...1, the people a
/// positive whole number an `Int` holds (4.0 is 4); never a boolean, a string or a fraction, which the decoder refuses.
struct DiarizerGates: Decodable, Equatable {
    let twoVoicesCorrect, meetingCorrect, crossPartsCorrect: Double, meetingPeople: Int
    let minSoloSeconds, fullSoloSeconds, maxFalseShare: Double
    static func read(_ json: Data) throws -> DiarizerGates {
        struct File: Decodable { let diarizerGates: DiarizerGates }
        let g = try JSONDecoder().decode(File.self, from: json).diarizerGates
        guard [g.twoVoicesCorrect, g.meetingCorrect, g.crossPartsCorrect, g.maxFalseShare].allSatisfy({ (0...1).contains($0) }),
              g.meetingPeople > 0, g.minSoloSeconds > 0, g.fullSoloSeconds >= g.minSoloSeconds else {
            throw GateConfigError.invalid
        }
        return g
    }
}
private func gates() throws -> DiarizerGates {
    try DiarizerGates.read(Data(contentsOf: checkout.appending(path: "shared/config/transcription-mac.json")))
}

// spec: recording R33: the gates are checked as the evidence check checks them (tools/tests/test_transcription_evidence.py
// test_malformed_diarizer_gates_are_refused, the same cases): shares in 0...1, the people a positive whole number
@Test func theDiarizerGatesMustBeSharesAndAWholePositivePeopleCount() throws {
    func read(_ raw: [String: String] = [:]) throws -> DiarizerGates {
        let gates = ["twoVoicesCorrect": "0.9", "meetingCorrect": "0.8", "meetingPeople": "4", "crossPartsCorrect": "0.85",
                     "minSoloSeconds": "1.5", "fullSoloSeconds": "12", "maxFalseShare": "0.2"].merging(raw) { $1 }
        return try DiarizerGates.read(Data(("{\"diarizerGates\": {" + gates.map { "\"\($0)\": \($1)" }.joined(separator: ", ") + "}}").utf8))
    }
    #expect(try gates() == read(), "the shared configuration holds these gates")
    let edges = try read(["meetingPeople": "4.0", "twoVoicesCorrect": "0", "crossPartsCorrect": "1"])
    #expect(edges.meetingPeople == 4 && edges.twoVoicesCorrect == 0 && edges.crossPartsCorrect == 1)
    let malformed = [("minSoloSeconds", "0"), ("fullSoloSeconds", "1"), ("maxFalseShare", "1.01"),
                     ("twoVoicesCorrect", "-1"), ("meetingCorrect", "1.01"), ("crossPartsCorrect", "true"), ("twoVoicesCorrect", "\"0.9\""),
                     ("meetingCorrect", "1e999"), ("crossPartsCorrect", "null"), ("meetingPeople", "4.5"), ("meetingPeople", "0"),
                     ("meetingPeople", "-4"), ("meetingPeople", "true"), ("meetingPeople", "\"4\""), ("meetingPeople", "9223372036854775808")]
    for (key, value) in malformed { #expect(throws: (any Error).self, "\(key): \(value)") { try read([key: value]) } }
}

/// The configured engine, its `diarization` object changed by `changes`.
private func gateEngine(_ changes: [String: Any] = [:]) throws -> SherpaDiarizationEngine {
    let dir = try #require(environment["DELIA_MODELS_DIR"], "DELIA_MODELS_DIR names the models folder")
    return try configuredSherpaEngine(URL(filePath: dir, directoryHint: .isDirectory), changes: changes)
}

private func diarized(_ engine: SherpaDiarizationEngine, _ audio: [Float]) async throws -> [VoiceTurn] {
    try await engine.diarize(total: audio.count, read: { Array(audio[$0..<$0 + $1]) }, progress: { _, _ in })
}

/// How `turns` name the people of `truth` on the 10 ms grid: every point k × 10 ms with `start <= t < end`.
struct GateScore: Encodable {
    struct Coverage: Codable {
        let singleSeconds: Double, detectedSeconds: Double, rightSeconds: Double

        /// The score is on a 10 ms grid. Compare counts so 1.20 s out of 1.50 s passes at exactly 80%.
        func passes(_ gate: DiarizerGates) -> Bool {
            if singleSeconds < gate.minSoloSeconds { return true }
            let single = (singleSeconds * 100).rounded()
            let detected = (detectedSeconds * 100).rounded(), right = (rightSeconds * 100).rounded()
            return right > 0 && detected / single >= gate.meetingCorrect
                && (singleSeconds < gate.fullSoloSeconds || right / single >= gate.meetingCorrect)
        }
    }
    var people = 0, persons = 0, mixed = 0
    /// Seconds where exactly one person speaks, and of them on the right person under the best one-to-one mapping.
    var singleSeconds = 0.0, rightSeconds = 0.0, correct = 0.0
    var speakerCoverage: [Coverage] = []
    /// Speech with no turn; a turn with no speech.
    var missedSeconds = 0.0, falseSeconds = 0.0
    /// Overlapped speech, the part of it where two turns or more are found, and two turns or more over no overlap.
    var overlapSeconds = 0.0, overlapFoundSeconds = 0.0, falseOverlapSeconds = 0.0

    /// Crediting the assigned voice during detected overlap cannot excuse leaving every label on.
    func hasExpectedCount(name: String, gate: DiarizerGates) -> Bool {
        if name == "two-voices" { return people == 2 && persons == 2 }
        return people >= gate.meetingPeople && (people...people + 1).contains(persons)
    }

    func withinFalseSpeechLimits(_ gate: DiarizerGates) -> Bool {
        let single = (100 * singleSeconds).rounded()
        let worst = (100 * max(falseOverlapSeconds, falseSeconds)).rounded()
        return single > 0 && worst / single <= gate.maxFalseShare
    }
}

private func score(_ truth: [Truth], _ turns: [VoiceTurn], gate: DiarizerGates) -> GateScore {
    let people = Set(truth.map(\.speaker)).sorted(), persons = Set(turns.map(\.speaker)).sorted()
    func grid(_ t: Double) -> Int { Int((t * 100 - 1e-9).rounded(.up)) }
    let end = max(grid(truth.map(\.end).max() ?? 0), grid(turns.map(\.end).max() ?? 0))
    var now = [Set<Int>](repeating: [], count: end), found = now
    for t in truth {
        let speaker = people.firstIndex(of: t.speaker)!
        for k in max(0, grid(t.start))..<max(0, grid(t.end)) { now[k].insert(speaker) }
    }
    for t in turns {
        let speaker = persons.firstIndex(of: t.speaker)!
        for k in max(0, grid(t.start))..<max(0, grid(t.end)) { found[k].insert(speaker) }
    }
    var both = [[Int]](repeating: [Int](repeating: 0, count: persons.count), count: people.count)
    var s = GateScore(people: people.count, persons: persons.count)
    var alone = [Int](repeating: 0, count: people.count), detected = alone
    var missed = 0, falseSpeech = 0, overlap = 0, overlapFound = 0, falseOverlap = 0
    for k in 0..<end {
        if now[k].count == 1, let i = now[k].first {
            alone[i] += 1
            if !found[k].isEmpty { detected[i] += 1 }
            for p in found[k] { both[i][p] += 1 }
        }
        if !now[k].isEmpty && found[k].isEmpty { missed += 1 }
        if now[k].isEmpty && !found[k].isEmpty { falseSpeech += 1 }
        if now[k].count > 1 { overlap += 1; if found[k].count > 1 { overlapFound += 1 } } else if found[k].count > 1 { falseOverlap += 1 }
    }
    // Best one-to-one mapping: persons in turn, each to an unused person of the truth or to none.
    // At equal totals keep as many qualifying voices as possible. Reference names can only break a
    // remaining tie between assignments with the same verdict.
    func coverage(_ i: Int, right: Int) -> GateScore.Coverage {
        .init(singleSeconds: Double(alone[i]) / 100, detectedSeconds: Double(detected[i]) / 100,
              rightSeconds: Double(right) / 100)
    }
    struct Match: Comparable {
        var right: Int, passing: Int, bySpeaker: [Int]
        static func < (lhs: Match, rhs: Match) -> Bool {
            if lhs.right != rhs.right { return lhs.right < rhs.right }
            if lhs.passing != rhs.passing { return lhs.passing < rhs.passing }
            return lhs.bySpeaker.lexicographicallyPrecedes(rhs.bySpeaker)
        }
    }
    let empty = Match(right: 0, passing: 0, bySpeaker: [Int](repeating: 0, count: people.count))
    var best = [0: empty]
    for p in persons.indices {
        var next = best
        for (mask, value) in best {
            for i in people.indices where mask & 1 << i == 0 && both[i][p] > 0 {
                var candidate = value
                candidate.right += both[i][p]
                candidate.bySpeaker[i] = both[i][p]
                let row = coverage(i, right: both[i][p])
                if row.singleSeconds >= gate.minSoloSeconds && row.passes(gate) { candidate.passing += 1 }
                let used = mask | 1 << i
                next[used] = max(next[used] ?? empty, candidate)
            }
        }
        best = next
    }
    s.mixed = persons.indices.filter { p in
        let total = people.indices.reduce(0) { $0 + both[$1][p] }
        return total > 100 && people.indices.filter { 5 * both[$0][p] >= total }.count > 1
    }.count
    let single = alone.reduce(0, +), match = best.values.max() ?? empty
    s.singleSeconds = Double(single) / 100; s.rightSeconds = Double(match.right) / 100
    s.correct = single == 0 ? 0 : Double(match.right) / Double(single)
    s.speakerCoverage = people.indices.sorted { alone[$0] < alone[$1] }.map { i in
        coverage(i, right: match.bySpeaker[i])
    }
    s.missedSeconds = Double(missed) / 100; s.falseSeconds = Double(falseSpeech) / 100
    s.overlapSeconds = Double(overlap) / 100; s.overlapFoundSeconds = Double(overlapFound) / 100; s.falseOverlapSeconds = Double(falseOverlap) / 100
    return s
}

// spec: recording R33
@Test func speakersAreCheckedIndividuallyOnTheSameGridAsTheEvidenceTool() throws {
    let url = checkout.appending(path: "shared/fixtures/mac-speakers/coverage.json")
    let json = try Data(contentsOf: url)
    struct Verdict: Decodable { let passes: Bool }
    let rows = try JSONDecoder().decode([GateScore.Coverage].self, from: json)
    let expected = try JSONDecoder().decode([Verdict].self, from: json)
    let gate = try gates()
    #expect(!rows.isEmpty)
    #expect(rows.map { $0.passes(gate) } == expected.map(\.passes))
}

/// High overall attribution and the right count can hide a completely missed speaker when a louder one is split.
/// The probe reports speech found under any label separately from correct one-to-one attribution.
// spec: recording R33
@Test func theMeetingProbeReportsEachSpeakersSoloTimeEvenWhenAQuietVoiceIsLost() throws {
    let truth = [Truth(speaker: "A", startMs: 0, endMs: 10000), Truth(speaker: "B", startMs: 10000, endMs: 10100)]
    let turns = [VoiceTurn(speaker: "X", start: 0, end: 10), VoiceTurn(speaker: "Y", start: 0, end: 0.2)]
    let s = score(truth, turns, gate: try gates())
    #expect(s.correct > 0.99 && s.people == s.persons)
    let report = try #require(try encoded(s) as? [String: Any])
    let coverage = try #require(report["speakerCoverage"] as? [[String: Double]])
    #expect(coverage == [
        ["singleSeconds": 0.1, "detectedSeconds": 0, "rightSeconds": 0],
        ["singleSeconds": 10, "detectedSeconds": 10, "rightSeconds": 10],
    ])
}

// The scorer the gates rest on, on a hand-counted case: always runs.
// spec: recording R33
@Test func theGateScoreCountsTheTenMillisecondGrid() throws {
    let truth = [Truth(speaker: "A", startMs: 0, endMs: 1000), Truth(speaker: "B", startMs: 1000, endMs: 2000),
                 Truth(speaker: "A", startMs: 1500, endMs: 2000), Truth(speaker: "A", startMs: 3000, endMs: 3200)]
    let turns = [VoiceTurn(speaker: "X", start: 0, end: 1.2), VoiceTurn(speaker: "Y", start: 1, end: 2), VoiceTurn(speaker: "X", start: 2.5, end: 3)]
    let s = score(truth, turns, gate: try gates())
    #expect(s.people == 2 && s.persons == 2 && s.mixed == 0)
    let counted: [Double] = [s.singleSeconds, s.rightSeconds, s.missedSeconds, s.falseSeconds, s.overlapSeconds, s.overlapFoundSeconds, s.falseOverlapSeconds]
    #expect(counted == [1.7, 1.5, 0.2, 0.5, 0.5, 0, 0.2])
    #expect(abs(s.correct - 150.0 / 170) < 1e-12)
    // One person over both people: one is right, and the person is mixed.
    let one = score(truth, [VoiceTurn(speaker: "X", start: 0, end: 3.2)], gate: try gates())
    #expect(one.persons == 1 && one.mixed == 1 && one.rightSeconds == 1.2 && one.missedSeconds == 0)
    #expect(one.speakerCoverage.map(\.detectedSeconds) == [0.5, 1.2])
    #expect(one.speakerCoverage.map(\.rightSeconds) == [0, 1.2])
    let tie = score(Array(truth.prefix(2)), [VoiceTurn(speaker: "X", start: 0, end: 2)], gate: try gates())
    #expect(tie.speakerCoverage.map(\.rightSeconds) == [1, 0])
}

// spec: recording R33. Two voices reported everywhere would get every single-speaker frame right.
@Test func spuriousSpeechAndFalseOverlapAreLimitedEvenWithPerfectAttribution() throws {
    let gate = try gates()
    let truth = [Truth(speaker: "A", startMs: 0, endMs: 11000), Truth(speaker: "B", startMs: 10000, endMs: 21000)]
    let x = VoiceTurn(speaker: "X", start: 0, end: 21), y = VoiceTurn(speaker: "Y", start: 0, end: 21)
    let all = score(truth, [x, y], gate: gate)
    #expect(all.correct == 1 && all.falseOverlapSeconds == 20 && !all.withinFalseSpeechLimits(gate))
    var edge = score(truth, [VoiceTurn(speaker: "X", start: 0, end: 15), VoiceTurn(speaker: "Y", start: 10, end: 25)], gate: gate)
    #expect(edge.falseOverlapSeconds == 4 && edge.falseSeconds == 4 && edge.withinFalseSpeechLimits(gate))
    edge.falseOverlapSeconds = 4.01
    #expect(!edge.withinFalseSpeechLimits(gate))
    edge.falseOverlapSeconds = 0
    edge.falseSeconds = 4.01
    #expect(!edge.withinFalseSpeechLimits(gate))
}

// spec: recording R33. A tied total cannot pass for one spelling of the reference names and fail for another.
@Test func anEqualScorePrefersTheAssignmentThatKeepsTheQuieterSpeaker() throws {
    let gate = try gates()
    for a in ["A", "Z"] {
        let truth = [Truth(speaker: a, startMs: 0, endMs: 10000), Truth(speaker: "B", startMs: 10000, endMs: 15000),
                     Truth(speaker: "M", startMs: 15000, endMs: 115000)]
        let turns = [VoiceTurn(speaker: "X", start: 0, end: 15), VoiceTurn(speaker: "Y", start: 5, end: 10),
                     VoiceTurn(speaker: "Z", start: 15, end: 115)]
        let s = score(truth, turns, gate: gate)
        #expect(s.rightSeconds == 110)
        #expect(s.speakerCoverage.allSatisfy { $0.passes(gate) })
    }
}

/// How the joined persons of the composite stand for its readers: each person stands for the reader it overlaps most;
/// `readers` counts the persons of 6930 and 1320, `right` is each English person's time on its reader, and `russian`
/// the time of the Russian readers (`ru`) on English persons. It passes with one person per English reader, the
/// `crossPartsCorrect` share of the English speech right and no Russian time at all on an English person.
struct LinkVerdict {
    var majority: [String: String] = [:], readers: [Int] = [], english = 0.0, right = 0.0, russian = 0.0
    func passes(_ correct: Double) -> Bool { readers == [1, 1] && right >= correct * english && russian == 0 }
}

func linkVerdict(_ turns: [VoiceTurn], spans: [(speaker: String, start: Double, end: Double)]) -> LinkVerdict {
    func overlap(_ t: VoiceTurn, _ reader: String) -> Double {
        spans.filter { $0.speaker == reader }.reduce(0) { $0 + max(0, min(t.end, $1.end) - max(t.start, $1.start)) }
    }
    var v = LinkVerdict()
    v.english = spans.filter { $0.speaker != "ru" }.reduce(0) { $0 + $1.end - $1.start }
    for (person, mine) in Dictionary(grouping: turns, by: \.speaker).sorted(by: { $0.key < $1.key }) {
        // A label reused across overlapping turns covers their union, including in the majority vote.
        var spansForPerson: [VoiceTurn] = []
        for turn in mine.sorted(by: { $0.start < $1.start }) {
            if let i = spansForPerson.indices.last, spansForPerson[i].end >= turn.start {
                spansForPerson[i].end = max(spansForPerson[i].end, turn.end)
            } else { spansForPerson.append(turn) }
        }
        let coverage = ["6930", "1320", "ru"].map { reader in
            (reader, spansForPerson.reduce(0) { $0 + overlap($1, reader) })
        }
        guard let (reader, seconds) = coverage.max(by: { $0.1 < $1.1 }) else { continue }
        v.majority[person] = reader
        if reader != "ru" {
            v.right += seconds
            v.russian += spansForPerson.reduce(0) { $0 + overlap($1, "ru") }
        }
    }
    v.readers = ["6930", "1320"].map { r in v.majority.values.filter { $0 == r }.count }
    return v
}

// spec: recording R33 voice-prints R2. A broken reference cannot qualify the two-voice check.
@Test func theGateScoreRequiresExactlyTwoReferenceReaders() throws {
    let gate = try gates()
    for count in 1...3 {
        var s = GateScore()
        s.people = count; s.persons = count
        #expect(s.hasExpectedCount(name: "two-voices", gate: gate) == (count == 2))
    }
}

// spec: voice-prints R2 R6. Joining labels can leave two overlapping turns for the same person.
@Test func theGateScoreCountsOverlappingTurnsOfOneReaderOnce() throws {
    let spans = [(speaker: "6930", start: 0.0, end: 10.0), ("1320", 10, 20), ("ru", 20, 30)]
    let turns = [VoiceTurn(speaker: "R", start: 1, end: 6), VoiceTurn(speaker: "S", start: 10, end: 20),
                 VoiceTurn(speaker: "R", start: 0, end: 5)]
    let verdict = linkVerdict(turns, spans: spans)
    #expect(verdict.right == 16 && verdict.english == 20)
    let required = try gates().crossPartsCorrect
    #expect(!verdict.passes(required))
}

// spec: voice-prints R6
@Test func anyRussianTimeOnAnEnglishPersonFailsTheLinkGate() throws {
    let correct = try gates().crossPartsCorrect
    let spans = [(speaker: "6930", start: 0.0, end: 10.0), ("1320", 11, 20), ("ru", 21, 30)]
    let good = [VoiceTurn(speaker: "P", start: 0, end: 10), VoiceTurn(speaker: "Q", start: 11, end: 20), VoiceTurn(speaker: "R", start: 21, end: 30)]
    #expect(linkVerdict(good, spans: spans).passes(correct))
    var joined = good
    joined[1].end = 21.01
    let v = linkVerdict(joined, spans: spans)
    #expect(v.russian > 0 && v.russian < 0.02 && !v.passes(correct), "0.01 s of Russian speech on reader 1320's person")
    #expect(!linkVerdict(good + [VoiceTurn(speaker: "S", start: 5, end: 9)], spans: spans).passes(correct), "reader 6930 as two persons")
}

/// Writes `value` to the file `DELIA_PROBE_OUTPUT` names, when it names one.
private func output(_ value: [String: Any]) throws {
    guard let path = environment["DELIA_PROBE_OUTPUT"], !path.isEmpty else { return }
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted]).write(to: URL(filePath: path))
}

private func rows(_ turns: [VoiceTurn]) -> [[String: Any]] {
    turns.map { ["speaker": $0.speaker, "start": $0.start, "end": $0.end, "printed": $0.print != nil] }
}

private func encoded(_ score: GateScore) throws -> Any {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(score))
}

private func gateRecordings() throws -> [(wav: URL, truth: URL)] {
    let partSeconds = try #require((try transcriptionConfig()["diarization"] as? [String: Any])?["partSeconds"] as? Double)
    let mode = environment["DELIA_GATE_MODE"]
    let meetings = try gateMeetings(mode: mode, dir: environment["DELIA_REAL_CALLS_DIR"], partSamples: samples(partSeconds))
    if meetings.isEmpty { print("The held-out and boundary meetings are skipped: DELIA_GATE_MODE is not set; only the fixtures run.") }
    return ["two-voices", "ami-es2004a"].map { (wav: speech.appending(path: $0 + ".wav"), truth: speech.appending(path: $0 + ".json")) } + meetings
}

private func checkScore(_ s: GateScore, name: String, gate: DiarizerGates) {
    #expect(s.withinFalseSpeechLimits(gate), "\(name): \(s.falseSeconds) s false speech, \(s.falseOverlapSeconds) s false overlap")
    for person in s.speakerCoverage {
        print(String(format: "%@ solo %.2f s, detected %.2f s, right %.2f s", name,
                     person.singleSeconds, person.detectedSeconds, person.rightSeconds))
        #expect(person.passes(gate), "\(name): \(person)")
    }
    #expect(s.hasExpectedCount(name: name, gate: gate), "\(name): \(s.persons) persons for \(s.people) people")
    #expect(s.correct >= (name == "two-voices" ? gate.twoVoicesCorrect : gate.meetingCorrect), "\(name): \(s.correct) right")
}

private func linkRecording() throws -> ([Float], [(speaker: String, start: Double, end: Double)]) {
    let two = try truth(speech.appending(path: "two-voices.json"))
    var audio: [Float] = [], spans: [(speaker: String, start: Double, end: Double)] = []
    for piece in ["two-voices", "fleurs-ru", "librispeech-6930-75918", "two-voices"] {
        let start = seconds(audio.count)
        audio += try readWav(speech.appending(path: piece + ".wav"))
        switch piece {
        case "two-voices": spans += two.map { ($0.speaker, start + $0.start, start + $0.end) }
        case "fleurs-ru": spans.append(("ru", start, seconds(audio.count)))
        default: spans.append(("6930", start, seconds(audio.count)))
        }
        audio += [Float](repeating: 0, count: sampleRate)
    }
    return (audio, spans)
}

@Suite(.serialized, .enabled(if: environment["DELIA_HW_TESTS"] == "1", "loads the sherpa diarizer and diarizes the gate recordings; DELIA_HW_TESTS=1"))
struct SherpaGateTests {
    /// Two voices: exactly two persons and `twoVoicesCorrect` right. A meeting of at least `meetingPeople` people, the
    /// AMI ES2004a fixture and, in the qualification mode DELIA_GATE_MODE names, each meeting of DELIA_REAL_CALLS_DIR
    /// (`gateMeetings`): as many persons as people or one more, and `meetingCorrect` right (`diarizerGates`). Each is scored without the fragment merge (raw) and as the runner
    /// diarizes it (merged); the gates hold for the merged.
    // spec: recording R33 voice-prints R2 R6
    @Test func sherpaDiarizerKeepsThePeopleOfMeetingsApart() async throws {
        let mode = environment["DELIA_GATE_MODE"], gate = try gates()
        let recordings = try gateRecordings()
        let merged = try gateEngine(), raw = try gateEngine(["fragmentLongestSeconds": 0, "fragmentLongestShare": 0])
        try await merged.prepare()
        var results: [String: Any] = [:]
        for (wav, json) in recordings {
            let name = wav.deletingPathExtension().lastPathComponent, audio = try readWav(wav), reference = try truth(json)
            var stages: [String: Any] = [:]
            for (stage, engine) in [("raw", raw), ("merged", merged)] {
                let turns = try await diarized(engine, audio), s = score(reference, turns, gate: gate)
                print(String(format: "%@ %@: %d persons for %d people, %.3f %% of %.2f s right, %d mixed, missed %.2f s, false %.2f s, overlap %.2f of %.2f s, false overlap %.2f s, %d turns, %d prints",
                    name, stage, s.persons, s.people, s.correct * 100, s.singleSeconds, s.mixed, s.missedSeconds, s.falseSeconds, s.overlapFoundSeconds, s.overlapSeconds,
                    s.falseOverlapSeconds, turns.count, turns.filter { $0.print != nil }.count))
                stages[stage] = ["score": try encoded(s), "turns": rows(turns)]
                if stage == "merged" {
                    checkScore(s, name: name, gate: gate)
                }
            }
            results[name] = ["seconds": seconds(audio.count), "stages": stages]
        }
        try output(["mode": mode ?? "", "recordings": results])
    }

    /// Voice-prints R6 calibration: the fixtures in a row, cut into 60 s parts, the parts joined at each link
    /// similarity from .20 to .70: two-voices.wav (readers 6930 and 1320), fleurs-ru.wav (the Russian readers), reader
    /// 6930's English reference, two-voices.wav again, each followed by 1 s of silence. At the configured
    /// `linkSimilarity`, each English reader is one person, the `crossPartsCorrect` share of the English speech is on
    /// the right person, and no English person holds any of the Russian speech (`linkVerdict`).
    // spec: voice-prints R6 recording R33
    @Test func sherpaDiarizerJoinsTheSameVoiceAcrossParts() async throws {
        let (audio, spans) = try linkRecording()
        let configured = try #require((try transcriptionConfig()["diarization"] as? [String: Any])?["linkSimilarity"] as? Double)
        let correct = try gates().crossPartsCorrect
        var results: [String: Any] = [:]
        for similarity in [0.2, 0.3, 0.4, 0.5, 0.6, 0.7] {
            let turns = try await diarized(try gateEngine(["partSeconds": 60, "linkSimilarity": similarity]), audio)
            let v = linkVerdict(turns, spans: spans)
            print(String(format: "link %.2f: %d persons, reader 6930 is %d and 1320 is %d persons, %.3f %% of %.2f s English right, %.3f s Russian in English persons",
                similarity, v.majority.count, v.readers[0], v.readers[1], v.right * 100 / v.english, v.english, v.russian))
            results[String(similarity)] = ["persons": v.majority.count, "readers": ["6930": v.readers[0], "1320": v.readers[1]], "englishSeconds": v.english,
                "englishCorrect": v.right / v.english, "russianInEnglishSeconds": v.russian, "majority": v.majority, "passes": v.passes(correct), "turns": rows(turns)]
            if similarity == configured {
                #expect(v.readers == [1, 1], "each English reader is one person at \(similarity)")
                #expect(v.right >= correct * v.english, "\(v.right) s of \(v.english) s right at \(similarity)")
                #expect(v.russian == 0, "\(v.russian) s of Russian speech in English persons at \(similarity)")
            }
        }
        #expect(results[String(configured)] != nil, "the configured link similarity is measured")
        try output(results)
    }

    /// Require the optional engine itself to pass. A regular-engine fallback cannot qualify it.
    // spec: recording R33 voice-prints R2 R6
    @Test(.enabled(if: environment["DELIA_NEMOTRON_TESTS"] == "1", "also loads the optional speaker model"))
    func nemotronKeepsThePeopleApartAndPrintsTheirVoices() async throws {
        let gate = try gates(), regular = try gateEngine(), rules = try fastSpeakerRules()
        func labels(_ audio: [Float]) async throws -> [VoiceTurn] {
            let turns = try await rules.diarize(using: regular, total: audio.count, read: { offset, count in
                Array(audio[offset..<offset + count])
            }, progress: { _, _ in })
            let printed = try #require(turns)
            #expect(printed.contains { $0.print?.count == 192 })
            #expect(printed.allSatisfy { $0.print == nil || $0.print?.count == 192 })
            return printed
        }
        var results: [String: Any] = [:]
        for (wav, json) in try gateRecordings() {
            let name = wav.deletingPathExtension().lastPathComponent
            let audio = try readWav(wav), turns = try await labels(audio)
            let s = try score(truth(json), turns, gate: gate)
            print(String(format: "%@ Nemotron: %d persons for %d people, %.3f %% right, %d mixed, %d turns, %d prints",
                         name, s.persons, s.people, s.correct * 100, s.mixed, turns.count, turns.filter { $0.print != nil }.count))
            checkScore(s, name: name, gate: gate)
            results[name] = ["seconds": seconds(audio.count), "score": try encoded(s), "turns": rows(turns)]
        }
        let (audio, spans) = try linkRecording()
        let verdict = try await linkVerdict(labels(audio), spans: spans)
        #expect(verdict.passes(gate.crossPartsCorrect))
        try output(["mode": environment["DELIA_GATE_MODE"] ?? "", "recordings": results,
                    "englishCorrect": verdict.right / verdict.english, "russianInEnglishSeconds": verdict.russian])
    }
}
