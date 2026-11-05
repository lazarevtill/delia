import DeliaCore
import DeliaStore
import Foundation
import Testing

// spec: note R7
@Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_SCALE_TESTS"] == "1"))
func tenThousandHeadersAndOneTwoHourNote() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    struct Limits: Decodable { let scaleNotes: Int; let scaleLines: Int; let scaleLineMs: Int; let scaleSeconds: Double }
    let limits = try JSONDecoder().decode(Limits.self, from: Data(contentsOf: root.appending(path: "shared/config/mac-capture-checks.json")))
    let capture = try JSONDecoder().decode(CaptureConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/recording.json")))
    let folder = root.appending(path: "_prive/capture/scale/" + UUID().uuidString)
    let store = try NoteStore(dir: DataDir.at(folder), headerLimit: capture.mac.headerLimitBytes)
    for index in 1...limits.scaleNotes {
        var note = try await store.create(startMs: Int64(index), title: "Synthetic", startLocal: "2026-11-04 10:00")
        note.header.status = .ready
        if index == limits.scaleNotes {
            let lines = (0..<limits.scaleLines).map { n in
                ["id": "l\(n)", "speaker": "me", "startMs": n * limits.scaleLineMs,
                 "endMs": (n + 1) * limits.scaleLineMs, "text": "Synthetic transcript line"] as [String: Any]
            }
            let body: [String: Any] = ["myNotes": "Synthetic notes", "speakers": [["id": "me", "name": "Synthetic speaker", "color": 0, "isMe": true]], "lines": lines]
            note.body = try JSONDecoder().decode(NoteBody.self, from: JSONSerialization.data(withJSONObject: body))
            note.header.endMs = note.header.startMs + Int64(limits.scaleLines * limits.scaleLineMs)
        }
        try await store.save(note)
    }
    let clock = ContinuousClock()
    let listStart = clock.now
    let list = try await store.list()
    let listDuration = listStart.duration(to: clock.now)
    #expect(list.notes.count == limits.scaleNotes && list.unreadable == 0)
    let readStart = clock.now
    let note = try await store.load(String(limits.scaleNotes))
    let readDuration = readStart.duration(to: clock.now)
    #expect(note.body.lines.count == limits.scaleLines)
    func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
    let result: [String: Any] = ["notes": limits.scaleNotes, "lines": limits.scaleLines,
        "listSeconds": seconds(listDuration), "readSeconds": seconds(readDuration)]
    try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]).write(to: folder.appending(path: "result.json"))
    #expect(seconds(listDuration) <= limits.scaleSeconds)
    #expect(seconds(readDuration) <= limits.scaleSeconds)
}
