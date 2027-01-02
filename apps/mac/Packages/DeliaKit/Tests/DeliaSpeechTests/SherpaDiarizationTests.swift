// The sherpa-onnx diarizer adapter without its models: the installation it requires before any sherpa-onnx call,
// silence that never loads it, and how its parts' turns are joined (docs/specs/recording.md R33,
// docs/specs/voice-prints.md R1, R2, R6, R10).

import DeliaCore
import Foundation
import Testing
@testable import DeliaSpeech

private let diarizerSet = "diarizer-pyannote3-campplus"

/// The `diarization` object of `shared/config/transcription-mac.json`, with `changes` applied.
private func diarizationParameters(_ changes: [String: Any] = [:]) throws -> DiarizationParameters {
    let config = try transcriptionConfig()
    let values = try #require(config["diarization"] as? [String: Any]).merging(changes) { $1 }
    return try JSONDecoder().decode(DiarizationParameters.self, from: JSONSerialization.data(withJSONObject: values))
}

/// The adapter, smoke test and meeting gates must use the same settings as a recording.
func configuredSherpaEngine(_ dir: URL, changes: [String: Any] = [:]) throws -> SherpaDiarizationEngine {
    let settings = try transcriptionConfig()
    return SherpaDiarizationEngine(
        modelsDir: dir, manifest: try modelManifest(), set: try #require(settings["diarizerSet"] as? String),
        parameters: try diarizationParameters(changes), threads: try #require(settings["threads"] as? Int),
        clusterDistance: try #require(settings["clusterDistance"] as? Double))
}

// spec: recording R33, voice-prints R2
@Test func theTestDiarizerUsesTheShippedClusteringAndFragmentSettings() throws {
    let json = try Data(contentsOf: checkout.appending(path: "shared/config/transcription-mac.json"))
    let config = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
    let adapter = try configuredSherpaEngine(checkout)
    #expect(adapter.set == config["diarizerSet"] as? String)
    #expect(adapter.threads == config["threads"] as? Int)
    #expect(adapter.clusterDistance == config["clusterDistance"] as? Double)
    let parameters = try #require(config["diarization"] as? [String: Any])
    let p = adapter.parameters
    #expect(p.fragmentLongestSeconds == parameters["fragmentLongestSeconds"] as? Double)
    #expect(p.fragmentLongestShare == parameters["fragmentLongestShare"] as? Double)
    #expect(p.fragmentLongestLimitSeconds == parameters["fragmentLongestLimitSeconds"] as? Double)
    #expect(p.segmentationStepRatio == parameters["segmentationStepRatio"] as? Double)
    #expect(p.mergeSimilarity == parameters["mergeSimilarity"] as? Double)
}

/// A short-turn participant still contributes substantially even if a much longer presentation dominates the part.
// spec: recording R33, voice-prints R2
@Test func aRegularParticipantKeepsTheirVoiceEvenWhenAllTheirTurnsAreBrief() throws {
    let settings = try diarizationParameters()
    for duration in [2.0, 5.0] {
        var turns: [VoiceTurn] = []
        for i in 1...30 {
            let end = Double(i * 60)
            turns.append(VoiceTurn(speaker: "A", start: end - 60, end: end - duration))
            turns.append(VoiceTurn(speaker: "B", start: end - duration, end: end))
        }
        let assigned = mergingFragments(turns, parameters: settings.fragments(in: turns))
        #expect(assigned.filter { $0.speaker == "B" }.count == 30)
    }
}

// spec: recording R33
@Test func aMissingDiarizerIsUnavailable() async throws {
    let tmp = try tempDir("sherpa-missing")
    defer { try? FileManager.default.removeItem(at: tmp) }
    await #expect(throws: ModelAvailabilityError.unavailable(diarizerSet)) { try await configuredSherpaEngine(tmp).prepare() }
    let speech = [Float](repeating: 0.1, count: samples(3))
    await #expect(throws: ModelAvailabilityError.unavailable(diarizerSet)) {
        _ = try await configuredSherpaEngine(tmp).diarize(total: speech.count, read: { Array(speech[$0..<$0 + $1]) }, progress: { _, _ in })
    }
}

/// Files of the manifest's sizes but not its bytes never reach sherpa-onnx: the set is not installed.
// spec: recording R33
@Test func aDiarizerFileOfTheRightSizeButOtherBytesIsUnavailable() async throws {
    let tmp = try tempDir("sherpa-corrupt")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try writeSet(diarizerSet, in: tmp, manifest: try modelManifest())
    #expect(try setDir(tmp, set: diarizerSet, manifest: modelManifest()).lastPathComponent == diarizerSet, "sizes alone pass")
    await #expect(throws: ModelAvailabilityError.unavailable(diarizerSet)) { try await configuredSherpaEngine(tmp).prepare() }
}

/// An absent or invalid installation is `unavailable`: no folder, a missing file, a folder where a file belongs, a
/// file of another size. A file or folder that cannot be read is a failure with a code, never a missing model.
// spec: recording R33 models R6
@Test func anUnreadableDiarizerFileIsAFailureNotAMissingModel() async throws {
    let tmp = try tempDir("sherpa-unreadable")
    defer {
        chmod(tmp.appending(path: diarizerSet).path(percentEncoded: false), 0o755)
        try? FileManager.default.removeItem(at: tmp)
    }
    let manifest = try modelManifest()
    try writeSet(diarizerSet, in: tmp, manifest: manifest)
    let set = tmp.appending(path: diarizerSet), embedding = set.appending(path: "embedding.onnx")
    let segmentation = set.appending(path: "segmentation.int8.onnx")
    let unreadable = SpeechError.loadFailed("model-unreadable")
    // A file the user cannot read: the first one checked, since the written bytes are not the manifest's.
    #expect(chmod(segmentation.path(percentEncoded: false), 0o000) == 0)
    await #expect(throws: unreadable) { try await configuredSherpaEngine(tmp).prepare() }
    #expect(chmod(segmentation.path(percentEncoded: false), 0o644) == 0)
    // A set folder that cannot be searched.
    #expect(chmod(set.path(percentEncoded: false), 0o000) == 0)
    await #expect(throws: unreadable) { try await configuredSherpaEngine(tmp).prepare() }
    #expect(chmod(set.path(percentEncoded: false), 0o755) == 0)
    // Invalid installations.
    try FileManager.default.removeItem(at: embedding)
    await #expect(throws: ModelAvailabilityError.unavailable(diarizerSet), "a missing file") { try await configuredSherpaEngine(tmp).prepare() }
    try FileManager.default.createDirectory(at: embedding, withIntermediateDirectories: false)
    await #expect(throws: ModelAvailabilityError.unavailable(diarizerSet), "a folder for a file") { try await configuredSherpaEngine(tmp).prepare() }
    try FileManager.default.removeItem(at: embedding)
    try Data([1, 2, 3]).write(to: embedding)
    await #expect(throws: ModelAvailabilityError.unavailable(diarizerSet), "another size") { try await configuredSherpaEngine(tmp).prepare() }
}

// spec: recording R33
@Test func silenceNeverLoadsTheDiarizer() async throws {
    let tmp = try tempDir("sherpa-silent")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let silence = [Float](repeating: 0, count: samples(5))
    let reached = Reached()
    let turns = try await configuredSherpaEngine(tmp).diarize(total: silence.count, read: { Array(silence[$0..<$0 + $1]) }, progress: { done, total in await reached.set(done, total) })
    #expect(turns.isEmpty)
    #expect(await reached.value == (silence.count, silence.count))
}

private actor Reached {
    var value: (Int, Int) = (0, 0)
    func set(_ done: Int, _ total: Int) { value = (done, total) }
}

/// The length of a pause must not change a voice's status. Count each speaker in an overlap, keep the lower and
/// upper bounds inclusive, and let the raw gate see every voice before the fragment pass.
// spec: recording R33, voice-prints R2
@Test func theFragmentThresholdUsesOnlySpeechInTheCurrentPart() async throws {
    func labels(_ first: Double, _ second: Double, raw: Bool = false) async throws -> [String] {
        let p = try diarizationParameters([
            "fragmentLongestSeconds": raw ? 0 : 3, "fragmentLongestShare": raw ? 0.0 : 0.2,
            "fragmentLongestLimitSeconds": 6, "fragmentTotalSeconds": 20,
        ])
        let turns = try await diarizeParts(total: samples(40), read: { _, count in [Float](repeating: 0.1, count: count) },
            parameters: p, progress: { _, _ in }) { _ in
                [VoiceTurn(speaker: "A", start: 0, end: first), VoiceTurn(speaker: "B", start: 0, end: second)]
            }
        return turns.map(\.speaker)
    }
    #expect(try await labels(6, 2) == ["0:A", "0:A"])
    #expect(try await labels(6, 3) == ["0:A", "0:B"])
    #expect(try await labels(14, 3) == ["0:A", "0:A"])
    #expect(try await labels(30, 6) == ["0:A", "0:B"])
    #expect(try await labels(30, 1, raw: true) == ["0:A", "0:B"])
}

/// A native inference can finish after the user cancels. Never publish that part or return it as a success.
// spec: recording R12 R33
@Test func cancellingDuringTheLastPartStopsBeforePublishingItsProgress() async throws {
    let p = try diarizationParameters(), reached = Reached()
    let result = await Task {
        try await diarizeParts(total: samples(4), read: { _, count in [Float](repeating: 0.1, count: count) },
            parameters: p, progress: { done, total in await reached.set(done, total) }) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return [VoiceTurn(speaker: "A", start: 0, end: 3)]
            }
    }.result
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(await reached.value == (0, 0))
}

// spec: recording R12 R33
@Test func cancellationFromTheLastProgressCallbackStopsBeforeLinkingPeople() async throws {
    let p = try diarizationParameters()
    let result = await Task {
        try await diarizeParts(total: samples(4), read: { _, count in [Float](repeating: 0, count: count) },
            parameters: p, progress: { _, _ in withUnsafeCurrentTask { $0?.cancel() } }) { _ in [] }
    }.result
    #expect(throws: CancellationError.self) { try result.get() }
}

/// Overlapping turns of each part keep their times, moved onto the recording; parts too short or silent are never
/// diarized; an empty part gives no turns, and a failed part fails the whole run instead of counting as silence.
// spec: recording R33 voice-prints R2 R6
@Test func overlappingTurnsAreKeptUntrimmedAcrossParts() async throws {
    let p = try diarizationParameters(["partSeconds": 3, "minSeconds": 2, "cutSearchSeconds": 1])
    // Speech, a silence long enough to be a part of its own, speech: four parts of at most 3 s.
    let audio = [Float](repeating: 0.1, count: samples(2.9)) + [Float](repeating: 0, count: samples(3.1))
        + [Float](repeating: 0.1, count: samples(2.9))
    let read: @Sendable (Int, Int) throws -> [Float] = { Array(audio[$0..<$0 + $1]) }
    let chunks = try planChunks(total: audio.count, plan: ChunkPlan(maxSamples: samples(3), quietWindow: samples(0.1), search: samples(1)), read: read)
    #expect(chunks.map(\.silent) == [false, true, false, false])
    let diarized = chunks.filter { !$0.silent && seconds($0.count) >= 2 }
    #expect(diarized.count == 2, "the silent part and the last one, under 2 s, are skipped")
    let seen = Parts()
    let turns = try await diarizeParts(total: audio.count, read: read, parameters: p, progress: { _, _ in }) { part in
        await seen.add(part.count)
        return [VoiceTurn(speaker: "A", start: 0.2, end: 1.8), VoiceTurn(speaker: "B", start: 1, end: 2)]
    }
    #expect(await seen.counts == diarized.map(\.count))
    #expect(turns.map { [$0.start, $0.end] } == diarized.flatMap { c in [[0.2, 1.8], [1, 2]].map { $0.map { $0 + seconds(c.offset) } } })
    #expect(turns.map(\.speaker) == ["0:A", "0:B", "1:A", "1:B"], "no print, no link")

    let empty = try await diarizeParts(total: audio.count, read: read, parameters: p, progress: { _, _ in }) { _ in [] }
    #expect(empty.isEmpty)
    struct Inference: Error {}
    await #expect(throws: Inference.self) {
        _ = try await diarizeParts(total: audio.count, read: read, parameters: p, progress: { _, _ in }) { _ in throw Inference() }
    }
}

/// One voice the diarizer split in two, whose prints are alike, is one person, in a recording of one part too.
// spec: recording R33 voice-prints R10
@Test func alikeVoicesOfOnePartAreOnePerson() async throws {
    let audio = [Float](repeating: 0.1, count: samples(20)), p = try diarizationParameters()
    let turns = try await diarizeParts(total: audio.count, read: { Array(audio[$0..<$0 + $1]) }, parameters: p, progress: { _, _ in }) { _ in
        [VoiceTurn(speaker: "A", start: 0, end: 5, print: [1, 0]), VoiceTurn(speaker: "B", start: 5, end: 10, print: [0.99, 0.141]),
         VoiceTurn(speaker: "C", start: 10, end: 15, print: [0, 1])]
    }
    #expect(turns.map(\.speaker) == ["0:A", "0:A", "0:C"])
}

private actor Parts {
    var counts: [Int] = []
    func add(_ count: Int) { counts.append(count) }
}

/// CAM++ gives 192 values; a print of any other size fails the run and a nonfinite one is no print.
// spec: voice-prints R1
@Test func aCamPlusPlusPrintHas192FiniteValues() throws {
    #expect(try checkedEmbedding([Float](repeating: 1, count: 192), dimensions: 192)?.count == 192)
    #expect(try checkedEmbedding([Float](repeating: .nan, count: 192), dimensions: 192) == nil)
    #expect(throws: SpeechError.loadFailed("diarize-failed")) { try checkedEmbedding([Float](repeating: 1, count: 256), dimensions: 192) }
}

/// sherpa-onnx times whole segmentation frames, so a part's last turn can end a little past the part (59.971 s in a
/// 59.95 s part): it ends with the part. A turn wholly past the part is the padding of its last window, not speech;
/// an invalid time fails the run.
// spec: recording R33
@Test func aSegmentEndsWithItsPart() throws {
    #expect(try segmentTurn(speaker: 4, start: 42.5897, end: 59.971, partSeconds: 59.95) == VoiceTurn(speaker: "4", start: Double(Float(42.5897)), end: 59.95))
    #expect(try segmentTurn(speaker: 0, start: 1, end: 2, partSeconds: 59.95) == VoiceTurn(speaker: "0", start: 1, end: 2))
    #expect(try segmentTurn(speaker: 1, start: 59.96, end: 59.98, partSeconds: 59.95) == nil)
    for (start, end) in [(Float.nan, 1), (0, .infinity), (-0.5, 1), (2, 1), (1, 1)] as [(Float, Float)] {
        #expect(throws: SpeechError.loadFailed("diarize-failed")) { try segmentTurn(speaker: 0, start: start, end: end, partSeconds: 59.95) }
    }
}

/// The linked sherpa-onnx is the release `shared/config/sherpa-diarizer-mac.json` pins, so a pin change cannot pass
/// with an old framework.
// spec: voice-prints R4
@Test func theLinkedSherpaOnnxIsThePinnedRelease() throws {
    struct Pin: Decodable { let version: String }
    let pin = try JSONDecoder().decode(Pin.self, from: Data(contentsOf: checkout.appending(path: "shared/config/sherpa-diarizer-mac.json")))
    #expect(sherpaOnnxVersion() == pin.version)
}

/// The configured print fingerprint is the one derived from its inputs: the set's file hashes, the linked sherpa-onnx
/// version and how a print is made. A change to any of them changes it, so the config cannot drift.
// spec: voice-prints R4
@Test func theConfiguredFingerprintIsDerivedFromItsInputs() throws {
    struct Config: Decodable {
        struct Diarization: Decodable { let printMaxSeconds: Double }
        let diarizerSet: String, fingerprint: String, diarization: Diarization
    }
    let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: checkout.appending(path: "shared/config/transcription-mac.json")))
    let manifest = try modelManifest()
    let derived = sherpaPrintFingerprint(manifest: manifest, set: config.diarizerSet, printMaxSeconds: config.diarization.printMaxSeconds)
    #expect(derived == config.fingerprint)
    #expect(derived.count == 64 && derived.allSatisfy(\.isHexDigit))
    #expect(sherpaPrintFingerprint(manifest: manifest, set: config.diarizerSet, printMaxSeconds: 5) != derived, "the print window")
    #expect(sherpaPrintFingerprint(manifest: manifest, set: config.diarizerSet, printMaxSeconds: config.diarization.printMaxSeconds, version: "1.13.8") != derived, "the sherpa-onnx version")
    let other = try ModelManifest(json: Data(#"[{"name": "diarizer-pyannote3-campplus/embedding.onnx", "size": 1, "sha256": "\#(String(repeating: "0", count: 64))"}]"#.utf8))
    #expect(sherpaPrintFingerprint(manifest: other, set: config.diarizerSet, printMaxSeconds: config.diarization.printMaxSeconds) != derived, "the model hashes")
}
