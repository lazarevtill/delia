@testable import DeliaAudio
import CoreAudio
import DeliaAudioRT
import Darwin
import DeliaCore
import Foundation
import Synchronization
import Testing

// These tests use real file flushes and millisecond deadlines; concurrent flushes must not starve another case.
@Suite(.serialized)
struct CaptureTests {
private static let checkout = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
static func captureConfig() throws -> CaptureConfig {
    try JSONDecoder().decode(CaptureConfig.self, from: Data(contentsOf: checkout.appending(path: "shared/config/recording.json")))
}
static func testFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); return dir
}
// spec: recording R13 R14 R17 R34 R36
@Test static func timelineCrashPartialWriteAndBoundedLiveTail() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let config = try captureConfig()
    let file = try TimelineFile(url: dir.appending(path: "mic.wav"), config: config)
    #expect(try Data(contentsOf: dir.appending(path: "mic.wav")).count == 44)
    try file.append(Array(repeating: 0.5, count: sampleRate), at: sampleRate)
    try file.append(Array(repeating: 0.25, count: sampleRate), at: 4 * sampleRate)
    try file.append(Array(repeating: 1, count: sampleRate), at: 0) // late overlapping packet is dropped
    #expect(try recordedSampleCount(dir.appending(path: "mic.wav")) == 5 * sampleRate)
    let before = try readWav(dir.appending(path: "mic.wav"))
    #expect(before.count == 5 * sampleRate)
    #expect(before[..<sampleRate].allSatisfy { $0 == 0 })
    #expect(before[(2 * sampleRate)..<(4 * sampleRate)].allSatisfy { $0 == 0 })
    try file.end(at: 4 * sampleRate + sampleRate / 2)
    #expect(try readWav(dir.appending(path: "mic.wav")).count == 4 * sampleRate + sampleRate / 2)
    var tail = LiveTail(capacity: 30 * sampleRate)
    tail.append(Array(repeating: 1, count: sampleRate)); tail.silence(120 * sampleRate)
    #expect(tail.snapshot().start == 91 * sampleRate)
    #expect(tail.snapshot().samples.count == 30 * sampleRate)
    #expect(tail.snapshot().samples.allSatisfy { $0 == 0 })
    var fail = true
    let broken = try WavWriter(dir.appending(path: "partial.wav")) { handle, bytes in
        if fail { try handle.write(contentsOf: bytes.prefix(3)); fail = false; throw POSIXError(.ENOSPC) }
        try handle.write(contentsOf: bytes)
    }
    #expect(throws: POSIXError.self) { try broken.append([0.5, 0.5, 0.5]) }
    #expect(try Data(contentsOf: dir.appending(path: "partial.wav")).count == 44)
    try broken.append([0.25]); try broken.end(at: 1)
    #expect(try readWav(dir.appending(path: "partial.wav")) == [0.25])
}
// spec: recording R13 R17
@Test static func hostMappingUsesEachPacketsArrivalPair() {
    let clock = CaptureClock(origin: 1000)
    let stamp = PacketStamp(host: 500, hostValid: true, arrivalHost: 510,
        arrivalContinuous: 1010, frames: 10, formatNumber: 1)
    #expect(clock.position(stamp, maxLatencyMs: 1000) == 0)
    var afterSleep = stamp; afterSleep.arrivalContinuous += 24_000_000_000
    #expect(clock.position(afterSleep, maxLatencyMs: 1000) > 0)
    var invalid = afterSleep; invalid.hostValid = false
    #expect(clock.position(invalid, maxLatencyMs: 1000) == clock.position(invalid.arrivalContinuous))
}
// spec: recording R13 R16
@Test static func converterRetainsTheFirstPositionAndCutsItsDrainTail() throws {
    let asbd = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 8,
        mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    let converter = try SourceConverter(asbd)
    let input = (0..<960).map { Float($0 % 2 == 0 ? 0.5 : -0.5) }
    var chunks: [(Int, [Float])] = []
    for n in 0..<100 {
        try input.withUnsafeBytes { bytes in
            chunks += try converter.feed(PacketStamp(frames: 480), raw: bytes.baseAddress!, stride: 3840, at: 1000 + n * 160)
        }
    }
    chunks += try converter.finish()
    #expect(chunks.first?.0 == 1000)
    #expect(chunks.flatMap(\.1).count == sampleRate)
    #expect(chunks.flatMap(\.1).allSatisfy { abs($0) < 1e-6 }, "explicit stereo cancellation")
    for pair in zip(chunks, chunks.dropFirst()) { #expect(pair.1.0 == pair.0.0 + pair.0.1.count) }
}
// spec: recording R17
@Test static func ringAllocationFailureThrowsInsteadOfTerminatingCapture() throws {
    #expect(throws: POSIXError(.ENOMEM)) { try rejectedPacketRing() }
}

private static func rejectedPacketRing() throws -> PacketRing {
    let format = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
        mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    // The C size-overflow guard returns NULL before attempting any allocation.
    return try PacketRing(slots: Int(UInt32.max), frames: Int(UInt32.max), format: format, number: 1)
}

// spec: recording R16 R17
@Test static func ringAllocationFailureDuringReopenKeepsTheOtherSourceRecording() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let attempts = CounterForTest(), closed = CounterForTest()
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test") { _ in }
    await session.useOpening { source, _, _, _ in
        if source == .system {
            attempts.increment()
            if attempts.value == 2 { _ = try rejectedPacketRing() }
            return try syntheticHandle(source)
        }
        return try syntheticHandle(source, closing: { closed.increment() })
    }
    try #require(await session.start())
    let before = try #require(try await session.snapshot().first { $0.info.kind == .microphone })
    try await session.defaultChangedForTest()
    try await until {
        try await session.snapshot().contains { $0.info.kind == .system && $0.connected && attempts.value >= 3 }
    }
    let after = try await session.snapshot()
    let microphone = try #require(after.first { $0.info.kind == .microphone })
    #expect(microphone.connected && microphone.generation == before.generation)
    #expect(closed.value == 0)
    #expect(after.first { $0.info.kind == .system }?.info.warnings.contains(.unavailable) == true)
    let result = try await session.stop(at: mach_continuous_time())
    for source in CaptureSource.allCases { #expect(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
}

// spec: recording R17
@Test static func ringPublishesMetadataAndRejectsOverflow() throws {
    let format = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
        mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    let ring = try PacketRing(slots: 2, frames: 4, format: format, number: 7)
    ring.enable(true)
    var sample: Float = 0.5
    var time = AudioTimeStamp(); time.mHostTime = 123; time.mFlags = .hostTimeValid
    withUnsafeMutablePointer(to: &sample) { p in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 4, mData: p))
        ring.push(&list, &time); ring.push(&list, &time); ring.push(&list, &time)
    }
    #expect(ring.takeFlags() == 1)
    for _ in 0..<2 {
        let popped = ring.pop { stamp, raw, _ in
            #expect(stamp.host == 123 && stamp.hostValid && stamp.frames == 1 && stamp.formatNumber == 7)
            #expect(raw.load(as: Float.self) == 0.5)
        }
        #expect(popped)
    }
    #expect(!ring.pop { _, _, _ in Issue.record("empty ring") })
}







// spec: recording R13 R14
@Test static func rollbackFailureBlocksAppendsAndFinalizationTruncatesPhysicalEOF() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    var failWrite = true, failRollback = true
    let url = dir.appending(path: "dirty.wav")
    let wav = try WavWriter(url, write: { file, data in
        if failWrite { failWrite = false; try file.write(contentsOf: data); throw POSIXError(.ENOSPC) }
        try file.write(contentsOf: data)
    }, truncate: { file, size in
        if failRollback { throw POSIXError(.EIO) }; try file.truncate(atOffset: size)
    })
    #expect(throws: POSIXError.self) { try wav.append([0.5, 0.5, 0.5]) }
    #expect(throws: POSIXError.self) { try wav.append([0.25]) }
    #expect(wav.count == 0)
    failRollback = false
    try wav.append([0.25]); try wav.end(at: 1)
    #expect(try readWav(url) == [0.25])
    #expect(try Data(contentsOf: url).count == 46)
}

// spec: recording R13
@Test static func packetStraddlingRecordDropsItsPreOriginPrefix() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let timeline = try TimelineFile(url: dir.appending(path: "straddle.wav"), config: captureConfig())
    try timeline.append([0.25, 0.5, 0.75, 1], at: -2)
    #expect(try readWav(dir.appending(path: "straddle.wav")) == [0.75, Float(32767)/32768])
    let clock = CaptureClock(origin: mach_continuous_time() + 24_000_000)
    #expect(clock.position(mach_continuous_time()) < 0)
}

// spec: recording R34 R36
@Test static func confirmedSilenceAndFinalizationAdvanceTheBoundedLiveTimeline() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let config = try captureConfig()
    let timeline = try TimelineFile(url: dir.appending(path: "live.wav"), config: config)
    try timeline.append([0.5], at: 0)
    try timeline.advanceSilence(to: 31 * sampleRate)
    #expect(timeline.live.snapshot().start == sampleRate)
    #expect(timeline.live.snapshot().samples.count == 30 * sampleRate)
    #expect(timeline.live.snapshot().samples.allSatisfy { $0 == 0 })
    try timeline.end(at: 32 * sampleRate)
    #expect(timeline.live.snapshot().start == 2 * sampleRate)
    try timeline.end(at: 1)
    #expect(timeline.live.snapshot().start == 0 && timeline.live.snapshot().samples.count == 1)
    #expect(timeline.live.snapshot().samples == [0.5])
}

// spec: recording R15 R16 R17
@Test static func sourceSpecificMappingsValidateChannelsAndBytes() throws {
    var format = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
        mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    #expect(try bufferMapping(source: .microphone, format: format, layout: [1, 2]) == [0])
    #expect(throws: CaptureRuleError.self) { try bufferMapping(source: .system, format: format, layout: [1, 2]) }
    format.mChannelsPerFrame = 2; format.mBytesPerFrame = 8; format.mBytesPerPacket = 8
    #expect(try bufferMapping(source: .system, format: format, layout: [1, 2]) == [1])
    format.mBytesPerFrame = 4
    #expect(throws: CaptureRuleError.self) { try bufferMapping(source: .system, format: format, layout: [1, 2]) }
}

// spec: recording R13 R14 R22
@Test static func recoveryTrimsAndPadsTheRealPhysicalWav() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "recovered.wav"), wav = try WavWriter(dir.appending(path: "recovered.wav"))
    try wav.append(Array(repeating: 0.25, count: 10)); try wav.end(at: 10)
    try reconcileRecordedWav(url, samples: 4)
    #expect(try readWav(url) == Array(repeating: 0.25, count: 4))
    let partial = try FileHandle(forWritingTo: url)
    try partial.seekToEnd(); try partial.write(contentsOf: Data([1])); try partial.close()
    try reconcileRecordedWav(url, samples: 8)
    #expect(try readWav(url) == Array(repeating: 0.25, count: 4) + Array(repeating: 0, count: 4))
    #expect(try Data(contentsOf: url).count == 60)
}

// spec: recording R14 R17 R22
@Test(arguments: [POSIXErrorCode.EIO, .ENOSPC])
static func recoveryFlushPropagatesStorageFailure(code: POSIXErrorCode) throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "flush.wav")
    _ = try WavWriter(url)
    var fullFlushes = 0, fallbackFlushes = 0
    #expect(throws: POSIXError(code)) {
        try reconcileRecordedWav(url, samples: 1, fullSync: { _ in
            fullFlushes += 1; errno = code.rawValue; return -1
        }, synchronize: { _ in fallbackFlushes += 1 })
    }
    #expect(fullFlushes == 1)
    #expect(fallbackFlushes == 0)
}

// spec: recording R14 R22
@Test(arguments: [POSIXErrorCode.ENOTSUP, .EINVAL, .ENOTTY])
static func recoveryFlushFallsBackOnlyWhenUnsupported(code: POSIXErrorCode) throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "flush.wav")
    _ = try WavWriter(url)
    var fullFlushes = 0, fallbackFlushes = 0
    try reconcileRecordedWav(url, samples: 1, fullSync: { _ in
        fullFlushes += 1; errno = code.rawValue; return -1
    }, synchronize: { file in fallbackFlushes += 1; try file.synchronize() })
    #expect(fullFlushes == 1 && fallbackFlushes == 1)
    #expect(try readWav(url) == [0])
}

// spec: recording R14 R17 R22
@Test static func recoveryFlushPropagatesFallbackFailure() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "flush.wav")
    _ = try WavWriter(url)
    #expect(throws: POSIXError(.EIO)) {
        try reconcileRecordedWav(url, samples: 1, fullSync: { _ in errno = ENOTSUP; return -1 },
            synchronize: { _ in throw POSIXError(.EIO) })
    }
}

// spec: recording R14 R22
@Test static func recoveryFlushSuccessSkipsFallback() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "flush.wav")
    _ = try WavWriter(url)
    var fullFlushes = 0, fallbackFlushes = 0
    try reconcileRecordedWav(url, samples: 1, fullSync: { _ in
        fullFlushes += 1; return 0
    }, synchronize: { _ in fallbackFlushes += 1 })
    #expect(fullFlushes == 1 && fallbackFlushes == 0)
}

// spec: recording R16 R25 R36
@Test static func aTimedOutOpenNeverStartsAnotherWorkerAndStopCancelsRecovery() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let data = try Data(contentsOf: checkout.appending(path: "shared/config/recording.json"))
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json["deviceAnswerMs"] = 10; json["reopenAfterMs"] = 10
    let config = try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
    let attempts = CounterForTest()
    let clock = CaptureClock()
    let session = try CaptureSession(folder: dir, clock: clock, config: config, name: "test") { _ in }
    await session.useOpening { _, _, _, _ in
        attempts.increment()
        Thread.sleep(forTimeInterval: 0.15)
        throw CaptureRuleError.invalid
    }
    #expect(await !session.start())
    #expect(attempts.value == 2)
    try await Task.sleep(for: .milliseconds(30))
    #expect(attempts.value == 2, "no repeated worker while the OS call is still blocked")
    try await session.pause(at: mach_continuous_time())
    try await session.resume()
    let click = mach_continuous_time()
    let result = try await session.stop(at: click)
    try await Task.sleep(for: .milliseconds(200))
    #expect(attempts.value == 2, "late completions after Stop do not restart devices")
    #expect(result.samples == clock.position(click))
    for source in CaptureSource.allCases { #expect(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
}
// spec: recording R16 R25
@Test static func permissionsSetBeforeStartScheduleNoRetry() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let data = try Data(contentsOf: checkout.appending(path: "shared/config/recording.json"))
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json["reopenAfterMs"] = 10
    let config = try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
    let attempts = CounterForTest()
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: config, name: "test", permitted: []) { _ in }
    await session.useOpening { _, _, _, _ in attempts.increment(); throw CaptureRuleError.invalid }
    await session.setPermissions([.microphone])
    try await Task.sleep(for: .milliseconds(100))
    #expect(attempts.value == 0, "only start opens a source; a retry follows an attempt that ended")
}
final class CounterForTest: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { lock.withLock { stored } }
    func increment() { lock.withLock { stored += 1 } }
}


// spec: recording R16 R17
@Test static func listenersFollowTheCaptureDeviceAndRegistrationRevalidates() {
    let watches = captureWatches(source: .system, device: 77, tap: 88, stream: 0)
    #expect(watches.filter { $0.selector == kAudioDeviceProcessorOverload || $0.selector == kAudioDevicePropertyIOStoppedAbnormally }.allSatisfy { $0.id == 77 })
    #expect(watches.contains { $0.id == 88 && $0.selector == kAudioTapPropertyFormat })
    #expect(throws: CaptureRuleError.self) { try validateBinding(false) }
}

final class CloseBarrier: @unchecked Sendable {
    private let condition = NSCondition()
    private var blocked = false
    private var released = false
    var entered: Bool { condition.withLock { blocked } }
    func block() {
        condition.lock(); blocked = true; condition.broadcast()
        while !released { condition.wait() }; condition.unlock()
    }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
}
static func fastConfig(deviceAnswerMs: Int = 20, lookupWatchdogMs: Int? = nil, monitorIntervalMs: Int? = nil) throws -> CaptureConfig {
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: checkout.appending(path: "shared/config/recording.json"))) as? [String: Any])
    json["deviceAnswerMs"] = deviceAnswerMs; json["reopenAfterMs"] = 10; json["probeSeconds"] = 0.01
    if let monitorIntervalMs { json["monitorIntervalMs"] = monitorIntervalMs }
    if let lookupWatchdogMs, var mac = json["mac"] as? [String: Any] { mac["lookupWatchdogMs"] = lookupWatchdogMs; json["mac"] = mac }
    return try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
}
static func syntheticHandle(_ source: CaptureSource, closing: @escaping @Sendable () -> Void = {},
                            binding: MicrophoneBinding = .followsDefault, uid: String = "synthetic") throws -> HALDevice {
    let format = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
        mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    return HALDevice(testSource: source, format: format, ring: try PacketRing(slots: 4, frames: 16, format: format, number: 1),
                     closing: closing, binding: binding, uid: uid)
}
final class RefillingRing: @unchecked Sendable {
    private let lock = NSLock()
    let ring: PacketRing
    let firstWrite = CloseBarrier()
    private var active = false
    private var writes = 0
    init(_ ring: PacketRing) { self.ring = ring }
    static func push(_ ring: PacketRing) {
        var samples = [Float](repeating: 0.5, count: 16), time = AudioTimeStamp()
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            ring.push(&list, &time)
        }
    }
    func start() { lock.withLock { active = true; Self.push(ring); Self.push(ring) } }
    func stop() { lock.withLock { active = false } }
    func refill() {
        let hold = lock.withLock {
            guard active else { return false }
            Self.push(ring); writes += 1
            return writes == 1
        }
        if hold { firstWrite.block() }
    }
}

// spec: recording R13 R16 R17
@Test static func continuouslyRefilledRingStillServesSnapshotsOtherSourceAndStop() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let mic = try syntheticHandle(.microphone), system = try syntheticHandle(.system)
    let producer = RefillingRing(mic.ring), completed = CounterForTest()
    defer { producer.stop(); producer.firstWrite.release() }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: captureConfig(), name: "test",
        makeFile: { url, config in
            try TimelineFile(url: url, config: config, write: { file, bytes in
                try file.write(contentsOf: bytes)
                if url.lastPathComponent == "mic.wav" { producer.refill() }
            })
        }) { _ in }
    await session.useOpening { source, _, _, _ in source == .microphone ? mic : system }
    try #require(await session.start())
    producer.start()
    try await until { producer.firstWrite.entered }
    RefillingRing.push(system.ring)
    // Hold a monitoring snapshot in the transition gate before queuing Stop.
    // The second snapshot makes that ordering observable without a scheduler timing assumption.
    let snapshot = Task { let value = try await session.snapshot(); completed.increment(); return value }
    let another = Task { let value = try await session.snapshot(); completed.increment(); return value }
    try await until { await session.queuedTransitionsForTest() >= 1 }
    let stopping = Task { let value = try await session.stop(at: mach_continuous_time()); completed.increment(); return value }
    try await until { await session.queuedTransitionsForTest() >= 2 }
    producer.firstWrite.release()
    try? await until { completed.value == 3 }
    #expect(completed.value == 3, "snapshots and Stop must finish within two seconds while the producer keeps refilling")
    // Release a broken implementation only after recording the deadline failure, so RED cannot hang.
    producer.stop()
    let values = try await snapshot.value
    _ = try await another.value
    let result = try await stopping.value
    #expect(values.first { $0.info.kind == .microphone }!.packets > 0)
    #expect(values.first { $0.info.kind == .system }!.packets > 0)
    #expect(result.isComplete)
}
static func until(_ predicate: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while ContinuousClock.now < deadline {
        if try await predicate() { return }; try await Task.sleep(for: .milliseconds(2))
    }
    throw CaptureRuleError.invalid
}
// spec: recording R13 R16 R36
@Test static func successfulOpenBlockedCloseSerializesPauseResumeAndStop() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let barrier = CloseBarrier(), attempts = CounterForTest(), clock = CaptureClock()
    let systemHandle = try syntheticHandle(.system)
    let session = try CaptureSession(folder: dir, clock: clock, config: fastConfig(), name: "test") { _ in }
    await session.useOpening { source, _, _, _ in
        attempts.increment()
        if source == .system { return systemHandle }
        return try syntheticHandle(source, closing: { barrier.block() })
    }
    try #require(await session.start())
    try #require(try await session.snapshot().allSatisfy(\.connected))
    let pause = Task { try await session.pause(at: mach_continuous_time()) }
    try await until { barrier.entered }
    var sample: Float = 0.5, time = AudioTimeStamp()
    withUnsafeMutablePointer(to: &sample) { p in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 4, mData: p))
        systemHandle.ring.push(&list, &time)
    }
    let resume = Task { _ = try await session.resume() }
    try await until { await session.queuedTransitionsForTest() >= 1 }
    let click = mach_continuous_time()
    let stop = Task { try await session.stop(at: click) }
    try await until { await session.queuedTransitionsForTest() >= 2 }
    try await Task.sleep(for: .milliseconds(30))
    barrier.release(); try await pause.value; try await resume.value
    let result = try await stop.value
    #expect(result.samples == clock.position(click))
    #expect(result.sources.first { $0.info.kind == .system }?.packets == 0, "both producers stop before the blocked microphone close")
    #expect(attempts.value == 2)
    for source in CaptureSource.allCases { #expect(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
    #expect(try await session.snapshot().allSatisfy { !$0.connected })
}
// spec: recording R16 R34 R36
@Test static func successfulPauseResumeKeepsGenerationAndLiveSilence() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test") { _ in }
    await session.useOpening { source, _, _, _ in try syntheticHandle(source) }
    try #require(await session.start())
    let first = try await session.snapshot()
    try await session.pause(at: mach_continuous_time())
    let before = try await session.live(.system)
    try await Task.sleep(for: .milliseconds(20))
    let during = try await session.live(.system)
    #expect(during.start + during.samples.count > before.start + before.samples.count)
    try await session.resume()
    try await until { try await session.snapshot().allSatisfy(\.connected) }
    let second = try await session.snapshot()
    #expect(zip(first, second).allSatisfy { $0.generation < $1.generation })
    let result = try await session.stop(at: mach_continuous_time())
    let final = try await session.live(.system)
    #expect(final.start + final.samples.count == result.samples)
}
// spec: recording R16
@Test static func staleHandleDetachCannotDetachItsReplacement() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let writer = try CaptureWriter(folder: dir, clock: CaptureClock(), config: captureConfig()); writer.start()
    let old = try syntheticHandle(.microphone), replacement = try syntheticHandle(.microphone)
    try await writer.attach(old, generation: 1); try await writer.detach(old)
    try await writer.attach(replacement, generation: 2); try await writer.detach(old)
    #expect(try await writer.snapshot(now: mach_continuous_time()).first { $0.info.kind == .microphone }?.generation == 2)
    #expect(try await writer.snapshot(now: mach_continuous_time()).first { $0.info.kind == .microphone }?.connected == true)
    _ = try await writer.finish(at: 0); await writer.halt()
}
// spec: recording R15 R17
@Test static func callbackRejectsWrongChannelsAndPartialSampleBytes() throws {
    let handle = try syntheticHandle(.microphone); handle.ring.enable(true)
    var time = AudioTimeStamp(), sample: Float = 1
    withUnsafeMutablePointer(to: &sample) { p in
        var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4, mData: p))
        handle.ring.push(&input, &time); #expect(handle.ring.takeFlags() == 2)
        input.mBuffers.mNumberChannels = 1; input.mBuffers.mDataByteSize = 3
        handle.ring.push(&input, &time); #expect(handle.ring.takeFlags() == 2)
        input.mBuffers.mDataByteSize = 17 * 4
        handle.ring.push(&input, &time); #expect(handle.ring.takeFlags() == 1)
    }
    #expect(!handle.ring.pop { _, _, _ in Issue.record("invalid buffer published") })
}

// spec: recording R15 R16
@Test static func defaultChangeDuringOpenRejectsTheOldBindingAndRetries() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let barrier = CloseBarrier(), attempts = CounterForTest(), closed = CounterForTest()
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test", permitted: [.system]) { _ in }
    await session.useOpening { source, _, _, _ in
        attempts.increment()
        if attempts.value == 1 { barrier.block() }
        return try syntheticHandle(source, closing: { closed.increment() })
    }
    let opening = Task { await session.start() }
    try await until { barrier.entered }
    try await session.defaultChangedForTest()
    barrier.release()
    #expect(await !opening.value)
    try await until { try await session.snapshot().contains { $0.info.kind == .system && $0.connected } }
    #expect(attempts.value == 2 && closed.value == 1)
    _ = try await session.stop(at: mach_continuous_time())
}

// spec: recording R15 R16
@Test static func defaultOutputChangeKeepsTheMicrophoneGenerationOpen() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let microphoneOpens = CounterForTest(), microphoneCloses = CounterForTest()
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test") { _ in }
    await session.useOpening { source, _, _, _ in
        if source == .microphone {
            microphoneOpens.increment()
            return try syntheticHandle(source, closing: { microphoneCloses.increment() })
        }
        return try syntheticHandle(source)
    }
    try #require(await session.start())
    let before = try await session.snapshot()
    let microphone = try #require(before.first { $0.info.kind == .microphone })
    let system = try #require(before.first { $0.info.kind == .system })
    try await session.defaultChangedForTest()
    try await until {
        try await session.snapshot().contains { $0.info.kind == .system && $0.connected && $0.generation > system.generation }
    }
    let after = try #require(try await session.snapshot().first { $0.info.kind == .microphone })
    #expect(after.connected && after.generation == microphone.generation)
    #expect(microphoneOpens.value == 1 && microphoneCloses.value == 0)
    #expect(!after.info.warnings.contains(.disconnected))
    _ = try await session.stop(at: mach_continuous_time())
}

// spec: recording R16 R17
@Test(arguments: [false, true]) static func formatChangeRetiresQueuedPackets(sameWidthPCM: Bool) async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let writer = try CaptureWriter(folder: dir, clock: CaptureClock(), config: captureConfig()); writer.start()
    let handle = try syntheticHandle(.microphone)
    try await writer.attach(handle, generation: 1); try handle.start()
    func push(_ bytes: UInt32) {
        var bytes = bytes, time = AudioTimeStamp()
        withUnsafeMutablePointer(to: &bytes) { pointer in
            var list = AudioBufferList(mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 4, mData: pointer))
            handle.ring.push(&list, &time)
        }
    }
    push(Float(0.25).bitPattern)
    try await until { try await writer.snapshot(now: mach_continuous_time()).first?.packets == 1 }
    var changed = handle.format
    if sameWidthPCM { changed.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked }
    else { changed.mSampleRate *= 3 }
    #expect(!sameFormat(handle.format, changed))
    // The old callback layout cannot distinguish these formats: the property notification must retire it.
    var address = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyVirtualFormat,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    _ = DeliaAudioRTChanged(0, 1, &address, UnsafeMutableRawPointer(DeliaRTRingFlags(handle.ring.raw)))
    push(sameWidthPCM ? UInt32(0x3f000000) : Float(0.75).bitPattern)
    try await until { try await writer.snapshot(now: mach_continuous_time()).first?.requiresReopen == true }
    try await writer.detach(handle)
    let result = try await writer.finish(at: sampleRate); await writer.halt()
    let mic = try #require(result.sources.first { $0.info.kind == .microphone })
    #expect(mic.packets == 1, "ambiguous bytes must never reach the retired converter")
    #expect(!mic.connected)
    #expect(try readWav(dir.appending(path: "mic.wav")).allSatisfy { $0 <= 0.25 })
}

final class FailingHAL: @unchecked Sendable {
    private let lock = NSLock()
    private var failing: HALCleanupFailure.Operation?
    private var history: [HALCleanupFailure.Operation] = []
    init(_ operation: HALCleanupFailure.Operation) { failing = operation }
    func allowCleanup() { lock.withLock { failing = nil } }
    func invoke(_ operation: HALCleanupFailure.Operation) -> OSStatus {
        lock.withLock { history.append(operation); return failing == operation ? -777 : noErr }
    }
    func count(_ operation: HALCleanupFailure.Operation) -> Int { lock.withLock { history.filter { $0 == operation }.count } }
    var calls: HALCalls {
        HALCalls(stop: { _, _ in self.invoke(.stop) }, destroyIOProc: { _, _ in self.invoke(.destroyIOProc) },
            destroyAggregate: { _ in self.invoke(.destroyAggregate) }, destroyTap: { _ in self.invoke(.destroyTap) },
            addListener: { _, _, _, _ in noErr }, removeListener: { _, _, _, _ in self.invoke(.removeListener) })
    }
}
// spec: recording R16 R17 R36
@Test(arguments: [HALCleanupFailure.Operation.stop, .destroyIOProc, .destroyAggregate, .destroyTap, .removeListener])
static func failedHALCleanupKeepsTheSourceLease(operation: HALCleanupFailure.Operation) throws {
    let fake = FailingHAL(operation), gate = SourceOpenGate()
    let prototype = try syntheticHandle(.system)
    var lease: SourceOpenGate.Lease? = gate.claim(.system)
    try #require(lease != nil)
    let handle = try lease!.open {
        HALDevice(testSource: .system, format: prototype.format, ring: prototype.ring, calls: fake.calls,
            device: 77, tap: 88, proc: unsafeBitCast(UInt(1), to: AudioDeviceIOProcID.self))
    }
    lease = nil
    try handle.resources.listeners.add(77, kAudioDevicePropertyNominalSampleRate, flags: DeliaRTRingFlags(handle.ring.raw))
    let failures = handle.close()
    #expect(failures.map(\.operation) == [operation])
    #expect(failures.map(\.status) == [-777])
    #expect(gate.claim(.system) == nil, "the failed cleanup must keep source exclusion")
    fake.allowCleanup()
    #expect(handle.close().isEmpty)
    #expect(fake.count(operation) == 2, "the failed operation must be retried")
    #expect(gate.claim(.system) != nil)
}
// spec: recording R16 R17 R36
@Test static func failedHALListenerRemovalRetainsItsRegistration() throws {
    let fake = FailingHAL(.removeListener)
    let listeners = HALListeners(calls: fake.calls)
    try listeners.add(77, kAudioDevicePropertyNominalSampleRate)
    #expect(listeners.remove().map(\.status) == [-777])
    // A still-registered C callback must keep a valid context until the next successful remove.
    var address = AudioObjectPropertyAddress()
    _ = DeliaAudioRTChanged(77, 1, &address, UnsafeMutableRawPointer(listeners.flags))
    #expect(listeners.takeFlags() == 4)
    fake.allowCleanup()
    #expect(listeners.remove().isEmpty)
    #expect(fake.count(.removeListener) == 2)
}

// spec: recording R16 R17 R36
@Test static func stopReportsHALCleanupFailureAndRetriesIt() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let fake = FailingHAL(.destroyTap), gate = SourceOpenGate()
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test", permitted: [.system]) { _ in }
    await session.useOpening(gate: gate) { source, _, _, _ in
        let prototype = try syntheticHandle(source)
        return HALDevice(testSource: source, format: prototype.format, ring: prototype.ring, calls: fake.calls, tap: 88)
    }
    try #require(await session.start())
    let result = try await session.stop(at: mach_continuous_time())
    #expect(result.cleanupFailures.map(\.status) == [-777])
    #expect(gate.claim(.system) == nil)
    fake.allowCleanup()
    let retried = try await session.stop(at: mach_continuous_time())
    #expect(retried.cleanupFailures.isEmpty)
    #expect(fake.count(.destroyTap) == 2)
    #expect(gate.claim(.system) != nil)
}

// spec: recording R16 R36
@Test static func failedResumeListenerInstallationCanBeRetried() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let additions = CounterForTest(), openings = CounterForTest()
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test") { _ in }
    await session.useOpening { source, _, _, _ in openings.increment(); return try syntheticHandle(source) }
    var calls = HALCalls()
    calls.addListener = { _, _, _, _ in additions.increment(); return additions.value == 3 ? -778 : noErr }
    calls.removeListener = { _, _, _, _ in noErr }
    await session.useDefaultListeners(calls)
    try #require(await session.start()); try await session.pause(at: mach_continuous_time())
    do { try await session.resume(); Issue.record("Resume must propagate the failed listener installation") }
    catch let error as HALFailure { #expect(error.status == -778) }
    #expect(openings.value == 2)
    try await session.resume()
    // A finite wait gives a clean failure instead of hanging when the paused state was lost.
    for _ in 0..<100 {
        if try await session.snapshot().allSatisfy(\.connected) { break }
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(try await session.snapshot().allSatisfy(\.connected))
    #expect(openings.value == 4)
    _ = try await session.stop(at: mach_continuous_time())
}

actor EnrollmentBarrier {
    private var continuation: CheckedContinuation<Void, Never>?
    var entered: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}
// spec: recording R16 R25 R36
@Test static func suspendedEnrollmentDoesNotBlockOpenTimeoutOrStop() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let enrollment = EnrollmentBarrier(), started = CounterForTest(), stopped = CounterForTest(), closed = CounterForTest()
    let gate = SourceOpenGate(), handle = try syntheticHandle(.system, closing: { closed.increment() })
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test", permitted: [.system],
        participating: { _ in await enrollment.wait() }) { _ in }
    await session.useOpening(gate: gate) { _, _, _, _ in handle }
    let start = Task { let result = await session.start(); started.increment(); return result }
    try await until { await enrollment.entered }
    // Wait for each event under a bounded deadline while enrollment remains suspended.
    try await until { started.value == 1 }
    #expect(started.value == 1, "open deadline must fire while enrollment is suspended")
    let stop = Task { let result = try await session.stop(at: mach_continuous_time()); stopped.increment(); return result }
    try await until { stopped.value == 1 }
    #expect(stopped.value == 1, "Stop must finish while enrollment is still suspended")
    #expect(gate.claim(.system) == nil)
    await enrollment.release()
    #expect(await !start.value)
    _ = try await stop.value
    try await until { closed.value == 1 }
    #expect(throws: CaptureRuleError.self) { try handle.start() }
    #expect(try await session.snapshot().allSatisfy { !$0.connected && $0.packets == 0 })
    #expect(gate.claim(.system) != nil)
}

final class FinalizationFailureForTest: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = true
    var fails: Bool { lock.withLock { failing } }
    func recover() { lock.withLock { failing = false } }
}
// spec: recording R13 R14 R17 R36
@Test(arguments: [false, true]) static func incompleteFinalizationRetainsTheOriginalStopTarget(failPadding: Bool) async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let failure = FinalizationFailureForTest(), clock = CaptureClock(), closed = CounterForTest()
    let session = try CaptureSession(folder: dir, clock: clock, config: fastConfig(), name: "test", makeFile: { url, config in
        try TimelineFile(url: url, config: config, write: { file, data in
            if failPadding && failure.fails && url.lastPathComponent == "mic.wav" { throw POSIXError(.ENOSPC) }
            try file.write(contentsOf: data)
        }, truncate: { file, size in
            if !failPadding && failure.fails && url.lastPathComponent == "mic.wav" { throw POSIXError(.EIO) }
            try file.truncate(atOffset: size)
        })
    }) { _ in }
    await session.useOpening { source, _, _, _ in try syntheticHandle(source, closing: { closed.increment() }) }
    // Padding failure can also reject mic attachment; the system source still starts and must close.
    _ = await session.start()
    try await Task.sleep(for: .milliseconds(10))
    let click = mach_continuous_time(), target = max(0, clock.position(click))
    let result = try await session.stop(at: click)
    #expect(result.finalization == .incomplete([.microphone]))
    #expect(closed.value >= 2)
    #expect(result.samples == target)
    #expect(result.sources.first { $0.info.kind == .microphone }?.info.warnings.contains(.writeFailed) == true)
    let stillIncomplete = try await session.stop(at: mach_continuous_time())
    #expect(stillIncomplete.finalization == .incomplete([.microphone]), "Stop must not cache a false success")
    #expect(stillIncomplete.samples == target)
    failure.recover()
    let recovered = try await session.stop(at: mach_continuous_time())
    #expect(recovered.finalization == .complete)
    #expect(recovered.samples == target, "recovery uses the first Stop click, never a later retry")
    for source in CaptureSource.allCases {
        #expect(try recordedSampleCount(dir.appending(path: source.file)) == target)
        let tail = try await session.live(source)
        #expect(tail.start + tail.samples.count == target)
    }
}

// spec: recording R16 R17
@Test static func failedCleanupOutlivesTheLastSwiftHandle() throws {
    let fake = FailingHAL(.removeListener), gate = SourceOpenGate()
    var lease: SourceOpenGate.Lease? = gate.claim(.system)
    var handle: HALDevice? = try lease!.open {
        let prototype = try syntheticHandle(.system)
        let handle = HALDevice(testSource: .system, format: prototype.format, ring: prototype.ring, calls: fake.calls,
            device: 77, tap: 88, proc: unsafeBitCast(UInt(1), to: AudioDeviceIOProcID.self))
        try handle.resources.listeners.add(77, kAudioDevicePropertyNominalSampleRate, flags: DeliaRTRingFlags(handle.ring.raw))
        return handle
    }
    lease = nil
    weak let ring = handle!.ring
    weak let resources = handle!.resources
    let id = ObjectIdentifier(handle!.resources)
    let context = UnsafeMutableRawPointer(DeliaRTRingFlags(handle!.ring.raw))
    handle = nil // deinit attempts cleanup, which fails to remove the C callback.
    #expect(ring != nil && resources != nil)
    #expect(gate.claim(.system) == nil)
    if ring != nil {
        var address = AudioObjectPropertyAddress()
        _ = DeliaAudioRTChanged(77, 1, &address, context)
        #expect(ring?.takeFlags() == 4)
    }
    fake.allowCleanup()
    #expect(HALCleanupRetainer.shared.retry(id).isEmpty)
    #expect(ring == nil && resources == nil)
    #expect(gate.claim(.system) != nil)
}
// spec: recording R16 R36
@Test static func resumeWithoutAnOpenedSourceKeepsPauseForRetry() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let openings = CounterForTest()
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test", permitted: [.system]) { _ in }
    await session.useOpening { source, _, _, _ in
        openings.increment()
        if openings.value == 2 { throw HALFailure(status: -778) }
        return try syntheticHandle(source)
    }
    try #require(await session.start()); try await session.pause(at: mach_continuous_time())
    #expect(try await !session.resume())
    #expect(try await session.snapshot().allSatisfy { !$0.connected })
    #expect(try await session.resume())
    #expect(openings.value == 3)
    _ = try await session.stop(at: mach_continuous_time())
}

// spec: recording R16 R36
@Test static func pauseDuringResumeDiscardsBlockedOpens() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let barriers = [CaptureSource.microphone: CloseBarrier(), .system: CloseBarrier()]
    defer { for barrier in barriers.values { barrier.release() } }
    let attempts = CounterForTest(), closed = CounterForTest()
    let handles = try Dictionary(uniqueKeysWithValues: CaptureSource.allCases.map { source in
        (source, try syntheticHandle(source, closing: { closed.increment() }))
    })
    // Use the normal open deadline: only the barriers, not a short timeout, order this interleaving.
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: captureConfig(), name: "test") { _ in }
    await session.useOpening { source, _, _, _ in
        attempts.increment()
        if attempts.value <= 2 { return try syntheticHandle(source) }
        barriers[source]!.block()
        return handles[source]!
    }
    try #require(await session.start())
    try await session.pause(at: mach_continuous_time())
    let resume = Task { try await session.resume() }
    try await until { barriers.values.allSatisfy(\.entered) }
    try await session.pause(at: mach_continuous_time())
    for barrier in barriers.values { barrier.release() }
    #expect(try await !resume.value, "a later Pause must invalidate the pending Resume")
    try await until {
        if closed.value == 2 { return true }
        return try await session.snapshot().allSatisfy(\.connected)
    }
    #expect(closed.value == 2, "late opens must be discarded while paused")
    for handle in handles.values {
        var sample: Float = 0.5, time = AudioTimeStamp()
        withUnsafeMutablePointer(to: &sample) { pointer in
            var list = AudioBufferList(mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 4, mData: pointer))
            handle.ring.push(&list, &time)
        }
    }
    _ = try await session.snapshot() // Give the writer a drain cycle before observing the counters.
    #expect(try await session.snapshot().allSatisfy { !$0.connected && $0.packets == 0 })
    let result = try await session.stop(at: mach_continuous_time())
    #expect(result.isComplete)
    #expect(attempts.value == 4)
    for source in CaptureSource.allCases {
        #expect(try readWav(dir.appending(path: source.file)).allSatisfy { $0 == 0 })
    }
}

// spec: recording R13 R14 R17 R34 R36
@Test(arguments: [false, true]) static func failedTailReadOnRetryKeepsFinalizationIncomplete(shortRead: Bool) async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let failure = FinalizationFailureForTest(), clock = CaptureClock()
    let session = try CaptureSession(folder: dir, clock: clock, config: captureConfig(), name: "test", permitted: [],
        makeFile: { url, config in
            let file = try TimelineFile(url: url, config: config, truncate: { handle, size in
                if failure.fails && url.lastPathComponent == "mic.wav" { throw POSIXError(.EIO) }
                try handle.truncate(atOffset: size)
            })
            if url.lastPathComponent == "mic.wav" { try file.append(Array(repeating: 0.5, count: 2 * sampleRate), at: 0) }
            return file
        }) { _ in }
    let click = clock.origin + UInt64(1e9 / clock.nanosPerTick), target = clock.position(click)
    let first = try await session.stop(at: click)
    #expect(first.finalization == .incomplete([.microphone]))
    let original = try await session.live(.microphone)
    #expect(original.samples == Array(repeating: 0.5, count: 2 * sampleRate))
    failure.recover()
    let url = dir.appending(path: "mic.wav"), retained = dir.appending(path: "retained.wav")
    // The writer still has its open descriptor; only rebuilding the tail through the path fails.
    try FileManager.default.moveItem(at: url, to: retained)
    if shortRead {
        let short = try WavWriter(url)
        try short.append(Array(repeating: 0.25, count: target / 2)); try short.end(at: target / 2)
    }
    for _ in 0..<2 {
        let retry = try await session.stop(at: click + 1)
        #expect(retry.finalization == .incomplete([.microphone]), "a failed tail rebuild must remain retryable")
        #expect(!retry.isComplete && retry.samples == target)
        let tail = try await session.live(.microphone)
        #expect(tail.start == original.start && tail.samples == original.samples, "keep the previous tail until the full read succeeds")
    }
    if shortRead { try FileManager.default.removeItem(at: url) }
    try FileManager.default.moveItem(at: retained, to: url)
    let recovered = try await session.stop(at: click + 2)
    #expect(recovered.isComplete && recovered.samples == target)
    let tail = try await session.live(.microphone)
    #expect(tail.start + tail.samples.count == target)
    #expect(tail.samples == Array(repeating: 0.5, count: target))
    #expect(tail.samples == (try readWav(url)))
}

// spec: recording R36
@Test static func resumeWithEveryPermissionRevokedStaysPaused() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test", permitted: [.microphone]) { _ in }
    await session.useOpening { source, _, _, _ in try syntheticHandle(source) }
    try #require(await session.start()); try await session.pause(at: mach_continuous_time())
    await session.setPermissions([])
    #expect(try await !session.resume(), "no source may reopen, so Resume must not report success")
    #expect(try await session.snapshot().allSatisfy { !$0.connected })
    await session.setPermissions([.microphone])
    #expect(try await session.resume())
    _ = try await session.stop(at: mach_continuous_time())
}

// spec: recording R13 R34 R36
@Test(arguments: [false, true]) static func pauseAndStopEndTheWavAndLiveTailAtThePauseClick(stopFirst: Bool) async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let clock = CaptureClock(), mic = try syntheticHandle(.microphone)
    // The normal open deadline: the reopen after the flushed Pause must not race fastConfig's 20 ms under a loaded suite.
    let session = try CaptureSession(folder: dir, clock: clock, config: captureConfig(), name: "test", permitted: [.microphone]) { _ in }
    let opens = CounterForTest()
    await session.useOpening { source, _, _, _ in opens.increment(); return opens.value == 1 ? mic : try syntheticHandle(source) }
    try #require(await session.start())
    func push(_ value: Float) {
        var samples = [Float](repeating: value, count: 16), time = AudioTimeStamp()
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            mic.ring.push(&list, &time)
        }
    }
    func packets() async throws -> Int { try await session.snapshot().first { $0.info.kind == .microphone }!.packets }
    push(0.5); try await until { try await packets() >= 1 }
    // Longer than alignToleranceMs, so the next packet is placed by its own time, after the click, not joined to this one.
    try await Task.sleep(for: .milliseconds(50))
    let click = mach_continuous_time()
    push(0.25); try await until { try await packets() >= 2 } // delivered after the click, before the devices close
    let url = dir.appending(path: CaptureSource.microphone.file)
    if stopFirst {
        let result = try await session.stop(at: mach_continuous_time(), pausedAt: click)
        #expect(result.isComplete && result.samples > clock.position(click))
        #expect(try recordedSampleCount(url) == result.samples)
    } else {
        try await session.pause(at: click)
        #expect(try recordedSampleCount(url) == clock.position(click), "the WAV ends at the click, flushed")
    }
    let wav = try readWav(url), live = try await session.live(.microphone).samples
    #expect(wav.filter { $0 != 0 }.count == 16 && !wav.contains(0.25))
    #expect(live.filter { $0 != 0 }.count == 16 && !live.contains(0.25))
    if !stopFirst {
        #expect(try await session.resume(), "Resume after the trimmed Pause reopens on the same timeline")
        let result = try await session.stop(at: mach_continuous_time())
        #expect(result.isComplete)
        #expect(try readWav(url).filter { $0 != 0 }.count == 16)
    }
}

/// Fails the microphone WAV's truncation while `on` is set.
final class FailingTruncation: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var on: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

// spec: recording R13 R34 R36
@Test(arguments: [false, true]) static func aFailedPauseCutIsKeptAndBlocksResumeAndFinalizationUntilRepaired(resumeRepairs: Bool) async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let clock = CaptureClock(), mic = try syntheticHandle(.microphone), opens = CounterForTest(), failing = FailingTruncation()
    let session = try CaptureSession(folder: dir, clock: clock, config: captureConfig(), name: "test", permitted: [.microphone],
        makeFile: { url, config in
            try TimelineFile(url: url, config: config, truncate: { file, offset in
                if failing.on && url.lastPathComponent == CaptureSource.microphone.file { throw POSIXError(.EIO) }
                try file.truncate(atOffset: offset)
            })
        }) { _ in }
    await session.useOpening { source, _, _, _ in opens.increment(); return opens.value == 1 ? mic : try syntheticHandle(source) }
    try #require(await session.start())
    func push(_ value: Float) {
        var samples = [Float](repeating: value, count: 16), time = AudioTimeStamp()
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            mic.ring.push(&list, &time)
        }
    }
    func packets() async throws -> Int { try await session.snapshot().first { $0.info.kind == .microphone }!.packets }
    push(0.5); try await until { try await packets() >= 1 }
    try await Task.sleep(for: .milliseconds(50)) // longer than alignToleranceMs
    let click = mach_continuous_time()
    push(0.25); try await until { try await packets() >= 2 }
    let url = dir.appending(path: CaptureSource.microphone.file)
    failing.on = true
    await #expect(throws: POSIXError.self, "a failed cut is reported") { try await session.pause(at: click) }
    #expect(try readWav(url).contains(0.25), "the failed cut left the audio after the click")
    await #expect(throws: POSIXError.self, "Resume is refused while the cut fails") { try await session.resume() }
    #expect(opens.value == 1, "no device reopens before the cut is repaired")
    if resumeRepairs {
        failing.on = false
        #expect(try await session.resume(), "Resume repairs the cut, then reopens")
        let wav = try readWav(url), live = try await session.live(.microphone).samples
        #expect(wav.filter { $0 != 0 }.count == 16 && !wav.contains(0.25))
        #expect(live.filter { $0 != 0 }.count == 16 && !live.contains(0.25))
        #expect(try await session.stop(at: mach_continuous_time()).isComplete)
    } else {
        let first = try await session.stop(at: mach_continuous_time())
        #expect(!first.isComplete, "a cut still failing never finishes complete")
        failing.on = false
        let second = try await session.stop(at: mach_continuous_time())
        #expect(second.isComplete && second.samples == first.samples)
        let wav = try readWav(url), live = try await session.live(.microphone).samples
        #expect(wav.filter { $0 != 0 }.count == 16 && !wav.contains(0.25) && wav.count == second.samples)
        #expect(live.filter { $0 != 0 }.count == 16 && !live.contains(0.25))
    }
}


// spec: recording R41
@Test static func aChosenMicrophoneIsBoundWhileConnectedAndTheDefaultStandsInWhileMissing() {
    let devices: [String: AudioObjectID] = ["usb": 41]
    func find(_ uid: String) -> AudioObjectID? { devices[uid] }
    #expect(microphoneBinding(preferred: nil, defaultDevice: 7, find: find) == (7, .followsDefault))
    #expect(microphoneBinding(preferred: "usb", defaultDevice: 7, find: find) == (41, .preferred))
    #expect(microphoneBinding(preferred: "airpods", defaultDevice: 7, find: find) == (7, .fallback))
}
final class OpeningsForTest: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String?] = []
    private var connected: Set<String> = []
    var preferred: [String?] { lock.withLock { stored } }
    func record(_ uid: String?) { lock.withLock { stored.append(uid) } }
    func connect(_ uid: String) { lock.withLock { _ = connected.insert(uid) } }
    func present(_ uid: String) -> Bool { lock.withLock { connected.contains(uid) } }
}
// The chosen microphone through a fake HAL: missing at Record, so the default stands in; it comes back during the
// recording and takes over; another choice takes over at once and ignores a change of the default input; a choice made
// while paused waits for Resume; a change of the device list that brings nothing back reopens nothing; the timeline
// goes on throughout.
// spec: recording R41
@Test static func aChosenMicrophoneFallsBackTakesOverWhenItComesBackAndSwitchesAtOnceOrAtResume() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let openings = OpeningsForTest()
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test") { _ in }
    await session.useMicrophoneOpening(present: { openings.present($0) }) { source, _, _, _, preferred in
        guard source == .microphone else { return try syntheticHandle(source) }
        openings.record(preferred)
        let binding: MicrophoneBinding = preferred == nil ? .followsDefault : openings.present(preferred!) ? .preferred : .fallback
        return try syntheticHandle(source, binding: binding, uid: binding == .preferred ? preferred! : "default")
    }
    func microphone() async throws -> SourceSnapshot { try #require(try await session.snapshot().first { $0.info.kind == .microphone }) }
    try await session.setPreferredMicrophone(uid: "airpods")
    try #require(await session.start())
    #expect(openings.preferred == ["airpods"])
    let first = try await microphone()
    #expect(first.connected && first.fallback && first.deviceUID == "default") // the device actually capturing
    try await session.deviceListChangedForTest() // a list change that brings nothing back
    #expect(openings.preferred == ["airpods"])
    openings.connect("airpods")
    try await session.deviceListChangedForTest()
    try await until { let mic = try await microphone(); return openings.preferred.count == 2 && mic.connected }
    let returned = try await microphone()
    #expect(!returned.fallback && returned.deviceUID == "airpods" && !returned.info.warnings.contains(.disconnected))
    try await session.deviceListChangedForTest() // bound to the choice: nothing reopens
    openings.connect("usb")
    try await session.setPreferredMicrophone(uid: "usb")
    try await until { let mic = try await microphone(); return openings.preferred == ["airpods", "airpods", "usb"] && mic.connected }
    let chosen = try await microphone()
    try await session.defaultChangedForTest(source: .microphone) // a chosen microphone does not follow the default
    let after = try await microphone()
    #expect(after.connected && after.generation == chosen.generation && openings.preferred.count == 3)
    try await session.pause(at: mach_continuous_time())
    try await session.setPreferredMicrophone(uid: nil)
    #expect(openings.preferred.count == 3)
    #expect(try await session.resume())
    #expect(openings.preferred == ["airpods", "airpods", "usb", nil])
    let result = try await session.stop(at: mach_continuous_time())
    let recorded = try recordedSampleCount(dir.appending(path: CaptureSource.microphone.file))
    #expect(result.isComplete && recorded == result.samples)
}
// The setup microphone test opens the chosen microphone too.
// spec: recording R41
@Test static func theMicrophoneProbeOpensTheChosenMicrophone() async throws {
    let openings = OpeningsForTest(), probes = PermissionProbes()
    await probes.useMicrophoneOpening { source, _, _, _, preferred in openings.record(preferred); return try syntheticHandle(source) }
    _ = await probes.run(.microphone, config: try fastConfig(), name: "test", preferred: "usb")
    #expect(openings.preferred == ["usb"])
}

// A chosen microphone that comes back while its stand-in is still opening takes over once that open ends: the device
// list's change was spent while the open ran, so a stand-in never stays on the wrong microphone.
// spec: recording R41
@Test static func aChosenMicrophoneThatComesBackWhileItsStandInOpensTakesOverAfterwards() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let openings = OpeningsForTest(), slow = CloseBarrier()
    defer { slow.release() }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(deviceAnswerMs: 2000), name: "test") { _ in }
    await session.useMicrophoneOpening(present: { openings.present($0) }) { source, _, _, _, preferred in
        guard source == .microphone else { return try syntheticHandle(source) }
        let binding: MicrophoneBinding = preferred.map { openings.present($0) } == true ? .preferred : .fallback
        openings.record(preferred)
        if openings.preferred.count == 1 { slow.block() } // the stand-in's open is slow
        return try syntheticHandle(source, binding: binding)
    }
    func microphone() async throws -> SourceSnapshot { try #require(try await session.snapshot().first { $0.info.kind == .microphone }) }
    try await session.setPreferredMicrophone(uid: "airpods")
    let started = Task { await session.start() }
    try await until { slow.entered }
    openings.connect("airpods")
    try await session.deviceListChangedForTest() // the microphone is still opening
    slow.release()
    #expect(await started.value)
    try await until { let mic = try await microphone(); return openings.preferred == ["airpods", "airpods"] && mic.connected && !mic.fallback }
    _ = try await session.stop(at: mach_continuous_time())
}
// The HAL lookup of a returning microphone never holds Pause or Stop: it runs outside the transition gate, within the
// open deadline, and changes nothing once the recording has moved on.
// spec: recording R16 R36 R41
@Test static func aStalledLookupOfTheChosenMicrophoneNeverHoldsPauseOrStop() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let stall = CloseBarrier(), lookups = CounterForTest(), paused = CounterForTest()
    defer { stall.release() }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(deviceAnswerMs: 2000), name: "test") { _ in }
    await session.useMicrophoneOpening(present: { _ in lookups.increment(); stall.block(); return true }) { source, _, _, _, preferred in
        try syntheticHandle(source, binding: source == .microphone && preferred != nil ? .fallback : .followsDefault)
    }
    try await session.setPreferredMicrophone(uid: "airpods")
    #expect(await session.start())
    let changed = Task { try await session.deviceListChangedForTest() }
    try await until { lookups.value >= 1 }
    let pause = Task { try await session.pause(at: mach_continuous_time()); paused.increment() }
    try await until { paused.value == 1 }
    let result = try await session.stop(at: mach_continuous_time())
    #expect(result.isComplete && stall.entered)
    stall.release()
    _ = try? await changed.value; try await pause.value
}

// A lookup slower than the open deadline is still acted on when it answers: the chosen microphone takes over.
// spec: recording R41
@Test static func aSlowLookupOfTheChosenMicrophoneStillHandsOverWhenItAnswers() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let openings = OpeningsForTest(), slow = CloseBarrier()
    defer { slow.release() }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test") { _ in }
    await session.useMicrophoneOpening(present: { uid in slow.block(); return openings.present(uid) }) { source, _, _, _, preferred in
        guard source == .microphone else { return try syntheticHandle(source) }
        let binding: MicrophoneBinding = preferred.map { openings.present($0) } == true ? .preferred : .fallback
        openings.record(preferred)
        return try syntheticHandle(source, binding: binding, uid: binding == .preferred ? preferred! : "default")
    }
    func microphone() async throws -> SourceSnapshot { try #require(try await session.snapshot().first { $0.info.kind == .microphone }) }
    try await session.setPreferredMicrophone(uid: "airpods")
    #expect(await session.start()) // the stand-in opens, and its lookup is slow
    try await until { slow.entered }
    openings.connect("airpods")
    try await Task.sleep(for: .milliseconds(100)) // well past the 20 ms open deadline
    slow.release()
    try await until { let mic = try await microphone(); return mic.connected && !mic.fallback && mic.deviceUID == "airpods" }
    _ = try await session.stop(at: mach_continuous_time())
}
// One presence worker at a time: a burst of device-list changes while a lookup is stalled starts no other, and is
// looked at once more after that lookup returns.
// spec: recording R41
@Test static func aBurstOfDeviceListChangesDuringAStalledLookupStartsOneWorker() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let lookups = CounterForTest(), stall = CloseBarrier()
    defer { stall.release() }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test") { _ in }
    await session.useMicrophoneOpening(present: { _ in lookups.increment(); stall.block(); return false }) { source, _, _, _, preferred in
        try syntheticHandle(source, binding: source == .microphone && preferred != nil ? .fallback : .followsDefault)
    }
    try await session.setPreferredMicrophone(uid: "airpods")
    #expect(await session.start())
    try await until { lookups.value == 1 } // the stand-in's own lookup, stalled
    for _ in 0..<5 { try await session.deviceListChangedForTest() }
    try await Task.sleep(for: .milliseconds(50))
    #expect(lookups.value == 1)
    stall.release()
    try await until { lookups.value == 2 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(lookups.value == 2)
    _ = try await session.stop(at: mach_continuous_time())
}

final class StalledReportsForTest: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool?
    var last: Bool? { lock.withLock { stored } }
    func record(_ value: Bool) { lock.withLock { stored = value } }
}
// A lookup past `mac.lookupWatchdogMs` is reported in the status (the window says Delia can't check the microphone);
// its worker stays reserved. Either a Retry's fresh lookup or the stalled lookup's own late answer hands over, and the
// report clears.
// spec: recording R41
@Test(arguments: [false, true]) static func aLookupPastItsWatchdogIsReportedAndRecoversByRetryOrItsLateAnswer(retry: Bool) async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let openings = OpeningsForTest(), stall = CloseBarrier(), lookups = CounterForTest(), reported = StalledReportsForTest()
    defer { stall.release() }
    let config = try fastConfig(lookupWatchdogMs: 30, monitorIntervalMs: 10)
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: config, name: "test") { reported.record($0.lookupStalled) }
    await session.useMicrophoneOpening(present: { uid in
        let first = lookups.value == 0
        lookups.increment()
        if first { stall.block() } // the first lookup hangs
        return openings.present(uid)
    }) { source, _, _, _, preferred in
        guard source == .microphone else { return try syntheticHandle(source) }
        let binding: MicrophoneBinding = preferred.map { openings.present($0) } == true ? .preferred : .fallback
        openings.record(preferred)
        return try syntheticHandle(source, binding: binding, uid: binding == .preferred ? preferred! : "default")
    }
    func microphone() async throws -> SourceSnapshot { try #require(try await session.snapshot().first { $0.info.kind == .microphone }) }
    try await session.setPreferredMicrophone(uid: "airpods")
    #expect(await session.start())
    try await until { stall.entered }
    try await until { reported.last == true } // past the watchdog
    openings.connect("airpods")
    if retry { try await session.rewatchMicrophone() } else { stall.release() }
    try await until { let mic = try await microphone(); return mic.connected && !mic.fallback && mic.deviceUID == "airpods" }
    try await until { reported.last == false }
    #expect(lookups.value == (retry ? 2 : 1))
    stall.release()
    _ = try await session.stop(at: mach_continuous_time())
}

// MARK: What a source was heard in (recording R34, detection R5)

/// A writer over a fresh folder with both synthetic sources attached and started, a packet heard at or above an RMS of 0.1.
static func heardWriter() async throws -> (CaptureWriter, HALDevice, HALDevice, CaptureClock, URL) {
    let dir = try testFolder(), clock = CaptureClock()
    let writer = try CaptureWriter(folder: dir, clock: clock, config: captureConfig(), heardRms: 0.1); writer.start()
    let mic = try syntheticHandle(.microphone), system = try syntheticHandle(.system)
    for handle in [mic, system] { try await writer.attach(handle, generation: 1); try handle.start() }
    return (writer, mic, system, clock, dir)
}
static func push(_ handle: HALDevice, _ value: Float) {
    var samples = [Float](repeating: value, count: 16), time = AudioTimeStamp()
    samples.withUnsafeMutableBytes { bytes in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
        handle.ring.push(&list, &time)
    }
}
static func source(_ writer: CaptureWriter, _ kind: CaptureSource) async throws -> SourceSnapshot {
    try #require(try await writer.snapshot(now: mach_continuous_time()).first { $0.info.kind == kind })
}

// A packet at or above the heard level moves its own source's newest heard moment, the end of that packet on the timeline, and
// adds its length to the time it was heard; one below it, or the other source's, moves neither. Every packet moves its own
// source's last packet's end, by which a source that sends nothing stops vouching.
// spec: recording R34 detection R5
@Test static func aPacketAtOrAboveTheHeardLevelMovesItsOwnSourcesHeardMomentAndCount() async throws {
    let (writer, mic, system, clock, dir) = try await heardWriter(), config = try captureConfig()
    defer { try? FileManager.default.removeItem(at: dir) }
    let none = try await source(writer, .microphone)
    #expect(none.heardSamples == 0 && none.heardAt == 0)
    push(mic, 0.05)
    try await until { try await source(writer, .microphone).packets == 1 }
    let low = try await source(writer, .microphone)
    #expect(low.heardSamples == 0 && low.heardAt == 0 && low.receivedAt > 0, "below the level, though received")
    push(mic, 0.5)
    try await until { try await source(writer, .microphone).packets == 2 }
    let loud = try await source(writer, .microphone)
    // The packet's end where the timeline placed it, which alignment can put a little past the clock's own position.
    #expect(loud.heardSamples == 16 && loud.heardMs == 1 && loud.heardAt > low.heardAt && loud.heardAt <= clock.position(mach_continuous_time()) + config.alignToleranceMs * sampleRate / 1000 + 16)
    let other = try await source(writer, .system)
    #expect(other.heardSamples == 0 && other.heardAt == 0, "the other source's own")
    push(mic, 0.05)
    try await until { try await source(writer, .microphone).packets == 3 }
    let after = try await source(writer, .microphone)
    #expect(after.heardSamples == 16 && after.heardAt == loud.heardAt && loud.receivedAt == loud.heardAt && after.receivedAt > loud.receivedAt)
    push(system, 0.5)
    try await until { try await source(writer, .system).packets == 1 }
    let call = try await source(writer, .system), still = try await source(writer, .microphone)
    #expect(call.heardSamples == 16 && call.heardAt > 0 && still.heardSamples == 16 && still.heardAt == loud.heardAt)
    let result = try await writer.finish(at: clock.position(mach_continuous_time())); await writer.halt()
    #expect(result.sources.first { $0.info.kind == .microphone }?.heardSamples == 16)
}

// A snapshot tells what was captured before it: nothing captured stays waiting for the writer, so its heard moment is vouched for.
// spec: recording R34
@Test static func aSnapshotLeavesNothingCapturedWaitingForTheWriter() async throws {
    let (writer, mic, _, clock, dir) = try await heardWriter()
    defer { try? FileManager.default.removeItem(at: dir) }
    for count in 1...5 {
        push(mic, 0.5)
        #expect(try await source(writer, .microphone).heardSamples == 16 * count, "the packet captured before the snapshot is in it")
    }
    _ = try await writer.finish(at: clock.position(mach_continuous_time())); await writer.halt()
}

// A source's packets coming back after a gap, as one that sent nothing for a while, are a moment not vouched for at their return,
// so the quiet the stop after a long quiet counts starts again there.
// spec: recording R34
@Test static func packetsComingBackAfterAGapAreAMomentNotVouchedFor() async throws {
    let (writer, mic, _, clock, dir) = try await heardWriter()
    defer { try? FileManager.default.removeItem(at: dir) }
    push(mic, 0.05)
    try await until { try await source(writer, .microphone).packets == 1 }
    let before = try await source(writer, .microphone).unvouchedAt
    try await Task.sleep(for: .milliseconds(100)) // longer than alignToleranceMs: a gap, nothing sent
    push(mic, 0.05)
    try await until { try await source(writer, .microphone).packets == 2 }
    #expect(try await source(writer, .microphone).unvouchedAt > before)
    _ = try await writer.finish(at: clock.position(mach_continuous_time())); await writer.halt()
}

// A source attached, interrupted, disconnected or detached, as when turned off, is a moment its quiet cannot be vouched for, its
// own only, on the timeline.
// spec: recording R34
@Test static func anAttachAnInterruptionOrADisconnectIsAMomentNotVouchedFor() async throws {
    let (writer, mic, system, clock, dir) = try await heardWriter()
    defer { try? FileManager.default.removeItem(at: dir) }
    let attached = try await source(writer, .microphone).unvouchedAt, other = try await source(writer, .system).unvouchedAt
    #expect(attached >= 0 && attached <= clock.position(mach_continuous_time()))
    try await Task.sleep(for: .milliseconds(5))
    var address = AudioObjectPropertyAddress()
    _ = DeliaAudioRTOverload(0, 1, &address, UnsafeMutableRawPointer(DeliaRTRingFlags(mic.ring.raw)))
    try await until { try await source(writer, .microphone).info.warnings.contains(.interrupted) }
    let interrupted = try await source(writer, .microphone)
    #expect(interrupted.unvouchedAt > attached && interrupted.connected)
    #expect(try await source(writer, .system).unvouchedAt == other)
    try await Task.sleep(for: .milliseconds(5))
    _ = DeliaAudioRTChanged(0, 1, &address, UnsafeMutableRawPointer(DeliaRTRingFlags(system.ring.raw)))
    try await until { try await !source(writer, .system).connected }
    #expect(try await source(writer, .system).unvouchedAt > other)
    #expect(try await source(writer, .microphone).unvouchedAt == interrupted.unvouchedAt)
    // A source turned off, its device closed and detached, is a moment not vouched for too.
    try await Task.sleep(for: .milliseconds(5))
    try await writer.detach(mic)
    let detached = try await source(writer, .microphone)
    #expect(!detached.connected && detached.unvouchedAt > interrupted.unvouchedAt)
    _ = try await writer.finish(at: clock.position(mach_continuous_time())); await writer.halt()
}

// Only a change is a moment not vouched for: a source already gone, detached or unavailable, whose open fails again keeps the moment
// it went, so a stop's wait ends callEndQuietSeconds after it; the first unavailable of a source never attached counts, a later one
// does not, and an attach counts again.
// spec: recording R34 detection R5
@Test static func aSourceThatStaysGoneKeepsTheMomentItWent() async throws {
    let (writer, mic, system, clock, dir) = try await heardWriter()
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = system
    try await Task.sleep(for: .milliseconds(5))
    try await writer.detach(mic)
    let went = try await source(writer, .microphone).unvouchedAt
    for _ in 0..<3 {
        try await Task.sleep(for: .milliseconds(5))
        try await writer.warn(.microphone, .unavailable)
        try await writer.warn(.microphone, .disconnected)
    }
    #expect(try await source(writer, .microphone).unvouchedAt == went, "its reopens failing again move nothing")
    try await Task.sleep(for: .milliseconds(5))
    try await writer.attach(try syntheticHandle(.microphone), generation: 2)
    let back = try await source(writer, .microphone).unvouchedAt
    #expect(back > went, "an attach counts")
    _ = try await writer.finish(at: clock.position(mach_continuous_time())); await writer.halt()
    // A source that never attached: its first unavailable counts, the next ones do not.
    let other = try testFolder(); defer { try? FileManager.default.removeItem(at: other) }
    let fresh = try CaptureWriter(folder: other, clock: CaptureClock(), config: captureConfig(), heardRms: 0.1); fresh.start()
    try await Task.sleep(for: .milliseconds(5))
    try await fresh.warn(.system, .unavailable)
    let first = try await source(fresh, .system).unvouchedAt
    try await Task.sleep(for: .milliseconds(5))
    try await fresh.warn(.system, .unavailable)
    let again = try await source(fresh, .system).unvouchedAt
    #expect(first > 0 && again == first)
    _ = try await fresh.finish(at: 0); await fresh.halt()
}

// A source disconnected whose reopens keep failing, as the session retries it every `reopenAfterMs`, keeps the moment it went.
// spec: recording R34 detection R5
@Test static func aSessionsFailedReopensKeepTheMomentTheSourceWent() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let mic = try syntheticHandle(.microphone), opens = CounterForTest()
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(monitorIntervalMs: 10), name: "test",
                                     permitted: [.microphone], heardRms: 0.1) { _ in }
    await session.useOpening { _, _, _, _ in opens.increment(); if opens.value == 1 { return mic }; throw CaptureRuleError.invalid }
    try #require(await session.start())
    func microphone() async throws -> SourceSnapshot { try #require(try await session.snapshot().first { $0.info.kind == .microphone }) }
    var address = AudioObjectPropertyAddress()
    _ = DeliaAudioRTChanged(0, 1, &address, UnsafeMutableRawPointer(DeliaRTRingFlags(mic.ring.raw)))
    try await until { try await !microphone().connected && opens.value >= 2 }
    let went = try await microphone().unvouchedAt
    try await until { opens.value >= 5 }
    #expect(try await microphone().unvouchedAt == went)
    _ = try await session.stop(at: mach_continuous_time())
}

// The island reads the levels as soon as the session exists, also before its start: that read returns no sources instead of
// waiting, gate held, for a writer only the start runs, which would hold Record for ever.
// Both early-read tests time the read with until. Opening a new worker afterwards gets the normal device deadline.
// spec: recording R34
@Test static func aLevelReadBeforeTheStartNeverHoldsIt() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let mic = try syntheticHandle(.microphone)
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: captureConfig(), name: "test", permitted: [.microphone]) { _ in }
    await session.useOpening { _, _, _, _ in mic }
    let finished = CounterForTest()
    let read = Task {
        defer { finished.increment() }
        return try await session.snapshot().count
    }
    try await until { finished.value == 1 }
    #expect(try await read.value == 0)
    try #require(await session.start())
    #expect(try await session.snapshot().count == 2)
    _ = try await session.stop(at: mach_continuous_time())
}
// A live read holds the same gate as a level read. Before start there is no live audio to read and no worker to answer.
// spec: recording R34
@Test static func aLiveReadBeforeStartFailsWithoutBlockingCapture() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let mic = try syntheticHandle(.microphone)
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: captureConfig(), name: "test", permitted: [.microphone]) { _ in }
    await session.useOpening { _, _, _, _ in mic }
    let finished = CounterForTest()
    let read = Task {
        defer { finished.increment() }
        return try await session.live(.microphone)
    }
    try await until { finished.value == 1 }
    await #expect(throws: CaptureRuleError.self) { try await read.value }
    try #require(await session.start())
    _ = try await session.live(.microphone)
    let result = try await session.stop(at: mach_continuous_time())
    let tail = try await session.live(.microphone)
    #expect(result.isComplete && tail.start + tail.samples.count == result.samples)
    #expect(try await session.snapshot().count == 2)
}
// The session's published snapshot carries the moment it was taken on the timeline, and the heard level it was given reaches
// the writer.
// spec: recording R34 detection R5
@Test static func aPublishedSnapshotCarriesItsMomentAndWhatWasHeard() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let mic = try syntheticHandle(.microphone), clock = CaptureClock()
    let published = Mutex<[CaptureSnapshot]>([])
    let session = try CaptureSession(folder: dir, clock: clock, config: fastConfig(monitorIntervalMs: 10), name: "test", permitted: [.microphone],
                                     heardRms: 0.1) { value in published.withLock { $0.append(value) } }
    await session.useOpening { _, _, _, _ in mic }
    try #require(await session.start())
    push(mic, 0.5)
    try await until { published.withLock { $0.contains { $0.sources.contains { $0.info.kind == .microphone && $0.heardSamples == 16 } } } }
    let snapshot = try #require(published.withLock { $0.first { $0.sources.contains { $0.info.kind == .microphone && $0.heardSamples == 16 } } })
    let heard = try #require(snapshot.sources.first { $0.info.kind == .microphone })
    #expect(snapshot.at >= heard.heardAt - 16 && snapshot.at <= clock.position(mach_continuous_time()))
    _ = try await session.stop(at: mach_continuous_time())
}
}

// spec: recording R42: a microphone read whose task is already cancelled (the island's card closed) asks the sound
// system nothing more, the default devices included; it returns an empty read.
@Test func aCancelledDeviceReadAsksTheSoundSystemNothing() async {
    let read = await Task.detached { () -> AudioDevices in
        withUnsafeCurrentTask { $0?.cancel() }
        return readAudioDevices()
    }.value
    #expect(read == AudioDevices())
}
