// The shared model admission (Mac design 4): an engine's ASR users share it, and the diarizer loads alone and never
// while recording.
import Testing
@testable import DeliaSpeech

// spec: recording R33
@Test func diarizerLoadsAloneAndNeverWhileRecording() async throws {
    let admission = ModelAdmission()
    let live = try await admission.acquire(.asr("ultra", live: true))
    let run = try await admission.acquire(.asr("ultra", live: false))
    let other = Task { try await admission.acquire(.asr("other", live: false)) }
    other.cancel()
    await #expect(throws: CancellationError.self) { try await other.value }
    await admission.recordingChanged(true)
    let diarizer = Task { try await admission.acquire(.diarizer("diarizer")) }
    await admission.release(live); await admission.release(run)
    for _ in 0..<1000 { await Task.yield() }
    #expect(await admission.occupancy().isEmpty)
    await admission.recordingChanged(false)
    let admitted = try await diarizer.value
    #expect(await admission.occupancy() == [.diarizer("diarizer")])
    let asr = Task { try await admission.acquire(.asr("ultra", live: true)) }
    for _ in 0..<1000 { await Task.yield() }
    #expect(await admission.occupancy() == [.diarizer("diarizer")])
    await admission.release(admitted)
    _ = try await asr.value
    #expect(await admission.occupancy() == [.asr("ultra", live: true)])
}
