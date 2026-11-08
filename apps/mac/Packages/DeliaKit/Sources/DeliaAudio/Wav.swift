// The 16 kHz mono 16-bit WAV files a recording is kept in (docs/specs/recording.md R13, R14): the reader. A file
// cut short by a crash is read to the end of its data, whatever the header says; a partial last sample is dropped.
// The writer comes with capture.

import DeliaCore
import Foundation


private let headerBytes = 44

/// Every sample of the WAV at `url`, as `Float` in −1...1.
public func readWav(_ url: URL) throws -> [Float] {
    try readWav(url, offset: 0, count: .max)
}

/// `count` samples from sample `offset`, fewer where the data ends sooner. Decoded as it is read, so a long call
/// never holds its bytes and its samples at once.
/// A negative `offset` or `count` throws `CocoaError(.fileReadInvalidFileName)` before any range arithmetic.
public func readWav(_ url: URL, offset: Int, count: Int) throws -> [Float] {
    guard offset >= 0, count >= 0 else {
        throw CocoaError(.fileReadInvalidFileName)
    }
    let file = try FileHandle(forReadingFrom: url)
    // The handle is read-only: a failed close cannot lose data, and the samples are already read.
    defer { try? file.close() }
    let available = try open(file)
    let start = min(offset, available)
    let wanted = min(count, available - start)
    try file.seek(toOffset: UInt64(headerBytes + 2 * start))
    var samples: [Float] = []
    samples.reserveCapacity(wanted)
    // Each block is autoreleased: its own pool frees it once decoded, as a Swift concurrency thread drains only when
    // it runs out of work.
    while try autoreleasepool(invoking: {
        guard samples.count < wanted, let data = try file.read(upToCount: min(2 * (wanted - samples.count), 1 << 20)), !data.isEmpty else {
            return false
        }
        data.withUnsafeBytes { raw in
            var i = 0
            while i + 1 < raw.count {
                let v = Int16(bitPattern: UInt16(raw[i]) | UInt16(raw[i + 1]) << 8)
                samples.append(Float(v) / 32768)
                i += 2
            }
        }
        return true
    }) {}
    return samples
}

/// How many whole samples the WAV at `url` holds: to the end of its data, whatever the header says (R14).
public func wavSampleCount(_ url: URL) throws -> Int {
    let file = try FileHandle(forReadingFrom: url)
    // The handle is read-only: a failed close cannot lose data, and the samples are already read.
    defer { try? file.close() }
    return try open(file)
}

/// Checks the header and returns how many whole samples follow it.
private func open(_ file: FileHandle) throws -> Int {
    let size = try file.seekToEnd()
    try file.seek(toOffset: 0)
    guard size >= headerBytes, let header = try file.read(upToCount: 4), header == Data("RIFF".utf8) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    return Int((size - UInt64(headerBytes)) / 2)
}
