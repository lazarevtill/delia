// The user's collections on the Mac (docs/specs/collections.md R1, R3, R5): read once at launch, then taken from each
// change as saved; a note that becomes ready is sorted once; Settings' changes and a note's Collection are saved in turn,
// one after the other, before they show, and a refusal shows what is saved and says why. Quit waits for the changes queued
// (`SettingsWork`). Nothing runs while no change is asked for.

import DeliaCore
import DeliaStore
import Foundation
import Observation

@MainActor @Observable final class NoteCollections {
    /// The newest read: the collections, or a file a newer Delia wrote; nil until the launch's read ends, or when it failed.
    private(set) var read: CollectionsRead?
    /// The launch's read failed: nothing is shown or changed, and Settings says so.
    private(set) var unreadable = false
    /// What the last change ran into, for the page that asked for it; cleared by the next change saved.
    private(set) var message: String?
    /// R6: the collection Delete collection asks about, until the question is answered.
    var deleteAsked: NoteCollection?
    let limits: CollectionLimits
    private let store: CollectionsStore
    private let work: SettingsWork
    @ObservationIgnored private var saving: Task<Void, Never>?

    init(store: CollectionsStore, limits: CollectionLimits, work: SettingsWork) { self.store = store; self.limits = limits; self.work = work }

    /// R1: the collections as saved, read once at launch, in turn with the changes; a read is nothing Quit waits for.
    @discardableResult func load() -> Task<Bool, Never> {
        queue(quitWaits: false) { [store] in
            do { self.read = try await store.read(); self.unreadable = false }
            catch { appLog.error("collections-read-failed \((error as NSError).code, privacy: .public)"); self.unreadable = true }
            return true
        }
    }
    /// The collections, in Settings' order; none while they cannot be read or were written by a newer Delia.
    var list: [NoteCollection] { if case .collections(let c)? = read { c.collections } else { [] } }
    /// R5: each note's collection, by note id, for the sidebar's counts and order (search R3).
    var membership: [String: NoteCollection] {
        guard case .collections(let c)? = read else { return [:] }
        let byID = Dictionary(c.collections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return c.notes.compactMapValues { $0.flatMap { byID[$0] } }
    }
    /// R5: the collection of note `id`, when it is in one that is there.
    func of(_ id: String) -> NoteCollection? { if case .collections(let c)? = read { c.of(id) } else { nil } }

    /// R1, R2, R5: one change, queued after every change before it, saved, then shown. True when it was saved.
    @discardableResult func change(_ change: CollectionChange) -> Task<Bool, Never> {
        queue { [store] in
            do { self.read = .collections(try await store.change(change)); self.unreadable = false; self.message = nil; return true }
            catch { self.failed(error); return false }
        }
    }
    /// R3: a note that became ready goes, once, to the first collection with a rule its title and people match, its people
    /// read off the main actor by `people`, nil for a meeting file that cannot be read, which leaves the note unsorted. A
    /// failure shows as a change's does; the note stays ready, and its sorting is not tried again. The task ends once it is
    /// sorted, which the automatic summary waits for (summary R24).
    @discardableResult func sort(_ note: StoredNote, people read: @escaping @Sendable () -> [String]?) -> Task<Bool, Never> {
        let id = note.header.id, title = note.header.title
        return queue { [store] in
            guard let people = await Task.detached(operation: read).value else { return true }
            do { if let saved = try await store.sort(note: id, title: title, people: people) { self.read = .collections(saved) } }
            catch { self.failed(error) }
            return true
        }
    }
    /// A change or a sorting that failed, said in plain words; a file that cannot be read or set aside drops the collections
    /// shown, as the launch's read does, and one a newer Delia wrote shows as such.
    private func failed(_ error: any Error) {
        appLog.error("collections-change-failed \((error as NSError).code, privacy: .public)")
        message = text(error)
        switch error as? CollectionError {
        case .unreadable?: read = nil; unreadable = true
        case .newer?: read = .newer
        default: break
        }
    }
    @discardableResult private func queue(quitWaits: Bool = true, _ work: @escaping @MainActor () async -> Bool) -> Task<Bool, Never> {
        let previous = saving
        let task = Task { await previous?.value; return await work() }
        saving = Task { _ = await task.value }
        if quitWaits { self.work.run { _ = await task.value } }
        return task
    }
    /// A refused or failed change in one plain sentence.
    private func text(_ error: any Error) -> String {
        switch error as? CollectionError {
        case .name?: S.collectionsErrorName()
        case .nameLong?: S.collectionsErrorNameLong(String(limits.maxNameChars))
        case .nameTaken?: S.collectionsErrorNameTaken()
        case .full?: S.collectionsErrorFull(String(limits.maxCollections))
        case .rule?: S.collectionsErrorRule()
        case .ruleLong?: S.collectionsErrorRuleLong(String(limits.maxRuleChars))
        case .rules?: S.collectionsErrorRules(String(limits.maxRules))
        case .missing?: S.collectionsErrorMissing()
        case .noId?: S.collectionsErrorNoId()
        case .newer?: S.collectionsErrorNewer()
        case .unreadable?: S.collectionsUnreadable()
        case nil: S.noteChangeFailed()
        }
    }
}
