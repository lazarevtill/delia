// What the island shows and when (Mac design 6): recording, then a meeting's prompt (detection R4) or a calendar meeting's
// heads-up (calendar R12), one at a time, then notes-ready, then at rest at the notch (recording R42), or hidden with the view
// tree removed while rest is off; each in its form, open under the pointer, the prompt open on its own. The app feeds it
// state; it never starts anything by itself (recording R26).

import AppKit
import DeliaAudio
import DeliaCore
import DeliaStore
import Observation
import SwiftUI

struct IslandActions {
    var stop: () -> Void = {}
    var pause: () -> Void = {}
    var resume: () -> Void = {}
    /// Opens the note with this id in the window; nil opens the window as it is.
    var open: (String?) -> Void = { _ in }
    /// The open resting island's Record: the app's own Record, as Home's (recording R25, R26).
    var record: () -> Void = {}
    /// The prompt's Record, and its Not now, which its time up is too, for the offer it shows (detection R4, R5, calendar R12).
    var recordMeeting: (IslandOffer) -> Void = { _ in }
    var dismissMeeting: (IslandOffer) -> Void = { _ in }
}

/// A recording that stopped by itself (note R25): its note, its end, and for a stop after a long quiet its minutes (recording R34).
struct StoppedCall: Equatable, Sendable { let noteID: String; let endMs: Int64; var quietMinutes: Int? = nil }

/// What the island's one prompt offers: a meeting app's offer (detection R4), a calendar meeting about to start (calendar R12), or
/// the line of a recording that stopped by itself (note R25).
enum IslandOffer: Equatable, Sendable {
    case app(MeetingOffer), meeting(MeetingHeadsUp), stopped(StoppedCall)
    enum Kind: Equatable { case app, meeting, stopped }
    var kind: Kind {
        switch self {
        case .app: .app
        case .meeting: .meeting
        case .stopped: .stopped
        }
    }
    /// The app an app's offer names; nil for a meeting's.
    var app: String? { if case .app(let offer) = self { offer.app } else { nil } }
    /// The prompt's words, which name its panel and are announced: "Meeting detected · Zoom", "Starting soon · <title>" or
    /// "Stopped by itself: the call ended at 11:42.".
    var text: String {
        switch self {
        case .app(let offer): S.detectionPrompt(offer.app)
        case .meeting(let offer): S.calendarHeadsUp(offer.title)
        case .stopped(let call): stopLine(call.quietMinutes == nil ? .callEnded : .quiet, endMs: call.endMs, quietMinutes: call.quietMinutes) ?? ""
        }
    }
}

@MainActor @Observable final class IslandController {
    enum Phase: Equatable { case hidden, rest, prompt(IslandOffer), recording(RecordingSummary), ready(noteID: String) }
    private(set) var phase: Phase = .hidden
    /// Whether the island stays at the notch between recordings (recording R42); the app turns it on.
    private(set) var keepsRest = false
    private(set) var hovering = false
    /// The panel's occlusion state: on screen and not covered.
    private(set) var visible = false
    private var stopping = false
    private(set) var screen: ScreenInfo?
    /// Each source's state and level, read every `levelIntervalMs` only while the island is visible and recording.
    private(set) var sources: [SourceSnapshot] = []
    /// The last level read failed: no source state or level shows, only that they are unavailable, until a read works.
    private(set) var levelsUnavailable = false
    private(set) var readySince = Date()
    let presence: PresenceConfig
    @ObservationIgnored var actions: IslandActions
    /// The recording's levels; a failed read clears them and is logged once, until a read works again.
    @ObservationIgnored var levels: @MainActor () async throws -> [SourceSnapshot] = { [] }
    /// Told when the hover card opens or closes; the app ORs it into the live view's demand (recording R34).
    @ObservationIgnored var hoverCardChanged: (Bool) -> Void = { _ in }
    /// The screens and the pointer, read at each placement; tests pass their own.
    @ObservationIgnored var screens: @MainActor () -> [ScreenInfo] = { NSScreen.screens.compactMap(ScreenInfo.init) }
    @ObservationIgnored var pointer: @MainActor () -> CGPoint? = { NSEvent.mouseLocation }
    /// How long a meeting app's prompt shows with the pointer not over it (`promptSeconds`, detection R4), its sleep, the clock a
    /// heads-up runs to its meeting's start by (calendar R12) and its announcement (detection R8); tests pass their own.
    @ObservationIgnored var promptMs = 30_000
    @ObservationIgnored var now: @MainActor () -> Int64 = { nowMs() }
    @ObservationIgnored var sleep: @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }
    @ObservationIgnored var announce: @MainActor (String) -> Void = {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: $0, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    @ObservationIgnored private let makeView: (IslandController) -> AnyView
    @ObservationIgnored private var panel: IslandPanel?
    @ObservationIgnored private var levelTask: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// The prompt's time; once an app's is up with the pointer over the prompt, the prompt goes when the pointer leaves.
    @ObservationIgnored private var promptTask: Task<Void, Never>?
    @ObservationIgnored private var promptTimeUp = false
    /// Notes-ready due while a stop's line shows (note R25), the newest only, shown once the line ends.
    @ObservationIgnored private var pendingReady: String?
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var cardSent = false
    /// The island's outline in its panel's coordinates, which the view draws and the pointer is tracked in; nil while hidden.
    private(set) var outline: IslandGeometry?
    /// How often the island has closed, so the view draws each closed shape afresh, with nothing left of the opening spring.
    private(set) var closings = 0

    init(presence: PresenceConfig, actions: IslandActions, makeView: @escaping (IslandController) -> AnyView) {
        self.presence = presence; self.actions = actions; self.makeView = makeView
    }
    var hasPanel: Bool { panel != nil }
    var recording: RecordingSummary? { if case .recording(let s) = phase { s } else { nil } }
    /// The note whose meters Home can use without asking the audio writer for another snapshot.
    var levelNoteID: String? {
        guard visible, !stopping, let recording, !recording.paused else { return nil }
        return recording.noteID
    }
    /// The offer the prompt shows, nil while none shows.
    var prompt: IslandOffer? { if case .prompt(let offer) = phase { offer } else { nil } }
    var hoverCardVisible: Bool { hovering && visible && phase != .hidden }
    var form: IslandForm? { islandForm(phase, open: hoverCardVisible) }
    /// The top row: the notch, or its stand-in on a screen without one.
    var row: CGRect? { screen.map { islandRow(on: $0, sizes: presence.island) } }
    /// The sizes for what shows: with notes ready, each side is wide enough for its words on one line in the Mac's language.
    private var sizes: IslandSizes {
        var sizes = presence.island
        if case .ready = phase { sizes.compactSidePoints = max(sizes.compactSidePoints, readyWidth(S.islandNotesReady()) + 2 * sizes.cardInsetPoints) }
        return sizes
    }
    /// The mascot may move only while she shows: at rest, a still drawing in the peek until the island opens (recording R42).
    var mascotVisible: Bool { visible && (phase != .rest || hoverCardVisible) }
    /// A level read, a hide or the prompt's time is pending; never at rest.
    var scheduled: Bool { levelTask != nil || hideTask != nil || promptTask != nil }

    /// Recording wins over everything else; a pending hide is cancelled. A new recording chooses its screen again;
    /// the same recording only updates its summary.
    func showRecording(_ summary: RecordingSummary, stopping: Bool = false) {
        hideTask?.cancel(); hideTask = nil
        if prompt != nil { endPromptTime(); closings += 1 } // a recording replaces the prompt; it closes at once
        pendingReady = nil
        let previous = levelNoteID
        if self.stopping != stopping { self.stopping = stopping }
        if let current = recording, current.noteID == summary.noteID {
            if current != summary { phase = .recording(summary) }
            if previous != levelNoteID { restartLevels() }
            return
        }
        sources = []; levelsUnavailable = false; hovering = false // a new appearance, maybe on another screen
        phase = .recording(summary)
        screen = nil
        present()
        restartLevels()
        cardChanged()
    }
    /// Notes-ready shows only when no recording is on the island; its hide is owned and tied to this note.
    func showReady(noteID: String) {
        if prompt?.kind == .stopped { pendingReady = noteID; return } // it waits for the stop's line (note R25)
        guard recording == nil, prompt == nil else { return }
        hideTask?.cancel()
        if phase == .rest { screen = nil; hovering = false } // a new appearance, as from hidden
        phase = .ready(noteID: noteID); readySince = Date()
        present()
        cardChanged()
        let wait = presence.readyHideMs
        hideTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(wait))) != nil, let self, phase == .ready(noteID: noteID) else { return }
            hide()
        }
    }
    /// Back to rest while rest is on and the screen for it has a notch, otherwise gone: on a screen without one the
    /// island would sit over the menu bar's clicks (recording R42).
    func hide() {
        hideTask?.cancel(); hideTask = nil
        endPromptTime()
        guard keepsRest, chooseScreen(pointer: nil, screens: screens())?.notch.map({ $0.height > 0 }) == true else {
            phase = .hidden; dismiss(); return
        }
        levelTask?.cancel(); levelTask = nil
        sources = []; levelsUnavailable = false; hovering = false
        phase = .rest
        present()
        cardChanged()
    }
    /// An offer (detection R4, calendar R12): the prompt shows open on its own, never over a recording, over notes-ready and
    /// rest: an app's for `promptMs`, a meeting's until its start. It appears on the screen under the pointer, named and
    /// announced; a newer offer of either kind replaces it with its own time.
    func showPrompt(_ offer: IslandOffer) {
        guard recording == nil else { return }
        hideTask?.cancel(); hideTask = nil; pendingReady = nil
        if prompt == nil { screen = nil } // a new appearance, as a recording's
        phase = .prompt(offer)
        present()
        // A pointer already over the drawn prompt holds it, though no tracking area reports an entry for it.
        hovering = pointerOver()
        cardChanged()
        announce(offer.text)
        timePrompt()
    }
    /// The shown meeting's titles as last read (calendar R12), with no new appearance or announcement, timed again only when its
    /// start moved, as when the first of its meetings went; nothing while that offer is not the one shown.
    func updatePrompt(_ offer: IslandOffer) {
        guard case .meeting(let new) = offer, case .meeting(let shown)? = prompt, shown.id == new.id else { return }
        phase = .prompt(offer)
        panel?.title = offer.text
        if new.startMs != shown.startMs { timePrompt() }
    }
    /// The clock moved or the Mac woke (their notifications, or a test): a meeting's prompt is timed again to its start.
    func clockChanged() { if prompt?.kind == .meeting { timePrompt() } }
    /// The prompt's one timed task: an app's `promptMs`, after which the pointer over it holds it; a meeting's the time left to
    /// its start by `now`, which ends it also under the pointer, and which, firing early as the clock moved back, waits again.
    private func timePrompt() {
        endPromptTime()
        guard let offer = prompt else { return }
        let wait = if case .meeting(let meeting) = offer { Int(max(0, meeting.startMs - now())) } else { promptMs }
        let sleep = sleep
        promptTask = Task { [weak self] in
            guard (try? await sleep(wait)) != nil, !Task.isCancelled, let self else { return }
            promptTask = nil
            if case .meeting(let meeting)? = prompt, now() < meeting.startMs { return timePrompt() }
            if hovering, let kind = prompt?.kind, kind != .meeting { promptTimeUp = true } else { answerPrompt(record: false) }
        }
    }
    /// The prompt's Record or Not now, also when its time is up, for the offer it shows: detection takes it, and the
    /// prompt goes at once. A button passes the offer it was drawn with (`shown`): drawn for an offer since replaced or changed,
    /// as a heads-up's Open Delia once one of its meetings went, it does nothing.
    func answerPrompt(record: Bool, shown: IslandOffer? = nil) {
        guard let offer = prompt, shown == nil || shown == offer else { return }
        if offer.kind != .stopped { if record { actions.recordMeeting(offer) } else { actions.dismissMeeting(offer) } }
        endPrompt()
    }
    /// Note R25: the line of a recording that stopped by itself, as the island's one prompt, for `promptMs` and held while the
    /// pointer is over it, as an app's offer is. A heads-up showing keeps its place and the line is dropped; it shows over no
    /// recording but the stopped note's own, which gives way to it, its level reads ending. A newer stop's line drops the
    /// notes-ready waiting behind the last.
    func showStopped(_ call: StoppedCall) {
        guard prompt?.kind != .meeting, recording == nil || recording?.noteID == call.noteID else { return }
        if recording != nil {
            levelTask?.cancel(); levelTask = nil; sources = []; levelsUnavailable = false
            phase = .hidden; closings += 1 // the recording's island closes at once
        }
        showPrompt(.stopped(call))
    }
    /// A recording starting (note R25): the notes-ready waiting behind a stop's line goes, before the line ends.
    func dropWaitingReady() { pendingReady = nil }
    /// The stop's line's Open note, for the line it was drawn with: opens its note and ends the line; the note's notes-ready
    /// waiting behind it goes with it.
    func openStopped(_ shown: IslandOffer) {
        guard let offer = prompt, offer == shown, case .stopped(let call) = offer else { return }
        if pendingReady == call.noteID { pendingReady = nil }
        actions.open(call.noteID)
        endPrompt()
    }
    /// The offer is gone, taken, dropped or replaced by a recording (detection R4): the prompt goes at once. With `kind`, only a
    /// prompt of that kind goes, so an app's offer ending leaves a meeting's heads-up in place (calendar R12).
    func endPrompt(_ kind: IslandOffer.Kind? = nil) {
        guard let shown = prompt, kind == nil || shown.kind == kind else { return }
        closings += 1
        hide()
        // The notes-ready that waited for a stop's line shows once the line ends (note R25).
        if shown.kind == .stopped, let waiting = pendingReady { pendingReady = nil; showReady(noteID: waiting) }
    }
    private func endPromptTime() { promptTask?.cancel(); promptTask = nil; promptTimeUp = false }
    /// Whether the pointer, from the island's own source, is on the drawn outline of the placed panel.
    private func pointerOver() -> Bool {
        guard let point = pointer(), let panel, let outline else { return false }
        let frame = panel.frame
        return IslandShape(outline).path(in: CGRect(origin: .zero, size: frame.size)).contains(CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y))
    }
    /// Turns rest on or off (recording R42): on, an island with nothing to show rests at the notch; off, it goes.
    func keepAtRest(_ on: Bool) {
        guard on != keepsRest else { return }
        keepsRest = on
        watchScreens()
        if phase == .hidden || phase == .rest { hide() }
    }
    /// The open resting island's Record; hovering alone never calls it (recording R26).
    func record() { if phase == .rest { actions.record() } }
    /// Pause while running or resuming (a Pause wins over a Resume still reopening), Resume only while paused.
    func togglePause() {
        guard let recording else { return }
        if recording.paused { actions.resume() } else { actions.pause() }
    }

    /// The pointer entered or left the panel (its tracking area, or a test).
    func pointerInside(_ inside: Bool) {
        guard panel != nil, hovering != inside else { return }
        hovering = inside
        cardChanged()
        if !inside, promptTimeUp { answerPrompt(record: false) } // its time was up while the pointer held it
    }
    /// The displays changed (their notification, or a test): the island stays on its display while it is there; rest
    /// follows the notch, coming and going with it.
    func screensChanged() {
        if keepsRest, phase == .hidden || phase == .rest { hide() } else { place(keepScreen: true) }
    }
    /// The panel's occlusion state changed (its notification, or a test).
    func visibilityChanged(_ now: Bool) {
        guard panel != nil, now != visible else { return }
        visible = now
        restartLevels()
        cardChanged()
    }

    private func present() {
        if panel == nil {
            _ = NSApplication.shared // a test process has no app object yet; the app always has one
            let panel = IslandPanel()
            let hosting = IslandHostingView(rootView: makeView(self))
            hosting.sizingOptions = []
            let host = IslandHostView(hosting)
            host.hoverChanged = { [weak self] in self?.pointerInside($0) }
            panel.contentView = host
            self.panel = panel
            watchScreens()
            let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
            observers.append((center, center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in self?.occlusionChanged() }
            }))
            for (center, name) in [(center, Notification.Name.NSSystemClockDidChange), (workspace, NSWorkspace.didWakeNotification)] {
                observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { [weak self] in self?.clockChanged() }
                }))
            }
        }
        place(keepScreen: screen != nil)
        panel?.orderFrontRegardless()
        occlusionChanged()
    }
    private func occlusionChanged() { visibilityChanged(panel?.occlusionState.contains(.visible) ?? false) }
    /// Removes the panel and its view tree, and with them every task and observer: nothing runs at rest.
    private func dismiss() {
        levelTask?.cancel(); levelTask = nil
        for o in observers { o.center.removeObserver(o.token) }
        observers.removeAll()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil; screen = nil; outline = nil; sources = []; levelsUnavailable = false
        hovering = false; visible = false
        watchScreens()
        cardChanged()
    }
    /// The displays are watched while the panel is up or rest is on, so a notch coming back brings the island back.
    private func watchScreens() {
        let on = panel != nil || keepsRest
        if on, screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in self?.screensChanged() }
            }
        } else if !on, let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer); screenObserver = nil
        }
    }
    /// One screen per appearance, by display id; placed again when the screens change. At rest, the built-in display
    /// while it is there, else the menu-bar display, whatever the pointer.
    private func place(keepScreen: Bool) {
        guard let panel else { return }
        let all = screens()
        var chosen: ScreenInfo?
        if keepScreen, phase != .rest, let id = screen?.id { chosen = all.first { $0.id == id } }
        if chosen == nil { chosen = chooseScreen(pointer: phase == .rest ? nil : pointer(), screens: all) }
        guard let chosen, let form else { return }
        screen = chosen
        // Open, the panel holds both forms, so the shape springs open inside it; closed, it is the closed form at once, so
        // it takes no click and hides nothing beyond what it draws. Only the drawn outline takes the pointer.
        let frame = islandPanelFrame(phase, open: hoverCardVisible, on: chosen, sizes: sizes)
        var shape = islandGeometry(form, on: chosen, sizes: sizes)
        shape.rect = shape.rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
        if outline != shape { outline = shape }
        panel.setFrame(frame, display: true)
        // A meeting's prompt names the panel, as VoiceOver reads it (detection R8).
        panel.title = prompt?.text ?? ""
        (panel.contentView as? IslandHostView)?.outline = shape
    }
    /// The island opens or closes: its shape and the pointer's area change with it, and the app hears of each change once.
    private func cardChanged() {
        let now = hoverCardVisible
        guard now != cardSent else { return }
        cardSent = now
        if !now { closings += 1 }
        place(keepScreen: true)
        hoverCardChanged(now)
    }
    private func restartLevels() {
        levelTask?.cancel(); levelTask = nil
        guard let id = levelNoteID else { return }
        let interval = presence.levelIntervalMs
        levelTask = Task { [weak self] in
            while !Task.isCancelled, self?.levelNoteID == id {
                await self?.readLevels()
                guard (try? await Task.sleep(for: .milliseconds(interval))) != nil else { return }
            }
        }
    }
    /// One read. A cancelled read changes nothing; a failed one shows no stale state or level.
    private func readLevels() async {
        do {
            let read = try await levels()
            guard !Task.isCancelled else { return }
            sources = read; levelsUnavailable = false
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            if !levelsUnavailable { appLog.error("island-levels-failed") }
            sources = []; levelsUnavailable = true
        }
    }
}
