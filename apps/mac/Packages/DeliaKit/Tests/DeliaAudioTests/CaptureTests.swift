@testable import DeliaAudio
import CoreAudio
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
// spec: recording R13 R14 R17 R34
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
@Test func ringPublishesMetadataAndRejectsOverflow() throws {
    let format = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
        mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    let ring = PacketRing(slots: 2, frames: 4, format: format, number: 7)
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

// spec: recording R34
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
