// Whole-file writes that never leave a half-written file behind (docs/architecture/storage.md).

import Foundation
import Synchronization

/// Makes each temp name unique, so two writers of one path never share a temp file.
private let nextTemp = Atomic<UInt64>(0)

/// Writes `data` to a temp file `<name>.<pid>.<n>.tmp` in the same folder, flushes it to the disk, then renames it
/// over `url`.
public func writeAtomic(_ data: Data, to url: URL) throws {
    let n = nextTemp.add(1, ordering: .relaxed).oldValue
    let temp = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent).\(getpid()).\(n).tmp")
    do {
        try data.write(to: temp)
        try flush(temp)
        guard rename(temp.path(percentEncoded: false), url.path(percentEncoded: false)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    } catch {
        try? FileManager.default.removeItem(at: temp)
        throw error
    }
}

/// `F_FULLFSYNC`, as Rust's `sync_all` does on macOS: a plain `fsync` can leave the data in the drive's cache.
private func flush(_ url: URL) throws {
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }
    if fcntl(file.fileDescriptor, F_FULLFSYNC) != 0 {
        let code = errno
        switch code {
        case ENOTSUP, EINVAL, ENOTTY: try file.synchronize()  // a volume that has no F_FULLFSYNC
        default: throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}

/// Removes the temp files `writeAtomic` leaves when Delia is killed mid-write: `<name>.<pid>.<n>.tmp` in `folder`.
/// Delia runs once at a time, so at launch none of them is being written.
func removeStaleTemps(in folder: URL) {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    for name in names where isTempName(name) {
        let url = folder.appending(path: name)
        if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// `<name>.<digits>.<digits>.tmp`, as `writeAtomic` names its temp files.
private func isTempName(_ name: String) -> Bool {
    let parts = name.split(separator: ".", omittingEmptySubsequences: false)
    let digits = { (part: Substring) in !part.isEmpty && part.utf8.allSatisfy { (0x30...0x39).contains($0) } }
    return parts.count >= 4 && parts.last == "tmp" && digits(parts[parts.count - 2]) && digits(parts[parts.count - 3])
        && !parts.dropLast(3).joined(separator: ".").isEmpty
}
