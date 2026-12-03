// Replays shared/fixtures/voices/ (docs/specs/voice-prints.md R7 to R9, section Fixtures) strictly: each file's shape is
// checked first (FixtureShape.swift), so a key misspelt or missing, a wrong type or an omitted null fails instead of reading
// as absent; an empty case, step or speaker list, rules other than the file's own and a missing or extra file fail too.
// Also reads shared/config/voices.json, whose keys are a case's params and `sameVoiceSimilarity`.
import Foundation
import Testing
import DeliaCore // not @testable: the App and its tests see only what is public

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private let folder = shared.appending(path: "fixtures/voices")

enum VoicesShapes {
    private static let rules = Shape.list(.string)
    private static let values: [String: Shape] = ["similarity": .number, "margin": .number, "inviteeBonus": .number,
                                                  "minSpeechSeconds": .number, "maxPrints": .number, "maxVoices": .number]
    private static let params = Shape.object(values)
    /// The shipped file: a case's params and `sameVoiceSimilarity`, which no code reads yet.
    static let config = Shape.object(values.merging(["sameVoiceSimilarity": .number]) { $1 })
    private static let kept = Shape.object(["note": .string, "speaker": .string, "startMs": .number, "model": .string, "q15": .list(.number)])
    private static let voices = Shape.list(.object(["id": .string, "name": .string, "prints": .list(kept)]))
    private static let print = Shape.null(.object(["model": .string, "q15": .list(.number)]))
    static let centroid = Shape.object(["rules": rules, "cases": .list(.object([
        "name": .string, "model": .string, "prints": .list(kept), "expected": .null(.list(.number)),
    ]))])
    static let remember = Shape.object(["rules": rules, "model": .string, "params": params, "cases": .list(.object([
        "name": .string, "voices": voices, "expected": voices, "steps": .list(.object([
            "note": .string, "speaker": .string, "startMs": .number, "name": .null(.string), "isMe": .bool, "speechS": .number,
            "print": print, "voice": .string,
        ])),
    ], optional: ["params": params]))])
    static let recognise = Shape.object(["rules": rules, "model": .string, "params": params, "cases": .list(.object([
        "name": .string, "voices": voices, "people": .list(.string), "expected": .any,
        "speakers": .list(.object(["id": .string, "isMe": .bool, "speechS": .number, "print": print])),
    ], optional: ["params": params]))])
}

private func load<T: Decodable>(_ type: T.Type, _ name: String, _ shape: Shape) throws -> T {
    try JSONDecoder().decode(type, from: shaped(Data(contentsOf: folder.appending(path: name)), shape, name))
}

private struct Centroids: Decodable {
    struct Case: Decodable { let name, model: String; let prints: [RememberedPrint]; let expected: [Double]? }
    let rules: [String]; let cases: [Case]
}
private struct Remembers: Decodable {
    struct Step: Decodable {
        let note, speaker: String; let startMs: Int64; let name: String?; let isMe: Bool; let speechS: Double
        let print: StoredVoicePrint?; let voice: String
    }
    struct Case: Decodable { let name: String; let params: VoicesConfig?; let voices: [StoredVoice]; let steps: [Step]; let expected: [StoredVoice] }
    let rules: [String]; let model: String; let params: VoicesConfig; let cases: [Case]
}
private struct Recognises: Decodable {
    struct Speaker: Decodable { let id: String; let isMe: Bool; let speechS: Double; let print: StoredVoicePrint? }
    struct Case: Decodable {
        let name: String; let params: VoicesConfig?; let voices: [StoredVoice]; let people: [String]; let speakers: [Speaker]
        let expected: [String: String]
    }
    let rules: [String]; let model: String; let params: VoicesConfig; let cases: [Case]
}

// spec: voice-prints R7
@Test func theVoicesFolderHoldsItsThreeFiles() throws {
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path()).filter { $0.hasSuffix(".json") }
    #expect(Set(names) == ["centroid.json", "remember.json", "recognise.json"])
}

// spec: voice-prints R7
@Test func everyVoiceCentroidCase() throws {
    let f = try load(Centroids.self, "centroid.json", VoicesShapes.centroid)
    try #require(f.rules == ["R7"] && !f.cases.isEmpty)
    for c in f.cases {
        let actual = voiceCentroid(prints: c.prints, model: c.model)
        if let expected = c.expected {
            let actual = try #require(actual, "\(c.name)")
            #expect(actual.count == expected.count && zip(actual, expected).allSatisfy { abs(Double($0) - $1) <= 1e-6 }, "\(c.name): \(actual)")
        } else {
            #expect(actual == nil, "\(c.name)")
        }
    }
}

// spec: voice-prints R7 R8
@Test func everyRememberCase() throws {
    let f = try load(Remembers.self, "remember.json", VoicesShapes.remember)
    try #require(f.rules == ["R8"] && !f.cases.isEmpty)
    for c in f.cases {
        try #require(!c.steps.isEmpty, "\(c.name)")
        let after = c.steps.reduce(c.voices) { voices, s in
            remembering(voices, naming: VoiceNaming(note: s.note, startMs: s.startMs,
                                                    speaker: VoiceSpeaker(id: s.speaker, isMe: s.isMe, speechSeconds: s.speechS, print: s.print),
                                                    name: s.name, newVoice: s.voice),
                        model: f.model, parameters: c.params ?? f.params)
        }
        #expect(after == c.expected, "\(c.name)")
    }
}

// spec: voice-prints R7 R9
@Test func everyRecogniseCase() throws {
    let f = try load(Recognises.self, "recognise.json", VoicesShapes.recognise)
    try #require(f.rules == ["R9"] && !f.cases.isEmpty)
    for c in f.cases {
        try #require(!c.speakers.isEmpty, "\(c.name)")
        let speakers = c.speakers.map { VoiceSpeaker(id: $0.id, isMe: $0.isMe, speechSeconds: $0.speechS, print: $0.print) }
        #expect(recognising(speakers: speakers, voices: c.voices, people: c.people, model: f.model, parameters: c.params ?? f.params) == c.expected,
                "\(c.name)")
    }
}

// spec: voice-prints R8 R9
@Test func aVoicesCaseOfAnotherShapeFails() throws {
    let remember = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "remember.json"))) as? NSDictionary)
    #expect(misfits(remember, VoicesShapes.remember).isEmpty)
    let broken = try #require(remember.mutableCopy() as? NSMutableDictionary), cases = try #require((broken["cases"] as? NSArray)?.mutableCopy() as? NSMutableArray)
    let first = try #require((cases[0] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary)
    let steps = try #require((first["steps"] as? NSArray)?.mutableCopy() as? NSMutableArray)
    let step = try #require((steps[0] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary)
    step["speechs"] = step["speechS"]; step["speechS"] = nil; step["name"] = nil; step["isMe"] = 0
    steps[0] = step; first["steps"] = steps; cases[0] = first; broken["cases"] = cases
    #expect(misfits(broken, VoicesShapes.remember) == ["$.cases[0].steps[0].name: missing", "$.cases[0].steps[0].speechS: missing",
                                                       "$.cases[0].steps[0].isMe: not true or false", "$.cases[0].steps[0].speechs: unknown"])
    // A whole number read as one: a fraction where startMs or q15 is decoded fails the decode.
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(RememberedPrint.self, from: Data(#"{"note":"n","speaker":"p","startMs":1.5,"model":"m","q15":[1]}"#.utf8)) }
}

// The shipped values have exactly the keys a case's params have.
// spec: voice-prints R8 R9
@Test func theShippedVoicesConfigReads() throws {
    let data = try shaped(Data(contentsOf: shared.appending(path: "config/voices.json")), VoicesShapes.config, "voices.json")
    let config = try JSONDecoder().decode(VoicesConfig.self, from: data)
    #expect(config.similarity > 0 && config.margin >= 0 && config.inviteeBonus >= 0 && config.minSpeechSeconds >= 0)
    #expect(config.maxPrints > 0 && config.maxVoices > 0)
}

// An App test passes parameters of its own, so they are made without decoding JSON.
// spec: voice-prints R9
@Test func voicesParametersAreMadeOutsideThePackage() {
    let strict = VoicesConfig(similarity: 0.7, margin: 0.1, inviteeBonus: 0.1, minSpeechSeconds: 20, maxPrints: 8, maxVoices: 300)
    let p2 = VoiceSpeaker(id: "p2", isMe: false, speechSeconds: 60, print: StoredVoicePrint(model: "m", q15: [32269, 5690]))
    let anna = StoredVoice(id: "v", name: "Anna", prints: [RememberedPrint(note: "n", speaker: "p2", startMs: 0, model: "m", q15: [32767, 0])])
    #expect(recognising(speakers: [p2], voices: [anna], people: [], model: "m", parameters: strict) == ["p2": "v"])
}
