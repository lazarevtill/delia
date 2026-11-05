// The guided setup's executor (docs/specs/setup.md, design 7.11): the Mac's step list, what each step does and saving
// the state after every event. `SetupRunner` decides which step starts; this runs it and reports back.

import DeliaAudio
import DeliaCore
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
    /// Every Mac step in definition order; a new step goes here and into `run`.
    private static let steps = [
        StepDef(id: "os-version", needsUser: false, dependsOn: []),
        StepDef(id: "disk-space", needsUser: false, dependsOn: []),
        StepDef(id: "mic-test", needsUser: true, dependsOn: []),
        StepDef(id: "system-audio-test", needsUser: true, dependsOn: []),
    ]

    /// Whether setup was complete at launch, before any step ran: if not, the window opens on Setup (R13).
    let completeAtLaunch: Bool
    private var runner: SetupRunner
    private let dir: DataDir
    private let config: SetupConfig
    /// False when the saved state could not be read at launch: saving would lose its done and skipped steps, so this
    /// launch leaves the file as it is (R7).
    private let writable: Bool

    /// The runner over the saved state (R7); it fails only on an invalid step list (R10).
    init(dir: DataDir, config: SetupConfig) throws {
        var saved: [String: StepState] = [:]
        var writable = true
        do {
            saved = try loadSetupState(dir)
        } catch {
            let code = (error as NSError).code
            log.error("could not read the setup state, so this launch does not save it: \(code, privacy: .public)")
            writable = false
        }
        let runner = try SetupRunner(steps: Self.steps, maxParallel: config.maxParallel, saved: saved)
        completeAtLaunch = runner.isComplete
        self.runner = runner
        self.dir = dir
        self.config = config
        self.writable = writable
    }

    var states: [(String, StepState)] { runner.states }
    var isComplete: Bool { runner.isComplete }
    /// The steps that are done or skipped (R8).
    var done: Int { runner.states.count(where: { $0.1 == .done || $0.1 == .skipped }) }

    var permissionCheck: (() -> Void)?
    func permissionChanged(_ source: CaptureSource, state: PermissionController.State) {
        let id = source == .microphone ? "mic-test" : "system-audio-test"
        switch state {
        case .available: apply(.userCompleted(id))
        case .muted, .denied, .unavailable:
            if runner.states.first(where: { $0.0 == id })?.1 == .done { apply(.rerun(id)) }
        case .pending, .checking: break
        }
    }
    func start() { apply(.start) }
    func retry(_ id: String) { apply(.retry(id)) }
    func skip(_ id: String) { apply(.userSkipped(id)) }
    func rerun(_ id: String) {
        apply(.rerun(id))
        if id == "mic-test" || id == "system-audio-test" { permissionCheck?() }
    }

    /// Applies one event, saves the state, and runs each step the runner starts off the main actor; the step reports
    /// back with `finished` or `failed`.
    private func apply(_ event: SetupEvent) {
        let effects = runner.handle(event)
        if writable {
            do {
                try saveSetupState(dir, runner.states)
            } catch {
                log.error("could not save the setup state: \((error as NSError).code, privacy: .public)")
            }
        }
        for case .startStep(let id) in effects {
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
            // R12: the free bytes on the data folder's volume against the minimum, or what macOS said.
            do {
                let free = try freeBytes(dir.root)
                return enoughDisk(free, config.minFreeDiskBytes)
                    ? .finished(id)
                    : .failed(id, S.setupFailDisk(gigabytesText(config.minFreeDiskBytes), gigabytesText(free)))
            } catch {
                return .failed(id, error.localizedDescription)
            }
        default:
            preconditionFailure("every step in steps has a case in run")
        }
    }

    /// A size as the UI language writes gigabytes, from DeliaCore's rounded-down digits.
    private nonisolated static func gigabytesText(_ bytes: Int64) -> String {
        let g = gigabytes(bytes)
        return S.unitGigabytes(String(g.whole), String(g.tenth))
    }
}
