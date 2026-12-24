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

/// Where the address is kept: the login Keychain, a generic password found by its service alone, `webhook.<identifier>`,
/// its account the host it was saved for and its data the address. The steps are the Keychain's own, so tests keep the
/// same items in memory and never touch the user's Keychain.
struct WebhookKeys: Sendable {
    /// The item, found by its service alone.
    var read: @Sendable () throws -> (address: String, host: String)?
    /// Adds an item of Delia's own, whose access list trusts Delia alone; `duplicate` when one of its account is there.
    var add: @Sendable (_ address: String, _ host: String) throws -> Void
    /// Deletes every item of the service.
    var delete: @Sendable () throws -> Void
    enum Failure: Error {
        case duplicate
        /// The delete went through and the add did not: no address is saved now.
        case lost
    }

    /// R1: every item of the service goes, then Delia adds its own; one that came back meanwhile goes too, and the add is
    /// tried once more. Never an item changed in place: another app may have made it, with an access list that lets
    /// others read what goes into it. A delete that fails changes nothing; an add that fails after it throws `lost`.
    func save(_ address: String, _ host: String) throws {
        try delete()
        do {
            do { try add(address, host) } catch Failure.duplicate { try delete(); try add(address, host) }
        } catch { throw Failure.lost }
    }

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
            add: { address, host in
                let status = SecItemAdd(query(service).merging([kSecAttrAccount as String: host, kSecValueData as String: Data(address.utf8)]) { $1 } as CFDictionary, nil)
                if status == errSecDuplicateItem { throw Failure.duplicate }
                try check(status)
            },
            delete: {
                let status = SecItemDelete(query(service) as CFDictionary)
                if status != errSecItemNotFound { try check(status) }
            })
    }
    private static func query(_ service: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] }
    /// A Keychain failure by its status only: never the address or its host.
    private static func check(_ status: OSStatus) throws { if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) } }
    static func memory(hold: @escaping @Sendable (String) throws -> Void = { _ in }) -> WebhookKeys { MemoryKeychain().keys(hold: hold) }
}

/// The Keychain's items in memory, for check launches and tests: unique by account, as the Keychain's are, so two adds of
/// two hosts make two items; an item another app made keeps its `owner`, which only a delete takes away.
final class MemoryKeychain: Sendable {
    struct Item: Sendable { var host: String, address: String, owner: String? = nil }
    let items = Mutex<[Item]>([])
    /// `hold` runs at the start of each step by its name, and as `added` once an add has put its item in, so a test can
    /// hold one or make it fail.
    func keys(hold: @escaping @Sendable (String) throws -> Void = { _ in }) -> WebhookKeys {
        WebhookKeys(
            read: { try hold("read"); return self.items.withLock { $0.first.map { ($0.address, $0.host) } } },
            add: { address, host in
                try hold("add")
                try self.items.withLock { list in
                    if list.contains(where: { $0.host == host }) { throw WebhookKeys.Failure.duplicate }
                    list.append(Item(host: host, address: address))
                }
                try hold("added") // the item is in, the step not yet returned
            },
            delete: { try hold("delete"); self.items.withLock { $0.removeAll() } })
    }
}

/// What Send to webhook's question showed: the destination's host and format, and the revision they were read at (R4).
struct WebhookShown: Equatable, Sendable {
    let revision: Int, host: String, format: WebhookFormat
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
    /// A Save or Remove is writing the Keychain: one runs at a time, and Settings' buttons wait for it.
    private(set) var busy = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
    /// The POST; tests hold it, so they reach no server.
    @ObservationIgnored var post: @Sendable (URL, Data, WebhookLimits, Bool) async -> Result<Int, WebhookSendError> = { await postWebhook($0, body: $1, limits: $2, direct: $3) }
    private let keys: WebhookKeys, settings: AppSettings, config: WebhookConfig, store: NoteStore, saver: NoteSaver, people: NotePeople
    init(keys: WebhookKeys, settings: AppSettings, config: WebhookConfig, store: NoteStore, saver: NoteSaver, people: NotePeople) {
        self.keys = keys; self.settings = settings; self.config = config; self.store = store; self.saver = saver; self.people = people
    }
    /// The format chosen in Settings, JSON when none is (R1).
    var format: WebhookFormat { settings.value.webhookFormat ?? .json }
    /// What Send to webhook's question shows and, once answered, sends to; nil with no address saved.
    var shown: WebhookShown? { host.map { WebhookShown(revision: revision, host: $0, format: format) } }

    /// Reads which host the saved address is for, off the main actor.
    func load() async { host = (try? await keychain { try $0.read() })?.host }
    /// R1: the address typed, taken by R1, saved in the Keychain with its host; Settings says why when it is not. An
    /// address refused, or a Keychain failure before the delete is done, changes nothing; an add that fails after the
    /// delete leaves no address, and the host goes with it. True once saved.
    func save(_ typed: String) async -> Bool {
        guard case .success(let address) = webhookURL(typed), let host = webhookHost(address) else { settingsMessage = S.webhookRefused(); return false }
        await turn(); defer { done() }
        do { try await keychain { try $0.save(address, host) } }
        catch {
            // What is true: after the delete, no address is saved, and the host the window showed goes with it.
            if case WebhookKeys.Failure.lost = error { self.host = nil; revision += 1 }
            settingsMessage = failed(); return false
        }
        self.host = host; revision += 1; settingsMessage = ""
        return true
    }
    /// R1: the address goes from the Keychain; one that is not there is no error.
    func remove() async {
        await turn(); defer { done() }
        do { try await keychain { try $0.delete() } } catch { settingsMessage = failed(); return }
        host = nil; revision += 1; settingsMessage = ""
    }
    /// Saves and Removes take turns, in the order they were asked for, each publishing what it wrote before the next.
    private func turn() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    private func done() { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }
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
    /// R4: the ready note `id`, as saved once the My notes still being typed and the people changes queued are saved, with
    /// its saved summary, people and agenda, to the destination and in the format the question showed, checked again after
    /// each wait; what the note page says after. A people change that failed, or a summary or meeting file a newer Delia
    /// wrote or that can be neither read nor set aside, sends nothing; a file set aside goes as none. The main actor only
    /// checks: the note's lines become the body off it, and a Slack message never builds them.
    func send(_ id: String, to shown: WebhookShown) async -> String {
        guard current(shown) else { return S.webhookChanged() }
        await saver.flush()
        guard !saver.failed.contains(id) else { return S.webhookUnsaved() }
        guard await people.settle(id) else { return S.peopleUnsavedMac() }
        guard let note = try? await store.load(id) else { return S.notesErrorGone() }
        guard note.header.status == .ready else { return S.noteChanged() }
        let summary: String?
        switch try? await store.summary(id) {
        case .file(let file)?: summary = file.summary?.text
        case .newer?: return S.summaryErrorNewerMac()
        case nil: return S.noteActionFailed()
        }
        let meeting: MeetingFile
        switch try? await store.meeting(id, limits: people.limits) {
        case .file(let file)?: meeting = file
        case .newer?: return S.webhookPeopleNewerMac()
        case nil: return S.webhookPeopleUnreadableMac()
        }
        guard current(shown) else { return S.webhookChanged() }
        let label = S.exportMinutes(), chars = config.slackChars
        guard let body = try? await Task.detached(operation: {
            try Self.body(note, summary: summary, meeting: meeting, format: shown.format, minutesLabel: label, slackChars: chars)
        }).value else {
            return S.webhookUnreachable()
        }
        return await deliver(body, to: shown) ?? S.notesWebhookSent()
    }
    /// The question's destination is still the one saved: no Save, Remove or change of the format since, and none
    /// writing now, as a Save's new item is in the Keychain before the Save ends and counts its revision.
    private func current(_ shown: WebhookShown) -> Bool { !busy && shown.revision == revision && shown.host == host }
    /// R2: the call's body, with its saved summary, people and agenda.
    private nonisolated static func body(_ note: StoredNote, summary: String?, meeting: MeetingFile, format: WebhookFormat, minutesLabel: String,
                                         slackChars: Int) throws -> Data {
        let names = Dictionary(note.body.speakers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let lines = format == .slack ? [] : note.body.lines.map {
            WebhookLine(speaker: names[$0.speaker] ?? $0.speaker, start: clockText($0.startMs), startMs: $0.startMs, text: $0.text)
        }
        let call = WebhookCall(title: note.header.title, start: note.header.startLocal, startMs: note.header.startMs,
                               minutes: callMinutes(startMs: note.header.startMs, endMs: note.header.endMs), people: meeting.attendees, agenda: meeting.agenda,
                               myNotes: note.body.myNotes, summary: summary, lines: lines)
        return try webhookBody(call, format: format, minutesLabel: minutesLabel, slackChars: slackChars)
    }

    /// The saved address, read again, taken again by R1 and only to the host it was saved for, and, for a Send, still
    /// the destination its question showed; then the POST: nil once a 2xx answered, else why not. Nothing of the
    /// address reaches a log.
    private func deliver(_ body: Data, to shown: WebhookShown? = nil) async -> String? {
        let saved: (address: String, host: String)?
        do { saved = try await keychain { try $0.read() } } catch { return failed() }
        guard let saved else { return S.webhookErrorNone() }
        guard case .success(let address) = webhookURL(saved.address), webhookHost(address) == saved.host, let url = URL(string: address) else {
            return S.webhookRefused()
        }
        if let shown, saved.host != shown.host || !current(shown) { return S.webhookChanged() }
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
            HStack(alignment: .firstTextBaseline) {
                // Hidden as a password is, since the address's path holds the service's key; drawn, so the empty row reads
                // as one to type into.
                SecureField(S.settingsWebhookUrl(), text: $typed).textFieldStyle(.roundedBorder)
                Button(S.settingsWebhookSave()) { let text = typed; runtime.settingsWork.run { if await webhook.save(text) { typed = "" } } }
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty || webhook.busy)
            }
            Picker(S.settingsWebhookFormat(), selection: Binding(get: { webhook.format }, set: { format in runtime.settingsWork.run { await webhook.choose(format) } })) {
                Text(S.settingsWebhookJson()).tag(WebhookFormat.json)
                Text(S.settingsWebhookSlack()).tag(WebhookFormat.slack)
            }
            HStack {
                // Test is not a setting: Quit does not wait for its answer.
                Button(S.settingsWebhookTest()) { Task { await webhook.test() } }
                    .accessibilityLabel(S.settingsWebhookTestNamedMac()) // Summaries has a Test of its own
                Button(S.settingsWebhookRemove()) { runtime.settingsWork.run { await webhook.remove() } }.disabled(webhook.busy)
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
            let shown = webhook.shown
            Button(S.notesWebhook()) { if let shown { Task { runtime.ui.noteMessage = await webhook.send(id, to: shown) } } }
            Button(S.noteCancel(), role: .cancel) {}
        } message: {
            Text(webhook.format == .json ? S.noteWebhookSends(host) : S.noteWebhookSendsSlack(host))
        }
    }
}
