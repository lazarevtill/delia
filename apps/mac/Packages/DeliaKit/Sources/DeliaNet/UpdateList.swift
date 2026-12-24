// Spec: docs/specs/updates.md
// The GET of the update server's release list (R1, R2).
import Foundation

/// R1: the list at `url`, at most `maxBytes` of it (R2), with the User-Agent of every request and nothing about the user or
/// this Mac: no cache, cookie, credential or language goes with it, and no redirect is followed.
public func fetchUpdateList(_ url: URL, maxBytes: Int, config: DownloadConfig) async throws -> Data {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
    configuration.waitsForConnectivity = false
    configuration.timeoutIntervalForRequest = config.connectSeconds; configuration.timeoutIntervalForResource = config.readSeconds
    let watch = EngineWatch(configuration, maxAnswerBytes: maxBytes)
    defer { watch.end(.network, unsentOnly: false) } // closes the session
    var request = URLRequest(url: url)
    request.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("*", forHTTPHeaderField: "Accept-Language") // URLSession would send the user's languages
    guard case .success((200, let body)) = await watch.run(request) else { throw ModelDownloadError.response }
    return body
}

extension DownloadRow {
    /// R3: the disk image `file` of `server`, downloaded into `folder` of the downloader's root, with no redirect allowed. The
    /// server names it by its version, so its downloader is not `pinned`.
    public init(image file: String, size: Int, sha256: String, server: URL, folder: String) {
        self.init(name: folder + "/" + file, url: server.appending(path: "files").appending(path: file), sha256: sha256, size: size,
                  license: "", origin: "", allowedRedirectHosts: [])
    }
}
