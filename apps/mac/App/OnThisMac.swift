// Spec: docs/specs/summary.md
// On this Mac's file and program (R28 to R30's Mac lines): whether this Mac lists it, by its memory; its file's download, the
// set `gemma-4-e4b-it` of `shared/config/models.json`, while On this Mac is the engine, chosen or with nothing chosen, by itself
// at launch once setup's speech downloads have ended, or from a click (the choice, Download or Download anyway), with the connection's cost read from `NWPathMonitor` only while the download wants to run, the
// free space checked first, and none during a call; the program ended at once when a call starts; Remove, and Quit. No timer
// and no poll. The log gets codes only.

import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import Network
import Observation

/// `shared/config/llama-server-mac.json` as the app reads it: the program's run values, and the memory a Mac needs to list On
/// this Mac and the space kept free beside its file (R29, R30).
struct LlamaServerMac: Decodable {
    struct Download: Decodable { let minMemoryBytes: UInt64, reserveBytes: Int64 }
    let run: LocalProgramRun, download: Download
}
/// `run.model` of `shared/config/llama-server.json`: the file the program writes with under the data folder's `models`, its
/// first part the set of `shared/config/models.json` it comes from.
struct LlamaModelFile: Decodable {
    struct Run: Decodable { let model: String }
    let run: Run
    var set: String { String(run.model.split(separator: "/").first ?? "") }
}

/// What On this Mac asks of its file, the connection and the program: the real ones, or a test's or a check launch's stand-ins.
struct OnThisMacOperations {
    /// Models R6: the set is in place, by its files' sizes.
    var installed: @Sendable () async -> Bool
    /// The bytes still missing: the set's size less what its files and `.part` hold.
    var missing: @MainActor () -> Int64
    /// The set downloaded and checked (models R1 to R5), telling its bytes done and its size; throws once stopped.
    var download: @Sendable (_ progress: @escaping @Sendable (Int, Int) async -> Void) async throws -> Void
    /// Stops the download at once, keeping its bytes (models R5).
    var cancel: @Sendable () async -> Void
    /// Deletes the set's folder with its `.part`.
    var remove: @Sendable () async throws -> Void
    /// The free space of the data folder's volume, nil when macOS does not say.
    var free: @MainActor () -> Int64?
    /// Starts reading whether the connection allows the download, neither expensive nor constrained nor missing, telling its
    /// first read and each change; returns what stops it.
    var watch: @MainActor (_ told: @escaping @MainActor (Bool) -> Void) -> () -> Void
    /// The program (`LocalProgram`): its admission closed or opened at once, a call starts, a call ended, and its end, final at
    /// Quit.
    var admit: @MainActor (_ open: Bool) -> Void
    var callStarts: @Sendable () async -> Void
    var callEnded: @Sendable () async -> Void
    var stop: @Sendable (_ final: Bool) async -> Void
}

/// R30: `NWPathMonitor`, read as it starts and on each change, until stopped: a path that is satisfied and neither expensive
/// nor constrained allows the download.
@MainActor func watchConnection(_ told: @escaping @MainActor (Bool) -> Void) -> () -> Void {
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { path in
        let allows = path.status == .satisfied && !path.isExpensive && !path.isConstrained
        Task { @MainActor in told(allows) }
    }
    monitor.start(queue: DispatchQueue(label: "on-this-mac-connection", qos: .utility))
    return { monitor.cancel() }
}

/// R30: the set's files under `models` as the manifest `rows` names them: in place by size, the bytes still missing, and its
/// folder deleted with its `.part`; `catalog` downloads and checks it.
func onThisMacFiles(_ catalog: ModelCatalog, rows: [DownloadRow], set: String, models: URL)
    -> (installed: @Sendable () async -> Bool, missing: @MainActor () -> Int64, remove: @Sendable () async throws -> Void) {
    let installed: @Sendable () async -> Bool = { (try? await catalog.installed(set: set)) ?? false }
    let missing: @MainActor () -> Int64 = {
        rows.reduce(Int64(0)) { left, row in
            func size(_ url: URL) -> Int64? { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil }
            let file = models.appending(path: row.name)
            if size(file) == Int64(row.size) { return left }
            return left + Int64(row.size) - min(Int64(row.size), size(file.appendingPathExtension("part")) ?? 0)
        }
    }
    let remove: @Sendable () async throws -> Void = {
        do { try FileManager.default.removeItem(at: models.appending(path: set, directoryHint: .isDirectory)) }
        catch CocoaError.fileNoSuchFile {}
    }
    return (installed, missing, remove)
}

@MainActor @Observable final class OnThisMac {
    /// What Settings says under On this Mac, and what a waiting note and Ask say in its place: `waiting` for setup's speech
    /// downloads; `space`'s `free` is nil when macOS does not say; `interrupted`, a transfer the connection cut, goes on by itself at the connection's next change;
    /// `failed` and `unsaved` wait for Download.
    enum Line: Equatable {
        case ready, running(done: Int64, total: Int64), waiting, metered, call, space(need: Int64, free: Int64?), interrupted, failed, unsaved, idle
    }
    /// R29: this Mac lists On this Mac: it has at least `download.minMemoryBytes` installed. A check launch's stand-in says no
    /// until the UI check's own step says yes.
    var listed: Bool
    /// R30: the file is in place, by its size.
    private(set) var inPlace = false
    /// A call is on (recording R45): nothing of On this Mac runs.
    private(set) var call = false
    /// Download anyway: no connection's cost stops the download until it ends or Delia quits.
    private(set) var anyway = false
    /// The download's bytes done and its size while it runs.
    private(set) var progress: (done: Int64, total: Int64)?
    /// Whether the connection allows the download, as last read while the download wants to run; nil before its first read.
    private(set) var connection: Bool?
    /// The space the last try needed and had, when it had too little or macOS did not say.
    private(set) var short: (need: Int64, free: Int64?)?
    /// Why the last download ended without its file, until the next one starts or a click asks again.
    private(set) var failure: ModelDownloadError?
    /// The download was asked for in this launch, by the launch itself while On this Mac is the engine, by choosing it, or by
    /// Download or Download anyway; a failure, the space or Remove takes it back.
    private(set) var asked = false
    /// The program served a request in this launch, so Quit waits for its end.
    var used = false
    /// Quit's end of the program, which Quit waits for.
    private(set) var ending: Task<Void, Never>?
    /// The set's size, and the space kept free beside it (`download.reserveBytes`).
    let size: Int64, reserve: Int64
    /// The model's state, told each time it changes (`LlamaTextModel.feed`).
    @ObservationIgnored var stateChanged: (TextModelState) -> Void = { _ in }
    /// Whether On this Mac is the engine now, chosen or with nothing chosen.
    @ObservationIgnored var chosen: () -> Bool = { false }
    /// Whether that is the user's choice or a readable settings file's default (`SummaryEngines.choiceKnown`).
    @ObservationIgnored var choiceKnown: () -> Bool = { true }
    /// Remove's second step: every run on it stops as Cancel stops it.
    @ObservationIgnored var stopRuns: () -> Void = {}
    /// Remove's step before the deletion: Apple Intelligence chosen, in one save with its consent (R12, R25); false when it was
    /// not saved.
    @ObservationIgnored var chooseApple: () async -> Bool = { true }
    /// Where a failure's code goes: the app's log, or a test's record.
    @ObservationIgnored var log: (String) -> Void = { appLog.error("\($0, privacy: .public)") }
    /// Whether setup's own speech downloads still run (`SetupController.speechDownloading`), followed by `follow`.
    @ObservationIgnored private var held: () -> Bool = { false }
    @ObservationIgnored private var following: Observed?
    @ObservationIgnored private let operations: OnThisMacOperations
    /// Whether a call is on (`TranscriptionApp.callOn`), read again when one ends.
    @ObservationIgnored private let callOn: () -> Bool
    /// The download running, by its own id, so the end of one stopped meanwhile changes nothing; and the last one's task, which
    /// the next one waits for, so it never joins a download being stopped.
    @ObservationIgnored private var job: UUID?
    @ObservationIgnored private var last: Task<Void, Never>?
    /// What stops the connection's monitor, and which monitor is the one running.
    @ObservationIgnored private var unwatch: (() -> Void)?
    @ObservationIgnored private var watching: UUID?
    /// The program's stops, one after another, and its call steps, one after another, so a call's end never reaches it before
    /// its start, and a call's start never waits behind a graceful stop's grace.
    @ObservationIgnored private var program: Task<Void, Never>?
    @ObservationIgnored private var calls: Task<Void, Never>?
    /// The last stopped download's cancel, which the next download waits for, so a cancel that lands late never stops it.
    @ObservationIgnored private var cancelling: Task<Void, Never>?

    init(listed: Bool, size: Int64, reserve: Int64, operations: OnThisMacOperations, callOn: @escaping () -> Bool) {
        self.listed = listed; self.size = size; self.reserve = reserve; self.operations = operations; self.callOn = callOn
    }

    /// Remove is under way: no request is let in until it ends.
    private(set) var removing = false
    /// Quit began: the program lets no request in again, also once a Remove under way ends.
    @ObservationIgnored private var quitting = false
    /// The model's state: waiting during a call, ready once the file is in place and no Remove is under way, else getting ready.
    var state: TextModelState { call ? .call : inPlace && !removing ? .ready : .downloading }
    /// What the pages say now.
    var line: Line {
        if inPlace { return .ready }
        if let progress { return .running(done: progress.done, total: progress.total) }
        if asked && held() { return .waiting }
        if call && asked { return .call }
        if asked && connection == false && !anyway { return .metered }
        if let short, !asked { return .space(need: short.need, free: short.free) }
        switch failure {
        case .download?: return asked ? .interrupted : .failed
        case .path?, .rename?, .manifest?: return .unsaved
        case .some: return .failed
        case nil: return .idle
        }
    }

    /// The whole percent of the file downloaded while it downloads.
    var percent: Int? { progress.flatMap { $0.total > 0 ? Int($0.done * 100 / $0.total) : nil } }

    /// R30: the download waits while `held` says setup's own speech downloads run, so the two never share the connection and
    /// recording is ready first; `held` is read under observation, so their end starts it.
    func follow(_ held: @escaping () -> Bool) {
        self.held = held
        following = Observed { [weak self] in _ = held(); Task { self?.pump() } }
    }
    /// At launch, once: whether the file is in place, by its size alone, so a launch hashes nothing (models R6); while On this
    /// Mac is the engine and its file is not in place, its download starts, or goes on, by itself (R30), unless the
    /// settings that say so could not be read. Also when a request finds the file gone, so the engine waits for it again.
    func load() async {
        inPlace = await operations.installed()
        stateChanged(state)
        if !inPlace && chosen() && choiceKnown() { asked = true }
        pump()
    }
    /// R12, R30: the engine chosen changed; choosing On this Mac asks for its download, and choosing another stops it,
    /// keeping its bytes.
    func chose(_ id: String) {
        if id == SummaryEngines.delia { asked = true }
        pump()
    }
    /// Download, or Download anyway, which no connection's cost stops until it ends or Delia quits.
    func download(anyway: Bool = false) {
        asked = true; short = nil; failure = nil
        if anyway { self.anyway = true }
        pump()
    }
    /// Recording R45: a call starts: the download stops, keeping its bytes, and the program ends at once, whoever's request it
    /// serves.
    func callStarts() {
        call = true; stateChanged(state)
        pump()
        callStep(operations.callStarts)
    }
    /// The call ended, unless another holds it still, as a recording that ends while detection holds its call: once the program
    /// may start again, a run may ask it and the download goes on.
    func callEnded() {
        guard call, !callOn() else { return }
        call = false
        let program = callStep(operations.callEnded)
        Task {
            await program.value
            guard !call else { return } // another call started meanwhile
            stateChanged(state); pump()
        }
    }
    /// R30's Remove, in its order, with no request let in from its start to its end: the download stops, every run on it stops
    /// as Cancel does, the program ends, Apple Intelligence is chosen, and only once that is saved the set's folder goes with its
    /// `.part`, so a choice that could not be saved keeps the file and On this Mac, and no launch downloads it again.
    func remove() async {
        removing = true; operations.admit(false); stateChanged(state) // before anything awaits
        defer { removing = false; if !quitting { operations.admit(true) }; stateChanged(state) }
        asked = false; anyway = false; short = nil; failure = nil
        let running = job != nil
        pump()
        stopRuns()
        // The download is stopped, and its folder closed, before it is deleted.
        if running { await cancelling?.value }
        await last?.value
        let stop = operations.stop
        await step { await stop(false) }.value
        guard await chooseApple() else { log("on-this-mac-remove-unsaved"); return }
        do { try await operations.remove() } catch { log("on-this-mac-remove-failed") }
        inPlace = await operations.installed()
    }
    /// Quit's first step: the program lets no request in from now on, whether it served one in this launch or not, the download
    /// stops, and the program, once it served, ends for good.
    func quit() {
        quitting = true; operations.admit(false)
        asked = false
        pump()
        let stop = operations.stop
        if used, ending == nil { ending = step { await stop(true) } }
    }

    /// The download runs while this Mac lists On this Mac, it is the engine, the launch or a click asked, the file is not in
    /// place, setup's speech downloads have ended, no call is on, the connection allows it or Download anyway was clicked, and there is room for the bytes still missing.
    private func pump() {
        guard listed, chosen(), asked, !inPlace, !held(), !call else { stopDownload(); stopWatching(); return }
        if unwatch == nil {
            let id = UUID()
            watching = id; connection = nil
            unwatch = operations.watch { [weak self] allows in
                guard let self, self.watching == id else { return }
                self.connection = allows; self.pump()
            }
        }
        guard let connection else { return } // its first read is on its way
        guard connection || anyway else { stopDownload(); return }
        guard job == nil else { return }
        let need = operations.missing() + reserve, free = operations.free()
        guard let free, free >= need else { short = (need, free); asked = false; stopWatching(); return }
        begin()
    }
    private func begin() {
        let id = UUID(), operations = operations, before = last, stopped = cancelling, total = size
        job = id; progress = (0, total); failure = nil
        last = Task {
            await before?.value
            await stopped?.value
            // A stop that came while the last download unwound is this one's too: it never starts.
            guard self.job == id else { return }
            let ended: (any Error)?
            do {
                try await operations.download { done, total in await MainActor.run { [weak self] in self?.moved(id, done, total) } }
                ended = nil
            } catch { ended = error }
            self.ended(id, ended)
        }
    }
    private func moved(_ id: UUID, _ done: Int, _ total: Int) {
        guard job == id else { return }
        progress = (Int64(done), Int64(total))
    }
    /// The download's end: in place; or a transfer the connection cut, which keeps the click and the monitor, so the
    /// connection's next change goes on from the `.part` (no timer); or any other failure, which asks for a click again.
    private func ended(_ id: UUID, _ error: (any Error)?) {
        guard job == id else { return } // stopped meanwhile
        job = nil; progress = nil
        guard let error else {
            asked = false; anyway = false; stopWatching()
            inPlace = true; stateChanged(state)
            return
        }
        let code = error as? ModelDownloadError ?? .download
        log("on-this-mac-download-failed " + code.rawValue)
        failure = code
        if code != .download { asked = false; anyway = false; stopWatching() }
    }
    private func stopDownload() {
        guard job != nil else { return }
        job = nil; progress = nil
        let cancel = operations.cancel, before = cancelling
        cancelling = Task { await before?.value; await cancel() }
    }
    private func stopWatching() {
        unwatch?(); unwatch = nil; watching = nil; connection = nil
    }
    /// One stop of the program, after the one before it.
    @discardableResult private func step(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let before = program
        let next = Task { await before?.value; await work() }
        program = next
        return next
    }
    /// One call step of the program, after the call step before it alone: `LocalProgram` ends the program at once on a call,
    /// also while a graceful stop waits out its grace.
    @discardableResult private func callStep(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let before = calls
        let next = Task { await before?.value; await work() }
        calls = next
        return next
    }
}

/// R30: what On this Mac's line says, with the set's size and the sizes it names as the UI language writes gigabytes.
@MainActor func onThisMacSentence(_ local: OnThisMac) -> String {
    let size = SetupController.gigabytesText(local.size)
    return switch local.line {
    case .ready: S.summaryLocalReadyMac(size)
    case .running(let done, let total): S.summaryLocalDownloadingMac(SetupController.gigabytesText(done), SetupController.gigabytesText(total))
    case .waiting: S.summaryLocalWaitingMac(size)
    case .metered: S.summaryLocalMeteredMac(size)
    case .call: S.summaryLocalCallMac(size)
    case .space(let need, let free?): S.summaryLocalSpaceMac(SetupController.gigabytesText(need), SetupController.gigabytesText(free))
    case .space(let need, nil): S.summaryLocalSpaceUnknownMac(SetupController.gigabytesText(need))
    case .interrupted: S.summaryLocalInterruptedMac()
    case .failed: S.summaryLocalFailedMac()
    case .unsaved: S.summaryLocalUnsavedMac()
    case .idle: S.summaryLocalIdleMac(size)
    }
}

/// R30: the size Download anyway names, rounded up to a tenth of a gigabyte.
func anywaySize(_ bytes: Int64) -> String {
    SetupController.gigabytesText((bytes + 99_999_999) / 100_000_000 * 100_000_000)
}

/// R30: On this Mac wired to the engines and the runs: a choice of it asks for its download, Remove stops every run on it, as
/// Cancel does, the question being asked with it included, and chooses Apple Intelligence.
@MainActor func connectOnThisMac(_ local: OnThisMac, engines: SummaryEngines, summaries: SummaryRunner, ask: AskRunner) {
    engines.chose = { [weak local] in local?.chose($0) }
    local.chosen = { [weak engines] in engines?.chosen.id == SummaryEngines.delia }
    local.choiceKnown = { [weak engines] in engines?.choiceKnown ?? false }
    local.stopRuns = { [weak summaries, weak ask] in
        summaries?.cancelAll(engine: SummaryEngines.delia)
        if let ask, let scope = ask.asking, ask.writers[scope]?.engine == SummaryEngines.delia { ask.cancel() }
    }
    local.chooseApple = { [weak engines] in await engines?.choose(SummaryEngines.apple) ?? false }
}

/// A check launch's and a test's stand-in for On this Mac's file, connection and program: nothing downloads, nothing is
/// deleted and no program starts. Its download tells `share` of the set done, then waits until `land()` puts the file in
/// place or `fail()` fails it, and a stop ends it at once; the connection allows it until `allow(false)`. `steps` records
/// what On this Mac asked, in order.
@MainActor final class HeldOnThisMac {
    var inPlace = false, free: Int64? = 100_000_000_000, missing: Int64 = 0, share = 0.4
    private(set) var connection = true
    private(set) var steps: [String] = []
    private var watchers: [UUID: (Bool) -> Void] = [:]
    private var waiting: CheckedContinuation<Void, any Error>?
    /// A cancel, or the program's graceful stop, held until released, as one that arrives late or takes its grace.
    var holdCancel = false, holdStop = false
    private var heldCancels: [CheckedContinuation<Void, Never>] = [], heldStops: [CheckedContinuation<Void, Never>] = []
    func releaseCancel() { holdCancel = false; heldCancels.forEach { $0.resume() }; heldCancels = [] }
    func releaseStop() { holdStop = false; heldStops.forEach { $0.resume() }; heldStops = [] }
    /// Whether the download waits for `land()` or `fail()`.
    var downloading: Bool { waiting != nil }

    func land() { inPlace = true; waiting?.resume(); waiting = nil }
    /// The download waiting when the cancel arrives stops, keeping its bytes.
    private func cancelled() async {
        if holdCancel { await withCheckedContinuation { heldCancels.append($0) } }
        steps.append("cancel"); waiting?.resume(throwing: CancellationError()); waiting = nil
    }
    private func stopped(_ final: Bool) async {
        steps.append(final ? "stop-final" : "stop")
        if holdStop { await withCheckedContinuation { heldStops.append($0) } }
    }
    func fail(_ error: ModelDownloadError = .download) { waiting?.resume(throwing: error); waiting = nil }
    /// The connection changes, as macOS tells a monitor.
    func allow(_ allows: Bool) { connection = allows; for told in watchers.values { told(allows) } }

    func operations(size: Int64) -> OnThisMacOperations {
        OnThisMacOperations(
            installed: { await MainActor.run { self.inPlace } },
            missing: { self.missing },
            download: { progress in try await self.download(size: size, progress) },
            cancel: { await self.cancelled() },
            remove: { await MainActor.run { self.steps.append("remove"); self.inPlace = false } },
            free: { self.free },
            watch: { told in
                let id = UUID()
                self.steps.append("watch"); self.watchers[id] = told
                Task { @MainActor in self.watchers[id]?(self.connection) } // the first read arrives after the start, as macOS's does
                return { self.steps.append("unwatch"); self.watchers[id] = nil }
            },
            admit: { open in self.steps.append(open ? "open" : "close") },
            callStarts: { await MainActor.run { self.steps.append("call-starts") } },
            callEnded: { await MainActor.run { self.steps.append("call-ended") } },
            stop: { final in await self.stopped(final) })
    }
    private func download(size: Int64, _ progress: @escaping @Sendable (Int, Int) async -> Void) async throws {
        steps.append("download")
        await progress(Int(Double(size) * share), Int(size))
        try await withCheckedThrowingContinuation { waiting = $0 }
    }
}
