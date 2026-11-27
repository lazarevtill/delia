// The ready notification on the Mac (docs/specs/recording.md R44), through the test runtime's composition and its stand-in
// notifier, which asks macOS nothing and shows nothing: one notification per note a run saves ready, "Notes ready" over its
// title under its id; none for a note ready at launch, during a recording from Record's click on, or with the switch off;
// macOS asked once, its refusal kept and said in Settings › General; a click opens its note, one that launched Delia once the
// notes are listed. Settings shows in a window of the test process, driven through its own controls' accessibility presses.
import AppKit
import AVFoundation
import DeliaCore
import DeliaStore
import Foundation
import SwiftUI
import Testing

@MainActor @Suite(.serialized) struct ReadyNotificationTests {
    private func held(_ runtime: AppRuntime) throws -> HeldNotifier { try #require(runtime.ready.notifier as? HeldNotifier) }
    /// A note as Stop leaves it, then its run's ready save, each published as the transcription publishes it; then the
    /// notification's decision, awaited.
    @discardableResult private func madeReady(_ runtime: AppRuntime, _ title: String, id: String? = nil) async throws -> String {
        let store = runtime.recording.store
        let note: StoredNote
        if let id { note = try await store.update(id) { $0.header.status = .processing } }
        else { note = try await store.create(startMs: nowMs(), title: title, startLocal: "2026-11-27 10:00", status: .processing) }
        runtime.transcription.noteSaved(note)
        runtime.transcription.noteSaved(try await store.update(note.header.id) { $0.header.status = .ready })
        await runtime.ready.posting?.value
        return note.header.id
    }

    // spec: recording R44: a run's ready save posts one notification, "Notes ready" over the note's title, under the note's id;
    // macOS is asked once, the first time one is due; the note made ready again, as Transcribe Again does, posts again under its
    // id, which replaces the first
    @Test(.timeLimit(.minutes(1))) func aNoteMadeReadyPostsOneNotification() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime)
        let id = try await madeReady(runtime, "Weekly sync")
        #expect(notifier.posts == [ReadyPost(id: id, title: S.islandNotesReady(), body: "Weekly sync")])
        #expect(notifier.asks == 1)
        let other = try await madeReady(runtime, "Planning")
        try await madeReady(runtime, "Planning", id: other)
        #expect(notifier.posts.map(\.id) == [id, other, other] && notifier.posts.last?.body == "Planning")
        #expect(notifier.asks == 1)
    }

    // spec: recording R44: a note ready at launch, listed as such, posts none, nor one published ready again (a My notes save)
    // or first seen ready; nothing is decided for them and macOS is not asked
    @Test(.timeLimit(.minutes(1))) func noneForANoteReadyAtLaunchOrPublishedReadyAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime), store = runtime.recording.store
        let listed = try await store.create(startMs: 1000, title: "Listed", startLocal: "2026-11-27 09:00", status: .ready)
        await runtime.library.reload()
        #expect(runtime.library.rows.map(\.id) == [listed.header.id])
        runtime.saver.saved(try await store.load(listed.header.id)) // ready again, as a My notes save publishes it
        var first = StoredNote(header: NoteHeader(id: "b", title: "First", startMs: 2, startLocal: "2026-11-27 09:01"))
        first.header.status = .ready
        runtime.recording.noteChanged(first) // first seen ready
        #expect(runtime.ready.posting == nil && notifier.posts.isEmpty && notifier.asks == 0)
    }

    // spec: recording R44: from Record's click on, paused or not, a note that becomes ready posts none, then or after the
    // recording; once nothing records, the next one does
    @Test(.timeLimit(.minutes(1))) func noneDuringARecordingFromRecordsClick() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime), hold = StartHold()
        soundingRecording(runtime)
        runtime.recording.startSession = { session in let opened = await session.start(); await hold.hold(); return opened }
        runtime.recording.record()
        try await waitUntil { hold.entered }
        #expect(runtime.recording.state == .starting)
        try await madeReady(runtime, "During the start")
        hold.release()
        try await waitUntil { runtime.recording.state == .recording }
        runtime.recording.pause()
        try await waitUntil { runtime.recording.pauseState == .paused }
        try await madeReady(runtime, "While paused")
        runtime.recording.stop()
        try await waitUntil { runtime.recording.state == .idle }
        #expect(runtime.ready.posting == nil && notifier.posts.isEmpty && notifier.asks == 0)
        let after = try await madeReady(runtime, "After the recording")
        #expect(notifier.posts.map(\.id) == [after])
    }

    // spec: recording R44: the switch, on by default and in a file from before it, saved before it is taken: off, a note made
    // ready posts none and macOS is not asked; on again, the next one posts
    @Test(.timeLimit(.minutes(1))) func theSwitchOffPostsNothingAndAsksNothing() async throws {
        #expect(MacSettings().readyNotification)
        let older = try JSONDecoder().decode(MacSettings.self, from: Data(#"{"version": 1, "launchAtLoginRegistered": false}"#.utf8))
        #expect(older.readyNotification)
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime)
        try await runtime.appSettings.update { $0.readyNotification = false }
        #expect(!AppSettings(dir: dir).value.readyNotification) // saved
        try await madeReady(runtime, "Off")
        #expect(runtime.ready.posting == nil && notifier.posts.isEmpty && notifier.asks == 0)
        try await runtime.appSettings.update { $0.readyNotification = true }
        let on = try await madeReady(runtime, "On")
        #expect(notifier.posts.map(\.id) == [on])
    }

    // spec: recording R44: a refusal is the user's: macOS is asked once, nothing posts then or after, and Delia never asks again;
    // a Mac that refused before Delia ever asked is not asked either
    @Test(.timeLimit(.minutes(1))) func aRefusalIsKeptAndNeverAskedAgain() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime)
        notifier.grants = false
        try await madeReady(runtime, "Refused")
        #expect(notifier.asks == 1 && notifier.posts.isEmpty && runtime.ready.refused)
        try await madeReady(runtime, "Again")
        #expect(notifier.asks == 1 && notifier.posts.isEmpty)
        let other = try tempDir(); defer { try? FileManager.default.removeItem(at: other.root) }
        let refusedBefore = try AppRuntime(dir: other, reconcileModels: false), before = try held(refusedBefore)
        before.answer = false
        try await madeReady(refusedBefore, "Off in System Settings")
        #expect(before.asks == 0 && before.posts.isEmpty && refusedBefore.ready.refused)
    }

    // spec: recording R44: Settings › General holds the switch; while macOS keeps the notifications off it says so in one plain
    // sentence with Open System Settings, which goes through the link seam to macOS's Notifications page for Delia; switched off,
    // through its own press, the sentence goes
    @Test(.timeLimit(.minutes(1))) func settingsSaysMacOSKeepsThemOff() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime)
        let window = try await general(runtime); defer { window.close() }
        #expect(accessibilityNodes(window).contains { $0.role == "AXCheckBox" && $0.label == S.settingsReadyNotification() && $0.value == "1" })
        #expect(!UIRunCheckRules.shows(accessibilityNodes(window), S.settingsReadyNotificationOffMac()))
        notifier.answer = false
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil) // as Delia comes to the front
        try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), S.settingsReadyNotificationOffMac()) }
        #expect(UIRunCheckRules.problems(S.settingsReadyNotificationOffMac(), try plainWords()).isEmpty)
        #expect(pressAccessibilityElement(window, label: S.captureOpenSettings()))
        try await waitUntil { !runtime.opened.isEmpty }
        #expect(runtime.opened == [URL(string: runtime.recording.config.mac.notificationSettings + "test")])
        #expect(pressAccessibilityElement(window, label: S.settingsReadyNotification()))
        try await waitUntil { !runtime.appSettings.value.readyNotification && !UIRunCheckRules.shows(accessibilityNodes(window), S.settingsReadyNotificationOffMac()) }
    }

    // spec: recording R44: a click on a notification, forwarded as the notification centre's delegate forwards it, opens its note
    // through the library and shows the window through the binding the app delegate makes (`connectReadyClicks`), as the
    // island's Open note does; one that launched Delia opens it once the notes
    // are listed, never before; one for a note that is gone or moved out of the notes opens nothing; another action opens nothing;
    // macOS's completion handler is called once for each
    @Test(.timeLimit(.minutes(1))) func aClickOpensItsNoteOnceTheNotesAreListed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime), store = runtime.recording.store
        var done = 0
        var shows: Int { runtime.windowShows }
        func click(_ id: String, default isDefault: Bool = true) {
            forwardClick(id: id, isDefaultAction: isDefault, to: notifier, done: { done += 1 })
        }
        let first = try await store.create(startMs: 1000, title: "First", startLocal: "2026-11-27 09:00", status: .ready).header.id
        let second = try await store.create(startMs: 2000, title: "Second", startLocal: "2026-11-27 09:10", status: .ready).header.id
        let moved = try await store.create(startMs: 3000, title: "Moved", startLocal: "2026-11-27 09:20", status: .ready).header.id
        click(first) // the click that launched Delia, before the listing
        #expect(done == 1)
        try await waitUntil { runtime.ready.waiting == first }
        #expect(runtime.library.selection == nil && shows == 0)
        await runtime.library.reload()
        runtime.ready.notesListed()
        try await waitUntil { runtime.library.selected?.header.id == first }
        #expect(shows == 1)
        click(second) // while running
        try await waitUntil { runtime.library.selected?.header.id == second }
        #expect(shows == 2 && done == 2)
        click(first, default: false) // a close, or another action
        #expect(done == 3)
        // Gone: an id never saved, and a note moved out of the notes folder, as the Trash does. The click after them opens its
        // note, so theirs have run by then.
        let bin = dir.root.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: try await store.folder(moved), to: bin.appending(path: moved))
        runtime.library.noteRemoved(moved)
        click("gone"); click(moved); click(first)
        try await waitUntil { runtime.library.selected?.header.id == first }
        #expect(shows == 3 && done == 6 && runtime.library.loadFailed == nil)
    }

    // spec: recording R44: a click that launched Delia when the launch's listing failed still opens its note, as it is read by
    // its id
    @Test(.timeLimit(.minutes(1))) func aClickOpensItsNoteWhenTheListingFailed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, list: { _ in throw CocoaError(.fileReadUnknown) }, reconcileModels: false), notifier = try held(runtime)
        let id = try await runtime.recording.store.create(startMs: 1000, title: "Kept", startLocal: "2026-11-27 09:00", status: .ready).header.id
        forwardClick(id: id, isDefaultAction: true, to: notifier, done: {})
        try await waitUntil { runtime.ready.waiting == id }
        await runtime.library.reload()
        #expect(runtime.library.listFailed)
        runtime.ready.notesListed()
        try await waitUntil { runtime.library.selected?.header.id == id }
        #expect(runtime.windowShows == 1)
    }

    // spec: recording R44: macOS is asked only for a note still due right before the request: a Record, or the switch saved off,
    // after the run scheduled the question and before the question reads its note's state, means no question and nothing posted
    @Test(.timeLimit(.minutes(1))) func noQuestionForANoteNoLongerDue() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime), recorded = StartHold()
        notifier.holdAsk = { await recorded.hold() }
        soundingRecording(runtime)
        let note = Task { try await madeReady(runtime, "Before Record") }
        try await waitUntil { recorded.entered }
        runtime.recording.record()
        recorded.release()
        _ = try await note.value
        #expect(notifier.asks == 0 && notifier.posts.isEmpty)
        try await waitUntil { runtime.recording.state == .recording }
        runtime.recording.stop()
        try await waitUntil { runtime.recording.state == .idle }
        let switched = StartHold()
        notifier.holdAsk = { await switched.hold() }
        let other = Task { try await madeReady(runtime, "Before the switch") }
        try await waitUntil { switched.entered }
        try await runtime.appSettings.update { $0.readyNotification = false }
        switched.release()
        _ = try await other.value
        #expect(notifier.asks == 0 && notifier.posts.isEmpty)
    }

    // spec: recording R44: while macOS's status is read, and while its question is open, the switch saved off means no question
    // and no notification, also once macOS answers Allow
    @Test(.timeLimit(.minutes(1))) func theSwitchSavedOffDuringTheWaitPostsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime)
        let status = StartHold()
        notifier.holdStatus = { await status.hold() }
        let note = Task { try await madeReady(runtime, "Status read") }
        try await waitUntil { status.entered }
        try await runtime.appSettings.update { $0.readyNotification = false }
        status.release()
        _ = try await note.value
        #expect(notifier.asks == 0 && notifier.posts.isEmpty)
        try await runtime.appSettings.update { $0.readyNotification = true }
        let answer = StartHold()
        notifier.holdAnswer = { await answer.hold() }
        let asked = Task { try await madeReady(runtime, "Question open") }
        try await waitUntil { answer.entered }
        try await runtime.appSettings.update { $0.readyNotification = false }
        answer.release() // Allow
        _ = try await asked.value
        #expect(notifier.asks == 1 && notifier.answer == true && notifier.posts.isEmpty)
    }

    // spec: recording R44: macOS's question is asked once while it is open: a note made ready before a recording, which started
    // and ended while the question was open, posts nothing; one made ready after it waits for the same question and posts after
    // Allow
    @Test(.timeLimit(.minutes(1))) func oneQuestionWhileItIsOpenAndOnlyNotesStillDuePost() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        // A gate any number of asks wait at, so a second question fails the count rather than hanging the run.
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime), answer = AsyncGate()
        var reads = 0
        notifier.holdStatus = { reads += 1 }
        notifier.holdAnswer = { await answer.wait() }
        let before = Task { try await madeReady(runtime, "Before the recording") }
        try await waitUntil { notifier.asks == 1 }
        soundingRecording(runtime)
        runtime.recording.record()
        try await waitUntil { runtime.recording.state == .recording }
        runtime.recording.stop()
        try await waitUntil { runtime.recording.state == .idle }
        let after = Task { try await madeReady(runtime, "After the recording") }
        try await waitUntil { reads == 2 } // its status read, nil, so it takes the open question
        await answer.open() // Allow
        _ = try await before.value
        let id = try await after.value
        #expect(notifier.asks == 1 && notifier.posts.map(\.id) == [id])
    }

    // spec: recording R44: a request that fails is no refusal: macOS stays unasked, Settings says nothing of it, nothing posts,
    // and the next note due asks again
    @Test(.timeLimit(.minutes(1))) func aFailedRequestIsNoRefusal() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime)
        notifier.fails = true
        try await madeReady(runtime, "Failed")
        #expect(notifier.asks == 1 && notifier.posts.isEmpty && !runtime.ready.refused)
        notifier.fails = false
        let id = try await madeReady(runtime, "Asked again")
        #expect(notifier.asks == 2 && notifier.posts.map(\.id) == [id] && !runtime.ready.refused)
    }

    // spec: recording R44: a file imported is saved processing and published, so its run's ready save posts one notification,
    // with the file's name as the title
    @Test(.timeLimit(.minutes(1))) func anImportMadeReadyPostsOneNotification() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let files = dir.root.appending(path: "files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), notifier = try held(runtime)
        await runtime.library.reload()
        let sound = files.appending(path: "Weekly sync.wav")
        let file = try AVAudioFile(forWriting: sound, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                                               AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true])
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8000)); buffer.frameLength = 8000
        try file.write(from: buffer); file.close()
        runtime.importer.add([sound])
        try await waitUntil { runtime.importer.importing == nil && runtime.importer.waiting == 0 && !runtime.library.rows.isEmpty }
        let row = try #require(runtime.library.rows.first)
        #expect(row.header.status == .processing && notifier.posts.isEmpty)
        // Its run's ready save, as the transcription publishes it; no engine runs in the host.
        runtime.transcription.noteSaved(try await runtime.recording.store.update(row.id) { $0.header.status = .ready })
        await runtime.ready.posting?.value
        #expect(notifier.posts == [ReadyPost(id: row.id, title: S.islandNotesReady(), body: "Weekly sync")])
    }

    // spec: recording R44: a check data folder, from an argument or from saved defaults, the UI check's runtime and any check
    // launch hold the stand-in; only a launch that is none of them makes macOS's notifier
    @Test func aCheckDataFolderNeverGetsMacOSNotifications() {
        var made = 0
        let real = HeldNotifier()
        func chosen(checkData: Bool, synthetic: Bool, launch: [String]) -> any Notifier {
            readyNotifier(checkData: checkData, synthetic: synthetic, launch: launch) { made += 1; return real }
        }
        #expect(chosen(checkData: true, synthetic: false, launch: ["Delia"]) !== real, "a check data folder from saved defaults")
        #expect(chosen(checkData: false, synthetic: true, launch: ["Delia"]) !== real)
        #expect(chosen(checkData: true, synthetic: true, launch: ["Delia", "-DeliaUICheck", "/tmp/u"]) !== real)
        #expect(chosen(checkData: false, synthetic: false, launch: ["Delia", "-DeliaRunCheck", "/tmp/r"]) !== real)
        #expect(made == 0)
        #expect(chosen(checkData: false, synthetic: false, launch: ["Delia"]) === real && made == 1)
    }
}

/// Settings › General alone in a grouped form, off screen, once the ready notification's switch shows.
@MainActor private func general(_ runtime: AppRuntime) async throws -> NSWindow {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Form { LaunchAtLoginSection(login: runtime.login, work: runtime.settingsWork, ready: ReadyNotificationRows(runtime: runtime)) }.formStyle(.grouped).frame(width: 480))
    window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
    NSApp.finishLaunching(); askOwnAccessibility()
    try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), S.settingsReadyNotification()) }
    return window
}
/// The plain-words rule's lists, as the UI check reads them.
private func plainWords() throws -> PlainWords {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try JSONDecoder().decode(PlainWords.self, from: Data(contentsOf: root.appending(path: "shared/config/plain-language.json")))
}
