import CoreAudio
import DeliaCore
import Foundation
import DeliaAudioRT
import DeliaAudioControl
import Darwin

struct PacketStamp: Sendable {
    var host: UInt64 = 0
    var hostValid = false
    var arrivalHost: UInt64 = 0
    var arrivalContinuous: UInt64 = 0
    var frames = 0
    var formatNumber = 0
}
/// Control/writer wrapper only. The registered IOProc receives `raw`, never a Swift object.
final class PacketRing: @unchecked Sendable {
    let raw: OpaquePointer
    let capacity: Int
    private let consumedForTest: (@Sendable (PacketRing) -> Void)?
    init(slots: Int, frames: Int, format: AudioStreamBasicDescription, number: Int,
         mapping: [UInt32]? = nil, totalBuffers: Int? = nil,
         consumedForTest: (@Sendable (PacketRing) -> Void)? = nil) throws {
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let count = planar ? Int(format.mChannelsPerFrame) : 1
        let indices = mapping ?? Array(0..<UInt32(count))
        let channels = Array(repeating: planar ? UInt32(1) : format.mChannelsPerFrame, count: count)
        precondition(indices.count == count)
        guard let ring = DeliaRTCreate(UInt32(slots), UInt32(frames), UInt32(count), format.mBytesPerFrame,
            UInt32(totalBuffers ?? count), indices, channels, UInt32(number)) else { throw POSIXError(.ENOMEM) }
        raw = ring; capacity = slots; self.consumedForTest = consumedForTest
    }
    deinit { DeliaRTDestroy(raw) }
    func enable(_ enabled: Bool) { DeliaRTEnable(raw, enabled) }
    func takeFlags() -> UInt32 { DeliaRTTakeFlags(DeliaRTRingFlags(raw)) }
    // Tests exercise the very same C producer that HAL registers; never register this Swift helper.
    func push(_ input: UnsafePointer<AudioBufferList>, _ time: UnsafePointer<AudioTimeStamp>) {
        var output = AudioBufferList()
        _ = DeliaAudioRTIOProc(0, time, input, time, &output, time, UnsafeMutableRawPointer(raw))
    }
    func pop(_ body: (PacketStamp, UnsafeRawPointer, Int) throws -> Void) rethrows -> Bool {
        var stamp = DeliaRTStamp(), data: UnsafeRawPointer?, stride = 0
        guard DeliaRTPeek(raw, &stamp, &data, &stride) else { return false }
        // Consumer-side injection only; the real-time C producer never calls Swift.
        defer { DeliaRTConsume(raw); consumedForTest?(self) }
        try body(PacketStamp(host: stamp.host, hostValid: stamp.hostValid,
            arrivalHost: stamp.arrivalHost, arrivalContinuous: stamp.arrivalContinuous,
            frames: Int(stamp.frames), formatNumber: Int(stamp.formatNumber)), data!, stride)
        return true
    }
}
/// Input stream channel range for mic; only the aggregate tap uses the final buffers.
func bufferMapping(source: CaptureSource, format: AudioStreamBasicDescription,
                   layout: [UInt32], firstChannel: Int = 1) throws -> [UInt32] {
    let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
    let count = planar ? Int(format.mChannelsPerFrame) : 1
    let channels = planar ? UInt32(1) : format.mChannelsPerFrame
    var first = layout.count - count
    if source == .microphone {
        var channel = 1; first = -1
        for (i, n) in layout.enumerated() {
            if channel == firstChannel { first = i; break }; channel += Int(n)
        }
    }
    guard first >= 0, first + count <= layout.count,
          layout[first..<first + count].allSatisfy({ $0 == channels }),
          format.mBitsPerChannel % 8 == 0,
          format.mBytesPerFrame == channels * (format.mBitsPerChannel / 8),
          format.mFramesPerPacket == 1, format.mBytesPerPacket == format.mBytesPerFrame
    else { throw CaptureRuleError.invalid }
    return (first..<first + count).map(UInt32.init)
}
public struct CaptureClock: Sendable {
    public let origin: UInt64
    let nanosPerTick: Double
    public init(origin: UInt64 = mach_continuous_time()) {
        self.origin = origin
        var info = mach_timebase_info_data_t(); mach_timebase_info(&info)
        nanosPerTick = Double(info.numer) / Double(info.denom)
    }
    public func position(_ continuous: UInt64) -> Int {
        let ticks = continuous >= origin ? Double(continuous - origin) : -Double(origin - continuous)
        return Int((ticks * nanosPerTick * Double(sampleRate) / 1e9).rounded(.down))
    }
    func position(_ stamp: PacketStamp, maxLatencyMs: Int) -> Int {
        // Per-packet pairing avoids applying a post-wake offset to packets queued before sleep.
        guard stamp.hostValid, stamp.host <= stamp.arrivalHost else { return position(stamp.arrivalContinuous) }
        let delta = stamp.arrivalHost - stamp.host
        guard Double(delta) * nanosPerTick <= Double(maxLatencyMs) * 1e6,
              delta <= stamp.arrivalContinuous else { return position(stamp.arrivalContinuous) }
        return position(stamp.arrivalContinuous - delta)
    }
}
/// Only the writer mutates it; snapshots are requested through Writer's control mailbox.
struct LiveTail {
    var samples: [Float]
    var end = 0
    init(capacity: Int) { samples = Array(repeating: 0, count: capacity) }
    mutating func append(_ input: [Float]) {
        for sample in input { samples[end % samples.count] = sample; end += 1 }
    }
    mutating func silence(_ count: Int) {
        if count >= samples.count { samples = Array(repeating: 0, count: samples.count); end += count }
        else { for _ in 0..<count { samples[end % samples.count] = 0; end += 1 } }
    }
    func snapshot() -> LiveSlice {
        let start = max(0, end - samples.count)
        return LiveSlice(start: start, samples: (start..<end).map { samples[$0 % samples.count] })
    }
}
public struct LiveSlice: Sendable { public let start: Int; public let samples: [Float] }
