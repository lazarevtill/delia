// Highlights on the note page (docs/specs/marks.md R2, R3): the shown note's marks, read when its page shows it, and each
// change, a star, a comment's Save or Remove, saved in turn after every one asked for before it, then shown. Quit waits for
// the changes queued (`SettingsWork`). A comment typed stays, by note, line and start, until it is saved. Nothing runs while
// no change is asked for.

import DeliaCore
import DeliaStore
import Foundation
import Observation

@MainActor @Observable final class NoteMarks {
    /// What the newest read of a note's marks found.
    enum Read: Equatable { case marks([Mark]), newer, unreadable }
    /// The note the page shows, and its newest read; nil until it ends, so the stars wait for it.
    private(set) var noteID: String?
    private(set) var read: Read?
    /// What the last change of each note ran into, until one of its changes is saved; a page opened meanwhile shows it too.
    private(set) var messages: [String: String] = [:]
    /// The comments typed and not saved yet, by note, line and start.
    private(set) var drafts: [String: String] = [:]
    let limits: MarkLimits
    private let store: NoteStore
    private let work: SettingsWork
    /// One chain of changes: each waits for the one before it.
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var token = UUID()

    init(store: NoteStore, limits: MarkLimits, work: SettingsWork) { self.store = store; self.limits = limits; self.work = work }

    /// The page shows note `id`: its marks are read once the changes asked for before have been saved; only the newest read
    /// of the note shown is kept.
    func open(_ id: String) async {
        let mine = UUID(); token = mine
        noteID = id; read = nil
        await saving?.value
        let result: Read
        do {
            switch try await store.marks(id, limits: limits) {
            case .marks(let marks): result = .marks(marks)
            case .newer: result = .newer
            }
        } catch { appLog.error("marks-read-failed \((error as NSError).code, privacy: .public)"); result = .unreadable }
        guard token == mine else { return }
        read = result
    }
    /// The lines of note `id` highlighted, each by its id and start (`markKey`); nil while its marks are not read, or cannot be
    /// changed, so no star shows.
    func starred(_ id: String) -> Set<String>? {
        guard noteID == id, case .marks(let marks)? = read else { return nil }
        return Set(marks.map { markKey($0.line, $0.startMs) })
    }
    /// R3: the marks of note `id` on the lines given, in their order, by id and start.
    func highlights(_ id: String, lines: [NoteLine]) -> [(line: NoteLine, mark: Mark)] {
        guard noteID == id, case .marks(let marks)? = read else { return [] }
        let byKey = Dictionary(marks.map { (markKey($0.line, $0.startMs), $0) }, uniquingKeysWith: { a, _ in a })
        return lines.compactMap { line in byKey[markKey(line.id, line.startMs)].map { (line, $0) } }
    }
    /// What the page says of note `id`'s highlights: the last change's failure, or why its marks cannot be changed.
    func notice(_ id: String) -> String? {
        if let message = messages[id] { return message }
        guard noteID == id else { return nil }
        switch read {
        case .newer?: return S.marksErrorNewer()
        case .unreadable?: return S.marksUnreadable()
        default: return nil
        }
    }

    /// R2: the star of `line`: it highlights the line, or takes its highlight off, as saved when its turn comes, so two clicks
    /// before the first is saved leave the line as it was.
    func toggle(_ id: String, _ line: NoteLine) { change(id, line, marked: nil, comment: nil) }
    /// The comment typed for `line` of note `id` and not saved yet.
    func draft(_ id: String, _ line: NoteLine) -> String? { drafts[draftKey(id, line)] }
    func type(_ id: String, _ line: NoteLine, _ text: String) { drafts[draftKey(id, line)] = text }
    /// R2: Save: the comment typed, else the one saved, in the mark's place. The draft goes once it is saved, unless a newer
    /// one was typed meanwhile; a refused one stays to be corrected.
    func save(_ id: String, _ line: NoteLine, saved: String?) {
        let key = draftKey(id, line), sent = drafts[key] ?? saved
        let task = change(id, line, marked: true, comment: sent)
        Task { if await task.value, drafts[key] == sent { drafts[key] = nil } }
    }
    /// R2: Remove.
    func remove(_ id: String, _ line: NoteLine) { change(id, line, marked: false, comment: nil) }

    /// R3: the marks the export lists, once the changes asked for have been saved; none when a newer version wrote them or
    /// they cannot be read or set aside, so the note still goes out with its My notes and transcript, while the page keeps
    /// saying why from its own read.
    func exported(_ id: String) async -> [Mark] {
        await saving?.value
        do { if case .marks(let marks) = try await store.marks(id, limits: limits) { return marks } }
        catch { appLog.error("export-marks-failed \((error as NSError).code, privacy: .public)") }
        return []
    }

    /// One change, queued after every change before it and saved whole; the marks as saved show when their note is still
    /// shown. `marked` nil is the star's: the opposite of what is saved. True when it was saved.
    @discardableResult private func change(_ id: String, _ line: NoteLine, marked: Bool?, comment: String?) -> Task<Bool, Never> {
        let previous = saving, store = store, limits = limits
        let task = Task { () -> Bool in
            await previous?.value
            do {
                var highlight = marked ?? true
                if marked == nil {
                    guard case .marks(let saved) = try await store.marks(id, limits: limits) else { throw MarkError.newer }
                    highlight = !saved.contains { $0.line == line.id && $0.startMs == line.startMs }
                }
                let after = try await store.mark(id, line: line.id, startMs: line.startMs, marked: highlight, comment: comment, limits: limits)
                messages[id] = nil
                if noteID == id { read = .marks(after) }
                return true
            } catch {
                appLog.error("marks-change-failed \((error as NSError).code, privacy: .public)")
                messages[id] = text(error)
                if noteID == id, error as? MarkError == .newer { read = .newer }
                return false
            }
        }
        saving = Task { _ = await task.value }
        work.run { _ = await task.value } // Quit waits for it
        return task
    }
    /// A refused or failed change in one plain sentence.
    private func text(_ error: any Error) -> String {
        switch error as? MarkError {
        case .commentLong?: S.marksErrorCommentLong(String(limits.maxCommentChars))
        case .full?: S.marksErrorFull(String(limits.maxMarks))
        case .lineGone?: S.noteChanged()
        case .newer?: S.marksErrorNewer()
        case nil: S.noteChangeFailed()
        }
    }
}

/// A line by its id and start (marks R1).
func markKey(_ line: String, _ startMs: Int64) -> String { line + "\u{0}" + String(startMs) }
private func draftKey(_ id: String, _ line: NoteLine) -> String { id + "\u{0}" + markKey(line.id, line.startMs) }
