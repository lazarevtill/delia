// The UI check (docs/platforms/mac.md, The UI check): `-DeliaUICheck <dir>` with a validated `-DeliaCheckData`, on the
// synthetic runtime. Synthetic notes only, the app's own actions only, its own window image and accessibility tree;
// no input is sent to the desktop. `-DeliaUIScale YES` adds the 10,000-note list and two-hour note timings.
#if DEBUG || DELIA_UI_CHECK
import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import SwiftUI

/// The check's values in `shared/config/mac-capture-checks.json`.
struct UICheckConfig: Decodable {
    let timeoutSeconds: Double
    let pollMs: Int
    let uiNotes: Int
    let uiLines: Int
    let scaleNotes: Int
    let scaleLines: Int
    let scaleLineMs: Int
    let scaleSeconds: Double
}

@MainActor enum UIRunCheck {
    static func run(runtime: AppRuntime, report: URL, scale: Bool, config: () throws -> UICheckConfig, plain: () throws -> PlainWords,
                    show: @escaping @MainActor () -> Void, window: @escaping @MainActor () -> NSWindow?,
                    settings: @escaping @MainActor (OpenSettingsAction) -> Void) async -> CaptureCheckOutcome {
        await CaptureRunCheck.execute(report: report, pass: { "PASS UI " + UIRunCheckRules.steps.joined(separator: " ") + "\n" }) {
            let run = try UIRun(runtime: runtime, report: report, config: config(), plain: plain(), show: show, window: window, settings: settings)
            do { try await run.all(scale: scale) }
            catch {
                // The step that did not hold, for the owner; the check's own names only. These writes never change the
                // failure the check reports.
                UIRunCheckRules.writeDiagnostic(Data(("FAIL at " + run.step + "\n" + run.state + "\n").utf8), to: report.appending(path: "failed.txt"))
                if let w = window() {
                    UIRunCheckRules.writeDiagnostic(Data(accessibilityTree(w, outlineEnds: run.outlineEnds).utf8), to: report.appending(path: "failed-tree.txt"))
                }
                for (index, other) in NSApp.windows.filter({ $0.isVisible && $0 !== window() && !($0 is IslandPanel) && $0.styleMask.contains(.titled) }).enumerated() {
                    UIRunCheckRules.writeDiagnostic(Data(accessibilityTree(other).utf8), to: report.appending(path: "failed-window-\(index)-tree.txt"))
                }
                if let panel = NSApp.windows.first(where: { $0 is IslandPanel && $0.isVisible && $0.contentView != nil }) {
                    UIRunCheckRules.writeDiagnostic(Data(accessibilityTree(panel).utf8), to: report.appending(path: "failed-island-tree.txt"))
                }
                throw error
            }
        }
    }
}

@MainActor private final class UIRun {
    let runtime: AppRuntime, report: URL, config: UICheckConfig, plain: PlainWords
    let show: @MainActor () -> Void, window: @MainActor () -> NSWindow?
    /// What the menu-bar menu's Settings runs, with the app's own Settings action.
    let showSettings: @MainActor (OpenSettingsAction) -> Void
    private(set) var step = "start"
    /// The transcript's and the viewport's state, for a failure's report: ids, counts and positions only.
    var state: String {
        let v = runtime.viewport, m = runtime.transcription.transcript
        return "transcript \(m.noteID ?? "-") lines \(m.lines.count) follow \(m.follow) | viewport \(v.noteID ?? "-") frames \(v.frames.count) "
            + "visible \(v.visible) content \(v.contentHeight) bottom \(v.atBottom) first \(v.firstVisibleID ?? "-") pending \(String(describing: v.pending)) "
            + "requested \(String(describing: v.requestedY)) anchor \(String(describing: v.anchor)) generation \(v.restoreGeneration) "
            + ["l0", "l2", "f0", "f1", "f2"].compactMap { id in v.frames[id].map { "\(id) \($0.minY)–\($0.maxY)" } }.joined(separator: " ")
    }
    /// After the timed list read, keep both ends of the scale outline: each row the ordinary check acts on
    /// and its possible day header, including the four older warning, failure, missing audio and draft rows.
    private(set) var outlineEnds: Int?
    /// Every visible text that is not plain, with why.
    private var unplain: Set<String> = []
    /// The requests a server got during the Ask steps, which hold every send: none, as Apple Intelligence answers.
    private var askSends = 0
    private let clock = ContinuousClock()
    private var model: TranscriptModel { runtime.transcription.transcript }
    private var viewport: TranscriptViewport { runtime.viewport }

    init(runtime: AppRuntime, report: URL, config: UICheckConfig, plain: PlainWords,
         show: @escaping @MainActor () -> Void, window: @escaping @MainActor () -> NSWindow?, settings: @escaping @MainActor (OpenSettingsAction) -> Void) {
        self.runtime = runtime; self.report = report; self.config = config; self.plain = plain; self.show = show; self.window = window
        self.showSettings = settings
    }

    func all(scale: Bool) async throws {
        let count = scale ? config.scaleNotes : config.uiNotes
        askOwnAccessibility()
        try await welcome()
        try await notes(count: count, scale: scale)
        if scale { outlineEnds = 2 * (config.uiNotes + 4) }
        let (readSeconds, listSeconds, openSeconds) = try await listAndOpen(count: count)
        step = "timings"
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        let result: [String: Any] = ["notes": count + 4, "readSeconds": readSeconds, "listSeconds": listSeconds, "openSeconds": openSeconds,
                                     "scale": scale, "build": build]
        try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]).write(to: report.appending(path: "timings.json"))
        if scale { try require(listSeconds <= config.scaleSeconds && openSeconds <= config.scaleSeconds, "scale") }
        try await scroll(String(count * 1000))
        try await warnings()
        try await progress()
        try await call()
        try await settings()
        try await failedStep()
        try await island(String(count * 1000))
        try await edit(count: count)
        try await find(count: count)
        try await highlight(count: count)
        try await people(count: count)
        try await summary(count: count)
        if scale {
            // The two-hour transcript exceeds the cross-call prompt budget. Check the real block before
            // supplying a synthetic summary, after the cancellation check proved the file was empty.
            let id = String(count * 1000), store = runtime.recording.store
            let plan = await runtime.ask.plan(.calls, question: "")
            try require(plan.blocked == .needsSummary(title: "Synthetic \(count)"), "ask-long-call-needs-summary")
            let saved = try await store.load(id)
            let answer = SummaryAnswer(text: "We ship on Friday.", template: "general", preset: "apple", model: "", createdMs: 1)
            _ = try await store.saveAnswer(id, slot: .summary, answer: answer, readWith: saved, people: [], agenda: nil,
                                           limits: runtime.people.limits, edits: runtime.saver.gate.count(id), gate: runtime.saver.gate)
        }
        try await ask(count: count)
        try await search()
        try await sidebarSearch()
        try await calendar(count: count)
        try await headsUp()
        try await brief()
        try await meetings(count: count)
        try await notification()
        try await onThisMac()
        try menu()
        try await auto() // last, so no step before it sees an automatic run
        if !unplain.isEmpty {
            UIRunCheckRules.writeDiagnostic(Data((unplain.sorted().joined(separator: "\n") + "\n").utf8), to: report.appending(path: "plain.txt"))
        }
        try require(unplain.isEmpty, "plain")
        await runtime.saver.flush()
    }

    // MARK: The welcome screen and Home

    /// A new data folder opens on the welcome screen with no sidebar. Get started leads to the optional assistant
    /// invitation. Opening assistant setup shows AI apps with access still off. Closing Settings reveals Home.
    private func welcome() async throws {
        try require(!runtime.appSettings.value.welcomed && !runtime.aiApps.on && !runtime.aiApps.helperReads(), "welcome-fresh")
        try require(!runtime.recording.canStart, "welcome-capture-not-ready")
        runtime.recording.record()
        try require(runtime.recording.state == .idle && runtime.recording.lastID == nil &&
                    runtime.recording.notice == .setupWaiting, "welcome-record-refused")
        show()
        let texts = [S.welcomeTitle(), S.welcomePrivate(), S.welcomeStart()]
        try await until("welcome") { let all = nodes(); return texts.allSatisfy { UIRunCheckRules.shows(all, $0) } }
        try require(!UIRunCheckRules.shows(nodes(), S.navLabel()) && !UIRunCheckRules.shows(nodes(), S.recordStart()), "welcome-alone")
        guard let w = window() else { throw UICheckFailure.step("welcome-window") }
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "welcome-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(w).write(to: report.appending(path: "welcome.png"))
        try require(pressAccessibilityElement(w, label: S.welcomeStart()), "welcome-press")
        try await until("welcome-assistants") {
            let all = nodes()
            return [S.welcomeAssistantsTitle(), S.welcomeAssistantsOpen(), S.welcomeAssistantsSkip(), S.mcpProvider()]
                .allSatisfy { UIRunCheckRules.shows(all, $0) }
        }
        try require(!runtime.recording.canStart && !runtime.appSettings.value.welcomed &&
                    !runtime.aiApps.on && runtime.aiApps.outcomes.isEmpty, "welcome-invite-no-access")
        try windowImage(w).write(to: report.appending(path: "welcome-assistants.png"))
        try require(pressAccessibilityElement(w, label: S.welcomeAssistantsOpen()), "welcome-assistants-open")
        let welcomeSettings = try await settingsOpened()
        try await until("welcome-assistants-settings") {
            let all = read(accessibilityNodes(welcomeSettings))
            return runtime.ui.settingsRequest == nil && [S.mcpAccessOff(), S.mcpSetupEnablesAccess(),
                    S.mcpAppClaudeCode(), S.mcpAppCodex()].allSatisfy { UIRunCheckRules.shows(all, $0) }
        }
        try require(!runtime.aiApps.on && !runtime.aiApps.helperReads() && runtime.aiApps.outcomes.isEmpty,
                    "welcome-open-no-access")
        welcomeSettings.performClose(nil)
        try await until("welcome-settings-close") { settingsWindow() == nil }
        try await until("home") {
            let all = nodes()
            return all.contains { $0.role == "AXButton" && $0.label == S.recordStart() } && UIRunCheckRules.shows(all, S.homeRecent())
                && UIRunCheckRules.shows(all, S.pageHome()) && UIRunCheckRules.shows(all, S.pageNotes())
                && all.contains { $0.role == "AXButton" && $0.label == S.pageSettings() }
                && all.contains { $0.role == "AXButton" && $0.identifier == "assistant-entry-sidebar" && $0.label == S.mcpOpenAssistants() }
                && all.contains { $0.role == "AXButton" && $0.identifier == "assistant-entry-home" && $0.label == S.mcpOpenAssistants() }
        }
        let all = nodes()
        let steps = [S.setupStepOsVersion(), S.setupStepFreeSpace(), S.setupStepDownloadSpeech(), S.setupStepLoadParakeet(),
                     S.setupStepMicTest(), S.setupStepSystemAudioTest(), S.setupStateRunning(), S.setupActionRunAgain()]
        try require(steps.allSatisfy { !UIRunCheckRules.shows(all, $0) }, "home-no-steps")
        try require(!all.contains { [S.pageSetup(), S.setupTitle()].contains($0.label) }, "home-no-setup")
        try require(runtime.appSettings.value.welcomed, "welcome-kept")
        if let w = window() {
            try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "home-tree.txt"), atomically: true, encoding: .utf8)
            try windowImage(w).write(to: report.appending(path: "home.png"))
        }
        // Both first-run routes reveal the same settings section without changing access.
        let accessBefore = runtime.aiApps.on
        let savedBefore = runtime.appSettings.value.mcpServer
        func onscreen(_ target: NSWindow, label: String, identifier: String? = nil) -> Bool {
            var visible = false
            _ = accessibilityNodes(target, stop: { node, object in
                guard node.label == label || node.value == label,
                      identifier.map({ node.identifier == $0 }) ?? true,
                      let frame = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue,
                      !frame.isEmpty else { return false }
                visible = target.frame.contains(frame)
                return visible
            })
            return visible
        }
        func assistantEntry(_ identifier: String, image: String) async throws {
            try require(pressAccessibilityElement(w, label: S.mcpOpenAssistants(), identifier: identifier), identifier)
            let assistantSettings = try await settingsOpened()
            func revealed() -> Bool {
                let texts = read(accessibilityNodes(assistantSettings))
                let visible = [S.mcpHeading(), S.mcpConnectLabel(S.mcpAppClaudeCode()),
                               S.mcpConnectLabel(S.mcpAppCodex())].allSatisfy { onscreen(assistantSettings, label: $0) }
                return runtime.ui.settingsRequest == nil && visible &&
                    [S.mcpAssistantsIntro(), S.mcpSeparateSummaryEngineMac(), S.mcpReadOnlyScope(),
                     S.mcpRevokeDetail(), S.mcpProvider(), accessBefore ? S.mcpAccessOn() : S.mcpAccessOff()].allSatisfy { UIRunCheckRules.shows(texts, $0) }
            }
            try await until(identifier + "-revealed", revealed)
            await frame(assistantSettings)
            // A stale accessibility tree may show offscreen controls during a scroll; the image is taken only after layout.
            try await until(identifier + "-laid-out", revealed)
            try require(runtime.aiApps.on == accessBefore && runtime.appSettings.value.mcpServer == savedBefore
                        && runtime.aiApps.outcomes.isEmpty, identifier + "-no-change")
            try windowImage(assistantSettings).write(to: report.appending(path: image))
            let chosen = runtime.engines.chosen.id
            try require(pressAccessibilityElement(assistantSettings, label: S.mcpSummarySettingsMac()), identifier + "-summaries")
            try await until(identifier + "-summary-picker") {
                runtime.ui.settingsRequest == nil && onscreen(assistantSettings, label: S.summaryEngineMac())
            }
            try require(runtime.engines.chosen.id == chosen && runtime.aiApps.on == accessBefore
                        && runtime.appSettings.value.mcpServer == savedBefore, identifier + "-summary-no-change")
            // Leave Settings scrolled away from AI apps; reopening from the other route must reveal it again.
            try require(scrollToAccessibilityElement(assistantSettings, label: S.settingsShortcut()), identifier + "-scroll-away")
            await frame(assistantSettings)
            assistantSettings.performClose(nil)
            try await until(identifier + "-close") { settingsWindow() == nil }
        }
        try await assistantEntry("assistant-entry-sidebar", image: "settings-assistant-entry.png")
        // When the sidebar is hidden, the Home link remains visible and still works.
        runtime.ui.sidebarColumns = .detailOnly
        try await until("assistant-home-only") {
            onscreen(w, label: S.mcpOpenAssistants(), identifier: "assistant-entry-home") &&
                !onscreen(w, label: S.mcpOpenAssistants(), identifier: "assistant-entry-sidebar") &&
                runtime.ui.sidebarColumns == .detailOnly
        }
        await frame(w)
        try windowImage(w).write(to: report.appending(path: "home-assistants-sidebar-hidden.png"))
        try await assistantEntry("assistant-entry-home", image: "settings-assistant-entry-home.png")
        runtime.ui.sidebarColumns = .all
        // The new folder's Notes, with no note at all (note R7): the line and Record, which nothing presses.
        runtime.library.selection = .page(.notes)
        try await until("notes-empty") {
            let all = nodes()
            return UIRunCheckRules.shows(all, S.notesEmpty()) && all.contains { $0.role == "AXButton" && $0.label == S.recordStart() }
        }
        window()?.performClose(nil)
        try await until("home-close") { window() == nil }
    }

    // MARK: The synthetic notes

    private func lines(_ count: Int, id: String = "l", text: String = "Synthetic line") -> [NoteLine] {
        (0..<count).map { NoteLine(id: "\(id)\($0)", speaker: "me", startMs: ms($0), endMs: ms($0 + 1), text: "\(text) \($0)") }
    }
    private func ms(_ line: Int) -> Int64 { Int64(line * config.scaleLineMs) }

    /// `count` ready notes "Synthetic 1"…, newest last, each with `uiLines` lines (the newest with `scaleLines` in the
    /// scale mode), and four older ones for the page's messages: warnings, a failed run, audio that is gone and a draft.
    private func notes(count: Int, scale: Bool) async throws {
        step = "notes"
        let store = runtime.recording.store, me = [NoteSpeaker(id: "me", name: "Synthetic", color: 0, isMe: true)]
        func save(_ startMs: Int64, _ title: String, lines: Int, _ change: (inout StoredNote) -> Void = { _ in }) async throws {
            var note = try await store.create(startMs: startMs, title: title, startLocal: UIRunCheckRules.sampleStart(now: .now, calendar: .current), status: .ready)
            note.body.speakers = me; note.body.lines = self.lines(lines)
            note.header.endMs = startMs + ms(lines)
            change(&note)
            try await store.save(note)
        }
        try await save(1, "Synthetic warnings", lines: 3) {
            $0.header.recorded = [.microphone, .system]
            $0.header.sources[0].warnings = [.interrupted]; $0.header.sources[1].warnings = [.interrupted, .disconnected]
        }
        try await save(2, "Synthetic failed", lines: 0) {
            $0.header.status = .failed; $0.header.recorded = [.microphone]; $0.body.error = NoteFailure(code: "decode-failed")
        }
        try await save(3, "Synthetic gone", lines: 0) {
            $0.header.status = .failed; $0.header.recorded = [.microphone]; $0.body.error = NoteFailure(code: "audio-missing")
        }
        try await save(4, "Synthetic draft", lines: 0) { $0.body.speakers = []; $0.header.endMs = nil }
        // Why a recording stopped by itself (note R25): the warnings' note stopped at its call's end, and the gone one has a file a
        // newer Delia wrote, which shows no line.
        try await store.saveStop("1")
        try UIRunCheckRules.newerStop.write(to: store.folder("3").appending(path: "stop.json"))
        for index in 1...count {
            try await save(Int64(index) * 1000, "Synthetic \(index)", lines: index == count && scale ? config.scaleLines : config.uiLines)
        }
    }

    // MARK: The list and the note, timed

    /// The list counts from the start of the notes' listing, through opening the window and its drawing, until a read of
    /// the sidebar's accessibility tree has found the newest row (`readSeconds` is the listing's share), after the
    /// launch's own reads of the same files; the note counts
    /// once its first line has a laid-out frame and the window has drawn it, and the tree then shows it.
    private func listAndOpen(count: Int) async throws -> (read: Double, list: Double, open: Double) {
        let newest = "Synthetic \(count)", last = String(count * 1000)
        // The notes were written just now. The app reads every header at launch, in recovery and in the library's
        // listing, before any window opens, so one untimed listing stands for the launch; the timed one still opens,
        // reads and parses every header again.
        _ = try await runtime.recording.store.list()
        runtime.library.selection = .page(.notes) // the window opens on Notes, which lists every note
        let listStart = clock.now
        await runtime.library.reload()
        let readSeconds = seconds(listStart.duration(to: clock.now))
        show()
        try await until("list") {
            guard let w = window() else { return false }
            return UIRunCheckRules.shows(accessibilityNodes(w, stop: { n, _ in n.label.contains(newest) || n.value.contains(newest) }), newest)
        }
        let listSeconds = seconds(listStart.duration(to: clock.now))
        let openStart = clock.now
        await runtime.library.select(last)
        try await until("open") { model.noteID == last && viewport.noteID == last && viewport.frames["l0"] != nil }
        await frame()
        let openSeconds = seconds(openStart.duration(to: clock.now))
        try await until("open-tree") { UIRunCheckRules.shows(nodes(), "Synthetic line 0") }
        let page = [S.notesMyNotes(), S.noteExport(), S.noteTranscriptShow(), S.navLabel()]
        try await until("note-page") { let all = nodes(); return page.allSatisfy { UIRunCheckRules.shows(all, $0) } }
        guard let w = window() else { throw UICheckFailure.step("open-window") }
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(w).write(to: report.appending(path: "window.png"))
        return (readSeconds, listSeconds, openSeconds)
    }

    // MARK: Scrolling: the anchor, the final transcript, close and reopen, Jump to live and follow

    private func scroll(_ last: String) async throws {
        guard var recording = runtime.library.selected, recording.header.id == last else { throw UICheckFailure.step("scroll-note") }
        // The note is shown as the one recording, so the page offers Jump to live while the reader is above the bottom.
        recording.header.status = .recording
        runtime.feed.noteChanged(recording, starts: true)
        try require(viewport.contentHeight > viewport.visible.height + 100, "scroll-tall")
        let displayed = runtime.transcriptDisplay
        // The reader scrolls to line 2 with a 15-point offset, through the app's own scroll controller.
        guard let row2 = viewport.frames["l2"] else { throw UICheckFailure.step("scroll-row") }
        viewport.requestedY = row2.minY + 15
        try await until("scroll-read") { viewport.requestedY == nil && viewport.anchor?.timeMs == ms(2) && !viewport.atBottom }
        await frame()
        let before = viewport.anchor
        try require(UIRunCheckRules.anchorKept(before: ViewportAnchor(timeMs: ms(2), offset: 15), after: before), "scroll-offset")
        try require(runtime.transcriptDisplay === displayed, "scroll-reuses-transcript")
        try await until("jump-shown") { UIRunCheckRules.shows(nodes(), S.notesJumpToLive()) }
        // A live line lands above the reader, so every row below it moves down; the reader's place stays.
        let live = NoteLine(id: "live-microphone-0", speaker: "me", startMs: ms(1) - ms(1) / 2, endMs: ms(1), text: "Synthetic live line")
        try apply(.live(.microphone, [live], model.speakers), last)
        try await settled("live-anchor")
        try require(runtime.transcriptDisplay !== displayed && runtime.transcriptDisplay.ids.contains(live.id), "live-updates-transcript")
        try require(UIRunCheckRules.anchorKept(before: before, after: viewport.anchor) && placed("l2", before), "live-anchor")
        // The final transcript replaces every id; the reader stays on the line at the same time.
        let kept = model.lines.filter { !$0.id.hasPrefix("live-") }
        let end = kept.map(\.endMs).max() ?? 0
        let final = kept.enumerated().map { i, l in NoteLine(id: "f\(i)", speaker: l.speaker, startMs: l.startMs, endMs: l.endMs, text: "Synthetic final \(i)") }
            + [NoteLine(id: "f\(kept.count)", speaker: "me", startMs: end, endMs: end + ms(1), text: "Synthetic final line")]
        try require(Set(final.map(\.id)).count == final.count && zip(final, final.dropFirst()).allSatisfy { $0.startMs <= $1.startMs }, "final-rows")
        try apply(.replace(BuiltTranscript(speakers: model.speakers, lines: final)), last)
        try await settled("final-anchor") { viewport.frames["f2"] != nil }
        try require(UIRunCheckRules.anchorKept(before: before, after: viewport.anchor) && viewport.firstVisibleID == "f2" && placed("f2", before), "final-anchor")
        // Close and reopen: a new window, a new layout, and the same place.
        let generation = viewport.restoreGeneration
        window()?.performClose(nil)
        try await until("close") { window() == nil }
        show()
        try await until("reopen") {
            window()?.isVisible == true && runtime.library.selection == .note(last) && viewport.restoreGeneration > generation
                && viewport.pending == nil && viewport.frames["f2"] != nil
        }
        await frame()
        try require(UIRunCheckRules.anchorKept(before: before, after: viewport.anchor) && placed("f2", before), "reopen-anchor")
        // Leave the note for another page and come back: the note is read again as saved (its first lines), and the
        // reader is on the line at the same time, at the same offset.
        let left = viewport.restoreGeneration
        runtime.library.selection = .page(.home)
        try await until("leave") { window()?.title == S.appName() }
        await runtime.library.select(last)
        try await until("return") { viewport.restoreGeneration > left && viewport.pending == nil && viewport.frames["l2"] != nil }
        await frame()
        try require(UIRunCheckRules.anchorKept(before: before, after: viewport.anchor) && placed("l2", before), "return-anchor")
        runtime.feed.noteChanged(recording, starts: true) // the note read again is the recording one again
        // Jump to live, pressed through the button's own accessibility action, returns to the bottom and hides itself.
        guard let w = window() else { throw UICheckFailure.step("jump-window") }
        try require(pressAccessibilityElement(w, label: S.notesJumpToLive()), "jump-press")
        try await until("jump-bottom") { viewport.atBottom && !UIRunCheckRules.shows(nodes(), S.notesJumpToLive()) }
        // At the bottom, a new live line is followed.
        let newest = NoteLine(id: "live-microphone-1", speaker: "me", startMs: end + ms(1), endMs: end + ms(2), text: "Synthetic newest line")
        try apply(.live(.microphone, [newest], model.speakers), last)
        try await until("follow") { model.follow == .bottom && viewport.frames[newest.id] != nil && viewport.atBottom }
        await frame()
        try require(viewport.atBottom && UIRunCheckRules.shows(nodes(), "Synthetic newest line"), "follow")
        runtime.feed.ended()
    }
    /// A transcript update as the coordinator sends one: stamped for the selection, with the reader's place just before.
    private func apply(_ delta: TranscriptDelta, _ id: String) throws {
        guard let stamp = model.stamp(id) else { throw UICheckFailure.step("stamp") }
        model.apply(delta, stamp: stamp, wasAtBottom: runtime.transcription.atBottom, anchor: runtime.transcription.anchor)
    }
    /// The view restored the reader's place: the restore is done and the window drew it.
    private func settled(_ name: String, _ also: () -> Bool = { true }) async throws {
        try await until(name) { viewport.pending == nil && viewport.requestedY == nil && also() }
        await frame()
    }
    /// The real scroll position is the anchor's row top plus its offset, from the geometry the view reported.
    private func placed(_ id: String, _ anchor: ViewportAnchor?) -> Bool {
        guard let frame = viewport.frames[id], let anchor else { return false }
        return abs(viewport.visible.minY - (frame.minY + CGFloat(anchor.offset))) < 1
    }

    // MARK: What the pages say

    private func warnings() async throws {
        let microphone = S.recordSourceMicrophone(), store = runtime.recording.store
        // One line for the warning both sources have (note R23), then the computer sound's own, then why it stopped (note R25).
        guard let stopped = stopLine(.callEnded, endMs: try await store.load("1").header.endMs),
              let newer = stopLine(.callEnded, endMs: try await store.load("3").header.endMs) else { throw UICheckFailure.step("stop-line") }
        try await page("1", "warnings", [bothWarningText(.interrupted), warningText(.disconnected, source: .system), stopped])
        try require(!UIRunCheckRules.shows(nodes(), warningText(.interrupted, source: .microphone)), "warnings-both")
        // The live transcript stopped on a failure while this note records: one sentence, never the code.
        guard var recording = runtime.library.selected else { throw UICheckFailure.step("live-note") }
        recording.header.status = .recording
        runtime.feed.noteChanged(recording, starts: true); runtime.feed.liveWarning("live-save-failed")
        try await until("live-stopped") { UIRunCheckRules.shows(nodes(), S.noteLiveStopped()) }
        try require(!UIRunCheckRules.shows(nodes(), "live-save-failed"), "live-code")
        runtime.feed.ended()
        try await page("2", "failed", [S.noteFailedRetry(), S.notesActionRetry()])
        try require(!UIRunCheckRules.shows(nodes(), "decode-failed"), "failed-code")
        try await page("3", "gone", [S.notesErrorAudioMissing()])
        // Read at once, before the page's own read may have landed: `noLineForNoFileAnotherReasonOrANewerFile` covers the rule.
        try require(!UIRunCheckRules.shows(nodes(), newer), "stop-line-newer")
        try await page("4", "draft", [S.recordStart(), S.captureSourceState(microphone, ""), S.notesMyNotes()])
    }
    /// Note R24, from a stand-in report, so nothing is transcribed: “Synthetic failed” is transcribed for a while, its stage on
    /// its row in Notes and on the sidebar's line, which opens it, and on its page over a progress bar; then it fails again.
    private func progress() async throws {
        let store = runtime.recording.store, reports = runtime.transcription.progress, id = "2"
        let failed = try await store.load(id)
        var note = failed; note.header.status = .processing; note.body.error = nil
        runtime.library.noteChanged(try await store.save(note))
        let token = RunToken(id: id, generation: "ui-check", languageRevision: 0)
        reports.runStarted(token, selected: false)
        reports.receive(RunProgress(token: token, sequence: 1, stage: .transcribing(0, 1), completed: 1, total: 4))
        runtime.library.selection = .page(.notes)
        let short = S.notesStageMicrophoneShort(), words = S.notesStageMicrophone("1", "4")
        // The sidebar's line is the stage alone; the row's line holds it after the note's start.
        try await until("progress-row") {
            let all = nodes()
            return all.contains { $0.role == "AXButton" && $0.label == short } && UIRunCheckRules.shows(all.filter { $0.label != short && $0.value != short }, short)
        }
        guard let w = window() else { throw UICheckFailure.step("progress-window") }
        try require(pressAccessibilityElement(w, label: short), "progress-press")
        try await until("progress-page") {
            runtime.library.selection == .note(id) && nodes().contains { $0.role == "AXProgressIndicator" && $0.label == words }
        }
        runtime.library.noteChanged(try await store.save(failed))
    }
    /// Recording R45, note R24: a meeting app's call as the check's stand-in for the microphone's watch tells it, so nothing
    /// listens to the audio server: once detection's own timer makes it a call, “Synthetic failed” being transcribed says it is
    /// paused during the call on its row, on the sidebar's line and on its page; detection off ends the call and the island's
    /// prompt of its offer, and the page shows the stage over its bar again. The note is then saved failed again.
    private func call() async throws {
        let store = runtime.recording.store, reports = runtime.transcription.progress, detection = runtime.detection, id = "2"
        let failed = try await store.load(id)
        var note = failed; note.header.status = .processing; note.body.error = nil
        runtime.library.noteChanged(try await store.save(note))
        let token = RunToken(id: id, generation: "ui-check-call", languageRevision: 0)
        reports.runStarted(token, selected: false)
        reports.receive(RunProgress(token: token, sequence: 1, stage: .transcribing(0, 1), completed: 1, total: 4))
        runtime.library.selection = .page(.notes)
        detection.follow(true)
        defer { detection.follow(false) }
        runtime.checkMicrophone?.tell?([detection.rules.apps[0].processes[0]])
        let paused = S.notesStagePaused()
        // The sidebar's line is the words alone; the row's line holds them after the note's start.
        try await until("call-paused") {
            let all = nodes()
            return runtime.transcription.callOn && all.contains { $0.role == "AXButton" && $0.label == paused }
                && UIRunCheckRules.shows(all.filter { $0.label != paused && $0.value != paused }, paused)
        }
        await runtime.library.select(id)
        try await until("call-paused-page") { nodes().contains { $0.role == "AXStaticText" && ($0.value == paused || $0.label == paused) } }
        detection.follow(false)
        try await until("call-ended") {
            !runtime.transcription.callOn && runtime.island.prompt == nil
                && nodes().contains { $0.role == "AXProgressIndicator" && $0.label == S.notesStageMicrophone("1", "4") }
        }
        runtime.library.noteChanged(try await store.save(failed))
    }
    private func page(_ id: String, _ name: String, _ texts: [String]) async throws {
        await runtime.library.select(id)
        try await until(name) { let all = nodes(); return texts.allSatisfy { UIRunCheckRules.shows(all, $0) } }
    }
    /// Settings is its own window, opened by the sidebar's Settings button, found in the window's accessibility tree and
    /// pressed through its own action: the version (setup R25), Recording, Shortcut, General and Troubleshooting, whose steps stay closed away
    /// while none failed.
    private func settings() async throws {
        guard let w = window() else { throw UICheckFailure.step("settings-sidebar") }
        try require(pressAccessibilityElement(w, label: S.pageSettings()), "settings-sidebar")
        let settings = try await settingsOpened()
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { throw UICheckFailure.step("settings-version") }
        let texts = [S.appName() + " " + version, S.settingsRecording(), S.recordSourceMicrophone(), S.settingsCallSound(), S.settingsDetectMeetings(), S.settingsDetectMeetingsDetail(),
                     S.settingsRecordMeetings(), S.settingsRecordMeetingsDetail(), S.settingsShortcutSection(), S.settingsShortcut(),
                     runtime.recordShortcut.display, S.settingsShortcutDetail(), S.settingsShortcutHint(), S.settingsGeneral(), S.settingsLaunchAtLogin(),
                     S.settingsLaunchAtLoginStatus(loginStatusText(runtime.login.status)), S.settingsReadyNotification(), S.settingsTroubleshooting()]
        try await until("settings") { let all = read(accessibilityNodes(settings)); return texts.allSatisfy { UIRunCheckRules.shows(all, $0) } }
        let all = read(accessibilityNodes(settings))
        try require(!UIRunCheckRules.shows(all, S.setupStepOsVersion()) && !UIRunCheckRules.shows(all, S.setupActionSkip()), "settings-closed")
        // Each control has the label VoiceOver reads.
        let controls = [("AXCheckBox", S.settingsLaunchAtLogin()), ("AXCheckBox", S.settingsReadyNotification()), ("AXCheckBox", S.settingsCallSound()), ("AXCheckBox", S.settingsDetectMeetings()),
                        ("AXCheckBox", S.settingsRecordMeetings()), ("AXPopUpButton", S.recordSourceMicrophone()),
                        ("AXTextField", S.settingsShortcut())]
        try require(controls.allSatisfy { role, label in all.contains { $0.role == role && $0.label == label } }, "settings-labels")
        try await fits(settings)
        try accessibilityTree(settings).write(to: report.appending(path: "settings-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(settings).write(to: report.appending(path: "settings.png"))
        try await updates(settings, w)
        try await summaries(settings)
        try await aiApps(settings)
        settings.performClose(nil)
        try await until("settings-close") { settingsWindow() == nil }
    }
    /// Delia's own updates as a build that has them shows them (updates R1, R4, R5), over stand-ins that ask no server: Check for
    /// updates and the switch at rest, how far a download is, and once it is ready Restart to update in Settings and the sidebar.
    private func updates(_ settings: NSWindow, _ w: NSWindow) async throws {
        guard let updates = runtime.updates else { throw UICheckFailure.step("updates-stand-in") }
        func shows(_ w: NSWindow, _ texts: String...) -> Bool { let all = read(accessibilityNodes(w, outlineEnds: outlineEnds)); return texts.allSatisfy { UIRunCheckRules.shows(all, $0) } }
        try require(shows(settings, S.updateCheck()) && read(accessibilityNodes(settings)).contains { $0.role == "AXCheckBox" && $0.label == S.updateAuto() }, "updates")
        try require(!shows(settings, S.updateRestart()) && !shows(w, S.updateRestart()), "updates-none")
        updates.phase = .downloading(version: "9.9.9", percent: 40)
        try await until("updates-downloading") { shows(settings, S.updateDownloading("9.9.9", "40")) }
        updates.phase = .ready(version: "9.9.9")
        try await until("updates-ready") { shows(settings, S.updateReadyMac("9.9.9"), S.updateRestart()) && shows(w, S.updateRestart()) }
        await frame(settings)
        try windowImage(settings).write(to: report.appending(path: "settings-update.png"))
        try windowImage(w).write(to: report.appending(path: "sidebar-update.png"))
        updates.phase = .idle
        try await until("updates-idle") { !shows(settings, S.updateRestart()) && !shows(w, S.updateRestart()) }
    }
    /// Settings fits the screen it is on: it scrolls instead.
    private func fits(_ settings: NSWindow) async throws {
        guard let screen = settings.screen ?? NSScreen.main else { throw UICheckFailure.step("settings-screen") }
        try require(settings.frame.height <= screen.visibleFrame.height, "settings-fits")
    }
    /// Troubleshooting, Settings' last section, and the failed step's sentence in it are inside the window: Settings scrolls to
    /// it when it opens by itself.
    private func troubleshootingShown(_ settings: NSWindow) -> Bool {
        var frames: [CGRect] = []
        _ = accessibilityNodes(settings, stop: { node, object in
            if node.label == S.settingsTroubleshooting() || node.value == S.setupFailModelDownload(),
               let frame = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue { frames.append(frame) }
            return frames.count == 2
        })
        return frames.count == 2 && frames.allSatisfy { settings.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) }
    }
    /// Settings' Summaries and Templates against the check launch's stand-ins, so nothing leaves the Mac (summary R12, R13,
    /// R16, R19, R20), through their own fields and buttons: Apple Intelligence first, with Test answered by the stand-in
    /// model, and Settings' sentence for a model turned off, with no Test; then Claude chosen, Advanced closed, Get a key's
    /// page held, Advanced opened, its key typed and saved with the one Save, Test, with what it sends, answered by a stand-in
    /// engine, and the key removed; then a template added, edited, made the default and deleted through its question. No
    /// menu is opened, as menu tracking is modal, takes the keyboard and the pointer and needs Delia in front: an engine and
    /// the default are chosen as their pop-ups' selections choose them, and the App tests drive those selections.
    private func summaries(_ settings: NSWindow) async throws {
        let engines = runtime.engines, templates = runtime.templates
        func all() -> [AccessibilityNode] { read(accessibilityNodes(settings)) }
        func shows(_ texts: [String]) -> Bool { let nodes = all(); return texts.allSatisfy { UIRunCheckRules.shows(nodes, $0) } }
        // Webhook has an Address field too, so Summaries' fields are found after its heading.
        let summaries = S.summarySettingsHeadingMac()
        let builtIn = S.summaryTemplatesBuiltInMac(S.summaryTemplateGeneral(), S.summaryTemplateOneOnOneMac(), S.summaryTemplateStandup())
        /// Whether the button labelled `label`, after the node labelled `after`, can be pressed.
        func enabled(_ label: String, after: String) -> Bool {
            var on = false, past = false
            _ = accessibilityNodes(settings, stop: { node, object in
                if !past { past = node.label == after; return false }
                guard node.role == "AXButton", node.label == label else { return false }
                on = object.value(forKey: "accessibilityEnabled") as? Bool ?? false; return true
            })
            return on
        }
        /// Whether a node labelled `label` comes after the node labelled `after`, in Summaries.
        func present(_ label: String, after: String) -> Bool {
            var found = false, past = false
            _ = accessibilityNodes(settings, stop: { node, _ in
                if !past { past = node.label == after; return false }
                found = node.label == label; return found
            })
            return found
        }
        try await until("summaries") {
            shows([S.summarySettingsHeadingMac(), S.summaryEngineMac(), S.summaryEngineApple(), S.summaryAppleStays(),
                   S.summaryCheckNamedMac(S.summaryEngineApple()), S.summaryTemplatesHeading(), S.summaryTemplatesDefaultMac(), builtIn, S.summaryTemplatesAdd()])
        }
        try require(all().contains { $0.role == "AXPopUpButton" && $0.label == S.summaryEngineMac() }, "summaries-picker-label")
        try require(!shows([S.summaryCheckSends()]), "summaries-apple-sends-nothing")
        try require(pressAccessibilityElement(settings, label: S.summaryCheckNamedMac(S.summaryEngineApple()), after: summaries), "summaries-check-apple")
        try await until("summaries-check-apple-answer") { engines.answer != nil && shows([S.summaryCheckOkMac(S.summaryEngineApple())]) }
        guard let model = engines.model as? FakeTextModel else { throw UICheckFailure.step("summaries-fake-model") }
        model.set(.off)
        try await until("summaries-apple-off") { shows([S.summaryAppleOffSettingsMac(), S.summaryAppleOpenSettings()]) && !present(S.summaryCheckNamedMac(S.summaryEngineApple()), after: summaries) }
        try windowImage(settings).write(to: report.appending(path: "settings-apple-off.png"))
        model.set(.ready)
        try await until("summaries-apple-ready") { !shows([S.summaryAppleOffSettingsMac()]) && present(S.summaryCheckNamedMac(S.summaryEngineApple()), after: summaries) }
        // A stand-in engine answers Check in Claude's shape; nothing is sent.
        engines.send = { _, _, _, _, _ in .success((200, Data(#"{"content": [{"type": "text", "text": "OK"}], "stop_reason": "end_turn"}"#.utf8))) }
        runtime.settingsWork.run { await engines.choose("anthropic") }
        let claude = engineName("anthropic")
        try await until("summaries-anthropic") {
            shows([claude, S.summaryAutoSendsMac(claude), S.summaryAdvancedMac(), S.summaryKey(), S.summaryKeyHintMac(claude), S.summaryKeyGet(), S.summarySave()])
                && !shows([S.summaryKeySavedMac()])
        }
        try require(!all().contains { $0.label == S.summaryBaseUrlMac() }, "summaries-advanced-closed")
        try await until("summaries-idle") { !engines.busy }
        // Get a key opens Claude's key page, held here as the check launch holds every link.
        var opened: [String] = []
        runtime.noteSummary.openLink = { opened.append($0.absoluteString) }
        await frame(settings)
        try require(pressAccessibilityElement(settings, label: S.summaryKeyGet(), after: summaries), "summaries-get-key")
        try await until("summaries-key-opened") { !opened.isEmpty } // the press's action can come a turn later
        runtime.noteSummary.openLink = { _ in }
        try require(opened == [engines.keyPage(for: engines.chosen)?.absoluteString], "summaries-key-page")
        try require(pressAccessibilityElement(settings, label: S.summaryAdvancedMac(), after: summaries), "summaries-advanced")
        try await until("summaries-advanced-open") {
            shows([S.summaryEndpoint(engines.chosen.endpoint)]) && all().contains { $0.label == S.summaryAdvancedMac() && $0.value == S.settingsExpandedMac() }
        }
        let fields = [("AXTextField", S.summaryBaseUrlMac()), ("AXTextField", S.summaryModelMac()), ("AXTextField", S.summaryKey())]
        try require(fields.allSatisfy { role, label in all().contains { $0.role == role && $0.label == label } }, "summaries-field-labels")
        await frame(settings)
        try require(typeIntoField(settings, label: S.summaryKey(), after: summaries, "ui-check-key"), "summaries-type-key")
        await frame(settings)
        try require(pressAccessibilityElement(settings, label: S.summarySave(), after: summaries), "summaries-save-key")
        try await until("summaries-key-saved") {
            shows([S.summaryKeySavedMac(), S.summaryKeyRemove()]) && (try? engines.keys("anthropic").read())?.address == "ui-check-key"
        }
        try require(!shows(["ui-check-key"]), "summaries-key-hidden")
        try require(shows([S.summaryCheckSends()]), "summaries-check-sends")
        try require(pressAccessibilityElement(settings, label: S.summaryCheckNamedMac(claude), after: summaries), "summaries-check")
        try await until("summaries-check-answer") { engines.answer == "OK" && shows([S.summaryCheckOkMac(claude)]) }
        try accessibilityTree(settings).write(to: report.appending(path: "settings-summaries-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(settings).write(to: report.appending(path: "settings-summaries.png"))
        try require(pressAccessibilityElement(settings, label: S.summaryKeyRemove()), "summaries-remove-key")
        try await until("summaries-key-removed") { !shows([S.summaryKeySavedMac()]) && (try? engines.keys("anthropic").read()) == nil }
        runtime.settingsWork.run { await engines.choose("apple") }
        try await until("summaries-apple-again") { shows([S.summaryAppleStays()]) && !engines.busy }
        // Templates: one added, edited, made the default, then deleted through its question.
        let heading = S.summaryTemplatesHeading()
        try require(pressAccessibilityElement(settings, label: S.summaryTemplatesAdd()), "templates-add")
        try await until("templates-form") { all().contains { $0.role == "AXTextField" && $0.label == S.summaryTemplatesName() } }
        try require(typeIntoField(settings, label: S.summaryTemplatesName(), after: heading, "Sales call"), "templates-type-name")
        try await until("templates-hint") { shows([S.summaryTemplatesHintMac()]) }
        try require(typeIntoField(settings, label: S.summaryTemplatesInstructionsMac(), after: heading, "List the deal's next steps."), "templates-type-instructions")
        await frame(settings)
        try require(pressAccessibilityElement(settings, label: S.summaryTemplatesSave(), after: heading), "templates-save")
        try await until("templates-added") { templates.mine.map(\.name) == ["Sales call"] }
        runtime.settingsWork.run { await templates.chooseDefault("custom-1") }
        try await until("templates-default") { templates.chosenDefault == "custom-1" }
        try require(pressAccessibilityElement(settings, label: S.summaryTemplatesEditNamedMac("Sales call"), after: heading), "templates-edit")
        try await until("templates-edit-form") { all().contains { $0.role == "AXTextField" && $0.label == S.summaryTemplatesName() && $0.value == "Sales call" } }
        try require(typeIntoField(settings, label: S.summaryTemplatesName(), after: heading, "Sales"), "templates-type-rename")
        await frame(settings)
        try require(pressAccessibilityElement(settings, label: S.summaryTemplatesSave(), after: heading), "templates-save-edit")
        try await until("templates-mine") {
            templates.mine.map(\.name) == ["Sales"] && shows(["Sales", S.summaryTemplatesEditNamedMac("Sales"), S.summaryTemplatesDeleteNamedMac("Sales")])
        }
        try await until("templates-delete-enabled") { enabled(S.summaryTemplatesDeleteNamedMac("Sales"), after: heading) }
        try require(pressAccessibilityElement(settings, label: S.summaryTemplatesDeleteNamedMac("Sales"), after: heading), "templates-delete")
        try await until("templates-delete-ask") { shows([S.summaryTemplatesDeleteNoteMac("Sales"), S.summaryTemplatesCancel()]) }
        try accessibilityTree(settings).write(to: report.appending(path: "settings-templates-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(settings).write(to: report.appending(path: "settings-templates.png"))
        try await until("templates-delete-answer-enabled") { enabled(S.summaryTemplatesDelete(), after: heading) }
        try require(pressAccessibilityElement(settings, label: S.summaryTemplatesDelete(), after: heading), "templates-delete-answer")
        try await until("templates-deleted") { templates.mine.isEmpty && shows([builtIn]) && templates.chosenDefault == "general" }
    }
    /// Settings › AI apps against the check launch's held steps, so no program or shell runs, no link opens and nothing is
    /// copied (mcp R1): the switch off, as it is by default, with what it does, the provider sentence, five named apps and
    /// Other apps. Check each action's label, Claude's draft and manual setup, and the entry for other apps. The helper is a program
    /// there, as the build puts it; the switch turned off, saved and read so by the helper; then Connect on Cursor, pressed
    /// through its own accessibility action, turns it on again, saved, and says to finish in Cursor, as the held link reads
    /// as opened. No menu is opened.
    private func aiApps(_ settings: NSWindow) async throws {
        let apps = runtime.aiApps
        func all() -> [AccessibilityNode] { read(accessibilityNodes(settings)) }
        func shows(_ texts: [String]) -> Bool { let nodes = all(); return texts.allSatisfy { UIRunCheckRules.shows(nodes, $0) } }
        func toggle(_ value: String) -> Bool { all().contains { $0.role == "AXCheckBox" && $0.label == S.mcpSwitch() && $0.value == value } }
        let names = apps.config.clients.map { aiAppName($0.id) }
        try await until("ai-apps") { shows([S.mcpHeading(), S.mcpReadOnlyScope(), S.mcpProvider(), S.mcpCodexHint(),
                                           S.mcpAntigravityList() + " " + S.mcpAntigravityHint(),
                                           S.mcpCopilotHint() + " " + S.mcpCopilotShell(), S.mcpVscodeHint(), S.mcpDraftHint(), S.mcpPluginHint(), S.mcpOtherHint()] + names) && apps.rows.count == names.count }
        try require(!apps.on && !runtime.appSettings.value.mcpServer && !apps.helperReads() && toggle("0"), "ai-apps-initial-off")
        try require(pressAccessibilityElement(settings, label: S.mcpSwitch()), "ai-apps-enable")
        try await until("ai-apps-on") { apps.on && runtime.appSettings.value.mcpServer && apps.helperReads() && toggle("1") }
        let controls = apps.config.clients.flatMap { row -> [String] in
            let name = aiAppName(row.id)
            if row.kind == .prompt { return [S.mcpCopyEntryLabel(name), S.mcpOpenDraftLabel(name), S.mcpCopyRequestLabel(name)] }
            if row.pluginManifest != nil { return [S.mcpCopyRequestLabel(name)] }
            if row.kind == .copy { return [S.mcpCopyEntryLabel(name)] }
            if row.kind == .terminal { return [S.mcpCopyEntryLabel(name), S.mcpCopyCommandLabel(name)] }
            if row.id == "vscode" { return [S.mcpCopyEntryLabel(name), S.mcpEditorProfileLabel(name)] }
            return [S.mcpConnectLabel(name), row.copiesAnEntry ? S.mcpCopyEntryLabel(name) : S.mcpCopyCommandLabel(name)]
        }
        try require(controls.allSatisfy { label in all().contains { $0.role == "AXButton" && $0.label == label } }, "ai-apps-labels")
        try require(!shows([S.mcpConnectLabel(S.mcpAppOther())]), "ai-apps-copy-only")
        try require(!shows([S.mcpConnectLabel(S.mcpAppAntigravity())]), "ai-apps-terminal-only")
        try require(pressAccessibilityElement(settings, label: S.mcpCopyEntryLabel(S.mcpAppAntigravity())), "ai-apps-antigravity-settings")
        try await until("ai-apps-antigravity-json") {
            apps.outcomes["antigravity"] == .copiedEntry && shows([S.mcpCopied() + ". " + S.mcpPasteAntigravity()])
        }
        try require(pressAccessibilityElement(settings, label: S.mcpCopyCommandLabel(S.mcpAppAntigravity())), "ai-apps-antigravity")
        try await until("ai-apps-antigravity-command") {
            apps.outcomes["antigravity"] == .copied && shows([S.mcpPasteTerminal() + " " + S.mcpCheckAntigravity()])
        }
        try require(pressAccessibilityElement(settings, label: S.mcpCopyCommandLabel(S.mcpAppCopilot())), "ai-apps-copilot")
        try await until("ai-apps-copilot-command") {
            apps.outcomes["copilot"] == .copied && shows([S.mcpPasteTerminal() + " " + S.mcpCheckCopilot()])
        }
        try require(pressAccessibilityElement(settings, label: S.mcpCopyEntryLabel(S.mcpAppOther())), "ai-apps-other")
        try await until("ai-apps-other-entry") { apps.outcomes["other-mcp"] == .copied && shows([S.mcpPasteOther()]) }
        try require(pressAccessibilityElement(settings, label: S.mcpCopyRequestLabel(S.mcpAppChatgpt())), "ai-apps-plugin")
        try await until("ai-apps-plugin-request") {
            apps.outcomes["chatgpt-desktop"] == .copied && shows([S.mcpPluginHint(), S.mcpPastePlugin()])
        }
        for client in apps.config.clients {
            guard let file = client.settingsFile else { continue }
            try require(pressAccessibilityElement(settings, label: S.mcpCopyEntryLabel(aiAppName(client.id))), "ai-apps-file-copy")
            try await until("ai-apps-file-help") {
                apps.outcomes[client.id] == .copied && shows([S.mcpPasteFileMac(), file]) && (client.id != "vscode" || shows([S.mcpCopilotHome()]))
            }
        }
        let claude = S.mcpAppClaudeDesktop()
        try require(pressAccessibilityElement(settings, label: S.mcpCopyEntryLabel(claude)), "ai-apps-claude-entry")
        try await until("ai-apps-claude-manual") { apps.outcomes["claude-desktop"] == .copiedEntry && shows([S.mcpManual()]) }
        try require(pressAccessibilityElement(settings, label: S.mcpOpenDraftLabel(claude)), "ai-apps-claude")
        try await until("ai-apps-claude-draft") { apps.outcomes["claude-desktop"] == .finishIn && shows([S.mcpSendIn(claude)]) }
        try require(pressAccessibilityElement(settings, label: S.mcpCopyRequestLabel(claude)), "ai-apps-claude-copy")
        try await until("ai-apps-claude-chat") { apps.outcomes["claude-desktop"] == .copied && shows([S.mcpCopied(), S.mcpPasteChat(claude), S.mcpCopyRequestLabel(claude)]) }
        try require(apps.helper == Bundle.main.executableURL?.deletingLastPathComponent().appending(path: apps.config.helper)
                    && FileManager.default.isExecutableFile(atPath: apps.helper.path), "ai-apps-helper")
        try require(pressAccessibilityElement(settings, label: S.mcpSwitch()), "ai-apps-switch")
        try await until("ai-apps-off") { !apps.on && apps.outcomes.isEmpty && !runtime.appSettings.value.mcpServer && !apps.helperReads() && toggle("0") && shows([S.mcpAccessOff(), S.mcpSetupEnablesAccess()]) }
        await frame(settings)
        try require(pressAccessibilityElement(settings, label: S.mcpConnectLabel(S.mcpAppCursor())), "ai-apps-connect")
        try await until("ai-apps-connected") {
            apps.on && runtime.appSettings.value.mcpServer && apps.outcomes["cursor"] == .finishIn && shows([S.mcpFinishIn(S.mcpAppCursor())]) && toggle("1")
        }
        try accessibilityTree(settings).write(to: report.appending(path: "settings-ai-apps-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(settings).write(to: report.appending(path: "settings-ai-apps.png"))
    }
    /// A setup step that fails: Home's one card says so with Try again, and Settings' Troubleshooting opens by itself and
    /// says the step below tells what to do. The model steps are claimed, so nothing downloads, and the two checks' ends
    /// are given here; the checks themselves also run, on the check's own folder, and their late ends change nothing.
    /// Settings opens as from the menu-bar menu, with the window closed: the menu's own `showSettings` with the app's own
    /// Settings action from a view's environment, as the menu's view has it. Delia must be the active app with Settings
    /// key, and go back to the menu bar when it closes. Its order against other apps is an owner check.
    private func failedStep() async throws {
        step = "failed-step"
        runtime.setup.modelStart = { _ in true }
        runtime.setup.start()
        ["os-version", "disk-space"].forEach { runtime.setup.modelEvent(.finished($0)) }
        runtime.setup.modelEvent(.failed("model-parakeet", S.setupFailModelDownload()))
        runtime.library.selection = .page(.home)
        try await until("home-card") {
            let all = nodes()
            return UIRunCheckRules.shows(all, S.homeProblemDownload()) && all.contains { $0.role == "AXButton" && $0.label == S.homeTryAgain() }
                && !UIRunCheckRules.shows(all, S.homeGettingReady())
        }
        if let w = window() { try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "home-card-tree.txt"), atomically: true, encoding: .utf8) }
        window()?.performClose(nil)
        try await until("menu-bar") { window() == nil && NSApp.activationPolicy() == .accessory }
        showSettings(try await settingsAction())
        try require(NSApp.activationPolicy() == .regular, "settings-regular")
        let settings = try await settingsOpened()
        // macOS grants activation for the user's own click on the menu-bar item; a check launch makes none, so whether Delia
        // comes in front of another app is the owner's check. Here Settings must be on screen, and key whenever Delia is active.
        try await until("settings-front") { settings.isVisible && (!NSApp.isActive || settings.isKeyWindow) }
        let texts = [S.settingsTroubleshootingFailed(), S.setupStepOsVersion(), S.setupStepDownloadSpeech(), S.setupFailModelDownload(), S.setupActionRetry()]
        try await until("troubleshooting-open") { let all = read(accessibilityNodes(settings)); return texts.allSatisfy { UIRunCheckRules.shows(all, $0) } }
        try await fits(settings)
        try await until("troubleshooting-scrolled") { troubleshootingShown(settings) }
        try windowImage(settings).write(to: report.appending(path: "troubleshooting.png"))
        try accessibilityTree(settings).write(to: report.appending(path: "troubleshooting-tree.txt"), atomically: true, encoding: .utf8)
        settings.performClose(nil)
        try await until("troubleshooting-close") { settingsWindow() == nil && NSApp.activationPolicy() == .accessory }
    }
    /// The app's own Settings action, read from a view's environment in a panel of its own, off screen, as the menu-bar
    /// menu's view reads it.
    private func settingsAction() async throws -> OpenSettingsAction {
        var action: OpenSettingsAction?
        let reader = NSPanel(contentRect: NSRect(x: -9000, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        reader.isReleasedWhenClosed = false
        reader.contentView = NSHostingView(rootView: SettingsActionReader { action = $0 })
        reader.orderFrontRegardless()
        defer { reader.close() }
        try await until("settings-action") { action != nil }
        guard let action else { throw UICheckFailure.step("settings-action") }
        return action
    }
    /// Waits for the Settings window.
    private func settingsOpened() async throws -> NSWindow {
        try await until("settings-window") { settingsWindow() != nil }
        guard let settings = settingsWindow() else { throw UICheckFailure.step("settings-window") }
        return settings
    }
    /// The Settings window on screen: the one visible window that is neither the main window nor the island.
    private func settingsWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0 !== window() && !($0 is IslandPanel) && $0.contentView != nil && $0.styleMask.contains(.titled) }
    }

    // MARK: The island

    private func island(_ last: String) async throws {
        // No capture runs, so the island reads no source; its card shows the line and its buttons.
        let island = runtime.island
        island.showRecording(RecordingSummary(noteID: last, startMs: nowMs() - 65_000, newestLine: "Synthetic live line"))
        // The island's own inputs, as its occlusion notification and tracking area send them; a locked screen
        // occludes every window, so the check gives them again until the card is open rather than wait for the
        // window server's word.
        try await until("island-card") { island.visibilityChanged(true); island.pointerInside(true); return island.hoverCardVisible }
        guard let panel = islandPanel() else { throw UICheckFailure.step("island-panel") }
        try await sprung(panel)
        let texts = [S.islandMascotRecording(), "Synthetic live line", S.recordStop(), S.recordPause(), S.islandOpen()]
        try await until("island-texts") { let all = read(accessibilityNodes(panel)); return texts.allSatisfy { UIRunCheckRules.shows(all, $0) } }
        try accessibilityTree(panel).write(to: report.appending(path: "island-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(panel).write(to: report.appending(path: "island.png"))
        island.pointerInside(false); island.hide()
        island.showReady(noteID: last)
        try await until("island-ready") {
            guard let panel = islandPanel() else { return false }
            let all = read(accessibilityNodes(panel))
            return UIRunCheckRules.shows(all, S.islandNotesReady()) && UIRunCheckRules.shows(all, S.islandMascotReady())
        }
        try await until("island-ready-card") { island.visibilityChanged(true); island.pointerInside(true); return island.hoverCardVisible }
        guard let ready = islandPanel() else { throw UICheckFailure.step("island-ready-panel") }
        try await sprung(ready)
        try await until("island-ready-texts") { UIRunCheckRules.shows(read(accessibilityNodes(ready)), S.islandOpen()) }
        try windowImage(ready).write(to: report.appending(path: "island-ready.png"))
        island.pointerInside(false); island.hide()
        // At rest after the welcome choice (recording R42), the island shows the peek with the mascot still in it,
        // nothing running until the pointer is over it, then the open island shows Record, the microphone and Open Delia,
        // never Settings. Record is not pressed. Only a screen with a notch has a resting island: with the lid closed, or
        // on a Mac without one, a stand-in.
        let screens = island.screens
        if chooseScreen(pointer: nil, screens: screens())?.notch == nil, let first = screens().first {
            let notch = CGRect(x: first.frame.midX - 100, y: first.frame.maxY - 32, width: 200, height: 32)
            island.screens = { [ScreenInfo(id: first.id, frame: first.frame, notch: notch, builtin: true)] }
        }
        island.keepAtRest(true)
        defer { island.keepAtRest(false); island.screens = screens }
        try require(island.phase == .rest && !island.scheduled && !island.hoverCardVisible, "island-rest")
        guard let peek = islandPanel() else { throw UICheckFailure.step("island-peek-panel") }
        try await until("island-peek") {
            let all = read(accessibilityNodes(peek))
            return all.contains { $0.role == "AXImage" && $0.label == S.appName() } && !UIRunCheckRules.shows(all, S.recordStart())
        }
        try require(!island.scheduled, "island-peek-idle")
        await frame(peek)
        try windowImage(peek).write(to: report.appending(path: "island-peek.png"))
        try await until("island-rest-card") { island.visibilityChanged(true); island.pointerInside(true); return island.hoverCardVisible }
        guard let rest = islandPanel() else { throw UICheckFailure.step("island-rest-panel") }
        try await sprung(rest)
        let restTexts = [S.recordStart(), S.captureSourceState(S.recordSourceMicrophone(), ""), S.trayOpen()]
        try await until("island-rest-texts") {
            let all = read(accessibilityNodes(rest))
            return restTexts.allSatisfy { UIRunCheckRules.shows(all, $0) } && all.contains { $0.role == "AXImage" && $0.label == S.appName() }
        }
        try require(!UIRunCheckRules.shows(read(accessibilityNodes(rest)), S.pageSettings()), "island-rest-no-settings")
        try accessibilityTree(rest).write(to: report.appending(path: "island-rest-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(rest).write(to: report.appending(path: "island-rest.png"))
        island.pointerInside(false)
        try require(!island.hoverCardVisible && !island.scheduled, "island-rest-idle")
        // A meeting's prompt from a synthetic offer (detection R4, R8): open on its own, without the pointer, the panel named
        // after it, Record and Not now buttons. Neither is pressed; the offer goes, and the island rests with nothing running.
        let offered = S.detectionPrompt("Zoom")
        island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 1)))
        try await until("island-prompt") { island.visibilityChanged(true); return island.prompt?.app == "Zoom" }
        guard let prompt = islandPanel() else { throw UICheckFailure.step("island-prompt-panel") }
        try await sprung(prompt)
        try await until("island-prompt-texts") {
            let all = read(accessibilityNodes(prompt))
            return UIRunCheckRules.shows(all, offered) && [S.recordStart(), S.detectionDismiss()].allSatisfy { label in
                all.contains { $0.role == "AXButton" && $0.label == label }
            }
        }
        try require(prompt.title == offered && island.form == .openPrompt, "island-prompt-named")
        try accessibilityTree(prompt).write(to: report.appending(path: "island-prompt-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(prompt).write(to: report.appending(path: "island-prompt.png"))
        island.endPrompt()
        try require(island.phase == .rest && !island.scheduled, "island-prompt-gone")
        // The line of a recording that stopped by itself (note R25): open on its own, its panel named after it, Open note and Not now
        // buttons. Neither is pressed; the line is taken away, and the island rests with nothing running.
        let call = StoppedCall(noteID: last, endMs: nowMs())
        guard let line = stopLine(.callEnded, endMs: call.endMs) else { throw UICheckFailure.step("island-stopped-line") }
        island.showStopped(call)
        try await until("island-stopped") { island.visibilityChanged(true); return island.prompt == .stopped(call) }
        guard let stopped = islandPanel() else { throw UICheckFailure.step("island-stopped-panel") }
        try await sprung(stopped)
        try await until("island-stopped-texts") {
            let all = read(accessibilityNodes(stopped))
            return UIRunCheckRules.shows(all, line) && [S.islandOpen(), S.detectionDismiss()].allSatisfy { label in
                all.contains { $0.role == "AXButton" && $0.label == label }
            }
        }
        try require(stopped.title == line && island.form == .openPrompt, "island-stopped-named")
        try accessibilityTree(stopped).write(to: report.appending(path: "island-stopped-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(stopped).write(to: report.appending(path: "island-stopped.png"))
        island.endPrompt()
        try require(island.phase == .rest && !island.scheduled, "island-stopped-gone")
    }

    /// The island's panel on screen; a dismissed one stays in the app's windows, empty, until it is released.
    private func islandPanel() -> NSWindow? { NSApp.windows.first { $0 is IslandPanel && $0.isVisible && $0.contentView != nil } }

    // MARK: Rename and Move to Trash

    /// Renames one synthetic note and moves another to the Trash through the rows' own accessibility actions, the title
    /// field's own editor, the menu's own action and the notice's own Undo, then reads the list (note R17, R18). A check
    /// launch's Trash is a folder in its own data folder (`checkTrash`), so the user's Trash is never touched.
    private func edit(count: Int) async throws {
        let renamed = String((count - 1) * 1000), trashed = String((count - 2) * 1000), store = runtime.recording.store
        let oldTitle = "Synthetic \(count - 1)", newTitle = "Synthetic renamed", gone = "Synthetic \(count - 2)"
        show() // the island's step leaves Delia in the menu bar, its window closed
        runtime.library.selection = .page(.notes)
        try await until("edit-list") { UIRunCheckRules.shows(nodes(), oldTitle) && UIRunCheckRules.shows(nodes(), gone) }
        guard let w = window() else { throw UICheckFailure.step("edit-window") }
        try require(performAccessibilityAction(w, label: oldTitle, action: S.noteRename()), "rename-action")
        // The title's field editor, not My notes', and the page has started its edit: before that, a click away saves nothing.
        try await until("rename-focus") {
            runtime.library.selected?.header.id == renamed && (w.firstResponder as? NSTextView)?.isFieldEditor == true && runtime.ui.openEdits["title"] != nil
        }
        // While the title has the cursor, the menu's Move to Trash is off and has no ⌘⌫, so the key stays with the text.
        // Each menu is brought up to date as AppKit does before it opens or matches a key: its delegate's update, then validation.
        func trashItem() -> NSMenuItem? {
            for menu in [NSApp.mainMenu].compactMap({ $0 }) + menuItems(NSApp.mainMenu).compactMap(\.submenu) { menu.delegate?.menuNeedsUpdate?(menu) }
            NSApp.mainMenu?.update()
            return menuItems(NSApp.mainMenu).first { $0.title == S.noteTrash() }
        }
        try await until("trash-menu-typing") { trashItem().map { !$0.isEnabled && $0.keyEquivalent.isEmpty } ?? false }
        // The title field's own editor takes the new title through its text input, as the keyboard's typing does; no
        // event is posted.
        guard let editor = w.firstResponder as? NSTextView, editor.isFieldEditor else { throw UICheckFailure.step("rename-editor") }
        editor.selectAll(nil); editor.insertText(newTitle, replacementRange: NSRange(location: NSNotFound, length: 0))
        await frame()
        w.makeFirstResponder(nil) // clicking away saves
        try await until("rename-saved") { runtime.library.rows.first { $0.id == renamed }?.header.title == newTitle && w.title == newTitle }
        try require(try await store.load(renamed).header.title == newTitle, "rename-stored")
        // Without a cursor in text the item is on, with ⌘⌫, and choosing it asks nothing: the note leaves the list at once and
        // the notice at the window's foot says so, with Undo, which the Edit menu's ⌘Z is too; nothing moves meanwhile.
        try await until("trash-menu-on") { trashItem().map { $0.isEnabled && $0.keyEquivalent == "\u{8}" } ?? false }
        guard let item = trashItem(), let menu = item.menu else { throw UICheckFailure.step("trash-menu-item") }
        menu.performActionForItem(at: menu.index(of: item))
        try await until("trash-notice") {
            UIRunCheckRules.shows(nodes(), S.notesNoticeTrashedMac()) && runtime.library.selection != .note(renamed)
                && !runtime.library.rows.contains { $0.id == renamed }
        }
        try await until("trash-undo-key") {
            currentMenuItems().contains { $0.title == S.notesNoticeUndoMenuMac() && $0.isEnabled && $0.keyEquivalent == "z" && $0.keyEquivalentModifierMask == .command }
        }
        try windowImage(w).write(to: report.appending(path: "trash-notice.png"))
        // The notice's own Undo puts the note back, and the page back on it.
        try require(pressAccessibilityElement(w, label: S.notesNoticeUndo(), after: S.notesNoticeTrashedMac()), "trash-undo")
        try await until("trash-undone") {
            runtime.library.pending.notes.isEmpty && runtime.library.selection == .note(renamed) && runtime.library.rows.contains { $0.id == renamed }
                && !UIRunCheckRules.shows(nodes(), S.notesNoticeTrashedMac())
        }
        try require(FileManager.default.fileExists(atPath: try store.folder(renamed).appending(path: "note.json").path), "trash-undo-kept")
        runtime.library.selection = .page(.notes)
        // The list itself, drawn again: only it shows the other note's title.
        try await until("rename-list") { let all = nodes(); return UIRunCheckRules.shows(all, gone) && UIRunCheckRules.shows(all, newTitle) && !UIRunCheckRules.shows(all, oldTitle) }
        // The row's own Move to Trash; the notice ends by itself and moves the folder.
        try require(performAccessibilityAction(w, label: gone, action: S.noteTrash()), "trash-action")
        let folder = try store.folder(trashed)
        try await until("trash-waits") {
            runtime.library.pending.notes == [trashed] && !UIRunCheckRules.shows(nodes(), gone) && FileManager.default.fileExists(atPath: folder.path)
        }
        try await until("trash-gone") { !FileManager.default.fileExists(atPath: folder.path) && runtime.library.pending.notes.isEmpty }
        try await until("trash-list") {
            let all = nodes(); return !UIRunCheckRules.shows(all, gone) && UIRunCheckRules.shows(all, newTitle) && !UIRunCheckRules.shows(all, S.notesNoticeTrashedMac())
        }
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "edit-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(w).write(to: report.appending(path: "edit.png"))
        let remaining = runtime.library.rows.map(\.id)
        try require(remaining.count == count + 3 && !remaining.contains(trashed) && runtime.library.trashProblem == nil
                    && runtime.library.groups.flatMap(\.ids) == remaining, "trash-rows")
        // The check's own Trash, in its data folder, holds the whole note; the user's Trash is never touched.
        let bin = folder.deletingLastPathComponent().deletingLastPathComponent().appending(path: "check-trash/\(trashed)/note.json")
        try require((try? NoteCodec.decode(Data(contentsOf: bin)))?.header.title == gone, "trash-folder")
    }

    // MARK: Find in the transcript

    /// Note R26 on the renamed note: Edit ▸ Find…, chosen through the menu's own action, opens the bar over the transcript
    /// with the cursor in its field; the field's own editor takes “line 7” through its text input, as the keyboard's typing
    /// does, and the counter says 1 of 11 (lines 7 and 70 to 79), never finding the speaker's name; Next, pressed through its own
    /// accessibility action, and Find Next, chosen through the menu's own action, go on; Close, pressed through its own action,
    /// takes the bar and its marks away. No key or mouse event is sent.
    private func find(count: Int) async throws {
        let id = String((count - 1) * 1000), query = "line 7", find = runtime.ui.find
        show()
        await runtime.library.select(id)
        try await until("find-note") { model.noteID == id && !model.lines.isEmpty }
        guard let w = window() else { throw UICheckFailure.step("find-window") }
        func item(_ title: String) -> NSMenuItem? { currentMenuItems().first { $0.title == title } }
        func choose(_ title: String) throws {
            guard let found = item(title), found.isEnabled, let menu = found.menu else { throw UICheckFailure.step("find-menu " + title) }
            menu.performActionForItem(at: menu.index(of: found))
        }
        func field() -> Bool { nodes().contains { $0.role == "AXTextField" && $0.label == S.noteFind() } }
        try await until("find-item") { item(S.noteFindMac()).map { $0.isEnabled && $0.keyEquivalent == "f" } ?? false }
        try choose(S.noteFindMac())
        try await until("find-open") { find.open && field() && (w.firstResponder as? NSTextView)?.isFieldEditor == true }
        guard let editor = w.firstResponder as? NSTextView, editor.isFieldEditor else { throw UICheckFailure.step("find-editor") }
        editor.insertText(query, replacementRange: NSRange(location: NSNotFound, length: 0))
        try await until("find-count") { UIRunCheckRules.shows(nodes(), S.noteFindCount("1", "11")) && find.marks.count == 11 }
        try require(pressAccessibilityElement(w, label: S.noteFindNext()), "find-next")
        try await until("find-next-count") { UIRunCheckRules.shows(nodes(), S.noteFindCount("2", "11")) }
        try await until("find-next-item") { item(S.noteFindNextMac()).map { $0.isEnabled && $0.keyEquivalent == "g" } ?? false }
        try choose(S.noteFindNextMac())
        try await until("find-next-menu") { UIRunCheckRules.shows(nodes(), S.noteFindCount("3", "11")) && w.firstResponder === editor }
        await frame()
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "find-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(w).write(to: report.appending(path: "find.png"))
        try require(pressAccessibilityElement(w, label: S.noteFindClose()), "find-close")
        try await until("find-closed") { !find.open && find.marks.isEmpty && !field() }
        // The page kept the place the find left it at; the steps after it read the note from its first line.
        let first = model.lines[0]
        viewport.restore(.anchor(lineID: first.id, offset: 0), lines: model.lines)
        try await until("find-top") { nodes().contains { $0.label.hasPrefix(clockText(first.startMs) + ",") } }
    }

    // MARK: Highlights

    /// The renamed note's first line is highlighted through its row's own VoiceOver action, once the note's marks are read:
    /// Highlights under the transcript lists it, `marks.json` holds it by its id and start, and the action taken again takes it
    /// off (marks R2, R3).
    private func highlight(count: Int) async throws {
        let id = String((count - 1) * 1000), store = runtime.recording.store
        show()
        await runtime.library.select(id)
        try await until("highlight-note") { runtime.marks.starred(id) != nil && model.noteID == id && !model.lines.isEmpty }
        let line = model.lines[0], label = clockText(line.startMs)
        guard let w = window() else { throw UICheckFailure.step("highlight-window") }
        try await until("highlight-row") { nodes().contains { $0.label.hasPrefix(label + ",") } }
        try require(performAccessibilityAction(w, label: label, action: S.notesHighlight()), "highlight-action")
        try await until("highlight-list") {
            runtime.marks.starred(id) == [line.markTarget: Mark(line: line.id, startMs: line.startMs, comment: nil)]
                && UIRunCheckRules.shows(nodes(), S.notesHighlights())
        }
        try require(try await store.marks(id, limits: runtime.markLimits) == .marks([Mark(line: line.id, startMs: line.startMs, comment: nil)]),
                    "highlight-stored")
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "highlight-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(w).write(to: report.appending(path: "highlight.png"))
        try require(performAccessibilityAction(w, label: label, action: S.notesUnhighlight()), "unhighlight-action")
        try await until("unhighlight") { runtime.marks.starred(id) == [:] && !UIRunCheckRules.shows(nodes(), S.notesHighlights()) }
    }

    // MARK: People

    /// The renamed note's People (people R3): the heading and Add person once its file is read; a name set into the field
    /// through its own editor and committed through the editor's own Return shows as a capsule and is in `meeting.json`;
    /// Remove's own press takes it away; a name one character too long is refused, saying so. No key or mouse event is sent.
    private func people(count: Int) async throws {
        let id = String((count - 1) * 1000), people = runtime.people, name = "Ana Ruiz", limits = people.limits
        show()
        await runtime.library.select(id)
        guard let w = window() else { throw UICheckFailure.step("people-window") }
        try await until("people-shown") {
            let all = nodes()
            return people.people(id) == [] && UIRunCheckRules.shows(all, S.peopleHeading()) && all.contains { $0.role == "AXTextField" && $0.label == S.peopleAdd() }
        }
        func submit(_ text: String) async throws {
            try require(typeIntoField(w, label: S.peopleAdd(), text), "people-type")
            guard let editor = w.firstResponder as? NSTextView, editor.isFieldEditor else { throw UICheckFailure.step("people-editor") }
            await frame()
            editor.insertNewline(nil) // the field's own Return, as the key gives it; no event is posted
        }
        try await submit(name)
        try await until("people-added") { people.people(id) == [name] && nodes().contains { $0.label == S.peopleRemove(name) } }
        try require(runtime.recording.store.readMeeting(id, limits: limits) == .file(MeetingFile(attendees: [name])), "people-stored")
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "note-people-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(w).write(to: report.appending(path: "note-people.png"))
        try require(pressAccessibilityElement(w, label: S.peopleRemove(name)), "people-remove")
        try await until("people-removed") { people.people(id) == [] && !nodes().contains { $0.label == S.peopleRemove(name) } }
        try require(runtime.recording.store.readMeeting(id, limits: limits) == .file(MeetingFile()), "people-removed-stored")
        try await submit(String(repeating: "n", count: limits.maxNameChars + 1))
        try await until("people-too-long") { UIRunCheckRules.shows(nodes(), S.peopleErrorTooLong(String(limits.maxNameChars))) && people.people(id) == [] }
        w.makeFirstResponder(nil)
    }

    // MARK: Summary

    /// Summary under My notes, against the stand-in model (summary R2, R14 to R18, R21 to R23): the renamed note, given a kept
    /// recording of silence so its page has the player as most notes do, with Write summary, its answer on screen, a task
    /// ticked through its own checkbox, with the line that Write again replaces it, Spanish chosen as the language, which the
    /// follow-ups then name, Write a task list, Write a follow-up email
    /// with Open in Mail, each Copy labelled with what it takes, a time that shows its line, and Suggest speaker names, whose
    /// name for Person 2 a click on its line gives; then the newest note with
    /// Apple Intelligence turned off, whose run waits, saying so, with the card of that state and Cancel. Every
    /// own text passes the plain-words rule; the answers, of two sentences each, are external. Drawn in light and dark.
    /// Nothing is sent or heard, and no link is opened.
    private func summary(count: Int) async throws {
        let id = String((count - 1) * 1000), waiting = String(count * 1000), store = runtime.recording.store
        guard let model = runtime.engines.model as? FakeTextModel else { throw UICheckFailure.step("summary-fake-model") }
        runtime.player.start = { _ in } // nothing is heard
        let kept = try await store.update(id) {
            $0.header.recorded = [.microphone]
            // A second speaker with the name Delia gave it, from the line at 0:01, so Suggest speaker names is offered (R23).
            $0.body.speakers.append(NoteSpeaker(id: "p2", name: automaticSpeakerName("p2"), color: 1, isMe: false)); $0.body.lines[2].speaker = "p2"
        }
        try (wavHeader(4 * sampleRate) + Data(count: 8 * sampleRate)).write(to: store.folder(id).appending(path: CaptureSource.microphone.file))
        runtime.library.noteChanged(kept)
        show()
        runtime.library.selection = .page(.home) // the note is read again as it opens, with its recording kept
        await runtime.library.select(id)
        try await until("summary-player") { runtime.player.noteID == id && runtime.player.player != nil }
        try await until("summary-shown") { let all = nodes(); return [S.summaryHeadingMac(), S.summaryWriteMac(), S.summaryStaysMac()].allSatisfy { UIRunCheckRules.shows(all, $0) } }
        guard let w = window() else { throw UICheckFailure.step("summary-window") }
        try require(pressAccessibilityElement(w, label: S.summaryWriteMac()), "summary-write")
        try await until("summary-written") { UIRunCheckRules.shows(nodes(), S.summaryRewrite()) && UIRunCheckRules.shows(nodes(), "We ship on Friday. Anna books the venue.") }
        // The card's lazy stack releases earlier answers when the next one scrolls into view.
        // Check each Copy on its own answer and use the same return action as a reader.
        func copyShown(_ label: String) -> Bool {
            nodes().filter { $0.role == "AXButton" && $0.label == label }.count == 1
        }
        func backToActions(_ kind: String) async throws {
            let saves = runtime.summaries.saved[id], count = model.requests.count
            try require(pressAccessibilityElement(w, label: S.summaryReturnControls(followUpAction(kind))), "summary-return-\(kind)")
            try await until("summary-controls-\(kind)") {
                let all = nodes()
                return [S.summaryFollowUpActionsMac(), S.summaryFollowUpEmailMac(), S.summarySpeakers()].allSatisfy { label in
                    all.contains { $0.role == "AXButton" && $0.label == label }
                }
            }
            try require(runtime.summaries.saved[id] == saves && model.requests.count == count, "summary-return-no-write-\(kind)")
        }
        try await until("summary-copy-label") { copyShown(S.summaryCopySummaryMac()) }
        func file() async -> SummaryFile? { if case .file(let file)? = try? await store.summary(id) { file } else { nil } }
        try require(await file()?.summary?.text.contains("- [ ] Book the venue") == true, "summary-saved")
        let task = "Book the venue (0:01)" // the box's label: the task's whole text, its time too
        try require(pressAccessibilityElement(w, label: task), "summary-tick")
        try await until("summary-ticked") { runtime.summaries.saved[id] == 2 && nodes().first { $0.role == "AXCheckBox" && $0.label == task }?.value == "1" }
        try await until("summary-ticks-line") { UIRunCheckRules.shows(nodes(), S.summaryRewriteTicksMac()) }
        try require(await file()?.summary?.text.contains("- [x] Book the venue") == true, "summary-tick-saved")
        // A time is a link in its text, and to VoiceOver the text's action, as here.
        try require(performAccessibilityAction(w, label: task, action: S.summaryTimeShow(clockText(1000))), "summary-time")
        try await until("summary-time-shown") { runtime.ui.shownLine?.note == id && runtime.ui.showTranscript && viewport.noteID == id }
        // The language beside the template, chosen as its pop-up's choice sets it, names the follow-ups' (R2): the stand-in still
        // knows each by its instructions.
        runtime.ui.pickedLanguages[id] = "es"
        try await until("summary-language") {
            nodes().contains { $0.role == "AXPopUpButton" && $0.label == S.summaryLanguage() && $0.value == S.settingsLanguageSpanish() }
        }
        try require(pressAccessibilityElement(w, label: S.summaryFollowUpActionsMac()), "summary-actions")
        try await until("summary-actions-written") {
            runtime.noteSummary.revealing[id] == nil && UIRunCheckRules.shows(nodes(), "Two tasks came up. Both are due this week.") &&
                copyShown(S.summaryCopyActions())
        }
        let prompt = runtime.engines.config.prompt, actions = prompt.followUps.first { $0.id == "actions" }
        try require(model.requests.last?.system == actions.map { prompt.forFollowUp($0.id).systemText($0.instructions, language: "Spanish") },
                    "summary-actions-language")
        try await backToActions("actions")
        try require(pressAccessibilityElement(w, label: S.summaryFollowUpEmailMac()), "summary-email")
        try await until("summary-email-written") {
            runtime.noteSummary.revealing[id] == nil && UIRunCheckRules.shows(nodes(), S.summaryOpenMailMac()) &&
                copyShown(S.summaryCopyEmail())
        }
        try await backToActions("email")
        // Suggest speaker names: its answer saved, and its name beside Person 2's first line, there as the line's VoiceOver
        // action, which gives it. The App tests also pin the line under the follow-ups.
        let asked = runtime.summaries.saved[id, default: 0], suggest = S.noteSpeakerSuggest("Ana Ruiz", automaticSpeakerName("p2"))
        try require(pressAccessibilityElement(w, label: S.summarySpeakers()), "summary-speakers")
        try await until("summary-speakers-saved") { runtime.summaries.saved[id, default: 0] > asked && runtime.summaries.running[id] == nil }
        try require(await file()?.followUps["speakers"] != nil, "summary-speakers-answer")
        func suggested() -> Bool {
            var found = false
            _ = accessibilityNodes(w, stop: { node, object in
                found = node.label.hasPrefix(clockText(ms(2)) + ",")
                    && (object.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction])?.contains { $0.name == suggest } == true
                return found
            })
            return found
        }
        try await until("summary-speakers-suggested") { suggested() }
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "summary-tree.txt"), atomically: true, encoding: .utf8)
        try await images(w, "summary")
        try require(performAccessibilityAction(w, label: clockText(ms(2)), action: suggest), "summary-speakers-name")
        try await until("summary-speakers-named") {
            runtime.transcription.transcript.speakers.contains { $0.id == "p2" && $0.name == "Ana Ruiz" } && !UIRunCheckRules.shows(nodes(), S.summarySpeakers())
        }
        // Apple Intelligence turned off: the run waits, with the card of that state and Cancel, and writes nothing.
        model.set(.off)
        await runtime.library.select(waiting)
        try await until("summary-off-note") { UIRunCheckRules.shows(nodes(), S.summaryWriteMac()) }
        try require(pressAccessibilityElement(w, label: S.summaryWriteMac()), "summary-off-write")
        try await until("summary-off-card") {
            let all = nodes()
            return [S.summaryAppleOff(), S.summaryAppleOpenSettings(), S.summaryWaitingMac(), S.summaryCancel()].allSatisfy { UIRunCheckRules.shows(all, $0) }
        }
        try await images(w, "summary-off")
        try require(pressAccessibilityElement(w, label: S.summaryCancel()), "summary-off-cancel")
        try await until("summary-off-cancelled") { runtime.summaries.running[waiting] == nil && !UIRunCheckRules.shows(nodes(), S.summaryAppleOff()) }
        model.set(.ready)
        try require(await runtime.recording.store.summary(waiting) == .file(SummaryFile()), "summary-off-nothing")
    }
    /// The window drawn in light and in dark, then in the system's appearance again.
    private func images(_ w: NSWindow, _ name: String) async throws {
        for (scheme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            await frame(w); await frame(w)
            try windowImage(w).write(to: report.appending(path: "\(name)-\(scheme).png"))
        }
        NSApp.appearance = nil
    }

    // MARK: Ask

    /// Ask about your calls on Home, then Ask about this call on the renamed note's page, against the stand-in model (ask R3,
    /// R4, R6 to R8): with nothing typed, the line names Apple Intelligence, how many calls go and which; a question set into the
    /// field through its own editor and Ask pressed through its own action shows the answer, on Home with its source and not the
    /// calls under it, about one call with the calls it was asked with, and Copy; the model got that question with exactly the
    /// calls the line named, on Home asking for its sources, and a server nothing; the source, through its text's own action,
    /// opens its call at its moment. Every own text passes the plain-words rule.
    private func ask(count: Int) async throws {
        guard let model = runtime.engines.model as? FakeTextModel else { throw UICheckFailure.step("ask-fake-model") }
        let ask = runtime.ask
        runtime.engines.send = { [self] _, _, _, _, _ in await MainActor.run { askSends += 1 }; return .failure(.network) }
        func shows(_ texts: String...) -> Bool { let all = nodes(); return texts.allSatisfy { UIRunCheckRules.shows(all, $0) } }
        /// The question typed into the field labelled `placeholder`, Ask pressed once the plan of that question is read, and
        /// the answer shown: what the model got is that plan's text, and the image shows the field and the answer.
        func asked(_ w: NSWindow, _ scope: AskScope, _ placeholder: String, _ name: String) async throws -> AskPlan {
            let question = "When do we ship?", before = model.requests.count
            try require(typeIntoField(w, label: placeholder, question), name + "-type")
            try await until(name + "-planned") { ask.plans[scope]?.user.hasPrefix(ask.config.labels.question + ": " + question) == true }
            let plan = try planned(scope, name)
            await frame(w) // Ask acts on the plan the page was drawn with, so the line read is drawn first
            try require(pressAccessibilityElement(w, label: S.askButton()), name + "-press")
            let from = S.askFrom(plan.titles.joined(separator: ", "))
            try await until(name + "-answered") {
                guard let answer = ask.answers[scope] else { return false }
                // An answer's rows are drawn lazily, so the row may show only once the page scrolls to it, below.
                return scope == .calls ? answer.cites && shows(S.askCopy()) && !shows(from) : shows(S.askCopy(), from)
            }
            let system = scope == .calls ? ask.config.sourcesSystem : ask.config.system
            try require(model.requests.count == before + 1 && model.requests.last?.system == system && model.requests.last?.user == plan.user,
                        name + "-request")
            try require(askSends == 0, name + "-sent-nothing")
            w.makeFirstResponder(nil)
            try require(pressAccessibilityElement(w, label: S.askShowAnswer()), name + "-show")
            try await until(name + "-visible") {
                guard let answer = ask.answers[scope], answer.question == question else { return false }
                return shows(answer.text, S.askReturnQuestion())
            }
            await frame(w)
            try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: name == "ask" ? "home-ask-tree.txt" : "note-ask-tree.txt"), atomically: true, encoding: .utf8)
            try windowImage(w).write(to: report.appending(path: name == "ask" ? "home-ask.png" : "note-ask.png"))
            return plan
        }
        /// The plan the page shows for `scope`: Apple Intelligence's, with calls to go.
        func planned(_ scope: AskScope, _ name: String) throws -> AskPlan {
            guard let plan = ask.plans[scope], plan.blocked == nil, plan.target == .onThisMac, !plan.ids.isEmpty else { throw UICheckFailure.step(name + "-plan") }
            return plan
        }
        show()
        runtime.library.selection = .page(.home)
        guard let w = window() else { throw UICheckFailure.step("ask-window") }
        try await until("ask") { ask.plans[.calls] != nil && shows(S.askHeading()) }
        let plan = try planned(.calls, "ask")
        try await until("ask-line") {
            shows(S.askStaysMac(String(plan.ids.count)), askNames(plan)) && (plan.left == 0 || shows(S.askLeftMac(String(plan.left))))
        }
        let named = try await asked(w, .calls, S.askPlaceholder(), "ask")
        // The source of the stand-in's answer, “… (0:01) [1].”, through its text's own action, as VoiceOver's Actions menu runs it.
        guard let answer = ask.answers[.calls] else { throw UICheckFailure.step("ask-source-answer") }
        let source = AskSource(call: 1, time: "0:01", ms: 1000)
        let action = askSourceName(source, title: named.titles[0], start: named.starts[0])
        try await until("ask-source") { performAccessibilityAction(w, label: answer.text, action: action) } // once its row is drawn
        try await until("ask-source-shown") { runtime.library.selection == .note(named.ids[0]) && runtime.ui.shownLine?.note == named.ids[0] }
        // The renamed note's Ask about this call, opened through its own press.
        let id = String((count - 1) * 1000)
        await runtime.library.select(id)
        try await until("ask-call-note") { shows(S.askCallHeading()) }
        try require(pressAccessibilityElement(w, label: S.askCallHeading()), "ask-call-open")
        try await until("ask-call") { runtime.library.askOpen == id && ask.plans[.call(id)] != nil && shows(S.askCallStaysMac()) }
        _ = try planned(.call(id), "ask-call")
        _ = try await asked(w, .call(id), S.askCallPlaceholder(), "ask-call")
        try require(pressAccessibilityElement(w, label: S.askCallHeading()), "ask-call-close")
        try await until("ask-call-closed") { runtime.library.askOpen == nil && ask.answers[.call(id)] == nil }
    }

    // MARK: On this Mac

    /// On this Mac (summary R12, R28 to R30) over the check launch's stand-in, which downloads nothing and starts no program: the
    /// Mac made one that lists it and nothing chosen, as a fresh settings file has it, Settings › Summaries has it first and
    /// selected with no click, says nothing is sent and that its download waits for setup's speech downloads, still to come since
    /// the failed step; those ended, it starts by itself, and Settings says how far it is, at the stand-in's fixed share, with its
    /// bar; a note's Write summary waits with how far and Cancel; Home says it in its getting-ready line, and Ask there in place of
    /// its field; a call says the download waits and a clicked run waits for its end; the
    /// file landed says it can write, with Remove, and Ask names this Mac; Remove chooses Apple Intelligence again.
    private func onThisMac() async throws {
        step = "on-this-mac"
        let engines = runtime.engines, local = runtime.onThisMac, runner = runtime.summaries
        guard let held = runtime.heldOnThisMac, let model = engines.local?.model as? FakeTextModel, model.engine == SummaryEngines.delia else {
            throw UICheckFailure.step("on-this-mac-stand-in")
        }
        try require(!engines.list.contains { $0.id == SummaryEngines.delia }, "on-this-mac-unlisted")
        try await runtime.appSettings.update { $0.summaryEngine = nil }
        local.listed = true
        try require(engines.list.first?.id == SummaryEngines.delia && engines.chosen.id == SummaryEngines.delia, "on-this-mac-first")
        await local.load() // as a launch does
        showSettings(try await settingsAction())
        let settings = try await settingsOpened()
        func shows(_ w: NSWindow, _ texts: String...) -> Bool { let all = read(accessibilityNodes(w, outlineEnds: outlineEnds)); return texts.allSatisfy { UIRunCheckRules.shows(all, $0) } }
        try await until("on-this-mac-waiting") {
            shows(settings, S.summaryEngineDeliaMac(), S.summaryOnThisMacMac(), S.summaryLocalWaitingMac(SetupController.gigabytesText(local.size)))
        }
        try require(!held.steps.contains("watch") && !held.steps.contains("download"), "on-this-mac-held") // earlier steps' calls are told too
        try require(scrollToAccessibilityElement(settings, label: S.summaryEngineMac()), "on-this-mac-waiting-scroll")
        await frame(settings)
        try windowImage(settings).write(to: report.appending(path: "settings-on-this-mac-waiting.png"))
        // Setup's speech downloads end, then its other automatic steps: the download starts with no click.
        runtime.setup.retry("model-parakeet")
        for id in ["model-parakeet", "model-diarizer", "load-parakeet", "load-diarizer"] { runtime.setup.modelEvent(.finished(id)) }
        let size = local.size, done = Int64(Double(size) * held.share)
        let downloading = S.summaryLocalDownloadingMac(SetupController.gigabytesText(done), SetupController.gigabytesText(size))
        try await until("on-this-mac-chosen") {
            held.downloading && shows(settings, S.summaryEngineDeliaMac(), S.summaryOnThisMacMac(), downloading, S.summaryLocalRemove())
                && read(accessibilityNodes(settings)).contains { $0.role == "AXProgressIndicator" }
        }
        try require(!shows(settings, S.summaryCheckNamedLocalMac()), "on-this-mac-no-test-yet")
        try require(scrollToAccessibilityElement(settings, label: S.summaryEngineMac()), "on-this-mac-scroll")
        await frame(settings)
        try windowImage(settings).write(to: report.appending(path: "settings-on-this-mac.png"))
        // A note's Write summary waits while the file downloads, saying how far, with Cancel.
        let id = String(config.uiNotes * 1000)
        show()
        await runtime.library.select(id)
        guard let w = window() else { throw UICheckFailure.step("on-this-mac-window") }
        try await until("on-this-mac-note") { UIRunCheckRules.shows(nodes(), S.summaryWriteMac()) }
        try require(pressAccessibilityElement(w, label: S.summaryWriteMac()), "on-this-mac-write")
        let preparing = S.summaryLocalPreparingMac(String(done * 100 / size))
        try await until("on-this-mac-preparing") { UIRunCheckRules.shows(nodes(), preparing) && UIRunCheckRules.shows(nodes(), S.summaryCancel()) }
        try await images(w, "note-on-this-mac")
        // Home says how far in its getting-ready line, once "Ready" has faded, and Ask shows Settings' sentence in place of its
        // field and Ask.
        runtime.ui.readyFaded = true
        runtime.library.selection = .page(.home)
        try await until("on-this-mac-ask-waits") {
            let all = nodes()
            return UIRunCheckRules.shows(all, preparing) && UIRunCheckRules.shows(all, downloading) && !all.contains { $0.role == "AXTextField" && $0.label == S.askPlaceholder() }
        }
        try windowImage(w).write(to: report.appending(path: "home-ask-on-this-mac-waits.png"))
        // A call: the download waits for its end, and the clicked run for the call's.
        let detection = runtime.detection
        detection.follow(true)
        runtime.checkMicrophone?.tell?([detection.rules.apps[0].processes[0]])
        try await until("on-this-mac-call") {
            runtime.transcription.callOn && local.call && !held.downloading && shows(settings, S.summaryLocalCallMac(SetupController.gigabytesText(size)))
        }
        await runtime.library.select(id)
        try await until("on-this-mac-call-wait") {
            runner.running[id]?.phase == .waiting(.call) && UIRunCheckRules.shows(nodes(), S.summaryLocalCallWaitMac())
        }
        try await images(w, "note-on-this-mac-call")
        detection.follow(false)
        try await until("on-this-mac-call-ended") { !runtime.transcription.callOn && runtime.island.prompt == nil && held.downloading }
        // The file lands: the clicked run writes, Settings says it can write, with Remove, and Ask names this Mac.
        held.land()
        try await until("on-this-mac-written") { runner.running[id] == nil && model.requests.count == 1 && UIRunCheckRules.shows(nodes(), S.summaryRewrite()) }
        try await until("on-this-mac-ready") {
            shows(settings, S.summaryLocalReadyMac(SetupController.gigabytesText(size)), S.summaryLocalRemove(), S.summaryCheckNamedLocalMac())
        }
        _ = scrollToAccessibilityElement(settings, label: S.summaryEngineMac())
        // Test, through its own press, names this Mac as the place Delia writes.
        try require(pressAccessibilityElement(settings, label: S.summaryCheckNamedLocalMac(), after: S.summarySettingsHeadingMac()), "on-this-mac-test")
        try await until("on-this-mac-tested") { shows(settings, S.summaryCheckOkLocalMac()) }
        await frame(settings)
        try windowImage(settings).write(to: report.appending(path: "settings-on-this-mac-ready.png"))
        runtime.library.selection = .page(.home)
        try await until("on-this-mac-ask") {
            guard let plan = runtime.ask.plans[.calls], plan.blocked == nil, plan.target == .local else { return false }
            return UIRunCheckRules.shows(nodes(), S.askOnThisMacMac(String(plan.ids.count)))
        }
        try windowImage(w).write(to: report.appending(path: "home-ask-on-this-mac.png"))
        // Remove, through its own press: the file goes, the program ends, and Apple Intelligence is chosen.
        await frame(settings)
        try require(pressAccessibilityElement(settings, label: S.summaryLocalRemove(), after: S.summarySettingsHeadingMac()), "on-this-mac-remove")
        try await until("on-this-mac-removed") {
            engines.chosen.id == SummaryEngines.apple && !local.inPlace && held.steps.suffix(3) == ["stop", "remove", "open"] && shows(settings, S.summaryAppleStays())
        }
        settings.performClose(nil)
        try await until("on-this-mac-close") { settingsWindow() == nil }
        local.listed = false
    }

    // MARK: Search

    /// A search set on Notes narrows the list and shows in the toolbar's field; closing the window lets the kept text go,
    /// and the window opened again, as the menu bar's Open Delia opens it, shows the same field, value and all, and the
    /// same list, and searches again; Clear brings every note back (search R1, R2).
    private func search() async throws {
        let query = "renamed", found = "Synthetic renamed", other = "Synthetic warnings"
        show()
        runtime.library.selection = .page(.notes)
        runtime.search.query = query // as the field's own typing sets it
        func field() -> Bool { nodes().contains { $0.value == query && ["AXTextField", "AXSearchField"].contains($0.role) } }
        try await until("search-list") { let all = nodes(); return UIRunCheckRules.shows(all, found) && !UIRunCheckRules.shows(all, other) && field() }
        try await until("search-kept") { runtime.search.cachedBytes > 0 }
        window()?.performClose(nil)
        try await until("search-close") { window() == nil }
        try require(runtime.search.cachedBytes == 0, "search-released")
        show()
        try await until("search-reopen") { let all = nodes(); return UIRunCheckRules.shows(all, found) && !UIRunCheckRules.shows(all, other) && field() }
        try await until("search-again") { runtime.search.cachedBytes > 0 } // the window's return searched again
        if let w = window() { try windowImage(w).write(to: report.appending(path: "search.png")) }
        runtime.search.clear()
        try await until("search-clear") { runtime.search.matches == nil && UIRunCheckRules.shows(nodes(), other) }
        if let w = window() {
            // The accessibility read also laid out the last rows, far below the clip at scale.
            // Finish that pass before asking AppKit for a different width.
            await frame(w)
            try await sized(w, "notes")
        }
        // The person filter (search R2): the renamed note's person, in the list read as the filter opens and picked as the
        // picker's selection sets it, with no menu opened, narrows the list to that note.
        guard let id = runtime.library.rows.first(where: { $0.header.title == found })?.id else { throw UICheckFailure.step("search-person-note") }
        try require(await runtime.people.add(id, "Ana Ruiz").value, "search-person-saved")
        runtime.search.filterShown = true // as the filter opening does
        try await until("search-people") { runtime.search.people == ["Ana Ruiz"] }
        runtime.search.person = "Ana Ruiz"
        try await until("search-person") {
            let all = nodes()
            return runtime.search.matches == [id] && UIRunCheckRules.shows(all, found) && !UIRunCheckRules.shows(all, other)
                && all.contains { $0.label == S.notesSearchFilterMac() }
        }
        runtime.search.filterShown = false
        runtime.search.clear()
        try await until("search-person-clear") { runtime.search.matches == nil && UIRunCheckRules.shows(nodes(), other) }
    }

    // MARK: The sidebar's search and collections

    /// The sidebar's field and collections (search R3, collections R5, shortcuts R7), with no event posted: the window opens
    /// with the cursor out of the field and ⌘K's own menu item puts it there; words typed through the field's own editor list
    /// the notes they find, the title's first though a newer note holds them in its My notes, and with a question word first,
    /// Ask about this after them; the editor's own Down, Up and Return reach it and open Home's Ask with the words, nothing sent;
    /// a note pressed through its own action opens; ⌘K from Home with the sidebar hidden shows it and selects the words kept;
    /// Escape empties the field and leaves it; and a collection shows how many notes it holds, 0 too, with Add collection.
    private func sidebarSearch() async throws {
        let store = runtime.recording.store, search = runtime.search, ui = runtime.ui, ask = runtime.ask
        let title = "Synthetic warnings", other = "Synthetic failed", question = "how warnings"
        guard let model = runtime.engines.model as? FakeTextModel else { throw UICheckFailure.step("sidebar-search-fake-model") }
        // Both words in both notes, as R1 asks of a match, the title's word in the oldest note's title alone.
        runtime.library.noteChanged(try await store.update("1") { $0.body.myNotes = "how warnings show" })
        runtime.library.noteChanged(try await store.update("2") { $0.body.myNotes = "how warnings follow up" })
        window()?.performClose(nil) // Ask's answers go with the window
        try await until("sidebar-search-close") { window() == nil }
        show()
        runtime.library.selection = .page(.notes)
        guard let w = window() else { throw UICheckFailure.step("sidebar-search-window") }
        try await until("sidebar-search-field") { ui.sidebarField?.window === w }
        await frame(w)
        try require(ui.sidebarField?.currentEditor() == nil && !search.sidebarFocused, "sidebar-search-no-cursor")
        /// Search or ask's own menu item performed, as its key ⌘K would.
        func searchKey() throws {
            guard let item = menuItems(NSApp.mainMenu).first(where: { $0.title == S.searchSidebar() }), let menu = item.menu else {
                throw UICheckFailure.step("sidebar-search-menu-item")
            }
            menu.performActionForItem(at: menu.index(of: item))
        }
        /// The field shows: in the window, not hidden and not squeezed out by a hidden sidebar.
        func fieldShown() -> Bool { ui.sidebarField.map { $0.window === w && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.width > 20 } ?? false }
        try searchKey()
        try await until("sidebar-search-key") { ui.sidebarField?.currentEditor() != nil && search.sidebarFocused }
        let requests = model.requests.count
        func rows() -> [String] { nodes().filter { $0.identifier == "external.sidebar-note" || $0.label == S.searchAsk() }.map(\.label) }
        func editor() throws -> NSTextView {
            guard let editor = w.firstResponder as? NSTextView, editor.isFieldEditor, editor.delegate === ui.sidebarField else {
                throw UICheckFailure.step("sidebar-search-editor")
            }
            return editor
        }
        try require(typeIntoField(w, label: S.searchSidebar(), question), "sidebar-search-type")
        try await until("sidebar-search-list") { rows() == [title, other, S.searchAsk()] }
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "sidebar-search-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(w).write(to: report.appending(path: "sidebar-search.png"))
        // Down past the end comes round to the first, and Up from it to Ask about this, which Return opens.
        let keys = [#selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveDown(_:)),
                    #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertNewline(_:))]
        for key in keys { try editor().doCommand(by: key) }
        try await until("sidebar-search-ask") {
            runtime.library.selection == .page(.home) && !search.sidebarOpen
                && nodes().contains { $0.role == "AXTextField" && $0.label == S.askPlaceholder() && $0.value == question }
        }
        try require(ask.asking == nil && ask.answers[.calls] == nil && model.requests.count == requests && askSends == 0, "sidebar-search-sent-nothing")
        try require(typeIntoField(w, label: S.searchSidebar(), "warnings"), "sidebar-search-retype")
        try await until("sidebar-search-notes") { rows() == [title, other] }
        try require(pressAccessibilityElement(w, label: other), "sidebar-search-press")
        try await until("sidebar-search-open") { runtime.library.selection == .note("2") && !search.sidebarOpen }
        // ⌘K from Home with the sidebar hidden and the words kept: the sidebar shows, and the field takes the cursor, its words selected.
        runtime.library.selection = .page(.home)
        ui.sidebarColumns = .detailOnly
        try await until("sidebar-search-hidden") { !fieldShown() }
        try searchKey()
        try await until("sidebar-search-shown") {
            ui.sidebarColumns == .all && fieldShown() && ui.sidebarField?.currentEditor()?.selectedRange == NSRange(location: 0, length: ("warnings" as NSString).length)
        }
        try await until("sidebar-search-again") { rows() == [title, other] }
        try editor().doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await until("sidebar-search-escape") { search.sidebarQuery.isEmpty && !search.sidebarFocused && ui.sidebarField?.currentEditor() == nil }
        // A collection with the warnings note: its row says how many of the listed notes it holds.
        let collections = runtime.collections, name = "Synthetic team"
        try require(await collections.change(.add(name: name)).value, "sidebar-collection-add")
        guard let id = collections.list.first(where: { $0.name == name })?.id else { throw UICheckFailure.step("sidebar-collection") }
        try await until("sidebar-collection-empty") { read(accessibilityNodes(w, outlineEnds: outlineEnds)).contains { $0.label == S.settingsCollectionsItem(name, "0") && $0.value == "0" } }
        try require(await collections.change(.move(note: "1", collection: id)).value, "sidebar-collection-move")
        runtime.library.selection = .page(.home)
        try await until("sidebar-collection-count") {
            let all = read(accessibilityNodes(w, outlineEnds: outlineEnds))
            return all.contains { $0.label == S.settingsCollectionsItem(name, "1") && $0.value == "1" } && UIRunCheckRules.shows(all, S.settingsCollectionsAdd())
        }
        try windowImage(w).write(to: report.appending(path: "sidebar-collections.png"))
        try require(await collections.change(.delete(id: id)).value, "sidebar-collection-delete")
    }

    // MARK: The calendar

    /// Home's meetings and Settings › Calendar over the stand-in calendar (calendar R9 to R11), with no real event and no
    /// sound: macOS's dialog, which the stand-in answers at once, then four meetings by the real clock: one under way with a
    /// link and two people and one later today, which Home lists with Now and Video call on the first and each its Record,
    /// held while the feed shows a recording, and one all-day and one of another person's, which it never shows. Record is
    /// never pressed: this launch keeps the real recording controller. A note's People show the meeting's people once
    /// `NotePeople.take` brings it, and its file holds the event. Settings shows the allowed line, then, refused, its one line
    /// and Open System Settings, whose press reaches the link seam a check launch holds, which opens nothing.
    private func calendar(count: Int) async throws {
        step = "calendar"
        guard let fake = runtime.calendar.source as? FakeCalendarSource else { throw UICheckFailure.step("calendar-fake") }
        let now = nowMs(), dayEnd = localDayEnd(now), later = now + min(3_600_000, (dayEnd - now) / 2)
        let me = RawAttendee(name: "Me", address: "mailto:me@example.com", isUser: true, isRoom: false, declined: false)
        func person(_ name: String) -> RawAttendee {
            RawAttendee(name: name, address: "mailto:\(name.lowercased().replacingOccurrences(of: " ", with: "."))@example.com", isUser: false, isRoom: false, declined: false)
        }
        func meeting(_ id: String, _ title: String, _ start: Int64, _ end: Int64, url: String? = nil, allDay: Bool = false,
                     organizer: RawAttendee? = nil, attendees: [RawAttendee] = []) -> RawEvent {
            RawEvent(identifier: id, title: title, startMs: start, endMs: end, allDay: allDay, cancelled: false, url: url, location: nil, notes: nil,
                     organizer: organizer, attendees: attendees)
        }
        let (sync, plan) = ("Synthetic sync", "Synthetic planning")
        fake.set(events: [meeting("sync", sync, now - 600_000, now + 1_200_000, url: "https://meet.google.com/abc-defg-hij",
                                  attendees: [me, person("Marta Gil"), person("Leo Park")]),
                          meeting("plan", plan, later, later + 60_000),
                          meeting("holiday", "Synthetic holiday", now - 3_600_000, now + 3_600_000, allDay: true),
                          meeting("theirs", "Synthetic one to one", now - 600_000, now + 1_200_000, organizer: person("Ana Ruiz"),
                                  attendees: [person("Ana Ruiz"), person("Bob Lee")])])
        await runtime.calendar.askNow() // macOS's dialog, which the stand-in answers at once
        show()
        runtime.library.selection = .page(.home)
        guard let w = window() else { throw UICheckFailure.step("calendar-window") }
        func texts() -> [String] { nodes().map { $0.label.isEmpty ? $0.value : $0.label } }
        func enabled(_ label: String) -> Bool? {
            var found: Bool?
            _ = accessibilityNodes(w, stop: { node, object in
                guard node.role == "AXButton", node.label == label else { return false }
                found = object.value(forKey: "accessibilityEnabled") as? Bool; return true
            })
            return found
        }
        try await until("calendar-home") {
            let shown = texts()
            return [S.calendarMeetings(), sync, plan, "Marta Gil, Leo Park"].allSatisfy(shown.contains)
                && shown.filter { $0 == S.calendarMeetingNow() }.count == 1 && shown.filter { $0 == S.calendarMeetingCall() }.count == 1
        }
        try require(!texts().contains("Synthetic holiday") && !texts().contains("Synthetic one to one"), "calendar-left-out")
        try require(texts().firstIndex(of: sync)! < texts().firstIndex(of: plan)!, "calendar-order")
        let records = [S.calendarMeetingRecord(sync), S.calendarMeetingRecord(plan)]
        try await until("calendar-record") { records.allSatisfy { enabled($0) == true } }
        // A recording as the feed shows it, with no capture: each Record is held.
        guard var live = runtime.library.rows.first?.header else { throw UICheckFailure.step("calendar-live-note") }
        live.status = .recording
        runtime.feed.noteChanged(StoredNote(header: live), starts: true)
        try await until("calendar-record-held") { records.allSatisfy { enabled($0) == false } }
        runtime.feed.ended()
        try await until("calendar-record-free") { records.allSatisfy { enabled($0) == true } }
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "home-meetings-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(w).write(to: report.appending(path: "home-meetings.png"))
        try await sized(w, "home")
        // The meeting a recording took, brought to a note of the check folder: its People show the meeting's people.
        let id = String(count * 1000), taken = try runtime.calendar.events.first { $0.title == sync } ?? { throw UICheckFailure.step("calendar-event") }()
        await runtime.people.take(id, event: taken).value
        guard case .file(let file) = runtime.recording.store.readMeeting(id, limits: runtime.people.limits),
              file.attendees == ["Marta Gil", "Leo Park"], file.event == MeetingEvent(id: taken.id, startMs: taken.startMs, endMs: taken.endMs) else {
            throw UICheckFailure.step("calendar-meeting-file")
        }
        await runtime.library.select(id)
        try await until("calendar-people") { let shown = texts(); return shown.contains("Marta Gil") && shown.contains("Leo Park") }
        // Settings › Calendar: allowed, then refused while Delia stays as it is, with its one button.
        runtime.library.selection = .page(.home)
        try require(pressAccessibilityElement(w, label: S.pageSettings()), "calendar-settings-press")
        let settings = try await settingsOpened()
        func shows(_ text: String) -> Bool { UIRunCheckRules.shows(read(accessibilityNodes(settings)), text) }
        try await until("calendar-settings") { shows(S.calendarHeading()) && shows(S.calendarAllowedMac()) }
        fake.set(permission: .refused); fake.change()
        try await until("calendar-refused") {
            shows(S.calendarRefusedMac()) && !shows(S.calendarAllowedMac()) && !runtime.calendar.allowed && runtime.calendar.events.isEmpty
        }
        let buttons = read(accessibilityNodes(settings)).filter { $0.role == "AXButton" && $0.label == S.captureOpenSettings() }
        try require(buttons.count == 1 && !runtime.calendar.armed, "calendar-refused-button")
        var opened: [URL] = []
        runtime.noteSummary.openLink = { opened.append($0) }
        defer { runtime.noteSummary.openLink = { _ in } }
        try require(pressAccessibilityElement(settings, label: S.captureOpenSettings()), "calendar-open-settings")
        try await until("calendar-open-settings-seam") { opened.map(\.absoluteString) == [runtime.calendar.mac.settingsUrl] }
        try require(runtime.noteSummary.holdsOutside, "calendar-opens-nothing")
        try accessibilityTree(settings).write(to: report.appending(path: "settings-calendar-tree.txt"), atomically: true, encoding: .utf8)
        // Settings opens scrolled to Troubleshooting, whose step failed earlier, so the image is the section itself, as Settings
        // draws it, in a window of its own, off screen.
        let section = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 480, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        section.isReleasedWhenClosed = false
        section.contentView = NSHostingView(rootView: Form { CalendarSection(runtime: runtime) }.formStyle(.grouped).frame(width: 480))
        section.orderFrontRegardless()
        await frame(section); await frame(section)
        try windowImage(section).write(to: report.appending(path: "settings-calendar.png"))
        section.close()
        settings.performClose(nil)
        try await until("calendar-settings-close") { settingsWindow() == nil }
        try await until("calendar-home-none") { !UIRunCheckRules.shows(nodes(), S.calendarMeetings()) }
    }

    // MARK: The heads-up

    /// The island's heads-up over the stand-in calendar (calendar R12), with no real event and no sound: the calendar allowed
    /// again through Settings' ask, which the stand-in answers at once, with a meeting starting `headsUpMinutes` from now less a second and one under way with a person, which the brief
    /// reads; the island shows “Starting soon” with the title, Record and Not now, named after it and announced once. Not now,
    /// through its own action, hides it, and it does not come back at the next read. Record is never pressed.
    private func headsUp() async throws {
        step = "heads-up"
        guard let fake = runtime.calendar.source as? FakeCalendarSource else { throw UICheckFailure.step("heads-up-fake") }
        let island = runtime.island, title = "Synthetic standup", offered = S.calendarHeadsUp(title)
        let now = nowMs(), soon = now + Int64(runtime.calendar.config.headsUpMinutes) * 60_000 - 1000
        let me = RawAttendee(name: "Me", address: "mailto:me@example.com", isUser: true, isRoom: false, declined: false)
        let noor = RawAttendee(name: "Noor Haddad", address: "mailto:noor.haddad@example.com", isUser: false, isRoom: false, declined: false)
        let announce = island.announce
        var announced: [String] = []
        island.announce = { announced.append($0); announce($0) }
        defer { island.announce = announce }
        fake.set(events: [RawEvent(identifier: "standup", title: title, startMs: soon, endMs: soon + 900_000, allDay: false, cancelled: false, url: nil,
                                   location: nil, notes: nil, organizer: nil, attendees: []),
                          RawEvent(identifier: "review", title: "Synthetic review", startMs: now - 300_000, endMs: now + 1_500_000, allDay: false,
                                   cancelled: false, url: nil, location: nil, notes: "Pricing page", organizer: nil, attendees: [me, noor])])
        // Refused at the calendar step, the watch follows only Delia becoming active; macOS's status taken back to not asked, the
        // dialog Settings asks for answers at once, as the stand-in does.
        fake.set(permission: .notAsked)
        await runtime.calendar.askNow()
        try await until("heads-up-offered") { island.visibilityChanged(true); return island.prompt?.text == offered }
        guard let panel = islandPanel() else { throw UICheckFailure.step("heads-up-panel") }
        try await sprung(panel)
        try await until("heads-up-texts") {
            let all = read(accessibilityNodes(panel))
            return all.contains { $0.identifier == "external.heads-up" && ($0.value == offered || $0.label == offered) }
                && [S.recordStart(), S.detectionDismiss()].allSatisfy { label in all.contains { $0.role == "AXButton" && $0.label == label } }
        }
        try require(panel.title == offered && island.form == .openPrompt && announced == [offered], "heads-up-named")
        try accessibilityTree(panel).write(to: report.appending(path: "island-heads-up-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(panel).write(to: report.appending(path: "island-heads-up.png"))
        try require(pressAccessibilityElement(panel, label: S.detectionDismiss()), "heads-up-not-now")
        try await until("heads-up-gone") { island.prompt == nil && runtime.calendar.headsUp == nil }
        let listed = runtime.calendar.listedMs
        fake.change()
        try await until("heads-up-read") { runtime.calendar.listedMs > listed }
        try require(island.prompt == nil && runtime.calendar.headsUp == nil && announced == [offered], "heads-up-not-again")
    }

    // MARK: The brief

    /// The brief on Home's meeting under way (ask R5), against the stand-in model: the check folder's oldest ready call gets a
    /// person the meeting has; Brief, through its own action, opens the row under the meeting, whose line names one earlier call
    /// and Apple Intelligence; Send, through its own action, shows the answer with Copy; the model's one request holds the
    /// meeting's title and person and that call, and the held send saw nothing. Close, through its own action, lets it go.
    private func brief() async throws {
        step = "brief"
        guard let model = runtime.engines.model as? FakeTextModel else { throw UICheckFailure.step("brief-fake-model") }
        let ask = runtime.ask, review = "Synthetic review", person = "Noor Haddad", call = "1" // “Synthetic warnings”, ready
        guard let meeting = runtime.calendar.events.first(where: { $0.title == review }) else { throw UICheckFailure.step("brief-meeting") }
        let scope = AskScope.brief(meeting.id)
        try require(await runtime.people.add(call, person).value, "brief-person")
        show()
        runtime.library.selection = .page(.home)
        guard let w = window() else { throw UICheckFailure.step("brief-window") }
        func shows(_ texts: String...) -> Bool { let all = nodes(); return texts.allSatisfy { UIRunCheckRules.shows(all, $0) } }
        try await until("brief-button") { nodes().contains { $0.role == "AXButton" && $0.label == S.briefLabel(review) } }
        try require(pressAccessibilityElement(w, label: S.briefLabel(review)), "brief-open")
        try await until("brief-line") {
            guard let plan = ask.plans[scope], plan.ids == [call] else { return false }
            return shows(S.briefStaysMac("1"), askNames(plan), S.briefSend(), S.briefClose())
        }
        guard let plan = ask.plans[scope], plan.target == .onThisMac else { throw UICheckFailure.step("brief-plan") }
        let before = model.requests.count
        try require(pressAccessibilityElement(w, label: S.briefSend()), "brief-send")
        try await until("brief-answered") { ask.answers[scope] != nil && shows(S.askCopy()) }
        let request = model.requests.last?.user ?? ""
        try require(model.requests.count == before + 1 && request == plan.user && request.contains(review) && request.contains(person)
                    && request.contains("Synthetic warnings") && askSends == 0, "brief-request")
        await frame(w)
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "home-brief-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(w).write(to: report.appending(path: "home-brief.png"))
        try require(pressAccessibilityElement(w, label: S.briefClose()), "brief-close")
        try await until("brief-closed") { ask.answers[scope] == nil && ask.plans[scope] == nil && !shows(S.briefSend()) }
    }

    // MARK: The Meetings page

    /// The Meetings page over the stand-in calendar (calendar R16), with no real event, the calendar allowed as the brief left
    /// it: five meetings by the real clock, one in two days with a person, one under way, one three days ago, one five days ago
    /// and another person's, which the page never shows. The window comes back on screen as the watch hears it, and the page
    /// reads its days; the meeting of three days ago is brought to the newest synthetic note, as a recording's meeting file
    /// takes it. The page must list the four under their days' headers, latest first, Brief named with its title on the two
    /// that have not ended, Record only on the one under way, one Open note on the recorded one, whose press opens its note,
    /// and none on the others; VoiceOver reads each row with its time, its title and, for the recorded one, Recorded. The
    /// window coming back reads once more. As this month, it must have each day, today's with the meeting under way. Taken back to not asked, it says the meetings show once Delia may read the calendar,
    /// with Show my meetings, and asks nothing by itself; Show my meetings asks the stand-in, which answers at once, and the
    /// meetings come back. Refused, it says so with Open System Settings, whose press reaches the link seam, which opens
    /// nothing. Record is never pressed.
    private func meetings(count: Int) async throws {
        step = "meetings"
        guard let fake = runtime.calendar.source as? FakeCalendarSource else { throw UICheckFailure.step("meetings-fake") }
        // The newest synthetic note, ready and listed, as the calendar step's; the oldest went to the Trash at the trash step.
        let calendar = runtime.calendar, now = nowMs(), day: Int64 = 86_400_000, note = String(count * 1000)
        let me = RawAttendee(name: "Me", address: "mailto:me@example.com", isUser: true, isRoom: false, declined: false)
        let noor = RawAttendee(name: "Noor Haddad", address: "mailto:noor.haddad@example.com", isUser: false, isRoom: false, declined: false)
        func meeting(_ id: String, _ title: String, _ start: Int64, organizer: RawAttendee? = nil, attendees: [RawAttendee] = []) -> RawEvent {
            RawEvent(identifier: id, title: title, startMs: start, endMs: start + 1_800_000, allDay: false, cancelled: false, url: nil, location: nil,
                     notes: nil, organizer: organizer, attendees: attendees)
        }
        let (coming, current, recorded, missed) = ("Synthetic roadmap", "Synthetic daily", "Synthetic retro", "Synthetic interview")
        let starts = [now + 2 * day, now - 600_000, now - 3 * day, now - 5 * day]
        fake.set(events: [meeting("roadmap", coming, starts[0], attendees: [me, noor]), meeting("daily", current, starts[1]),
                          meeting("retro", recorded, starts[2]), meeting("interview", missed, starts[3]),
                          meeting("theirs", "Synthetic one to one", now - day, organizer: noor, attendees: [noor])])
        fake.change() // as macOS tells a change, so Home's list, whose meetings have Record on the page, reads them too
        // The watch hears the window as it is again at the step's end.
        defer { calendar.windowOnScreen = runtime.ui.windowOnScreen }
        show()
        runtime.library.selection = .page(.meetings)
        guard let w = window() else { throw UICheckFailure.step("meetings-window") }
        func pageReads() -> Int { fake.reads.filter { $0.fromMs < now - day }.count }
        func texts() -> [String] { nodes().map { $0.label.isEmpty ? $0.value : $0.label } }
        func buttons() -> [String] { nodes().filter { $0.role == "AXButton" }.map(\.label) }
        calendar.windowOnScreen = false; calendar.windowOnScreen = true
        try await until("meetings-read") { calendar.pageShown && calendar.pageEvents.contains { $0.title == recorded } }
        guard let retro = calendar.pageEvents.first(where: { $0.title == recorded }) else { throw UICheckFailure.step("meetings-event") }
        await runtime.people.take(note, event: retro).value
        try await until("meetings-list") {
            [coming, current, recorded, missed, "Noor Haddad"].allSatisfy(texts().contains) && buttons().contains(S.islandOpen())
                && buttons().contains(S.calendarMeetingRecord(current))
        }
        try require(!texts().contains("Synthetic one to one"), "meetings-left-out")
        let order = [coming, current, recorded, missed].compactMap { texts().firstIndex(of: $0) }
        try require(order.count == 4 && order == order.sorted(), "meetings-order")
        let headers = starts.map { dayShown(localDay(Date(timeIntervalSince1970: Double($0) / 1000)), now: .now) }
        try require(headers.allSatisfy(texts().contains), "meetings-days")
        let open = [S.briefLabel(coming), S.briefLabel(current), S.calendarMeetingRecord(current)]
        let past = [S.calendarMeetingRecord(coming), S.briefLabel(recorded), S.calendarMeetingRecord(recorded), S.briefLabel(missed),
                    S.calendarMeetingRecord(missed)]
        try require(open.allSatisfy(buttons().contains) && !buttons().contains(where: past.contains)
                    && buttons().filter { $0 == S.islandOpen() }.count == 1, "meetings-buttons")
        let rows = nodes().filter { $0.identifier == "external.meeting-row" }.map(\.label)
        try require(rows.count == 4 && rows.contains(meetingRowLabel(retro, recorded: true))
                    && rows.filter { $0.hasSuffix(", " + S.meetingsRecorded()) }.count == 1, "meetings-voiceover")
        await frame(w)
        try accessibilityTree(w, outlineEnds: outlineEnds).write(to: report.appending(path: "meetings-tree.txt"), atomically: true, encoding: .utf8)
        try windowImage(w).write(to: report.appending(path: "meetings.png"))
        let reads = pageReads()
        calendar.windowOnScreen = false; calendar.windowOnScreen = true // the window comes back
        try await until("meetings-reread") { pageReads() == reads + 1 }
        try await sized(w, "meetings", wide: true)
        // This month by day (calendar R16), then the list again.
        let month = MeetingMonth(day: localDay(.now))
        calendar.pageMonth = month
        // From here the window is told on screen again at each wait: covered by another window, or on a locked screen, it says it is
        // off screen as it changes size, and then the page reads nothing.
        func seen(_ name: String, _ condition: () -> Bool) async throws { try await until(name) { calendar.windowOnScreen = true; return condition() } }
        try await seen("meetings-month") {
            let days = nodes().filter { $0.identifier == "external.meeting-day" }.map(\.label)
            return days.count == month?.days(firstDay: 1).days.count && days.contains { $0.contains(S.notesDayToday()) && $0.contains(current) }
                && buttons().contains(S.calendarMeetingRecord(current))
        }
        await frame(w)
        try windowImage(w).write(to: report.appending(path: "meetings-month.png"))
        calendar.pageMonth = nil
        try await seen("meetings-list-again") { !nodes().contains { $0.identifier == "external.meeting-day" } && texts().contains(coming) && buttons().contains(S.islandOpen()) }
        try require(pressAccessibilityElement(w, label: S.islandOpen()), "meetings-open-note")
        try await seen("meetings-note") { runtime.library.selection == .note(note) && !calendar.pageShown }
        // Not asked, then refused: one sentence with its one button, which only a click presses.
        runtime.library.selection = .page(.meetings)
        let asks = fake.asks
        fake.set(permission: .notAsked); fake.change()
        try await seen("meetings-not-asked") {
            !calendar.allowed && texts().contains(S.meetingsNotAsked()) && buttons().contains(S.calendarShowMac()) && !texts().contains(coming)
        }
        try require(fake.asks == asks, "meetings-asks-nothing")
        try require(pressAccessibilityElement(w, label: S.calendarShowMac()), "meetings-show")
        try await seen("meetings-allowed") { fake.asks == asks + 1 && calendar.allowed }
        // The watch hears the window on screen again, as the step began: with the screen locked, the window's own occlusion can
        // have told it otherwise meanwhile, and the page never reads while hidden.
        calendar.windowOnScreen = false; calendar.windowOnScreen = true
        try await seen("meetings-back") { texts().contains(coming) }
        fake.set(permission: .refused); fake.change()
        try await seen("meetings-refused") { texts().contains(S.calendarRefusedMac()) && buttons().contains(S.captureOpenSettings()) }
        var opened: [URL] = []
        runtime.noteSummary.openLink = { opened.append($0) }
        defer { runtime.noteSummary.openLink = { _ in } }
        try require(pressAccessibilityElement(w, label: S.captureOpenSettings()), "meetings-open-settings")
        try await seen("meetings-open-settings-seam") { opened.map(\.absoluteString) == [calendar.mac.settingsUrl] }
    }

    // MARK: The ready notification

    /// Recording R44, through the check launch's stand-in, which asks macOS nothing and shows nothing: the notes listed ready at
    /// launch posted none, and a synthetic note completed as a run does, saved processing, then ready, each published, posts one,
    /// "Notes ready" over its title under its id, after one ask. No recording is made here, as no check launch records; the App
    /// tests hold Record's start for that.
    private func notification() async throws {
        step = "notification"
        guard let notifier = runtime.ready.notifier as? HeldNotifier else { throw UICheckFailure.step("notification-stand-in") }
        try require(notifier.posts.isEmpty && notifier.asks == 0, "notification-none-at-launch")
        let store = runtime.recording.store
        let note = try await store.create(startMs: nowMs(), title: "Synthetic ready", startLocal: UIRunCheckRules.sampleStart(now: .now, calendar: .current),
                                          status: .processing)
        runtime.transcription.noteSaved(note)
        runtime.transcription.noteSaved(try await store.update(note.header.id) { $0.header.status = .ready })
        try await until("notification-posted") { !notifier.posts.isEmpty }
        try require(notifier.posts == [ReadyPost(id: note.header.id, title: S.islandNotesReady(), body: "Synthetic ready")] && notifier.asks == 1,
                    "notification")
    }

    // MARK: The automatic summary and title

    /// R24 to R27, last, so no step before it sees an automatic run: the queue begun, and a synthetic run's completion done as
    /// a run does it, the transcription's own hook right before the ready save, then the note's publication. A note published
    /// ready with no hook call is never summarised; one with it is summarised and named "Friday release" with no click; with
    /// the switch turned off through its own control in Settings nothing is, also when Apple Intelligence turns off and ready
    /// again; turned on again, a note made while the model is off waits and is written once it is ready. Settings with the
    /// switch and its sentence, and with a pause's lines, are drawn and read for plain words. Then the queue stops.
    private func auto() async throws {
        step = "auto"
        let auto = runtime.auto, engines = runtime.engines, store = runtime.recording.store, work = runtime.settingsWork
        guard let model = engines.model as? FakeTextModel else { throw UICheckFailure.step("auto-fake-model") }
        model.set(.ready)
        work.run { await engines.choose("apple") }
        await work.settle()
        auto.begin()
        defer { auto.stop() }
        var made = 0
        /// A note as Stop leaves it, then a run's end: the hook when `hook`, the ready save, the publication.
        func completed(hook: Bool) async throws -> String {
            made += 1
            let startMs = nowMs()
            var note = try await store.create(startMs: startMs, title: "Synthetic call \(made)",
                                              startLocal: UIRunCheckRules.sampleStart(now: .now, calendar: .current), status: .processing, ownTitle: true)
            note.header.recorded = [.microphone]; note.header.endMs = startMs + ms(3)
            note.body.speakers = [NoteSpeaker(id: "me", name: "Synthetic", color: 0, isMe: true)]; note.body.lines = lines(3)
            note = try await store.save(note)
            runtime.transcription.noteSaved(note)
            if hook { await runtime.transcription.coordinator.beforeReady(note.header.id) }
            runtime.transcription.noteSaved(try await store.update(note.header.id) { $0.header.status = .ready })
            return note.header.id
        }
        func title(_ id: String) -> String? { runtime.library.rows.first { $0.id == id }?.header.title }
        let unasked = try await completed(hook: false), named = try await completed(hook: true)
        try require(!auto.waiting.contains(unasked) && auto.current != unasked, "auto-no-ticket")
        try await until("auto-named") { runtime.summaries.saved[named] == 1 && title(named) == "Friday release" && auto.current == nil }
        try require(runtime.summaries.saved[unasked] == nil && title(unasked) == "Synthetic call 1", "auto-no-ticket-nothing")
        showSettings(try await settingsAction())
        let settings = try await settingsOpened()
        func all() -> [AccessibilityNode] { read(accessibilityNodes(settings)) }
        func switched(_ on: Bool) -> Bool { all().contains { $0.role == "AXCheckBox" && $0.label == S.summaryAutoMac() && $0.value == (on ? "1" : "0") } }
        try await until("auto-settings") { switched(true) && UIRunCheckRules.shows(all(), S.summaryAutoChoiceMac()) && UIRunCheckRules.shows(all(), S.summaryAppleStays()) }
        try windowImage(settings).write(to: report.appending(path: "settings-auto.png"))
        try accessibilityTree(settings).write(to: report.appending(path: "settings-auto-tree.txt"), atomically: true, encoding: .utf8)
        try require(pressAccessibilityElement(settings, label: S.summaryAutoMac()), "auto-switch-off")
        try await until("auto-off") { !engines.auto(engines.chosen) && work.isEmpty && switched(false) }
        let off = try await completed(hook: true)
        try require(auto.waiting.isEmpty && auto.current == nil, "auto-off-dropped")
        model.set(.off); model.set(.ready)
        try require(auto.waiting.isEmpty && auto.current == nil && runtime.summaries.saved[off] == nil, "auto-off-stays-off")
        try require(pressAccessibilityElement(settings, label: S.summaryAutoMac()), "auto-switch-on")
        try await until("auto-on") { engines.auto(engines.chosen) && work.isEmpty && switched(true) }
        model.set(.off)
        let waits = try await completed(hook: true)
        try await until("auto-waits") { auto.waiting == [waits] && auto.current == nil }
        model.set(.ready)
        try await until("auto-written") { runtime.summaries.saved[waits] == 1 && title(waits) == "Friday release" && auto.current == nil }
        try require(runtime.summaries.saved[off] == nil && title(off) == "Synthetic call 3", "auto-off-never")
        // A pause, said under the switch: a Mac that cannot run Apple Intelligence.
        model.set(.unsupportedMac)
        _ = try await completed(hook: true)
        try await until("auto-paused") { auto.paused != nil && UIRunCheckRules.shows(all(), S.summaryAutoPausedMac()) && UIRunCheckRules.shows(all(), S.summaryAppleUnsupportedMac()) }
        try windowImage(settings).write(to: report.appending(path: "settings-auto-paused.png"))
        try accessibilityTree(settings).write(to: report.appending(path: "settings-auto-paused-tree.txt"), atomically: true, encoding: .utf8)
        model.set(.ready)
        settings.performClose(nil)
        try await until("auto-settings-close") { settingsWindow() == nil }
    }

    // MARK: The app's menu

    /// The app's commands are in the menu bar with their keys (Mac design 6), read from the app's own menu.
    private func menu() throws {
        step = "menu"
        let all = currentMenuItems()
        let lines = all.map { $0.title + (($0.keyEquivalent.isEmpty) ? "" : " ⌘" + $0.keyEquivalent) + ($0.isEnabled ? "" : " (disabled)") }
        try (lines.joined(separator: "\n") + "\n").write(to: report.appending(path: "menu.txt"), atomically: true, encoding: .utf8)
        let commands: [(String, String, NSEvent.ModifierFlags)] = [(S.noteNew(), "n", [.command]), (S.recordStart(), "r", [.command]),
            (S.noteExport(), "e", [.command]), (S.noteTrash(), "\u{8}", [.command]), (S.noteTranscriptShow(), "t", [.command, .option]),
            (S.noteFindMac(), "f", [.command]), (S.noteFindNextMac(), "g", [.command]), (S.noteFindPreviousMac(), "g", [.command, .shift]),
            (S.searchSidebar(), "k", [.command])]
        // A capital key stands for the key with Shift, as AppKit reads a menu item's key.
        func keys(_ item: NSMenuItem) -> (String, NSEvent.ModifierFlags) {
            let key = item.keyEquivalent, mask = item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask)
            return key == key.lowercased() ? (key, mask) : (key.lowercased(), mask.union(.shift))
        }
        for (title, key, modifiers) in commands {
            try require(all.contains { $0.title == title && keys($0).0 == key && keys($0).1 == modifiers },
                        "menu " + title)
        }
        try require(all.contains { $0.title == S.appAbout() }, "menu about")
        try require(all.contains { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == [.command] }, "menu settings")
        for title in [S.noteNew(), S.recordStart(), S.noteExport(), S.noteTrash(), S.noteTranscriptShow(), S.noteFindMac(), S.noteFindNextMac(),
                      S.noteFindPreviousMac(), S.searchSidebar(), S.appAbout()] { check(title) }
    }

    // MARK: Reading and waiting

    private func menuItems(_ menu: NSMenu?) -> [NSMenuItem] { (menu?.items ?? []).flatMap { [$0] + menuItems($0.submenu) } }
    /// The app's menu items brought up to date as AppKit does before a menu opens or matches a key: each menu's delegate's
    /// update, then validation; without it an item shows the state of the last read that did.
    private func currentMenuItems() -> [NSMenuItem] {
        for menu in [NSApp.mainMenu].compactMap({ $0 }) + menuItems(NSApp.mainMenu).compactMap(\.submenu) { menu.delegate?.menuNeedsUpdate?(menu) }
        NSApp.mainMenu?.update()
        return menuItems(NSApp.mainMenu)
    }

    /// The window's nodes, with each text checked for plain words.
    private func nodes() -> [AccessibilityNode] { read(window().map { accessibilityNodes($0, outlineEnds: outlineEnds) } ?? []) }
    @discardableResult private func read(_ nodes: [AccessibilityNode]) -> [AccessibilityNode] {
        for node in nodes { UIRunCheckRules.ownTexts(node).forEach(check) }
        return nodes
    }
    private func check(_ text: String) {
        let found = UIRunCheckRules.problems(text, plain)
        if !found.isEmpty { unplain.insert(text + " -> " + found.joined(separator: ", ")) }
    }
    private func require(_ ok: Bool, _ name: String) throws {
        step = name
        if !ok { throw UICheckFailure.step(name) }
    }
    private func until(_ name: String, _ condition: () -> Bool) async throws {
        step = name
        let limit = clock.now + .seconds(config.timeoutSeconds)
        while !condition() {
            guard clock.now < limit else { throw UICheckFailure.step(name) }
            try await Task.sleep(for: .milliseconds(config.pollMs))
        }
    }
    /// The island has sprung open: twice its spring's response passes, then a rendered frame, so its image is the open
    /// island and not one between its forms.
    private func sprung(_ panel: NSWindow) async throws {
        try await Task.sleep(for: .milliseconds(2 * runtime.island.presence.island.springResponseMs))
        await frame(panel)
    }
    /// The check launch's own window drawn at its smallest size as `<name>-small.png` and, with `wide`, as wide as its screen
    /// shows as `<name>-wide.png`, each once the window has that size, then set back to the frame it had.
    private func sized(_ w: NSWindow, _ name: String, wide: Bool = false) async throws {
        let before = w.frame
        func draw(_ size: NSSize, _ suffix: String) async throws {
            try await until("\(name)-\(suffix)") { w.contentView?.frame.size == size }
            await frame(w); await frame(w)
            try windowImage(w).write(to: report.appending(path: "\(name)-\(suffix).png"))
        }
        let smallest = w.contentMinSize // as the hosting view wrote it from the pages' smallest size
        w.setContentSize(smallest)
        try await draw(smallest, "small")
        if wide, let screen = w.screen?.visibleFrame {
            w.setFrame(NSRect(x: screen.minX, y: before.minY, width: screen.width, height: before.height), display: true)
            try await draw(w.frame.size, "wide")
        }
        w.setFrame(before, display: true)
        try await until("\(name)-size-back") { w.frame == before }
    }
    /// A rendered-frame barrier: the window draws what it has, then one main-queue turn passes.
    private func frame(_ target: NSWindow? = nil) async {
        (target ?? window())?.contentView?.displayIfNeeded()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { c.resume() } }
    }
    private func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
}

/// Hands out the Settings action of its environment once it shows.
private struct SettingsActionReader: View {
    let take: (OpenSettingsAction) -> Void
    @Environment(\.openSettings) private var openSettings
    var body: some View { Color.clear.onAppear { take(openSettings) } }
}

#endif
