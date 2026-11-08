// The system stage's measured paths over the production services (docs/development/hardware-tests.md#mac-transcription-bench):
// a stopped note's run after Stop on two WAVs, the live worker on a file or on capture, and the two-hour open. The
// summaries hold numbers, sources and stages only, never call text or paths.
import Foundation
import Synchronization
import Darwin
import DeliaCore
import DeliaAudio
import DeliaSpeech
import DeliaStore
import DeliaNotes

public enum MetricError: Error { case invalid }
/// Nearest-rank percentiles of finite, nonnegative values; no values give no distribution.
public struct Distribution: Codable, Equatable, Sendable {
    public let count: Int, p50: Double, p95: Double, maximum: Double
    public init(_ values: [Double]) throws {
        guard !values.isEmpty, values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw MetricError.invalid }
        let s = values.sorted(); count = s.count; p50 = s[Int(ceil(Double(count) * 0.5)) - 1]
        p95 = s[Int(ceil(Double(count) * 0.95)) - 1]; maximum = s.last!
    }
}
/// A live word's first publication. Its text is kept for scoring against a reference and never encoded.
public struct WordPublication: Encodable, Sendable {
    public let source: String, id: Int, text: String, start: Double, end: Double, published: Double
    enum CodingKeys: String, CodingKey { case source, id, start, end, published }
}
/// Each live word's first publication; a word's latency runs from its end on the recording to that publication.
public actor LiveTrace {
    private var seen: [CaptureSource: Set<Int>] = [:], rows: [WordPublication] = []
    private var gaps = 0, blankSamples = 0
    public init() {}
    public func observe(_ source: CaptureSource, _ words: [LiveWord], at: Double) {
        for item in words where !(seen[source] ?? []).contains(item.id) {
            seen[source, default: []].insert(item.id)
            rows.append(WordPublication(source: source.rawValue, id: item.id, text: item.word.text, start: item.word.start, end: item.word.end, published: at))
        }
    }
    public func gap(_ samples: Int) { gaps += samples }
    public func blank(_ samples: Int) { blankSamples += samples }
    /// Both sources' latencies; a dropped sample or a source without words is no measurement.
    var words: [WordPublication] { rows }
    public func report() throws -> LiveReport {
        guard gaps == 0 else { throw MetricError.invalid }
        let summaries = try CaptureSource.allCases.map { source in
            let values = rows.filter { $0.source == source.rawValue }.map { max(0, $0.published - $0.end) }
            return try SourceLatency(source: source.rawValue, latency: Distribution(values))
        }
        return LiveReport(words: rows, sources: summaries, droppedSamples: gaps, unrecoveredBlankSamples: blankSamples)
    }
}
public struct SourceLatency: Codable, Sendable { public let source: String, latency: Distribution }
public struct LiveReport: Encodable, Sendable {
    public let words: [WordPublication], sources: [SourceLatency], droppedSamples: Int, unrecoveredBlankSamples: Int
    public init(words: [WordPublication], sources: [SourceLatency], droppedSamples: Int, unrecoveredBlankSamples: Int = 0) {
        self.words = words; self.sources = sources; self.droppedSamples = droppedSamples; self.unrecoveredBlankSamples = unrecoveredBlankSamples
    }
}
/// Both sources' per-word p95 at most `maximumSeconds`.
public func requireLiveLatency(_ report: LiveReport, maximumSeconds: Double) throws {
    guard maximumSeconds.isFinite, maximumSeconds > 0, report.sources.count == 2,
          Set(report.sources.map(\.source)) == Set(CaptureSource.allCases.map(\.rawValue)),
          report.sources.allSatisfy({ $0.latency.p95 <= maximumSeconds }) else { throw MetricError.invalid }
}
/// A reference word on its own file's timeline, as `shared/fixtures/speech/*.words.json` holds them.
struct ReferenceWord: Codable, Sendable { let text: String, startMs: Int, endMs: Int }
struct ReferenceWords: Decodable { let words: [ReferenceWord] }
/// One source's reference words: how many a publication matched, and the 95th percentile of their latencies with
/// every unmatched word counted as never published, nil when that percentile falls on an omission.
struct ReferenceScore: Codable, Sendable {
    let source: String, referenceWords: Int, matched: Int, unmatched: Int, coverage: Double
    let latency: Distribution?, p95WithOmissions: Double?
}
/// Each reference word, moved onto the recording by `lead`, takes the first unmatched publication of the same
/// normalized text starting within `window` seconds of it; its latency runs from its end to that publication.
func scoreReference(_ truth: [ReferenceWord], published: [WordPublication], source: CaptureSource, lead: Double, window: Double) -> ReferenceScore {
    var latency: [Int: Double] = [:]
    for word in published.filter({ $0.source == source.rawValue }).sorted(by: { $0.published < $1.published }) {
        let text = normalizedWords(word.text).joined()
        let candidates = truth.indices.filter {
            latency[$0] == nil && normalizedWords(truth[$0].text).joined() == text && abs(Double(truth[$0].startMs) / 1000 + lead - word.start) <= window
        }
        if let best = candidates.min(by: { abs(Double(truth[$0].startMs) / 1000 + lead - word.start) < abs(Double(truth[$1].startMs) / 1000 + lead - word.start) }) {
            latency[best] = max(0, word.published - (Double(truth[best].endMs) / 1000 + lead))
        }
    }
    let values = latency.values.sorted(), all = values + Array(repeating: Double.infinity, count: truth.count - values.count)
    let rank = truth.isEmpty ? nil : all[Int(ceil(Double(all.count) * 0.95)) - 1]
    return ReferenceScore(source: source.rawValue, referenceWords: truth.count, matched: values.count, unmatched: truth.count - values.count,
        coverage: truth.isEmpty ? 0 : Double(values.count) / Double(truth.count), latency: try? Distribution(values),
        p95WithOmissions: rank.flatMap { $0.isFinite ? $0 : nil })
}
/// Both sources scored, each with its 95th percentile, omissions included, at most `maximumSeconds`.
func requireReferenceLatency(_ scores: [ReferenceScore], maximumSeconds: Double) throws {
    guard Set(scores.map(\.source)) == Set(CaptureSource.allCases.map(\.rawValue)), scores.count == 2,
          scores.allSatisfy({ ($0.p95WithOmissions ?? .infinity) <= maximumSeconds }) else { throw MetricError.invalid }
}
/// Live lines saved through the store as the coordinator saves them, then shown by the selected transcript model; a
/// refused save or an update the model does not show is no publication.
@MainActor final class LiveDelivery {
    let store: NoteStore, id: String, generation: String, model = TranscriptModel()
    private var sequence = 0
    init(store: NoteStore, note: StoredNote, generation: String) {
        self.store = store; id = note.header.id; self.generation = generation; model.select(note)
    }
    func publish(_ source: CaptureSource, _ lines: [NoteLine]) async throws {
        sequence += 1
        guard let stamp = model.stamp(id, count: 3),
              let note = try await store.replaceLive(id, captureGeneration: generation, languageRevision: 0, sequence: sequence, source: source,
                  lines: lines, speakers: liveSpeakers(me: "me", others: "others")),
              model.apply(note, stamp: stamp, wasAtBottom: true, anchor: nil), lines.allSatisfy({ model.lines.contains($0) })
        else { throw MetricError.invalid }
    }
}
/// A note recording under `generation`, for live publications.
func recordingNote(_ store: NoteStore, generation: String) async throws -> StoredNote {
    let note = try await store.create(startMs: nowMs(), title: "", startLocal: "")
    return try await store.beginCapture(note.header.id, generation: generation)
}
/// One run's progress, each event newer than the last, and its ready save.
public actor RunTrace {
    private var token: RunToken?, sequence = 0, events: [RunProgress] = [], ready: StoredNote?, invalid = false
    public init() {}
    public func bind(_ value: RunToken) { token = value; sequence = 0; events = []; ready = nil; invalid = false }
    public func progress(_ event: RunProgress) throws {
        guard event.token == token, event.sequence > sequence, event.completed >= 0, event.total >= event.completed else {
            invalid = true; throw MetricError.invalid
        }
        sequence = event.sequence; events.append(event)
    }
    public func saved(_ note: StoredNote) { if note.header.runGeneration == token?.generation { ready = note } }
    var count: Int { events.count }
    public func result() throws -> StoredNote {
        guard !invalid, let ready, ready.header.status == .ready, !events.isEmpty else { throw MetricError.invalid }
        return ready
    }
}
/// Continuous-clock marks of one measured run and every decode's start, end and priority.
final class Timeline: Sendable {
    struct Decode: Sendable { let start: Double, end: Double, priority: Priority }
    private let state = Mutex((marks: [(String, Double)](), decodes: [Decode]()))
    func mark(_ name: String, at time: Double = now()) { state.withLock { $0.marks.append((name, time)) } }
    func decoded(_ value: Decode) { state.withLock { $0.decodes.append(value) } }
    func reset() { state.withLock { $0 = ([], []) } }
    var decodes: [Decode] { state.withLock { $0.decodes } }
    /// Each name of `order` marked exactly once, finite and in that order.
    func milestones(_ order: [String]) throws -> [String: Double] {
        let marks = state.withLock { $0.marks }
        var out: [String: Double] = [:]
        for name in order {
            let hits = marks.filter { $0.0 == name }
            guard hits.count == 1, hits[0].1.isFinite else { throw MetricError.invalid }
            out[name] = hits[0].1
        }
        guard zip(order, order.dropFirst()).allSatisfy({ out[$0]! <= out[$1]! }) else { throw MetricError.invalid }
        return out
    }
}
/// The engine as the pool holds it, timing each decode and the moment the pool lets it go.
private final class MeasuredEngine: SpeechEngine, Sendable {
    let base: any SpeechEngine, timeline: Timeline
    init(_ base: any SpeechEngine, _ timeline: Timeline) { self.base = base; self.timeline = timeline }
    deinit { timeline.mark("asr-release") }
    var chunkPlan: ChunkPlan { base.chunkPlan }
    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        let seen = priority(), start = now(), words = await base.decode(samples, at: offset)
        timeline.decoded(.init(start: start, end: now(), priority: seen)); return words
    }
}
/// `work` in a detached utility task that nothing awaits, as the final queue runs a note, so no caller raises its
/// priority; cancelling the caller cancels it.
func unescalated<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let state = Mutex<(task: Task<Void, Never>?, cancelled: Bool)>((nil, false))
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            let task = Task.detached(priority: .utility) {
                do { continuation.resume(returning: try await work()) } catch { continuation.resume(throwing: error) }
            }
            state.withLock { $0.task = task; if $0.cancelled { task.cancel() } }
        }
    } onCancel: { state.withLock { $0.cancelled = true; $0.task?.cancel() } }
}
struct FileRunResult: Sendable {
    let note: StoredNote, markers: [String: Double], decodes: Int, priorities: [Priority], progressEvents: Int, sweepFailure: String?
}
/// A capture measurement's Stop or cleanup that failed, with the failure it followed: never discarded.
struct CaptureCleanupFailure: Error { let code: String; let original: (any Error)? }
/// The error a failed capture measurement ends with, once `stop` has run: the original when the capture closed
/// completely, else a cleanup failure carrying it.
func cleanupCapture(after original: any Error, stop: () async throws -> CaptureResult) async -> any Error {
    do { return try await stop().isComplete ? original : CaptureCleanupFailure(code: "capture-incomplete", original: original) }
    catch { return CaptureCleanupFailure(code: "capture-stop-failed", original: original) }
}
/// A file-run's stages, in order; Stop-to-ready ends at `ready-save` and the sweep is reported apart.
let fileRunMilestones = ["admitted", "asr-release", "diarizer-start", "diarizer-end", "ready-save", "sweep-end"]
public struct SystemHarness: Sendable {
    public let store: NoteStore, pool: DecoderPool, parameters: RunParameters, budget: Int64
    public let diarize: @Sendable (URL, Int, @Sendable (Int, Int) async -> Void) async throws -> [VoiceTurn]
    let timeline = Timeline(), activity: ActivityHooks?
    /// `factory` loads the run's engine; the pool times its decodes and its release.
    init(store: NoteStore, parameters: RunParameters, budget: Int64, activity: ActivityHooks? = nil,
         factory: @escaping @Sendable (String) throws -> any SpeechEngine,
         diarize: @escaping @Sendable (URL, Int, @Sendable (Int, Int) async -> Void) async throws -> [VoiceTurn]) {
        let timeline = timeline
        self.store = store; self.parameters = parameters; self.budget = budget; self.activity = activity; self.diarize = diarize
        pool = DecoderPool(plans: [parameters.engineKey: parameters.chunkPlan], factory: { MeasuredEngine(try factory($0), timeline) })
    }
    /// A new isolated note with both complete, equal WAVs, run after Stop by the production runner at utility, ready only
    /// once durably saved, its stages in order and every model and activity let go.
    func fileRun(microphone: URL, system: URL) async throws -> FileRunResult {
        let total = try strictWavSamples(microphone)
        guard try strictWavSamples(system) == total else { throw MetricError.invalid }
        timeline.reset()
        var note = try await store.create(startMs: nowMs(), title: "", startLocal: "")
        let folder = try store.folder(note.header.id)
        try FileManager.default.copyItem(at: microphone, to: folder.appending(path: CaptureSource.microphone.file))
        try FileManager.default.copyItem(at: system, to: folder.appending(path: CaptureSource.system.file))
        note.header.recorded = CaptureSource.allCases; note.header.stopSamples = total
        note.header.endMs = note.header.startMs + Int64(ceil(seconds(total) * 1000)); note.header.status = .processing
        try await store.save(note)
        let trace = RunTrace(), timeline = timeline, store = store, budget = budget, diarize = diarize
        let io = RunIO(length: { try recordedSampleCount($0) }, read: { try readWav($0, offset: $1, count: $2) },
            diarize: { url, total, progress in
                timeline.mark("diarizer-start"); let turns = try await diarize(url, total, progress); timeline.mark("diarizer-end"); return turns
            },
            sweep: { defer { timeline.mark("sweep-end") }; return try await store.sweepAvailability(budget: budget) },
            publish: { note in if note.header.status == .ready { timeline.mark("ready-save") }; await trace.saved(note) },
            started: { token in timeline.mark("admitted"); await trace.bind(token) },
            progress: { try? await trace.progress($0) })
        let id = note.header.id, pool = pool, parameters = parameters, activity = activity
        let sweepFailure = try await unescalated {
            try await NoteRunner(store: store, pool: pool).run(id: id, purpose: .stopped, parameters: parameters, io: io, activity: activity)
        }
        let result = try await trace.result()
        guard try await store.load(id) == result, await pool.admission.occupancy().isEmpty else { throw MetricError.invalid }
        let markers = try timeline.milestones(fileRunMilestones), decodes = timeline.decodes
        guard let first = decodes.map(\.start).min(), first >= markers["admitted"]!,
              decodes.allSatisfy({ $0.end <= markers["asr-release"]! }) else { throw MetricError.invalid }
        try requirePriority(decodes.map(\.priority), .utility)
        return FileRunResult(note: result, markers: markers, decodes: decodes.count, priorities: decodes.map(\.priority),
            progressEvents: await trace.count, sweepFailure: sweepFailure)
    }
    /// A file fed in real time as capture's live tail would hold it, through the production live worker.
    func liveFile(microphone: URL, system: URL, config: LiveParameters, clock: LiveClock = .continuous(), trace: LiveTrace = LiveTrace()) async throws -> LiveReport {
        let total = try strictWavSamples(microphone)
        guard try strictWavSamples(system) == total else { throw MetricError.invalid }
        let progress = LiveProgress(), delivery = await LiveDelivery(store: store, note: try await recordingNote(store, generation: "live-file"), generation: "live-file")
        let inputs = LiveInputs(read: { source in
            let end = min(total, samples(clock.now())), start = max(0, end - samples(config.keepSeconds))
            return TranscriptionSlice(start: start, samples: try readWav(source == .microphone ? microphone : system, offset: start, count: end - start))
        }, current: { clock.now() < seconds(total) }, publish: { try await delivery.publish($0, $1) }, gap: { _, n in await trace.gap(n) },
            observed: { source, words, time in await trace.observe(source, words, at: time) }, blank: { _, n in await trace.blank(n) })
        try await runLive(pool: pool, key: parameters.engineKey, sources: CaptureSource.allCases, config: config,
            transcript: parameters.transcript, progress: progress, inputs: inputs, clock: clock)
        let report = try await trace.report()
        try requireLiveLatency(report, maximumSeconds: config.maximumLatencySeconds)
        return report
    }
    /// Capture's real microphone and process tap for `duration` seconds through the production live worker, on the
    /// recording's own clock, then the exact Stop. The caller runs capture's authorization checks first.
    func liveCapture(session: CaptureSession, seconds duration: Double, config: LiveParameters) async throws -> (CaptureResult, LiveReport, [String: Double]) {
        guard duration.isFinite, duration > 0 else { throw MetricError.invalid }
        let origin = session.clock, trace = LiveTrace(), progress = LiveProgress(), timeline = timeline
        let elapsed: @Sendable () -> Double = { seconds(origin.position(mach_continuous_time())) }
        let clock = LiveClock(now: elapsed, sleepUntil: { try await Task.sleep(for: .seconds(max(0, $0 - elapsed()))) })
        let firstSample = Mutex(false), delivery = await LiveDelivery(store: store, note: try await recordingNote(store, generation: "live-capture"), generation: "live-capture")
        timeline.reset(); timeline.mark("record-request")
        let inputs = LiveInputs(read: { source in
            let v = try await session.live(source)
            if v.samples.contains(where: { $0 != 0 }), firstSample.withLock({ let was = $0; $0 = true; return !was }) { timeline.mark("first-sample") }
            return TranscriptionSlice(start: v.start, samples: v.samples)
        }, current: { clock.now() < duration }, publish: { try await delivery.publish($0, $1) }, gap: { _, n in await trace.gap(n) },
            observed: { s, w, t in await trace.observe(s, w, at: t) }, blank: { _, n in await trace.blank(n) })
        let pool = pool, parameters = parameters, live = Mutex<Task<Void, any Error>?>(nil)
        // Every exit stops the session, a failed start included, after the live work has been cancelled and drained.
        do {
            guard await session.start() else { throw MetricError.invalid }
            // As the coordinator runs live work: a userInitiated task, cancelled with its caller.
            let task = Task(priority: .userInitiated) {
                try await runLive(pool: pool, key: parameters.engineKey, sources: CaptureSource.allCases, config: config,
                    transcript: parameters.transcript, progress: progress, inputs: inputs, clock: clock)
            }
            live.withLock { $0 = task }
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            let cutoff = mach_continuous_time(); timeline.mark("stop-cutoff")
            let result = try await session.stop(at: cutoff); timeline.mark("capture-close")
            guard result.isComplete else { throw CaptureCleanupFailure(code: "capture-incomplete", original: nil) }
            let report = try await trace.report()
            try requireLiveLatency(report, maximumSeconds: config.maximumLatencySeconds)
            guard result.samples == origin.position(cutoff) else { throw MetricError.invalid }
            try requirePriority(timeline.decodes.map(\.priority), .userInitiated)
            return (result, report, try timeline.milestones(["record-request", "first-sample", "asr-release", "stop-cutoff", "capture-close"]))
        } catch {
            if let task = live.withLock({ $0 }) { task.cancel(); _ = await task.result }
            throw await cleanupCapture(after: error) { try await session.stop(at: mach_continuous_time()) }
        }
    }
}
/// Task 6's whole-note progress save, `count` times, on a copy of the largest ready note in `prepared`: through a
/// re-transcription run's token, each save loads and writes the whole note. A diagnostic in its own process; the
/// prepared note is untouched.
func progressSaveCost(prepared: URL, work: URL, headerLimit: Int, count: Int) async throws -> [String: Double] {
    guard count > 0 else { throw MetricError.invalid }
    try requireNew(work)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: prepared.appending(path: "notes"), to: work.appending(path: "notes"))
    let store = try NoteStore(dir: DataDir.at(work), headerLimit: headerLimit)
    var largest: StoredNote?
    for item in try await store.list().notes where item.header.status == .ready {
        let note = try await store.load(item.id)
        if note.body.lines.count > (largest?.body.lines.count ?? -1) { largest = note }
    }
    guard let note = largest else { throw MetricError.invalid }
    let (token, _) = try await store.beginRun(note.header.id, generation: UUID().uuidString, purpose: .retranscribe(note.header.language),
        length: { try recordedSampleCount($0) })
    let before = try footprint(), cpu = try cpuSeconds(), start = now()
    for sequence in 1...count { guard try await store.recordProgress(token, sequence: sequence) else { throw MetricError.invalid } }
    let after = try footprint(), bytes = try Data(contentsOf: store.folder(note.header.id).appending(path: "note.json")).count
    return ["saves": Double(count), "wallSeconds": now() - start, "cpuSeconds": try cpuSeconds() - cpu,
            "bytesWritten": Double(after.written - before.written), "noteBytes": Double(bytes), "lines": Double(note.body.lines.count)]
}
struct OpenResult: Codable, Sendable {
    let kind: String, lines: Int, noteBytes: Int, coldSeconds: Double, warmSeconds: [Double]
}
/// Data-to-model opens of every ready note in `prepared` at least `minimumSeconds` long, in this process: the body read
/// and decoded, the selection made observable and the first time anchor found. The first open of each note is the
/// process's first (cold for the process; the OS file cache is not purged), the rest warm.
@MainActor func openPrepared(prepared: URL, headerLimit: Int, minimumSeconds: Double, repeats: Int) async throws -> [OpenResult] {
    guard repeats > 1 else { throw MetricError.invalid }
    let store = try NoteStore(dir: DataDir.at(prepared), headerLimit: headerLimit)
    var out: [OpenResult] = []
    for item in try await store.list().notes.sorted(by: { $0.id < $1.id })
    where item.header.status == .ready && seconds(item.header.stopSamples ?? 0) >= minimumSeconds {
        var times: [Double] = [], lines = 0
        for _ in 0..<repeats {
            let start = now(), read = try await store.load(item.id), model = TranscriptModel(); model.select(read)
            _ = followAction(wasAtBottom: false, anchor: ViewportAnchor(timeMs: Int64(minimumSeconds * 500), offset: 0), lines: model.lines)
            times.append(now() - start); lines = model.lines.count
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: store.folder(item.id).appending(path: "note.json").path)[.size] as? Int) ?? 0
        out.append(OpenResult(kind: item.header.title == denseTitle ? "dense-synthetic" : "transcribed", lines: lines, noteBytes: bytes,
            coldSeconds: times[0], warmSeconds: Array(times.dropFirst())))
    }
    guard !out.isEmpty else { throw MetricError.invalid }
    return out
}
/// The title of the dense synthetic note, so an open can tell it from a transcribed one.
let denseTitle = "dense-synthetic"
