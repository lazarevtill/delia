// My notes autosave (docs/specs/note.md R11, R12): versioned per-note buffers, one save at a time, only a successful
// write acknowledges its revision, a failed one stays pending and is shown. Nothing runs when nothing is pending. The
// user's one-click changes, a title, a speaker's name or a line's words (R18 to R20), and the title Delia gives a note
// (summary R27), go through the same chain.

import DeliaCore
import DeliaStore
import Foundation
import Observation

/// The app's own timings in `shared/config/mac-capture-checks.json`.
struct AppTimings: Decodable { let uiAutosaveMs: Int }

@MainActor @Observable final class NoteSaver {
    private struct Buffer { var text: String; var revision: Int; var saved: Int }
    private let delayMs: Int
    private var buffers: [String: Buffer] = [:]
    private var timer: Task<Void, Never>?
    /// One chain of saves: every flush appends a task that awaits the one before it, installed before any
    /// suspension, so acknowledgements never cross buffer lifetimes.
    private var saving: Task<Void, Never>?
    /// Injectable for tests; the real one is the store's update, which changes only `myNotes` of the latest note.
    var write: (String, String) async throws -> StoredNote
    /// Note ids whose last write failed; the note page says so for them until a write succeeds.
    private(set) var failed: Set<String> = []
    /// A successful save, with the note as written, so the list and the selected note never go stale.
    var saved: (StoredNote) -> Void = { _ in }
    /// A change the user made in one go was saved, after `saved`: a title, a line's words or a speaker's name.
    var edited: (StoredNote) -> Void = { _ in }
    /// Counts each change typed into a note's My notes, never reset: a summary run takes the count at its click and saves
    /// only while it holds (summary R14).
    let gate = EditGate()
    private let store: NoteStore
    init(store: NoteStore, delayMs: Int) {
        self.delayMs = delayMs; self.store = store
        write = { id, text in try await store.update(id) { $0.body.myNotes = text } }
    }

    /// What the editor shows for a note: the unsaved buffer wins over the stored body, so reopening never regresses.
    func text(for id: String, stored: String) -> String { buffers[id]?.text ?? stored }
    /// My notes not saved yet, or a change asked for and not yet saved or refused, which Quit waits for too.
    var hasPending: Bool { changes > 0 || buffers.values.contains { $0.revision != $0.saved } }
    /// The changes asked for whose save has not ended, counted when asked, before any suspension.
    private(set) var changes = 0

    /// A keystroke; hydrating the editor with the stored text is not typing and does not call this.
    func typed(id: String, text: String) {
        var buffer = buffers[id] ?? Buffer(text: text, revision: 0, saved: 0)
        guard buffer.text != text || buffer.revision == 0 else { return }
        buffer.text = text; buffer.revision += 1; buffers[id] = buffer
        gate.bump(id) // waits while a summary of this note is written, a few milliseconds
        timer?.cancel()
        timer = Task { [weak self, delayMs] in
            guard (try? await Task.sleep(for: .milliseconds(delayMs))) != nil else { return }
            await self?.flush()
        }
    }
    /// Saves every pending buffer, one after the other, waiting for a save already running. Safe to call any time.
    func flush() async {
        let task = flushTask()
        await task.value
        if saving == task { saving = nil }
    }
    /// The chain link, installed synchronously, so a flush requested before a suspension precedes a later one.
    @discardableResult func flushTask() -> Task<Void, Never> {
        timer?.cancel(); timer = nil
        let previous = saving
        let task = Task { await previous?.value; await self.saveAll() }
        saving = task
        return task
    }
    private func saveAll() async {
        var tried: Set<String> = []
        while let (id, buffer) = buffers.sorted(by: { $0.key < $1.key }).first(where: { $0.value.revision != $0.value.saved && !tried.contains($0.key) }) {
            do {
                let written = try await write(id, buffer.text)
                saved(written)
                guard var now = buffers[id] else { continue }
                now.saved = max(now.saved, buffer.revision); buffers[id] = now
                failed.remove(id)
                if now.saved == now.revision { buffers[id] = nil } // typed again meanwhile: the loop saves it once more
            } catch {
                appLog.error("my-notes-save-failed \((error as NSError).code, privacy: .public)")
                tried.insert(id)
                if buffers[id] != nil { failed.insert(id) } // keep the buffer; the next keystroke or flush retries
            }
        }
    }
    /// A change the user made in one go (note R18 to R20), queued at once, so Quit counts it from the moment it is asked
    /// for: saved after every save before it in the one chain, so two changes of one note never land out of order, and
    /// published as written. A change of note `id` still queued when that note went to the Trash is dropped, never written
    /// (note R17). The task gives the note as written, or nil when the save failed or was dropped; the log keeps why. `transcript`:
    /// a change of the note's speaker names or a line's words (R19, R20), which Copy transcript waits for (R27).
    @discardableResult func change(of id: String? = nil, transcript: Bool = false, _ write: @escaping @MainActor () async throws -> StoredNote) -> Task<StoredNote?, Never> {
        let previous = saving, key = UUID()
        changes += 1
        let task = Task { () -> StoredNote? in
            defer {
                changes -= 1
                if let id, transcript { running[id]?[key] = nil; if running[id]?.isEmpty == true { running[id] = nil } }
            }
            await previous?.value
            if let id, gone.contains(id) { return nil }
            do { let written = try await write(); saved(written); edited(written); return written }
            catch { appLog.error("note-change-failed \((error as NSError).code, privacy: .public)"); return nil }
        }
        if let id, transcript { running[id, default: [:]][key] = task }
        saving = Task { _ = await task.value }
        return task
    }
    /// The changes of each note's transcript whose save has not ended, by their own key; a note with none has no entry.
    private(set) var running: [String: [UUID: Task<StoredNote?, Never>]] = [:]
    /// Note R27: the changes of note `id`'s transcript asked for until now, taken at once: the task ends once they did, and so
    /// every save before them in the one chain, false when one of them failed or was dropped.
    func settle(_ id: String) -> Task<Bool, Never> {
        let waiting = Array(running[id, default: [:]].values)
        return Task {
            var saved = true
            for task in waiting { if await task.value == nil { saved = false } }
            return saved
        }
    }
    /// Summary R27: Delia's name for note `id`, a link of the one chain, so it lands after every change asked for before it;
    /// written only while `gate` is open, the note still has the title `from` it was read with and, unless the user `asked` for
    /// it, the mark of one Delia gave (`NoteStore.renameIf`), and published as a rename is. Quit does not count it; a failure is logged by its code, never
    /// said on the page. True when it renamed the note.
    @discardableResult func name(_ id: String, from: String, to: String, limits: MeetingLimits, gate: RunGate, asked: Bool = false) -> Task<Bool, Never> {
        let previous = saving, store = store
        let task = Task { () -> Bool in
            await previous?.value
            do {
                guard let written = try await store.renameIf(id, from: from, to: to, limits: limits, gate: gate, asked: asked) else { return false }
                saved(written); edited(written); return true
            } catch { appLog.error("note-name-failed \((error as NSError).code, privacy: .public)"); return false }
        }
        saving = Task { _ = await task.value }
        return task
    }
    /// The notes that went to the Trash: a change of one still queued is dropped (note R17).
    private var gone: Set<String> = []
    /// The note went to the Trash (note R17): what was not saved yet of it, My notes or a change still queued, is dropped, never
    /// written, and nothing says its save failed.
    func forget(_ id: String) { buffers[id] = nil; failed.remove(id); gone.insert(id) }
}
