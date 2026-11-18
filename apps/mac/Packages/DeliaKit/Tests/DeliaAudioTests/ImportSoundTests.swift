// A sound or video file's sound as a recording's WAV (docs/specs/import.md R3, R4), over small files each test writes
// itself in a temporary folder: a stereo WAV, an AAC sound file, a video without sound and one whose sound starts late.
import AVFoundation
import DeliaCore
import Foundation
import Testing
@testable import DeliaAudio

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "delia-import-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
/// `seconds` of each channel's value from `wave`, at `rate`, in the format `settings` gives (`.wav` or `.m4a`).
private func writeSound(_ url: URL, rate: Double, channels: Int, seconds: Double, settings: [String: Any] = [:],
                        wave: (Int, Int) -> Float) throws {
    var all: [String: Any] = [AVSampleRateKey: rate, AVNumberOfChannelsKey: channels]
    all.merge(settings.isEmpty ? [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true] : settings) { $1 }
    let file = try AVAudioFile(forWriting: url, settings: all, commonFormat: .pcmFormatFloat32, interleaved: false)
    let frames = Int(rate * seconds)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
    buffer.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<channels { for frame in 0..<frames { buffer.floatChannelData![channel][frame] = wave(channel, frame) } }
    try file.write(from: buffer)
    file.close()
}
/// One second of a 64×64 H.264 picture at 30 frames a second, with no sound.
private func writeVideo(_ url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    #expect(writer.startWriting()); writer.startSession(atSourceTime: .zero)
    for frame in 0..<30 {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixels)
        #expect(adaptor.append(try #require(pixels), withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}
private func tone(_ channel: Int, _ frame: Int) -> Float { 0.5 * sin(Float(frame) * 2 * .pi * 440 / 44100) }

// spec: import R3: the first sound track, its channels averaged, as the recording's 16 kHz mono WAV; the file is only read
@Test(.timeLimit(.minutes(1))) func anImportedFilesChannelsAreAveragedIntoARecordingsWav() async throws {
    let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appending(path: "call.wav"), wav = dir.appending(path: "out.wav")
    try writeSound(source, rate: 48000, channels: 2, seconds: 1) { channel, _ in channel == 0 ? 0.4 : 0.2 }
    let before = try Data(contentsOf: source), changed = try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date
    #expect(try await importSound(from: source, to: wav, freeBytes: .max, maxSampleRate: 384000) == 16000)
    let samples = try readWav(wav)
    #expect(try recordedSampleCount(wav) == 16000 && samples.count == 16000)
    #expect(samples[4000..<12000].allSatisfy { abs($0 - 0.3) < 0.002 })
    #expect(try Data(contentsOf: source) == before)
    #expect(try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date == changed)
}

// spec: import R3: a video's sound is placed on its timeline, a gap before it silence; a compressed sound is read too
@Test(.timeLimit(.minutes(1))) func aVideosSoundThatStartsLateHasSilenceBeforeIt() async throws {
    let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let sound = dir.appending(path: "tone.m4a"), video = dir.appending(path: "picture.mov"), movie = dir.appending(path: "Team sync.mov")
    try writeSound(sound, rate: 44100, channels: 1, seconds: 1, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC], wave: tone)
    try await writeVideo(video)
    let composition = AVMutableComposition(), late = CMTime(value: 1, timescale: 2)
    let pictures = AVURLAsset(url: video), tones = AVURLAsset(url: sound)
    let picture = try #require(try await pictures.loadTracks(withMediaType: .video).first), audio = try #require(try await tones.loadTracks(withMediaType: .audio).first)
    try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)?
        .insertTimeRange(try await picture.load(.timeRange), of: picture, at: .zero)
    try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)?
        .insertTimeRange(try await audio.load(.timeRange), of: audio, at: late)
    let export = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    try await export.export(to: movie, as: .mov)
    // The m4a alone: about a second of the tone.
    let alone = dir.appending(path: "alone.wav")
    let toneSamples = try await importSound(from: sound, to: alone, freeBytes: .max, maxSampleRate: 384000)
    #expect(abs(toneSamples - 16000) < 400)
    let wav = dir.appending(path: "out.wav")
    let count = try await importSound(from: movie, to: wav, freeBytes: .max, maxSampleRate: 384000)
    let samples = try readWav(wav)
    #expect(samples.count == count && abs(count - 8000 - toneSamples) < 400)
    #expect(samples[0..<7200].allSatisfy { abs($0) < 0.001 }) // the first 0.45 s
    let heard = samples[9600..<20800]
    #expect(heard.map { $0 * $0 }.reduce(0, +) / Float(heard.count) > 0.05) // the tone, 0.6 s to 1.3 s
}

// spec: import R4: a file with no sound, one that is not sound at all, a rate over the limit and a sound that would not fit
// are refused before anything is written
@Test(.timeLimit(.minutes(1))) func filesThatCannotBeImportedWriteNothing() async throws {
    let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
    let video = dir.appending(path: "picture.mov"), text = dir.appending(path: "notes.mp3"), sound = dir.appending(path: "call.wav")
    try await writeVideo(video)
    try Data("not a sound".utf8).write(to: text)
    try writeSound(sound, rate: 48000, channels: 1, seconds: 1) { _, _ in 0.1 }
    let wav = dir.appending(path: "out.wav")
    for (file, free, rate, failure) in [(video, Int64.max, 384000.0, ImportFailure.noAudio), (text, .max, 384000, .unreadable),
                                        (sound, .max, 44100, .unreadable), (sound, 20000, 384000, .disk)] {
        await #expect(throws: failure) { try await importSound(from: file, to: wav, freeBytes: free, maxSampleRate: rate) }
        #expect(!FileManager.default.fileExists(atPath: wav.path), "\(file.lastPathComponent)")
    }
}
