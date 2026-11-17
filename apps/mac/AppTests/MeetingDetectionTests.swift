@testable import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Observation
import Testing

private let meetings = MeetingRules(sustainMs: 5000, graceMs: 20000, apps: [
    MeetingApp(name: "Zoom", processes: ["us.zoom.xos"], browser: false),
    MeetingApp(name: "Chrome", processes: ["com.google.Chrome.helper"], browser: true),
])

/// The microphone's watch, held by the test: it tells what the test says, and counts its starts and stops.
@MainActor private final class FakeWatch {
    var tell: (@Sendable ([String]?) -> Void)?
    var starts = 0, stops = 0
    func start(_ told: @escaping @Sendable ([String]?) -> Void) -> @MainActor () -> Void {
        starts += 1; tell = told
        return { [weak self] in self?.stops += 1 }
    }
}

/// The recorder, held by the test: Record runs at once with the next id, Stop ends it.
@MainActor @Observable private final class FakeRecorder {
    var now: RunningRecording?
    var starts: [String] = []
    var stops = 0
    func connect(_ detection: MeetingDetection) {
        detection.running = { [unowned self] in now }
        detection.start = { [unowned self] app in
            starts.append(app)
            let id = "r\(starts.count)"; now = RunningRecording(id: id, paused: false); return id
        }
        detection.stop = { [unowned self] in stops += 1; now = nil }
    }
}

/// The detection, on a clock the test moves and with a timer that never fires by itself: the test steps it as the
/// timer would, at `wakeAt`.
@MainActor private final class Rig {
    var clock = 0
    let watch = FakeWatch(), recorder = FakeRecorder()
    var automatic = false
    lazy var detection: MeetingDetection = {
        let detection = MeetingDetection(rules: meetings, watch: { [watch] in watch.start($0) }, now: { [unowned self] in clock },
                                         sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        recorder.connect(detection)
        detection.automatic = { [unowned self] in automatic }
        return detection
    }()
    /// The watch tells these bundle ids at `at`, and the detection has taken them.
    func holding(_ ids: [String], at: Int) async throws {
        clock = at; watch.tell?(ids); try await settled()
    }
    /// The timer's moment comes.
    func timer(at: Int) { clock = at; detection.step() }
    /// The main actor has run what the watch and the recorder handed it.
    func settled() async throws { for _ in 0..<20 { await Task.yield() } }
}

// spec: detection R3 R4 R5 R7
@MainActor @Test func aPromptedRecordingStopsWithItsAppsEpisodeAndOneTimerWaitsAtATime() async throws {
    let rig = Rig(), detection = rig.detection
    #expect(!detection.armed)
    detection.follow(true)
    #expect(rig.watch.starts == 1 && detection.wakeAt == nil, "no episode: only the watch, no timer")
    try await rig.holding(["us.zoom.xos"], at: 0)
    #expect(detection.wakeAt == 5000 && detection.offer == nil)
    rig.timer(at: 5000)
    #expect(detection.offer == "Zoom" && detection.wakeAt == nil, "offered once; nothing waits while Zoom holds the microphone")
    detection.record()
    #expect(rig.recorder.starts == ["Zoom"] && detection.offer == nil)
    try await rig.settled()
    try await rig.holding([], at: 6000)
    #expect(detection.wakeAt == 26000 && rig.recorder.stops == 0)
    rig.timer(at: 26000)
    #expect(rig.recorder.stops == 1 && rig.recorder.now == nil && detection.wakeAt == nil)
    // Not now takes the next prompt away; nothing else happens.
    try await rig.holding(["us.zoom.xos"], at: 30000)
    rig.timer(at: 35000)
    #expect(detection.offer == "Zoom")
    detection.dismiss()
    #expect(detection.offer == nil && rig.recorder.starts == ["Zoom"])
}

// spec: detection R5
@MainActor @Test func aPausedOwnedRecordingIsNotStoppedAndStaysTheUsers() async throws {
    let rig = Rig(), detection = rig.detection
    rig.automatic = true
    detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    rig.timer(at: 5000)
    #expect(rig.recorder.starts == ["Zoom"] && detection.offer == nil, "a native app starts with no question")
    try await rig.settled()
    rig.recorder.now = RunningRecording(id: "r1", paused: true)
    try await rig.settled()
    try await rig.holding([], at: 6000)
    rig.timer(at: 26000)
    #expect(rig.recorder.stops == 0 && rig.recorder.now?.paused == true)
    // Resumed later, its call ending again stops nothing: it is the user's now.
    rig.recorder.now = RunningRecording(id: "r1", paused: false)
    try await rig.holding(["us.zoom.xos"], at: 40000)
    try await rig.holding([], at: 41000)
    rig.timer(at: 61000)
    #expect(rig.recorder.stops == 0)
}

// spec: detection R4
@MainActor @Test func aBrowserIsOnlyOfferedAndARecordingTakesThePromptAway() async throws {
    let rig = Rig(), detection = rig.detection
    rig.automatic = true
    detection.follow(true)
    try await rig.holding(["com.google.Chrome.helper"], at: 0)
    rig.timer(at: 5000)
    #expect(detection.offer == "Chrome" && rig.recorder.starts.isEmpty)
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
    #expect(detection.armed && detection.wakeAt == 5000)
    rig.timer(at: 5000)
    #expect(detection.offer == "Zoom")
    detection.follow(false)
    #expect(rig.watch.stops == 1 && detection.offer == nil && !detection.armed && detection.wakeAt == nil)
    // What the old watch tells after it is dropped; a step does nothing while off.
    late(["us.zoom.xos"]); try await rig.settled()
    rig.timer(at: 10000)
    #expect(detection.offer == nil && !detection.armed)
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
    let rig = Rig(), detection = rig.detection
    connectDetection(detection, recording: controller, library: NotesLibrary(store: store, load: { try await store.load($0) })) {}
    detection.follow(true)
    try await rig.holding(["us.zoom.xos"], at: 0)
    rig.timer(at: 5000)
    detection.record()
    try await until { controller.state == .recording }
    let id = try #require(controller.lastID)
    #expect(try await store.load(id).header.title.hasPrefix(S.notesTitleApp("Zoom", "")))
    try await rig.holding([], at: 6000)
    rig.timer(at: 26000)
    try await until { controller.state == .idle }
    #expect(try await store.load(id).header.status == .processing)
    // The next call's recording, paused when the call ends, keeps recording.
    try await rig.holding(["us.zoom.xos"], at: 30000)
    rig.timer(at: 35000)
    detection.record()
    try await until { controller.state == .recording }
    await controller.pauseForCheck()
    try await rig.holding([], at: 36000)
    rig.timer(at: 56000)
    try await rig.settled()
    #expect(controller.state == .recording && controller.paused)
    controller.stop(); try await until { controller.state == .idle }
}
