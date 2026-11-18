// A summary engine's POST (docs/specs/summary.md R8) against loopback.py on 127.0.0.1; no test reaches another host.
import Foundation
import Testing
@testable import DeliaNet

private let limits = EngineLimits(connectSeconds: 2, requestSeconds: 5, maxAnswerBytes: 1024)
private let headers = ["content-type": "application/json", "x-api-key": "test-key"]
private let body = Data(#"{"model":"m","messages":[{"role":"user","content":"Звонок"}]}"#.utf8)
/// A timer that never fires, as when both bounds are far off.
private let held: @Sendable (Double) async -> Void = { _ in try? await Task.sleep(for: .seconds(3600)) }

// spec: summary R8: the body and the headers as sent, and the status and the body back
@Test func aRequestGoesAsAPostAndItsAnswerComesBack() async throws {
    let server = try await Loopback(); defer { server.close() }
    let answer = await postEngine(server.origin.appending(path: "engine-ok"), headers: headers, body: body, userAgent: "Delia", limits: limits, direct: true)
    #expect(try answer.get().status == 200 && answer.get().body == Data(#"{"ok": true}"#.utf8))
    let sent = try #require(try server.requests("engine-ok").first)
    let seen = Dictionary(((sent["headers"] as? [String: String]) ?? [:]).map { ($0.key.lowercased(), $0.value) }) { a, _ in a }
    #expect(sent["method"] as? String == "POST" && sent["body"] as? String == String(decoding: body, as: UTF8.self))
    #expect(seen["content-type"] == "application/json" && seen["x-api-key"] == "test-key" && seen["user-agent"] == "Delia")
    #expect(seen["cookie"] == nil && seen["accept-language"] == "*")
    let refused = await postEngine(server.origin.appending(path: "engine-401"), headers: headers, body: body, userAgent: "Delia", limits: limits, direct: true)
    #expect(try refused.get().status == 401 && refused.get().body == Data(#"{"error": {"message": "invalid x-api-key"}}"#.utf8))
}

// spec: summary R8: no redirect is followed, also to the same host; the 3xx comes back as it is
@Test func anEngineRedirectIsNeverFollowed() async throws {
    let server = try await Loopback(); defer { server.close() }
    let answer = await postEngine(server.origin.appending(path: "engine-moved"), headers: headers, body: body, userAgent: "Delia", limits: limits, direct: true)
    #expect(try answer.get().status == 302)
    #expect(try server.requests("engine-ok").isEmpty)
}

// spec: summary R8: the whole request within one deadline; the connect bound ends at the first body byte sent, so a slow
// engine is waited for, and a bound that passed before any byte was sent is a timeout
@Test func theDeadlineAndTheConnectBound() async throws {
    let server = try await Loopback(); defer { server.close() }
    let slow = server.origin.appending(path: "engine-slow")
    let late = await postEngine(slow, headers: headers, body: body, userAgent: "Delia",
                                limits: EngineLimits(connectSeconds: 2, requestSeconds: 0.5, maxAnswerBytes: 1024), direct: true, timer: held)
    #expect(late.map(\.status) == .failure(.timeout))
    let waited = await postEngine(slow, headers: headers, body: body, userAgent: "Delia",
                                  limits: EngineLimits(connectSeconds: 1, requestSeconds: 5, maxAnswerBytes: 1024), direct: true)
    #expect(try waited.get().status == 200, "the connect bound ended when the body was sent")
    let before = try server.requests("engine-ok").count
    let unsent = await postEngine(server.origin.appending(path: "engine-ok"), headers: headers, body: body, userAgent: "Delia", limits: limits,
                                  direct: true, timer: { _ in })
    #expect(unsent.map(\.status) == .failure(.timeout))
    #expect(try server.requests("engine-ok").count == before, "nothing was sent")
}

// spec: summary R8: an answer over `maxAnswerBytes` is refused, and a closed port is no connection
@Test func aLargeAnswerOrAClosedPortSaysWhy() async throws {
    let server = try await Loopback(); defer { server.close() }
    let large = await postEngine(server.origin.appending(path: "engine-large"), headers: headers, body: body, userAgent: "Delia", limits: limits, direct: true)
    #expect(large.map(\.status) == .failure(.tooLarge))
    let fits = await postEngine(server.origin.appending(path: "engine-large"), headers: headers, body: body, userAgent: "Delia",
                                limits: EngineLimits(connectSeconds: 2, requestSeconds: 5, maxAnswerBytes: 4096), direct: true)
    #expect(try fits.get().body.count == 4096)
    let closed = try #require(URL(string: "http://127.0.0.1:1/engine-ok"))
    #expect(await postEngine(closed, headers: headers, body: body, userAgent: "Delia", limits: limits, direct: true).map(\.status) == .failure(.network))
}

// spec: summary R8: a cancelled task ends the request at once
@Test func aCancelledTaskEndsTheRequestAtOnce() async throws {
    let server = try await Loopback(); defer { server.close() }
    let started = ContinuousClock.now
    let run = Task { await postEngine(server.origin.appending(path: "engine-slow"), headers: headers, body: body, userAgent: "Delia", limits: limits, direct: true) }
    try await Task.sleep(for: .milliseconds(200))
    run.cancel()
    #expect(await run.value.map(\.status) == .failure(.network))
    #expect(ContinuousClock.now - started < .seconds(2), "it did not wait for the answer, 2.5 s away")
}

// spec: summary R8: a bound that passes before the request is registered closes the session at once, and the request that
// starts after it sends nothing
@Test func aBoundPassedBeforeTheRequestStartsSendsNothing() async throws {
    let server = try await Loopback(); defer { server.close() }
    let watch = EngineWatch(.ephemeral, maxAnswerBytes: 1024)
    #expect(watch.open)
    watch.end(.timeout, unsentOnly: true) // the connect bound, while no request is registered yet
    #expect(!watch.open, "the session went at once")
    var request = URLRequest(url: server.origin.appending(path: "engine-ok")); request.httpMethod = "POST"; request.httpBody = body
    #expect(await watch.run(request).map(\.status) == .failure(.timeout))
    try await Task.sleep(for: .milliseconds(200))
    #expect(try server.requests("engine-ok").isEmpty, "nothing was sent")
}

// spec: summary R8: a request the session itself times out, before Delia's own deadline, is a timeout too
@Test func aRequestTheSessionTimesOutIsATimeout() async throws {
    let server = try await Loopback(); defer { server.close() }
    let answer = await postEngine(server.origin.appending(path: "engine-slow"), headers: headers, body: body, userAgent: "Delia",
                                  limits: EngineLimits(connectSeconds: 2, requestSeconds: 0.5, maxAnswerBytes: 1024), direct: true, timer: held)
    #expect(answer.map(\.status) == .failure(.timeout))
}
