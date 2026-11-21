// Spec: docs/specs/people.md
// The note page's people (R3): the shown note's meeting file, read once the changes queued before are saved, and each Add and
// Remove saved at once, in the order made, to the note it was made in, then shown; `saved` counts each save, as Windows'
// `meeting-changed`. A failure is said, by note, until one of its changes is saved, and the file is then shown as it is.
// Quit waits for the changes queued (`SettingsWork`), and a run that sends the call waits for them (`settle`). Nothing runs
// while no change is asked for.

import DeliaCore
import DeliaStore
import Foundation
import Observation

@MainActor @Observable final class NotePeople {
    /// What the newest read of a note's meeting file found.
    enum Read: Equatable { case file(MeetingFile), newer, unreadable }
    /// The note the page shows, and its newest read; nil until it ends, so the page offers no change before.
    private(set) var noteID: String?
    private(set) var read: Read?
    /// What the last change of each note ran into, until one of its changes is saved; a page opened meanwhile shows it too.
    private(set) var notices: [String: String] = [:]
    /// The notes whose last save failed, until one of their changes is saved.
    private(set) var unsaved: Set<String> = []
    /// Counts each save of a note's meeting file, so what reads its people reads them again.
    private(set) var saved: [String: Int] = [:]
    let limits: MeetingLimits
    /// One change saved through the store (`NoteStore.changePeople`), with whether it wrote; tests hold it, so no thread
    /// waits for them.
    @ObservationIgnored var save: @Sendable (_ id: String, _ limits: MeetingLimits, _ change: @escaping @Sendable (MeetingFile) throws -> MeetingFile?) async throws
        -> (file: MeetingFile, wrote: Bool)
    private let store: NoteStore
    private let work: SettingsWork
    /// One chain of changes: each waits for the one before it.
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var token = UUID()
    /// Counts each note's moves to the Trash, so a change queued before one saves nothing and puts nothing back.
    @ObservationIgnored private var trashed: [String: Int] = [:]
    /// Each note's changes still queued, in order, by their own id: Add person checks against the shown file with them, so
    /// one that ended, saved or failed, counts only through the file as it now is.
    @ObservationIgnored private var queued: [String: [(id: UUID, apply: @Sendable (MeetingFile) throws -> MeetingFile?)]] = [:]

    init(store: NoteStore, limits: MeetingLimits, work: SettingsWork) {
        self.store = store; self.limits = limits; self.work = work
        save = { id, limits, change in try await store.changePeople(id, limits: limits, change) }
    }

    /// The page shows note `id`: its file is read once the changes asked for before have been saved; only the newest read of
    /// the note shown is kept.
    func open(_ id: String) async {
        let mine = UUID(); token = mine
        noteID = id; read = nil
        await saving?.value
        let result = await reread(id)
        guard token == mine else { return }
        read = result
    }
    /// The people of note `id` as saved; nil until its file is read, or while it takes no change.
    func people(_ id: String) -> [String]? {
        guard noteID == id, case .file(let file)? = read else { return nil }
        return file.attendees
    }
    /// What the page says under note `id`'s people: the last change's refusal or failure, or why its file takes no change.
    func notice(_ id: String) -> String? {
        if let notice = notices[id] { return notice }
        guard noteID == id else { return nil }
        switch read {
        case .newer?: return S.peopleErrorNewer()
        case .unreadable?: return S.peopleUnreadableMac()
        default: return nil
        }
    }

    /// Add person, at the click, as Windows' `addPerson`: the name typed, checked against the people shown with the changes
    /// still queued; a name too long or one too many says why and queues nothing, and false keeps it in the field. A blank name
    /// or one already there queues nothing; any other is queued. True when the field empties. Nil people, before the file is
    /// read or while it takes no change, take nothing.
    func take(_ id: String, _ typed: String) -> Bool {
        guard noteID == id, var shown = currentFile else { return false }
        for change in queued[id] ?? [] { shown = ((try? change.apply(shown)) ?? nil) ?? shown }
        do {
            if try shown.adding(typed, limits: limits) != nil { add(id, typed) }
            return true
        } catch {
            notices[id] = text(error)
            return false
        }
    }
    /// The shown note's file as read.
    private var currentFile: MeetingFile? { if case .file(let file)? = read { file } else { nil } }

    /// The name typed, trimmed, after the people as saved when its turn comes. True when it was saved, or was blank or there
    /// already.
    @discardableResult func add(_ id: String, _ typed: String) -> Task<Bool, Never> {
        let limits = limits
        return change(id) { try $0.adding(typed, limits: limits) }
    }
    /// Remove: that name, compared exactly.
    @discardableResult func remove(_ id: String, _ name: String) -> Task<Bool, Never> { change(id) { $0.removing(name) } }

    /// R4: the meeting a recording took, brought to note `id`'s meeting file after the changes asked for before it, through
    /// `NoteStore.takeEvent`: its people and agenda only where the file has none, and its event; then counted in `saved`, so a
    /// page showing the note shows what was saved. A file a newer version wrote stays as it is, and a failure leaves the
    /// recording going and is only logged, by its code.
    @discardableResult func take(_ id: String, event: CalendarEvent) -> Task<Void, Never> {
        let previous = saving, store = store, limits = limits, turn = trashed[id, default: 0]
        let brought = EventPeople(id: event.id, startMs: event.startMs, endMs: event.endMs, attendees: event.attendees, agenda: event.agenda)
        let task = Task {
            await previous?.value
            guard trashed[id, default: 0] == turn else { return }
            do {
                let file = try await store.takeEvent(id, event: brought, limits: limits)
                guard trashed[id, default: 0] == turn else { return }
                saved[id, default: 0] += 1
                if noteID == id { read = .file(file) }
            } catch { appLog.error("meeting-take-failed \((error as NSError).code, privacy: .public)") }
        }
        saving = Task { await task.value }
        work.run { await task.value } // Quit waits for it
        return task
    }

    /// Summary R16, webhook R4, summary R21: every change of note `id` queued so far is saved or refused; false when its
    /// last save failed, so nothing goes with people the user did not mean.
    func settle(_ id: String) async -> Bool {
        await saving?.value
        return !unsaved.contains(id)
    }
    /// Note R17: a note gone to the Trash: its changes queued save nothing, one saving now shows nothing once it ends, and
    /// nothing of it stays.
    func forget(_ id: String) {
        trashed[id, default: 0] += 1
        notices[id] = nil; unsaved.remove(id); queued[id] = nil
    }

    /// One change, queued after every change before it and saved whole, then shown when its note is still shown.
    private func change(_ id: String, _ apply: @escaping @Sendable (MeetingFile) throws -> MeetingFile?) -> Task<Bool, Never> {
        let previous = saving, save = save, limits = limits, turn = trashed[id, default: 0], mine = UUID()
        queued[id, default: []].append((mine, apply))
        // Once it ends, saved or failed, it leaves the queue in the same turn as the file shown takes what it found.
        let ended = { [weak self] in
            guard let self else { return }
            queued[id]?.removeAll { $0.id == mine }
            if queued[id]?.isEmpty == true { queued[id] = nil }
        }
        let task = Task { () -> Bool in
            defer { ended() }
            await previous?.value
            guard trashed[id, default: 0] == turn else { return false }
            do {
                let (after, wrote) = try await save(id, limits, apply)
                guard trashed[id, default: 0] == turn else { return false }
                // A change that wrote nothing, a blank name or one already there, leaves a failed save as it was.
                if wrote { notices[id] = nil; unsaved.remove(id); saved[id, default: 0] += 1 }
                if noteID == id { read = .file(after) }
                ended()
                return true
            } catch {
                ended() // nothing was written: the file shown is still the file
                guard trashed[id, default: 0] == turn else { return false }
                appLog.error("people-change-failed \((error as NSError).code, privacy: .public)")
                notices[id] = text(error)
                if !(error is PeopleError || error as? MeetingStoreError == .newer) { unsaved.insert(id) }
                if noteID == id {
                    let shown = token, again = await reread(id)
                    if noteID == id, token == shown { read = again }
                }
                return false
            }
        }
        saving = Task { _ = await task.value }
        work.run { _ = await task.value } // Quit waits for it
        return task
    }
    private func reread(_ id: String) async -> Read {
        do {
            switch try await store.meeting(id, limits: limits) {
            case .file(let file): return .file(file)
            case .newer: return .newer
            }
        } catch { appLog.error("people-read-failed \((error as NSError).code, privacy: .public)"); return .unreadable }
    }
    /// A refused or failed change in one plain sentence.
    private func text(_ error: any Error) -> String {
        switch error {
        case PeopleError.tooLong: S.peopleErrorTooLong(String(limits.maxNameChars))
        case PeopleError.tooMany: S.peopleErrorTooMany(String(limits.maxAttendees))
        case PeopleError.newer, MeetingStoreError.newer: S.peopleErrorNewer()
        default: S.noteChangeFailed()
        }
    }
}
