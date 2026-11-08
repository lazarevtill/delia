// Live work against visibility with the production coordinator (docs/specs/recording.md R34, R35): a hidden recording
// against recording alone, catch-up when a view opens on a hidden tail, and Stop while a live load is held. Recordings
// are replayed through capture's own WAV writer and live tail (`CaptureReplay`), or recorded by a real `CaptureSession`.
import Foundation
import CryptoKit
import Synchronization
import Darwin
import DeliaCore
@_spi(Measurement) import DeliaAudio
import DeliaSpeech
import DeliaStore
import DeliaNotes

/// `shared/config/transcription-bench-mac.json`: every duration, count and limit of the system measurements.
struct BenchSettings: Codable, Sendable {
    var recordSeconds: Int, blockSeconds: Double, hiddenSeconds: Int, catchUpPositions: [Int]
    var timeoutSeconds: Double, checkMs: Int, maximumUncertaintyWhPerHour: Double
    var stopAfterSeconds: Double, stopLimitMs: Int, quietSeconds: Int, quietMaximumWakeups: Int, quietMaximumCpuSeconds: Double
    var scaleOpenRepeats: Int, scaleOpenTargetSeconds: Double, regressionAllowance: Double
    var denseLineMs: Int, denseWordsPerLine: Int, densePeople: Int, captureOnsetSeconds: Double, captureOnsetToleranceSeconds: Double
    func validate() throws {
        func finite(_ values: Double...) -> Bool { values.allSatisfy { $0.isFinite && $0 > 0 } }
        guard recordSeconds >= 3600, finite(blockSeconds, timeoutSeconds, maximumUncertaintyWhPerHour, stopAfterSeconds,
                  scaleOpenTargetSeconds, regressionAllowance, quietMaximumCpuSeconds, captureOnsetSeconds, captureOnsetToleranceSeconds), blockSeconds <= 0.1,
              hiddenSeconds > 30, catchUpPositions.count >= 6, catchUpPositions.allSatisfy({ $0 >= hiddenSeconds }),
              checkMs > 0, maximumUncertaintyWhPerHour <= 0.05, stopLimitMs > 0, quietSeconds > 0, quietMaximumWakeups >= 0,
              scaleOpenRepeats > 1, denseLineMs > 0, denseWordsPerLine > 0, densePeople > 0 else { throw MetricError.invalid }
    }
}
final class VisibilityCounters: Sendable {
    struct Value: Sendable { var loads = 0, decodes = 0, successful = 0, reads = 0, wakes = 0 }
    let value = Mutex(Value())
    func reset() { value.withLock { $0 = Value() } }
}
private struct CountedEngine: SpeechEngine {
    let base: any SpeechEngine, counters: VisibilityCounters
    var chunkPlan: ChunkPlan { base.chunkPlan }
    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        counters.value.withLock { $0.decodes += 1 }
        let result = await base.decode(samples, at: offset)
        if let result, !result.isEmpty { counters.value.withLock { $0.successful += 1 } }
        return result
    }
}
struct HiddenReport: Codable {
    let arm: String, modelReady: Bool, recordSeconds: Double, wallSeconds: Double, cpuSeconds: Double, realtime: Bool
    let setupLoads: Int, setupDecodes: Int, liveLoads: Int, liveDecodes: Int, liveReads: Int, liveTimerWakes: Int, publications: Int
    let samples: [String: Int], wavSHA256: [String: String], tailSeconds: Double, completeWAVs: Bool
}
struct CatchUpTrial: Codable {
    let resident: Bool, position: Int, perSourceSeconds: [String: Double], successfulAtPublication: [String: Int]
    let wakesBeforePublication: [String: Int]
    let loads: Int, decodes: Int, firstLineSeconds: Double, bothSourcesSeconds: Double, latePublications: Int
}
struct CatchUpReport: Codable {
    let trials: [CatchUpTrial], firstLine: Distribution, bothSources: Distribution
    let firstSuccessfulDecodePublishes: Bool, waitedForPause: Bool, coldOrReloaded: Bool, resident: Bool
    let cacheState: String // Reloaded keeps the existing compiled cache; no cold-compilation claim.
}
struct ShortStopReport: Codable {
    let loadHeldAtStop: Bool, cutoffSamples: Int, stopSamples: Int, wavSamples: [String: Int], endMs: Int64
    let stopSeconds: Double, liveLoads: Int, liveDecodes: Int, publications: Int, complete: Bool
    let opened: Bool, finalization: String, cleanupPending: [String], cleanupFailures: Int
}
@MainActor private final class VisibilityObservation {
    var ready = false, failure = false, publications = 0, start: Double?, first: [String: Double] = [:], successful: [String: Int] = [:]
    var wakes: [String: Int] = [:]
    var onBoth: (() -> Void)?
    func receive(_ note: StoredNote, now: Double, counters: VisibilityCounters) {
        publications += 1
        guard let start else { return }
        for source in CaptureSource.allCases where first[source.rawValue] == nil {
            if note.body.lines.contains(where: { $0.id.hasPrefix("live-" + source.rawValue + "-") && !$0.text.isEmpty }) {
                wakes[source.rawValue] = counters.value.withLock { $0.wakes }
                first[source.rawValue] = now - start; successful[source.rawValue] = counters.value.withLock { $0.successful }
            }
        }
        if first.count == 2 { onBoth?() }
    }
}
/// A WAV read in `capacity`-sample blocks, from its start again once it ends.
private struct ReplaySource {
    let url: URL, total: Int, capacity: Int
    private var start = 0, cache: [Float] = []
    init(url: URL, capacity: Int) throws {
        self.url = url; self.capacity = capacity; total = try strictWavSamples(url)
        guard total > 0, capacity > 0 else { throw MetricError.invalid }
    }
    mutating func read(cursor: Int, count: Int) throws -> [Float] {
        var result: [Float] = []
        while result.count < count {
            let position = (cursor + result.count) % total
            if cache.isEmpty || position < start || position >= start + cache.count {
                start = position; cache = try readWav(url, offset: start, count: min(capacity, total - start))
                guard !cache.isEmpty else { throw MetricError.invalid }
            }
            let n = min(count - result.count, start + cache.count - position)
            result += cache[(position - start)..<(position - start + n)]
        }
        return result
    }
}
@MainActor struct VisibilityHarness {
    let store: NoteStore, parameters: RunParameters, live: LiveParameters, settings: BenchSettings
    let factory: @Sendable () throws -> any SpeechEngine
    private func wait(_ condition: () -> Bool) async throws {
        let began = ContinuousClock.now
        while !condition() {
            guard began.duration(to: .now) < .seconds(settings.timeoutSeconds) else { throw MetricError.invalid }
            try await Task.sleep(for: .milliseconds(settings.checkMs))
        }
    }
    private func composition(_ counters: VisibilityCounters, _ observed: VisibilityObservation, _ clock: LiveClock,
                             hold: (@Sendable () -> Void)? = nil) -> (TranscriptionCoordinator, DecoderPool) {
        let factory = factory
        let pool = DecoderPool(plans: [parameters.engineKey: parameters.chunkPlan], factory: { _ in
            counters.value.withLock { $0.loads += 1 }; hold?()
            return CountedEngine(base: try factory(), counters: counters)
        })
        let measuredClock = LiveClock(now: clock.now, sleepUntil: { deadline in
            try await clock.sleepUntil(deadline); counters.value.withLock { $0.wakes += 1 }
        })
        let live = live
        let coordinator = TranscriptionCoordinator(store: store, pool: pool, parameters: parameters, live: live, budget: 0,
            download: { _ in }, cancelDownload: { _ in },
            loader: ModelLoader(pool: pool, minimum: { _ in samples(live.minimumInputSeconds) }, isDiarizer: { _ in false }, firstDiarizerLoad: { _ in }),
            diarizer: { throw MetricError.invalid }, speakerNames: liveSpeakers(me: "me", others: "others"),
            saved: { observed.receive($0, now: clock.now(), counters: counters) }, progress: { _ in }, retained: { _ in },
            modelState: { _, _, state in
                if state == .ready { observed.ready = true }
                if case .failed = state { observed.failure = true }
            }, liveClock: measuredClock)
        return (coordinator, pool)
    }
    /// Setup's load and warm-up, to ready, as before any recording.
    private func prepared(_ coordinator: TranscriptionCoordinator, _ observation: VisibilityObservation) async throws {
        await coordinator.models.request(parameters.engineKey)
        try await wait { observation.ready || observation.failure }
        guard observation.ready, !observation.failure else { throw MetricError.invalid }
    }
    private func recording(_ position: Int) async throws -> StoredNote {
        let note = try await store.create(startMs: Int64(position + 1), title: "benchmark", startLocal: "")
        _ = try await store.beginCapture(note.header.id, generation: "measurement")
        for source in CaptureSource.allCases { try await store.participate(note.header.id, generation: "measurement", source: source) }
        return note
    }
    private func feed(_ replay: CaptureReplay, input: [CaptureSource: URL], duration: Int, realtime: Bool) async throws {
        guard duration > 0, Set(input.keys) == Set(CaptureSource.allCases) else { throw MetricError.invalid }
        var streams: [CaptureSource: ReplaySource] = [:]
        for source in CaptureSource.allCases { streams[source] = try ReplaySource(url: input[source]!, capacity: samples(live.keepSeconds)) }
        let total = samples(Double(duration)), block = max(1, samples(settings.blockSeconds)), clock = LiveClock.continuous()
        var cursor = 0
        while cursor < total {
            try Task.checkCancellation(); let n = min(block, total - cursor)
            for source in CaptureSource.allCases { try await replay.append(try streams[source]!.read(cursor: cursor, count: n), source: source) }
            cursor += n
            if realtime { try await clock.sleepUntil(seconds(cursor)) }
        }
    }
    /// One arm of a hidden-hour pair: recording alone (`control`), or with the live coordinator attached and every
    /// view hidden. Both arms reach ready first and count only the recording.
    func hidden(input: [CaptureSource: URL], control: Bool, realtime: Bool = true, duration: Int? = nil) async throws -> HiddenReport {
        let counters = VisibilityCounters(), observed = VisibilityObservation(), clock = LiveClock.continuous()
        let (coordinator, _) = composition(counters, observed, clock)
        try await prepared(coordinator, observed)
        let setup = counters.value.withLock { $0 }; counters.reset()
        let note = try await recording(0)
        let replay = try CaptureReplay(folder: store.folder(note.header.id), capacity: samples(live.keepSeconds))
        if !control {
            coordinator.captureRequested(); coordinator.captureStarted(id: note.header.id, generation: "measurement", read: { source in
                counters.value.withLock { $0.reads += 1 }; let slice = await replay.snapshot(source)
                return TranscriptionSlice(start: slice.start, samples: slice.samples)
            })
            coordinator.setLiveViewVisible(false)
        }
        let duration = duration ?? settings.recordSeconds, start = clock.now(), cpu = try cpuSeconds()
        do { try await feed(replay, input: input, duration: duration, realtime: realtime); try await replay.finish() }
        catch { coordinator.captureEnded(); await coordinator.drainLive(); throw error }
        coordinator.captureEnded(); await coordinator.drainLive()
        let use = counters.value.withLock { $0 }
        var counts: [String: Int] = [:], hashes: [String: String] = [:]
        for source in CaptureSource.allCases {
            let url = try store.folder(note.header.id).appending(path: source.file)
            counts[source.rawValue] = try strictWavSamples(url); hashes[source.rawValue] = try fileSHA256(url, blockBytes: 1 << 20)
        }
        let tail = await replay.snapshot(.microphone)
        return HiddenReport(arm: control ? "recording-alone" : "hidden-recording", modelReady: observed.ready,
            recordSeconds: Double(duration), wallSeconds: clock.now() - start, cpuSeconds: try cpuSeconds() - cpu, realtime: realtime,
            setupLoads: setup.loads, setupDecodes: setup.decodes, liveLoads: use.loads, liveDecodes: use.decodes, liveReads: use.reads,
            liveTimerWakes: use.wakes, publications: observed.publications, samples: counts, wavSHA256: hashes,
            tailSeconds: seconds(tail.samples.count), completeWAVs: counts.values.allSatisfy { $0 == samples(Double(duration)) })
    }
    /// A view opened on each position's hidden tail, with the model released (reloaded) and then held (resident): the
    /// time from visibility to each source's first durable line, which must follow its first successful decode.
    func catchUp(input: [CaptureSource: URL], positions: [Int]? = nil) async throws -> CatchUpReport {
        var rows: [CatchUpTrial] = []
        for resident in [false, true] {
            for position in positions ?? settings.catchUpPositions {
                let counters = VisibilityCounters(), observed = VisibilityObservation(), clock = LiveClock.continuous()
                let (coordinator, pool) = composition(counters, observed, clock)
                try await prepared(coordinator, observed)
                let held = resident ? try await pool.acquire(parameters.engineKey, priority: .userInitiated) : nil
                let note = try await recording(position)
                let replay = try CaptureReplay(folder: store.folder(note.header.id), capacity: samples(live.keepSeconds))
                do {
                    try await feed(replay, input: input, duration: position, realtime: false); try await replay.finish()
                    coordinator.captureRequested(); coordinator.captureStarted(id: note.header.id, generation: "measurement", read: { source in
                        counters.value.withLock { $0.reads += 1 }; let value = await replay.snapshot(source)
                        return TranscriptionSlice(start: value.start, samples: value.samples)
                    })
                    counters.reset(); observed.start = clock.now()
                    observed.onBoth = { coordinator.setLiveViewVisible(false) }
                    coordinator.setLiveViewVisible(true)
                    try await wait { observed.first.count == 2 || observed.failure }
                    guard !observed.failure, observed.first.count == 2 else { throw MetricError.invalid }
                    let publications = observed.publications
                    coordinator.stopAccepting(); coordinator.captureEnded(); await coordinator.drainLive()
                    if let held { await pool.release(held) }
                    let count = counters.value.withLock { $0 }
                    rows.append(CatchUpTrial(resident: resident, position: position, perSourceSeconds: observed.first,
                        successfulAtPublication: observed.successful, wakesBeforePublication: observed.wakes, loads: count.loads, decodes: count.decodes,
                        firstLineSeconds: observed.first.values.min()!, bothSourcesSeconds: observed.first.values.max()!,
                        latePublications: observed.publications - publications))
                } catch {
                    coordinator.captureEnded(); await coordinator.drainLive(); if let held { await pool.release(held) }; throw error
                }
            }
        }
        let immediate = rows.allSatisfy { Array($0.successfulAtPublication.values).sorted() == [1, 2] && $0.latePublications == 0 && $0.wakesBeforePublication.values.allSatisfy { $0 == 0 } }
        guard immediate else { throw MetricError.invalid }
        return CatchUpReport(trials: rows, firstLine: try Distribution(rows.map(\.firstLineSeconds)), bothSources: try Distribution(rows.map(\.bothSourcesSeconds)),
            firstSuccessfulDecodePublishes: immediate, waitedForPause: rows.contains { $0.wakesBeforePublication.values.contains { $0 > 0 } },
            coldOrReloaded: rows.contains { !$0.resident }, resident: rows.contains { $0.resident }, cacheState: "existing-compiled-cache")
    }
    /// Record with a visible live view whose model load is held, Stop `stopAfterSeconds` later, then let the load go:
    /// Stop keeps its exact cutoff and the late load publishes nothing.
    func shortStop(folder: URL, capture: CaptureConfig, name: String) async throws -> ShortStopReport {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let gate = DispatchSemaphore(value: 0), holding = Mutex(false), entered = Mutex(false)
        let counters = VisibilityCounters(), observed = VisibilityObservation(), clock = LiveClock.continuous()
        let (coordinator, _) = composition(counters, observed, clock, hold: {
            guard holding.withLock({ $0 }) else { return }
            entered.withLock { $0 = true }; gate.wait() // the load stays held until Stop has returned
        })
        try await prepared(coordinator, observed)
        counters.reset(); holding.withLock { $0 = true }
        let note = try await recording(0), origin = CaptureClock(), deadline = ContinuousClock.now + .seconds(settings.stopAfterSeconds)
        let session = try CaptureSession(folder: folder, clock: origin, config: capture, name: name) { _ in }
        coordinator.captureRequested(); coordinator.setLiveViewVisible(true)
        let starting = Task { await session.start() }
        coordinator.captureStarted(id: note.header.id, generation: "measurement", read: { source in
            counters.value.withLock { $0.reads += 1 }; let slice = try await session.live(source)
            return TranscriptionSlice(start: slice.start, samples: slice.samples)
        })
        try await Task.sleep(until: deadline)
        let tick = mach_continuous_time(), stopStart = now()
        coordinator.stopAccepting()
        // As RecordingController does: the cutoff is the click's tick, taken first; the session stops at it once its
        // start has returned, while the live load is still held.
        let opened = await starting.value
        let result: CaptureResult
        do { result = try await session.stop(at: tick) } catch { holding.withLock { $0 = false }; gate.signal(); throw error }
        let stopSeconds = now() - stopStart, heldAtStop = entered.withLock { $0 }
        holding.withLock { $0 = false }; gate.signal()
        coordinator.captureEnded(); await coordinator.drainLive()
        var counts: [String: Int] = [:]
        for source in CaptureSource.allCases { counts[source.rawValue] = try recordedSampleCount(folder.appending(path: source.file)) }
        let use = counters.value.withLock { $0 }
        return ShortStopReport(loadHeldAtStop: heldAtStop, cutoffSamples: origin.position(tick), stopSamples: result.samples, wavSamples: counts,
            endMs: (Int64(result.samples) * 1000 + Int64(sampleRate) - 1) / Int64(sampleRate), stopSeconds: stopSeconds,
            liveLoads: use.loads, liveDecodes: use.decodes, publications: observed.publications, complete: result.isComplete,
            opened: opened, finalization: result.finalization == .complete ? "complete" : "incomplete",
            cleanupPending: result.cleanupPendingSources.map(\.rawValue), cleanupFailures: result.cleanupFailures.count)
    }
}
/// Each block in its own autorelease pool, as the app reads files, so no hashed input stays in the measured footprint.
func fileSHA256(_ url: URL, blockBytes: Int) throws -> String {
    let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }; var hash = SHA256()
    while try autoreleasepool(invoking: {
        guard let data = try file.read(upToCount: blockBytes), !data.isEmpty else { return false }
        hash.update(data: data); return true
    }) {}
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}
