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
    /// Detection R5: the line the next recording's summary starts with in place of its live line, once, until a recording ends,
    /// and how long it shows.
    @ObservationIgnored private var carried: (line: String, ms: Int)?
    /// The carried line on the summary now, and its time, which ends it as its first live line, a live failure or the recording's
    /// end do.
    @ObservationIgnored private var showing: (noteID: String, line: String, time: Task<Void, Never>)?
    /// The carried line's wait; tests hold it.
    @ObservationIgnored var sleep: @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }
    /// A recording note updates its summary, and starts one only when `starts`: only the recording controller's own
    /// publications start it, so a note another reader publishes recording, as one a failed launch recovery left for the
    /// next launch (recording R22), never shows as a recording. The same note in any other status ends it.
    func noteChanged(_ note: StoredNote, starts: Bool) {
        if note.header.status == .recording {
            guard starts || summary?.noteID == note.header.id else { return }
            let fresh = summary?.noteID != note.header.id
            var next = fresh ? RecordingSummary(noteID: note.header.id, startMs: note.header.startMs, newestLine: carried?.line ?? "") : summary!
            if fresh { showCarried(on: note.header.id) }
            next.startMs = note.header.startMs
            if let newest = note.body.lines.filter({ $0.id.hasPrefix("live-") }).max(by: { $0.startMs < $1.startMs })?.text {
                next.newestLine = newest; showing?.time.cancel(); showing = nil
            }
            if let sequence = note.header.liveSequence, sequence > next.liveSequence { next.liveSequence = sequence; next.liveWarning = nil }
            if next != summary { summary = next }
        } else if summary?.noteID == note.header.id {
            summary = nil
        }
    }
    func pauseStateChanged(_ state: RecordingController.PauseState) { if var s = summary, s.pauseState != state { s.pauseState = state; summary = s } }
    func liveWarning(_ code: String) { dropCarried(); if var s = summary, s.liveWarning != code { s.liveWarning = code; summary = s } }
    func ended() { summary = nil; carried = nil; showing?.time.cancel(); showing = nil }
    /// Detection R5: the next call's recording shows why the last one ended for `ms`, until its first live line replaces it, or a
    /// live failure's line does.
    func carry(_ line: String, for ms: Int) { carried = (line, ms) }
    /// The carried line now shows on the new summary of `id`, timed.
    private func showCarried(on id: String) {
        showing?.time.cancel(); showing = nil
        guard let carry = carried else { return }
        carried = nil
        let sleep = sleep
        showing = (id, carry.line, Task { [weak self] in
            guard (try? await sleep(carry.ms)) != nil, !Task.isCancelled else { return }
            self?.dropCarried()
        })
    }
    /// The carried line goes from the summary showing it.
    private func dropCarried() {
        guard let shown = showing else { return }
        showing = nil; shown.time.cancel()
        if var s = summary, s.noteID == shown.noteID, s.newestLine == shown.line { s.newestLine = ""; summary = s }
    }
}
