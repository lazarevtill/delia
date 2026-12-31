// Summary under My notes (docs/specs/summary.md R1, R14 to R18, R20 to R23, collections R4): the page in a window of the test
// process, placed off screen and driven through its own controls' accessibility, over a stand-in model; nothing is sent,
// copied to the pasteboard or opened, and no input goes to the desktop.
import AppKit
import DeliaCore
import DeliaStore
import Foundation
import SwiftUI
import Synchronization
import Testing

/// The answers the stand-in model writes: a summary with two tasks, a time each, and a tag, a link and an image; the task
/// list; and the email. Each is two sentences, as an engine's are.
private let summaryText = """
    We ship on Friday. Anna books the venue.

    ## Action items

    - [ ] Book the venue (0:01)
    - [x] Send the draft (0:00)

    See <b>this</b>, [the plan](https://example.com/plan) and ![a chart](https://example.com/chart.png).
    """
private let actionsText = "- [ ] Book the venue (0:01)"
private let emailText = "Subject: Next steps\n\nThanks for today. We ship on Friday."
private func writer() -> FakeTextModel {
    FakeTextModel(reply: { system, _ in
        .success(testFollowUp(system) == "email" ? emailText : testFollowUp(system) == "actions" ? actionsText : summaryText)
    })
}

/// SummaryView for note `id` as it is saved, in a window of the test process `width` wide and `height` tall, off screen, once its
/// file is read. Its answers are a lazy stack: a row below the window is not built.
@MainActor private func page(_ runtime: AppRuntime, _ id: String, width: CGFloat = 640, height: CGFloat = 900, strong: Bool? = nil) async throws -> NSWindow {
    let note = try await runtime.recording.store.load(id)
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua)
    window.contentView = NSHostingView(rootView: SummaryView(runtime: runtime, note: note, roomy: true, increasedContrast: strong,
                                                             picked: runtime.ui.pickedTemplate(id)).padding()
        .frame(width: width, height: height - 20, alignment: .topLeading))
    window.setFrameOrigin(NSPoint(x: -4000, y: 0))
    window.orderFrontRegardless() // a window of the test process, off screen; no input
    NSApp.finishLaunching(); askOwnAccessibility()
    try await waitUntil { runtime.noteSummary.file(id) != nil && (shows(window, S.summaryWriteMac()) || shows(window, S.summaryRewrite())) }
    return window
}
@MainActor private func shows(_ window: NSWindow, _ text: String) -> Bool { UIRunCheckRules.shows(accessibilityNodes(window), text) }
/// The screen frames of the window's accessibility nodes that `match` takes.
@MainActor private func accessibilityFrames(_ window: NSWindow, _ match: (AccessibilityNode) -> Bool) -> [CGRect] {
    var frames: [CGRect] = []
    _ = accessibilityNodes(window, stop: { node, object in
        if match(node), let frame = object.value(forKey: "accessibilityFrame") as? NSValue { frames.append(frame.rectValue) }
        return false
    })
    return frames
}
/// The window's nodes of `role`, the system's scroll bars' own parts aside.
@MainActor private func nodes(_ window: NSWindow, role: String) -> [AccessibilityNode] {
    accessibilityNodes(window, descend: { $0.role != "AXScrollBar" }).filter { $0.role == role }
}
/// The template the picker shows.
@MainActor private func picker(_ window: NSWindow) -> String? {
    accessibilityNodes(window).first { $0.role == "AXPopUpButton" && $0.label == S.summaryTemplate() }?.value
}
/// Writes note `id`'s summary through the page's own Write button and waits until it shows.
@MainActor private func write(_ runtime: AppRuntime, _ window: NSWindow, _ id: String) async throws {
    let before = runtime.summaries.saved[id, default: 0]
    try await waitUntil { shows(window, S.summaryWriteMac()) || shows(window, S.summaryRewrite()) }
    #expect(pressAccessibilityElement(window, label: S.summaryWriteMac()) || pressAccessibilityElement(window, label: S.summaryRewrite()))
    try await waitUntil { runtime.summaries.saved[id, default: 0] > before && runtime.summaries.running[id] == nil }
    try await waitUntil { shows(window, S.summaryRewrite()) }
}
@MainActor private func saved(_ runtime: AppRuntime, _ id: String) async throws -> SummaryFile? {
    guard case .file(let file) = try await runtime.recording.store.summary(id) else { return nil }
    return file
}
/// A stand-in for the store's read that waits until the test lets each read go, in any order.
private final class HeldReads: Sendable {
    private let held = Mutex<[CheckedContinuation<Void, Never>]>([])
    var count: Int { held.withLock { $0.count } }
    func read(_ store: NoteStore) -> @Sendable (String) async throws -> SummaryRead {
        { id in
            let file = try await store.summary(id) // what the file holds now, answered when the test lets it go
            await withCheckedContinuation { go in self.held.withLock { $0.append(go) } }
            return file
        }
    }
    func release(_ index: Int) { held.withLock { $0[index] }.resume() }
}

/// A ready, recorded note whose lines are said in turn by Me, Person 2 and Person 3 as Delia names them, then by Person 2 and
/// Person 3 again, the note's transcript shown on its page.
@MainActor private func speakersNote(_ runtime: AppRuntime) async throws -> String {
    let store = runtime.recording.store
    var note = try await store.create(startMs: Int64.random(in: 1...1_000_000), title: "Release planning", startLocal: "2026-11-18 09:00", status: .ready)
    note.header.recorded = [.microphone]
    note.body.speakers = ["me", "p2", "p3"].enumerated().map { NoteSpeaker(id: $1, name: automaticSpeakerName($1), color: $0, isMe: $1 == "me") }
    note.body.lines = ["me", "p2", "p3", "p2", "p3"].enumerated().map {
        NoteLine(id: "l\($0)", speaker: $1, startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "Line \($0)")
    }
    let id = try await store.save(note).header.id
    await runtime.library.select(id)
    return id
}
/// A stand-in model whose speakers answer is `speakers`' text, and whose summary is one sentence.
private func speakersWriter(_ speakers: Shared<String>) -> FakeTextModel {
    FakeTextModel(reply: { system, _ in .success(system.contains("speaker label") ? speakers.value : "We ship on Friday.") })
}
/// The names of the VoiceOver actions of the transcript's line that starts at `clock`.
@MainActor private func lineActions(_ window: NSWindow, _ clock: String) -> [String] {
    var names: [String] = []
    _ = accessibilityNodes(window, stop: { node, object in
        guard node.label.hasPrefix(clock + ","), let found = object.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction] else { return false }
        names = found.map(\.name); return true
    })
    return names
}
/// Speaker `speaker` of note `id` renamed by hand, as the transcript's own field saves it.
@MainActor private func renameByHand(_ runtime: AppRuntime, _ id: String, _ speaker: String, _ name: String) async throws {
    let model = runtime.transcription.transcript, stamp = try #require(model.stamp(id))
    model.edited(try await runtime.recording.store.renameSpeaker(id, speaker: speaker, to: name), stamp: stamp)
}

/// In the focus tests' serialized suite, one window at a time: a window of the test process with controls can take SwiftUI's
/// cursor from another, which the focus tests wait for.
extension FocusedPageTests {
    // spec: summary R16 R20 collections R4: the picker starts at the saved summary's template, else the collection's, else the
    // default, and follows its start as they change until the user chooses; the choice stays until a newer summary is saved
    // or its template goes
    @Test(.timeLimit(.minutes(1))) func thePickerStartsAndFollowsUntilTheUserChooses() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), id = try await readySummaryNote(runtime)
        _ = await runtime.templates.load().value
        let window = try await page(runtime, id); defer { window.close() }
        try await waitUntil { picker(window) == S.summaryTemplateGeneral() }
        await runtime.templates.chooseDefault("standup")
        try await waitUntil { picker(window) == S.summaryTemplateStandup() }
        _ = await runtime.collections.change(.add(name: "Weekly")).value
        _ = await runtime.collections.change(.template(id: "collection-1", template: "one-on-one")).value
        _ = await runtime.collections.change(.move(note: id, collection: "collection-1")).value
        try await waitUntil { picker(window) == S.summaryTemplateOneOnOneMac() }
        #expect(await runtime.templates.change(.add(name: "Sales", instructions: "List the next steps.")).value)
        await runtime.templates.chooseDefault("custom-1")
        _ = await runtime.collections.change(.template(id: "collection-1", template: nil)).value
        try await waitUntil { picker(window) == "Sales" }
        try await write(runtime, window, id) // written with the template shown, which the picker then starts at
        #expect(try await saved(runtime, id)?.summary?.template == "custom-1")
        await runtime.templates.chooseDefault("general")
        try await Task.sleep(for: .milliseconds(100))
        #expect(picker(window) == "Sales", "the saved summary's template comes first")
        // The user's choice, as the pop-up's selection gives it: it stays until a newer summary or its template goes.
        let start = "custom-1", at = try await saved(runtime, id)?.summary?.createdMs
        #expect(shownTemplate(picked: PickedTemplate(id: "standup", at: at), saved: at, listed: ["general", "standup", start], start: start) == "standup")
        #expect(shownTemplate(picked: PickedTemplate(id: "standup", at: at), saved: (at ?? 0) + 1, listed: ["general", "standup", start], start: start) == start)
        #expect(shownTemplate(picked: PickedTemplate(id: "standup", at: at), saved: at, listed: ["general", start], start: start) == start)
        #expect(shownTemplate(picked: nil, saved: at, listed: ["general"], start: "general") == "general")
    }

    // spec: summary R24: a ready note whose automatic summary waits says so under Write summary: after the notes before it, or
    // once the call ends while the call holds an engine on this Mac; not while a run of its own goes on, nor once it has a
    // summary
    @Test(.timeLimit(.minutes(1))) func aWaitingNoteSaysWhenItsSummaryIsWritten() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try summaryRuntime(dir, model: model)
        defer { runtime.detection.follow(false) }
        let first = try await readySummaryNote(runtime), second = try await readySummaryNote(runtime)
        runtime.auto.begin()
        model.hold()
        madeReady(runtime.auto, try await runtime.recording.store.load(first))
        madeReady(runtime.auto, try await runtime.recording.store.load(second))
        try await waitUntil { model.requests.count == 1 && runtime.auto.current == first }
        let window = try await page(runtime, second); defer { window.close() }
        try await waitUntil { shows(window, S.summaryWaitingQueue()) }
        #expect(!shows(window, S.summaryWaitingCall()))
        try await startCall(runtime) // the first note's run stops and goes back first
        try await waitUntil { shows(window, S.summaryWaitingCall()) && !shows(window, S.summaryWaitingQueue()) }
        #expect(pressAccessibilityElement(window, label: S.summaryWriteMac())) // a click still runs during the call
        try await waitUntil { shows(window, S.summaryWriting()) && !shows(window, S.summaryWaitingCall()) }
        model.release()
        try await waitUntil { runtime.summaries.saved[second] == 1 && shows(window, S.summaryRewrite()) }
        #expect(runtime.auto.waiting == [first, second] && runtime.auto.wait(second) == .call, "both still queued while the call is on")
        #expect(!shows(window, S.summaryWaitingQueue()) && !shows(window, S.summaryWaitingCall()))
    }

    // spec: summary R16: the line under Write summary says what goes where before any click: nothing for Apple Intelligence,
    // a server on this Mac as such, another server by its host, or a service by its name
    @Test(.timeLimit(.minutes(1))) func theLineUnderWriteSaysWhatGoesWhere() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), id = try await readySummaryNote(runtime)
        let window = try await page(runtime, id); defer { window.close() }
        try await waitUntil { shows(window, S.summaryStaysMac()) && shows(window, S.summaryWriteMac()) }
        #expect(await runtime.engines.choose("ollama"))
        try await waitUntil { shows(window, S.summarySendsThisMacMac()) && !shows(window, S.summaryStaysMac()) } // never "localhost"
        #expect(await runtime.engines.save("ollama", base: "http://192.168.1.20:11434/v1", model: ""))
        try await waitUntil { shows(window, S.summarySendsMac("192.168.1.20")) } // a server elsewhere on the network by its host
        #expect(await runtime.engines.choose("anthropic"))
        try await waitUntil { shows(window, S.summarySendsMac(S.summaryEngineAnthropic())) } // a service by the name the user chose
    }

    // spec: summary R1: Summary shows on a ready note with transcript lines or with My notes that hold text, a draft's
    // included, and not on one with neither
    @Test(.timeLimit(.minutes(1))) func aDraftWithMyNotesOnlyShowsSummaryAndOneWithNeitherDoesNot() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), store = runtime.recording.store
        var draft = try await store.create(startMs: 1000, title: "Ideas", startLocal: "2026-11-18 09:00", status: .ready)
        draft.body.myNotes = "Ask about the venue"
        draft = try await store.save(draft)
        let empty = try await store.create(startMs: 2000, title: "Empty", startLocal: "2026-11-18 10:00", status: .ready)
        #expect(draft.header.isDraft && summaryShown(draft, myNotes: draft.body.myNotes))
        #expect(!summaryShown(empty, myNotes: "") && !summaryShown(empty, myNotes: " \n\u{2003}") && summaryShown(empty, myNotes: "x"))
        var processing = draft; processing.header.status = .processing
        #expect(!summaryShown(processing, myNotes: "x"), "a note that is not ready")
        await runtime.library.reload()
        await runtime.library.select(draft.header.id)
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NotePage(runtime: runtime, library: runtime.library))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless()
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        try await waitUntil { shows(window, S.summaryWriteMac()) }
        await runtime.library.select(empty.header.id)
        try await waitUntil { shows(window, "Empty") && !shows(window, S.summaryWriteMac()) }
    }

    // spec: summary R6 R12 R14: why a run wrote nothing is one card of one sentence in plain words, with at most one button;
    // a Russian call on Apple Intelligence says so and offers another engine in Settings
    @Test(.timeLimit(.minutes(1))) func eachProblemsCardHasOneSentenceAndAtMostOneButton() async throws {
        let plain = try JSONDecoder().decode(PlainWords.self, from: Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "shared/config/plain-language.json")))
        let failures: [EngineFailure] = [.refused, .cut, .empty, .invalid, .redirect, .unauthorized, .notFound, .rateLimited, .server, .rejected,
                                         .timeout, .tooLarge, .network, .insecure]
        let model: [TextModelFailure] = [.off, .downloading, .unsupportedMac, .unsupportedLanguage, .tooLong, .instructionsTooLong, .refused, .cut,
                                         .empty, .busy, .failed]
        let problems: [SummaryProblem] = failures.map { .engine($0, detail: "the engine's own words") }
            + [.send(.timeout), .send(.tooLarge), .send(.network)] + model.map(SummaryProblem.model)
            + [.request(.nothing), .request(.tooLong), .url(.invalid), .url(.scheme), .url(.userinfo), .url(.query), .url(.insecure)]
            + [.noKey, .keyHost, .keychain, .template, .running, .changed, .answerChanged, .gone, .newer, .unsaved, .notSaved, .keyInAnswer]
        for problem in problems {
            let card = problemCard(problem, engine: "anthropic")
            #expect(UIRunCheckRules.problems(card.text, plain).isEmpty, "\(problem.code): \(card.text)")
            #expect(!card.text.localizedCaseInsensitiveContains("engine"), "named as the user chose it: \(card.text)")
            #expect(!card.text.contains("the engine's own words"), "no engine's message on the note page")
            #expect((card.button == nil) == (problem.words("anthropic").fix == nil))
            if let label = card.button?.label { #expect(UIRunCheckRules.problems(label, plain).isEmpty) }
        }
        #expect(problemCard(.model(.unsupportedLanguage), engine: "apple").button?.label == S.summaryChooseWriterMac())
        #expect(problemCard(.noKey, engine: "anthropic").button?.label == S.summaryOpenSettingsMac())
        #expect(problemCard(.model(.off), engine: "apple").button?.label == S.summaryAppleOpenSettings())
        #expect(problemCard(.model(.refused), engine: "apple").text == S.summaryErrorRefusedMac(S.summaryEngineApple()))
        let long = problemCard(.model(.instructionsTooLong), engine: "apple")
        #expect(long.text == S.summaryAppleTemplateLong() && long.button == nil, "the template picker is right above the card")
        #expect(problemCard(.running, engine: "apple").text == S.summaryErrorRunningMac())
        // A server on this Mac that does not answer: check that it runs, never the internet; another, the connection.
        for network in [SummaryProblem.send(.network), .engine(.network, detail: nil)] {
            #expect(problemCard(network, engine: "ollama", onThisMac: true).text == S.summaryErrorNetworkThisMacMac())
            #expect(problemCard(network, engine: "openai").text == S.summaryErrorNetworkMac(S.summaryEngineOpenai()))
        }
        #expect(problemCard(.noKey, engine: "openai").text == S.summaryErrorNoKeyMac(S.summaryEngineOpenai()), "the card keeps Open Settings")
        #expect(problemCard(.engine(.unauthorized, detail: "invalid key"), engine: "anthropic").text
                == S.summaryErrorUnauthorizedNoteMac(S.summaryEngineAnthropic()))
        // Drawn: the card of a Russian call, and no button but its own beside Write summary.
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: FakeTextModel(reply: { _, _ in .failure(.unsupportedLanguage) }))
        let id = try await readySummaryNote(runtime, lines: ["Мы выпускаем релиз в пятницу."])
        let window = try await page(runtime, id); defer { window.close() }
        #expect(pressAccessibilityElement(window, label: S.summaryWriteMac()))
        try await waitUntil { shows(window, S.summaryAppleLanguage()) }
        #expect(Set(nodes(window, role: "AXButton").map(\.label)) == [S.summaryWriteMac(), S.summaryChooseWriterMac()])
        #expect(runtime.opened.isEmpty)
    }

    // spec: summary R2 R14: the row is one line while it fits, else two, the pickers and then the run, so the run's status and
    // Cancel stay whole beside the Language pop-up in a column as narrow as the note's beside the transcript
    @Test(.timeLimit(.minutes(1))) func theRowTakesTwoLinesSoTheRunsStatusAndCancelStayWhole() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(state: .off), runtime = try summaryRuntime(dir, model: model), id = try await readySummaryNote(runtime)
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        func whole(_ text: String) -> CGSize { (text as NSString).size(withAttributes: [.font: font]) }
        for (width, lines) in [(CGFloat(640), 2), (1200, 1)] {
            let window = try await page(runtime, id, width: width); defer { window.close() }
            #expect(pressAccessibilityElement(window, label: S.summaryWriteMac()))
            try await waitUntil { shows(window, S.summaryWaitingMac()) && shows(window, S.summaryCancel()) }
            for _ in 0..<10 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }; try await Task.sleep(for: .milliseconds(15)) }
            let pickers = accessibilityFrames(window) { $0.role == "AXPopUpButton" && $0.label == S.summaryLanguage() }
            let cancel = try #require(accessibilityFrames(window) { $0.role == "AXButton" && $0.label == S.summaryCancel() }.first)
            let status = try #require(accessibilityFrames(window) { $0.role == "AXStaticText" && ($0.label == S.summaryWaitingMac() || $0.value == S.summaryWaitingMac()) }.first)
            let picker = try #require(pickers.first)
            #expect(pickers.count == 1, "one Language pop-up at \(width)")
            #expect(status.width >= whole(S.summaryWaitingMac()).width - 1 && status.height < whole(S.summaryWaitingMac()).height * 1.8, "status at \(width): \(status)")
            #expect(cancel.width >= whole(S.summaryCancel()).width, "Cancel at \(width): \(cancel)")
            if lines == 2 { #expect(cancel.maxY <= picker.minY, "under the pickers at \(width): \(cancel) \(picker)") }
            else { #expect(abs(cancel.midY - picker.midY) < 8, "beside the pickers at \(width): \(cancel) \(picker)") }
            #expect(pressAccessibilityElement(window, label: S.summaryCancel()))
            try await waitUntil { runtime.summaries.running[id] == nil && shows(window, S.summaryWriteMac()) }
        }
    }

    // spec: summary R14: while the run waits for Apple Intelligence, the card follows its state, off with its button and
    // then getting ready without one, with Cancel
    @Test(.timeLimit(.minutes(1))) func theWaitingCardFollowsTheState() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(state: .off), runtime = try summaryRuntime(dir, model: model), id = try await readySummaryNote(runtime)
        let window = try await page(runtime, id); defer { window.close() }
        #expect(pressAccessibilityElement(window, label: S.summaryWriteMac()))
        try await waitUntil { shows(window, S.summaryAppleOff()) && shows(window, S.summaryAppleOpenSettings()) && shows(window, S.summaryCancel()) }
        #expect(shows(window, S.summaryWaitingMac()), "what Cancel stops")
        #expect(pressAccessibilityElement(window, label: S.summaryAppleOpenSettings()))
        #expect(runtime.opened.map(\.absoluteString) == [runtime.engines.appleSettingsURL], "Apple Intelligence's pane, through the page's stand-in")
        model.set(.downloading)
        try await waitUntil { shows(window, S.summaryAppleDownloading()) && !shows(window, S.summaryAppleOff()) }
        #expect(!shows(window, S.summaryAppleOpenSettings()) && shows(window, S.summaryCancel()))
        #expect(pressAccessibilityElement(window, label: S.summaryCancel()))
        try await waitUntil { runtime.summaries.running[id] == nil && shows(window, S.summaryWriteMac()) && !shows(window, S.summaryAppleDownloading()) }
    }

    // spec: summary R14 R18: Write again replaces the summary shown, and its ticks with it, so while it has a task ticked a line
    // under the button says so; nothing stops the click
    @Test(.timeLimit(.minutes(1))) func writeAgainSaysItReplacesTheTicks() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: FakeTextModel(reply: { _, _ in .success("- [ ] Book the venue (0:01)") }))
        let id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let window = try await page(runtime, id); defer { window.close() }
        try await write(runtime, window, id)
        #expect(!shows(window, S.summaryRewriteTicksMac()))
        #expect(pressAccessibilityElement(window, label: "Book the venue (0:01)"))
        try await waitUntil { runtime.summaries.saved[id] == 2 && shows(window, S.summaryRewriteTicksMac()) }
        try await write(runtime, window, id)
        #expect(try await saved(runtime, id)?.summary?.text == "- [ ] Book the venue (0:01)", "the tick went with the summary it was in")
        try await waitUntil { !shows(window, S.summaryRewriteTicksMac()) && nodes(window, role: "AXCheckBox").map(\.value) == ["0"] }
    }

    // spec: summary R16: a tag, a link and an image an answer holds are text, and nothing in it is clickable but its tasks and
    // its times
    @Test(.timeLimit(.minutes(1))) func anAnswersTagLinkAndImageAreText() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let window = try await page(runtime, id); defer { window.close() }
        try await write(runtime, window, id)
        let all = accessibilityNodes(window)
        #expect(UIRunCheckRules.shows(all, "See <b>this</b>, [the plan](https://example.com/plan) and ![a chart](https://example.com/chart.png)."))
        #expect(!all.contains { $0.role == "AXLink" || $0.role == "AXImage" && !$0.label.isEmpty })
        #expect(nodes(window, role: "AXCheckBox").map(\.label) == ["Book the venue (0:01)", "Send the draft (0:00)"])
        #expect(Set(nodes(window, role: "AXButton").map(\.label)) == [S.summaryRewrite(), S.summaryCopySummaryMac(), S.summaryFollowUpActionsMac(), S.summaryFollowUpEmailMac()],
                "a time is its text's own action, never a control of its own")
        #expect(all.filter { $0.label == "We ship on Friday. Anna books the venue." || $0.value == "We ship on Friday. Anna books the venue." }
            .allSatisfy { $0.identifier.hasPrefix("external.") }, "the answer's text is not Delia's own words")
    }

    // spec: summary R18: a click on a task's box rewrites that box alone in the saved answer, the box shows what is saved, and
    // Copy carries the tick
    @Test(.timeLimit(.minutes(1))) func aTickRewritesOneBoxAndCopyCarriesIt() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let window = try await page(runtime, id); defer { window.close() }
        try await write(runtime, window, id)
        #expect(pressAccessibilityElement(window, label: "Book the venue (0:01)"))
        let ticked = summaryText.replacingOccurrences(of: "- [ ] Book the venue", with: "- [x] Book the venue")
        try await waitUntil { (try? Data(contentsOf: runtime.recording.store.folder(id).appending(path: "summary.json"))).flatMap(SummaryFile.parse)?.summary?.text == ticked }
        try await waitUntil { nodes(window, role: "AXCheckBox").map(\.value) == ["1", "1"] }
        #expect(pressAccessibilityElement(window, label: S.summaryCopySummaryMac()))
        #expect(runtime.copied == [ticked] && shows(window, S.summaryCopied()))
    }

    // spec: summary R18: a tick of an answer written again meanwhile is refused beside that answer, and its box stays as saved
    @Test(.timeLimit(.minutes(1))) func aRefusedTickShowsBesideItsAnswerAndTheBoxStays() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), store = runtime.recording.store
        let id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let window = try await page(runtime, id); defer { window.close() }
        try await write(runtime, window, id)
        // Written again behind the page's back, as another window's run would: the page still shows the earlier answer.
        let file = try store.folder(id).appending(path: "summary.json")
        var again = try #require(SummaryFile.parse(Data(contentsOf: file)))
        again.summary?.createdMs += 1
        let bytes = try #require(again.encoded())
        try bytes.write(to: file)
        #expect(pressAccessibilityElement(window, label: "Book the venue (0:01)"))
        try await waitUntil { shows(window, S.summaryErrorAnswerChangedMac()) }
        #expect(try Data(contentsOf: file) == bytes && runtime.summaries.problems[id] == nil)
        #expect(nodes(window, role: "AXCheckBox").map(\.value) == ["0", "1"], "the box shows what is saved")
    }

    // spec: summary R22: a click on a task's time shows its line in the transcript, opened, and ticks nothing
    @Test(.timeLimit(.minutes(1))) func aTasksTimeShowsTheLineAndTicksNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), store = runtime.recording.store
        let id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it.", "Good."])
        let window = try await page(runtime, id); defer { window.close() }
        try await write(runtime, window, id)
        let before = try Data(contentsOf: store.folder(id).appending(path: "summary.json"))
        runtime.ui.showTranscript = false
        #expect(performAccessibilityAction(window, label: "Book the venue (0:01)", action: S.summaryTimeShow("0:01")))
        #expect(runtime.ui.shownLine?.note == id && runtime.ui.shownLine?.line == "l1" && runtime.ui.showTranscript)
        #expect(runtime.viewport.anchors[id] == ViewportAnchor(timeMs: 1000, offset: 0), "the transcript opens at the line")
        try await Task.sleep(for: .milliseconds(100))
        #expect(try Data(contentsOf: store.folder(id).appending(path: "summary.json")) == before && runtime.summaries.saved[id] == 1)
    }

    // spec: summary R22 playback R2: a time scrolls the transcript shown to its line, marks it, and plays from its start only
    // while the note's recording is kept and loaded
    @Test(.timeLimit(.minutes(1))) func aTimeScrollsToTheLineAndPlaysOnlyWhileAudioIsKept() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), store = runtime.recording.store
        var started = 0
        runtime.player.start = { _ in started += 1 } // nothing is heard
        func note(_ start: Int64, kept: Bool) async throws -> String {
            var note = try await store.create(startMs: start, title: "Plan \(start)", startLocal: "2026-11-18 09:00", status: .ready)
            note.header.recorded = [.microphone]; note.header.endMs = start + 4000
            note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
            note.body.lines = [NoteLine(id: "l0", speaker: "me", startMs: 0, endMs: 900, text: "We ship on Friday."),
                               NoteLine(id: "l1", speaker: "me", startMs: 1000, endMs: 1900, text: "I book it.")]
            note = try await store.save(note)
            if kept { try writeWav(Array(repeating: 0, count: 4 * sampleRate), to: store.folder(note.header.id).appending(path: CaptureSource.microphone.file)) }
            return note.header.id
        }
        let kept = try await note(1000, kept: true), gone = try await note(9000, kept: false)
        await runtime.library.reload()
        await runtime.library.select(kept)
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NotePage(runtime: runtime, library: runtime.library))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless()
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        for id in [kept, gone] {
            if id == gone { await runtime.library.select(gone) }
            try await waitUntil { runtime.viewport.noteID == id && shows(window, S.summaryWriteMac()) }
            if id == kept { try await waitUntil { runtime.player.noteID == kept && runtime.player.player != nil } }
            #expect(pressAccessibilityElement(window, label: S.summaryWriteMac()))
            try await waitUntil { shows(window, "Book the venue (0:01)") }
            let restores = runtime.viewport.restoreGeneration
            #expect(performAccessibilityAction(window, label: "Book the venue (0:01)", action: S.summaryTimeShow("0:01")))
            #expect(runtime.viewport.restoreGeneration == restores + 1 && runtime.ui.shownLine?.note == id && runtime.ui.shownLine?.line == "l1")
            #expect(started == 1, "played from the line only while the recording is loaded")
        }
    }

    // spec: summary R21: Open in mail app opens a `mailto:` draft, with no recipient for a call with none, the subject from its first line; a draft
    // too long for a mail link puts the whole text on the pasteboard and says so
    @Test(.timeLimit(.minutes(1))) func aMailDraftIsMailtoWithNoRecipient() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let long = Shared(false)
        let model = FakeTextModel(reply: { system, _ in
            .success(testFollowUp(system) == "email" ? (long.value ? emailText + String(repeating: " More.", count: 500) : emailText) : summaryText)
        })
        let runtime = try summaryRuntime(dir, model: model), id = try await readySummaryNote(runtime)
        let window = try await page(runtime, id, height: 2600); defer { window.close() } // the long email whole, with its buttons
        try await write(runtime, window, id)
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpEmailMac()))
        try await waitUntil { shows(window, S.summaryOpenMailMac()) }
        #expect(pressAccessibilityElement(window, label: S.summaryOpenMailMac()))
        try await waitUntil { runtime.opened.count == 1 } // once the call's people are read
        let url = try #require(runtime.opened.last?.absoluteString)
        #expect(url.hasPrefix("mailto:?subject=Next%20steps&body=") && runtime.copied.isEmpty && !shows(window, S.summaryOpenMailLongMac()))
        long.value = true
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpEmailMac()))
        try await waitUntil { runtime.summaries.saved[id] == 3 && shows(window, "More. More.") } // the page drew the long email
        #expect(pressAccessibilityElement(window, label: S.summaryOpenMailMac()))
        try await waitUntil { shows(window, S.summaryOpenMailLongMac()) }
        #expect(runtime.opened.last?.absoluteString == "mailto:?subject=Next%20steps" && runtime.copied.last?.hasPrefix(emailText) == true)
        // The notice is for that email: once another replaces it, it goes.
        long.value = false
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpEmailMac()))
        try await waitUntil { runtime.summaries.saved[id] == 4 && !shows(window, "More. More.") && shows(window, S.summaryOpenMailMac()) }
        #expect(!shows(window, S.summaryOpenMailLongMac()))
    }

    // spec: summary R21 note R27: the long email put on the pasteboard is a copy of its own: a More copy still waiting ends at the
    // email's click and never lands after it, and a More copy clicked while the email waits for the call's people ends the email's
    @Test(.timeLimit(.minutes(1))) func aLongEmailsCopyTakesTheCopyTurn() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(reply: { system, _ in
            .success(testFollowUp(system) == "email" ? emailText + String(repeating: " More.", count: 500) : summaryText)
        })
        let runtime = try summaryRuntime(dir, model: model), store = runtime.recording.store, holding = PeopleHold()
        holding.install(runtime.people)
        let id = try await readySummaryNote(runtime)
        let window = try await page(runtime, id, height: 2600); defer { window.close() } // the long email whole, with its buttons
        try await write(runtime, window, id)
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpEmailMac()))
        try await waitUntil { shows(window, "More. More.") && shows(window, S.summaryOpenMailMac()) }
        var heard: [String] = []
        runtime.ui.announce = { heard.append($0) }
        // Copy transcript waits on a line's words still saving; the email is opened meanwhile.
        let words = AsyncGate()
        let saving = runtime.saver.change(of: id, transcript: true) { await words.wait(); return try await store.load(id) }
        let copying = copyFromMore(.transcript, of: id, runtime: runtime)
        #expect(pressAccessibilityElement(window, label: S.summaryOpenMailMac()))
        try await waitUntil { runtime.opened.count == 1 }
        await words.open(); _ = await saving.value; await copying.value
        #expect(runtime.copied.count == 1 && runtime.copied.last?.hasPrefix(emailText) == true)
        #expect(runtime.copiedParts.isEmpty && heard.isEmpty, "the transcript's copy ended at the email's click")
        // The email waits for the call's people; Copy transcript clicked meanwhile is what the pasteboard keeps.
        holding.value = true
        let adding = runtime.people.add(id, "ana@example.com")
        try await waitUntil { holding.held == 1 }
        #expect(pressAccessibilityElement(window, label: S.summaryOpenMailMac()))
        await copyFromMore(.transcript, of: id, runtime: runtime).value
        holding.value = false
        _ = await adding.value
        try await waitUntil { runtime.opened.count == 2 }
        #expect(runtime.copied.count == 1 && runtime.copiedParts.count == 1 && heard == [S.summaryCopied()],
                "the email's copy ended at the newer click")
    }

    // spec: summary R16: a read that began before a save, or a tick, and answers after it never brings the earlier answer back
    @Test(.timeLimit(.minutes(1))) func anOpeningReadThatAnswersLateNeverBringsBackTheEarlierAnswer() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), store = runtime.recording.store
        let id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let held = HeldReads(), summary = runtime.noteSummary
        summary.reader = held.read(store)
        summary.open(id) // the page's opening read: no summary yet, held
        try await waitUntil { held.count == 1 }
        runtime.summaries.write(id, template: "general")
        try await waitUntil { runtime.summaries.saved[id] == 1 }
        summary.open(id) // the read after the save
        try await waitUntil { held.count == 2 }
        held.release(1)
        try await waitUntil { if case .file(let file)? = summary.file(id) { file.summary != nil } else { false } }
        held.release(0) // the opening read answers last, with no summary
        try await Task.sleep(for: .milliseconds(100))
        guard case .file(let shown)? = summary.file(id) else { Issue.record("no read"); return }
        #expect(shown.summary?.text == summaryText)
        // A tick: the read after it wins over one that began before it.
        summary.open(id)
        try await waitUntil { held.count == 3 }
        let created = try #require(shown.summary?.createdMs)
        #expect(await runtime.summaries.tick(id, slot: .summary, createdMs: created, task: 0, checked: true) == nil)
        summary.open(id)
        try await waitUntil { held.count == 4 }
        held.release(3); held.release(2)
        try await Task.sleep(for: .milliseconds(100))
        guard case .file(let after)? = summary.file(id) else { Issue.record("no read"); return }
        #expect(after.summary?.text.contains("- [x] Book the venue") == true)
    }

    // spec: summary R16: a read of the note shown before, answering once the next note shows, never shows on the next note
    @Test(.timeLimit(.minutes(1))) func anOpeningReadOfTheNoteBeforeNeverShowsOnTheNext() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), store = runtime.recording.store
        let first = try await readySummaryNote(runtime), second = try await readySummaryNote(runtime)
        runtime.summaries.write(first, template: "general")
        try await waitUntil { runtime.summaries.saved[first] == 1 }
        let held = HeldReads(), summary = runtime.noteSummary
        summary.reader = held.read(store)
        summary.open(first)
        summary.open(second)
        try await waitUntil { held.count == 2 }
        held.release(1)
        try await waitUntil { summary.file(second) != nil }
        held.release(0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(summary.file(second) == .file(SummaryFile()) && summary.file(first) == nil && summary.read?.id == second)
    }

    // spec: summary R16 playback R2: in the main window, 900 points tall, a note whose recording is loaded and which has a summary
    // and a problem's card gives Summary the larger side of the column, with one scroll for its answers, and the window lays
    // itself out once: with the player beside a row of fixed height, a page that ran past the window once made AppKit lay it
    // out again and again until it stopped the app
    @Test(.timeLimit(.minutes(1))) func aSummaryBesideALoadedRecordingTakesTheLargerSide() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let calls = Shared(0)
        let model = FakeTextModel(reply: { _, _ in
            calls.value += 1
            return calls.value == 1 ? .success(summaryText) : .failure(.unsupportedLanguage)
        })
        let runtime = try summaryRuntime(dir, model: model), store = runtime.recording.store
        runtime.player.start = { _ in } // nothing is heard
        runtime.appSettings.keep { $0.welcomed = true } // the window opens on its pages, not the welcome screen
        var note = try await store.create(startMs: 1000, title: "Plan", startLocal: "2026-11-18 09:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 9000
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = (0..<8).map { NoteLine(id: "l\($0)", speaker: "me", startMs: Int64($0 * 1000), endMs: Int64($0 * 1000 + 900), text: "Line \($0).") }
        note.body.myNotes = "Beta on Thursday\nAnna drafts the email\nPricing: one plan"
        note = try await store.save(note)
        let id = note.header.id
        try writeWav(Array(repeating: 0, count: 8 * sampleRate), to: store.folder(id).appending(path: CaptureSource.microphone.file))
        await runtime.library.reload()
        await runtime.library.select(id)
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: runtime, library: runtime.library)))
        window.setContentSize(NSSize(width: 1100, height: 900))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func turns() async throws {
            for _ in 0..<30 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }; try await Task.sleep(for: .milliseconds(15)) }
        }
        // The waits read the runtime, and the window's tree only once laid out: a walk of the whole main window on every turn
        // would hold the main actor from the tests beside this one.
        // No summary yet: My notes fills the column, with Write summary under it, beside the player.
        try await waitUntil { runtime.player.noteID == id && runtime.player.player != nil && runtime.noteSummary.file(id) != nil }
        try await turns()
        #expect(shows(window, S.summaryWriteMac()))
        runtime.summaries.write(id, template: "general") // as Write summary does
        try await waitUntil { runtime.summaries.saved[id] == 1 }
        runtime.summaries.write(id, template: "general") // refused: a card over the summary
        try await waitUntil { runtime.summaries.problems[id] != nil && runtime.summaries.running[id] == nil }
        try await turns()
        #expect(shows(window, S.summaryAppleLanguage()) && shows(window, "We ship on Friday. Anna books the venue."))
        func top(_ label: String) -> CGFloat? {
            var frame: CGRect?
            _ = accessibilityNodes(window, stop: { node, object in
                guard node.role == "AXHeading", node.label == label else { return false }
                frame = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue; return true
            })
            return frame?.maxY
        }
        let summary = try #require(top(S.summaryHeadingMac())), notes = try #require(top(S.notesMyNotes()))
        let bottom = window.frame.minY, column = window.contentLayoutRect.height
        #expect(summary - bottom >= column * 0.45, "Summary's side: \(summary - bottom) of \(column)")
        #expect(notes - summary >= 100, "My notes keeps room to type: \(notes - summary)")
        // One scroll for the answers: the page around theirs, and My notes', has nothing to scroll while the window holds it.
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        let content = try #require(window.contentView)
        let page = try #require(scrolls(content).first { outer in (outer.documentView.map(scrolls) ?? []).count >= 2 }), whole = try #require(page.documentView).frame.height
        #expect(whole <= page.contentView.bounds.height + 0.5)
    }

    // spec: summary R18 recording R28: a tick is a change Quit waits for, from the click until it is saved
    @Test(.timeLimit(.minutes(1))) func aTickIsAChangeQuitWaitsFor() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = Shared(false), held = Shared(false)
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
            if holding.value, url.lastPathComponent == "summary.json" {
                held.value = true
                while holding.value { Thread.sleep(forTimeInterval: 0.005) }
            }
            try writeAtomic(data, to: url)
        }, textModel: writer())
        let id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let window = try await page(runtime, id); defer { window.close() }
        try await write(runtime, window, id)
        holding.value = true
        #expect(pressAccessibilityElement(window, label: "Book the venue (0:01)"))
        #expect(quitMustWait(runtime), "the tick is asked for at the click")
        try await waitUntil { held.value }
        #expect(quitMustWait(runtime), "and is still being saved")
        holding.value = false
        await runtime.settingsWork.settle()
        #expect(!quitMustWait(runtime))
    }

    // spec: summary R14 R16: while a run goes on, the line under Write summary says where that run was sent at the click, also
    // once Settings chose another engine, until the run ends
    @Test(.timeLimit(.minutes(1))) func whileARunGoesOnTheLineSaysWhereItWasSent() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let engine = FakeEngine(), runtime = try summaryRuntime(dir, engine: engine), id = try await readySummaryNote(runtime)
        #expect(await runtime.engines.choose("ollama"))
        let window = try await page(runtime, id); defer { window.close() }
        engine.hold()
        #expect(pressAccessibilityElement(window, label: S.summaryWriteMac()))
        try await waitUntil { runtime.summaries.running[id] != nil && shows(window, S.summarySendsThisMacMac()) }
        #expect(await runtime.engines.choose("apple"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(shows(window, S.summarySendsThisMacMac()) && !shows(window, S.summaryStaysMac()), "the run's own engine")
        engine.release()
        try await waitUntil { runtime.summaries.running[id] == nil && shows(window, S.summaryStaysMac()) }
    }

    // spec: summary R16: an answer of 100,000 lines is read once, off the page's drawing, and the page builds only the rows
    // in view
    @Test(.timeLimit(.minutes(1))) func aHundredThousandLineAnswerBuildsOnlyTheRowsInView() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let long = String(repeating: "- a\n", count: 100_000)
        let runtime = try summaryRuntime(dir, model: FakeTextModel(reply: { _, _ in .success(long) })), id = try await readySummaryNote(runtime)
        let window = try await page(runtime, id); defer { window.close() }
        let start = ContinuousClock.now
        #expect(pressAccessibilityElement(window, label: S.summaryWriteMac()))
        // The runtime is read, not the window's tree, while the answer is written and read.
        try await waitUntil { if case .file(let file)? = runtime.noteSummary.file(id) { file.summary != nil } else { false } }
        #expect(ContinuousClock.now - start < .seconds(5))
        for _ in 0..<20 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }; try await Task.sleep(for: .milliseconds(15)) }
        #expect(shows(window, S.summaryRewrite()))
        let built = accessibilityNodes(window).filter { $0.label == "a" }.count
        #expect(built > 0 && built < 1000, "\(built) rows built")
    }

    // spec: summary R22: a paragraph of many times wraps inside the page, each time its own action; a link of another scheme
    // is no time
    @Test(.timeLimit(.minutes(1))) func aParagraphOfManyTimesWraps() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let times = (0..<30).map { "(0:\(String(format: "%02d", $0)))" }.joined(separator: " and ")
        let runtime = try summaryRuntime(dir, model: FakeTextModel(reply: { _, _ in .success("Said at " + times + ".") }))
        let id = try await readySummaryNote(runtime, lines: (0..<30).map { "Line \($0)." })
        let window = try await page(runtime, id); defer { window.close() }
        try await write(runtime, window, id)
        var frame: CGRect?
        _ = accessibilityNodes(window, stop: { node, object in
            guard node.label.hasPrefix("Said at") else { return false }
            frame = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue; return true
        })
        let text = try #require(frame)
        #expect(text.maxX <= window.frame.maxX && text.height > 40, "wrapped within the page: \(text)")
        #expect(performAccessibilityAction(window, label: "Said at (0:00) and", action: S.summaryTimeShow("0:29")) == false, "the label is the whole text")
        let label = try #require(accessibilityNodes(window).first { $0.label.hasPrefix("Said at") }?.label)
        #expect(performAccessibilityAction(window, label: label, action: S.summaryTimeShow("0:29")))
        #expect(runtime.ui.shownLine?.line == "l29")
        let link = try #require(timeLink(42_000)), other = try #require(URL(string: "https://example.com/(0:42)"))
        #expect(timeMs(link) == 42_000 && timeMs(other) == nil)
    }

    // spec: summary R18: a task's box is labelled with its whole text, its times too, and with a word of its own when its text
    // is empty
    @Test(.timeLimit(.minutes(1))) func aTasksLabelIsItsWholeTextWithItsTimes() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: FakeTextModel(reply: { _, _ in .success("- [ ] (0:01)\n- [ ] ** **") }))
        let id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let window = try await page(runtime, id); defer { window.close() }
        try await write(runtime, window, id)
        #expect(nodes(window, role: "AXCheckBox").map(\.label) == ["(0:01)", S.summaryTaskMac()])
    }

    // spec: summary R16 R18: Copied goes once the answer it copied changes, a tick included
    @Test(.timeLimit(.minutes(1))) func copiedGoesOnceTheAnswerChanges() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let window = try await page(runtime, id); defer { window.close() }
        try await write(runtime, window, id)
        #expect(pressAccessibilityElement(window, label: S.summaryCopySummaryMac()))
        try await waitUntil { shows(window, S.summaryCopied()) }
        #expect(pressAccessibilityElement(window, label: "Book the venue (0:01)"))
        try await waitUntil { runtime.summaries.saved[id] == 2 && nodes(window, role: "AXCheckBox").first?.value == "1" }
        #expect(!shows(window, S.summaryCopied()) && shows(window, S.summaryCopy()))
    }

    // spec: summary R16 R20: the template the user chose stays chosen when a run gives Summary the larger side of the column
    // and when Cancel gives it back, and the next Write summary writes with it
    @Test(.timeLimit(.minutes(1))) func aChosenTemplateStaysWhenSummaryTakesTheLargerSideAndGivesItBack() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = writer(), runtime = try summaryRuntime(dir, model: model), id = try await readySummaryNote(runtime)
        _ = await runtime.templates.load().value
        runtime.appSettings.keep { $0.welcomed = true } // the window opens on its pages, not the welcome screen
        await runtime.library.reload()
        await runtime.library.select(id)
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: runtime, library: runtime.library)))
        window.setContentSize(NSSize(width: 1100, height: 900))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func turns() async throws {
            for _ in 0..<30 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }; try await Task.sleep(for: .milliseconds(15)) }
        }
        try await waitUntil { runtime.noteSummary.file(id) != nil }
        try await turns()
        #expect(picker(window) == S.summaryTemplateGeneral() && shows(window, S.summaryWriteMac()))
        runtime.ui.pickedTemplate(id).wrappedValue = PickedTemplate(id: "standup", at: nil) // as the pop-up's choice sets it
        try await turns()
        #expect(picker(window) == S.summaryTemplateStandup())
        model.hold()
        #expect(pressAccessibilityElement(window, label: S.summaryWriteMac()))
        try await waitUntil { runtime.summaries.running[id] != nil }
        try await turns()
        #expect(shows(window, S.summaryCancel()) && picker(window) == S.summaryTemplateStandup(), "in the split")
        #expect(pressAccessibilityElement(window, label: S.summaryCancel()))
        try await waitUntil { runtime.summaries.running[id] == nil }
        model.release()
        try await turns()
        #expect(shows(window, S.summaryWriteMac()) && picker(window) == S.summaryTemplateStandup(), "back under My notes")
        #expect(pressAccessibilityElement(window, label: S.summaryWriteMac()))
        try await waitUntil { runtime.summaries.saved[id] == 1 && runtime.summaries.running[id] == nil }
        #expect(try await saved(runtime, id)?.summary?.template == "standup")
    }

    // spec: summary R15: a follow-up asked for comes into view only once the answer its own run saved is read; an earlier
    // run's answer and a tick, which keeps the answer's time, leave it waiting, and a run that fails or is cancelled, and so
    // saves nothing, scrolls nowhere and is let go
    @Test func aFollowUpAskedForIsBroughtIntoViewOnlyOnceItsOwnRunsAnswerIsRead() {
        func file(_ email: Int64?) -> SummaryFile {
            SummaryFile(summary: SummaryAnswer(text: "S.", template: "general", preset: "p", model: "m", createdMs: 1),
                        followUps: email.map { ["email": SummaryAnswer(text: "E.", template: nil, preset: "p", model: "m", createdMs: $0)] } ?? [:])
        }
        let earlier = UUID(), asked = PendingReveal(kind: "email", run: UUID())
        let before = WrittenAnswer(run: earlier, createdMs: 200), own = WrittenAnswer(run: asked.run, createdMs: 300)
        #expect(asked.step(file: file(100), running: true, written: nil) == .wait)
        #expect(asked.step(file: file(200), running: true, written: before) == .wait, "the earlier run's answer, read after the click")
        #expect(asked.step(file: file(300), running: false, written: own) == .reveal)
        #expect(asked.step(file: file(200), running: false, written: own) == .wait, "saved, and the file not read again yet")
        #expect(asked.step(file: file(200), running: false, written: before) == .drop, "failed or cancelled")
        #expect(asked.step(file: nil, running: false, written: nil) == .drop)
        // A scroll deferred to layout belongs to this note and run. An identical kind or outcome is not enough.
        let target = asked.target(note: "1", file: file(300), running: false, written: own)
        #expect(target?.step == .reveal)
        #expect(asked.target(note: "1", file: file(200), running: false, written: own) == nil)
        #expect(asked.target(note: "2", file: file(300), running: false, written: own) != target)
        let other = PendingReveal(kind: "email", run: earlier)
        #expect(other.target(note: "1", file: file(200), running: false, written: before) != target)
    }

    // spec: summary R15: the email asked for again, while the read of the one asked for before it is held across the click,
    // waits for its own run's answer: that earlier read, and a tick saved and read meanwhile, never bring it into view
    @Test(.timeLimit(.minutes(1))) func aFollowUpAskedForAgainWaitsForItsOwnRunsAnswer() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = writer(), runtime = try summaryRuntime(dir, model: model), summary = runtime.noteSummary
        let id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let window = try await page(runtime, id, height: 2600); defer { window.close() }
        func turns() async throws {
            for _ in 0..<10 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }; try await Task.sleep(for: .milliseconds(15)) }
        }
        try await write(runtime, window, id)
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpEmailMac()))
        // The waits read the runtime, not the window's tree, which a walk on every turn would hold from the tests beside this one.
        try await waitUntil {
            if case .file(let file)? = summary.file(id) { file.followUps["email"] != nil && summary.revealing[id] == nil } else { false }
        }
        // The email asked for again, its read held: the page still shows the first email at the next click.
        let held = HeldReads()
        summary.reader = held.read(runtime.recording.store)
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpEmailMac()))
        try await waitUntil { runtime.summaries.saved[id] == 3 && runtime.summaries.running[id] == nil && held.count == 1 }
        model.hold()
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpEmailMac()))
        try await waitUntil { runtime.summaries.running[id] != nil }
        let asked = try #require(summary.revealing[id])
        held.release(0) // the earlier run's email is read now
        try await waitUntil {
            if case .file(let file)? = summary.file(id) { file.followUps["email"]?.createdMs == runtime.summaries.written[id]?.createdMs } else { false }
        }
        #expect(pressAccessibilityElement(window, label: "Book the venue (0:01)")) // a tick, saved and read while the run goes on
        try await waitUntil { runtime.summaries.saved[id] == 4 && held.count == 2 }
        held.release(1)
        try await waitUntil { if case .file(let file)? = summary.file(id) { file.summary?.text.contains("- [x] Book the venue") == true } else { false } }
        try await turns()
        #expect(summary.revealing[id] == asked, "an earlier run's answer and a tick leave it waiting")
        model.release()
        try await waitUntil { runtime.summaries.saved[id] == 5 && runtime.summaries.running[id] == nil && held.count == 3 }
        try await turns()
        #expect(summary.revealing[id] == asked, "saved, not read yet")
        held.release(2)
        try await waitUntil { summary.revealing[id] == nil }
        #expect(runtime.summaries.written[id]?.run == asked.run)
    }

    // spec: summary R15. At the last paragraph of a long reply the reader can return in one step, even
    // when the lazy stack has released both the heading and the original follow-up controls.
    @Test(.timeLimit(.minutes(1))) func theEndOfALongAnswerReturnsToItsOwnActionWithoutWritingAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let long = (0..<100).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        let model = FakeTextModel(reply: { _, _ in .success(long) })
        let runtime = try summaryRuntime(dir, model: model)
        let id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let window = try await page(runtime, id, width: 420, height: 500)
        defer { window.close() }
        try await write(runtime, window, id)
        #expect(runtime.summaries.followUp(id, "email") == nil)
        try await waitUntil { runtime.summaries.saved[id] == 2 && runtime.summaries.running[id] == nil }
        try await waitUntil { if case .file(let file)? = runtime.noteSummary.file(id) { file.followUps["email"] != nil } else { false } }
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        let content = try #require(window.contentView)
        let scroll = try #require(scrolls(content).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        // The return button itself contains the name of the original action. Match the whole
        // label and the visible scroll area, including the pinned header at the end.
        func visible(_ label: String) -> Bool {
            let clip = scroll.contentView, bounds = window.convertToScreen(clip.convert(clip.bounds, to: nil))
            return accessibilityFrames(window) { $0.role == "AXButton" && $0.label == label }
                .contains { bounds.contains(CGPoint(x: $0.midX, y: $0.midY)) }
        }
        func end() -> Bool {
            let clip = scroll.contentView
            let bottom = (scroll.documentView?.frame.height ?? 0) - clip.bounds.height
            clip.scroll(to: NSPoint(x: 0, y: max(0, bottom)))
            scroll.reflectScrolledClipView(clip)
            return visible(S.summaryCopyEmail()) && !visible(S.summaryFollowUpEmailMac())
        }
        try await waitUntil(end)
        let count = model.requests.count
        let back = S.summaryReturnControls(S.summaryFollowUpEmailMac())
        try await waitUntil { visible(back) }
        try #require(pressAccessibilityElement(window, label: back))
        try await waitUntil { visible(S.summaryFollowUpEmailMac()) && visible(S.summaryFollowUpActionsMac()) }
        #expect(model.requests.count == count)
    }

    // spec: summary R15: a follow-up asked for on a note that is left before its answer is saved comes into view once that
    // note shows again with its answer read, and is let go
    @Test(.timeLimit(.minutes(1))) func aFollowUpAskedForComesIntoViewWhenItsNoteShowsAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let long = (0..<80).map { "Point \($0)." }.joined(separator: "\n\n") // the email's answer starts far below
        let model = FakeTextModel(reply: { system, _ in .success(testFollowUp(system) == "email" ? emailText : long) })
        let runtime = try summaryRuntime(dir, model: model), summary = runtime.noteSummary
        let first = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."]), second = try await readySummaryNote(runtime)
        runtime.summaries.write(first, template: "general")
        try await waitUntil { runtime.summaries.saved[first] == 1 && runtime.summaries.running[first] == nil }
        runtime.appSettings.keep { $0.welcomed = true }
        await runtime.library.reload()
        await runtime.library.select(first)
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NotePage(runtime: runtime, library: runtime.library))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        func emailHeading() -> Bool { nodes(window, role: "AXHeading").contains { $0.label == followUpName("email") } }
        try await waitUntil { if case .file(let file)? = summary.file(first) { file.summary != nil } else { false } }
        try await waitUntil { shows(window, S.summaryRewrite()) }
        model.hold()
        // As the follow-up's button asks, which sits under the long summary, out of view.
        #expect(runtime.summaries.followUp(first, "email") == nil)
        summary.revealing[first] = PendingReveal(kind: "email", run: try #require(runtime.summaries.tokens[first]))
        #expect(!emailHeading())
        await runtime.library.select(second)
        try await waitUntil { summary.file(second) != nil }
        model.release()
        try await waitUntil { runtime.summaries.saved[first] == 2 && runtime.summaries.running[first] == nil }
        #expect(summary.revealing[first] != nil && runtime.summaries.problems[first] == nil, "asked for on the note's page, which is not shown")
        await runtime.library.select(first)
        try await waitUntil { if case .file(let file)? = summary.file(first) { file.followUps["email"] != nil } else { false } }
        try await waitUntil { summary.revealing[first] == nil }
        try await waitUntil { emailHeading() }
        // The controls live above the reply in a lazy stack. Return in one step without
        // sending another request, even after the note was closed and reopened.
        let count = model.requests.count
        try #require(pressAccessibilityElement(window, label: S.summaryReturnControls(S.summaryFollowUpEmailMac())))
        try await waitUntil { shows(window, S.summaryFollowUpEmailMac()) && shows(window, S.summaryFollowUpActionsMac()) }
        #expect(model.requests.count == count)
    }

    // spec: summary R16: under Increase Contrast the answers' card keeps its outline, drawn once around the answers: its left
    // edge, down the length of the answers in view, is the text's colour, and without it the card's own
    @Test(.timeLimit(.minutes(1))) func theAnswersCardIsOutlinedUnderIncreaseContrast() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        func edge(_ strong: Bool) async throws -> (dark: Int, rows: Int) {
            let window = try await page(runtime, id, strong: strong); defer { window.close() }
            if runtime.summaries.saved[id] == nil { try await write(runtime, window, id) } else { try await waitUntil { shows(window, S.summaryRewrite()) } }
            for _ in 0..<10 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }; try await Task.sleep(for: .milliseconds(15)) }
            let scroll = try #require(accessibilityFrames(window) { $0.role == "AXScrollArea" }.first)
            let inWindow = window.convertFromScreen(scroll), view = try #require(window.contentView)
            let image = try #require(NSBitmapImageRep(data: try windowImage(window))), scale = CGFloat(image.pixelsWide) / view.bounds.width
            // One column half a point inside the card's left edge, from a little under its top to a little above its bottom.
            let x = Int((inWindow.minX + 0.5) * scale)
            let rows = Array(Int((view.bounds.height - inWindow.maxY + 12) * scale)..<Int((view.bounds.height - inWindow.minY - 12) * scale))
            let dark = rows.filter { row in
                guard let colour = image.colorAt(x: x, y: row)?.usingColorSpace(.sRGB) else { return false }
                return colour.alphaComponent > 0.5 && colour.redComponent < 0.6 // drawn, and dark: not the window's clear
            }.count
            return (dark, rows.count)
        }
        let plain = try await edge(false), strong = try await edge(true)
        #expect(plain.dark == 0, "no outline without Increase Contrast: \(plain)")
        #expect(strong.rows > 50 && strong.dark > strong.rows * 3 / 4, "an outline down the card's edge: \(strong)")
    }

    // spec: summary R16 R21: every control of Summary has a label VoiceOver reads
    @Test(.timeLimit(.minutes(1))) func everyControlHasALabel() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), id = try await readySummaryNote(runtime, lines: ["We ship on Friday.", "I book it."])
        let window = try await page(runtime, id, height: 1400); defer { window.close() }
        try await write(runtime, window, id)
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpActionsMac()))
        try await waitUntil { runtime.summaries.saved[id] == 2 && shows(window, S.summaryFollowUpActions()) }
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpEmailMac()))
        try await waitUntil { runtime.summaries.saved[id] == 3 && shows(window, S.summaryOpenMailMac()) }
        let controls = ["AXButton", "AXCheckBox", "AXPopUpButton"].flatMap { nodes(window, role: $0) }
        #expect(controls.count >= 11, "the template, Write again, three Copy, two follow-ups, Open in mail app, three boxes")
        #expect(controls.allSatisfy { !$0.label.isEmpty }, "\(controls.filter { $0.label.isEmpty }.map(\.line))")
        let copies = nodes(window, role: "AXButton").map(\.label).filter { $0.hasPrefix(S.summaryCopy()) }
        #expect(copies.sorted() == [S.summaryCopyActions(), S.summaryCopyEmail(), S.summaryCopySummaryMac()].sorted(), "each Copy says what it takes")
    }

    // spec: summary R2: the row offers the languages `title.languages` names, and with Apple's model only those it writes; a
    // choice it does not offer, kept from another engine, shows and runs as the call's own; another engine offers all three
    @Test(.timeLimit(.minutes(1))) func withAppleIntelligenceTheRowOffersOnlyTheLanguagesItWrites() async throws {
        let all = ["en": "English", "ru": "Russian", "es": "Spanish"]
        #expect(offeredLanguages(named: all, writes: nil) == ["en", "ru", "es"])
        #expect(offeredLanguages(named: all, writes: ["de", "en", "es"]) == ["en", "es"])
        #expect(offeredLanguages(named: ["en": "English", "es": "Spanish"], writes: nil) == ["en", "es"], "only what the config names")
        #expect(shownLanguage(picked: "ru", offered: ["en", "es"]) == nil && shownLanguage(picked: "es", offered: ["en", "es"]) == "es")
        #expect(shownLanguage(picked: nil, offered: ["en", "es"]) == nil)
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(languages: ["en", "es"]), runtime = try summaryRuntime(dir, model: model), prompt = runtime.engines.config.prompt
        let id = try await readySummaryNote(runtime)
        runtime.ui.pickedLanguages[id] = "ru" // chosen while another engine wrote
        let window = try await page(runtime, id); defer { window.close() }
        func language() -> String? { accessibilityNodes(window).first { $0.role == "AXPopUpButton" && $0.label == S.summaryLanguage() }?.value }
        #expect(language() == S.summaryLanguageCall())
        try await write(runtime, window, id)
        #expect(model.requests.last?.system == prompt.systemText(try #require(runtime.templates.instructions("general"))), "the call's own: none named")
        #expect(runtime.ui.pickedLanguages[id] == "ru", "kept for an engine that offers it")
        #expect(await runtime.engines.choose("ollama"))
        try await waitUntil { language() == S.settingsLanguageRussian() }
    }

    // spec: summary R2 R14 R15 R23: the Language beside the template starts at the call's own; the one chosen there names the
    // language of Write summary and the follow-ups, never of Suggest speaker names, which names only the transcript's
    @Test(.timeLimit(.minutes(1))) func theLanguageChosenNamesTheSummaryAndFollowUpsButNotSpeakerNames() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = speakersWriter(Shared(automaticSpeakerName("p2") + ": Ana Ruiz"))
        let runtime = try summaryRuntime(dir, model: model), id = try await speakersNote(runtime), prompt = runtime.engines.config.prompt
        let window = try await page(runtime, id); defer { window.close() }
        func language() -> String? { accessibilityNodes(window).first { $0.role == "AXPopUpButton" && $0.label == S.summaryLanguage() }?.value }
        #expect(language() == S.summaryLanguageCall())
        runtime.ui.pickedLanguages[id] = "ru" // as the pop-up's choice sets it
        try await waitUntil { language() == S.settingsLanguageRussian() }
        try await write(runtime, window, id)
        #expect(model.requests.last?.system == prompt.systemText(try #require(runtime.templates.instructions("general")), language: "Russian"))
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpActionsMac()))
        try await waitUntil { runtime.summaries.saved[id] == 2 && runtime.summaries.running[id] == nil }
        let actions = try #require(prompt.followUps.first { $0.id == "actions" }), speakers = try #require(prompt.speakers)
        let role = try #require(actions.system)
        #expect(model.requests.last?.system == prompt.forFollowUp(actions.id).systemText(actions.instructions, language: "Russian"))
        #expect(model.requests.last?.system.hasPrefix(role + "\n\n") == true)
        #expect(pressAccessibilityElement(window, label: S.summarySpeakers()))
        try await waitUntil { runtime.summaries.saved[id] == 3 && runtime.summaries.running[id] == nil }
        #expect(model.requests.last?.system == prompt.systemText(speakers.instructions), "the transcript's, which is none")
        #expect(language() == S.settingsLanguageRussian(), "the choice stays")
    }

    // spec: summary R23: Suggest speaker names is offered beside the follow-ups while a speaker other than Me still has the
    // name Delia gave it; its answer is saved as `speakers` and never shown as one of the page's answers, and the line under
    // the follow-ups says its names are beside the speakers, or that it suggested none; once every speaker is named, neither
    // the button nor the line shows
    @Test(.timeLimit(.minutes(1))) func suggestSpeakerNamesIsOfferedWhileASpeakerHasDeliasName() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let answer = Shared(automaticSpeakerName("p2") + ": Ana Ruiz")
        let runtime = try summaryRuntime(dir, model: speakersWriter(answer)), id = try await speakersNote(runtime)
        let window = try await page(runtime, id); defer { window.close() }
        try await write(runtime, window, id)
        try await waitUntil { shows(window, S.summarySpeakers()) }
        #expect(!shows(window, S.summarySpeakersShown()) && !shows(window, S.summarySpeakersNone()))
        #expect(pressAccessibilityElement(window, label: S.summarySpeakers()))
        try await waitUntil { runtime.summaries.saved[id] == 2 && shows(window, S.summarySpeakersShown()) }
        #expect(try await saved(runtime, id)?.followUps["speakers"]?.text == answer.value)
        #expect(!shows(window, "Ana Ruiz"), "the speakers answer is not one of the page's answers")
        answer.value = "None"
        #expect(pressAccessibilityElement(window, label: S.summarySpeakers()))
        try await waitUntil { runtime.summaries.saved[id] == 3 && shows(window, S.summarySpeakersNone()) && !shows(window, S.summarySpeakersShown()) }
        try await renameByHand(runtime, id, "p2", "Ana")
        #expect(shows(window, S.summarySpeakers()), "Person 3 is still to name")
        try await renameByHand(runtime, id, "p3", "Bo")
        try await waitUntil { !shows(window, S.summarySpeakers()) && !shows(window, S.summarySpeakersNone()) }
    }

    // spec: summary R23 note R19: a suggested name shows once, on its speaker's first line the transcript shows, as a button
    // named for the speaker and the name, VoiceOver's action of that line; only a click gives it, as a rename that sets the
    // note's edited, and a speaker renamed since, by that click or by hand, loses its suggestion
    @Test(.timeLimit(.minutes(1))) func aSuggestedNameShowsOnItsSpeakersFirstLineAndOnlyAClickGivesIt() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let p2 = automaticSpeakerName("p2"), p3 = automaticSpeakerName("p3")
        let answer = Shared(p2 + ": Ana Ruiz\n" + p3 + ": Tom Becker")
        let runtime = try summaryRuntime(dir, model: speakersWriter(answer)), id = try await speakersNote(runtime), runner = runtime.summaries
        runner.write(id, template: "general"); await runner.runs[id]?.value
        runner.followUp(id, "speakers"); await runner.runs[id]?.value
        runtime.noteSummary.open(id)
        try await waitUntil { if case .file(let file)? = runtime.noteSummary.file(id) { file.followUps["speakers"] != nil } else { false } }
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TranscriptView(runtime: runtime, noteID: id, editable: true))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0))
        window.orderFrontRegardless() // a window of the test process, off screen; no input
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let ana = S.noteSpeakerSuggest("Ana Ruiz", p2), tom = S.noteSpeakerSuggest("Tom Becker", p3)
        try await waitUntil { lineActions(window, "0:01").contains(ana) && lineActions(window, "0:02").contains(tom) }
        #expect(!lineActions(window, "0:03").contains(ana) && !lineActions(window, "0:04").contains(tom), "once, on the first line")
        #expect(lineActions(window, "0:00").allSatisfy { $0 != ana && $0 != tom }, "never for Me")
        let before = try await runtime.recording.store.load(id)
        #expect(before.body.edited != true && before.body.speakers.map(\.name) == [automaticSpeakerName("me"), p2, p3], "nothing named by itself")
        #expect(performAccessibilityAction(window, label: "0:01", action: ana))
        try await waitUntil { !lineActions(window, "0:01").contains(ana) && lineActions(window, "0:02").contains(tom) }
        let named = try await runtime.recording.store.load(id)
        #expect(named.body.edited == true && named.body.speakers.first { $0.id == "p2" }?.name == "Ana Ruiz")
        try await renameByHand(runtime, id, "p3", "Tomás")
        try await waitUntil { !lineActions(window, "0:02").contains(tom) }
    }

    // spec: summary R21: the draft is addressed to the call's people who are addresses, as saved, and only to them
    @Test(.timeLimit(.minutes(1))) func aDraftIsAddressedToThePeopleWhoAreAddresses() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir, model: writer()), id = try await readySummaryNote(runtime)
        for name in ["Ana Ruiz", "ana@example.com", "bo@example.org"] { runtime.people.add(id, name) }
        let window = try await page(runtime, id, height: 1600); defer { window.close() }
        try await write(runtime, window, id)
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpEmailMac()))
        try await waitUntil { shows(window, S.summaryOpenMailMac()) }
        #expect(pressAccessibilityElement(window, label: S.summaryOpenMailMac()))
        try await waitUntil { runtime.opened.count == 1 }
        #expect(runtime.opened.last?.absoluteString.hasPrefix("mailto:ana%40example.com,bo%40example.org?subject=Next%20steps&body=") == true)
    }

    // spec: summary R21: the draft waits for the people still being saved, also when another note opens meanwhile: an address
    // removed before the click is no recipient, the draft is the clicked note's, and a removal that failed opens nothing
    @Test(.timeLimit(.minutes(1))) func aDraftWaitsForThePeopleStillSavingAlsoWhenAnotherNoteOpens() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = PeopleHold(), failing = Shared(false)
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
            if failing.value, url.lastPathComponent == "meeting.json" { throw POSIXError(.EIO) }
            try writeAtomic(data, to: url)
        }, textModel: writer())
        holding.install(runtime.people)
        let id = try await readySummaryNote(runtime), other = try await readySummaryNote(runtime)
        #expect(await runtime.people.add(id, "ana@example.com").value)
        #expect(await runtime.people.add(id, "bo@example.org").value)
        let window = try await page(runtime, id, height: 1600); defer { window.close() }
        try await write(runtime, window, id)
        #expect(pressAccessibilityElement(window, label: S.summaryFollowUpEmailMac()))
        try await waitUntil { shows(window, S.summaryOpenMailMac()) }
        holding.value = true
        runtime.people.remove(id, "ana@example.com")
        try await waitUntil { holding.held == 1 }
        #expect(pressAccessibilityElement(window, label: S.summaryOpenMailMac()))
        // Another note opens while the removal saves.
        let opening = Task { await runtime.library.select(other) }, reading = Task { await runtime.people.open(other) }
        try await waitUntil { runtime.people.noteID == other }
        try await Task.sleep(for: .milliseconds(50))
        #expect(runtime.opened.isEmpty, "the draft waits for the removal")
        holding.value = false
        try await waitUntil { runtime.opened.count == 1 }
        await opening.value; await reading.value
        #expect(runtime.opened.last?.absoluteString.hasPrefix("mailto:bo%40example.org?subject=Next%20steps&body=") == true)
        // A removal that fails opens nothing, and the page says why.
        failing.value = true
        runtime.people.remove(id, "bo@example.org")
        #expect(pressAccessibilityElement(window, label: S.summaryOpenMailMac()))
        try await waitUntil { shows(window, S.peopleUnsavedMac()) }
        #expect(runtime.opened.count == 1)
    }
}

// spec: ask R8: a source's link is its place among its row's sources, as the row draws it, and a click on it, through the
// handler the row installs, opens that source's call at its time; a time's, a web or a file link opens no source
@MainActor @Test func aSourcesLinkOpensItsOwnCallAtItsTime() throws {
    let link = try #require(sourceLink(1))
    #expect(sourceIndex(link) == 1)
    let others = ["delia-time:42000", "https://example.com/delia-source:0", "file:///tmp/delia-source:1"].compactMap(URL.init(string:))
    #expect(others.count == 3 && others.allSatisfy { sourceIndex($0) == nil })
    let first = AskSource(call: 2, time: "0:07", ms: 7000), second = AskSource(call: 1, time: "1:05", ms: 65000)
    let runs = [SummaryRun("Ship "), SummaryRun("2", source: first), SummaryRun(" and pay "), SummaryRun("1", source: second), SummaryRun(".")]
    let opened = Shared<[AskSource]>([])
    let row = AnswerRowView(row: AnswerRow(id: 0, kind: .paragraph(runs)), tick: nil, time: nil,
                            source: AnswerSources(name: { _ in "" }, open: { opened.value.append($0) }))
    let text = row.shown(runs, links: false)
    #expect(String(text.characters) == "Ship [2] and pay [1].")
    let links = text.runs.compactMap(\.link)
    #expect(links == [sourceLink(0), sourceLink(1)].compactMap { $0 })
    for url in links { _ = row.follow(url, in: runs) }
    #expect(opened.value == [first, second])
    for url in others { _ = row.follow(url, in: runs) }
    #expect(opened.value == [first, second])
}

// spec: ask R8, summary R16 R22
@MainActor @Test func aCitedPointKeepsTheSourceTimeAndCodeInsideEmphasis() throws {
    let answer = "At (0:04) **open [notes](0:32) with `run [2]`** [1]"
    guard case .paragraph(let runs)? = summaryBlocks(answer, sources: 2).first else {
        Issue.record("No paragraph")
        return
    }
    let opened = Shared<[AskSource]>([])
    let row = AnswerRowView(row: AnswerRow(id: 0, kind: .paragraph(runs)), tick: nil, time: nil,
                            source: AnswerSources(name: { _ in "" }, open: { opened.value.append($0) }))
    let text = row.shown(runs, links: false)
    #expect(String(text.characters) == "At (0:04) open [notes](0:32) with run [2] [1]")
    let code = try #require(text.runs.first { $0.inlinePresentationIntent?.contains(.code) == true })
    #expect(code.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
    #expect(String(text[code.range].characters) == "run [2]")
    let links = text.runs.compactMap(\.link)
    #expect(links.count == 1)
    for url in links { _ = row.follow(url, in: runs) }
    #expect(opened.value == [AskSource(call: 1, time: "0:04", ms: 4000)])
}
