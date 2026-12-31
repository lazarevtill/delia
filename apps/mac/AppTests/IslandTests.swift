import AppKit
@testable import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import SwiftUI
import Testing

private let notched = ScreenInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: CGRect(x: 656, y: 950, width: 200, height: 32), builtin: true)
private let plain = ScreenInfo(id: 2, frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440), notch: nil, builtin: false)
private let sizes = IslandSizes(peekSidePoints: 38, compactSidePoints: 76, pillGapPoints: 8, pillHeightPoints: 24, openWidthPoints: 460,
                                openHeightPoints: 134, recordingOpenHeightPoints: 164, promptOpenHeightPoints: 104, earPoints: 14, cornerPoints: 14, openCornerPoints: 22,
                                springResponseMs: 500, springDamping: 0.72, cardMascotPoints: 56, cardCornerPoints: 20, cardPaddingPoints: 16,
                                cardInsetPoints: 10, capsuleHorizontalPoints: 12, capsuleVerticalPoints: 7, meterWidthPoints: 64,
                                meterHeightPoints: 3)
private let presence = PresenceConfig(waveFps: 30, levelIntervalMs: 10, blinkMinMs: 5000, blinkMaxMs: 8000, blinkMs: 120, readySpinMs: 1,
                                      readyCheckMs: 2, readyHideMs: 40, hoverCardTransitionMs: 150, readyFadeMs: 600, mascotPoints: 24,
                                      island: sizes)

/// Waits for `done`, up to 20 s, so a loaded host only waits longer; the expectation after it says what is missing.
@MainActor private func until(_ done: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
}

// spec: recording R40 R42: the Mac island's form for each state: the peek at rest, compact while recording or with notes
// ready, and open under the pointer, a recording's taller
@Test func eachStateOfTheIslandHasItsForm() {
    let recording = IslandController.Phase.recording(RecordingSummary(noteID: "r", startMs: 0))
    #expect(islandForm(.hidden, open: false) == nil && islandForm(.hidden, open: true) == nil)
    #expect(islandForm(.rest, open: false) == .peek && islandForm(.rest, open: true) == .open)
    #expect(islandForm(recording, open: false) == .compact && islandForm(recording, open: true) == .openRecording)
    #expect(islandForm(.ready(noteID: "n"), open: false) == .compact && islandForm(.ready(noteID: "n"), open: true) == .open)
}

// spec: detection R4 recording R42: a meeting's prompt is open on its own, without the pointer, in a form of its own height;
// its panel is that open form alone
@Test func aMeetingsPromptIsOpenWithoutThePointer() {
    let prompt = IslandController.Phase.prompt(.app(MeetingOffer(app: "Zoom", id: 1)))
    #expect(islandForm(prompt, open: false) == .openPrompt && islandForm(prompt, open: true) == .openPrompt)
    #expect(islandGeometry(.openPrompt, on: notched, sizes: sizes) == IslandGeometry(rect: CGRect(x: 526, y: 846, width: 460, height: 136), ear: 0, top: 14, bottom: 22))
    #expect(islandPanelFrame(prompt, open: false, on: notched, sizes: sizes) == CGRect(x: 526, y: 846, width: 460, height: 136))
    #expect(islandPanelFrame(prompt, open: true, on: notched, sizes: sizes) == CGRect(x: 526, y: 846, width: 460, height: 136))
    // Without a notch it hangs from the top centre, as an open recording's island does there.
    #expect(islandGeometry(.openPrompt, on: plain, sizes: sizes).rect == CGRect(x: 2562, y: 1312, width: 460, height: 128))
}

// spec: recording R40 R42: the Mac island is one shape out of the top of the screen: the rect of its body, with ears
// while small and convex top corners when open, on a screen with a notch and as a pill at the top centre of one without;
// its panel is the closed form with its ears, and only while open holds the open form too; and its screen
@Test func theIslandsShapeGrowsOutOfTheNotch() {
    #expect(islandGeometry(.peek, on: notched, sizes: sizes) == IslandGeometry(rect: CGRect(x: 618, y: 950, width: 276, height: 32), ear: 14, top: 0, bottom: 14))
    #expect(islandGeometry(.compact, on: notched, sizes: sizes) == IslandGeometry(rect: CGRect(x: 580, y: 950, width: 352, height: 32), ear: 14, top: 0, bottom: 14))
    #expect(islandGeometry(.open, on: notched, sizes: sizes) == IslandGeometry(rect: CGRect(x: 526, y: 816, width: 460, height: 166), ear: 0, top: 14, bottom: 22))
    #expect(islandGeometry(.openRecording, on: notched, sizes: sizes) == IslandGeometry(rect: CGRect(x: 526, y: 786, width: 460, height: 196), ear: 0, top: 14, bottom: 22))
    // Without a notch: a pill of the gap's width at the top centre, `pillHeightPoints` high whatever the menu bar's height.
    #expect(islandGeometry(.compact, on: plain, sizes: sizes) == IslandGeometry(rect: CGRect(x: 2712, y: 1416, width: 160, height: 24), ear: 14, top: 0, bottom: 14))
    #expect(islandGeometry(.open, on: plain, sizes: sizes).rect == CGRect(x: 2562, y: 1282, width: 460, height: 158))
    // A taller notch, as at a scaled resolution, leaves the card the same height under it.
    let tall = ScreenInfo(id: 6, frame: CGRect(x: 0, y: 0, width: 1800, height: 1169), notch: CGRect(x: 790, y: 1131, width: 220, height: 38), builtin: true)
    #expect(islandGeometry(.open, on: tall, sizes: sizes).rect.height == 38 + 134 && islandGeometry(.openRecording, on: tall, sizes: sizes).rect.height == 38 + 164)
    let negative = ScreenInfo(id: 3, frame: CGRect(x: -2560, y: -300, width: 2560, height: 1440), notch: nil, builtin: false)
    #expect(islandGeometry(.compact, on: negative, sizes: sizes).rect == CGRect(x: -1360, y: 1116, width: 160, height: 24))
    let flatNotch = ScreenInfo(id: 4, frame: CGRect(x: 0, y: 0, width: 100, height: 100), notch: CGRect(x: 40, y: 100, width: 20, height: 0), builtin: true)
    #expect(islandGeometry(.compact, on: flatNotch, sizes: sizes).rect.height == 24)
    // Open is never narrower than compact, under a wide notch too.
    let wide = ScreenInfo(id: 5, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: CGRect(x: 556, y: 950, width: 400, height: 32), builtin: true)
    #expect(islandGeometry(.open, on: wide, sizes: sizes).rect == CGRect(x: 480, y: 816, width: 552, height: 166))
    // The panel is the closed form with its ears; only while open does it hold the open form too, so the shape springs open
    // inside it, and when it closes the panel is small again at once.
    let recording = IslandController.Phase.recording(RecordingSummary(noteID: "r", startMs: 0))
    #expect(islandPanelFrame(.rest, open: false, on: notched, sizes: sizes) == CGRect(x: 604, y: 950, width: 304, height: 32))
    #expect(islandPanelFrame(.rest, open: true, on: notched, sizes: sizes) == CGRect(x: 526, y: 816, width: 460, height: 166))
    #expect(islandPanelFrame(recording, open: false, on: notched, sizes: sizes) == CGRect(x: 566, y: 950, width: 380, height: 32))
    #expect(islandPanelFrame(recording, open: true, on: notched, sizes: sizes) == CGRect(x: 526, y: 786, width: 460, height: 196))
    #expect(islandPanelFrame(recording, open: true, on: wide, sizes: sizes) == CGRect(x: 466, y: 786, width: 580, height: 196))
    #expect(islandPanelFrame(.ready(noteID: "n"), open: false, on: plain, sizes: sizes) == CGRect(x: 2698, y: 1416, width: 188, height: 24))
    #expect(islandPanelFrame(.ready(noteID: "n"), open: true, on: plain, sizes: sizes) == CGRect(x: 2562, y: 1282, width: 460, height: 158))
    #expect(islandPanelFrame(.hidden, open: false, on: notched, sizes: sizes).isNull)
    #expect(chooseScreen(pointer: CGPoint(x: 2000, y: 100), screens: [notched, plain])?.id == 2)
    #expect(chooseScreen(pointer: nil, screens: [plain, notched])?.id == 1)
    #expect(chooseScreen(pointer: nil, screens: [plain])?.id == 2)
    #expect(chooseScreen(pointer: nil, screens: []) == nil)
    #expect(chooseScreen(pointer: CGPoint(x: -100, y: 100), screens: [negative])?.id == 3)
}

// spec: recording R42: the island's outline, drawn: ears that flare into the screen's top edge while small, and convex top
// corners and rounder bottom ones when open, centred at the top of the panel
@Test func theIslandsOutlineHasItsEarsAndCorners() {
    let panel = CGRect(x: 0, y: 0, width: 460, height: 166)
    let peek = IslandShape(IslandGeometry(rect: CGRect(x: 0, y: 0, width: 276, height: 32), ear: 14, top: 0, bottom: 14)).path(in: panel)
    let left = (460 - 276) / 2.0, right = left + 276
    #expect(peek.contains(CGPoint(x: left - 2, y: 0.5)) && peek.contains(CGPoint(x: right + 2, y: 0.5))) // the ears, at the top edge
    #expect(!peek.contains(CGPoint(x: left - 2, y: 12)) && !peek.contains(CGPoint(x: right + 2, y: 12))) // under them, clear
    #expect(peek.contains(CGPoint(x: left + 2, y: 16)) && !peek.contains(CGPoint(x: left + 1, y: 31))) // a rounded bottom corner
    #expect(!peek.contains(CGPoint(x: 230, y: 40))) // nothing under it
    let open = IslandShape(IslandGeometry(rect: CGRect(x: 0, y: 0, width: 460, height: 166), ear: 0, top: 14, bottom: 22)).path(in: panel)
    #expect(open.contains(CGPoint(x: 230, y: 0.5)) && open.contains(CGPoint(x: 1, y: 80)))
    #expect(!open.contains(CGPoint(x: 1, y: 1)) && !open.contains(CGPoint(x: 459, y: 1))) // convex top corners
    #expect(!open.contains(CGPoint(x: 3, y: 163)) && open.contains(CGPoint(x: 22, y: 163))) // its bottom corners
}

// spec: recording R42: the pointer is over the island only on its drawn outline: its ears count, the clear corners under
// them and the open island's round corners do not; the tracking area covers the ears, and reports moves inside it too
@MainActor @Test func thePointerCountsOnlyOverTheDrawnOutline() {
    let host = IslandHostView(NSView())
    host.frame = CGRect(x: 0, y: 0, width: 304, height: 32) // the peek's panel, ears included
    host.outline = IslandGeometry(rect: CGRect(x: 14, y: 0, width: 276, height: 32), ear: 14, top: 0, bottom: 14)
    // In AppKit's coordinates, y up: the screen's top edge is at y 32.
    #expect(host.covers(NSPoint(x: 12, y: 31)) && host.covers(NSPoint(x: 292, y: 31))) // the ears, at the top edge
    #expect(!host.covers(NSPoint(x: 2, y: 20)) && !host.covers(NSPoint(x: 302, y: 20))) // under them, clear
    #expect(!host.covers(NSPoint(x: 15, y: 1)) && host.covers(NSPoint(x: 152, y: 16))) // a round bottom corner, and the middle
    #expect(host.trackingAreas.map(\.rect) == [host.bounds] && host.trackingAreas.allSatisfy { $0.options.contains(.mouseMoved) })
    host.frame = CGRect(x: 0, y: 0, width: 460, height: 166)
    host.outline = IslandGeometry(rect: CGRect(x: 0, y: 0, width: 460, height: 166), ear: 0, top: 14, bottom: 22)
    #expect(!host.covers(NSPoint(x: 1, y: 165)) && !host.covers(NSPoint(x: 3, y: 3)) && host.covers(NSPoint(x: 230, y: 165))) // round corners
    #expect(host.trackingAreas.map(\.rect) == [host.bounds])
}

// spec: recording R40: on the Mac, recording wins over notes-ready, a new recording chooses its screen again while the
// same recording keeps its own until that display goes, and each hide is an owned task tied to its note. The screens,
// the pointer and their changes are the island's own inputs.
@MainActor @Test(.timeLimit(.minutes(1))) func recordingWinsOverReadyAndANewRecordingResetsItsScreen() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    var hover: [Bool] = []
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    let onNotched = CGPoint(x: 100, y: 100), onPlain = CGPoint(x: 2000, y: 100)
    island.screens = { [notched, plain] }; island.pointer = { onPlain }
    island.hoverCardChanged = { hover.append($0) }
    island.showReady(noteID: "a"); #expect(island.phase == .ready(noteID: "a") && island.hasPanel && island.screen?.id == 2)
    island.pointer = { onNotched }
    island.showRecording(RecordingSummary(noteID: "r1", startMs: 0))
    #expect(island.screen?.id == 1) // a new recording chooses again, also over notes-ready's panel
    try await Task.sleep(for: .milliseconds(80))
    #expect(island.recording?.noteID == "r1" && island.hasPanel) // a's hide did not fire into the recording
    island.pointer = { onPlain }
    island.showRecording(RecordingSummary(noteID: "r1", startMs: 0, newestLine: "hi"))
    #expect(island.recording?.newestLine == "hi" && island.screen?.id == 1) // the same recording stays put
    island.screensChanged()
    #expect(island.screen?.id == 1) // its display is still there
    island.screens = { [plain] }
    island.screensChanged()
    #expect(island.screen?.id == 2) // its display went away: the pointer's
    island.screens = { [notched, plain] }
    island.screensChanged()
    #expect(island.screen?.id == 2)
    island.showReady(noteID: "b"); #expect(island.recording?.noteID == "r1")
    island.pointer = { onNotched }
    island.showRecording(RecordingSummary(noteID: "r2", startMs: 0))
    #expect(island.recording?.noteID == "r2" && island.screen?.id == 1) // a new recording chooses again
    island.hide(); #expect(island.phase == .hidden && !island.hasPanel && !island.visible && island.screen == nil)
    island.showReady(noteID: "c")
    try await until { island.phase == .hidden }
    #expect(island.phase == .hidden && !island.hasPanel)
    #expect(hover.isEmpty)
}

// spec: recording R34 R36 R40: on the Mac, the hover card opens only on a visible island and is live demand while
// open; Pause is offered while running and resuming, Resume only while paused; levels are read only while the island is
// visible and recording, and nothing is read or scheduled once it hides. Hover and visibility come through the island's
// own inputs, never real pointer events.
@MainActor @Test(.timeLimit(.minutes(1))) func hoverCardIsLiveDemandAndLevelsAreReadOnlyWhileVisible() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    var calls: [String] = [], hover: [Bool] = [], reads = 0
    let island = IslandController(presence: presence, actions: IslandActions(
        stop: { calls.append("stop") }, pause: { calls.append("pause") }, resume: { calls.append("resume") },
        open: { calls.append("open \($0 ?? "-")") }), makeView: { _ in AnyView(Color.clear) })
    island.levels = { reads += 1; return [] }
    island.hoverCardChanged = { hover.append($0) }
    island.pointerInside(true) // no panel, no card
    island.showRecording(RecordingSummary(noteID: "r", startMs: 0, pauseState: .resuming))
    island.visibilityChanged(false)
    try await Task.sleep(for: .milliseconds(40))
    #expect(reads == 0 && hover.isEmpty && !island.hoverCardVisible)
    island.visibilityChanged(true)
    try await until { reads >= 3 }
    #expect(reads >= 3 && hover.isEmpty)
    island.pointerInside(true)
    #expect(island.hoverCardVisible && hover == [true])
    island.togglePause() // resuming: Pause wins
    island.showRecording(RecordingSummary(noteID: "r", startMs: 0, pauseState: .paused))
    island.togglePause()
    #expect(calls == ["pause", "resume"])
    island.visibilityChanged(false)
    #expect(!island.hoverCardVisible && hover == [true, false])
    let hidden = reads
    try await Task.sleep(for: .milliseconds(40))
    #expect(reads == hidden)
    island.visibilityChanged(true)
    #expect(hover == [true, false, true])
    island.hide()
    #expect(hover == [true, false, true, false] && !island.hasPanel && !island.visible && !island.hovering)
    let rest = reads
    try await Task.sleep(for: .milliseconds(40))
    #expect(reads == rest)
    island.showReady(noteID: "n"); island.visibilityChanged(true); island.pointerInside(true)
    #expect(island.hoverCardVisible && hover == [true, false, true, false, true]) // notes-ready's card, with Open note
    island.hide()
}

// spec: recording R36 R40. Pausing needs no polling task, even after the panel reappears. Resume starts a fresh read.
@MainActor @Test(.timeLimit(.minutes(1))) func pausingStopsLevelWakeupsUntilResume() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    defer { island.hide() }
    var reads = 0
    island.levels = { reads += 1; return [] }
    let active = RecordingSummary(noteID: "r", startMs: 0)
    let paused = RecordingSummary(noteID: "r", startMs: 0, pauseState: .paused)
    island.showRecording(active)
    island.visibilityChanged(true)
    try await until { reads >= 2 }
    island.showRecording(paused)
    let stopped = reads
    #expect(!island.scheduled)
    island.visibilityChanged(false)
    island.visibilityChanged(true)
    #expect(!island.scheduled)
    try await Task.sleep(for: .milliseconds(40))
    #expect(reads == stopped)
    island.showRecording(active)
    try await until { reads > stopped }
    #expect(island.scheduled)
    island.showRecording(active, stopping: true)
    #expect(!island.scheduled)
}

// spec: recording R36 R40. Home follows the visible island for this note, and takes over when it is covered.
@MainActor @Test(.timeLimit(.minutes(1))) func homeAndTheIslandShareOneVisibleLevelRead() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    defer { island.hide() }
    let active = RecordingSummary(noteID: "r", startMs: 0)
    island.levels = { [SourceSnapshot(info: SourceInfo(.microphone), connected: true, level: 0.5)] }
    func home(_ id: String? = "r", visible: Bool = true, state: RecordingController.State = .recording,
              paused: Bool = false) -> HomeLevelSource {
        HomeLevelSource(noteID: id, visible: visible, state: state, paused: paused, island: island)
    }
    island.showRecording(active)
    island.visibilityChanged(true)
    // Before the first reading, Home must keep the capture controller's known source connections.
    #expect(home().reading(island: island, local: nil) == nil)
    try await until { island.sources.count == 1 }
    #expect(home() == .island)
    #expect(home().reading(island: island, local: nil)?.first?.level == 0.5)
    #expect(home("next") == .home("next"))
    #expect(home(nil) == .off)
    #expect(home(visible: false) == .off)
    #expect(home(state: .stopping) == .off)
    #expect(home(state: .idle) == .off)
    #expect(home(paused: true) == .off)
    island.visibilityChanged(false)
    #expect(home() == .home("r") && !island.scheduled)
    let connected = SourceSnapshot(info: SourceInfo(.microphone), connected: true, level: 0.25)
    #expect(home().reading(island: island, local: ("r", [])) == nil)
    #expect(home().reading(island: island, local: ("old", [connected])) == nil)
    #expect(home().reading(island: island, local: ("r", [connected]))?.first?.level == 0.25)
    island.visibilityChanged(true)
    #expect(home() == .island && island.scheduled)
    island.hide()
    #expect(home() == .home("r") && !island.scheduled)
}

// spec: recording R40: on the Mac, a failed level read shows no source state or level, only that they are unavailable,
// until a read succeeds again; a cancelled read changes nothing
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedLevelReadShowsUnavailableUntilAReadSucceeds() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    enum Read { case works, fails, cancelled }
    let read = Shared(Read.works)
    var reads = 0
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    island.levels = {
        reads += 1
        switch read.value {
        case .works: return [SourceSnapshot(info: SourceInfo(.microphone), connected: true, level: 0.5)]
        case .fails: throw CaptureRuleError.invalid
        case .cancelled: throw CancellationError()
        }
    }
    island.showRecording(RecordingSummary(noteID: "r", startMs: 0))
    defer { island.hide() }
    island.visibilityChanged(true)
    try await until { island.sources.count == 1 }
    #expect(island.sources.first?.level == 0.5 && !island.levelsUnavailable)
    read.value = .cancelled
    var before = reads
    try await until { reads >= before + 3 }
    #expect(island.sources.count == 1 && !island.levelsUnavailable)
    read.value = .fails
    try await until { island.levelsUnavailable }
    #expect(island.levelsUnavailable && island.sources.isEmpty)
    before = reads
    try await until { reads >= before + 3 }
    #expect(island.levelsUnavailable && island.sources.isEmpty)
    read.value = .works
    try await until { !island.levelsUnavailable }
    #expect(!island.levelsUnavailable && island.sources.first?.level == 0.5)
    read.value = .fails
    try await until { island.levelsUnavailable }
    island.hide()
    #expect(!island.levelsUnavailable && island.sources.isEmpty)
}

// spec: recording R34 R40: on the Mac, notes-ready follows only a publication that moves a note from processing to
// ready, never over a recording; the composition hands the hover card to the live view's demand
@MainActor @Test(.timeLimit(.minutes(1))) func notesReadyFollowsOnlyAProcessingToReadyPublication() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), island = runtime.island, store = runtime.recording.store
    defer { island.hide() }
    let retried = try await store.create(startMs: 1000, title: "a", startLocal: "2026-11-06 10:00", status: .processing)
    runtime.transcription.noteSaved(retried) // a Retry's processing save is published
    var ready = retried; ready.header.status = .ready
    runtime.transcription.noteSaved(ready)
    #expect(island.phase == .ready(noteID: retried.header.id))
    island.hide()
    runtime.saver.saved(ready) // ready again, as a My notes save publishes it
    #expect(island.phase == .hidden)
    var other = StoredNote(header: NoteHeader(id: "b", title: "", startMs: 2, startLocal: "2026-11-06 10:01"))
    other.header.status = .ready
    runtime.recording.noteChanged(other) // first seen ready
    #expect(island.phase == .hidden)
    var recording = StoredNote(header: NoteHeader(id: "r", title: "", startMs: 3, startLocal: "2026-11-06 10:02"))
    runtime.recording.noteChanged(recording)
    let summary = try #require(runtime.feed.summary)
    island.showRecording(summary)
    other.header.status = .processing; runtime.recording.noteChanged(other)
    other.header.status = .ready; runtime.transcription.noteSaved(other)
    #expect(island.recording?.noteID == "r")
    island.visibilityChanged(true); island.pointerInside(true)
    #expect(runtime.liveVisibility.value)
    island.pointerInside(false)
    #expect(!runtime.liveVisibility.value)
    recording.header.status = .processing; runtime.recording.noteChanged(recording)
    island.hide()
    recording.header.status = .ready; runtime.transcription.noteSaved(recording)
    #expect(island.phase == .ready(noteID: "r"))
}

// spec: recording R22 R40: on the Mac, a note launch recovery queues is processing for notes-ready from before its run
// is scheduled, so its run's ready publication shows notes-ready while the first listing has not filled the list yet
@MainActor @Test(.timeLimit(.minutes(1))) func notesReadyFollowsARecoveredNoteBeforeTheFirstListing() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let gate = AsyncGate()
    var listing = false
    let runtime = try AppRuntime(dir: dir, list: { store in listing = true; await gate.wait(); return try await store.list() })
    let island = runtime.island, store = runtime.recording.store
    defer { island.hide() }
    var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00") // interrupted while recording
    note.header.recorded = [.microphone]; try await store.save(note)
    let writer = try WavWriter(store.folder(note.header.id).appending(path: "mic.wav"))
    try writer.append([0.25]); try writer.end(at: 1)
    try await runtime.recording.launch() // recovery saves it processing and queues its run
    #expect(runtime.recording.pending.map(\.id) == [note.header.id])
    let reload = Task { await runtime.library.reload() }
    while !listing { await Task.yield() }
    #expect(runtime.library.rows.isEmpty) // the first listing is still out
    var ready = try await store.load(note.header.id); ready.header.status = .ready
    runtime.transcription.noteSaved(ready) // its run's ready publication
    #expect(island.phase == .ready(noteID: note.header.id))
    await gate.open(); await reload.value
}

// spec: recording R26 R42: on the Mac, the resting island runs nothing and draws nothing until the pointer is over it;
// hover opens its card with the mascot awake, and only a click on Record starts anything, once. Hover, visibility and
// the screens come through the island's own inputs, never pointer events.
@MainActor @Test(.timeLimit(.minutes(1))) func theRestingIslandOpensOnHoverAndRecordsOnlyOnAClick() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    var calls: [String] = [], hover: [Bool] = []
    let island = IslandController(presence: presence, actions: IslandActions(open: { calls.append("open \($0 ?? "-")") }, record: { calls.append("record") }),
                                  makeView: { _ in AnyView(Color.clear) })
    island.screens = { [plain, notched] }; island.pointer = { CGPoint(x: 2000, y: 100) } // on the plain screen
    island.hoverCardChanged = { hover.append($0) }
    island.record() // no island yet
    island.keepAtRest(true)
    defer { island.keepAtRest(false) }
    #expect(island.phase == .rest && island.hasPanel && island.screen?.id == 1) // the built-in, not the pointer's
    // Closing the window hides Delia; the island stays (recording R40, R42).
    #expect(NSApp.windows.contains { $0 is IslandPanel && $0.isVisible && !$0.canHide })
    island.visibilityChanged(true)
    #expect(!island.hoverCardVisible && !island.scheduled && !island.mascotVisible)
    let motion = MascotMotion()
    motion.update(.idle, visible: island.mascotVisible, reduceMotion: false, presence: presence)
    #expect(!motion.scheduled) // she does not blink at rest
    try await Task.sleep(for: .milliseconds(40))
    #expect(!island.scheduled && calls.isEmpty)
    island.pointerInside(true)
    #expect(island.hoverCardVisible && island.mascotVisible && hover == [true] && calls.isEmpty) // hover starts nothing
    motion.update(.idle, visible: island.mascotVisible, reduceMotion: false, presence: presence)
    #expect(motion.scheduled)
    motion.stop()
    island.record()
    #expect(calls == ["record"])
    island.pointerInside(false)
    #expect(!island.hoverCardVisible && !island.mascotVisible && hover == [true, false] && !island.scheduled)
    island.screens = { [plain] } // the lid closes: the menu-bar display has no notch, so the island does not rest there
    island.screensChanged()
    #expect(island.phase == .hidden && !island.hasPanel && island.keepsRest)
    island.screens = { [plain, notched] } // the lid opens again
    island.screensChanged()
    #expect(island.phase == .rest && island.hasPanel && island.screen?.id == 1)
    island.keepAtRest(false)
    #expect(island.phase == .hidden && !island.hasPanel)
    #expect(calls == ["record"])
}

// spec: recording R40 R42: on the Mac, a recording ends back at rest instead of removing the island, and notes-ready
// returns to rest when its time is up; at rest no level read or hide is pending. Without rest, hiding removes it.
@MainActor @Test(.timeLimit(.minutes(1))) func recordingAndNotesReadyGoBackToRest() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    var reads = 0
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    island.screens = { [notched, plain] }; island.pointer = { CGPoint(x: 2000, y: 100) }
    island.levels = { reads += 1; return [] }
    island.keepAtRest(true)
    defer { island.keepAtRest(false) }
    island.showRecording(RecordingSummary(noteID: "r", startMs: 0))
    #expect(island.recording?.noteID == "r" && island.screen?.id == 2) // a recording keeps the pointer's screen
    island.visibilityChanged(true); island.pointerInside(true)
    try await until { reads >= 2 }
    #expect(island.hoverCardVisible && island.scheduled)
    island.hide() // the recording ended
    #expect(island.phase == .rest && island.hasPanel && island.screen?.id == 1 && !island.scheduled && !island.hoverCardVisible)
    let rest = reads
    try await Task.sleep(for: .milliseconds(40))
    #expect(reads == rest)
    island.showReady(noteID: "n")
    #expect(island.phase == .ready(noteID: "n") && island.scheduled)
    try await until { island.phase == .rest }
    #expect(island.phase == .rest && island.hasPanel && !island.scheduled)
    island.keepAtRest(false)
    island.showReady(noteID: "m"); island.hide()
    #expect(island.phase == .hidden && !island.hasPanel)
    // With only a screen without a notch, a recording shows its pill and ends with no island at all.
    let pill = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    pill.screens = { [plain] }; pill.pointer = { nil }
    pill.keepAtRest(true)
    defer { pill.keepAtRest(false) }
    #expect(pill.phase == .hidden && !pill.hasPanel)
    pill.showRecording(RecordingSummary(noteID: "p", startMs: 0))
    #expect(pill.hasPanel && pill.screen?.id == 2)
    pill.hide()
    #expect(pill.phase == .hidden && !pill.hasPanel)
}

/// The brand's mascot art and colours, from the checkout.
private func brand() throws -> (MascotArtSet, BrandColours) {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let colours = try JSONDecoder().decode(BrandColours.self, from: Data(contentsOf: root.appending(path: "shared/brand/tokens/delia-colours.json")))
    func read(_ name: String) throws -> MascotArt { try MascotArt.parse(try String(contentsOf: root.appending(path: "shared/brand/mascot/\(name).svg"), encoding: .utf8)) }
    return (MascotArtSet(base: try read("delia-base"), recording: try read("delia-recording"), ready: try read("delia-ready")), colours)
}

/// Her coral, with or without her top light.
private func coral(_ p: [UInt8]) -> Bool { p[3] == 255 && p[0] > 200 && p[1] > 110 && p[2] < 175 && p[0] > p[2] + 50 }

// spec: recording R42: on the Mac, at rest the island is the notch a little wider, flaring into the screen's top edge,
// black with the mascot in it left of the notch, and nothing is drawn outside that shape; hovered, it is one black panel
// across the menu-bar row with her in its dark card
@MainActor @Test(.timeLimit(.minutes(1))) func theRestingIslandIsThePeekThenOnePanel() throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let (art, colours) = try brand()
    let offScreen = ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -8000 + 656, y: 950, width: 200, height: 32), builtin: true)
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(EmptyView()) })
    island.screens = { [offScreen] }; island.pointer = { nil }
    island.keepAtRest(true)
    defer { island.keepAtRest(false) }
    island.visibilityChanged(true)
    // The panel is 460 by 166; the peek, 276 by 32, is centred at its top, from x 92.
    func render() throws -> CGImage {
        try #require(ImageRenderer(content: IslandView(island: island, art: art, colours: colours).frame(width: 460, height: 166)).cgImage)
    }
    let rest = try render()
    #expect(pixel(rest, x: 230, y: 12) == [0, 0, 0, 255]) // the notch's black
    #expect((92..<130).contains { x in (2..<30).contains { y in coral(pixel(rest, x: x, y: y)) } }) // her, left of the notch
    #expect(pixel(rest, x: 90, y: 2) == [0, 0, 0, 255] && pixel(rest, x: 370, y: 2) == [0, 0, 0, 255]) // the ears
    #expect(pixel(rest, x: 90, y: 12)[3] == 0 && pixel(rest, x: 93, y: 31)[3] == 0) // under an ear, and a bottom corner
    let outside = (0..<460).flatMap { x in (33..<166).map { y in pixel(rest, x: x, y: y) } } + (0..<80).map { pixel(rest, x: $0, y: 16) }
    #expect(outside.allSatisfy { $0[3] == 0 }) // nothing beside or under the peek
    island.pointerInside(true)
    #expect(island.hoverCardVisible)
    let open = try render()
    let row = (16..<444).flatMap { x in (1..<31).map { y in pixel(open, x: x, y: y) } }
    #expect(row.allSatisfy { $0 == [0, 0, 0, 255] }) // the menu-bar row is the panel's own black
    #expect((10..<120).contains { x in (32..<156).contains { y in coral(pixel(open, x: x, y: y)) } }) // her, in the card
    let card = pixel(open, x: 440, y: 150)
    #expect(card[3] == 255 && (20...36).contains(card[0])) // the card's dark grey
    #expect(pixel(open, x: 4, y: 160)[3] == 0 && pixel(open, x: 1, y: 1)[3] == 0) // the panel's round corners
}

// spec: recording R40: with notes ready, "Notes ready" stays on one line beside the notch, in the longest of the languages too: each
// side is as wide as the words and their margins, and never narrower than while recording
@MainActor @Test func notesReadyIsOneLineBesideTheNotch() throws {
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(EmptyView()) })
    island.screens = { [notched] }; island.pointer = { nil }
    island.showReady(noteID: "n"); defer { island.hide() }
    let side = (try #require(island.outline).rect.width - 200) / 2, words = readyWidth(S.islandNotesReady())
    #expect(side >= sizes.compactSidePoints && side >= words + 2 * sizes.cardInsetPoints)
    #expect(readyWidth("Заметки готовы") > readyWidth("Notes ready"), "a longer language makes it wider")
    let line = readyWidth("Notes ready")
    #expect(line > 50 && line < 80)
}

// spec: recording R42: on the Mac, the window server sends the resting island only the pointer over its peek; beside and
// under it a click reaches the window below. Open, the whole panel takes it, its menu-bar row too, and once the pointer
// leaves, the next click beside or under the peek is not Delia's. Read with `windowNumber(at:)`, the window a mouse-down
// there would hit, on a stand-in notch on the main screen; no event is sent. A locked screen covers every window, so then
// the hits cannot be read and only the drawing above holds.
@MainActor @Test(.timeLimit(.minutes(1))) func theRestingIslandTakesOnlyThePointerOverItsShape() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let (art, colours) = try brand()
    let main = try #require(NSScreen.screens.first).frame
    let notch = CGRect(x: main.minX + 300, y: main.minY + 300, width: 200, height: 32)
    let screen = ScreenInfo(id: 1, frame: main, notch: notch, builtin: true)
    let island = IslandController(presence: presence, actions: IslandActions(),
                                  makeView: { AnyView(IslandView(island: $0, art: art, colours: colours)) })
    island.screens = { [screen] }; island.pointer = { nil }
    island.keepAtRest(true)
    defer { island.keepAtRest(false) }
    island.visibilityChanged(true)
    let closed = islandPanelFrame(.rest, open: false, on: screen, sizes: sizes), open = islandPanelFrame(.rest, open: true, on: screen, sizes: sizes)
    let panel = try #require(NSApp.windows.first { $0 is IslandPanel && $0.frame == closed }) // this island's, not another test's
    func hits(_ x: CGFloat, _ y: CGFloat) -> Bool {
        panel.displayIfNeeded()
        return NSWindow.windowNumber(at: NSPoint(x: x, y: y), belowWindowWithWindowNumber: 0) == panel.windowNumber
    }
    // The test process's occlusion state is not kept up to date, so the lock is read from the session.
    guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else { return }
    try await until { hits(notch.midX, notch.midY) } // once the window server has its pixels
    let besidePeek = stride(from: open.minX + 2, through: notch.minX - 42, by: 4).map { (x: $0, y: notch.midY) }
        + stride(from: notch.maxX + 42, through: open.maxX - 2, by: 4).map { (x: $0, y: notch.midY) }
    let underPeek = stride(from: open.minX + 30, through: open.maxX - 30, by: 20).map { (x: $0, y: notch.minY - 60) }
    #expect(hits(notch.midX, notch.midY) && hits(notch.minX - 19, notch.midY)) // the notch and the mascot's band
    #expect(!besidePeek.contains { hits($0.x, $0.y) } && !underPeek.contains { hits($0.x, $0.y) })
    island.pointerInside(true)
    #expect(panel.frame == open)
    try await until { besidePeek.allSatisfy { hits($0.x, $0.y) } && underPeek.allSatisfy { hits($0.x, $0.y) } } // once it has sprung open
    #expect(besidePeek.allSatisfy { hits($0.x, $0.y) } && underPeek.allSatisfy { hits($0.x, $0.y) })
    #expect(!hits(open.minX - 8, notch.midY) && !hits(open.maxX + 8, notch.midY)) // beside the open panel: what is below
    // Closing gives the clicks back at once, with no spring: the panel is the closed form, and the window server has it and
    // its clear pixels by its next turn, long before a spring of `springResponseMs` could have closed.
    let shut = ContinuousClock.now
    island.pointerInside(false)
    #expect(panel.frame == closed)
    func closedNow() -> Bool { !(besidePeek + underPeek).contains { hits($0.x, $0.y) } && hits(notch.midX, notch.midY) }
    while !closedNow(), ContinuousClock.now < shut + .milliseconds(100) { try await Task.sleep(for: .milliseconds(5)) }
    #expect(closedNow(), "\(ContinuousClock.now - shut)")
    // And it stays closed: nothing of the opening spring carries on past the close.
    var reopened: [Duration] = []
    while ContinuousClock.now < shut + .milliseconds(2 * sizes.springResponseMs) {
        if !closedNow() { reopened.append(ContinuousClock.now - shut) }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(reopened.isEmpty, "\(reopened)")
}

/// A microphone reader the test holds, as a slow sound system: each read takes up to `steps` × 10 ms, 400 ms unless
/// told, and stops early once its task is cancelled; the reads at once are counted.
private final class SlowReads: @unchecked Sendable {
    private let lock = NSLock()
    private var started = 0, running = 0, most = 0, cancelled = 0
    let devices: AudioDevices
    let steps: Int
    init(_ devices: AudioDevices, steps: Int = 40) { self.devices = devices; self.steps = steps }
    func read() -> AudioDevices {
        lock.withLock { started += 1; running += 1; most = max(most, running) }
        defer { lock.withLock { running -= 1 } }
        for _ in 0..<steps {
            if Task.isCancelled { lock.withLock { cancelled += 1 }; return AudioDevices() }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return devices
    }
    var counts: (started: Int, running: Int, most: Int, cancelled: Int) { lock.withLock { (started, running, most, cancelled) } }
}

// spec: recording R42: on the Mac, however often the pointer comes and goes, the resting card's microphone line reads
// the microphones once at a time; a read the card left is cancelled, stops and shows nothing, and nothing is left
// running at rest; a read the card stays for shows the microphone. Through the real card, with a slow reader.
@MainActor @Test(.timeLimit(.minutes(1))) func theRestingCardsMicrophoneReadEndsWithTheCard() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let settings = try AppRuntime(dir: dir).appSettings, (art, colours) = try brand()
    let builtIn = AudioDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", transport: "bltn", inputStreams: 1, aggregate: false)
    let reads = SlowReads(AudioDevices(all: [builtIn], defaultInput: builtIn))
    let list = MicrophoneList(limit: 4, read: { reads.read() })
    let island = IslandController(presence: presence, actions: IslandActions(),
        makeView: { AnyView(IslandView(island: $0, art: art, colours: colours, microphone: MicrophoneLine(list: list, settings: settings))) })
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -8000 + 656, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }
    island.keepAtRest(true)
    defer { island.keepAtRest(false) }
    island.visibilityChanged(true)
    for _ in 0..<5 { // in and out, each time before a read can end
        island.pointerInside(true); try await Task.sleep(for: .milliseconds(60))
        island.pointerInside(false); try await Task.sleep(for: .milliseconds(60))
    }
    try await until { !list.scanning && reads.counts.running == 0 }
    let left = reads.counts
    #expect(left.started >= 2 && left.most == 1 && left.cancelled >= 1 && !list.scanning && list.devices == AudioDevices(), "\(left)")
    island.pointerInside(true)
    try await until { list.devices.all == [builtIn] }
    #expect(list.devices.all == [builtIn] && reads.counts.most == 1)
}

// spec: recording R42: on the Mac, with normal motion and frames drawn on screen, the pointer leaving or the island being
// covered while it is seen springing open ends the open island's microphone read at once, and nothing of it runs after:
// no read ends, none starts, nothing is shown and nothing is scheduled. Mid-spring is read from the window server: under
// the notch the panel takes a click halfway down but not yet near its open bottom. Without the spring it would jump
// open, so the test fails. A stand-in notch on the main screen, a slow reader, no input; a locked screen draws no
// frames, so then only the off-screen test above holds.
@MainActor @Test(.timeLimit(.minutes(1))) func leavingOrCoveringTheIslandWhileItSpringsOpenEndsItsWork() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let settings = try AppRuntime(dir: dir).appSettings, (art, colours) = try brand()
    let builtIn = AudioDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", transport: "bltn", inputStreams: 1, aggregate: false)
    // Two-second reads, so a main actor slowed by the other tests running at once still cancels one before it ends.
    let reads = SlowReads(AudioDevices(all: [builtIn], defaultInput: builtIn), steps: 200)
    let list = MicrophoneList(limit: 4, read: { reads.read() })
    let island = IslandController(presence: presence, actions: IslandActions(),
        makeView: { AnyView(IslandView(island: $0, art: art, colours: colours, microphone: MicrophoneLine(list: list, settings: settings),
                                       reducedMotion: false)) }) // the spring, whatever this Mac's Reduce Motion
    let main = try #require(NSScreen.screens.first).frame
    // Clear of the stand-in notch of the test above, which may run at the same time.
    let notch = CGRect(x: main.minX + 900, y: main.minY + 300, width: 200, height: 32)
    island.screens = { [ScreenInfo(id: 1, frame: main, notch: notch, builtin: true)] }
    island.pointer = { nil }
    island.keepAtRest(true)
    defer { island.keepAtRest(false) }
    island.visibilityChanged(true)
    guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else { return }
    // Opens it and returns once a drawn frame shows it between its forms: the open island is `openHeightPoints` deep.
    func springingOpen() async throws -> Bool {
        let panel = try #require(NSApp.windows.first { $0 is IslandPanel && $0.isVisible && $0.frame.maxY == notch.maxY && $0.frame.midX == notch.midX })
        func hits(_ depth: CGFloat) -> Bool {
            NSWindow.windowNumber(at: NSPoint(x: notch.midX, y: notch.maxY - depth), belowWindowWithWindowNumber: 0) == panel.windowNumber
        }
        island.pointerInside(true)
        let deadline = ContinuousClock.now + .seconds(3), bottom = CGFloat(sizes.openHeightPoints) + 32
        while ContinuousClock.now < deadline, !hits(bottom - 4) {
            if hits(notch.height + 30) { return true } // past the closed bottom, short of the open one
            try await Task.sleep(for: .milliseconds(2))
        }
        return false
    }
    // The pointer leaves while it is seen springing open: the read its open card started is cancelled.
    #expect(try await springingOpen(), "no frame between the closed and the open island")
    island.pointerInside(false)
    try await until { reads.counts.started == 1 && reads.counts.running == 0 && !list.scanning }
    #expect(reads.counts.started == 1 && reads.counts.cancelled == 1 && !list.scanning, "\(reads.counts)")
    // It is covered while it is seen springing open: the same.
    #expect(try await springingOpen(), "no frame between the closed and the open island")
    island.visibilityChanged(false)
    try await until { reads.counts.started == 2 && reads.counts.running == 0 && !list.scanning }
    #expect(reads.counts.started == 2 && reads.counts.cancelled == 2 && !island.hoverCardVisible, "\(reads.counts)")
    // Longer than a read and the spring: nothing ended, started or showed after.
    try await Task.sleep(for: .milliseconds(2100))
    let after = reads.counts
    #expect(after.started == 2 && after.running == 0 && after.cancelled == 2 && list.devices == AudioDevices() && !list.scanning
            && !island.scheduled, "\(after)")
}

// spec: recording R42: on the Mac, a Record from the resting card that fails shows the window once, on Home, where Home
// says why, whichever page the window last showed; a later notice does not show it again. The host's Record has no
// source allowed, so it fails without audio.
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedRecordFromTheRestingCardShowsTheWindowOnce() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir)
    let recording = runtime.recording, library = runtime.library
    library.selection = .page(.notes) // the window was closed on Notes
    var shown = 0
    let island = IslandController(presence: presence, actions: IslandActions(record: { recordFromIsland(recording, library: library) { shown += 1 } }),
                                  makeView: { _ in AnyView(Color.clear) })
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -8000 + 656, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }
    island.keepAtRest(true)
    defer { island.keepAtRest(false) }
    island.visibilityChanged(true); island.pointerInside(true)
    island.record()
    try await until { recording.state == .idle && recording.notice != nil }
    try await Task.sleep(for: .milliseconds(50))
    #expect(recording.notice == .noSource && shown == 1 && library.selection == .page(.home))
    recording.choiceNotSaved() // a later notice
    try await Task.sleep(for: .milliseconds(50))
    #expect(shown == 1)
}

/// One pixel's RGBA, `y` from the top.
private func pixel(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
    var data = [UInt8](repeating: 0, count: 4)
    data.withUnsafeMutableBytes { bytes in
        let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    }
    return data
}

// spec: recording R40: the Mac island is always dark, with no material; under Increase Contrast its card's border is
// stronger; both branches of the open card are rendered here, not only compiled
@MainActor @Test(.timeLimit(.minutes(1))) func theIslandsCardHasAStrongerBorderUnderIncreaseContrast() throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let (art, colours) = try brand()
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(EmptyView()) })
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -8000 + 656, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }
    island.showRecording(RecordingSummary(noteID: "r", startMs: 0, newestLine: "line"))
    defer { island.hide() }
    island.visibilityChanged(true); island.pointerInside(true)
    #expect(island.hoverCardVisible)
    func render(_ strong: Bool) -> CGImage? {
        ImageRenderer(content: IslandView(island: island, art: art, colours: colours, increasedContrast: strong).frame(width: 460, height: 196)).cgImage
    }
    let plain = try #require(render(false)), strong = try #require(render(true))
    // The card's left edge, 10 points in, halfway down.
    #expect(pixel(plain, x: 10, y: 110)[3] == 255 && Int(pixel(strong, x: 10, y: 110)[0]) > Int(pixel(plain, x: 10, y: 110)[0]) + 40)
}

/// An island for the prompt's tests: its timer over a sleep the test wakes, its announcements and its actions recorded.
@MainActor private func promptIsland(_ calls: @escaping @MainActor (String) -> Void) -> (IslandController, TestSleeper) {
    let sleeper = TestSleeper()
    let island = IslandController(presence: presence, actions: IslandActions(recordMeeting: { _ in calls("record") }, dismissMeeting: { _ in calls("dismiss") }),
                                  makeView: { _ in AnyView(Color.clear) })
    island.screens = { [notched, plain] }; island.pointer = { CGPoint(x: 2000, y: 100) }
    island.promptMs = 30_000
    island.sleep = { [sleeper] in try await sleeper.sleep($0) }
    island.announce = { calls("announce \($0)") }
    return (island, sleeper)
}
@MainActor private func turns() async { for _ in 0..<20 { await Task.yield() } }

// spec: detection R4 R8 recording R40: on the Mac, a recording comes first, then a meeting's prompt, then notes ready, then
// rest. The prompt shows open on its own, on the screen under the pointer, and is announced once as it appears; the
// panel is named after it. Nothing of it runs while no offer is open.
@MainActor @Test(.timeLimit(.minutes(1))) func aMeetingsPromptComesAfterARecordingAndBeforeNotesReady() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    var calls: [String] = []
    let (island, sleeper) = promptIsland { calls.append($0) }
    island.keepAtRest(true)
    defer { island.keepAtRest(false); island.hide() }
    island.visibilityChanged(true)
    await turns()
    #expect(island.phase == .rest && !island.scheduled && sleeper.asleep.isEmpty, "no offer: nothing runs")
    island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 1)))
    await turns()
    #expect(island.prompt?.app == "Zoom" && island.form == .openPrompt && !island.hoverCardVisible && island.screen?.id == 2)
    #expect(calls == ["announce \(S.detectionPrompt("Zoom"))"] && sleeper.asleep == [30_000])
    #expect(NSApp.windows.contains { $0 is IslandPanel && $0.isVisible && $0.title == S.detectionPrompt("Zoom") })
    // Notes ready waits under the prompt; a recording replaces it.
    island.showReady(noteID: "n")
    #expect(island.prompt?.app == "Zoom")
    island.showRecording(RecordingSummary(noteID: "r", startMs: 0))
    await turns()
    #expect(island.recording?.noteID == "r" && island.prompt == nil && sleeper.asleep.isEmpty)
    island.showPrompt(.app(MeetingOffer(app: "Teams", id: 2)))
    #expect(island.recording?.noteID == "r", "no prompt over a recording")
    island.hide()
    #expect(island.phase == .rest && !island.scheduled)
    // A newer offer replaces the prompt it finds, with its own time; the offer gone, the prompt goes at once.
    island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 3))); island.showPrompt(.app(MeetingOffer(app: "Teams", id: 4)))
    await turns()
    #expect(island.prompt?.app == "Teams" && sleeper.asleep == [30_000])
    island.endPrompt()
    await turns()
    #expect(island.phase == .rest && !island.scheduled && sleeper.asleep.isEmpty)
    #expect(!calls.contains("record") && !calls.contains("dismiss"))
}

// spec: detection R4: the prompt goes after `promptSeconds` by its real timer, or, with the pointer over it then, once the
// pointer leaves; at once at Record or Not now. Its time up is a Not now.
@MainActor @Test(.timeLimit(.minutes(1))) func aMeetingsPromptGoesWhenItsTimeIsUpUnlessThePointerHoldsIt() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    var calls: [String] = []
    let (island, sleeper) = promptIsland { if !$0.hasPrefix("announce") { calls.append($0) } }
    island.keepAtRest(true)
    defer { island.keepAtRest(false); island.hide() }
    island.visibilityChanged(true)
    island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 5))); await turns()
    sleeper.wakeAll(); await turns()
    #expect(calls == ["dismiss"] && island.phase == .rest && !island.scheduled)
    // The pointer over it when its time is up holds it until the pointer leaves.
    island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 6))); await turns()
    island.pointerInside(true)
    sleeper.wakeAll(); await turns()
    #expect(island.prompt?.app == "Zoom" && calls == ["dismiss"])
    island.pointerInside(false)
    #expect(island.phase == .rest && calls == ["dismiss", "dismiss"])
    // Record and Not now act at once, each once, and end the prompt and its timer.
    island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 7))); await turns()
    island.answerPrompt(record: true)
    #expect(calls == ["dismiss", "dismiss", "record"] && island.phase == .rest)
    await turns()
    #expect(sleeper.asleep.isEmpty && !island.scheduled)
    island.showPrompt(.app(MeetingOffer(app: "Chrome", id: 8))); await turns()
    island.answerPrompt(record: false)
    island.answerPrompt(record: true) // gone already: nothing
    #expect(calls == ["dismiss", "dismiss", "record", "dismiss"] && island.phase == .rest)
}

// spec: detection R4: a prompt that opens under a pointer already over it is held: the pointer counts as over the drawn
// prompt from the start, though no tracking area reports an entry, and the prompt goes only once the pointer leaves
@MainActor @Test(.timeLimit(.minutes(1))) func aPromptOpeningUnderAStillPointerIsHeldByIt() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    var calls: [String] = []
    let (island, sleeper) = promptIsland { if !$0.hasPrefix("announce") { calls.append($0) } }
    island.pointer = { CGPoint(x: 756, y: 900) } // over the prompt's card on the notched screen, and still
    island.keepAtRest(true)
    defer { island.keepAtRest(false); island.hide() }
    island.visibilityChanged(true)
    island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 9))); await turns()
    #expect(island.hovering)
    sleeper.wakeAll(); await turns()
    #expect(island.prompt != nil && calls.isEmpty, "held while the pointer is over it")
    island.pointerInside(false)
    #expect(island.prompt == nil && calls == ["dismiss"])
    // Opening where the pointer is not, it is not held.
    island.pointer = { CGPoint(x: 100, y: 100) }
    island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 10))); await turns()
    #expect(!island.hovering)
}

/// An island for the heads-up's tests: a clock the test moves, its prompt's time over a sleep the test wakes, and what it
/// announced and answered recorded; with `view`, the island's own view.
@MainActor private final class HeadsUpRig {
    var clock: Int64 = 9 * 3_600_000
    var answers: [String] = [], announced: [String] = [], opened: [String] = []
    let sleeper = TestSleeper()
    let island: IslandController
    init(view: Bool = false) throws {
        let (art, colours) = try brand()
        island = IslandController(presence: presence, actions: IslandActions(),
                                  makeView: { view ? AnyView(IslandView(island: $0, art: art, colours: colours)) : AnyView(Color.clear) })
        island.actions = IslandActions(open: { [weak self] in self?.opened.append($0 ?? "-") },
                                       recordMeeting: { [weak self] in self?.answers.append("record " + $0.text) },
                                       dismissMeeting: { [weak self] in self?.answers.append("dismiss " + $0.text) })
        island.screens = { [notched, plain] }; island.pointer = { CGPoint(x: 2000, y: 100) }
        island.promptMs = 30_000
        island.sleep = { [sleeper] in try await sleeper.sleep($0) }
        island.now = { [weak self] in self?.clock ?? 0 }
        island.announce = { [weak self] in self?.announced.append($0) }
    }
    /// Waits until the prompt's task sleeps for exactly `ms`, the sleeps still asleep, oldest first.
    func asleep(_ ms: [Int]) async throws { try await waitUntil { sleeper.asleep == ms } }
    /// A meeting starting `ms` from now, offered as number `id`.
    func heads(_ id: Int, _ title: String = "Sync", in ms: Int64) -> MeetingHeadsUp {
        MeetingHeadsUp(events: ["e\(id):\(clock + ms)"], title: title, startMs: clock + ms, id: id)
    }
}

/// The heads-up's tests, one at a time: each shows a panel, and run beside the other tests they held the main actor from the
/// island tests that wait for drawn frames. Each waits on what it tests (the sleep asked for, the prompt's state), with a
/// timeout only as the failure bound.
@MainActor @Suite(.serialized) struct HeadsUpIslandTests {
    // spec: calendar R12: a meeting about to start shows open on its own as "Starting soon" with its title, which is not
    // Delia's words, Record and Not now, the panel named after it; each answer is for that meeting and ends the prompt
    @Test(.timeLimit(.minutes(1))) func aMeetingsHeadsUpShowsItsTitleWithRecordAndNotNow() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(view: true), island = rig.island
        defer { island.hide() }
        let sync = rig.heads(1, "Weekly sync", in: 120_000), text = S.calendarHeadsUp("Weekly sync")
        island.showPrompt(.meeting(sync))
        #expect(island.prompt == .meeting(sync) && island.form == .openPrompt && !island.hoverCardVisible)
        // Named after it; the other tests' islands may run alongside, each with its own panel.
        let panel = try #require(NSApp.windows.first { $0 is IslandPanel && $0.isVisible && $0.contentView != nil && $0.title == text })
        NSApp.finishLaunching(); askOwnAccessibility()
        func shown() -> Bool {
            let all = accessibilityNodes(panel)
            return all.contains { $0.identifier == "external.heads-up" && $0.value == text }
                && [S.recordStart(), S.detectionDismiss()].allSatisfy { label in all.contains { $0.role == "AXButton" && $0.label == label } }
        }
        try await until(shown)
        #expect(shown())
        island.answerPrompt(record: true)
        #expect(rig.answers == ["record " + text] && island.prompt == nil)
        island.showPrompt(.meeting(rig.heads(2, in: 60_000)))
        island.answerPrompt(record: false)
        #expect(rig.answers == ["record " + text, "dismiss " + S.calendarHeadsUp("Sync")] && island.prompt == nil && !island.scheduled)
    }

    // spec: calendar R12: a heads-up whose start moved later, as when the first of its meetings went, is timed again to the new
    // start, with no new appearance or announcement
    @Test(.timeLimit(.minutes(1))) func aHeadsUpUpdatedToALaterStartIsTimedAgain() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        let both = MeetingHeadsUp(events: ["a", "b"], title: "Design review, Client call", startMs: rig.clock + 60_000, id: 1)
        island.showPrompt(.meeting(both))
        try await rig.asleep([60_000])
        island.updatePrompt(.meeting(MeetingHeadsUp(events: ["b"], title: "Client call", startMs: rig.clock + 120_000, id: 1)))
        try await rig.asleep([120_000])
        #expect(rig.announced == [S.calendarHeadsUp("Design review, Client call")] && island.prompt?.kind == .meeting)
    }

    // spec: calendar R12: a heads-up naming several meetings, which Record cannot tell apart, offers Open Delia in place of Record,
    // with Not now; its answer is the calendar's, as Record's
    @Test(.timeLimit(.minutes(1))) func aHeadsUpOfSeveralOffersOpenDeliaInPlaceOfRecord() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(view: true), island = rig.island
        defer { island.hide() }
        let start = rig.clock + 120_000, text = S.calendarHeadsUp("Design review, Client call")
        island.showPrompt(.meeting(MeetingHeadsUp(events: ["a:\(start)", "b:\(start)"], title: "Design review, Client call", startMs: start, id: 1)))
        let panel = try #require(NSApp.windows.first { $0 is IslandPanel && $0.isVisible && $0.contentView != nil && $0.title == text })
        NSApp.finishLaunching(); askOwnAccessibility()
        func shown() -> Bool {
            let all = accessibilityNodes(panel), buttons = all.filter { $0.role == "AXButton" }.map(\.label)
            return all.contains { $0.identifier == "external.heads-up" && $0.value == text }
                && buttons.contains(S.trayOpen()) && buttons.contains(S.detectionDismiss()) && !buttons.contains(S.recordStart())
        }
        try await until(shown)
        #expect(shown())
        island.answerPrompt(record: true)
        #expect(rig.answers == ["record " + text] && island.prompt == nil)
    }

    // spec: calendar R12: with the window closed and nothing read or told, the island's own time ends the heads-up at its
    // meeting's start, also while the pointer is over it, as a Not now
    @Test(.timeLimit(.minutes(1))) func itGoesAtItsMeetingsStartAlsoWhileThePointerIsOverIt() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showPrompt(.meeting(rig.heads(1, in: 120_000)))
        island.pointerInside(true)
        try await rig.asleep([120_000])
        #expect(island.hovering)
        rig.clock += 120_000; rig.sleeper.wakeAll()
        try await waitUntil { island.prompt == nil }
        #expect(rig.answers == ["dismiss " + S.calendarHeadsUp("Sync")] && !island.scheduled)
    }

    // spec: calendar R12: a heads-up shown late shows only for the time left to its meeting's start, never a fresh wait
    @Test(.timeLimit(.minutes(1))) func aHeadsUpShownLateShowsOnlyForTheTimeLeft() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showPrompt(.meeting(rig.heads(1, in: 45_000)))
        try await rig.asleep([45_000])
    }

    // spec: calendar R12 detection R4: one prompt at a time: a newer offer of either kind replaces the one showing, with its own
    // time and its own announcement, and answers nothing for the one it replaced
    @Test(.timeLimit(.minutes(1))) func aNewerOfferOfEitherKindReplacesTheOneShowing() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 1)))
        try await rig.asleep([30_000])
        let sync = rig.heads(1, in: 120_000)
        island.showPrompt(.meeting(sync))
        try await rig.asleep([120_000])
        #expect(island.prompt == .meeting(sync))
        island.showPrompt(.app(MeetingOffer(app: "Teams", id: 2)))
        try await rig.asleep([30_000])
        #expect(island.prompt?.app == "Teams")
        #expect(rig.answers.isEmpty && rig.announced == [S.detectionPrompt("Zoom"), S.calendarHeadsUp("Sync"), S.detectionPrompt("Teams")])
    }

    // spec: calendar R12: a recording starting ends the heads-up at once, answering nothing, and none shows over it
    @Test(.timeLimit(.minutes(1))) func aRecordingStartingEndsIt() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showPrompt(.meeting(rig.heads(1, in: 120_000)))
        try await rig.asleep([120_000])
        island.showRecording(RecordingSummary(noteID: "r", startMs: 0))
        try await rig.asleep([])
        #expect(island.recording?.noteID == "r" && island.prompt == nil && rig.answers.isEmpty)
        island.showPrompt(.meeting(rig.heads(2, in: 60_000)))
        #expect(island.prompt == nil && island.recording?.noteID == "r")
    }

    // spec: calendar R12: through the app's wiring, Record's own start ends the heads-up and the calendar's offer in its first
    // turn, while the start is still held and before the feed shows the recording
    @Test(.timeLimit(.minutes(1))) func aRecordingStartingEndsItBeforeTheFeedShowsIt() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), island = runtime.island, hold = StartHold()
        island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32),
                                       builtin: true)] }
        island.pointer = { nil }; island.announce = { _ in } // off screen, and nothing is announced
        defer { island.hide() }
        let now = nowMs()
        try await allowCalendar(runtime, [calendarMeeting("soon", "Sync", start: now + 60_000, end: now + 1_800_000)])
        try await waitUntil { island.prompt?.kind == .meeting && runtime.calendar.headsUp != nil }
        soundingRecording(runtime)
        runtime.recording.noteChanged = { _ in } // the feed stays empty
        runtime.recording.startSession = { session in let opened = await session.start(); await hold.hold(); return opened }
        runtime.recording.record()
        #expect(runtime.recording.state == .starting && runtime.feed.summary == nil)
        #expect(island.prompt == nil && runtime.calendar.headsUp == nil, "gone in Record's own turn")
        try await waitUntil { hold.entered }
        #expect(island.prompt == nil && runtime.feed.summary == nil && runtime.recording.state == .starting)
        hold.release()
        try await waitUntil { runtime.recording.state == .recording }
        runtime.recording.stop()
        try await waitUntil { runtime.recording.state == .idle }
    }

    // spec: calendar R12 detection R8: VoiceOver hears the heads-up once as it appears, and the panel is named after it
    @Test(.timeLimit(.minutes(1))) func voiceOverHearsTheHeadsUp() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showPrompt(.meeting(rig.heads(1, "Design review", in: 120_000)))
        let text = S.calendarHeadsUp("Design review")
        #expect(rig.announced == [text] && NSApp.windows.contains { $0 is IslandPanel && $0.isVisible && $0.title == text })
    }

    // spec: calendar R12: the meeting's title read again while its heads-up shows changes the words and the panel's name, with
    // no new appearance, time or announcement; another offer's update changes nothing
    @Test(.timeLimit(.minutes(1))) func aTitleChangedWhileShownIsUpdatedWithoutANewAppearance() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        let sync = rig.heads(1, in: 120_000)
        island.showPrompt(.meeting(sync))
        try await rig.asleep([120_000])
        let closings = island.closings, screen = island.screen
        let renamed = MeetingHeadsUp(events: sync.events, title: "Sync in room 4", startMs: sync.startMs, id: sync.id)
        island.updatePrompt(.meeting(renamed))
        #expect(island.prompt == .meeting(renamed) && island.closings == closings && island.screen == screen)
        #expect(rig.announced == [S.calendarHeadsUp("Sync")] && rig.sleeper.started == 1 && rig.sleeper.asleep == [120_000])
        #expect(NSApp.windows.contains { $0 is IslandPanel && $0.isVisible && $0.title == S.calendarHeadsUp("Sync in room 4") })
        island.updatePrompt(.meeting(MeetingHeadsUp(events: ["other"], title: "Other", startMs: sync.startMs, id: 9)))
        island.updatePrompt(.app(MeetingOffer(app: "Zoom", id: 1)))
        #expect(island.prompt == .meeting(renamed))
    }

    // spec: calendar R12: the clock moved forward while a heads-up shows under the pointer: its time is aimed again at its
    // meeting's start by the clock now, keeping its appearance and its announcement, and it ends there
    @Test(.timeLimit(.minutes(1))) func aMeetingsPromptFollowsTheClockMovedForward() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showPrompt(.meeting(rig.heads(1, in: 120_000)))
        island.pointerInside(true)
        try await rig.asleep([120_000])
        let closings = island.closings
        rig.clock += 100_000; island.clockChanged()
        try await rig.asleep([20_000])
        #expect(island.prompt != nil && rig.announced.count == 1 && island.closings == closings)
        rig.clock += 20_000; rig.sleeper.wakeAll()
        try await waitUntil { island.prompt == nil }
        #expect(rig.answers == ["dismiss " + S.calendarHeadsUp("Sync")])
    }

    // spec: calendar R12: the clock moved back while a heads-up shows under the pointer: its time is aimed again at its
    // meeting's start, and a task that fires before the start by the clock now waits again for the time left
    @Test(.timeLimit(.minutes(1))) func aMeetingsPromptFollowsTheClockMovedBack() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showPrompt(.meeting(rig.heads(1, in: 120_000)))
        island.pointerInside(true)
        try await rig.asleep([120_000])
        rig.clock -= 60_000; island.clockChanged()
        try await rig.asleep([180_000])
        #expect(island.prompt != nil && rig.announced.count == 1)
        rig.clock += 120_000; rig.sleeper.wakeAll()
        try await rig.asleep([60_000])
        #expect(island.prompt != nil && rig.answers.isEmpty)
        rig.clock += 60_000; rig.sleeper.wakeAll()
        try await waitUntil { island.prompt == nil }
        #expect(rig.answers == ["dismiss " + S.calendarHeadsUp("Sync")])
    }
}

/// The line of a recording that stopped by itself (note R25), on the island's one prompt: one at a time, each test showing a panel,
/// over the heads-up's rig, which records what it opened and answered.
@MainActor @Suite(.serialized) struct StoppedIslandTests {
    private let call = StoppedCall(noteID: "n1", endMs: 1_763_380_000_000)
    private var line: String { stopLine(.callEnded, endMs: call.endMs) ?? "" }

    // spec: note R25, spec: detection R4: the stop's line shows open on its own, without the pointer, on the screen under the
    // pointer, its panel named after the line, announced once, for `promptMs`, held while the pointer is over it, with Open note
    // and Not now buttons
    @Test(.timeLimit(.minutes(1))) func theStopLineShowsOnItsOwnNamedAndAnnounced() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(view: true), island = rig.island
        defer { island.hide() }
        island.showStopped(call)
        #expect(island.prompt == .stopped(call) && island.form == .openPrompt && !island.hoverCardVisible && island.screen?.id == 2)
        #expect(rig.announced == [line] && !line.isEmpty)
        try await rig.asleep([30_000])
        let panel = try #require(NSApp.windows.first { $0 is IslandPanel && $0.isVisible && $0.contentView != nil && $0.title == line })
        NSApp.finishLaunching(); askOwnAccessibility()
        func shown() -> Bool {
            let all = accessibilityNodes(panel)
            return UIRunCheckRules.shows(all, line)
                && [S.islandOpen(), S.detectionDismiss()].allSatisfy { label in all.contains { $0.role == "AXButton" && $0.label == label } }
        }
        try await until(shown)
        #expect(shown())
        // Held while the pointer is over it when its time is up; it goes once the pointer leaves.
        island.pointerInside(true)
        rig.sleeper.wakeAll(); try await until { !island.scheduled }
        #expect(island.prompt == .stopped(call))
        island.pointerInside(false)
        #expect(island.prompt == nil && rig.answers.isEmpty)
    }

    // spec: note R25, spec: detection R4: a heads-up showing keeps its place, and the line is dropped
    @Test(.timeLimit(.minutes(1))) func aHeadsUpShowingKeepsItsPlaceAndTheLineIsDropped() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        let sync = rig.heads(1, in: 120_000)
        island.showPrompt(.meeting(sync))
        island.showStopped(call)
        #expect(island.prompt == .meeting(sync) && rig.announced == [S.calendarHeadsUp("Sync")])
        island.answerPrompt(record: false)
        #expect(island.prompt == nil, "the line was dropped, not kept behind the heads-up")
    }

    // spec: note R25, spec: detection R4: a newer offer or heads-up replaces the line, answering nothing for it; a recording starting
    // ends it, and no line shows over another recording
    @Test(.timeLimit(.minutes(1))) func aNewerOfferOrHeadsUpReplacesTheLineAndARecordingEndsIt() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showStopped(call)
        island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 1)))
        #expect(island.prompt?.app == "Zoom")
        island.showStopped(call)
        island.showPrompt(.meeting(rig.heads(1, in: 120_000)))
        #expect(island.prompt?.kind == .meeting)
        island.answerPrompt(record: false)
        island.showStopped(call)
        island.endPrompt() // a recording starting (`willStart`)
        island.showRecording(RecordingSummary(noteID: "r", startMs: 0))
        #expect(island.prompt == nil && island.recording?.noteID == "r")
        island.showStopped(call)
        #expect(island.recording?.noteID == "r", "no line over another recording")
        #expect(rig.answers == ["dismiss " + S.calendarHeadsUp("Sync")] && rig.opened.isEmpty)
    }

    // spec: note R25, spec: detection R4: Open note opens that note and ends the line; Not now and its time end it, opening nothing
    @Test(.timeLimit(.minutes(1))) func openNoteOpensThatNoteAndNotNowOrItsTimeEndsIt() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showStopped(call)
        island.openStopped(.stopped(call))
        #expect(rig.opened == ["n1"] && island.prompt == nil)
        island.showStopped(call)
        island.answerPrompt(record: false)
        #expect(island.prompt == nil)
        island.showStopped(call)
        try await rig.asleep([30_000])
        rig.sleeper.wakeAll(); try await until { island.prompt == nil }
        #expect(island.prompt == nil && rig.opened == ["n1"] && !island.scheduled)
        // A button drawn for a line since replaced does nothing.
        island.showStopped(call)
        island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 1)))
        island.openStopped(.stopped(call))
        #expect(rig.opened == ["n1"] && island.prompt?.app == "Zoom")
    }

    // spec: note R25, spec: detection R4: neither answer nor the line's time reaches detection or the calendar
    @Test(.timeLimit(.minutes(1))) func itsAnswersReachNoDetectionOrCalendarAction() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showStopped(call); island.answerPrompt(record: true)
        island.showStopped(call); island.answerPrompt(record: false)
        island.showStopped(call); island.openStopped(.stopped(call))
        island.showStopped(call); try await rig.asleep([30_000]); rig.sleeper.wakeAll(); try await until { island.prompt == nil }
        #expect(rig.answers.isEmpty && rig.opened == ["n1"] && island.prompt == nil)
    }

    // spec: note R25, spec: detection R4: the island still showing the stopped note's recording gives way to the line, and that
    // recording's level reads end
    @Test(.timeLimit(.minutes(1))) func theStoppedNotesRecordingGivesWayToItAndItsLevelReadsEnd() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        var reads = 0
        island.levels = { reads += 1; return [] }
        island.showRecording(RecordingSummary(noteID: "n1", startMs: 0))
        island.visibilityChanged(true)
        try await until { reads > 0 }
        #expect(island.scheduled)
        island.showStopped(call)
        #expect(island.prompt == .stopped(call) && island.recording == nil)
        try await rig.asleep([30_000])
        let after = reads
        try await Task.sleep(for: .milliseconds(40)) // ten of the recording's read intervals, none of which may come
        #expect(reads == after)
        island.answerPrompt(record: false)
        #expect(island.prompt == nil && !island.scheduled)
    }

    // spec: note R25: notes-ready due while the line shows waits in one slot, the newest replacing it, and appears once the line
    // is dismissed
    @Test(.timeLimit(.minutes(1))) func notesReadyDueWhileTheLineShowsAppearsOnceItIsDismissed() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showStopped(call)
        island.showReady(noteID: "old"); island.showReady(noteID: "n2")
        #expect(island.prompt == .stopped(call))
        island.answerPrompt(record: false)
        #expect(island.phase == .ready(noteID: "n2"))
        // Its time up, and the end of the line any other way, show it too.
        island.showStopped(call); island.showReady(noteID: "n3")
        try await rig.asleep([30_000]); rig.sleeper.wakeAll(); try await until { island.phase == .ready(noteID: "n3") }
        #expect(island.phase == .ready(noteID: "n3"))
        island.showStopped(call); island.showReady(noteID: "n4")
        island.endPrompt()
        #expect(island.phase == .ready(noteID: "n4"))
    }

    // spec: note R25: Open note drops the pending notes-ready of the note it opens, and shows another note's
    @Test(.timeLimit(.minutes(1))) func openNoteDropsThePendingNotesReadyOfThatNote() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showStopped(call); island.showReady(noteID: "n1")
        island.openStopped(.stopped(call))
        #expect(rig.opened == ["n1"] && island.phase != .ready(noteID: "n1") && island.prompt == nil)
        island.showStopped(call); island.showReady(noteID: "n2")
        island.openStopped(.stopped(call))
        #expect(island.phase == .ready(noteID: "n2"))
    }

    // spec: note R25: a recording starting discards the notes-ready waiting behind the stop's line: Record's own turn ends the line,
    // through the app's wiring, and no notes-ready shows while the start is held before the feed shows the recording
    @Test(.timeLimit(.minutes(1))) func aRecordingStartingDiscardsTheWaitingNotesReady() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), island = runtime.island, hold = StartHold()
        island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32),
                                       builtin: true)] }
        island.pointer = { nil }; island.announce = { _ in } // off screen, and nothing is announced
        defer { island.hide() }
        island.showStopped(call); island.showReady(noteID: "n2")
        #expect(island.prompt == .stopped(call))
        soundingRecording(runtime)
        runtime.recording.noteChanged = { _ in } // the feed stays empty
        runtime.recording.startSession = { session in let opened = await session.start(); await hold.hold(); return opened }
        runtime.recording.record()
        #expect(island.prompt == nil && island.phase != .ready(noteID: "n2"), "gone in Record's own turn, and the waiting notes-ready with it")
        try await waitUntil { hold.entered }
        #expect(island.phase != .ready(noteID: "n2"))
        hold.release()
        try await waitUntil { runtime.recording.state == .recording }
        runtime.recording.stop()
        try await waitUntil { runtime.recording.state == .idle }
    }

    // spec: note R25: a newer stop's line, a recording, or a newer offer or heads-up replacing the line clears the pending notes-ready
    @Test(.timeLimit(.minutes(1))) func aNewerStopOrARecordingClearsThePendingNotesReady() async throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let rig = try HeadsUpRig(), island = rig.island
        defer { island.hide() }
        island.showStopped(call); island.showReady(noteID: "n2")
        island.showStopped(StoppedCall(noteID: "n3", endMs: call.endMs))
        island.answerPrompt(record: false)
        #expect(island.phase != .ready(noteID: "n2"))
        island.showStopped(call); island.showReady(noteID: "n2")
        island.showRecording(RecordingSummary(noteID: "n1", startMs: 0))
        island.hide()
        #expect(island.phase != .ready(noteID: "n2"))
        island.showStopped(call); island.showReady(noteID: "n2")
        island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 1)))
        island.answerPrompt(record: false)
        #expect(island.phase != .ready(noteID: "n2"))
    }
}

/// The island panel shown on `screen`, a stand-in screen off the real ones that only one test's island uses.
@MainActor private func islandPanel(on screen: ScreenInfo) -> NSWindow? {
    NSApp.windows.first { $0 is IslandPanel && $0.isVisible && $0.contentView != nil && screen.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.minY)) }
}
/// Whether the island's button labelled `label` can be pressed, from its panel's accessibility; nil when there is none.
@MainActor private func islandEnabled(_ panel: NSWindow, _ label: String) -> Bool? {
    var found: Bool?
    _ = accessibilityNodes(panel, stop: { node, object in
        guard node.role == "AXButton", node.label == label else { return false }
        found = object.value(forKey: "accessibilityEnabled") as? Bool; return true
    })
    return found
}

// spec: recording R36 R40: on the Mac, the recording's island follows the controller as the window's controls do: while the
// devices open its Pause is dimmed and its Stop is live; a Stop then is taken and both are dimmed until the recording ends;
// while it records both are live. Through the test runtime's controller over a stand-in device, its island off screen.
@MainActor @Test(.timeLimit(.minutes(1))) func theRecordingIslandsStopAndPauseFollowTheRecording() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), recording = runtime.recording, island = runtime.island
    let away = ScreenInfo(id: 9, frame: CGRect(x: -12000, y: 0, width: 1512, height: 982), notch: CGRect(x: -12000 + 656, y: 950, width: 200, height: 32), builtin: true)
    island.screens = { [away] }; island.pointer = { nil }
    soundingRecording(runtime)
    let configure = recording.configure, hold = StartHold()
    recording.configure = { session in await configure(session); await hold.hold() } // no session yet: the devices wait
    // The app's own observation shows the feed's summary on the island; the test runtime leaves that to the test.
    func shown() throws -> NSWindow {
        island.showRecording(try #require(runtime.feed.summary)); island.visibilityChanged(true); island.pointerInside(true)
        return try #require(islandPanel(on: away))
    }
    NSApp.finishLaunching(); askOwnAccessibility()
    recording.record()
    try await until { hold.entered }
    var panel = try shown()
    defer { island.hide() }
    try await until { islandEnabled(panel, S.recordStop()) == true && islandEnabled(panel, S.recordPause()) == false }
    #expect(islandEnabled(panel, S.recordStop()) == true && islandEnabled(panel, S.recordPause()) == false)
    recording.stop()
    try await until { islandEnabled(panel, S.recordStop()) == false }
    #expect(islandEnabled(panel, S.recordStop()) == false && islandEnabled(panel, S.recordPause()) == false)
    hold.release()
    try await until { recording.state == .idle }
    island.hide()
    recording.configure = configure
    recording.record()
    try await until { recording.state == .recording }
    panel = try shown()
    try await until { islandEnabled(panel, S.recordStop()) == true && islandEnabled(panel, S.recordPause()) == true }
    #expect(islandEnabled(panel, S.recordStop()) == true && islandEnabled(panel, S.recordPause()) == true)
    recording.stop()
    try await until { recording.state == .idle }
}

// spec: recording R40: on the Mac, once a Stop is taken the island's time stops at the Stop and says the recording is saving,
// open and closed, while it waits for its devices
@MainActor @Test(.timeLimit(.minutes(1))) func theRecordingIslandsTimeStopsAtTheStop() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), recording = runtime.recording, island = runtime.island
    let away = ScreenInfo(id: 9, frame: CGRect(x: -16000, y: 0, width: 1512, height: 982), notch: CGRect(x: -16000 + 656, y: 950, width: 200, height: 32), builtin: true)
    island.screens = { [away] }; island.pointer = { nil }
    soundingRecording(runtime)
    let configure = recording.configure, hold = StartHold()
    recording.configure = { session in await configure(session); await hold.hold() }
    NSApp.finishLaunching(); askOwnAccessibility()
    recording.record()
    try await until { hold.entered }
    let summary = try #require(runtime.feed.summary)
    island.showRecording(summary); island.visibilityChanged(true); island.pointerInside(true)
    defer { island.hide() }
    let panel = try #require(islandPanel(on: away))
    recording.stop()
    let stopMs = try #require(recording.stopMs), saving = S.recordSavingElapsed(clockText(max(0, stopMs - summary.startMs)))
    func says(_ text: String) -> Bool { UIRunCheckRules.shows(accessibilityNodes(panel), text) }
    try await until { says(saving) && nowMs() > stopMs + 1100 } // a running clock would be a second on by then
    #expect(says(saving))
    island.pointerInside(false) // the closed island shows the same time
    try await until { !island.hoverCardVisible && says(saving) }
    #expect(says(saving))
    hold.release()
    try await until { recording.state == .idle }
}
