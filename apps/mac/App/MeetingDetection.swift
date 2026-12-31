// Meeting detection on the Mac (docs/specs/detection.md R1 to R7): while "Detect meetings" is on, the microphone's
// watch, the recording's changes and the detector's next moment wake it, and nothing else. It offers a meeting on the
// island, starts a recording with no question for a native app when "Record meetings automatically" is on, and stops
// the recordings it started or a heard call corroborates when their app's episode ends, once the computer's sound has been
// quiet for a while and a fresh read of the microphone finds no listed app on it, or at once when only the app of a call that
// began during the recording holds it, whose new note then starts once the old one stopped and saved, while that call is still
// on the microphone and nothing asked to stop or record meanwhile. It also stops a recording neither source was heard in for
// a long while, while no listed app holds the microphone (recording R34).
// Everything here runs on the main actor, so what it decides it does at once, or not at all once detection is off (R6).

import DeliaAudio
import DeliaCore
import DeliaNotes
import Foundation
import Observation
import os

/// The number distinguishes successive offers from one app. A continuation keeps its calendar rule
/// even when the user starts it from a prompt (detection R4 R5, calendar R2).
struct MeetingOffer: Equatable, Sendable {
    let app: String
    let id: Int
    var goesOn = false
}

/// The recording running now, as detection sees it: one id per Record, whether it is paused, and whether the user ever paused it.
struct RunningRecording: Equatable { let id: String; let paused: Bool; var pausedOnce = false }

/// Asks the watch for a fresh read of which processes run input (R5), answered once, on any thread.
typealias FreshReadAsk = @MainActor (@escaping @Sendable (FreshRead) -> Void) -> Void
/// Starts the microphone's watch with what to tell; it returns what stops it and, from a watch that can make one, the ask for
/// a fresh read. A watch tells the bundle ids of the processes running input, at its start and at each change, or nil once
/// the audio server refused it.
typealias StartMicrophoneWatch = @MainActor (@escaping @Sendable ([String]?) -> Void) -> (stop: @MainActor () -> Void, recheck: FreshReadAsk?)

private let detectionLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "detection")

@MainActor @Observable final class MeetingDetection {
    /// The offer the prompt shows (R4), nil while none, with `record(_:)` and `dismiss(_:)`.
    private(set) var offer: MeetingOffer?
    /// Recording R45: a listed app's call is on, as the detector's last step saw it; false while detection is off.
    private(set) var inCall = false
    /// Told each change of `inCall`, in the turn that makes it.
    @ObservationIgnored var callChanged: @MainActor (Bool) -> Void = { _ in }
    @ObservationIgnored private var offers = 0
    @ObservationIgnored let rules: MeetingRules
    /// The recording running now; read under observation, so its changes step the detector.
    @ObservationIgnored var running: @MainActor () -> RunningRecording? = { nil }
    /// Record in a new note named after the meeting (R5); the id of the recording it started, nil if none started.
    @ObservationIgnored var start: @MainActor (String) -> String? = { _ in nil }
    /// R5's continuation: Record of the next call in a new note, as `start`, taking only that call's own calendar meeting.
    @ObservationIgnored var startNext: @MainActor (String) -> String? = { _ in nil }
    /// Real capture rechecks the same call and current consent before device open; test rigs can
    /// continue using synchronous start/startNext.
    @ObservationIgnored var startAdmitted: (@MainActor (String, Bool, @escaping @MainActor () -> Bool) -> String?)?
    @ObservationIgnored var admissionChanged: @MainActor () -> Void = {}
    /// The stop at a call's end of the recording with this id (R5), which keeps why (note R25).
    @ObservationIgnored var stopAtCallEnd: @MainActor (String) -> Void = { _ in }
    /// What the recording running heard (R5, recording R34), read at each step and never followed, so no sound wakes detection.
    @ObservationIgnored var quiet: @MainActor () -> RecordingQuiet = { RecordingQuiet() }
    /// R5: how long the computer's sound must have been quiet before a stop at a call's end goes on; nil waits for none.
    @ObservationIgnored var callEndQuietMs: Int?
    /// How often the capture publishes the snapshot the quiet is read from (`monitorIntervalMs`): a stop never looks at its quiet
    /// again sooner, so an old snapshot sets no burst of timers, nor takes a stop from one older than twice it. Given at the start,
    /// with no default, as a forgotten 0 would take every snapshot for stale.
    @ObservationIgnored let snapshotMs: Int
    /// Recording R34: how long neither source may be heard before the recording stops by itself; nil stops none so.
    @ObservationIgnored var quietStopMs: Int?
    /// Recording R34: the stop after a long quiet of the recording with this id, which keeps why (note R25).
    @ObservationIgnored var stopAfterQuiet: @MainActor (String) -> Void = { _ in }
    /// Whether `recordMeetings` is on.
    @ObservationIgnored var automatic: @MainActor () -> Bool = { false }
    @ObservationIgnored var captureReady: @MainActor () -> Bool = { true }
    /// R1: the bundle ids of the apps running now, by which the call service is FaceTime's or Phone's call, read once each time
    /// a list of processes is mapped; the app's are `NSWorkspace`'s, and none by default, so no test reads the real ones.
    @ObservationIgnored var runningApps: @MainActor () -> [String] = { [] }
    /// A stop the fresh read cancelled (R5), by its fixed code and no name: the log, unless a test holds it.
    @ObservationIgnored var vetoed: @MainActor (String) -> Void = { detectionLog.error("\($0, privacy: .public)") }
    @ObservationIgnored private let watch: StartMicrophoneWatch
    @ObservationIgnored private let now: @MainActor () -> Int
    @ObservationIgnored private let sleep: @Sendable (Int) async throws -> Void
    @ObservationIgnored private var detector = MeetingDetector()
    /// The meeting apps holding the microphone, as the watch last told.
    @ObservationIgnored private var holding: [String] = []
    /// R1: the app each helper several apps share was given at the watch's lists, the call service's, kept while its episode lasts.
    @ObservationIgnored private var given: [String: String] = [:]
    @ObservationIgnored private var stopWatch: (@MainActor () -> Void)?
    /// The watch's fresh read, while this start of detection lasts; nil from a watch that cannot make one.
    @ObservationIgnored private var recheck: FreshReadAsk?
    /// The stop waiting for the fresh read (R5): its recording, the call that goes on in a new note, if any, its app and when its
    /// episode began, the listed apps other than that one that a list the watch told since the ask, or the one it had told at the
    /// ask, names, and the wait it follows, if any.
    @ObservationIgnored private var asked: (id: String, next: (app: String, since: Int)?, heldBy: Set<String>, waited: Wait?)?
    /// R5's continuation: the recording stopping at its call's end, and the call that goes on once it stopped by itself, its app
    /// and its episode's start. Set after the stop is asked for, whether or not the controller took it; bound to that id, it can
    /// start nothing for another, and the next stop or detection's end replaces or clears it.
    @ObservationIgnored private var continuing: (id: String, app: String, since: Int)?
    /// R5: a stop at a call's end that waits for quiet before its fresh read, and through it: its recording, its call's app, and
    /// whether a call corroborated the recording, whose stop waits for both sources, so a room still talking holds it.
    private struct Wait { let id: String; let app: String; let both: Bool }
    @ObservationIgnored private var waiting: Wait?
    /// Whether the watch told a list since this start of detection, so the microphone's state is known (recording R34).
    @ObservationIgnored private var listed = false
    /// Recording R34: a fresh read saw a listed app on the microphone, which keeps the stop after a long quiet from coming until the
    /// watch tells a list with none; it is no episode.
    @ObservationIgnored private var seenHolding = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Each start and each end takes the next number, so what an older watch, timer or observation brings is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var on = false
    @ObservationIgnored private var wasReady = false
    /// The detector's next moment, or a stop's for its quiet, which the one timer waits for (R7); nil while none waits.
    @ObservationIgnored private(set) var wakeAt: Int?

    /// `now` is in ms on a clock that runs on while the Mac sleeps, so an end that passed unseen is an end (R2).
    init(rules: MeetingRules, snapshotMs: Int, watch: @escaping StartMicrophoneWatch, now: @escaping @MainActor () -> Int = continuousMilliseconds(),
         sleep: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }) {
        self.rules = rules; self.snapshotMs = snapshotMs; self.watch = watch; self.now = now; self.sleep = sleep
    }
    /// Whether anything of detection is armed: its watch or its timer.
    var armed: Bool { stopWatch != nil || timer != nil }

    /// Keep an existing watch through a readiness gap only while a recording or a consumed episode needs it.
    /// A new watch gets its own first report. A retained one can have offers waiting for the readiness change.
    fileprivate func followCapture(enabled: Bool, ready: Bool, active: Bool) {
        let resume = on && ready && !wasReady
        wasReady = ready
        follow(enabled && (ready || active || detector.hasOfferedEpisode))
        if resume && on && !active { step() }
    }

    /// The launch and the switch (R6): the watch starts while detection is on, and everything ends at once when it is
    /// off, the prompt with it, leaving a recording it started to the user.
    func follow(_ detect: Bool) {
        guard detect != on else { return }
        end()
        on = detect; admissionChanged()
        guard detect else { return }
        let token = generation
        let started = watch { [weak self] told in Task { @MainActor [weak self] in self?.watched(told, token) } }
        stopWatch = started.stop; recheck = started.recheck
        followRecording(token)
    }
    /// The prompt's Record (R5): the shown app's recording, which then belongs to it. A click is the user's choice, so it
    /// records the app the prompt showed also when a newer offer replaced it before the island showed that one.
    func record(_ offered: MeetingOffer) {
        if offer == offered { offer = nil }
        let record = offered.goesOn ? startNext : start
        if let id = record(offered.app), on { detector.own(offered.app, recording: id) }
    }
    /// R5: after the old note is saved, a continuing call needs the same consent as a first call.
    /// A browser always gets the prompt. True only when a new recording started.
    @discardableResult func stoppedAtCallEnd(_ id: String) -> Bool {
        guard on, let going = continuing, going.id == id else { return false }
        continuing = nil
        guard running() == nil, holding.contains(going.app), detector.episodeStart(going.app) == going.since else { return false }
        guard canStartAutomatically(going.app) else { prompt(going.app, goesOn: true); return false }
        guard let started = startUnattended(going.app, since: going.since, goesOn: true) else { return false }
        detector.own(going.app, recording: started)
        return true
    }
    private func prompt(_ app: String, goesOn: Bool = false) {
        offers += 1; offer = MeetingOffer(app: app, id: offers, goesOn: goesOn)
    }
    private func canStartAutomatically(_ app: String) -> Bool {
        rules.apps.first(where: { $0.name == app })?.browser == false && captureReady() && automatic()
    }
    private func startUnattended(_ app: String, since: Int, goesOn: Bool) -> String? {
        let token = generation
        let admitted: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return on && generation == token && canStartAutomatically(app) &&
                holding.contains(app) && detector.episodeStart(app) == since
        }
        guard admitted() else { return nil }
        if let startAdmitted { return startAdmitted(app, goesOn, admitted) }
        return goesOn ? startNext(app) : start(app)
    }
    /// R5's continuation, a stop waiting for quiet and its fresh read are dropped: a Stop, Quit's included, or a Record came before
    /// the old note's stop ended, or while it waited or read.
    func dropContinuation() { continuing = nil; waiting = nil; asked = nil }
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
        let at = now(), current = running(), heard = quiet()
        let canOffer = current != nil || captureReady()
        let action = detector.step(rules, now: at, holding: holding, recording: current.map { ($0.id, $0.paused, $0.pausedOnce) },
                                   heard: heard.heardMs, automatic: automatic(), canOffer: canOffer)
        if !canOffer && !detector.hasOfferedEpisode { follow(false); return }
        if current != nil { offer = nil } // R4: the prompt goes when a recording starts
        switch action {
        case .prompt(let app)?: prompt(app)
        case .start(let app)?:
            if let since = detector.episodeStart(app), let id = startUnattended(app, since: since, goesOn: false) {
                detector.own(app, recording: id)
            }
        // R5: still that recording, not paused and never paused, as it is stopped; a plain stop first waits for the computer's
        // sound to go quiet, one that goes on does not, as the next call's own sound fills it.
        case .stop(let id, let next)?:
            guard running() == RunningRecording(id: id, paused: false, pausedOnce: false) else { break }
            let call = detector.stopCall
            if next == nil, callEndQuietMs != nil, let call { waiting = Wait(id: id, app: call.app, both: call.corroborated) }
            else { read(id, next: next, waited: nil) }
        case nil: break
        }
        let quietAt = settle(at, heard)
        call(detector.inCall)
        wait(from: at, quietAt, canOffer: canOffer)
    }
    /// R5: the stop at a call's end, with a fresh read, only once it finds no listed app on the microphone but the next call's,
    /// and, after a wait, the quiet it waited for still there.
    private func read(_ id: String, next: String?, waited: Wait?) {
        // The call that goes on is the next app's episode as it is now.
        let call = next.flatMap { app in detector.episodeStart(app).map { (app: app, since: $0) } }
        guard let recheck else { return stop(id, then: call) }
        asked = (id, call, Set(holding.filter { $0 != next }), waited)
        let token = generation
        recheck { [weak self] answer in Task { @MainActor [weak self] in self?.answered(answer, id: id, token) } }
    }
    /// The quiet at this step (R5, recording R34): a stop waiting for the computer's sound to go quiet goes on to its fresh read
    /// once quiet, or ends as a stop ends, at a listed app on the microphone or the recording paused or no longer that one; the
    /// recording neither source was heard in for `quietStopMs` stops, while no listed app's episode is open and no stop at a call's
    /// end waits or reads. The moment either looks again, from the newest heard moment, nil with none.
    private func settle(_ at: Int, _ heard: RecordingQuiet) -> Int? {
        let current = running()
        if let wait = waiting {
            let running = current == RunningRecording(id: wait.id, paused: false, pausedOnce: false)
            if !holding.isEmpty || !running {
                waiting = nil
                if !holding.isEmpty { vetoed("stop-vetoed-held") }
                // Its own call back alone, as the user unmuting: the recording is that call's again, so its next end asks again.
                if running, holding == [wait.app] { detector.own(wait.app, recording: wait.id, corroborated: wait.both) }
            } else if let next = waitDeadline(wait, heard, at) {
                return next
            } else { waiting = nil; read(wait.id, next: nil, waited: wait) }
        }
        // Never in a call's end's place: not while an episode is open (R2), a stop at a call's end waits or reads, or a read saw a
        // listed app the watch has not told the end of.
        guard let quietStopMs, listed, !seenHolding, !detector.inEpisode, waiting == nil, asked == nil, let current, !current.paused else { return nil }
        guard let next = quietDeadline(quietMs: heard.quietMs, needMs: quietStopMs, now: at, ageMs: heard.ageMs, minWaitMs: snapshotMs) else {
            stopAfterQuiet(current.id); return nil
        }
        return next
    }
    /// R5: the moment a wait looks at its quiet again, nil once quiet: the computer's sound's, or both sources' for a stop a call
    /// corroborated.
    private func waitDeadline(_ wait: Wait, _ heard: RecordingQuiet, _ at: Int) -> Int? {
        guard let callEndQuietMs else { return nil }
        return quietDeadline(quietMs: wait.both ? heard.bothMs : heard.callSoundMs, needMs: callEndQuietMs, now: at,
                                       ageMs: heard.ageMs, minWaitMs: snapshotMs)
    }
    private func call(_ on: Bool) { if inCall != on { inCall = on; callChanged(on) } }

    private func watched(_ told: [String]?, _ token: Int) {
        guard on, token == generation else { return }
        // A watch the audio server refused rests until detection is turned on again or the next launch.
        guard let told else { end(); admissionChanged(); return }
        given = kept()
        holding = meetingAppsHolding(rules, processes: told, running: runningApps(), given: &given); listed = true
        admissionChanged()
        if holding.isEmpty { seenHolding = false }
        let next = asked?.next?.app
        asked?.heldBy.formUnion(holding.filter { $0 != next })
        step()
    }
    /// R5: the fresh read's answer decides only the stop it was asked for, after a wait only while the quiet it waited for is still
    /// there, while this start of detection lasts and that
    /// recording still runs, not paused and never paused; it is never a report, so it gives no app a let-go and opens no episode. A listed app
    /// on the microphone other than the next call's, in the read or in a list the watch told since the ask, the recording's own
    /// app included, or a read that failed cancels the stop and the new note, logged by its code; the recording, no one's now,
    /// runs on. Every answer that stops nothing, also one for a recording paused or ended meanwhile, steps again.
    private func answered(_ answer: FreshRead, id: String, _ token: Int) {
        // Every way out that does not stop steps again, so what may still stop the recording, as the stop after a long quiet, is
        // armed again: a read pending held it back.
        var stopping = false
        defer { if !stopping { step() } }
        guard on, token == generation, let ask = asked, ask.id == id else { return }
        asked = nil
        guard running() == RunningRecording(id: id, paused: false, pausedOnce: false) else { return }
        switch answer {
        case .failed: vetoed("stop-vetoed-read-failed")
        case .holding(let processes):
            var copy = kept() // the call service keeps the app the watch's lists gave it; a read never changes it
            let apps = meetingAppsHolding(rules, processes: processes, running: runningApps(), given: &copy)
            let seen = apps.filter { $0 != ask.next?.app }, others = ask.heldBy.union(seen)
            if !others.isEmpty {
                // The stop is vetoed by any app since the ask; only the read's own sight blocks the quiet stop, as the watch's lists
                // set and clear what they told themselves.
                vetoed("stop-vetoed-held"); if !seen.isEmpty { seenHolding = true }
                // Its own call back alone, as the user unmuting while the read was pending: that call's again, as at the wait's end.
                if let wait = ask.waited, others == [wait.app] { detector.own(wait.app, recording: id, corroborated: wait.both) }
            }
            // Heard again while the read was pending: the stop waits again, its timer set again, and does not stop.
            else if let wait = ask.waited, waitDeadline(wait, quiet(), now()) != nil { waiting = wait }
            // A read without the next call's app on the microphone is a plain stop at the call's end.
            else { stopping = true; stop(id, then: ask.next.flatMap { apps.contains($0.app) ? $0 : nil }) }
        }
    }
    /// R1: the apps given to the call service whose episode is still open now (R2); one whose episode ended is chosen again.
    private func kept() -> [String: String] { given.filter { detector.episodeOpen($0.value, now: now(), rules) } }
    /// R5: the stop at a call's end, and with `next` the call that goes on once the recording stopped by itself.
    private func stop(_ id: String, then next: (app: String, since: Int)?) {
        stopAtCallEnd(id) // Stop's own, which drops the continuation pending, so this one is kept after it; it ends later
        continuing = next.map { (id, $0.app, $0.since) }
    }
    /// Steps at each change of the recording, while this start of detection lasts.
    private func followRecording(_ token: Int) {
        withObservationTracking { _ = running() } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, on, token == generation else { return }
                followRecording(token); step()
            }
        }
    }
    /// One timer at a time, only while an episode waits for its offer, its end or its call's start (R7, recording R45), or a stop
    /// for the moment its quiet would be long enough (`quietAt`, R5, recording R34).
    private func wait(from at: Int, _ quietAt: Int?, canOffer: Bool) {
        timer?.cancel(); timer = nil
        wakeAt = [detector.next(rules, canOffer: canOffer), detector.callNext(rules), quietAt].compactMap { $0 }.min()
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
        stopWatch?(); stopWatch = nil; recheck = nil; asked = nil; continuing = nil; waiting = nil; listed = false; seenHolding = false
        timer?.cancel(); timer = nil; wakeAt = nil
        detector = MeetingDetector(); holding = []; given = [:]; offer = nil
        call(false)
    }
}

/// The UI check's stand-in for the microphone's watch: it tells detection what the check's `call` step says (recording R45), so
/// the UI check's launch never listens to the audio server. `AppRuntime.make` makes one for that launch alone.
@MainActor final class CheckMicrophone {
    private(set) var tell: (@Sendable ([String]?) -> Void)?
    func start(_ told: @escaping @Sendable ([String]?) -> Void) -> (stop: @MainActor () -> Void, recheck: FreshReadAsk?) {
        tell = told
        return (stop: { [weak self] in self?.tell = nil }, recheck: nil)
    }
}

/// Milliseconds since this call on the continuous clock, which counts the time the Mac sleeps.
func continuousMilliseconds() -> @Sendable () -> Int {
    let origin = ContinuousClock.now
    return { Int((ContinuousClock.now - origin) / .milliseconds(1)) }
}

/// R6: detection follows its saved switches, each taking effect on the main actor before its save returns, so nothing
/// detection queued before the save acts after it; `allowed` is false at a check launch.
@MainActor @discardableResult func followSettings(_ detection: MeetingDetection, settings: AppSettings, allowed: Bool,
                                                ready: @escaping @MainActor () -> Bool = { true },
                                                recordingActive: @escaping @MainActor () -> Bool = { false }) -> Observed {
    detection.captureReady = ready
    detection.automatic = { ready() && settings.value.detectMeetings && settings.value.recordMeetings }
    let refresh: @MainActor () -> Void = {
        detection.admissionChanged()
        detection.followCapture(enabled: allowed && settings.value.detectMeetings, ready: ready(), active: recordingActive())
    }
    settings.saved = { _ in refresh() }
    return Observed(refresh)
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
/// meeting, whose failure shows the window on Home; the recording's id is the controller's, one per Record, and what it heard
/// the controller's `quiet()`.
@MainActor func connectDetection(_ detection: MeetingDetection, recording: RecordingController, library: NotesLibrary,
                                 failed: @escaping @MainActor () -> Void) {
    detection.running = {
        recording.state == .idle ? nil : RunningRecording(id: recording.generation, paused: recording.paused, pausedOnce: recording.pausedOnce)
    }
    detection.quiet = { recording.quiet() }
    func start(goesOn: Bool) -> @MainActor (String) -> String? {
        { meeting in
            // A click goes through Record's readiness check so a refusal explains itself on Home.
            guard recording.state == .idle else { return nil }
            recordFromIsland(recording, library: library, meeting: meeting, goesOn: goesOn, failed: failed)
            return recording.state == .idle ? nil : recording.generation
        }
    }
    detection.start = start(goesOn: false); detection.startNext = start(goesOn: true)
    detection.startAdmitted = { meeting, goesOn, admission in
        guard recording.state == .idle, recording.canStart, admission() else { return nil }
        recordFromIsland(recording, library: library, meeting: meeting, goesOn: goesOn, admission: admission, failed: failed)
        return recording.state == .idle ? nil : recording.generation
    }
    detection.admissionChanged = { [weak recording] in recording?.recheckPendingAdmission() }
}

/// Recording R45: the app's wiring of the call detection sees: the notes read it with the recording (`TranscriptionApp.callOn`),
/// and its start and end hold and free the final queue, `coordinator`'s (the app's is `transcription.coordinator`), and the
/// automatic summaries on this Mac, in the turn that changes it. Each side holds the other weakly, so none keeps another alive.
@MainActor func connectCall(_ detection: MeetingDetection, transcription: TranscriptionApp, coordinator: TranscriptionCoordinator,
                            auto: SummaryAuto, onThisMac: OnThisMac? = nil) {
    transcription.detectedCall = { [weak detection] in detection?.inCall ?? false }
    detection.callChanged = { [weak coordinator, weak auto, weak onThisMac] on in
        coordinator?.callDetected(on)
        if on { auto?.callStarts(); onThisMac?.callStarts() } else { auto?.callEnded(); onThisMac?.callEnded() }
    }
}

/// R5, note R25: the app's wiring of the stop at a call's end, and of the one after a long quiet (recording R34): detection's stops
/// are the recording's own `stopAtCallEnd` and `stopAfterQuiet`, a quiet stop's line showing on the island alone; the
/// note it leaves, stopped and saved, is told to detection, whose call that goes on starts its note unless a Stop, Quit's
/// included, or a Record came meanwhile; then the note's line, from its end, shows on that new recording's card in place of its
/// live line (`feed`), read out once, or else on the island as its prompt. A recording starting drops the notes-ready waiting
/// behind that line first, in Record's own turn, before the earlier work (`connectHeadsUp`) ends the line. `DeliaApp.swift` and
/// the test host both call it, after `connectHeadsUp`.
@MainActor func connectStopByItself(_ detection: MeetingDetection, recording: RecordingController, island: IslandController,
                                    feed: RecordingFeed) {
    detection.stopAtCallEnd = { recording.stopAtCallEnd(id: $0) }
    detection.stopAfterQuiet = { recording.stopAfterQuiet(id: $0) } // recording R34
    let minutes = recording.config.live.quietStopMinutes
    recording.stopOrRecordAsked = { [weak detection] in detection?.dropContinuation() }
    let starting = recording.willStart
    recording.willStart = { island.dropWaitingReady(); starting?() }
    // Weak: the recording would hold itself and detection, which holds it.
    recording.stoppedByItself = { [weak detection, weak recording] note, why in
        // Still the stopped recording's generation: nothing started since. A quiet stop never goes on.
        if let recording, why == .callEnded, detection?.stoppedAtCallEnd(recording.generation) == true {
            if let line = stopLine(.callEnded, endMs: note.header.endMs) { feed.carry(line, for: island.promptMs); island.announce(line) }
        } else if let end = note.header.endMs {
            island.showStopped(StoppedCall(noteID: note.header.id, endMs: end, quietMinutes: why == .quiet ? minutes : nil))
        }
    }
}
