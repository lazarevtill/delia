// The update server's list and disk image against loopback.py (docs/specs/updates.md). No test reaches another host.
import CryptoKit
import Foundation
import Testing
@testable import DeliaNet

private let config = DownloadConfig(connectSeconds: 2, readSeconds: 2, redirects: 2, bufferBytes: 1024, renameAttempts: 2, renameRetryMs: 1, userAgent: "fixture")

// spec: updates R1 R2: a plain GET that says nothing about the user, bounded in size, with no redirect followed
@Test func theListIsReadWithNothingAboutTheUser() async throws {
    let server = try await Loopback(); defer { server.close() }
    let list = server.origin.appending(path: "model")
    #expect(try await fetchUpdateList(list, maxBytes: 4096, config: config).count == 4096)
    let headers = try #require(server.requests("model").first?["headers"] as? [String: String])
    #expect(headers["User-Agent"] == "fixture" && headers["Accept-Language"] == "*" && headers["Cookie"] == nil)
    await #expect(throws: ModelDownloadError.response) { try await fetchUpdateList(list, maxBytes: 4095, config: config) }
    await #expect(throws: ModelDownloadError.response) { try await fetchUpdateList(server.origin.appending(path: "hop-relative"), maxBytes: 4096, config: config) }
}

// spec: updates R3: the image downloads into its folder with the size and sha256 the list names, goes on from its `.part`, and only
// an update's downloader takes a file no commit names
@Test func theDiskImageDownloadsAndGoesOn() async throws {
    let server = try await Loopback(); defer { server.close() }
    let body = Data((0..<4096).map { UInt8($0 % 256) }), hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
    // The test origin serves the last path component, which here names the server's behaviour.
    func row(_ file: String, _ hash: String) throws -> DownloadRow {
        DownloadRow(image: file, size: 4096, sha256: hash, server: try #require(URL(string: "https://updates.example/sub")), folder: "updates")
    }
    let image = try row("model", hash)
    #expect(image.url.absoluteString == "https://updates.example/sub/files/model" && image.allowedRedirectHosts.isEmpty)
    let folder = server.root.appending(path: "updates")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try body.prefix(1000).write(to: folder.appending(path: "model.part"))
    let downloader = ModelDownloader(root: server.root, config: config, pinned: false, testOrigin: server.origin)
    try await downloader.install(image)
    #expect(try Data(contentsOf: folder.appending(path: "model")) == body)
    #expect(try server.requests("model").first?["range"] as? String == "bytes=1000-")
    await #expect(throws: ModelDownloadError.checksum) { try await downloader.install(row("bad", hash)) }
    await #expect(throws: ModelDownloadError.redirect) { try await downloader.install(row("hop", hash)) }
    await #expect(throws: ModelDownloadError.manifest) { try await ModelDownloader(root: server.root, config: config, testOrigin: server.origin).install(image) }
}
