// Spec: docs/specs/webhook.md
// The webhook on the Mac (R1 to R4): the address in the Keychain only, the window knowing only its host; the format a
// setting; Test's one fixed line; and Send to webhook on a ready note, only on a click.

import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import Observation
import Security
import Synchronization
import SwiftUI

/// `shared/config/webhook.json` (R2, R4).
struct WebhookConfig: Decodable {
    let slackChars: Int, requestSeconds: Double, maxAnswerBytes: Int
    var limits: WebhookLimits { WebhookLimits(requestSeconds: requestSeconds, maxAnswerBytes: maxAnswerBytes) }
}

/// Where the address is kept: the login Keychain, a generic password whose service is `webhook.<identifier>`, its account
/// the host it was saved for and its data the address; tests keep it in memory, so they never touch the user's Keychain.
struct WebhookKeys: Sendable {
    var read: @Sendable () throws -> (address: String, host: String)?
    var save: @Sendable (_ address: String, _ host: String) throws -> Void
    var delete: @Sendable () throws -> Void

    static func keychain(service: String) -> WebhookKeys {
        WebhookKeys(
            read: {
                var found: CFTypeRef?
                let status = SecItemCopyMatching(query(service).merging([kSecReturnAttributes as String: true, kSecReturnData as String: true,
                                                                         kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &found)
                if status == errSecItemNotFound { return nil }
                try check(status)
                guard let item = found as? [String: Any], let host = item[kSecAttrAccount as String] as? String,
                      let data = item[kSecValueData as String] as? Data, let address = String(data: data, encoding: .utf8) else { return nil }
                return (address, host)
            },
            save: { address, host in
                let status = SecItemDelete(query(service) as CFDictionary)
                if status != errSecItemNotFound { try check(status) }
                try check(SecItemAdd(query(service).merging([kSecAttrAccount as String: host, kSecValueData as String: Data(address.utf8)]) { $1 } as CFDictionary, nil))
            },
            delete: {
                let status = SecItemDelete(query(service) as CFDictionary)
                if status != errSecItemNotFound { try check(status) }
            })
    }
    private static func query(_ service: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] }
    /// A Keychain failure by its status only: never the address or its host.
    private static func check(_ status: OSStatus) throws { if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) } }
    static func memory() -> WebhookKeys {
        let saved = Mutex<(address: String, host: String)?>(nil)
        return WebhookKeys(read: { saved.withLock { $0 } }, save: { address, host in saved.withLock { $0 = (address, host) } },
                           delete: { saved.withLock { $0 = nil } })
    }
}

@MainActor @Observable final class WebhookController {
    /// The saved address's host, the only part of it the window shows; nil when none is saved.
    private(set) var host: String?
    /// Counts each Save, Remove and change of the format: Send sends only what the page showed (R4).
    private(set) var revision = 0
    /// What Settings' Save, Remove or Test last ran into, or Test's success; empty otherwise.
    private(set) var settingsMessage = ""
    /// The note Send to webhook asks about, until the question is answered.
    var asked: String?
    /// The POST; tests hold it, so they reach no server.
    @ObservationIgnored var post: @Sendable (URL, Data, WebhookLimits, Bool) async -> Result<Int, WebhookSendError> = { await postWebhook($0, body: $1, limits: $2, direct: $3) }
    private let keys: WebhookKeys, settings: AppSettings, config: WebhookConfig, store: NoteStore, saver: NoteSaver
    init(keys: WebhookKeys, settings: AppSettings, config: WebhookConfig, store: NoteStore, saver: NoteSaver) {
        self.keys = keys; self.settings = settings; self.config = config; self.store = store; self.saver = saver
    }
    /// The format chosen in Settings, JSON when none is (R1).
    var format: WebhookFormat { settings.value.webhookFormat ?? .json }

    /// Reads which host the saved address is for, off the main actor.
    func load() async { host = (try? await keychain { try $0.read() })?.host }
    /// R1: the address typed, taken by R1, saved in the Keychain with its host; one refused or that cannot be saved
    /// changes nothing and Settings says why. True once saved.
    func save(_ typed: String) async -> Bool {
        guard case .success(let address) = webhookURL(typed), let host = webhookHost(address) else { settingsMessage = S.webhookRefused(); return false }
        do { try await keychain { try $0.save(address, host) } } catch { settingsMessage = failed(); return false }
        self.host = host; revision += 1; settingsMessage = ""
        return true
    }
    /// R1: the address goes from the Keychain; one that is not there is no error.
    func remove() async {
        do { try await keychain { try $0.delete() } } catch { settingsMessage = failed(); return }
        host = nil; revision += 1; settingsMessage = ""
    }
    /// R1: the format, saved before it is taken; one that cannot be saved changes nothing.
    func choose(_ format: WebhookFormat) async {
        do { try await settings.update { $0.webhookFormat = format }; revision += 1; settingsMessage = "" }
        catch { appLog.error("settings-save-failed"); settingsMessage = S.captureChoiceNotSaved() }
    }
    /// R3: one fixed line with no call content.
    func test() async {
        guard let body = try? webhookTestBody(format: format, line: S.webhookTestLine()) else { return }
        settingsMessage = await deliver(body) ?? S.settingsWebhookTested()
    }
    /// R4: the ready note `id`, as saved once the My notes still being typed are saved, to the address and in the format
    /// the page showed, `shown` being the revision it read; what the note page says after.
    func send(_ id: String, shown: Int) async -> String {
        guard shown == revision else { return S.webhookChanged() }
        let format = format
        await saver.flush()
        guard let note = try? await store.load(id) else { return S.notesErrorGone() }
        guard note.header.status == .ready else { return S.noteChanged() }
        let names = Dictionary(note.body.speakers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        // The Mac reads no people, agenda or summary yet: none goes.
        let call = WebhookCall(title: note.header.title, start: note.header.startLocal, startMs: note.header.startMs,
                               minutes: callMinutes(startMs: note.header.startMs, endMs: note.header.endMs), people: [], agenda: nil,
                               myNotes: note.body.myNotes, summary: nil,
                               lines: note.body.lines.map { WebhookLine(speaker: names[$0.speaker] ?? $0.speaker, start: clockText($0.startMs),
                                                                        startMs: $0.startMs, text: $0.text) })
        guard let body = try? webhookBody(call, format: format, minutesLabel: S.exportMinutes(), slackChars: config.slackChars) else {
            return S.webhookUnreachable()
        }
        return await deliver(body) ?? S.notesWebhookSent()
    }

    /// The saved address, read again, taken again by R1 and only to the host it was saved for, then the POST: nil once a
    /// 2xx answered, else why not. Nothing of the address reaches a log.
    private func deliver(_ body: Data) async -> String? {
        let saved: (address: String, host: String)?
        do { saved = try await keychain { try $0.read() } } catch { return failed() }
        guard let saved else { return S.webhookErrorNone() }
        guard case .success(let address) = webhookURL(saved.address), webhookHost(address) == saved.host, let url = URL(string: address) else {
            return S.webhookRefused()
        }
        switch await post(url, body, config.limits, isLocalHost(saved.host)) {
        case .success(200...299): return nil
        case .success(let status): return S.webhookErrorStatus(String(status))
        case .failure(.tooLarge): return S.webhookTooLarge()
        case .failure: return S.webhookUnreachable()
        }
    }
    /// A Keychain failure: its code alone goes to the log, and the words to say.
    private func failed() -> String { appLog.error("webhook-keychain-failed"); return S.webhookKeychain() }
    /// The Keychain off the main actor, which it may hold.
    private func keychain<T: Sendable>(_ work: @escaping @Sendable (WebhookKeys) throws -> T) async throws -> T {
        let keys = keys
        return try await Task.detached { try work(keys) }.value
    }
}

/// Settings' Webhook (R1, R3): what it does, the host it sends to, the address field with Save, the format, Test and
/// Remove; the address is never shown back.
struct WebhookSection: View {
    let runtime: AppRuntime
    @State private var typed = ""
    var body: some View {
        let webhook = runtime.webhook
        Section(S.settingsWebhook()) {
            Text(S.settingsWebhookKeychain()).font(.caption).foregroundStyle(.secondary)
            Text(webhook.host.map { S.settingsWebhookSaved($0) } ?? S.settingsWebhookNone())
            HStack {
                // A drawn field, so the empty row reads as one to type into.
                TextField(S.settingsWebhookUrl(), text: $typed).textFieldStyle(.roundedBorder)
                Button(S.settingsWebhookSave()) { let text = typed; runtime.settingsWork.run { if await webhook.save(text) { typed = "" } } }
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Picker(S.settingsWebhookFormat(), selection: Binding(get: { webhook.format }, set: { format in runtime.settingsWork.run { await webhook.choose(format) } })) {
                Text(S.settingsWebhookJson()).tag(WebhookFormat.json)
                Text(S.settingsWebhookSlack()).tag(WebhookFormat.slack)
            }
            HStack {
                // Test is not a setting: Quit does not wait for its answer.
                Button(S.settingsWebhookTest()) { Task { await webhook.test() } }
                Button(S.settingsWebhookRemove()) { runtime.settingsWork.run { await webhook.remove() } }
            }
            .disabled(webhook.host == nil)
            if !webhook.settingsMessage.isEmpty { Text(webhook.settingsMessage).font(.caption) }
        }
    }
}

/// The note page's More menu item (R4): it asks first, naming what goes and to which host.
struct WebhookSendButton: View {
    let runtime: AppRuntime
    let header: NoteHeader
    var body: some View {
        Button(S.notesWebhook(), systemImage: "paperplane") { runtime.webhook.asked = header.id }
            .disabled(runtime.webhook.host == nil || header.status != .ready)
            .help(runtime.webhook.host == nil ? S.webhookErrorNone() : "")
    }
}

extension View {
    /// The question Send to webhook asks, naming what goes and to which host; only its Send sends (R4), and the note page
    /// says Sent or why not.
    func webhookQuestion(runtime: AppRuntime, id: String) -> some View {
        let webhook = runtime.webhook, host = webhook.host ?? ""
        return alert(S.notesWebhook(), isPresented: Binding(get: { webhook.asked == id && !host.isEmpty }, set: { if !$0 { webhook.asked = nil } })) {
            let shown = webhook.revision
            Button(S.notesWebhook()) { Task { runtime.ui.noteMessage = await webhook.send(id, shown: shown) } }
            Button(S.noteCancel(), role: .cancel) {}
        } message: {
            Text(webhook.format == .json ? S.noteWebhookSends(host) : S.noteWebhookSendsSlack(host))
        }
    }
}
