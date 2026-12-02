import CoreAudio
import DeliaAudio
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import Observation
import Darwin
import os

/// What the recording running heard (detection R5, recording R34), from its newest snapshot and measured to that snapshot's moment:
/// for how long the computer's sound was heard, in ms, which only grows; for a stop's wait, how long the computer's sound, and both
/// sources, have been quiet, each counted from its newest heard moment or moment not vouched for, nil for a computer's sound that
/// never attached in this recording; for the stop after a long quiet, how long neither source was heard, 0 while the Mac cannot
/// vouch for it; and how old that snapshot is now.
struct RecordingQuiet: Equatable { var heardMs = 0; var callSoundMs: Int?; var bothMs = 0; var quietMs = 0; var ageMs = 0 }

@MainActor @Observable final class RecordingController {
    enum State { case idle, starting, recording, stopping }
    private(set) var state: State = .idle {
        didSet {
            guard state == .idle && oldValue != .idle else { return }
            pauseState = .running; explicitlyPaused = false; pendingPauses = []; taken = nil; pausedOnce = false; stopsAtCallEnd = nil; stopMs = nil
            heard = nil; pausedAt = 0
            didBecomeIdle?(); transcription?.captureEnded()
        }
    }
    /// Pause and Resume (recording R36): `.resuming` is a Resume still reopening devices, and a Pause asked for during it
    /// wins. `.running` again once the recording ends.
    enum PauseState: Equatable { case running, paused, resuming }
    private(set) var pauseState: PauseState = .running
    var paused: Bool { pauseState != .running }
    /// Whether the user paused this recording even once (R36): detection never stops it by itself then (detection R5). Pause
    /// sets it; a recording starting or ending clears it.
    private(set) var pausedOnce = false
    /// The generation whose stop is the one at its call's end (detection R5), or with `stopsQuiet` after a long quiet (R34), which
    /// keeps why in `stop.json` (note R25). Any end of that recording clears it, and so does a user's Stop while that stop is still
    /// pending.
    private(set) var stopsAtCallEnd: String?
    @ObservationIgnored private var stopsQuiet = false
    /// The recording's newest snapshot, what its sources heard (detection R5, R34), and where its last Pause began on the timeline,
    /// from which its quiet counts again.
    @ObservationIgnored private var heard: CaptureSnapshot?
    @ObservationIgnored private var pausedAt = 0
    /// Awaited right before Stop saves a recording's note complete, so the copy it owes is on the disk first (recording R47).
    var owesCopy: ((String) async -> Void)?
    /// Told of a recording's note the moment Stop saved it complete (processing), before its run is queued (recording R47).
    var savedComplete: ((StoredNote) -> Void)?
    /// Awaited at launch before recovery: the notes a crash left recording, whose copies are then owed on the disk (recording R47).
    var launchOwes: (() async -> [String])?
    /// Told at launch, after recovery and before its sweep, of the recordings recovery saved complete and of those it was given
    /// (recording R47).
    var launchCopies: (([NoteHeader], [String]) async -> Void)?
    /// Told once a recording stopped at its call's end is stopped and idle, with the note its last save returned (note R25);
    /// never when that note became a draft again, its stop failed or that save failed.
    var stoppedByItself: ((StoredNote, StopRead) -> Void)?
    /// The RMS at or above which a packet is heard (detection-mac.json's `heardLevelDbfs`); nil hears none and tells no quiet.
    @ObservationIgnored var heardRms: Float?
    /// One number per Pause or Resume: a Resume whose number is no longer the latest touches no device and changes nothing.
    private var pauseOperation = 0
    /// The last Pause or Resume asked for. Each waits for the one before it, so they reach the session in the order
    /// they were asked for: separate tasks calling an actor have no order.
    private var commands: Task<Void, Never>?
    /// The click instants of the Pauses whose command has not yet run against the session, oldest first. Stop that
    /// overtakes them ends the audio at the earliest, as they would have; a Pause the session has run binds it no more,
    /// so what a source reopened since recorded stays (R36, R25).
    private var pendingPauses: [UInt64] = []
    /// The draft Record attached to, as it was, so a start with no source can make it that draft again (note R16).
    private var attached: NoteHeader?
    /// The title Record gives the note; undoing the start takes back only that one, never a name the user typed (note R18).
    private var recordingTitle = ""
    /// The calendar meeting a Record takes (calendar R10): the one it names while it is among the last read's, else the one R2
    /// chooses for the call of the meeting app `app`, the one detection offered or started, or with none the one on the
    /// microphone; nil with no calendar. Asked in the click's own turn, so a read landing later changes nothing.
    var takeEvent: @MainActor (_ named: String?, _ app: String?, _ nowMs: Int64) -> CalendarEvent? = { _, _, _ in nil }
    /// Detection R5's continuation: the calendar meeting of the next call of the meeting app `app`, by its link hosts alone, never
    /// `besides`, the one the stopped note took for its app, while that meeting is that app's call's; nil with none or no calendar.
    var takeCallEvent: @MainActor (_ app: String, _ nowMs: Int64, _ besides: (id: String, app: String?)?) -> CalendarEvent? = { _, _, _ in nil }
    /// The calendar meeting the last Record took and the meeting app it recorded, which the next call going on from it takes
    /// only when that meeting was not that app's call's (detection R5).
    private var took: (id: String, app: String?)?
    /// Fills note `note`'s meeting file with the meeting its recording took (people R4).
    var tookEvent: @MainActor (_ note: String, _ event: CalendarEvent) -> Void = { _, _ in }
    /// The meeting the current Record took, with its generation and without its links, until its note's meeting file is filled:
    /// once for each recording, at the first sound received or when its capture is kept, never by a start that is undone (people
    /// R4); the recording ending lets it go too.
    private(set) var taken: (token: String, event: CalendarEvent)?
    /// Every durable change to the recording's note, so no view lists the folder to learn of it. The controller never
    /// removes a note: a start that fails leaves a draft (note R16).
    var noteChanged: (StoredNote) -> Void = { _ in }
    var didBecomeIdle: (() -> Void)?
    var willStart: (() -> Void)?
    /// Told at each Stop, the stop at a call's end's and Quit's included, and at a Record asked while a recording runs or stops,
    /// before either acts: the next call detection would go on in once this recording stopped no longer does (detection R5).
    var stopOrRecordAsked: (() -> Void)?
    var didFinishStarting: (() -> Void)?
    /// What the controls say about recording: one plain sentence each, from the catalog; codes go only to the log.
    enum Notice: CaseIterable {
        case pending, noSource, soundSystemStopped, noSourceAtResume, saveFailed, rollbackFailed, recoveryFailed, microphoneWatchFailed
        case choiceNotSaved, lookupStalled
        var text: String {
            switch self {
            case .pending: S.capturePending()
            case .noSource: S.captureNoSource()
            case .soundSystemStopped: S.captureSoundSystem()
            case .noSourceAtResume: S.captureNoSourceResume()
            case .saveFailed: S.captureSaveFailed()
            case .rollbackFailed: S.captureRollbackFailed()
            case .recoveryFailed: S.captureRecoveryFailed()
            case .microphoneWatchFailed: S.captureMicrophoneWatchFailed()
            case .choiceNotSaved: S.captureChoiceNotSaved()
            case .lookupStalled: S.captureLookupStalled()
            }
        }
    }
    private(set) var notice: Notice?
    var message: String { notice?.text ?? "" }
    private(set) var snapshots: [SourceSnapshot] = []
    private(set) var lastID: String?
    private(set) var pending: [ResumeCandidate] = []
    private var note: StoredNote?
    private var session: CaptureSession?
    private var incompleteSessions: [CaptureSession] = []
    /// A pause the user asked for, which a wake never resumes.
    private var explicitlyPaused = false
    private var stopTick: UInt64?
    /// The wall clock at the Stop taken for this recording, read with its instant (R13); nil until one is taken and once it
    /// ends. From then Stop and Pause do nothing more, so the controls show them dimmed and the elapsed time stopped there,
    /// while it waits for its devices to open or stops (R36, R40).
    private(set) var stopMs: Int64?
    var stopAsked: Bool { stopMs != nil }
    /// Whether Pause and Resume do nothing now: while the devices open and once a Stop is taken (R36, R40). At idle nothing is
    /// held, as no recording shows.
    var pauseHeld: Bool { state == .starting || stopAsked }
    private(set) var generation = ""
    private var sequence = 0
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "recording")
    let store: NoteStore
    let config: CaptureConfig
    let name: String
    /// Told of each capture transition; it only schedules work, so Record and Stop never wait for a model.
    var transcription: TranscriptionCoordinator?
    /// Which notes keep their audio after the launch sweep, the one a change of the audio Settings starts, or a Delete audio.
    var retentionChanged: ([AudioAvailability]) -> Void = { _ in }
    /// The sweep's budget and the start before which a ready note's audio goes (recording R31, R43), read at each sweep;
    /// `audioRetentionBytes` alone unless the app sets it from Settings (`connectRetention`).
    @ObservationIgnored var retentionLimits: @MainActor () -> (budget: Int64, before: Int64?)
    var allowed: () -> Set<CaptureSource> = { [] }
    /// The chosen microphone and whether the call's sound is recorded (recording R41), read at each Record and handed to
    /// the running recording by `choicesChanged()`.
    var preferredMicrophone: () -> String? = { nil }
    var recordsCallSound: () -> Bool = { true }
    private func recorded(_ sources: Set<CaptureSource>) -> Set<CaptureSource> { recordsCallSound() ? sources : sources.subtracting([.system]) }
    /// Each change of what the recording may open is numbered: the session drops one older than one it already
    /// applied, so a slow change never brings back a source turned off meanwhile.
    private var sourcesRevision = 0
    private func nextRevision() -> Int { sourcesRevision += 1; return sourcesRevision }
    /// The newest request to watch a chosen microphone: only its answer sets or clears the watching notice.
    private var watchRequest = 0
    // Injectable boundaries let tests hold a successful close or a store reply, without desktop input.
    var configure: @Sendable (CaptureSession) async -> Void = { _ in }
    var persistStatus: @Sendable (CaptureSnapshot) async throws -> StoredNote?
    // The device side of Pause and Resume, which tests hold to put a command's arrival at the session out of order.
    var pauseSession: @Sendable (CaptureSession, UInt64) async throws -> Void = { try await $0.pause(at: $1) }
    var resumeSession: @Sendable (CaptureSession) async throws -> Bool = { try await $0.resume() }
    var snapshotSession: @Sendable (CaptureSession) async throws -> [SourceSnapshot] = { try await $0.snapshot() }
    /// The devices' start, which tests hold to click Stop while it runs.
    var startSession: @Sendable (CaptureSession) async -> Bool = { await $0.start() }
    init(store: NoteStore, config: CaptureConfig, name: String) {
        self.store = store; self.config = config; self.name = name
        retentionLimits = { [budget = config.audioRetentionBytes] in (budget, nil) }
        persistStatus = { value in
            try await store.captureStatus(value.recordingID, generation: value.generation,
                sequence: value.sequence, sources: value.sources.map(\.info))
        }
    }
    func launch() async throws {
        let unfinished = await launchOwes?() ?? []
        let recovery = try await store.recover(length: { try recordedSampleCount($0) }, reconcile: { try reconcileRecordedWav($0, samples: $1) })
        pending = recovery.pending
        await launchCopies?(recovery.recovered, unfinished)
        let limits = retentionLimits()
        let retention = await store.availability(after: try await store.sweep(budget: limits.budget, before: limits.before))
        let codes = Set((recovery.failures + retention.failures).map(\.code)).sorted()
        for code in codes { log.error("\(code, privacy: .public)") }
        if !codes.isEmpty { notice = .recoveryFailed }
        retentionChanged(retention.availability)
        transcription?.recovered(pending)
    }
    /// The sweep a change of the audio Settings starts, once it is saved (recording R43): only ready notes' audio goes, never
    /// a note that records or is transcribed, and a deletion that fails is logged and its audio stays.
    func sweepAudio() async {
        let limits = retentionLimits()
        do {
            let result = try await store.sweepAvailability(budget: limits.budget, before: limits.before)
            for code in Set(result.failures.map(\.code)).sorted() { log.error("\(code, privacy: .public)") }
            retentionChanged(result.availability)
        } catch { log.error("retention-failed") }
    }
    /// `draft` is the open draft note Record attaches to (note R16); nil makes a new note, titled after `meeting` when
    /// detection starts it (detection R5). `event` is the calendar meeting a Record of a meeting names (calendar R10); the
    /// meeting taken names the note in place of the app or the time; `goesOn`, the next call's note going on from the last one,
    /// takes only that call's own meeting (detection R5).
    func record(into draft: String? = nil, meeting: String? = nil, event: String? = nil, goesOn: Bool = false) {
        guard state == .idle else { stopOrRecordAsked?(); return }
        let clock = CaptureClock(), startMs = nowMs(), token = UUID().uuidString
        generation = token; sequence = 0; note = nil; snapshots = []; attached = nil; pendingPauses = []; pausedOnce = false; stopsAtCallEnd = nil
        heard = nil; pausedAt = 0
        state = .starting; notice = nil; stopTick = nil; explicitlyPaused = false
        // Its links matter only to the choice, so the invitation's text is not kept beyond it (calendar R10).
        let chosen = (goesOn ? meeting.flatMap { takeCallEvent($0, startMs, took) } : takeEvent(event, meeting, startMs))?.withoutLinks
        took = chosen.map { ($0.id, meeting) }
        taken = chosen.map { (token, $0) }
        willStart?()
        transcription?.captureRequested()
        Task { await begin(clock: clock, startMs: startMs, token: token, draft: draft, meeting: meeting, event: chosen) }
    }
    private func current(_ token: String, id: String? = nil) -> Bool {
        generation == token && (id == nil || note?.header.id == id)
    }
    private func begin(clock: CaptureClock, startMs: Int64, token: String, draft: String?, meeting: String?, event: CalendarEvent?) async {
        defer { didFinishStarting?() }
        do {
            for capture in incompleteSessions {
                _ = try? await stopCapture(capture, at: clock.origin)
            }
            guard current(token) else { return }
            let date = Date(timeIntervalSince1970: Double(startMs) / 1000)
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            let local = formatter.string(from: date)
            // "Zoom · 11-16 14:05": the meeting's app and the local start time without the year.
            let given = meeting.map { S.notesTitleApp($0, String(local.dropFirst(5))) } ?? S.captureTitle(local)
            // The calendar meeting's title, cut to the Mac's limit; one the note's header still cannot hold gives way to `given`,
            // so the call is recorded all the same (calendar R10).
            recordingTitle = event?.title ?? given
            // Summary R27: whether the title proposed is Record's own `given`, the fallback from a meeting's too long included.
            var own = event == nil
            func titled<Note>(_ save: () async throws -> Note) async throws -> Note {
                do { return try await save() } catch NoteFileError.tooLarge where recordingTitle != given {
                    recordingTitle = given; own = true
                    return try await save()
                }
            }
            let saved: StoredNote
            if let draft {
                let existing = try await store.load(draft)
                guard current(token) else { return }
                attached = existing.header
                saved = try await titled {
                    try await store.attachCapture(draft, startMs: startMs, startLocal: local, title: recordingTitle, untitled: S.noteNew(), generation: token, ownTitle: own)
                }
            } else {
                let created = try await titled { try await store.create(startMs: startMs, title: recordingTitle, startLocal: local, ownTitle: own) }
                guard current(token) else { return }
                saved = try await store.beginCapture(created.header.id, generation: token)
            }
            guard current(token) else { return }
            note = saved; lastID = saved.header.id; noteChanged(saved)
            let id = saved.header.id, folder = try store.folder(id), config = config, name = name, permitted = recorded(allowed()), store = store
            let heardRms = heardRms ?? .infinity
            let capture = try await Task.detached(priority: .userInitiated) {
                try CaptureSession(folder: folder, clock: clock, config: config, name: name,
                    recordingID: id, generation: token, permitted: permitted, heardRms: heardRms,
                    participating: { source in try await store.participate(id, generation: token, source: source) }) { value in
                        await self.statusChanged(value)
                    }
            }.value
            guard current(token, id: id) else { _ = try? await stopCapture(capture, at: mach_continuous_time()); return }
            await configure(capture)
            guard current(token, id: id) else { _ = try? await stopCapture(capture, at: mach_continuous_time()); return }
            session = capture
            if let tick = stopTick { await finish(at: tick); return }
            // A permission update while session was nil reached no session; later ones reach this one.
            let latest = recorded(allowed())
            if latest != permitted { await capture.setPermissions(latest, revision: nextRevision()) }
            // Not started yet: the device list is watched from the start, whose failure fails it as any listener's does.
            try await capture.setPreferredMicrophone(uid: preferredMicrophone(), revision: nextRevision())
            let opened = await startSession(capture)
            guard current(token, id: id), session === capture, state != .stopping else { return }
            guard opened else {
                let result = try await stopCapture(capture, at: stopTick ?? mach_continuous_time())
                guard current(token, id: id), state != .stopping else { return }
                // No source delivered sound, though one may have enrolled and then failed to start: Record failed (R25).
                var undone = true
                if result.sources.contains(where: \.info.received) {
                    noteChanged(try await store.update(id) { $0.header.status = .failed; $0.body.error = NoteFailure(code: "audio-unreadable") })
                    commitMeeting(token, id)
                } else { undone = await rollBack(id) }
                let reason = await noSourceNotice(capture)
                guard current(token, id: id), state != .stopping else { return }
                session = nil; note = nil; lastID = nil; state = .idle; notice = undone ? reason : .rollbackFailed; return
            }
            if let tick = stopTick { await finish(at: tick) } else {
                state = .recording
                transcription?.captureStarted(id: id, generation: token, read: { source in
                    let value = try await capture.live(source)
                    return TranscriptionSlice(start: value.start, samples: value.samples)
                })
            }
        } catch {
            guard current(token) else { return }
            if let session { _ = try? await stopCapture(session, at: stopTick ?? mach_continuous_time()) }
            guard current(token) else { return }
            var text = Notice.saveFailed
            // A start that failed before any source enrolled is undone, as when no source opens (R25).
            if let id = note?.header.id, (try? await store.load(id))?.header.recorded.isEmpty == true, current(token) {
                if await rollBack(id) { note = nil; lastID = nil } else { text = .rollbackFailed }
                guard current(token) else { return }
            }
            session = nil; state = .idle; notice = text
        }
    }
    func statusChanged(_ value: CaptureSnapshot) async {
        guard current(value.generation, id: value.recordingID), state == .starting || state == .recording,
              value.sequence > sequence else { return }
        sequence = value.sequence; heard = value
        if value.sources.contains(where: \.info.received) { commitMeeting(value.generation, value.recordingID) }
        // The sources' saved infos rarely change after the first seconds: a status that changes none is not saved again.
        if value.sources.map(\.info) != note?.header.sources {
            do {
                // Store validates the same identity/sequence on its serial owner before writing.
                let updated = try await persistStatus(value)
                guard current(value.generation, id: value.recordingID), value.sequence == sequence,
                      state == .starting || state == .recording, let updated else { return }
                note = updated; noteChanged(updated)
            } catch {
                guard current(value.generation, id: value.recordingID), value.sequence == sequence,
                      state == .starting || state == .recording else { return }
                notice = .saveFailed; return
            }
        }
        snapshots = value.sources
        if value.lookupStalled { notice = .lookupStalled } else if notice == .lookupStalled { notice = nil }
    }
    func stop() {
        let tick = mach_continuous_time(), ms = nowMs() // spec: recording R13: before any wait
        stopOrRecordAsked?()
        guard state == .starting || state == .recording else { return }
        stopsAtCallEnd = nil // the user's Stop, also over a stop at the call's end still pending
        transcription?.stopAccepting()
        stopTick = tick; stopMs = ms
        if session != nil { state = .stopping; Task { await finish(at: tick) } }
    }
    /// Detection R5: the stop at a call's end, for the recording `id` only, while it starts or records, is not paused now and
    /// never was, and no Stop is under way or pending; it stops as Stop does, marked so its note keeps why (note R25).
    func stopAtCallEnd(id: String) {
        guard id == generation, state == .starting || state == .recording, !paused, !pausedOnce, stopTick == nil else { return }
        stop()
        stopsAtCallEnd = generation; stopsQuiet = false
    }
    /// Recording R34: the stop after a long quiet, for the recording `id` only, while it records, is not paused now, though it may
    /// have been, and no Stop is under way or pending; it stops as Stop does, marked so its note keeps why (note R25).
    func stopAfterQuiet(id: String) {
        guard id == generation, state == .recording, !paused, stopTick == nil else { return }
        stop()
        stopsAtCallEnd = generation; stopsQuiet = true
    }
    /// Detection R5, R34: what this recording heard, from its newest snapshot, measured to that snapshot's moment, the quiet
    /// counting again from its last Pause and told only while it records, not paused; nothing before `heardRms` is given or a
    /// snapshot came.
    func quiet() -> RecordingQuiet {
        guard heardRms != nil, let last = heard else { return RecordingQuiet() }
        let sources = Dictionary(last.sources.map { ($0.info.kind, $0) }, uniquingKeysWith: { first, _ in first })
        var told = RecordingQuiet(heardMs: sources[.system]?.heardMs ?? 0)
        guard state == .recording, !paused, let session else { return told }
        func ms(_ samples: Int) -> Int { samples * 1000 / sampleRate }
        let at = ms(last.at)
        told.ageMs = max(0, ms(session.clock.position(mach_continuous_time())) - at)
        // Up to where a source vouches: the snapshot's moment while it is connected and sends, else its last packet's end once that
        // is older than `monitorIntervalMs`, as no packets is no quiet; nothing while it is not connected or missing.
        func vouched(_ kind: CaptureSource) -> Int? {
            guard let source = sources[kind], source.connected else { return nil }
            let received = ms(source.receivedAt)
            return at - received > config.monitorIntervalMs ? received : at
        }
        // The quiet of `kinds`, each vouching, from the newest moment any of `over` was heard or could not be vouched for.
        func quiet(_ kinds: [CaptureSource], over: [CaptureSource]) -> Int? {
            var clock = QuietClock(), to = at
            clock.restart(ms(pausedAt))
            for kind in over { if let source = sources[kind] { clock.spoke(ms(source.heardAt)); clock.restart(ms(source.unvouchedAt)) } }
            for kind in kinds { guard let vouched = vouched(kind) else { return nil }; to = min(to, vouched) }
            return clock.quietMs(to)
        }
        let callSound = recorded(allowed()).contains(.system)
        // A wait counts each source from its newest moment, also one gone, sending nothing or turned off, so it never ends at once
        // and never holds for ever; only a computer's sound that never attached in this recording gives none.
        if sources[.system]?.info.devices.isEmpty == false { told.callSoundMs = quiet([], over: [.system]) }
        told.bothMs = quiet([], over: CaptureSource.allCases) ?? 0
        // A source turned off during the recording is a moment not vouched for, its detach, so it counts in `over` as well.
        told.quietMs = quiet(callSound ? [.microphone, .system] : [.microphone], over: CaptureSource.allCases) ?? 0
        return told
    }
    private func stopCapture(_ capture: CaptureSession, at tick: UInt64, pausedAt pause: UInt64? = nil) async throws -> CaptureResult {
        // Keep the retry owner even if Stop throws or a late open still owns its source lease.
        if !incompleteSessions.contains(where: { $0 === capture }) { incompleteSessions.append(capture) }
        let result = try await Task.detached(priority: .userInitiated) { try await capture.stop(at: tick, pausedAt: pause) }.value
        if result.isComplete { incompleteSessions.removeAll { $0 === capture } }
        return result
    }
    private func finish(at tick: UInt64) async {
        guard let capture = session, let existing = note else { return }
        let token = generation, id = existing.header.id
        state = .stopping
        let samples = max(0, capture.clock.position(tick))
        let end = existing.header.startMs + (Int64(samples) * 1000 + Int64(sampleRate) - 1) / Int64(sampleRate)
        do { noteChanged(try await store.update(id) { $0.header.stopSamples = samples; $0.header.endMs = end }) }
        catch { if current(token, id: id) { notice = .saveFailed } }
        guard current(token, id: id) else { return }
        var stopped: StoredNote?
        do {
            let result = try await stopCapture(capture, at: tick, pausedAt: pendingPauses.first)
            guard current(token, id: id) else { return }
            snapshots = result.sources
            let persisted = try await store.load(id)
            guard current(token, id: id) else { return }
            let recorded = persisted.header.recorded
            // No source delivered sound, though each may have enrolled and attached: nothing was recorded, so Record
            // failed (R25) and the note is a draft again, never a failed recording whose audio is "kept".
            if !result.sources.contains(where: \.info.received) {
                let undone = await rollBack(id)
                let reason = await noSourceNotice(capture)
                guard current(token, id: id) else { return }
                note = nil; lastID = nil; session = nil; state = .idle
                notice = undone ? reason : .rollbackFailed; return
            }
            commitMeeting(token, id)
            // Note R25: why it stopped, once the recording has stopped and before the save that makes it processing or failed, so
            // that save's publication finds it; a failure is logged and holds nothing back.
            if stopsAtCallEnd == token {
                do { try await store.saveStop(id, quiet: stopsQuiet) } catch { log.error("stop-file-failed") }
                guard current(token, id: id) else { return }
            }
            let folder = try store.folder(id)
            let complete = result.isComplete && recorded.allSatisfy { (try? recordedSampleCount(folder.appending(path: $0.file))) == result.samples }
            if complete {
                await owesCopy?(id)
                guard current(token, id: id) else { return }
            }
            let saved = try await store.update(id) { saved in
                saved.header.stopSamples = result.samples; saved.header.endMs = end
                saved.header.sources = result.sources.map(\.info)
                saved.header.status = complete ? .processing : .failed
                if !complete { saved.body.error = NoteFailure(code: "audio-unreadable") }
            }
            guard current(token, id: id) else { return }
            note = saved; lastID = saved.header.id; noteChanged(saved); stopped = saved
            if saved.header.status == .processing {
                let candidate = ResumeCandidate(id: id, endMs: end)
                savedComplete?(saved)
                pending.append(candidate); transcription?.captureFinished(candidate)
            }
            notice = complete ? .pending : .saveFailed
        } catch { if current(token, id: id) { notice = .saveFailed } }
        guard current(token, id: id) else { return }
        let byItself = stopsAtCallEnd == token, why: StopRead = stopsQuiet ? .quiet : .callEnded
        session = nil; state = .idle
        if byItself, let stopped { stoppedByItself?(stopped, why) }
    }
    func permissionsChanged(_ sources: Set<CaptureSource>) {
        guard let session else { return }
        let sources = recorded(sources), revision = nextRevision()
        Task { await session.setPermissions(sources, revision: revision) }
    }
    /// A new choice of microphone or of the call's sound reaches the running recording at once (recording R41).
    func choicesChanged() {
        guard let session else { return }
        let uid = preferredMicrophone(), sources = recorded(allowed()), revision = nextRevision(), token = generation
        watchRequest += 1
        let request = watchRequest
        Task {
            var watched = true
            do { try await session.setPreferredMicrophone(uid: uid, revision: revision) } catch { watched = false }
            await session.setPermissions(sources, revision: revision)
            watchAnswered(watched, request: request, token: token, session: session)
        }
    }
    /// The notice's Retry: the chosen microphone's watching is installed again and the microphone looked for at once.
    func retryMicrophoneWatch() {
        guard let session else { return }
        watchRequest += 1
        let request = watchRequest, token = generation
        Task {
            var watched = true
            do { try await session.rewatchMicrophone() } catch { watched = false }
            watchAnswered(watched, request: request, token: token, session: session)
        }
    }
    private func watchAnswered(_ watched: Bool, request: Int, token: String, session capture: CaptureSession) {
        guard current(token), session === capture, request == watchRequest else { return }
        if !watched { log.error("microphone-watch-failed"); notice = .microphoneWatchFailed }
        else if notice == .microphoneWatchFailed { notice = nil }
    }
    /// A microphone or call-sound choice that could not be saved (recording R41).
    /// "The transcript comes next" is about the note just recorded: it goes once that note is ready or failed, where the
    /// note says the rest.
    /// A Stop that did not finish holds its capture, whose files the next Record finishes; its note stays where it is
    /// until then (note R17).
    func retainsCapture(of id: String) -> Bool { incompleteSessions.contains { $0.recordingID == id } }
    func transcriptSettled(_ id: String) { if notice == .pending, lastID == id, state == .idle { notice = nil } }
    func choiceNotSaved() { notice = .choiceNotSaved }
    func choiceSaved() { if notice == .choiceNotSaved { notice = nil } }
    func willSleep() { transcription?.capturePaused(true); if let session { Task { await session.willSleep() } } }
    func didWake() {
        guard let session else { return }
        let token = generation
        Task {
            do {
                try await session.didWake()
                if current(token), self.session === session, !explicitlyPaused { transcription?.capturePaused(false) }
            }
            catch { if current(token), self.session === session { notice = .saveFailed } }
        }
    }
    /// Why no source opened, in one plain sentence (R25): the Mac's sound system refusing to run
    /// (`kAudioHardwareNotRunningError`, 'stop'), or simply none. The status goes only to the log.
    private func noSourceNotice(_ capture: CaptureSession) async -> Notice {
        guard let status = await capture.openFailure else { return .noSource }
        log.error("source-open-failed \(status, privacy: .public)")
        return status == kAudioHardwareNotRunningError ? .soundSystemStopped : .noSource
    }
    /// Undoes a start in which no source delivered sound (recording R25): a draft Record attached to becomes that draft
    /// again, and a note Record made becomes a new draft (note R16), never removed, so My notes typed meanwhile always have
    /// a note to save into; either is published. A failed rollback is logged and returns false.
    private func rollBack(_ id: String) async -> Bool {
        do {
            if let draft = attached, draft.id == id { noteChanged(try await store.revertUnstarted(id, to: draft, recordingTitle: recordingTitle)) }
            else { noteChanged(try await store.draftUnstarted(id, title: S.noteNew(), recordingTitle: recordingTitle)) }
            return true
        } catch { log.error("rollback-failed"); return false }
    }
    /// People R4: the meeting the recording of generation `token` took fills note `id`'s meeting file, once, when sound was
    /// received; a start undone never calls it.
    private func commitMeeting(_ token: String, _ id: String) {
        guard generation == token, let take = taken, take.token == token else { return }
        taken = nil
        tookEvent(id, take.event)
    }
    private func command(_ body: @escaping @MainActor () async -> Void) {
        let previous = commands
        commands = Task { await previous?.value; await body() }
    }
    /// Pause wins over a Resume asked for before it: the state changes at once and the live worker is told; the devices
    /// close once the commands before it have run, and the audio ends at the click. Each device operation runs once.
    func pause() {
        let tick = mach_continuous_time() // spec: recording R36: the Pause's instant, before any wait
        guard state == .recording, pauseState != .paused, let capture = session else { return }
        pauseState = .paused; explicitlyPaused = true; pausedOnce = true; transcription?.capturePaused(true); pendingPauses.append(tick)
        pausedAt = capture.clock.position(tick)
        pauseOperation += 1
        let token = generation, pauseSession = pauseSession
        command { [self] in
            guard current(token), session === capture, state == .recording else { return }
            // A failed cut is the session's to retry before any reopen and at Stop; the window says it failed.
            do { try await pauseSession(capture, tick) }
            catch { if current(token), session === capture { notice = .saveFailed } }
            pendingPauses.removeAll { $0 == tick }
        }
    }
    func resume() {
        guard state == .recording, pauseState == .paused, let capture = session else { return }
        pauseState = .resuming
        pauseOperation += 1
        let token = generation, operation = pauseOperation, resumeSession = resumeSession
        command { [self] in
            // A Pause or Resume asked for after this one leaves the devices to it.
            guard current(token), session === capture, state == .recording, operation == pauseOperation else { return }
            var reopened = false, failed = false
            do { reopened = try await resumeSession(capture) } catch { failed = true }
            // An overtaken Resume (a later Pause or Resume) changes nothing, not even the message.
            guard current(token), session === capture, state == .recording, operation == pauseOperation, pauseState == .resuming else { return }
            if failed { notice = .saveFailed } else if !reopened { notice = .noSourceAtResume }
            if reopened { pauseState = .running; explicitlyPaused = false; transcription?.capturePaused(false) } else { pauseState = .paused }
        }
    }
    /// Each source's level and state, read only when asked (the island while it shows); nothing is cached here. A
    /// failed read throws, so it never looks like a recording without sources; with no recording there is none.
    func readLevels() async throws -> [SourceSnapshot] {
        guard let session else { return [] }
        return try await snapshotSession(session)
    }
    func pauseForCheck() async { pause(); await commands?.value }
    func resumeForCheck() async throws { resume(); await commands?.value }
}
