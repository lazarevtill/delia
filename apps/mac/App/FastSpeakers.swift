// Optional Mac speaker labels (recording R33, models R5, R6). No launch-time download or network monitor.
import DeliaCore
import DeliaNet
import DeliaSpeech
import Foundation
import Observation

@MainActor @Observable final class FastSpeakers {
    enum Activity: Equatable { case checking, idle, downloading(Int), stopping, saving, removing }
    enum Issue { case space, download, save, load, remove }
    private(set) var activity = Activity.checking
    private(set) var issue: Issue?
    private(set) var files = ModelCatalog.DownloadState.absent
    private(set) var needsRepair = false
    private var readers = 0
    let size: Int
    var inUse: Bool { readers != 0 }
    var busy: Bool { activity != .idle }
    var mustWait: Bool { busy && activity != .checking }
    var enabled: Bool { files == .installed && settings.value.fastSpeakers && !needsRepair }
    private let settings: AppSettings
    private let roomy: @MainActor () -> Bool
    private let inspect: @Sendable () async throws -> ModelCatalog.DownloadState
    private let transfer: @Sendable (@escaping @Sendable (Int, Int) async -> Void) async throws -> Void
    private let cancel: @Sendable () async -> Void
    private let discard: @Sendable () async throws -> Void
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var stopping: Task<Void, Never>?
    private var quitting = false

    init(settings: AppSettings, size: Int, roomy: @escaping @MainActor () -> Bool,
         files: @escaping @Sendable () async throws -> ModelCatalog.DownloadState,
         download: @escaping @Sendable (@escaping @Sendable (Int, Int) async -> Void) async throws -> Void,
         cancel: @escaping @Sendable () async -> Void, remove: @escaping @Sendable () async throws -> Void) {
        self.settings = settings
        self.size = size
        self.roomy = roomy
        inspect = files
        transfer = download
        self.cancel = cancel
        discard = remove
        work = Task {
            await refresh()
            finish()
        }
    }

    private func refresh() async {
        do {
            files = try await inspect()
            if files != .installed && settings.value.fastSpeakers { failedLoad() }
        } catch { failedLoad() }
    }

    private func failedLoad() {
        needsRepair = true
        issue = .load
    }

    /// A run may wait for the first local file check. It never waits for a download or for a preference to change.
    func take() async -> Bool {
        if activity == .checking { await settle() }
        guard !quitting, !busy, enabled, !Task.isCancelled else { return false }
        readers += 1
        return true
    }

    func release(failed: Bool = false) {
        readers -= 1
        if failed { failedLoad() }
    }

    private func finish() {
        stopping = nil
        work = nil
        activity = .idle
    }

    private func save(_ on: Bool) async -> Bool {
        activity = .saving
        do { try await settings.update { $0.fastSpeakers = on }; return true }
        catch { issue = .save; return false }
    }

    func enable(_ on: Bool) {
        guard !busy, !quitting, !inUse, files == .installed, !needsRepair else { return }
        issue = nil
        activity = .saving
        work = Task {
            _ = await save(on)
            finish()
        }
    }

    /// Only a click can start or repair a download. Save "off" before a repair so a stopped transfer, even
    /// one that already put the last file in place, cannot turn the model back on at the next launch.
    func download() {
        guard !busy, !quitting, !inUse, files != .installed || needsRepair else { return }
        guard roomy() else { issue = .space; return }
        issue = nil
        activity = settings.value.fastSpeakers ? .saving : .downloading(0)
        work = Task {
            defer { finish() }
            if settings.value.fastSpeakers {
                guard await save(false) else { return }
            }
            guard !quitting, !Task.isCancelled else { await stopping?.value; return }
            activity = .downloading(0)
            do {
                try await transfer { [self] done, total in await self.progress(done, total) }
                try Task.checkCancellation()
                needsRepair = false
                files = .installed
                _ = await save(true)
            } catch {
                await stopping?.value
                await refresh()
                if !Task.isCancelled { issue = .download }
            }
        }
    }

    private func progress(_ done: Int, _ total: Int) {
        guard case .downloading = activity, total > 0 else { return }
        let next = Activity.downloading(Int(100 * Double(done) / Double(total)))
        if next != activity { activity = next }
    }

    func stop() {
        guard case .downloading = activity else { return }
        activity = .stopping
        work?.cancel()
        stopping = Task { await cancel() }
    }

    func remove() {
        guard !busy, !quitting, !inUse, files != .absent || needsRepair else { return }
        issue = nil
        activity = .saving
        work = Task {
            defer { finish() }
            guard await save(false) else { return }
            activity = .removing
            do {
                try await discard()
                needsRepair = false
                files = .absent
            } catch {
                await refresh()
                issue = .remove
            }
        }
    }

    func quit() {
        quitting = true
        stop()
    }

    func settle() async { await work?.value }
}

extension FastSpeakers {
    nonisolated func preferred(_ run: @Sendable () async throws -> [VoiceTurn]?) async throws -> [VoiceTurn]? {
        try Task.checkCancellation()
        guard await take() else {
            try Task.checkCancellation()
            return nil
        }
        let turns: [VoiceTurn]?
        do { turns = try await run() }
        catch NemotronError.unavailable {
            await release(failed: !Task.isCancelled)
            try Task.checkCancellation()
            return nil
        } catch {
            await release()
            throw error
        }
        await release()
        try Task.checkCancellation()
        return turns
    }
}

struct SpeakerEngine: DiarizationEngine {
    let regular: SherpaDiarizationEngine
    let optional: FastSpeakers
    let rules: NemotronSettings

    func diarize(total: Int, read: @Sendable (Int, Int) throws -> [Float],
                 progress: @Sendable (Int, Int) async -> Void) async throws -> [VoiceTurn] {
        if let turns = try await optional.preferred({
            try await rules.diarize(using: regular, total: total, read: read, progress: progress)
        }) { return turns }
        return try await regular.diarize(total: total, read: read, progress: progress)
    }
}
