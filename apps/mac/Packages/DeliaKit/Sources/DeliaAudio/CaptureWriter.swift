import DeliaCore
import Foundation
import Darwin

public struct SourceSnapshot: Sendable {
    public var cleanupFailures: [HALCleanupFailure] = []
    public var packets = 0
    public var generation = 0
    public var requiresReopen = false
    /// The microphone records the default input because the chosen one is missing (recording R41).
    public var fallback = false
    /// The UID of the device recording this source now.
    public var deviceUID: String?
    /// Recording R34, detection R5: how long this source was heard, the summed length of its packets at or above the writer's
    /// `heardRms`, the end of the newest on the timeline, and the newest moment its quiet cannot be vouched for, as its attach, an
    /// interruption, a dropped packet or a disconnect, and the end of its newest packet, heard or not, in samples; none of them goes
    /// back.
    public var heardSamples = 0
    public var heardMs: Int { heardSamples * 1000 / sampleRate }
    public var heardAt = 0
    public var unvouchedAt = 0
    public var receivedAt = 0
    public var info: SourceInfo
    public var connected: Bool
    public var level: Float
}
typealias CaptureFileFactory = @Sendable (URL, CaptureConfig) throws -> TimelineFile
private final class WriterState {
    struct Input { let handle: HALDevice; let converter: SourceConverter }
    let clock: CaptureClock
    let config: CaptureConfig
    /// The RMS at or above which a packet is heard (detection-mac.json's `heardLevelDbfs`).
    let heardRms: Float
    var files: [CaptureSource: TimelineFile] = [:]
    var inputs: [CaptureSource: Input] = [:]
    var status = Dictionary(uniqueKeysWithValues: CaptureSource.allCases.map {
        ($0, SourceSnapshot(info: SourceInfo($0), connected: false, level: 0))
    })
    var lastPacket: [CaptureSource: UInt64] = [:]
    /// A Pause boundary a source could not be cut back to; Resume and Stop retry it before they go on.
    var cutoffs: [CaptureSource: Int] = [:]
    init(folder: URL, clock: CaptureClock, config: CaptureConfig, heardRms: Float,
         makeFile: CaptureFileFactory = { try TimelineFile(url: $0, config: $1) }) throws {
        self.clock = clock; self.config = config; self.heardRms = heardRms
        for source in CaptureSource.allCases { files[source] = try makeFile(folder.appending(path: source.file), config) }
    }
    /// Recording R34: the sources gone since their last attach, detached, disconnected or unavailable, whose failing again is no change.
    var gone: Set<CaptureSource> = []
    /// A warning, which but a failed write is also a moment the source's quiet cannot be vouched for (recording R34), only as a
    /// change: a source already gone that is disconnected or unavailable again keeps the moment it went.
    func warn(_ source: CaptureSource, _ kind: CaptureWarning) {
        if kind == .unavailable || kind == .disconnected {
            if gone.insert(source).inserted { unvouched(source) }
        } else if kind != .writeFailed { unvouched(source) }
        status[source]!.info.warn(kind, limit: config.maxWarningsPerSource)
    }
    /// Recording R34: now is a moment this source's quiet cannot be vouched for.
    func unvouched(_ source: CaptureSource) {
        status[source]!.unvouchedAt = max(status[source]!.unvouchedAt, clock.position(mach_continuous_time()))
    }
    /// Ends a source at a Pause boundary, or at the one an earlier cut failed to reach, whichever is earlier: the WAV is
    /// cut back or padded and flushed, and the live tail rebuilt. A failure is kept for a retry, warned and thrown.
    func cut(_ source: CaptureSource, at position: Int?) throws {
        guard let target = [position, cutoffs[source]].compactMap({ $0 }).min() else { return }
        do { try files[source]!.end(at: target); cutoffs[source] = nil }
        catch { cutoffs[source] = target; warn(source, .writeFailed); throw error }
    }
    /// Runs `body` for every source, then throws the first failure, so one source's failure never skips the other.
    func each(_ body: (CaptureSource) throws -> Void) throws {
        var failure: (any Error)?
        for source in CaptureSource.allCases { do { try body(source) } catch { failure = failure ?? error } }
        if let failure { throw failure }
    }
    func write(_ source: CaptureSource, _ chunks: [(Int, [Float])]) {
        for (at, samples) in chunks {
            do { try files[source]!.append(samples, at: at) }
            catch { warn(source, .writeFailed) }
            let measured = levels(samples)
            status[source]!.receivedAt = max(status[source]!.receivedAt, at + samples.count)
            if measured.rms >= heardRms { status[source]!.heardSamples += samples.count; status[source]!.heardAt = max(status[source]!.heardAt, at + samples.count) }
            status[source]!.level = measured.rms
            status[source]!.info.peakPermille = max(status[source]!.info.peakPermille, Int(min(1, measured.peak) * 1000))
        }
    }
    private func invalidated(_ source: CaptureSource, _ input: Input) -> Bool {
        let flags = input.handle.ring.takeFlags()
        if flags & 1 != 0 { warn(source, .overrun) }
        if flags & 8 != 0 { warn(source, .interrupted) }
        guard flags & (2 | 4 | 16) != 0 else { return inputs[source] == nil }
        warn(source, .disconnected)
        status[source]!.requiresReopen = true
        status[source]!.connected = false; status[source]!.level = 0
        input.handle.ring.enable(false)
        // No queued packet proves which format produced its bytes. Do not flush this converter either.
        inputs.removeValue(forKey: source)
        input.converter.reset()
        return true
    }
    func drain(_ source: CaptureSource) {
        guard let input = inputs[source] else { return }
        guard !invalidated(source, input) else { return }
        do {
            // A producer may refill every consumed slot. Yield to the other source and mailbox
            // after one capacity, even if this ring never becomes empty.
            var remaining = input.handle.ring.capacity
            while try remaining > 0 && inputs[source] != nil && input.handle.ring.pop({ stamp, raw, stride in
                guard !invalidated(source, input) else { return }
                let at = clock.position(stamp, maxLatencyMs: config.maxCaptureLatencyMs)
                var chunks: [(Int, [Float])] = []
                if let expected = input.converter.expectedPosition,
                   abs(at - expected) > config.alignToleranceMs * sampleRate / 1000 {
                    chunks = try input.converter.finish(); input.converter.reset(); warn(source, .interrupted)
                }
                chunks += try input.converter.feed(stamp, raw: raw, stride: stride, at: at)
                // A notification received during conversion also discards its tentative output.
                guard !invalidated(source, input) else { return }
                write(source, chunks)
                status[source]!.packets += 1; status[source]!.info.received = true; lastPacket[source] = stamp.arrivalContinuous
            }) { remaining -= 1 }
        } catch { warn(source, .interrupted); input.converter.reset() }
    }
    /// An attached source's quiet is vouched for no longer from here, as when turned off (recording R34).
    func detach(_ source: CaptureSource, matching handle: HALDevice? = nil) {
        if let handle, inputs[source]?.handle !== handle { return }
        if inputs[source] != nil, gone.insert(source).inserted { unvouched(source) }
        drain(source)
        if let input = inputs.removeValue(forKey: source) {
            do { write(source, try input.converter.finish()) }
            catch { warn(source, .interrupted) }
        }
        status[source]!.connected = false; status[source]!.level = 0
    }
}
/// Exactly one writer thread per recording; its condition is never touched by an IOProc.
/// Timed waits exist only while recording. Pause parks it indefinitely; Stop joins it by continuation.
final class CaptureWriter: @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [@Sendable (WriterState) -> Void] = []
    // Reject jobs until start() has a worker. A waiting caller can hold the gate that start needs.
    private var running = false
    private var paused = false
    private let state: WriterState
    private var thread: Thread?
    private var halted: [CheckedContinuation<Void, Never>] = []
    /// `heardRms`: by default no packet is heard.
    init(folder: URL, clock: CaptureClock, config: CaptureConfig, heardRms: Float = .infinity,
         makeFile: CaptureFileFactory = { try TimelineFile(url: $0, config: $1) }) throws {
        state = try WriterState(folder: folder, clock: clock, config: config, heardRms: heardRms, makeFile: makeFile)
    }
    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "Delia audio writer"; thread.qualityOfService = .userInitiated
        condition.lock(); precondition(self.thread == nil)
        running = true; self.thread = thread; condition.unlock(); thread.start()
    }
    private func run() {
        defer {
            condition.lock(); thread = nil
            let completions = halted; halted.removeAll(); condition.unlock()
            for completion in completions { completion.resume() }
        }
        while true {
            condition.lock()
            while jobs.isEmpty && running {
                if paused { condition.wait() }
                else { _ = condition.wait(until: Date(timeIntervalSinceNow: Double(state.config.mac.writerPollMs) / 1000)); break }
            }
            let work = jobs; jobs.removeAll(keepingCapacity: true); let more = running
            condition.unlock()
            for job in work { job(state) }
            if !more { return }
            for source in CaptureSource.allCases { state.drain(source) }
        }
    }
    private func submit<T: Sendable>(_ body: @escaping @Sendable (WriterState) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            condition.lock()
            guard running else { condition.unlock(); continuation.resume(throwing: CaptureRuleError.invalid); return }
            jobs.append { state in continuation.resume(with: Result { try body(state) }) }
            condition.signal(); condition.unlock()
        }
    }
    func attach(_ handle: HALDevice, generation: Int) async throws {
        try await submit { state in
            guard state.inputs[handle.source] == nil else { throw CaptureRuleError.invalid }
            try state.files[handle.source]!.advanceSilence(to: max(0, state.clock.position(mach_continuous_time())))
            state.status[handle.source]!.generation = generation
            state.status[handle.source]!.packets = 0
            state.status[handle.source]!.requiresReopen = false
            state.inputs[handle.source] = WriterState.Input(handle: handle, converter: try SourceConverter(handle.format))
            state.status[handle.source]!.connected = true
            state.unvouched(handle.source); state.gone.remove(handle.source) // its quiet is vouched for from here
            state.status[handle.source]!.fallback = handle.binding == .fallback
            state.status[handle.source]!.deviceUID = handle.uid
            if !state.status[handle.source]!.info.devices.contains(handle.name) { state.status[handle.source]!.info.devices.append(handle.name) }
        }
    }
    func detach(_ handle: HALDevice) async throws { try await submit { $0.detach(handle.source, matching: handle) } }
    func cleanupFailures(_ source: CaptureSource, _ failures: [HALCleanupFailure]) async throws {
        try await submit { $0.status[source]!.cleanupFailures = failures }
    }
    func warn(_ source: CaptureSource, _ warning: CaptureWarning) async throws { try await submit { $0.warn(source, warning) } }
    /// Each source's state at `now`; what was captured before it is drained first, so none of it is left waiting (recording R34).
    func snapshot(now: UInt64) async throws -> [SourceSnapshot] {
        try await submit { state in
            for source in CaptureSource.allCases { state.drain(source) }
            return CaptureSource.allCases.map { source in
                if state.inputs[source] == nil {
                    do { try state.files[source]!.advanceSilence(to: max(0, state.clock.position(now))) }
                    catch { state.warn(source, .writeFailed) }
                }
                var snapshot = state.status[source]!
                if let last = state.lastPacket[source], state.clock.position(now) - state.clock.position(last) <= state.config.monitorIntervalMs * sampleRate / 1000 {} else { snapshot.level = 0 }
                return snapshot
            }
        }
    }
    func live(_ source: CaptureSource, now: UInt64) async throws -> LiveSlice {
        try await submit { state in
            if state.inputs[source] == nil { try state.files[source]!.advanceSilence(to: max(0, state.clock.position(now))) }
            return state.files[source]!.live.snapshot()
        }
    }
    func tails() async throws -> [CaptureSource: LiveSlice] {
        try await submit { state in state.files.mapValues { $0.live.snapshot() } }
    }
    func park(_ parked: Bool) { condition.lock(); paused = parked; condition.signal(); condition.unlock() }
    func halt() async {
        await withCheckedContinuation { continuation in
            condition.lock()
            guard thread != nil else { condition.unlock(); continuation.resume(); return }
            halted.append(continuation); running = false; condition.signal(); condition.unlock()
        }
    }
    struct Finalization: Sendable {
        let sources: [SourceSnapshot]
        let incomplete: [CaptureSource]
    }
    /// Pause (recording R36): with the producers quiet, each WAV ends at the Pause's position, cut back or padded and
    /// flushed, and its live tail with it, so samples a device delivered after the click go. A failed cut is thrown.
    func end(at position: Int) async throws {
        try await submit { state in try state.each { source in state.detach(source); try state.cut(source, at: position) } }
    }
    /// Before any reopen: retries each failed cut, with its flush and live tail, and throws while one still fails.
    func repair() async throws {
        try await submit { state in try state.each { try state.cut($0, at: nil) } }
    }
    /// `silentFrom` is a Pause's position that Stop overtook: each WAV is cut back to it, or to an earlier failed cut,
    /// before it is padded to Stop's.
    func finish(at position: Int, silentFrom pause: Int? = nil) async throws -> Finalization {
        let result = try await submit { state in
            var incomplete: [CaptureSource] = []
            for source in CaptureSource.allCases {
                state.detach(source)
                // A cut that still fails leaves the source incomplete, never padded over the audio after its Pause.
                do { try state.cut(source, at: pause); try state.files[source]!.end(at: position) }
                catch { state.warn(source, .writeFailed); incomplete.append(source) }
            }
            return Finalization(sources: CaptureSource.allCases.map { state.status[$0]! }, incomplete: incomplete)
        }
        return result
    }
}
