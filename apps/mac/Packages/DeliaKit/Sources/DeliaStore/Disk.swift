// Free space on a volume, for the `disk-space` setup step (docs/specs/setup.md, R12).

import Foundation

/// Bytes available for important use on the volume that holds `url`, which counts the space macOS frees on demand.
public func freeBytes(_ url: URL) throws -> Int64 {
    var url = url
    url.removeAllCachedResourceValues()  // a URL keeps the values it read; the space is read now
    guard let bytes = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        .volumeAvailableCapacityForImportantUsage
    else {
        throw CocoaError(.fileReadUnknown)
    }
    return bytes
}
