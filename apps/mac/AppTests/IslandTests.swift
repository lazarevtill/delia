import AppKit
@testable import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import SwiftUI
import Testing

private let notched = ScreenInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: CGRect(x: 656, y: 950, width: 200, height: 32), builtin: true)
private let plain = ScreenInfo(id: 2, frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440), notch: nil, builtin: false)
private let presence = PresenceConfig(waveFps: 30, levelIntervalMs: 10, blinkMinMs: 5000, blinkMaxMs: 8000, blinkMs: 120, readySpinMs: 1,
                                      readyCheckMs: 2, readyHideMs: 40, hoverCardTransitionMs: 150, readyFadeMs: 600, mascotPoints: 24,
                                      hoverCardMinWidthPoints: 280)

/// Waits for `done`, up to 20 s, so a loaded host only waits longer; the expectation after it says what is missing.
@MainActor private func until(_ done: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
}

// spec: recording R40: the Mac island's screen, and its shape with and without a notch
@Test func placementUsesThePointerThenTheBuiltinThenTheMenuBarDisplay() {
    #expect(islandFrame(on: notched, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 0) == CGRect(x: 580, y: 950, width: 352, height: 32))
    #expect(islandFrame(on: notched, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 132) == CGRect(x: 580, y: 818, width: 352, height: 164))
    #expect(islandFrame(on: plain, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 0) == CGRect(x: 2712, y: 1416, width: 160, height: 24))
    // The open card is at least `hoverCardMinWidthPoints` wide, about the same centre; the notch's is wider already.
    #expect(islandFrame(on: plain, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 132, cardWidth: 280) == CGRect(x: 2652, y: 1284, width: 280, height: 156))
    #expect(islandFrame(on: plain, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 0, cardWidth: 280).width == 160)
    #expect(islandFrame(on: notched, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 132, cardWidth: 280) == CGRect(x: 580, y: 818, width: 352, height: 164))
    #expect(chooseScreen(pointer: CGPoint(x: 2000, y: 100), screens: [notched, plain])?.id == 2)
    #expect(chooseScreen(pointer: nil, screens: [plain, notched])?.id == 1)
    #expect(chooseScreen(pointer: nil, screens: [plain])?.id == 2)
    #expect(chooseScreen(pointer: nil, screens: []) == nil)
    let negative = ScreenInfo(id: 3, frame: CGRect(x: -2560, y: -300, width: 2560, height: 1440), notch: nil, builtin: false)
    #expect(islandFrame(on: negative, side: 76, pillGap: 8, pillHeight: 24, cardHeight: 0) == CGRect(x: -1360, y: 1116, width: 160, height: 24))
    let flatNotch = ScreenInfo(id: 4, frame: CGRect(x: 0, y: 0, width: 100, height: 100), notch: CGRect(x: 40, y: 100, width: 20, height: 0), builtin: true)
    #expect(islandFrame(on: flatNotch, side: 10, pillGap: 4, pillHeight: 24, cardHeight: 0).height == 24)
    #expect(chooseScreen(pointer: CGPoint(x: -100, y: 100), screens: [negative])?.id == 3)
}

// spec: recording R40: on the Mac, recording wins over notes-ready, a new recording chooses its screen again while the
// same recording keeps its own until that display goes, and each hide is an owned task tied to its note. The screens,
// the pointer and their changes are the island's own inputs.
@MainActor @Test(.timeLimit(.minutes(1))) func recordingWinsOverReadyAndANewRecordingResetsItsScreen() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    var hover: [Bool] = []
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    let onNotched = CGPoint(x: 100, y: 100), onPlain = CGPoint(x: 2000, y: 100)
    var screens = [notched, plain], pointer = onPlain
    island.screens = { screens }; island.pointer = { pointer }
    island.hoverCardChanged = { hover.append($0) }
    island.showReady(noteID: "a"); #expect(island.phase == .ready(noteID: "a") && island.hasPanel && island.screen?.id == 2)
    pointer = onNotched
    island.showRecording(RecordingSummary(noteID: "r1", startMs: 0))
    #expect(island.screen?.id == 1) // a new recording chooses again, also over notes-ready's panel
    try await Task.sleep(for: .milliseconds(80))
    #expect(island.recording?.noteID == "r1" && island.hasPanel) // a's hide did not fire into the recording
    pointer = onPlain
    island.showRecording(RecordingSummary(noteID: "r1", startMs: 0, newestLine: "hi"))
    #expect(island.recording?.newestLine == "hi" && island.screen?.id == 1) // the same recording stays put
    island.screensChanged()
    #expect(island.screen?.id == 1) // its display is still there
    screens = [plain]
    island.screensChanged()
    #expect(island.screen?.id == 2) // its display went away: the pointer's
    screens = [notched, plain]
    island.screensChanged()
    #expect(island.screen?.id == 2)
    island.showReady(noteID: "b"); #expect(island.recording?.noteID == "r1")
    pointer = onNotched
    island.showRecording(RecordingSummary(noteID: "r2", startMs: 0))
    #expect(island.recording?.noteID == "r2" && island.screen?.id == 1) // a new recording chooses again
    island.hide(); #expect(island.phase == .hidden && !island.hasPanel && !island.visible && island.screen == nil)
    island.showReady(noteID: "c")
    try await until { island.phase == .hidden }
    #expect(island.phase == .hidden && !island.hasPanel)
    #expect(hover.isEmpty)
}

// spec: recording R34 R36 R40: on the Mac, the hover card opens only on a visible recording island and is live demand
// while open; Pause is offered while running and resuming, Resume only while paused; levels are read only while the
// island is visible and recording, and nothing is read or scheduled once it hides. Hover and visibility come through
// the island's own inputs, never real pointer events.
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
    #expect(!island.hoverCardVisible && hover == [true, false, true, false]) // notes-ready has no card
    island.hide()
}

// spec: recording R40: on the Mac, a failed level read shows no source state or level, only that they are unavailable,
// until a read succeeds again; a cancelled read changes nothing
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedLevelReadShowsUnavailableUntilAReadSucceeds() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    enum Read { case works, fails, cancelled }
    var read = Read.works, reads = 0
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(Color.clear) })
    island.levels = {
        reads += 1
        switch read {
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
    read = .cancelled
    var before = reads
    try await until { reads >= before + 3 }
    #expect(island.sources.count == 1 && !island.levelsUnavailable)
    read = .fails
    try await until { island.levelsUnavailable }
    #expect(island.levelsUnavailable && island.sources.isEmpty)
    before = reads
    try await until { reads >= before + 3 }
    #expect(island.levelsUnavailable && island.sources.isEmpty)
    read = .works
    try await until { !island.levelsUnavailable }
    #expect(!island.levelsUnavailable && island.sources.first?.level == 0.5)
    read = .fails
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
    var screens = [plain, notched]
    island.screens = { screens }; island.pointer = { CGPoint(x: 2000, y: 100) } // on the plain screen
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
    screens = [plain] // the lid closes: the menu-bar display has no notch, so the island does not rest there
    island.screensChanged()
    #expect(island.phase == .hidden && !island.hasPanel && island.keepsRest)
    screens = [plain, notched] // the lid opens again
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

// spec: recording R42: on the Mac, at rest the island draws only the notch's black; with its card open the menu-bar
// row beside the notch stays empty, not even the mascot, who sits in the card beside Record, and nothing of her is
// behind the notch
@MainActor @Test(.timeLimit(.minutes(1))) func theRestingIslandDrawsOnlyTheNotchAndTheCardWithTheMascotInIt() throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let (art, colours) = try brand()
    let offScreen = ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -8000 + 656, y: 950, width: 200, height: 32), builtin: true)
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(EmptyView()) })
    island.screens = { [offScreen] }; island.pointer = { nil }
    island.keepAtRest(true)
    defer { island.keepAtRest(false) }
    island.visibilityChanged(true)
    func render(_ width: CGFloat, _ height: CGFloat) throws -> CGImage {
        try #require(ImageRenderer(content: IslandView(island: island, art: art, colours: colours, forceOpaque: true).frame(width: width, height: height)).cgImage)
    }
    let rest = try render(200, 32)
    #expect(pixel(rest, x: 100, y: 12) == [0, 0, 0, 255]) // the notch's own black, which takes the pointer
    #expect(pixel(rest, x: 0, y: 31)[3] == 0) // inside the hardware's rounded corner
    island.pointerInside(true)
    #expect(island.hoverCardVisible)
    let open = try render(352, 164)
    let beside = (0..<32).flatMap { y in (Array(0..<76) + Array(276..<352)).map { x in pixel(open, x: x, y: y) } }
    #expect(beside.allSatisfy { $0[3] == 0 }) // the menu-bar row beside the notch: nothing drawn, not even her
    let behind = (94..<258).flatMap { x in (2..<30).map { y in pixel(open, x: x, y: y) } }
    #expect(behind.allSatisfy { $0 == [0, 0, 0, 255] }) // nothing of her behind the notch
    let card = (32..<164).flatMap { y in (0..<352).map { x in pixel(open, x: x, y: y) } }
    #expect(card.contains { $0[3] == 255 && $0[0] > 200 && $0[1] > 120 && $0[2] < 170 }) // her coral, in the card
    #expect(pixel(open, x: 4, y: 150) == [0, 0, 0, 255]) // the card
}

// spec: recording R42: on the Mac, the window server sends the resting island only the pointer over the notch and its
// open card; beside the notch a click reaches the menu bar. Read with `windowNumber(at:)`, the window a mouse-down there
// would hit, on a stand-in notch on the main screen; no event is sent. A locked screen covers every window, so then the
// hits cannot be read and only the drawing above holds.
@MainActor @Test(.timeLimit(.minutes(1))) func theRestingIslandLetsClicksBesideTheNotchThrough() async throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let (art, colours) = try brand()
    let main = try #require(NSScreen.screens.first).frame
    let notch = CGRect(x: main.minX + 300, y: main.minY + 300, width: 200, height: 32)
    let island = IslandController(presence: presence, actions: IslandActions(),
                                  makeView: { AnyView(IslandView(island: $0, art: art, colours: colours, forceOpaque: true)) })
    island.screens = { [ScreenInfo(id: 1, frame: main, notch: notch, builtin: true)] }; island.pointer = { nil }
    island.keepAtRest(true)
    defer { island.keepAtRest(false) }
    island.visibilityChanged(true)
    let panel = try #require(NSApp.windows.first { $0 is IslandPanel && $0.frame == notch }) // this island's, not another test's
    func hits(_ x: CGFloat, _ y: CGFloat) -> Bool {
        panel.displayIfNeeded()
        return NSWindow.windowNumber(at: NSPoint(x: x, y: y), belowWindowWithWindowNumber: 0) == panel.windowNumber
    }
    // The test process's occlusion state is not kept up to date, so the lock is read from the session.
    guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else { return }
    try await until { hits(notch.midX, notch.midY) } // once the window server has its pixels
    #expect(hits(notch.midX, notch.midY))
    island.pointerInside(true)
    try await until { hits(notch.midX, notch.minY - 60) }
    // The notch and the card take it; anywhere in the row beside the notch the menu bar does.
    let row = stride(from: notch.minX - 74, through: notch.minX - 2, by: 4).map { (x: $0, y: notch.midY) }
        + stride(from: notch.maxX + 2, through: notch.maxX + 74, by: 4).map { (x: $0, y: notch.midY) }
    #expect(hits(notch.midX, notch.midY) && hits(notch.midX, notch.minY - 60) && !row.contains { hits($0.x, $0.y) })
}

/// A microphone reader the test holds, as a slow sound system: each read takes up to 400 ms and stops early once its
/// task is cancelled; the reads at once are counted.
private final class SlowReads: @unchecked Sendable {
    private let lock = NSLock()
    private var started = 0, running = 0, most = 0, cancelled = 0
    let devices: AudioDevices
    init(_ devices: AudioDevices) { self.devices = devices }
    func read() -> AudioDevices {
        lock.withLock { started += 1; running += 1; most = max(most, running) }
        defer { lock.withLock { running -= 1 } }
        for _ in 0..<40 {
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

// spec: recording R40: the Mac island renders dark with the material, and opaque black under Reduce Transparency and
// Increase Contrast; both branches of the open hover card are rendered here, not only compiled
@MainActor @Test(.timeLimit(.minutes(1))) func islandRendersWithTheMaterialAndWithTheOpaqueFallback() throws {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let colours = try JSONDecoder().decode(BrandColours.self, from: Data(contentsOf: root.appending(path: "shared/brand/tokens/delia-colours.json")))
    func read(_ name: String) throws -> MascotArt { try MascotArt.parse(try String(contentsOf: root.appending(path: "shared/brand/mascot/\(name).svg"), encoding: .utf8)) }
    let art = MascotArtSet(base: try read("delia-base"), recording: try read("delia-recording"), ready: try read("delia-ready"))
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(EmptyView()) })
    island.showRecording(RecordingSummary(noteID: "r", startMs: 0, newestLine: "line"))
    defer { island.hide() }
    island.visibilityChanged(true); island.pointerInside(true)
    #expect(island.hoverCardVisible)
    let height = (island.screen?.notch?.height ?? island.pillHeight) + island.cardHeight
    func render(_ opaque: Bool) -> CGImage? {
        ImageRenderer(content: IslandView(island: island, art: art, colours: colours, forceOpaque: opaque).frame(width: 352, height: height)).cgImage
    }
    let material = try #require(render(false)), fallback = try #require(render(true))
    #expect(material.width == fallback.width && material.height == fallback.height)
    // Low in the card, clear of its text and buttons: opaque black only in the fallback.
    let x = 176, y = Int(height) - 4
    #expect(pixel(fallback, x: x, y: y) == [0, 0, 0, 255])
    #expect(pixel(material, x: x, y: y) != [0, 0, 0, 255])
}
