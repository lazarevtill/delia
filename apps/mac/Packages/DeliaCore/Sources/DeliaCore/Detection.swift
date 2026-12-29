// Meeting detection's rules (docs/specs/detection.md R1 to R5, and R7's next moment): which meeting apps hold the
// microphone, their episodes, when one is offered or starts a recording, when a recording it started or a call corroborates
// stops, and whether a call is on (docs/specs/recording.md R45). The
// caller gives the time; the detector says what to do now and when it next may have something to do, so nothing runs
// between. The same rules as Windows' `delia-core/src/detection.rs`, replaying the same fixture.

/// `shared/config/detection.json`.
public struct DetectionConfig: Decodable, Sendable {
    public struct App: Decodable, Sendable {
        public let name: String
        /// The bundle ids of the app's processes on the Mac (R1).
        public let mac: [String]
        public let browser: Bool
        /// The hosts of its calls' links, by which a recording of its call takes its calendar meeting (calendar R2).
        public let linkHosts: [String]
    }
    public let sustainSeconds: Int
    public let graceSeconds: Int
    public let callMinSeconds: Int
    /// R5: how long the computer's sound must have been quiet before a stop at a call's end goes on, Windows' wait and the Mac's
    /// runner's alike; 0 waits for none.
    public let callEndQuietSeconds: Int
    /// R5: the Mac's wait at a call's end, in ms, nil at 0: no wait.
    public var callEndQuietMs: Int? { callEndQuietSeconds > 0 ? callEndQuietSeconds * 1000 : nil }
    public let promptSeconds: Int
    public let apps: [App]
    /// The Mac's rules: each app's processes named by their bundle ids, and `minHeard`, the ms of the computer's sound a call must
    /// have been heard for (detection-mac.json's `callHeardSeconds`). An invalid file is a configuration fault.
    public func macRules(minHeard: Int = 1) throws -> MeetingRules {
        // An app with no Mac process, one only Windows has, is left out, as Windows leaves out one with no `windows`.
        let kept = apps.filter { !$0.mac.isEmpty }
        guard sustainSeconds > 0, graceSeconds > sustainSeconds, callMinSeconds > 0, callEndQuietSeconds >= 0, promptSeconds > 0, !kept.isEmpty,
              apps.allSatisfy({ !$0.name.isEmpty }) else { throw CaptureRuleError.invalid }
        return MeetingRules(sustainMs: sustainSeconds * 1000, graceMs: graceSeconds * 1000, callMinMs: callMinSeconds * 1000, minHeard: minHeard,
                            apps: kept.map { MeetingApp(name: $0.name, processes: $0.mac, browser: $0.browser, linkHosts: $0.linkHosts) })
    }
}

/// A meeting app: the name the prompt and the note show, the names of its processes, whether it is a browser, which is only
/// ever offered (R4), and the hosts of its calls' links (calendar R2).
public struct MeetingApp: Sendable, Equatable {
    public let name: String
    public let processes: [String]
    public let browser: Bool
    public let linkHosts: [String]
    public init(name: String, processes: [String], browser: Bool, linkHosts: [String] = []) {
        self.name = name; self.processes = processes; self.browser = browser; self.linkHosts = linkHosts
    }
}

/// The timings in ms and the apps, in the file's order.
public struct MeetingRules: Sendable, Equatable {
    public let sustainMs: Int
    public let graceMs: Int
    /// R5: how long an app's episode must overlap a recording that belongs to no app before a call can corroborate it; by
    /// default none can.
    public let callMinMs: Int
    /// R5: how much more the recording must have heard of the computer's sound during that overlap, in the unit of the `heard` a
    /// step is given: Windows' live lines, the Mac's ms of heard time.
    public let minHeard: Int
    public let apps: [MeetingApp]
    public init(sustainMs: Int, graceMs: Int, callMinMs: Int = .max, minHeard: Int = 1, apps: [MeetingApp]) {
        self.sustainMs = sustainMs; self.graceMs = graceMs; self.callMinMs = callMinMs; self.minHeard = minHeard; self.apps = apps
    }
}

/// R1: the apps holding the microphone, each once and in the rules' order, from the names of the processes that hold
/// it; a name is compared without regard to case. A process listed under several apps, the Mac's call service under FaceTime
/// and Phone, is a helper they share: it counts for the app `given` names for it, given at an earlier list, else for the
/// first of them whose own process, its first name, is among `running`, the apps running now, else for the first of them,
/// which `given` then keeps, whatever else holds it; the caller forgets it (the runner, once that app's episode ended).
public func meetingAppsHolding(_ rules: MeetingRules, processes: [String], running: [String], given: inout [String: String]) -> [String] {
    let held = Set(processes.map { $0.lowercased() }), up = Set(running.map { $0.lowercased() })
    // Each held helper's app first, so an app's own process matched before it never leaves it unchosen.
    for id in held where given[id] == nil {
        let sharing = rules.apps.filter { $0.processes.contains { $0.lowercased() == id } }
        if sharing.count > 1 { given[id] = (sharing.first { up.contains($0.processes[0].lowercased()) } ?? sharing[0]).name }
    }
    return rules.apps.filter { app in
        app.processes.contains { process in
            let id = process.lowercased()
            return held.contains(id) && (given[id].map { $0 == app.name } ?? true)
        }
    }.map(\.name)
}

/// What the detector asks for now.
public enum MeetingAction: Equatable, Sendable {
    /// R4: the prompt for this app's episode.
    case prompt(String)
    /// R4: a recording for this app's episode, with no question.
    case start(String)
    /// R5: the recording with this id, which the detector owns, ends with its app's episode; `next` names the app whose call
    /// began during the recording and goes on, which a new note records once it stopped (R5's continuation).
    case stop(String, next: String? = nil)
}

/// The episodes open now, and the recording detection started.
public struct MeetingDetector: Sendable {
    /// An app's episode (R2): when it started, when the app let go of the microphone if it does not hold it now, whether
    /// it was offered (R3), whether it held the microphone at its `sustainMs` or after, which makes it a call (recording R45),
    /// and the recording it overlapped (R5).
    private struct Episode: Sendable { var since: Int; var left: Int?; var offered = false; var call = false; var overlap: Overlap? }
    /// R5: the recording an episode overlapped: its id, the first moment a step saw both, and how many moments of the computer's
    /// sound the recording had heard then and when the app last held the microphone.
    private struct Overlap: Sendable { let recording: String; let from: Int; let heardFrom: Int; var heardHeld: Int }
    /// The recording detection started, or a call corroborated and was given back to: its app, its id, whether a call
    /// corroborated it, and whether a step saw it run, as the recorder may report it after the start that gave it.
    private struct Owner: Sendable { let app: String; let recording: String; let corroborated: Bool; var seen = false }
    private var episodes: [String: Episode] = [:]
    private var owner: Owner?
    /// R5: the call whose end the last stop asked for: its app, and whether a call corroborated the recording, which detection did
    /// not start (Windows' `inferred`).
    public private(set) var stopCall: (app: String, corroborated: Bool)?
    public init() {}

    /// The detector at `now` in ms: the apps holding the microphone, the recording running (its id, whether it is paused, and
    /// whether the user ever paused it), how many moments of the computer's sound it heard so far, a count that only grows, as
    /// Windows' live lines of the computer's sound, and whether `recordMeetings` is on.
    public mutating func step(_ rules: MeetingRules, now: Int, holding: [String], recording: (id: String, paused: Bool, pausedOnce: Bool)?,
                              heard: Int = 0, automatic: Bool, canOffer: Bool = true) -> MeetingAction? {
        // R2: let go for `graceMs`, the episode is over, also when the moment passed unseen and the app holds the
        // microphone again now, which is then a new episode.
        let ended = episodes.filter { $0.value.left.map { now >= $0 + rules.graceMs } ?? false }
        for app in ended.keys { episodes[app] = nil }
        for app in holding { episodes[app, default: Episode(since: now)].left = nil }
        // Recording R45: held now, at its sustain moment or after it, as an offer waits for (R3), whatever the offer did.
        for app in holding where now >= (episodes[app]?.since ?? now) + rules.sustainMs { episodes[app]?.call = true }
        // R5: what each episode saw of the recording running, what it heard until the app let go included.
        if let recording {
            for (app, episode) in episodes {
                if episode.overlap?.recording != recording.id {
                    episodes[app]?.overlap = Overlap(recording: recording.id, from: now, heardFrom: heard, heardHeld: heard)
                }
                if episode.left == nil { episodes[app]?.overlap?.heardHeld = heard }
            }
        }
        for (app, episode) in episodes where episode.left == nil && !holding.contains(app) { episodes[app]?.left = now }
        // R3: an episode that sees a recording counts as offered, also one that starts in the step that stops it.
        if recording != nil { for app in episodes.keys { episodes[app]?.offered = true } }
        // R5: the owned recording stops with its app's episode, unless paused, only while no other listed app holds the
        // microphone or another call began during it, which goes on, and on the Mac never once the user paused it; one that
        // ended, or another running, is no one's, and so is the owned one from that end on.
        if let current = owner {
            if let recording, recording.id == current.recording {
                owner?.seen = true
                if let call = ended[current.app] {
                    owner = nil
                    guard !recording.paused, !recording.pausedOnce else { return nil }
                    let next = nextCall(rules, holding: holding, after: call.since, recording: current.recording)
                    if next != nil || !holding.contains(where: { $0 != current.app }) {
                        stopCall = (current.app, current.corroborated)
                        return .stop(current.recording, next: next)
                    }
                }
            } else if recording != nil || current.seen {
                owner = nil
            }
        }
        guard let recording else {
            guard canOffer else { return nil }
            func due(_ episode: Episode) -> Bool { episode.left == nil && !episode.offered && now >= episode.since + rules.sustainMs }
            guard let first = rules.apps.first(where: { episodes[$0.name].map(due) == true }) else { return nil }
            // The others due now are covered by this offer.
            for (app, episode) in episodes where due(episode) { episodes[app]?.offered = true }
            return automatic && !first.browser ? .start(first.name) : .prompt(first.name)
        }
        // R5: a recording no one owns, which the user never paused, is the call's of the first app in the file's order whose
        // episode overlapped it for `callMinMs` while the computer's sound was heard for `minHeard`, before the app last let go; it
        // stops when that episode ends, as an owned one does.
        guard owner == nil, !recording.paused, !recording.pausedOnce else { return nil }
        func corroborated(_ episode: Episode?) -> Bool {
            guard let episode, let overlap = episode.overlap, overlap.recording == recording.id else { return false }
            return (episode.left ?? now) - overlap.from >= rules.callMinMs && overlap.heardHeld - overlap.heardFrom >= rules.minHeard
        }
        // The call's app, and its episode when it ended now; one still open stops nothing yet.
        guard let app = rules.apps.first(where: { corroborated(ended[$0.name]) || corroborated(episodes[$0.name]) }),
              let call = ended[app.name], corroborated(call) else { return nil }
        let next = nextCall(rules, holding: holding, after: call.since, recording: recording.id)
        guard next != nil || !holding.contains(where: { $0 != app.name }) else { return nil }
        stopCall = (app.name, true)
        return .stop(recording.id, next: next)
    }

    /// R5's continuation: the first app in the file's order holding the microphone in a call that began after the recording's
    /// call began at `after`, while that recording ran: its first step saw it.
    private func nextCall(_ rules: MeetingRules, holding: [String], after: Int, recording: String) -> String? {
        rules.apps.first { app in
            holding.contains(app.name) && episodes[app.name].map { episode in
                episode.call && episode.since > after && episode.overlap.map { $0.recording == recording && $0.from <= episode.since } == true
            } == true
        }?.name
    }

    /// R2: whether `app`'s episode open at the last step is still open at `now`: held, or let go less than `graceMs` before.
    public func episodeOpen(_ app: String, now: Int, _ rules: MeetingRules) -> Bool {
        episodes[app].map { episode in episode.left.map { now < $0 + rules.graceMs } ?? true } ?? false
    }

    /// R2: whether any app's episode was open at the last step: held, or let go less than `graceMs` before, so its call may go on.
    public var inEpisode: Bool { !episodes.isEmpty }

    /// R3: keep watching these calls through a temporary loss of capture readiness. Forgetting one could
    /// restart a recording the user stopped while its meeting app still holds the microphone.
    public var hasOfferedEpisode: Bool { episodes.values.contains { $0.offered } }

    /// R5's continuation: when `app`'s episode open at the last step began, nil with none; a later episode is another call.
    public func episodeStart(_ app: String) -> Int? { episodes[app]?.since }

    /// R5: the recording with this id belongs to `app`, as the prompt's Record or the automatic start gave it, or as its call came
    /// back while its stop waited, `corroborated` when a call corroborated it.
    public mutating func own(_ app: String, recording: String, corroborated: Bool = false) {
        owner = Owner(app: app, recording: recording, corroborated: corroborated)
    }

    /// Recording R45, R2, R3: whether an episode open at the last step held the microphone for `sustainMs`, which is a call:
    /// a shorter grab, as a device probe, is none, and a let-go shorter than `graceMs` keeps it.
    public var inCall: Bool { episodes.values.contains { $0.call } }
    /// Recording R45: the moment an episode holding the microphone becomes a call, offered or not, which the one timer waits for
    /// as for `next` (R7); nil while none waits.
    public func callNext(_ rules: MeetingRules) -> Int? {
        episodes.values.filter { $0.left == nil && !$0.call }.map { $0.since + rules.sustainMs }.min()
    }

    /// R7: the next moment at which a step may act with nothing else changed: an episode's offer, or its end. nil while
    /// no episode waits for either.
    public func next(_ rules: MeetingRules, canOffer: Bool = true) -> Int? {
        episodes.values.compactMap { episode in
            if let left = episode.left { return left + rules.graceMs }
            return canOffer && !episode.offered ? episode.since + rules.sustainMs : nil
        }.min()
    }
}
