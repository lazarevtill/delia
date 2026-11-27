// Meeting detection on the Mac (docs/specs/detection.md R1 to R7): while "Detect meetings" is on, the microphone's
// watch, the recording's changes and the detector's next moment wake it, and nothing else. It offers a meeting on the
// island, starts a recording with no question for a native app when "Record meetings automatically" is on, and stops
// the recordings it started when their app's episode ends. Everything here runs on the main actor, so what it decides
// it does at once, or not at all once detection is off (R6).

import DeliaCore
import Foundation
import Observation

/// One offer of a meeting (R4): its app, and its own number, so the same app's next offer is a new one and an answer to an
/// offer another replaced does nothing.
struct MeetingOffer: Equatable, Sendable { let app: String; let id: Int }

/// The recording running now, as detection sees it: one id per Record, and whether it is paused.
struct RunningRecording: Equatable { let id: String; let paused: Bool }

/// Starts the microphone's watch with what to tell; the returned closure stops it. A watch tells the bundle ids of the
/// processes running input, at its start and at each change, or nil once the audio server refused it.
typealias StartMicrophoneWatch = @MainActor (@escaping @Sendable ([String]?) -> Void) -> @MainActor () -> Void

@MainActor @Observable final class MeetingDetection {
    /// The offer the prompt shows (R4), nil while none, with `record(_:)` and `dismiss(_:)`.
    private(set) var offer: MeetingOffer?
    @ObservationIgnored private var offers = 0
    @ObservationIgnored let rules: MeetingRules
    /// The recording running now; read under observation, so its changes step the detector.
    @ObservationIgnored var running: @MainActor () -> RunningRecording? = { nil }
    /// Record in a new note named after the meeting (R5); the id of the recording it started, nil if none started.
    @ObservationIgnored var start: @MainActor (String) -> String? = { _ in nil }
    /// Stop, as the menu's.
    @ObservationIgnored var stop: @MainActor () -> Void = {}
    /// Whether `recordMeetings` is on.
    @ObservationIgnored var automatic: @MainActor () -> Bool = { false }
    @ObservationIgnored private let watch: StartMicrophoneWatch
    @ObservationIgnored private let now: @MainActor () -> Int
    @ObservationIgnored private let sleep: @Sendable (Int) async throws -> Void
    @ObservationIgnored private var detector = MeetingDetector()
    /// The meeting apps holding the microphone, as the watch last told.
    @ObservationIgnored private var holding: [String] = []
    @ObservationIgnored private var stopWatch: (@MainActor () -> Void)?
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Each start and each end takes the next number, so what an older watch, timer or observation brings is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var on = false
    /// The detector's next moment, which the one timer waits for (R7); nil while no episode waits.
    @ObservationIgnored private(set) var wakeAt: Int?

    /// `now` is in ms on a clock that runs on while the Mac sleeps, so an end that passed unseen is an end (R2).
    init(rules: MeetingRules, watch: @escaping StartMicrophoneWatch, now: @escaping @MainActor () -> Int = continuousMilliseconds(),
         sleep: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }) {
        self.rules = rules; self.watch = watch; self.now = now; self.sleep = sleep
    }
    /// Whether anything of detection is armed: its watch or its timer.
    var armed: Bool { stopWatch != nil || timer != nil }

    /// The launch and the switch (R6): the watch starts while detection is on, and everything ends at once when it is
    /// off, the prompt with it, leaving a recording it started to the user.
    func follow(_ detect: Bool) {
        guard detect != on else { return }
        end()
        on = detect
        guard detect else { return }
        let token = generation
        stopWatch = watch { told in Task { @MainActor [weak self] in self?.watched(told, token) } }
        followRecording(token)
    }
    /// The prompt's Record (R5): the shown app's recording, which then belongs to it. A click is the user's choice, so it
    /// records the app the prompt showed also when a newer offer replaced it before the island showed that one.
    func record(_ offered: MeetingOffer) {
        if offer == offered { offer = nil }
        if let id = start(offered.app), on { detector.own(offered.app, recording: id) }
    }
    /// The prompt's Not now, also its time up; only for the offer still open.
    func dismiss(_ offered: MeetingOffer) { if offer == offered { offer = nil } }
    /// Calendar R2: the link hosts of a recording's call: of `app`, the app whose offer it records, or with none of the first
    /// listed app holding the microphone as the watch last told, while detection is on; none with no app known.
    func linkHosts(of app: String?) -> [String] {
        guard let name = app ?? (on ? holding.first : nil) else { return [] }
        return rules.apps.first { $0.name.unicodeScalars.elementsEqual(name.unicodeScalars) }?.linkHosts ?? []
    }

    /// The detector at this moment: what the watch last told and the recording now. The timer calls it; so do the
    /// watch and the recording when they change.
    private func step() {
        guard on else { return }
        let at = now(), current = running()
        let action = detector.step(rules, now: at, holding: holding, recording: current.map { ($0.id, $0.paused) }, automatic: automatic())
        if current != nil { offer = nil } // R4: the prompt goes when a recording starts
        switch action {
        case .prompt(let app)?: offers += 1; offer = MeetingOffer(app: app, id: offers)
        case .start(let app)?: if let id = start(app) { detector.own(app, recording: id) }
        // R5: still that recording, and not paused, as it is stopped.
        case .stop(let id)?: if running() == RunningRecording(id: id, paused: false) { stop() }
        case nil: break
        }
        wait(from: at)
    }

    private func watched(_ told: [String]?, _ token: Int) {
        guard on, token == generation else { return }
        // A watch the audio server refused rests until detection is turned on again or the next launch.
        guard let told else { return end() }
        holding = meetingAppsHolding(rules, processes: told)
        step()
    }
    /// Steps at each change of the recording, while this start of detection lasts.
    private func followRecording(_ token: Int) {
        withObservationTracking { _ = running() } onChange: {
            Task { @MainActor [weak self] in
                guard let self, on, token == generation else { return }
                followRecording(token); step()
            }
        }
    }
    /// One timer at a time, only while an episode waits for its offer or its end (R7).
    private func wait(from at: Int) {
        timer?.cancel(); timer = nil
        wakeAt = detector.next(rules)
        guard let next = wakeAt else { return }
        let token = generation, sleep = sleep
        timer = Task { [weak self] in
            // A timer cancelled or replaced meanwhile does nothing, also if its sleep ended anyway.
            guard (try? await sleep(max(0, next - at))) != nil, !Task.isCancelled, let self, token == generation else { return }
            timer = nil; step()
        }
    }
    private func end() {
        generation += 1
        stopWatch?(); stopWatch = nil
        timer?.cancel(); timer = nil; wakeAt = nil
        detector = MeetingDetector(); holding = []; offer = nil
    }
}

/// Milliseconds since this call on the continuous clock, which counts the time the Mac sleeps.
func continuousMilliseconds() -> @Sendable () -> Int {
    let origin = ContinuousClock.now
    return { Int((ContinuousClock.now - origin) / .milliseconds(1)) }
}

/// R6: detection follows its saved switches, each taking effect on the main actor before its save returns, so nothing
/// detection queued before the save acts after it; `allowed` is false at a check launch.
@MainActor func followSettings(_ detection: MeetingDetection, settings: AppSettings, allowed: Bool) {
    detection.automatic = { settings.value.detectMeetings && settings.value.recordMeetings }
    settings.saved = { detection.follow(allowed && $0.detectMeetings) }
    detection.follow(allowed && settings.value.detectMeetings)
}

/// R4: the island shows detection's offer as its prompt, whose Record and Not now are detection's, a calendar meeting's going
/// to what was wired before; the offer gone, an app's prompt goes at once, never a meeting's heads-up. Only the offer is
/// followed, so nothing else re-shows the prompt. Each change reaches the island through `later`, a main-actor task; a test
/// holds it back.
@MainActor func connectPrompt(_ island: IslandController, detection: MeetingDetection,
                              later: @escaping @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void = { work in Task { @MainActor in work() } }) {
    let (record, dismiss) = (island.actions.recordMeeting, island.actions.dismissMeeting)
    island.actions.recordMeeting = { if case .app(let offer) = $0 { detection.record(offer) } else { record($0) } }
    island.actions.dismissMeeting = { if case .app(let offer) = $0 { detection.dismiss(offer) } else { dismiss($0) } }
    followOffer(island, detection, later)
}
@MainActor private func followOffer(_ island: IslandController, _ detection: MeetingDetection,
                                    _ later: @escaping @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void) {
    let offer = withObservationTracking { detection.offer } onChange: { later { followOffer(island, detection, later) } }
    if let offer { island.showPrompt(.app(offer)) } else { island.endPrompt(.app) }
}

/// The app's wiring of detection to the recording (R5): Record's start as the island's, in a new note named after the
/// meeting, whose failure shows the window on Home; the recording's id is the controller's, one per Record.
@MainActor func connectDetection(_ detection: MeetingDetection, recording: RecordingController, library: NotesLibrary,
                                 failed: @escaping @MainActor () -> Void) {
    detection.running = { recording.state == .idle ? nil : RunningRecording(id: recording.generation, paused: recording.paused) }
    detection.start = { meeting in
        guard recording.state == .idle else { return nil }
        recordFromIsland(recording, library: library, meeting: meeting, failed: failed)
        return recording.state == .idle ? nil : recording.generation
    }
    detection.stop = { recording.stop() }
}
