import AppKit
import DeliaCore
import Foundation
import Testing

// spec: setup R13 R14: the sidebar is Home and Notes only, a note shows under Notes, and the run check names the welcome
// screen, Home, Notes and a note
@Test func theSidebarIsHomeAndNotesAndANoteShowsUnderNotes() {
    #expect(Page.allCases == [.home, .notes])
    #expect(Selection.page(.home).sidebarPage == .home && Selection.page(.notes).sidebarPage == .notes)
    #expect(Selection.note("n1").sidebarPage == .notes)
    #expect(windowReport(welcomed: false, selection: .note("n1")) == "welcome")
    #expect(windowReport(welcomed: true, selection: nil) == "home")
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
        if source == .microphone { await getStarted(ui, ask: { _ in asked.append((.system, .intro)) }, finish: { finished += 10 }) }
    }, finish: { finished += 1 })
    #expect(asked.map(\.0) == [.microphone, .system] && asked.map(\.1) == [.microphone, .callSound])
    #expect(finished == 1)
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

