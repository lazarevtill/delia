// Spec: docs/specs/summary.md
// A summary engine's POST (R8): the wire request as it is, no redirect followed, connecting bounded by `connectSeconds`
// until the first body byte is sent, the whole request by `requestSeconds` and the answer by `maxAnswerBytes`.
import Foundation
import Synchronization

/// `connectTimeoutSeconds` of `shared/config/net.json`, and `requestSeconds` and `maxAnswerBytes` of `summary.json`.
public struct EngineLimits: Sendable {
    public var connectSeconds: Double, requestSeconds: Double, maxAnswerBytes: Int
    public init(connectSeconds: Double, requestSeconds: Double, maxAnswerBytes: Int) {
        self.connectSeconds = connectSeconds; self.requestSeconds = requestSeconds; self.maxAnswerBytes = maxAnswerBytes
    }
}

/// Why a request got no answer (R8).
public enum EngineSendError: String, Error, Sendable { case timeout, tooLarge, network }

/// R8: `body` POSTed to `url` with `headers` and `userAgent`: the answer's status and body, or why there is none. No redirect
/// is followed, so a 3xx comes back as it is. `direct`, for this computer or the user's own network, goes around a proxy;
/// any other host goes as the model downloads do. No cache, cookie, credential or language goes with it. `connectTimer`
/// waits out the connect bound; a test holds it, or fires it at once. A cancelled task cancels the request at once.
public func postEngine(_ url: URL, headers: [String: String], body: Data, userAgent: String, limits: EngineLimits, direct: Bool,
                       connectTimer: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) })
    async -> Result<(status: Int, body: Data), EngineSendError> {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
    configuration.waitsForConnectivity = false
    // An engine writes nothing until its answer is done: no read is bounded alone, only the whole request.
    configuration.timeoutIntervalForRequest = limits.requestSeconds; configuration.timeoutIntervalForResource = limits.requestSeconds
    if direct { configuration.connectionProxyDictionary = [:] }
    let watch = EngineWatch()
    let session = URLSession(configuration: configuration, delegate: watch, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"; request.httpBody = body
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("*", forHTTPHeaderField: "Accept-Language") // URLSession would send the user's languages
    // The connect bound runs at once up to its wait, so a timer already fired ends the request before anything is sent.
    let connect = Task.immediate { await connectTimer(limits.connectSeconds); if !Task.isCancelled { watch.end(unsentOnly: true) } }
    let deadline = Task { try await Task.sleep(for: .seconds(limits.requestSeconds)); watch.end(unsentOnly: false) }
    defer { connect.cancel(); deadline.cancel() }
    if watch.late { return .failure(.timeout) }
    let work = Task { () async -> Result<(status: Int, body: Data), EngineSendError> in
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.network) }
            var answer = Data()
            for try await byte in bytes {
                guard answer.count < limits.maxAnswerBytes else { return .failure(.tooLarge) }
                answer.append(byte)
            }
            return .success((http.statusCode, answer))
        } catch { return .failure(watch.late ? .timeout : .network) }
    }
    watch.started(work)
    return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
}

/// The request's state across its delegate and its two bounds: whether a body byte was sent, whether a bound ended it, and
/// the task to cancel when one does. No redirect is followed.
private final class EngineWatch: NSObject, URLSessionTaskDelegate, Sendable {
    private struct State { var sent = false, late = false, work: Task<Result<(status: Int, body: Data), EngineSendError>, Never>? }
    private let state = Mutex(State())
    var late: Bool { state.withLock { $0.late } }
    func started(_ work: Task<Result<(status: Int, body: Data), EngineSendError>, Never>) {
        state.withLock { $0.work = work; if $0.late { work.cancel() } }
    }
    /// A bound passed: the connect bound only while no body byte was sent, the whole request's always.
    func end(unsentOnly: Bool) {
        state.withLock { if unsentOnly && $0.sent { return }; $0.late = true; $0.work?.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        state.withLock { $0.sent = true }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
