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
                                      recording: step.recording.map { (id: $0.note, paused: $0.paused, pausedOnce: false) }, automatic: c.automatic)
            #expect(spelled(found) == step.action, "\(c.name): step \(index) at \(step.at): action")
            #expect(detector.next(rules) == step.next, "\(c.name): step \(index) at \(step.at): next")
        }
    }
}

// MARK: The stop at a call's end on the Mac (R5), replaying `shared/fixtures/auto-stop/detector.json` case by case

private let autoStop = detector.deletingLastPathComponent().deletingLastPathComponent().appending(path: "auto-stop/detector.json")

private struct AutoStop: Decodable {
    struct Config: Decodable {
        let sustainSeconds: Int; let graceSeconds: Int; let stopMarginSeconds: Int; let minKeptSeconds: Int; let callMinSeconds: Int; let apps: [Fixture.App]
    }
    struct Recording: Decodable { let note: String; let paused: Bool; let pausedOnce: Bool?; let othersLines: Int? }
    struct Step: Decodable {
        let at: Int; let owns: Fixture.Owner?; let refused: String?; let holding: [String]?; let recording: Recording?
        let action: String?; let next: Int?; let left: Int?; let inferred: Bool?
    }
    struct Case: Decodable { let name: String; let automatic: Bool; let steps: [Step] }
    let rules: [String]; let config: Config; let cases: [Case]
    var meetingRules: MeetingRules {
        MeetingRules(sustainMs: config.sustainSeconds * 1000, graceMs: config.graceSeconds * 1000,
                     apps: config.apps.map { MeetingApp(name: $0.name, processes: $0.windows, browser: $0.browser) })
    }
}

/// How the Mac replays each case (docs/specs/detection.md, Fixtures): in full; in full but for one step, where the Mac's value
/// differs; up to and including its stop; or only that nothing stops, for a case whose stop is an inferred call the Mac never makes.
private enum Replay { case full, differs(at: Int, action: String?, next: Int?), throughStop, windowsOnly }
private let replays: [String: Replay] = [
    "a recording detection started stops at its app's episode end, cut back to the let-go plus stopMarginSeconds": .full,
    "letting go and holding again within graceSeconds: the cut follows the last let-go": .full,
    "a stop a Pause refused, and a Resume before the detector woke again: the refusal ends the stop under way, so the next call counts as offered and nothing starts after a later Stop": .full,
    "an episode longer than callMinSeconds that overlapped the recording for less is no call of it": .full,
    "a browser's short use of the microphone during a room recording by hand is no call: nothing stops": .full,
    "a call by hand with no live line from the computer's sound, as with no engine, is never adopted: nothing stops": .full,
    "lines the computer's sound gave before the app held the microphone or after it let go corroborate nothing": .full,
    "a recording by hand the user paused or resumed is never adopted": .full,
    "another recording starts what an episode overlapped afresh": .full,
    // Windows stops here through a call it infers; the Mac never infers one, so nothing stops.
    "the owner's episode ends while another app holds the microphone: nothing stops, and only a call that corroborates the recording stops it then":
        .differs(at: 320000, action: nil, next: nil),
    // The steps after the stop offer and start the next call's episode through Windows' stop under way, which the Mac does not
    // take (an episode that sees the stopping recording counts as offered); in the app the fresh read would cancel this stop.
    "an end whose moment passed unseen, as across a sleep, stops at the let-go before it when the app holds again; that new episode starts in the step that stops, so it is offered afresh": .throughStop,
    // Each stops through an inferred call, which the Mac never makes: nothing stops at any step.
    "while a stop is under way, a step that still sees its recording, as at Delia's own microphone closing, neither offers the next call nor counts it offered; once the recorder reports the end, it is offered": .windowsOnly,
    "a stop a Pause overtook is not under way: the recording runs on and the next call counts as offered": .windowsOnly,
    "a recording started by hand that a call corroborates stops at the call's end, cut at its let-go": .windowsOnly,
    "Record pressed during a call: the overlap counts from the recording, and a long enough one corroborates": .windowsOnly,
    "two apps a call corroborates: the first in the file's order is the recording's call, and the other's end stops nothing": .windowsOnly,
    "two apps a call corroborates, the first in the file's order letting go first: nothing stops while the other holds the microphone": .windowsOnly,
]

// spec: detection R3 R5
@Test func aCallEndsTheRecordingDetectionStarted() throws {
    let data = try Data(contentsOf: autoStop)
    // Every key is one this replay reads, so a field added to the fixture is not silently skipped here.
    let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(raw.keys) == ["rules", "config", "cuts", "cases"], "`cuts` are Windows' cut, which the Mac does not make")
    let known: Set<String> = ["at", "owns", "refused", "holding", "recording", "action", "next", "left", "inferred"]
    for c in try #require(raw["cases"] as? [[String: Any]]) {
        #expect(Set(c.keys) == ["name", "automatic", "steps"])
        for step in try #require(c["steps"] as? [[String: Any]]) { #expect(Set(step.keys).isSubset(of: known), "\(String(describing: c["name"]))") }
    }
    let fixture = try JSONDecoder().decode(AutoStop.self, from: data), rules = fixture.meetingRules
    #expect(fixture.rules == ["R5"] && fixture.config.stopMarginSeconds < fixture.config.graceSeconds)
    #expect(Set(fixture.cases.map(\.name)) == Set(replays.keys), "each case is named with how the Mac replays it")
    for c in fixture.cases {
        let replay = try #require(replays[c.name])
        var detector = MeetingDetector()
        for (index, step) in c.steps.enumerated() {
            if let owns = step.owns { detector.own(owns.app, recording: owns.note); continue }
            if step.refused != nil { continue } // the Mac keeps no stop under way for a refusal to end
            let found = spelled(detector.step(rules, now: step.at, holding: step.holding ?? [],
                                              recording: step.recording.map { (id: $0.note, paused: $0.paused, pausedOnce: $0.pausedOnce ?? false) },
                                              automatic: c.automatic))
            let next = detector.next(rules), at = "\(c.name): step \(index) at \(step.at)"
            switch replay {
            case .windowsOnly:
                #expect(found?.hasPrefix("stop") != true, "\(at): nothing stops")
                continue
            case .differs(let differs, let action, let mac) where differs == step.at:
                #expect(found == action && next == mac, "\(at): the Mac's value")
                continue
            default: break
            }
            #expect(found == step.action, "\(at): action")
            #expect(next == step.next, "\(at): next")
            if step.action?.hasPrefix("stop") == true {
                #expect(step.inferred == false, "\(at): a stop the Mac replays is never inferred")
                if case .throughStop = replay { break }
            }
        }
    }
}

private let teams = MeetingRules(sustainMs: 5000, graceMs: 20000, apps: [
    MeetingApp(name: "Teams", processes: ["teams"], browser: false), MeetingApp(name: "Chrome", processes: ["chrome"], browser: true),
])
/// The detector with Teams' recording `n1` started by detection at 5000, Teams holding the microphone from 0.
private func owned() -> MeetingDetector {
    var detector = MeetingDetector()
    #expect(detector.step(teams, now: 0, holding: ["Teams"], recording: nil, automatic: true) == nil)
    #expect(detector.step(teams, now: 5000, holding: ["Teams"], recording: nil, automatic: true) == .start("Teams"))
    detector.own("Teams", recording: "n1")
    return detector
}
private let running = (id: "n1", paused: false, pausedOnce: false)

// The Mac stops only a recording detection started: one started by hand belongs to no app, whatever call ends during it.
// spec: detection R5
@Test func aRecordingByHandIsNeverStopped() {
    var detector = MeetingDetector()
    let byHand = (id: "m1", paused: false, pausedOnce: false)
    for (at, holding) in [(0, [String]()), (10000, ["Teams"]), (400_000, []), (420_000, []), (430_000, ["Chrome"]), (440_000, []), (460_000, [])] {
        #expect(detector.step(teams, now: at, holding: holding, recording: byHand, automatic: true) == nil, "at \(at)")
    }
}

// A recording detection started that the user paused even once is theirs: its app's end stops nothing, also once resumed.
// spec: detection R5
@Test func aRecordingDetectionStartedThatWasPausedOnceIsNeverStopped() {
    var detector = owned()
    #expect(detector.step(teams, now: 6000, holding: ["Teams"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 7000, holding: ["Teams"], recording: (id: "n1", paused: true, pausedOnce: true), automatic: true) == nil)
    let resumed = (id: "n1", paused: false, pausedOnce: true)
    #expect(detector.step(teams, now: 8000, holding: [], recording: resumed, automatic: true) == nil)
    #expect(detector.step(teams, now: 28000, holding: [], recording: resumed, automatic: true) == nil)
    #expect(detector.step(teams, now: 30000, holding: ["Teams"], recording: resumed, automatic: true) == nil)
    #expect(detector.step(teams, now: 31000, holding: [], recording: resumed, automatic: true) == nil)
    #expect(detector.step(teams, now: 51000, holding: [], recording: resumed, automatic: true) == nil, "no one's from then on")
}

// The owner's episode ending while another listed app holds the microphone stops nothing, and the recording is no one's from then
// on, so that app's end stops nothing either.
// spec: detection R5
@Test func theOwnersEndWhileAnotherAppHoldsTheMicrophoneStopsNothing() {
    var detector = owned()
    #expect(detector.step(teams, now: 6000, holding: [], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 26000, holding: ["Chrome"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 40000, holding: [], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 60000, holding: [], recording: running, automatic: true) == nil)
    // Without another app it stops, as before.
    var alone = owned()
    #expect(alone.step(teams, now: 6000, holding: [], recording: running, automatic: true) == nil)
    #expect(alone.step(teams, now: 26000, holding: [], recording: running, automatic: true) == .stop("n1"))
}

// No stop under way on the Mac: an episode that sees the stopping recording counts as offered, as for any recording, so the
// owner's app back on the microphone in the step that stops is neither offered nor started once the recording ends.
// spec: detection R3 R5
@Test func anEpisodeThatSeesTheStoppingRecordingCountsAsOffered() {
    var detector = owned()
    #expect(detector.step(teams, now: 6000, holding: [], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 3_600_000, holding: ["Teams"], recording: running, automatic: true) == .stop("n1"))
    #expect(detector.next(teams) == nil)
    #expect(detector.step(teams, now: 3_604_000, holding: ["Teams"], recording: nil, automatic: true) == nil)
    #expect(detector.step(teams, now: 3_700_000, holding: ["Teams"], recording: nil, automatic: true) == nil && detector.next(teams) == nil)
}

// A device probe shorter than `sustainSeconds` is no call: nothing waits for its sustain moment once it let go, and its end
// is no call's end.
// spec: recording R45 detection R2 R3 R7
@Test func aProbeShorterThanSustainIsNoCall() {
    var detector = MeetingDetector()
    #expect(detector.step(teams, now: 0, holding: ["Teams"], recording: nil, automatic: false) == nil)
    #expect(!detector.inCall && detector.callNext(teams) == 5000 && detector.next(teams) == 5000)
    #expect(detector.step(teams, now: 1000, holding: [], recording: nil, automatic: false) == nil)
    #expect(!detector.inCall && detector.callNext(teams) == nil && detector.next(teams) == 21000)
    #expect(detector.step(teams, now: 5000, holding: [], recording: nil, automatic: false) == nil && !detector.inCall)
    #expect(detector.step(teams, now: 21000, holding: [], recording: nil, automatic: false) == nil)
    #expect(!detector.inCall && detector.callNext(teams) == nil && detector.next(teams) == nil)
}

// A call starts at the sustain moment, a let-go shorter than `graceSeconds` stays the same call, and the call ends at grace
// after the last let-go; the timer's moments are each step's.
// spec: recording R45 detection R2 R3 R7
@Test func aShortLetGoStaysOneCallThatEndsAtGraceAfterTheLastLetGo() {
    var detector = MeetingDetector()
    #expect(detector.step(teams, now: 0, holding: ["Teams"], recording: nil, automatic: false) == nil && !detector.inCall)
    #expect(detector.step(teams, now: 4999, holding: ["Teams"], recording: nil, automatic: false) == nil && !detector.inCall)
    #expect(detector.step(teams, now: 5000, holding: ["Teams"], recording: nil, automatic: false) == .prompt("Teams"))
    #expect(detector.inCall && detector.callNext(teams) == nil && detector.next(teams) == nil)
    #expect(detector.step(teams, now: 9000, holding: [], recording: nil, automatic: false) == nil)
    #expect(detector.inCall && detector.callNext(teams) == nil && detector.next(teams) == 29000)
    #expect(detector.step(teams, now: 18000, holding: ["Teams"], recording: nil, automatic: false) == nil)
    #expect(detector.inCall && detector.callNext(teams) == nil && detector.next(teams) == nil)
    #expect(detector.step(teams, now: 30000, holding: [], recording: nil, automatic: false) == nil && detector.next(teams) == 50000)
    #expect(detector.step(teams, now: 49999, holding: [], recording: nil, automatic: false) == nil && detector.inCall)
    #expect(detector.step(teams, now: 50000, holding: [], recording: nil, automatic: false) == nil)
    #expect(!detector.inCall && detector.callNext(teams) == nil && detector.next(teams) == nil)
}

// A blip's episode held again within grace, past `sustainSeconds` from its start, is a call at once, as its offer is.
// spec: recording R45 detection R2 R3
@Test func aBlipHeldAgainPastSustainIsACallAtOnce() {
    var detector = MeetingDetector()
    #expect(detector.step(teams, now: 0, holding: ["Teams"], recording: nil, automatic: false) == nil)
    #expect(detector.step(teams, now: 1000, holding: [], recording: nil, automatic: false) == nil && !detector.inCall)
    #expect(detector.step(teams, now: 8000, holding: ["Teams"], recording: nil, automatic: false) == .prompt("Teams"))
    #expect(detector.inCall && detector.callNext(teams) == nil)
}

// An episode that starts during a recording counts as offered, so its offer waits for no moment, yet it becomes a call at its
// sustain moment, which the timer waits for, and stays one once the recording ends.
// spec: recording R45 detection R3 R7
@Test func anEpisodeDuringARecordingBecomesACallAtItsSustainMoment() {
    var detector = MeetingDetector()
    let byHand = (id: "m1", paused: false, pausedOnce: false)
    #expect(detector.step(teams, now: 0, holding: ["Teams"], recording: byHand, automatic: false) == nil)
    #expect(!detector.inCall && detector.next(teams) == nil && detector.callNext(teams) == 5000)
    #expect(detector.step(teams, now: 5000, holding: ["Teams"], recording: byHand, automatic: false) == nil)
    #expect(detector.inCall && detector.next(teams) == nil && detector.callNext(teams) == nil)
    #expect(detector.step(teams, now: 6000, holding: ["Teams"], recording: nil, automatic: false) == nil && detector.inCall)
    #expect(detector.step(teams, now: 7000, holding: [], recording: nil, automatic: false) == nil && detector.next(teams) == 27000)
    #expect(detector.step(teams, now: 27000, holding: [], recording: nil, automatic: false) == nil && !detector.inCall)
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
    // A bundle id, never an app's file name as "Zoom.app"; an id may end in ".app" itself, as Element's "im.riot.app".
    #expect(rules.apps.allSatisfy { app in app.processes.allSatisfy { !$0.isEmpty && !($0.hasSuffix(".app") && $0.split(separator: ".").count < 3) } })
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
