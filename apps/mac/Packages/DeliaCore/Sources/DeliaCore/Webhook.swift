// Spec: docs/specs/webhook.md
// A webhook the user sets (R1, R2, R3): its address as it is used, and what a call becomes on the wire, as JSON or as a
// Slack message, as Windows' `delia-net/src/webhook.rs`.
import Darwin
import Foundation

/// R1: why an address is refused, in the fixture's words.
public enum WebhookAddressError: String, Error, Sendable {
    case invalid, scheme, userinfo, query, insecure
}

/// R1: the address as it is used, trimmed and its scheme in lower case, the rest as typed; or why it is refused: not a
/// URL with a host, another scheme than `https` (or `http` to this computer or the user's own network), a user name or
/// password in it, or a fragment.
public func webhookURL(_ text: String) -> Result<String, WebhookAddressError> {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.contains("#") { return .failure(.query) }
    guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), let host = parts.host, !host.isEmpty,
          text.lowercased().hasPrefix(scheme + "://") else { return .failure(.invalid) }
    if parts.user != nil || parts.password != nil { return .failure(.userinfo) }
    switch scheme {
    case "https": break
    case "http" where isLocalHost(host): break
    case "http": return .failure(.insecure)
    default: return .failure(.scheme)
    }
    return .success(scheme + text.dropFirst(scheme.count))
}

/// R1: the host of an address `webhookURL` takes, in lower case: what the pages name, and what it is saved for.
public func webhookHost(_ text: String) -> String? {
    guard case .success(let url) = webhookURL(text) else { return nil }
    return URLComponents(string: url)?.host?.lowercased()
}

/// This Mac alone (summary R12): `localhost`, with its root's dot or not, or a loopback address, where a server the user runs
/// on the Mac is reached.
public func isLoopbackHost(_ host: String) -> Bool {
    if ["localhost", "localhost."].contains(host.lowercased()) { return true }
    let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    var v4 = in_addr(), v6 = in6_addr()
    if inet_pton(AF_INET, bare, &v4) == 1 { return UInt32(bigEndian: v4.s_addr) >> 24 == 127 }
    return inet_pton(AF_INET6, bare, &v6) == 1 && withUnsafeBytes(of: v6) { Array($0) } == Array(repeating: 0, count: 15) + [1]
}

/// This Mac, reached directly (summary R25's Mac line): `localhost` or a loopback address, never `localhost.` with its root's
/// dot, which the network layer may send through a proxy. What the automatic summary and its switch take as on this Mac.
public func writesOnThisMac(host: String) -> Bool { isLoopbackHost(host) && isLocalHost(host) }

/// This computer or the user's own network (summary R7): `localhost`, a loopback, private or link-local address.
public func isLocalHost(_ host: String) -> Bool {
    if host.lowercased() == "localhost" { return true }
    let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    var v4 = in_addr(), v6 = in6_addr()
    if inet_pton(AF_INET, bare, &v4) == 1 {
        let a = UInt32(bigEndian: v4.s_addr), first = a >> 24, second = (a >> 16) & 0xff
        return first == 127 || first == 10 || (first == 172 && (16...31).contains(second)) || (first == 192 && second == 168)
            || (first == 169 && second == 254)
    }
    if inet_pton(AF_INET6, bare, &v6) == 1 {
        let bytes = withUnsafeBytes(of: v6) { Array($0) }
        let loopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
        return loopback || bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
    }
    return false
}

/// R2: what a webhook gets in the body of its POST.
public enum WebhookFormat: String, Sendable, Codable, CaseIterable {
    case json, slack
}

/// R2: one transcript line as it goes: the speaker's name, the start as the export writes it and in ms, and its words.
public struct WebhookLine: Sendable {
    public var speaker: String, start: String, startMs: Int64, text: String
    public init(speaker: String, start: String, startMs: Int64, text: String) {
        self.speaker = speaker; self.start = start; self.startMs = startMs; self.text = text
    }
}

/// R2: a call as it goes.
public struct WebhookCall: Sendable {
    public var title: String, start: String, startMs: Int64, minutes: Int, people: [String], agenda: String?, myNotes: String
    public var summary: String?, lines: [WebhookLine]
    public init(title: String, start: String, startMs: Int64, minutes: Int, people: [String], agenda: String?, myNotes: String,
                summary: String?, lines: [WebhookLine]) {
        self.title = title; self.start = start; self.startMs = startMs; self.minutes = minutes; self.people = people
        self.agenda = agenda; self.myNotes = myNotes; self.summary = summary; self.lines = lines
    }
}

/// R2: the body for `format`: the call's fields as JSON, or as a Slack message, `*<title>*`, `<start> · <minutes>
/// <minutes label>`, a blank line and the summary trimmed, Slack's `&`, `<` and `>` escaped, cut to `slackChars`
/// characters (Unicode scalars, as Windows counts) with `…`.
public func webhookBody(_ call: WebhookCall, format: WebhookFormat, minutesLabel: String, slackChars: Int) throws -> Data {
    switch format {
    case .json:
        let object: [String: Any] = [
            "title": call.title, "start": call.start, "startMs": call.startMs, "minutes": call.minutes, "people": call.people,
            "agenda": call.agenda ?? NSNull(), "myNotes": call.myNotes, "summary": call.summary ?? NSNull(),
            "transcript": call.lines.map { ["speaker": $0.speaker, "start": $0.start, "startMs": $0.startMs, "text": $0.text] as [String: Any] },
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    case .slack:
        var text = "*" + slackEscaped(call.title) + "*\n" + slackEscaped(call.start) + " · " + String(call.minutes) + " " + minutesLabel
        let summary = (call.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty { text += "\n\n" + slackEscaped(summary) }
        let scalars = text.unicodeScalars
        if scalars.count > slackChars {
            var cut = String.UnicodeScalarView(); cut.append(contentsOf: scalars.prefix(max(0, slackChars - 1)))
            text = String(cut) + "…"
        }
        return try JSONSerialization.data(withJSONObject: ["text": text], options: [.sortedKeys])
    }
}

/// R3: Test's body, one fixed line with no call content.
public func webhookTestBody(format: WebhookFormat, line: String) throws -> Data {
    let object: [String: Any] = format == .json ? ["test": true, "text": line] : ["text": line]
    return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

/// R2: `&`, `<` and `>` as Slack's text takes them, so a call's words never become a mention or a link.
private func slackEscaped(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
}
