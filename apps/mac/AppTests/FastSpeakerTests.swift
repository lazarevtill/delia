// Optional local speaker labels. Held operations touch neither devices nor a network.
import DeliaNet
import DeliaSpeech
import Foundation
import Testing

@MainActor func heldSpeakerLabels(_ held: HeldOnThisMac, _ settings: AppSettings, room: Bool = true) -> FastSpeakers {
    let ops = held.operations(size: 1000)
    return FastSpeakers(settings: settings, size: 1000, roomy: { room },
        files: { await ops.installed() ? .installed : .absent },
        download: ops.download, cancel: ops.cancel, remove: ops.remove)
}

// spec: recording R33 models R5 R6
@MainActor @Test(.timeLimit(.minutes(1))) func fastSpeakersRequireACompletedDownloadAndSavedChoice() async throws {
    let dir = try tempDir(), held = HeldOnThisMac(), settings = AppSettings(dir: dir)
    let model = heldSpeakerLabels(held, settings)
    await model.settle()
    #expect(held.steps.isEmpty && !settings.value.fastSpeakers)
    #expect(await !model.take())
    model.download()
    try await waitUntil { held.downloading && model.activity == .downloading(40) }
    #expect(await !model.take())
    model.download()
    model.remove()
    held.land()
    await model.settle()
    #expect(AppSettings(dir: dir).value.fastSpeakers && held.steps == ["download"])
    let reloaded = heldSpeakerLabels(held, AppSettings(dir: dir))
    #expect(await reloaded.take())
    reloaded.remove()
    #expect(reloaded.inUse && held.steps == ["download"])
    reloaded.release()
    reloaded.enable(false)
    await reloaded.settle()
    #expect(await !reloaded.take())
    #expect(!AppSettings(dir: dir).value.fastSpeakers)
    reloaded.enable(true)
    await reloaded.settle()
    #expect(await reloaded.take())
    reloaded.release(failed: true)
    #expect(await !reloaded.take())
    #expect(reloaded.issue == .load)
    reloaded.remove()
    await reloaded.settle()
    #expect(!AppSettings(dir: dir).value.fastSpeakers)
    #expect(reloaded.files == .absent && held.steps == ["download", "remove"])
}

// spec: recording R33 models R5. Even a cancel overtaken by the last file cannot enable the model.
@MainActor @Test(.timeLimit(.minutes(1))) func fastSpeakersHoldRetriesUntilALateStopAndDrainAtQuit() async throws {
    let held = HeldOnThisMac(), settings = AppSettings(dir: try tempDir())
    let model = heldSpeakerLabels(held, settings)
    await model.settle()
    held.holdCancel = true
    model.download()
    try await waitUntil { held.downloading }
    model.stop()
    held.land()
    model.download()
    #expect(model.activity == .stopping)
    held.releaseCancel()
    await model.settle()
    #expect(held.steps == ["download", "cancel"] && !settings.value.fastSpeakers)
    #expect(model.files == .installed && model.issue == nil)
    #expect(await !model.take())
    model.remove()
    await model.settle()
    model.download()
    try await waitUntil { held.downloading }
    model.quit()
    await model.settle()
    #expect(!held.downloading && !model.busy && !settings.value.fastSpeakers)
    #expect(held.steps == ["download", "cancel", "remove", "download", "cancel"])
}

// spec: recording R33 models R4 R5 R6
@MainActor @Test(.timeLimit(.minutes(1))) func fastSpeakersStayOffOnFailureAndNeverRepairThemselves() async throws {
    let held = HeldOnThisMac()
    let settings = AppSettings(dir: try tempDir(), write: { _, _ in throw CocoaError(.fileWriteNoPermission) })
    let small = heldSpeakerLabels(held, settings, room: false)
    await small.settle()
    small.download()
    await small.settle()
    #expect(small.issue == .space && held.steps.isEmpty)
    let model = heldSpeakerLabels(held, settings)
    await model.settle()
    model.download()
    try await waitUntil { held.downloading }
    held.fail(.checksum)
    await model.settle()
    #expect(model.issue == .download && !settings.value.fastSpeakers)
    model.download()
    try await waitUntil { held.downloading }
    held.land()
    await model.settle()
    #expect(model.issue == .save && !settings.value.fastSpeakers)
    #expect(await !model.take())
    #expect(held.steps == ["download", "download"])
    model.remove()
    await model.settle()
    #expect(model.issue == nil && model.files == .absent)
    #expect(held.steps == ["download", "download", "remove"], "when already off, removal needs no settings write")
}

// spec: recording R33. Saturation is not a damaged model. Cancellation and source failures never retry.
@MainActor @Test(.timeLimit(.minutes(1))) func fastSpeakersOnlyFallBackWhenTheModelFailsOrReachesCapacity() async throws {
    let held = HeldOnThisMac(), settings = AppSettings(dir: try tempDir())
    held.land()
    try await settings.update { $0.fastSpeakers = true }
    let model = heldSpeakerLabels(held, settings)
    let labels = try await model.preferred { nil }
    #expect(labels == nil && !model.inUse && !model.needsRepair)
    await #expect(throws: CocoaError.self) { _ = try await model.preferred { throw CocoaError(.fileReadUnknown) } }
    #expect(!model.inUse && !model.needsRepair)
    let task = Task {
        try await model.preferred {
            withUnsafeCurrentTask { $0?.cancel() }
            return nil
        }
    }
    await #expect(throws: CancellationError.self) { _ = try await task.value }
    #expect(!model.inUse && !model.needsRepair)
    let failed = try await model.preferred { throw NemotronError.unavailable }
    #expect(failed == nil && model.needsRepair && !model.inUse)
    let skipped = try await model.preferred { Issue.record("tried a failed model again"); return [] }
    #expect(skipped == nil)
}
