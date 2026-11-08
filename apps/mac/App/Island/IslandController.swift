// What the island shows and when (Mac design 6): recording, then notes-ready, then hidden with the view tree removed.
// The app feeds it state; it never starts anything by itself (recording R26).

import AppKit
import DeliaAudio
import DeliaCore
import Observation
import SwiftUI

struct IslandActions {
    var stop: () -> Void = {}
    var pause: () -> Void = {}
    var resume: () -> Void = {}
    /// Opens the note with this id in the window.
    var open: (String?) -> Void = { _ in }
}

@MainActor @Observable final class IslandController {
    enum Phase: Equatable { case hidden, recording(RecordingSummary), ready(noteID: String) }
    private(set) var phase: Phase = .hidden
    private(set) var hovering = false
    /// The panel's occlusion state: on screen and not covered.
    private(set) var visible = false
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
    @ObservationIgnored private let makeView: (IslandController) -> AnyView
    @ObservationIgnored private var panel: IslandPanel?
    @ObservationIgnored private var levelTask: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var cardSent = false
    // Layout sizes of the brand art, in points; the timings are configuration.
    let side: CGFloat = 76, pillGap: CGFloat = 8, pillHeight: CGFloat = 24, cardHeight: CGFloat = 132

    init(presence: PresenceConfig, actions: IslandActions, makeView: @escaping (IslandController) -> AnyView) {
        self.presence = presence; self.actions = actions; self.makeView = makeView
    }
    var hasPanel: Bool { panel != nil }
    var recording: RecordingSummary? { if case .recording(let s) = phase { s } else { nil } }
    var hoverCardVisible: Bool { hovering && recording != nil && visible }

    /// Recording wins over everything else; a pending hide is cancelled. A new recording chooses its screen again;
    /// the same recording only updates its summary.
    func showRecording(_ summary: RecordingSummary) {
        hideTask?.cancel(); hideTask = nil
        if let current = recording, current.noteID == summary.noteID {
            if current != summary { phase = .recording(summary) }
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
        guard recording == nil else { return }
        hideTask?.cancel()
        phase = .ready(noteID: noteID); readySince = Date()
        present()
        let wait = presence.readyHideMs
        hideTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(wait))) != nil, let self, phase == .ready(noteID: noteID) else { return }
            hide()
        }
    }
    func hide() {
        hideTask?.cancel(); hideTask = nil
        phase = .hidden
        dismiss()
    }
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
    }
    /// The displays changed (their notification, or a test): the island stays on its display while it is there.
    func screensChanged() { place(keepScreen: true) }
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
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in self?.screensChanged() }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in self?.occlusionChanged() }
            })
        }
        place(keepScreen: screen != nil)
        panel?.orderFrontRegardless()
        occlusionChanged()
    }
    private func occlusionChanged() { visibilityChanged(panel?.occlusionState.contains(.visible) ?? false) }
    /// Removes the panel and its view tree, and with them every task and observer: nothing runs at rest.
    private func dismiss() {
        levelTask?.cancel(); levelTask = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil; screen = nil; sources = []; levelsUnavailable = false
        hovering = false; visible = false
        cardChanged()
    }
    /// One screen per appearance, by display id; placed again when the screens change.
    private func place(keepScreen: Bool) {
        guard let panel else { return }
        let all = screens()
        var chosen: ScreenInfo?
        if keepScreen, let id = screen?.id { chosen = all.first { $0.id == id } }
        if chosen == nil { chosen = chooseScreen(pointer: pointer(), screens: all) }
        guard let chosen else { return }
        screen = chosen
        panel.setFrame(islandFrame(on: chosen, side: side, pillGap: pillGap, pillHeight: pillHeight, cardHeight: hoverCardVisible ? cardHeight : 0), display: true)
    }
    /// The card opens or closes: the panel grows or shrinks with it, and the app hears of each change once.
    private func cardChanged() {
        let now = hoverCardVisible
        guard now != cardSent else { return }
        cardSent = now
        place(keepScreen: true)
        hoverCardChanged(now)
    }
    private func restartLevels() {
        levelTask?.cancel(); levelTask = nil
        guard recording != nil, visible else { return }
        let interval = presence.levelIntervalMs
        levelTask = Task { [weak self] in
            while !Task.isCancelled {
                if self?.recording?.paused == false { await self?.readLevels() }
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
