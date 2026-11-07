import Accelerate
import AVFoundation
import CoreAudio
import DeliaCore
import Foundation

/// Persistent per generation; explicit equal-weight mono mix precedes sample-rate conversion.
/// Converter output positions count from the first accepted input sample, including buffered output.
final class SourceConverter {
    let input: AVAudioFormat
    let mono: AVAudioFormat
    let output: AVAudioFormat
    let converter: AVAudioConverter
    private var origin: Int?
    private var inputFrames = 0
    private var outputFrames = 0
    init(_ asbd: AudioStreamBasicDescription) throws {
        var f = asbd
        guard let input = AVAudioFormat(streamDescription: &f), input.channelCount > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: input.sampleRate, channels: 1),
              let output = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1),
              let converter = AVAudioConverter(from: mono, to: output),
              [.pcmFormatFloat32, .pcmFormatFloat64, .pcmFormatInt16, .pcmFormatInt32].contains(input.commonFormat)
        else { throw CaptureRuleError.invalid }
        self.input = input; self.mono = mono; self.output = output; self.converter = converter
        converter.primeMethod = .none
    }
    var expectedPosition: Int? { origin.map { $0 + Int((Double(inputFrames) * Double(sampleRate) / input.sampleRate).rounded()) } }
    func feed(_ stamp: PacketStamp, raw: UnsafeRawPointer, stride: Int, at position: Int) throws -> [(Int, [Float])] {
        if origin == nil { origin = position }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(stamp.frames)) else { throw CaptureRuleError.invalid }
        buffer.frameLength = AVAudioFrameCount(stamp.frames)
        let channels = Int(input.channelCount)
        let bytes = Int(input.streamDescription.pointee.mBitsPerChannel) / 8
        let planar = !input.isInterleaved
        for frame in 0..<stamp.frames {
            var sum: Float = 0
            for channel in 0..<channels {
                let p = raw.advanced(by: planar ? channel * stride + frame * bytes : (frame * channels + channel) * bytes)
                switch input.commonFormat {
                case .pcmFormatFloat32: sum += p.loadUnaligned(as: Float.self)
                case .pcmFormatFloat64: sum += Float(p.loadUnaligned(as: Double.self))
                case .pcmFormatInt16: sum += Float(p.loadUnaligned(as: Int16.self)) / 32768
                case .pcmFormatInt32: sum += Float(Double(p.loadUnaligned(as: Int32.self)) / 2147483648)
                default: throw CaptureRuleError.invalid
                }
            }
            let value = sum / Float(channels)
            buffer.floatChannelData![0][frame] = value.isFinite ? value : 0
        }
        inputFrames += stamp.frames
        return try convert(buffer, final: false)
    }
    func finish() throws -> [(Int, [Float])] { try convert(nil, final: true) }
    func reset() { converter.reset(); origin = nil; inputFrames = 0; outputFrames = 0 }
    private func convert(_ buffer: AVAudioPCMBuffer?, final: Bool) throws -> [(Int, [Float])] {
        guard let origin else { return [] }
        let allowed = Int((Double(inputFrames) * Double(sampleRate) / input.sampleRate).rounded())
        var fed = false; var result: [(Int, [Float])] = []
        while true {
            let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(sampleRate))!
            var error: NSError?
            let state = converter.convert(to: out, error: &error) { _, status in
                if let buffer, !fed { fed = true; status.pointee = .haveData; return buffer }
                status.pointee = final ? .endOfStream : .noDataNow; return nil
            }
            if let error { throw error }
            guard state != .error else { throw CaptureRuleError.invalid }
            let n = min(Int(out.frameLength), max(0, allowed - outputFrames))
            if n > 0 {
                result.append((origin + outputFrames, Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: n))))
                outputFrames += n
            }
            if state == .endOfStream || state == .inputRanDry || out.frameLength == 0 { break }
        }
        return result
    }
}
func levels(_ samples: [Float]) -> (rms: Float, peak: Float) {
    guard !samples.isEmpty else { return (0, 0) }
    var rms: Float = 0, peak: Float = 0
    vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
    vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
    return (rms, peak)
}
