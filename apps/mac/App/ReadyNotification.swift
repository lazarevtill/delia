// Spec: docs/specs/recording.md
// The ready notification on the Mac (recording R44): the publication that shows notes-ready on the island also posts one
// notification, "Notes ready" over the note's title, while its switch is on and nothing records, from Record's click on,
// paused or not. macOS is asked the first time one is due and it was never asked; its refusal is the user's, and Settings says
// so. A click opens the note, also one that launched Delia, once its notes are listed. macOS's notifications are behind
// `Notifier`: the app's is `SystemNotifier`; tests and check launches hold `HeldNotifier`, which asks macOS nothing and shows
// nothing.

import AppKit
import DeliaCore
import DeliaStore
import Observation
import SwiftUI

/// One notification: under the note's id, so a later one for the same note replaces it; its title and its body.
struct ReadyPost: Equatable, Sendable { let id: String, title: String, body: String }

/// macOS's notifications for Delia.
@MainActor protocol Notifier: AnyObject, Sendable {
    /// Whether macOS shows Delia's notifications: nil while Delia was never asked.
    func allowed() async -> Bool?
    /// Asks macOS while `due` still holds, read right before the request with no wait between; `allowed()` then reads its
    /// answer, or nil when the request failed or was not made.
    func ask(if due: () -> Bool) async
    func post(_ post: ReadyPost)
    /// Told the note id of a notification the user clicked.
    var clicked: @MainActor (String) -> Void { get set }
}

/// Tests' and check launches' notifier: it asks macOS nothing and shows nothing, and keeps what it would post.
@MainActor final class HeldNotifier: Notifier {
    /// macOS's answer so far, and the answer an ask gets; a failing ask leaves macOS unasked, as a request that fails does.
    var answer: Bool?
    var grants = true
    var fails = false
    /// Held by a test: the status read, the ask's entry (before it reads `due`) and its answer wait for them.
    var holdStatus: @MainActor () async -> Void = {}
    var holdAsk: @MainActor () async -> Void = {}
    var holdAnswer: @MainActor () async -> Void = {}
    private(set) var asks = 0
    private(set) var posts: [ReadyPost] = []
    var clicked: @MainActor (String) -> Void = { _ in }
    func allowed() async -> Bool? { await holdStatus(); return answer }
    func ask(if due: () -> Bool) async {
        await holdAsk()
        guard due() else { return }
        asks += 1; await holdAnswer()
        if !fails { answer = grants }
    }
    func post(_ post: ReadyPost) { posts.append(post) }
}

/// Recording R44: the stand-in for any check data folder, from an argument or from saved defaults, the UI check's runtime and
/// any other check launch, so no check asks macOS or posts; `real` is made only for a launch that is none of them.
@MainActor func readyNotifier(checkData: Bool, synthetic: Bool, launch: [String], real: () -> any Notifier) -> any Notifier {
    checkData || synthetic || isCheckLaunch(launch) ? HeldNotifier() : real()
}

/// Recording R44: a response macOS hands the notification centre's delegate, on a queue of its own, as the delegate read it: a
/// click on the notification itself hands its identifier, the note's id, to `notifier.clicked` on the main actor; `done`,
/// macOS's completion handler, is called once, at once. The delegate's whole body is one call of it.
func forwardClick(id: String, isDefaultAction: Bool, to notifier: any Notifier, done: () -> Void) {
    if isDefaultAction { Task { @MainActor in notifier.clicked(id) } }
    done()
}

/// Recording R44: a click on a ready notification shows the window on its note; `show` is the window's own showing. The app
/// delegate and the test runtime both connect it here.
@MainActor func connectReadyClicks(_ ready: ReadyNotification, show: @escaping @MainActor () -> Void) { ready.show = show }

@MainActor @Observable final class ReadyNotification {
    /// macOS keeps Delia's notifications off, as last read: Settings says so, with the way to its settings.
    private(set) var refused = false
    @ObservationIgnored let notifier: any Notifier
    /// System Settings' Notifications page for Delia.
    @ObservationIgnored let settingsURL: URL?
    /// Shows the window, for a click's note; the app sets it.
    @ObservationIgnored var show: @MainActor () -> Void = {}
    /// The last note's decision, which a test awaits.
    @ObservationIgnored private(set) var posting: Task<Void, Never>?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let recording: RecordingController
    /// The notes waiting for macOS's open question, nil while none is open: a note due while it is open takes it, so it is
    /// asked once.
    @ObservationIgnored private var waitingForAnswer: [CheckedContinuation<Void, Never>]?
    /// Whether the launch's listing ended; a click before it waits in `waiting`.
    @ObservationIgnored private var listed = false
    @ObservationIgnored private(set) var waiting: String?
    @ObservationIgnored private let library: NotesLibrary

    init(notifier: any Notifier, settings: AppSettings, recording: RecordingController, library: NotesLibrary, settingsURL: URL?) {
        self.notifier = notifier; self.settings = settings; self.recording = recording; self.library = library; self.settingsURL = settingsURL
        notifier.clicked = { [weak self] in self?.clicked($0) }
    }

    /// A run saved `note` ready (`connectNotes`): one notification, while it is due: the switch on and no recording since
    /// the note became ready, from Record's click on, paused or not, as the island drops notes-ready for a recording. It is read
    /// again after each wait, before macOS is asked and right before the post, so a note no longer due is dropped, never
    /// posted later.
    func noteReady(_ note: StoredNote) {
        let generation = recording.generation
        let due = { self.settings.value.readyNotification && self.recording.state == .idle && self.recording.generation == generation }
        guard due() else { return }
        let post = ReadyPost(id: note.header.id, title: S.islandNotesReady(), body: note.header.title)
        posting = Task { if await allows(while: due), due() { notifier.post(post) } }
    }
    /// Whether macOS shows Delia's notifications, asking it when it was never asked, only while the note is still `due`, which
    /// the notifier reads right before the request; the notes due while the question is open wait for the same one. Its
    /// answer is kept for Settings.
    private func allows(while due: () -> Bool) async -> Bool {
        var allowed = await notifier.allowed()
        if allowed == nil, due() {
            if waitingForAnswer != nil {
                await withCheckedContinuation { waitingForAnswer?.append($0) }
            } else {
                waitingForAnswer = []
                await notifier.ask(if: due)
                waitingForAnswer?.forEach { $0.resume() }; waitingForAnswer = nil
            }
            // macOS's answer, not the request's: one that failed or was not made leaves it unasked, which is no refusal, and the
            // next note due asks.
            allowed = await notifier.allowed()
        }
        refused = allowed == false
        return allowed == true
    }
    /// Settings shows: macOS's answer read again, as the user may have changed it in System Settings.
    func refresh() async { refused = await notifier.allowed() == false }
    /// A click on the notification of note `id`: the note opens, once the notes are listed when the click launched Delia.
    func clicked(_ id: String) { if listed { open(id) } else { waiting = id } }
    /// The launch's listing ended: a click that came before it opens its note now.
    func notesListed() {
        listed = true
        if let id = waiting { waiting = nil; open(id) }
    }
    /// The window shows on note `id`, as the island's Open note shows it; a note no longer listed, gone or moved to the Trash,
    /// opens nothing. After a listing that failed, the list is unknown, so the note is read by its id.
    private func open(_ id: String) {
        guard library.listFailed || library.rows.contains(where: { $0.id == id }) else { return }
        show()
        Task { await library.select(id) }
    }
}

/// Settings › General's switch for the ready notification (recording R44), saved before it is taken; one that cannot be saved
/// changes nothing and says so. While macOS keeps Delia's notifications off and the switch is on, one line says so, with Open
/// System Settings, which opens macOS's Notifications page for Delia through the link seam a check launch holds. macOS's answer
/// is read again each time Settings shows and each time Delia comes to the front.
struct ReadyNotificationRows: View {
    let runtime: AppRuntime
    @State private var failed = false
    var body: some View {
        let ready = runtime.ready, on = runtime.appSettings.value.readyNotification
        Group {
            Toggle(S.settingsReadyNotification(), isOn: Binding(get: { on }, set: { on in
                runtime.settingsWork.run {
                    do { try await runtime.appSettings.update { $0.readyNotification = on }; failed = false }
                    catch { appLog.error("settings-save-failed"); failed = true }
                }
            }))
            if failed { Text(S.captureChoiceNotSaved()).font(.caption) }
            if on && ready.refused {
                Text(S.settingsReadyNotificationOffMac()).font(.caption)
                Button(S.captureOpenSettings()) { if let url = ready.settingsURL { runtime.noteSummary.openLink(url) } }
            }
        }
        .task { await ready.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await ready.refresh() } }
    }
}
