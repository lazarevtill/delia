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

/// R1 with no app given to a shared helper at an earlier list.
private func appsHolding(_ rules: MeetingRules, processes: [String], running: [String]) -> [String] {
    var given: [String: String] = [:]
    return meetingAppsHolding(rules, processes: processes, running: running, given: &given)
}

private func spelled(_ action: MeetingAction?) -> String? {
    switch action {
    case .prompt(let app)?: "prompt \(app)"
    case .start(let app)?: "start \(app)"
    case .stop(let id, let next)?: next.map { "stop \(id) then \($0)" } ?? "stop \(id)"
    case nil: nil
    }
}

// spec: detection R1
@Test func theAppsHoldingTheMicrophoneComeInTheFilesOrder() throws {
    let fixture = try fixture()
    #expect(fixture.rules == ["R1", "R2", "R3", "R4", "R5"] && !fixture.names.isEmpty)
    for c in fixture.names { #expect(appsHolding(fixture.meetingRules, processes: c.processes, running: []) == c.holding, "\(c.name)") }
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
        MeetingRules(sustainMs: config.sustainSeconds * 1000, graceMs: config.graceSeconds * 1000, callMinMs: config.callMinSeconds * 1000,
                     apps: config.apps.map { MeetingApp(name: $0.name, processes: $0.windows, browser: $0.browser) })
    }
}

/// How the Mac replays each case (docs/specs/detection.md, Fixtures): in full, or up to and including its stop. A heard moment of
/// the computer's sound stands for a live line (`othersLines`).
private enum Replay { case full, throughStop }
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
    "the owner's episode ends while another app holds the microphone: nothing stops, and only a call that corroborates the recording stops it then": .full,
    "a stop a Pause overtook is not under way: the recording runs on and the next call counts as offered": .full,
    "a recording started by hand that a call corroborates stops at the call's end, cut at its let-go": .full,
    "Record pressed during a call: the overlap counts from the recording, and a long enough one corroborates": .full,
    "two apps a call corroborates: the first in the file's order is the recording's call, and the other's end stops nothing": .full,
    "two apps a call corroborates, the first in the file's order letting go first: nothing stops while the other holds the microphone": .full,
    // The steps after the stop offer and start the next call's episode through Windows' stop under way, which the Mac does not
    // keep (R3: an episode that sees the stopping recording counts as offered); in the app the fresh read would cancel this stop.
    "an end whose moment passed unseen, as across a sleep, stops at the let-go before it when the app holds again; that new episode starts in the step that stops, so it is offered afresh": .throughStop,
    "while a stop is under way, a step that still sees its recording, as at Delia's own microphone closing, neither offers the next call nor counts it offered; once the recorder reports the end, it is offered": .throughStop,
]

// spec: detection R3 R5
@Test func aCallEndsTheRecordingDetectionStarted() throws {
    // `cuts` are Windows' cut, which the Mac does not make.
    try replay(autoStop, keys: ["rules", "config", "cuts", "cases"], replays)
}

/// Replays a fixture in the auto-stop form case by case, each as `replays` names it.
private func replay(_ url: URL, keys: Set<String>, _ replays: [String: Replay]) throws {
    let data = try Data(contentsOf: url)
    // Every key is one this replay reads, so a field added to the fixture is not silently skipped here.
    let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(raw.keys) == keys)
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
                                              heard: step.recording?.othersLines ?? 0, automatic: c.automatic))
            let next = detector.next(rules), at = "\(c.name): step \(index) at \(step.at)"
            #expect(found == step.action, "\(at): action")
            #expect(next == step.next, "\(at): next")
            // A stop the Mac makes is uncut, so `left` is never read; `inferred` is a call that corroborated the recording.
            if step.action?.hasPrefix("stop") == true {
                #expect(detector.stopCall?.corroborated == step.inferred, "\(at): inferred")
                if case .throughStop = replay { break }
            }
        }
    }
}

// MARK: The call that goes on in a new note on the Mac (R5), replaying `shared/fixtures/continue/detector.json` case by case

private let continuing = detector.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "fixtures/continue/detector.json")
private let continues: [String: Replay] = [
    "a recording detection started stops at its call's end and the call another app began during it goes on in a new note": .full,
    "a paused recording neither stops nor goes on in a new note": .full,
    "an app that took the microphone with the call is no next call: nothing stops while it holds it": .full,
    "an app that held the microphone before the recording began is no next call, also once it outlasts the recording's call": .full,
    "a recording a call corroborates stops at that call's end and the call another app began during it goes on in a new note": .full,
]

// spec: detection R5
@Test func aCallThatBeganDuringTheRecordingGoesOnInANewNote() throws {
    try replay(continuing, keys: ["rules", "config", "cases"], continues)
}

private let teams = MeetingRules(sustainMs: 5000, graceMs: 20000, callMinMs: 120_000, apps: [
    MeetingApp(name: "Teams", processes: ["teams"], browser: false), MeetingApp(name: "Chrome", processes: ["chrome"], browser: true),
])
/// The detector with Teams' recording `n1` started by detection at 5000, Teams holding the microphone from 0.
private func owned(_ rules: MeetingRules = teams) -> MeetingDetector {
    var detector = MeetingDetector()
    #expect(detector.step(rules, now: 0, holding: ["Teams"], recording: nil, automatic: true) == nil)
    #expect(detector.step(rules, now: 5000, holding: ["Teams"], recording: nil, automatic: true) == .start("Teams"))
    detector.own("Teams", recording: "n1")
    return detector
}
private let running = (id: "n1", paused: false, pausedOnce: false)

// A recording started by hand is the call's of an app whose episode overlapped it for `callMinMs` while the computer's sound was
// heard, a heard moment standing for Windows' live line: it stops at that call's end. One in which the call's sound was never
// heard, as with the computer's sound not recorded, belongs to no app, whatever call ends during it.
// spec: detection R5
@Test func aRecordingByHandStopsAtTheEndOfACallHeardInItAndNeverWithNothingHeard() {
    for heard in [0, 40] {
        var detector = MeetingDetector()
        let byHand = (id: "m1", paused: false, pausedOnce: false)
        for (at, holding) in [(0, [String]()), (10000, ["Teams"]), (400_000, []), (420_000, []), (430_000, ["Chrome"]), (440_000, []), (460_000, [])] {
            let found = detector.step(teams, now: at, holding: holding, recording: byHand, heard: at < 400_000 ? 0 : heard, automatic: true)
            #expect(found == (heard > 0 && at == 420_000 ? .stop("m1") : nil), "heard \(heard) at \(at)")
        }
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

// A call corroborates a recording by hand only once its sound was heard for `minHeard` during the overlap, before the app let go:
// on the Mac in ms of heard time, so a chime's packet, or 9 s, corroborates nothing, and 10 s does.
// spec: detection R5
@Test func aCallCorroboratesOnlyOnceItsSoundWasHeardForMinHeard() {
    let rules = MeetingRules(sustainMs: 5000, graceMs: 20000, callMinMs: 120_000, minHeard: 10_000, apps: teams.apps)
    for (heard, stops) in [(10, false), (9_000, false), (10_000, true)] {
        var detector = MeetingDetector()
        let byHand = (id: "m1", paused: false, pausedOnce: false)
        #expect(detector.step(rules, now: 0, holding: [], recording: byHand, heard: 500, automatic: false) == nil)
        #expect(detector.step(rules, now: 10000, holding: ["Teams"], recording: byHand, heard: 500, automatic: false) == nil)
        #expect(detector.step(rules, now: 200_000, holding: [], recording: byHand, heard: 500 + heard, automatic: false) == nil)
        let found = detector.step(rules, now: 220_000, holding: [], recording: byHand, heard: 500 + heard, automatic: false)
        #expect(found == (stops ? .stop("m1") : nil), "heard \(heard) ms")
    }
}

private let three = MeetingRules(sustainMs: 5000, graceMs: 20000, apps: [
    MeetingApp(name: "Teams", processes: ["teams"], browser: false), MeetingApp(name: "Chrome", processes: ["chrome"], browser: true),
    MeetingApp(name: "Zoom", processes: ["zoom"], browser: false),
])

// Two calls began during the recording and hold the microphone when its call ends: it goes on in the first in the file's order,
// Chrome, though Zoom began first.
// spec: detection R5
@Test func theNextCallIsTheFirstInTheFilesOrder() {
    var detector = owned(three)
    #expect(detector.step(three, now: 6000, holding: ["Teams"], recording: running, automatic: true) == nil)
    #expect(detector.step(three, now: 10000, holding: ["Teams", "Zoom"], recording: running, automatic: true) == nil)
    #expect(detector.step(three, now: 20000, holding: ["Teams", "Chrome", "Zoom"], recording: running, automatic: true) == nil)
    #expect(detector.step(three, now: 30000, holding: ["Chrome", "Zoom"], recording: running, automatic: true) == nil)
    #expect(detector.step(three, now: 50000, holding: ["Chrome", "Zoom"], recording: running, automatic: true) == .stop("n1", next: "Chrome"))
}

// An app holding the microphone since before the recording began is no next call: the owner's end stops nothing, and the
// recording is no one's from then on.
// spec: detection R5
@Test func anAppThatBeganBeforeTheRecordingIsNoNextCall() {
    var detector = MeetingDetector()
    #expect(detector.step(teams, now: 0, holding: ["Teams"], recording: nil, automatic: true) == nil)
    #expect(detector.step(teams, now: 1000, holding: ["Teams", "Chrome"], recording: nil, automatic: true) == nil)
    #expect(detector.step(teams, now: 5000, holding: ["Teams", "Chrome"], recording: nil, automatic: true) == .start("Teams"))
    detector.own("Teams", recording: "n1")
    #expect(detector.step(teams, now: 6000, holding: ["Teams", "Chrome"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 10000, holding: ["Chrome"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 30000, holding: ["Chrome"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 40000, holding: [], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 60000, holding: [], recording: running, automatic: true) == nil, "no one's")
}

// An app that took the microphone in the same step as the recording's call is no next call; one step later, it is. Record clicked
// once the offered app's episode ended owns a recording whose call begins during it (R5).
// spec: detection R5
@Test func anAppThatTookTheMicrophoneWithTheCallIsNoNextCall() {
    for (chrome, stop) in [(40000, MeetingAction?.none), (41000, .stop("n1", next: "Chrome"))] {
        var detector = MeetingDetector()
        #expect(detector.step(teams, now: 0, holding: ["Teams"], recording: nil, automatic: false) == nil)
        #expect(detector.step(teams, now: 5000, holding: ["Teams"], recording: nil, automatic: false) == .prompt("Teams"))
        #expect(detector.step(teams, now: 6000, holding: [], recording: nil, automatic: false) == nil)
        #expect(detector.step(teams, now: 26000, holding: [], recording: nil, automatic: false) == nil)
        detector.own("Teams", recording: "n1")
        #expect(detector.step(teams, now: 30000, holding: [], recording: running, automatic: false) == nil)
        #expect(detector.step(teams, now: 40000, holding: chrome == 40000 ? ["Teams", "Chrome"] : ["Teams"], recording: running, automatic: false) == nil)
        #expect(detector.step(teams, now: 41000, holding: ["Teams", "Chrome"], recording: running, automatic: false) == nil)
        #expect(detector.step(teams, now: 100_000, holding: ["Chrome"], recording: running, automatic: false) == nil)
        #expect(detector.step(teams, now: 120_000, holding: ["Chrome"], recording: running, automatic: false) == stop, "Chrome from \(chrome)")
    }
}

// An app that has not held the microphone for sustainSeconds when the recording's call ends is no next call, nor later.
// spec: detection R5
@Test func anAppHeldShorterThanSustainIsNoNextCall() {
    var detector = owned()
    #expect(detector.step(teams, now: 6000, holding: ["Teams"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 10000, holding: [], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 29000, holding: ["Chrome"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 30000, holding: ["Chrome"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 40000, holding: ["Chrome"], recording: running, automatic: true) == nil, "no one's")
}

// A paused recording, or one paused even once and resumed, neither stops nor goes on in a new note.
// spec: detection R5
@Test func aPausedOrOncePausedRecordingDoesNotGoOn() {
    for paused in [(id: "n1", paused: true, pausedOnce: true), (id: "n1", paused: false, pausedOnce: true)] {
        var detector = owned()
        #expect(detector.step(teams, now: 6000, holding: ["Teams"], recording: running, automatic: true) == nil)
        #expect(detector.step(teams, now: 10000, holding: ["Teams", "Chrome"], recording: paused, automatic: true) == nil)
        #expect(detector.step(teams, now: 20000, holding: ["Chrome"], recording: paused, automatic: true) == nil)
        #expect(detector.step(teams, now: 40000, holding: ["Chrome"], recording: paused, automatic: true) == nil, "paused \(paused.paused)")
    }
}

// The new recording belongs to the next call's app: its own call's end stops it in turn, and goes on into a call that began
// during it.
// spec: detection R5
@Test func theNewRecordingBelongsToTheNextCallsApp() {
    var detector = owned()
    #expect(detector.step(teams, now: 6000, holding: ["Teams"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 10000, holding: ["Teams", "Chrome"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 20000, holding: ["Chrome"], recording: running, automatic: true) == nil)
    #expect(detector.step(teams, now: 40000, holding: ["Chrome"], recording: running, automatic: true) == .stop("n1", next: "Chrome"))
    #expect(detector.episodeStart("Chrome") == 10000 && detector.episodeStart("Teams") == nil, "the call that goes on is that episode")
    detector.own("Chrome", recording: "n2")
    let next = (id: "n2", paused: false, pausedOnce: false)
    #expect(detector.step(teams, now: 41000, holding: ["Chrome"], recording: next, automatic: true) == nil)
    #expect(detector.step(teams, now: 50000, holding: ["Chrome", "Teams"], recording: next, automatic: true) == nil)
    #expect(detector.step(teams, now: 60000, holding: ["Teams"], recording: next, automatic: true) == nil)
    #expect(detector.step(teams, now: 80000, holding: ["Teams"], recording: next, automatic: true) == .stop("n2", next: "Teams"))
    detector.own("Teams", recording: "n3")
    let last = (id: "n3", paused: false, pausedOnce: false)
    #expect(detector.step(teams, now: 81000, holding: [], recording: last, automatic: true) == nil)
    #expect(detector.step(teams, now: 101_000, holding: [], recording: last, automatic: true) == .stop("n3"))
}

private func sharedRules() throws -> MeetingRules {
    let config = detector.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "config/detection.json")
    return try JSONDecoder().decode(DetectionConfig.self, from: Data(contentsOf: config)).macRules()
}

// The shared config names every app's Mac processes, browsers and native apps both, and the overlap a call needs to
// corroborate a recording; an invalid file is refused.
// spec: detection R1 R4 R5
@Test func theSharedConfigNamesEachAppsMacProcesses() throws {
    let rules = try sharedRules()
    #expect(rules.apps.contains { $0.browser } && rules.apps.contains { !$0.browser })
    #expect(rules.callMinMs > rules.graceMs && rules.callMinMs % 1000 == 0, "R5's overlap, from callMinSeconds")
    // A bundle id, never an app's file name as "Zoom.app"; an id may end in ".app" itself, as Element's "im.riot.app".
    #expect(rules.apps.allSatisfy { app in app.processes.allSatisfy { !$0.isEmpty && !($0.hasSuffix(".app") && $0.split(separator: ".").count < 3) } })
    // Each app's first id is its own process: listed under no other app, so no helper several apps share is any app's own.
    for app in rules.apps {
        let own = app.processes[0].lowercased()
        #expect(rules.apps.filter { $0.processes.contains { $0.lowercased() == own } }.map(\.name) == [app.name], "\(app.name)")
    }
    let invalid = Data(#"{"sustainSeconds": 20, "graceSeconds": 5, "callMinSeconds": 120, "callEndQuietSeconds": 60, "promptSeconds": 30, "apps": []}"#.utf8)
    #expect(throws: CaptureRuleError.self) { try JSONDecoder().decode(DetectionConfig.self, from: invalid).macRules() }
}

// An app with no Mac process, as one only Windows has, is left out of the Mac's rules, the others kept in the file's order; a file
// with no app left for the Mac, or an app with no name, is invalid.
// spec: detection R1
@Test func anAppWithNoMacProcessIsLeftOut() throws {
    func config(_ apps: String) -> DetectionConfig {
        let json = #"{"sustainSeconds": 5, "graceSeconds": 20, "callMinSeconds": 120, "callEndQuietSeconds": 60, "promptSeconds": 30, "apps": ["#
            + apps + "]}"
        return try! JSONDecoder().decode(DetectionConfig.self, from: Data(json.utf8))
    }
    func app(_ name: String, _ mac: String) -> String { #"{"name": "\#(name)", "mac": [\#(mac)], "browser": false, "linkHosts": ["\#(name).test"]}"# }
    let rules = try config([app("A", #""a""#), app("Only Windows", ""), app("B", #""b""#)].joined(separator: ",")).macRules()
    #expect(rules.apps.map(\.name) == ["A", "B"] && rules.apps.map(\.linkHosts) == [["A.test"], ["B.test"]])
    #expect(throws: CaptureRuleError.self) { try config(app("Only Windows", "")).macRules() }
    #expect(throws: CaptureRuleError.self) { try config(app("", #""a""#)).macRules() }
    // A left-out app still needs its name: the file is checked whole.
    #expect(throws: CaptureRuleError.self) { try config([app("A", #""a""#), app("", "")].joined(separator: ",")).macRules() }
}

// A helper counts only for the app it belongs to alone: its id extends that app's own. A helper several apps share, as
// WebKit's process or Gecko's content process, names no app, since Delia can't tell which app it serves, whatever runs; the
// one exception is the call service, which serves only Apple's calls and is listed under FaceTime and Phone alone.
// spec: detection R1
@Test func aSharedHelperNamesNoAppButTheCallService() throws {
    let rules = try sharedRules()
    let running = ["com.apple.Safari", "org.mozilla.firefox", "com.apple.FaceTime", "com.apple.mobilephone"]
    #expect(appsHolding(rules, processes: ["com.apple.WebKit.GPU", "org.mozilla.plugincontainer"], running: running).isEmpty)
    for app in rules.apps {
        for id in app.processes.dropFirst() where id != "com.apple.avconferenced" {
            #expect(id.hasPrefix(app.processes[0] + "."), "\(app.name): \(id)")
        }
    }
    #expect(rules.apps.filter { $0.processes.contains("com.apple.avconferenced") }.map(\.name) == ["FaceTime", "Phone"])
}

// The call service on the microphone is FaceTime's call while FaceTime runs, else Phone's while Phone runs, an iPhone's call
// answered on the Mac included, else FaceTime's; Phone's own process is Phone's, as any app's.
// spec: detection R1
@Test func theCallServiceIsFaceTimesOrPhonesCallByTheAppsRunning() throws {
    let rules = try sharedRules(), service = ["com.apple.avconferenced"]
    #expect(appsHolding(rules, processes: service, running: ["com.apple.FaceTime"]) == ["FaceTime"])
    #expect(appsHolding(rules, processes: service, running: ["com.apple.mobilephone"]) == ["Phone"])
    #expect(appsHolding(rules, processes: service, running: []) == ["FaceTime"])
    #expect(appsHolding(rules, processes: service, running: ["com.apple.mobilephone", "com.apple.FaceTime"]) == ["FaceTime"])
    #expect(appsHolding(rules, processes: ["com.apple.mobilephone"], running: []) == ["Phone"])
    // The running apps' ids in other letter cases than the file's.
    #expect(appsHolding(rules, processes: service, running: ["COM.APPLE.MOBILEPHONE"]) == ["Phone"])
    #expect(appsHolding(rules, processes: service, running: ["com.apple.facetime", "com.apple.mobilephone"]) == ["FaceTime"])
    let phone = try #require(rules.apps.first { $0.name == "Phone" })
    #expect(phone.processes.first == "com.apple.mobilephone" && !phone.browser && phone.linkHosts.isEmpty)
}

// The call service counts for the app `given` names, whatever runs; with none it is chosen by the apps running, and `given`
// keeps the choice, also across a list without it: the runner forgets it once that app's episode ended.
// spec: detection R1
@Test func theCallServiceCountsForTheAppItWasGiven() throws {
    let rules = try sharedRules(), both = ["com.apple.FaceTime", "com.apple.mobilephone"]
    var given: [String: String] = [:]
    #expect(meetingAppsHolding(rules, processes: ["com.apple.avconferenced"], running: ["com.apple.mobilephone"], given: &given) == ["Phone"])
    #expect(meetingAppsHolding(rules, processes: ["com.apple.Music", "com.apple.avconferenced"], running: both, given: &given) == ["Phone"])
    #expect(meetingAppsHolding(rules, processes: ["com.apple.avconferenced"], running: [], given: &given) == ["Phone"])
    #expect(meetingAppsHolding(rules, processes: ["com.apple.Music"], running: both, given: &given).isEmpty)
    #expect(meetingAppsHolding(rules, processes: ["com.apple.avconferenced"], running: both, given: &given) == ["Phone"])
    given = [:]
    #expect(meetingAppsHolding(rules, processes: ["com.apple.avconferenced"], running: both, given: &given) == ["FaceTime"])
    // Only a helper several apps share is kept.
    #expect(given == ["com.apple.avconferenced": "FaceTime"])
}

// The call service is given an app also in a list where FaceTime's and Phone's own processes hold the microphone too, so
// it stays that app's once they let go, whatever runs then.
// spec: detection R1
@Test func theCallServiceIsGivenAnAppBesideTheAppsOwnProcesses() throws {
    let rules = try sharedRules()
    var given: [String: String] = [:]
    let all = ["com.apple.FaceTime", "com.apple.mobilephone", "com.apple.avconferenced"]
    #expect(meetingAppsHolding(rules, processes: all, running: ["com.apple.FaceTime", "com.apple.mobilephone"], given: &given) == ["FaceTime", "Phone"])
    #expect(given == ["com.apple.avconferenced": "FaceTime"])
    #expect(meetingAppsHolding(rules, processes: ["com.apple.avconferenced"], running: ["com.apple.mobilephone"], given: &given) == ["FaceTime"])
}

// R2: an app's episode is open while the app holds the microphone and until `graceMs` after its let-go, also when no step saw
// that moment pass, by which the runner forgets the app it gave the call service.
// spec: detection R1 R2
@Test func anEpisodeIsOpenUntilGraceAfterItsLetGo() {
    let rules = MeetingRules(sustainMs: 5000, graceMs: 20000, apps: [MeetingApp(name: "Phone", processes: ["p"], browser: false)])
    var detector = MeetingDetector()
    #expect(!detector.episodeOpen("Phone", now: 0, rules))
    _ = detector.step(rules, now: 0, holding: ["Phone"], recording: nil, automatic: false)
    #expect(detector.episodeOpen("Phone", now: 60000, rules))
    _ = detector.step(rules, now: 60000, holding: [], recording: nil, automatic: false)
    #expect(detector.episodeOpen("Phone", now: 79999, rules) && !detector.episodeOpen("Phone", now: 80000, rules))
}
