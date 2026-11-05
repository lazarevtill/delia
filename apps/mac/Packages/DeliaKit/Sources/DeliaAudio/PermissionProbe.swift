import AVFoundation
import CoreAudio
import DeliaCore
import Foundation

public struct PermissionProbeResult: Sendable {
    public enum State: Sendable { case opened, muted, denied, unavailable }
    public let state: State
    public let received: Bool
    public let peak: Float
}
public enum SourceAuthorization: Sendable { case unknown, authorized, denied }
public struct SourceAccess: Sendable {
    public var authorization: SourceAuthorization = .unknown
    public var health: PermissionProbeResult.State = .unavailable
    public init() {}
    public var mayRecord: Bool { authorization == .authorized }
    public var needsSettings: Bool { authorization == .denied }
    public mutating func apply(_ result: PermissionProbeResult) {
        health = result.state
        switch result.state {
        case .opened, .muted: authorization = .authorized
        case .denied: authorization = .denied
        case .unavailable: break // A disconnected authorized device stays authorized.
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
    private var openGate = SourceOpenGate.shared
    var opening: @Sendable (CaptureSource, CaptureConfig, Int, String) throws -> HALDevice = {
        try HALDevice.open($0, config: $1, number: $2, name: $3)
    }
    func useOpening(gate: SourceOpenGate = SourceOpenGate(),
                    _ value: @escaping @Sendable (CaptureSource, CaptureConfig, Int, String) throws -> HALDevice) {
        precondition(attempts.isEmpty); opening = value; openGate = gate
    }
    func run(_ source: CaptureSource, config: CaptureConfig, name: String) async -> PermissionProbeResult {
        guard attempts[source] == nil, let lease = openGate.claim(source, probe: true) else { return Self.unavailable }
        let id = UUID(), opening = opening
        return await withCheckedContinuation { continuation in
            let deadline = Task {
                do { try await Task.sleep(for: .milliseconds(config.deviceAnswerMs)) } catch { return }
                self.timedOut(source, id: id)
            }
            attempts[source] = Attempt(id: id, waiter: continuation, deadline: deadline)
            Thread.detachNewThread {
                let result = Result {
                    let handle = try lease.open { try opening(source, config, 0, name) }
                    try handle.start(); return handle
                }
                Task { await self.opened(source, id: id, config: config, result: result) }
            }
        }
    }
    private static var unavailable: PermissionProbeResult { PermissionProbeResult(state: .unavailable, received: false, peak: 0) }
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
                    let begin = ContinuousClock.now // only after authorization and successful device start
                    var received = false, peak: Float = 0
                    while ContinuousClock.now - begin < .seconds(config.probeSeconds) {
                        while try handle.ring.pop({ stamp, raw, stride in
                            received = true
                            for (_, samples) in try converter.feed(stamp, raw: raw, stride: stride, at: 0) {
                                peak = max(peak, levels(samples).peak)
                            }
                        }) {}
                        try await Task.sleep(for: .milliseconds(config.mac.writerPollMs))
                    }
                    answer = PermissionProbeResult(state: source == .microphone && (!received || peak == 0) ? .muted : .opened,
                        received: received, peak: peak)
                } catch let error as HALFailure where error.status == kAudioDevicePermissionsError {
                    answer = PermissionProbeResult(state: .denied, received: false, peak: 0)
                } catch {}
            }
            // Even an expired successful open retains its handle until its late cleanup finishes.
            await withCheckedContinuation { continuation in
                Thread.detachNewThread { handle.close(); continuation.resume() }
            }
        } else if case .failure(let error as HALFailure) = result, error.status == kAudioDevicePermissionsError {
            answer = PermissionProbeResult(state: .denied, received: false, peak: 0)
        }
        guard attempts[source]?.id == id else { return }
        attempts.removeValue(forKey: source)?.waiter?.resume(returning: answer)
    }
}
private let permissionProbes = PermissionProbes()
public func sourceProbeOutstanding(_ source: CaptureSource) -> Bool { SourceOpenGate.shared.isProbing(source) }
public func probeSource(_ source: CaptureSource, config: CaptureConfig, name: String) async -> PermissionProbeResult {
    await permissionProbes.run(source, config: config, name: name)
}
