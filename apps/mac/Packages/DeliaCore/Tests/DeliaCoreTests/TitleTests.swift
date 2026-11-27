// Replays the `clean` cases of `shared/fixtures/summary/title.json` (docs/specs/summary.md R27), with the file's own labels
// and limit, and pins the Mac's rule of when an engine writes a ready note's summary by itself (R25's Mac line).
import DeliaCore
import Foundation
import Testing

private let folder = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    .appending(path: "shared").appending(path: "fixtures/summary")

private struct TitleFixture: Decodable {
    struct Case: Decodable { let name: String; let answer: String; let expected: String? }
    let rules: [String]; let labels: [String]; let maxChars: Int; let clean: [Case]
}

// spec: summary R27: every answer becomes its title, or none, scalar by scalar
@Test func cleanFixturesMatch() throws {
    let data = try shaped(Data(contentsOf: folder.appending(path: "title.json")), SummaryShapes.title, "title.json")
    let f = try JSONDecoder().decode(TitleFixture.self, from: data)
    #expect(f.rules == ["R27"] && f.clean.count == 42)
    for c in f.clean {
        let title = cleanTitle(c.answer, labels: f.labels, maxChars: f.maxChars)
        #expect(title.map { Array($0.unicodeScalars) } == c.expected.map { Array($0.unicodeScalars) }, "\(c.name)")
    }
}

// spec: summary R25: a switch turned off writes nothing, on this Mac or elsewhere
@Test func turnedOffNeverWrites() {
    #expect(!autoOn(onThisMac: true, host: nil, chosen: (nil, false)))
    #expect(!autoOn(onThisMac: true, host: "localhost", chosen: ("localhost", false)))
    #expect(!autoOn(onThisMac: false, host: "api.openai.com", chosen: ("api.openai.com", false)))
}

// spec: summary R25: turned on, an engine elsewhere writes only while its saved address is at the host it was turned on for
@Test func turnedOnWritesOnlyForItsHost() {
    #expect(autoOn(onThisMac: false, host: "api.openai.com", chosen: ("api.openai.com", true)))
    #expect(!autoOn(onThisMac: false, host: "gpu.example.net", chosen: ("api.openai.com", true)))
    #expect(!autoOn(onThisMac: false, host: "api.openai.com", chosen: (nil, true)))
    // Compared scalar by scalar: a host written with a combining accent is another host.
    #expect(!autoOn(onThisMac: false, host: "caf\u{E9}.example", chosen: ("cafe\u{301}.example", true)))
}

// spec: summary R25: with no entry, or one turned on for another host, only an engine on this Mac writes by itself
@Test func noChoiceWritesOnlyOnThisMac() {
    #expect(autoOn(onThisMac: true, host: "localhost", chosen: nil))
    #expect(!autoOn(onThisMac: false, host: "api.anthropic.com", chosen: nil))
    #expect(autoOn(onThisMac: true, host: "127.0.0.1", chosen: ("gpu.example.net", true)))
}

// spec: summary R25: Apple's model has no address and writes by itself unless turned off
@Test func applesModelWritesUnlessTurnedOff() {
    #expect(autoOn(onThisMac: true, host: nil, chosen: nil))
    #expect(autoOn(onThisMac: true, host: nil, chosen: (nil, true)))
    #expect(!autoOn(onThisMac: true, host: nil, chosen: (nil, false)))
}

// spec: summary R25: a server with no saved address is no engine on this Mac and writes nothing by itself
@Test func aServerWithNoAddressWritesNothingByItself() {
    #expect(!autoOn(onThisMac: false, host: nil, chosen: nil))
    #expect(!autoOn(onThisMac: false, host: nil, chosen: (nil, true)))
}

// spec: summary R25: `localhost.` with its root's dot may go through a proxy, so it is not this Mac
@Test func localhostWithATrailingDotIsNotThisMac() {
    #expect(writesOnThisMac(host: "localhost") && writesOnThisMac(host: "LocalHost"))
    #expect(!writesOnThisMac(host: "localhost."))
    #expect(!writesOnThisMac(host: "localhost.example.com"))
}

// spec: summary R25: a loopback address is this Mac; one of the user's own network is another computer
@Test func aLoopbackAddressIsThisMacAndAPrivateOneIsNot() {
    for host in ["127.0.0.1", "127.5.6.7", "::1", "[::1]"] { #expect(writesOnThisMac(host: host), "\(host)") }
    for host in ["192.168.1.5", "10.0.0.2", "172.16.0.9", "169.254.1.1", "fd00::1", "api.openai.com", ""] {
        #expect(!writesOnThisMac(host: host), "\(host)")
    }
}
