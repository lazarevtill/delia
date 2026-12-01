// Meeting detection's rules (docs/specs/detection.md R1 to R5, and R7's next moment): which meeting apps hold the
// microphone, their episodes, when one is offered or starts a recording, when a recording it started stops, and whether a
// call is on (docs/specs/recording.md R45). The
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
    public let promptSeconds: Int
    public let apps: [App]
    /// The Mac's rules: each app's processes named by their bundle ids. An invalid file is a configuration fault.
    public func macRules() throws -> MeetingRules {
        guard sustainSeconds > 0, graceSeconds > sustainSeconds, promptSeconds > 0, !apps.isEmpty,
              apps.allSatisfy({ !$0.name.isEmpty && !$0.mac.isEmpty }) else { throw CaptureRuleError.invalid }
        return MeetingRules(sustainMs: sustainSeconds * 1000, graceMs: graceSeconds * 1000,
                            apps: apps.map { MeetingApp(name: $0.name, processes: $0.mac, browser: $0.browser, linkHosts: $0.linkHosts) })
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
    public let apps: [MeetingApp]
    public init(sustainMs: Int, graceMs: Int, apps: [MeetingApp]) { self.sustainMs = sustainMs; self.graceMs = graceMs; self.apps = apps }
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
    /// and the recording its first step saw running, so it began during that one (R5's continuation).
    private struct Episode: Sendable { var since: Int; var left: Int?; var offered = false; var call = false; var during: String? }
    /// The recording detection started: its app, its id, and whether a step saw it run, as the recorder may report it
    /// after the start that gave it.
    private struct Owner: Sendable { let app: String; let recording: String; var seen = false }
    private var episodes: [String: Episode] = [:]
    private var owner: Owner?
    public init() {}

    /// The detector at `now` in ms: the apps holding the microphone, the recording running (its id, whether it is paused, and
    /// whether the user ever paused it), and whether `recordMeetings` is on.
    public mutating func step(_ rules: MeetingRules, now: Int, holding: [String], recording: (id: String, paused: Bool, pausedOnce: Bool)?,
                              automatic: Bool) -> MeetingAction? {
        // R2: let go for `graceMs`, the episode is over, also when the moment passed unseen and the app holds the
        // microphone again now, which is then a new episode.
        let ended = episodes.filter { $0.value.left.map { now >= $0 + rules.graceMs } ?? false }
        for app in ended.keys { episodes[app] = nil }
        for app in holding { episodes[app, default: Episode(since: now, during: recording?.id)].left = nil }
        for (app, episode) in episodes where episode.left == nil && !holding.contains(app) { episodes[app]?.left = now }
        // Recording R45: held now, at its sustain moment or after it, as an offer waits for (R3), whatever the offer did.
        for app in holding where now >= (episodes[app]?.since ?? now) + rules.sustainMs { episodes[app]?.call = true }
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
                    if !holding.contains(where: { $0 != current.app }) { return .stop(current.recording) }
                    // R5's continuation: the first app in the file's order holding the microphone in a call that began after
                    // this one, while this recording ran.
                    let next = rules.apps.first { app in
                        holding.contains(app.name) && episodes[app.name].map { $0.call && $0.since > call.since && $0.during == current.recording } == true
                    }
                    if let next { return .stop(current.recording, next: next.name) }
                }
            } else if recording != nil || current.seen {
                owner = nil
            }
        }
        if recording != nil { return nil }
        func due(_ episode: Episode) -> Bool { episode.left == nil && !episode.offered && now >= episode.since + rules.sustainMs }
        guard let first = rules.apps.first(where: { episodes[$0.name].map(due) == true }) else { return nil }
        // The others due now are covered by this offer.
        for (app, episode) in episodes where due(episode) { episodes[app]?.offered = true }
        return automatic && !first.browser ? .start(first.name) : .prompt(first.name)
    }

    /// R2: whether `app`'s episode open at the last step is still open at `now`: held, or let go less than `graceMs` before.
    public func episodeOpen(_ app: String, now: Int, _ rules: MeetingRules) -> Bool {
        episodes[app].map { episode in episode.left.map { now < $0 + rules.graceMs } ?? true } ?? false
    }

    /// R5's continuation: when `app`'s episode open at the last step began, nil with none; a later episode is another call.
    public func episodeStart(_ app: String) -> Int? { episodes[app]?.since }

    /// R5: the recording with this id belongs to `app`, as the prompt's Record or the automatic start gave it.
    public mutating func own(_ app: String, recording: String) { owner = Owner(app: app, recording: recording) }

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
    public func next(_ rules: MeetingRules) -> Int? {
        episodes.values.compactMap { episode in
            if let left = episode.left { return left + rules.graceMs }
            return episode.offered ? nil : episode.since + rules.sustainMs
        }.min()
    }
}
