import DeliaCore
import Foundation
import Darwin

public struct SourceSnapshot: Sendable {
    public var packets = 0
    public var generation = 0
    public var requiresReopen = false
    public var info: SourceInfo
    public var connected: Bool
    public var level: Float
}
private final class WriterState {
    struct Input { let handle: HALDevice; let converter: SourceConverter }
    let clock: CaptureClock
    let config: CaptureConfig
    var files: [CaptureSource: TimelineFile] = [:]
    var inputs: [CaptureSource: Input] = [:]
    var status = Dictionary(uniqueKeysWithValues: CaptureSource.allCases.map {
        ($0, SourceSnapshot(info: SourceInfo($0), connected: false, level: 0))
    })
    var lastPacket: [CaptureSource: UInt64] = [:]
    init(folder: URL, clock: CaptureClock, config: CaptureConfig) throws {
        self.clock = clock; self.config = config
        for source in CaptureSource.allCases { files[source] = try TimelineFile(url: folder.appending(path: source.file), config: config) }
    }
    func warn(_ source: CaptureSource, _ kind: CaptureWarning) { status[source]!.info.warn(kind, limit: config.maxWarningsPerSource) }
    func write(_ source: CaptureSource, _ chunks: [(Int, [Float])]) {
        for (at, samples) in chunks {
            do { try files[source]!.append(samples, at: at) }
            catch { warn(source, .writeFailed) }
            let measured = levels(samples)
            status[source]!.level = measured.rms
            status[source]!.info.peakPermille = max(status[source]!.info.peakPermille, Int(min(1, measured.peak) * 1000))
        }
    }
    func drain(_ source: CaptureSource) {
        guard let input = inputs[source] else { return }
        let flags = input.handle.ring.takeFlags()
        if flags & 1 != 0 { warn(source, .overrun) }
        if flags & 8 != 0 { warn(source, .interrupted) }
        if flags & (2 | 4 | 16) != 0 { warn(source, .disconnected); status[source]!.requiresReopen = true }
        do {
            while try input.handle.ring.pop({ stamp, raw, stride in
                let at = clock.position(stamp, maxLatencyMs: config.maxCaptureLatencyMs)
                if let expected = input.converter.expectedPosition,
                   abs(at - expected) > config.alignToleranceMs * sampleRate / 1000 {
                    write(source, try input.converter.finish()); input.converter.reset(); warn(source, .interrupted)
                }
                write(source, try input.converter.feed(stamp, raw: raw, stride: stride, at: at))
                status[source]!.packets += 1; status[source]!.info.received = true; lastPacket[source] = stamp.arrivalContinuous
            }) {}
        } catch { warn(source, .interrupted); input.converter.reset() }
    }
    func detach(_ source: CaptureSource, matching handle: HALDevice? = nil) {
        if let handle, inputs[source]?.handle !== handle { return }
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
    private var running = true
    private var paused = false
    private let state: WriterState
    private var thread: Thread?
    init(folder: URL, clock: CaptureClock, config: CaptureConfig) throws {
        state = try WriterState(folder: folder, clock: clock, config: config)
    }
    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "Delia audio writer"; thread.qualityOfService = .userInitiated
        self.thread = thread; thread.start()
    }
    private func run() {
        defer { thread = nil }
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
            if !state.status[handle.source]!.info.devices.contains(handle.name) { state.status[handle.source]!.info.devices.append(handle.name) }
        }
    }
    func detach(_ handle: HALDevice) async throws { try await submit { $0.detach(handle.source, matching: handle) } }
    func warn(_ source: CaptureSource, _ warning: CaptureWarning) async throws { try await submit { $0.warn(source, warning) } }
    func snapshot(now: UInt64) async throws -> [SourceSnapshot] {
        try await submit { state in
            CaptureSource.allCases.map { source in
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
    func halt() { condition.lock(); running = false; condition.signal(); condition.unlock() }
    func finish(at position: Int) async throws -> [SourceSnapshot] {
        let result = try await submit { state in
            for source in CaptureSource.allCases {
                state.detach(source)
                do { try state.files[source]!.end(at: position) } catch { state.warn(source, .writeFailed) }
            }
            return CaptureSource.allCases.map { state.status[$0]! }
        }
        return result
    }
}
