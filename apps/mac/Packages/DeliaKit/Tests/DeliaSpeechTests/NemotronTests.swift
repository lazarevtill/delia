// The optional Mac speaker model. These tests use frame masks and synthetic probabilities, never a microphone.
import DeliaCore
import Foundation
import Testing
@testable import DeliaSpeech

func fastSpeakerRules() throws -> NemotronSettings {
    let config = try transcriptionConfig()
    let object = try #require(config["nemotron"] as? [String: Any])
    return try JSONDecoder().decode(NemotronSettings.self, from: JSONSerialization.data(withJSONObject: object))
}

// spec: recording R33. One bit per voice on the model's 10 ms grid. Saturation uses the regular engine.
@Test func theStreamingModelKeepsOverlapAndDefersToTheRegularEngineAtCapacity() throws {
    struct Example: Decodable {
        let name: String, runs: [[Int]], turns: [[Int]]?, fallback: Bool?
    }
    let file = checkout.appending(path: "shared/fixtures/mac-speakers/stream.json")
    let cases = try JSONDecoder().decode([Example].self, from: Data(contentsOf: file))
    let rules = try fastSpeakerRules()
    #expect(!cases.isEmpty)
    for row in cases {
        let masks = row.runs.flatMap { Array(repeating: UInt8($0[0]), count: $0[1]) }
        let result = try rules.turns(masks + [0], total: masks.count * 160)
        if row.fallback == true {
            #expect(result == nil, "\(row.name)")
        } else {
            let expected = try #require(row.turns).map { VoiceTurn(speaker: String($0[0]), start: Double($0[1]) / 100, end: Double($0[2]) / 100) }
            #expect(result == expected, "\(row.name)")
        }
    }
}

// spec: recording R33. The model may return one last partial frame. No turn can run past the source.
@Test func theStreamingGridChecksValuesShapeDurationAndTheLastPartialFrame() throws {
    let rules = try fastSpeakerRules()
    let threshold = rules.threshold
    var frames = [UInt8]()
    try rules.append([threshold, threshold.nextUp, 0, 0, 0, 0, 0, 1], frames: 1, to: &frames)
    #expect(frames == [130])
    for bad in [[Float](repeating: 1, count: 7), [0, 0, 0, 0, Float.nan, 0, 0, 0],
                [0, 0, 0, 0, 0, 0, 0, Float.infinity], [0, -1, 0, 0, 0, 0, 0, 0]] {
        #expect(throws: SpeechError.self) { try rules.append(bad, frames: 1, to: &frames) }
    }
    #expect(throws: SpeechError.self) { try rules.append(Array(repeating: 0, count: 8), frames: 3, to: &frames) }
    #expect(throws: SpeechError.self) { try rules.turns([1, 1, 1], total: 16000) }
    // 160 samples per hop, center padding adds 112 samples. A non-integral hop can yield two extra frames.
    for (samples, count) in [(16000, 101), (16047, 101), (16048, 102), (16159, 102), (16160, 102), (849040, 5308)] {
        let masks = Array(repeating: UInt8(1), count: count)
        #expect(try rules.turns(masks, total: samples) == [VoiceTurn(speaker: "0", start: 0, end: seconds(samples))])
        #expect(throws: SpeechError.self) { try rules.turns(Array(masks.dropLast()), total: samples) }
        #expect(throws: SpeechError.self) { try rules.turns(masks + [0], total: samples) }
    }
    let turns = try #require(try rules.turns(Array(repeating: 1, count: 101), total: 16007))
    #expect(turns == [VoiceTurn(speaker: "0", start: 0, end: seconds(16007))])
}

// spec: recording R33. A stop must be observed before postprocessing or falling back.
@Test func aCancelledSpeakerPassCannotStartProcessingAnotherFrame() async throws {
    let rules = try fastSpeakerRules()
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try rules.turns(Array(repeating: 255, count: 50), total: 8000)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

// spec: recording R33. Silence in more than one window never loads the optional model or computes a print.
@Test func fastSpeakerSilenceAndReadErrorsDoNotOpenTheModel() async throws {
    let root = try tempDir("no-speaker-model")
    defer { try? FileManager.default.removeItem(at: root) }
    let rules = try fastSpeakerRules(), regular = try configuredSherpaEngine(root)
    let size = samples(try rules.configuration().chunkSeconds)
    let length = 2 * size + 37
    let turns = try await rules.diarize(using: regular, total: length, read: { offset, count in
        #expect(count > 0 && count <= size && offset + count <= length)
        return [Float](repeating: 0, count: count)
    }, progress: { done, total in
        #expect(done == length && total == length)
    })
    #expect(turns == [])
    await #expect(throws: SpeechError.loadFailed("audio-unreadable")) {
        _ = try await rules.diarize(using: regular, total: length, read: { offset, count in
            [Float](repeating: 0, count: offset < size ? count : count - 1)
        }, progress: { _, _ in Issue.record("reported completion despite a short read") })
    }
    await #expect(throws: NemotronError.unavailable) {
        _ = try await rules.diarize(using: regular, total: length, read: { offset, count in
            [Float](repeating: offset < size ? 0 : 0.25, count: count)
        }, progress: { _, _ in Issue.record("missing model hid non-silence") })
    }
}
