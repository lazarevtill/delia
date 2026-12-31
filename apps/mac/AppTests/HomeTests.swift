import AppKit
import DeliaAudio
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import SwiftUI
import Synchronization
import Testing

// spec: setup R13 R14 calendar R16: the sidebar is Home, Meetings and Notes, with a calendar for Meetings, a note shows under
// Notes, and the run check names the welcome screen, Home, Meetings, Notes and a note
@Test func theSidebarIsHomeMeetingsAndNotesAndANoteShowsUnderNotes() {
    #expect(Page.allCases == [.home, .meetings, .notes])
    #expect(Page.meetings.title == S.pageMeetings() && Page.meetings.symbol == "calendar")
    #expect(Selection.page(.home).sidebarPage == .home && Selection.page(.notes).sidebarPage == .notes)
    #expect(Selection.page(.meetings).sidebarPage == .meetings && Selection.note("n1").sidebarPage == .notes)
    #expect(windowReport(welcomed: false, selection: .note("n1")) == "welcome")
    #expect(windowReport(welcomed: true, selection: nil) == "home")
    #expect(windowReport(welcomed: true, selection: .page(.meetings)) == "meetings")
    #expect(windowReport(welcomed: true, selection: .page(.notes)) == "notes")
    #expect(windowReport(welcomed: true, selection: .note("n1")) == "note")
}

// spec: setup R13 R16: Get started asks for the microphone, then for the call's sound, then leaves the welcome screen;
// a second click while it asks starts nothing
@MainActor @Test func getStartedAsksTheMicrophoneThenTheCallSoundThenFinishes() async {
    let ui = UIState()
    var asked: [(CaptureSource, WelcomeStep)] = [], finished = 0
    #expect(ui.welcomeStep == .intro)
    await getStarted(ui, ask: { source in
        asked.append((source, ui.welcomeStep))
        if source == .microphone { await getStarted(ui, ask: { _ in asked.append((.system, .intro)) }) }
    })
    #expect(asked.map(\.0) == [.microphone, .system] && asked.map(\.1) == [.microphone, .callSound])
    #expect(ui.welcomeStep == .assistants && finished == 0)
    finishWelcomeChoice(ui, finish: { finished += 1 })
    finishWelcomeChoice(ui, finish: { finished += 10 }, open: { finished += 100 })
    #expect(finished == 1 && ui.welcomeStep == .finishing)
    let another = UIState()
    await getStarted(another, ask: { _ in })
    var opened = 0
    finishWelcomeChoice(another, finish: { finished += 1 }, open: { opened += 1 })
    finishWelcomeChoice(another, finish: { finished += 10 }, open: { opened += 10 })
    #expect(finished == 2 && opened == 1)
}

private func steps(_ states: [String: StepState]) -> [(String, StepState)] {
    ["os-version", "disk-space", "mic-test", "system-audio-test", "model-parakeet", "load-parakeet", "model-diarizer", "load-diarizer"]
        .map { ($0, states[$0] ?? .done) }
}

// spec: setup R20 R21: one card, the most important problem first, with at most one button; a waiting permission step
// or the call's sound turned off is no problem
@MainActor @Test func homeShowsOneProblemCardMostImportantFirst() {
    let fine = steps([:])
    #expect(homeProblem(microphoneDenied: false, callSoundDenied: false, recordCallSound: true, steps: fine) == nil)
    #expect(homeProblem(microphoneDenied: false, callSoundDenied: false, recordCallSound: true,
                        steps: steps(["mic-test": .waitingForUser, "model-parakeet": .running])) == nil)
    let download = steps(["model-parakeet": .failed(S.setupFailModelDownload()), "model-diarizer": .failed(S.setupFailModelDownload())])
    #expect(homeProblem(microphoneDenied: false, callSoundDenied: false, recordCallSound: true, steps: download)
            == HomeProblem(text: S.homeProblemDownload(), action: .retry(["model-parakeet", "model-diarizer"])))
    #expect(homeProblem(microphoneDenied: true, callSoundDenied: true, recordCallSound: true, steps: download)
            == HomeProblem(text: S.homeProblemMicrophone(), action: .openSettings(.microphone)))
    #expect(homeProblem(microphoneDenied: false, callSoundDenied: true, recordCallSound: true, steps: download)
            == HomeProblem(text: S.homeProblemCallSound(), action: .openSettings(.system)))
    #expect(homeProblem(microphoneDenied: false, callSoundDenied: true, recordCallSound: false, steps: fine) == nil)
    // The Mac's sound system not responding: the microphone fix's own sentence, with no button, before a failed step.
    #expect(homeProblem(microphoneDenied: false, callSoundDenied: false, recordCallSound: true, soundSystemStopped: true, steps: download)
            == HomeProblem(text: S.captureSoundSystem(), action: nil))
    #expect(homeProblem(microphoneDenied: true, callSoundDenied: false, recordCallSound: true, soundSystemStopped: true, steps: fine)
            == HomeProblem(text: S.homeProblemMicrophone(), action: .openSettings(.microphone)))
    let space = steps(["disk-space": .failed(S.setupFailSpace("2.0 GB", "0.5 GB")), "model-parakeet": .skipped])
    #expect(homeProblem(microphoneDenied: false, callSoundDenied: false, recordCallSound: true, steps: space)
            == HomeProblem(text: S.homeProblemSpace(), action: .retry(["disk-space"])))
    let load = steps(["load-parakeet": .failed(S.setupFailModelOpen()), "disk-space": .failed(S.setupFailSpaceUnknown())])
    #expect(homeProblem(microphoneDenied: false, callSoundDenied: false, recordCallSound: true, steps: load)
            == HomeProblem(text: S.homeProblemGettingReady(), action: .retry(["disk-space", "load-parakeet"])))
}

// spec: setup R13 R21: one quiet line while the automatic steps run, never a count; "Ready" once when they finish during
// this launch; nothing when they were ready at launch or one failed
@MainActor @Test func gettingReadyIsOneLineThenReadyOnce() {
    let running = steps(["os-version": .done, "disk-space": .done, "mic-test": .waitingForUser, "model-parakeet": .running,
                         "load-parakeet": .pending, "model-diarizer": .pending, "load-diarizer": .pending])
    #expect(readyLine(steps: running, percent: { $0 == "model-parakeet" ? 50 : nil }, readyAtLaunch: false) == .preparing(2.5 / 6))
    #expect(readyLine(steps: running, percent: { _ in nil }, readyAtLaunch: true) == .preparing(2 / 6))
    let done = steps(["mic-test": .waitingForUser, "model-diarizer": .skipped, "load-diarizer": .skipped])
    #expect(readyLine(steps: done, percent: { _ in nil }, readyAtLaunch: false) == .ready)
    #expect(readyLine(steps: done, percent: { _ in nil }, readyAtLaunch: true) == .hidden)
    let failed = steps(["model-parakeet": .failed(S.setupFailModelDownload()), "load-parakeet": .pending])
    #expect(readyLine(steps: failed, percent: { _ in nil }, readyAtLaunch: false) == .hidden)
}

// spec: setup R13, summary R30: On this Mac's download shows in the same line, only once setup's own line is over: after "Ready"
// faded, or at once at a launch that was ready; never over a failed step's card
@MainActor @Test func onThisMacsDownloadShowsOnceSetupsLineIsOver() {
    let running = steps(["model-parakeet": .running, "load-parakeet": .pending]), done = steps([:])
    #expect(readyLine(steps: running, percent: { _ in nil }, readyAtLaunch: false, summaries: 40) == .preparing(4.0 / 6))
    #expect(readyLine(steps: done, percent: { _ in nil }, readyAtLaunch: false, summaries: 40) == .ready)
    #expect(readyLine(steps: done, percent: { _ in nil }, readyAtLaunch: false, faded: true, summaries: 40) == .summaries(40))
    #expect(readyLine(steps: done, percent: { _ in nil }, readyAtLaunch: true, summaries: 40) == .summaries(40))
    #expect(readyLine(steps: done, percent: { _ in nil }, readyAtLaunch: false, faded: true) == .hidden)
    let failed = steps(["load-parakeet": .failed(S.setupFailModelOpen())])
    #expect(readyLine(steps: failed, percent: { _ in nil }, readyAtLaunch: true, summaries: 40) == .hidden)
}

// spec: setup R13: closing the main window while Settings is open keeps Delia in the Dock, and closing the last one leaves it
@MainActor @Test func theDockStaysWhileTheMainWindowOrSettingsIsOpen() {
    func titled() -> NSWindow {
        let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.orderFront(nil); return w
    }
    let main = titled(), settings = titled()
    defer { main.close(); settings.close() }
    #expect(windowKeepsDock([main, settings], closing: main))
    #expect(windowKeepsDock([main, settings], closing: settings))
    #expect(!windowKeepsDock([main], closing: main))
    let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 100, height: 30), styleMask: [.titled], backing: .buffered, defer: false)
    panel.orderFront(nil); defer { panel.close() }
    #expect(!windowKeepsDock([main, panel], closing: main))
}

// spec: ask R3: Home shows Ask only once the library holds a ready call: a draft, a recording and a note being written are none
@MainActor @Test(.timeLimit(.minutes(1))) func askShowsOnlyOnceACallIsReady() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), library = runtime.library, store = runtime.recording.store
    #expect(library.callIDs.isEmpty)
    library.noteChanged(try await store.create(startMs: 1, title: "Draft", startLocal: "2026-11-18 09:00", status: .ready))
    var call = try await store.create(startMs: 2, title: "Call", startLocal: "2026-11-18 10:00", status: .recording)
    library.noteChanged(call)
    #expect(library.callIDs.isEmpty)
    call.header.status = .processing; call.header.recorded = [.microphone]; call.header.endMs = 60002
    call = try await store.save(call); library.noteChanged(call)
    #expect(library.callIDs.isEmpty)
    call.header.status = .ready
    library.noteChanged(try await store.save(call))
    #expect(library.callIDs == ["2"])
}


/// The main window on Home, off screen, once Recent notes shows; Get started was clicked.
@MainActor private func homeWindow(_ runtime: AppRuntime) async throws -> NSWindow {
    runtime.appSettings.keep { $0.welcomed = true }
    runtime.library.selection = .page(.home)
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: runtime, library: runtime.library)))
    window.setContentSize(NSSize(width: 1100, height: 1400))
    window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
    NSApp.finishLaunching(); askOwnAccessibility()
    try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), S.homeRecent()) }
    return window
}
/// Whether the button labelled `label` can be pressed; nil when there is none.
@MainActor private func enabled(_ window: NSWindow, _ label: String) -> Bool? {
    var found: Bool?
    _ = accessibilityNodes(window, stop: { node, object in
        guard node.role == "AXButton", node.label == label else { return false }
        found = object.value(forKey: "accessibilityEnabled") as? Bool; return true
    })
    return found
}
/// Holds the devices' start at `hold()` until `release()`, with a continuation, never a thread.
final class StartHold: Sendable {
    private let state = Mutex<(entered: Bool, released: Bool, waiter: CheckedContinuation<Void, Never>?)>((false, false, nil))
    var entered: Bool { state.withLock { $0.entered } }
    func hold() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let go = state.withLock { s -> Bool in s.entered = true; if s.released { return true }; s.waiter = waiter; return false }
            if go { waiter.resume() }
        }
    }
    func release() { state.withLock { s -> CheckedContinuation<Void, Never>? in s.released = true; defer { s.waiter = nil }; return s.waiter }?.resume() }
}
/// A meeting under way with a link and two people, one later today, one that ended and one tomorrow, by the real clock.
private func todaysMeetings() -> [RawEvent] {
    let now = nowMs(), end = localDayEnd(now), later = now + (end - now) / 2
    return [calendarMeeting("ended", "Standup done", start: now - 2 * calendarHour, end: now - calendarHour),
            calendarMeeting("sync", "Weekly sync", start: now - 10 * calendarMinute, end: now + 20 * calendarMinute, link: true, people: ["Ana Ruiz", "Bob Lee"]),
            calendarMeeting("plan", "Planning", start: later, end: later + calendarMinute),
            calendarMeeting("tomorrow", "Tomorrow's call", start: end + calendarHour, end: end + 2 * calendarHour)]
}

/// Home's meetings in windows of the test process, one window at a time (calendar R11).
@MainActor @Suite(.serialized) struct MeetingsViewTests {
    // spec: calendar R11: the day's meetings that have not ended, by start, each with its time, Now once started, Video call
    // with a link, its people and Record named with its title, which records that meeting
    @Test(.timeLimit(.minutes(1))) func homeListsTodaysMeetingsThatHaveNotEnded() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false)
        try await allowCalendar(runtime, todaysMeetings())
        var recorded: [String] = []
        runtime.calendar.recordMeeting = { recorded.append($0) } // nothing records in the test process
        let window = try await homeWindow(runtime); defer { window.close() }
        try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), S.calendarMeetings()) }
        let all = accessibilityNodes(window), texts = all.map { $0.label.isEmpty ? $0.value : $0.label }
        #expect(UIRunCheckRules.shows(all, "Weekly sync") && UIRunCheckRules.shows(all, "Planning") && UIRunCheckRules.shows(all, "Ana Ruiz, Bob Lee"))
        #expect(!UIRunCheckRules.shows(all, "Standup done") && !UIRunCheckRules.shows(all, "Tomorrow's call"))
        #expect(texts.filter { $0 == S.calendarMeetingNow() }.count == 1 && texts.filter { $0 == S.calendarMeetingCall() }.count == 1)
        #expect(texts.firstIndex(of: "Weekly sync")! < texts.firstIndex(of: "Planning")!, "by start")
        #expect(enabled(window, S.calendarMeetingRecord("Weekly sync")) == true && enabled(window, S.calendarMeetingRecord("Planning")) == true)
        #expect(pressAccessibilityElement(window, label: S.calendarMeetingRecord("Planning")))
        try await waitUntil { recorded.count == 1 }
        #expect(recorded.first?.hasPrefix("plan:") == true)
    }

    // spec: calendar R11: each meeting with the titles of the listed meetings that share some of its time, one quiet line under
    // its people, so a double booking shows; one that only touches another overlaps none
    @Test(.timeLimit(.minutes(1))) func eachMeetingNamesTheListedMeetingsItOverlaps() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), now = nowMs()
        try await allowCalendar(runtime, [
            calendarMeeting("design", "Design review", start: now - 10 * calendarMinute, end: now + 20 * calendarMinute, people: ["Ana Ruiz"]),
            calendarMeeting("client", "Client call", start: now - 5 * calendarMinute, end: now + 25 * calendarMinute),
            calendarMeeting("next", "Standup", start: now + 25 * calendarMinute, end: now + 30 * calendarMinute),
        ])
        let window = try await homeWindow(runtime); defer { window.close() }
        try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), S.calendarMeetings()) }
        let texts = accessibilityNodes(window).map { $0.label.isEmpty ? $0.value : $0.label }
        #expect(texts.contains(S.calendarMeetingOverlaps("Client call")) && texts.contains(S.calendarMeetingOverlaps("Design review")))
        #expect(texts.filter { $0.hasPrefix(S.calendarMeetingOverlaps("")) }.count == 2, "Standup only touches Client call")
        let people = try #require(texts.firstIndex(of: "Ana Ruiz")), line = try #require(texts.firstIndex(of: S.calendarMeetingOverlaps("Client call")))
        #expect(people < line, "under its people")
    }

    // spec: ask R5 calendar R11: each meeting's Brief, named with its title, opens its row under it, one row at a time: the line
    // names the earlier calls with its people, or that there are none; Send shows the answer with Copy; Brief again and Close
    // close it, and what it held goes
    @Test(.timeLimit(.minutes(1))) func briefOpensItsRowUnderItsMeetingOneAtATime() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, ask = runtime.ask
        var note = try await store.create(startMs: 1000, title: "Budget call", startLocal: "2026-11-18 09:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 61_000; note.body.myNotes = "Lisbon first"
        runtime.library.noteChanged(try await store.save(note))
        _ = try await store.changePeople(note.header.id, limits: runtime.people.limits) { _ in MeetingFile(attendees: ["Ana Ruiz"]) }
        try await allowCalendar(runtime, todaysMeetings())
        let sync = try #require(runtime.calendar.events.first { $0.title == "Weekly sync" }).id
        let plan = try #require(runtime.calendar.events.first { $0.title == "Planning" }).id
        runtime.ui.windowOpen = true // the plan is read only while the window is open
        let window = try await homeWindow(runtime); defer { window.close() }
        /// Waits until `condition` holds, the window's tree walked every 50 ms, so the walks leave the main actor to the tests
        /// beside this one; at most 10 s.
        func until(line: Int = #line, _ condition: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(10)
            while !condition() {
                guard ContinuousClock.now < limit else { throw WaitTimedOut(line: line) }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        #expect(pressAccessibilityElement(window, label: S.briefLabel("Weekly sync")))
        try await until { UIRunCheckRules.shows(accessibilityNodes(window), S.briefStaysMac("1")) && enabled(window, S.briefSend()) == true }
        #expect(ask.plans[.brief(sync)]?.ids == [note.header.id])
        #expect(UIRunCheckRules.shows(accessibilityNodes(window), askNames(try #require(ask.plans[.brief(sync)]))), "the calls Send would carry")
        #expect(pressAccessibilityElement(window, label: S.briefLabel("Planning")))
        try await until { UIRunCheckRules.shows(accessibilityNodes(window), S.briefNone()) && ask.plans[.brief(sync)] == nil }
        #expect(!UIRunCheckRules.shows(accessibilityNodes(window), S.briefStaysMac("1")), "one row at a time")
        #expect(pressAccessibilityElement(window, label: S.briefLabel("Planning")))
        try await until { !UIRunCheckRules.shows(accessibilityNodes(window), S.briefNone()) && ask.plans[.brief(plan)] == nil }
        #expect(pressAccessibilityElement(window, label: S.briefLabel("Weekly sync")))
        try await until { enabled(window, S.briefSend()) == true }
        #expect(pressAccessibilityElement(window, label: S.briefSend()))
        try await until { ask.answers[.brief(sync)] != nil && UIRunCheckRules.shows(accessibilityNodes(window), S.askCopy()) }
        #expect(pressAccessibilityElement(window, label: S.briefClose()))
        try await until { ask.answers[.brief(sync)] == nil && ask.plans[.brief(sync)] == nil && enabled(window, S.briefSend()) == nil }
    }

    // spec: ask R5: once Send was clicked the brief keeps the plan it named, also when a call with the meeting's people becomes
    // ready meanwhile; after Cancel the plan is read again. A problem shows in the row's own words, and a row opened again starts
    // with no old card
    @Test(.timeLimit(.minutes(1))) func aBriefKeepsItsPlanWhileSendingAndStartsCleanAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model)
        let store = runtime.recording.store, ask = runtime.ask
        func call(_ title: String, at startMs: Int64, _ person: String) async throws -> String {
            var note = try await store.create(startMs: startMs, title: title, startLocal: "2026-11-18 09:00", status: .ready)
            note.header.recorded = [.microphone]; note.header.endMs = startMs + 60_000; note.body.myNotes = "Lisbon first"
            runtime.library.noteChanged(try await store.save(note))
            _ = try await store.changePeople(note.header.id, limits: runtime.people.limits) { _ in MeetingFile(attendees: [person]) }
            return note.header.id
        }
        let first = try await call("Budget call", at: 1000, "Ana Ruiz")
        try await allowCalendar(runtime, todaysMeetings())
        let brief = AskScope.brief(try #require(runtime.calendar.events.first { $0.title == "Weekly sync" }).id)
        runtime.ui.windowOpen = true // the plan is read only while the window is open
        let window = try await homeWindow(runtime); defer { window.close() }
        /// Waits until `condition` holds, the window's tree walked every 50 ms, so the walks leave the main actor to the tests
        /// beside this one; at most 10 s.
        func until(line: Int = #line, _ condition: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(10)
            while !condition() {
                guard ContinuousClock.now < limit else { throw WaitTimedOut(line: line) }
                _ = accessibilityNodes(window)
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        #expect(pressAccessibilityElement(window, label: S.briefLabel("Weekly sync")))
        try await until { ask.plans[brief]?.ids == [first] && enabled(window, S.briefSend()) == true }
        model.hold()
        #expect(pressAccessibilityElement(window, label: S.briefSend()))
        try await until { ask.asking == brief && model.requests.count == 1 }
        let second = try await call("Retro", at: 2000, "Bob Lee")
        // Home's Ask reads its plan for the same change: once it names both calls, the brief's row has seen it too.
        try await until { ask.plans[.calls]?.ids == [second, first] }
        #expect(ask.plans[brief]?.ids == [first], "the plan Send named stays while it writes")
        #expect(pressAccessibilityElement(window, label: S.summaryCancel()))
        try await until { ask.asking == nil && ask.plans[brief]?.ids == [second, first] }
        model.release()
        // A problem in the row's own words; Close and Brief again: no old card.
        ask.problems[brief] = .changed
        try await until { UIRunCheckRules.shows(accessibilityNodes(window), S.briefErrorChangedMac()) }
        #expect(pressAccessibilityElement(window, label: S.briefClose()))
        try await until { ask.plans[brief] == nil && enabled(window, S.briefSend()) == nil }
        #expect(ask.problems[brief] == nil)
        #expect(pressAccessibilityElement(window, label: S.briefLabel("Weekly sync")))
        try await until { ask.plans[brief] != nil }
        #expect(!UIRunCheckRules.shows(accessibilityNodes(window), S.briefErrorChangedMac()))
    }

    // spec: calendar R11 R12: Record is held while a recording starts, the start held and the feed empty, and while one runs, as
    // the feed shows it
    @Test(.timeLimit(.minutes(1))) func recordIsHeldWhileARecordingRunsOrStarts() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), label = S.calendarMeetingRecord("Weekly sync"), hold = StartHold()
        try await allowCalendar(runtime, todaysMeetings())
        let window = try await homeWindow(runtime); defer { window.close() }
        try await waitUntil { enabled(window, label) == true }
        // Starting: the devices' start held, and the feed kept empty, so the controller's state alone holds Record.
        soundingRecording(runtime)
        runtime.recording.noteChanged = { _ in }
        runtime.recording.startSession = { session in let opened = await session.start(); await hold.hold(); return opened }
        runtime.recording.record()
        try await waitUntil { hold.entered }
        #expect(runtime.recording.state == .starting && runtime.feed.summary == nil)
        #expect(runtime.calendar.busy(), "a heads-up due now is spent (calendar R12)")
        try await waitUntil { enabled(window, label) == false }
        hold.release()
        try await waitUntil { runtime.recording.state == .recording }
        runtime.recording.stop()
        try await waitUntil { runtime.recording.state == .idle && enabled(window, label) == true }
        // Running, as the feed shows a recording, with no capture.
        let live = try await runtime.recording.store.create(startMs: nowMs(), title: "Live", startLocal: "2026-11-20 09:00", status: .recording)
        runtime.feed.noteChanged(live, starts: true)
        try await waitUntil { enabled(window, label) == false }
        runtime.feed.ended()
        try await waitUntil { enabled(window, label) == true }
    }

    // spec: calendar R9: macOS's dialog waits for a sheet on the window: one open when Home could ask holds it, and closing
    // the sheet lets it come, once
    @Test(.timeLimit(.minutes(1))) func aSheetOnTheWindowHoldsTheCalendarDialogUntilItCloses() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        try saveSetupState(dir, ["os-version", "disk-space", "mic-test", "system-audio-test", "model-parakeet", "load-parakeet", "model-diarizer",
                                 "load-diarizer"].map { ($0, StepState.done) })
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), source = runtime.calendarSource
        #expect(runtime.setup.isComplete)
        await runtime.permissions.firstLaunch() // the test process asks nothing: both are answered as not checked
        runtime.calendar.start()
        runtime.ui.sheets = 1
        // Every other condition holds, and the looks are counted, before Home first shows: its look runs in a turn of its own,
        // which may come before the window's wait returns.
        runtime.ui.windowOnScreen = true
        let looks = source.looks
        let window = try await homeWindow(runtime); defer { window.close() }
        try await waitUntil { source.looks > looks } // Home looked at whether to ask
        #expect(source.asks == 0, "a sheet is open")
        runtime.ui.sheets = 0
        try await waitUntil { source.asks == 1 }
        try await waitUntil { runtime.calendar.allowed }
        runtime.ui.sheets = 1; runtime.ui.sheets = 0
        #expect(source.asks == 1)
    }

    // spec: calendar R9: macOS's dialog waits for Settings › AI apps' program chooser, a window of its own, for its whole
    // life, and comes once it closes
    @Test(.timeLimit(.minutes(1))) func theProgramChooserHoldsTheCalendarDialogUntilItCloses() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        try saveSetupState(dir, ["os-version", "disk-space", "mic-test", "system-audio-test", "model-parakeet", "load-parakeet", "model-diarizer",
                                 "load-diarizer"].map { ($0, StepState.done) })
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), source = runtime.calendarSource, hold = StartHold()
        await runtime.permissions.firstLaunch()
        runtime.calendar.start()
        runtime.aiApps.choose = { _ in await hold.hold(); return nil } // the chooser stays open until released
        let choosing = runtime.aiApps.chooseProgram("claude-code")
        try await waitUntil { hold.entered }
        runtime.ui.windowOnScreen = true // as above: before Home first shows and looks
        let looks = source.looks
        let window = try await homeWindow(runtime); defer { window.close() }
        try await waitUntil { source.looks > looks }
        #expect(source.asks == 0, "the chooser is open")
        hold.release()
        await choosing.value
        try await waitUntil { source.asks == 1 }
    }

    // spec: calendar R9: an ask queued on Home that runs once the window shows Notes asks nothing; back on Home, it comes
    @Test(.timeLimit(.minutes(1))) func anAskQueuedOnHomeAsksNothingOnceTheWindowLeftHome() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        try saveSetupState(dir, ["os-version", "disk-space", "mic-test", "system-audio-test", "model-parakeet", "load-parakeet", "model-diarizer",
                                 "load-diarizer"].map { ($0, StepState.done) })
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), source = runtime.calendarSource
        await runtime.permissions.firstLaunch()
        runtime.calendar.start()
        let window = try await homeWindow(runtime); defer { window.close() }
        // In one turn: every condition holds, the ask is queued as Home queues it, and the window goes to Notes before it runs.
        runtime.ui.windowOnScreen = true
        let queued = Task { await runtime.calendar.askIfDue { calendarAskDue(runtime) } }
        runtime.library.selection = .page(.notes)
        await queued.value
        #expect(source.asks == 0, "Notes shows")
        runtime.library.selection = .page(.home)
        try await waitUntil { source.asks == 1 }
    }

    // spec: calendar R11: with the calendar refused, Home has no meetings and no card about it
    @Test(.timeLimit(.minutes(1))) func withTheCalendarRefusedHomeShowsNoMeetingsAndNoCard() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false)
        runtime.calendarSource.set(permission: .refused); runtime.calendarSource.set(events: todaysMeetings())
        runtime.calendar.start()
        let window = try await homeWindow(runtime); defer { window.close() }
        let all = accessibilityNodes(window)
        #expect(!UIRunCheckRules.shows(all, S.calendarMeetings()) && !UIRunCheckRules.shows(all, S.calendarMeetingsNone()))
        #expect(!UIRunCheckRules.shows(all, "Weekly sync") && !all.contains { $0.label == S.captureOpenSettings() })
        #expect(runtime.calendarSource.reads.isEmpty && runtime.calendarSource.asks == 0)
    }

    // spec: calendar R11: the list changes by itself when a meeting ends or starts, by the watch's one timer, and at midnight,
    // by the day's own notification
    @Test(.timeLimit(.minutes(1))) func theListChangesWhenAMeetingStartsOrEndsAndAtMidnight() async throws {
        let now = calendarDay + 9 * calendarHour, tomorrow = calendarDay + 86_400_000
        let rig = try CalendarRig(events: [calendarMeeting("a", "Under way", start: now - 30 * calendarMinute, end: now + 30 * calendarMinute),
                                           calendarMeeting("b", "Later", start: now + calendarHour, end: now + 2 * calendarHour),
                                           calendarMeeting("c", "Tomorrow", start: tomorrow + 10 * calendarHour, end: tomorrow + 11 * calendarHour)])
        rig.watch.windowOnScreen = true
        try await rig.start()
        #expect(rig.watch.today.map(\.title) == ["Under way", "Later"] && rig.watch.wakeAt == now + 30 * calendarMinute)
        try await rig.fire() // "Under way" ends
        #expect(rig.watch.today.map(\.title) == ["Later"] && rig.watch.wakeAt == now + 58 * calendarMinute && rig.watch.listedMs < now + calendarHour)
        try await rig.fire() // "Later"'s heads-up (R12)
        #expect(rig.watch.today.map(\.title) == ["Later"] && rig.watch.wakeAt == now + calendarHour && rig.watch.listedMs < now + calendarHour)
        try await rig.fire() // "Later" starts: Now
        #expect(rig.watch.today.map(\.title) == ["Later"] && rig.watch.listedMs >= now + calendarHour && rig.watch.wakeAt == now + 2 * calendarHour)
        try await rig.fire() // and ends
        #expect(rig.watch.today.isEmpty && rig.watch.wakeAt == nil && rig.source.reads.count == 1)
        rig.at(tomorrow)
        rig.notices.post(.dayChanged)
        try await waitUntil { rig.published == 2 }
        #expect(rig.watch.today.map(\.title) == ["Tomorrow"])
    }
}

/// The main window on the Meetings page, off screen, with the watch told the window is on screen, once the page shows; Get
/// started was clicked.
@MainActor private func meetingsWindow(_ runtime: AppRuntime) async throws -> NSWindow {
    runtime.appSettings.keep { $0.welcomed = true }
    runtime.library.selection = .page(.meetings)
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: runtime, library: runtime.library)))
    window.setContentSize(NSSize(width: 1100, height: 1400))
    window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
    NSApp.finishLaunching(); askOwnAccessibility()
    runtime.calendar.windowOnScreen = true
    try await waitUntil { runtime.calendar.pageShown }
    return window
}

/// The Meetings page in windows of the test process, one window at a time (calendar R16).
@MainActor @Suite(.serialized) struct MeetingsPageTests {
    // spec: calendar R16: a meeting's notes are those whose meeting file's event is that meeting, in the list's order; a repeating
    // meeting's occurrence, its identifier and its start, has only its own
    @Test func aMeetingsNotesAreThoseWhoseMeetingFileTookIt() {
        let first = MeetingEvent(id: "weekly:1000", startMs: 1000, endMs: 2000), second = MeetingEvent(id: "weekly:9000", startMs: 9000, endMs: 10_000)
        #expect(recordedNotes([("n4", second), ("n3", nil), ("n2", first), ("n1", second)]) == ["weekly:9000": ["n4", "n1"], "weekly:1000": ["n2"]])
        #expect(recordedNotes([]).isEmpty)
    }

    // spec: calendar R16: a call no listed meeting has is a row of its own, with its own people: one with no meeting file, one
    // from a meeting not listed, one that failed; never one a listed meeting has, one still recording, a draft or one before the
    // days listed, which Show earlier calls lists from `days` whole days before the newest of them
    @Test func aCallNoListedMeetingHasIsARowOfItsOwn() {
        func header(_ id: String, at start: Int64, _ status: NoteStatus = .ready, ended: Bool = true) -> NoteHeader {
            var header = NoteHeader(id: id, title: "Call " + id, startMs: start, startLocal: "2026-11-18 09:00")
            header.status = status; header.endMs = ended ? start + 60_000 : nil
            return header
        }
        let listed = MeetingFile(attendees: ["Ana Ruiz"], event: MeetingEvent(id: "weekly:9000", startMs: 9000, endMs: 10_000))
        let moved = MeetingFile(attendees: ["Bob Lee"], event: MeetingEvent(id: "gone:1", startMs: 1, endMs: 2))
        let notes = [header("live", at: 9500, .recording, ended: false), header("listed", at: 9000), header("moved", at: 8000), header("failed", at: 7000, .failed),
                     header("draft", at: 6500, ended: false), header("old", at: 100)]
        let own = ownCalls(notes, files: ["listed": listed, "moved": moved], meetings: ["weekly:9000"], fromMs: 5000)
        #expect(own.map(\.note) == ["moved", "failed"] && own.map(\.row.id) == ["note/moved", "note/failed"])
        #expect(own[0].row.attendees == ["Bob Lee"] && own[0].row.title == "Call moved" && own[0].row.startMs == 8000 && own[0].row.endMs == 68_000)
        #expect(earlierCalls(notes, fromMs: 5000, days: 0) == meetingsPageRange(nowMs: 100, pastDays: 0, aheadDays: 0).fromMs)
        #expect(earlierCalls(notes, fromMs: 100, days: 30) == nil)
    }

    // spec: calendar R16: without the calendar the page lists the calls that took place, with Open note and Edit people, which
    // opens and closes the call's people under its row, and Show earlier calls goes past the page's days
    @Test(.timeLimit(.minutes(1))) func withoutTheCalendarThePageListsTheCallsWithTheirPeople() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, now = nowMs(), day: Int64 = 86_400_000
        runtime.calendarSource.set(permission: .refused)
        runtime.calendar.start()
        for (title, start) in [("Release", now - day), ("Long ago", now - 80 * day)] {
            var note = try await store.create(startMs: start, title: title, startLocal: "2026-11-18 09:00", status: .ready)
            note.header.recorded = [.microphone]; note.header.endMs = start + 42 * calendarMinute
            runtime.library.noteChanged(try await store.save(note))
            _ = try await store.changePeople(note.header.id, limits: runtime.people.limits) { _ in MeetingFile(attendees: ["Ana Ruiz"]) }
        }
        let window = try await meetingsWindow(runtime); defer { window.close() }
        func buttons() -> [String] { accessibilityNodes(window).filter { $0.role == "AXButton" }.map(\.label) }
        func shows(_ text: String) -> Bool { UIRunCheckRules.shows(accessibilityNodes(window), text) }
        try await waitUntil { shows("Release") && buttons().contains(S.meetingsEarlier()) }
        #expect(shows(S.calendarRefusedMac()) && !shows("Long ago") && !shows(S.calendarMeetingsReading()) && !shows(S.meetingsNoCalls()))
        #expect(shows(callLength(startMs: now - day, endMs: now - day + 42 * calendarMinute)) && shows("Ana Ruiz"))
        #expect(!buttons().contains(S.briefLabel("Release")) && !buttons().contains(S.calendarMeetingRecord("Release")))
        #expect(pressAccessibilityElement(window, label: S.meetingsPeopleLabel("Release")))
        try await waitUntil { shows(S.peopleAdd()) }
        #expect(pressAccessibilityElement(window, label: S.meetingsPeopleLabel("Release")))
        try await waitUntil { !shows(S.peopleAdd()) }
        #expect(pressAccessibilityElement(window, label: S.meetingsEarlier()))
        try await waitUntil { shows("Long ago") }
        #expect(!buttons().contains(S.meetingsEarlier()), "nothing older")
    }

    // spec: calendar R16: VoiceOver can move past a full day without reading every row. Picking it keeps the full list.
    @Test(.timeLimit(.minutes(1))) func aBusyDaySpeaksJustItsPreviewAndKeepsAllRowsUnderIt() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false)
        let noon = Int64(Calendar.current.startOfDay(for: .now).timeIntervalSince1970) * 1000 + 720 * calendarMinute
        let events = (0..<(runtime.calendar.config.dayRows + 4)).map { i in
            let start = noon + Int64(i) * calendarMinute
            return calendarMeeting("check-\(i)", "Meeting \(i)", start: start, end: start + calendarMinute)
        }
        // One recorded meeting in the preview, one past its end. Both remain in the full list.
        let store = runtime.recording.store
        for i in [0, events.count - 1] {
            let start = events[i].startMs, end = events[i].endMs
            var note = try await store.create(startMs: start, title: "Call \(i)", startLocal: localDay(.now), status: .ready)
            note.header.recorded = [.microphone]; note.header.endMs = end
            runtime.library.noteChanged(try await store.save(note))
            let event = MeetingEvent(id: "check-\(i):\(start)", startMs: start, endMs: end)
            _ = try await store.changePeople(note.header.id, limits: runtime.people.limits) { _ in MeetingFile(attendees: [], event: event) }
        }
        try await allowCalendar(runtime, events)
        runtime.ui.meetingsMonth = true
        let window = try await meetingsWindow(runtime); defer { window.close() }
        func labels(_ id: String) -> [String] { accessibilityNodes(window).filter { $0.identifier == id }.map(\.label) }
        try await waitUntil {
            let rows = labels("external.meeting-row")
            return rows.count == events.count && rows.filter { $0.hasSuffix(S.meetingsRecorded()) }.count == 2
        }
        let day = try #require(labels("external.meeting-day").first { $0.contains("Meeting 0") })
        #expect(day.contains("Meeting 0, " + S.meetingsRecorded()))
        #expect(day.components(separatedBy: S.meetingsRecorded()).count == 2)
        #expect(!day.contains("Meeting \(runtime.calendar.config.dayRows - 1)"))
        #expect(day.hasSuffix(S.meetingsDayMore("5")))
        #expect(labels("external.meeting-row").last?.contains("Meeting \(events.count - 1)") == true)
    }

    // spec: calendar R16: the month shows each day with its meetings' and calls' titles, today picked, whose rows follow it; a
    // day picked shows its own rows, or that it has none, and another month picks none
    @Test(.timeLimit(.minutes(1))) func theMonthShowsItsDaysAndThePickedDaysRows() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), now = nowMs(), today = localDay(.now), month = try #require(MeetingMonth(day: today))
        let days = month.days(firstDay: 1).days, other = days[days[0] == today ? 1 : 0]
        try await allowCalendar(runtime, [calendarMeeting("daily", "Daily", start: now, end: now + calendarMinute)])
        runtime.ui.meetingsMonth = true
        let window = try await meetingsWindow(runtime); defer { window.close() }
        func labels(_ identifier: String) -> [String] { accessibilityNodes(window).filter { $0.identifier == identifier }.map(\.label) }
        func shows(_ text: String) -> Bool { UIRunCheckRules.shows(accessibilityNodes(window), text) }
        try await waitUntil { labels("external.meeting-row").count == 1 }
        let cells = labels("external.meeting-day")
        #expect(cells.count == days.count && cells.filter { $0.contains("Daily") }.count == 1 && shows(monthShown(month)))
        #expect(cells.first { $0.contains("Daily") }?.hasPrefix(monthDayShown(today) + ", " + S.notesDayToday()) == true)
        #expect(pressAccessibilityElement(window, label: monthDayShown(other)))
        try await waitUntil { shows(S.meetingsDayNone()) && labels("external.meeting-row").isEmpty }
        #expect(pressAccessibilityElement(window, label: S.meetingsMonthNext()))
        try await waitUntil { runtime.calendar.pageMonth == month.stepped(1) && shows(monthShown(month.stepped(1))) && !shows(S.meetingsDayNone()) }
        #expect(!labels("external.meeting-day").contains { $0.contains("Daily") })
    }

    // spec: calendar R16: a scan of the notes' meeting files reads them one at a time and stops between files once its task is
    // cancelled, reading no more; one not cancelled reads them all
    @Test func aCancelledScanReadsNoMoreFiles() async {
        let read = Shared<[String]>([]), file = MeetingFile(attendees: ["Ana Ruiz"])
        let stopped = await Task {
            scanMeetingFiles(["n1", "n2", "n3", "n4"]) { id in
                read.value.append(id)
                if id == "n2" { withUnsafeCurrentTask { $0?.cancel() } } // the page left as this file is read
                return file
            }?.map(\.note)
        }.value
        #expect(stopped == nil && read.value == ["n1", "n2"])
        let whole = await Task { scanMeetingFiles(["n1", "n2", "n3"]) { $0 == "n2" ? nil : file }?.map(\.note) }.value
        #expect(whole == ["n1", "n3"], "one that does not read is left out")
    }

    // spec: calendar R16: VoiceOver reads each row with its time, its title and, when a note recorded it, that it was recorded
    @Test func aRowReadsItsTimeTitleAndWhetherItWasRecorded() {
        let meeting = meetingEvent("a:1", "Weekly sync", start: calendarDay + 9 * calendarHour, end: calendarDay + 10 * calendarHour)
        let time = S.calendarMeetingTime(meetingTime(meeting.startMs), meetingTime(meeting.endMs))
        #expect(meetingRowLabel(meeting, recorded: false) == time + ", Weekly sync")
        #expect(meetingRowLabel(meeting, recorded: true) == time + ", Weekly sync, " + S.meetingsRecorded())
    }

    // spec: calendar R16: the page lists the user's meetings of its days under their days' headers, latest day first; Brief,
    // named with its title, on every meeting under way or coming, also past Home's day, where it reaches the brief with that
    // meeting; Record only on one under way or today, which records it and names the note after it; Open note on a meeting a
    // note recorded, only the occurrence it recorded, which opens it, and none for a note in the Trash, which leaves the row as
    // it is; a call with no meeting listed, or whose meeting file does not read, is a row of its own; no button on a past meeting
    // with none; declined, all-day and another person's meetings stay off. Leaving the page, it is hidden
    @Test(.timeLimit(.minutes(1))) func eachMeetingOffersItsNotesOrBriefAndRecordToday() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, ask = runtime.ask
        let now = nowMs(), day: Int64 = 86_400_000, week = now - 7 * day
        let me = RawAttendee(name: "Me", address: "mailto:me@example.com", isUser: true, isRoom: false, declined: true)
        try await allowCalendar(runtime, [
            calendarMeeting("weekly", "Weekly sync", start: now - 14 * day, end: now - 14 * day + calendarHour, people: ["Ana Ruiz"]),
            calendarMeeting("weekly", "Weekly sync", start: week, end: week + calendarHour, people: ["Ana Ruiz"]),
            calendarMeeting("retro", "Retro", start: now - 2 * day, end: now - 2 * day + calendarHour),
            calendarMeeting("daily", "Daily", start: now - 10 * calendarMinute, end: now + 20 * calendarMinute),
            calendarMeeting("plan", "Planning", start: now + 2 * day, end: now + 2 * day + calendarHour, people: ["Bob Lee"]),
            calendarMeeting("holiday", "Holiday", start: now - day, end: now + day, allDay: true),
            calendarMeeting("theirs", "Their one to one", start: now - 3 * day, end: now - 3 * day + calendarHour, people: ["Cleo Diaz"], mine: false),
            RawEvent(identifier: "declined", title: "Declined review", startMs: now - 4 * day, endMs: now - 4 * day + calendarHour, allDay: false,
                     cancelled: false, url: nil, location: nil, notes: nil, organizer: nil, attendees: [me]),
        ])
        /// A ready call started at `startMs`, whose meeting file holds `event` and `people`.
        func call(_ title: String, at startMs: Int64, event: String? = nil, people: [String] = []) async throws -> String {
            var note = try await store.create(startMs: startMs, title: title, startLocal: "2026-11-18 09:00", status: .ready)
            note.header.recorded = [.microphone]; note.header.endMs = startMs + calendarHour; note.body.myNotes = "Lisbon first"
            runtime.library.noteChanged(try await store.save(note))
            if let event {
                _ = try await store.takeEvent(note.header.id, event: EventPeople(id: event, startMs: startMs, endMs: startMs + calendarHour,
                                                                                 attendees: people, agenda: ""), limits: runtime.people.limits)
            } else if !people.isEmpty {
                _ = try await store.changePeople(note.header.id, limits: runtime.people.limits) { _ in MeetingFile(attendees: people) }
            }
            return note.header.id
        }
        // The note that recorded last week's occurrence, as a recording's meeting file takes it (people R4); one that recorded the
        // retro, waiting in the Trash; one whose meeting file does not read; and an earlier call with Planning's person.
        let weekly = try await call("Weekly sync", at: week, event: "weekly:\(week)", people: ["Ana Ruiz"])
        let trashed = try await call("Retro", at: now - 2 * day, event: "retro:\(now - 2 * day)")
        let broken = try await call("Broken", at: now - 2 * day + 1)
        try Data("not a meeting".utf8).write(to: store.folder(broken).appending(path: "meeting.json"))
        let earlier = try await call("Roadmap", at: now - 20 * day, people: ["Bob Lee"])
        runtime.library.trash([trashed])
        var recorded: [String] = [], fromPage: [Bool] = []
        // Nothing records in the test process; whether the click was the page's is read in its own turn, as the start takes it.
        runtime.calendar.recordMeeting = { recorded.append($0); fromPage.append(runtime.calendar.recordingFromPage) }
        runtime.ui.windowOpen = true // a brief's plan is read only while the window is open
        let window = try await meetingsWindow(runtime); defer { window.close() }
        func buttons() -> [String] { accessibilityNodes(window).filter { $0.role == "AXButton" }.map(\.label) }
        try await waitUntil { buttons().contains(S.meetingsPeopleLabel("Weekly sync")) && buttons().contains(S.calendarMeetingRecord("Daily")) }
        let all = accessibilityNodes(window), texts = all.map { $0.label.isEmpty ? $0.value : $0.label }
        #expect(buttons().filter { $0 == S.islandOpen() }.count == 3, "the occurrence the note recorded, and the two calls of their own")
        #expect(buttons().filter { $0 == S.meetingsPeopleLabel("Weekly sync") }.count == 1, "only the occurrence the note recorded")
        #expect(buttons().contains(S.briefLabel("Planning")) && !buttons().contains(S.calendarMeetingRecord("Planning")), "Brief alone after today")
        #expect(buttons().contains(S.briefLabel("Daily")) && enabled(window, S.calendarMeetingRecord("Daily")) == true)
        #expect(!buttons().contains { [S.calendarMeetingRecord("Retro"), S.briefLabel("Retro"), S.calendarMeetingRecord("Weekly sync")].contains($0) })
        for title in ["Holiday", "Their one to one", "Declined review"] { #expect(!UIRunCheckRules.shows(all, title), "\(title)") }
        let rows = all.filter { $0.identifier == "external.meeting-row" }.map(\.label)
        #expect(rows.count == 7 && rows.filter { $0.hasSuffix(S.meetingsRecorded()) }.count == 1)
        #expect(rows.first { $0.hasSuffix(S.meetingsRecorded()) }?.contains("Weekly sync") == true)
        let order = ["Planning", "Daily", "Retro", "Weekly sync"].compactMap { title in texts.firstIndex(of: title) }
        #expect(order.count == 4 && order == order.sorted(), "the coming day first, then today, then the past, latest first")
        for start in [now + 2 * day, now - 10 * calendarMinute, now - 2 * day, week] {
            #expect(texts.contains(dayShown(localDay(Date(timeIntervalSince1970: Double(start) / 1000)), now: .now)), "\(start)")
        }
        // Brief on a meeting only the page read: its brief names the earlier call with its person.
        let plan = try #require(runtime.calendar.pageEvents.first { $0.title == "Planning" }).id
        #expect(pressAccessibilityElement(window, label: S.briefLabel("Planning")))
        try await waitUntil { ask.plans[.brief(plan)]?.ids == [earlier] }
        #expect(pressAccessibilityElement(window, label: S.calendarMeetingRecord("Daily")))
        try await waitUntil { recorded.count == 1 }
        #expect(fromPage == [true] && runtime.recording.takeEvent(recorded[0], nil, now)?.title == "Daily")
        #expect(pressAccessibilityElement(window, label: S.islandOpen(), after: "Weekly sync"))
        try await waitUntil { runtime.library.selection == .note(weekly) && !runtime.calendar.pageShown }
    }

    // spec: calendar R16, people R3: the people of a recorded meeting's one note stand in place of the calendar's, also once the
    // user removed them all, so nobody removed comes back
    @Test(.timeLimit(.minutes(1))) func everyoneRemovedFromARecordedMeetingStaysRemoved() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        let start = nowMs() - 2 * 86_400_000, end = start + calendarHour
        try await allowCalendar(runtime, [calendarMeeting("weekly", "Weekly sync", start: start, end: end, people: ["Ana Ruiz", "Bob Lee"])])
        let id = try await store.create(startMs: start, title: "Weekly sync", startLocal: "2026-11-18 09:00", status: .ready).header.id
        runtime.library.noteChanged(try await store.update(id) { $0.header.recorded = [.microphone]; $0.header.endMs = end })
        _ = try await store.takeEvent(id, event: EventPeople(id: "weekly:\(start)", startMs: start, endMs: end, attendees: ["Ana Ruiz", "Bob Lee"], agenda: ""),
                                      limits: runtime.people.limits)
        let window = try await meetingsWindow(runtime); defer { window.close() }
        func people() -> [String] {
            accessibilityNodes(window).filter { $0.identifier == "external.meeting-people" }.map { $0.value.isEmpty ? $0.label : $0.value }
        }
        try await waitUntil { people() == ["Ana Ruiz, Bob Lee"] && UIRunCheckRules.shows(accessibilityNodes(window), S.meetingsRecorded()) }
        #expect(await runtime.people.remove(id, "Ana Ruiz").value)
        try await waitUntil { people() == ["Bob Lee"] }
        #expect(await runtime.people.remove(id, "Bob Lee").value)
        try await waitUntil { people().isEmpty }
    }

    // spec: calendar R16: the page opens at today, so the coming days sit above it and the past below
    @Test(.timeLimit(.minutes(1))) func thePageOpensAtToday() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false)
        let now = nowMs(), day: Int64 = 86_400_000
        let coming = (1...7).flatMap { d in (0..<3).map { m in
            calendarMeeting("c\(d)-\(m)", "Coming \(d)-\(m)", start: now + Int64(d) * day + Int64(m) * calendarHour, end: now + Int64(d) * day + Int64(m) * calendarHour + calendarMinute)
        } }
        // As many past ones, so there is room below today for it to reach the top.
        let past = (2...11).flatMap { d in (0..<3).map { m in
            calendarMeeting("p\(d)-\(m)", "Past \(d)-\(m)", start: now - Int64(d) * day + Int64(m) * calendarHour, end: now - Int64(d) * day + Int64(m) * calendarHour + calendarMinute)
        } }
        try await allowCalendar(runtime, coming + past + [calendarMeeting("daily", "Daily", start: now - 10 * calendarMinute, end: now + 20 * calendarMinute)])
        let window = try await meetingsWindow(runtime); defer { window.close() }
        /// The frame on screen of the first node `found` takes.
        func frame(_ found: (AccessibilityNode) -> Bool) -> NSRect? {
            var rect: NSRect?
            _ = accessibilityNodes(window, stop: { node, object in
                guard found(node), object.responds(to: NSSelectorFromString("accessibilityFrame")) else { return false }
                rect = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue; return true
            })
            return rect
        }
        let today = dayShown(localDay(Date(timeIntervalSince1970: Double(now - 10 * calendarMinute) / 1000)), now: .now)
        func atToday() -> Bool {
            guard let header = frame({ $0.role == "AXHeading" && ($0.label == today || $0.value == today) }) else { return false }
            return header.minY > window.frame.minY && window.frame.maxY - header.maxY < 200
        }
        try await waitUntil { atToday() }
        // The list goes, as when macOS takes the calendar back, and comes back: it opens at today again.
        runtime.calendarSource.set(permission: .refused); runtime.calendarSource.change()
        try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), S.calendarRefusedMac()) }
        runtime.calendarSource.set(permission: .allowed); runtime.calendarNotices.post(.becameActive)
        try await waitUntil { runtime.calendar.pageMs != 0 && atToday() }
    }

    // spec: calendar R16 ask R5: a brief row open on a meeting closes when the meeting ends, as its row stops offering Brief, and a
    // Send then refuses it as a meeting gone, sending nothing
    @Test(.timeLimit(.minutes(1))) func anOpenBriefClosesWhenItsMeetingEnds() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let model = FakeTextModel(), runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model)
        let store = runtime.recording.store, ask = runtime.ask, now = nowMs(), end = now + 4000
        var note = try await store.create(startMs: 1000, title: "Budget call", startLocal: "2026-11-18 09:00", status: .ready)
        note.header.recorded = [.microphone]; note.header.endMs = 61_000; note.body.myNotes = "Lisbon first"
        runtime.library.noteChanged(try await store.save(note))
        _ = try await store.changePeople(note.header.id, limits: runtime.people.limits) { _ in MeetingFile(attendees: ["Ana Ruiz"]) }
        try await allowCalendar(runtime, [calendarMeeting("sync", "Sync", start: now - 10 * calendarMinute, end: end, people: ["Ana Ruiz"])])
        runtime.ui.windowOpen = true // a brief's plan is read only while the window is open
        let window = try await meetingsWindow(runtime); defer { window.close() }
        func buttons() -> [String] { accessibilityNodes(window).filter { $0.role == "AXButton" }.map(\.label) }
        try await waitUntil { buttons().contains(S.briefLabel("Sync")) }
        let scope = AskScope.brief(try #require(runtime.calendar.pageEvents.first).id)
        #expect(pressAccessibilityElement(window, label: S.briefLabel("Sync")))
        try await waitUntil { ask.plans[scope]?.ids == [note.header.id] && buttons().contains(S.briefSend()) }
        let plan = try #require(ask.plans[scope])
        try await waitUntil { nowMs() > end && !buttons().contains(S.briefLabel("Sync")) && !buttons().contains(S.briefSend()) }
        await ask.send(scope, question: "", named: plan) // a Send drawn before the end
        #expect(ask.plans[scope]?.blocked == .gone && ask.answers[scope] == nil && model.requests.isEmpty)
    }

    // spec: calendar R16 R10 ask R5: a row's Brief and Record take the meeting as its own row shows it, when Home's read and the
    // page's disagree about it: a row of the Meetings page the page's read, one of Home Home's
    @Test(.timeLimit(.minutes(1))) func aRowsBriefAndRecordTakeTheReadItsRowShows() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), calendar = runtime.calendar
        let now = nowMs(), start = now + 10 * calendarMinute
        try await allowCalendar(runtime, [calendarMeeting("sync", "Sync", start: start, end: start + calendarHour, people: ["Ana Ruiz"])])
        // The invitation changed; the page reads it, Home not yet, as when its change is still to come.
        runtime.calendarSource.set(events: [calendarMeeting("sync", "Sync", start: start, end: start + calendarHour, people: ["Bob Lee"])])
        calendar.windowOnScreen = true; calendar.pageShown = true
        try await waitUntil { calendar.pageEvents.first?.attendees == ["Bob Lee"] }
        let home = try #require(calendar.events.first { $0.title == "Sync" }), page = calendar.pageEvents[0]
        #expect(home.attendees == ["Ana Ruiz"] && home.id == page.id)
        #expect(runtime.ask.meetings().first { $0.id == page.id }?.attendees == ["Bob Lee"] && calendar.meeting(page.id)?.attendees == ["Bob Lee"])
        var taken: [[String]?] = []
        calendar.recordMeeting = { taken.append(runtime.recording.takeEvent($0, nil, now)?.attendees) } // in the click's own turn
        calendar.recordFromPage(page)
        calendar.record(home)
        #expect(taken == [["Bob Lee"], ["Ana Ruiz"]])
    }

    // spec: calendar R16: a page row's Record and Brief take the page's latest read: a meeting moved since is not named, and once
    // the page hides, neither falls back to its meetings
    @Test(.timeLimit(.minutes(1))) func recordAndBriefTakeThePagesLatestReadOnly() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), calendar = runtime.calendar
        let now = nowMs(), later = now + 2 * 86_400_000
        try await allowCalendar(runtime, [calendarMeeting("review", "Review", start: later, end: later + calendarHour, people: ["Bob Lee"])])
        calendar.windowOnScreen = true; calendar.pageShown = true
        try await waitUntil { calendar.pageEvents.count == 1 }
        let old = calendar.pageEvents[0].id
        #expect(runtime.ask.meetings().map(\.id) == [old])
        runtime.calendarSource.set(events: [calendarMeeting("review", "Review", start: later + calendarHour, end: later + 2 * calendarHour, people: ["Bob Lee"])])
        runtime.calendarSource.change()
        try await waitUntil { calendar.pageEvents.count == 1 && calendar.pageEvents[0].id != old }
        let moved = calendar.pageEvents[0].id
        #expect(runtime.ask.meetings().map(\.id) == [moved] && runtime.recording.takeEvent(old, nil, now) == nil)
        calendar.pageShown = false
        #expect(runtime.ask.meetings().isEmpty && runtime.recording.takeEvent(moved, nil, now) == nil)
    }

    // spec: calendar R16: a read that fails says the calendar could not be read; with no meeting in its days, the page says so,
    // naming them
    @Test(.timeLimit(.minutes(1))) func thePageSaysWhenItCouldNotReadOrHasNoMeeting() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false)
        try await allowCalendar(runtime, [])
        runtime.calendarSource.failNextRead() // the page's own first read
        let window = try await meetingsWindow(runtime); defer { window.close() }
        try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), S.meetingsReadFailed()) }
        #expect(!UIRunCheckRules.shows(accessibilityNodes(window), S.meetingsNone("30", "7")))
        runtime.calendarSource.change()
        try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), S.meetingsNone("30", "7")) }
        #expect(!UIRunCheckRules.shows(accessibilityNodes(window), S.meetingsReadFailed()))
    }

    // spec: calendar R16 R9: before the calendar was allowed, the page says the meetings show once Delia may read it, with Show
    // my meetings, which asks at once, and the page lists them; refused, it says so with Open System Settings, which goes through
    // the link seam; restricted, with no button. It never asks or reads by itself
    @Test(.timeLimit(.minutes(1))) func withoutTheCalendarThePageSaysSoWithItsButton() async throws {
        for (permission, sentence, button) in [(CalendarPermission.notAsked, S.meetingsNotAsked(), S.calendarShowMac()),
                                               (.refused, S.calendarRefusedMac(), S.captureOpenSettings()), (.restricted, S.calendarRestrictedMac(), nil)] {
            let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
            let runtime = try AppRuntime(dir: dir, reconcileModels: false)
            runtime.calendarSource.set(permission: permission)
            runtime.calendar.start()
            let window = try await meetingsWindow(runtime); defer { window.close() }
            try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), sentence) }
            let offered = accessibilityNodes(window).filter { $0.role == "AXButton" && [S.calendarShowMac(), S.captureOpenSettings()].contains($0.label) }
            #expect(offered.map(\.label) == (button.map { [$0] } ?? []), "\(permission)")
            #expect(runtime.calendarSource.asks == 0 && runtime.calendarSource.reads.isEmpty, "\(permission)")
            guard let button else { continue }
            #expect(pressAccessibilityElement(window, label: button))
            if permission == .notAsked {
                try await waitUntil { runtime.calendarSource.asks == 1 && UIRunCheckRules.shows(accessibilityNodes(window), S.meetingsNone("30", "7")) }
            } else {
                try await waitUntil { !runtime.opened.isEmpty }
                #expect(runtime.opened.map(\.absoluteString) == [runtime.calendar.mac.settingsUrl] && runtime.calendarSource.asks == 0)
            }
        }
    }
}

/// Home on a runtime recording a stand-in device whose devices wait to open, with no session yet, until `hold` releases them.
@MainActor private func homeStarting(_ runtime: AppRuntime, _ hold: StartHold) async throws -> NSWindow {
    let window = try await homeWindow(runtime)
    soundingRecording(runtime)
    let configure = runtime.recording.configure
    runtime.recording.configure = { session in await configure(session); await hold.hold() }
    runtime.recording.record()
    try await waitUntil { hold.entered }
    return window
}

// spec: recording R36 R40: Home's Stop is live while the recording starts and is taken; it is dimmed from then until the
// recording ends, and Record is live again
@MainActor @Test(.timeLimit(.minutes(1))) func homesStopIsDimmedOnceAStopIsTakenWhileTheRecordingStarts() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), hold = StartHold()
    let window = try await homeStarting(runtime, hold); defer { window.close() }
    try await waitUntil { enabled(window, S.recordStop()) == true }
    runtime.recording.stop()
    try await waitUntil { enabled(window, S.recordStop()) == false }
    #expect(runtime.recording.state == .starting)
    hold.release()
    try await waitUntil { runtime.recording.state == .idle && enabled(window, S.recordStart()) == true }
}

// spec: recording R40: once a Stop is taken, Home's time stops at the Stop and says the recording is saving
@MainActor @Test(.timeLimit(.minutes(1))) func homesTimeStopsAtTheStop() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), hold = StartHold()
    let window = try await homeStarting(runtime, hold); defer { window.close() }
    let startMs = try #require(runtime.feed.summary?.startMs)
    runtime.recording.stop()
    let stopMs = try #require(runtime.recording.stopMs), saving = S.recordSavingElapsed(clockText(max(0, stopMs - startMs)))
    try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), saving) && nowMs() > stopMs + 1100 } // a running clock is on by then
    #expect(UIRunCheckRules.shows(accessibilityNodes(window), saving))
    hold.release()
    try await waitUntil { runtime.recording.state == .idle }
}

/// The main window at its smallest size and at a wide one (docs/platforms/mac.md, The main window), off screen, one window at a
/// time: six ready notes, a meeting under way with five people that the newest note recorded, and one later today.
@MainActor @Suite(.serialized) struct WindowSizeTests {
    private func runtime(_ dir: DataDir) async throws -> AppRuntime {
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, now = nowMs()
        for index in 1...6 {
            var note = try await store.create(startMs: Int64(index) * 1000, title: "Quarterly planning with the product team \(index)",
                                              startLocal: "2026-11-1\(index) 09:00", status: .ready)
            note.header.recorded = [.microphone]; note.header.endMs = Int64(index) * 1000 + calendarHour
            runtime.library.noteChanged(try await store.save(note))
        }
        try await allowCalendar(runtime, [
            calendarMeeting("sync", "Weekly sync with the design team", start: now - 10 * calendarMinute, end: now + 20 * calendarMinute, link: true,
                            people: ["Ana Ruiz", "Bob Lee", "Cleo Diaz", "Dmitri Ivanov", "Esther Okafor"]),
            calendarMeeting("plan", "Planning", start: now + 30 * calendarMinute, end: now + 31 * calendarMinute, people: ["Bob Lee"])])
        let sync = try #require(runtime.calendar.today.first { $0.id.hasPrefix("sync") })
        _ = try await store.takeEvent("6000", event: EventPeople(id: sync.id, startMs: sync.startMs, endMs: sync.endMs, attendees: sync.attendees,
                                                                  agenda: ""), limits: runtime.people.limits)
        runtime.appSettings.keep { $0.welcomed = true }
        runtime.library.selection = .page(.home)
        return runtime
    }
    /// The window as the app makes it, at `size`, off screen, with the meeting rows' `words` when given; the calendar's watch hears
    /// it on screen.
    private func window(_ runtime: AppRuntime, _ size: NSSize, words: MeetingRowWords? = nil) -> NSWindow {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: runtime, library: runtime.library).environment(\.meetingRowWords, words)))
        resize(window, size)
        window.orderFrontRegardless() // off screen; no input
        NSApp.finishLaunching(); askOwnAccessibility()
        runtime.calendar.windowOnScreen = true
        return window
    }
    private func resize(_ window: NSWindow, _ size: NSSize) {
        window.setContentSize(size); window.setFrameOrigin(NSPoint(x: -4000, y: 0))
    }
    /// The screen frame of the first node `found` takes.
    private func frame(_ window: NSWindow, _ found: (AccessibilityNode) -> Bool) -> CGRect? {
        var rect: CGRect?
        _ = accessibilityNodes(window, stop: { node, object in
            guard found(node), let value = object.value(forKey: "accessibilityFrame") as? NSValue else { return false }
            rect = value.rectValue; return true
        })
        return rect
    }
    private func button(_ window: NSWindow, _ label: String) -> CGRect? { frame(window) { $0.role == "AXButton" && $0.label == label } }
    /// The split view's sidebar column, as wide as it is laid out; nil while it is hidden.
    private func sidebar(_ window: NSWindow) -> CGFloat? {
        func split(_ view: NSView) -> NSSplitView? { (view as? NSSplitView) ?? view.subviews.lazy.compactMap(split).first }
        return window.contentView.flatMap(split)?.arrangedSubviews.first.flatMap { $0.isHidden ? nil : $0.frame.width }
    }
    /// The sidebar's divider moved, as a drag of it moves it, through the split view's own call; no input.
    private func drag(_ window: NSWindow, to position: CGFloat) {
        func split(_ view: NSView) -> NSSplitView? { (view as? NSSplitView) ?? view.subviews.lazy.compactMap(split).first }
        window.contentView.flatMap(split)?.setPosition(position, ofDividerAt: 0)
    }

    // docs/platforms/mac.md, The main window: the window's smallest content size is the sidebar's narrowest beside the page's
    // narrowest under its bars: 735 by 560 points with the toolbar, half a 13-inch MacBook Air's screen; a size set below it, as
    // small as the owner made it, comes back to it, and Get started grows a welcome window at its smallest to the pages' smallest
    @Test(.timeLimit(.minutes(1))) func theWindowKeepsItsSmallestSize() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false)
        let window = window(runtime, NSSize(width: 1100, height: 700)); defer { window.close() }
        #expect(mainWindowSmallest.width == sidebarWidth.min + pageSmallestWidth && mainWindowSmallest.width <= 735)
        var wider = windowSizes; wider.pageMinWidth += 10; wider.sidebarMin -= 5 // a changed value of the file moves the window's smallest
        #expect(wider.smallest.width == mainWindowSmallest.width + 5 && (try? wider.validate()) != nil)
        for welcomed in [false, true] {
            runtime.appSettings.keep { $0.welcomed = welcomed }
            if !welcomed { resize(window, NSSize(width: 330, height: 330)) } // the welcome window at its smallest, then Get started
            try await waitUntil {
                let bars = window.contentView?.safeAreaInsets.top ?? 0
                let smallest = NSSize(width: mainWindowSmallest.width, height: mainWindowSmallest.height + bars)
                let shown = !welcomed || frame(window) { $0.role == "AXOutline" && $0.label == S.navLabel() } != nil // the pages, their toolbar
                return shown && bars > 0 && window.contentMinSize == smallest && window.contentView?.frame.size == smallest
            }
        }
        #expect(window.contentMinSize == NSSize(width: 735, height: 560),
                "with the toolbar: a toolbar no longer 52 points high changes the window's smallest height; update docs/platforms/mac.md")
    }

    // docs/platforms/mac.md, The note page: a window with a recorded call, its player and its transcript, narrowed step by step as a drag
    // narrows it, folds the transcript under the page, and widened brings it back beside it. Broken, it ends the process: AppKit
    // raises once a layout pass keeps asking for another.
    @Test(.timeLimit(.minutes(1))) func narrowingTheWindowFoldsTheTranscriptUnderThePage() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try await runtime(dir), store = runtime.recording.store
        var note = try await store.create(startMs: 9_000_030, title: "Weekly planning", startLocal: "2026-11-08 09:30", status: .ready)
        note.header.recorded = [.microphone, .system]
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = [NoteLine(id: "l0", speaker: "me", startMs: 0, endMs: 6000, text: "The beta goes out on Thursday to the first forty people.")]
        runtime.library.noteChanged(try await store.save(note))
        for source in CaptureSource.allCases { try writeWav(Array(repeating: 0, count: 5 * sampleRate), to: store.folder(note.header.id).appending(path: source.file)) }
        await runtime.library.reload(); await runtime.library.select(note.header.id)
        let window = window(runtime, NSSize(width: 1156, height: 700)); defer { window.close() }
        func line() -> CGRect? { frame(window) { ($0.label + $0.value).contains("The beta goes out") } }
        func notes() -> CGRect? { frame(window) { $0.role == "AXTextArea" && $0.label == S.notesMyNotes() } }
        func beside() -> Bool { if let line = line(), let notes = notes() { line.minX >= notes.maxX } else { false } }
        // The cursor in My notes, which no resize takes from it, whether the page has something to scroll or not.
        func texts(_ view: NSView) -> [NSTextView] { ((view as? NSTextView).map { [$0] } ?? []) + view.subviews.flatMap(texts) }
        try await waitUntil { beside() }
        let typing = try #require(window.contentView.flatMap(texts)?.first { $0.isEditable && !$0.isFieldEditor })
        window.makeFirstResponder(typing)
        for _ in 0..<2 {
            try await waitUntil { beside() }
            for width in stride(from: 1156.0, through: 735, by: -7) {
                window.setContentSize(NSSize(width: width, height: 700 - (1156 - width) / 3))
                try await Task.sleep(for: .milliseconds(5))
            }
            try await waitUntil { if let line = line(), let notes = notes() { line.maxY <= notes.minY } else { false } } // under it, in screen coordinates
            #expect(window.firstResponder === typing, "the cursor stays in My notes")
            // Its parts keep their smallest heights there: the page scrolls rather than lay them over each other.
            #expect(try #require(notes()).height >= 60)
            window.setContentSize(NSSize(width: 1156, height: 700))
        }
        try await waitUntil { beside() }
    }

    // spec: note R24 updates R4: the sidebar's foot at its fullest, a call transcribed with another waiting and an update whose
    // restart was refused, never asks for more height than the smallest window has, so Settings stays whole in it
    @Test(.timeLimit(.minutes(1))) func theSidebarsFootNeverPushesTheWindow() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try await runtime(dir), store = runtime.recording.store
        for startMs in [Int64(9_000_020), 9_000_010] {
            var note = try await store.create(startMs: startMs, title: "Team sync", startLocal: "2026-11-08 15:00", status: .processing)
            note.header.recorded = [.microphone, .system]
            runtime.library.noteChanged(try await store.save(note))
        }
        let token = RunToken(id: "9000020", generation: "foot", languageRevision: 0)
        runtime.transcription.progress.runStarted(token, selected: false)
        runtime.transcription.progress.receive(RunProgress(token: token, sequence: 1, stage: .transcribing(1, 4), completed: 5, total: 12))
        let updates = Updates(config: UpdatesConfig(checkHours: 24, retryMinutes: 30, manifestMaxBytes: 1), settings: runtime.appSettings, operations: .held(),
                              callOn: { false }, recording: { true })
        updates.phase = .ready(version: "9.9.9"); await updates.restart()
        #expect(updates.problem == S.updateRecording())
        runtime.updates = updates
        let window = window(runtime, NSSize(width: 330, height: 330)); defer { window.close() }
        try await waitUntil { window.contentView?.frame.size == NSSize(width: 735, height: 560) }
        try await waitUntil { button(window, S.updateRestart()) != nil && button(window, S.pageSettings()) != nil }
        let inside = window.convertToScreen(window.contentLayoutRect)
        let settings = try #require(button(window, S.pageSettings())), restart = try #require(button(window, S.updateRestart())), content = try #require(window.contentView)
        #expect(inside.contains(settings) && inside.contains(restart))
        #expect(content.fittingSize.height <= 560)
    }

    // spec: calendar R11 R16 note R7: at the smallest size, with the sidebar shown, with its divider dragged as far as it goes and
    // with it hidden, the page keeps its narrowest width or more, and Home's Record and its meeting's Brief and Record, the Meetings
    // page's Open note, Brief and Record of the meeting under way and the Notes list's newest row lie whole in the window, beside
    // the sidebar, with sizes, and each meeting's time stays on one line
    @Test(.timeLimit(.minutes(1))) func everyPageShowsWholeAtTheSmallestSize() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try await runtime(dir), title = "Weekly sync with the design team"
        let window = window(runtime, NSSize(width: 330, height: 330)); defer { window.close() }
        try await waitUntil { window.contentView?.frame.size == NSSize(width: 735, height: 560) } // grown to the smallest
        let sync = try #require(runtime.calendar.today.first { $0.title == title })
        let time = S.calendarMeetingTime(meetingTime(sync.startMs), meetingTime(sync.endMs))
        for pass in ["shown", "dragged", "hidden"] {
            runtime.ui.sidebarColumns = pass == "hidden" ? .detailOnly : .all
            try await waitUntil { (sidebar(window) == nil) == (pass == "hidden") }
            if pass == "dragged" { drag(window, to: sidebarWidth.max) }
            /// Whole in the window's content under the toolbar, with a size, and right of the sidebar while it shows.
            func whole(_ rect: CGRect?) -> Bool {
                guard let rect, rect.width > 0, rect.height > 0, window.convertToScreen(window.contentLayoutRect).contains(rect) else { return false }
                return sidebar(window).map { rect.minX >= window.frame.minX + $0 } ?? true
            }
            /// The meeting's time on one line: no taller than twice its line's own height would be.
            func oneLine() -> Bool { frame(window, { $0.role == "AXStaticText" && $0.value == time }).map { $0.height < 2 * 15 } ?? false }
            func page() -> CGFloat { window.frame.width - (sidebar(window) ?? 0) }
            runtime.library.selection = .page(.home)
            try await waitUntil {
                [S.recordStart(), S.briefLabel(title), S.calendarMeetingRecord(title)].allSatisfy { whole(button(window, $0)) } && oneLine()
            }
            #expect(page() >= pageSmallestWidth, "\(pass)")
            runtime.library.selection = .page(.meetings)
            try await waitUntil {
                [S.islandOpen(), S.briefLabel(title), S.calendarMeetingRecord(title)].allSatisfy { whole(button(window, $0)) } && oneLine()
            }
            runtime.library.selection = .page(.notes)
            try await waitUntil { whole(frame(window) { ($0.label + $0.value).contains("Quarterly planning with the product team 6") }) }
        }
    }

    // spec: calendar R16: at the page's narrowest width the Meetings page's fullest row, a meeting under way with a link and a note,
    // in the longest of each of its words in English, Russian and Spanish, keeps its time on one line and each of Open note, Brief
    // and Record whole, as wide as on a wide window; no language is switched, the catalog's words are given to the row
    @Test(.timeLimit(.minutes(1))) func theFullestMeetingRowStaysWholeInItsLongestWords() async throws {
        let shared = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: shared.appending(path: "strings/catalog.json"))) as? [String: Any]
        let strings = try #require(catalog?["strings"] as? [String: [String: Any]])
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width }
        /// The widest of a word's three languages, as the system's font draws it.
        func longest(_ key: String) throws -> String {
            let words = try #require(strings[key]).compactMap { ["en", "ru", "es"].contains($0.key) ? $0.value as? String : nil }
            return try #require(words.max { width($0) < width($1) })
        }
        let words = MeetingRowWords(now: try longest("calendar.meeting-now"), call: try longest("calendar.meeting-call"), open: try longest("island.open"),
                                    brief: try longest("brief.button"), record: try longest("record.start"))
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try await runtime(dir), title = "Weekly sync with the design team"
        runtime.library.selection = .page(.meetings)
        let sync = try #require(runtime.calendar.today.first { $0.title == title })
        let time = S.calendarMeetingTime(meetingTime(sync.startMs), meetingTime(sync.endMs))
        let labels = [words.open, S.briefLabel(title), S.calendarMeetingRecord(title)]
        // Each button as wide as it asks to be, on a wide window.
        let window = window(runtime, NSSize(width: 1600, height: 900), words: words); defer { window.close() }
        try await waitUntil { labels.allSatisfy { button(window, $0) != nil } }
        let asked = labels.map { button(window, $0)?.width ?? 0 }
        resize(window, NSSize(width: 330, height: 330)) // the smallest window: the sidebar at its narrowest, the page at its
        try await waitUntil { window.contentView?.frame.size == NSSize(width: 735, height: 560) && sidebar(window) == sidebarWidth.min }
        #expect(window.frame.width - (sidebar(window) ?? 0) == pageSmallestWidth)
        let content = window.convertToScreen(window.contentLayoutRect)
        try await waitUntil {
            let shown = labels.map { button(window, $0) }
            return zip(shown, asked).allSatisfy { rect, width in rect.map { content.contains($0) && abs($0.width - width) < 0.5 } ?? false }
                && frame(window, { $0.role == "AXStaticText" && $0.value == time }).map { $0.height < 2 * 15 } ?? false
        }
    }

    // spec: calendar R16: on a wide window the Meetings page's column grows past 520 points up to its readable width, and stays
    // centred in the page past it
    @Test(.timeLimit(.minutes(1))) func theMeetingsColumnGrowsWithAWideWindow() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try await runtime(dir)
        runtime.library.selection = .page(.meetings)
        let window = window(runtime, NSSize(width: 1600, height: 900)); defer { window.close() }
        func row() -> CGRect? { frame(window) { $0.identifier == "external.meeting-row" && $0.label.contains("Weekly sync") } }
        try await waitUntil { row().map { $0.width > 520 } ?? false }
        let column = try #require(row()), page = window.convertToScreen(window.contentLayoutRect)
        let sidebar = try #require(frame(window) { $0.role == "AXOutline" && $0.label == S.navLabel() })
        #expect(column.width <= windowSizes.meetingsMaxWidth)
        #expect(abs(column.midX - (sidebar.maxX + page.maxX) / 2) < 16, "centred in the page beside the sidebar")
    }
}
