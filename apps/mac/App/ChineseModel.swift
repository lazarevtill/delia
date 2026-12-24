// Spec: docs/specs/speech.md
// The model that reads the Chinese in a call (R13) is no setup step: it downloads by itself, in the background (R14), once
// setup is complete with the speech model done, while no call is on and the connection is neither expensive nor constrained.
// The connection is read from `NWPathMonitor` only while the download wants to run. No timer and no poll; the log gets codes.

import DeliaNet
import Foundation
import Observation

@MainActor @Observable final class ChineseModel {
    /// The whole percent done while it downloads, which the speech model's step shows.
    private(set) var percent: Int?
    /// Where a failure's code goes: the app's log, or a test's record.
    @ObservationIgnored var log: (String) -> Void = { appLog.error("\($0, privacy: .public)") }
    /// The set is in place, by its files' sizes (models R6).
    @ObservationIgnored private let installed: @Sendable () async -> Bool
    /// The set downloaded and checked (models R1 to R5), telling its bytes done and its size; and what stops it, keeping them.
    @ObservationIgnored private let download: @Sendable (_ progress: @escaping @Sendable (Int, Int) async -> Void) async throws -> Void
    @ObservationIgnored private let cancel: @Sendable () async -> Void
    /// The data folder's volume has the room setup's `disk-space` step asks.
    @ObservationIgnored private let roomy: @MainActor () -> Bool
    @ObservationIgnored private let watch: @MainActor (_ told: @escaping @MainActor (Bool) -> Void) -> () -> Void
    /// Setup and the calls allow it; read under observation, so each change is followed.
    @ObservationIgnored private let wanted: @MainActor () -> Bool
    @ObservationIgnored private var following: Observed?
    /// In place, or ended until the next launch by too little space or a failure that is not the connection's.
    @ObservationIgnored private var over = false
    /// Whether the connection allows it, as last read; and that it cut the last transfer, so its next change goes on.
    @ObservationIgnored private var allowed = false
    @ObservationIgnored private var cut = false
    @ObservationIgnored private var unwatch: (() -> Void)?
    /// The download, until it has unwound, so a next one never joins one being stopped.
    @ObservationIgnored private var job: Task<Void, Never>?
    /// The stops asked and not over, one after the other: the next download waits for them, so none of them stops it.
    @ObservationIgnored private var stopping: Task<Void, Never>?

    init(installed: @escaping @Sendable () async -> Bool,
         download: @escaping @Sendable (_ progress: @escaping @Sendable (Int, Int) async -> Void) async throws -> Void,
         cancel: @escaping @Sendable () async -> Void, roomy: @escaping @MainActor () -> Bool,
         watch: @escaping @MainActor (_ told: @escaping @MainActor (Bool) -> Void) -> () -> Void, wanted: @escaping @MainActor () -> Bool) {
        self.installed = installed; self.download = download; self.cancel = cancel; self.roomy = roomy; self.watch = watch; self.wanted = wanted
    }

    /// At launch, once; a check launch never starts it.
    func start() async {
        over = await installed()
        following = Observed { [weak self] in self?.pump() }
    }

    private var runs: Bool { wanted() && !over }
    private func pump() {
        let runs = runs
        if runs, unwatch == nil {
            unwatch = watch { [weak self] in
                guard let self, unwatch != nil else { return }
                allowed = $0; cut = false; pump()
            }
        } else if !runs { unwatch?(); unwatch = nil; allowed = false }
        guard runs, allowed else { stop(); return }
        guard job == nil, !cut else { return }
        guard roomy() else { log("chinese-model-no-space"); over = true; pump(); return }
        percent = 0
        job = Task { await run() }
    }
    private func stop() {
        guard job != nil else { return }
        percent = nil
        stopping = Task { [cancel, before = stopping] in await before?.value; await cancel() }
    }
    private func run() async {
        while let stop = stopping { await stop.value; if stopping == stop { stopping = nil } }
        do {
            guard runs, allowed else { throw CancellationError() }
            try await download { [weak self] done, total in await self?.moved(done, total) }
            over = true
        } catch is CancellationError {
            // Stopped, its bytes kept: it goes on once it may run again.
        } catch {
            let code = error as? ModelDownloadError ?? .download
            log("chinese-model-download-failed " + code.rawValue)
            if code == .download { cut = true } else { over = true }
        }
        job = nil; percent = nil
        pump()
    }
    private func moved(_ done: Int, _ total: Int) {
        // A stop that came before the transfer had begun reached nothing: it is asked again.
        guard runs, allowed else { stop(); return }
        let value = total > 0 ? Int(Double(min(max(done, 0), total)) * 100 / Double(total)) : 0
        if percent != value { percent = value }
    }
}
