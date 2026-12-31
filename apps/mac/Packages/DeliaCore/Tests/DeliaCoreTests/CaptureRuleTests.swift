import DeliaCore
import Foundation
import Testing

// Public note payloads must be constructible through ordinary import DeliaCore.
@Test func notePayloadsCanBeConstructedOutsideDeliaCore() {
    let voicePrint = StoredVoicePrint(model: "test-model", q15: [-120, 0, 340])
    #expect(voicePrint.model == "test-model")
    #expect(voicePrint.q15 == [-120, 0, 340])

    let speaker = NoteSpeaker(id: "speaker-1", name: "Person 1", color: 3, isMe: false, voicePrint: voicePrint)
    #expect(speaker.id == "speaker-1")
    #expect(speaker.name == "Person 1")
    #expect(speaker.color == 3)
    #expect(!speaker.isMe)
    #expect(speaker.voicePrint == voicePrint)
    let me = NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)
    #expect(me.isMe)
    #expect(me.voicePrint == nil)

    let line = NoteLine(id: "line-1", speaker: speaker.id, startMs: 120, endMs: 450, text: "Hello")
    #expect(line.id == "line-1")
    #expect(line.speaker == "speaker-1")
    #expect(line.startMs == 120)
    #expect(line.endMs == 450)
    #expect(line.text == "Hello")
}

private let checkout = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
// spec: recording R13 R36
@Test func sharedCaptureTimelineCases() throws {
    let folder = checkout.appending(path: "shared/fixtures/mac-capture")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["devices.json", "timeline.json"])
    let raw = try Data(contentsOf: folder.appending(path: "timeline.json"))
    let root = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
    #expect(Set(root.keys) == ["rules", "cases"])
    #expect(root["rules"] as? [String] == ["R13", "R36"])
    let cases = try #require(root["cases"] as? [[String: Int]])
    #expect(!cases.isEmpty)
    for c in cases {
        #expect(Set(c.keys) == ["end", "at", "count", "tolerance", "silence", "drop"])
        let result = alignedWrite(end: try #require(c["end"]), at: try #require(c["at"]), count: try #require(c["count"]), tolerance: try #require(c["tolerance"]))
        #expect(result.silence == c["silence"] && result.drop == c["drop"])
    }
}
// spec: recording R31
@Test func sharedRetentionCases() throws {
    // A subset, not the complete recording family. Keep recording/mac pending until the pipeline replay lands.
    let path = checkout.appending(path: "shared").appending(path: "fixtures").appending(path: "recording").appending(path: "retention.json")
    let data = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
    #expect(Set(data.keys) == ["rules", "cases"] && data["rules"] as? [String] == ["R31"])
    let cases = try #require(data["cases"] as? [[String: Any]])
    #expect(!cases.isEmpty)
    for c in cases {
        #expect(Set(c.keys) == ["name", "budget", "notes", "swept"])
        let entries = try #require(c["notes"] as? [[String: Any]])
        let notes = try entries.map { n in
            #expect(Set(n.keys).isSubset(of: ["id", "startMs", "status", "bytes", "stuck"]))
            let rawStatus = try #require(n["status"] as? String)
            let status = try #require(NoteStatus(rawValue: rawStatus))
            return RetainedAudio(id: try #require(n["id"] as? String), startMs: try #require(n["startMs"] as? Int64),
                status: status,
                bytes: try #require(n["bytes"] as? Int64), stuck: n["stuck"] as? Bool ?? false)
        }
        #expect(retentionOrder(notes, budget: try #require(c["budget"] as? Int64)) == (c["swept"] as? [String]))
    }
}
// spec: recording R43
@Test func sharedRetentionAgeCases() throws {
    // The days kept: audio older than the cut-off goes first, whatever the budget, then the budget's sweep.
    let data = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: checkout.appending(path: "shared/fixtures/retention/age.json"))) as? [String: Any])
    #expect(Set(data.keys) == ["rules", "cases"] && data["rules"] as? [String] == ["R43"])
    let cases = try #require(data["cases"] as? [[String: Any]])
    #expect(!cases.isEmpty)
    for c in cases {
        #expect(Set(c.keys) == ["name", "budget", "beforeMs", "notes", "swept"])
        let entries = try #require(c["notes"] as? [[String: Any]])
        let notes = try entries.map { n in
            let status = try #require(NoteStatus(rawValue: n["status"] as? String ?? ""))
            return RetainedAudio(id: try #require(n["id"] as? String), startMs: try #require(n["startMs"] as? Int64),
                                 status: status, bytes: try #require(n["bytes"] as? Int64))
        }
        let remaining = Dictionary(uniqueKeysWithValues: zip(notes, entries).map { ($0.id, $1["bytesLeft"] as? Int64 ?? 0) })
        var order: [String] = []
        sweepInOrder(notes, budget: try #require(c["budget"] as? Int64), before: c["beforeMs"] as? Int64) { note in
            order.append(note.id)
            return remaining[note.id]!
        }
        #expect(order == (c["swept"] as? [String]), "\(c["name"] ?? "")")
    }
}

// Which microphones are offered, in which order and how many, and when the headphones tip shows, over real-looking
// devices: built-in, AirPods, Bluetooth, USB, iPhone and the headphone jack offered; aggregates, Delia's own, app-made
// devices, AirPlay, an unknown transport and devices without input never.
// spec: recording R41
@Test func sharedMicrophoneChoiceCases() throws {
    struct Choice: Decodable { let uid: String; let kind: MicrophoneKind }
    struct Tip: Decodable { let microphone: String; let output: String; let shown: Bool }
    struct Fixture: Decodable { let rules: [String]; let limit: Int; let devices: [AudioDevice]; let choices: [Choice]; let tip: [Tip] }
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: checkout.appending(path: "shared/fixtures/mac-capture/devices.json")))
    #expect(fixture.rules == ["R41"])
    let offered = microphoneChoices(fixture.devices, limit: fixture.limit)
    #expect(offered.map(\.device.uid) == fixture.choices.map(\.uid) && offered.map(\.kind) == fixture.choices.map(\.kind))
    #expect(microphoneChoices(fixture.devices, limit: 100).last.map { ($0.device.uid, $0.kind) }! == ("BuiltInHeadphoneInputDevice", .headphones))
    let byUID = Dictionary(uniqueKeysWithValues: fixture.devices.map { ($0.uid, $0) })
    for tip in fixture.tip {
        #expect(suggestsHeadphones(microphone: byUID[tip.microphone], output: byUID[tip.output]) == tip.shown, "\(tip.microphone) \(tip.output)")
    }
}
