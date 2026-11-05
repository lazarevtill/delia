@testable import DeliaAudio
import CoreAudio
import DeliaCore
import DeliaStore
import Foundation
import Testing

private func controllerConfig(retentionBudget: Int64? = nil, deviceAnswerMs: Int? = nil) throws -> CaptureConfig {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/config/recording.json"))) as? [String: Any])
    json["probeSeconds"] = 0.01
    if let retentionBudget { json["audioRetentionBytes"] = retentionBudget }
    if let deviceAnswerMs { json["deviceAnswerMs"] = deviceAnswerMs }
    return try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
}
private func controllerHandle(_ source: CaptureSource) throws -> HALDevice {
    let f = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
        mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    return HALDevice(testSource: source, format: f, ring: try PacketRing(slots: 4, frames: 16, format: f, number: 1))
}

// spec: recording R22 R31
@MainActor @Test func launchReportsRetentionCodesAndKeepsRecoveredNotes() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(retentionBudget: 0)
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    for id in 1...4 {
        var note = try await store.create(startMs: Int64(id), title: "private-title", startLocal: "test")
        note.header.status = id == 4 ? .recording : .ready; note.header.recorded = [.microphone]
        try await store.save(note)
        let writer = try WavWriter(store.folder(note.header.id).appending(path: "mic.wav"))
        try writer.append([0.25]); try writer.end(at: 1)
    }
    let corrupt = try store.folder("1").appending(path: "note.json")
    let encoded = try String(contentsOf: corrupt, encoding: .utf8)
    try Data(encoded.replacingOccurrences(of: "\"myNotes\":\"\",", with: "").utf8).write(to: corrupt)
    let blocked = try store.folder("2")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blocked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }
    let controller = RecordingController(store: store, config: config, name: "test")
    try await controller.launch()
    #expect(controller.message == S.errorUnexpected("delete-failed, note-invalid"))
    #expect(controller.pending.map(\.id) == ["4"])
    #expect(try await store.load("4").header.status == .processing)
    #expect(!FileManager.default.fileExists(atPath: try store.folder("3").appending(path: "mic.wav").path))
    #expect(FileManager.default.fileExists(atPath: blocked.appending(path: "mic.wav").path))
}

// spec: setup R16 recording R16 R25
@MainActor @Test func activationWhileRecordingPreservesOccupiedSourcesAndSetup() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(), gate = SourceOpenGate(), probes = PermissionProbes()
    let setup = try SetupController(dir: dir, config: SetupConfig(maxParallel: 2, minFreeDiskBytes: 0,
        minVersions: .init(macos: "26.0.0")))
    setup.start()
    try await waitFor { setup.states.filter { !$0.0.hasSuffix("-test") }.allSatisfy { $0.1 == .done } }
    let permissions = PermissionController(config: config, name: "test")
    permissions.onSourceRelease = gate.whenReleased
    permissions.authorizationStatus = { .authorized }
    permissions.probe = { _, _, _ in PermissionProbeResult(state: .opened, received: true, peak: 1) }
    var updates = 0
    permissions.update = { source, state in updates += 1; setup.permissionChanged(source, state: state) }
    await permissions.firstLaunch()
    #expect(setup.states.filter { $0.0.hasSuffix("-test") }.allSatisfy { $0.1 == .done })
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    controller.allowed = { permissions.allowed }
    controller.didBecomeIdle = { Task { await permissions.recordingEnded() } }
    controller.configure = { session in
        await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source) }
    }
    await probes.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source) }
    permissions.probe = { source, config, name in await probes.run(source, config: config, name: name) }
    controller.record(); try await waitFor { controller.state == .recording }
    updates = 0
    await permissions.becameActive()
    #expect(permissions.microphone == .available && permissions.system == .available)
    #expect(permissions.microphoneAccess.health == .opened && permissions.systemAccess.health == .opened)
    #expect(permissions.allowed == Set(CaptureSource.allCases))
    #expect(updates == 0)
    #expect(setup.states.filter { $0.0.hasSuffix("-test") }.allSatisfy { $0.1 == .done })
    controller.stop(); try await waitFor { controller.state == .idle }
    try await waitFor { updates == 2 }
    #expect(permissions.microphone == .muted && permissions.system == .available)
    #expect(permissions.allowed == Set(CaptureSource.allCases))
    #expect(setup.states.first { $0.0 == "system-audio-test" }?.1 == .done)
}

private actor ReplyGate {
    var waiting: CheckedContinuation<Void, Never>?
    var entered = false
    func hold() async { entered = true; await withCheckedContinuation { waiting = $0 } }
    func release() { waiting?.resume(); waiting = nil }
}
private final class ControllerOpenBarrier: @unchecked Sendable {
    private let condition = NSCondition()
    private var released = false
    private var holding = false
    var entered: Bool { condition.withLock { holding } }
    func hold() {
        condition.lock(); defer { condition.unlock() }
        holding = true
        while !released { condition.wait() }
    }
    func release() {
        condition.lock(); released = true; condition.broadcast(); condition.unlock()
    }
}

// spec: setup R16 recording R16 R25
@MainActor @Test func leaseReleaseRechecksAnOccupiedProbeAfterStopOutlivesItsOpen() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(deviceAnswerMs: 40), gate = SourceOpenGate(), probes = PermissionProbes()
    let opening = ControllerOpenBarrier(), closing = ControllerOpenBarrier()
    defer { opening.release(); closing.release() }
    let setup = try SetupController(dir: dir, config: SetupConfig(maxParallel: 2, minFreeDiskBytes: 0,
        minVersions: .init(macos: "26.0.0")))
    setup.start()
    let permissions = PermissionController(config: config, name: "test")
    permissions.onSourceRelease = gate.whenReleased
    permissions.authorizationStatus = { .authorized }
    permissions.probe = { _, _, _ in PermissionProbeResult(state: .opened, received: true, peak: 1) }
    permissions.update = { source, state in setup.permissionChanged(source, state: state) }
    await permissions.firstLaunch()
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    controller.allowed = { permissions.allowed }
    controller.didBecomeIdle = { Task { await permissions.recordingEnded() } }
    controller.configure = { session in
        await session.useOpening(gate: gate) { source, _, _, _ in
            if source == .system { opening.hold() }
            return try controllerHandle(source)
        }
        await session.useClosing { handle in
            if handle.source == .system { closing.hold() }
            return handle.close()
        }
    }
    await probes.useOpening(gate: gate) { source, _, _, _ in
        if source == .system { throw HALFailure(status: kAudioDevicePermissionsError) }
        return try controllerHandle(source)
    }
    var occupiedWhileIdle = false, systemChecks = 0
    permissions.probe = { source, config, name in
        let result = await probes.run(source, config: config, name: name)
        if source == .system {
            systemChecks += 1
            if controller.state == .idle && result.state == .occupied { occupiedWhileIdle = true }
        }
        return result
    }
    controller.record(); try await waitFor { controller.state == .recording }
    // start() has returned only after the blocked system open's deadline expired.
    await permissions.becameActive()
    #expect(systemChecks == 1 && permissions.system == .available)
    controller.stop(); try await waitFor { controller.state == .idle && occupiedWhileIdle }
    #expect(systemChecks == 2 && permissions.system == .available)
    #expect(setup.states.first { $0.0 == "system-audio-test" }?.1 == .done)
    opening.release()
    // The late handle still holds the lease until close completes.
    try await waitFor { closing.entered }
    #expect((await probes.run(.system, config: config, name: "test")).state == .occupied)
    closing.release()
    try? await waitFor { permissions.system == .denied }
    #expect(permissions.system == .denied)
    #expect(systemChecks == 3)
    #expect(permissions.systemAccess.needsSettings && !permissions.allowed.contains(.system))
    #expect(setup.states.first { $0.0 == "system-audio-test" }?.1 == .waitingForUser)
}
@MainActor private func waitFor(_ predicate: () async throws -> Bool) async throws {
    for _ in 0..<1000 {
        if try await predicate() { return }; try await Task.sleep(for: .milliseconds(2))
    }
    throw CaptureRuleError.invalid
}
// spec: recording R13 R17 R25
@MainActor @Test func lateSnapshotsAndStoreRepliesCannotReplaceANewRecord() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/config/recording.json"))) as? [String: Any])
    json["monitorIntervalMs"] = 60000
    let config = try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
    let controller = RecordingController(store: store, config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in
        await session.useOpening { source, _, _, _ in
            let f = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
                mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
            return HALDevice(testSource: source, format: f, ring: try PacketRing(slots: 4, frames: 16, format: f, number: 1))
        }
    }
    controller.record(); try await waitFor { controller.state == .recording }
    let oldID = try #require(controller.lastID), oldGeneration = controller.generation
    let originalSave = controller.persistStatus, gate = ReplyGate()
    controller.persistStatus = { value in
        let saved = try await originalSave(value); await gate.hold(); return saved
    }
    let old = CaptureSnapshot(recordingID: oldID, generation: oldGeneration, sequence: 1, sources: [])
    let pending = Task { await controller.statusChanged(old) }
    try await waitFor { await gate.entered }
    controller.stop(); try await waitFor { controller.state == .idle }
    controller.persistStatus = originalSave
    controller.record(); try await waitFor { controller.state == .recording }
    let newID = try #require(controller.lastID), newGeneration = controller.generation
    try #require(newID != oldID && newGeneration != oldGeneration)
    // Match sequence numbers across recordings so the sequence guard cannot mask a missing identity check.
    await controller.statusChanged(CaptureSnapshot(recordingID: newID, generation: newGeneration, sequence: 1, sources: []))
    #expect(try await store.load(newID).header.captureSequence == 1)
    await gate.release(); await pending.value
    await controller.statusChanged(CaptureSnapshot(recordingID: oldID, generation: oldGeneration, sequence: 99, sources: []))
    // A fresh valid update must still address the new note after the old store reply arrived.
    await controller.statusChanged(CaptureSnapshot(recordingID: newID, generation: newGeneration, sequence: 2, sources: []))
    #expect(try await store.load(newID).header.captureSequence == 2)
    #expect(try await store.load(oldID).header.captureSequence == 1)
    #expect(try await store.captureStatus(newID, generation: oldGeneration, sequence: 100, sources: []) == nil)
    #expect(try await store.captureStatus(newID, generation: newGeneration, sequence: 1, sources: []) == nil)
    #expect(controller.lastID == newID && controller.state == .recording)
    controller.stop(); try await waitFor { controller.state == .idle }
}

private final class ControllerCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() -> Int { lock.withLock { count += 1; return count } }
}

// spec: recording R16 R17 R25
@MainActor @Test(arguments: [1, 2]) func failedTapCleanupIsRetriedBeforeTheNextRecording(failures: Int) async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let config = try JSONDecoder().decode(CaptureConfig.self,
        from: Data(contentsOf: root.appending(path: "shared/config/recording.json")))
    let controller = RecordingController(store: store, config: config, name: "test")
    let gate = SourceOpenGate(), destroys = ControllerCounter(), opens = ControllerCounter()
    let prototype = try controllerHandle(.system)
    var calls = HALCalls()
    calls.destroyTap = { _ in
        #expect(!Thread.isMainThread)
        return destroys.increment() <= failures ? kAudioHardwareUnspecifiedError : noErr
    }
    let handle = HALDevice(testSource: .system, format: prototype.format, ring: prototype.ring, calls: calls, tap: 7)
    defer { _ = handle.close() }
    controller.allowed = { [.system] }
    controller.configure = { session in
        await session.useOpening(gate: gate) { source, _, _, _ in
            opens.increment() == 1 ? handle : try controllerHandle(source)
        }
    }
    controller.record(); try await waitFor { controller.state == .recording }
    let id = try #require(controller.lastID)
    controller.stop(); try await waitFor { controller.state == .idle }
    let note = try await store.load(id)
    let samples = try #require(note.header.stopSamples)
    #expect(try recordedSampleCount(store.folder(id).appending(path: "system.wav")) == samples)
    #expect(note.header.status == .failed)
    #expect(controller.pending.isEmpty)
    #expect(controller.message == S.captureSaveFailed())
    #expect(destroys.value == 1 && gate.claim(.system) == nil)
    for attempt in 1...failures {
        controller.record(); try await waitFor { controller.state != .starting }
        #expect(destroys.value == attempt + 1)
        if attempt < failures {
            #expect(controller.state == .idle && opens.value == 1)
            #expect(gate.claim(.system) == nil, "a failed retry must retain the source lease")
        }
    }
    #expect(controller.state == .recording && opens.value == 2)
    #expect(gate.claim(.system) == nil, "the new recording owns the same source")
    controller.stop(); try await waitFor { controller.state == .idle }
    #expect(gate.claim(.system) != nil)
    #expect(try await store.load(id).header.stopSamples == samples)
    #expect(destroys.value == failures + 1)
}
