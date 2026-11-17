@testable import DeliaAudio
import AVFAudio
import CoreAudio
import Darwin
import Foundation
import Testing

/// The real audio server, with this test's own process named `held-by-test`: a command-line test may have no bundle id.
private struct NamedHere: ProcessAudio {
    let real = HALProcesses()
    func processes() throws -> [AudioObjectID] { try real.processes() }
    func identity(_ process: AudioObjectID) -> (bundleID: String, pid: pid_t)? {
        real.identity(process).map { $0.pid == getpid() ? ("held-by-test", $0.pid) : $0 }
    }
    func runsInput(_ process: AudioObjectID) throws -> Bool { try real.runsInput(process) }
    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) throws {
        try real.listen(object, selector, listener)
    }
    func unlisten(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) -> OSStatus {
        real.unlisten(object, selector, listener)
    }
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
