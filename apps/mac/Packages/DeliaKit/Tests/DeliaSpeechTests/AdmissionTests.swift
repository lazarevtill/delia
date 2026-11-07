// The shared model admission (Mac design 4): an engine's ASR users share it, and the diarizer loads alone and never
// while recording.
import Testing
@testable import DeliaSpeech

/// Waits up to five seconds until exactly `count` requests are queued.
private func queued(_ admission: ModelAdmission, _ count: Int) async throws {
    let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(5))
    while await admission.waitingCount != count {
        try #require(clock.now < deadline, "\(count) request(s) queued within 5 s")
        try await Task.sleep(for: .milliseconds(1))
    }
}

// spec: recording R33
@Test func diarizerLoadsAloneAndNeverWhileRecording() async throws {
    let admission = ModelAdmission()
    let live = try await admission.acquire(.asr("ultra", live: true))
    let run = try await admission.acquire(.asr("ultra", live: false))
    let other = Task { try await admission.acquire(.asr("other", live: false)) }
    try await queued(admission, 1)
    other.cancel()
    await #expect(throws: CancellationError.self) { try await other.value }
    try await queued(admission, 0)
    await admission.recordingChanged(true)
    let diarizer = Task { try await admission.acquire(.diarizer("diarizer")) }
    try await queued(admission, 1)
    await admission.release(live); await admission.release(run)
    #expect(await admission.waitingCount == 1)
    #expect(await admission.occupancy().isEmpty)
    await admission.recordingChanged(false)
    let admitted = try await diarizer.value
    #expect(await admission.occupancy() == [.diarizer("diarizer")])
    let asr = Task { try await admission.acquire(.asr("ultra", live: true)) }
    try await queued(admission, 1)
    #expect(await admission.occupancy() == [.diarizer("diarizer")])
    await admission.release(admitted)
    _ = try await asr.value
    #expect(await admission.occupancy() == [.asr("ultra", live: true)])
}
