// The notes list, headers only (Mac design 6): one listing at launch, then one changed note at a time; the body is
// read only for the selected note.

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
    /// The note Move to Trash asks about, until the question is answered (note R17).
    var trashAsked: ListedNote?
    /// The last Move to Trash failed; the window says so and the alert clears it.
    var trashFailed = false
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
            askOpen = nil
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
    /// Set by the app: the note the page shows is handed to the transcription's model.
    var didSelect: (StoredNote) -> Void = { _ in }
    /// Set by the search: a note's text may have changed (its id), and whether the list changed as a search shows it: a
    /// listing, a note added or gone, renamed, moved to another start or changing status (search R2).
    @ObservationIgnored var changed: (_ id: String?, _ listed: Bool) -> Void = { _, _ in }
    private let store: NoteStore
    private let load: (String) async throws -> StoredNote
    private let list: () async throws -> NoteListing
    private var loadToken = UUID()
    /// The changes published while a listing runs, replayed in order over its result, which may predate them.
    private var duringListing: [Change]?
    private enum Change { case changed(StoredNote), removed(String), audio(String, Bool) }

    /// `list` is the store's listing unless a test holds it.
    init(store: NoteStore, load: @escaping (String) async throws -> StoredNote, list: (() async throws -> NoteListing)? = nil) {
        self.store = store; self.load = load; self.list = list ?? { try await store.list() }
    }

    func reload() async {
        guard duringListing == nil else { return } // one listing at a time
        duringListing = []
        let listing: NoteListing
        do { listing = try await list() }
        catch { duringListing = nil; listFailed = true; appLog.error("notes-list-failed"); return }
        let changes = duringListing ?? []; duringListing = nil
        rows = listing.notes; unreadable = listing.unreadable; listFailed = false; listed = true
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
            listed = (new.id, old.map { $0.title != new.title || $0.status != new.status || $0.startLocal != new.startLocal } ?? true)
        case .removed(let id): listed = (id, true)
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
            if selected?.header.id == note.header.id { selected = note }
            else if selected == nil, selection == .note(note.header.id) {
                // The note's read is still running and may have taken it before this save: the save wins and the read
                // is dropped, so reopening a note never brings back My notes saved over (note R12).
                loadToken = UUID(); selected = note; loadFailed = nil; didSelect(note)
            }
            guard let index = rows.firstIndex(where: { $0.id == note.header.id }) else {
                let at = rows.firstIndex { NoteStore.listedFirst(note.header, $0.header) } ?? rows.count
                rows.insert(ListedNote(header: note.header, audioKept: false), at: at); return true
            }
            let previous = rows[index].header
            guard previous != note.header else { return false }
            rows[index] = ListedNote(header: note.header, audioKept: rows[index].audioKept)
            if previous.startMs != note.header.startMs { rows.sort { $0.header.startMs > $1.header.startMs } }
            return true
        case .removed(let id):
            rows.removeAll { $0.id == id }
            if selection == .note(id) { loadToken = UUID(); selected = nil; loadFailed = id }
            if lastNoteID == id { lastNoteID = nil }
            if focusMyNotes == id { focusMyNotes = nil }
            if focusTitle == id { focusTitle = nil }
            return true
        case .audio(let id, let kept):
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
    /// Move to Trash, once the user said yes (note R17): the store moves the folder and refuses a note that records or is
    /// written. Its row goes at once, what was not saved yet of it is dropped, and a page showing it moves to the next
    /// note, else the one before, else Notes. A move that fails changes nothing and the window says so.
    func trash(_ id: String) async {
        // The store refuses what records or is written; the app alone knows a failed Stop still holds the files.
        guard let row = rows.first(where: { $0.id == id }), trashRefusal(row.header) == nil else { trashFailed = true; return }
        do { try await store.trash(id) }
        catch { trashFailed = true; appLog.error("note-trash-failed \((error as NSError).code, privacy: .public)"); return }
        let index = rows.firstIndex { $0.id == id } // after the move, as a new note may have come first meanwhile
        trashed.insert(id); didTrash(id)
        let wasShown = selection == .note(id)
        publish(.removed(id))
        guard wasShown else { return }
        let next = index.flatMap { rows.indices.contains($0) ? rows[$0] : rows.last }
        selection = next.map { .note($0.id) } ?? .page(.notes)
    }
    /// Record goes into the last-opened note while it is a draft, else into a new note.
    var recordTarget: String? {
        guard let id = lastNoteID, let row = rows.first(where: { $0.id == id }), row.header.isDraft else { return nil }
        return id
    }
    /// Open last note (recording R37): the newest note that is not a draft, which while recording is the recording.
    var lastCallID: String? { rows.first { !$0.header.isDraft }?.id }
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
                             summaries: SummaryRunner, people: NotePeople, auto: SummaryAuto?, ready: ReadyNotification) {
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
    recording.didBecomeIdle = { ended?(); feed.ended(); live.recordingNoteID = nil; auto?.recordingEnded() }
    recording.willStart = { starting?(); auto?.recordingStarts() }
}
