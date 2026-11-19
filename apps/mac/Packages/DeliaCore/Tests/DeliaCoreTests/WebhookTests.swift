import DeliaCore
import Foundation
import Testing

// Replays `shared/fixtures/webhook/webhook.json` (docs/specs/webhook.md) through the address (R1) and the body (R2), as
// Windows' `webhook_fixtures.rs` does.
private let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/fixtures/webhook/webhook.json")

private func load() throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
}

// spec: webhook R1
@Test func anAddressIsTakenAsTypedOrRefusedWithWhy() throws {
    let root = try load()
    let cases = try #require(root["urls"] as? [[String: Any]])
    #expect(!cases.isEmpty)
    for c in cases {
        let text = try #require(c["text"] as? String), expected = try #require(c["expected"] as? [String: String])
        if let url = expected["url"] {
            #expect((try? webhookURL(text).get()) == url, "\(text)")
            #expect(webhookHost(text) == expected["host"], "\(text)")
        } else {
            guard case .failure(let error) = webhookURL(text) else { Issue.record("\(text) was taken"); continue }
            #expect(error.rawValue == expected["error"], "\(text)")
        }
    }
}

// spec: webhook R2
@Test func aCallGoesAsJSONOrAsASlackMessage() throws {
    let root = try load(), label = try #require(root["minutesLabel"] as? String)
    #expect(root["rules"] as? [String] == ["R1", "R2"])
    let cases = try #require(root["payloads"] as? [[String: Any]])
    #expect(!cases.isEmpty)
    for c in cases {
        let call = try #require(c["call"] as? [String: Any])
        let lines = try #require(call["lines"] as? [[String: Any]]).map { l in
            WebhookLine(speaker: l["speaker"] as? String ?? "", start: l["start"] as? String ?? "", startMs: (l["startMs"] as? NSNumber)?.int64Value ?? -1,
                        text: l["text"] as? String ?? "")
        }
        let title = try #require(call["title"] as? String), start = try #require(call["start"] as? String)
        let startMs = try #require(call["startMs"] as? NSNumber), minutes = try #require(call["minutes"] as? Int)
        let people = try #require(call["people"] as? [String]), myNotes = try #require(call["myNotes"] as? String)
        let value = WebhookCall(title: title, start: start, startMs: startMs.int64Value, minutes: minutes, people: people,
                                agenda: call["agenda"] as? String, myNotes: myNotes, summary: call["summary"] as? String, lines: lines)
        let format = try #require(WebhookFormat(rawValue: c["format"] as? String ?? ""))
        let chars = try #require(c["slackChars"] as? Int), expected = try #require(c["expected"] as? NSDictionary)
        let body = try webhookBody(value, format: format, minutesLabel: label, slackChars: chars)
        let got = try #require(JSONSerialization.jsonObject(with: body) as? NSDictionary)
        #expect(got == expected, "\(c["name"] ?? "")")
    }
}

// spec: webhook R3
@Test func theTestCarriesOneFixedLineAndNoCall() throws {
    let json = try #require(JSONSerialization.jsonObject(with: try webhookTestBody(format: .json, line: "Delia: a test")) as? NSDictionary)
    #expect(json == ["test": true, "text": "Delia: a test"] as NSDictionary)
    let slack = try #require(JSONSerialization.jsonObject(with: try webhookTestBody(format: .slack, line: "Delia: a test")) as? NSDictionary)
    #expect(slack == ["text": "Delia: a test"] as NSDictionary)
}

// spec: webhook R1: this computer and the user's own network, as the summary's R7 says, and nothing else
@Test func onlyThisComputerOrTheUsersOwnNetworkTakesHTTP() {
    for host in ["localhost", "LOCALHOST", "127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.20", "169.254.1.1",
                 "::1", "[::1]", "fd12:3456::1", "fe80::1"] {
        #expect(isLocalHost(host), "\(host)")
    }
    for host in ["example.com", "8.8.8.8", "172.32.0.1", "192.169.0.1", "2001:db8::1", "fd", "localhost.example.com", "127.0.0.1.example.com"] {
        #expect(!isLocalHost(host), "\(host)")
    }
}

// spec: summary R12: this Mac alone, a server the user runs on it, is `localhost` or a loopback address, never the user's network
@Test func onlyLocalhostAndALoopbackAreThisMac() {
    for host in ["localhost", "LOCALHOST", "localhost.", "LOCALHOST.", "127.0.0.1", "127.1.2.3", "::1", "[::1]"] {
        #expect(isLoopbackHost(host), "\(host)")
    }
    for host in ["10.1.2.3", "192.168.1.20", "169.254.1.1", "fd12:3456::1", "fe80::1", "example.com", "localhost.example.com",
                 "localhost.example.com.", "localhost..", "xlocalhost.", "::2"] {
        #expect(!isLoopbackHost(host), "\(host)")
    }
}
