import Foundation
import Observation

/// Plan 3's live-view visibility input is the OR of the recording note's transcript, while its window is on screen,
/// and the island's hover card (Mac design 6, recording R34). Any other note's transcript is reading, not live demand.
@MainActor @Observable final class LiveVisibility {
    var recordingNoteID: String? { didSet { send() } }
    private var inspectorNoteID: String?
    private var inspectorPresented = false
    private var windowOnScreen = false
    private var hoverCardVisible = false
    private var last = false
    private let sink: (Bool) -> Void
    init(_ sink: @escaping (Bool) -> Void) { self.sink = sink }
    /// The note page's transcript, in the inspector or inline: which note it shows and whether it is shown.
    func inspector(noteID: String?, presented: Bool) { inspectorNoteID = noteID; inspectorPresented = presented; send() }
    /// Visible occlusion state and not miniaturized; false when the window closes.
    func window(onScreen: Bool) { windowOnScreen = onScreen; send() }
    func hoverCard(_ visible: Bool) { hoverCardVisible = visible; send() }
    var value: Bool { recordingNoteID != nil && ((inspectorPresented && windowOnScreen && inspectorNoteID == recordingNoteID) || hoverCardVisible) }
    private func send() { let now = value; guard now != last else { return }; last = now; sink(now) }
}
