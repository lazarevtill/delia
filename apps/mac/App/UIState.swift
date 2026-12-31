import DeliaCore
import Observation
import SwiftUI

/// Window-level view state the controls share.
@MainActor @Observable final class UIState {
    /// The window is open, visible (its occlusion state) and not miniaturized; the elapsed time ticks only then.
    var windowOnScreen = false
    /// The main window exists, seen or covered: Ask reads its plan only then (ask R3).
    var windowOpen = false
    /// The sheets open on the main window now (Import's panel, an alert): macOS's calendar dialog waits
    /// for them (calendar R9).
    var sheets = 0
    /// The note page's transcript: the inspector, or inline in a narrow window (the toolbar and View > Show Transcript).
    var showTranscript = true
    /// The transcript's height on screen, which open Speaker insights take at most half of (insights R2).
    var transcriptHeight = 0.0
    /// What the last note action said (an export, a failed Retry); cleared when another note shows.
    var noteMessage = ""
    /// The last two speakers made one on the note page and the line it was asked from, for its Undo there until another note
    /// shows, another merge or a new transcript (note R19).
    var merged: (note: String, line: String, merge: SpeakerMerge)?
    /// Recording R31: whether a WAV of a note the page showed is in its folder, as last read or as its Delete audio left it.
    var audioOnDisk: [String: Bool] = [:]
    /// Recording R31: counts the Delete audio clicks that ended, by note, so that note's player alone opens again over audio no
    /// move took.
    var audioDeletes: [String: Int] = [:]
    /// The Meetings page shows its month in place of its list, until Quit (calendar R16).
    var meetingsMonth = false
    /// The find bar of the note page's transcript (note R26).
    let find = TranscriptFind()
    /// The line a time last showed in its note's transcript, marked there while no line is heard (summary R22).
    var shownLine: (note: String, line: String)?
    /// The summary template the user chose on each note's page, kept while the window lives (summary R16).
    var pickedTemplates: [String: PickedTemplate] = [:]
    /// Note `id`'s choice, for its Summary in either layout.
    func pickedTemplate(_ id: String) -> Binding<PickedTemplate?> {
        Binding(get: { self.pickedTemplates[id] }, set: { self.pickedTemplates[id] = $0 })
    }
    /// The language the user chose on each note's Summary for its runs to write in, by its code; none is the call's own (summary
    /// R2). Kept while the window lives, never saved.
    var pickedLanguages: [String: String] = [:]
    /// Text has the cursor in the key window (`TextFocus`): the menu's Move to Trash is off and leaves ⌘⌫ to the text.
    var textFocused = false
    /// The notes whose transcript takes no change of the user's while Transcribe Again decides and is admitted (note R20).
    var transcriptClosed: Set<String> = []
    /// The edits open now, a title, a line's words or a speaker's name, each registered by its field while it is open: each
    /// ends as Return would and queues its save. Quit ends them all first, Transcribe Again its note's line (note R12, R18 to
    /// R20). Keys: `title`, `line <note>`, `speaker <note>`.
    @ObservationIgnored var openEdits: [String: @MainActor () -> Void] = [:]
    /// Ends every open edit; their saves are queued in the note saver's chain before this returns.
    func finishEdits() { for finish in Array(openEdits.values) { finish() } }
    /// The note whose controls show the headphones tip now (recording R41; `AppRuntime.tipAppeared`).
    var tipNote: String?
    /// The notes that showed it during this launch, at once; `settings.json` keeps them for the next, in its turn.
    var tipSeen: Set<String> = []
    /// Where the welcome screen's Get started is: not clicked yet, asking for the microphone, or for the call's sound.
    var welcomeStep = WelcomeStep.intro
    /// Launch recovery and its initial disk sweep ended successfully.
    var captureRecovered = false
    /// Home's "Ready" has shown and faded during this launch.
    var readyFaded = false
    /// Search R3: the sidebar's field while the window shows it, and ⌘K asked for its cursor before it was there (shortcuts R7).
    @ObservationIgnored weak var sidebarField: NSSearchField?
    @ObservationIgnored var sidebarSearchAsked = false
    /// Reveal the requested section once, without changing the chosen engine or access to calls.
    enum SettingsSection: Hashable { case aiApps, summaries, troubleshooting }
    struct SettingsRequest: Equatable {
        let section: SettingsSection
        let id = UUID() // The same link can be used again before the previous request settles.
    }
    var settingsRequest: SettingsRequest?
    func openSettings(_ section: SettingsSection, using open: OpenSettingsAction) {
        settingsRequest = SettingsRequest(section: section)
        open()
    }
    /// Search R3: the words Ask about this takes to Home's Ask, until its field takes them.
    var askFill: String?
    /// What VoiceOver hears without moving, as an answer comes or Up and Down reach an option (search R3); the UI tests hold it.
    @ObservationIgnored var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    /// The split view's columns: the sidebar shown or hidden, by its toggle or by ⌘K (shortcuts R7).
    var sidebarColumns = NavigationSplitViewVisibility.automatic
}

enum WelcomeStep: Equatable { case intro, microphone, callSound, assistants, finishing }
