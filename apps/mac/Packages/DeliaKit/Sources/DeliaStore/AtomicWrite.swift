// Whole-file writes that never leave a half-written file behind (docs/architecture/storage.md).

import Foundation
import Synchronization
import Darwin

/// Makes each temp name unique, so two writers of one path never share a temp file.
private let nextTemp = Atomic<UInt64>(0)

/// Writes `data` to an exclusive temp file `<name>.<pid>.<n>.<uuid>.tmp` in the same folder, flushes it, then renames it
/// over `url`.
public func writeAtomic(_ data: Data, to url: URL) throws {
    let n = nextTemp.add(1, ordering: .relaxed).oldValue
    let temp = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent).\(getpid()).\(n).\(UUID().uuidString).tmp")
    try writeAtomic(data, to: url, temp: temp)
}

/// The supplied candidate makes exclusive creation testable even if its name is guessed.
func writeAtomic(_ data: Data, to url: URL, temp: URL) throws {
    let fd = open(temp.path(percentEncoded: false), O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(fd) }
    do {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                guard count > 0 else { throw POSIXError(.EIO) }
                offset += count
            }
        }
        try flushToDisk(fd)
        guard rename(temp.path(percentEncoded: false), url.path(percentEncoded: false)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    } catch {
        // Only remove a candidate we created; a failed exclusive open must leave the existing entry alone.
        unlink(temp.path(percentEncoded: false))
        throw error
    }
}

/// `F_FULLFSYNC`, as Rust's `sync_all` does on macOS: a plain `fsync` can leave the data in the drive's cache. A volume that
/// refuses it gets `fsync`; any other error is thrown.
public func flushToDisk(_ fd: Int32) throws {
    if fcntl(fd, F_FULLFSYNC) != 0 {
        let code = errno
        switch code {
        case ENOTSUP, EINVAL, ENOTTY:
            guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        default: throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}

/// Removes regular, nonsymlink temp files of killed writes, including the older names without a UUID.
/// Delia runs once at a time, so at launch none of them is being written.
func removeStaleTemps(in folder: URL) {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    for name in names where isTempName(name) {
        let url = folder.appending(path: name)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        if values?.isRegularFile == true && values?.isSymbolicLink != true {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// `<name>.<digits>.<digits>.<uuid>.tmp`, or the older `<name>.<digits>.<digits>.tmp`.
private func isTempName(_ name: String) -> Bool {
    guard name.hasSuffix(".tmp") else { return false }
    let parts = name.split(separator: ".", omittingEmptySubsequences: false)
    let digits = { (part: Substring) in !part.isEmpty && part.utf8.allSatisfy { (0x30...0x39).contains($0) } }
    guard parts.count >= 4 else { return false }
    let hasUUID = parts[parts.count - 2].count == 36 && UUID(uuidString: String(parts[parts.count - 2])) != nil
    let suffixCount = hasUUID ? 4 : 3
    return parts.count > suffixCount && digits(parts[parts.count - suffixCount]) && digits(parts[parts.count - suffixCount + 1])
        && !parts.dropLast(suffixCount).joined(separator: ".").isEmpty
}
