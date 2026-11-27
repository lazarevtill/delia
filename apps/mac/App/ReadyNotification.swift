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
@MainActor protocol Notifier: AnyObject {
    /// Whether macOS shows Delia's notifications: nil while Delia was never asked.
    func allowed() async -> Bool?
    /// Asks macOS; whether it shows them.
    func ask() async -> Bool
    func post(_ post: ReadyPost)
    /// Told the note id of a notification the user clicked.
    var clicked: @MainActor (String) -> Void { get set }
}

/// Tests' and check launches' notifier: it asks macOS nothing and shows nothing, and keeps what it would post.
@MainActor final class HeldNotifier: Notifier {
    /// macOS's answer so far, and the answer an ask gets.
    var answer: Bool?
    var grants = true
    private(set) var asks = 0
    private(set) var posts: [ReadyPost] = []
    var clicked: @MainActor (String) -> Void = { _ in }
    func allowed() async -> Bool? { answer }
    func ask() async -> Bool { asks += 1; answer = grants; return grants }
    func post(_ post: ReadyPost) { posts.append(post) }
}

@MainActor @Observable final class ReadyNotification {
    /// macOS keeps Delia's notifications off, as last read: Settings says so, with the way to its settings.
    private(set) var refused = false
    @ObservationIgnored let notifier: any Notifier
    /// System Settings' Notifications page for Delia.
    @ObservationIgnored let settingsURL: URL?
    /// Opens a note in the window, as the island's Open note does; the app sets it.
    @ObservationIgnored var open: @MainActor (String) -> Void = { _ in }
    /// The last note's decision, which a test awaits.
    @ObservationIgnored private(set) var posting: Task<Void, Never>?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let recording: RecordingController
    /// macOS's one question this launch: every note due while macOS has no answer takes it, so it is asked once.
    @ObservationIgnored private var asking: Task<Bool, Never>?
    /// Whether the launch's listing ended; a click before it waits in `waiting`.
    @ObservationIgnored private var listed = false
    @ObservationIgnored private var waiting: String?

    init(notifier: any Notifier, settings: AppSettings, recording: RecordingController, settingsURL: URL?) {
        self.notifier = notifier; self.settings = settings; self.recording = recording; self.settingsURL = settingsURL
        notifier.clicked = { [weak self] in self?.clicked($0) }
    }

    /// A run saved `note` ready (`connectNotes`): one notification, unless the switch is off or something records, from
    /// Record's click on, paused or not, as the island drops notes-ready for a recording; nothing waits to post it later.
    func noteReady(_ note: StoredNote) {
        guard settings.value.readyNotification, recording.state == .idle else { return }
        let post = ReadyPost(id: note.header.id, title: S.islandNotesReady(), body: note.header.title)
        posting = Task { if await allows() { notifier.post(post) } }
    }
    /// Whether macOS shows Delia's notifications, asking it when it was never asked; its answer is kept for Settings.
    private func allows() async -> Bool {
        var allowed = await notifier.allowed()
        if allowed == nil {
            let ask = asking ?? Task { await notifier.ask() }
            asking = ask
            allowed = await ask.value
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
