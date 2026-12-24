// The guided setup's executor (docs/specs/setup.md, design 7.11): the Mac's step list, what each step does and saving
// the state after every event. `SetupRunner` decides which step starts; this runs it and reports back.

import DeliaAudio
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import Observation
import os

/// `shared/config/setup.json`.
struct SetupConfig: Decodable, Sendable {
    struct MinVersions: Decodable, Sendable {
        let macos: String
    }

    let maxParallel: Int
    let minFreeDiskBytes: Int64
    let minVersions: MinVersions
}

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "setup")

@MainActor
@Observable
final class SetupController {
    /// Every Mac step but the model steps, in definition order; a new step goes here and into `run`.
    private static let baseSteps = [
        StepDef(id: "os-version", needsUser: false, dependsOn: []),
        StepDef(id: "disk-space", needsUser: false, dependsOn: []),
        StepDef(id: "mic-test", needsUser: true, dependsOn: []),
        StepDef(id: "system-audio-test", needsUser: true, dependsOn: []),
    ]

    /// The steps that wait for macOS's permission dialogs; every other step is automatic.
    static let permissionSteps: Set<String> = ["mic-test", "system-audio-test"]
    /// Whether setup was complete at launch, before any step ran: if not, the window opens (R13).
    let completeAtLaunch: Bool
    /// Whether every automatic step was done or skipped at launch: then Home never says "Ready" (R13).
    let readyAtLaunch: Bool
    private var runner: SetupRunner
    /// The model steps of `model-steps-mac.json`, after the base steps; their work reports each set's state.
    /// The model and load steps of `model-steps-mac.json`; the note page offers Retry for a failed one.
    let modelSteps: [ModelStep]
    private var modelHealth: [String: ModelState] = [:]
    private var modelPercent: [String: Int] = [:]
    private let dir: DataDir
    private let config: SetupConfig
    /// False when the saved state could not be read at launch: saving would lose its done and skipped steps, so this
    /// launch leaves the file as it is (R7).
    private let writable: Bool

    /// The runner over the saved state (R7); it fails only on an invalid step list (R10).
    init(dir: DataDir, config: SetupConfig, modelSteps: [ModelStep] = []) throws {
        var saved: [String: StepState] = [:]
        var writable = true
        do {
            saved = try loadSetupState(dir)
        } catch {
            let code = (error as NSError).code
            log.error("could not read the setup state, so this launch does not save it: \(code, privacy: .public)")
            writable = false
        }
        // A download step needs disk space; a load step needs its set's download.
        let steps = Self.baseSteps + modelSteps.map { step in
            StepDef(id: step.id, needsUser: false,
                dependsOn: step.load ? modelSteps.filter { $0.set == step.set && !$0.load }.map(\.id) : ["disk-space"])
        }
        let runner = try SetupRunner(steps: steps, maxParallel: config.maxParallel, saved: saved)
        completeAtLaunch = runner.isComplete
        readyAtLaunch = runner.states.allSatisfy { Self.permissionSteps.contains($0.0) || $0.1 == .done || $0.1 == .skipped }
        self.modelSteps = modelSteps
        self.runner = runner
        self.dir = dir
        self.config = config
        self.writable = writable
    }

    /// The runner's states, with a done model step running while its set is verified or loaded again (R21). Any other
    /// state is the runner's own: a failure reaches the runner, and a skipped step stays skipped.
    var states: [(String, StepState)] {
        runner.states.map { id, state in
            guard state == .done, let set = modelSteps.first(where: { $0.id == id })?.set else { return (id, state) }
            switch modelHealth[set] {
            case .downloading?, .loading?, .queued?: return (id, .running)
            case .ready?, .failed?, nil: return (id, state)
            }
        }
    }
    var isComplete: Bool { states.allSatisfy { $0.1 == .done || $0.1 == .skipped } }
    /// The steps that are done or skipped (R8).
    var done: Int { states.count(where: { $0.1 == .done || $0.1 == .skipped }) }

    /// Whether a speech download of setup's has not ended: a download step neither done nor skipped, by the runner's own state, as
    /// a done set only checked again at a launch downloads nothing. On this Mac's file waits for them (summary R30).
    var speechDownloading: Bool {
        runner.states.contains { id, state in
            state != .done && state != .skipped && modelSteps.contains { $0.id == id && !$0.load }
        }
    }

    func modelAvailability(_ set: String, state: ModelState) {
        modelHealth[set] = state
        if state != .downloading { modelPercent[set] = nil } // a new download starts from its own first report
        // A done set that failed, as one gone missing after it was ready, fails in the runner too (R6, then R4), so its
        // Retry and Skip are ones the runner takes; `apply` fails its start at once, so no work starts without Retry.
        // A set with a step the user skipped keeps its steps as they are: `rerun` would reset that skip (R6).
        if case .failed = state {
            let own = runner.states.filter { id, _ in modelSteps.contains { $0.id == id && $0.set == set } }
            guard !own.contains(where: { $0.1 == .skipped }) else { return }
            for step in modelSteps where step.set == set && !step.load && own.first(where: { $0.0 == step.id })?.1 == .done {
                apply(.rerun(step.id))
            }
        }
    }
    /// Bytes verified or downloaded of the set's total, kept as a whole percent so a redraw follows only its change.
    func modelProgress(_ set: String, done: Int, total: Int) {
        guard total > 0 else { return }
        let value = Int(Double(min(max(done, 0), total)) * 100 / Double(total))
        if modelPercent[set] != value { modelPercent[set] = value }
    }
    /// The percent a download step shows while its set downloads.
    func percent(_ id: String) -> Int? {
        guard let step = modelSteps.first(where: { $0.id == id }), !step.load, modelHealth[step.set] == .downloading else { return nil }
        return modelPercent[step.set]
    }
    /// The percent of a download that goes on behind the done step `id` (speech R14): the step shows it as running, with no
    /// action, and still counts done.
    @ObservationIgnored var behind: (String) -> Int? = { _ in nil }
    /// Whether the data folder's volume has the room the `disk-space` step asks (R12).
    var hasRoom: Bool { (try? freeBytes(dir.root)).map { enoughDisk($0, config.minFreeDiskBytes) } ?? false }
    /// Starts a model step's work instead of `run`; true when `id` is a model step.
    var modelStart: ((String) -> Bool)?
    func modelEvent(_ event: SetupEvent) { apply(event) }
    var modelSkipped: ((String) -> Void)?

    var permissionCheck: (() -> Void)?
    func permissionChanged(_ source: CaptureSource, state: PermissionController.State) {
        let id = source == .microphone ? "mic-test" : "system-audio-test"
        switch state {
        case .available: apply(.userCompleted(id))
        case .muted, .denied, .unavailable:
            if runner.states.first(where: { $0.0 == id })?.1 == .done { apply(.rerun(id)) }
        case .pending, .checking, .notChecked: break
        }
    }
    func start() { apply(.start) }
    /// Retry of a model step whose set failed queues the set again, so the step's next start asks for its work.
    func retry(_ id: String) {
        if let set = modelSteps.first(where: { $0.id == id })?.set, case .failed = modelHealth[set] { modelHealth[set] = .queued }
        apply(.retry(id))
    }
    /// Skip, and the skip's hook only when the runner took it.
    func skip(_ id: String) {
        apply(.userSkipped(id))
        if runner.states.first(where: { $0.0 == id })?.1 == .skipped { modelSkipped?(id) }
    }
    /// Run again. The model sets whose steps it resets are queued again, as on Retry, so a failure kept from before does
    /// not answer their start; a set's own failure report still fails them (`modelAvailability`).
    func rerun(_ id: String) {
        let before = runner.states
        apply(.rerun(id)) { [self] in
            for step in modelSteps where before.first(where: { $0.0 == step.id })?.1 != runner.states.first(where: { $0.0 == step.id })?.1 {
                if case .failed = modelHealth[step.set] { modelHealth[step.set] = .queued }
            }
        }
        if id == "mic-test" || id == "system-audio-test" { permissionCheck?() }
    }

    /// Applies one event, saves the state, and runs each step the runner starts off the main actor; the step reports
    /// back with `finished` or `failed`. `handled` runs after the runner and before any step starts.
    private func apply(_ event: SetupEvent, handled: () -> Void = {}) {
        let effects = runner.handle(event)
        handled()
        if writable {
            do {
                try saveSetupState(dir, runner.states)
            } catch {
                log.error("could not save the setup state: \((error as NSError).code, privacy: .public)")
            }
        }
        for case .startStep(let id) in effects {
            if let set = modelSteps.first(where: { $0.id == id })?.set, case .failed(let code) = modelHealth[set] {
                apply(.failed(id, modelFailure(code))); continue
            }
            if modelStart?(id) == true { continue }
            Task { apply(await Self.run(id, dir: dir, config: config)) }
        }
    }

    /// Runs one automatic step; a failure carries the reason the step shows.
    @concurrent
    private nonisolated static func run(_ id: String, dir: DataDir, config: SetupConfig) async -> SetupEvent {
        switch id {
        case "os-version":
            // R11: the running version against the lowest one `os-version` accepts.
            let v = ProcessInfo.processInfo.operatingSystemVersion
            let actual = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
            let min = config.minVersions.macos
            return switch versionAtLeast(actual, min) {
            case true?: .finished(id)
            case false?: .failed(id, S.setupFailOs("macOS", min, actual))
            case nil: .failed(id, S.setupFailOsUnknown(actual))
            }
        case "disk-space":
            // R12: the free bytes on the data folder's volume against the minimum; a read that fails says one plain
            // sentence, and only its code goes to the log.
            do {
                let free = try freeBytes(dir.root)
                return enoughDisk(free, config.minFreeDiskBytes)
                    ? .finished(id)
                    : .failed(id, S.setupFailSpace(gigabytesText(config.minFreeDiskBytes), gigabytesText(free)))
            } catch {
                log.error("free-space-read \((error as NSError).code, privacy: .public)")
                return .failed(id, S.setupFailSpaceUnknown())
            }
        default:
            preconditionFailure("every step in steps has a case in run")
        }
    }

    /// A size as the UI language writes gigabytes, from DeliaCore's rounded-down digits.
    nonisolated static func gigabytesText(_ bytes: Int64) -> String {
        let g = gigabytes(bytes)
        return S.unitGigabytes(String(g.whole), String(g.tenth))
    }
}
