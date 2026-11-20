import AppKit
import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import Synchronization
import SwiftUI
import Testing

/// What the stand-in for the network was asked to send: no test reaches a server here; DeliaNet's tests post to a local
/// one.
private final class Sent: Sendable {
    let posts = Mutex<[(url: URL, body: Data, direct: Bool)]>([])
    let answer: Result<Int, WebhookSendError>
    init(_ answer: Result<Int, WebhookSendError> = .success(204)) { self.answer = answer }
    var count: Int { posts.withLock { $0.count } }
    var last: (url: URL, body: [String: Any], direct: Bool)? {
        posts.withLock { $0.last }.map { ($0.url, (try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any]) ?? [:], $0.direct) }
    }
}

@MainActor private func runtime(_ dir: DataDir, _ sent: Sent, keys: WebhookKeys = .memory()) throws -> AppRuntime {
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, webhookKeys: keys)
    runtime.webhook.post = { url, body, _, direct in
        sent.posts.withLock { $0.append((url, body, direct)) }
        return sent.answer
    }
    return runtime
}

// The address is taken by R1 and kept only in the Keychain: never in `settings.json`; the window knows only its host.
// spec: webhook R1
@MainActor @Test(.timeLimit(.minutes(1))) func anAddressIsSavedOnlyInTheKeychainAndShownOnlyByItsHost() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let keys = WebhookKeys.memory(), webhook = try runtime(dir, Sent(), keys: keys).webhook
    #expect(await !webhook.save("http://example.com/hook") && webhook.host == nil && webhook.settingsMessage == S.webhookRefused())
    #expect(try keys.read() == nil)
    #expect(await webhook.save("  HTTPS://Hooks.Zapier.com/hooks/catch/1/abc/  "))
    #expect(webhook.host == "hooks.zapier.com" && webhook.settingsMessage.isEmpty)
    let saved = try keys.read()
    #expect(saved?.address == "https://Hooks.Zapier.com/hooks/catch/1/abc/" && saved?.host == "hooks.zapier.com")
    await webhook.choose(.slack)
    let settings = try String(contentsOf: dir.root.appending(path: "settings.json"), encoding: .utf8)
    #expect(settings.contains(#""webhookFormat" : "slack""#) && !settings.lowercased().contains("hooks.zapier.com"))
    await webhook.remove()
    let gone = try keys.read()
    #expect(webhook.host == nil && gone == nil)
    await webhook.remove() // removing one that is not there is no error
    #expect(webhook.settingsMessage.isEmpty)
    // A Keychain that fails says so in plain words and changes nothing.
    let broken = WebhookKeys.memory(hold: { _ in throw POSIXError(.EIO) })
    let failing = try runtime(try tempDir(), Sent(), keys: broken).webhook
    #expect(await !failing.save("https://hooks.example.com/x") && failing.host == nil && failing.settingsMessage == S.webhookKeychain())
}

// Test sends one fixed line with no call content, in the format chosen.
// spec: webhook R3
@MainActor @Test(.timeLimit(.minutes(1))) func testSendsOneFixedLineInTheFormatChosen() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let sent = Sent(), webhook = try runtime(dir, sent).webhook
    await webhook.test()
    #expect(sent.count == 0 && webhook.settingsMessage == S.webhookErrorNone())
    #expect(await webhook.save("http://localhost:5678/webhook/x"))
    await webhook.test()
    #expect(sent.last?.url.absoluteString == "http://localhost:5678/webhook/x" && sent.last?.direct == true)
    #expect(sent.last?.body as NSDictionary? == ["test": true, "text": S.webhookTestLine()] as NSDictionary)
    #expect(webhook.settingsMessage == S.settingsWebhookTested())
    await webhook.choose(.slack); await webhook.test()
    #expect(sent.last?.body as NSDictionary? == ["text": S.webhookTestLine()] as NSDictionary)
}

/// A ready note with a line, as a run saves it.
private func readyNote(_ store: NoteStore) async throws -> StoredNote {
    var note = try await store.create(startMs: 1_000, title: "Release planning", startLocal: "2026-11-17 09:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 1_000 + 63 * 60_000
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "a", speaker: "me", startMs: 81_000, endMs: 82_000, text: "We ship on Friday.")]
    return try await store.save(note)
}

// Send to webhook sends the note clicked, with My notes still being typed saved first, to the address the page showed,
// only on the click, and says Sent or why not in plain words.
// spec: webhook R2 R4
@MainActor @Test(.timeLimit(.minutes(1))) func sendSendsTheReadyNoteClickedWithItsNotesSavedFirst() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let sent = Sent(), runtime = try runtime(dir, sent), webhook = runtime.webhook, store = runtime.recording.store
    let note = try await readyNote(store)
    #expect(await webhook.save("https://hooks.example.com/abc"))
    runtime.saver.typed(id: note.header.id, text: "Release on Friday") // not saved yet
    let shown = try #require(webhook.shown)
    #expect(await webhook.send(note.header.id, to: shown) == S.notesWebhookSent())
    let body = try #require(sent.last?.body)
    #expect(sent.last?.url.absoluteString == "https://hooks.example.com/abc" && sent.last?.direct == false)
    #expect(body as NSDictionary == ["title": "Release planning", "start": "2026-11-17 09:00", "startMs": 1_000, "minutes": 63, "people": [String](),
                                     "agenda": NSNull(), "myNotes": "Release on Friday", "summary": NSNull(),
                                     "transcript": [["speaker": "Me", "start": "1:21", "startMs": 81_000, "text": "We ship on Friday."]]] as NSDictionary)
    // A Save after the page read the webhook sends nothing.
    #expect(await webhook.save("https://hooks.example.com/other"))
    #expect(await webhook.send(note.header.id, to: shown) == S.webhookChanged() && sent.count == 1)
    // A note that is not ready sends nothing.
    _ = try await store.update(note.header.id) { $0.header.status = .processing }
    #expect(await webhook.send(note.header.id, to: try #require(webhook.shown)) == S.noteChanged() && sent.count == 1)
}

// spec: webhook R4: the address is taken again by R1, and goes only to the host it was saved for
@MainActor @Test(.timeLimit(.minutes(1))) func anAddressThatNoLongerHoldsSendsNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let keys = WebhookKeys.memory(), sent = Sent(), runtime = try runtime(dir, sent, keys: keys)
    let note = try await readyNote(runtime.recording.store)
    #expect(await runtime.webhook.save("https://hooks.example.com/abc"))
    try keys.save("https://elsewhere.example.org/abc", "hooks.example.com") // changed behind Delia's back
    #expect(await runtime.webhook.send(note.header.id, to: try #require(runtime.webhook.shown)) == S.webhookRefused())
    try keys.save("http://example.com/abc", "example.com")
    #expect(await runtime.webhook.send(note.header.id, to: try #require(runtime.webhook.shown)) == S.webhookRefused() && sent.count == 0)
}

// spec: webhook R4: each answer in plain words
@MainActor @Test(.timeLimit(.minutes(1))) func eachAnswerIsSaidInPlainWords() async throws {
    for (answer, message) in [(Result<Int, WebhookSendError>.success(200), S.notesWebhookSent()), (.success(302), S.webhookErrorStatus("302")),
                              (.success(500), S.webhookErrorStatus("500")), (.failure(.timeout), S.webhookUnreachable()),
                              (.failure(.network), S.webhookUnreachable()), (.failure(.tooLarge), S.webhookTooLarge())] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try runtime(dir, Sent(answer))
        let note = try await readyNote(runtime.recording.store)
        #expect(await runtime.webhook.save("https://hooks.example.com/abc"))
        #expect(await runtime.webhook.send(note.header.id, to: try #require(runtime.webhook.shown)) == message)
    }
}

/// Holds one step of the memory Keychain until the test opens it, the first time that step runs.
private final class Hold: Sendable {
    let step: String, entered = Mutex(false), gate = DispatchSemaphore(value: 0)
    init(_ step: String) { self.step = step }
    func run(_ name: String) { if name == step, entered.withLock({ let first = !$0; $0 = true; return first }) { gate.wait() } }
    var isIn: Bool { entered.withLock { $0 } }
}

// An address saved after the question was answered never gets the call: the destination the question showed is checked
// again once the notes are saved and the note is read, and once the address is read again.
// spec: webhook R4
@MainActor @Test(.timeLimit(.minutes(1))) func anAddressSavedWhileSendPreparesGetsNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let keys = WebhookKeys.memory(), sent = Sent(), runtime = try runtime(dir, sent, keys: keys), webhook = runtime.webhook
    let note = try await readyNote(runtime.recording.store), store = runtime.recording.store
    #expect(await webhook.save("https://hooks.example.com/abc"))
    let shown = try #require(webhook.shown)
    // My notes still saving when Send is clicked: the save waits until the address has changed.
    let saving = AsyncGate(), entered = Mutex(false)
    runtime.saver.write = { id, text in entered.withLock { $0 = true }; await saving.wait(); return try await store.update(id) { $0.body.myNotes = text } }
    runtime.saver.typed(id: note.header.id, text: "Release on Friday")
    let sending = Task { await webhook.send(note.header.id, to: shown) }
    while !entered.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await webhook.save("https://other.example.org/xyz"))
    await saving.open()
    #expect(await sending.value == S.webhookChanged() && sent.count == 0)
    // The Keychain changed behind Delia's back after the note was read: the host the question named is checked too.
    try keys.save("https://hooks.example.org/abc", "hooks.example.org")
    #expect(await webhook.send(note.header.id, to: try #require(webhook.shown)) == S.webhookChanged() && sent.count == 0)
}

// Two Saves never leave two addresses: the controller writes one at a time. The memory Keychain keeps items unique by
// account, as the Keychain does, so two adds of two hosts would make two.
// spec: webhook R1
@MainActor @Test(.timeLimit(.minutes(1))) func overlappingSavesKeepOneAddress() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let hold = Hold("add"), keychain = MemoryKeychain(), keys = keychain.keys(hold: { hold.run($0) })
    let webhook = try runtime(dir, Sent(), keys: keys).webhook
    let first = Task { await webhook.save("https://one.example.com/a") }
    while !hold.isIn { try await Task.sleep(for: .milliseconds(5)) }
    #expect(webhook.busy)
    let second = Task { await webhook.save("https://two.example.com/b") }
    try await Task.sleep(for: .milliseconds(50))
    hold.gate.signal()
    let one = await first.value, two = await second.value
    #expect(one && two)
    #expect(try keys.read()?.host == webhook.host && webhook.host == "two.example.com" && !webhook.busy)
    #expect(keychain.items.withLock { $0.map(\.host) } == ["two.example.com"])
}

// An add that fails after the delete leaves no address, and the window says so: never the old host with no item behind it.
// A delete that fails changes nothing.
// spec: webhook R1
@MainActor @Test(.timeLimit(.minutes(1))) func aSaveThatFailsAfterTheDeleteShowsNoAddress() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let failing = Mutex<Set<String>>([])
    let keys = WebhookKeys.memory(hold: { step in if failing.withLock({ $0.contains(step) }) { throw POSIXError(.EIO) } })
    let webhook = try runtime(dir, Sent(), keys: keys).webhook
    #expect(await webhook.save("https://one.example.com/a"))
    let revision = webhook.revision
    failing.withLock { $0 = ["delete"] }
    #expect(await !webhook.save("https://two.example.com/b"))
    #expect(try keys.read()?.host == "one.example.com" && webhook.host == "one.example.com" && webhook.revision == revision)
    failing.withLock { $0 = ["add"] }
    #expect(await !webhook.save("https://two.example.com/b"))
    #expect(try keys.read() == nil && webhook.host == nil && webhook.revision > revision && webhook.settingsMessage == S.webhookKeychain())
    #expect(webhook.shown == nil) // Send to webhook is off, with nothing behind it
}

// An item another app made with the service first, whose access list may let others read it, is never written into:
// Save deletes it and adds Delia's own.
// spec: webhook R1
@MainActor @Test(.timeLimit(.minutes(1))) func aForeignItemIsReplacedNeverWrittenInto() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let keychain = MemoryKeychain()
    keychain.items.withLock { $0 = [MemoryKeychain.Item(host: "other.example.net", address: "https://other.example.net/x", owner: "another app")] }
    let webhook = try runtime(dir, Sent(), keys: keychain.keys()).webhook
    #expect(await webhook.save("https://hooks.example.com/abc"))
    let items = keychain.items.withLock { $0 }
    #expect(items.map(\.host) == ["hooks.example.com"] && items.allSatisfy { $0.owner == nil })
}

// A My notes save that fails sends nothing: the call would carry the text saved before.
// spec: webhook R4
@MainActor @Test(.timeLimit(.minutes(1))) func aMyNotesSaveThatFailsSendsNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let sent = Sent(), runtime = try runtime(dir, sent)
    let note = try await readyNote(runtime.recording.store)
    #expect(await runtime.webhook.save("https://hooks.example.com/abc"))
    runtime.saver.write = { _, _ in throw POSIXError(.EIO) }
    runtime.saver.typed(id: note.header.id, text: "the private part, removed")
    #expect(await runtime.webhook.send(note.header.id, to: try #require(runtime.webhook.shown)) == S.webhookUnsaved() && sent.count == 0)
}

// The address field hides what is typed, as a password's does: its path holds the service's key.
// spec: webhook R1
@MainActor @Test(.timeLimit(.minutes(1))) func theAddressFieldHidesWhatIsTyped() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try runtime(dir, Sent())
    let host = NSHostingView(rootView: Form { WebhookSection(runtime: runtime) }.formStyle(.grouped).frame(width: 480, height: 400))
    let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 480, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    for _ in 0..<20 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
    func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    let fields = views(host).compactMap { $0 as? NSTextField }.filter(\.isEditable)
    #expect(!fields.isEmpty && fields.allSatisfy { $0 is NSSecureTextField })
}

// A Save still writing is a change: its item is in the Keychain before the Save ends, so a Send in that time stops, also
// for an address on the host the question named.
// spec: webhook R4
@MainActor @Test(.timeLimit(.minutes(1))) func aSaveStillWritingStopsSend() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let hold = Hold("added"), keychain = MemoryKeychain(), sent = Sent()
    keychain.items.withLock { $0 = [MemoryKeychain.Item(host: "hooks.example.com", address: "https://hooks.example.com/a")] }
    let runtime = try runtime(dir, sent, keys: keychain.keys(hold: { hold.run($0) })), webhook = runtime.webhook
    await webhook.load()
    let note = try await readyNote(runtime.recording.store), shown = try #require(webhook.shown)
    let saving = Task { await webhook.save("https://hooks.example.com/b") }
    while !hold.isIn { try await Task.sleep(for: .milliseconds(5)) } // B is in the Keychain; the Save has not ended
    #expect(await webhook.send(note.header.id, to: shown) == S.webhookChanged() && sent.count == 0)
    hold.gate.signal()
    #expect(await saving.value)
}

// spec: webhook R2 R4: the saved summary goes, as JSON and in a Slack message, and the question names it; a summary file a
// newer Delia wrote sends nothing
@MainActor @Test(.timeLimit(.minutes(1))) func theSavedSummaryGoesAndTheQuestionNamesIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let sent = Sent(), runtime = try runtime(dir, sent), webhook = runtime.webhook, store = runtime.recording.store
    let note = try await readyNote(store), id = note.header.id
    let answer = SummaryAnswer(text: "Ship on Friday (1:21).", template: "general", preset: "apple", model: "", createdMs: 1)
    _ = try await store.saveAnswer(id, slot: .summary, answer: answer, readWith: note, people: [], agenda: nil, limits: MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000), edits: 0, gate: EditGate())
    #expect(await webhook.save("https://hooks.example.com/abc"))
    #expect(await webhook.send(id, to: try #require(webhook.shown)) == S.notesWebhookSent())
    #expect(sent.last?.body["summary"] as? String == "Ship on Friday (1:21).")
    await webhook.choose(.slack)
    #expect(await webhook.send(id, to: try #require(webhook.shown)) == S.notesWebhookSent())
    #expect((sent.last?.body["text"] as? String)?.hasSuffix("\n\nShip on Friday (1:21).") == true)
    for question in [S.noteWebhookSends("h"), S.noteWebhookSendsSlack("h")] {
        #expect(question.localizedCaseInsensitiveContains(S.exportSummaryMac()), "the question names all that goes")
    }
    try Data(#"{"version": 3, "summary": null, "followUps": {}}"#.utf8).write(to: store.folder(id).appending(path: "summary.json"))
    #expect(await webhook.send(id, to: try #require(webhook.shown)) == S.summaryErrorNewerMac() && sent.count == 2)
}

// spec: webhook R2 R4: a call goes with its people and agenda as saved, once the people still being saved are saved; a
// meeting file set aside goes as none; one a newer Delia wrote, or one that can be neither read nor set aside, sends nothing
@MainActor @Test(.timeLimit(.minutes(1))) func aCallGoesWithItsPeopleAndAgenda() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let sent = Sent(), runtime = try runtime(dir, sent), webhook = runtime.webhook, store = runtime.recording.store
    let id = try await readyNote(store).header.id
    _ = try await store.changePeople(id, limits: runtime.people.limits) { _ in MeetingFile(attendees: ["Ana Ruiz"], agenda: "Plan the launch") }
    #expect(await webhook.save("https://hooks.example.com/abc"))
    runtime.people.add(id, "bo@example.com")
    #expect(await webhook.send(id, to: try #require(webhook.shown)) == S.notesWebhookSent())
    #expect(sent.last?.body["people"] as? [String] == ["Ana Ruiz", "bo@example.com"] && sent.last?.body["agenda"] as? String == "Plan the launch")
    let file = try store.folder(id).appending(path: "meeting.json")
    try Data(#"{"version": 2}"#.utf8).write(to: file)
    #expect(await webhook.send(id, to: try #require(webhook.shown)) == S.webhookPeopleNewerMac() && sent.count == 1)
    // A broken file that cannot be set aside, as when a folder takes its `.bad` name, sends nothing and stays.
    try Data("not json".utf8).write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    #expect(await webhook.send(id, to: try #require(webhook.shown)) == S.webhookPeopleUnreadableMac() && sent.count == 1)
    #expect(try Data(contentsOf: file) == Data("not json".utf8))
    // Once it can be set aside, the call goes with no people and no agenda, as a summary file set aside goes with none.
    try FileManager.default.removeItem(at: URL(filePath: file.path + ".bad"))
    #expect(await webhook.send(id, to: try #require(webhook.shown)) == S.notesWebhookSent())
    #expect(sent.last?.body["people"] as? [String] == [] && sent.last?.body["agenda"] is NSNull && sent.count == 2)
}

// spec: webhook R4: a people change that failed to save sends nothing, and the page says why
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedPeopleSaveSendsNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let failing = Shared(true), sent = Sent()
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
        if failing.value, url.lastPathComponent == "meeting.json" { throw POSIXError(.EIO) }
        try writeAtomic(data, to: url)
    })
    runtime.webhook.post = { url, body, _, direct in sent.posts.withLock { $0.append((url, body, direct)) }; return sent.answer }
    let webhook = runtime.webhook, id = try await readyNote(runtime.recording.store).header.id
    #expect(await webhook.save("https://hooks.example.com/abc"))
    runtime.people.add(id, "Ana")
    #expect(await webhook.send(id, to: try #require(webhook.shown)) == S.peopleUnsavedMac() && sent.count == 0)
    failing.value = false
    runtime.people.add(id, "Ana")
    #expect(await webhook.send(id, to: try #require(webhook.shown)) == S.notesWebhookSent() && sent.last?.body["people"] as? [String] == ["Ana"])
}
