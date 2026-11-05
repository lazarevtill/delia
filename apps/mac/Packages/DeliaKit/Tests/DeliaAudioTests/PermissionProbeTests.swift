@testable import DeliaAudio
import DeliaCore
import Foundation
import Darwin
import CoreAudio
import Testing

extension CaptureTests {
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
