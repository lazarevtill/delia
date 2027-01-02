import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import SwiftUI
import Synchronization
import Testing

/// A window of the test process, shown briefly while `check-all.sh` runs; no desktop input. Pumps the main queue so
/// SwiftUI's geometry callbacks reach the viewport.
@MainActor private func settle() async throws {
    for _ in 0..<25 {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try await Task.sleep(for: .milliseconds(20))
    }
}
/// Pumps the main queue until `done` holds, or 20 s pass, which is a failure, so a loaded host only waits longer. `done` can act,
/// as a click that is asked again until it lands: it is not asked again once it held.
@MainActor private func until(sourceLocation: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while !done() {
        guard ContinuousClock.now < deadline else { Issue.record("not reached in 20 s", sourceLocation: sourceLocation); return }
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// The screen frames (y up) of the window's accessibility nodes that `match` takes.
@MainActor private func accessibilityFrames(_ window: NSWindow, _ match: (AccessibilityNode) -> Bool) -> [CGRect] {
    var frames: [CGRect] = []
    _ = accessibilityNodes(window, stop: { node, object in
        if match(node), let frame = object.value(forKey: "accessibilityFrame") as? NSValue { frames.append(frame.rectValue) }
        return false
    })
    return frames
}

@MainActor private func show(_ view: some View, width: CGFloat, height: CGFloat) -> NSWindow {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view)
    window.orderFrontRegardless() // a window of the test process, shown briefly, with no input
    window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
    return window
}

// spec: mcp R1 summary R12. A grouped form can report a new control late even without another size change.
@MainActor @Test func settingsWaitsForTheRequestedControlAndRespectsTheNextScroll() async {
    let ui = UIState()
    let request = UIState.SettingsRequest(section: .aiApps)
    for readyAfter in [1, 3, 4] {
        var attempts = 0, focusedAt: Int?
        ui.settingsRequest = request
        await SettingsPage.reveal(request, in: ui, attempts: 3, scroll: { attempts += 1 },
                                  visible: { attempts >= readyAfter }, focus: { focusedAt = attempts }, settle: {})
        #expect(ui.settingsRequest == nil && attempts == min(readyAfter, 3))
        #expect(focusedAt == (readyAfter <= 3 ? readyAfter : nil))
    }
    for next in [nil, UIState.SettingsRequest(section: .summaries)] {
        var attempts = 0, focused = false
        ui.settingsRequest = request
        await SettingsPage.reveal(request, in: ui, attempts: 3, scroll: { attempts += 1 },
                                  visible: { true }, focus: { focused = true },
                                  settle: { if attempts == 1 { ui.settingsRequest = next } })
        #expect(attempts == 1 && !focused && ui.settingsRequest == next)
    }
}

// spec: mcp R1 summary R12. Opening Settings directly or following its link never asks for a key or grants access.
@MainActor @Test(.timeLimit(.minutes(1))) func assistantSetupRevealsTheSummaryPickerWithoutChangingEitherSetting() async throws {
    for first in [UIState.SettingsSection.aiApps, .summaries] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), apps = runtime.aiApps
        apps.helperAvailable = { _ in first == .aiApps }; apps.onReadOnlyVolume = { _ in false }
        apps.appURL = { _ in nil }; apps.isProgram = { _ in false }
        let engine = runtime.engines.chosen.id
        runtime.ui.settingsRequest = .init(section: first)
        let window = show(SettingsPage(runtime: runtime), width: 480, height: 420)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func visible(_ text: String) -> Bool {
            accessibilityFrames(window) { $0.label == text || $0.value == text }.contains { !$0.isEmpty && window.frame.contains($0) }
        }
        func revealed(_ label: String) async throws {
            try await until { runtime.ui.settingsRequest == nil }
            try await settle()
            #expect(visible(label), "Opened at \(first), expected \(label) inside Settings")
        }
        if first == .summaries {
            try await revealed(S.summaryEngineMac())
            runtime.ui.settingsRequest = .init(section: .aiApps)
        }
        try await revealed(S.mcpSwitch())
        let button = try #require(accessibilityNodes(window).first { $0.identifier == "assistant-summary-settings" })
        #expect(button.label == S.mcpSummarySettingsMac() && visible(button.label))
        #expect(pressAccessibilityElement(window, label: button.label))
        try await revealed(S.summaryEngineMac())

        // Changing the height of another section after scrolling away must not pull the picker back.
        #expect(scrollToAccessibilityElement(window, label: S.settingsTroubleshooting()))
        try await until { visible(S.settingsTroubleshooting()) }
        #expect(pressAccessibilityElement(window, label: S.settingsTroubleshooting()))
        try await settle()
        #expect(!visible(S.summaryEngineMac()))
        runtime.ui.settingsRequest = .init(section: .summaries)
        try await revealed(S.summaryEngineMac())
        #expect(runtime.engines.chosen.id == engine)
        #expect(!apps.on && !runtime.appSettings.value.mcpServer && apps.outcomes.isEmpty)
    }
}

// spec: mcp R1. A save failure must be visible beside the same Copy button as the paste instructions.
// The switch and its status at the start of this section can be far above a short window.
@MainActor @Test(.timeLimit(.minutes(1)), arguments: [false, true])
func otherAppsShowsWhereToPasteInAShortWindow(saveFails: Bool) async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { data, file in
        if saveFails { throw POSIXError(.EIO) }
        try writeAtomic(data, to: file)
    })
    let apps = runtime.aiApps
    apps.hold()
    apps.helper = dir.root.appending(path: "delia-mcp")
    var copied = false
    apps.copy = { _ in copied = true; return true }
    let window = show(ScrollViewReader { proxy in
        Form {
            AiAppsSection(apps: apps, work: runtime.settingsWork, ui: runtime.ui, scroller: proxy)
            Color.clear.frame(height: 240)
        }.formStyle(.grouped)
    }, width: 480, height: 420)
    defer { window.close() }
    NSApp.finishLaunching(); askOwnAccessibility()
    let copy = S.mcpCopyEntryLabel(S.mcpAppOther())
    func visible(_ text: String) -> Bool {
        accessibilityFrames(window) { $0.label == text || $0.value == text }.contains { !$0.isEmpty && window.frame.contains($0) }
    }
    try await until { scrollToAccessibilityElement(window, label: copy) }
    try await until { visible(copy) }
    #expect(pressAccessibilityElement(window, label: copy))
    try await until { saveFails ? apps.saveFailure == .setup("other-mcp") : apps.outcomes["other-mcp"] == .copied }
    try await settle()
    #expect(copied == !saveFails && apps.on == !saveFails)
    #expect(visible(copy))
    #expect(visible(saveFails ? S.mcpNotSaved() : S.mcpCopied()))
    if !saveFails {
        #expect(visible(S.mcpPasteOther()))
        apps.copy = { _ in false }
        #expect(pressAccessibilityElement(window, label: copy))
        try await until { if case .copyFailed = apps.outcomes["other-mcp"] { true } else { false } }
        try await settle()
        let row = try #require(apps.rows.first { $0.id == "other-mcp" })
        let entry = setupText(row, helper: apps.helper.path)
        #expect(visible(S.mcpCopyFailed(S.mcpAppOther())))
        #expect(visible(S.mcpAccessOn()))
        #expect(visible(entry))
        await apps.setSwitch(false)
        try await settle()
        #expect(!accessibilityNodes(window).contains { $0.label == entry || $0.value == entry })
        apps.copy = { _ in true }
        let plugin = S.mcpCopyRequestLabel(S.mcpAppChatgpt())
        try await until { scrollToAccessibilityElement(window, label: plugin) }
        try await until { visible(plugin) }
        #expect(pressAccessibilityElement(window, label: plugin))
        try await until { apps.outcomes["chatgpt-desktop"] == .copied }
        try await settle()
        #expect(visible(plugin) && visible(S.mcpPluginHint()))
        #expect(visible(S.mcpCopied()) && visible(S.mcpPastePlugin()))

        for (id, file) in [("vscode", "~/.copilot/mcp-config.json"), ("cursor", "~/.cursor/mcp.json")] {
            let button = S.mcpCopyEntryLabel(aiAppName(id))
            try await until { scrollToAccessibilityElement(window, label: button) }
            try await until { visible(button) }
            #expect(pressAccessibilityElement(window, label: button))
            try await until { apps.outcomes[id] == .copied }
            try await settle()
            #expect(visible(button) && visible(file))
        }
    }
}

// spec: mcp R1. A failed add or existing entry near the lower edge must expose the warning and the separate actions.
@MainActor @Test(.timeLimit(.minutes(1)), arguments: ["claude-code", "codex"])
func aFailedAddRevealsTheChoiceAndWarningTogether(_ id: String) async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), apps = runtime.aiApps
    apps.hold()
    let codex = id == "codex"
    apps.isProgram = { $0.lastPathComponent == (codex ? "codex" : "claude") }
    apps.run = { _, _, _, _, _, _ in .ended(codex ? 0 : 1) }
    let window = show(SettingsPage(runtime: runtime), width: 480, height: 420)
    defer { window.close() }
    NSApp.finishLaunching(); askOwnAccessibility()
    let name = aiAppName(id), connect = S.mcpConnectLabel(name)
    func visible(_ text: String) -> Bool {
        accessibilityFrames(window) { $0.label == text || $0.value == text }.contains { !$0.isEmpty && window.frame.contains($0) }
    }
    try await settle()
    try await until { scrollToAccessibilityElement(window, label: connect) }
    try await until { visible(connect) }
    #expect(pressAccessibilityElement(window, label: connect))
    try await until { apps.outcomes[id] == (codex ? .existing : .failed) }
    try await settle()
    let warnings = codex ? [S.mcpCodexExisting(), S.mcpCodexHint()] : [S.mcpFailed(name), S.mcpReplaceWarning()]
    for line in warnings + [S.mcpAccessOn(), S.mcpChooseLabel(name), S.mcpReplaceLabel(name)] {
        #expect(visible(line), "\(line)")
    }
    if codex {
        #expect(!visible(S.mcpReplaceWarning()))
        #expect(pressAccessibilityElement(window, label: S.mcpReplaceLabel(name)))
        try await until { apps.outcomes[id] == .added }
    }
}

// spec: recording R34: a rendered transcript measures its lazy rows and re-measures them for a restore
@MainActor @Test(.timeLimit(.minutes(1))) func renderedTranscriptMeasuresItsLazyRows() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = (0..<40).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 500), endMs: Int64($0 * 500 + 400), text: "Line \($0)") }
    try await store.save(note)
    await runtime.library.select(note.header.id)
    let model = runtime.transcription.transcript, viewport = runtime.viewport
    let window = show(TranscriptView(runtime: runtime, noteID: note.header.id), width: 320, height: 240)
    defer { window.close() }
    try await until { viewport.frames["l0"] != nil }
    try await settle()
    // In a test process (no application run loop) SwiftUI lays the lazy rows out and reports their frames through the
    // generation-stamped measurement, but delivers no scroll geometry; the scroll paths are the UI check's.
    #expect(viewport.frames["l0"] != nil && viewport.frames["l30"] == nil && viewport.estimatedY("l39") > 240)
    // A restore to a row in view, where the view is: nothing moves, so only the measurement its generation asks of the drawn
    // row can complete it; no frame is given by hand.
    viewport.viewport(CGRect(x: 0, y: 0, width: 320, height: 240), contentHeight: 2000)
    viewport.restore(.anchor(lineID: "l1", offset: Double(-(viewport.frames["l1"]?.minY ?? 0))), lines: model.lines)
    #expect(viewport.pending != nil && viewport.restoreGeneration == 1)
    try await until { viewport.pending == nil }
    #expect(viewport.pending == nil && viewport.requestedY == nil, "completed by the row's own measurement")
}

// spec: recording R34: a transcript view taken down leaves nothing of it held: its scroller is freed, as the viewport's and the
// scroller's stored callbacks hold the view's parts weakly, not the view's value
@MainActor @Test(.timeLimit(.minutes(1))) func aTranscriptViewTakenDownIsFreed() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = (0..<40).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 500), endMs: Int64($0 * 500 + 400), text: "Line \($0)") }
    try await store.save(note)
    await runtime.library.select(note.header.id)
    final class Weak { weak var object: AnyObject?; init(_ object: AnyObject) { self.object = object } }
    var made: [Weak] = []
    transcriptScrollerMade = { made.append(Weak($0)) }
    defer { transcriptScrollerMade = nil }
    var window: NSWindow? = show(TranscriptView(runtime: runtime, noteID: note.header.id), width: 320, height: 240)
    try await until { runtime.viewport.frames["l0"] != nil }
    try await settle()
    #expect(made.contains { $0.object != nil }, "the view's scroller lives while it shows")
    let host = Weak(try #require(window?.contentView))
    autoreleasepool { window?.makeFirstResponder(nil); window?.contentView = nil; window?.close(); window = nil }
    try await until { made.allSatisfy { $0.object == nil } }
    #expect(made.allSatisfy { $0.object == nil }, "\(made.filter { $0.object != nil }.count) of \(made.count) scrollers still held, the hosting view \(host.object == nil ? "freed" : "held")")
}

// spec: recording R34: an open measures the rows and the content height again, as the window's rows can report before
// the page opens the note, so the reader's place and whether the view is at the bottom are known before any scroll
@MainActor @Test(.timeLimit(.minutes(1))) func anOpenMeasuresTheRowsAndTheHeightAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = (0..<40).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 500), endMs: Int64($0 * 500 + 400), text: "Line \($0)") }
    try await store.save(note)
    await runtime.library.select(note.header.id) // the page's transcript is the selected note's
    let model = runtime.transcription.transcript, viewport = runtime.viewport
    let window = show(TranscriptView(runtime: runtime, noteID: note.header.id), width: 320, height: 240)
    defer { window.close() }
    try await until { viewport.frames["l0"] != nil && viewport.contentHeight > 240 && viewport.visible.height > 0 }
    let clip = viewport.visible
    viewport.open("other", lines: []); viewport.open(note.header.id, lines: model.lines)
    try await until { viewport.frames["l0"] != nil && viewport.contentHeight > 240 }
    try await settle()
    #expect(viewport.frames["l0"] != nil && viewport.contentHeight > 240)
    #expect(clip.height > 0 && viewport.visible == clip, "a window of the same size still reports its clip after an open")
}

// spec: recording R34. The inspector and its replacement can briefly show the same note. The outgoing
// view still lays out during the transition and must never write its measurements to the new one.
@MainActor @Test(.timeLimit(.minutes(1))) func theNewTranscriptOwnsTheRowsWhenBothViewsShowTheSameNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = (0..<40).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 500), endMs: Int64($0 * 500 + 400), text: "Line \($0)") }
    try await store.save(note)
    await runtime.library.select(note.header.id)
    let v = runtime.viewport
    let old = show(TranscriptView(runtime: runtime, noteID: note.header.id), width: 320, height: 240)
    defer { old.close() }
    try await until { v.frames["l0"] != nil }
    let incoming = show(TranscriptView(runtime: runtime, noteID: note.header.id), width: 680, height: 400)
    defer { incoming.close() }
    try await until { (v.frames["l0"]?.width ?? 0) > 500 }
    try await settle()
    old.setContentSize(NSSize(width: 285, height: 350))
    try await settle()
    #expect((v.frames["l0"]?.width ?? 0) > 500)
}

// spec: insights R2: a click on the whole title opens and folds it; a ready note with lines has Speaker insights over its transcript, folded until opened; opened, each speaker
// shows by the note's name for them, most talk first, with their share and a timeline named for screen readers. Opened
// through its own accessibility press in a window of the test process; no input is sent.
@MainActor @Test(.timeLimit(.minutes(1))) func speakerInsightsOpenOverTheTranscriptOfAReadyNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 61000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "p2", name: "Anna", color: 1, isMe: false)]
    note.body.lines = [NoteLine(id: "l0", speaker: "me", startMs: 0, endMs: 5000, text: "Shall we start?"),
                       NoteLine(id: "l1", speaker: "p2", startMs: 6000, endMs: 26000, text: "Yes, the beta goes out on Thursday.")]
    try await store.save(note)
    await runtime.library.select(note.header.id)
    let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
    defer { window.close() }
    NSApp.finishLaunching(); askOwnAccessibility()
    func texts() -> [String] { accessibilityNodes(window).flatMap { [$0.label, $0.value] } }
    try await until { texts().contains(S.insightsHeading()) }
    #expect(texts().contains(S.insightsHeading()) && !texts().contains(S.insightsTimeline("Anna")), "folded until opened")
    // The one element named by the title, whose frame is the whole row, not a chevron's.
    func fold() -> NSObject? {
        var found: NSObject?
        _ = accessibilityNodes(window, stop: { node, object in
            guard node.role == "AXDisclosureTriangle", node.label == S.insightsHeading() else { return false }
            found = object; return true
        })
        return found
    }
    let toggle = try #require(fold())
    let row = try #require(accessibilityFrames(window, { $0.role == "AXDisclosureTriangle" && $0.label == S.insightsHeading() }).first)
    #expect(row.width > 100 && row.height < 40, "the element is the title row, not a chevron")
    #expect(accessibilityNodes(window).filter { $0.label == S.insightsHeading() }.map(\.value) == ["0"], "one element, announced once")
    _ = toggle.perform(NSSelectorFromString("accessibilityPerformPress"))
    try await until { texts().contains(S.insightsTimeline("Anna")) }
    #expect(accessibilityNodes(window).filter { $0.label == S.insightsHeading() }.map(\.value) == ["1"])
    let openRow = try #require(accessibilityFrames(window, { $0.role == "AXDisclosureTriangle" && $0.label == S.insightsHeading() }).first)
    #expect(openRow.height < 40, "opened, the element is still the title row, not the group")
    let shown = texts()
    let anna = try #require(shown.firstIndex(of: S.insightsTimeline("Anna"))), me = try #require(shown.firstIndex(of: S.insightsTimeline("Me")))
    #expect(anna < me, "most talk first")
    #expect(shown.contains(S.insightsShare("80")) && shown.contains(S.insightsShare("20")))
    _ = try #require(fold()).perform(NSSelectorFromString("accessibilityPerformPress"))
    try await until { !texts().contains(S.insightsTimeline("Anna")) }
    #expect(!texts().contains(S.insightsTimeline("Anna")), "pressed again, it folds")
}

// spec: playback R2 R3 R4: a ready note whose audio is kept has its player and Save clip…, Play from on each line, Select for clip,
// and a Play for each speaker in Speaker insights; Save clip with no line chosen says to choose lines first, and a chosen span is
// written as a clip, one save at a time, two saves to one new place writing one clip and refusing the other; a recorded note whose
// audio is gone, as after a sweep, has none of them and says so; and the window closing lets the player go. Through the page's own
// accessibility actions in a window of the test process; the player's start is held, so nothing is heard.
@MainActor @Test(.timeLimit(.minutes(1))) func aKeptRecordingHasItsPlayerAndAGoneOneSaysSo() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    var started = 0
    runtime.player.start = { _ in started += 1 }
    func note(_ start: Int64, kept: Bool) async throws -> StoredNote {
        var note = try await store.create(startMs: start, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = start + 4000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "p2", name: "Anna", color: 1, isMe: false)]
        note.body.lines = [NoteLine(id: "l0", speaker: "me", startMs: 0, endMs: 1500, text: "Shall we start?"),
                           NoteLine(id: "l1", speaker: "p2", startMs: 2000, endMs: 3500, text: "Yes.")]
        try await store.save(note)
        if kept { try writeWav(Array(repeating: 0, count: 4 * sampleRate), to: store.folder(note.header.id).appending(path: CaptureSource.microphone.file)) }
        return note
    }
    let kept = try await note(1000, kept: true), gone = try await note(9000, kept: false)
    await runtime.library.select(kept.header.id)
    let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
    defer { window.close() }
    NSApp.finishLaunching(); askOwnAccessibility()
    func texts() -> [String] { accessibilityNodes(window).flatMap { [$0.label, $0.value] } }
    try await until { texts().contains(S.playbackClipAs()) && runtime.player.player != nil }
    #expect(texts().contains(S.playbackClipAs()) && !texts().contains(S.playbackGone()))
    try await until { (runtime.player.player?.currentItem?.duration.seconds ?? 0) >= 4 }
    #expect(runtime.player.player?.currentItem?.duration.seconds ?? 0 >= 4, "the recording is loaded whole")
    #expect(await saveClip(kept, runtime: runtime, window: nil) == S.playbackClipSelect(), "no line chosen")
    #expect(performAccessibilityAction(window, label: "0:00", action: S.playbackSelect()))
    #expect(runtime.player.clip == ["l0"])
    #expect(performAccessibilityAction(window, label: "0:02", action: S.playbackSeek("0:02")) && started == 1)
    let out = dir.root.appending(path: "clip.wav")
    #expect(await saveClip(kept, span: try #require(clipSpan(runtime.transcription.transcript.lines, selected: runtime.player.clip)), to: out,
                           replace: false, runtime: runtime) == S.playbackClipSaved("clip.wav"))
    #expect(try Data(contentsOf: out).count == 44 + 2 * 1500 * 16)
    #expect(await saveClip(kept, span: ClipSpan(startMs: 0, endMs: 1500), to: dir.root.appending(path: "missing/clip.wav"), replace: false, runtime: runtime)
            == S.playbackClipNotSaved(), "a failed write in plain words")
    // Two saves the panel both found free for one new place: one clip is written and the other refused.
    let twice = dir.root.appending(path: "twice.wav")
    async let first = saveClip(kept, span: ClipSpan(startMs: 0, endMs: 1500), to: twice, replace: false, runtime: runtime)
    async let second = saveClip(kept, span: ClipSpan(startMs: 2000, endMs: 3500), to: twice, replace: false, runtime: runtime)
    let answers = await [first, second]
    #expect(answers.sorted() == [S.playbackClipExists(), S.playbackClipSaved("twice.wav")].sorted() && !runtime.player.exporting)
    // The panel answers Save for a place it found free; another writer takes the place right after its answer, before the save goes
    // on: the answer, taken in the panel's own completion, was a new file, so the other writer's file is left as it was.
    let raced = dir.root.appending(path: "raced.wav")
    #expect(await saveClip(kept, runtime: runtime, window: nil, present: { answer in
        answer(.OK, raced)
        try? writeWav([9], to: raced) // the other writer, after the panel's answer
    }) == S.playbackClipExists())
    #expect(try Data(contentsOf: raced).count == 46, "the other writer's file as it was")
    runtime.player.exporting = true // a clip still being written: Save clip… waits, with no panel
    #expect(await saveClip(kept, runtime: runtime, window: nil) == nil)
    runtime.player.exporting = false
    var toggle: NSObject?
    _ = accessibilityNodes(window, stop: { node, object in
        guard node.role == "AXDisclosureTriangle" else { return false }
        toggle = object; return true
    })
    _ = try #require(toggle).perform(NSSelectorFromString("accessibilityPerformPress"))
    try await until { texts().contains(S.playbackPlaySpeaker("Anna")) }
    #expect(texts().contains(S.playbackPlaySpeaker("Anna")) && texts().contains(S.playbackPlaySpeaker("Me")))
    await runtime.library.select(gone.header.id)
    try await until { texts().contains(S.playbackGone()) }
    #expect(texts().contains(S.playbackGone()) && !texts().contains(S.playbackClipAs()) && runtime.player.player == nil)
    #expect(!performAccessibilityAction(window, label: "0:00", action: S.playbackSelect()))
    #expect(await saveClip(gone, span: ClipSpan(startMs: 0, endMs: 1500), to: out, replace: true, runtime: runtime) == S.playbackGone())
    // Back to the kept note, then its audio swept: the player goes and the page says so.
    await runtime.library.select(kept.header.id)
    try await until { runtime.player.player != nil }
    try FileManager.default.removeItem(at: store.folder(kept.header.id).appending(path: CaptureSource.microphone.file))
    await runtime.library.select(gone.header.id); await runtime.library.select(kept.header.id) // the audio looked at again
    try await until { runtime.player.transport == nil && texts().contains(S.playbackGone()) }
    #expect(runtime.player.transport == nil && texts().contains(S.playbackGone()))
    // The window closing lets the player go.
    try writeWav(Array(repeating: 0, count: 4 * sampleRate), to: store.folder(kept.header.id).appending(path: CaptureSource.microphone.file))
    await runtime.library.select(gone.header.id); await runtime.library.select(kept.header.id)
    try await until { runtime.player.transport != nil }
    window.contentView = nil; window.close() // as the app's window closing takes its views down
    try await until { runtime.player.transport == nil }
    #expect(runtime.player.transport == nil && runtime.player.noteID == nil)
}

// spec: note R6: a failed listing offers one Retry, which lists the notes again. The button is pressed through its own
// accessibility action in a window of the test process; no desktop input is sent.
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedListingOffersOneRetryThatListsAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var failing = true
    let runtime = try AppRuntime(dir: dir, list: { store in if failing { throw CocoaError(.fileReadNoPermission) }; return try await store.list() })
    _ = try await runtime.recording.store.create(startMs: 1, title: "kept", startLocal: "2026-11-08 09:00", status: .ready)
    await runtime.library.reload()
    #expect(runtime.library.listFailed && runtime.library.rows.isEmpty)
    failing = false
    let window = show(NotesPage(runtime: runtime, library: runtime.library, search: runtime.search, collections: runtime.collections, recording: nil,
                                importer: runtime.importer, transcription: runtime.transcription), width: 320, height: 480)
    defer { window.close() }
    NSApp.finishLaunching() // the test process's app answers its own accessibility client only once launched
    askOwnAccessibility()
    func retries() -> [AccessibilityNode] { accessibilityNodes(window).filter { $0.role == "AXButton" && $0.label == S.notesActionRetry() } }
    try await until { !retries().isEmpty }
    #expect(retries().count == 1)
    var button: NSObject?
    _ = accessibilityNodes(window, stop: { node, object in
        guard node.role == "AXButton", node.label == S.notesActionRetry() else { return false }
        button = object; return true
    })
    _ = try #require(button).perform(NSSelectorFromString("accessibilityPerformPress"))
    try await until { !runtime.library.listFailed }
    #expect(!runtime.library.listFailed && runtime.library.rows.map(\.header.title) == ["kept"])
    try await until { retries().isEmpty }
    #expect(retries().isEmpty)
}

// spec: note R7 R17: a chosen note that the toolbar's Collection filter hides leaves the choice at once, though the filter makes the
// list anew, so the bar's Move to Trash takes only the note the list shows: the hidden one stays listed and out of the Trash. The
// bar's button is pressed through its own accessibility action in a window of the test process; no desktop input is sent.
@MainActor @Test(.timeLimit(.minutes(1))) func aChosenNoteAFilterHidesLeavesTheChoiceAndStays() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    let shown = try await store.create(startMs: 2, title: "Alpha", startLocal: "2026-11-08 09:00", status: .ready)
    let hidden = try await store.create(startMs: 1, title: "Beta", startLocal: "2026-11-08 08:00", status: .ready)
    await runtime.library.reload()
    #expect(await runtime.collections.change(.add(name: "Work")).value)
    let work = try #require(runtime.collections.list.first).id
    #expect(await runtime.collections.change(.move(note: shown.header.id, collection: work)).value)
    runtime.library.selection = .page(.notes)
    let window = show(NotesPage(runtime: runtime, library: runtime.library, search: runtime.search, collections: runtime.collections, recording: nil,
                                importer: runtime.importer, transcription: runtime.transcription), width: 480, height: 480)
    defer { window.close() }
    NSApp.finishLaunching() // the test process's app answers its own accessibility client only once launched
    askOwnAccessibility()
    func shows(_ text: String) -> Bool { UIRunCheckRules.shows(accessibilityNodes(window), text) }
    try await until { shows("Beta") }
    #expect(accessibilityNodes(window).contains { ($0.role == "AXOutline" || $0.role == "AXTable") && $0.label == S.pageNotes() })
    func tables(_ view: NSView) -> [NSTableView] { ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables) }
    let table = try #require(window.contentView.flatMap { tables($0).first })
    #expect(table.allowsMultipleSelection && table.numberOfRows == 3)
    // One day, then the two notes. Ask the view for its own selection, without posting input.
    table.selectAll(nil)
    try await until { shows(S.notesSelectionCount("2")) }
    #expect(runtime.library.chosen == [shown.header.id, hidden.header.id])
    runtime.search.collection = work // the toolbar's Collection filter
    try await until { !shows("Beta") && shows(S.notesSelectionCount("1")) }
    #expect(runtime.library.chosen == [shown.header.id] && shows(S.notesSelectionCount("1")))
    #expect(pressAccessibilityElement(window, label: S.noteTrash(), after: S.notesSelectionCount("1")))
    #expect(runtime.library.pending.notes == [shown.header.id])
    await runtime.library.endNotice()
    let bin = dir.root.appending(path: "check-trash", directoryHint: .isDirectory)
    #expect(FileManager.default.fileExists(atPath: bin.appending(path: "\(shown.header.id)/note.json").path))
    #expect(runtime.library.rows.map(\.id) == [hidden.header.id] && !FileManager.default.fileExists(atPath: bin.appending(path: hidden.header.id).path))
}

// spec: note R7 R17 R24: an update of the populated table can insert a day, resize a row or remove a chosen
// note. A surviving choice stays on Notes, and VoiceOver can change the choice and move the note.
@MainActor @Test(.timeLimit(.minutes(1))) func theTableKeepsTheChoiceAsRowsAndDaysChange() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store, library = runtime.library
    let old = try await store.create(startMs: 1, title: "Alpha", startLocal: "2026-11-07 08:00", status: .ready)
    await library.reload()
    library.selection = .page(.notes)
    let window = show(NotesPage(runtime: runtime, library: library, search: runtime.search, collections: runtime.collections, recording: nil,
                                importer: runtime.importer, transcription: runtime.transcription), width: 480, height: 480)
    defer { window.close() }
    NSApp.finishLaunching(); askOwnAccessibility()
    func shows(_ text: String) -> Bool { UIRunCheckRules.shows(accessibilityNodes(window), text) }
    try await until { shows("Alpha") }
    var new = try await store.create(startMs: 2, title: "Beta", startLocal: "2026-11-08 08:00", status: .ready)
    library.noteChanged(new)
    try await until { shows("Beta") && shows("Alpha") }
    #expect(performAccessibilityAction(window, label: "Beta", action: S.noteTrash()))
    try await until { !shows("Beta") }
    #expect(library.undoTrash() == 1)
    try await until { shows("Beta") }
    new.header.status = .processing
    library.noteChanged(new)
    let token = RunToken(id: new.header.id, generation: "test", languageRevision: 0)
    runtime.transcription.progress.runStarted(token, selected: false)
    runtime.transcription.progress.receive(RunProgress(token: token, sequence: 1, stage: .transcribing(0, 1), completed: 1, total: 4))
    try await until { shows(S.notesStageMicrophoneShort()) }
    #expect(performAccessibilityAction(window, label: "Alpha", action: S.notesRowChooseMac()))
    #expect(performAccessibilityAction(window, label: "Beta", action: S.notesRowChooseMac()))
    try await until { shows(S.notesSelectionCount("2")) }
    library.noteRemoved(new.header.id)
    try await until { !shows("Beta") && shows(S.notesSelectionCount("1")) }
    #expect(library.chosen == [old.header.id] && library.selection == .page(.notes))
    #expect(performAccessibilityAction(window, label: "Alpha", action: S.notesRowUnchooseMac()))
    try await until { library.chosen.isEmpty }
    #expect(performAccessibilityAction(window, label: "Alpha", action: S.noteRename()))
    #expect(library.selection == .note(old.header.id) && library.focusTitle == old.header.id)
}

// spec: note R7: Notes with no note at all, once listed, shows the mascot, which VoiceOver skips, the line, Record and New note;
// not before the first listing, not for a failed listing, and not for a search that matches nothing. New note is pressed through
// its own accessibility action in a window of the test process; Record is never pressed, and no desktop input is sent.
@MainActor @Test(.timeLimit(.minutes(1))) func anEmptyLibraryShowsTheMascotTheLineRecordAndNewNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var failing = true
    let runtime = try AppRuntime(dir: dir, list: { store in if failing { throw CocoaError(.fileReadNoPermission) }; return try await store.list() })
    let window = show(NotesPage(runtime: runtime, library: runtime.library, search: runtime.search, collections: runtime.collections, recording: nil,
                                importer: runtime.importer, transcription: runtime.transcription), width: 480, height: 480)
    defer { window.close() }
    NSApp.finishLaunching() // the test process's app answers its own accessibility client only once launched
    askOwnAccessibility()
    func shows(_ text: String) -> Bool { UIRunCheckRules.shows(accessibilityNodes(window), text) }
    func buttons(_ label: String) -> Int { accessibilityNodes(window).filter { $0.role == "AXButton" && $0.label == label }.count }
    // The toolbar's New note is read too; the empty page adds one of its own.
    func emptyPage() -> Bool { shows(S.notesEmpty()) || buttons(S.recordStart()) > 0 }
    try await settle() // a bounded wait for a page that must not come before the first listing
    #expect(!emptyPage(), "before the first listing")
    await runtime.library.reload()
    try await until { buttons(S.notesActionRetry()) == 1 }
    let toolbar = buttons(S.noteNew())
    #expect(buttons(S.notesActionRetry()) == 1 && !emptyPage(), "a failed listing is not an empty library")
    failing = false
    await runtime.library.reload()
    try await until { shows(S.notesEmpty()) }
    #expect(shows(S.notesEmpty()) && buttons(S.recordStart()) == 1 && buttons(S.noteNew()) == toolbar + 1)
    #expect(!accessibilityNodes(window).contains { $0.role == "AXImage" }, "the mascot is decorative")
    #expect(runtime.recording.state == .idle)
    #expect(pressAccessibilityElement(window, label: S.noteNew(), after: S.notesEmpty()), "the page's own New note")
    try await until { runtime.library.rows.count == 1 && !emptyPage() }
    #expect(runtime.library.rows.first?.header.isDraft == true && !emptyPage() && buttons(S.noteNew()) == toolbar,
            "New note makes a draft, which ends the empty page")
    runtime.search.query = "zebra"; await runtime.search.run()
    try await until { shows(S.notesSearchNone()) }
    #expect(shows(S.notesSearchNone()) && !emptyPage(), "a search that matches nothing keeps No notes match")
}

/// Noon of a day of November 2026 on the Gregorian calendar the starts are written in, in the Mac's time zone, whatever calendar the
/// Mac shows.
private func noon(_ day: Int) -> Date {
    var gregorian = Calendar(identifier: .gregorian); gregorian.timeZone = .current
    return gregorian.date(from: DateComponents(year: 2026, month: 11, day: day, hour: 12)) ?? .distantPast
}

// spec: note R7 R21: the list's days are headed by the Mac's clock, Today and Yesterday as it shows, then Yesterday and the weekday
// once the system's day changes while it shows, read again on that notification and never on a timer, and no more once the list is
// gone, as the window's closing takes its views
@MainActor @Test(.timeLimit(.minutes(1))) func theListsDayHeadersFollowTheDayWhenItChanges() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    _ = try await store.create(startMs: 2, title: "Planning", startLocal: "2026-11-08 09:00", status: .ready)
    _ = try await store.create(startMs: 1, title: "Kickoff", startLocal: "2026-11-07 09:00", status: .ready)
    await runtime.library.reload()
    var now = noon(8), reads = 0
    let window = show(NotesPage(runtime: runtime, library: runtime.library, search: runtime.search, collections: runtime.collections, recording: nil,
                                importer: runtime.importer, transcription: runtime.transcription, clock: { reads += 1; return now }),
                      width: 320, height: 480)
    defer { window.close() }
    NSApp.finishLaunching() // the test process's app answers its own accessibility client only once launched
    askOwnAccessibility()
    func texts() -> [String] { accessibilityNodes(window).flatMap { [$0.label, $0.value] } }
    try await until { texts().contains(S.notesDayToday()) && texts().contains(S.notesDayYesterday()) }
    #expect(texts().contains(S.notesDayToday()) && texts().contains(S.notesDayYesterday()))
    now = noon(9)
    NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil) // in the test process only
    let weekday = dayShown("2026-11-07", now: now)
    try await until { !texts().contains(S.notesDayToday()) && texts().contains(weekday) }
    #expect(!texts().contains(S.notesDayToday()) && texts().contains(S.notesDayYesterday()) && texts().contains(weekday))
    #expect(weekday != S.notesDayYesterday() && weekday != dayShown("2026-11-07", now: noon(20)), "a weekday, not the date")
    let released = { [weak host = window.contentView] in host == nil }
    window.contentView = nil // as `windowWillClose` does
    try await until(released)
    let before = reads
    NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
    try await settle() // a bounded wait for a read that must not come
    #expect(released() && reads == before, "the list gone, the day's notice reads nothing")
}

// spec: note R7: while a search hides notes, the notes it leaves are grouped again, so two runs of a day that a hidden note parted
// are one section
@MainActor @Test(.timeLimit(.minutes(1))) func aSearchJoinsTheRunsOfADayThatAHiddenNoteParted() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
    for (ms, title, start) in [(3, "Kickoff budget", "2026-11-07 10:00"), (2, "Planning", "2026-11-08 09:00"), (1, "Review budget", "2026-11-07 09:00")] {
        _ = try await store.create(startMs: Int64(ms), title: title, startLocal: start, status: .ready)
    }
    await runtime.library.reload()
    let now = noon(20), day = dayShown("2026-11-07", now: noon(20))
    let window = show(NotesPage(runtime: runtime, library: runtime.library, search: runtime.search, collections: runtime.collections, recording: nil,
                                importer: runtime.importer, transcription: runtime.transcription, clock: { now }), width: 320, height: 480)
    defer { window.close() }
    NSApp.finishLaunching() // the test process's app answers its own accessibility client only once launched
    askOwnAccessibility()
    func headers() -> Int { accessibilityNodes(window).filter { $0.label == day || $0.value == day }.count }
    try await until { headers() == 2 }
    #expect(headers() == 2, "a run of the 7th on each side of the 8th")
    runtime.search.query = "budget"; await runtime.search.run()
    try await until { headers() == 1 }
    #expect(headers() == 1 && runtime.search.matches == Set(runtime.library.rows.filter { $0.header.title.hasSuffix("budget") }.map(\.id)))
}

// Mac design 6: the main window's content is full size under a clear title bar, so the split view's toolbar is the only
// band above a page and every page starts right under it, never under an empty band; it opens with the sidebar's first width
// beside the page's 956 points (docs/platforms/mac.md, The main window)
@MainActor @Test func theMainWindowStartsItsPagesRightUnderTheToolbar() throws {
    try useWindowSizes()
    let window = makeMainWindow(NSView())
    #expect(window.styleMask.contains(.fullSizeContentView) && window.titlebarAppearsTransparent)
    #expect(window.contentView?.frame.height == window.frame.height) // the content reaches the window's top edge
    #expect(window.frame.size == NSSize(width: windowSizes.sidebarIdeal + windowSizes.firstPageWidth, height: windowSizes.firstHeight) && window.title == S.appName())
}

/// The tests that put the cursor in a field of a note page, one at a time: the test process has no key window, and SwiftUI
/// places a cursor asked for in only one of its windows at once, as the app has one main window.
@MainActor @Suite(.serialized) struct FocusedPageTests {
    // spec: recording R34. A new main window opens directly on the selected note. Its inspector
    // can finish its first layout before appearing, and must restore without a resize or a scroll.
    @Test(.timeLimit(.minutes(1))) func openingTheWindowOnANoteRestoresTheInspectorWithoutInput() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), store = runtime.recording.store
        runtime.appSettings.keep { $0.welcomed = true }
        var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 42000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<81).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 500), endMs: Int64($0 * 500 + 400), text: "Line \($0)") }
        try await store.save(note)
        await runtime.library.reload()
        await runtime.library.select(note.header.id)
        let viewport = runtime.viewport
        runtime.ui.showTranscript = true
        viewport.keep(note.header.id, at: note.body.lines[2])
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: runtime, library: runtime.library)))
        defer { window.close() }
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless()
        NSApp.finishLaunching()
        try await until { viewport.frames["l2"] != nil }
        try await settle()
        #expect(viewport.visible.height > 0)
        #expect(viewport.pending == nil && viewport.requestedY == nil)
        #expect(viewport.firstVisibleID == "l2")
    }

    // spec: note R12 R16: the note page takes the new draft's cursor mark when it shows that note, hydrating the editor is
    // not typing, and what is typed is saved, also when the page goes away
    @Test(.timeLimit(.minutes(1))) func notePageTakesTheCursorMarkAndRecordsOnlyTyping() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        defer { window.close() }
        guard let draft = await runtime.library.newNote() else { Issue.record("no draft"); return }
        #expect(runtime.library.focusMyNotes == draft.header.id)
        try await until { runtime.library.focusMyNotes == nil && window.firstResponder is NSTextView }
        #expect(runtime.library.focusMyNotes == nil) // the editor took it
        guard let editor = window.firstResponder as? NSTextView else { Issue.record("the cursor is not in My notes"); return }
        #expect(!runtime.saver.hasPending) // showing the stored text is not typing
        editor.insertText("Agenda", replacementRange: NSRange(location: NSNotFound, length: 0)) // the test's own view, no desktop input
        try await until { runtime.saver.hasPending }
        #expect(runtime.saver.text(for: draft.header.id, stored: "") == "Agenda")
        runtime.library.selection = .page(.home) // leaving the note saves it
        while runtime.saver.hasPending { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try await runtime.recording.store.load(draft.header.id).body.myNotes == "Agenda")
    }

    // spec: note R18: Rename on the note already open puts the cursor in its title too: the request is seen, not only a new
    // note id. No desktop input is sent.
    @Test(.timeLimit(.minutes(1))) func renameFocusesTheTitleOfTheNoteAlreadyOpen() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        let note = try await store.create(startMs: 1000, title: "Open", startLocal: "2026-11-06 10:00", status: .ready)
        await runtime.library.reload()
        runtime.library.selection = .note(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200)) // the page shows the open note, its title not being edited
        func titleEditing() -> Bool { (window.firstResponder as? NSTextView)?.isFieldEditor == true } // My notes is no field editor
        #expect(!titleEditing())
        runtime.library.rename(note.header.id) // the same note: its id does not change
        try await until { titleEditing() }
        #expect(runtime.library.focusTitle == nil) // the field took the mark
    }

    // spec: note R18: Rename opens the note with its title being edited; clicking away saves what was typed, into the note
    // it was typed in, and a blank title goes back to the one before. Typed through the field's own editor in a window of the
    // test process; no desktop input is sent.
    @Test(.timeLimit(.minutes(1))) func theTitleIsEditedInPlaceAndSavedOnlyWhenItChanged() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        let note = try await store.create(startMs: 1000, title: "Old", startLocal: "2026-11-06 10:00", status: .ready)
        await runtime.library.reload()
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        defer { window.close() }
        func type(_ text: String) throws {
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.selectAll(nil); editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        runtime.library.rename(note.header.id)
        try await until { window.firstResponder is NSTextView }
        #expect(runtime.library.focusTitle == nil) // the field took the mark
        try type("  New title ")
        window.makeFirstResponder(nil) // clicking away saves
        try await until { runtime.library.rows.first?.header.title == "New title" }
        #expect(try await store.load(note.header.id).header.title == "New title")
        #expect(runtime.library.selected?.header.title == "New title" && !runtime.saver.hasPending)
    }

    // spec: note R18: the title's page going away while the title has the cursor, as the window leaving the note for Home, ends
    // its edit as clicking away does: what was typed is saved, and no edit stays open whose field is gone, which Quit would end
    // and the UI check's rename step would take for the next title's. Typed through the field's own editor in a window of the
    // test process; no desktop input is sent.
    @Test(.timeLimit(.minutes(1))) func aTitleBeingTypedIsSavedWhenItsPageGoes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        let note = try await store.create(startMs: 1000, title: "Old", startLocal: "2026-11-06 10:00", status: .ready)
        await runtime.library.reload()
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        defer { window.close() }
        runtime.library.rename(note.header.id)
        try await until { window.firstResponder is NSTextView && runtime.ui.openEdits["title"] != nil }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Left with its page", replacementRange: NSRange(location: NSNotFound, length: 0))
        runtime.library.selection = .page(.home) // the page goes with the cursor still in the title
        try await until { runtime.ui.openEdits["title"] == nil && runtime.library.rows.first?.header.title == "Left with its page" }
        #expect(runtime.ui.openEdits["title"] == nil)
        #expect(try await store.load(note.header.id).header.title == "Left with its page")
    }

    // spec: note R17 R18: a note moved to the Trash while its title is typed, which its row's VoiceOver action, its right-click
    // menu and the page's More menu do with the cursor still in the field: the edit ends as the page leaves, and as the note is
    // not gone while the notice shows, its title is saved, which Undo shows, and goes to the Trash with it at the notice's end;
    // no page says a change could not be saved. A change held at the head of the saver's chain keeps the rename asked for
    // counted until the check.
    @Test(.timeLimit(.minutes(1))) func aTitleTypedInANoteMovedToTheTrashIsSavedUntilItReallyGoes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store, gate = AsyncGate()
        let next = try await store.create(startMs: 500, title: "Next", startLocal: "2026-11-06 09:00", status: .ready)
        let note = try await store.create(startMs: 1000, title: "Old", startLocal: "2026-11-06 10:00", status: .ready)
        await runtime.library.reload()
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        defer { window.close() }
        runtime.library.rename(note.header.id)
        try await until { window.firstResponder is NSTextView && runtime.ui.openEdits["title"] != nil }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Typed before the Trash", replacementRange: NSRange(location: NSNotFound, length: 0))
        runtime.saver.change { await gate.wait(); throw CancellationError() }
        runtime.library.trash([note.header.id])
        try await until { runtime.ui.openEdits["title"] == nil && runtime.library.selected?.header.id == next.header.id }
        #expect(runtime.saver.changes == 2, "the rename is asked for: the note is not gone yet")
        await gate.open(); await runtime.saver.flush()
        #expect(runtime.ui.noteMessage.isEmpty && runtime.library.rows.map(\.id) == [next.header.id])
        runtime.library.undoTrash()
        try await until { runtime.library.selected?.header.id == note.header.id }
        #expect(runtime.library.rows.first?.header.title == "Typed before the Trash")
        runtime.library.trash([note.header.id])
        await runtime.library.endNotice(); await runtime.saver.flush()
        let moved = dir.root.appending(path: "check-trash/\(note.header.id)/note.json")
        #expect((try? NoteCodec.decode(Data(contentsOf: moved)))?.header.title == "Typed before the Trash" && runtime.ui.noteMessage.isEmpty)
    }

    // spec: note R17 R18: a title typed in a note moved to the Trash, its rename queued behind an earlier change that holds the
    // saver's chain, and the notice ending before the chain goes on: the queued rename of the note that went is dropped, nothing
    // is written for it, and the page shown next says nothing failed.
    @Test(.timeLimit(.minutes(1))) func aChangeQueuedForANoteThatWentToTheTrashIsDroppedQuietly() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store, gate = AsyncGate()
        let next = try await store.create(startMs: 500, title: "Next", startLocal: "2026-11-06 09:00", status: .ready)
        let note = try await store.create(startMs: 1000, title: "Old", startLocal: "2026-11-06 10:00", status: .ready)
        await runtime.library.reload()
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        defer { window.close() }
        runtime.library.rename(note.header.id)
        try await until { window.firstResponder is NSTextView && runtime.ui.openEdits["title"] != nil }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Typed before the Trash", replacementRange: NSRange(location: NSNotFound, length: 0))
        let held = runtime.saver.change { await gate.wait(); return try await store.load(next.header.id) }
        runtime.library.trash([note.header.id])
        try await until { runtime.ui.openEdits["title"] == nil && runtime.library.selected?.header.id == next.header.id }
        #expect(runtime.saver.changes == 2, "the rename is queued behind the held change")
        await runtime.library.endNotice() // the note goes while the chain still waits
        await gate.open(); _ = await held.value; await runtime.saver.flush()
        try await settle() // a bounded wait for a message that must not come
        #expect(runtime.ui.noteMessage.isEmpty && runtime.saver.changes == 0)
        let moved = dir.root.appending(path: "check-trash/\(note.header.id)/note.json")
        #expect((try? NoteCodec.decode(Data(contentsOf: moved)))?.header.title == "Old", "nothing written for the note that went")
    }

    // spec: note R20 recording R34: a wrapping line in the middle of a two-hour note, which starts at the same time as the line
    // after it, reached by the app's own scroll and edited through its own Edit text action at once, before the rows around
    // it have settled: the note is saved once, the reader stays on that line at the same offset, and only a few rows' bodies
    // are evaluated again. The save and the layout after it are timed. No input is sent.
    @Test(.timeLimit(.minutes(3))) func editingALineOfATwoHourNoteKeepsTheReaderAndSavesOnce() async throws {
        let writes = Mutex(0)
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, noteWrite: { data, url in writes.withLock { $0 += 1 }; try writeAtomic(data, to: url) })
        let store = runtime.recording.store, count = 14_400, middle = count / 2
        var note = try await store.create(startMs: 1000, title: "Two hours", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 1000 + Int64(count * 500)
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        let long = String(repeating: "a wrapping line of words ", count: 8) + "end"
        note.body.lines = (0..<count).map {
            // The line after the edited one starts at the same time, as a microphone and a call line can.
            NoteLine(id: "l\($0)", speaker: "me", startMs: Int64(($0 == middle + 1 ? middle : $0) * 500), endMs: Int64($0 * 500 + 400),
                     text: $0 == middle ? long : "Line \($0)")
        }
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let model = runtime.transcription.transcript, viewport = runtime.viewport, target = "l\(middle)"
        // The note page as the app shows it, with the transcript in its inspector.
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        try await until { viewport.frames["l0"] != nil }
        viewport.restore(.anchor(lineID: target, offset: 0), lines: model.lines)
        try await until { viewport.pending == nil && viewport.requestedY == nil && viewport.firstVisibleID == target && viewport.anchor != nil }
        // No waiting for the rows around the reader to settle: the edit starts at once after the app's own scroll.
        try #require(viewport.firstVisibleID == target)
        let before = try #require(viewport.anchor, "the scroll to the line ended before the edit"), generation = viewport.restoreGeneration, framesBefore = viewport.frames
        let row = try #require(viewport.frames[target])
        #expect(row.height > 40, "the line wraps")
        writes.withLock { $0 = 0 }
        // This note's rows only: other tests' windows, running alongside, show short notes whose ids stay under l1000.
        var evaluated: [String] = []
        lineRowEvaluated = { id in if (Int(id.dropFirst()) ?? 0) >= 1000 { evaluated.append(id) } }
        defer { lineRowEvaluated = nil }
        #expect(performAccessibilityAction(window, label: clockText(Int64(middle * 500)) + ", Me, " + long, action: S.noteLineEdit()))
        // The line's own field takes the cursor: a field editor holding its words, not My notes' editor.
        try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == long } ?? false }
        let editor = try #require(window.firstResponder as? NSTextView), fixed = "One short line now"
        #expect(editor.isFieldEditor && editor.string == long)
        editor.selectAll(nil); editor.insertText(fixed, replacementRange: NSRange(location: NSNotFound, length: 0))
        let start = ContinuousClock.now
        window.makeFirstResponder(nil) // clicking away saves
        try await until { model.lines[middle].text == fixed }
        let saved = start.duration(to: .now)
        try await until { viewport.frames[target].map { $0.height < row.height - 10 } ?? false }
        for _ in 0..<5 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
        let laidOut = start.duration(to: .now)
        #expect(writes.withLock { $0 } == 1, "one save of the note")
        #expect(try await store.load(note.header.id).body.lines[middle].text == fixed)
        #expect(UIRunCheckRules.anchorKept(before: before, after: viewport.anchor) && viewport.firstVisibleID == target,
                "the reader stays on the line: from \(before) to \(String(describing: viewport.anchor)) on \(viewport.firstVisibleID ?? "none")")
        let restores = viewport.restoreGeneration - generation
        #expect(restores <= 3, "the place is restored as the field opens, closes and the words change, no more")
        let moved = viewport.frames.filter { id, frame in framesBefore[id].map { $0 != frame } ?? true }.count
        #expect(moved < 200, "only the rows the lazy stack holds lay out again, never the note's \(count)")
        // Every row body evaluation during the edit: of the rows the lazy list held, only the edited one is evaluated again. A row it
        // creates as the line shrinks is evaluated once, but for some at the far end of those it makes ahead, below what is seen,
        // which it can drop and make once more as the line's height changes: only ever among its last five.
        let rows = Set(evaluated), held = Set(framesBefore.keys), number = { (id: String) in Int(id.dropFirst()) ?? 0 }
        let again = rows.intersection(held).subtracting([target]), end = rows.map(number).sorted().suffix(5)
        let twice = Dictionary(grouping: evaluated.filter { $0 != target }, by: number).filter { $0.value.count > 1 }.mapValues(\.count)
        let lastSeen = try #require(viewport.frames.filter { $0.value.minY < viewport.visible.maxY }.keys.map(number).max())
        #expect(rows.contains(target) && again.isEmpty, "only the edited row of the \(held.count) held is evaluated again")
        #expect(twice.allSatisfy { line, times in times == 2 && end.contains(line) && line > lastSeen },
                "made more than once, by line: \(twice); only twice, and only among the last made, \(Array(end)), below the last seen, \(lastSeen)")
        #expect(rows.count < 100, "the rows created are bounded by the lazy list's window, never the note's \(count)")
        print("EDIT-TIMING lines \(count) saveAndShowSeconds \(saved) layoutSeconds \(laidOut) rowsHeld \(held.count) rowsMoved \(moved) restores \(restores)",
              "editedRowEvaluations \(evaluated.filter { $0 == target }.count) heldRowsEvaluatedAgain \(again.count) rowsCreated \(rows.subtracting(held).count) twice \(twice.keys.sorted()) lastSeen \(lastSeen) lastMade \(end.last ?? 0)")
    }

    // spec: note R20: a correction still open when Transcribe Again is chosen is saved first, as Return would save it, so Cancel or
    // a refused run never loses it. Typed through the line field's own editor in a window of the test process; no input is sent.
    @Test(.timeLimit(.minutes(1))) func transcribeAgainSavesTheCorrectionStillOpenFirst() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 9000; note.body.edited = true
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<6).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 400), text: "Line \($0)") }
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let id = note.header.id, model = runtime.transcription.transcript
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func type(_ text: String, into line: Int) async throws {
            try await until { accessibilityNodes(window).contains { $0.label.hasPrefix("0:0\(line),") } }
            #expect(performAccessibilityAction(window, label: "0:0\(line)", action: S.noteLineEdit()))
            try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == "Line \(line)" } ?? false }
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.selectAll(nil); editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        // Cancel: the words typed are saved and shown, and the run never starts.
        try await type("Line two, fixed", into: 2)
        var started = 0
        try await transcribeAgain(id, saver: runtime.saver, store: store, ui: runtime.ui, ask: { false }, start: { started += 1 })
        #expect(try await store.load(id).body.lines[2].text == "Line two, fixed" && started == 0)
        try await until { model.lines[2].text == "Line two, fixed" }
        // A refused run: the words typed are saved all the same.
        try await type("Line three, fixed", into: 3)
        await #expect(throws: CocoaError.self) {
            try await transcribeAgain(id, saver: runtime.saver, store: store, ui: runtime.ui, ask: { true }, start: { throw CocoaError(.featureUnsupported) })
        }
        #expect(try await store.load(id).body.lines[3].text == "Line three, fixed")
    }

    // spec: note R20: Edit text on another line while a correction is still open, through its VoiceOver action so the cursor
    // never leaves the first field, saves the first correction as Return would before the second line opens. Typed through the
    // line field's own editor in a window of the test process; no input is sent.
    @Test(.timeLimit(.minutes(1))) func editingAnotherLineSavesTheCorrectionStillOpen() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 9000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<6).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 400), text: "Line \($0)") }
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let id = note.header.id, model = runtime.transcription.transcript
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func open(_ line: Int) async throws {
            try await until { accessibilityNodes(window).contains { $0.label.hasPrefix("0:0\(line),") } }
            #expect(performAccessibilityAction(window, label: "0:0\(line)", action: S.noteLineEdit()))
            try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == "Line \(line)" } ?? false }
        }
        try await open(2)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Line two, fixed", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await open(4) // the first field still has the cursor when the second line's action runs
        try await until { model.lines[2].text == "Line two, fixed" }
        while runtime.saver.hasPending { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try await store.load(id).body.lines[2].text == "Line two, fixed")
    }

    // spec: fillers R2 note R20: while Hide filler words is on, the transcript shows each line without its filler words and
    // leaves out a line of nothing else; Edit text opens on the words as saved, filler words too, and saves what the field
    // holds; turned off, every word shows again. Through the rows' own accessibility actions; no input is sent.
    @Test(.timeLimit(.minutes(1))) func theTranscriptHidesFillerWordsAndAnEditTakesTheSavedWords() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 9000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = [NoteLine(id: "l0", speaker: "me", startMs: 0, endMs: 400, text: "Um, we ship on Friday."),
                           NoteLine(id: "l1", speaker: "me", startMs: 1000, endMs: 1400, text: "Uh..."),
                           NoteLine(id: "l2", speaker: "me", startMs: 2000, endMs: 2400, text: "Thanks.")]
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let model = runtime.transcription.transcript
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func labels() -> [String] { accessibilityNodes(window).map(\.label).filter { $0.hasPrefix("0:0") } }
        try await until { labels().contains("0:02, Me, Thanks.") }
        #expect(labels().contains("0:00, Me, We ship on Friday.") && !labels().contains { $0.hasPrefix("0:01,") })
        #expect(performAccessibilityAction(window, label: "0:00", action: S.noteLineEdit()))
        try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == "Um, we ship on Friday." } ?? false }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Um, we ship on Monday.", replacementRange: NSRange(location: NSNotFound, length: 0))
        window.makeFirstResponder(nil) // clicking away saves
        try await until { model.lines[0].text == "Um, we ship on Monday." }
        try await until { labels().contains("0:00, Me, We ship on Monday.") }
        #expect(labels().contains("0:00, Me, We ship on Monday."))
        try await runtime.appSettings.update { $0.hideFillers = false }
        try await until { labels().contains("0:01, Me, Uh...") }
        #expect(labels().contains("0:00, Me, Um, we ship on Monday.") && labels().contains("0:01, Me, Uh..."))
    }

    /// A ready note of `count` lines, starting at `start` (half a second apart unless given), spoken in turn by `speakers`
    /// people, shown on its page in a window `height` points high with filler words hidden or not, and the reader on line `at`,
    /// `offset` points into it, once the place is restored.
    private func page(_ count: Int, at line: Int?, offset: Double = 0, height: CGFloat = 700, speakers: Int = 1, hide: Bool = true,
                      start: (Int) -> Int64 = { Int64($0 * 500) }, text: (Int) -> String = { "Line \($0)" })
        async throws -> (runtime: AppRuntime, window: NSWindow, id: String, dir: DataDir) {
        let dir = try tempDir()
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        try await runtime.appSettings.update { $0.hideFillers = hide }
        var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 1000 + Int64(count * 500)
        note.body.speakers = (0..<speakers).map { NoteSpeaker(id: $0 == 0 ? "me" : "p\($0 + 1)", name: $0 == 0 ? "Me" : "Person \($0 + 1)", color: $0, isMe: $0 == 0) }
        note.body.lines = (0..<count).map {
            NoteLine(id: "l\($0)", speaker: note.body.speakers[$0 % speakers].id, startMs: start($0), endMs: start($0) + 400, text: text($0))
        }
        try await store.save(note)
        await runtime.library.select(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: height)
        NSApp.finishLaunching(); askOwnAccessibility()
        let viewport = runtime.viewport
        try await until { !viewport.frames.isEmpty } // the first line can be a hidden one
        if let line { try await read(runtime, "l\(line)", offset: offset) }
        return (runtime, window, note.header.id, dir)
    }
    /// Restores the reader to `id`, `offset` points into it, and waits until the view is there.
    private func read(_ runtime: AppRuntime, _ id: String, offset: Double = 0) async throws {
        let viewport = runtime.viewport, words = runtime.fillerWords
        let shown = runtime.transcription.transcript.lines.filter { !runtime.appSettings.value.hideFillers || !onlyFillers($0.text, fillers: words) }
        viewport.restore(.anchor(lineID: id, offset: offset), lines: shown)
        func there() -> Bool {
            viewport.pending == nil && viewport.requestedY == nil && viewport.firstVisibleID == id && viewport.anchor.map { abs($0.offset - offset) < 1 } ?? false
        }
        try await until(there)
        try #require(there())
    }
    /// Opens Speaker insights through the disclosure's own accessibility press.
    private func openInsights(_ window: NSWindow) async throws {
        var toggle: NSObject?
        _ = accessibilityNodes(window, stop: { node, object in
            guard node.role == "AXDisclosureTriangle" else { return false }
            toggle = object; return true
        })
        _ = try #require(toggle).perform(NSSelectorFromString("accessibilityPerformPress"))
        try await until { accessibilityNodes(window).contains { $0.label == S.insightsTimeline("Me") } }
    }

    // spec: note R28: the lines one speaker says in a row are one turn under their name once, in paragraphs: a line that goes on
    // sits right under the one before, a paragraph after a sentence's end has a gap and a turn a wider one, with the name over it
    @Test(.timeLimit(.minutes(1))) func aTurnShowsItsSpeakerOnceAndItsParagraphsApart() async throws {
        let long = String(repeating: "We ship on Friday then. ", count: 20) // over `paragraphChars`, and a sentence's end
        let who = [0, 0, 0, 1, 0]
        let (runtime, window, _, dir) = try await page(10, at: nil, speakers: 2, start: { Int64($0 / 2 * 1000 + ($0 % 2 == who[$0 / 2] ? 0 : 500)) }) { line in
            line % 2 != who[line / 2] ? "Um" : line == 2 ? long : "Line \(line)"
        }
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        #expect(runtime.library.paragraphChars == 400)
        // The filler lines between are hidden, so the lines shown are l0, l2 and l4 of Me, l7 of the other and l8 of Me.
        let frames = { runtime.viewport.frames }
        try await until { ["l0", "l2", "l4", "l7", "l8"].allSatisfy { frames()[$0] != nil } }
        let rows = try ["l0", "l2", "l4", "l7", "l8"].map { try #require(frames()[$0]) }
        #expect(zip(rows, rows.dropFirst()).map { ($1.minY - $0.maxY).rounded() } == [2, 8, 14, 14])
        #expect(abs(rows[2].height - rows[0].height) > 8 && abs(rows[3].height - rows[0].height) < 1, "the name is over a turn's first line alone")
        let labels = accessibilityNodes(window).map(\.label).filter { $0.hasPrefix("0:0") }
        #expect(labels.contains("0:02, Me, Line 4") && labels.contains("0:03, Person 2, Line 7"), "VoiceOver reads each line with its speaker")
    }

    // spec: note R19: Rename speaker offers Same person as… for anyone but Me; merged, every line is the other's, the transcript
    // says so where it was asked, and Undo takes it back there, through the row's own accessibility action
    @Test(.timeLimit(.minutes(1))) func aSpeakerIsMadeOneWithAnotherAndUndone() async throws {
        let (runtime, window, id, dir) = try await page(6, at: nil, speakers: 3)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let store = runtime.recording.store, model = runtime.transcription.transcript
        func popover() -> NSWindow? { NSApp.windows.first { $0 !== window && $0.isVisible && String(describing: type(of: $0)).contains("Popover") } }
        func offers() -> Bool { popover().map { UIRunCheckRules.shows(accessibilityNodes($0), S.noteSpeakerSame()) } ?? false }
        #expect(performAccessibilityAction(window, label: "0:00, Person 2", action: S.noteSpeakerRename()))
        try await until(offers)
        #expect(offers())
        popover()?.close()
        #expect(performAccessibilityAction(window, label: "0:00, Me", action: S.noteSpeakerRename()))
        try await until { popover().map { UIRunCheckRules.shows(accessibilityNodes($0), S.noteSpeakerHint(automaticSpeakerName("me"))) } ?? false }
        #expect(!offers(), "Me is no one else")
        popover()?.close()
        // The merge as the menu's choice makes it: AppKit's own menu tracks the pointer, so no test opens it.
        let stamp = try #require(model.stamp(id))
        let (saved, merge) = try await store.mergeSpeakers(id, from: "p2", into: "p3", automatic: namedByDelia)
        model.edited(saved, stamp: stamp)
        runtime.ui.merged = (id, "l1", merge)
        try await until { model.lines.first { $0.id == "l1" }?.speaker == "p3" && UIRunCheckRules.shows(accessibilityNodes(window), "0:00, Person 3, Line 1") }
        #expect(mergedText(merge) == S.noteSpeakerMerged("Person 2", "Person 3"))
        // Undo, said with the merge, on the line it was asked from.
        try await until { performAccessibilityAction(window, label: "0:00, Person 3", action: mergedText(merge) + " " + S.noteSpeakerUndo()) }
        try await until { model.speakers.count == 3 && runtime.ui.merged == nil && !runtime.saver.hasPending }
        let back = try await store.load(id)
        #expect(back.body.speakers.map(\.id) == ["me", "p2", "p3"] && back.body.lines.map(\.speaker) == ["me", "p2", "p3", "me", "p2", "p3"])
    }

    // spec: note R19: a name Delia gave counts as hers in any of her languages, so a merge gives such a speaker the other's name
    @Test func aNameDeliaGaveInAnotherLanguageIsHers() {
        let given = S.each { automaticSpeakerName("p2") }
        #expect(Set(given).count > 1)
        for name in given { #expect(namedByDelia(NoteSpeaker(id: "p2", name: name, color: 0, isMe: false)), "\(name)") }
        #expect(!namedByDelia(NoteSpeaker(id: "p2", name: "Anna", color: 0, isMe: false)))
    }

    // spec: recording R34 fillers R2: the reader's line edited down to filler words alone goes from the transcript, and the
    // reader stays on the next line at its top instead of waiting for a row that never comes. No input is sent.
    @Test(.timeLimit(.minutes(1))) func editingTheReadersLineToFillersAloneKeepsTheReaderOnTheNextLine() async throws {
        let (runtime, window, _, dir) = try await page(300, at: 150)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let model = runtime.transcription.transcript, viewport = runtime.viewport
        #expect(performAccessibilityAction(window, label: clockText(75_000) + ", Me, Line 150", action: S.noteLineEdit()))
        try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == "Line 150" } ?? false }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Um.", replacementRange: NSRange(location: NSNotFound, length: 0))
        window.makeFirstResponder(nil) // clicking away saves
        try await until { model.lines[150].text == "Um." && viewport.frames["l150"] == nil }
        try await until { viewport.pending == nil && viewport.requestedY == nil && viewport.firstVisibleID == "l151" }
        #expect(viewport.pending == nil && viewport.firstVisibleID == "l151")
    }

    // spec: recording R34 R35 fillers R2: a line that comes in at the reader's time, a filler alone, is where the follow rule
    // anchors by time, and the reader stays on the next line shown instead of waiting for a row that never comes. No input is
    // sent.
    @Test(.timeLimit(.minutes(1))) func aHiddenLineAtTheReadersTimeKeepsTheReaderOnTheNextLine() async throws {
        let (runtime, window, id, dir) = try await page(300, at: 150)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let model = runtime.transcription.transcript, viewport = runtime.viewport
        let stamp = try #require(model.stamp(id))
        let added = NoteLine(id: "a1", speaker: "me", startMs: 75_000, endMs: 75_400, text: "Uh.")
        model.apply(.append([added], model.speakers), stamp: stamp, wasAtBottom: viewport.atBottom, anchor: viewport.anchor)
        #expect(model.follow == .anchor(lineID: "a1", offset: 0))
        try await until { viewport.pending == nil && viewport.requestedY == nil && viewport.firstVisibleID == "l151" }
        #expect(viewport.pending == nil && viewport.firstVisibleID == "l151")
    }

    // spec: recording R34 fillers R2: turning Hide filler words off and on again keeps the reader's line where it is on screen,
    // as lines of filler words alone come and go above it. No input is sent.
    @Test(.timeLimit(.minutes(1))) func switchingFillerWordsKeepsTheReadersLine() async throws {
        // Every third line is a filler alone, and every third starts with one.
        func text(_ n: Int) -> String { n % 3 == 0 ? "Um." : (n % 3 == 1 ? "Um, line " : "Line ") + String(n) }
        let (runtime, window, _, dir) = try await page(500, at: 250, text: text)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let time = clockText(125_000) + ", Me, "
        func top(_ words: String) -> CGFloat? { accessibilityFrames(window) { $0.label == time + words }.first?.maxY }
        let before = try #require(top("Line 250"))
        try await runtime.appSettings.update { $0.hideFillers = false }
        try await until { top("Um, line 250").map { abs($0 - before) <= 1 } ?? false }
        #expect(top("Um, line 250").map { abs($0 - before) <= 1 } ?? false, "shown again, the line stays at \(before)")
        try await runtime.appSettings.update { $0.hideFillers = true }
        try await until { top("Line 250").map { abs($0 - before) <= 1 } ?? false }
        #expect(top("Line 250").map { abs($0 - before) <= 1 } ?? false, "hidden again, the line stays at \(before)")
    }

    // spec: playback R4 fillers R2: a line chosen for a clip that leaves the transcript, edited down to a filler while they are
    // hidden, is no longer chosen, so it never widens a clip; a new transcript chooses none. Through the rows' own accessibility
    // actions; the player's start is held, so nothing is heard.
    @Test(.timeLimit(.minutes(1))) func aChosenLineThatGoesFromTheTranscriptLeavesTheClip() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store, model = runtime.transcription.transcript
        runtime.player.start = { _ in }
        var note = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 9000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<4).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 2000), endMs: Int64($0 * 2000 + 1500), text: "Line \($0)") }
        try await store.save(note)
        try writeWav(Array(repeating: 0, count: 9 * sampleRate), to: store.folder(note.header.id).appending(path: CaptureSource.microphone.file))
        await runtime.library.select(note.header.id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        try await until { runtime.player.player != nil && accessibilityNodes(window).contains { $0.label.hasPrefix("0:00,") } }
        try await until { performAccessibilityAction(window, label: "0:00", action: S.playbackSelect()) }
        #expect(runtime.player.clip == ["l0"])
        #expect(performAccessibilityAction(window, label: "0:00", action: S.noteLineEdit()))
        try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == "Line 0" } ?? false }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Um.", replacementRange: NSRange(location: NSNotFound, length: 0))
        window.makeFirstResponder(nil) // clicking away saves
        try await until { model.lines[0].text == "Um." && runtime.player.clip.isEmpty }
        #expect(runtime.player.clip.isEmpty, "the hidden line is no longer chosen")
        #expect(performAccessibilityAction(window, label: "0:06", action: S.playbackSelect()))
        #expect(clipSpan(model.lines, selected: runtime.player.clip) == ClipSpan(startMs: 6000, endMs: 7500))
        model.apply(.replace(BuiltTranscript(speakers: model.speakers, lines: model.lines)), stamp: try #require(model.stamp(note.header.id)),
                    wasAtBottom: false, anchor: nil)
        try await until { runtime.player.clip.isEmpty }
        #expect(runtime.player.clip.isEmpty, "a new transcript chooses none")
    }

    /// The screen top (y up) of the row VoiceOver reads as `label`.
    private func top(_ window: NSWindow, _ label: String) -> CGFloat? { accessibilityFrames(window) { $0.label == label }.first?.maxY }

    // spec: recording R34 fillers R2: the reader on the first of two lines that start at the same time stays on that very line
    // when Hide filler words is switched off and on, not on the other line of that time. No input is sent.
    @Test(.timeLimit(.minutes(1))) func switchingFillerWordsKeepsTheReadersRowOfTwoAtOneTime() async throws {
        // Two lines start together, as the microphone's and the call's can; every sixth line is a filler alone.
        func text(_ n: Int) -> String { n % 6 == 3 ? "Um." : "Line " + String(n) }
        let (runtime, window, _, dir) = try await page(500, at: 250, offset: 12, start: { Int64($0 / 2 * 1000) }, text: text)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let label = clockText(125_000) + ", Me, Line 250", before = try #require(top(window, label))
        let viewport = runtime.viewport
        for hide in [false, true] {
            let generation = viewport.restoreGeneration
            func restored() -> Bool {
                viewport.restoreGeneration > generation && viewport.pending == nil && viewport.requestedY == nil && viewport.firstVisibleID == "l250"
                    && top(window, label).map { abs($0 - before) <= 1 } ?? false
            }
            try await runtime.appSettings.update { $0.hideFillers = hide }
            try await until(restored)
            #expect(restored(), "hidden \(hide): line 250 is restored, 12 points into it, at \(before)")
        }
    }

    // spec: recording R34 fillers R2: the reader's line, a filler alone, goes when Hide filler words is switched on, and the next
    // line takes its place at the top, as for an edit. No input is sent.
    @Test(.timeLimit(.minutes(1))) func hidingTheReadersFillerLineKeepsTheReaderOnTheNextLine() async throws {
        func text(_ n: Int) -> String { n % 3 == 0 ? "Um." : "Line " + String(n) }
        let (runtime, window, _, dir) = try await page(300, at: 150, hide: false, text: text)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let before = try #require(top(window, clockText(75_000) + ", Me, Um."))
        try await runtime.appSettings.update { $0.hideFillers = true }
        let next = clockText(75_500) + ", Me, Line 151"
        try await until { top(window, next).map { abs($0 - before) <= 1 } ?? false }
        #expect(top(window, next).map { abs($0 - before) <= 1 } ?? false, "line 151 takes the top at \(before)")
    }

    // spec: recording R34 fillers R2: a transcript of filler words alone, hidden and shown again, comes back at the reader's line,
    // at its top, not at the transcript's end: the empty view in between is no place the reader chose, and the line's offset
    // went with its frame as it was hidden. No input is sent.
    @Test(.timeLimit(.minutes(1))) func showingAgainATranscriptOfFillersAloneComesBackAtTheReadersLine() async throws {
        func text(_ n: Int) -> String { n % 2 == 0 ? "Um." : "Uh." }
        let (runtime, window, _, dir) = try await page(300, at: 150, offset: 12, hide: false, text: text)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport
        let label = clockText(75_000) + ", Me, Um.", before = try #require(top(window, label))
        try await runtime.appSettings.update { $0.hideFillers = true }
        func empty() -> Bool { viewport.frames.isEmpty && viewport.firstVisibleID == nil && top(window, label) == nil }
        try await until(empty)
        try #require(empty(), "every line is hidden")
        let generation = viewport.restoreGeneration
        func restored() -> Bool {
            viewport.restoreGeneration > generation && viewport.pending == nil && viewport.requestedY == nil && viewport.firstVisibleID == "l150"
                && viewport.anchor.map { abs($0.offset) < 1 } ?? false && top(window, label).map { abs($0 - (before - 12)) <= 1 } ?? false
        }
        try await runtime.appSettings.update { $0.hideFillers = false }
        try await until(restored)
        // Screen points, y up: at its top, the line sits the 12 points lower that it was scrolled past.
        #expect(restored(), "line 150 comes back at its top, at \(before - 12), not \(String(describing: top(window, label)))")
    }

    // spec: recording R34 fillers R2 note R20: the place kept through an empty view is forgotten once a line is edited: shown
    // again, the transcript follows its usual place-keeping from the edit, never a line read before it. Through the row's own
    // accessibility action; no input is sent.
    @Test(.timeLimit(.minutes(1))) func anEditForgetsThePlaceKeptThroughAnEmptyView() async throws {
        func text(_ n: Int) -> String { n == 200 ? "Line 200" : "Um." }
        let (runtime, window, _, dir) = try await page(300, at: 150, hide: false, text: text)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport, model = runtime.transcription.transcript
        try await runtime.appSettings.update { $0.hideFillers = true }
        try await until { viewport.firstVisibleID == "l200" }
        try #require(viewport.firstVisibleID == "l200", "the one line left is read")
        #expect(performAccessibilityAction(window, label: clockText(100_000) + ", Me, Line 200", action: S.noteLineEdit()))
        try await until { (window.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == "Line 200" } ?? false }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Um.", replacementRange: NSRange(location: NSNotFound, length: 0))
        window.makeFirstResponder(nil) // clicking away saves
        func empty() -> Bool { model.lines[200].text == "Um." && viewport.frames.isEmpty && viewport.firstVisibleID == nil }
        try await until(empty)
        try #require(empty(), "the edit is shown and no line is")
        try await runtime.appSettings.update { $0.hideFillers = false }
        func settled() -> Bool { viewport.pending == nil && viewport.requestedY == nil && viewport.firstVisibleID != nil && viewport.contentHeight > 5000 }
        try await until(settled)
        for _ in 0..<10 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
        #expect(settled() && viewport.firstVisibleID != "l150" && viewport.anchor?.timeMs != 75_000,
                "not line 150, read before the edit: \(String(describing: viewport.firstVisibleID))")
    }

    // spec: recording R34 R35 fillers R2: the place kept through an empty view is forgotten once a new transcript comes, as
    // Transcribe Again's does, whose lines reuse the ids at other times: shown again, it starts at its top. No input is sent.
    @Test(.timeLimit(.minutes(1))) func aNewTranscriptForgetsThePlaceKeptThroughAnEmptyView() async throws {
        let (runtime, window, id, dir) = try await page(300, at: 150, hide: false, text: { _ in "Um." })
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport, model = runtime.transcription.transcript
        try await runtime.appSettings.update { $0.hideFillers = true }
        try await until { viewport.frames.isEmpty && viewport.firstVisibleID == nil }
        try #require(viewport.frames.isEmpty && viewport.firstVisibleID == nil, "every line is hidden")
        let lines = (0..<300).map { (n: Int) -> NoteLine in
            NoteLine(id: "l\(n)", speaker: "me", startMs: Int64(n * 2000), endMs: Int64(n * 2000 + 400), text: "Um.")
        }
        model.apply(.replace(BuiltTranscript(speakers: model.speakers, lines: lines)), stamp: try #require(model.stamp(id)), wasAtBottom: false, anchor: nil)
        try await runtime.appSettings.update { $0.hideFillers = false }
        try await until { viewport.firstVisibleID == "l0" && viewport.pending == nil }
        #expect(viewport.firstVisibleID == "l0" && viewport.pending == nil, "the top, not line 150 of the old transcript")
    }

    // spec: recording R34 fillers R2: switching Hide filler words at the end of a transcript whose rows keep their size drops the
    // rows' frames, and the rows measure again: a scroll up within the rows already drawn is the reader's place, which leaving
    // the note and coming back restores. The scroll goes through the transcript's own scroll view; no input is sent.
    @Test(.timeLimit(.minutes(1))) func aScrollAfterASwitchAtTheEndIsThePlaceKept() async throws {
        let (runtime, window, id, dir) = try await page(300, at: nil, text: { "Um, line " + String($0) })
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport, model = runtime.transcription.transcript
        viewport.restore(.bottom, lines: model.lines)
        try await until { viewport.atBottom && viewport.frames["l299"] != nil && viewport.anchor != nil }
        try #require(viewport.atBottom, "at the end")
        let label = clockText(147_500) + ", Me, "
        try await runtime.appSettings.update { $0.hideFillers = false }
        try await until { top(window, label + "Um, line 295") != nil }
        for _ in 0..<10 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        let content = try #require(window.contentView)
        let scroll = try #require(scrolls(content).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: scroll.contentView.bounds.minY - 60)) // within the rows drawn
        scroll.reflectScrolledClipView(scroll.contentView)
        try await until { !viewport.atBottom }
        for _ in 0..<10 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
        let mark = try #require(top(window, label + "Um, line 295"))
        // Leaving the note for another and coming back to it, as the notes list does.
        let other = try await runtime.recording.store.create(startMs: 2000, title: "other", startLocal: "2026-11-06 11:00", status: .ready)
        await runtime.library.select(other.header.id)
        try await until { model.noteID == other.header.id && top(window, label + "Um, line 295") == nil }
        await runtime.library.select(id)
        func back() -> Bool { viewport.pending == nil && viewport.requestedY == nil && top(window, label + "Um, line 295").map { abs($0 - mark) <= 1 } ?? false }
        try await until(back)
        #expect(back(), "line 295 is back at \(mark), not \(String(describing: top(window, label + "Um, line 295")))")
    }

    // spec: recording R34 fillers R2: the reader half way down a tall line near the end, which hiding filler words makes shorter,
    // is restored as far as the content allows, at its end, where the restore ends: the reader's next scroll stays. Through the
    // transcript's own scroll view; no input is sent.
    @Test(.timeLimit(.minutes(1))) func aPlacePastTheEndAfterASwitchEndsTheRestoreAtTheEnd() async throws {
        let tall = String(repeating: "um, word ", count: 2000)
        let (runtime, window, _, dir) = try await page(300, at: 297, hide: false, text: { $0 == 297 ? tall : "Line \($0)" })
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport
        try await read(runtime, "l297", offset: Double(try #require(viewport.frames["l297"]).height / 2))
        let generation = viewport.restoreGeneration
        try await runtime.appSettings.update { $0.hideFillers = true }
        func state() -> String {
            "visible \(viewport.visible) content \(viewport.contentHeight) pending \(String(describing: viewport.pending)) requested \(String(describing: viewport.requestedY))"
        }
        try await until { viewport.restoreGeneration > generation && viewport.pending == nil && viewport.requestedY == nil }
        #expect(viewport.pending == nil && viewport.atBottom, "the restore ends at the content's end: \(state())")
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        let content = try #require(window.contentView)
        let scroll = try #require(scrolls(content).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        let read = viewport.visible.minY - 300
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: scroll.contentView.bounds.minY - 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle()
        #expect(abs(viewport.visible.minY - read) <= 1 && viewport.pending == nil, "the reader's place: \(read), not \(state())")
    }

    /// A page of 300 lines with filler words shown, line `at` a very long line of them (`text`), the reader on line `reader` at
    /// `offset` (from its height) into it; then Hide filler words is switched on. Waits until the restore after the switch has
    /// ended with `reader` the reader's line, settles, and checks that again, as the new layout can report a row first where it
    /// only passes through.
    private func switchKeepsTheReader(at: Int, reader: Int, offset: (CGFloat) -> CGFloat, text: String = String(repeating: "um, word ", count: 2000),
                                      sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let (runtime, window, _, dir) = try await page(300, at: reader, hide: false, text: { $0 == at ? text : "Line \($0)" })
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport, id = "l\(reader)"
        try await read(runtime, id, offset: Double(offset(try #require(viewport.frames[id]).height)))
        let generation = viewport.restoreGeneration
        try await runtime.appSettings.update { $0.hideFillers = true }
        func kept() -> Bool {
            viewport.restoreGeneration > generation && viewport.pending == nil && viewport.requestedY == nil && viewport.firstVisibleID == id
        }
        func state() -> String {
            "visible \(viewport.visible) content \(viewport.contentHeight) pending \(String(describing: viewport.pending)) requested "
                + "\(String(describing: viewport.requestedY)) first \(String(describing: viewport.firstVisibleID)) rows \(viewport.frames.count)"
        }
        try await until(kept)
        #expect(kept(), "line \(reader) shows and the restore is over: \(state())", sourceLocation: sourceLocation)
        try await settle()
        #expect(kept(), "and still, settled: \(state())", sourceLocation: sourceLocation)
    }

    // spec: recording R34: a restore completed by its row's own measurement, with no scroll after it, publishes the place it
    // settled at to the live follow, so a live line published next, from the transcription's own snapshot, keeps the reader there,
    // not at the place a geometry pass published while the restore was still under way. No input is sent.
    @Test(.timeLimit(.minutes(1))) func aRestoreCompletedByItsRowPublishesThePlaceTheLiveFollowReads() async throws {
        let (runtime, window, id, dir) = try await page(300, at: 150, offset: 12)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport, model = runtime.transcription.transcript
        // What a geometry pass published while a restore was under way: the place from before it.
        runtime.transcription.anchor = ViewportAnchor(timeMs: 50_000, offset: 0); runtime.transcription.atBottom = false
        let row = try #require(viewport.frames["l150"])
        viewport.restore(.anchor(lineID: "l150", offset: Double(viewport.visible.minY - row.minY)), lines: model.lines) // where the view is
        try await until { viewport.pending == nil }
        let settled = try #require(viewport.anchor)
        #expect(viewport.pending == nil && runtime.transcription.anchor == settled,
                "published \(String(describing: runtime.transcription.anchor)), settled \(settled)")
        let stamp = try #require(model.stamp(id))
        let added = NoteLine(id: "live-1", speaker: "me", startMs: 200_000, endMs: 200_400, text: "a live line")
        model.apply(.append([added], model.speakers), stamp: stamp, wasAtBottom: runtime.transcription.atBottom, anchor: runtime.transcription.anchor)
        #expect(model.follow == followAction(wasAtBottom: false, anchor: settled, lines: model.lines), "the live line keeps the settled place")
    }

    // spec: recording R34. The last row can measure after the final scroll event. The next live line must
    // see the same bottom state as Jump to live, even if there is no further change to the visible rect.
    @Test(.timeLimit(.minutes(1))) func measuringTheLastRowPublishesTheBottomToLiveFollow() async throws {
        let (runtime, window, _, dir) = try await page(300, at: 150)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        let viewport = runtime.viewport, rect = viewport.visible
        try #require(!viewport.followsLive && !runtime.transcription.atBottom)
        viewport.rowFrame("l299", CGRect(x: 0, y: rect.maxY - 40, width: rect.width, height: 40))
        #expect(viewport.followsLive && runtime.transcription.atBottom)
        viewport.rowFrame("l299", CGRect(x: 0, y: rect.maxY + 10, width: rect.width, height: 40))
        #expect(!viewport.followsLive && !runtime.transcription.atBottom)
    }

    // spec: fillers R2 recording R34: hiding filler words with the reader far down a very long line of them near the end keeps,
    // for the restore, the frame the new layout gave that line, which holds the whole view, so it never goes by the lazy stack's
    // own estimate of the content to where no row is drawn: the line shows and the restore ends. No input is sent.
    @Test(.timeLimit(.minutes(1))) func hidingFillersDeepInALongLineNearTheEndNeverLeavesAnEmptyView() async throws {
        try await switchKeepsTheReader(at: 297, reader: 297, offset: { $0 * 0.8 })
    }

    // spec: fillers R2 recording R34: the reader's line, made shorter than their offset in it by hiding its filler words, keeps
    // the reader, with its end in view, never carried onto a later line. No input is sent.
    @Test(.timeLimit(.minutes(1))) func hidingFillersInTheReadersLineBelowTheirOffsetKeepsThemOnIt() async throws {
        try await switchKeepsTheReader(at: 150, reader: 150, offset: { $0 * 0.8 })
    }

    // spec: fillers R2 recording R34: the other places around a very long line of filler words, which the new layout does not
    // make the only row in view: the short line just above it near the end at its top, the line's last screen in the middle
    // of the transcript, a line of filler words and one word, one short line once they are hidden, and the long line first,
    // read from the very top, above its row's top. Each restore ends on the reader's line, never in an empty view. No input
    // is sent.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 1, 2, 3]) func hidingFillersAroundALongLineOfThemKeepsTheReader(place: Int) async throws {
        switch place {
        case 0: try await switchKeepsTheReader(at: 297, reader: 296, offset: { _ in 0 })
        case 1: try await switchKeepsTheReader(at: 150, reader: 150, offset: { $0 - 300 })
        case 3: try await switchKeepsTheReader(at: 0, reader: 0, offset: { _ in -16 }) // the first line, read from the very top
        default: try await switchKeepsTheReader(at: 150, reader: 150, offset: { $0 * 0.8 }, text: String(repeating: "um, ", count: 2000) + "word")
        }
    }

    // spec: recording R34 insights R2: with Speaker insights open, the reader's line is the first one below the panel, not one
    // the panel covers. Opened through its own accessibility press; no input is sent.
    @Test(.timeLimit(.minutes(1))) func theReadersLineIsTheFirstBelowOpenInsights() async throws {
        let (runtime, window, _, dir) = try await page(300, at: nil)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        try await openInsights(window)
        try await read(runtime, "l150")
        let row = try #require(accessibilityFrames(window) { $0.label == clockText(75_000) + ", Me, Line 150" }.first)
        let panel = try #require(accessibilityFrames(window) { $0.value.hasPrefix(S.insightsTalk("")) }.map(\.minY).min())
        #expect(row.maxY <= panel + 1, "the line's top \(row.maxY) is below the panel's end \(panel)") // screen points, y up
    }

    // spec: insights R2: the Speaker insights bar has a surface of its own over the transcript, so a line scrolled under it
    // never shows through its words, in the window's own drawing, which the UI check keeps. No input is sent.
    @Test(.timeLimit(.minutes(1))) func aLineScrolledUnderTheInsightsBarNeverShowsThrough() async throws {
        let (runtime, window, _, dir) = try await page(300, at: nil)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        try await until { accessibilityNodes(window).contains { $0.role == "AXDisclosureTriangle" } }
        let toggle = try #require(accessibilityFrames(window) { $0.role == "AXDisclosureTriangle" }.first)
        /// The bar's pixels, from its disclosure along the line's text, at the disclosure's height.
        func bar() async throws -> [Int] {
            for _ in 0..<10 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }; try await Task.sleep(for: .milliseconds(20)) }
            let view = try #require(window.contentView), image = try #require(NSBitmapImageRep(data: try windowImage(window)))
            let scale = CGFloat(image.pixelsWide) / view.bounds.width, rect = window.convertFromScreen(toggle)
            var pixels: [Int] = [], pixel = [Int](repeating: 0, count: 4)
            for y in Int((view.bounds.height - rect.maxY) * scale)..<Int((view.bounds.height - rect.minY) * scale) {
                for x in Int(rect.minX * scale)..<Int((rect.minX + 250) * scale) { image.getPixel(&pixel, atX: x, y: y); pixels += pixel }
            }
            return pixels
        }
        let start = try await bar()
        try await read(runtime, "l150")
        let scrolled = try await bar()
        #expect(!start.isEmpty && scrolled == start, "the bar draws the same whatever lies under it")
    }

    // spec: insights R2: open insights of ten speakers fit the transcript area: the disclosure stays in the window and the
    // transcript keeps room below it. Opened through its own accessibility press; no input is sent.
    @Test(.timeLimit(.minutes(1))) func openInsightsOfManySpeakersFitTheTranscriptArea() async throws {
        let (_, window, _, dir) = try await page(40, at: nil, height: 500, speakers: 10)
        defer { window.close(); try? FileManager.default.removeItem(at: dir.root) }
        try await openInsights(window)
        let content = window.convertToScreen(window.contentLayoutRect)
        let toggle = try #require(accessibilityFrames(window) { $0.role == "AXDisclosureTriangle" }.first)
        let first = try #require(accessibilityFrames(window) { $0.label.hasPrefix("0:00, Me,") }.first)
        #expect(content.contains(toggle), "the disclosure \(toggle) is in the window \(content)")
        #expect(first.minY >= content.minY && first.maxY <= content.maxY, "the first line \(first) is in the window \(content)")
    }

    // spec: note R12 R18 R19 R20: Quit ends a title, a line's words and a speaker's name still being typed, as Return would,
    // and waits for their saves, with no My notes text pending. Typed through the fields' own editors and asked through
    // Quit's own steps (`quitMustWait`, `settleBeforeQuit`); no input is sent.
    @Test(.timeLimit(.minutes(1))) func quitSavesTheEditsStillBeingTyped() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        var note = try await store.create(startMs: 1000, title: "t", startLocal: "2026-11-06 10:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 9000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "p2", name: "Person 2", color: 1, isMe: false)]
        note.body.lines = (0..<6).map { (n: Int) -> NoteLine in
            let start = Int64(n * 1000)
            return NoteLine(id: "l\(n)", speaker: n % 2 == 0 ? "me" : "p2", startMs: start, endMs: start + 400, text: "Line \(n)")
        }
        try await store.save(note)
        let id = note.header.id
        await runtime.library.reload(); await runtime.library.select(id)
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1100, height: 700)
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func typeInto(_ target: NSWindow, from old: String, _ text: String) async throws {
            try await until { (target.firstResponder as? NSTextView).map { $0.isFieldEditor && $0.string == old } ?? false }
            let editor = try #require(target.firstResponder as? NSTextView)
            editor.selectAll(nil); editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(!runtime.saver.hasPending, "the words are only in the field")
        }
        func quit() async {
            #expect(quitMustWait(runtime), "Quit has the open edit to save")
            #expect(await settleBeforeQuit(runtime: runtime) { Issue.record("asked about My notes"); return .quitAnyway })
        }
        // The title.
        runtime.library.rename(id)
        try await typeInto(window, from: "t", "Title at Quit")
        await quit()
        #expect(try await store.load(id).header.title == "Title at Quit")
        // A line's words.
        try await until { accessibilityNodes(window).contains { $0.label.hasPrefix("0:02,") } }
        #expect(performAccessibilityAction(window, label: "0:02", action: S.noteLineEdit()))
        try await typeInto(window, from: "Line 2", "Line two at Quit")
        await quit()
        #expect(try await store.load(id).body.lines[2].text == "Line two at Quit")
        // A speaker's name, in its popover.
        #expect(performAccessibilityAction(window, label: "0:01", action: S.noteSpeakerRename()))
        try await until { NSApp.windows.contains { $0 !== window && $0.isVisible && String(describing: type(of: $0)).contains("Popover") } }
        let popover = try #require(NSApp.windows.first { $0 !== window && $0.isVisible && String(describing: type(of: $0)).contains("Popover") })
        try await typeInto(popover, from: "Person 2", "Anna")
        await quit()
        #expect(try await store.load(id).body.speakers.first { $0.id == "p2" }?.name == "Anna")
    }
}

extension FocusedPageTests {
    // spec: summary R27 note R18: a title being typed stays in its field when Delia's is published for the note, and the
    // title typed is saved over it. Typed through the field's own editor in a window of the test process; no desktop input.
    @Test(.timeLimit(.minutes(1))) func aTitleBeingTypedStaysInItsFieldWhenDeliasIsPublished() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), store = runtime.recording.store
        let note = try await store.create(startMs: 1000, title: "Call · 11-06 10:00", startLocal: "2026-11-06 10:00", status: .ready, ownTitle: true)
        await runtime.library.reload()
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        defer { window.close() }
        runtime.library.rename(note.header.id)
        try await until { window.firstResponder is NSTextView }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText("Budget", replacementRange: NSRange(location: NSNotFound, length: 0))
        let limits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)
        #expect(await runtime.saver.name(note.header.id, from: note.header.title, to: "Release planning", limits: limits, gate: RunGate()).value)
        try await until { runtime.library.selected?.header.title == "Release planning" }
        window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        #expect(editor.string == "Budget" && window.firstResponder === editor)
        window.makeFirstResponder(nil) // clicking away saves what was typed
        try await until { runtime.library.rows.first?.header.title == "Budget" }
        #expect(try await store.load(note.header.id).header.title == "Budget")
    }
}

extension FocusedPageTests {
    /// A marked note's page with its title being edited, and the field's own editor.
    private func editingOwnTitle(_ runtime: AppRuntime, _ title: String) async throws -> (StoredNote, NSWindow, NSTextView) {
        let note = try await runtime.recording.store.create(startMs: 2000, title: title, startLocal: "2026-11-06 10:00", status: .ready, ownTitle: true)
        await runtime.library.reload()
        let window = show(NotePage(runtime: runtime, library: runtime.library), width: 1000, height: 600)
        runtime.library.rename(note.header.id)
        try await until { window.firstResponder is NSTextView }
        let editor = try #require(window.firstResponder as? NSTextView)
        return (note, window, editor)
    }
    /// `title` put back over the whole title as a person does: deleted and typed again, or pasted over the selection, which
    /// leaves the text the same at every step.
    private func putBack(_ title: String, _ editor: NSTextView, pasted: Bool) {
        editor.selectAll(nil)
        guard pasted else {
            editor.deleteBackward(nil)
            editor.insertText(title, replacementRange: NSRange(location: NSNotFound, length: 0))
            return
        }
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() } // never the user's clipboard
        board.clearContents(); board.setString(title, forType: .string)
        #expect(editor.readSelection(from: board)) // what Paste does
    }

    // spec: note R18 summary R27: the same title typed back, or pasted over the whole title, and committed with Return is the
    // user's: the mark goes, and Delia's title never replaces it
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func theSameTitleTypedBackIsTheUsersAndKeepsItsName(pasted: Bool) async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), title = "Call · 11-06 10:00"
        let (note, window, editor) = try await editingOwnTitle(runtime, title); defer { window.close() }
        putBack(title, editor, pasted: pasted)
        editor.insertNewline(nil) // Return
        try await until { runtime.library.rows.first { $0.id == note.header.id }?.header.titleOwn == nil }
        let limits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)
        let named = await runtime.saver.name(note.header.id, from: title, to: "Release planning", limits: limits, gate: RunGate()).value
        let saved = try await runtime.recording.store.load(note.header.id)
        #expect(!named && saved.header.title == title && saved.header.titleOwn == nil)
    }

    // spec: note R18 summary R27: Delia's title published while the same title is being typed back, or once it was pasted over
    // the whole title, stays out of the field, and Return gives the note the title the user put there
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func deliasTitlePublishedWhileTheSameTitleIsTypedBackLosesToIt(pasted: Bool) async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), title = "Call · 11-06 10:00"
        let (note, window, editor) = try await editingOwnTitle(runtime, title); defer { window.close() }
        putBack(title, editor, pasted: pasted)
        let limits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)
        #expect(await runtime.saver.name(note.header.id, from: title, to: "Release planning", limits: limits, gate: RunGate()).value)
        try await until { runtime.library.selected?.header.title == "Release planning" }
        #expect(editor.string == title)
        editor.insertNewline(nil) // Return
        try await until { runtime.library.rows.first { $0.id == note.header.id }?.header.title == title }
        let saved = try await runtime.recording.store.load(note.header.id)
        #expect(saved.header.title == title && saved.header.titleOwn == nil)
    }

    // spec: note R18 summary R27: opening the title and leaving it with no edit changes nothing, the mark included
    @Test(.timeLimit(.minutes(1))) func aTitleOpenedAndLeftWithNoEditKeepsItsMark() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir), title = "Call · 11-06 10:00"
        let (note, window, _) = try await editingOwnTitle(runtime, title); defer { window.close() }
        window.makeFirstResponder(nil) // clicking away
        try await until { !runtime.saver.hasPending && runtime.ui.openEdits["title"] == nil }
        for _ in 0..<50 { await Task.yield() }
        let saved = try await runtime.recording.store.load(note.header.id)
        #expect(saved.header.title == title && saved.header.titleOwn == true)
    }
}
