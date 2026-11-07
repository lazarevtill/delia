import Observation

/// Window-level view state the controls share.
@MainActor @Observable final class UIState {
    /// The window is open, visible (its occlusion state) and not miniaturized; the elapsed time ticks only then.
    var windowOnScreen = false
    /// The note page's transcript: the inspector, or inline in a narrow window (the toolbar and View > Show Transcript).
    var showTranscript = true
    /// What the last note action said (an export, a failed Retry); cleared when another note shows.
    var noteMessage = ""
}
