// Spec: docs/specs/webhook.md
// The webhook's POST (R4): the body as JSON to the address, no redirect followed, the whole request within
// `requestSeconds` and the answer within `maxAnswerBytes` of `shared/config/webhook.json`.
import Foundation
import Synchronization

/// `requestSeconds` and `maxAnswerBytes` of `shared/config/webhook.json`.
public struct WebhookLimits: Sendable, Decodable {
    public let requestSeconds: Double, maxAnswerBytes: Int
    public init(requestSeconds: Double, maxAnswerBytes: Int) { self.requestSeconds = requestSeconds; self.maxAnswerBytes = maxAnswerBytes }
}

/// Why a POST got no answer (R4).
public enum WebhookSendError: String, Error, Sendable {
    case timeout, tooLarge, network
}

/// R4: `body` POSTed to `url` with `content-type: application/json`: the answer's status, or why there is none. No
/// redirect is followed, so a 3xx comes back as it is. `direct`, for this computer or the user's own network, goes
/// around a proxy; any other host goes as the model downloads do. No cache, cookie, credential or language goes with it.
public func postWebhook(_ url: URL, body: Data, limits: WebhookLimits, direct: Bool) async -> Result<Int, WebhookSendError> {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
    configuration.waitsForConnectivity = false
    configuration.timeoutIntervalForRequest = limits.requestSeconds; configuration.timeoutIntervalForResource = limits.requestSeconds
    if direct { configuration.connectionProxyDictionary = [:] }
    let session = URLSession(configuration: configuration, delegate: RefuseAutomaticRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"; request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("*", forHTTPHeaderField: "Accept-Language") // URLSession would send the user's languages
    // The whole request, answer included, within `requestSeconds`.
    let late = Mutex(false)
    let deadline = Task {
        try await Task.sleep(for: .seconds(limits.requestSeconds))
        late.withLock { $0 = true }; session.invalidateAndCancel()
    }
    defer { deadline.cancel() }
    do {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { return .failure(.network) }
        var count = 0
        for try await _ in bytes {
            count += 1
            if count > limits.maxAnswerBytes { return .failure(.tooLarge) }
        }
        return .success(http.statusCode)
    } catch {
        return .failure(late.withLock { $0 } || (error as? URLError)?.code == .timedOut ? .timeout : .network)
    }
}
