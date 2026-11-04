// The WAV reader (docs/specs/recording.md R14): to the physical end, whatever the header says.

import DeliaAudio
import Foundation
import Testing

/// A 16 kHz mono PCM16 WAV whose header claims `claimed` samples, followed by `samples` and `extra` bytes.
private func wav(claimed: UInt32, samples: [Int16], extra: [UInt8] = []) -> Data {
    var data = Data("RIFF".utf8)
    func u32(_ v: UInt32) { data += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    func u16(_ v: UInt16) { data += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    u32(36 + claimed * 2)
    data += Data("WAVEfmt ".utf8)
    u32(16)
    u16(1)
    u16(1)
    u32(16_000)
    u32(32_000)
    u16(2)
    u16(16)
    data += Data("data".utf8)
    u32(claimed * 2)
    for s in samples {
        u16(UInt16(bitPattern: s))
    }
    return data + Data(extra)
}

private func tempFile(_ name: String, _ data: Data) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "delia-audio-\(getpid())-\(UUID().uuidString)-\(name)")
    try data.write(to: url)
    return url
}

// spec: recording R14
@Test func aWavReadsBackWhatWasWritten() throws {
    let url = try tempFile("back.wav", wav(claimed: 4, samples: [0, 16_384, -16_384, 32_767]))
    defer { try? FileManager.default.removeItem(at: url) }
    let back = try readWav(url)
    #expect(back.count == 4)
    #expect(abs(back[1] - 0.5) < 1e-3 && abs(back[2] + 0.5) < 1e-3 && back[0] == 0)
    #expect(try wavSampleCount(url) == 4)
    #expect(try readWav(url, offset: 1, count: 2) == Array(back[1..<3]))
    #expect(try readWav(url, offset: 3, count: 10) == [back[3]], "fewer where the data ends sooner")
    #expect(try readWav(url, offset: 9, count: 1).isEmpty)
}

// spec: recording R14
@Test func aWavCutShortByACrashReadsToTheEndOfTheFile() throws {
    // Never finished: the header still says no data, and half a sample follows the three whole ones.
    let url = try tempFile("crash.wav", wav(claimed: 0, samples: [8192, 8192, 8192], extra: [0x7f]))
    defer { try? FileManager.default.removeItem(at: url) }
    let back = try readWav(url)
    #expect(back.count == 3)
    #expect(back.allSatisfy { abs($0 - 0.25) < 1e-3 })
    #expect(try wavSampleCount(url) == 3)
    try Data("RIFF".utf8).write(to: url)
    #expect(throws: CocoaError(.fileReadCorruptFile)) { try readWav(url) }
    #expect(throws: CocoaError(.fileReadCorruptFile)) { try readWav(url, offset: 0, count: 1) }
    #expect(throws: CocoaError(.fileReadCorruptFile)) { try wavSampleCount(url) }
}

// spec: recording R14
@Test func aNonRiffWavIsRejectedAsCorrupt() throws {
    var data = wav(claimed: 1, samples: [8192])
    data.replaceSubrange(0..<4, with: Data("NOPE".utf8))
    let url = try tempFile("non-riff.wav", data)
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(throws: CocoaError(.fileReadCorruptFile)) { try readWav(url) }
    #expect(throws: CocoaError(.fileReadCorruptFile)) { try readWav(url, offset: 0, count: 1) }
    #expect(throws: CocoaError(.fileReadCorruptFile)) { try wavSampleCount(url) }
}

// spec: recording R14
@Test func aNegativeWavOffsetIsRejected() throws {
    let url = try tempFile("negative-offset.wav", wav(claimed: 1, samples: [8192]))
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(throws: CocoaError(.fileReadInvalidFileName)) { try readWav(url, offset: -1, count: 1) }
}

// spec: recording R14
@Test func aNegativeWavCountIsRejected() throws {
    let url = try tempFile("negative-count.wav", wav(claimed: 1, samples: [8192]))
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(throws: CocoaError(.fileReadInvalidFileName)) { try readWav(url, offset: 0, count: -1) }
}

// spec: recording R14
@Test func aStaleHeaderThatClaimsMoreThanTheFileHoldsIsIgnored() throws {
    let url = try tempFile("stale.wav", wav(claimed: 1_000_000, samples: [100, 200]))
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(try readWav(url).count == 2)
    #expect(try wavSampleCount(url) == 2)
}
