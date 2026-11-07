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
    /// The id whose read failed (missing, unreadable, quarantined); the page says the note is no longer there.
    private(set) var loadFailed: String?
    private var loadTask: Task<Void, Never>?
    var selection: Selection? {
        didSet {
            guard selection != oldValue else { return }
            loadToken = UUID() // every navigation invalidates an outstanding read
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
    private var loadToken = UUID()

    init(store: NoteStore, load: @escaping (String) async throws -> StoredNote) { self.store = store; self.load = load }

    func reload() async {
        guard let listing = try? await store.list() else { appLog.error("notes-list-failed"); return }
        rows = listing.notes; unreadable = listing.unreadable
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
    /// A note the controller removed (a new recording no source opened for): its row goes too.
    func noteRemoved(_ id: String) {
        rows.removeAll { $0.id == id }
        if selected?.header.id == id { selected = nil }
        if lastNoteID == id { lastNoteID = nil }
        regroup()
    }
    /// One changed note, from the recording controller or the transcription: its row is replaced in place, so a level
    /// tick or a live line never lists the folder. A changed start time re-sorts; a new id goes to the front (note R7).
    func noteChanged(_ note: StoredNote) {
        if selected?.header.id == note.header.id { selected = note }
        if let index = rows.firstIndex(where: { $0.id == note.header.id }) {
            let previous = rows[index].header
            guard previous != note.header else { return }
            rows[index] = ListedNote(header: note.header, audioKept: rows[index].audioKept)
            if previous.startMs != note.header.startMs { rows.sort { $0.header.startMs > $1.header.startMs } }
        } else {
            rows.insert(ListedNote(header: note.header, audioKept: false), at: 0)
        }
        regroup()
    }
    func audioKeptChanged(_ id: String, _ kept: Bool) {
        guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].audioKept != kept else { return }
        rows[index] = ListedNote(header: rows[index].header, audioKept: kept)
    }
    /// A new draft (note R16), saved, selected and at the front.
    @discardableResult func newNote() async -> StoredNote? {
        let now = nowMs()
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let local = formatter.string(from: Date(timeIntervalSince1970: Double(now) / 1000))
        let note: StoredNote
        do { note = try await store.create(startMs: now, title: S.noteNew(), startLocal: local, status: .ready) }
        catch { appLog.error("note-create-failed"); return nil }
        rows.insert(ListedNote(header: note.header, audioKept: false), at: 0)
        regroup()
        selected = note; selection = .note(note.header.id); didSelect(note)
        return note
    }
    /// The first launch's blank note: only when there is no note at all, readable or not (Mac design 12).
    func openFirstLaunchNote() async {
        guard rows.isEmpty, unreadable == 0 else { return }
        await newNote()
    }
    /// Record goes into the last-opened note while it is a draft, else into a new note.
    var recordTarget: String? {
        guard let id = lastNoteID, let row = rows.first(where: { $0.id == id }), isDraft(row.header) else { return nil }
        return id
    }
}

/// A draft: ready, never recorded (note R16).
func isDraft(_ header: NoteHeader) -> Bool { header.status == .ready && header.recorded.isEmpty && header.endMs == nil }

/// The app's composition of the notes list: each durable change the recording controller or the transcription
/// publishes reaches the list and the recording feed, the end of a recording ends the feed, and the note the page
/// shows is handed to the transcription. `DeliaApp.swift` and the controller host's runtime both call it.
@MainActor func connectNotes(recording: RecordingController, transcription: TranscriptionApp, library: NotesLibrary, feed: RecordingFeed) {
    library.didSelect = { transcription.select($0) }
    recording.noteChanged = { library.noteChanged($0); feed.noteChanged($0) }
    recording.noteRemoved = { library.noteRemoved($0) }
    transcription.noteSaved = { library.noteChanged($0); feed.noteChanged($0) }
    transcription.availabilityChanged = { library.audioKeptChanged($0, $1) }
    let ended = recording.didBecomeIdle
    recording.didBecomeIdle = { ended?(); feed.ended() }
}
