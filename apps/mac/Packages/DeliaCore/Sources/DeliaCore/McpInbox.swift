// Spec: docs/specs/mcp.md R2 R3 R11
import Foundation
import Synchronization

/// JSON-RPC ids distinguish numbers from strings. Compare the latter without Unicode normalization.
private enum RequestID: Equatable, Sendable {
    case number(String), text([UInt8])
    init?(_ value: Any?) {
        if let text = value as? String { self = .text(Array(text.utf8)) }
        else if let number = mcpInteger(value) { self = .number(number.stringValue) }
        else { return nil }
    }
}

/// The consumer alone uses the parsed Foundation value. The reader can still cancel
/// this request during a scan, without taking the message lock.
final class McpRequest: Sendable {
    let message: Mutex<Any?>
    fileprivate let id: RequestID?
    fileprivate let cancelled = Atomic(false)
    var stopped: Bool { cancelled.load(ordering: .relaxed) }

    fileprivate init(_ value: sending Any?, id: RequestID?) {
        message = Mutex(value)
        self.id = id
    }
}

/// A single blocking reader accepts notifications while the consumer processes
/// requests in order. No timer runs while the client is idle.
public final class McpInbox: Sendable {
    private let pending = Mutex<[McpRequest]>([])
    private let ready = DispatchSemaphore(value: 0)
    private let space = DispatchSemaphore(value: 0)

    public init(config: McpConfig) {
        // A failed write can abandon queued requests. libdispatch requires the
        // final count to be at least its initial value, including on that exit.
        for _ in 0..<config.limits.pendingRequests { space.signal() }
    }

    /// Called only by the reader. A nil line had invalid UTF-8.
    public func receive(_ line: String?) {
        if let line, line.unicodeScalars.allSatisfy(\.properties.isWhitespace) { return }
        let value = line.flatMap(McpServer.parse)
        var id: RequestID?
        if let object = value as? [String: Any], object["jsonrpc"] as? String == "2.0",
           let method = object["method"] as? String {
            guard let rawID = object["id"] else {
                if method == "notifications/cancelled", let params = object["params"] as? [String: Any],
                   params["reason"] == nil || params["reason"] is String, let target = RequestID(params["requestId"]) {
                    pending.withLock { queue in
                        for job in queue where job.id == target { job.cancelled.store(true, ordering: .relaxed) }
                    }
                }
                return
            }
            if method != "initialize" { id = RequestID(rawID) }
        }
        space.wait()
        let request = McpRequest(value, id: id)
        pending.withLock { $0.append(request) }
        ready.signal()
    }

    /// One final wake after the last request lets the consumer drain the queue and exit.
    public func finish() { ready.signal() }

    /// The first request stays in the queue, cancellable, until its reply is committed.
    public func serve(_ server: inout McpServer, emit: (String) -> Bool) {
        while true {
            ready.wait()
            guard let job = pending.withLock({ $0.first }) else { return }
            let reply = autoreleasepool { server.process(job) }
            let send = pending.withLock { !$0.removeFirst().stopped }
            space.signal()
            if send, let reply, !emit(reply) { return }
        }
    }
}
