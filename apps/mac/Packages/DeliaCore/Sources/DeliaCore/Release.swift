// Spec: docs/specs/updates.md
// The Mac's release list (R2): the version it names and its disk image.
import Foundation

public struct Release: Equatable, Sendable {
    public let version: String, file: String, size: Int, sha256: String

    private struct Listed: Decodable {
        struct Image: Decodable { let file: String, size: Int, sha256: String }
        let version: String, image: Image
        enum CodingKeys: String, CodingKey { case version, image = "macos-arm64" }
    }
    /// R2: nil for a list that names no disk image for the Mac, a version that is not three numbers, a file name that is not a
    /// plain one, or a size or sha256 that is none.
    public init?(list: Data) {
        guard let listed = try? JSONDecoder().decode(Listed.self, from: list) else { return nil }
        let image = listed.image
        guard listed.version.split(separator: ".", omittingEmptySubsequences: false).count == 3, versionAtLeast(listed.version, "0") == true,
              image.file.hasSuffix(".dmg"), image.file.utf8.allSatisfy({ plain.contains($0) }), image.size > 0,
              image.sha256.utf8.count == 64, image.sha256.utf8.allSatisfy({ hex.contains($0) }) else { return nil }
        version = listed.version; file = image.file; size = image.size; sha256 = image.sha256
    }
    /// R2: whether this release is newer than the `running` version; an older or the same one is never installed.
    public func newer(than running: String) -> Bool { versionAtLeast(running, version) == false }
}

private let hex = Set("0123456789abcdef".utf8)
private let plain = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-".utf8)
