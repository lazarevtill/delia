import Observation

/// Window-level view state the controls share.
@MainActor @Observable final class UIState {
    /// The window is open, visible (its occlusion state) and not miniaturized; the elapsed time ticks only then.
    var windowOnScreen = false
    /// The note page's transcript: the inspector, or inline in a narrow window (the toolbar and View > Show Transcript).
    var showTranscript = true
    /// What the last note action said (an export, a failed Retry); cleared when another note shows.
    var noteMessage = ""
    /// Text has the cursor in the key window (`TextFocus`): the menu's Move to Trash is off and leaves ⌘⌫ to the text.
    var textFocused = false
    /// The notes whose transcript takes no change of the user's while Transcribe Again decides and is admitted (note R20).
    var transcriptClosed: Set<String> = []
    /// Per note, ends the line edit open in its transcript, saving what was typed as Return would; the transcript view sets
    /// it while an edit is open, and Transcribe Again calls it first (note R20).
    @ObservationIgnored var finishEdit: [String: @MainActor () -> Void] = [:]
    /// The note whose controls show the headphones tip now (recording R41; `AppRuntime.tipAppeared`).
    var tipNote: String?
    /// The notes that showed it during this launch, at once; `settings.json` keeps them for the next, in its turn.
    var tipSeen: Set<String> = []
    /// Where the welcome screen's Get started is: not clicked yet, asking for the microphone, or for the call's sound.
    var welcomeStep = WelcomeStep.intro
    /// Home's "Ready" has shown and faded during this launch.
    var readyFaded = false
}

enum WelcomeStep: Equatable { case intro, microphone, callSound }
