import AVFoundation
import CoreAudio
import DeliaCore
import Foundation
import os

public struct PermissionProbeResult: Sendable {
    public enum State: Sendable { case opened, muted, denied, unavailable, occupied }
    public let state: State
    public let received: Bool
    public let peak: Float
    public let cleanupFailures: [HALCleanupFailure]
    /// The Mac's sound system refused to run the source (`kAudioHardwareNotRunningError`, 'stop').
    public var soundSystemStopped = false
    public init(state: State, received: Bool, peak: Float, cleanupFailures: [HALCleanupFailure] = []) {
        self.state = state; self.received = received; self.peak = peak; self.cleanupFailures = cleanupFailures
    }
}
public enum SourceAuthorization: Sendable { case unknown, authorized, denied }
public struct SourceAccess: Sendable {
    public var authorization: SourceAuthorization = .unknown
    public var health: PermissionProbeResult.State = .unavailable
    public init() {}
    public var mayRecord: Bool { authorization == .authorized }
    public var needsSettings: Bool { authorization == .denied }
    public mutating func apply(_ result: PermissionProbeResult) {
        guard result.state != .occupied else { return }
        health = result.state
        switch result.state {
        case .opened, .muted: authorization = .authorized
        case .denied: authorization = .denied
        case .unavailable, .occupied: break // A disconnected authorized device stays authorized.
        }
    }
}
public func requestMicrophone() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }
/// Authorization waits happen in the controller. Driver opening has its own deadline and dedicated thread.
actor PermissionProbes {
    private struct Attempt {
        let id: UUID
        var waiter: CheckedContinuation<PermissionProbeResult, Never>?
        let deadline: Task<Void, Never>
    }
    private var attempts: [CaptureSource: Attempt] = [:]
    private var pendingCleanup: [CaptureSource: HALResources] = [:]
    private var cleaning = Set<CaptureSource>()
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "permission-probe")
    private var openGate = SourceOpenGate.shared
    var opening: @Sendable (CaptureSource, CaptureConfig, Int, String, String?) throws -> HALDevice = {
        try HALDevice.open($0, config: $1, number: $2, name: $3, preferred: $4)
    }
    func useOpening(gate: SourceOpenGate = SourceOpenGate(),
                    _ value: @escaping @Sendable (CaptureSource, CaptureConfig, Int, String) throws -> HALDevice) {
        useMicrophoneOpening(gate: gate) { source, config, number, name, _ in try value(source, config, number, name) }
    }
    func useMicrophoneOpening(gate: SourceOpenGate = SourceOpenGate(),
                              _ value: @escaping @Sendable (CaptureSource, CaptureConfig, Int, String, String?) throws -> HALDevice) {
        precondition(attempts.isEmpty && pendingCleanup.isEmpty && cleaning.isEmpty); opening = value; openGate = gate
    }
    /// `preferred` is the chosen microphone's UID (recording R41); the default input stands in while it is missing.
    func run(_ source: CaptureSource, config: CaptureConfig, name: String, preferred: String? = nil) async -> PermissionProbeResult {
        guard attempts[source] == nil, !cleaning.contains(source) else { return Self.unavailable }
        if let resource = pendingCleanup[source] {
            cleaning.insert(source)
            let failures = await close(resource)
            cleaning.remove(source)
            if !failures.isEmpty { return Self.failedCleanup(failures) }
        }
        guard let lease = openGate.claim(source, probe: true) else {
            return PermissionProbeResult(state: openGate.isProbing(source) ? .unavailable : .occupied, received: false, peak: 0)
        }
        let id = UUID(), opening = opening
        return await withCheckedContinuation { continuation in
            let deadline = Task {
                do { try await Task.sleep(for: .milliseconds(config.deviceAnswerMs)) } catch { return }
                self.timedOut(source, id: id)
            }
            attempts[source] = Attempt(id: id, waiter: continuation, deadline: deadline)
            Thread.detachNewThread {
                let result = Result {
                    let handle = try lease.open { try opening(source, config, 0, name, preferred) }
                    do { try handle.start(); return handle }
                    catch {
                        let failures = handle.close()
                        if !failures.isEmpty { throw HALOpenFailure(underlying: error, resources: handle.resources, failures: failures) }
                        throw error
                    }
                }
                Task { await self.opened(source, id: id, config: config, result: result) }
            }
        }
    }
    private static var unavailable: PermissionProbeResult { PermissionProbeResult(state: .unavailable, received: false, peak: 0) }
    private static func failedCleanup(_ failures: [HALCleanupFailure]) -> PermissionProbeResult {
        PermissionProbeResult(state: .unavailable, received: false, peak: 0, cleanupFailures: failures)
    }
    private func retain(_ resource: HALResources, failures: [HALCleanupFailure]) {
        pendingCleanup[resource.source] = failures.isEmpty ? nil : resource
        for failure in failures {
            log.error("\(failure.operation.rawValue, privacy: .public) \(failure.status, privacy: .public)")
        }
    }
    private func close(_ resource: HALResources) async -> [HALCleanupFailure] {
        let failures = await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: resource.close()) }
        }
        retain(resource, failures: failures)
        return failures
    }
    private func timedOut(_ source: CaptureSource, id: UUID) {
        guard attempts[source]?.id == id else { return }
        attempts[source]?.waiter?.resume(returning: Self.unavailable); attempts[source]?.waiter = nil
        // Retain the attempt. Another probe cannot spawn another worker while this one is blocked.
    }
    private func opened(_ source: CaptureSource, id: UUID, config: CaptureConfig, result: Result<HALDevice, Error>) async {
        guard let attempt = attempts[source], attempt.id == id else { return }
        attempt.deadline.cancel()
        var answer = Self.unavailable
        if case .success(let handle) = result {
            if attempt.waiter != nil {
                do {
                    let converter = try SourceConverter(handle.format)
                    func checkStream() throws {
                        guard handle.ring.takeFlags() & (2 | 4 | 16) == 0 else {
                            handle.ring.enable(false); converter.reset()
                            throw CaptureRuleError.invalid
                        }
                    }
                    try checkStream()
                    let deadline = ContinuousClock.now + .seconds(config.probeSeconds) // after authorization and device start
                    var received = false, peak: Float = 0
                    while ContinuousClock.now < deadline {
                        try checkStream()
                        // HAL can replenish every consumed slot. Bound the pass and check time
                        // between packets so sampling still suspends and releases its source on time.
                        var remaining = handle.ring.capacity
                        while try remaining > 0 && ContinuousClock.now < deadline && handle.ring.pop({ stamp, raw, stride in
                            try checkStream()
                            received = true
                            for (_, samples) in try converter.feed(stamp, raw: raw, stride: stride, at: 0) {
                                peak = max(peak, levels(samples).peak)
                            }
                            try checkStream() // Discard tentative samples if their stream changed during conversion.
                        }) { remaining -= 1 }
                        try await Task.sleep(for: .milliseconds(config.mac.writerPollMs))
                    }
                    try checkStream()
                    answer = PermissionProbeResult(state: source == .microphone && (!received || peak == 0) ? .muted : .opened,
                        received: received, peak: peak)
                } catch let error as HALFailure where error.status == kAudioDevicePermissionsError {
                    answer = PermissionProbeResult(state: .denied, received: false, peak: 0)
                } catch {}
            }
            // Even an expired successful open retains its handle until its late cleanup finishes.
            let failures = await close(handle.resources)
            if !failures.isEmpty { answer = Self.failedCleanup(failures) }
            else if handle.ring.takeFlags() & (2 | 4 | 16) != 0 {
                // Cleanup ends the callback lifetime; recheck before publishing a successful probe.
                answer = Self.unavailable
            }
        } else if case .failure(let failure as HALOpenFailure) = result {
            retain(failure.resources, failures: failure.failures)
            answer = Self.failedCleanup(failure.failures)
        } else if case .failure(let error as HALFailure) = result, error.status == kAudioDevicePermissionsError {
            answer = PermissionProbeResult(state: .denied, received: false, peak: 0)
        }
        if case .failure(let error) = result, halStatus(error) == kAudioHardwareNotRunningError {
            log.error("source-open-failed \(kAudioHardwareNotRunningError, privacy: .public)")
            answer.soundSystemStopped = true
        }
        guard attempts[source]?.id == id else { return }
        attempts.removeValue(forKey: source)?.waiter?.resume(returning: answer)
    }
}
private let permissionProbes = PermissionProbes()
public func sourceProbeOutstanding(_ source: CaptureSource) -> Bool { SourceOpenGate.shared.isProbing(source) }
/// Run once after the current source lease ends, or immediately if it has already ended.
public func whenSourceReleased(_ source: CaptureSource, _ retry: @escaping @Sendable () -> Void) {
    SourceOpenGate.shared.whenReleased(source, retry)
}
public func probeSource(_ source: CaptureSource, config: CaptureConfig, name: String, preferredMicrophone: String? = nil) async -> PermissionProbeResult {
    await permissionProbes.run(source, config: config, name: name, preferred: source == .microphone ? preferredMicrophone : nil)
}
