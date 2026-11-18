// Spec: docs/specs/import.md
// A sound or video file's first sound track as a recording's WAV (R3, R4): read by AVAssetReader as 32-bit float at the
// file's own rate and channels, each buffer placed on the track's timeline, mixed to mono and resampled to 16 kHz as a
// recording's sound is (`SourceConverter`), and written as the 16 kHz mono WAV a recording keeps. The file is only read.
import AVFoundation
import CoreMedia
import DeliaCore
import Foundation

/// R4: why a file's sound was not imported.
public enum ImportFailure: Error, Sendable, Equatable { case noAudio, protected, unreadable, disk, save }

/// R3, R4: writes the first sound track of `source` to the new file `wav` and returns how many samples it holds. Refused
/// before anything is written when the file has no sound track, is protected, cannot be opened, its rate is over
/// `maxSampleRate` or its length would not fit in `freeBytes`; stopped once what is written would not fit. The caller
/// removes `wav` when this throws.
@concurrent public func importSound(from source: URL, to wav: URL, freeBytes: Int64, maxSampleRate: Double) async throws -> Int {
    let asset = AVURLAsset(url: source)
    let track: AVAssetTrack, duration: CMTime
    do {
        guard let first = try await asset.loadTracks(withMediaType: .audio).first else { throw ImportFailure.noAudio }
        let (length, isProtected) = try await asset.load(.duration, .hasProtectedContent)
        guard !isProtected else { throw ImportFailure.protected }
        let format = try await first.load(.formatDescriptions).first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        guard let rate = format?.mSampleRate, rate > 0, rate <= maxSampleRate else { throw ImportFailure.unreadable }
        track = first; duration = length
    } catch let failure as ImportFailure { throw failure } catch { throw ImportFailure.unreadable }
    let wavBytes = { (samples: Int) in Int64(44 + 2 * samples) }
    // By the length the file gives, before anything is written.
    guard wavBytes(duration.isNumeric ? Int((duration.seconds * Double(sampleRate)).rounded(.up)) : 0) <= freeBytes else { throw ImportFailure.disk }
    let reader: AVAssetReader
    do { reader = try AVAssetReader(asset: asset) } catch { throw ImportFailure.unreadable }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw ImportFailure.unreadable }
    reader.add(output)
    guard reader.startReading() else { throw ImportFailure.unreadable }
    defer { if reader.status == .reading { reader.cancelReading() } }
    let writer: WavWriter
    do { writer = try WavWriter(wav) } catch { throw ImportFailure.save }
    // And by what is written while it is decoded.
    func write(_ parts: [(Int, [Float])]) throws {
        for (_, samples) in parts {
            guard wavBytes(writer.count + samples.count) <= freeBytes else { throw ImportFailure.disk }
            do { try writer.append(samples) } catch { throw (error as? POSIXError)?.code == .ENOSPC ? ImportFailure.disk : ImportFailure.save }
        }
    }
    func converted(_ work: () throws -> [(Int, [Float])]) throws -> [(Int, [Float])] {
        do { return try work() } catch { throw ImportFailure.unreadable }
    }
    var converter: SourceConverter?, placed = 0 // the frames at the file's rate fed so far, silence included
    while let buffer = output.copyNextSampleBuffer() {
        let frames = CMSampleBufferGetNumSamples(buffer)
        guard frames > 0, let description = CMSampleBufferGetFormatDescription(buffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { continue }
        if converter == nil { converter = try? SourceConverter(format) }
        guard let c = converter, c.input.sampleRate == format.mSampleRate, c.input.channelCount == format.mChannelsPerFrame else {
            throw ImportFailure.unreadable
        }
        let channels = Int(format.mChannelsPerFrame), frameBytes = Int(format.mBytesPerFrame)
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        let start = time.isNumeric ? Int((time.seconds * format.mSampleRate).rounded()) : placed
        // As capture places its packets: a gap before the buffer is silence, written a second at a time; what overlaps the
        // sound already placed, as an encoder's lead-in before zero, is left out.
        let (gap, skip) = alignedWrite(end: placed, at: start, count: frames, tolerance: 0)
        var silence = gap
        while silence > 0 {
            let count = min(silence, Int(format.mSampleRate))
            try write(converted { try [Float](repeating: 0, count: count * channels).withUnsafeBytes {
                try c.feed(PacketStamp(frames: count), raw: $0.baseAddress!, stride: 0, at: 0)
            } })
            placed += count; silence -= count
        }
        guard skip < frames else { continue }
        try write(converted { try buffer.withAudioBufferList { list, _ in
            guard let data = list.first?.mData, Int(list[0].mDataByteSize) >= frames * frameBytes else { throw ImportFailure.unreadable }
            return try c.feed(PacketStamp(frames: frames - skip), raw: data.advanced(by: skip * frameBytes), stride: 0, at: 0)
        } })
        placed += frames - skip
    }
    guard reader.status == .completed else { throw ImportFailure.unreadable }
    if let converter { try write(converted { try converter.finish() }) }
    do { try writer.end(at: writer.count) } catch { throw ImportFailure.save }
    return writer.count
}
