import AppKit
@testable import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Observation
import SwiftUI
import Testing

private let meetings = MeetingRules(sustainMs: 5000, graceMs: 20000, callMinMs: 120_000, minHeard: 10_000, apps: [
    MeetingApp(name: "Zoom", processes: ["us.zoom.xos"], browser: false, linkHosts: ["zoom.us"]),
    MeetingApp(name: "Chrome", processes: ["com.google.Chrome.helper"], browser: true, linkHosts: ["meet.google.com", "zoom.us"]),
    MeetingApp(name: "Teams", processes: ["com.microsoft.teams2"], browser: false, linkHosts: ["teams.microsoft.com"]),
    MeetingApp(name: "FaceTime", processes: ["com.apple.FaceTime", "com.apple.avconferenced"], browser: false),
    MeetingApp(name: "Phone", processes: ["com.apple.mobilephone", "com.apple.avconferenced"], browser: false),
])

/// The microphone's watch, held by the test: it tells what the test says, and counts its starts and stops. With `reads`, it
/// can make a fresh read (R5), which it owes until the test answers it.
@MainActor private final class FakeWatch {
    var tell: (@Sendable ([String]?) -> Void)?
    var starts = 0, stops = 0
    var reads = false
    private(set) var asked: [@Sendable (FreshRead) -> Void] = []
    func start(_ told: @escaping @Sendable ([String]?) -> Void) -> (stop: @MainActor () -> Void, recheck: FreshReadAsk?) {
        starts += 1; tell = told
        var recheck: FreshReadAsk?
        if reads { recheck = { [weak self] answer in self?.asked.append(answer) } }
        return (stop: { [weak self] in self?.stops += 1 }, recheck: recheck)
    }
    /// The oldest fresh read still owed answers.
    func answer(_ read: FreshRead) { if !asked.isEmpty { asked.removeFirst()(read) } }
}

/// The recorder, held by the test: Record runs at once with the next id, the stop at a call's end ends it in a later turn, as the
/// controller's does, unless `endsAtStop` is off, as a stop still under way, and tells detection it stopped by itself, as the
/// app's wiring does (`connectStopByItself`).
@MainActor @Observable private final class FakeRecorder {
    var now: RunningRecording?
    var starts: [String] = []
    var stops = 0
    /// The recordings each stop at a call's end was for, and each stop after a long quiet (recording R34).
    var stopped: [String] = []
    var quietStops: [String] = []
    var endsAtStop = true
    @ObservationIgnored private weak var detection: MeetingDetection?
    /// The stop at a call's end under way ends the recording, stopped and saved, as told to detection.
    func stoppedByItself() {
        guard let id = now?.id else { return }
        now = nil; detection?.stoppedAtCallEnd(id)
    }
    func connect(_ detection: MeetingDetection) {
        self.detection = detection
        // Weak: the detection can outlive the test's rig, and a late event then finds no recorder.
        detection.running = { [weak self] in self?.now }
        detection.start = { [weak self] app in
            guard let self else { return nil }
            starts.append(app)
            let id = "r\(starts.count)"; now = RunningRecording(id: id, paused: false); return id
        }
        detection.startNext = detection.start
        detection.stopAtCallEnd = { [weak self] id in
            guard let self else { return }
            stops += 1; stopped.append(id)
            if endsAtStop { Task { @MainActor [weak self] in self?.stoppedByItself() } }
        }
        detection.stopAfterQuiet = { [weak self] in self?.quietStops.append($0) }
    }
}

/// A timer's sleep, held by the test: each sleep waits until the test wakes it, or until its task is cancelled.
final class TestSleeper: @unchecked Sendable {
    private struct Sleep { let id: Int; let ms: Int; let continuation: CheckedContinuation<Void, Error> }
    private let lock = NSLock()
    private var sleeping: [Sleep] = []
    private var cancelledEarly: Set<Int> = []
    private var count = 0
    /// A cancelled sleep stays asleep until woken, as one that missed its cancellation would.
    var ignoresCancellation = false
    func sleep(_ ms: Int) async throws {
        let id = lock.withLock { count += 1; return count }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let cancelled = lock.withLock {
                    if cancelledEarly.remove(id) != nil { return true }
                    sleeping.append(Sleep(id: id, ms: ms, continuation: continuation)); return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let cancelled: Sleep? = lock.withLock {
                guard !ignoresCancellation else { return nil }
                guard let index = sleeping.firstIndex(where: { $0.id == id }) else { cancelledEarly.insert(id); return nil }
                return sleeping.remove(at: index)
            }
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }
    /// How many sleeps were started.
    var started: Int { lock.withLock { count } }
    /// How long each sleep still asleep asked for, oldest first.
    var asleep: [Int] { lock.withLock { sleeping.map(\.ms) } }
    /// The oldest sleep still asleep wakes.
    func wakeOldest() { lock.withLock { sleeping.isEmpty ? nil : sleeping.removeFirst() }?.continuation.resume() }
    /// Every sleep still asleep wakes, oldest first, as its moment came.
    func wakeAll() { for sleep in lock.withLock({ defer { sleeping = [] }; return sleeping }) { sleep.continuation.resume() } }
}

/// The detection, on a clock the test moves, with its real timer over a sleep the test wakes.
@MainActor private final class Rig {
    var clock = 0
    let watch = FakeWatch(), recorder = FakeRecorder(), sleeper = TestSleeper()
    var automatic = false
    /// The bundle ids of the apps running (R1), and how many times detection read them.
    var running: [String] = []
    var runningReads = 0
    /// The vetoes detection logged, by their codes.
    var vetoes: [String] = []
    /// Each change of the call detection told (recording R45).
    var calls: [Bool] = []
    /// What the recording heard, as its capture would tell it (detection R5, recording R34).
    var heard = RecordingQuiet()
    lazy var detection: MeetingDetection = {
        // Weak: a test's detection, held by its controller's callbacks, can see a late event after the rig is gone.
        let detection = MeetingDetection(rules: meetings, snapshotMs: 1000, watch: { [watch] in watch.start($0) }, now: { [weak self] in self?.clock ?? 0 },
                                         sleep: { [sleeper] in try await sleeper.sleep($0) })
        recorder.connect(detection)
        detection.automatic = { [weak self] in self?.automatic ?? false }
        detection.runningApps = { [weak self] in
            guard let self else { return [] }
            runningReads += 1; return running
        }
        detection.vetoed = { [weak self] in self?.vetoes.append($0) }
        detection.callChanged = { [weak self] in self?.calls.append($0) }
        detection.quiet = { [weak self] in self?.heard ?? RecordingQuiet() }
        return detection
    }()
    /// The watch tells these bundle ids at `at`, and the detection has taken them.
    func holding(_ ids: [String], at: Int) async throws {
        clock = at; watch.tell?(ids); try await settled()
    }
    /// The timer's moment comes: its sleep wakes at `at`.
    func timer(at: Int) async throws { clock = at; sleeper.wakeAll(); try await settled() }
    /// The main actor has run what the watch, the recorder and the timer handed it.
    func settled() async throws { for _ in 0..<20 { await Task.yield() } }
}

// spec: detection R6. Stopping leaves no owner behind in a recorder awaiting its next change,
// or a stopped watch that can still deliver one report.
@MainActor @Test func stoppedDetectionReleasesItsObservers() async {
    let watch = FakeWatch(), recorder = FakeRecorder()
    weak var observed: MeetingDetection?
    do {
        let detection = MeetingDetection(rules: meetings, snapshotMs: 1000, watch: { watch.start($0) })
        observed = detection
        recorder.connect(detection)
        detection.follow(true)
        detection.follow(false)
    }
    #expect(watch.stops == 1)
    #expect(observed == nil)
    watch.tell?(["us.zoom.xos"])
    recorder.now = RunningRecording(id: "manual", paused: false)
    await Task.yield()
    #expect(recorder.starts.isEmpty && recorder.stops == 0)
}

// spec: detection R5 R6. The reply may outlive the watch and the recording that asked for it.
@MainActor @Test func stoppedDetectionReleasesAnOutstandingRead() async throws {
    weak var observed: MeetingDetection?
    let watch: FakeWatch
    do {
        let rig = try await freshReadRig()
        observed = rig.detection
        watch = rig.watch
        try await rig.holding([], at: 6000)
        try await rig.timer(at: 26000)
        #expect(watch.asked.count == 1)
        rig.detection.follow(false)
    }
    #expect(observed == nil)
    watch.answer(.holding([]))
}

// spec: detection R3 R4 R5 R7
@MainActor @Test func aPromptedRecordingStopsWithItsAppsEpisodeAndOneTimerWaitsAtATime() async throws {
    let rig = Rig(), detection = rig.detection
    #expect(!detection.armed)
    detection.follow(true)
    #expect(rig.watch.starts == 1 && detection.wakeAt == nil, "no episode: only the watch, no timer")
    try await rig.holding(["us.zoom.xos"], at: 0)
    #expect(detection.wakeAt == 5000 && rig.sleeper.asleep == [5000] && detection.offer == nil)
    // Another wake before the moment: still one timer, to the same moment.
    try await rig.holding(["us.zoom.xos", "com.apple.Music"], at: 2000)
    #expect(rig.sleeper.asleep == [3000] && detection.offer == nil)
    try await rig.timer(at: 5000)
    #expect(detection.offer?.app == "Zoom" && detection.wakeAt == nil && rig.sleeper.asleep.isEmpty,
            "offered once, by the timer; nothing waits while Zoom holds the microphone")
    detection.record(try #require(detection.offer))
    #expect(rig.recorder.starts == ["Zoom"] && detection.offer == nil)
    try await rig.settled()
    try await rig.holding([], at: 6000)
    #expect(detection.wakeAt == 26000 && rig.sleeper.asleep == [20000] && rig.recorder.stops == 0)
    // Zoom holds the microphone again: the end's timer is cancelled; letting go again sets one, alone.
    try await rig.holding(["us.zoom.xos"], at: 10000)
    #expect(rig.sleeper.asleep.isEmpty && detection.wakeAt == nil)
    try await rig.holding([], at: 12000)
    #expect(rig.sleeper.asleep == [20000] && detection.wakeAt == 32000)
    try await rig.timer(at: 32000)
    #expect(rig.recorder.stops == 1 && rig.recorder.now == nil && detection.wakeAt == nil && rig.sleeper.asleep.isEmpty)
    // Not now takes the next prompt away; nothing else happens.
    try await rig.holding(["us.zoom.xos"], at: 40000)
    try await rig.timer(at: 45000)
    #expect(detection.offer?.app == "Zoom")
    detection.dismiss(try #require(detection.offer))
    #expect(detection.offer == nil && rig.recorder.starts == ["Zoom"])
}

// A call is on from its app's sustain moment, which the one timer wakes for also when a recording made its offer count as made,
// until grace after the last let-go, a short let-go staying one call; a probe is none; detection off ends it. Each change is
// told once, in the step that makes it.
// spec: recording R45 detection R2 R3 R7
@MainActor @Test func aCallIsOnFromItsSustainMomentUntilGraceAfterItsLastLetGo() async throws {
    let rig = Rig(), detection = rig.detection
    detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.holding([], at: 1000) // a probe
    #expect(!detection.inCall && detection.wakeAt == 21000)
    try await rig.timer(at: 21000)
    #expect(!detection.inCall && rig.calls.isEmpty && detection.wakeAt == nil)
    rig.recorder.now = RunningRecording(id: "m1", paused: false); try await rig.settled()
    try await rig.holding(["us.zoom.xos"], at: 30000)
    #expect(detection.offer == nil && !detection.inCall && detection.wakeAt == 35000 && rig.sleeper.asleep == [5000])
    try await rig.timer(at: 35000)
    #expect(detection.inCall && rig.calls == [true] && detection.wakeAt == nil)
    rig.recorder.now = nil; try await rig.settled()
    try await rig.holding([], at: 40000)
    try await rig.holding(["us.zoom.xos"], at: 50000) // a let-go shorter than grace
    #expect(detection.inCall && rig.calls == [true] && detection.offer == nil)
    try await rig.holding([], at: 51000)
    #expect(detection.wakeAt == 71000)
    try await rig.timer(at: 71000)
    #expect(!detection.inCall && rig.calls == [true, false])
    try await rig.holding(["us.zoom.xos"], at: 80000)
    try await rig.timer(at: 85000)
    #expect(detection.inCall && detection.offer != nil && rig.calls == [true, false, true])
    detection.follow(false)
    #expect(!detection.inCall && rig.calls == [true, false, true, false])
}

// spec: calendar R2 detection R5: a recording's call is the app it names, or for any other Record the first listed app holding the
// microphone as the watch last told, only while detection is on; its link hosts are that app's
@MainActor @Test func theCallsLinkHostsAreItsAppsOrTheMicrophonesFirstApps() async throws {
    let rig = Rig(), detection = rig.detection
    #expect(detection.linkHosts(of: "Zoom") == ["zoom.us"] && detection.linkHosts(of: "Unknown").isEmpty)
    #expect(detection.linkHosts(of: nil).isEmpty, "detection off: no app known")
    detection.follow(true)
    try await rig.holding(["com.google.Chrome.helper", "us.zoom.xos", "com.apple.Music"], at: 0)
    #expect(detection.linkHosts(of: nil) == ["zoom.us"], "the first in the file's order")
    #expect(detection.linkHosts(of: "Chrome") == ["meet.google.com", "zoom.us"], "the app named wins")
    try await rig.holding(["com.google.Chrome.helper"], at: 1000)
    #expect(detection.linkHosts(of: nil) == ["meet.google.com", "zoom.us"])
    try await rig.holding([], at: 2000)
    #expect(detection.linkHosts(of: nil).isEmpty, "none holds it now")
    try await rig.holding(["us.zoom.xos"], at: 3000)
    detection.follow(false)
    #expect(detection.linkHosts(of: nil).isEmpty, "detection turned off")
}

// spec: detection R5
@MainActor @Test func aPausedOwnedRecordingIsNotStoppedAndStaysTheUsers() async throws {
    let rig = Rig(), detection = rig.detection
    rig.automatic = true
    detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.timer(at: 5000)
    #expect(rig.recorder.starts == ["Zoom"] && detection.offer == nil, "a native app starts with no question")
    try await rig.settled()
    rig.recorder.now = RunningRecording(id: "r1", paused: true)
    try await rig.settled()
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.recorder.stops == 0 && rig.recorder.now?.paused == true)
    // Resumed later, its call ending again stops nothing: it is the user's now.
    rig.recorder.now = RunningRecording(id: "r1", paused: false)
    try await rig.holding(["us.zoom.xos"], at: 40000)
    try await rig.holding([], at: 41000)
    try await rig.timer(at: 61000)
    #expect(rig.recorder.stops == 0)
}

// spec: detection R4
@MainActor @Test func aBrowserIsOnlyOfferedAndARecordingTakesThePromptAway() async throws {
    let rig = Rig(), detection = rig.detection
    rig.automatic = true
    detection.follow(true)
    try await rig.holding(["com.google.Chrome.helper"], at: 0)
    try await rig.timer(at: 5000)
    #expect(detection.offer?.app == "Chrome" && rig.recorder.starts.isEmpty)
    rig.recorder.now = RunningRecording(id: "by-hand", paused: false)
    try await rig.settled()
    #expect(detection.offer == nil)
}

// spec: detection R6 R7
@MainActor @Test func turningDetectionOffEndsItsWatchTimerAndPromptAtOnce() async throws {
    let rig = Rig(), detection = rig.detection
    detection.follow(true)
    let late = try #require(rig.watch.tell)
    try await rig.holding(["us.zoom.xos"], at: 0)
    #expect(detection.armed && rig.sleeper.asleep == [5000])
    try await rig.timer(at: 5000)
    #expect(detection.offer?.app == "Zoom")
    try await rig.holding([], at: 6000)
    #expect(rig.sleeper.asleep == [20000])
    detection.follow(false)
    #expect(rig.watch.stops == 1 && detection.offer == nil && !detection.armed && detection.wakeAt == nil)
    try await rig.settled()
    #expect(rig.sleeper.asleep.isEmpty, "the timer's sleep is cancelled")
    // What the old watch tells after it is dropped does nothing.
    late(["us.zoom.xos"]); try await rig.settled()
    #expect(detection.offer == nil && !detection.armed && rig.sleeper.asleep.isEmpty)
    // On again: a new watch, and a new detector that owns nothing.
    detection.follow(true)
    #expect(rig.watch.starts == 2 && detection.armed)
    // A watch the audio server refuses rests until detection is turned on again.
    rig.watch.tell?(nil); try await rig.settled()
    #expect(rig.watch.stops == 2 && !detection.armed)
    detection.follow(true)
    #expect(rig.watch.starts == 2)
    detection.follow(false); detection.follow(true)
    #expect(rig.watch.starts == 3 && detection.armed)
}

// A timer replaced by a newer one does nothing if its sleep wakes anyway, as one that missed its cancellation would:
// one timer is ever alive.
// spec: detection R7
@MainActor @Test func aReplacedTimerThatWakesAnywayDoesNothing() async throws {
    let rig = Rig(), detection = rig.detection
    rig.sleeper.ignoresCancellation = true
    detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.holding(["us.zoom.xos", "com.apple.Music"], at: 2000)
    #expect(rig.sleeper.asleep == [5000, 3000], "the first sleep missed its cancellation")
    rig.clock = 3000; rig.sleeper.wakeOldest(); try await rig.settled()
    #expect(rig.sleeper.asleep == [3000] && detection.offer == nil && detection.wakeAt == 5000)
    try await rig.timer(at: 5000)
    #expect(detection.offer?.app == "Zoom" && rig.sleeper.asleep.isEmpty)
}

// Each saved switch takes effect on the main actor before its save returns: detection saved off ends the watch, the
// timer and the prompt at once, and a wake queued before does nothing after; with "Record meetings automatically" saved
// off, the next due offer is a prompt, not a start. A check launch never follows the switch.
// spec: detection R6
@MainActor @Test func aSavedSwitchTakesEffectBeforeTheSaveReturns() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let settings = AppSettings(dir: dir), rig = Rig(), detection = rig.detection
    rig.sleeper.ignoresCancellation = true
    try await settings.update { $0.recordMeetings = true }
    followSettings(detection, settings: settings, allowed: true)
    let late = try #require(rig.watch.tell)
    try await rig.holding(["us.zoom.xos"], at: 0)
    #expect(rig.sleeper.asleep == [5000])
    try await settings.update { $0.detectMeetings = false }
    #expect(rig.watch.stops == 1 && !detection.armed && detection.wakeAt == nil)
    // The watch's late tell and the timer's sleep wake after the save: nothing starts.
    late(["us.zoom.xos"]); try await rig.timer(at: 5000)
    #expect(detection.offer == nil && rig.recorder.starts.isEmpty)
    try await settings.update { $0.detectMeetings = true }
    #expect(rig.watch.starts == 2)
    try await rig.holding(["us.zoom.xos"], at: 10000)
    try await settings.update { $0.recordMeetings = false }
    try await rig.timer(at: 15000)
    #expect(detection.offer?.app == "Zoom" && rig.recorder.starts.isEmpty)
    let check = Rig()
    followSettings(check.detection, settings: settings, allowed: false)
    try await settings.update { $0.recordMeetings = true }
    #expect(check.watch.starts == 0 && !check.detection.armed)
}

@MainActor @Observable private final class FirstRunReadiness { var ready = false }

// A call during setup must not consume an episode or open a recording. The freshly armed watch
// reads only current holding; no pre-readiness call is reconstructed, and disabling readiness
// does not drop the stop handling for an already recording call.
// spec: setup R13 R16 R22 detection R3 R5 R6
@MainActor @Test func firstRunReadinessArmsOnlyACurrentCallAndKeepsItsStop() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let settings = AppSettings(dir: dir), rig = Rig(), detection = rig.detection, gate = FirstRunReadiness()
    try await settings.update { $0.recordMeetings = true }
    let follow = followSettings(detection, settings: settings, allowed: true,
                               ready: { gate.ready }, recordingActive: { rig.recorder.now != nil })
    defer { follow.cancel(); detection.follow(false) }
    #expect(rig.watch.starts == 0 && !detection.armed)
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.timer(at: 5000)
    #expect(rig.recorder.starts.isEmpty && detection.offer == nil)
    // The earlier call ended while setup was incomplete.
    gate.ready = true; try await rig.settled()
    #expect(rig.watch.starts == 1)
    try await rig.holding([], at: 8000)
    try await rig.timer(at: 13000)
    #expect(rig.recorder.starts.isEmpty)
    // A queued timer loses to newly unavailable capture readiness.
    try await rig.holding(["us.zoom.xos"], at: 14000)
    let stale = try #require(rig.watch.tell)
    gate.ready = false
    stale(["us.zoom.xos"]); try await rig.timer(at: 19000)
    #expect(rig.recorder.starts.isEmpty && !detection.armed)
    // New readiness makes a fresh watch of a call still on the microphone.
    gate.ready = true; try await rig.settled()
    #expect(rig.watch.starts == 2)
    try await rig.holding(["us.zoom.xos"], at: 20000)
    try await rig.timer(at: 25000)
    #expect(rig.recorder.starts == ["Zoom"])
    gate.ready = false; try await rig.settled()
    #expect(detection.armed && rig.recorder.now != nil)
    try await rig.holding([], at: 26000)
    try await rig.timer(at: 46000)
    #expect(rig.recorder.stops == 1 && rig.recorder.now == nil)
    try await rig.settled()
    #expect(!detection.armed)
    // Ready but no explicit automatic opt-in now: prompt only.
    try await settings.update { $0.recordMeetings = false }
    gate.ready = true; try await rig.settled()
    try await rig.holding(["us.zoom.xos"], at: 50000)
    try await rig.timer(at: 55000)
    #expect(detection.offer?.app == "Zoom" && rig.recorder.starts == ["Zoom"])
}

// A temporary loss of readiness does not turn the same call into another offer after the user stopped it.
// The watch must still notice a real end and allow the next episode.
// spec: detection R2 R3 R5 setup R13
@MainActor @Test func readinessReturningNeverRestartsAStoppedCall() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let settings = AppSettings(dir: dir), rig = Rig(), gate = FirstRunReadiness()
    try await settings.update { $0.recordMeetings = true }
    gate.ready = true
    let watch = followSettings(rig.detection, settings: settings, allowed: true,
                               ready: { gate.ready }, recordingActive: { rig.recorder.now != nil })
    defer { watch.cancel(); rig.detection.follow(false) }
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.timer(at: 5000)
    #expect(rig.recorder.starts == ["Zoom"])
    rig.recorder.now = nil; try await rig.settled()
    gate.ready = false; try await rig.settled()
    gate.ready = true; try await rig.settled()
    try await rig.holding(["us.zoom.xos"], at: 6000)
    try await rig.timer(at: 11000)
    #expect(rig.recorder.starts == ["Zoom"] && rig.detection.offer == nil)
    gate.ready = false; try await rig.settled()
    try await rig.holding([], at: 12000)
    try await rig.timer(at: 32000)
    gate.ready = true; try await rig.settled()
    try await rig.holding(["us.zoom.xos"], at: 33000)
    try await rig.timer(at: 38000)
    #expect(rig.recorder.starts == ["Zoom", "Zoom"])
}

// An existing watch can see another app come and go while a previously offered call is still held.
// Only an app that still holds the microphone when capture becomes ready can get an offer.
// spec: detection R3 R4 setup R13
@MainActor @Test func readinessReturningOffersOnlyAStillHeldNewCall() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let settings = AppSettings(dir: dir), rig = Rig(), gate = FirstRunReadiness()
    gate.ready = true
    let watch = followSettings(rig.detection, settings: settings, allowed: true, ready: { gate.ready })
    defer { watch.cancel(); rig.detection.follow(false) }
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.timer(at: 5000)
    let zoom = try #require(rig.detection.offer)
    gate.ready = false; try await rig.settled()
    try await rig.holding(["us.zoom.xos", "com.microsoft.teams2"], at: 6000)
    try await rig.timer(at: 11000)
    #expect(rig.detection.offer == zoom && rig.detection.wakeAt == nil)
    try await rig.holding(["us.zoom.xos", "com.google.Chrome.helper"], at: 12000)
    try await rig.timer(at: 17000)
    #expect(rig.detection.offer == zoom)
    gate.ready = true; try await rig.settled()
    #expect(rig.detection.offer?.app == "Chrome" && rig.recorder.starts.isEmpty)
}

// The island shows detection's offer as its prompt, and its Record and Not now are detection's; a recording that starts
// and detection turned off take the prompt away at once.
// spec: detection R4
@MainActor @Test(.timeLimit(.minutes(1))) func theIslandShowsTheOfferAndAnswersIt() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let presence = try JSONDecoder().decode(PresenceConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/presence.json")))
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }; island.announce = { _ in }
    defer { island.hide() }
    let rig = Rig(), detection = rig.detection
    connectPrompt(island, detection: detection)
    detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.timer(at: 5000)
    #expect(island.prompt?.app == "Zoom")
    island.answerPrompt(record: false)
    try await rig.settled()
    #expect(detection.offer == nil && island.prompt == nil && rig.recorder.starts.isEmpty)
    try await rig.holding(["us.zoom.xos", "com.google.Chrome.helper"], at: 6000)
    try await rig.timer(at: 11000)
    #expect(island.prompt?.app == "Chrome")
    island.answerPrompt(record: true)
    try await rig.settled()
    #expect(rig.recorder.starts == ["Chrome"] && detection.offer == nil && island.prompt == nil)
    // A recording started by hand takes the prompt away; so does turning detection off.
    let other = Rig(), second = other.detection
    connectPrompt(island, detection: second)
    second.follow(true)
    try await other.holding(["us.zoom.xos"], at: 0); try await other.timer(at: 5000)
    #expect(island.prompt?.app == "Zoom")
    other.recorder.now = RunningRecording(id: "by-hand", paused: false); try await other.settled()
    #expect(island.prompt == nil && second.offer == nil)
    other.recorder.now = nil
    try await other.holding(["us.zoom.xos", "com.google.Chrome.helper"], at: 6000); try await other.timer(at: 11000)
    #expect(island.prompt?.app == "Chrome")
    second.follow(false); try await other.settled()
    #expect(island.prompt == nil)
}

/// An island over a stand-in notched screen, with its prompt's time over a sleep the test wakes and no announcement.
@MainActor private func promptIsland(pointer: CGPoint? = nil) throws -> (IslandController, TestSleeper) {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let presence = try JSONDecoder().decode(PresenceConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/presence.json")))
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    let sleeper = TestSleeper()
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { pointer }; island.announce = { _ in }
    island.promptMs = 30_000; island.sleep = { [sleeper] in try await sleeper.sleep($0) }
    return (island, sleeper)
}

// The same app's next episode is a new offer: the prompt takes it with its own time, not what was left of the last.
// spec: detection R4
@MainActor @Test(.timeLimit(.minutes(1))) func theSameAppsNextOfferIsANewPromptWithItsOwnTime() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let (island, prompts) = try promptIsland()
    defer { island.hide() }
    let rig = Rig(), detection = rig.detection
    connectPrompt(island, detection: detection)
    detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.timer(at: 5000)
    #expect(island.prompt != nil && prompts.started == 1)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    try await rig.holding(["us.zoom.xos"], at: 27000)
    try await rig.timer(at: 32000)
    #expect(island.prompt == detection.offer.map(IslandOffer.app) && island.prompt?.app == "Zoom" && prompts.started == 2 && prompts.asleep == [30_000], "the new offer's own time, alone")
}

extension HeadsUpIslandTests {
    // One prompt at a time: a calendar meeting's heads-up replaces an app's prompt, and the app's offer ending, as detection is
    // turned off, leaves the heads-up in place; the heads-up's Record never reaches detection. What detection's offer sends the
    // island is held until the test lets it through, so each step is seen once it has happened.
    // spec: calendar R12 detection R4
    @Test(.timeLimit(.minutes(1))) func anAppsOfferEndingLeavesAMeetingsHeadsUpInPlace() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let (island, _) = try promptIsland()
        defer { island.hide() }
        let rig = Rig(), detection = rig.detection, gate = Gate()
        connectPrompt(island, detection: detection, later: { gate.later($0) })
        detection.follow(true)
        try await rig.holding(["us.zoom.xos"], at: 0)
        try await waitUntil { rig.sleeper.asleep == [5000] }
        try await rig.timer(at: 5000)
        try await waitUntil { detection.offer?.app == "Zoom" && !gate.held.isEmpty }
        gate.release()
        #expect(island.prompt?.app == "Zoom")
        let soon = MeetingHeadsUp(events: ["sync:1"], title: "Sync", startMs: island.now() + 120_000, id: 1)
        island.showPrompt(.meeting(soon))
        #expect(island.prompt == .meeting(soon) && detection.offer?.app == "Zoom")
        detection.follow(false)
        try await waitUntil { detection.offer == nil && !gate.held.isEmpty }
        gate.release() // the app's offer ending reaches the island
        #expect(island.prompt == .meeting(soon))
        island.answerPrompt(record: true)
        #expect(rig.recorder.starts.isEmpty && island.prompt == nil)
    }
}

/// Holds back what detection's offer sends the island until the test lets it through.
@MainActor private final class Gate {
    var held: [@MainActor @Sendable () -> Void] = []
    nonisolated func later(_ work: @escaping @MainActor @Sendable () -> Void) { MainActor.assumeIsolated { held.append(work) } }
    func release() { let now = held; held = []; for work in now { work() } }
}

/// Zoom's prompt shown, then Chrome's offer made while the island has not heard of it yet.
@MainActor private func replacedBeforeShown() async throws -> (IslandController, TestSleeper, Rig, Gate) {
    let (island, prompts) = try promptIsland()
    let rig = Rig(), detection = rig.detection, gate = Gate()
    connectPrompt(island, detection: detection, later: { gate.later($0) })
    detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.timer(at: 5000)
    gate.release(); try await rig.settled()
    #expect(island.prompt?.app == "Zoom" && prompts.asleep == [30_000])
    try await rig.holding(["us.zoom.xos", "com.google.Chrome.helper"], at: 6000)
    try await rig.timer(at: 11000)
    #expect(detection.offer?.app == "Chrome" && island.prompt?.app == "Zoom", "the island has not heard of Chrome yet")
    return (island, prompts, rig, gate)
}

// A prompt's time up is for the offer it shows: the old prompt's time running out after a newer offer took its place, before
// the island showed it, drops nothing but the old offer.
// spec: detection R4
@MainActor @Test(.timeLimit(.minutes(1))) func anOldPromptsTimeUpNeverDropsANewerOffer() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let (island, prompts, rig, gate) = try await replacedBeforeShown()
    defer { island.hide() }
    prompts.wakeAll(); try await rig.settled()
    #expect(island.prompt == nil && rig.detection.offer?.app == "Chrome", "Zoom's time is up; Chrome's offer stays")
    gate.release()
    #expect(island.prompt == rig.detection.offer.map(IslandOffer.app) && island.prompt?.app == "Chrome")
}

// A click on Record is the user's choice: on a prompt a newer offer replaced before the island showed it, it records the
// app the prompt showed, which owns the recording, as a Record clicked after the app let go does (R5).
// spec: detection R4 R5
@MainActor @Test(.timeLimit(.minutes(1))) func recordOnAReplacedPromptRecordsTheShownApp() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let (island, _, rig, gate) = try await replacedBeforeShown()
    defer { island.hide() }
    island.answerPrompt(record: true)
    try await rig.settled()
    #expect(rig.recorder.starts == ["Zoom"] && island.prompt == nil && rig.detection.offer == nil, "Chrome's offer goes with the recording")
    gate.release()
    #expect(island.prompt == nil)
    // Zoom's episode ends, with no other app on the microphone: its recording stops.
    try await rig.holding([], at: 12000)
    try await rig.timer(at: 32000)
    #expect(rig.recorder.stops == 1)
}

private func recordingConfig() throws -> CaptureConfig {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/config/recording.json"))) as? [String: Any])
    json["probeSeconds"] = 0.01
    return try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
}
@MainActor private func until(_ done: () -> Bool) async throws {
    for _ in 0..<2000 where !done() { try await Task.sleep(for: .milliseconds(2)) }
    try #require(done())
}

// The real controller, with an injected microphone: the prompt's Record makes a note named after the app, the end of
// the app's episode stops it as Stop does, and a paused one is left running.
// spec: detection R5 recording R36
@MainActor @Test(.timeLimit(.minutes(1))) func theControllersRecordingIsNamedAfterTheAppAndStopsWithItUnlessPaused() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let config = try recordingConfig(), gate = SourceOpenGate()
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    let controller = RecordingController(store: store, config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source, sounding: true) } }
    let rig = Rig(), detection = rig.detection, (island, _) = try promptIsland()
    defer { island.hide() }
    connectDetection(detection, recording: controller, library: NotesLibrary(store: store, load: { try await store.load($0) })) {}
    connectStopByItself(detection, recording: controller, island: island, feed: RecordingFeed())
    detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.timer(at: 5000)
    detection.record(try #require(detection.offer))
    try await until { controller.state == .recording }
    let id = try #require(controller.lastID)
    #expect(try await store.load(id).header.title.hasPrefix(S.notesTitleApp("Zoom", "")))
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    try await until { controller.state == .idle }
    #expect(try await store.load(id).header.status == .processing && store.readStop(id) == .callEnded)
    #expect(island.prompt?.kind == .stopped)
    island.endPrompt()
    // The next call's recording, paused when the call ends, keeps recording.
    try await rig.holding(["us.zoom.xos"], at: 30000)
    try await rig.timer(at: 35000)
    detection.record(try #require(detection.offer))
    try await until { controller.state == .recording }
    await controller.pauseForCheck()
    try await rig.holding([], at: 36000)
    try await rig.timer(at: 56000)
    try await rig.settled()
    #expect(controller.state == .recording && controller.paused)
    controller.stop(); try await until { controller.state == .idle }
}

// MARK: The fresh read that only vetoes a stop (R5)

/// A rig whose watch can make a fresh read, which the test answers, with Zoom's recording started by detection: Zoom held the
/// microphone from 0, its recording started at 5000 and runs.
@MainActor private func freshReadRig() async throws -> Rig {
    let rig = Rig()
    rig.watch.reads = true; rig.automatic = true
    rig.detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.timer(at: 5000)
    #expect(rig.recorder.starts == ["Zoom"] && rig.recorder.now?.id == "r1")
    return rig
}

// A read is asked for only when the detector itself asks to stop the recording it owns, so a let-go the watch missed is never
// made by one: another app's episode ending stops nothing and asks for nothing, as today.
// spec: detection R5
@MainActor @Test func aFreshReadNeverCreatesALetGo() async throws {
    let rig = try await freshReadRig()
    try await rig.holding(["us.zoom.xos", "com.google.Chrome.helper"], at: 6000)
    // Zoom lets go too, but the watch misses it: it only hears Chrome let go.
    try await rig.holding(["us.zoom.xos"], at: 7000)
    try await rig.timer(at: 27000)
    #expect(rig.watch.asked.isEmpty && rig.recorder.stops == 0 && rig.recorder.now?.id == "r1")
}

// The answer for a recording that ended is dropped, never fed to the detector: the next recording, whose app let go unheard,
// keeps recording past graceSeconds.
// spec: detection R5
@MainActor @Test func aDelayedAnswerForAnEndedRecordingIsDroppedAndTheNextOneKeepsRecording() async throws {
    let rig = try await freshReadRig(), detection = rig.detection
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.watch.asked.count == 1 && rig.recorder.stops == 0, "the stop waits for the read")
    rig.recorder.now = nil; try await rig.settled() // the user stops it
    try await rig.holding(["com.google.Chrome.helper"], at: 27000)
    try await rig.timer(at: 32000)
    detection.record(try #require(detection.offer))
    #expect(rig.recorder.now?.id == "r2")
    try await rig.settled()
    // Chrome lets go, unheard; the old answer says nothing holds the microphone.
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(detection.wakeAt == nil && rig.sleeper.asleep.isEmpty, "no let-go, no end to wait for")
    try await rig.timer(at: 60000)
    #expect(rig.recorder.now?.id == "r2" && rig.recorder.stops == 0)
}

// An answer naming an app the watch missed, while nothing records, opens no episode: no offer, no start.
// spec: detection R5
@MainActor @Test func anAnswerNamingAMissedAppWhileIdleOpensNoEpisode() async throws {
    let rig = try await freshReadRig(), detection = rig.detection
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    rig.recorder.now = nil; try await rig.settled()
    rig.watch.answer(.holding(["us.zoom.xos"])); try await rig.settled()
    try await rig.timer(at: 40000)
    #expect(detection.offer == nil && detection.wakeAt == nil && rig.recorder.starts == ["Zoom"] && rig.recorder.stops == 0)
}

// Another listed app on the microphone in the fresh read, one the watch has not told of, cancels the stop; the recording, no
// longer the app's, runs on, and that app's episode ending later, with nothing on the microphone, stops nothing.
// spec: detection R5
@MainActor @Test func anotherAppOnTheMicrophoneVetoesTheStopAndNothingStopsItLater() async throws {
    let rig = try await freshReadRig()
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    rig.watch.answer(.holding(["com.google.Chrome.helper"])); try await rig.settled()
    #expect(rig.recorder.stops == 0 && rig.vetoes == ["stop-vetoed-held"])
    try await rig.holding(["com.google.Chrome.helper"], at: 30000)
    try await rig.holding([], at: 31000)
    try await rig.timer(at: 51000)
    #expect(rig.recorder.stops == 0 && rig.recorder.now?.id == "r1" && rig.watch.asked.isEmpty)
}

// The recording's own app back on the microphone cancels the stop: in the read, or in a list the watch told after the ask.
// spec: detection R5
@MainActor @Test func theOwnersAppBackOnTheMicrophoneVetoesTheStop() async throws {
    let rig = try await freshReadRig()
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    rig.watch.answer(.holding(["us.zoom.xos"])); try await rig.settled()
    #expect(rig.recorder.stops == 0 && rig.vetoes == ["stop-vetoed-held"])
    // The next recording: Zoom takes the microphone again after the ask and lets go before the answer, which finds none.
    let next = try await freshReadRig()
    try await next.holding([], at: 6000)
    try await next.timer(at: 26000)
    try await next.holding(["us.zoom.xos"], at: 26500)
    try await next.holding([], at: 26600)
    next.watch.answer(.holding([])); try await next.settled()
    #expect(next.recorder.stops == 0 && next.vetoes == ["stop-vetoed-held"])
}

// A read that keeps failing, as an identity the server will not give, cancels each stop; the recording runs on, losing nothing.
// spec: detection R5
@MainActor @Test func aPersistingIdentityFailureVetoesTheStop() async throws {
    let rig = try await freshReadRig()
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    rig.watch.answer(.failed); try await rig.settled()
    #expect(rig.recorder.stops == 0 && rig.recorder.now?.id == "r1" && rig.vetoes == ["stop-vetoed-read-failed"])
}

// Each veto is logged once by its fixed code, with no name; a stop that goes ahead logs none.
// spec: detection R5
@MainActor @Test func eachVetoIsLoggedByItsCode() async throws {
    let held = try await freshReadRig(), failed = try await freshReadRig(), clear = try await freshReadRig()
    for rig in [held, failed, clear] {
        try await rig.holding([], at: 6000)
        try await rig.timer(at: 26000)
    }
    held.watch.answer(.holding(["com.google.Chrome.helper", "com.apple.Music"])); failed.watch.answer(.failed); clear.watch.answer(.holding(["com.apple.Music"]))
    for rig in [held, failed, clear] { try await rig.settled() }
    #expect(held.vetoes == ["stop-vetoed-held"] && failed.vetoes == ["stop-vetoed-read-failed"] && clear.vetoes.isEmpty)
    #expect(clear.recorder.stops == 1 && held.recorder.stops == 0 && failed.recorder.stops == 0)
}

// The answer stops only the recording it was asked for, still running and not paused when it comes.
// spec: detection R5
@MainActor @Test func aRecordingPausedOrReplacedBeforeTheAnswerIsNotStopped() async throws {
    let paused = try await freshReadRig(), replaced = try await freshReadRig()
    for rig in [paused, replaced] {
        try await rig.holding([], at: 6000)
        try await rig.timer(at: 26000)
    }
    paused.recorder.now = RunningRecording(id: "r1", paused: true)
    replaced.recorder.now = RunningRecording(id: "by-hand", paused: false)
    for rig in [paused, replaced] { try await rig.settled(); rig.watch.answer(.holding([])); try await rig.settled() }
    #expect(paused.recorder.stops == 0 && paused.recorder.now?.paused == true)
    #expect(replaced.recorder.stops == 0 && replaced.recorder.now?.id == "by-hand")
}

// Detection turned off and on again between the ask and the answer: the answer belongs to the old start and stops nothing.
// spec: detection R5 R6
@MainActor @Test func anAnswerFromBeforeDetectionWasTurnedOffAndOnStopsNothing() async throws {
    let rig = try await freshReadRig()
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    rig.detection.follow(false); rig.detection.follow(true)
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stops == 0 && rig.recorder.now?.id == "r1")
}

// A watch that cannot make a fresh read stops the recording at its episode's end at once, as today.
// spec: detection R5
@MainActor @Test func withNoRecheckItStopsAsToday() async throws {
    let rig = Rig()
    rig.automatic = true
    rig.detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.timer(at: 5000)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.recorder.stops == 1 && rig.recorder.now == nil && rig.vetoes.isEmpty)
}

// MARK: Stop by itself, turned on (R3, R5)

// A recording detection started stops at its app's episode end once the fresh read finds no listed app on the microphone, as
// the recording's own stop at a call's end, for that recording.
// spec: detection R3 R5
@MainActor @Test func aRecordingDetectionStartedStopsAtItsEpisodesEndAfterAFreshRead() async throws {
    let rig = try await freshReadRig()
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.watch.asked.count == 1 && rig.recorder.stops == 0)
    rig.watch.answer(.holding(["com.apple.Music"])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.now == nil && rig.vetoes.isEmpty)
}

// A recording started by hand that no call was heard in belongs to no app: a call's end during it asks for no read and stops nothing.
// spec: detection R3 R5
@MainActor @Test func aRecordingByHandStaysRecordingThroughACallsEnd() async throws {
    let rig = Rig()
    rig.watch.reads = true; rig.automatic = true
    rig.detection.follow(true)
    rig.recorder.now = RunningRecording(id: "by-hand", paused: false); try await rig.settled()
    try await rig.holding(["us.zoom.xos"], at: 0)
    try await rig.holding([], at: 200_000)
    try await rig.timer(at: 220_000)
    #expect(rig.watch.asked.isEmpty && rig.recorder.stops == 0 && rig.recorder.now?.id == "by-hand" && rig.recorder.starts.isEmpty)
}

// A calendar heads-up's Record goes to the calendar, never to detection: its recording belongs to no app and the call's end
// during it stops nothing.
// spec: detection R3 R5
@MainActor @Test(.timeLimit(.minutes(1))) func aHeadsUpsRecordingIsNeverStopped() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let (island, _) = try promptIsland()
    defer { island.hide() }
    let rig = Rig(), detection = rig.detection
    rig.watch.reads = true; rig.automatic = true
    island.actions.recordMeeting = { if case .meeting = $0 { rig.recorder.now = RunningRecording(id: "heads-up", paused: false) } }
    connectPrompt(island, detection: detection)
    detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    island.showPrompt(.meeting(MeetingHeadsUp(events: ["sync:1"], title: "Sync", startMs: island.now() + 120_000, id: 1)))
    island.answerPrompt(record: true)
    try await rig.settled()
    #expect(rig.recorder.now?.id == "heads-up" && rig.recorder.starts.isEmpty)
    try await rig.timer(at: 5000)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.watch.asked.isEmpty && rig.recorder.stops == 0 && rig.recorder.now?.id == "heads-up")
}

// A user's Stop still pending when the episode ends, the app back on the microphone before the recorder reports the end, with
// "Record meetings automatically" on: no new offer and no new recording, as today; the late answer stops nothing.
// spec: detection R3 R5
@MainActor @Test func aUsersStopPendingAtTheEpisodesEndLeadsToNoNewOfferOrRecording() async throws {
    let rig = try await freshReadRig(), detection = rig.detection
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000) // the user's Stop is pending: the recorder still reports r1
    try await rig.holding(["us.zoom.xos"], at: 26500)
    rig.recorder.now = nil; try await rig.settled() // the user's Stop ends it
    rig.watch.answer(.holding([])); try await rig.settled()
    try await rig.timer(at: 40000)
    #expect(detection.offer == nil && rig.recorder.starts == ["Zoom"] && rig.recorder.stops == 0 && detection.wakeAt == nil)
}

// The stop at a call's end still under way, the app back on the microphone, then the user's Stop: the recording ends and nothing
// is offered or started.
// spec: detection R3 R5
@MainActor @Test func aUsersStopAfterTheStopByItselfStartsNothing() async throws {
    let rig = try await freshReadRig(), detection = rig.detection
    rig.recorder.endsAtStop = false
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.now?.id == "r1", "under way")
    try await rig.holding(["us.zoom.xos"], at: 27000)
    rig.recorder.now = nil; try await rig.settled() // the user's Stop, and the recording's end
    try await rig.timer(at: 40000)
    #expect(detection.offer == nil && rig.recorder.starts == ["Zoom"] && rig.recorder.stopped == ["r1"])
}

// A Pause and a Resume between the ask and the answer make the recording the user's: the answer stops nothing.
// spec: detection R5
@MainActor @Test func aPauseAndResumeBeforeTheAnswerStopNothing() async throws {
    let rig = try await freshReadRig()
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    rig.recorder.now = RunningRecording(id: "r1", paused: true, pausedOnce: true); try await rig.settled()
    rig.recorder.now = RunningRecording(id: "r1", paused: false, pausedOnce: true); try await rig.settled()
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stops == 0 && rig.recorder.now?.id == "r1")
}

// MARK: Apple's calls through the call service (R1)

// The call service on the microphone is FaceTime's call, or Phone's while only Phone runs, in the watch's list and in the fresh
// read alike, each mapping reading the apps running once: here Phone's call begins during Zoom's recording, which stops at
// Zoom's end once the read finds Phone's call alone, also with FaceTime opened before the read, and Phone's call goes on in
// a new note.
// spec: detection R1
@MainActor @Test func theCallServiceIsTheCallOfTheAppRunningInTheWatchsListAndTheFreshRead() async throws {
    let idle = Rig()
    idle.detection.follow(true)
    try await idle.holding(["com.apple.avconferenced"], at: 0)
    try await idle.timer(at: 5000)
    #expect(idle.detection.offer?.app == "FaceTime" && idle.runningReads == 1)

    let rig = try await freshReadRig()
    rig.running = ["com.apple.mobilephone"]
    try await rig.holding(["us.zoom.xos", "com.apple.avconferenced"], at: 6000)
    try await rig.timer(at: 11000)
    try await rig.holding(["com.apple.avconferenced"], at: 20000)
    try await rig.timer(at: 40000)
    #expect(rig.watch.asked.count == 1 && rig.recorder.stops == 0 && rig.runningReads == 3)
    rig.running.append("com.apple.FaceTime")
    rig.watch.answer(.holding(["com.apple.avconferenced"])); try await rig.settled()
    #expect(rig.runningReads == 4 && rig.vetoes.isEmpty)
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.starts == ["Zoom", "Phone"] && rig.recorder.now?.id == "r2")
}

// One call keeps its app for its episode (R2): FaceTime opening, another process joining the list and a let-go of a moment
// neither offer FaceTime nor stop or split Phone's recording; once Phone's episode ended, `graceSeconds` after the call service
// let go, also with no step at that moment, it is chosen again when it comes back, FaceTime's now.
// spec: detection R1
@MainActor @Test func aCallKeepsItsAppForItsEpisode() async throws {
    let idle = Rig()
    idle.running = ["com.apple.mobilephone"]
    idle.detection.follow(true)
    try await idle.holding(["com.apple.avconferenced"], at: 0)
    try await idle.timer(at: 5000)
    #expect(idle.detection.offer?.app == "Phone" && idle.detection.offer?.id == 1)
    idle.running.append("com.apple.FaceTime")
    try await idle.holding(["com.apple.Music", "com.apple.avconferenced"], at: 6000)
    try await idle.holding(["com.apple.Music"], at: 12000)
    try await idle.holding(["com.apple.Music", "com.apple.avconferenced"], at: 13000)
    try await idle.timer(at: 18000)
    #expect(idle.detection.offer?.app == "Phone" && idle.detection.offer?.id == 1)
    try await idle.holding(["com.apple.Music"], at: 20000)
    try await idle.holding(["com.apple.Music", "com.apple.avconferenced"], at: 40000)
    try await idle.timer(at: 45000)
    #expect(idle.detection.offer?.app == "FaceTime" && idle.detection.offer?.id == 2)

    let rig = Rig()
    rig.watch.reads = true; rig.automatic = true; rig.running = ["com.apple.mobilephone"]
    rig.detection.follow(true)
    try await rig.holding(["com.apple.avconferenced"], at: 0)
    try await rig.timer(at: 5000)
    #expect(rig.recorder.starts == ["Phone"] && rig.recorder.now?.id == "r1")
    rig.running.append("com.apple.FaceTime")
    try await rig.holding(["com.apple.Music", "com.apple.avconferenced"], at: 6000)
    try await rig.holding(["com.apple.Music"], at: 7000)
    try await rig.holding(["com.apple.Music", "com.apple.avconferenced"], at: 8000)
    try await rig.timer(at: 13000)
    try await rig.timer(at: 28000)
    #expect(rig.recorder.stops == 0 && rig.watch.asked.isEmpty && rig.recorder.starts == ["Phone"] && rig.recorder.now?.id == "r1")
}

// FaceTime's and Phone's own processes on the microphone beside the call service, then FaceTime quitting while the call service
// stays: the call stays FaceTime's for its episode, so FaceTime's recording keeps its owner and stops at the call's end.
// spec: detection R1
@MainActor @Test func aCallGivenBesideTheAppsOwnProcessesStaysItsAppsToItsEnd() async throws {
    let rig = Rig()
    rig.watch.reads = true; rig.automatic = true; rig.running = ["com.apple.FaceTime", "com.apple.mobilephone"]
    rig.detection.follow(true)
    try await rig.holding(["com.apple.FaceTime", "com.apple.avconferenced", "com.apple.mobilephone"], at: 0)
    try await rig.timer(at: 5000)
    #expect(rig.recorder.starts == ["FaceTime"] && rig.recorder.now?.id == "r1")
    rig.running = ["com.apple.mobilephone"]
    try await rig.holding(["com.apple.avconferenced"], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.recorder.stops == 0 && rig.watch.asked.isEmpty && rig.recorder.now?.id == "r1")
    try await rig.holding([], at: 30000)
    try await rig.timer(at: 50000)
    #expect(rig.watch.asked.count == 1 && rig.recorder.stops == 0)
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.starts == ["FaceTime"] && rig.recorder.now == nil && rig.vetoes.isEmpty)
}

// MARK: The call that goes on in a new note (R5's continuation)

/// A fresh-read rig whose recording `r1`, Zoom's, sees another call begin during it at 6000, a call from 11000, and Zoom let
/// go at 20000: the timer at 40000 ends Zoom's episode, and the stop that goes on asks for its read.
@MainActor private func goingOnRig(next: String = "com.google.Chrome.helper") async throws -> Rig {
    let rig = try await freshReadRig()
    try await rig.holding(["us.zoom.xos", next], at: 6000)
    try await rig.timer(at: 11000)
    try await rig.holding([next], at: 20000)
    try await rig.timer(at: 40000)
    #expect(rig.watch.asked.count == 1 && rig.recorder.stops == 0, "the stop waits for the read")
    return rig
}

// The automatic switch applies only to native apps, even when the browser call overlaps a recorded one.
// spec: detection R4 R5
@MainActor @Test func aBrowserCallAfterANativeCallAlwaysNeedsAClick() async throws {
    let rig = try await goingOnRig()
    rig.automatic = true
    rig.watch.answer(.holding(["com.google.Chrome.helper"])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.starts == ["Zoom"] && rig.recorder.now == nil)
    let offer = try #require(rig.detection.offer)
    #expect(offer.app == "Chrome")
    rig.detection.record(offer)
    #expect(rig.recorder.starts == ["Zoom", "Chrome"])
}

// The fresh read finds only the next call's app: the recording stops at its call's end, and once it stopped by itself the next
// call's note starts at once, with no offer, only while automatic recording remains on; it is that app's, so its own call's
// end stops it in turn.
// spec: detection R5
@MainActor @Test func aStopWhoseReadFindsOnlyTheNextAppGoesOnInANewNote() async throws {
    let rig = try await goingOnRig(next: "com.microsoft.teams2"), detection = rig.detection
    rig.automatic = true
    rig.watch.answer(.holding(["com.microsoft.teams2", "com.apple.Music"])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.starts == ["Zoom", "Teams"] && rig.recorder.now?.id == "r2")
    #expect(detection.offer == nil && rig.vetoes.isEmpty)
    try await rig.holding([], at: 50000)
    try await rig.timer(at: 70000)
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1", "r2"] && rig.recorder.starts == ["Zoom", "Teams"] && rig.recorder.now == nil)
}

// An accepted old recording stops normally even if its next call is no longer authorized or ready.
// Recheck after the old note's asynchronous save, not merely when its stop was requested.
// spec: detection R5 R6
@MainActor @Test func anEndedCallNeverStartsAnotherWithoutCurrentConsentAndReadiness() async throws {
    let optedOut = try await goingOnRig(next: "com.microsoft.teams2"), notReady = try await goingOnRig(next: "com.microsoft.teams2")
    let readiness = FirstRunReadiness(); readiness.ready = true
    notReady.detection.captureReady = { readiness.ready }
    for rig in [optedOut, notReady] {
        rig.automatic = true
        rig.recorder.endsAtStop = false
        rig.watch.answer(.holding(["com.microsoft.teams2"])); try await rig.settled()
        #expect(rig.recorder.stopped == ["r1"] && rig.recorder.now?.id == "r1")
    }
    optedOut.automatic = false
    readiness.ready = false
    for rig in [optedOut, notReady] {
        rig.recorder.stoppedByItself(); try await rig.settled()
        #expect(rig.recorder.starts == ["Zoom"] && rig.recorder.now == nil && rig.recorder.stopped == ["r1"])
        #expect(rig.detection.offer?.app == "Teams")
    }
}

// Another listed app, the recording's own app back, or a read that failed cancels both the stop and the new note, and so does
// another app in a list the watch told since the ask: the recording runs on, no one's, so the next call's end stops nothing.
// spec: detection R5
@MainActor @Test func anotherAppTheOldAppBackOrAFailedReadCancelsTheStopAndTheNewNote() async throws {
    let other = try await goingOnRig(), back = try await goingOnRig(), failed = try await goingOnRig(), told = try await goingOnRig()
    other.watch.answer(.holding(["com.google.Chrome.helper", "com.microsoft.teams2"]))
    back.watch.answer(.holding(["com.google.Chrome.helper", "us.zoom.xos"]))
    failed.watch.answer(.failed)
    try await told.holding(["com.google.Chrome.helper", "com.microsoft.teams2"], at: 40500)
    try await told.holding(["com.google.Chrome.helper"], at: 40600)
    told.watch.answer(.holding(["com.google.Chrome.helper"]))
    for rig in [other, back, failed, told] {
        try await rig.settled()
        #expect(rig.recorder.stops == 0 && rig.recorder.starts == ["Zoom"] && rig.recorder.now?.id == "r1")
    }
    #expect(other.vetoes == ["stop-vetoed-held"] && back.vetoes == ["stop-vetoed-held"] && told.vetoes == ["stop-vetoed-held"])
    #expect(failed.vetoes == ["stop-vetoed-read-failed"])
    try await other.holding([], at: 50000)
    try await other.timer(at: 70000)
    #expect(other.recorder.stops == 0 && other.watch.asked.isEmpty && other.recorder.now?.id == "r1")
}

// The next call must still be there when its note starts: Chrome let go and its grace passed while the old note stopped and saved,
// it let go and holds the microphone no longer, or a new episode of it began after that end: no new note, nothing records.
// spec: detection R5
@MainActor @Test func aNextCallThatEndedWhileTheOldNoteStoppedStartsNothing() async throws {
    let ended = try await goingOnRig(), away = try await goingOnRig(), again = try await goingOnRig()
    for rig in [ended, away, again] {
        rig.recorder.endsAtStop = false
        rig.watch.answer(.holding(["com.google.Chrome.helper"])); try await rig.settled()
        #expect(rig.recorder.stopped == ["r1"] && rig.recorder.now?.id == "r1", "under way")
        try await rig.holding([], at: 41000)
    }
    try await ended.timer(at: 61000)
    try await again.timer(at: 61000)
    try await again.holding(["com.google.Chrome.helper"], at: 62000)
    for rig in [ended, away, again] {
        rig.recorder.stoppedByItself(); try await rig.settled()
        #expect(rig.recorder.starts == ["Zoom"] && rig.recorder.now == nil && rig.detection.offer == nil)
    }
}

// A fresh read with no listed app at all is a plain stop at the call's end: it does not show the next call's app on the
// microphone, so no new note starts.
// spec: detection R5
@MainActor @Test func aReadWithNoListedAppStopsWithNoNewNote() async throws {
    let rig = try await goingOnRig()
    rig.watch.answer(.holding(["com.apple.Music"])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.starts == ["Zoom"] && rig.recorder.now == nil && rig.vetoes.isEmpty)
}

// The next call's note starts only once the recording stopped by itself, stopped and saved: one that ended otherwise, as by the
// user's Stop over the stop still pending or a save that failed, starts nothing, nor does one that stops after detection was
// turned off, also when it was turned on again meanwhile (R6).
// spec: detection R5 R6
@MainActor @Test func onlyARecordingThatStoppedByItselfGoesOn() async throws {
    let ended = try await goingOnRig(), off = try await goingOnRig(), again = try await goingOnRig()
    for rig in [ended, off, again] {
        rig.recorder.endsAtStop = false
        rig.watch.answer(.holding(["com.google.Chrome.helper"])); try await rig.settled()
        #expect(rig.recorder.stopped == ["r1"] && rig.recorder.now?.id == "r1", "under way")
    }
    ended.recorder.now = nil
    off.detection.follow(false)
    again.detection.follow(false); again.detection.follow(true)
    for rig in [off, again] { rig.recorder.stoppedByItself() }
    for rig in [ended, off, again] {
        try await rig.settled()
        #expect(rig.recorder.starts == ["Zoom"] && rig.recorder.now == nil)
    }
}

// MARK: The quiet a stop waits for (R5 on the Mac) and the stop after a long quiet (recording R34)

/// A fresh-read rig whose stop at a call's end waits for a minute of the computer's sound's quiet.
@MainActor private func quietRig() async throws -> Rig {
    let rig = try await freshReadRig()
    rig.detection.callEndQuietMs = 60000
    return rig
}

// The stop the detector asks for waits while the computer's sound was heard within callEndQuietMs, the recording running on, on one
// timer at the moment its quiet would reach it, set again from the newest heard moment when sound came since; a heard moment
// arms nothing by itself. Once quiet, today's fresh read and stop follow.
// spec: detection R5 R7
@MainActor @Test func aStopAtACallsEndWaitsWhileTheCallsSoundIsHeardThenStops() async throws {
    let rig = try await quietRig(), detection = rig.detection
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 2000)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.watch.asked.isEmpty && rig.recorder.stops == 0 && rig.recorder.now?.id == "r1", "it waits, recording")
    #expect(detection.wakeAt == 84000 && rig.sleeper.asleep == [58000], "one timer, at the moment the quiet would reach a minute")
    let started = rig.sleeper.started
    rig.heard.callSoundMs = 0
    try await rig.settled()
    #expect(rig.sleeper.started == started, "sound heard arms nothing")
    rig.heard.callSoundMs = 30000 // heard last at 54000
    try await rig.timer(at: 84000)
    #expect(rig.watch.asked.isEmpty && rig.recorder.stops == 0 && detection.wakeAt == 114_000 && rig.sleeper.asleep == [30000])
    rig.heard.callSoundMs = 60000
    try await rig.timer(at: 114_000)
    #expect(rig.watch.asked.count == 1 && rig.recorder.stops == 0 && detection.wakeAt == nil && rig.sleeper.asleep.isEmpty)
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.now == nil && rig.vetoes.isEmpty)
}

// With the computer's sound not recorded or not connected at the ask, nothing proves quiet: the stop goes on at once, as before.
// spec: detection R5
@MainActor @Test func withTheCallsSoundNotRecordedOrConnectedTheStopGoesOnAtOnce() async throws {
    let rig = try await quietRig()
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: nil)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.watch.asked.count == 1 && rig.detection.wakeAt == nil)
}

// The app back on the microphone, another listed app on it, a Pause, the user's Stop, another recording and detection turned off each
// end the wait as they end a stop today: the recording runs on, and nothing stops by itself after that until the detector asks again, as its own
// call's next end, once it is that call's again.
// spec: detection R5 R6
@MainActor @Test func theWaitEndsAtTheAppBackAnotherAppAPauseTheUsersStopOrDetectionOff() async throws {
    var rigs: [Rig] = []
    for _ in 0..<6 {
        let rig = try await quietRig()
        rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 0)
        try await rig.holding([], at: 6000)
        try await rig.timer(at: 26000)
        #expect(rig.detection.wakeAt == 86000)
        rigs.append(rig)
    }
    let (back, other, paused, stopped, off, another) = (rigs[0], rigs[1], rigs[2], rigs[3], rigs[4], rigs[5])
    try await back.holding(["us.zoom.xos"], at: 30000) // and holds it on: its call goes on
    try await other.holding(["com.google.Chrome.helper"], at: 30000)
    try await other.holding([], at: 31000)
    paused.recorder.now = RunningRecording(id: "r1", paused: true, pausedOnce: true); try await paused.settled()
    paused.recorder.now = RunningRecording(id: "r1", paused: false, pausedOnce: true); try await paused.settled()
    stopped.detection.dropContinuation() // the user's Stop, before the recording reports its end (`stopOrRecordAsked`)
    off.detection.follow(false)
    another.recorder.now = RunningRecording(id: "r9", paused: false); try await another.settled() // as r1 ended and r9 began
    for rig in rigs {
        rig.heard.callSoundMs = 600_000
        try await rig.timer(at: 90000)
        #expect(rig.watch.asked.isEmpty && rig.recorder.stops == 0 && rig.recorder.now?.id == (rig === another ? "r9" : "r1"))
    }
    #expect(back.vetoes == ["stop-vetoed-held"] && other.vetoes == ["stop-vetoed-held"] && paused.vetoes.isEmpty)
}

// A stop of a recording a call corroborated, as one started by hand, waits for both sources' quiet, so a room still talking holds it;
// one detection started waits for the computer's sound alone.
// spec: detection R5
@MainActor @Test func aCorroboratedStopWaitsForTheRoomAndAnOwnedOneForTheCallsSoundAlone() async throws {
    let rig = Rig()
    rig.watch.reads = true
    rig.detection.callEndQuietMs = 60000
    rig.detection.follow(true)
    rig.recorder.now = RunningRecording(id: "by-hand", paused: false); try await rig.settled()
    try await rig.holding(["us.zoom.xos"], at: 0)
    rig.heard = RecordingQuiet(heardMs: 20000, callSoundMs: 60000, bothMs: 1000) // the call's sound quiet, the room talking
    try await rig.holding([], at: 200_000)
    try await rig.timer(at: 220_000)
    #expect(rig.watch.asked.isEmpty && rig.detection.wakeAt == 279_000, "the room holds it")
    rig.heard.bothMs = 60000
    try await rig.timer(at: 279_000)
    #expect(rig.watch.asked.count == 1)
    let owned = try await quietRig()
    owned.heard = RecordingQuiet(heardMs: 5, callSoundMs: 60000, bothMs: 1000)
    try await owned.holding([], at: 6000)
    try await owned.timer(at: 26000)
    #expect(owned.watch.asked.count == 1, "the computer's sound alone")
}

// The recording's own app back on the microphone, alone, while the stop waits, as the user unmuting to answer, gives the recording
// back to it: the call's next end, muted again, asks for the stop again, which stops once quiet, with no quiet stop needed.
// spec: detection R5
@MainActor @Test func theCallsOwnAppBackDuringTheWaitTakesTheRecordingBack() async throws {
    let rig = try await quietRig()
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 0)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    try await rig.holding(["us.zoom.xos"], at: 30000)
    #expect(rig.vetoes == ["stop-vetoed-held"] && rig.watch.asked.isEmpty)
    try await rig.holding([], at: 60000)
    try await rig.timer(at: 80000)
    #expect(rig.watch.asked.isEmpty && rig.detection.wakeAt == 140_000, "its end asks again, and waits")
    rig.heard.callSoundMs = 60000
    try await rig.timer(at: 140_000)
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.quietStops.isEmpty)
}

// Sound heard between the fresh read's ask and its answer sends the stop back to waiting, its timer set again, with no stop; once
// quiet again, it reads again and stops.
// spec: detection R5
@MainActor @Test func soundHeardWhileTheReadIsPendingSendsTheStopBackToWaiting() async throws {
    let rig = try await quietRig()
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 60000)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.watch.asked.count == 1)
    rig.heard.callSoundMs = 0 // heard again meanwhile
    rig.clock = 27000
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stops == 0 && rig.vetoes.isEmpty && rig.detection.wakeAt == 87000 && rig.sleeper.asleep == [60000])
    rig.heard.callSoundMs = 60000
    try await rig.timer(at: 87000)
    #expect(rig.watch.asked.count == 1)
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"])
}

// A vetoed read leaves the stop after a long quiet armed: a read that failed, then ten quiet minutes with no list from the watch,
// and the recording, no one's now, stops after its long quiet.
// spec: recording R34 detection R5
@MainActor @Test func aVetoedReadLeavesTheQuietStopArmed() async throws {
    let rig = try await quietRig()
    rig.detection.quietStopMs = 600_000
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 60000, quietMs: 60000)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000) // the call's end, already quiet: the read is asked
    #expect(rig.watch.asked.count == 1 && rig.detection.wakeAt == nil)
    rig.clock = 27000
    rig.watch.answer(.failed); try await rig.settled()
    #expect(rig.vetoes == ["stop-vetoed-read-failed"] && rig.detection.wakeAt == 567_000, "armed for the rest of the ten minutes")
    rig.heard.quietMs = 600_000
    try await rig.timer(at: 567_000)
    #expect(rig.recorder.quietStops == ["r1"] && rig.recorder.stops == 0)
}

// The call's own app back alone while the fresh read that follows the wait is pending, as the user unmuting just then, gives the
// recording back to it as the wait's own end does, in a list the watch tells or in the read itself: the call's next end asks again.
// spec: detection R5
@MainActor @Test func theCallsOwnAppBackDuringTheReadTakesTheRecordingBack() async throws {
    for inRead in [false, true] {
        let rig = try await quietRig()
        rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 60000)
        try await rig.holding([], at: 6000)
        try await rig.timer(at: 26000)
        #expect(rig.watch.asked.count == 1)
        if inRead { rig.watch.answer(.holding(["us.zoom.xos"])); try await rig.settled() }
        else { try await rig.holding(["us.zoom.xos"], at: 26500); rig.watch.answer(.holding([])); try await rig.settled() }
        #expect(rig.vetoes == ["stop-vetoed-held"] && rig.recorder.stops == 0, "in the read \(inRead)")
        if inRead { try await rig.holding(["us.zoom.xos"], at: 27000) } // the watch tells it after the read
        try await rig.holding([], at: 30000)
        try await rig.timer(at: 50000)
        #expect(rig.watch.asked.count == 1, "its end asks again: in the read \(inRead)")
    }
}

/// A rig whose recording by hand a Zoom call held from 0 to 200 s corroborated, its sound heard for 20 s, both sources' wait on.
@MainActor private func corroboratedRig() async throws -> Rig {
    let rig = Rig()
    rig.watch.reads = true
    rig.detection.callEndQuietMs = 60000
    rig.detection.follow(true)
    rig.recorder.now = RunningRecording(id: "by-hand", paused: false); try await rig.settled()
    try await rig.holding(["us.zoom.xos"], at: 0)
    rig.heard = RecordingQuiet(heardMs: 20000, callSoundMs: 0, bothMs: 0)
    try await rig.holding([], at: 200_000)
    return rig
}

// A recording a call corroborated, given back to that call's app at its return, keeps waiting for both sources at its next end, so
// the room still talking holds it, the call's sound quiet.
// spec: detection R5
@MainActor @Test func aCorroboratedRecordingGivenBackKeepsWaitingForBothSources() async throws {
    let rig = try await corroboratedRig()
    try await rig.timer(at: 220_000) // the call's end: the stop waits
    try await rig.holding(["us.zoom.xos"], at: 230_000) // back alone: given back
    try await rig.holding([], at: 240_000)
    rig.heard = RecordingQuiet(heardMs: 20000, callSoundMs: 60000, bothMs: 1000)
    try await rig.timer(at: 260_000) // its next end
    #expect(rig.watch.asked.isEmpty && rig.detection.wakeAt == 319_000, "both sources' wait again")
}

// A wait for both sources goes through the fresh read with its kind: the room heard again while the read is pending sends the stop
// back to waiting, though the call's sound stays quiet; once both are quiet it reads again and stops.
// spec: detection R5
@MainActor @Test func aBothSourcesWaitGoesThroughTheReadAndBackToWaiting() async throws {
    let rig = try await corroboratedRig()
    rig.heard = RecordingQuiet(heardMs: 20000, callSoundMs: 60000, bothMs: 60000)
    try await rig.timer(at: 220_000)
    #expect(rig.watch.asked.count == 1)
    rig.heard.bothMs = 0 // the room talks again
    rig.clock = 221_000
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stops == 0 && rig.detection.wakeAt == 281_000)
    rig.heard.bothMs = 60000
    try await rig.timer(at: 281_000)
    #expect(rig.watch.asked.count == 1)
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stopped == ["by-hand"])
}

// The call's own app back together with another listed app ends the wait and gives nothing back: the recording is no one's, and
// that app's next end stops nothing.
// spec: detection R5
@MainActor @Test func theCallsAppBackWithAnotherAppGivesNothingBack() async throws {
    let rig = try await quietRig()
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 0)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    try await rig.holding(["us.zoom.xos", "com.google.Chrome.helper"], at: 30000)
    try await rig.holding([], at: 31000)
    rig.heard.callSoundMs = 600_000
    try await rig.timer(at: 51000)
    #expect(rig.watch.asked.isEmpty && rig.recorder.stops == 0 && rig.vetoes == ["stop-vetoed-held"])
}

// A fresh read that sees a listed app on the microphone keeps the stop after a long quiet from coming, though the watch's last list is
// empty, until the watch tells a list with no listed app: positive evidence of a call outweighs any quiet.
// spec: recording R34 detection R5
@MainActor @Test func aReadThatSeesAListedAppHoldsTheQuietStop() async throws {
    let rig = try await quietRig()
    rig.detection.quietStopMs = 600_000
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 60000, quietMs: 600_000) // ten quiet minutes
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000) // the call's end, quiet: the read is asked
    #expect(rig.watch.asked.count == 1)
    rig.clock = 27000
    rig.watch.answer(.holding(["us.zoom.xos"])); try await rig.settled() // the read sees Zoom, the watch has told nothing since
    #expect(rig.vetoes == ["stop-vetoed-held"] && rig.recorder.quietStops.isEmpty)
    try await rig.holding([], at: 40000) // the watch tells a list with no listed app
    #expect(rig.recorder.quietStops == ["r1"])
}

// A Pause and a Resume while the fresh read is pending make the recording the user's; the answer that then finds it paused once
// stops nothing and still steps, so the stop after a long quiet, which may stop a recording paused once, is armed again.
// spec: recording R34 detection R5
@MainActor @Test func anAnswerAfterAPauseAndResumeStepsAgain() async throws {
    let rig = try await quietRig()
    rig.detection.quietStopMs = 600_000
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 60000, quietMs: 60000)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000) // the call's end, quiet: the read is asked
    #expect(rig.watch.asked.count == 1)
    rig.recorder.now = RunningRecording(id: "r1", paused: true, pausedOnce: true); try await rig.settled()
    rig.recorder.now = RunningRecording(id: "r1", paused: false, pausedOnce: true); try await rig.settled()
    #expect(rig.detection.wakeAt == nil, "nothing is armed while the read is pending")
    rig.clock = 27000
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stops == 0 && rig.detection.wakeAt == 567_000)
    rig.heard.quietMs = 600_000
    try await rig.timer(at: 567_000)
    #expect(rig.recorder.quietStops == ["r1"])
}

// Only the read's own answer blocks the stop after a long quiet: another app that took and let go of the microphone while the read
// was pending vetoes the stop at the call's end, but the watch's empty list since says it is gone, so the quiet stop comes.
// spec: recording R34 detection R5
@MainActor @Test func onlyTheReadsOwnAnswerBlocksTheQuietStop() async throws {
    let rig = try await quietRig()
    rig.detection.quietStopMs = 600_000
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 60000, quietMs: 60000)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000) // the read is asked
    try await rig.holding(["com.google.Chrome.helper"], at: 26200)
    try await rig.holding([], at: 26400)
    rig.clock = 27000
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.vetoes == ["stop-vetoed-held"] && rig.recorder.stops == 0 && rig.detection.wakeAt == 46400)
    try await rig.timer(at: 46400) // Chrome's short episode ends
    #expect(rig.detection.wakeAt == 586_400, "the quiet stop is armed")
    rig.heard.quietMs = 600_000
    try await rig.timer(at: 586_400)
    #expect(rig.recorder.quietStops == ["r1"])
}

// The user's Stop while the fresh read is pending drops the read: its answer, which would find the call's sound heard again, sets no
// wait again and arms no timer.
// spec: detection R5
@MainActor @Test func aUsersStopWhileTheReadIsPendingDropsTheRead() async throws {
    let rig = try await quietRig()
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 60000)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.watch.asked.count == 1)
    rig.detection.dropContinuation() // the user's Stop (`stopOrRecordAsked`), before the recording reports its end
    rig.heard.callSoundMs = 0
    rig.clock = 27000
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.detection.wakeAt == nil && rig.sleeper.asleep.isEmpty && rig.recorder.stops == 0)
}

// While the snapshot the quiet is measured in grows old, as a session suspended, the timer is set again no sooner than the capture's
// interval after now, never in a burst; a newer snapshot that reaches the quiet lets the stop go on.
// spec: detection R5 R7
@MainActor @Test func aStaleSnapshotSetsTheTimerAgainNoSoonerThanItsInterval() async throws {
    let rig = try await quietRig(), detection = rig.detection
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 59_900)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(detection.wakeAt == 27000 && rig.sleeper.asleep == [1000])
    for at in [27000, 28000] {
        rig.heard.ageMs = at - 26000 // the same snapshot, older
        try await rig.timer(at: at)
        #expect(detection.wakeAt == at + 1000 && rig.sleeper.asleep == [1000] && rig.watch.asked.isEmpty, "at \(at)")
    }
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 60000) // a newer snapshot
    try await rig.timer(at: 29000)
    #expect(rig.watch.asked.count == 1 && detection.wakeAt == nil)
}

// The computer's sound disconnecting while the stop waits, as at an output switch, neither lets it go on at once nor holds it for
// ever: its quiet counts from its detach, a second before the wait's next look, and the stop goes on callEndQuietSeconds after it.
// spec: detection R5
@MainActor @Test func theCallsSoundDisconnectingMidWaitHoldsTheStopUntilQuietPastItsDetach() async throws {
    let rig = try await quietRig()
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 0)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.watch.asked.isEmpty && rig.detection.wakeAt == 86000)
    rig.heard.callSoundMs = 1000 // detached a second ago, as the capture would tell
    try await rig.timer(at: 86000)
    #expect(rig.watch.asked.isEmpty && rig.detection.wakeAt == 145_000)
    rig.heard.callSoundMs = 60000 // never back
    try await rig.timer(at: 145_000)
    #expect(rig.watch.asked.count == 1)
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"])
}

// Neither stop is taken from a snapshot older than twice the capture's interval, however quiet it was, as after a wake or a stalled
// publication newer sound may have come; the next look, an interval later, takes it from a fresh one.
// spec: detection R5 recording R34
@MainActor @Test func aStaleSnapshotAuthorizesNoStop() async throws {
    let rig = try await quietRig()
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 600_000, ageMs: 2500)
    try await rig.holding([], at: 6000)
    try await rig.timer(at: 26000)
    #expect(rig.watch.asked.isEmpty && rig.detection.wakeAt == 27000, "the call's end waits for a fresh snapshot")
    rig.heard.ageMs = 0
    try await rig.timer(at: 27000)
    #expect(rig.watch.asked.count == 1)
    let quiet = try await quietStopRig()
    quiet.heard = RecordingQuiet(quietMs: 3_600_000, ageMs: 5000)
    try await quiet.holding([], at: 0)
    #expect(quiet.recorder.quietStops.isEmpty && quiet.detection.wakeAt == 1000, "the quiet stop too")
    quiet.heard.ageMs = 0
    try await quiet.timer(at: 1000)
    #expect(quiet.recorder.quietStops == ["by-hand"])
}

// A call that goes on in a new note does not wait for quiet: the next call's own sound fills the output, and its app on the
// microphone already shows the old call is over.
// spec: detection R5
@MainActor @Test func aCallThatGoesOnDoesNotWaitForQuiet() async throws {
    let rig = try await quietRig()
    rig.heard = RecordingQuiet(heardMs: 5, callSoundMs: 0)
    try await rig.holding(["us.zoom.xos", "com.google.Chrome.helper"], at: 6000)
    try await rig.timer(at: 11000)
    try await rig.holding(["com.google.Chrome.helper"], at: 20000)
    try await rig.timer(at: 40000)
    #expect(rig.watch.asked.count == 1, "the fresh read at once")
    rig.watch.answer(.holding(["com.google.Chrome.helper"])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.starts == ["Zoom"] && rig.detection.offer?.app == "Chrome")
}

// A recording started by hand that a call was heard in for 10 s, during callMinMs of its app's episode, stops at that call's end as
// a recording detection started does, through the quiet wait and the fresh read; one in which it was heard for less, as a chime's
// packet or 9 s, or not at all, never stops.
// spec: detection R5
@MainActor @Test func aRecordingByHandACallWasHeardInStopsAtItsEndAndOneNeverHeardDoesNot() async throws {
    for heard in [0, 10, 9000, 10000] {
        let rig = Rig()
        rig.watch.reads = true
        rig.detection.callEndQuietMs = 60000
        rig.detection.follow(true)
        rig.recorder.now = RunningRecording(id: "by-hand", paused: false); try await rig.settled()
        try await rig.holding(["us.zoom.xos"], at: 0)
        rig.heard = RecordingQuiet(heardMs: heard, callSoundMs: 60000, bothMs: 60000)
        try await rig.holding([], at: 200_000)
        try await rig.timer(at: 220_000)
        #expect(rig.watch.asked.count == (heard >= 10000 ? 1 : 0), "heard \(heard)")
        rig.watch.answer(.holding([])); try await rig.settled()
        #expect(rig.recorder.stopped == (heard >= 10000 ? ["by-hand"] : []) && rig.recorder.starts.isEmpty, "heard \(heard)")
    }
}

/// A rig with `recording` running, detection on and its stop after `quietStopMs`, before the watch's first list.
@MainActor private func quietStopRig(_ recording: RunningRecording = RunningRecording(id: "by-hand", paused: false)) async throws -> Rig {
    let rig = Rig()
    rig.detection.quietStopMs = 600_000
    rig.detection.follow(true)
    rig.recorder.now = recording; try await rig.settled()
    return rig
}

// A recording neither source was heard in for quietStopMs stops by itself while detection runs and its watch's last list has no
// listed app, never before its first list; one timer waits for the moment the quiet would reach it, set again from the newest
// heard moment when sound came since.
// spec: recording R34
@MainActor @Test func aRecordingQuietForQuietStopMinutesStopsByItself() async throws {
    let rig = try await quietStopRig(), detection = rig.detection
    #expect(detection.wakeAt == nil && rig.sleeper.asleep.isEmpty, "no list yet")
    try await rig.holding([], at: 0)
    #expect(detection.wakeAt == 600_000 && rig.sleeper.asleep == [600_000])
    rig.heard.quietMs = 300_000 // heard last at 300 s
    try await rig.timer(at: 600_000)
    #expect(rig.recorder.quietStops.isEmpty && detection.wakeAt == 900_000 && rig.sleeper.asleep == [300_000])
    rig.heard.quietMs = 600_000
    try await rig.timer(at: 900_000)
    #expect(rig.recorder.quietStops == ["by-hand"] && rig.recorder.stops == 0)
}

// The stop after a long quiet never takes a call's end's place: not while a listed app's episode is open, within graceSeconds of its
// let-go, nor while a stop at a call's end waits, nor in the step that ends that wait and asks for the fresh read, nor while the read
// is pending; the call's end stops the recording, with its own line.
// spec: recording R34 detection R5
@MainActor @Test func theQuietStopNeverTakesACallsEndsPlace() async throws {
    let rig = try await quietRig() // Zoom's recording, Zoom on the microphone from 0
    rig.detection.quietStopMs = 600_000
    rig.heard = RecordingQuiet(heardMs: 0, callSoundMs: 0, quietMs: 720_000) // twelve quiet minutes alone in the call
    try await rig.holding([], at: 720_000) // the user mutes
    #expect(rig.recorder.quietStops.isEmpty && rig.detection.wakeAt == 740_000, "within grace the call may go on")
    try await rig.timer(at: 740_000) // its end: the stop waits for the call's sound
    #expect(rig.recorder.quietStops.isEmpty && rig.watch.asked.isEmpty && rig.detection.wakeAt == 800_000)
    rig.heard.callSoundMs = 60000
    try await rig.timer(at: 800_000) // the wait ends and asks for the read
    #expect(rig.recorder.quietStops.isEmpty && rig.watch.asked.count == 1 && rig.detection.wakeAt == nil)
    try await rig.holding([], at: 801_000) // a step while the read is pending
    #expect(rig.recorder.quietStops.isEmpty)
    rig.watch.answer(.holding([])); try await rig.settled()
    #expect(rig.recorder.stopped == ["r1"] && rig.recorder.quietStops.isEmpty)
}

// No quiet stop while a listed app holds the microphone, detection is off or the recording is paused; one the user paused once
// and resumed stops this way, as on Windows.
// spec: recording R34 detection R6
@MainActor @Test func noQuietStopWhileAListedAppHoldsTheMicrophoneDetectionIsOffOrItIsPaused() async throws {
    let held = try await quietStopRig(), off = try await quietStopRig()
    let paused = try await quietStopRig(RunningRecording(id: "by-hand", paused: true, pausedOnce: true))
    for rig in [held, off, paused] { rig.heard.quietMs = 3_600_000 }
    try await held.holding(["us.zoom.xos"], at: 1000)
    #expect(held.detection.wakeAt == 6000, "the call's own moment alone")
    off.detection.follow(false)
    try await paused.holding([], at: 1000)
    #expect(paused.detection.wakeAt == nil && !off.detection.armed)
    for rig in [held, off, paused] {
        try await rig.timer(at: 4_000_000)
        #expect(rig.recorder.quietStops.isEmpty && rig.recorder.now?.id == "by-hand")
    }
    paused.recorder.now = RunningRecording(id: "by-hand", paused: false, pausedOnce: true); try await paused.settled()
    #expect(paused.recorder.quietStops == ["by-hand"])
}

/// A gate tasks wait at until the test opens it; open from the start unless made closed.
final class HoldGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(open: Bool = true) { self.open = open }
    func wait() async {
        await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { if open { return true }; waiting.append(go); return false }
            if now { go.resume() }
        }
    }
    func release() { for go in lock.withLock({ open = true; defer { waiting = [] }; return waiting }) { go.resume() } }
    var isOpen: Bool { lock.withLock { open } }
}

/// The real controller over an injected microphone, wired to a fresh-read rig as the app wires it (`connectDetection`,
/// `connectStopByItself`), recording each Record's meeting asked for, each publication, and each refused start.
@MainActor private final class ControllerRig {
    let dir: DataDir, store: NoteStore, controller: RecordingController, rig = Rig(), island: IslandController, library: NotesLibrary
    var opens = true, refused = 0, asked: [String?] = [], saves: [(id: String, processing: Bool)] = []
    var detection: MeetingDetection { rig.detection }
    /// Held, a Record stays starting, its session not made yet, until the test releases it.
    let starting: HoldGate
    init(holdsStart: Bool = false) throws {
        starting = HoldGate(open: !holdsStart)
        dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let config = try recordingConfig(), gate = SourceOpenGate()
        store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
        controller = RecordingController(store: store, config: config, name: "test")
        library = NotesLibrary(store: store, load: { [store] in try await store.load($0) })
        island = try promptIsland().0
        controller.allowed = { [unowned self] in opens ? [.microphone] : [] }
        controller.configure = { [starting] session in
            await starting.wait()
            await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source, sounding: true) }
        }
        controller.takeEvent = { [unowned self] _, app, _ in asked.append(app); return nil }
        controller.takeCallEvent = { [unowned self] app, _, _ in asked.append(app); return nil }
        controller.noteChanged = { [unowned self] in saves.append(($0.header.id, $0.header.status == .processing)) }
        rig.watch.reads = true; rig.automatic = true
        connectDetection(detection, recording: controller, library: library) { [unowned self] in refused += 1 }
        connectStopByItself(detection, recording: controller, island: island, feed: RecordingFeed())
    }
    func close() { island.hide(); detection.follow(false); try? FileManager.default.removeItem(at: dir.root) }
    /// Zoom's call recorded by itself: Zoom holds the microphone from 0, and its recording starts at 5000.
    func zoomRecording() async throws -> String {
        detection.follow(true)
        try await rig.holding(["us.zoom.xos"], at: 0)
        try await rig.timer(at: 5000)
        try await until { controller.state == (starting.isOpen ? .recording : .starting) && controller.lastID != nil }
        return try #require(controller.lastID)
    }
    /// Chrome's call begins during it at 6000, a call from 11000, and Zoom lets go at 20000: the timer at 40000 asks for the read.
    func chromeGoesOn() async throws {
        try await rig.holding(["us.zoom.xos", "com.google.Chrome.helper"], at: 6000)
        try await rig.timer(at: 11000)
        try await rig.holding(["com.google.Chrome.helper"], at: 20000)
        try await rig.timer(at: 40000)
        #expect(rig.watch.asked.count == 1)
    }
}

// The real controller, wired as the app wires it: the stop that goes on ends Zoom's note whole, keeping why, saved before Chrome's
// call is offered. Record on the prompt asks for Chrome's calendar meeting and starts its note. When Zoom's
// call begun during that one goes on in a note that cannot start, as no source opens, nothing records, Home says why, and Chrome's
// note stays stopped and saved.
// spec: detection R5 note R25
@MainActor @Test(.timeLimit(.minutes(1))) func theControllerStopsTheOldNoteWholeAndStartsTheNextCallsNote() async throws {
    let c = try ControllerRig(), rig = c.rig, controller = c.controller, store = c.store
    defer { c.close() }
    connectPrompt(c.island, detection: c.detection)
    let zoom = try await c.zoomRecording()
    try await c.chromeGoesOn()
    rig.watch.answer(.holding(["com.google.Chrome.helper"]))
    try await until { controller.state == .idle && c.island.prompt?.app == "Chrome" }
    #expect(controller.lastID == zoom && c.asked == ["Zoom"])
    c.island.answerPrompt(record: true)
    try await until { controller.state == .recording && controller.lastID != zoom }
    let chrome = try #require(controller.lastID), stopped = try await store.load(zoom)
    #expect(stopped.header.status == .processing && store.readStop(zoom) == .callEnded)
    #expect(try await store.load(chrome).header.title.hasPrefix(S.notesTitleApp("Chrome", "")) && c.asked == ["Zoom", "Chrome"])
    let saved = try #require(c.saves.firstIndex { $0.id == zoom && $0.processing }), made = try #require(c.saves.firstIndex { $0.id == chrome })
    #expect(saved < made && c.detection.offer == nil)
    // Zoom's call begins during Chrome's recording; Chrome's ends, and Zoom's note cannot start.
    try await rig.holding(["com.google.Chrome.helper", "us.zoom.xos"], at: 41000)
    try await rig.timer(at: 46000)
    try await rig.holding(["us.zoom.xos"], at: 50000)
    try await rig.timer(at: 70000)
    c.opens = false
    rig.watch.answer(.holding(["us.zoom.xos"]))
    try await until { c.refused == 1 && controller.state == .idle }
    #expect(controller.notice == .noSource && c.library.selection == .page(.home) && c.asked == ["Zoom", "Chrome", "Zoom"])
    #expect(try await store.load(chrome).header.status == .processing && store.readStop(chrome) == .callEnded)
}

// Record on a continuation prompt can find capture unavailable. Show the same refusal as a manual Record.
// spec: detection R5 setup R13
@MainActor @Test(.timeLimit(.minutes(1))) func anUnavailableContinuationExplainsTheRefusalOnHome() async throws {
    let c = try ControllerRig(), controller = c.controller
    defer { c.close() }
    connectPrompt(c.island, detection: c.detection)
    c.detection.captureReady = { controller.canStart }
    let zoom = try await c.zoomRecording()
    try await c.chromeGoesOn()
    controller.startAllowed = { false }
    c.rig.watch.answer(.holding(["com.google.Chrome.helper"]))
    try await until { controller.state == .idle && c.island.prompt?.app == "Chrome" }
    c.library.selection = .page(.notes)
    c.island.answerPrompt(record: true)
    #expect(controller.state == .idle && controller.lastID == zoom && c.asked == ["Zoom"])
    #expect(c.refused == 1 && c.library.selection == .page(.home))
    #expect(controller.notice == .setupWaiting && controller.message == S.captureSetupWait())
}

// The user's Stop, or a Record, while the old note's stop at its call's end is under way cancels the call that goes on: the old
// note ends stopped by itself, keeping why, and no new note starts.
// spec: detection R5
@MainActor @Test(.timeLimit(.minutes(1))) func aUsersStopOrRecordWhileTheOldNoteStopsStartsNothing() async throws {
    for record in [false, true] {
        let c = try ControllerRig()
        defer { c.close() }
        let zoom = try await c.zoomRecording()
        try await c.chromeGoesOn()
        c.rig.watch.answer(.holding(["com.google.Chrome.helper"]))
        // After the answer's own turn, which stops the recording at its call's end.
        Task { @MainActor in
            #expect(c.controller.state == .stopping)
            if record { c.controller.record() } else { c.controller.stop() }
        }
        try await until { c.controller.state == .idle }
        try await c.rig.settled()
        #expect(c.controller.state == .idle && c.controller.lastID == zoom && c.asked == ["Zoom"], "record \(record)")
        #expect(try await c.store.load(zoom).header.status == .processing && c.store.readStop(zoom) == .callEnded)
    }
}

// The user's Stop while the fresh read is still unanswered: the answer that then finds the next call's app alone stops nothing more
// and starts nothing, and the note, stopped by the user, keeps no why.
// spec: detection R5
@MainActor @Test(.timeLimit(.minutes(1))) func aUsersStopBeforeTheReadIsAnsweredStartsNothing() async throws {
    let c = try ControllerRig()
    defer { c.close() }
    let zoom = try await c.zoomRecording()
    try await c.chromeGoesOn()
    c.controller.stop()
    c.rig.watch.answer(.holding(["com.google.Chrome.helper"]))
    try await until { c.controller.state == .idle }
    try await c.rig.settled()
    #expect(c.controller.state == .idle && c.controller.lastID == zoom && c.asked == ["Zoom"])
    #expect(try await c.store.load(zoom).header.status == .processing && c.store.readStop(zoom) == .none)
}

// The stop at a call's end of a recording still starting, its session not made yet: with the user's Stop over it, or alone, the
// recording ends with no sound received, a draft again, and no new note starts.
// spec: detection R5
@MainActor @Test(.timeLimit(.minutes(1))) func aStopAtTheCallsEndWhileStartingStartsNothing() async throws {
    for userStops in [false, true] {
        let c = try ControllerRig(holdsStart: true)
        defer { c.close() }
        let zoom = try await c.zoomRecording()
        try await c.chromeGoesOn()
        c.rig.watch.answer(.holding(["com.google.Chrome.helper"])); try await c.rig.settled()
        #expect(c.controller.state == .starting, "the stop is pending on a recording still starting")
        if userStops { c.controller.stop() }
        c.starting.release()
        try await until { c.controller.state == .idle }
        try await c.rig.settled()
        #expect(c.controller.state == .idle && c.asked == ["Zoom"], "user stops \(userStops)")
        #expect(try await c.store.load(zoom).header.isDraft)
    }
}

// The real controller's quiet stop, wired as the app wires it: the recording stops whole, keeps why, `quiet`, and its line, the
// minutes of `live.quietStopMinutes`, shows on the island.
// spec: recording R34 note R25
@MainActor @Test(.timeLimit(.minutes(1))) func theControllersQuietStopKeepsItsReasonAndShowsItsLine() async throws {
    let c = try ControllerRig()
    defer { c.close() }
    c.detection.quietStopMs = 600_000
    c.detection.follow(true)
    c.controller.record(); try await until { c.controller.state == .recording }
    let id = try #require(c.controller.lastID)
    c.detection.quiet = { RecordingQuiet(quietMs: 600_000) } // what the capture would tell after ten quiet minutes
    try await c.rig.holding([], at: 0)
    try await until { c.controller.state == .idle && c.island.prompt?.kind == .stopped }
    #expect(try await c.store.load(id).header.status == .processing && c.store.readStop(id) == .quiet)
    #expect(c.island.prompt?.text == S.notesStoppedQuiet(String(c.controller.config.live.quietStopMinutes)))
}

// The user's Stop through the real controller while a stop at a call's end waits for quiet ends the wait: the recording stops by the
// user's hand, keeps no why, and the wait's moment asks for no read and stops nothing.
// spec: detection R5
@MainActor @Test(.timeLimit(.minutes(1))) func aUsersStopWhileTheStopWaitsForQuietEndsTheWait() async throws {
    let c = try ControllerRig()
    defer { c.close() }
    c.detection.callEndQuietMs = 60000
    let zoom = try await c.zoomRecording()
    c.detection.quiet = { RecordingQuiet(callSoundMs: 0) } // the call's sound just heard, as the capture would tell
    try await c.rig.holding([], at: 6000)
    try await c.rig.timer(at: 26000)
    #expect(c.rig.watch.asked.isEmpty && c.detection.wakeAt == 86000, "it waits")
    c.controller.stop()
    try await until { c.controller.state == .idle }
    c.detection.quiet = { RecordingQuiet(callSoundMs: 600_000) }
    try await c.rig.timer(at: 86000)
    #expect(c.rig.watch.asked.isEmpty && c.controller.lastID == zoom && c.store.readStop(zoom) == .none)
}
