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
    /// The last New note could not be saved.
    private(set) var newNoteFailed = false
    /// The note whose My notes take the cursor when its page shows it: a new draft (Mac design 12). The editor clears
    /// it once focused; any other selection clears it too.
    var focusMyNotes: String?
    /// The editor of note `id` takes the cursor mark: true once, for the marked note only.
    func takeFocus(_ id: String) -> Bool {
        guard focusMyNotes == id else { return false }
        focusMyNotes = nil; return true
    }
    private var loadTask: Task<Void, Never>?
    var selection: Selection? {
        didSet {
            guard selection != oldValue else { return }
            loadToken = UUID() // every navigation invalidates an outstanding read
            if selection != focusMyNotes.map(Selection.note) { focusMyNotes = nil }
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
        rows = listing.notes; unreadable = listing.unreadable; listFailed = false
        for change in changes { _ = apply(change) }
        regroup()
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
    /// invalidated, so it never brings the note back. Nothing in the app removes a note today; the list keeps the rule.
    func noteRemoved(_ id: String) { publish(.removed(id)) }
    /// One changed note, from the recording controller or the transcription: its row is replaced in place, so a level
    /// tick or a live line never lists the folder. A changed start time re-sorts; a new id goes to the front (note R7).
    func noteChanged(_ note: StoredNote) { publish(.changed(note)) }
    func audioKeptChanged(_ id: String, _ kept: Bool) { publish(.audio(id, kept)) }
    private func publish(_ change: Change) {
        duringListing?.append(change)
        if apply(change) { regroup() }
    }
    /// Applies one change to the rows and the selection; true when the grouping must be computed again.
    private func apply(_ change: Change) -> Bool {
        switch change {
        case .changed(let note):
            if selected?.header.id == note.header.id { selected = note }
            else if selected == nil, selection == .note(note.header.id) {
                // The note's read is still running and may have taken it before this save: the save wins and the read
                // is dropped, so reopening a note never brings back My notes saved over (note R12).
                loadToken = UUID(); selected = note; loadFailed = nil; didSelect(note)
            }
            guard let index = rows.firstIndex(where: { $0.id == note.header.id }) else {
                rows.insert(ListedNote(header: note.header, audioKept: false), at: 0); return true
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
    /// The first launch's blank note: only after a listing that found no note at all, readable or not (Mac design 12).
    func openFirstLaunchNote() async {
        guard !listFailed, rows.isEmpty, unreadable == 0 else { return }
        await newNote()
    }
    /// Record goes into the last-opened note while it is a draft, else into a new note.
    var recordTarget: String? {
        guard let id = lastNoteID, let row = rows.first(where: { $0.id == id }), isDraft(row.header) else { return nil }
        return id
    }
    /// Open last note (recording R37): the newest note that is not a draft, which while recording is the recording.
    var lastCallID: String? { rows.first { !isDraft($0.header) }?.id }
}

/// A draft: ready, never recorded (note R16).
func isDraft(_ header: NoteHeader) -> Bool { header.status == .ready && header.recorded.isEmpty && header.endMs == nil }

/// The app's composition of the notes list: each durable change the recording controller, the transcription or the
/// My notes saver publishes reaches the list and the recording feed, which also names the recording note for live
/// visibility and keeps the live transcript's warning; the end of a recording ends the feed, and the note the page
/// shows is handed to the transcription. A publication that moves a note from processing to ready shows notes-ready on
/// the island: the status before is the one last published, or processing for a note queued by launch recovery, which
/// is known before its run is scheduled. The island's hover card is live demand.
/// `DeliaApp.swift` and the controller host's runtime both call it.
@MainActor func connectNotes(recording: RecordingController, transcription: TranscriptionApp, library: NotesLibrary, feed: RecordingFeed,
                             saver: NoteSaver, live: LiveVisibility, island: IslandController) {
    var statuses: [String: NoteStatus] = [:]
    let publish: (StoredNote) -> Void = { note in
        let id = note.header.id
        let previous = statuses.updateValue(note.header.status, forKey: id)
            ?? (recording.pending.contains { $0.id == id } ? .processing : nil)
        library.noteChanged(note); feed.noteChanged(note)
        if note.header.status == .ready || note.header.status == .failed { recording.transcriptSettled(id) }
        if live.recordingNoteID != feed.summary?.noteID { live.recordingNoteID = feed.summary?.noteID }
        if previous == .processing, note.header.status == .ready { island.showReady(noteID: id) }
    }
    island.hoverCardChanged = { live.hoverCard($0) }
    library.didSelect = { transcription.select($0) }
    recording.noteChanged = publish
    transcription.noteSaved = publish
    saver.saved = publish
    transcription.availabilityChanged = { library.audioKeptChanged($0, $1) }
    let warned = transcription.coordinator.liveWarning
    transcription.coordinator.liveWarning = { warned($0); feed.liveWarning($0) }
    let ended = recording.didBecomeIdle
    recording.didBecomeIdle = { ended?(); feed.ended(); live.recordingNoteID = nil }
}
