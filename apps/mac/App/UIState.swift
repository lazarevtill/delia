import Observation

/// Window-level view state the controls share.
@MainActor @Observable final class UIState {
    /// The window is open, visible (its occlusion state) and not miniaturized; the elapsed time ticks only then.
    var windowOnScreen = false
    /// The note whose controls show the headphones tip now (recording R41; `AppRuntime.tipAppeared`).
    var tipNote: String?
    /// The notes that showed it during this launch, at once; `settings.json` keeps them for the next, in its turn.
    var tipSeen: Set<String> = []
}
