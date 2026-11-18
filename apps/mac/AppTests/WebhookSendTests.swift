import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import Synchronization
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
    let broken = WebhookKeys(read: { throw POSIXError(.EIO) }, save: { _, _ in throw POSIXError(.EIO) }, delete: { throw POSIXError(.EIO) })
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
    let shown = webhook.revision
    #expect(await webhook.send(note.header.id, shown: shown) == S.notesWebhookSent())
    let body = try #require(sent.last?.body)
    #expect(sent.last?.url.absoluteString == "https://hooks.example.com/abc" && sent.last?.direct == false)
    #expect(body as NSDictionary == ["title": "Release planning", "start": "2026-11-17 09:00", "startMs": 1_000, "minutes": 63, "people": [String](),
                                     "agenda": NSNull(), "myNotes": "Release on Friday", "summary": NSNull(),
                                     "transcript": [["speaker": "Me", "start": "1:21", "startMs": 81_000, "text": "We ship on Friday."]]] as NSDictionary)
    // A Save after the page read the webhook sends nothing.
    #expect(await webhook.save("https://hooks.example.com/other"))
    #expect(await webhook.send(note.header.id, shown: shown) == S.webhookChanged() && sent.count == 1)
    // A note that is not ready sends nothing.
    _ = try await store.update(note.header.id) { $0.header.status = .processing }
    #expect(await webhook.send(note.header.id, shown: webhook.revision) == S.noteChanged() && sent.count == 1)
}

// spec: webhook R4: the address is taken again by R1, and goes only to the host it was saved for
@MainActor @Test(.timeLimit(.minutes(1))) func anAddressThatNoLongerHoldsSendsNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let keys = WebhookKeys.memory(), sent = Sent(), runtime = try runtime(dir, sent, keys: keys)
    let note = try await readyNote(runtime.recording.store)
    #expect(await runtime.webhook.save("https://hooks.example.com/abc"))
    try keys.save("https://elsewhere.example.org/abc", "hooks.example.com") // changed behind Delia's back
    #expect(await runtime.webhook.send(note.header.id, shown: runtime.webhook.revision) == S.webhookRefused())
    try keys.save("http://example.com/abc", "example.com")
    #expect(await runtime.webhook.send(note.header.id, shown: runtime.webhook.revision) == S.webhookRefused() && sent.count == 0)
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
        #expect(await runtime.webhook.send(note.header.id, shown: runtime.webhook.revision) == message)
    }
}
