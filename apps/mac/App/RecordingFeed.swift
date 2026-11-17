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
    /// The live transcript's last failure code (`liveWarning`), until a newer live publication is saved.
    var liveWarning: String?
    /// The last saved live publication's sequence (`liveSequence`); only a higher one shows live work is saved again.
    var liveSequence = 0
    var paused: Bool { pauseState == .paused }
}

@MainActor @Observable final class RecordingFeed {
    private(set) var summary: RecordingSummary?
    /// A recording note updates its summary, and starts one only when `starts`: only the recording controller's own
    /// publications start it, so a note another reader publishes recording, as one a failed launch recovery left for the
    /// next launch (recording R22), never shows as a recording. The same note in any other status ends it.
    func noteChanged(_ note: StoredNote, starts: Bool) {
        if note.header.status == .recording {
            guard starts || summary?.noteID == note.header.id else { return }
            var next = summary?.noteID == note.header.id ? summary! : RecordingSummary(noteID: note.header.id, startMs: note.header.startMs)
            next.startMs = note.header.startMs
            if let newest = note.body.lines.filter({ $0.id.hasPrefix("live-") }).max(by: { $0.startMs < $1.startMs })?.text { next.newestLine = newest }
            if let sequence = note.header.liveSequence, sequence > next.liveSequence { next.liveSequence = sequence; next.liveWarning = nil }
            if next != summary { summary = next }
        } else if summary?.noteID == note.header.id {
            summary = nil
        }
    }
    func pauseStateChanged(_ state: RecordingController.PauseState) { if var s = summary, s.pauseState != state { s.pauseState = state; summary = s } }
    func liveWarning(_ code: String) { if var s = summary, s.liveWarning != code { s.liveWarning = code; summary = s } }
    func ended() { summary = nil }
}
