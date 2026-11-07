// What the menu (and later the island) knows about the recording, keyed by its note id (Mac design 6). Fed by the
// recording controller's publications and by the transcription's saved notes; never read from the selected note.

import DeliaCore
import DeliaStore
import Observation

struct RecordingSummary: Equatable {
    var noteID: String
    var startMs: Int64
    var pauseState: RecordingController.PauseState = .running
    var newestLine = ""
    var paused: Bool { pauseState == .paused }
}

@MainActor @Observable final class RecordingFeed {
    private(set) var summary: RecordingSummary?
    /// A recording note starts or updates the summary; the same note in any other status ends it.
    func noteChanged(_ note: StoredNote) {
        if note.header.status == .recording {
            var next = summary?.noteID == note.header.id ? summary! : RecordingSummary(noteID: note.header.id, startMs: note.header.startMs)
            next.startMs = note.header.startMs
            next.newestLine = note.body.lines.filter { $0.id.hasPrefix("live-") }.max(by: { $0.startMs < $1.startMs })?.text ?? next.newestLine
            if next != summary { summary = next }
        } else if summary?.noteID == note.header.id {
            summary = nil
        }
    }
    func pauseStateChanged(_ state: RecordingController.PauseState) { if var s = summary, s.pauseState != state { s.pauseState = state; summary = s } }
    func ended() { summary = nil }
}
