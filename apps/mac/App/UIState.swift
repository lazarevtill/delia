import Observation

/// Window-level view state the controls share.
@MainActor @Observable final class UIState {
    /// The window is open, visible (its occlusion state) and not miniaturized; the elapsed time ticks only then.
    var windowOnScreen = false
}
