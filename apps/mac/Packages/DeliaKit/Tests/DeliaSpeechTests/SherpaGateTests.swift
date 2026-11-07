// The sherpa diarizer's acceptance gates, as opt-in hardware tests (docs/development/hardware-tests.md): it plays
// and records nothing, loads the two models from DELIA_MODELS_DIR and diarizes the speech fixtures, and real meetings
// kept outside the repo. Memory comes from `/usr/bin/time -l` around the test process, never from a test.

import DeliaAudio
import DeliaCore
import Foundation
import Testing
@testable import DeliaSpeech

private let environment = ProcessInfo.processInfo.environment
private let speech = checkout.appending(path: "shared/fixtures/speech")

/// A truth turn, from `{"turns": [{"speaker", "startMs", "endMs"}]}`; other keys are ignored.
private struct Truth: Decodable {
    let speaker: String, startMs: Int, endMs: Int
    var start: Double { Double(startMs) / 1000 }
    var end: Double { Double(endMs) / 1000 }
}

private func truth(_ url: URL) throws -> [Truth] {
    struct File: Decodable { let turns: [Truth] }
    return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).turns
}

/// `shared/config/transcription-mac.json`.
private func transcriptionConfig() throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: checkout.appending(path: "shared/config/transcription-mac.json"))) as? [String: Any])
}

/// The configured engine, its `diarization` object changed by `changes`.
private func gateEngine(_ changes: [String: Any] = [:]) throws -> SherpaDiarizationEngine {
    let config = try transcriptionConfig()
    let values = try #require(config["diarization"] as? [String: Any]).merging(changes) { $1 }
    let parameters = try JSONDecoder().decode(DiarizationParameters.self, from: JSONSerialization.data(withJSONObject: values))
    let dir = try #require(environment["DELIA_MODELS_DIR"], "DELIA_MODELS_DIR names the models folder")
    return SherpaDiarizationEngine(
        modelsDir: URL(filePath: dir, directoryHint: .isDirectory), manifest: try modelManifest(), set: try #require(config["diarizerSet"] as? String),
        parameters: parameters, threads: try #require(config["threads"] as? Int), clusterDistance: try #require(config["clusterDistance"] as? Double))
}

private func diarized(_ engine: SherpaDiarizationEngine, _ audio: [Float]) async throws -> [VoiceTurn] {
    try await engine.diarize(total: audio.count, read: { Array(audio[$0..<$0 + $1]) }, progress: { _, _ in })
}

/// How `turns` name the people of `truth` on the 10 ms grid: every point k × 10 ms with `start <= t < end`.
struct GateScore: Encodable {
    var people = 0, persons = 0, mixed = 0
    /// Seconds where exactly one person speaks, and of them on the right person under the best one-to-one mapping.
    var singleSeconds = 0.0, rightSeconds = 0.0, correct = 0.0
    /// Speech with no turn; a turn with no speech.
    var missedSeconds = 0.0, falseSeconds = 0.0
    /// Overlapped speech, the part of it where two turns or more are found, and two turns or more over no overlap.
    var overlapSeconds = 0.0, overlapFoundSeconds = 0.0, falseOverlapSeconds = 0.0
}

private func score(_ truth: [Truth], _ turns: [VoiceTurn]) -> GateScore {
    let people = Set(truth.map(\.speaker)).sorted(), persons = Set(turns.map(\.speaker)).sorted()
    func grid(_ t: Double) -> Int { Int((t * 100 - 1e-9).rounded(.up)) }
    let end = max(grid(truth.map(\.end).max() ?? 0), grid(turns.map(\.end).max() ?? 0))
    var now = [Set<Int>](repeating: [], count: end), found = now
    for t in truth { for k in max(0, grid(t.start))..<max(0, grid(t.end)) { now[k].insert(people.firstIndex(of: t.speaker)!) } }
    for t in turns { for k in max(0, grid(t.start))..<max(0, grid(t.end)) { found[k].insert(persons.firstIndex(of: t.speaker)!) } }
    var both = [[Int]](repeating: [Int](repeating: 0, count: persons.count), count: people.count)
    var s = GateScore(people: people.count, persons: persons.count)
    var single = 0, missed = 0, falseSpeech = 0, overlap = 0, overlapFound = 0, falseOverlap = 0
    for k in 0..<end {
        if now[k].count == 1 { single += 1; for p in found[k] { both[now[k].first!][p] += 1 } }
        if !now[k].isEmpty && found[k].isEmpty { missed += 1 }
        if now[k].isEmpty && !found[k].isEmpty { falseSpeech += 1 }
        if now[k].count > 1 { overlap += 1; if found[k].count > 1 { overlapFound += 1 } } else if found[k].count > 1 { falseOverlap += 1 }
    }
    // Best one-to-one mapping: persons in turn, each to an unused person of the truth or to none.
    var best: [Int: Int] = [0: 0]
    for p in persons.indices {
        var next = best
        for (mask, value) in best { for i in people.indices where mask & 1 << i == 0 { next[mask | 1 << i] = max(next[mask | 1 << i] ?? 0, value + both[i][p]) } }
        best = next
    }
    s.mixed = persons.indices.filter { p in
        let total = people.indices.reduce(0) { $0 + both[$1][p] }
        return total > 100 && people.indices.filter { 5 * both[$0][p] >= total }.count > 1
    }.count
    s.singleSeconds = Double(single) / 100; s.rightSeconds = Double(best.values.max() ?? 0) / 100
    s.correct = single == 0 ? 0 : Double(best.values.max() ?? 0) / Double(single)
    s.missedSeconds = Double(missed) / 100; s.falseSeconds = Double(falseSpeech) / 100
    s.overlapSeconds = Double(overlap) / 100; s.overlapFoundSeconds = Double(overlapFound) / 100; s.falseOverlapSeconds = Double(falseOverlap) / 100
    return s
}

// The scorer the gates rest on, on a hand-counted case: always runs.
// spec: recording R33
@Test func theGateScoreCountsTheTenMillisecondGrid() {
    let truth = [Truth(speaker: "A", startMs: 0, endMs: 1000), Truth(speaker: "B", startMs: 1000, endMs: 2000),
                 Truth(speaker: "A", startMs: 1500, endMs: 2000), Truth(speaker: "A", startMs: 3000, endMs: 3200)]
    let turns = [VoiceTurn(speaker: "X", start: 0, end: 1.2), VoiceTurn(speaker: "Y", start: 1, end: 2), VoiceTurn(speaker: "X", start: 2.5, end: 3)]
    let s = score(truth, turns)
    #expect(s.people == 2 && s.persons == 2 && s.mixed == 0)
    let counted: [Double] = [s.singleSeconds, s.rightSeconds, s.missedSeconds, s.falseSeconds, s.overlapSeconds, s.overlapFoundSeconds, s.falseOverlapSeconds]
    #expect(counted == [1.7, 1.5, 0.2, 0.5, 0.5, 0, 0.2])
    #expect(abs(s.correct - 150.0 / 170) < 1e-12)
    // One person over both people: one is right, and the person is mixed.
    let one = score(truth, [VoiceTurn(speaker: "X", start: 0, end: 3.2)])
    #expect(one.persons == 1 && one.mixed == 1 && one.rightSeconds == 1.2 && one.missedSeconds == 0)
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

@Suite(.serialized, .enabled(if: environment["DELIA_HW_TESTS"] == "1", "loads the sherpa diarizer and diarizes the gate recordings; DELIA_HW_TESTS=1"))
struct SherpaGateTests {
    /// Two voices: exactly two persons and 90 % right. A four-person meeting, the AMI ES2004a fixture and each
    /// `<name>.wav` with its `<name>.json` truth in DELIA_REAL_CALLS_DIR: four or five persons and 80 % right. Each is
    /// scored without the fragment merge (raw) and as the runner diarizes it (merged); the gates hold for the merged.
    // spec: recording R33 voice-prints R2 R6
    @Test func sherpaDiarizerKeepsThePeopleOfMeetingsApart() async throws {
        var recordings = ["two-voices", "ami-es2004a"].map { (speech.appending(path: $0 + ".wav"), speech.appending(path: $0 + ".json")) }
        if let dir = environment["DELIA_REAL_CALLS_DIR"], !dir.isEmpty {
            let files = try FileManager.default.contentsOfDirectory(at: URL(filePath: dir, directoryHint: .isDirectory), includingPropertiesForKeys: nil)
            recordings += files.filter { $0.pathExtension == "wav" }.sorted { $0.path < $1.path }.map { ($0, $0.deletingPathExtension().appendingPathExtension("json")) }
        }
        let merged = try gateEngine(), raw = try gateEngine(["fragmentLongestSeconds": 0])
        try await merged.prepare()
        var results: [String: Any] = [:]
        for (wav, json) in recordings {
            let name = wav.deletingPathExtension().lastPathComponent, audio = try readWav(wav), reference = try truth(json)
            var stages: [String: Any] = [:]
            for (stage, engine) in [("raw", raw), ("merged", merged)] {
                let turns = try await diarized(engine, audio), s = score(reference, turns)
                print(String(format: "%@ %@: %d persons for %d people, %.3f %% of %.2f s right, %d mixed, missed %.2f s, false %.2f s, overlap %.2f of %.2f s, false overlap %.2f s, %d turns, %d prints",
                    name, stage, s.persons, s.people, s.correct * 100, s.singleSeconds, s.mixed, s.missedSeconds, s.falseSeconds, s.overlapFoundSeconds, s.overlapSeconds,
                    s.falseOverlapSeconds, turns.count, turns.filter { $0.print != nil }.count))
                stages[stage] = ["score": try encoded(s), "turns": rows(turns)]
                if stage == "merged" {
                    let people = name == "two-voices" ? s.people...s.people : s.people...s.people + 1
                    #expect(people.contains(s.persons), "\(name): \(s.persons) persons for \(s.people) people")
                    #expect(s.correct >= (name == "two-voices" ? 0.9 : 0.8), "\(name): \(s.correct) right")
                }
            }
            results[name] = ["seconds": seconds(audio.count), "stages": stages]
        }
        try output(results)
    }

    /// Voice-prints R6 calibration: the fixtures in a row, cut into 60 s parts, the parts joined at each link
    /// similarity from .20 to .70: two-voices.wav (readers 6930 and 1320), fleurs-ru.wav (the Russian readers), reader
    /// 6930's English reference, two-voices.wav again, each followed by 1 s of silence. At the configured
    /// `linkSimilarity`, each English reader is one person, 85 % of the English speech is on the right person, and no
    /// English person holds 1 s or more of the Russian speech.
    // spec: voice-prints R6 recording R33
    @Test func sherpaDiarizerJoinsTheSameVoiceAcrossParts() async throws {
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
        func overlap(_ t: VoiceTurn, _ reader: String) -> Double {
            spans.filter { $0.speaker == reader }.reduce(0) { $0 + max(0, min(t.end, $1.end) - max(t.start, $1.start)) }
        }
        let configured = try #require((try transcriptionConfig()["diarization"] as? [String: Any])?["linkSimilarity"] as? Double)
        var results: [String: Any] = [:]
        for similarity in [0.2, 0.3, 0.4, 0.5, 0.6, 0.7] {
            let turns = try await diarized(try gateEngine(["partSeconds": 60, "linkSimilarity": similarity]), audio)
            // Each person stands for the reader it overlaps most.
            var majority: [String: String] = [:]
            for person in Set(turns.map(\.speaker)) {
                let mine = turns.filter { $0.speaker == person }
                majority[person] = ["6930", "1320", "ru"].max { a, b in mine.reduce(0) { $0 + overlap($1, a) } < mine.reduce(0) { $0 + overlap($1, b) } }
            }
            let english = spans.filter { $0.speaker != "ru" }.reduce(0) { $0 + $1.end - $1.start }
            let right = turns.filter { majority[$0.speaker] != "ru" }.reduce(0) { $0 + overlap($1, majority[$1.speaker]!) }
            let russian = turns.filter { majority[$0.speaker] != "ru" }.reduce(0) { $0 + overlap($1, "ru") }
            let readers = ["6930", "1320"].map { r in majority.values.filter { $0 == r }.count }
            print(String(format: "link %.2f: %d persons, reader 6930 is %d and 1320 is %d persons, %.3f %% of %.2f s English right, %.2f s Russian in English persons",
                similarity, majority.count, readers[0], readers[1], right * 100 / english, english, russian))
            results[String(similarity)] = ["persons": majority.count, "readers": ["6930": readers[0], "1320": readers[1]], "englishSeconds": english,
                "englishCorrect": right / english, "russianInEnglishSeconds": russian, "majority": majority, "turns": rows(turns)]
            if similarity == configured {
                #expect(readers == [1, 1], "each English reader is one person at \(similarity)")
                #expect(right >= 0.85 * english, "\(right) s of \(english) s right at \(similarity)")
                #expect(russian < 1, "\(russian) s of Russian speech in English persons at \(similarity)")
            }
        }
        #expect(results[String(configured)] != nil, "the configured link similarity is measured")
        try output(results)
    }
}
