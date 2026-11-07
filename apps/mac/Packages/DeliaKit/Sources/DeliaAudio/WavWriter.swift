import DeliaCore
import Foundation
import Darwin

/// A valid 44-byte PCM header is flushed before the constructor returns. All I/O is on the writer thread.
final class WavWriter {
    private let file: FileHandle
    private(set) var count = 0
    private let truncateBytes: (FileHandle, UInt64) throws -> Void
    private var dirtyBoundary: UInt64?
    private let writeBytes: (FileHandle, Data) throws -> Void
    init(_ url: URL, write: @escaping (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) },
         truncate: @escaping (FileHandle, UInt64) throws -> Void = { try $0.truncate(atOffset: $1) }) throws {
        let fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true); writeBytes = write; truncateBytes = truncate
        try file.write(contentsOf: Self.header(0)); try flushRecordedWav(file)
    }
    deinit { try? file.close() }
    static func header(_ count: Int) -> Data {
        var d = Data("RIFF".utf8)
        func u32(_ v: UInt32) { d += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func u16(_ v: UInt16) { d += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        u32(UInt32(36 + count * 2)); d += Data("WAVEfmt ".utf8); u32(16)
        u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d += Data("data".utf8); u32(UInt32(count * 2)); return d
    }
    private func rollback() throws {
        if let boundary = dirtyBoundary { try truncateBytes(file, boundary); dirtyBoundary = nil }
    }
    func append(_ samples: [Float]) throws {
        try rollback()
        guard count + samples.count <= (Int(UInt32.max) - 36) / 2 else { throw POSIXError(.EFBIG) }
        var d = Data(capacity: samples.count * 2)
        for s in samples {
            let value = s.isFinite ? min(1, max(-1, s)) : 0
            let v = Int16(max(-32768, min(32767, Int((value * 32768).rounded())))).littleEndian
            withUnsafeBytes(of: v) { d.append(contentsOf: $0) }
        }
        do { try file.seek(toOffset: UInt64(44 + count * 2)); try writeBytes(file, d); count += samples.count }
        catch {
            // Discard even a partially successful packet, back to the previous whole-sample boundary.
            dirtyBoundary = UInt64(44 + count * 2)
            try rollback(); throw error
        }
    }
    func end(at target: Int) throws {
        guard target >= 0 else { throw CaptureRuleError.invalid }
        try rollback()
        if count > target { try truncateBytes(file, UInt64(44 + target * 2)); count = target }
        while count < target { try append(Array(repeating: 0, count: min(sampleRate, target - count))) }
        try truncateBytes(file, UInt64(44 + target * 2))
        try file.seek(toOffset: 0); try file.write(contentsOf: Self.header(count)); try flushRecordedWav(file)
    }
}

/// Writing and recovery share the same selective fallback as the note store's atomic writes.
private func flushRecordedWav(_ file: FileHandle, fullSync: (Int32) -> Int32 = { fcntl($0, F_FULLFSYNC) },
                              synchronize: (FileHandle) throws -> Void = { try $0.synchronize() }) throws {
    if fullSync(file.fileDescriptor) != 0 {
        let code = errno
        if [ENOTSUP, EINVAL, ENOTTY].contains(code) { try synchronize(file) }
        else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    }
}
final class TimelineFile {
    let wav: WavWriter
    let url: URL
    var live: LiveTail
    let tolerance: Int
    init(url: URL, config: CaptureConfig,
         write: @escaping (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) },
         truncate: @escaping (FileHandle, UInt64) throws -> Void = { try $0.truncate(atOffset: $1) }) throws {
        self.url = url
        wav = try WavWriter(url, write: write, truncate: truncate); live = LiveTail(capacity: Int(config.live.keepSeconds * Double(sampleRate)))
        tolerance = config.alignToleranceMs * sampleRate / 1000
    }
    func append(_ samples: [Float], at position: Int) throws {
        let action = alignedWrite(end: wav.count, at: position, count: samples.count, tolerance: tolerance)
        var silence = action.silence
        while silence > 0 {
            let n = min(sampleRate, silence)
            try wav.append(Array(repeating: 0, count: n)); live.silence(n); silence -= n
        }
        let kept = Array(samples.dropFirst(action.drop))
        try wav.append(kept); live.append(kept)
    }
    func advanceSilence(to target: Int) throws {
        while wav.count < target {
            let count = min(sampleRate, target - wav.count)
            try wav.append(Array(repeating: 0, count: count)); live.silence(count)
        }
    }
    func end(at target: Int) throws {
        try wav.end(at: target)
        if target >= live.end { live.silence(target - live.end) }
        else {
            // Stop can trim samples already handed to the writer; rebuild the bounded final tail from disk.
            let capacity = live.samples.count
            let start = max(0, target - capacity)
            var replacement = LiveTail(capacity: capacity); replacement.end = start
            let samples = try readWav(url, offset: start, count: target - start)
            guard samples.count == target - start else { throw CocoaError(.fileReadCorruptFile) }
            replacement.append(samples)
            live = replacement
        }
    }
}

/// Counts only this writer's PCM16 mono format, including an unclosed recording's physical samples.
// spec: recording R14 R22
public func recordedSampleCount(_ url: URL) throws -> Int {
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 44,
          let h = try file.read(upToCount: 44), h.count == 44 else { throw CocoaError(.fileReadCorruptFile) }
    func u16(_ i: Int) -> Int { Int(h[i]) | Int(h[i + 1]) << 8 }
    func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
    guard h[0..<4] == Data("RIFF".utf8), h[8..<16] == Data("WAVEfmt ".utf8),
          u32(16) == 16, u16(20) == 1, u16(22) == 1, u32(24) == sampleRate,
          u32(28) == sampleRate * 2, u16(32) == 2, u16(34) == 16,
          h[36..<40] == Data("data".utf8) else { throw CocoaError(.fileReadCorruptFile) }
    return Int((info.st_size - 44) / 2)
}

/// Launch recovery uses the same PCM16 format and physical-EOF rule as the recorder.
// spec: recording R13 R14 R22
public func reconcileRecordedWav(_ url: URL, samples: Int) throws {
    try reconcileRecordedWav(url, samples: samples, fullSync: { fcntl($0, F_FULLFSYNC) })
}

// The internal overload lets regressions inject full-flush and fallback failures.
func reconcileRecordedWav(_ url: URL, samples: Int, fullSync: (Int32) -> Int32,
                          synchronize: (FileHandle) throws -> Void = { try $0.synchronize() }) throws {
    let existing = try recordedSampleCount(url)
    guard samples >= 0, samples <= (Int(UInt32.max) - 36) / 2 else { throw CaptureRuleError.invalid }
    let fd = Darwin.open(url.path, O_RDWR | O_NOFOLLOW)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? file.close() }
    try file.truncate(atOffset: UInt64(44 + min(existing, samples) * 2))
    try file.seekToEnd()
    var remaining = max(0, samples - existing)
    while remaining > 0 {
        let n = min(sampleRate, remaining); try file.write(contentsOf: Data(repeating: 0, count: n * 2)); remaining -= n
    }
    try file.truncate(atOffset: UInt64(44 + samples * 2))
    try file.seek(toOffset: 0); try file.write(contentsOf: WavWriter.header(samples))
    try flushRecordedWav(file, fullSync: fullSync, synchronize: synchronize)
}
