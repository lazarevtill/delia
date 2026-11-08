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
    var stopAfterSeconds: Double, stopLimitMs: Int, readyTimeoutSeconds: Double, quietSeconds: Int, quietMaximumWakeups: Int, quietMaximumCpuSeconds: Double
    var scaleOpenRepeats: Int, scaleOpenTargetSeconds: Double, regressionAllowance: Double
    var denseLineMs: Int, denseWordsPerLine: Int, densePeople: Int, captureOnsetSeconds: Double, captureOnsetToleranceSeconds: Double
    var referenceMatchSeconds: Double, catchUpObserveSeconds: Double, catchUpContinueSeconds: Int, catchUpNoiseAmplitude: Double
    func validate() throws {
        func finite(_ values: Double...) -> Bool { values.allSatisfy { $0.isFinite && $0 > 0 } }
        guard recordSeconds >= 3600, finite(blockSeconds, timeoutSeconds, maximumUncertaintyWhPerHour, stopAfterSeconds,
                  scaleOpenTargetSeconds, regressionAllowance, quietMaximumCpuSeconds, readyTimeoutSeconds, captureOnsetSeconds, captureOnsetToleranceSeconds, referenceMatchSeconds, catchUpObserveSeconds, catchUpNoiseAmplitude), blockSeconds <= 0.1,
              hiddenSeconds > 30, catchUpPositions.count >= 6, catchUpPositions.allSatisfy({ $0 >= hiddenSeconds }),
              checkMs > 0, maximumUncertaintyWhPerHour <= 0.05, stopLimitMs > 0, quietSeconds > 0, quietMaximumWakeups >= 0,
              scaleOpenRepeats > 1, catchUpContinueSeconds > 0, catchUpNoiseAmplitude < 1, denseLineMs > 0, denseWordsPerLine > 0, densePeople > 0 else { throw MetricError.invalid }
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
/// The reference a visible view reads after its catch-up: its WAV, how many seconds of it play, and its word times.
struct VisibleReference: Sendable {
    let wav: URL, seconds: Double, words: [ReferenceWord]
    /// `<name>.words.json` and the `<name>.wav` beside it, played whole.
    init(words url: URL) throws {
        wav = url.deletingPathExtension().deletingPathExtension().appendingPathExtension("wav")
        seconds = DeliaCore.seconds(try strictWavSamples(wav)); words = try JSONDecoder().decode(ReferenceWords.self, from: Data(contentsOf: url)).words
        guard !words.isEmpty else { throw MetricError.invalid }
    }
    init(wav: URL, seconds: Double, words: [ReferenceWord]) { self.wav = wav; self.seconds = seconds; self.words = words }
}
/// Each reference word of `source`, on the recording from `offset` and fed in real time from `fed`: its first durable
/// publication is the first saved note with a live line of that source spanning it, within `window`, whose words include
/// its normalized text; its latency runs from its end being fed to that save. An omission counts as never published.
func scoreVisible(_ truth: [ReferenceWord], published: [(at: Double, lines: [NoteLine])], source: CaptureSource, offset: Double, fed: Double,
                  window: Double) -> ReferenceScore {
    let prefix = "live-" + source.rawValue + "-"
    let notes = published.sorted { $0.at < $1.at }.map { note in
        (at: note.at, lines: note.lines.filter { $0.id.hasPrefix(prefix) }.map { (start: Double($0.startMs) / 1000, end: Double($0.endMs) / 1000, words: Set(normalizedWords($0.text))) })
    }
    let latencies: [Double] = truth.compactMap { word in
        let text = normalizedWords(word.text).joined(), start = offset + Double(word.startMs) / 1000, end = offset + Double(word.endMs) / 1000
        guard let first = notes.first(where: { $0.lines.contains { $0.start - window <= start && $0.end + window >= end && $0.words.contains(text) } }) else { return nil }
        return max(0, first.at - (fed + Double(word.endMs) / 1000))
    }
    let values = latencies.sorted(), all = values + Array(repeating: Double.infinity, count: truth.count - values.count)
    let rank = truth.isEmpty ? nil : all[Int(ceil(Double(all.count) * 0.95)) - 1]
    return ReferenceScore(source: source.rawValue, referenceWords: truth.count, matched: values.count, unmatched: truth.count - values.count,
        coverage: truth.isEmpty ? 0 : Double(values.count) / Double(truth.count), latency: try? Distribution(values),
        p95WithOmissions: rank.flatMap { $0.isFinite ? $0 : nil })
}
/// One catch-up case: what the reopened view loaded, decoded and published, and whether it behaved as the case requires.
struct CatchUpCase: Codable {
    let name: String, loads: Int, decodes: Int, reads: Int, publications: Int, blankSamples: Int
    let firstLineSeconds: Double?, perWord: [ReferenceScore]?, pass: Bool
}
struct CatchUpReport: Codable {
    let trials: [CatchUpTrial], firstLine: Distribution, bothSources: Distribution
    let firstSuccessfulDecodePublishes: Bool, waitedForPause: Bool, coldOrReloaded: Bool, resident: Bool
    let cacheState: String // Reloaded keeps the existing compiled cache; no cold-compilation claim.
}
@MainActor private final class VisibilityObservation {
    var ready = false, failure = false, publications = 0, start: Double?, first: [String: Double] = [:], successful: [String: Int] = [:]
    var wakes: [String: Int] = [:], blank = 0
    /// While `keeping`, each durable publication's live lines with when it was saved.
    var keeping = false, kept: [(at: Double, lines: [NoteLine])] = []
    var onBoth: (() -> Void)?
    func receive(_ note: StoredNote, now: Double, counters: VisibilityCounters) {
        publications += 1
        if keeping { kept.append((now, note.body.lines.filter { $0.id.hasPrefix("live-") })) }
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
            diarizerSet: "diarizer", // live work only: no final run here needs it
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
    /// What a replay appends: the inputs, digital silence, or noise above the live quiet peak with no speech in it.
    enum Fill { case input([CaptureSource: URL]), silence, noise(Float) }
    private func feed(_ replay: CaptureReplay, input: [CaptureSource: URL], duration: Int, realtime: Bool) async throws {
        try await feed(replay, fill: .input(input), from: 0, duration: Double(duration), realtime: realtime)
    }
    /// `duration` seconds of `fill` from input second `from`, in real time or as fast as the writer takes it.
    private func feed(_ replay: CaptureReplay, fill: Fill, from: Int, duration: Double, realtime: Bool) async throws {
        guard duration > 0 else { throw MetricError.invalid }
        var streams: [CaptureSource: ReplaySource] = [:], seed: UInt32 = 1
        if case .input(let input) = fill {
            guard Set(input.keys) == Set(CaptureSource.allCases) else { throw MetricError.invalid }
            for source in CaptureSource.allCases { streams[source] = try ReplaySource(url: input[source]!, capacity: samples(live.keepSeconds)) }
        }
        let start = samples(Double(from)), total = samples(duration), block = max(1, samples(settings.blockSeconds)), clock = LiveClock.continuous()
        var cursor = 0
        while cursor < total {
            try Task.checkCancellation(); let n = min(block, total - cursor)
            for source in CaptureSource.allCases {
                let part: [Float]
                switch fill {
                case .input: part = try streams[source]!.read(cursor: start + cursor, count: n)
                case .silence: part = [Float](repeating: 0, count: n)
                case .noise(let amplitude):
                    part = (0..<n).map { _ in seed = seed &* 1_664_525 &+ 1_013_904_223; return amplitude * (Float(seed >> 8) / Float(1 << 24) * 2 - 1) }
                }
                try await replay.append(part, source: source)
            }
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
}
extension VisibilityHarness {
    /// The catch-up cases beside the trials: a silent, a missing, a blank and an already consumed tail, a view hidden
    /// and reopened at once, and a view that stays visible on new speech. Each runs on its own recording, its model
    /// ready and released as after setup.
    func cases(input: [CaptureSource: URL], reference: VisibleReference) async throws -> [CatchUpCase] {
        let position = settings.hiddenSeconds, observe = settings.catchUpObserveSeconds, more = settings.catchUpContinueSeconds
        var out: [CatchUpCase] = []
        func run(_ name: String, _ body: (TranscriptionCoordinator, CaptureReplay, VisibilityObservation, VisibilityCounters, LiveClock, TranscriptModel) async throws -> (Bool, [ReferenceScore]?)) async throws {
            let counters = VisibilityCounters(), observed = VisibilityObservation(), clock = LiveClock.continuous()
            let (coordinator, _) = composition(counters, observed, clock)
            coordinator.liveBlank = { _, n in observed.blank += n }
            try await prepared(coordinator, observed)
            let note = try await recording(out.count + 1_000)
            let replay = try CaptureReplay(folder: store.folder(note.header.id), capacity: samples(live.keepSeconds))
            // The selected transcript, as the app shows it: each publication is delivered to it after its save.
            let model = TranscriptModel(); model.select(note); coordinator.observe(model) { (atBottom: true, anchor: nil) }
            coordinator.captureRequested(); coordinator.captureStarted(id: note.header.id, generation: "measurement", read: { source in
                counters.value.withLock { $0.reads += 1 }; let value = await replay.snapshot(source)
                return TranscriptionSlice(start: value.start, samples: value.samples)
            })
            counters.reset()
            let result: (Bool, [ReferenceScore]?)
            do { result = try await body(coordinator, replay, observed, counters, clock, model) }
            catch { coordinator.captureEnded(); await coordinator.drainLive(); throw error }
            coordinator.stopAccepting(); coordinator.captureEnded(); await coordinator.drainLive(); try await replay.finish()
            let use = counters.value.withLock { $0 }
            out.append(CatchUpCase(name: name, loads: use.loads, decodes: use.decodes, reads: use.reads, publications: observed.publications,
                blankSamples: observed.blank, firstLineSeconds: observed.first.isEmpty ? nil : observed.first.values.max(),
                perWord: result.1, pass: result.0 && !observed.failure))
        }
        func reveal(_ coordinator: TranscriptionCoordinator, _ observed: VisibilityObservation, _ clock: LiveClock) {
            observed.start = clock.now(); coordinator.setLiveViewVisible(true)
        }
        func both(_ observed: VisibilityObservation) async throws { try await wait { observed.first.count == 2 || observed.failure } }
        // Silence decodes nothing and publishes nothing, but the view did read it.
        try await run("silent-tail") { coordinator, replay, observed, counters, clock, _ in
            try await feed(replay, fill: .silence, from: 0, duration: Double(position), realtime: false)
            reveal(coordinator, observed, clock); try await Task.sleep(for: .seconds(observe))
            let use = counters.value.withLock { $0 }
            return (use.reads > 0 && use.decodes == 0 && observed.publications == 0, nil)
        }
        // No audio yet: the view waits for it, and the first speech after it publishes on both sources.
        try await run("missing-tail") { coordinator, replay, observed, counters, clock, _ in
            reveal(coordinator, observed, clock)
            try await feed(replay, fill: .input(input), from: 0, duration: Double(more), realtime: true)
            try await both(observed)
            return (observed.first.count == 2, nil)
        }
        // Sound with no speech: at most a decode and its one recovery per source, reported blank or published, never stuck.
        try await run("blank-tail") { coordinator, replay, observed, counters, clock, _ in
            try await feed(replay, fill: .noise(Float(settings.catchUpNoiseAmplitude)), from: 0, duration: Double(position), realtime: false)
            reveal(coordinator, observed, clock); try await Task.sleep(for: .seconds(observe))
            let use = counters.value.withLock { $0 }
            return ((observed.blank > 0 || observed.publications > 0) && use.decodes <= 2 * CaptureSource.allCases.count, nil)
        }
        // A tail the view already consumed: reopened with no new audio, it decodes and publishes nothing more.
        try await run("consumed-tail") { coordinator, replay, observed, counters, clock, _ in
            try await feed(replay, fill: .input(input), from: 0, duration: Double(position), realtime: false)
            reveal(coordinator, observed, clock); try await both(observed)
            coordinator.setLiveViewVisible(false); await coordinator.drainLive()
            let published = observed.publications, decodes = counters.value.withLock { $0.decodes }
            coordinator.setLiveViewVisible(true); try await Task.sleep(for: .seconds(observe))
            return (counters.value.withLock { $0.decodes } == decodes && observed.publications == published, nil)
        }
        // Hidden and reopened at once: one load, both sources published by the reopened view, nothing after the last hide.
        try await run("immediate-reopen") { coordinator, replay, observed, counters, clock, _ in
            try await feed(replay, fill: .input(input), from: 0, duration: Double(position), realtime: false)
            reveal(coordinator, observed, clock); coordinator.setLiveViewVisible(false); coordinator.setLiveViewVisible(true)
            try await both(observed)
            let published = observed.publications
            coordinator.setLiveViewVisible(false); await coordinator.drainLive()
            return (counters.value.withLock { $0.loads } <= 1 && observed.publications == published, nil)
        }
        // A view that stays open after its catch-up: the reference read in real time, then silence closing its last
        // window. Each reference word on each source is scored by its first durable publication that the selected
        // transcript then shows; an omission counts as never published, and each source's p95 must be within the limit.
        try await run("continued-visible") { coordinator, replay, observed, counters, clock, model in
            try await feed(replay, fill: .input(input), from: 0, duration: Double(position), realtime: false)
            reveal(coordinator, observed, clock); try await both(observed)
            observed.keeping = true
            let fed = clock.now(), both: [CaptureSource: URL] = [.microphone: reference.wav, .system: reference.wav]
            try await feed(replay, fill: .input(both), from: 0, duration: reference.seconds, realtime: true)
            try await feed(replay, fill: .silence, from: 0, duration: live.maximumSeconds, realtime: true)
            try await Task.sleep(for: .seconds(observe))
            let scores = CaptureSource.allCases.map {
                scoreVisible(reference.words, published: observed.kept, source: $0, offset: Double(position), fed: fed, window: settings.referenceMatchSeconds)
            }
            // Observable: the selected transcript shows exactly the last saved live lines.
            let shown = model.lines.filter { $0.id.hasPrefix("live-") }, saved = observed.kept.last?.lines ?? []
            let observable = Set(shown.map(\.id)) == Set(saved.map(\.id)) && saved.allSatisfy { shown.contains($0) }
            return (observable && scores.allSatisfy { ($0.p95WithOmissions ?? .infinity) <= live.maximumLatencySeconds }, scores)
        }
        return out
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
