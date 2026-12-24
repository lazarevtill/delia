// The download of the model that reads Chinese (docs/specs/speech.md R14) over the held stand-in, which downloads nothing.
import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import Observation
import Testing

/// What setup and the calls say, observed as the app's are.
@MainActor @Observable private final class Allowed { var wanted: Bool; init(_ wanted: Bool) { self.wanted = wanted } }

@MainActor private func chinese(_ held: HeldOnThisMac, _ allowed: Allowed, roomy: Bool = true) -> (model: ChineseModel, codes: Shared<[String]>) {
    let operations = held.operations(size: 1000), codes = Shared<[String]>([])
    let model = ChineseModel(installed: operations.installed, download: operations.download, cancel: operations.cancel, roomy: { roomy },
                             watch: operations.watch, wanted: { allowed.wanted })
    model.log = { codes.value.append($0) }
    return (model, codes)
}

// spec: speech R14: it downloads by itself once setup is complete, a call stops it, and it goes on when the call ends
@MainActor @Test(.timeLimit(.minutes(1))) func theModelThatReadsChineseDownloadsOnceSetupIsCompleteAndNoCallIsOn() async throws {
    let held = HeldOnThisMac(), allowed = Allowed(false), (model, codes) = chinese(held, allowed)
    await model.start()
    #expect(held.steps.isEmpty && model.percent == nil, "not even the connection is read before setup is complete")
    allowed.wanted = true
    try await waitUntil { held.downloading && model.percent == 40 }
    #expect(held.steps == ["watch", "download"])
    allowed.wanted = false // a call starts
    try await waitUntil { !held.downloading && model.percent == nil }
    #expect(held.steps == ["watch", "download", "unwatch", "cancel"])
    allowed.wanted = true
    try await waitUntil { held.downloading && model.percent == 40 }
    held.land()
    try await waitUntil { model.percent == nil }
    #expect(held.steps.suffix(3) == ["watch", "download", "unwatch"] && codes.value.isEmpty, "\(held.steps), \(codes.value)")
    allowed.wanted = false; allowed.wanted = true
    for _ in 0..<20 { await Task.yield() }
    #expect(held.steps.last == "unwatch", "in place, nothing more is asked")
}

// spec: speech R14: a call that ends while the download it stopped still unwinds asks the stop again; the next download waits for
// that stop, so it never stops the new one
@MainActor @Test(.timeLimit(.minutes(1))) func aStopThatComesLateNeverStopsTheNextDownload() async throws {
    let held = HeldOnThisMac(), allowed = Allowed(true), operations = held.operations(size: 1000)
    let unwinding = AsyncGate(), late = AsyncGate(), stops = Shared(0)
    let model = ChineseModel(installed: operations.installed,
                             download: { progress in do { try await operations.download(progress) } catch { await unwinding.wait(); throw error } },
                             cancel: { stops.value += 1; if stops.value == 2 { await late.wait() }; await operations.cancel() },
                             roomy: { true }, watch: operations.watch, wanted: { allowed.wanted })
    await model.start()
    try await waitUntil { held.downloading }
    allowed.wanted = false // a call starts
    try await waitUntil { held.steps.last == "cancel" }
    allowed.wanted = true // and ends before the download has unwound
    try await waitUntil { stops.value == 2 }
    await unwinding.open()
    for _ in 0..<50 { await Task.yield() }
    #expect(!held.downloading, "the stop asked before is not over: \(held.steps)")
    await late.open()
    try await waitUntil { held.downloading }
    for _ in 0..<50 { await Task.yield() }
    #expect(held.downloading && held.steps.last == "download", "\(held.steps)")
}

// spec: speech R14: only over a connection neither expensive nor constrained, and one that is cut goes on at its next change
@MainActor @Test(.timeLimit(.minutes(1))) func theConnectionDecidesWhenTheModelThatReadsChineseDownloads() async throws {
    let held = HeldOnThisMac(), (model, codes) = chinese(held, Allowed(true))
    held.allow(false)
    await model.start()
    for _ in 0..<20 { await Task.yield() }
    #expect(held.steps == ["watch"] && model.percent == nil)
    held.allow(true)
    try await waitUntil { held.downloading }
    held.allow(false)
    try await waitUntil { !held.downloading && model.percent == nil }
    held.allow(true)
    try await waitUntil { held.downloading }
    held.fail()
    try await waitUntil { codes.value == ["chinese-model-download-failed download"] }
    for _ in 0..<20 { await Task.yield() }
    #expect(!held.downloading, "no try of its own, so no timer")
    held.allow(true)
    try await waitUntil { held.downloading }
    held.fail(.checksum)
    try await waitUntil { held.steps.last == "unwatch" }
    #expect(codes.value.last == "chinese-model-download-failed checksum")
    for _ in 0..<20 { await Task.yield() }
    #expect(!held.downloading && model.percent == nil, "another failure waits for the next launch")
}

// spec: speech R14: in place, or with too little room, nothing downloads
@MainActor @Test(.timeLimit(.minutes(1))) func theModelThatReadsChineseIsNotFetchedTwiceNorWithoutRoom() async throws {
    let there = HeldOnThisMac(), full = HeldOnThisMac()
    there.inPlace = true
    let (first, _) = chinese(there, Allowed(true)), (second, codes) = chinese(full, Allowed(true), roomy: false)
    await first.start(); await second.start()
    try await waitUntil { codes.value == ["chinese-model-no-space"] }
    #expect(there.steps.isEmpty && full.steps == ["watch", "unwatch"] && first.percent == nil && second.percent == nil)
}

// spec: speech R14: its share shows on the speech model's done step, which goes on counting done, so setup stays complete
@MainActor @Test func theShareOfTheModelThatReadsChineseShowsOnTheSpeechModelsStep() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), setup = runtime.setup
    #expect(setup.behind("model-parakeet") == nil && setup.behind("model-diarizer") == nil)
    #expect(runtime.transcription.chinese.percent == nil && !setup.isComplete)
    #expect(try setup.hasRoom == enoughDisk(freeBytes(dir.root), 5_000_000_000))
}
