import DeliaCore
import Foundation
import Testing

// Replays `shared/fixtures/detection/detector.json` (docs/specs/detection.md, section Fixtures), as Windows'
// `detection_fixtures.rs` does. The fixture names processes as Windows does; the Mac compares bundle ids by the same rule.
private let detector = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/fixtures/detection/detector.json")

private struct Fixture: Decodable {
    struct Config: Decodable { let sustainSeconds: Int; let graceSeconds: Int; let apps: [App] }
    struct App: Decodable { let name: String; let windows: [String]; let browser: Bool }
    struct Names: Decodable { let name: String; let processes: [String]; let holding: [String] }
    struct Recording: Decodable { let note: String; let paused: Bool }
    struct Owner: Decodable { let app: String; let note: String }
    /// A step of the detector, or a recording given to an app.
    struct Step: Decodable { let at: Int; let owns: Owner?; let holding: [String]?; let recording: Recording?; let action: String?; let next: Int? }
    struct Case: Decodable { let name: String; let automatic: Bool; let steps: [Step] }
    let rules: [String]; let config: Config; let names: [Names]; let cases: [Case]
    var meetingRules: MeetingRules {
        MeetingRules(sustainMs: config.sustainSeconds * 1000, graceMs: config.graceSeconds * 1000,
                     apps: config.apps.map { MeetingApp(name: $0.name, processes: $0.windows, browser: $0.browser) })
    }
}

private func fixture() throws -> Fixture {
    let data = try Data(contentsOf: detector)
    // Every key is one this replay reads, so a field added to the fixture is not silently skipped here.
    let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(raw.keys) == ["rules", "config", "names", "cases"])
    for c in try #require(raw["cases"] as? [[String: Any]]) {
        for step in try #require(c["steps"] as? [[String: Any]]) {
            let keys = Set(step.keys)
            #expect(keys == ["at", "owns"] || keys == ["at", "holding", "action", "next"] || keys == ["at", "holding", "recording", "action", "next"],
                    "\(String(describing: c["name"]))")
        }
    }
    return try JSONDecoder().decode(Fixture.self, from: data)
}

private func spelled(_ action: MeetingAction?) -> String? {
    switch action {
    case .prompt(let app)?: "prompt \(app)"
    case .start(let app)?: "start \(app)"
    case .stop(let id)?: "stop \(id)"
    case nil: nil
    }
}

// spec: detection R1
@Test func theAppsHoldingTheMicrophoneComeInTheFilesOrder() throws {
    let fixture = try fixture()
    #expect(fixture.rules == ["R1", "R2", "R3", "R4", "R5"] && !fixture.names.isEmpty)
    for c in fixture.names { #expect(meetingAppsHolding(fixture.meetingRules, processes: c.processes) == c.holding, "\(c.name)") }
}

// spec: detection R1 R2 R3 R4 R5
@Test func theDetectorOffersStartsAndStopsAsEachCaseSays() throws {
    let fixture = try fixture(), rules = fixture.meetingRules
    #expect(!fixture.cases.isEmpty)
    for c in fixture.cases {
        var detector = MeetingDetector()
        for (index, step) in c.steps.enumerated() {
            if let owns = step.owns { detector.own(owns.app, recording: owns.note); continue }
            let found = detector.step(rules, now: step.at, holding: step.holding ?? [],
                                      recording: step.recording.map { (id: $0.note, paused: $0.paused) }, automatic: c.automatic)
            #expect(spelled(found) == step.action, "\(c.name): step \(index) at \(step.at): action")
            #expect(detector.next(rules) == step.next, "\(c.name): step \(index) at \(step.at): next")
        }
    }
}

private func sharedRules() throws -> MeetingRules {
    let config = detector.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "config/detection.json")
    return try JSONDecoder().decode(DetectionConfig.self, from: Data(contentsOf: config)).macRules()
}

// The shared config names every app's Mac processes, browsers and native apps both; an invalid file is refused.
// spec: detection R1 R4
@Test func theSharedConfigNamesEachAppsMacProcesses() throws {
    let rules = try sharedRules()
    #expect(rules.apps.contains { $0.browser } && rules.apps.contains { !$0.browser })
    #expect(rules.apps.allSatisfy { app in app.processes.allSatisfy { !$0.isEmpty && !$0.hasSuffix(".app") } })
    let invalid = Data(#"{"sustainSeconds": 20, "graceSeconds": 5, "promptSeconds": 30, "apps": []}"#.utf8)
    #expect(throws: CaptureRuleError.self) { try JSONDecoder().decode(DetectionConfig.self, from: invalid).macRules() }
}

// A helper counts only for the app it belongs to alone: its id extends that app's own. A helper the system or several
// apps share, as FaceTime's call service, WebKit's process or Gecko's content process, names no app, since Delia can't
// tell which app it serves.
// spec: detection R1
@Test func aSharedHelperNamesNoApp() throws {
    let rules = try sharedRules()
    #expect(meetingAppsHolding(rules, processes: ["com.apple.avconferenced", "com.apple.WebKit.GPU", "org.mozilla.plugincontainer"]).isEmpty)
    for app in rules.apps {
        for id in app.processes.dropFirst() { #expect(id.hasPrefix(app.processes[0] + "."), "\(app.name): \(id)") }
    }
}
