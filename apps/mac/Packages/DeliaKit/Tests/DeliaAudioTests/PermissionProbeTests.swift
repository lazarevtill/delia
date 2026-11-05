@testable import DeliaAudio
import DeliaCore
import Foundation
import Darwin
import CoreAudio
import Testing

extension CaptureTests {
private final class ProbeProducer: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var packets = 0
    let firstPacket = CloseBarrier()
    let delay: Double
    init(delay: Double) { self.delay = delay }
    var consumed: Int { lock.withLock { packets } }
    func stop() { lock.withLock { active = false } }
    func refill(_ ring: PacketRing) {
        let first = lock.withLock {
            packets += 1
            if active { RefillingRing.push(ring) }
            return packets == 1
        }
        if first { firstPacket.block() }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
    }
}

// spec: setup R16 recording R16 R25
@Test(arguments: [0.0, 0.01]) static func continuouslyRefilledProbeKeepsDeadlineYieldsAndReleasesLease(packetDelay: Double) async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf:
        root.appending(path: "shared/config/recording.json"))) as? [String: Any])
    json["probeSeconds"] = 0.1; json["deviceAnswerMs"] = 1000
    let config = try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
    let probes = PermissionProbes(), gate = SourceOpenGate(), prototype = try syntheticHandle(.system)
    let producer = ProbeProducer(delay: packetDelay), completed = CounterForTest(), queued = CounterForTest()
    let opened = CounterForTest(), closed = CounterForTest()
    let ring = try PacketRing(slots: 64, frames: 16, format: prototype.format, number: 1,
        consumedForTest: { producer.refill($0) })
    let handle = HALDevice(testSource: .system, format: prototype.format, ring: ring, closing: { closed.increment() })
    defer { producer.stop(); producer.firstPacket.release(); _ = handle.close() }
    await probes.useOpening(gate: gate) { source, _, _, _ in
        if source == .system {
            opened.increment()
            if opened.value == 1 {
                ring.enable(true); RefillingRing.push(ring); RefillingRing.push(ring)
                return handle
            }
        } else {
            #expect(producer.consumed <= ring.capacity, "the first pass must yield after at most one ring capacity")
            #expect(completed.value == 0 && gate.isProbing(.system), "another source must run while the first probe is sampling")
        }
        return try syntheticHandle(source)
    }
    let first = Task {
        let result = await probes.run(.system, config: config, name: "test")
        completed.increment(); return result
    }
    try await until { producer.firstPacket.entered }
    // Queue actor work while the first packet is held, then keep the ring nonempty at every pop.
    let other = Task {
        queued.increment()
        return await probes.run(.microphone, config: config, name: "test")
    }
    try await until { queued.value == 1 }
    producer.firstPacket.release()
    let deadline = ContinuousClock.now + .seconds(config.probeSeconds) + .milliseconds(250)
    while completed.value == 0 && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(completed.value == 1, "sampling must finish within its deadline plus one packet, polling and scheduling tolerance")
    #expect(closed.value == 1 && !gate.isProbing(.system), "completion must release the source lease despite continuous refill")
    if packetDelay == 0 { #expect(producer.consumed > ring.capacity, "exercise more than one bounded pass") }
    else { #expect(producer.consumed < ring.capacity, "check the deadline between packets, before the pass is exhausted") }
    // Unblock the old infinite drain only after recording its failures, so RED itself terminates.
    producer.stop()
    let result = await first.value
    #expect(result.state == .opened && result.received && result.peak > 0)
    #expect(await other.value.state == .muted)
    #expect(await probes.run(.system, config: config, name: "test").state == .opened)
    #expect(opened.value == 2 && !gate.isProbing(.system))
}

// spec: setup R16 recording R16 R25
@Test(arguments: [false, true]) static func sourceReleaseNotifiesOnceEvenIfReleasedBeforeRegistration(releaseFirst: Bool) throws {
    let gate = SourceOpenGate(), notifications = CounterForTest()
    var lease = gate.claim(.system)
    try #require(lease != nil)
    if releaseFirst { lease = nil }
    gate.whenReleased(.system) {
        notifications.increment()
        // Reentering the gate also proves notification runs outside its lock.
        let next = gate.claim(.system)
        #expect(next != nil)
        withExtendedLifetime(next) {}
    }
    #expect(notifications.value == (releaseFirst ? 1 : 0))
    withExtendedLifetime(lease) {}
    lease = nil
    #expect(notifications.value == 1)
    var later = gate.claim(.system)
    try #require(later != nil)
    withExtendedLifetime(later) {}
    later = nil
    #expect(notifications.value == 1)
}

// spec: setup R16 recording R16 R17
@Test(arguments: [false, true]) static func failedProbeCloseIsRetriedBeforeAnotherOpen(partialOpen: Bool) async throws {
    let probes = PermissionProbes(), gate = SourceOpenGate(), closes = CounterForTest(), opens = CounterForTest()
    let config = try fastConfig(), prototype = try syntheticHandle(.system)
    var calls = HALCalls()
    calls.destroyTap = { _ in
        closes.increment(); return closes.value <= 2 ? kAudioHardwareUnspecifiedError : noErr
    }
    let handle = HALDevice(testSource: .system, format: prototype.format, ring: prototype.ring, calls: calls, tap: 7)
    defer { _ = handle.close(); _ = handle.close(); _ = handle.close() }
    await probes.useOpening(gate: gate) { source, _, _, _ in
        opens.increment()
        if opens.value > 1 { return try syntheticHandle(source) }
        if partialOpen {
            throw HALOpenFailure(underlying: HALFailure(status: kAudioHardwareBadDeviceError),
                resources: handle.resources, failures: handle.close())
        }
        return handle
    }
    let failed = await probes.run(.system, config: config, name: "test")
    #expect(failed.state == .unavailable)
    #expect(failed.cleanupFailures.map(\.operation) == [.destroyTap])
    #expect(failed.cleanupFailures.map(\.status) == [kAudioHardwareUnspecifiedError])
    #expect(gate.isProbing(.system))
    #expect(await probes.run(.system, config: config, name: "test").state == .unavailable)
    #expect(opens.value == 1 && closes.value == 2)
    #expect(gate.isProbing(.system))
    #expect(await probes.run(.system, config: config, name: "test").state == .opened)
    #expect(opens.value == 2 && closes.value == 3)
    #expect(!gate.isProbing(.system))
}

// spec: setup R16 recording R16
@Test static func timedOutAuthorizedProbeAllowsSystemAndCleansUpItsSingleLateHandle() async throws {
    let probes = PermissionProbes(), barrier = CloseBarrier(), attempts = CounterForTest(), closed = CounterForTest()
    let config = try fastConfig()
    await probes.useOpening { source, _, _, _ in
        if source == .microphone { attempts.increment(); barrier.block() }
        return try syntheticHandle(source, closing: { if source == .microphone { closed.increment() } })
    }
    let begin = ContinuousClock.now
    #expect(await probes.run(.microphone, config: config, name: "test").state == .unavailable)
    #expect(ContinuousClock.now - begin < .milliseconds(500))
    #expect(await probes.run(.microphone, config: config, name: "test").state == .unavailable)
    #expect(attempts.value == 1)
    #expect(await probes.run(.system, config: config, name: "test").state == .opened)
    barrier.release(); try await until { closed.value == 1 }
}

// spec: recording R25 setup R16
@Test static func authorizationSurvivesAnUnavailableDeviceWithoutASettingsCard() {
    var access = SourceAccess(); access.authorization = .authorized
    access.apply(PermissionProbeResult(state: .unavailable, received: false, peak: 0))
    #expect(access.mayRecord && !access.needsSettings && access.authorization == .authorized)
    access.apply(PermissionProbeResult(state: .denied, received: false, peak: 0))
    #expect(!access.mayRecord && access.needsSettings)
}


// spec: recording R25 setup R16
@Test static func unknownAuthorizationNeverAdmitsCapture() {
    var access = SourceAccess()
    #expect(!access.mayRecord && !access.needsSettings)
    access.apply(PermissionProbeResult(state: .unavailable, received: false, peak: 0))
    #expect(access.authorization == .unknown && !access.mayRecord)
}

// spec: recording R16 R25 setup R16
@Test static func unresolvedProbeBlocksCaptureUntilItsLateCleanupFinishes() async throws {
    let probes = PermissionProbes(), opening = CloseBarrier(), closing = CloseBarrier()
    let attempts = CounterForTest(), captures = CounterForTest(), closed = CounterForTest()
    let config = try fastConfig(), gate = SourceOpenGate()
    await probes.useOpening(gate: gate) { source, _, _, _ in
        attempts.increment(); opening.block()
        return try syntheticHandle(source, closing: { closing.block(); closed.increment() })
    }
    // A timed-out system permission operation must not grant authorization.
    var unknown = SourceAccess()
    unknown.apply(await probes.run(.system, config: config, name: "test"))
    #expect(unknown.authorization == .unknown && !unknown.mayRecord)
    #expect(await probes.run(.system, config: config, name: "test").state == .unavailable)
    #expect(attempts.value == 1)
    // Even previously authorized capture must respect the outstanding probe's source slot.
    var authorized = SourceAccess(); authorized.authorization = .authorized
    authorized.apply(PermissionProbeResult(state: .unavailable, received: false, peak: 0))
    #expect(authorized.mayRecord)
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: config,
        name: "test", permitted: authorized.mayRecord ? [.system] : []) { _ in }
    await session.useOpening(gate: gate) { source, _, _, _ in
        captures.increment(); return try syntheticHandle(source)
    }
    #expect(await !session.start())
    #expect(captures.value == 0)
    opening.release(); try await until { closing.entered }
    try await Task.sleep(for: .milliseconds(config.reopenAfterMs * 3))
    #expect(captures.value == 0) // Closing a late handle still owns the source slot.
    closing.release(); try await until { closed.value == 1 }
    try await until { captures.value > 0 }
    #expect(captures.value == 1)
    _ = try await session.stop(at: mach_continuous_time())
}
}
