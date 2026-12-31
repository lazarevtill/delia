// The notes list, headers only (Mac design 6): one listing at launch, then one changed note at a time; the body is
// read only for the selected note.

import AppKit
import DeliaCore
import DeliaStore
import Foundation
import Observation

@MainActor @Observable final class NotesLibrary {
    private(set) var rows: [ListedNote] = []
    private(set) var groups: [DayGroup] = []
    private(set) var unreadable = 0
    private(set) var selected: StoredNote?
    /// The last note the user had open: the Record target while it is a draft, whichever page is shown now.
    private(set) var lastNoteID: String?
    /// The id whose read failed (missing, unreadable, quarantined) or that was removed while shown; the page says
    /// the note is no longer there.
    private(set) var loadFailed: String?
    /// The last listing failed, so the list is unknown, which is not an empty library.
    private(set) var listFailed = false
    /// A listing has succeeded: before it, no note listed is not an empty library either (note R7).
    private(set) var listed = false
    /// The last New note could not be saved; the main window says so and the alert clears it.
    var newNoteFailed = false
    /// The note whose My notes take the cursor when its page shows it: a new draft (note R16). The editor clears
    /// it once focused; any other selection clears it too.
    var focusMyNotes: String?
    /// The editor of note `id` takes the cursor mark: true once, for the marked note only.
    func takeFocus(_ id: String) -> Bool {
        guard focusMyNotes == id else { return false }
        focusMyNotes = nil; return true
    }
    /// The note whose title field takes the cursor when its page shows it: Rename in a list's menu (note R18).
    var focusTitle: String?
    func takeTitleFocus(_ id: String) -> Bool {
        guard focusTitle == id else { return false }
        focusTitle = nil; return true
    }
    /// Rename in a list's menu: the note opens with its title being edited (note R18).
    func rename(_ id: String) { focusTitle = id; selection = .note(id) }
    /// The note whose Ask about this call is open (ask R6): any other note or page shown folds it, so a note shown again shows
    /// it folded, and so does the window closed.
    var askOpen: String?
    /// The notes waiting under the Trash notice, which moves them when it ends, and where their deletes took the page (note R17).
    private(set) var pending = PendingTrash<Selection>()
    /// The rows of the notes waiting, out of the list until Undo puts them back or the notice's end moves them.
    private var waiting: [String: ListedNote] = [:]
    /// Note R17: how long the notice shows (`deleteUndoMs`); without it, as in a test, the notice ends only when asked (`endNotice`).
    @ObservationIgnored var undoMs: Int?
    /// Note R17: the most notes the alert of moves that failed names by their titles (`trashNamed`); without it, every one.
    @ObservationIgnored var trashNamed = Int.max
    /// Note R28: how many characters a paragraph of the transcript gets before a sentence's end ends it.
    @ObservationIgnored var paragraphChars = Int.max
    /// The notice's wait for `undoMs`; a test holds it.
    @ObservationIgnored var wait: @Sendable (Int) async -> Void = { try? await Task.sleep(for: .milliseconds($0)) }
    /// The notice's one timer, running only while the notice's time runs.
    @ObservationIgnored private(set) var noticeTimer: Task<Void, Never>?
    /// The notes chosen in Notes, several at once (note R7): any page shown clears the choice, and a note leaving the list leaves it.
    var chosen: Set<String> = []
    /// Why notes did not go to the Trash, refused at the click or failed at the notice's end; the window says it and the alert
    /// clears it (note R17). While the alert shows, a notice's time waits, so nothing goes while the alert covers its Undo; the
    /// alert's OK starts its whole time again.
    var trashProblem: String? { didSet { if (oldValue == nil) != (trashProblem == nil) { time() } } }
    /// The notes the Notes list shows, as its search and filters leave them: only these can be chosen (note R7).
    private(set) var listShown: Set<String> = []
    /// The Notes list shows `ids`: a chosen note it no longer shows leaves the choice at once (note R7).
    func listShows(_ ids: [String]) {
        let visible = Set(ids)
        if listShown != visible { listShown = visible }
        if !chosen.isSubset(of: visible) { chosen.formIntersection(visible) }
    }
    /// The chosen notes the list shows, in its order: what the bar and File → Move to Trash take (note R7).
    var chosenRows: [ListedNote] {
        let picked = chosen
        guard !picked.isEmpty else { return [] }
        let visible = listShown
        return rows.filter { picked.contains($0.id) && visible.contains($0.id) }
    }
    /// What a row's Move to Trash takes: the notes chosen, when the row is one of them, else its note (note R7).
    func trashTargets(_ row: ListedNote) -> [ListedNote] { chosen.contains(row.id) ? chosenRows : [row] }
    /// Notes moved to the Trash in this launch: a save of one that lands after its move never brings its row back.
    private var trashed: Set<String> = []
    /// Note `id` was moved to the Trash in this launch: a change of it still being typed is dropped, never saved.
    func isTrashed(_ id: String) -> Bool { trashed.contains(id) }
    /// Set by the app: what was not saved yet of a note moved to the Trash is dropped.
    var didTrash: (String) -> Void = { _ in }
    /// Set by the app: a failed Stop still holds this note's capture files (`RecordingController.retainsCapture`).
    var captureRetained: (String) -> Bool = { _ in false }
    /// Why Move to Trash is not offered for this note, as its help text, or nil when it is (note R17): it records, it is
    /// being written, or a failed Stop still holds its files.
    func trashRefusal(_ header: NoteHeader) -> String? {
        switch header.status {
        case .recording: S.noteTrashRecording()
        case .processing: S.noteTrashWriting()
        case .ready, .failed: captureRetained(header.id) ? S.noteTrashSaving() : nil
        }
    }
    private var loadTask: Task<Void, Never>?
    var selection: Selection? {
        didSet {
            guard selection != oldValue else { return }
            loadToken = UUID() // every navigation invalidates an outstanding read
            copies += 1 // and ends a copy still waiting (note R27)
            askOpen = nil; chosen = []
            if selection != focusMyNotes.map(Selection.note) { focusMyNotes = nil }
            if selection != focusTitle.map(Selection.note) { focusTitle = nil }
            switch selection {
            case .note(let id):
                lastNoteID = id; loadFailed = nil
                if selected?.header.id != id { selected = nil; loadTask = Task { await loadSelected(id) } }
            case .page, nil: selected = nil; loadFailed = nil
            }
        }
    }
    /// Note R27: counts each Copy on the page and each navigation, so a More copy lasts until the next of either.
    @ObservationIgnored private var copies = 0
    /// Note R27: a Copy of a note's part clicked now, and whether it is still its turn: a newer copy, or the page showing another
    /// note or page, ends it; so does the note going to the Trash, which moves the page off it.
    func copyTurn() -> @MainActor () -> Bool {
        copies += 1
        let mine = copies
        return { [weak self] in self?.copies == mine }
    }
    /// Set by the app: the note the page shows is handed to the transcription's model.
    var didSelect: (StoredNote) -> Void = { _ in }
    /// Set by the search: a note's text may have changed (its id), and whether the list changed as a search shows it: a
    /// listing, a note added or gone, renamed, moved to another start or changing status (search R2).
    @ObservationIgnored var changed: (_ id: String?, _ listed: Bool) -> Void = { _, _ in }
    private let store: NoteStore
    /// The move of one note to the Trash at the notice's end: the store's, unless a test holds it.
    @ObservationIgnored var moveToTrash: (String) async throws -> Void
    private let load: (String) async throws -> StoredNote
    private let list: () async throws -> NoteListing
    private var loadToken = UUID()
    /// The changes published while a listing runs, replayed in order over its result, which may predate them.
    private var duringListing: [Change]?
    private enum Change { case changed(StoredNote), removed(String), audio(String, Bool) }

    /// `list` is the store's listing unless a test holds it.
    init(store: NoteStore, load: @escaping (String) async throws -> StoredNote, list: (() async throws -> NoteListing)? = nil) {
        self.store = store; self.load = load; self.list = list ?? { try await store.list() }
        moveToTrash = { _ = try await store.trash($0) }
    }

    func reload() async {
        guard duringListing == nil else { return } // one listing at a time
        duringListing = []
        let listing: NoteListing
        do { listing = try await list() }
        catch { duringListing = nil; listFailed = true; appLog.error("notes-list-failed"); return }
        let changes = duringListing ?? []; duringListing = nil
        // The notes waiting under the Trash notice are still in their folders, and stay out of the list (note R17).
        rows = listing.notes.filter { waiting[$0.id] == nil }; unreadable = listing.unreadable; listFailed = false; listed = true
        for change in changes { _ = apply(change) }
        regroup()
        changed(nil, true)
    }
    private func regroup() { groups = groupByDay(rows.map { ($0.id, $0.header.startLocal) }) }

    /// Navigate to a note and wait for its read to end, with a result or a failure; never an endless wait.
    func select(_ id: String) async {
        if selection != .note(id) { selection = .note(id) }
        else if selected?.header.id != id { loadTask = Task { await loadSelected(id) } }
        await loadTask?.value
    }
    /// The read behind a selection: it stays only while that note is still the selection, before and after the wait.
    private func loadSelected(_ id: String) async {
        guard selection == .note(id) else { return }
        let token = UUID(); loadToken = token
        let note: StoredNote?
        do { note = try await load(id) } catch { note = nil; appLog.error("note-load-failed") }
        guard loadToken == token, selection == .note(id) else { return }
        guard let note else { loadFailed = id; return }
        selected = note
        didSelect(note)
    }
    /// A note that is gone: its row goes too. Shown or still being read, it is shown as gone, and its read is
    /// invalidated, so it never brings the note back.
    func noteRemoved(_ id: String) { publish(.removed(id)) }
    /// One changed note, from the recording controller or the transcription: its row is replaced in place, so a level
    /// tick or a live line never lists the folder. A changed start time re-sorts; a new id takes its place by its start, as
    /// the next listing has it (note R7), which for a recording or a draft is the front.
    func noteChanged(_ note: StoredNote) { publish(.changed(note)) }
    func audioKeptChanged(_ id: String, _ kept: Bool) { publish(.audio(id, kept)) }
    /// A title, a line's words or a speaker's name the user changed, after the note's own publication: a search that is
    /// set runs again (search R2), which a My notes save or a live line never does, and Ask reads its line again (`edits`).
    func noteEdited(_ id: String) { edits[id, default: 0] += 1; changed(id, true) }
    /// Counts each saved change of a note's title, a line's words or a speaker's name, never a live line's, so Ask's line, whose
    /// size they change, is read again (ask R3).
    private(set) var edits: [String: Int] = [:]
    /// Counts each change of a note published, or its going, so Ask knows what it keeps of a call is still the call's (ask R7).
    @ObservationIgnored private(set) var versions: [String: Int] = [:]
    private func publish(_ change: Change) {
        duringListing?.append(change)
        let listed: (String, Bool)?
        switch change {
        case .changed(let note):
            let old = rows.first { $0.id == note.header.id }?.header, new = note.header
            listed = (new.id, old.map { $0.title != new.title || $0.status != new.status || $0.startMs != new.startMs || $0.startLocal != new.startLocal } ?? true)
        case .removed(let id): listed = (id, waiting[id] == nil)
        case .audio: listed = nil
        }
        if let listed { versions[listed.0, default: 0] += 1 }
        if apply(change) { regroup() }
        if let listed { changed(listed.0, listed.1) }
    }
    /// Applies one change to the rows and the selection; true when the grouping must be computed again.
    private func apply(_ change: Change) -> Bool {
        switch change {
        case .changed(let note):
            guard !trashed.contains(note.header.id) else { return false }
            // Also for a note waiting under the Trash notice that a page opened again by its id (note R17).
            if selected?.header.id == note.header.id { selected = note }
            else if selected == nil, selection == .note(note.header.id) {
                // The note's read is still running and may have taken it before this save: the save wins and the read
                // is dropped, so reopening a note never brings back My notes saved over (note R12).
                loadToken = UUID(); selected = note; loadFailed = nil; didSelect(note)
            }
            // A note waiting under the Trash notice stays out of the list; Undo puts it back as it is then (note R17).
            if let row = waiting[note.header.id] {
                waiting[note.header.id] = ListedNote(header: note.header, audioKept: row.audioKept); return false
            }
            guard let index = rows.firstIndex(where: { $0.id == note.header.id }) else {
                let at = rows.firstIndex { NoteStore.listedFirst(note.header, $0.header) } ?? rows.count
                rows.insert(ListedNote(header: note.header, audioKept: false), at: at); return true
            }
            let previous = rows[index].header
            guard previous != note.header else { return false }
            rows[index] = ListedNote(header: note.header, audioKept: rows[index].audioKept)
            if previous.startMs != note.header.startMs {
                rows.sort { NoteStore.listedFirst($0.header, $1.header) }
                return true
            }
            return previous.startLocal != note.header.startLocal
        case .removed(let id):
            // A pending move already took its row. A listing in flight replays this change after the move.
            let wasVisible = waiting.removeValue(forKey: id) == nil
            if wasVisible { rows.removeAll { $0.id == id } }
            chosen.remove(id)
            if selection == .note(id) { loadToken = UUID(); selected = nil; loadFailed = id }
            if lastNoteID == id { lastNoteID = nil }
            if focusMyNotes == id { focusMyNotes = nil }
            if focusTitle == id { focusTitle = nil }
            return wasVisible
        case .audio(let id, let kept):
            if let row = waiting[id] { waiting[id] = ListedNote(header: row.header, audioKept: kept) }
            if let index = rows.firstIndex(where: { $0.id == id }), rows[index].audioKept != kept {
                rows[index] = ListedNote(header: rows[index].header, audioKept: kept)
            }
            return false
        }
    }
    /// A new draft (note R16), saved, selected and at the front.
    @discardableResult func newNote() async -> StoredNote? {
        let now = nowMs()
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let local = formatter.string(from: Date(timeIntervalSince1970: Double(now) / 1000))
        let note: StoredNote
        do { note = try await store.create(startMs: now, title: S.noteNew(), startLocal: local, status: .ready) }
        catch { newNoteFailed = true; appLog.error("note-create-failed"); return nil }
        newNoteFailed = false
        publish(.changed(note))
        selected = note; selection = .note(note.header.id); focusMyNotes = note.header.id; didSelect(note)
        return note
    }
    /// Move to Trash asks nothing (note R17): `ids` leave the list, Recent notes, the search and the collections' counts at once
    /// and wait under the notice, joining the one that shows, whose whole time starts again; a page showing one moves to the next
    /// note in the list not going, else the one before, else Notes. A note Move to Trash is not offered for stays, and the window
    /// says so.
    func trash(_ ids: [String]) {
        let requested = Set(ids)
        var going: [String: ListedNote] = [:]
        for row in rows where requested.contains(row.id) {
            if trashRefusal(row.header) == nil { going[row.id] = row }
            else { trashProblem = S.noteTrashFailed() }
        }
        guard !going.isEmpty else { return }
        let shown = selection ?? .page(.home)
        var to: Selection?
        if case .note(let id) = shown, going[id] != nil, let index = rows.firstIndex(where: { $0.id == id }) {
            let next = rows[index...].first { going[$0.id] == nil } ?? rows[..<index].last { going[$0.id] == nil }
            to = next.map { .note($0.id) } ?? .page(.notes)
        }
        _ = pending.add(ids.filter { going[$0] != nil }, from: to == nil ? nil : shown, to: to)
        rows.removeAll { going[$0.id] != nil }
        waiting.merge(going) { _, row in row }
        chosen.subtract(going.keys)
        if let id = focusMyNotes, going[id] != nil { focusMyNotes = nil }
        if let id = focusTitle, going[id] != nil { focusTitle = nil }
        // An id removed elsewhere and listed again can still be in the notice. Its row left again too.
        batchChanged(Array(going.keys))
        if let to { selection = to }
        time()
    }
    /// Note R17: Undo puts the notes back in the list where they were, and the page back to the note it showed at the first
    /// delete while it still shows the one the deletes moved it to; nothing moves. It returns how many notes came back.
    @discardableResult func undoTrash() -> Int {
        let undone = pending.undo(shown: selection ?? .page(.home))
        noticeTimer?.cancel(); noticeTimer = nil
        let back = putBack(undone.notes)
        if let page = undone.page { selection = page }
        return back
    }
    /// Note R17: Quit or sleep while the notice shows moves nothing: the notes stay, and are listed again.
    func dropTrash() {
        noticeTimer?.cancel(); noticeTimer = nil
        putBack(pending.take())
    }
    /// Note R17: the pointer over the notice holds it; leaving it starts its whole time again.
    func holdNotice(_ on: Bool) {
        if pending.hold(on) { time() } else if on { noticeTimer?.cancel(); noticeTimer = nil }
    }
    /// Note R17: the notice ends, and its notes go to the Trash in turn, each checked again: the store moves the folder and
    /// refuses a note that records or is written. What was not saved yet of it is dropped, a save of it that lands later never
    /// brings its row back, and a page that opened it again by its id goes to the next note. A note that cannot go comes back to
    /// the list, the others still go, and once all ended the window names the notes that stayed.
    func endNotice() async {
        noticeTimer?.cancel(); noticeTimer = nil
        var refused: [String] = [], moved = 0
        var removedSelection: ListedNote?
        for id in pending.take() {
            guard let row = waiting[id] else { continue } // gone meanwhile, as in Finder
            guard trashRefusal(row.header) == nil else { refused.append(id); continue }
            do { try await moveToTrash(id) }
            catch {
                refused.append(id)
                appLog.error("note-trash-failed \((error as NSError).code, privacy: .public)"); continue
            }
            moved += 1; trashed.insert(id); didTrash(id)
            if selection == .note(id) { removedSelection = row }
            publish(.removed(id)) // a read of it still running is dropped, and a listing that began before the move leaves it out
        }
        // Restore the latest version of every failed row in one sort and refresh, before naming them.
        let stayed = refused.compactMap { waiting[$0]?.header.title }
        if !stayed.isEmpty {
            putBack(refused)
            trashProblem = trashFailedText(stayed, othersWent: moved > 0, named: trashNamed)
        }
        // A failed move may be the closest survivor. Leave any navigation during the moves alone.
        if let row = removedSelection, selection == .note(row.id) {
            let next = rows.first { NoteStore.listedFirst(row.header, $0.header) } ?? rows.last
            selection = next.map { .note($0.id) } ?? .page(.notes)
        }
    }
    /// The notice's time, while it runs and no failure alert covers it: its end moves the notes, unless it started again or
    /// stopped meanwhile.
    private func time() {
        noticeTimer?.cancel(); noticeTimer = nil
        guard pending.timing, trashProblem == nil, let ms = undoMs else { return }
        let round = pending.round, wait = wait
        noticeTimer = Task { [weak self] in
            await wait(ms)
            guard let self, !Task.isCancelled, self.pending.due(round) else { return }
            self.noticeTimer = nil
            await self.endNotice()
        }
    }
    /// Notes waiting under the notice back in the list, each at its place by its start, as a listing has it (note R7); how many.
    @discardableResult private func putBack(_ ids: [String]) -> Int {
        let back = ids.compactMap { waiting.removeValue(forKey: $0) }
        guard !back.isEmpty else { return 0 }
        rows.append(contentsOf: back)
        rows.sort { NoteStore.listedFirst($0.header, $1.header) }
        batchChanged(back.map(\.id))
        return back.count
    }
    /// Invalidate every affected text, then let search refresh the list and counts once for the whole change.
    private func batchChanged(_ ids: [String]) {
        regroup()
        for id in ids {
            versions[id, default: 0] += 1
            changed(id, id == ids.last)
        }
    }
    /// Record goes into the last-opened note while it is a draft, else into a new note.
    var recordTarget: String? {
        guard let id = lastNoteID, let row = rows.first(where: { $0.id == id }), row.header.isDraft else { return nil }
        return id
    }
    /// Open last note (recording R37): the newest note that is not a draft, which while recording is the recording.
    var lastCallID: String? { rows.first { !$0.header.isDraft }?.id }
}

/// Note R17: what the window says once the notice's moves ended and some failed: the notes that stayed, at most `most` by their
/// titles and how many more, and whether the others went.
func trashFailedText(_ titles: [String], othersWent: Bool, named most: Int) -> String {
    let quoted = titles.prefix(most).map(S.noteTrashQuotedMac).joined(separator: ", ")
    let named = titles.count > most ? S.noteTrashQuotedMoreMac(quoted, String(titles.count - most)) : quoted
    switch (titles.count == 1, othersWent) {
    case (true, false): return S.noteTrashFailedOneMac(named)
    case (false, false): return S.noteTrashFailedManyMac(named)
    case (true, true): return S.noteTrashFailedOneRestMac(named)
    case (false, true): return S.noteTrashFailedManyRestMac(named)
    }
}

/// The app's composition of the notes list: each durable change the recording controller, the transcription or the
/// My notes saver publishes reaches the list and the recording feed, which also names the recording note for live
/// visibility and keeps the live transcript's warning; the end of a recording ends the feed, and the note the page
/// shows is handed to the transcription. A publication that moves a note from processing to ready shows notes-ready on
/// the island and posts the ready notification (recording R44): the status before is the one last published, or processing
/// for a note queued by launch recovery, which is known before its run is scheduled, and goes to the collections to be sorted
/// once by its title and people, read without setting anything aside (collections R3, people R2). The island's hover
/// card is live demand.
/// `DeliaApp.swift` and the controller host's runtime both call it.
@MainActor func connectNotes(recording: RecordingController, transcription: TranscriptionApp, library: NotesLibrary, feed: RecordingFeed,
                             saver: NoteSaver, live: LiveVisibility, island: IslandController, collections: NoteCollections,
                             summaries: SummaryRunner, people: NotePeople, auto: SummaryAuto?, ready: ReadyNotification,
                             workspace: NotificationCenter, onThisMac: OnThisMac? = nil) {
    var statuses: [String: NoteStatus] = [:]
    // `fromRecording`: the recording controller's own publication, the only one that may start the recording feed.
    let publish: (StoredNote, Bool) -> Void = { note, fromRecording in
        let id = note.header.id
        let previous = statuses.updateValue(note.header.status, forKey: id)
            ?? (recording.pending.contains { $0.id == id } ? .processing : nil)
        library.noteChanged(note); feed.noteChanged(note, starts: fromRecording)
        if note.header.status == .ready || note.header.status == .failed { recording.transcriptSettled(id) }
        if live.recordingNoteID != feed.summary?.noteID { live.recordingNoteID = feed.summary?.noteID }
        if previous == .processing, note.header.status == .ready {
            island.showReady(noteID: id)
            ready.noteReady(note)
            let store = recording.store, limits = people.limits
            let sorted = collections.sort(note) {
                switch store.readMeeting(id, limits: limits) {
                case .none: []
                case .file(let file): file.attendees
                case .unreadable: nil
                }
            }
            auto?.ready(note, sorted: sorted)
        } else if note.header.status != .ready {
            auto?.notReady(id, status: note.header.status)
        }
    }
    // Note R17: the Mac going to sleep during the Trash notice moves nothing; the notes stay. The center is the workspace's.
    _ = workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { library.dropTrash() }
    }
    island.hoverCardChanged = { live.hoverCard($0) }
    library.didSelect = { transcription.select($0) }
    library.didTrash = { saver.forget($0); summaries.forget($0); people.forget($0); auto?.trashed($0) }
    library.captureRetained = { recording.retainsCapture(of: $0) }
    recording.noteChanged = { publish($0, true) }
    transcription.noteSaved = { publish($0, false) }
    saver.saved = { publish($0, false) }
    saver.edited = { library.noteEdited($0.header.id) }
    transcription.availabilityChanged = { library.audioKeptChanged($0, $1) }
    let warned = transcription.coordinator.liveWarning
    transcription.coordinator.liveWarning = { warned($0); feed.liveWarning($0) }
    let ended = recording.didBecomeIdle, starting = recording.willStart
    recording.didBecomeIdle = { ended?(); feed.ended(); live.recordingNoteID = nil; auto?.callEnded(); onThisMac?.callEnded() }
    recording.willStart = { starting?(); auto?.callStarts(); onThisMac?.callStarts() }
}
