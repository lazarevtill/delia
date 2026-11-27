@testable import DeliaAudio
import AVFAudio
import CoreAudio
import Darwin
import Foundation
import Synchronization
import Testing

/// The real audio server, with this test's own process named `held-by-test`: a command-line test may have no bundle id, which
/// the server's identity leaves out, so its pid is read first and this process named before that rule applies.
private struct NamedHere: ProcessAudio {
    var real: any ProcessAudio = HALProcesses()
    var pid: @Sendable (AudioObjectID) throws -> pid_t = { try halRead($0, kAudioProcessPropertyPID, initial: pid_t(-1)) }
    func processes() throws -> [AudioObjectID] { try real.processes() }
    func identity(_ process: AudioObjectID) throws -> (bundleID: String, pid: pid_t)? {
        let pid = try pid(process)
        return pid == getpid() ? ("held-by-test", pid) : try real.identity(process)
    }
    func runsInput(_ process: AudioObjectID) throws -> Bool { try real.runsInput(process) }
    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) throws {
        try real.listen(object, selector, listener)
    }
    func unlisten(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) -> OSStatus {
        real.unlisten(object, selector, listener)
    }
}

/// Processes that never say who they are, as the server's identity of one with no bundle id.
private struct NoBundle: ProcessAudio {
    func processes() throws -> [AudioObjectID] { [1, 2] }
    func identity(_ process: AudioObjectID) throws -> (bundleID: String, pid: pid_t)? { nil }
    func runsInput(_ process: AudioObjectID) throws -> Bool { true }
    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) throws {}
    func unlisten(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) -> OSStatus { noErr }
}

// The adapter names this test's own process though it has no bundle id, its pid read before the no-bundle-id rule, and leaves
// another process with no bundle id out, as the server's identity does.
// spec: detection R1
@Test func theAdapterNamesThisProcessWithNoBundleIdAndLeavesAnotherOut() throws {
    let here = NamedHere(real: NoBundle(), pid: { $0 == 1 ? getpid() : getpid() + 1 })
    #expect(try here.identity(1)?.bundleID == "held-by-test")
    #expect(try here.identity(2) == nil)
}

private final class Told: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [[String]?] = []
    func append(_ value: [String]?) { lock.withLock { values.append(value) } }
    var last: [String]? { lock.withLock { values.last ?? nil } }
    var count: Int { lock.withLock { values.count } }
}

/// Waits up to `seconds` for `done`, and says how long it took.
private func waited(_ seconds: Double, _ done: () -> Bool) async throws -> Duration? {
    let start = ContinuousClock.now
    while ContinuousClock.now - start < .seconds(seconds) {
        if done() { return ContinuousClock.now - start }
        try await Task.sleep(for: .milliseconds(20))
    }
    return nil
}

// The watch on the real audio server sees this process open the default microphone and let go of it, by the server's
// notifications alone (docs/specs/detection.md R1, R7). It opens the microphone for about a second and drops its
// samples; it records nothing and plays nothing.
// spec: detection R1 R7
@Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_HW_TESTS"] == "1", "opens the default microphone; DELIA_HW_TESTS=1"))
func theWatchSeesAProcessTakeAndLetGoOfTheMicrophone() async throws {
    let told = Told()
    // `own: 0`: this process counts here, as another app's would.
    let watch = MicrophoneWatch(audio: NamedHere(), own: 0) { told.append($0) }
    defer { watch.stop() }
    #expect(try await waited(5) { told.count > 0 } != nil, "the watch tells what it found at its start")
    #expect(told.last?.contains("held-by-test") == false)
    let engine = AVAudioEngine()
    engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { _, _ in }
    try engine.start()
    let taken = try await waited(10) { told.last?.contains("held-by-test") == true }
    engine.stop(); engine.inputNode.removeTap(onBus: 0)
    let took = try #require(taken, "opening the microphone woke the watch, which named this process")
    print("named \(took) after the microphone opened")
    let gone = try #require(try await waited(5) { told.last?.contains("held-by-test") == false }, "letting go woke the watch")
    print("let go \(gone) after the microphone closed")
}

/// The reads that failed, by kind and status, and how many processes the list held; never a process's name.
private final class Failed: Sendable {
    private let state = Mutex<(kinds: [String: [OSStatus]], processes: Int)>(([:], 0))
    func add(_ kind: String, _ error: Error) { state.withLock { $0.kinds[kind, default: []].append(halStatus(error) ?? 0) } }
    func listed(_ count: Int) { state.withLock { $0.processes = count } }
    /// Forgets what the watch's own start read, so only the fresh read is counted.
    func reset() { state.withLock { $0 = ([:], 0) } }
    var processes: Int { state.withLock { $0.processes } }
    /// "none", or each kind with its count and statuses as numbers: "bundle id 3 [2003332927, 2003332927, 560947818]".
    var summary: String {
        state.withLock { state in
            state.kinds.isEmpty ? "none" : state.kinds.keys.sorted().map { "\($0) \(state.kinds[$0]!.count) \(state.kinds[$0]!.sorted())" }.joined(separator: "; ")
        }
    }
}
/// The real audio server, each failed read counted by its kind: the list, a process's pid, its bundle id, its input.
private struct Counted: ProcessAudio {
    let real = HALProcesses(), failed: Failed
    func processes() throws -> [AudioObjectID] {
        do { let all = try real.processes(); failed.listed(all.count); return all } catch { failed.add("list", error); throw error }
    }
    func identity(_ process: AudioObjectID) throws -> (bundleID: String, pid: pid_t)? {
        do { _ = try halRead(process, kAudioProcessPropertyPID, initial: pid_t(-1)) } catch { failed.add("pid", error); throw error }
        do { return try real.identity(process) } catch { failed.add("bundle id", error); throw error }
    }
    func runsInput(_ process: AudioObjectID) throws -> Bool {
        do { return try real.runsInput(process) } catch { failed.add("input", error); throw error }
    }
    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) throws {
        try real.listen(object, selector, listener)
    }
    func unlisten(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) -> OSStatus {
        real.unlisten(object, selector, listener)
    }
}

// The watch's fresh read (docs/specs/detection.md R5) on the real audio server: the process list, every process's identity and
// its input, read now. It opens no device and plays nothing. It must answer with the processes holding the microphone; it
// prints only numbers: how many processes there were and hold it, and each kind of read that failed with its statuses, a
// process that vanished (`kAudioHardwareBadObjectError`) among them, which the read leaves out.
// spec: detection R5
@Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_HW_TESTS"] == "1", "reads the audio server's processes; DELIA_HW_TESTS=1"))
func theFreshReadNamesEveryProcessOrVanishes() async throws {
    let failed = Failed()
    let watch = MicrophoneWatch(audio: Counted(failed: failed), own: getpid()) { _ in }
    defer { watch.stop() }
    watch.queue.sync {} // the watch's own start has read the server
    failed.reset()
    let answer = await withCheckedContinuation { (done: CheckedContinuation<FreshRead, Never>) in watch.recheck { done.resume(returning: $0) } }
    let holding = if case .holding(let ids) = answer { "\(ids.count)" } else { "failed" }
    print("fresh read: processes \(failed.processes), holding \(holding), failed reads \(failed.summary)")
    #expect(answer != .failed)
}
