import Observation

/// Window-level view state the controls share.
@MainActor @Observable final class UIState {
    /// The window is open, visible (its occlusion state) and not miniaturized; the elapsed time ticks only then.
    var windowOnScreen = false
    /// The headphones tip shows once per note while Delia runs (recording R41): the notes whose controls showed it, and
    /// the one showing it now.
    private(set) var tipNotes: Set<String> = []
    private(set) var tipNote: String?
    func tipAppeared(_ id: String) { if tipNotes.insert(id).inserted { tipNote = id } }
    func tipDisappeared(_ id: String) { if tipNote == id { tipNote = nil } }
}
