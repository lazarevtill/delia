// Spec: docs/specs/updates.md
// Delia's own updates (R1 to R5): a look at the release list at launch and once a day, the newer disk image downloaded in the
// background, and Restart to update; `UpdateFolder` installs it at the next launch. Only a build that carries the owner's
// Developer ID and the update server's address has them. The log gets codes only.

import DeliaCore
import DeliaNet
import Foundation
import Observation
import SwiftUI

/// What the updates ask of the server, the connection, the disk and the app: the real ones, or a test's stand-ins.
struct UpdateOperations {
    let running: String
    var list: @Sendable () async throws -> Data
    /// The image downloaded and checked by its size and sha256, telling its bytes done; throws `CancellationError` once stopped.
    var download: @Sendable (Release, _ progress: @escaping @Sendable (Int) async -> Void) async throws -> Void
    /// Stops the download, keeping its bytes.
    var cancel: @Sendable (Release) async -> Void
    /// The update that may install (`UpdateFolder.staged`).
    var staged: @Sendable () async -> Release?
    var makeRoom: @Sendable (Release) async throws -> Void
    var keep: @Sendable (Data) async throws -> Void
    var clear: @Sendable () async -> Void
    /// Starts reading whether the connection costs nothing, telling its first read and each change; returns what stops it.
    var watch: @MainActor (_ told: @escaping @MainActor (Bool) -> Void) -> () -> Void
    /// Waits, until cancelled.
    var sleep: @Sendable (Duration) async -> Void
    /// R4: marks the update to be tried again, then quits as Quit does.
    var restart: @MainActor () -> Void
    /// Starts Delia again once this process has ended.
    var reopen: @MainActor () -> Void
}

@MainActor @Observable final class Updates {
    enum Phase: Equatable {
        /// Nothing looked for yet in this run, or a look waits for a call or for a connection that costs nothing.
        case idle, checking, current
        case downloading(version: String, percent: Int), ready(version: String)
        case failed
    }
    var phase = Phase.idle
    /// Why Restart to update did nothing, until the next click.
    private(set) var problem: String?
    /// R4: Restart to update was clicked: Delia starts again once it has quit (`quitting`).
    private(set) var restarting = false
    func quitting() { if restarting { operations.reopen() } }
    /// R3: Delia cannot replace itself where it is, so it looks for nothing and Settings says where it can.
    let stuck: Bool
    private let config: UpdatesConfig
    private let settings: AppSettings
    private let operations: UpdateOperations
    /// Whether a call is on (recording R45), and whether a recording runs or is being saved.
    private let callOn: () -> Bool, recording: () -> Bool
    /// Check for updates was clicked and its look has not started yet.
    @ObservationIgnored private var asked = false
    @ObservationIgnored private var waiting: Task<Void, Never>?
    /// Whether the connection costs nothing, while a look reads it.
    @ObservationIgnored private var free = false

    init(stuck: Bool = false, config: UpdatesConfig, settings: AppSettings, operations: UpdateOperations, callOn: @escaping () -> Bool, recording: @escaping () -> Bool) {
        self.stuck = stuck; self.config = config; self.settings = settings; self.operations = operations; self.callOn = callOn; self.recording = recording
    }

    /// Whether a look or a download runs, so Check for updates waits.
    var busy: Bool { switch phase { case .checking, .downloading: true; default: false } }
    /// The line under the version; nil while there is nothing to say.
    var line: String? {
        switch phase {
        case .idle: nil
        case .checking: S.updateChecking()
        case .current: S.updateCurrent()
        case .downloading(let version, let percent): S.updateDownloading(version, String(percent))
        case .ready(let version): S.updateReadyMac(version)
        case .failed: S.updateFailedMac()
        }
    }

    /// R1: looks now, then every `checkHours`, or `retryMinutes` after a look that did not end; a click ends the wait.
    func follow() async {
        guard !stuck else { return }
        while !Task.isCancelled {
            let asked = asked
            self.asked = false
            let ended = asked || settings.value.autoUpdate ? await look(asked) : true
            if self.asked { continue } // clicked meanwhile
            let wait: Duration = ended ? .seconds(config.checkHours * 3600) : .seconds(config.retryMinutes * 60), sleep = operations.sleep
            let sleeping = Task { await sleep(wait) }
            waiting = sleeping
            await sleeping.value
        }
    }
    /// R1: Check for updates: a look at once, whatever the switch says and the connection costs.
    func check() { problem = nil; asked = true; waiting?.cancel() }
    /// R5: the switch, saved before it is taken; turned on, it looks at once.
    func setAuto(_ on: Bool) async {
        problem = nil
        do { try await settings.update { $0.autoUpdate = on } } catch { problem = S.captureChoiceNotSaved(); return }
        if on { waiting?.cancel() }
    }
    /// R4: quits as Quit does and starts Delia again, which installs the update; refused while a recording runs or is being saved.
    func restart() async {
        problem = nil
        let staged = await operations.staged()
        guard !recording() else { problem = S.updateRecording(); return }
        guard staged != nil else { phase = .failed; return }
        restarting = true
        operations.restart()
    }

    /// R1, R2: one look: the list, and the image when it names a newer Delia. Whether it came to an end; one that waits for a
    /// call, for a connection that costs nothing or for the server did not.
    private func look(_ asked: Bool) async -> Bool {
        let (reads, told) = AsyncStream.makeStream(of: Void.self)
        let stop = operations.watch { [weak self] in self?.free = $0; told.yield() }
        defer { stop() }
        for await _ in reads { break } // the connection's first read
        guard !stops(asked) else {
            if asked { phase = .failed } // said to a click only: what an earlier look found stays
            return false
        }
        phase = .checking
        do { phase = try await get(asked); return true } catch {
            if let release = await operations.staged() { phase = .ready(version: release.version) }
            else { phase = error is CancellationError ? .idle : .failed }
            appLog.error("update-check-failed \((error as? UpdateFailure)?.rawValue ?? (error as? ModelDownloadError)?.rawValue ?? "stopped", privacy: .public)")
            // An image that is not Delia's was a look that ended: it is not downloaded again before the next day's.
            return error as? UpdateFailure == .image
        }
    }
    /// R1, R3, R5: whether a look or its download waits: for a call always; one the user did not ask for also once the switch is
    /// off or the connection costs something.
    private func stops(_ asked: Bool) -> Bool { callOn() || (!asked && (!settings.value.autoUpdate || !free)) }
    private func get(_ asked: Bool) async throws -> Phase {
        let list = try await operations.list()
        guard let release = Release(list: list) else { throw UpdateFailure.list }
        guard release.newer(than: operations.running) else { return .current }
        if await operations.staged() != release {
            guard !stops(asked) else { throw CancellationError() } // a call, the switch or the cost, since the list was asked for
            try await operations.makeRoom(release)
            phase = .downloading(version: release.version, percent: 0)
            try await operations.download(release) { [weak self] done in await self?.moved(release, done, asked) }
            try await operations.keep(list)
            // An image that is not signed as this app is never stays to be offered.
            guard await operations.staged() == release else { await operations.clear(); throw UpdateFailure.image }
        }
        return .ready(version: release.version)
    }
    private func moved(_ release: Release, _ done: Int, _ asked: Bool) async {
        if stops(asked) { return await operations.cancel(release) }
        let now = Phase.downloading(version: release.version, percent: done * 100 / release.size)
        if phase != now { phase = now }
    }
}

extension UpdateOperations {
    /// The real ones, over `folder` in the data folder `data` and the update server.
    @MainActor static func real(server: URL, data: URL, folder: UpdateFolder, maxBytes: Int, net: DownloadConfig, quit: @escaping @MainActor () -> Void) -> UpdateOperations {
        let downloader = ModelDownloader(root: data, config: net, pinned: false)
        @Sendable func row(_ release: Release) -> DownloadRow {
            DownloadRow(image: release.file, size: release.size, sha256: release.sha256, server: server, folder: folder.root.lastPathComponent)
        }
        return UpdateOperations(
            running: folder.running,
            list: { try await fetchUpdateList(server.appending(path: "latest-mac.json"), maxBytes: maxBytes, config: net) },
            download: { release, progress in try await downloader.install(row(release), progress: progress) },
            cancel: { await downloader.cancel(row($0).name) },
            staged: { await Task.detached(priority: .utility) { folder.staged() }.value },
            makeRoom: { try folder.makeRoom(for: $0) }, keep: { try folder.keep($0) }, clear: { folder.clear() },
            watch: watchConnection,
            // The clock goes on while the Mac sleeps, so a look due meanwhile runs at its wake.
            sleep: { try? await Task.sleep(for: $0, tolerance: $0 / 10, clock: .continuous) },
            restart: { folder.tryAgain(); quit() },
            reopen: { reopenOnceEnded(Bundle.main.bundleURL, folder.tools) })
    }
}

extension UpdateOperations {
    /// The UI check's, which sets the phase itself: no server, no download and no restart.
    static func held() -> UpdateOperations {
        UpdateOperations(running: "0", list: { throw UpdateFailure.list }, download: { _, _ in }, cancel: { _ in }, staged: { nil }, makeRoom: { _ in },
                         keep: { _ in }, clear: {}, watch: { _ in {} }, sleep: { _ in }, restart: {}, reopen: {})
    }
}

/// Under Settings' version (R1, R4, R5): where the update is, Restart to update, Check for updates and the switch.
struct UpdateRows: View {
    let updates: Updates
    let ui: UIState
    let work: SettingsWork
    let auto: Bool
    var body: some View {
        if updates.stuck {
            Text(S.updateMoveMac()).font(.caption).foregroundStyle(.secondary)
        } else {
            if let line = updates.line { Text(line) }
            HStack {
                if case .ready = updates.phase { RestartToUpdate(updates: updates).buttonStyle(.borderedProminent) }
                Button(S.updateCheck()) { updates.check() }.disabled(updates.busy)
            }
            // A download's percent changes too often to be spoken.
            .onChange(of: updates.phase) { if case .downloading = $1 { return }; if let line = updates.line { ui.announce(line) } }
            if let problem = updates.problem { Text(problem).font(.caption) }
            Toggle(S.updateAuto(), isOn: Binding(get: { auto }, set: { on in work.run { await updates.setAuto(on) } }))
        }
    }
}
/// R4: Restart to update, in Settings and the sidebar.
struct RestartToUpdate: View {
    let updates: Updates
    var body: some View { Button(S.updateRestart()) { Task { await updates.restart() } }.disabled(updates.restarting) }
}
/// The sidebar's foot once an update is ready (R4).
struct SidebarUpdate: View {
    let updates: Updates
    var body: some View {
        if case .ready = updates.phase {
            VStack(alignment: .leading, spacing: 4) {
                RestartToUpdate(updates: updates)
                if let problem = updates.problem { Text(problem).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(.horizontal, 18).padding(.top, 12)
        }
    }
}
