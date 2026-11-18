// The webhook's POST (docs/specs/webhook.md R4) against loopback.py on 127.0.0.1; no test reaches another host.
import Foundation
import Testing
@testable import DeliaNet

private let limits = WebhookLimits(requestSeconds: 2, maxAnswerBytes: 1024)

// spec: webhook R4
@Test func aPostCarriesTheBodyAsJSONAndGivesTheStatus() async throws {
    let server = try await Loopback(); defer { server.close() }
    let body = Data(#"{"text":"Delia: a test"}"#.utf8)
    #expect(await postWebhook(server.origin.appending(path: "hook-ok"), body: body, limits: limits, direct: true) == .success(204))
    let sent = try #require(try server.requests("hook-ok").first)
    #expect(sent["method"] as? String == "POST" && sent["body"] as? String == #"{"text":"Delia: a test"}"#)
    #expect((sent["headers"] as? [String: String])?["Content-Type"] == "application/json")
    #expect(await postWebhook(server.origin.appending(path: "hook-500"), body: body, limits: limits, direct: true) == .success(500))
}

// spec: webhook R4: no redirect is followed, also to the same host; the 3xx comes back as it is
@Test func aRedirectIsNeverFollowed() async throws {
    let server = try await Loopback(); defer { server.close() }
    #expect(await postWebhook(server.origin.appending(path: "hook-moved"), body: Data("{}".utf8), limits: limits, direct: true) == .success(302))
    #expect(try server.requests("hook-ok").isEmpty)
}

// spec: webhook R4: the whole request within `requestSeconds`, the answer within `maxAnswerBytes`, and no answer says why
@Test func aSlowLargeOrUnreachableWebhookSaysWhy() async throws {
    let server = try await Loopback(); defer { server.close() }
    let quick = WebhookLimits(requestSeconds: 0.5, maxAnswerBytes: 1024)
    #expect(await postWebhook(server.origin.appending(path: "hook-slow"), body: Data("{}".utf8), limits: quick, direct: true) == .failure(.timeout))
    #expect(await postWebhook(server.origin.appending(path: "hook-big"), body: Data("{}".utf8), limits: limits, direct: true) == .failure(.tooLarge))
    let closed = try #require(URL(string: "http://127.0.0.1:1/hook"))
    #expect(await postWebhook(closed, body: Data("{}".utf8), limits: limits, direct: true) == .failure(.network))
}
