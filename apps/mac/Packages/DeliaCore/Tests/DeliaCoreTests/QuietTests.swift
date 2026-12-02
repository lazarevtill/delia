import DeliaCore
import Foundation
import Testing

// The Mac's quiet (docs/specs/recording.md R34, detection.md R5): the clock replaying `shared/fixtures/quiet/clock.json` as
// Windows' `quiet.rs` does, "spoke" being a heard moment and "restart" one the Mac cannot vouch for; the wait a stop makes for
// it; and `shared/config/detection-mac.json`.
private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")

private struct Clock: Decodable {
    struct Step: Decodable { let spoke: Int?; let restart: Int?; let now: Int; let quiet: Int }
    struct Case: Decodable { let name: String; let steps: [Step] }
    let rules: [String]; let cases: [Case]
}

// spec: recording R34
@Test func theQuietClockReplaysTheSharedCases() throws {
    let data = try Data(contentsOf: shared.appending(path: "fixtures/quiet/clock.json"))
    // Every key is one this replay reads, so a field added to the fixture is not silently skipped here.
    let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(raw.keys) == ["rules", "cases"])
    for c in try #require(raw["cases"] as? [[String: Any]]) {
        for step in try #require(c["steps"] as? [[String: Any]]) { #expect(Set(step.keys).isSubset(of: ["spoke", "restart", "now", "quiet"])) }
    }
    let fixture = try JSONDecoder().decode(Clock.self, from: data)
    #expect(fixture.rules == ["R34"] && !fixture.cases.isEmpty)
    for c in fixture.cases {
        var clock = QuietClock()
        for (index, step) in c.steps.enumerated() {
            if let spoke = step.spoke { clock.spoke(spoke) }
            if let restart = step.restart { clock.restart(restart) }
            #expect(clock.quietMs(step.now) == step.quiet, "\(c.name): step \(index)")
        }
    }
}

// A stop waiting for quiet goes on with nothing to wait for, the computer's sound not recorded or not connected; waits while
// sound was heard within `needMs`, looking again at the moment the quiet would reach it, counted from the snapshot it was measured
// in, `ageMs` before now, but never sooner than `minWaitMs` after now, the next snapshot's; and goes on once it has, from a snapshot
// no older than twice `minWaitMs`.
// spec: detection R5 recording R34
@Test func aStopWaitsWhileSoundWasHeardWithinItsQuietAndGivesTheNextMoment() {
    func deadline(_ quiet: Int?, age: Int = 0) -> Int? { quietDeadline(quietMs: quiet, needMs: 60000, now: 1000, ageMs: age, minWaitMs: 1000) }
    #expect(deadline(nil) == nil, "no computer's sound to vouch for: it goes on")
    #expect(deadline(0) == 61000)
    #expect(deadline(0, age: 400) == 60600, "from the snapshot's own moment")
    #expect(deadline(59999) == 2000 && deadline(59999, age: 5000) == 2000, "never sooner than the next snapshot")
    #expect(deadline(60000) == nil && deadline(600_000) == nil)
    // A snapshot older than twice `minWaitMs` authorizes no stop, however quiet it was: newer sound may have come since.
    #expect(deadline(600_000, age: 2000) == nil && deadline(600_000, age: 2001) == 2000 && deadline(nil, age: 9000) == nil)
}

// The Mac's own detection values read and are checked: a heard time of whole seconds and a level below full scale, which a
// packet's RMS is held against, its two keys alone; an invalid file is a configuration fault.
// spec: detection R5 recording R34
@Test func theMacsDetectionConfigReadsAndAnInvalidOneIsRefused() throws {
    let url = shared.appending(path: "config/detection-mac.json")
    #expect(Set(try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]).keys) == ["callHeardSeconds", "heardLevelDbfs"])
    let shipped = try JSONDecoder().decode(DetectionMacConfig.self, from: Data(contentsOf: url))
    try shipped.validate()
    #expect(shipped.callHeardSeconds > 0 && shipped.heardRms > 0 && shipped.heardRms < 1)
    let twenty = try JSONDecoder().decode(DetectionMacConfig.self, from: Data(#"{"callHeardSeconds": 10, "heardLevelDbfs": -20}"#.utf8))
    #expect(abs(twenty.heardRms - 0.1) < 1e-6)
    for invalid in [#"{"callHeardSeconds": 0, "heardLevelDbfs": -50}"#, #"{"callHeardSeconds": 10, "heardLevelDbfs": 0}"#,
                    #"{"callHeardSeconds": 10, "heardLevelDbfs": 3}"#] {
        let config = try JSONDecoder().decode(DetectionMacConfig.self, from: Data(invalid.utf8))
        #expect(throws: CaptureRuleError.self, "\(invalid)") { try config.validate() }
    }
}

// The wait at a call's end is as long as Windows', `callEndQuietSeconds` of the shared `detection.json`, which the Mac's detection
// config decodes and checks: 0 waits for none, as on Windows, and a negative one is a configuration fault.
// spec: detection R5
@Test func theWaitsLengthComesFromTheSharedDetectionConfig() throws {
    let config = try JSONDecoder().decode(DetectionConfig.self, from: Data(contentsOf: shared.appending(path: "config/detection.json")))
    _ = try config.macRules()
    #expect(config.callEndQuietSeconds > 0)
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: shared.appending(path: "config/detection.json"))) as? [String: Any])
    #expect(config.callEndQuietMs == config.callEndQuietSeconds * 1000)
    json["callEndQuietSeconds"] = 60
    #expect(try JSONDecoder().decode(DetectionConfig.self, from: JSONSerialization.data(withJSONObject: json)).callEndQuietMs == 60000)
    json["callEndQuietSeconds"] = 0
    let none = try JSONDecoder().decode(DetectionConfig.self, from: JSONSerialization.data(withJSONObject: json))
    _ = try none.macRules()
    #expect(none.callEndQuietMs == nil, "0 waits for none")
    json["callEndQuietSeconds"] = -1
    let negative = try JSONDecoder().decode(DetectionConfig.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(throws: CaptureRuleError.self) { try negative.macRules() }
}

// The recording's own quiet stop takes `live.quietStopMinutes` from `recording.json`; one of no minutes is refused.
// spec: recording R34
@Test func theQuietStopsMinutesComeFromTheRecordingConfig() throws {
    let url = shared.appending(path: "config/recording.json")
    let config = try JSONDecoder().decode(CaptureConfig.self, from: Data(contentsOf: url))
    try config.validate()
    #expect(config.live.quietStopMinutes > 0)
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    var live = try #require(json["live"] as? [String: Any]); live["quietStopMinutes"] = 0; json["live"] = live
    let none = try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(throws: CaptureRuleError.self) { try none.validate() }
}
