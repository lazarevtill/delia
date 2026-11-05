import DeliaCore
import Foundation
import Testing

private let checkout = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
// spec: recording R13
@Test func sharedCaptureTimelineCases() throws {
    let folder = checkout.appending(path: "shared/fixtures/mac-capture")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["timeline.json"])
    let raw = try Data(contentsOf: folder.appending(path: "timeline.json"))
    let root = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
    #expect(Set(root.keys) == ["rules", "cases"])
    #expect(root["rules"] as? [String] == ["R13"])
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
