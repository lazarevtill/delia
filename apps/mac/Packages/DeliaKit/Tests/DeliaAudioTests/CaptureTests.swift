@testable import DeliaAudio
import CoreAudio
import Darwin
import DeliaCore
import Foundation
import Testing

private let checkout = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
func captureConfig() throws -> CaptureConfig {
    try JSONDecoder().decode(CaptureConfig.self, from: Data(contentsOf: checkout.appending(path: "shared/config/recording.json")))
}
func testFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); return dir
}
// spec: recording R13 R14 R17 R34 R36
@Test func timelineCrashPartialWriteAndBoundedLiveTail() throws {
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
@Test func hostMappingUsesEachPacketsArrivalPair() {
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
@Test func converterRetainsTheFirstPositionAndCutsItsDrainTail() throws {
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
@Test func ringAllocationFailureThrowsInsteadOfTerminatingCapture() throws {
    #expect(throws: POSIXError(.ENOMEM)) { try rejectedPacketRing() }
}

private func rejectedPacketRing() throws -> PacketRing {
    let format = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
        mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    // The C size-overflow guard returns NULL before attempting any allocation.
    return try PacketRing(slots: Int(UInt32.max), frames: Int(UInt32.max), format: format, number: 1)
}

// spec: recording R16 R17
@Test func ringAllocationFailureDuringReopenKeepsTheOtherSourceRecording() async throws {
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
@Test func ringPublishesMetadataAndRejectsOverflow() throws {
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
@Test func rollbackFailureBlocksAppendsAndFinalizationTruncatesPhysicalEOF() throws {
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
@Test func packetStraddlingRecordDropsItsPreOriginPrefix() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let timeline = try TimelineFile(url: dir.appending(path: "straddle.wav"), config: captureConfig())
    try timeline.append([0.25, 0.5, 0.75, 1], at: -2)
    #expect(try readWav(dir.appending(path: "straddle.wav")) == [0.75, Float(32767)/32768])
    let clock = CaptureClock(origin: mach_continuous_time() + 24_000_000)
    #expect(clock.position(mach_continuous_time()) < 0)
}

// spec: recording R34 R36
@Test func confirmedSilenceAndFinalizationAdvanceTheBoundedLiveTimeline() throws {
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
@Test func sourceSpecificMappingsValidateChannelsAndBytes() throws {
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
@Test func recoveryTrimsAndPadsTheRealPhysicalWav() throws {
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
func recoveryFlushPropagatesStorageFailure(code: POSIXErrorCode) throws {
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
func recoveryFlushFallsBackOnlyWhenUnsupported(code: POSIXErrorCode) throws {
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
@Test func recoveryFlushPropagatesFallbackFailure() throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "flush.wav")
    _ = try WavWriter(url)
    #expect(throws: POSIXError(.EIO)) {
        try reconcileRecordedWav(url, samples: 1, fullSync: { _ in errno = ENOTSUP; return -1 },
            synchronize: { _ in throw POSIXError(.EIO) })
    }
}

// spec: recording R14 R22
@Test func recoveryFlushSuccessSkipsFallback() throws {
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
@Test func aTimedOutOpenNeverStartsAnotherWorkerAndStopCancelsRecovery() async throws {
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
    await session.pause()
    await session.resume()
    let click = mach_continuous_time()
    let result = try await session.stop(at: click)
    try await Task.sleep(for: .milliseconds(200))
    #expect(attempts.value == 2, "late completions after Stop do not restart devices")
    #expect(result.samples == clock.position(click))
    for source in CaptureSource.allCases { #expect(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
}
final class CounterForTest: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { lock.withLock { stored } }
    func increment() { lock.withLock { stored += 1 } }
}


// spec: recording R16 R17
@Test func listenersFollowTheCaptureDeviceAndRegistrationRevalidates() {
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
func fastConfig() throws -> CaptureConfig {
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: checkout.appending(path: "shared/config/recording.json"))) as? [String: Any])
    json["deviceAnswerMs"] = 20; json["reopenAfterMs"] = 10; json["probeSeconds"] = 0.01
    return try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
}
func syntheticHandle(_ source: CaptureSource, closing: @escaping @Sendable () -> Void = {}) throws -> HALDevice {
    let format = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
        mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    return HALDevice(testSource: source, format: format, ring: try PacketRing(slots: 4, frames: 16, format: format, number: 1), closing: closing)
}
func until(_ predicate: () async throws -> Bool) async throws {
    for _ in 0..<1000 {
        if try await predicate() { return }; try await Task.sleep(for: .milliseconds(2))
    }
    throw CaptureRuleError.invalid
}
// spec: recording R13 R16 R36
@Test func successfulOpenBlockedCloseSerializesPauseResumeAndStop() async throws {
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
    let pause = Task { await session.pause() }
    try await until { barrier.entered }
    var sample: Float = 0.5, time = AudioTimeStamp()
    withUnsafeMutablePointer(to: &sample) { p in
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 4, mData: p))
        systemHandle.ring.push(&list, &time)
    }
    let resume = Task { await session.resume() }
    try await until { await session.queuedTransitionsForTest() >= 1 }
    let click = mach_continuous_time()
    let stop = Task { try await session.stop(at: click) }
    try await until { await session.queuedTransitionsForTest() >= 2 }
    try await Task.sleep(for: .milliseconds(30))
    barrier.release(); await pause.value; await resume.value
    let result = try await stop.value
    #expect(result.samples == clock.position(click))
    #expect(result.sources.first { $0.info.kind == .system }?.packets == 0, "both producers stop before the blocked microphone close")
    #expect(attempts.value == 2)
    for source in CaptureSource.allCases { #expect(try recordedSampleCount(dir.appending(path: source.file)) == result.samples) }
    #expect(try await session.snapshot().allSatisfy { !$0.connected })
}
// spec: recording R16 R34 R36
@Test func successfulPauseResumeKeepsGenerationAndLiveSilence() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let session = try CaptureSession(folder: dir, clock: CaptureClock(), config: fastConfig(), name: "test") { _ in }
    await session.useOpening { source, _, _, _ in try syntheticHandle(source) }
    try #require(await session.start())
    let first = try await session.snapshot()
    await session.pause()
    let before = try await session.live(.system)
    try await Task.sleep(for: .milliseconds(20))
    let during = try await session.live(.system)
    #expect(during.start + during.samples.count > before.start + before.samples.count)
    await session.resume()
    try await until { try await session.snapshot().allSatisfy(\.connected) }
    let second = try await session.snapshot()
    #expect(zip(first, second).allSatisfy { $0.generation < $1.generation })
    let result = try await session.stop(at: mach_continuous_time())
    let final = try await session.live(.system)
    #expect(final.start + final.samples.count == result.samples)
}
// spec: recording R16
@Test func staleHandleDetachCannotDetachItsReplacement() async throws {
    let dir = try testFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let writer = try CaptureWriter(folder: dir, clock: CaptureClock(), config: captureConfig()); writer.start()
    let old = try syntheticHandle(.microphone), replacement = try syntheticHandle(.microphone)
    try await writer.attach(old, generation: 1); try await writer.detach(old)
    try await writer.attach(replacement, generation: 2); try await writer.detach(old)
    #expect(try await writer.snapshot(now: mach_continuous_time()).first { $0.info.kind == .microphone }?.generation == 2)
    #expect(try await writer.snapshot(now: mach_continuous_time()).first { $0.info.kind == .microphone }?.connected == true)
    _ = try await writer.finish(at: 0); writer.halt()
}
// spec: recording R15 R17
@Test func callbackRejectsWrongChannelsAndPartialSampleBytes() throws {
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
@Test func defaultChangeDuringOpenRejectsTheOldBindingAndRetries() async throws {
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
@Test func defaultOutputChangeKeepsTheMicrophoneGenerationOpen() async throws {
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
