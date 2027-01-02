@testable import DeliaAudio
import CoreAudio
import DeliaAudioRT
import DeliaCore
@testable import DeliaNotes
import DeliaSpeech
import DeliaStore
import Foundation
import Synchronization
import Testing

private func controllerConfig(retentionBudget: Int64? = nil, deviceAnswerMs: Int? = nil, probeSeconds: Double = 0.01,
                              reopenAfterMs: Int? = nil, lookupWatchdogMs: Int? = nil, monitorIntervalMs: Int? = nil) throws -> CaptureConfig {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/config/recording.json"))) as? [String: Any])
    json["probeSeconds"] = probeSeconds
    if let retentionBudget { json["audioRetentionBytes"] = retentionBudget }
    if let deviceAnswerMs { json["deviceAnswerMs"] = deviceAnswerMs }
    if let reopenAfterMs { json["reopenAfterMs"] = reopenAfterMs }
    if let monitorIntervalMs { json["monitorIntervalMs"] = monitorIntervalMs }
    if let lookupWatchdogMs, var mac = json["mac"] as? [String: Any] { mac["lookupWatchdogMs"] = lookupWatchdogMs; json["mac"] = mac }
    return try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
}
/// `sounding`: the source delivers a packet as it starts, as a real one does, so its recording has sound (recording R25).
func controllerHandle(_ source: CaptureSource, binding: MicrophoneBinding = .followsDefault, calls: HALCalls = HALCalls(),
                      sounding: Bool = false) throws -> HALDevice {
    let f = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
        mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    let ring = try PacketRing(slots: 4, frames: 16, format: f, number: 1)
    var calls = calls
    if sounding { calls.start = soundingStart(ring) }
    return HALDevice(testSource: source, format: f, ring: ring, calls: calls, binding: binding)
}
/// A start that delivers one silent packet, as a real source's first callback does.
func soundingStart(_ ring: PacketRing) -> @Sendable (AudioObjectID, AudioDeviceIOProcID?) -> OSStatus {
    { _, _ in push(ring, 0); return noErr }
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
    #expect(controller.notice == .recoveryFailed)
    #expect(controller.pending.map(\.id) == ["4"])
    #expect(try await store.load("4").header.status == .processing)
    #expect(!FileManager.default.fileExists(atPath: try store.folder("3").appending(path: "mic.wav").path))
    #expect(FileManager.default.fileExists(atPath: blocked.appending(path: "mic.wav").path))
}

// spec: recording R31: the sweep after a run's ready save keeps launch's budget, `audioRetentionBytes`, so neither
// lets the kept audio grow back to another
@MainActor @Test func aRunSweepsToTheBudgetLaunchSweepsTo() throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(retentionBudget: 1)
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    let shared = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/config")
    func data(_ name: String) throws -> Data { try Data(contentsOf: shared.appending(path: name)) }
    func json<T: Decodable>(_ name: String) throws -> T { try JSONDecoder().decode(T.self, from: data(name)) }
    let steps: ModelStepConfig = try json("model-steps-mac.json")
    let transcription = try TranscriptionApp(store: store, models: dir.root.appending(path: "models", directoryHint: .isDirectory),
        settings: json("transcription-mac.json"), speech: data("speech.json"), manifestData: data("models-mac.json"),
        sharedModels: data("models.json"), transfer: json("net.json"), storage: json("storage.json"), steps: steps.steps,
        recording: RecordingController(store: store, config: config, name: "test"),
        setup: SetupController(dir: dir, config: json("setup.json"), modelSteps: steps.steps), appSettings: AppSettings(dir: dir), reconcileModels: false)
    #expect(transcription.coordinator.retention() == (1, nil))
}

// spec: note R6 recording R22
@MainActor @Test func launchReportsADamagedOrUnsavableRecordingAndRecoversTheOthers() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig()
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    for id in 1...3 {
        var note = try await store.create(startMs: Int64(id), title: "private-title", startLocal: "test")
        note.header.recorded = [.microphone]; try await store.save(note)
        let writer = try WavWriter(store.folder(note.header.id).appending(path: "mic.wav"))
        try writer.append([0.25]); try writer.end(at: 1)
    }
    // Listed first: a note whose folder cannot be written, so recovery cannot save it; launch still goes on.
    let blocked = try store.folder("3")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blocked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }
    // Then a valid header over a body without a required field.
    let damaged = try store.folder("2").appending(path: "note.json")
    let encoded = try String(contentsOf: damaged, encoding: .utf8)
    try Data(encoded.replacingOccurrences(of: "\"myNotes\":\"\",", with: "").utf8).write(to: damaged)
    let controller = RecordingController(store: store, config: config, name: "test")
    try await controller.launch()
    #expect(controller.pending.map(\.id) == ["1"])
    #expect(try await store.load("1").header.status == .processing)
    #expect(try await store.load("3").header.status == .recording, "the next launch tries it again")
    #expect(controller.notice == .recoveryFailed)
    #expect(FileManager.default.fileExists(atPath: damaged.path + ".bad"))
    #expect(FileManager.default.fileExists(atPath: try store.folder("2").appending(path: "mic.wav").path))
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
    controller.willStart = { permissions.recordingWillStart() }
    controller.didFinishStarting = { permissions.recordingStartFinished() }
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
// A saved choice makes the old probe stale immediately, including a result still in flight.
// A new device that works also clears a previous failure, without waiting for an app activation.
// spec: recording R41 setup R13 R16
@MainActor @Test(.timeLimit(.minutes(1))) func onlyTheSelectedMicrophonesProbeCanMakeRecordReady() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), permissions = runtime.permissions
    let held = ReplyGate()
    var tested: [String?] = []
    permissions.authorizationStatus = { .authorized }
    connectMicrophone(settings: runtime.appSettings, recording: runtime.recording, permissions: permissions, realAudio: true) { _, _, _, uid in
        tested.append(uid)
        if uid == "slow" { await held.hold() }
        let works = uid != "missing"
        return PermissionProbeResult(state: works ? .opened : .unavailable, received: works, peak: works ? 1 : 0)
    }
    await permissions.ask(.microphone)
    #expect(permissions.captureReady(recordCallSound: false))
    let change = Task { await runtime.choose { $0.microphone = ChosenMicrophone(uid: "slow", name: "Slow") } }
    try await waitFor { await held.entered }
    #expect(!permissions.captureReady(recordCallSound: false))
    await runtime.choose { $0.microphone = ChosenMicrophone(uid: "missing", name: "Missing") }
    await held.release(); await change.value
    try await waitFor { permissions.microphone == .unavailable }
    #expect(!permissions.captureReady(recordCallSound: false))
    await runtime.choose { $0.microphone = nil }
    try await waitFor { permissions.captureReady(recordCallSound: false) }
    #expect(tested == [nil, "slow", "missing", nil])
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
    // The blocked system open must outlive this deadline, and the microphone open must fit in it on a loaded machine.
    let config = try controllerConfig(deviceAnswerMs: 1000), gate = SourceOpenGate(), probes = PermissionProbes()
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
    controller.willStart = { permissions.recordingWillStart() }
    controller.didFinishStarting = { permissions.recordingStartFinished() }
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
        await session.useOpening { source, _, _, _ in try controllerHandle(source, sounding: true) }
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
    // A fresh valid update, with sources that differ from the saved ones, must still address the new note after the old
    // store reply arrived.
    let changed = [SourceSnapshot(info: SourceInfo(.microphone), connected: true, level: 0)]
    await controller.statusChanged(CaptureSnapshot(recordingID: newID, generation: newGeneration, sequence: 2, sources: changed))
    #expect(try await store.load(newID).header.captureSequence == 2)
    #expect(try await store.load(oldID).header.captureSequence == 1)
    #expect(try await store.captureStatus(newID, generation: oldGeneration, sequence: 100, sources: []) == nil)
    #expect(try await store.captureStatus(newID, generation: newGeneration, sequence: 1, sources: []) == nil)
    #expect(controller.lastID == newID && controller.state == .recording)
    controller.stop(); try await waitFor { controller.state == .idle }
}

// The monitor's status arrives every `monitorIntervalMs`; the sources' saved infos rarely change after the first
// seconds, so a status that changes none of them saves nothing and takes only its levels and the lookup notice.
// spec: recording R17 R41
@MainActor @Test func aStatusThatChangesNoSourceIsNotSavedAgain() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let controller = RecordingController(store: store, config: try controllerConfig(monitorIntervalMs: 60000), name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in
        await session.useOpening { source, _, _, _ in try controllerHandle(source, sounding: true) }
    }
    controller.record(); try await waitFor { controller.state == .recording }
    let id = try #require(controller.lastID), generation = controller.generation
    let saves = ControllerCounter(), save = controller.persistStatus
    controller.persistStatus = { value in _ = saves.increment(); return try await save(value) }
    func status(_ sequence: Int, peak: Int, level: Float, stalled: Bool = false) -> CaptureSnapshot {
        var info = SourceInfo(.microphone); info.received = true; info.peakPermille = peak
        return CaptureSnapshot(recordingID: id, generation: generation, sequence: sequence,
                               sources: [SourceSnapshot(info: info, connected: true, level: level)], lookupStalled: stalled)
    }
    await controller.statusChanged(status(1, peak: 10, level: 0.1))
    await controller.statusChanged(status(2, peak: 10, level: 0.2, stalled: true))
    #expect(saves.value == 1, "the same sources are not saved again")
    #expect(try await store.load(id).header.captureSequence == 1)
    #expect(controller.snapshots.first?.level == 0.2 && controller.notice == .lookupStalled)
    await controller.statusChanged(status(3, peak: 20, level: 0.3))
    #expect(saves.value == 2 && controller.notice == nil)
    #expect(try await store.load(id).header.sources.first?.peakPermille == 20)
    controller.stop(); try await waitFor { controller.state == .idle }
}

private final class ControllerCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() -> Int { lock.withLock { count += 1; return count } }
}

struct ProbeBreak: Sendable {
    enum Moment: CaseIterable { case beforeConversion, afterSamples, duringCleanup }
    let moment: Moment
    let changed: Bool
    static let cases = Moment.allCases.flatMap { moment in [false, true].map { ProbeBreak(moment: moment, changed: $0) } }
    func inject(_ ring: PacketRing) {
        var address = AudioObjectPropertyAddress()
        let context = UnsafeMutableRawPointer(DeliaRTRingFlags(ring.raw))
        if changed { _ = DeliaAudioRTChanged(0, 1, &address, context) }
        else { _ = DeliaAudioRTAbnormal(0, 1, &address, context) }
    }
}

// spec: setup R16 recording R16
@MainActor @Test(arguments: CaptureSource.allCases, ProbeBreak.cases)
func brokenProbeDiscardsEarlierSamplesAndReturnsSetupToWaiting(source: CaptureSource, failure: ProbeBreak) async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    // The sampling window must outlast a loaded main actor's poll, which injects the afterSamples break inside it: the
    // host runs window tests on the main actor beside this one. The break ends that probe at once, so a long window
    // costs nothing; the other moments do not depend on the poll and keep a short one.
    let probeSeconds: Double = failure.moment == .afterSamples ? 30 : 1
    let config = try controllerConfig(probeSeconds: probeSeconds), probes = PermissionProbes(), gate = SourceOpenGate()
    let setup = try SetupController(dir: dir, config: SetupConfig(maxParallel: 2, minFreeDiskBytes: 0,
        minVersions: .init(macos: "26.0.0")))
    setup.start()
    let permissions = PermissionController(config: config, name: "test")
    permissions.authorizationStatus = { .authorized }
    permissions.update = { source, state in setup.permissionChanged(source, state: state) }
    permissions.probe = { _, _, _ in PermissionProbeResult(state: .opened, received: true, peak: 0.5) }
    await permissions.firstLaunch()
    let step = source == .microphone ? "mic-test" : "system-audio-test"
    try #require(setup.states.first { $0.0 == step }?.1 == .done)

    let prototype = try controllerHandle(source), closed = ControllerCounter()
    let ring = prototype.ring
    let handle = HALDevice(testSource: source, format: prototype.format, ring: ring, closing: {
        _ = closed.increment()
        if failure.moment == .duringCleanup { failure.inject(ring) }
    })
    await probes.useOpening(gate: gate) { _, _, _, _ in handle }
    ring.enable(true)
    var samples = [Float](repeating: 0.5, count: 16), time = AudioTimeStamp()
    samples.withUnsafeMutableBytes { bytes in
        var list = AudioBufferList(mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
        ring.push(&list, &time)
    }
    if failure.moment == .beforeConversion { failure.inject(ring) }
    var observed: PermissionProbeResult?
    permissions.probe = { requested, config, name in
        guard requested == source else { return PermissionProbeResult(state: .opened, received: true, peak: 0.5) }
        let result = await probes.run(source, config: config, name: name)
        observed = result
        return result
    }
    let checking = Task { await permissions.becameActive() }
    if failure.moment == .afterSamples {
        // Peek without consuming: only the real probe can remove the seeded nonzero packet.
        try await waitFor {
            var stamp = DeliaRTStamp(), data: UnsafeRawPointer?, stride = 0
            return !DeliaRTPeek(ring.raw, &stamp, &data, &stride)
        }
        #expect(closed.value == 0, "inject the error during the probe interval")
        failure.inject(ring)
    }
    await checking.value
    let result = try #require(observed)
    #expect(result.state == .unavailable && !result.received && result.peak == 0)
    #expect(closed.value == 1 && result.cleanupFailures.isEmpty)
    #expect(gate.claim(source) != nil, "cleanup must finish before reporting unavailable")
    #expect((source == .microphone ? permissions.microphone : permissions.system) == .unavailable)
    #expect(setup.states.first { $0.0 == step }?.1 == .waitingForUser)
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
    calls.start = soundingStart(prototype.ring)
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

// spec: note R17 recording R22: a note whose failed Stop still holds its capture's files is not moved to the Trash until
// the next Record finishes that Stop
@MainActor @Test(.timeLimit(.minutes(1))) func aNoteIsNotTrashedWhileItsFailedCaptureStillHoldsItsFiles() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let bin = dir.root.appending(path: "bin", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let store = try NoteStore(dir: dir, headerLimit: 262144, trashItem: { url in
        let target = bin.appending(path: url.lastPathComponent); try FileManager.default.moveItem(at: url, to: target); return target
    })
    let config = try JSONDecoder().decode(CaptureConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/recording.json")))
    let controller = RecordingController(store: store, config: config, name: "test")
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    library.captureRetained = { controller.retainsCapture(of: $0) }
    let destroys = ControllerCounter(), opens = ControllerCounter()
    let prototype = try controllerHandle(.system)
    var calls = HALCalls()
    calls.start = soundingStart(prototype.ring)
    calls.destroyTap = { _ in destroys.increment() <= 1 ? kAudioHardwareUnspecifiedError : noErr } // the first Stop fails to close
    let handle = HALDevice(testSource: .system, format: prototype.format, ring: prototype.ring, calls: calls, tap: 7)
    defer { _ = handle.close() }
    controller.allowed = { [.system] }
    controller.configure = { session in
        await session.useOpening { source, _, _, _ in opens.increment() == 1 ? handle : try controllerHandle(source) }
    }
    controller.record(); try await waitFor { controller.state == .recording }
    let id = try #require(controller.lastID)
    controller.stop(); try await waitFor { controller.state == .idle }
    let failed = try await store.load(id)
    #expect(failed.header.status == .failed && controller.retainsCapture(of: id))
    await library.reload()
    #expect(library.trashRefusal(failed.header) == S.noteTrashSaving())
    library.trash([id])
    let kept = try store.folder(id).appending(path: "note.json")
    #expect(library.trashProblem == S.noteTrashFailed() && library.pending.notes.isEmpty && FileManager.default.fileExists(atPath: kept.path))
    // The next Record finishes the earlier Stop first; then the note may go.
    controller.record(); try await waitFor { controller.state == .recording }
    #expect(!controller.retainsCapture(of: id) && library.trashRefusal(failed.header) == nil)
    library.trash([id]); await library.endNotice()
    #expect(FileManager.default.fileExists(atPath: bin.appending(path: "\(id)/note.json").path))
    controller.stop(); try await waitFor { controller.state == .idle }
}

// spec: setup R16 recording R16 R17 R25
@MainActor @Test(arguments: [true, false])
func cleanupRetryLetsRecordClaimItsSourceBeforePermissionRechecks(openSucceeds: Bool) async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    // Both Records need their synthetic system open to answer within this deadline on a loaded machine.
    let config = try controllerConfig(deviceAnswerMs: 1000), gate = SourceOpenGate(), probes = PermissionProbes()
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    let permissions = PermissionController(config: config, name: "test")
    permissions.authorizationStatus = { .denied }
    permissions.onSourceRelease = gate.whenReleased
    permissions.probe = { _, _, _ in PermissionProbeResult(state: .opened, received: true, peak: 1) }
    await permissions.firstLaunch()
    try #require(permissions.allowed == [.system], "only system audio is authorized")

    let controller = RecordingController(store: store, config: config, name: "test")
    controller.allowed = { permissions.allowed }
    controller.willStart = { permissions.recordingWillStart() }
    controller.didFinishStarting = { permissions.recordingStartFinished() }
    controller.didBecomeIdle = { Task { await permissions.recordingEnded() } }
    let destroys = ControllerCounter(), opens = ControllerCounter(), probeOpens = ControllerCounter()
    let probeOpening = ControllerOpenBarrier()
    defer { probeOpening.release() }
    let prototype = try controllerHandle(.system)
    var calls = HALCalls()
    calls.start = soundingStart(prototype.ring)
    calls.destroyTap = { _ in destroys.increment() == 1 ? kAudioHardwareUnspecifiedError : noErr }
    let handle = HALDevice(testSource: .system, format: prototype.format, ring: prototype.ring, calls: calls, tap: 7)
    defer { _ = handle.close() }
    controller.configure = { session in
        await session.useOpening(gate: gate) { source, _, _, _ in
            if opens.increment() == 1 { return handle }
            guard openSucceeds else { throw CaptureRuleError.invalid }
            return try controllerHandle(source)
        }
    }
    await probes.useOpening(gate: gate) { source, _, _, _ in
        _ = probeOpens.increment()
        if opens.value < 2 { probeOpening.hold() }
        return try controllerHandle(source)
    }
    var checks: [(RecordingController.State, PermissionProbeResult.State)] = []
    permissions.probe = { source, config, name in
        let state = controller.state
        let result = await probes.run(source, config: config, name: name)
        checks.append((state, result.state))
        return result
    }
    controller.record(); try await waitFor { controller.state == .recording }
    await permissions.becameActive()
    try #require(checks.count == 1 && checks[0].1 == .occupied)
    controller.stop(); try await waitFor { controller.state == .idle && checks.count == 2 }
    try #require(checks[1].1 == .occupied && destroys.value == 1)
    try #require(try await store.load(#require(controller.lastID)).header.status == .failed)

    controller.record(); try await waitFor { controller.state != .starting }
    try await waitFor { checks.count >= 3 }
    #expect(destroys.value == 2, "the cleanup retry succeeds")
    #expect(opens.value == 2, "Record must attempt to open the only authorized source")
    if openSucceeds {
        #expect(controller.state == .recording, "Record must open the only authorized source")
        #expect(checks[2].0 == .recording && checks[2].1 == .occupied, "the release recheck runs after Record claims its source")
        #expect(probeOpens.value == 0, "a deferred permission recheck must not take Record's source")
    } else {
        #expect(controller.state == .idle)
        #expect(checks[2].0 == .idle && checks[2].1 == .opened, "the deferred recheck must also run after Record fails")
        #expect(probeOpens.value == 1)
    }

    probeOpening.release()
    controller.stop(); try await waitFor { controller.state == .idle }
    try await waitFor { !gate.isProbing(.system) }
}

// spec: setup R16 recording R25
@MainActor @Test func aProbeFinishingBeforeTheSessionIsInstalledStillAdmitsItsSource() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(), probing = ReplyGate(), installing = ReplyGate(), systemOpens = ControllerCounter()
    let permissions = PermissionController(config: config, name: "test")
    permissions.authorizationStatus = { .authorized }
    permissions.probe = { source, _, _ in
        if source == .system { await probing.hold() }
        return PermissionProbeResult(state: .opened, received: true, peak: 1)
    }
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    controller.allowed = { permissions.allowed }
    controller.willStart = { permissions.recordingWillStart() }
    controller.didFinishStarting = { permissions.recordingStartFinished() }
    controller.didBecomeIdle = { Task { await permissions.recordingEnded() } }
    permissions.update = { _, _ in controller.permissionsChanged(permissions.allowed) }
    controller.configure = { session in
        await session.useOpening { source, _, _, _ in
            if source == .system { _ = systemOpens.increment() }
            return try controllerHandle(source)
        }
        await installing.hold() // Record has read allowed() and not yet installed the session.
    }
    let launching = Task { await permissions.firstLaunch() }
    try await waitFor { await probing.entered }
    try #require(permissions.allowed == [.microphone], "the system probe is outstanding")
    controller.record(); try await waitFor { await installing.entered }
    await probing.release(); await launching.value
    try #require(permissions.system == .available && permissions.allowed == Set(CaptureSource.allCases))
    await installing.release(); try await waitFor { controller.state == .recording }
    #expect(systemOpens.value == 1, "the session must open a source whose probe finished before it was installed")
    controller.stop(); try await waitFor { controller.state == .idle }
}

// spec: note R16 recording R25 R36
@MainActor @Test(.timeLimit(.minutes(1))) func recordAttachesToTheOpenDraftRevertsItAndPauseWinsOverResume() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(), gate = SourceOpenGate()
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    let draft = try await store.create(startMs: 1, title: S.noteNew(), startLocal: "2026-11-06 09:00", status: .ready)
    _ = try await store.update(draft.header.id) { $0.body.myNotes = "typed before Record" }
    let controller = RecordingController(store: store, config: config, name: "test")
    var published: [NoteStatus] = [], boundaries = 0
    controller.noteChanged = { published.append($0.header.status); if $0.header.status == .recording && $0.header.endMs != nil { boundaries += 1 } }
    controller.allowed = { [] }
    controller.record(into: draft.header.id)
    try await waitFor { controller.state == .idle }
    // No source opened: the draft is a draft again, as it was, with My notes; nothing is removed.
    let reverted = try await store.load(draft.header.id)
    #expect(reverted.header.status == .ready && reverted.header.recorded.isEmpty && reverted.body.myNotes == "typed before Record")
    #expect(reverted.header.title == S.noteNew() && reverted.header.startMs == 1 && reverted.header.startLocal == "2026-11-06 09:00")
    #expect(published == [.recording, .ready] && controller.lastID == nil)
    // Record with no open note makes a new one, which becomes a draft, never removed, when no source opens.
    controller.record(); try await waitFor { controller.state == .idle }
    #expect(published == [.recording, .ready, .recording, .ready])
    let notes = try await store.list().notes
    #expect(notes.count == 2 && notes.allSatisfy { $0.header.isDraft } && notes.contains { $0.id == draft.header.id })
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source, sounding: true) } }
    // The retry goes into the same draft: the failed start left none of its WAVs behind.
    let second = try await store.update(draft.header.id) { $0.header.title = "private-title" }
    published = []
    controller.record(into: second.header.id)
    try await waitFor { controller.state == .recording }
    let recording = try await store.load(second.header.id)
    #expect(recording.header.status == .recording && recording.header.title == "private-title" && recording.header.startMs > 1)
    #expect(recording.body.myNotes == "typed before Record")
    #expect(published.first == .recording && controller.lastID == second.header.id)
    #expect(try await !controller.readLevels().isEmpty)
    controller.pause(); #expect(controller.pauseState == .paused && controller.paused)
    controller.resume(); #expect(controller.pauseState == .resuming && controller.paused)
    controller.pause(); #expect(controller.pauseState == .paused) // Pause wins over the Resume in progress
    await controller.pauseForCheck() // already paused, so it only waits for the queued close: no fixed sleep under load
    #expect(controller.pauseState == .paused && controller.state == .recording)
    #expect(gate.claim(.microphone) != nil, "Pause closed the microphone and the overtaken Resume did not reopen it")
    controller.resume(); try await waitFor { controller.pauseState == .running }
    #expect(gate.claim(.microphone) == nil, "Resume reopened the microphone")
    controller.stop(); try await waitFor { controller.state == .idle }
    let saved = try await store.load(second.header.id)
    #expect(saved.header.status == .processing && saved.header.recorded == [.microphone])
    #expect(published.last == .processing && boundaries == 1 && controller.pauseState == .running)
    #expect(try await controller.readLevels().isEmpty)
}

// spec: recording R36
@MainActor @Test(.timeLimit(.minutes(1))) func aResumeThatReopensNoSourceStaysPausedAndSaysSo() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(), opens = ControllerCounter()
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in
        await session.useOpening { source, _, _, _ in
            guard opens.increment() == 1 else { throw CaptureRuleError.invalid }
            return try controllerHandle(source)
        }
    }
    controller.record(); try await waitFor { controller.state == .recording }
    await controller.pauseForCheck()
    #expect(controller.pauseState == .paused && controller.message.isEmpty)
    try await controller.resumeForCheck()
    #expect(controller.pauseState == .paused && controller.notice == .noSourceAtResume && opens.value == 2)
    controller.stop(); try await waitFor { controller.state == .idle }
    #expect(controller.pauseState == .running)
}

// spec: note R16 recording R25
@MainActor @Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aSessionThatCannotBeMadeLeavesTheDraftADraftOrSaysTheRollbackFailed(rollbackFails: Bool) async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig()
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes, removeRetainedFile: { url in
        if rollbackFails { throw POSIXError(.EPERM) }
        try FileManager.default.removeItem(at: url)
    })
    let draft = try await store.create(startMs: 1, title: S.noteNew(), startLocal: "2026-11-06 09:00", status: .ready)
    // A file where the session creates its system WAV makes the session fail after the attach, before any source enrolls.
    let stale = try store.folder(draft.header.id).appending(path: CaptureSource.system.file)
    try Data().write(to: stale)
    let controller = RecordingController(store: store, config: config, name: "test")
    var published: [NoteStatus] = []
    controller.noteChanged = { published.append($0.header.status) }
    controller.allowed = { [.microphone] }
    controller.record(into: draft.header.id)
    try await waitFor { controller.state == .idle }
    let note = try await store.load(draft.header.id)
    if rollbackFails {
        #expect(note.header.status == .recording && published == [.recording])
        #expect(controller.notice == .rollbackFailed)
    } else {
        #expect(note.header.status == .ready && note.header.title == S.noteNew() && note.header.startMs == 1)
        #expect(published == [.recording, .ready] && controller.lastID == nil && controller.message == S.captureSaveFailed())
        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }
}

/// Holds whoever reaches it until it opens; once open, it stays open.
private actor CommandGate {
    private(set) var entered = false
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func hold() async { entered = true; if !open { await withCheckedContinuation { waiting.append($0) } } }
    func release() { open = true; waiting.forEach { $0.resume() }; waiting = [] }
}

// spec: recording R36
@MainActor @Test(.timeLimit(.minutes(1))) func pauseThenResumeAskedBackToBackEndRunningWhateverReachesTheSessionFirst() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(), gate = SourceOpenGate(), held = CommandGate()
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source) } }
    // The Pause's device operation is held before it reaches the session, as a scheduler may hold it.
    controller.pauseSession = { capture, tick in await held.hold(); try await capture.pause(at: tick) }
    controller.record(); try await waitFor { controller.state == .recording }
    controller.pause(); controller.resume()
    try await waitFor { await held.entered }
    await held.release()
    try await waitFor { controller.pauseState != .resuming }
    // The last command was Resume: the recording runs and holds its microphone.
    #expect(controller.pauseState == .running && controller.message.isEmpty)
    #expect(gate.claim(.microphone) == nil)
    controller.stop(); try await waitFor { controller.state == .idle }
}

// spec: recording R36
@MainActor @Test(.timeLimit(.minutes(1))) func resumeThenPauseAskedBackToBackEndPausedWhateverReachesTheSessionFirst() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(), gate = SourceOpenGate(), held = CommandGate()
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source) } }
    controller.record(); try await waitFor { controller.state == .recording }
    await controller.pauseForCheck()
    try #require(controller.pauseState == .paused && gate.claim(.microphone) != nil)
    // The Resume's device operation is held before it reaches the session, so the Pause asked after it could pass it.
    controller.resumeSession = { capture in await held.hold(); return try await capture.resume() }
    controller.resume(); controller.pause()
    await held.release()
    await controller.pauseForCheck()
    try await Task.sleep(for: .milliseconds(100)) // time for a Resume that passed the Pause to reopen
    // The last command was Pause: the recording stays paused and its microphone closed.
    #expect(controller.pauseState == .paused)
    #expect(gate.claim(.microphone) != nil)
    controller.stop(); try await waitFor { controller.state == .idle }
}

// spec: recording R36
@MainActor @Test(.timeLimit(.minutes(1))) func aResumeWithEveryPermissionRevokedStaysPaused() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(), gate = SourceOpenGate()
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source) } }
    controller.record(); try await waitFor { controller.state == .recording }
    await controller.pauseForCheck()
    controller.permissionsChanged([])
    try await Task.sleep(for: .milliseconds(50)) // the session takes the revocation on its own task
    try await controller.resumeForCheck()
    #expect(controller.pauseState == .paused && controller.notice == .noSourceAtResume)
    #expect(gate.claim(.microphone) != nil)
    controller.stop(); try await waitFor { controller.state == .idle }
}

// spec: recording R36
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedLevelReadIsAnErrorNotAnEmptySourceList() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig()
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening { source, _, _, _ in try controllerHandle(source) } }
    controller.record(); try await waitFor { controller.state == .recording }
    #expect(try await controller.readLevels().count == CaptureSource.allCases.count)
    controller.snapshotSession = { _ in throw CaptureRuleError.invalid }
    await #expect(throws: CaptureRuleError.self) { try await controller.readLevels() }
    controller.stop(); try await waitFor { controller.state == .idle }
    #expect(try await controller.readLevels().isEmpty, "with no recording there is no source to read")
}

/// What a test keeps of the session and of the microphone it last opened, to read their audio.
private final class CaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: CaptureSession?
    private var microphone: HALDevice?
    var session: CaptureSession? { lock.withLock { kept } }
    var handle: HALDevice? { lock.withLock { microphone } }
    func keep(_ session: CaptureSession) { lock.withLock { kept = session } }
    func keep(_ handle: HALDevice) { lock.withLock { microphone = handle } }
}
private func pushSamples(_ handle: HALDevice, _ value: Float) { push(handle.ring, value) }
private func push(_ ring: PacketRing, _ value: Float) {
    var samples = [Float](repeating: value, count: 16), time = AudioTimeStamp()
    samples.withUnsafeMutableBytes { bytes in
        var list = AudioBufferList(mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
        ring.push(&list, &time)
    }
}

/// A recording paused once and resumed: the microphone has reopened, and the computer's sound open is held at the
/// barrier, so the Resume, and every command asked for after it, waits.
@MainActor private struct StalledResume {
    let controller: RecordingController, store: NoteStore, box: CaptureBox, stalled: ControllerOpenBarrier, id: String
    init(_ dir: DataDir) async throws {
        let config = try controllerConfig(), gate = SourceOpenGate(), stalled = ControllerOpenBarrier()
        let systemOpens = ControllerCounter(), box = CaptureBox()
        store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
        let controller = RecordingController(store: store, config: config, name: "test")
        controller.allowed = { Set(CaptureSource.allCases) }
        controller.configure = { session in
            box.keep(session)
            await session.useOpening(gate: gate) { source, _, _, _ in
                let handle = try controllerHandle(source)
                if source == .microphone { box.keep(handle) } else if systemOpens.increment() == 2 { stalled.hold() }
                return handle
            }
        }
        controller.record(); try await waitFor { controller.state == .recording }
        id = try #require(controller.lastID)
        await controller.pauseForCheck()
        controller.resume() // the microphone reopens; the computer's sound stalls, holding the Resume
        self.controller = controller; self.box = box; self.stalled = stalled
        try await waitFor { stalled.entered }
        try await waitFor { try await controller.readLevels().first { $0.info.kind == .microphone }?.connected == true }
    }
    /// Feeds 16 samples of `value` to the reopened microphone and waits until the writer has taken them.
    func feed(_ value: Float) async throws {
        let before = try await packets()
        pushSamples(try #require(box.handle), value)
        try await waitFor { try await packets() > before }
    }
    func packets() async throws -> Int { try await controller.readLevels().first { $0.info.kind == .microphone }?.packets ?? 0 }
    func wav() throws -> [Float] { try readWav(store.folder(id).appending(path: CaptureSource.microphone.file)) }
    func live() async throws -> [Float] { try await #require(box.session).live(.microphone).samples }
}

// spec: recording R13 R34 R36
@MainActor @Test(.timeLimit(.minutes(1)), arguments: [false, true])
func audioAfterThePauseClickNeverReachesTheWavOrTheLiveTail(stopFirst: Bool) async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let run = try await StalledResume(dir)
    defer { run.stalled.release() }
    try await run.feed(0.5) // heard while recording
    // Longer than alignToleranceMs, so the next packet is placed by its own time, after the click, not joined to this one.
    try await Task.sleep(for: .milliseconds(50))
    run.controller.pause() // the click; its device side waits behind the stalled Resume
    try await run.feed(0.25) // heard after the click, while the window says Paused
    if stopFirst {
        run.controller.stop() // Stop overtakes the queued Pause
        run.stalled.release()
        try await waitFor { run.controller.state == .idle }
    } else {
        run.stalled.release()
        await run.controller.pauseForCheck() // the queued Pause runs once the Resume has ended
        try #require(run.controller.pauseState == .paused)
    }
    let wav = try run.wav(), live = try await run.live()
    #expect(wav.filter { $0 != 0 }.count == 16 && !wav.contains(0.25), "only the audio before the click is in the WAV")
    #expect(live.filter { $0 != 0 }.count == 16 && !live.contains(0.25), "and in the live tail")
    if !stopFirst { run.controller.stop(); try await waitFor { run.controller.state == .idle } }
}

// spec: recording R13 R36
@MainActor @Test(.timeLimit(.minutes(1))) func stopOvertakingSeveralPausesEndsTheAudioAtTheEarliest() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let run = try await StalledResume(dir)
    defer { run.stalled.release() }
    try await run.feed(0.5)
    try await Task.sleep(for: .milliseconds(50)) // longer than alignToleranceMs
    run.controller.pause() // Pause A, queued behind the stalled Resume
    try await run.feed(0.25) // after A
    run.controller.resume(); run.controller.pause() // Resume B and Pause B, queued too
    run.controller.stop() // Stop overtakes all three
    run.stalled.release()
    try await waitFor { run.controller.state == .idle }
    let wav = try run.wav(), live = try await run.live()
    #expect(wav.filter { $0 != 0 }.count == 16 && !wav.contains(0.25), "nothing after Pause A is kept")
    #expect(live.filter { $0 != 0 }.count == 16 && !live.contains(0.25))
}

// spec: recording R25 R36
@MainActor @Test(.timeLimit(.minutes(1))) func stopAfterAnAppliedPauseKeepsWhatAReopenedSourceRecorded() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let run = try await StalledResume(dir) // its first Pause has run; the Resume has reopened the microphone alone so far
    defer { run.stalled.release() }
    try await run.feed(0.5) // recorded by the reopened microphone, before any further Pause
    run.controller.stop()
    run.stalled.release()
    try await waitFor { run.controller.state == .idle }
    let wav = try run.wav(), live = try await run.live()
    #expect(wav.filter { $0 == 0.5 }.count == 16, "the Pause that already ran does not bind Stop")
    #expect(live.filter { $0 == 0.5 }.count == 16)
}

// Every message the controls can show about recording is one plain sentence from the catalog, never a code; the codes
// go only to the log (the launch test above shows `.recoveryFailed` for two codes).
// spec: recording R25 R36
@Test func everyRecordingMessageIsAPlainSentenceWithoutACode() {
    for notice in RecordingController.Notice.allCases {
        let text = notice.text
        #expect(!text.isEmpty && !text.contains("{") && text.range(of: #"[a-z0-9]+-[a-z0-9]+"#, options: .regularExpression) == nil, "\(notice)")
    }
}

// A slow change of microphone never brings back the call's sound turned off meanwhile: each change of what the recording
// may open is numbered, and the session drops one older than what it already applied.
// spec: recording R41
@MainActor @Test(.timeLimit(.minutes(1))) func aSlowMicrophoneChangeNeverBringsBackTheCallSoundTurnedOffMeanwhile() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(reopenAfterMs: 10), slow = ControllerOpenBarrier(), systemOpens = ControllerCounter()
    defer { slow.release() }
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    var microphone: String?, callSound = true
    controller.allowed = { [.microphone, .system] }
    controller.preferredMicrophone = { microphone }
    controller.recordsCallSound = { callSound }
    controller.configure = { session in
        await session.useMicrophoneOpening(present: { _ in true }) { source, _, _, _, preferred in
            if source == .system { _ = systemOpens.increment() }
            if preferred == "usb" { slow.hold() } // the switch to the new microphone is slow
            return try controllerHandle(source, binding: preferred == nil ? .followsDefault : .preferred)
        }
    }
    func connected(_ source: CaptureSource) async throws -> Bool {
        try await controller.readLevels().first { $0.info.kind == source }?.connected == true
    }
    controller.record(); try await waitFor { controller.state == .recording }
    try await waitFor { let mic = try await connected(.microphone); let system = try await connected(.system); return mic && system }
    microphone = "usb"; controller.choicesChanged()
    try await waitFor { slow.entered }
    callSound = false; controller.choicesChanged()
    try await waitFor { try await !connected(.system) }
    slow.release()
    try await waitFor { try await connected(.microphone) }
    try await Task.sleep(for: .milliseconds(200)) // well past the reopen delay a stale change would schedule
    let system = try await connected(.system)
    #expect(!system && systemOpens.value == 1)
    controller.stop(); try await waitFor { controller.state == .idle }
}

// A chosen microphone whose return Delia cannot watch for still switches, and the controls say so in one plain sentence.
// spec: recording R41
@MainActor @Test(.timeLimit(.minutes(1))) func aChosenMicrophoneThatCannotBeWatchedForSaysSo() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(), opened = ControllerCounter()
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    var microphone: String?
    controller.allowed = { [.microphone] }
    controller.preferredMicrophone = { microphone }
    var calls = HALCalls()
    calls.addListener = { _, address, _, _ in address.pointee.mSelector == kAudioHardwarePropertyDevices ? -778 : noErr }
    calls.removeListener = { _, _, _, _ in noErr }
    let failing = calls
    controller.configure = { session in
        await session.useMicrophoneOpening(present: { _ in true }) { source, _, _, _, preferred in
            if preferred == "usb" { _ = opened.increment() }
            return try controllerHandle(source, binding: preferred == nil ? .followsDefault : .preferred)
        }
        await session.useDefaultListeners(failing)
    }
    controller.record(); try await waitFor { controller.state == .recording }
    microphone = "usb"; controller.choicesChanged()
    try await waitFor { controller.notice == .microphoneWatchFailed }
    #expect(opened.value == 1)
    controller.stop(); try await waitFor { controller.state == .idle }
}

private final class ControllerFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}
@MainActor private func watchingController(_ dir: DataDir, failing: ControllerFlag, present: ControllerFlag, slow: ControllerOpenBarrier? = nil,
                                bound: ControllerCounter) throws -> (RecordingController, (String?) -> Void) {
    let config = try controllerConfig(reopenAfterMs: 10)
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    var microphone: String?
    controller.allowed = { [.microphone] }
    controller.preferredMicrophone = { microphone }
    var calls = HALCalls()
    calls.addListener = { _, address, _, _ in address.pointee.mSelector == kAudioHardwarePropertyDevices && failing.value ? -778 : noErr }
    calls.removeListener = { _, _, _, _ in noErr }
    let listeners = calls
    controller.configure = { session in
        await session.useMicrophoneOpening(present: { _ in present.value }) { source, _, _, _, preferred in
            if preferred != nil { slow?.hold() }
            let binding: MicrophoneBinding = preferred == nil ? .followsDefault : present.value ? .preferred : .fallback
            if binding == .preferred { _ = bound.increment() }
            return try controllerHandle(source, binding: binding)
        }
        await session.useDefaultListeners(listeners)
    }
    return (controller, { microphone = $0 })
}

// A chosen microphone whose return cannot be watched for says so with one Retry, which installs the watching again
// and looks for the microphone at once, though the choice is unchanged; a success clears the notice.
// spec: recording R41
@MainActor @Test(.timeLimit(.minutes(1))) func retryWatchesTheChosenMicrophoneAgainAndClearsTheNotice() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let failing = ControllerFlag(true), present = ControllerFlag(false), bound = ControllerCounter()
    let (controller, choose) = try watchingController(dir, failing: failing, present: present, bound: bound)
    controller.record(); try await waitFor { controller.state == .recording }
    choose("usb"); controller.choicesChanged()
    try await waitFor { controller.notice == .microphoneWatchFailed }
    failing.value = false; present.value = true
    controller.retryMicrophoneWatch()
    try await waitFor { controller.notice == nil && bound.value == 1 }
    controller.stop(); try await waitFor { controller.state == .idle }
}

// Only the newest change's answer sets or clears the watching notice: an older failure arriving late changes nothing.
// spec: recording R41
@MainActor @Test(.timeLimit(.minutes(1))) func anOlderWatchFailureArrivingLateLeavesNoNotice() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let failing = ControllerFlag(true), present = ControllerFlag(true), bound = ControllerCounter(), slow = ControllerOpenBarrier()
    defer { slow.release() }
    let (controller, choose) = try watchingController(dir, failing: failing, present: present, slow: slow, bound: bound)
    controller.record(); try await waitFor { controller.state == .recording }
    choose("usb"); controller.choicesChanged() // its watching fails, and its open is slow
    try await waitFor { slow.entered }
    failing.value = false; controller.choicesChanged() // the same choice, now watched
    try await Task.sleep(for: .milliseconds(50))
    slow.release()
    try await waitFor { bound.value == 1 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(controller.notice == nil)
    controller.stop(); try await waitFor { controller.state == .idle }
}

// A lookup of the chosen microphone that hangs past its watchdog says "Delia can't check your microphone right now."
// with one Retry, whose fresh lookup hands over to the reconnected microphone and clears the notice.
// spec: recording R41
@MainActor @Test(.timeLimit(.minutes(1))) func aHangingLookupSaysSoAndRetryRecovers() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(reopenAfterMs: 10, lookupWatchdogMs: 30, monitorIntervalMs: 10)
    let stall = ControllerOpenBarrier(), lookups = ControllerCounter(), bound = ControllerCounter(), present = ControllerFlag(false)
    defer { stall.release() }
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    var microphone: String?
    controller.allowed = { [.microphone] }
    controller.preferredMicrophone = { microphone }
    controller.configure = { session in
        await session.useMicrophoneOpening(present: { _ in if lookups.increment() == 1 { stall.hold() }; return present.value }) { source, _, _, _, preferred in
            let binding: MicrophoneBinding = preferred == nil ? .followsDefault : present.value ? .preferred : .fallback
            if binding == .preferred { _ = bound.increment() }
            return try controllerHandle(source, binding: binding)
        }
    }
    controller.record(); try await waitFor { controller.state == .recording }
    microphone = "usb"; controller.choicesChanged()
    try await waitFor { controller.notice == .lookupStalled }
    #expect(RecordingController.Notice.lookupStalled.text == S.captureLookupStalled())
    present.value = true
    controller.retryMicrophoneWatch()
    try await waitFor { bound.value == 1 && controller.notice == nil }
    controller.stop(); try await waitFor { controller.state == .idle }
}

// spec: note R16 recording R25: a new note whose start fails keeps the My notes typed while its sources opened, saved
// or still pending, as a draft; a note with no My notes becomes a draft too, never removed
@MainActor @Test(.timeLimit(.minutes(1)), arguments: [true, false])
func aFailedStartKeepsTheMyNotesTypedMeanwhileAsADraft(autosaved: Bool) async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), controller = runtime.recording, barrier = ControllerOpenBarrier()
    controller.allowed = { [.microphone, .system] }
    // Both sources' opening is held, then fails.
    controller.configure = { session in await session.useOpening { _, _, _, _ in barrier.hold(); throw CaptureRuleError.invalid } }
    controller.record()
    try await waitFor { barrier.entered }
    let id = try #require(controller.lastID)
    runtime.saver.typed(id: id, text: "Agenda")
    if autosaved {
        await runtime.saver.flush() // the autosave lands while the sources open
        #expect(try await runtime.recording.store.load(id).body.myNotes == "Agenda" && !runtime.saver.hasPending)
    } else {
        #expect(runtime.saver.hasPending) // still being typed when the start fails
    }
    barrier.release()
    try await waitFor { controller.state == .idle }
    let kept = try await runtime.recording.store.load(id)
    #expect(kept.header.isDraft && kept.header.title == S.noteNew() && controller.message == S.captureNoSource())
    #expect(runtime.library.rows.first { $0.id == id }.map { $0.header.isDraft } == true)
    await runtime.saver.flush() // a pending text is kept and saves into the draft
    #expect(try await runtime.recording.store.load(id).body.myNotes == "Agenda" && !runtime.saver.hasPending)
    // A new note with no My notes becomes a draft as well.
    controller.configure = { session in await session.useOpening { _, _, _, _ in throw CaptureRuleError.invalid } }
    controller.record(); try await waitFor { controller.state == .idle }
    let left = try await runtime.recording.store.list().notes
    #expect(left.count == 2 && left.allSatisfy { $0.header.isDraft } && left.contains { $0.id == id })
}

// spec: note R16 recording R25: a new note whose start fails always becomes a draft, also when the user types while the
// store is undoing the start, so what is typed then saves into it
@MainActor @Test(.timeLimit(.minutes(1))) func typingWhileAFailedStartIsUndoneSavesIntoTheDraft() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let barrier = ControllerOpenBarrier()
    // The store's removal of the unstarted capture's audio is held, so the undo of the start is in flight on the store.
    let runtime = try AppRuntime(dir: dir, removeRetainedFile: { url in barrier.hold(); try FileManager.default.removeItem(at: url) })
    let controller = runtime.recording
    controller.allowed = { [.microphone, .system] }
    controller.configure = { session in await session.useOpening { _, _, _, _ in throw CaptureRuleError.invalid } }
    var made: String?
    let publish = controller.noteChanged
    controller.noteChanged = { made = made ?? $0.header.id; publish($0) }
    controller.record()
    try await waitFor { barrier.entered || controller.state == .idle }
    let id = try #require(made)
    runtime.saver.typed(id: id, text: "Typed meanwhile") // after every check the controller made, before the store is done
    barrier.release()
    try await waitFor { controller.state == .idle }
    await runtime.saver.flush()
    let kept = try await runtime.recording.store.load(id)
    #expect(kept.header.isDraft && kept.header.title == S.noteNew() && kept.body.myNotes == "Typed meanwhile")
    #expect(!runtime.saver.hasPending && runtime.saver.failed.isEmpty && runtime.library.rows.contains { $0.id == id && $0.header.isDraft })
}

// spec: recording R30: "the transcript comes next" is about the note just recorded, and goes once that note is ready or
// failed; another note settling leaves it
@MainActor @Test(.timeLimit(.minutes(1))) func theTranscriptComesNextNoticeGoesWhenItsNoteSettles() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), controller = runtime.recording, gate = SourceOpenGate()
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source, sounding: true) } }
    controller.record(); try await waitFor { controller.state == .recording }
    controller.stop(); try await waitFor { controller.state == .idle }
    let id = try #require(controller.lastID)
    #expect(controller.notice == .pending)
    let other = try await controller.store.create(startMs: 1, title: "other", startLocal: "2026-11-08 09:00", status: .ready)
    runtime.transcription.noteSaved(other) // another note's publication, as composed
    #expect(controller.notice == .pending)
    var settled = try await controller.store.load(id)
    #expect(settled.header.status == .processing)
    settled.header.status = .ready
    runtime.transcription.noteSaved(settled) // its transcript arrived
    #expect(controller.notice == nil)
}

// A check launch (`-DeliaCheckData`, `-DeliaRunCheck`, `-DeliaUICheck`, `-DeliaTranscriptionCheck` and the like) opens no
// real audio device unless it opts in as the hardware tests do: the composition gives the permission check no probe, so
// it neither asks macOS nor opens a source, both sources are not checked, and none may record. With the opt-in, or in a
// launch with no check argument, the probe is the one the composition was given.
// docs/development/hardware-tests.md; spec: recording R25
@MainActor @Test func aCheckLaunchWithoutTheHardwareOptInNeverProbesARealSource() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig()
    for check in [["-DeliaCheckData", "/x"], ["-DeliaRunCheck", "/x"], ["-DeliaUICheck", "/x"], ["-DeliaTranscriptionCheck", "/x"],
                  ["-DeliaCaptureCheck", "/x"], ["-DeliaInstanceCheck", "YES"]] {
        let arguments = ["/Delia.app/Contents/MacOS/Delia"] + check
        #expect(!launchUsesRealAudio(arguments: arguments, environment: [:], hardware: false), "\(check)")
        #expect(launchUsesRealAudio(arguments: arguments, environment: ["DELIA_HW_TESTS": "1"], hardware: false), "\(check)")
        #expect(launchUsesRealAudio(arguments: arguments + ["-DeliaHardware", "YES"], environment: [:], hardware: true), "\(check)")
    }
    #expect(launchUsesRealAudio(arguments: ["/Delia.app/Contents/MacOS/Delia"], environment: [:], hardware: false))
    #expect(!launchUsesRealAudio(arguments: ["/Delia", "-DeliaCheckData", "/x"], environment: ["DELIA_HW_TESTS": "0"], hardware: false))
    for real in [false, true] {
        let permissions = PermissionController(config: config, name: "test"), asked = ControllerCounter(), probed = ControllerCounter()
        permissions.authorizationStatus = { _ = asked.increment(); return .authorized }
        let recording = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
        connectMicrophone(settings: AppSettings(dir: dir), recording: recording, permissions: permissions, realAudio: real,
                          probe: { _, _, _, _ in _ = probed.increment(); return PermissionProbeResult(state: .opened, received: true, peak: 1) })
        await permissions.firstLaunch()
        await permissions.becameActive()
        if real {
            #expect(probed.value == 4 && asked.value == 2 && permissions.allowed == Set(CaptureSource.allCases))
        } else {
            #expect(probed.value == 0 && asked.value == 0, "a check launch asked macOS or opened a source")
            #expect(permissions.microphone == .notChecked && permissions.system == .notChecked && permissions.allowed.isEmpty)
        }
    }
}

// Each source's lines stay with that source: the permission check's microphone line is among the microphone's lines,
// never under the computer's sound row, and a warning the recording already shows is not said twice.
// spec: recording R25
@Test func aSourcesWarningsStayWithThatSource() {
    let microphone = warningText(.unavailable, source: .microphone)
    #expect(sourceWarnings(.system, snapshot: SourceSnapshot(info: SourceInfo(.system), connected: false, level: 0), checkFailed: false).isEmpty)
    #expect(sourceWarnings(.microphone, snapshot: nil, checkFailed: true) == [microphone])
    var failed = SourceSnapshot(info: SourceInfo(.microphone), connected: false, level: 0)
    failed.info.warn(.unavailable, limit: 4); failed.info.warn(.interrupted, limit: 4)
    #expect(sourceWarnings(.microphone, snapshot: failed, checkFailed: true) == [microphone, warningText(.interrupted, source: .microphone)])
    #expect(sourceWarnings(.system, snapshot: nil, checkFailed: true) == [warningText(.unavailable, source: .system)])
}

/// A source that opens and enrolls; the sound system answers its start with `start`.
private func soundSystemHandle(_ source: CaptureSource, start: OSStatus) throws -> HALDevice {
    try controllerHandle(source, calls: HALCalls(start: { _, _ in start }))
}

// spec: recording R25 note R16: a Record whose sources both enrolled and then never started, refused by the sound system,
// failed: the new note becomes a draft, and the controls say why in one plain sentence, the sound system's own when it
// answered 'stop' (kAudioHardwareNotRunningError), never that the recording could not be saved completely
@MainActor @Test(.timeLimit(.minutes(1)), arguments: [kAudioHardwareNotRunningError, kAudioHardwareUnspecifiedError])
func aRecordWhoseSourcesNeverStartLeavesADraftAndSaysWhy(status: OSStatus) async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(reopenAfterMs: 60_000), gate = SourceOpenGate()
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    let controller = RecordingController(store: store, config: config, name: "test")
    var made: String?
    controller.noteChanged = { made = made ?? $0.header.id }
    controller.allowed = { Set(CaptureSource.allCases) }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try soundSystemHandle(source, start: status) } }
    controller.record(); try await waitFor { controller.state == .idle }
    let note = try await store.load(try #require(made))
    #expect(note.header.isDraft && note.header.title == S.noteNew(), "\(note.header.status) \(note.header.recorded)")
    #expect(controller.notice == (status == kAudioHardwareNotRunningError ? .soundSystemStopped : .noSource))
    #expect(controller.message != S.captureSaveFailed())
}

// spec: recording R25 note R16: a recording whose sources attached but never delivered sound, stopped while the computer's
// sound cannot be closed, recorded nothing: the note becomes a draft and the controls say so in one plain sentence, never
// "could not be saved completely" with its audio "kept"
@MainActor @Test(.timeLimit(.minutes(1))) func aStopWithNoSoundFromEitherSourceLeavesADraftNotAFailedRecording() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try controllerConfig(reopenAfterMs: 60_000), gate = SourceOpenGate()
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    let controller = RecordingController(store: store, config: config, name: "test")
    // The computer's sound attaches and delivers nothing; closing its tap fails, so the Stop is incomplete.
    let prototype = try controllerHandle(.system)
    let handle = HALDevice(testSource: .system, format: prototype.format, ring: prototype.ring,
                           calls: HALCalls(destroyTap: { _ in kAudioHardwareNotRunningError }), tap: 7)
    defer { _ = handle.close() }
    controller.allowed = { [.system] }
    controller.configure = { session in await session.useOpening(gate: gate) { _, _, _, _ in handle } }
    controller.record(); try await waitFor { controller.state == .recording }
    let id = try #require(controller.lastID)
    controller.stop(); try await waitFor { controller.state == .idle }
    let note = try await store.load(id)
    #expect(note.header.isDraft, "\(note.header.status) \(note.header.recorded)")
    #expect(controller.notice == .noSource && controller.message == S.captureNoSource())
}

// spec: recording R25 setup R16: the Mac's sound system refusing to open a source ('stop', kAudioHardwareNotRunningError)
// is one plain sentence for both sources in place of a line for each; its code goes only to the log
@MainActor @Test(.timeLimit(.minutes(1))) func aPermissionCheckTheSoundSystemRefusesSaysSoOnce() async throws {
    let config = try controllerConfig(), probes = PermissionProbes()
    await probes.useOpening(gate: SourceOpenGate()) { _, _, _, _ in throw HALFailure(status: kAudioHardwareNotRunningError) }
    let permissions = PermissionController(config: config, name: "test")
    permissions.authorizationStatus = { .authorized }
    permissions.probe = { source, config, name in await probes.run(source, config: config, name: name) }
    await permissions.firstLaunch()
    #expect(permissions.soundSystemStopped && permissions.microphone == .unavailable && permissions.system == .unavailable)
    #expect(RecordingController.Notice.soundSystemStopped.text == S.captureSoundSystem())
}

/// The test runtime's recording opens the microphone of a stand-in device, which sounds as it starts.
@MainActor func soundingRecording(_ runtime: AppRuntime, sounding: Bool = true) {
    runtime.recording.allowed = { [.microphone] }
    runtime.recording.configure = { session in await session.useOpening { source, _, _, _ in try controllerHandle(source, sounding: sounding) } }
}

/// A controller recording the microphone of a stand-in device, sounding as it starts unless `sounding` is false, whose Record
/// takes its meeting from `events` as the calendar's last read holds them; each meeting file it would fill is in `took`.
@MainActor private final class MeetingRig {
    var events: [CalendarEvent]
    var took: [(note: String, event: CalendarEvent)] = []
    let controller: RecordingController, store: NoteStore
    init(_ dir: DataDir, events: [CalendarEvent], sounding: Bool = true) throws {
        let config = try controllerConfig(monitorIntervalMs: 60000) // no snapshot of its own during a test
        store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
        controller = RecordingController(store: store, config: config, name: "test")
        self.events = events
        controller.allowed = { [.microphone] }
        controller.configure = { session in await session.useOpening { source, _, _, _ in try controllerHandle(source, sounding: sounding) } }
        controller.takeEvent = { [unowned self] named, _, now in CalendarRules.taken(self.events, named: named, nowMs: now, leadMs: 10 * 60_000) }
        controller.tookEvent = { [unowned self] id, event in took.append((id, event)) }
    }
    static func meetings() -> [CalendarEvent] {
        let now = nowMs()
        return [meetingEvent("now", "Weekly sync", start: now - 60_000, end: now + 3_600_000, attendees: ["Ana Ruiz"], agenda: "Numbers"),
                meetingEvent("later", "Planning", start: now + 7_200_000, end: now + 9_000_000, conference: true)]
    }
    func title() async throws -> String { try await store.load(try #require(controller.lastID)).header.title }
    func snapshot(_ sequence: Int, received: Bool, generation: String? = nil, id: String? = nil) throws -> CaptureSnapshot {
        var info = SourceInfo(.microphone); info.received = received
        return CaptureSnapshot(recordingID: try id ?? #require(controller.lastID), generation: generation ?? controller.generation, sequence: sequence,
                               sources: [SourceSnapshot(info: info, connected: true, level: 0)])
    }
    func stop() async throws { controller.stop(); try await waitFor { controller.state == .idle } }
}

/// The meeting a recording takes (docs/specs/calendar.md R4, R10; people.md R4), one recording at a time.
@MainActor @Suite(.serialized) struct CalendarRecordingTests {
    // spec: calendar R10
    @Test(.timeLimit(.minutes(1))) func aRecordingDuringAMeetingTakesItsTitle() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings())
        rig.controller.record(); try await waitFor { rig.controller.state == .recording }
        #expect(try await rig.title() == "Weekly sync")
        try await rig.stop()
    }

    // spec: calendar R10
    @Test(.timeLimit(.minutes(1))) func aRecordOfAMeetingTakesThatOneWhateverIsUnderWay() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings())
        rig.controller.record(event: "later"); try await waitFor { rig.controller.state == .recording }
        #expect(try await rig.title() == "Planning")
        try await rig.stop()
        #expect(rig.took.map(\.event.id) == ["later"])
    }

    // spec: calendar R10
    @Test(.timeLimit(.minutes(1))) func aMeetingNoLongerInTheCalendarIsNamedAsWithoutOne() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings())
        rig.controller.record(event: "gone"); try await waitFor { rig.controller.state == .recording }
        let note = try await rig.store.load(try #require(rig.controller.lastID))
        #expect(note.header.title == S.captureTitle(note.header.startLocal))
        try await rig.stop()
        #expect(rig.took.isEmpty)
    }

    // spec: calendar R4: a draft the user named keeps its name; one still untitled takes the meeting's
    @Test(.timeLimit(.minutes(1))) func aDraftTheUserNamedKeepsItsName() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings())
        let named = try await rig.store.create(startMs: 1, title: "Hiring loop", startLocal: "2026-11-20 09:00", status: .ready)
        rig.controller.record(into: named.header.id); try await waitFor { rig.controller.state == .recording }
        #expect(try await rig.title() == "Hiring loop")
        try await rig.stop()
        let untitled = try await rig.store.create(startMs: 2, title: S.noteNew(), startLocal: "2026-11-20 09:00", status: .ready)
        rig.controller.record(into: untitled.header.id); try await waitFor { rig.controller.state == .recording }
        #expect(try await rig.title() == "Weekly sync")
        try await rig.stop()
    }

    // spec: calendar R4 note R18: a start with no source gives back only the title Record gave, the meeting's, and fills nothing
    @Test(.timeLimit(.minutes(1))) func aStartThatIsUndoneGivesBackOnlyTheTitleRecordGave() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings())
        rig.controller.allowed = { [] }
        let draft = try await rig.store.create(startMs: 1, title: S.noteNew(), startLocal: "2026-11-20 09:00", status: .ready)
        rig.controller.record(into: draft.header.id); try await waitFor { rig.controller.state == .idle }
        #expect(try await rig.store.load(draft.header.id).header.title == S.noteNew())
        rig.controller.record(); try await waitFor { rig.controller.state == .idle }
        let notes = try await rig.store.list().notes
        #expect(notes.count == 2 && notes.allSatisfy { $0.header.isDraft && $0.header.title == S.noteNew() })
        #expect(rig.took.isEmpty)
    }

    // spec: calendar R10 detection R5: a meeting app detected during a calendar meeting names the note after the meeting
    @Test(.timeLimit(.minutes(1))) func aDetectedMeetingDuringAnEventIsNamedAfterTheEvent() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings())
        let detection = MeetingDetection(rules: MeetingRules(sustainMs: 5000, graceMs: 20000, apps: []), snapshotMs: 1000, watch: { _ in ({}, nil) })
        let library = NotesLibrary(store: rig.store, load: { [store = rig.store] in try await store.load($0) })
        connectDetection(detection, recording: rig.controller, library: library, failed: {})
        #expect(detection.start("Zoom") != nil)
        try await waitFor { rig.controller.state == .recording }
        #expect(try await rig.title() == "Weekly sync")
        try await rig.stop()
    }

    // spec: calendar R10: refused, notes are named as before; allowed, the same Record takes the meeting
    @Test(.timeLimit(.minutes(1))) func withTheCalendarRefusedNotesAreNamedAsBefore() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), controller = runtime.recording, now = nowMs()
        soundingRecording(runtime)
        runtime.calendarSource.set(permission: .refused)
        runtime.calendarSource.set(events: [calendarMeeting("now", "Weekly sync", start: now - 60_000, end: now + 3_600_000)])
        runtime.calendar.start()
        controller.record(); try await waitFor { controller.state == .recording }
        let refused = try await controller.store.load(try #require(controller.lastID))
        #expect(refused.header.title == S.captureTitle(refused.header.startLocal))
        controller.stop(); try await waitFor { controller.state == .idle }
        runtime.calendarSource.set(permission: .allowed); runtime.calendarNotices.post(.becameActive)
        try await waitFor { runtime.calendar.events.count == 1 }
        controller.record(); try await waitFor { controller.state == .recording }
        #expect(try await controller.store.load(try #require(controller.lastID)).header.title == "Weekly sync")
        controller.stop(); try await waitFor { controller.state == .idle }
    }

    // spec: calendar R2 R10 detection R5: in a double booking, the recording of detection's Zoom offer takes the meeting with a link
    // on Zoom's hosts over one starting closer to now; a Record with no meeting app known takes the closer one
    @Test(.timeLimit(.minutes(1))) func aDetectedAppsRecordingTakesItsOwnMeetingInADoubleBooking() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), controller = runtime.recording, now = nowMs()
        soundingRecording(runtime)
        try await allowCalendar(runtime, [
            calendarMeeting("design", "Design review", start: now - 60_000, end: now + 3_600_000, notes: "Join: https://meet.google.com/abc-defg-hij"),
            calendarMeeting("client", "Client call", start: now - 240_000, end: now + 3_600_000, link: true),
        ])
        controller.record(meeting: "Zoom"); try await waitFor { controller.state == .recording }
        #expect(try await controller.store.load(try #require(controller.lastID)).header.title == "Client call")
        controller.stop(); try await waitFor { controller.state == .idle }
        controller.record(); try await waitFor { controller.state == .recording }
        #expect(try await controller.store.load(try #require(controller.lastID)).header.title == "Design review")
        controller.stop(); try await waitFor { controller.state == .idle }
    }

    // spec: calendar R10 people R4: the meeting a recording takes keeps no link of its invitation, and the controller lets it go
    // once its meeting file is filled, at Stop, and at a start undone
    @Test(.timeLimit(.minutes(1))) func theMeetingTakenKeepsNoLinkAndGoesOnceUsed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let now = nowMs(), notes = "Join: https://us02web.zoom.us/j/123?pwd=secret"
        let rig = try MeetingRig(dir, events: [CalendarEvent(id: "now", title: "Weekly sync", startMs: now - 60_000, endMs: now + 3_600_000, conference: true,
                                                             attendees: [], agenda: "", links: [notes])])
        rig.controller.record(); try await waitFor { rig.controller.state == .recording }
        #expect(rig.controller.taken?.event.title == "Weekly sync" && rig.controller.taken?.event.links == [], "kept without its links")
        try await rig.stop()
        let took = try #require(rig.took.first?.event)
        #expect(took.links.isEmpty && took.title == "Weekly sync", "the meeting file's event holds no link")
        #expect(rig.controller.taken == nil)
        rig.controller.allowed = { [] }
        rig.controller.record(); try await waitFor { rig.controller.state == .idle }
        #expect(rig.controller.taken == nil, "a start undone")
    }

    // spec: calendar R2 R10 detection R5: a Record by hand while Zoom holds the microphone, with detection on, takes the meeting
    // with a link on Zoom's hosts over one closer to now, through the runtime's own wiring
    // It cannot fail first: the wiring came with the choice; this reaches it through the test runtime's detection and watch.
    @Test(.timeLimit(.minutes(1))) func aRecordByHandWhileZoomHoldsTheMicrophoneTakesTheZoomMeeting() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), controller = runtime.recording, now = nowMs()
        soundingRecording(runtime)
        try await allowCalendar(runtime, [
            calendarMeeting("design", "Design review", start: now - 60_000, end: now + 3_600_000, notes: "Join: https://meet.google.com/abc-defg-hij"),
            calendarMeeting("client", "Client call", start: now - 240_000, end: now + 3_600_000, link: true),
        ])
        runtime.detection.follow(true)
        defer { runtime.detection.follow(false) }
        runtime.microphoneWatch.tell?(["us.zoom.xos"])
        try await waitFor { runtime.detection.linkHosts(of: nil) == ["zoom.us"] }
        controller.record(); try await waitFor { controller.state == .recording }
        #expect(try await controller.store.load(try #require(controller.lastID)).header.title == "Client call")
        controller.stop(); try await waitFor { controller.state == .idle }
    }

    // spec: calendar R1 R10: a shared invitation's title of 100,000 characters is cut, and the recording starts with it
    @Test(.timeLimit(.minutes(1))) func aHugeMeetingTitleIsCutAndTheRecordingStarts() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), controller = runtime.recording, now = nowMs()
        let huge = String(repeating: "Budget line\n", count: 100_000 / 12 + 1)
        soundingRecording(runtime)
        try await allowCalendar(runtime, [calendarMeeting("now", huge, start: now - 60_000, end: now + 3_600_000)])
        controller.record(); try await waitFor { controller.state == .recording }
        let title = try await controller.store.load(try #require(controller.lastID)).header.title
        #expect(title.unicodeScalars.count <= 200 && title.hasPrefix("Budget line Budget line") && !title.contains("\n"))
        controller.stop(); try await waitFor { controller.state == .idle }
    }

    // spec: calendar R10: should a meeting's title still not fit the note's header, the call is recorded under the title Record
    // gives, in a new note and in a draft
    @Test(.timeLimit(.minutes(1))) func aMeetingTitleTheNoteCannotHoldStillRecordsTheCall() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let now = nowMs(), huge = String(repeating: "\u{20AC}", count: 100_000) // 300,000 bytes, past the header's limit
        let rig = try MeetingRig(dir, events: [meetingEvent("now", huge, start: now - 60_000, end: now + 3_600_000)])
        rig.controller.record(); try await waitFor { rig.controller.state == .recording }
        let note = try await rig.store.load(try #require(rig.controller.lastID))
        #expect(note.header.title == S.captureTitle(note.header.startLocal))
        try await rig.stop()
        let draft = try await rig.store.create(startMs: 1, title: S.noteNew(), startLocal: "2026-11-20 09:00", status: .ready)
        rig.controller.record(into: draft.header.id); try await waitFor { rig.controller.state == .recording }
        let attached = try await rig.store.load(draft.header.id)
        #expect(attached.header.status == .recording && attached.header.title == S.captureTitle(attached.header.startLocal))
        try await rig.stop()
        #expect(rig.took.count == 2, "the meeting's people and agenda still fill the file")
    }

    // spec: calendar R10: the meeting is chosen in the click's own turn; reads landing while the start waits change nothing of it
    @Test(.timeLimit(.minutes(1))) func aCalendarReadWhileTheStartWaitsDoesNotChangeTheEventTaken() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings()), gate = ReplyGate()
        rig.controller.startSession = { session in let opened = await session.start(); await gate.hold(); return opened }
        rig.controller.record()
        let now = nowMs()
        rig.events = [meetingEvent("now", "Renamed in Calendar", start: now - 60_000, end: now + 3_600_000)] // a read before the start runs
        try await waitFor { await gate.entered }
        rig.events = [] // and one while the devices start
        await gate.release()
        try await waitFor { rig.controller.state == .recording }
        #expect(try await rig.title() == "Weekly sync")
        try await rig.stop()
        #expect(rig.took.map(\.event.title) == ["Weekly sync"])
    }

    // spec: people R4: Stop while the devices start, with sound already in: the capture is kept, named and filled once
    @Test(.timeLimit(.minutes(1))) func stopDuringStartWithAudioStillTakesTheMeeting() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings()), gate = ReplyGate()
        rig.controller.startSession = { session in let opened = await session.start(); await gate.hold(); return opened }
        rig.controller.record()
        try await waitFor { await gate.entered }
        let id = try #require(rig.controller.lastID)
        try await rig.stop() // `finish` keeps the capture while `begin` waits at its guard
        await gate.release()
        let note = try await rig.store.load(id)
        #expect(note.header.title == "Weekly sync" && note.header.status == .processing)
        #expect(rig.took.count == 1 && rig.took.first?.note == id && rig.took.first?.event.id == "now")
    }

    // spec: people R4: a device started with no sound yet, then Stop: the draft is a draft again and nothing is filled
    @Test(.timeLimit(.minutes(1))) func aDeviceStartedThenStopBeforeAnySoundFillsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings(), sounding: false)
        let limits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)
        let draft = try await rig.store.create(startMs: 1, title: S.noteNew(), startLocal: "2026-11-20 09:00", status: .ready)
        _ = try await rig.store.changePeople(draft.header.id, limits: limits) { try $0.adding("Bea", limits: limits) }
        rig.controller.record(into: draft.header.id); try await waitFor { rig.controller.state == .recording }
        try await rig.stop()
        let after = try await rig.store.load(draft.header.id)
        #expect(after.header.isDraft && after.header.title == S.noteNew())
        #expect(try await rig.store.meeting(draft.header.id, limits: limits) == .file(MeetingFile(attendees: ["Bea"])))
        #expect(rig.took.isEmpty)
    }

    // spec: people R4: at the first snapshot whose source received sound, not at the device's start
    @Test(.timeLimit(.minutes(1))) func theMeetingIsTakenAtTheFirstSoundReceived() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings())
        rig.controller.record(); try await waitFor { rig.controller.state == .recording }
        await rig.controller.statusChanged(try rig.snapshot(1, received: false))
        #expect(rig.took.isEmpty)
        await rig.controller.statusChanged(try rig.snapshot(2, received: true))
        #expect(rig.took.map(\.event.id) == ["now"] && rig.controller.state == .recording)
        try await rig.stop()
    }

    // spec: people R4: once for each kept capture: more sound and the capture kept fill nothing more
    @Test(.timeLimit(.minutes(1))) func theMeetingIsTakenOnceForEachKeptCapture() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings())
        rig.controller.record(); try await waitFor { rig.controller.state == .recording }
        for sequence in 1...3 { await rig.controller.statusChanged(try rig.snapshot(sequence, received: true)) }
        try await rig.stop()
        #expect(rig.took.count == 1)
        rig.controller.record(event: "later"); try await waitFor { rig.controller.state == .recording }
        try await rig.stop()
        #expect(rig.took.map(\.event.id) == ["now", "later"])
    }

    // spec: people R4: a snapshot of an earlier recording arriving late fills nothing of the one recording now
    @Test(.timeLimit(.minutes(1))) func anEarlierGenerationsLateSnapshotTakesNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let rig = try MeetingRig(dir, events: MeetingRig.meetings())
        rig.controller.record(); try await waitFor { rig.controller.state == .recording }
        let first = try #require(rig.controller.lastID), old = rig.controller.generation
        try await rig.stop()
        #expect(rig.took.count == 1)
        rig.controller.record(event: "later"); try await waitFor { rig.controller.state == .recording }
        await rig.controller.statusChanged(try rig.snapshot(99, received: true, generation: old, id: first))
        #expect(rig.took.count == 1)
        await rig.controller.statusChanged(try rig.snapshot(1, received: true))
        #expect(rig.took.map(\.event.id) == ["now", "later"])
        try await rig.stop()
        #expect(rig.took.count == 2)
    }
}

/// One Record, with a microphone that delivers sound, into `draft` or a new note, until it records; the note as saved then,
/// and after Stop.
@MainActor private func recorded(_ controller: RecordingController, into draft: String? = nil, meeting: String? = nil) async throws -> StoredNote {
    controller.record(into: draft, meeting: meeting)
    try await waitFor { controller.state == .recording }
    let id = try #require(controller.lastID), note = try await controller.store.load(id)
    controller.stop(); try await waitFor { controller.state == .idle }
    return note
}
@MainActor private func soundingController(_ dir: DataDir) throws -> RecordingController {
    let config = try controllerConfig(), gate = SourceOpenGate()
    let controller = RecordingController(store: try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes), config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source, sounding: true) } }
    return controller
}

// spec: summary R27: Record marks the title it gives a note itself, its default, a meeting app's name and the fallback from a
// calendar meeting's title too long for the note, and never a calendar meeting's title
@MainActor @Test(.timeLimit(.minutes(1))) func recordMarksTheNoteItNamesAndNotOneACalendarNamed() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let controller = try soundingController(dir)
    let plain = try await recorded(controller)
    #expect(plain.header.titleOwn == true && plain.header.title.hasPrefix(S.captureTitle("2").prefix(4)))
    let app = try await recorded(controller, meeting: "Zoom")
    #expect(app.header.titleOwn == true && app.header.title.hasPrefix("Zoom"))
    let title = Shared("Weekly sync")
    controller.takeEvent = { _, _, now in CalendarEvent(id: "event-1", title: title.value, startMs: now, endMs: now + 3_600_000, conference: true, attendees: [], agenda: "") }
    let met = try await recorded(controller)
    #expect(met.header.title == "Weekly sync" && met.header.titleOwn == nil)
    title.value = String(repeating: "w", count: 300_000) // more than the note's header holds
    let fallback = try await recorded(controller)
    #expect(fallback.header.titleOwn == true && fallback.header.title.count < 100)
}

// spec: summary R27: Record into a draft whose title the user typed leaves it as typed and unmarked; an untitled draft takes
// Record's own title with the mark
@MainActor @Test(.timeLimit(.minutes(1))) func recordIntoANamedDraftLeavesItUnmarked() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let controller = try soundingController(dir), store = controller.store
    let named = try await store.create(startMs: 1, title: S.noteNew(), startLocal: "2026-11-06 09:00", status: .ready)
    _ = try await store.rename(named.header.id, to: "Budget")
    let typed = try await recorded(controller, into: named.header.id)
    #expect(typed.header.title == "Budget" && typed.header.titleOwn == nil)
    let untitled = try await store.create(startMs: 2, title: S.noteNew(), startLocal: "2026-11-06 09:01", status: .ready)
    let given = try await recorded(controller, into: untitled.header.id)
    #expect(given.header.title != S.noteNew() && given.header.titleOwn == true)
}

// MARK: The stop at a call's end (detection R5, note R25)

/// A controller recording both sources of stand-in devices that sound as they start, over a store whose note writes go through
/// `write`; each note its stop at a call's end told, and the order of what it saved.
@MainActor private final class CallEndRig {
    let controller: RecordingController, store: NoteStore
    var told: [StoredNote] = []
    /// Why each told note stopped by itself.
    var reads: [StopRead] = []
    /// The session and each source's stand-in device the recording opened, so a test can feed them and read the session's clock.
    let opened = Opened()
    /// `monitorIntervalMs`: by default no snapshot is published during a test.
    init(_ dir: DataDir, write: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) }, sounding: Bool = true,
         monitorIntervalMs: Int = 60000) throws {
        let config = try controllerConfig(monitorIntervalMs: monitorIntervalMs), gate = SourceOpenGate(), opened = opened
        store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes, atomicWrite: write)
        controller = RecordingController(store: store, config: config, name: "test")
        controller.allowed = { Set(CaptureSource.allCases) }
        controller.configure = { session in
            opened.keep(session)
            await session.useOpening(gate: gate) { source, _, _, _ in
                let handle = try controllerHandle(source, sounding: sounding)
                opened.keep(handle, source)
                return handle
            }
        }
        controller.stoppedByItself = { [unowned self] note, read in told.append(note); reads.append(read) }
    }
    /// Feeds 16 samples of `value` to each source and waits until the writer has taken them.
    func feed(_ value: Float) async throws {
        for source in CaptureSource.allCases {
            func packets() async throws -> Int { try await controller.readLevels().first { $0.info.kind == source }?.packets ?? 0 }
            let before = try await packets()
            pushSamples(try #require(opened.handle(source)), value)
            try await waitFor { try await packets() > before }
        }
    }
    /// Record, until it records; its note's id.
    func record() async throws -> String {
        controller.record(); try await waitFor { controller.state == .recording }
        return try #require(controller.lastID)
    }
    func idle() async throws { try await waitFor { controller.state == .idle } }
}
/// What a recording opened: its session and each source's device.
private final class Opened: Sendable {
    private let state = Mutex<(session: CaptureSession?, handles: [CaptureSource: HALDevice])>((nil, [:]))
    func keep(_ session: CaptureSession) { state.withLock { $0.session = session } }
    func keep(_ handle: HALDevice, _ source: CaptureSource) { state.withLock { $0.handles[source] = handle } }
    var session: CaptureSession? { state.withLock { $0.session } }
    func handle(_ source: CaptureSource) -> HALDevice? { state.withLock { $0.handles[source] } }
}
/// A speech engine that hears one word in each chunk.
private struct HeardWord: SpeechEngine {
    let chunkPlan = ChunkPlan(maxSamples: 16000, quietWindow: 160, search: 1600)
    func decode(_ audio: [Float], at offset: Double) async -> [TimedWord]? { [TimedWord(text: "word", start: offset, end: offset + 0.2)] }
}
/// The order of the writes a store made: `stop` for a stop file, the status of each note it saved.
private final class Writes: Sendable {
    private let all = Mutex<[String]>([])
    var list: [String] { all.withLock { $0 } }
    /// Notes a write; with `failStop`, a stop file's write fails, and with `failProcessing` a processing save's.
    func write(failStop: Bool = false, failProcessing: Bool = false) -> @Sendable (Data, URL) throws -> Void {
        { [self] data, url in
            let text = String(decoding: data, as: UTF8.self)
            let name = url.lastPathComponent == "stop.json" ? "stop"
                : ["recording", "processing", "failed", "ready"].first { text.contains(#""status":"\#($0)""#) } ?? "note"
            all.withLock { $0.append(name) }
            if failStop, name == "stop" { throw CocoaError(.fileWriteNoPermission) }
            if failProcessing, name == "processing" { throw CocoaError(.fileWriteNoPermission) }
            try writeAtomic(data, to: url)
        }
    }
}

// spec: detection R5, spec: recording R13 R35: a stop at a call's end is Stop's own: both WAVs end at its instant, the note at its
// time, and every live line stays
@MainActor @Test(.timeLimit(.minutes(1))) func aStopAtACallsEndKeepsEverythingUpToTheStop() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let rig = try CallEndRig(dir), controller = rig.controller, store = rig.store
    let id = try await rig.record()
    let lines = (0..<3).map { NoteLine(id: "live-microphone-\($0)", speaker: "me", startMs: Int64($0) * 10, endMs: Int64($0) * 10 + 5, text: "line \($0)") }
    let me = NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)
    #expect(try await store.replaceLive(id, captureGeneration: controller.generation, languageRevision: 0, sequence: 1, source: .microphone,
                                        lines: lines, speakers: [me]) != nil)
    // Sound both sources heard just before the stop, and the stop's instant bounded on the session's own clock, apart from what
    // the note says.
    try await Task.sleep(for: .milliseconds(50)) // longer than alignToleranceMs, so these samples are placed by their own time
    try await rig.feed(0.5)
    try await Task.sleep(for: .milliseconds(5)) // the sound, 1 ms from when it was fed, is over at the stop
    let clock = try #require(rig.opened.session).clock
    let earliest = clock.position(mach_continuous_time())
    controller.stopAtCallEnd(id: controller.generation)
    let latest = clock.position(mach_continuous_time())
    try await rig.idle()
    let note = try await store.load(id), samples = try #require(note.header.stopSamples)
    #expect(note.header.status == .processing && note.header.recorded.count == 2)
    #expect(samples >= earliest && samples <= latest, "the stop ends at its own instant, \(earliest) to \(latest): \(samples)")
    for source in note.header.recorded {
        let wav = try readWav(store.folder(id).appending(path: source.file))
        #expect(wav.count == samples, "\(source)")
        #expect(wav.filter { abs($0 - 0.5) < 0.001 }.count == 16, "\(source): the sound heard just before the stop is kept")
    }
    #expect(note.header.endMs == note.header.startMs + (Int64(samples) * 1000 + Int64(sampleRate) - 1) / Int64(sampleRate))
    #expect(note.body.lines.map(\.id) == lines.map(\.id), "no live line is dropped")
    #expect(rig.told.map(\.header.id) == [id] && store.readStop(id) == .callEnded)
}

// spec: note R25: the stop at a call's end writes `stop.json` once the recording has stopped, before the save that makes the note
// processing, so that save's publication reads it; a Stop by hand writes none, nor one after a start that failed through its
// own exits
@MainActor @Test(.timeLimit(.minutes(1))) func itWritesStopJsonBeforeTheProcessingSaveAndAStopByHandWritesNone() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let writes = Writes(), rig = try CallEndRig(dir, write: writes.write()), controller = rig.controller, store = rig.store
    var published: [StopRead] = []
    controller.noteChanged = { if $0.header.status == .processing { published.append(store.readStop($0.header.id)) } }
    let id = try await rig.record()
    controller.stopAtCallEnd(id: controller.generation)
    try await rig.idle()
    let order = writes.list.drop { $0 == "recording" }
    #expect(order.first == "stop" && order.dropFirst().first == "processing" && writes.list.filter { $0 == "stop" }.count == 1, "\(writes.list)")
    #expect(published == [.callEnded] && store.readStop(id) == .callEnded && rig.reads == [.callEnded])
    // A Stop by hand.
    let byHand = try await rig.record()
    controller.stop(); try await rig.idle()
    #expect(store.readStop(byHand) == .none && rig.told.map(\.header.id) == [id])
    // A start whose sources never start fails through its own exit; a Stop by hand after it writes none either.
    controller.startSession = { _ in false }
    controller.record(); try await waitFor { controller.state == .idle }
    controller.startSession = { await $0.start() }
    let after = try await rig.record()
    controller.stop(); try await rig.idle()
    #expect(controller.lastID == after && store.readStop(after) == .none)
    #expect(writes.list.filter { $0 == "stop" }.count == 1 && rig.told.count == 1)
}

// spec: note R25: a stop file the store cannot save holds nothing back: the note is saved processing and queued, the island's
// line still comes, from the note's end, and the notice is a successful Stop's, with no failure
@MainActor @Test(.timeLimit(.minutes(1))) func aStopFileThatCannotBeSavedStillLeavesTheNoteProcessingAndShowsTheLine() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let writes = Writes(), rig = try CallEndRig(dir, write: writes.write(failStop: true)), controller = rig.controller, store = rig.store
    // Transcription over a stand-in engine, ready before the recording, as the app's coordinator.
    let pool = DecoderPool(plans: ["engine": ChunkPlan(maxSamples: 16000, quietWindow: 160, search: 1600)], factory: { _ in HeardWord() })
    let coordinator = transcription(store, pool, transcribed: IntegrationSignal())
    controller.transcription = coordinator
    await coordinator.models.request("engine")
    let id = try await rig.record()
    controller.stopAtCallEnd(id: controller.generation)
    try await rig.idle()
    let note = try await store.load(id)
    #expect(writes.list.contains("stop") && store.readStop(id) == .none)
    #expect(note.header.status == .processing && controller.pending.map(\.id) == [id])
    #expect(rig.told.map(\.header.id) == [id] && rig.told.first?.header.endMs == note.header.endMs)
    #expect(controller.notice == .pending)
    // The note was handed to transcription: it is transcribed.
    try await waitUntil { (try? store.read(id))?.header.status == .ready }
}

// spec: note R25: no line when the note became a draft again, as no source gave sound, or its stop or the save after it failed
// The stop's own failure, `stopCapture` throwing, has no seam; it is the same catch as the save's, which this test fails.
@MainActor @Test(.timeLimit(.minutes(1))) func noLineWhenTheNoteBecameADraftAgainOrTheStopOrItsSaveFailed() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let silent = try CallEndRig(dir, sounding: false)
    let draft = try await silent.record()
    silent.controller.stopAtCallEnd(id: silent.controller.generation)
    try await silent.idle()
    #expect(try await silent.store.load(draft).header.isDraft && silent.store.readStop(draft) == .none && silent.told.isEmpty)
    // The stop's own save, which ends the WAVs' bookkeeping, and the processing save after it share one failure: no line.
    let other = try tempDir(); defer { try? FileManager.default.removeItem(at: other.root) }
    let writes = Writes(), failing = try CallEndRig(other, write: writes.write(failProcessing: true))
    _ = try await failing.record()
    failing.controller.stopAtCallEnd(id: failing.controller.generation)
    try await failing.idle()
    #expect(writes.list.contains("processing") && failing.told.isEmpty && failing.controller.notice == .saveFailed)
}

// spec: detection R5, spec: note R25: a user's Stop already pending wins, so the stop at the call's end marks nothing; a user's Stop
// while that stop is still pending clears its mark; once it is under way, Stop changes nothing, as today
@MainActor @Test(.timeLimit(.minutes(1))) func aUsersStopAlreadyPendingWinsAndOneAfterItClearsTheMark() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let rig = try CallEndRig(dir), controller = rig.controller, store = rig.store
    controller.record()
    let first = controller.generation
    controller.stop() // pending: the session does not exist yet
    controller.stopAtCallEnd(id: first)
    #expect(controller.stopsAtCallEnd == nil)
    try await rig.idle()
    controller.record()
    let second = controller.generation
    controller.stopAtCallEnd(id: second)
    #expect(controller.stopsAtCallEnd == second)
    controller.stop()
    #expect(controller.stopsAtCallEnd == nil)
    try await rig.idle()
    #expect(rig.told.isEmpty)
    // Under way, with sound: the user's Stop after it changes nothing, and the stop is the call's end.
    let hold = ReplyGate()
    controller.startSession = { session in let opened = await session.start(); await hold.hold(); return opened }
    controller.record()
    try await waitFor { await hold.entered }
    let id = try #require(controller.lastID)
    controller.stopAtCallEnd(id: controller.generation)
    controller.stop()
    await hold.release()
    try await rig.idle()
    #expect(store.readStop(id) == .callEnded && rig.told.map(\.header.id) == [id])
}

// spec: detection R5: the stop at a call's end leaves alone another recording's id and a recording paused now or ever; Pause marks
// the recording paused once until it ends, and a new one starts unmarked
@MainActor @Test(.timeLimit(.minutes(1))) func anotherRecordingOrOnePausedNowOrOnceIsLeftAlone() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let rig = try CallEndRig(dir), controller = rig.controller
    _ = try await rig.record()
    #expect(!controller.pausedOnce)
    controller.stopAtCallEnd(id: "another")
    #expect(controller.state == .recording)
    await controller.pauseForCheck()
    #expect(controller.pausedOnce && controller.paused)
    controller.stopAtCallEnd(id: controller.generation)
    #expect(controller.state == .recording)
    try await controller.resumeForCheck()
    #expect(controller.pausedOnce && !controller.paused)
    controller.stopAtCallEnd(id: controller.generation)
    #expect(controller.state == .recording && controller.stopsAtCallEnd == nil)
    controller.stop(); try await rig.idle()
    #expect(!controller.pausedOnce && rig.told.isEmpty)
    _ = try await rig.record()
    #expect(!controller.pausedOnce)
    controller.stop(); try await rig.idle()
}

// spec: recording R36 R40: while the devices open Pause is held and Stop is taken; from a Stop, while the recording waits for
// its devices or stops, neither does anything more, and the Stop's time is its click's; once it ends nothing is held
@MainActor @Test(.timeLimit(.minutes(1))) func aStopTakenHoldsStopAndPauseUntilTheRecordingEnds() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let rig = try CallEndRig(dir), controller = rig.controller, gate = ReplyGate(), configure = controller.configure
    controller.configure = { session in await configure(session); await gate.hold() } // no session yet: the devices wait
    #expect(!controller.stopAsked && !controller.pauseHeld)
    controller.record()
    try await waitFor { await gate.entered }
    #expect(controller.state == .starting && !controller.stopAsked && controller.pauseHeld && controller.stopMs == nil)
    controller.pause()
    #expect(controller.pauseState == .running)
    let before = nowMs()
    controller.stop()
    let after = nowMs()
    #expect(controller.state == .starting && controller.stopAsked && controller.pauseHeld)
    #expect(controller.stopMs.map { (before...after).contains($0) } == true)
    await gate.release()
    try await rig.idle()
    #expect(!controller.stopAsked && !controller.pauseHeld && controller.stopMs == nil)
    controller.configure = configure
    _ = try await rig.record()
    #expect(!controller.stopAsked && !controller.pauseHeld)
    controller.stop()
    #expect(controller.state == .stopping && controller.stopAsked && controller.pauseHeld)
    try await rig.idle()
    #expect(!controller.stopAsked && !controller.pauseHeld && controller.stopMs == nil)
}

// MARK: What the recording heard (detection R5, recording R34)

// The recording's quiet comes from its newest snapshot, measured to that snapshot's moment: the computer's sound's own while it is
// recorded and connected, and both sources' while each recorded one is connected, the microphone's alone with the computer's
// sound not recorded; a source not connected, a Pause and the time paused restart it; the heard time is the computer's sound's.
// spec: recording R34 detection R5
@MainActor @Test(.timeLimit(.minutes(1))) func theRecordingsQuietComesFromItsNewestSnapshot() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let rig = try CallEndRig(dir), controller = rig.controller
    var callSound = true
    controller.recordsCallSound = { callSound }
    controller.heardRms = 0.1
    let id = try await rig.record(), generation = controller.generation, clock = try #require(rig.opened.session).clock
    #expect(controller.quiet() == RecordingQuiet(), "no snapshot yet")
    var sequence = 100
    let second = sampleRate
    /// A source's info once it attached in this recording.
    func attached(_ kind: CaptureSource) -> SourceInfo { var info = SourceInfo(kind); info.devices = ["device"]; return info }
    /// A snapshot at `at`, each source's last packet `micLast` and `systemLast` before it.
    func told(at: Int, mic: Bool = true, system: Bool = true, micLast: Int = 0, systemLast: Int = 0) async {
        sequence += 1
        var microphone = SourceSnapshot(info: attached(.microphone), connected: mic, level: 0)
        microphone.heardAt = at - 10 * second; microphone.unvouchedAt = at - 60 * second; microphone.receivedAt = at - micLast
        var call = SourceSnapshot(info: attached(.system), connected: system, level: 0)
        call.heardSamples = 3 * second; call.heardAt = at - 20 * second; call.unvouchedAt = at - 60 * second; call.receivedAt = at - systemLast
        await controller.statusChanged(CaptureSnapshot(recordingID: id, generation: generation, sequence: sequence, sources: [microphone, call], at: at))
    }
    let now = 120 * second // the snapshot's moment, two minutes in; the quiet never counts from before the recording began
    await told(at: now)
    #expect(controller.quiet() == RecordingQuiet(heardMs: 3000, callSoundMs: 20000, bothMs: 10000, quietMs: 10000))
    // The quiet stop's own quiet needs each source recorded connected; a wait counts each from its newest moment all the same.
    await told(at: now, system: false)
    #expect(controller.quiet() == RecordingQuiet(heardMs: 3000, callSoundMs: 20000, bothMs: 10000, quietMs: 0), "the computer's sound recorded but not connected")
    callSound = false
    #expect(controller.quiet() == RecordingQuiet(heardMs: 3000, callSoundMs: 20000, bothMs: 10000, quietMs: 10000), "the microphone alone counts")
    await told(at: now, mic: false)
    #expect(controller.quiet() == RecordingQuiet(heardMs: 3000, callSoundMs: 20000, bothMs: 10000, quietMs: 0), "a source missing")
    callSound = true
    // A connected source that sent nothing for longer than `monitorIntervalMs`, 60 s here, vouches only up to its last packet: the
    // quiet stops growing there, and the computer's sound gone so is as one not connected, which proves no quiet.
    await told(at: now, micLast: 61 * second)
    #expect(controller.quiet() == RecordingQuiet(heardMs: 3000, callSoundMs: 20000, bothMs: 10000, quietMs: 0), "the microphone's last packet before its last heard one")
    await told(at: now, micLast: 5 * second, systemLast: 61 * second)
    #expect(controller.quiet() == RecordingQuiet(heardMs: 3000, callSoundMs: 20000, bothMs: 10000, quietMs: 0), "the computer's sound: last packet 61 s ago")
    await told(at: now, systemLast: 15 * second)
    #expect(controller.quiet() == RecordingQuiet(heardMs: 3000, callSoundMs: 20000, bothMs: 10000, quietMs: 10000), "a packet 15 s ago is in time")
    // The computer's sound turned off during the recording, twenty minutes in: the moment it stopped, its detach, is a moment not
    // vouched for, in the quiet and in a stop's wait, which goes on no sooner than callEndQuietSeconds past it.
    callSound = false
    sequence += 1
    let late = 1200 * second
    var quietMic = SourceSnapshot(info: attached(.microphone), connected: true, level: 0)
    quietMic.unvouchedAt = late - 900 * second; quietMic.receivedAt = late
    var off = SourceSnapshot(info: { var info = SourceInfo(.system); info.devices = ["call"]; return info }(), connected: false, level: 0)
    off.heardAt = late - 90 * second; off.unvouchedAt = late - 30 * second; off.receivedAt = late - 30 * second
    await controller.statusChanged(CaptureSnapshot(recordingID: id, generation: generation, sequence: sequence, sources: [quietMic, off], at: late))
    #expect(controller.quiet() == RecordingQuiet(heardMs: 0, callSoundMs: 30000, bothMs: 30000, quietMs: 30000), "turned off 30 s ago")
    callSound = true
    // A snapshot two seconds old is told with its age, which the timer counts from, to the ms the two moments are rounded to.
    await told(at: clock.position(mach_continuous_time()) - 2 * second)
    #expect((1999..<4000).contains(controller.quiet().ageMs))
    let before = clock.position(mach_continuous_time())
    await controller.pauseForCheck()
    #expect(controller.quiet() == RecordingQuiet(heardMs: 3000), "paused")
    try await controller.resumeForCheck()
    // A snapshot after the Resume whose sources say nothing newer: the quiet counts from the Pause.
    let after = clock.position(mach_continuous_time()) + 5 * second
    await told(at: after)
    let resumed = controller.quiet()
    // Each moment is whole milliseconds, so the two ends' rounding may add one.
    #expect(resumed.quietMs >= 5000 && resumed.quietMs <= (after - before) * 1000 / second + 1)
    #expect(resumed.callSoundMs == resumed.quietMs && resumed.bothMs == resumed.quietMs)
    controller.stop(); try await rig.idle()
    #expect(controller.quiet() == RecordingQuiet())
}

// One rule for a stop's wait: each source it waits on counts as quiet from its newest heard moment or moment not vouched for, its
// attach, detach, interruption or turning off, to the snapshot, so a source that cannot vouch, gone or sending nothing, neither
// lets the stop go on at once nor holds it for ever; only a computer's sound that never attached in this recording gives no wait.
// The quiet stop's own quiet keeps its stricter rule.
// spec: detection R5 recording R34
@MainActor @Test(.timeLimit(.minutes(1))) func aWaitCountsASourceThatCannotVouchFromItsNewestMoment() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let rig = try CallEndRig(dir), controller = rig.controller
    controller.heardRms = 0.1
    let id = try await rig.record(), generation = controller.generation, second = sampleRate, at = 600 * second
    var sequence = 100
    func source(_ kind: CaptureSource, connected: Bool = true, heard: Int, unvouched: Int, received: Int = 0, attached: Bool = true) -> SourceSnapshot {
        var info = SourceInfo(kind)
        if attached { info.devices = ["device"] }
        var source = SourceSnapshot(info: info, connected: connected, level: 0)
        source.heardAt = at - heard * second; source.unvouchedAt = at - unvouched * second; source.receivedAt = at - received * second
        return source
    }
    func told(_ sources: [SourceSnapshot]) async -> RecordingQuiet {
        sequence += 1
        await controller.statusChanged(CaptureSnapshot(recordingID: id, generation: generation, sequence: sequence, sources: sources, at: at))
        return controller.quiet()
    }
    let microphone = source(.microphone, heard: 100, unvouched: 200)
    // The output switched mid-wait: the computer's sound detached 5 s ago, not back yet; its wait counts from the detach.
    var quiet = await told([microphone, source(.system, connected: false, heard: 20, unvouched: 5, received: 5)])
    #expect(quiet.callSoundMs == 5000 && quiet.bothMs == 5000 && quiet.quietMs == 0)
    // Back, attached a second ago: from its attach.
    quiet = await told([microphone, source(.system, heard: 20, unvouched: 1)])
    #expect(quiet.callSoundMs == 1000 && quiet.quietMs == 1000)
    // Never back: the wait ends callEndQuietSeconds after its detach.
    quiet = await told([microphone, source(.system, connected: false, heard: 90, unvouched: 61, received: 61)])
    #expect(quiet.callSoundMs == 61000 && quiet.quietMs == 0)
    // Sending nothing for 70 s: quiet for the wait from its newest moment; for the quiet stop it vouches for nothing now.
    quiet = await told([microphone, source(.system, heard: 90, unvouched: 100, received: 70)])
    #expect(quiet.callSoundMs == 90000 && quiet.bothMs == 90000 && quiet.quietMs == 0)
    // A corroborated stop with the microphone disconnected: both sources' wait counts from the microphone's detach.
    quiet = await told([source(.microphone, connected: false, heard: 100, unvouched: 61, received: 61), source(.system, heard: 90, unvouched: 100)])
    #expect(quiet.bothMs == 61000 && quiet.quietMs == 0)
    // The computer's sound never attached in this recording: no wait, the owned stop goes on at once.
    quiet = await told([microphone, source(.system, connected: false, heard: 600, unvouched: 600, received: 600, attached: false)])
    #expect(quiet.callSoundMs == nil)
    controller.stop(); try await rig.idle()
}

// The stop after a long quiet needs every source it counts to have sent a packet within `monitorIntervalMs` of the snapshot: a
// microphone quiet for ten minutes and more that then stops sending, its snapshot fresh, gives no quiet at all, never one kept up to its
// last packet; once its packets come back, their return a moment not vouched for, the quiet counts from then.
// spec: recording R34
@MainActor @Test(.timeLimit(.minutes(1))) func theQuietStopNeedsEverySourceToHaveSentLately() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let rig = try CallEndRig(dir), controller = rig.controller // its interval is 60 s
    controller.recordsCallSound = { false } // the microphone alone
    controller.heardRms = 0.1
    let id = try await rig.record(), generation = controller.generation, second = sampleRate
    var sequence = 100
    func told(at: Int, unvouched: Int, last: Int) async -> RecordingQuiet {
        sequence += 1
        var info = SourceInfo(.microphone); info.devices = ["device"]
        var microphone = SourceSnapshot(info: info, connected: true, level: 0)
        microphone.unvouchedAt = unvouched * second; microphone.receivedAt = last * second
        await controller.statusChanged(CaptureSnapshot(recordingID: id, generation: generation, sequence: sequence, sources: [microphone], at: at * second))
        return controller.quiet()
    }
    let silent = await told(at: 800, unvouched: 10, last: 730)
    #expect(silent.quietMs == 0, "its last packet 70 s before the snapshot")
    let back = await told(at: 900, unvouched: 890, last: 900)
    #expect(back.quietMs == 10000, "from its packets' return")
    controller.stop(); try await rig.idle()
}

// The heard level the controller is given reaches its capture: its published snapshots tell how long each source was heard;
// without one, none is heard and nothing of the quiet is told.
// spec: recording R34 detection R5
@MainActor @Test(.timeLimit(.minutes(1))) func theHeardLevelReachesTheCapture() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let rig = try CallEndRig(dir, monitorIntervalMs: 20), controller = rig.controller
    controller.heardRms = 0.1
    _ = try await rig.record()
    try await rig.feed(0.5)
    try await waitFor { controller.quiet().heardMs >= 1 && controller.snapshots.contains { $0.info.kind == .microphone && $0.heardSamples >= 16 } }
    controller.stop(); try await rig.idle()
    controller.heardRms = nil
    _ = try await rig.record()
    try await rig.feed(0.5)
    try await waitFor { controller.snapshots.contains { $0.info.kind == .microphone && $0.packets >= 2 } }
    #expect(controller.snapshots.allSatisfy { $0.heardSamples == 0 } && controller.quiet() == RecordingQuiet())
    controller.stop(); try await rig.idle()
}

// The stop after a long quiet stops the recording whole, as Stop does, keeps why, `quiet`, and tells its note with that reason; a
// recording paused once may stop so, as on Windows, while one paused now, or another's id, is left alone.
// spec: recording R34 note R25
@MainActor @Test(.timeLimit(.minutes(1))) func aQuietStopKeepsItsReasonAndLeavesAPausedRecordingAlone() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let rig = try CallEndRig(dir), controller = rig.controller, store = rig.store
    let id = try await rig.record()
    controller.stopAfterQuiet(id: "another")
    await controller.pauseForCheck()
    controller.stopAfterQuiet(id: controller.generation)
    #expect(controller.state == .recording)
    try await controller.resumeForCheck()
    controller.stopAfterQuiet(id: controller.generation)
    try await rig.idle()
    let note = try await store.load(id)
    #expect(note.header.status == .processing && note.header.recorded.count == 2 && store.readStop(id) == .quiet)
    #expect(rig.told.map(\.header.id) == [id] && rig.reads == [.quiet])
}

