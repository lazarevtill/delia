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
/// any other host goes as the model downloads do. No cache, cookie, credential or language goes with it. `timer` waits out
/// each bound, the connect bound's and the whole request's; a test holds it, or fires it at once. A cancelled task cancels
/// the request at once.
public func postEngine(_ url: URL, headers: [String: String], body: Data, userAgent: String, limits: EngineLimits, direct: Bool,
                       timer: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) })
    async -> Result<(status: Int, body: Data), EngineSendError> {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
    configuration.waitsForConnectivity = false
    // An engine writes nothing until its answer is done: no read is bounded alone, only the whole request.
    configuration.timeoutIntervalForRequest = limits.requestSeconds; configuration.timeoutIntervalForResource = limits.requestSeconds
    if direct { configuration.connectionProxyDictionary = [:] }
    let watch = EngineWatch(configuration, maxAnswerBytes: limits.maxAnswerBytes)
    defer { watch.end(.network, unsentOnly: false) } // closes the session; a request that ended keeps its answer
    var request = URLRequest(url: url)
    request.httpMethod = "POST"; request.httpBody = body
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("*", forHTTPHeaderField: "Accept-Language") // URLSession would send the user's languages
    // Each bound runs at once up to its wait, so a timer already fired ends the request before anything is sent.
    let connect = Task.immediate { await timer(limits.connectSeconds); if !Task.isCancelled { watch.end(.timeout, unsentOnly: true) } }
    let deadline = Task.immediate { await timer(limits.requestSeconds); if !Task.isCancelled { watch.end(.timeout, unsentOnly: false) } }
    defer { connect.cancel(); deadline.cancel() }
    return await watch.run(request)
}

/// One request's session and its state. A bound that passes, or a cancel, closes the session at once under the lock the
/// request is started under, so a request never starts, or goes on, once its run has ended. No redirect is followed.
final class EngineWatch: NSObject, URLSessionDataDelegate, Sendable {
    typealias Answer = Result<(status: Int, body: Data), EngineSendError>
    private struct State {
        var session: URLSession?, continuation: CheckedContinuation<Answer, Never>?
        var sent = false, ended: EngineSendError?, tooLarge = false, answer = Data()
        let maxAnswerBytes: Int
    }
    private let state: Mutex<State>

    init(_ configuration: URLSessionConfiguration, maxAnswerBytes: Int) {
        state = Mutex(State(maxAnswerBytes: maxAnswerBytes))
        super.init()
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        state.withLock { $0.session = session }
    }
    /// Whether the session is still open.
    var open: Bool { state.withLock { $0.session != nil } }

    /// `request` sent, unless the run already ended; its answer, or why there is none.
    func run(_ request: URLRequest) async -> Answer {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.withLock { s in
                    guard s.ended == nil, let session = s.session else { return continuation.resume(returning: .failure(s.ended ?? .network)) }
                    s.continuation = continuation
                    session.dataTask(with: request).resume()
                }
            }
        } onCancel: { end(.network, unsentOnly: false) }
    }
    /// The run ends with `outcome` and its session closes, unless `unsentOnly` and a body byte was sent: the connect bound
    /// ends there.
    func end(_ outcome: EngineSendError, unsentOnly: Bool) {
        state.withLock { s in
            if unsentOnly && s.sent { return }
            let outcome = s.ended ?? outcome
            s.ended = outcome
            s.session?.invalidateAndCancel(); s.session = nil
            s.continuation?.resume(returning: .failure(outcome)); s.continuation = nil
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        state.withLock { $0.sent = true }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        state.withLock { s in
            if s.answer.count + data.count > s.maxAnswerBytes { s.tooLarge = true; dataTask.cancel() } else { s.answer.append(data) }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        state.withLock { s in
            let status = (task.response as? HTTPURLResponse)?.statusCode
            let answer: Answer = if s.tooLarge { .failure(.tooLarge) }
                else if (error as? URLError)?.code == .timedOut { .failure(.timeout) }
                else if let status, error == nil { .success((status, s.answer)) }
                else { .failure(.network) }
            s.continuation?.resume(returning: answer); s.continuation = nil
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
