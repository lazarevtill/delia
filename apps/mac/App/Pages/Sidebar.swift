import DeliaCore
import DeliaNotes
import DeliaStore
import SwiftUI

/// Home, Meetings (calendar R16) and Notes (setup R13), the user's collections (collections R5), then Connect AI assistants and Settings at the bottom, which open the Settings
/// window: Setup and Settings are not pages (setup R23). A note shows under Notes. While notes are transcribed, a line above
/// Settings names the one transcribed now (note R24), and once a newer Delia is downloaded, Restart to update shows there
/// (updates R4). The search field at the top lists, while it has the cursor and holds a
/// word, the notes it finds in place of the pages (search R3).
struct Sidebar: View {
    @Bindable var library: NotesLibrary
    let transcription: TranscriptionApp
    let search: NoteSearch
    let collections: NoteCollections
    let ui: UIState
    var updates: Updates?
    @Environment(\.openSettings) private var openSettings
    /// R3: the option Return opens, the first after each change of the words.
    @State private var active = 0
    /// R3: Return pressed before the answer for its words came: it opens the active option once it comes.
    @State private var entered: Task<Void, Never>?
    var body: some View {
        // A filter whose collection was deleted is no collection's.
        let filter = search.collection.flatMap { id in collections.list.contains { $0.id == id } ? id : nil }
        // One container, so the field on top stays the same view as the list under it changes.
        VStack(spacing: 0) {
            if search.sidebarOpen {
                let options = search.sidebarOptions
                SidebarResults(options: options, active: sidebarChosenIndex(options.count, active: active) ?? -1, words: whiteSpaceTrimmed(search.sidebarQuery), open: open,
                               message: search.sidebarTooLong ? S.notesSearchLong(String(search.limits.queryMaxChars))
                                   : search.sidebarAnswered && !options.contains { $0.id != "ask" } ? S.notesSearchNone() : nil)
            } else {
                List(selection: Binding(get: { sidebarItem(library.selection, filter: filter) },
                                        set: { chooseInSidebar($0, library: library, search: search) })) {
                    ForEach(Page.allCases) { page in Label(page.title, systemImage: page.symbol).tag(SidebarItem.page(page)) }
                    if !collections.list.isEmpty {
                        Section(S.settingsCollections()) {
                            ForEach(collections.list) { collection in
                                let count = search.collectionCounts[collection.id] ?? 0
                                // A text badge, as a number's hides 0.
                                Label(collection.name, systemImage: "folder").lineLimit(1).badge(Text(String(count))).help(collection.name)
                                    .accessibilityLabel(S.settingsCollectionsItem(collection.name, String(count)))
                                    .tag(SidebarItem.collection(collection.id))
                            }
                            AddCollection(collections: collections)
                        }
                    }
                }
                .accessibilityLabel(S.navLabel())
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            SidebarField(search: search, ui: ui, key: key).padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 6)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                ActivityLine(library: library, transcription: transcription)
                if let updates { SidebarUpdate(updates: updates) }
                Button { ui.openAiAppsSettings(openSettings) } label: { Label(S.mcpOpenAssistants(), systemImage: "link") }
                    .buttonStyle(.borderless).padding(.horizontal, 18).padding(.top, 12)
                    .accessibilityIdentifier("assistant-entry-sidebar")
                    .help(S.mcpAssistantsIntro())
                Button { openSettings() } label: { Label(S.pageSettings(), systemImage: "gearshape") }
                    .buttonStyle(.borderless).padding(.horizontal, 18).padding(.vertical, 12)
            }
        }
        .onChange(of: search.sidebarQuery) { active = 0; entered?.cancel() }
        .onChange(of: search.sidebarOpen) { if !$1 { entered?.cancel() } }
        // VoiceOver hears each answer as it comes, also one a note's change brought for the same words, the cursor staying in the field.
        .onChange(of: search.sidebarAnswerID) { if $1 != nil, search.sidebarOpen, search.sidebarAnswered { ui.announce(sidebarAnnouncement(search.sidebarOptions)) } }
    }
    /// R3: a key the field's editor took: Up and Down move through the options, around at either end, and VoiceOver says the
    /// one reached; Return opens the active one of the current answer, or, while it is on its way, searches at once and opens it
    /// once it comes (`NoteSearch.sidebarReturn`); Escape empties the field and leaves it. False leaves the key to the field.
    private func key(_ key: SidebarKey) -> Bool {
        // The field emptied first, so the end of its editing hands back no words.
        if key == .escape { ui.sidebarField?.stringValue = ""; search.sidebarQuery = ""; leaveField(); return true }
        guard search.sidebarOpen else { return false }
        let options = search.sidebarOptions
        switch key {
        case .up, .down:
            guard let at = sidebarChosenIndex(options.count, active: active) else { return true }
            active = (at + (key == .down ? 1 : -1) + options.count) % options.count
            let said = optionWords(options[active], words: whiteSpaceTrimmed(search.sidebarQuery))
            ui.announce(said.label + ", " + said.value)
        case .enter:
            // Only the current answer for these words opens anything, waited for while on its way; the search checks right before.
            entered?.cancel()
            entered = Task { if let option = await search.sidebarReturn(active: { active }), !Task.isCancelled { open(option) } }
        case .escape: break
        }
        return true
    }
    /// R3: a note opens on its page; Ask about this opens Home with the words in its Ask, nothing sent until Ask is clicked. The
    /// field then leaves the cursor, its words kept.
    private func open(_ option: SidebarOption) {
        entered?.cancel()
        switch option {
        case .ask: ui.askFill = whiteSpaceTrimmed(search.sidebarQuery); library.selection = .page(.home)
        case .note(let row, _): library.selection = .note(row.id)
        }
        leaveField()
    }
    private func leaveField() {
        search.sidebarFocused = false
        if let field = ui.sidebarField, field.currentEditor() != nil { field.window?.makeFirstResponder(nil) }
    }
}

/// What the sidebar's list selects: a page, or a collection, which is Notes filtered by it (collections R5).
enum SidebarItem: Hashable { case page(Page), collection(String) }
/// Collections R5: the item shown as current: the collection Notes is filtered by while Notes or a note shows, else the page.
func sidebarItem(_ selection: Selection?, filter: String?) -> SidebarItem {
    let page = selection?.sidebarPage ?? .home
    return page == .notes ? filter.map(SidebarItem.collection) ?? .page(.notes) : .page(page)
}
/// Collections R5: a click in the sidebar: a collection opens Notes filtered by it; Notes is every note, so it sets the filter
/// back to Any.
@MainActor func chooseInSidebar(_ item: SidebarItem?, library: NotesLibrary, search: NoteSearch) {
    switch item ?? .page(.home) {
    case .page(let page): if page == .notes { search.collection = nil }; library.selection = .page(page)
    case .collection(let id): search.collection = id; library.selection = .page(.notes)
    }
}
/// R3: the place of the option shown as chosen, which Return opens: the one Up and Down reached, or the last while the list is
/// shorter than that; nil for an empty list.
func sidebarChosenIndex(_ count: Int, active: Int) -> Int? { count == 0 ? nil : min(max(active, 0), count - 1) }
func sidebarChosen(_ options: [SidebarOption], active: Int) -> SidebarOption? { sidebarChosenIndex(options.count, active: active).map { options[$0] } }
/// R3: what VoiceOver hears when the answer comes: how many notes the list shows, or that none match.
@MainActor func sidebarAnnouncement(_ options: [SidebarOption]) -> String {
    let notes = options.filter { $0.id != "ask" }.count
    return notes == 0 ? S.notesSearchNone() : S.settingsCollectionsItem(S.searchSidebar(), String(notes))
}

/// Collections R5: Add collection, which names a new collection in its place: Return makes it as Settings' Add does (R1), a
/// refusal says why under the name, and Escape, or the cursor leaving an empty name, closes it with nothing made.
private struct AddCollection: View {
    let collections: NoteCollections
    /// The name typed, nil while closed.
    @State private var name: String?
    @State private var refusal: String?
    @FocusState private var focused: Bool
    var body: some View {
        if name != nil {
            VStack(alignment: .leading, spacing: 4) {
                TextField(S.settingsCollectionsName(), text: Binding(get: { name ?? "" }, set: { name = $0; refusal = nil }),
                          prompt: Text(S.settingsCollectionsName()))
                    .textFieldStyle(.roundedBorder).focused($focused).onSubmit(add).onExitCommand(perform: close)
                    .onAppear { focused = true }
                    .onChange(of: focused) { if !$1, name?.isEmpty ?? true { close() } }
                if let refusal { Text(refusal).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        } else {
            Button { name = "" } label: {
                Label(S.settingsCollectionsAdd(), systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(S.settingsCollectionsAdd()) // whole, where a narrow sidebar cuts it
        }
    }
    /// A refusal of a name no longer in the field, or of a field closed meanwhile, is not shown.
    private func add() {
        guard let typed = name else { return }
        let adding = collections.change(.add(name: typed))
        Task {
            let added = await adding.value
            guard let now = name, now.unicodeScalars.elementsEqual(typed.unicodeScalars) else { return }
            if added { close() } else { refusal = collections.message }
        }
    }
    private func close() { name = nil; refusal = nil }
}

/// R3: a key the sidebar's field takes from its editor.
enum SidebarKey { case up, down, enter, escape }

/// R3: the sidebar's search field, AppKit's own, so its editor's Up, Down, Return and Escape reach the list as the field's
/// commands; it reports when it takes the cursor and when it leaves it, and ⌘K finds it in the window (shortcuts R7).
private struct SidebarField: NSViewRepresentable {
    let search: NoteSearch
    let ui: UIState
    let key: (SidebarKey) -> Bool
    func makeNSView(context: Context) -> SidebarSearchField {
        let field = SidebarSearchField()
        // The cell is the field's accessibility element, so it carries the name VoiceOver reads.
        field.placeholderString = S.searchSidebar(); field.cell?.setAccessibilityLabel(S.searchSidebar())
        field.toolTip = S.searchSidebar() // whole, where a narrow sidebar cuts the placeholder
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator; field.target = context.coordinator; field.action = #selector(Coordinator.changed(_:))
        field.took = { [search] in search.sidebarFocused = true }
        field.moved = { [ui] in if ui.sidebarSearchAsked { focusSidebarSearch(ui) } }
        ui.sidebarField = field
        return field
    }
    func updateNSView(_ field: SidebarSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != search.sidebarQuery { field.stringValue = search.sidebarQuery }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SidebarField
        init(_ parent: SidebarField) { self.parent = parent }
        /// Typing, or the field's clear button: the words, which the field holds the cursor for.
        @objc func changed(_ field: NSSearchField) { parent.search.sidebarQuery = field.stringValue }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            changed(field); parent.search.sidebarFocused = true
        }
        func controlTextDidEndEditing(_ notification: Notification) { parent.search.sidebarFocused = false }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.key(.up)
            case #selector(NSResponder.moveDown(_:)): parent.key(.down)
            case #selector(NSResponder.insertNewline(_:)): parent.key(.enter)
            case #selector(NSResponder.cancelOperation(_:)): parent.key(.escape)
            default: false
            }
        }
    }
}
/// The field, telling when it takes the cursor and when it is put in a window or shown again.
final class SidebarSearchField: NSSearchField {
    var took: (@MainActor () -> Void)?
    var moved: (@MainActor () -> Void)?
    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { self.took?() }
        return took
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); moved?() }
    override func viewDidUnhide() { super.viewDidUnhide(); moved?() }
}
/// Shortcuts R7: ⌘K puts the cursor in the sidebar's field with its words selected, or once the field is in the window and shown.
/// With the cursor already there, it only selects them, so the list and its kept text stay.
@MainActor func focusSidebarSearch(_ ui: UIState) {
    if let editor = ui.sidebarField?.currentEditor() { ui.sidebarSearchAsked = false; editor.selectAll(nil); return }
    guard let field = ui.sidebarField, let window = field.window, !field.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(field) else {
        ui.sidebarSearchAsked = true; return
    }
    ui.sidebarSearchAsked = false
    field.currentEditor()?.selectAll(nil)
}

/// R3: the sidebar's list while its field has the cursor and holds a word: the options, the active one marked, each opening
/// its note, under its title its first line with a word or its start, or Home's Ask with the words; then why none shows.
private struct SidebarResults: View {
    let options: [SidebarOption]
    let active: Int
    let words: String
    let open: (SidebarOption) -> Void
    let message: String?
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        let said = optionWords(option, words: words)
                        Button { open(option) } label: { row(option).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                            .buttonStyle(.plain).padding(.horizontal, 8).padding(.vertical, 5)
                            .background(index == active ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
                            .help(said.label + "\n" + said.value) // whole, where a narrow sidebar cuts them
                            .accessibilityLabel(said.label).accessibilityValue(said.value)
                            .accessibilityAddTraits(index == active ? .isSelected : [])
                            // A note's title and line are not Delia's words.
                            .accessibilityIdentifier(option.id == "ask" ? "" : "external.sidebar-note")
                            .id(option.id)
                    }
                    if let message { Text(message).font(.callout).foregroundStyle(.secondary).padding(8) }
                }
                .padding(.horizontal, 10)
            }
            .onChange(of: active) { if options.indices.contains($1) { proxy.scrollTo(options[$1].id) } }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(S.searchSidebar())
    }
    @ViewBuilder private func row(_ option: SidebarOption) -> some View {
        let said = optionWords(option, words: words)
        VStack(alignment: .leading, spacing: 2) {
            if case .ask = option { Label(said.label, systemImage: "bubble.left.and.text.bubble.right") } else { Text(said.label).lineLimit(2) }
            Text(said.value).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }
}
/// R3: an option as shown and as VoiceOver says it: Ask about this with the words, or a note's title with its first line with a
/// word, or its start.
@MainActor func optionWords(_ option: SidebarOption, words: String) -> (label: String, value: String) {
    switch option {
    case .ask: (S.searchAsk(), words)
    case .note(let row, let line): (row.header.title, line ?? startShown(row.header.startLocal))
    }
}

/// Note R24: the sidebar's line while notes are transcribed; a click opens the note as the list does, and its help is the
/// note's title. Its own view, so a report redraws only it.
private struct ActivityLine: View {
    let library: NotesLibrary
    let transcription: TranscriptionApp
    var body: some View {
        if let shown = activity(library.rows, last: transcription.progress.last, waiting: transcription.pendingByNote,
                                   call: transcription.callOn) {
            Button { library.selection = .note(shown.note.id) } label: {
                // Never `fixedSize`: at the narrowest it would ask for a line a word, and make the window's content taller than the window.
                Label(shown.text, systemImage: "waveform").font(.callout).multilineTextAlignment(.leading).lineLimit(4)
            }
            .buttonStyle(.borderless).help(shown.note.header.title)
            .padding(.horizontal, 18).padding(.top, 12)
        }
    }
}

/// One note in a list, under its day: its title, then its start's hour and minute (note R21), its length (note R7) and status,
/// the stage it is transcribed at over a thin bar that screen readers skip, as the row is read by its text, or that it is
/// paused during the call (note R24).
struct NoteRow: View {
    let row: ListedNote
    let recording: String?
    let transcription: TranscriptionApp
    var body: some View {
        let waiting = transcription.pendingByNote, call = transcription.callOn
        let running = runningProgress(row.header, transcription.progress.last, waiting: waiting, call: call)
        VStack(alignment: .leading, spacing: 2) {
            Text(row.header.title).lineLimit(1)
            Text(rowLine(row.header, day: false, recording: recording, running: running, paused: pausedForCall(row.header, waiting: waiting, call: call)))
                .font(.caption).foregroundStyle(.secondary)
            if let running { ProgressBar(value: running).controlSize(.mini).accessibilityHidden(true).padding(.top, 2) }
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// A note's row in a list: right-click, or VoiceOver's actions, offer Rename, which opens the note with its title being
    /// edited, and Move to Trash, which asks nothing, for the notes chosen when the row is one of them, else for its note (note
    /// R7, R17, R18).
    func noteActions(_ row: ListedNote, library: NotesLibrary) -> some View {
        contextMenu {
            Button(S.noteRename(), systemImage: "pencil") { library.rename(row.id) }
            RowTrashButton(library: library, row: row)
        }
        .accessibilityAction(named: S.noteRename()) { library.rename(row.id) }
        .accessibilityAction(named: S.noteTrash()) {
            let going = library.trashTargets(row).map(\.header)
            if going.allSatisfy({ library.trashRefusal($0) == nil }) { library.trash(going.map(\.id)) }
        }
    }
}

/// Resolve the selection when the menu opens. A closed row menu never needs every chosen note's header.
private struct RowTrashButton: View {
    let library: NotesLibrary
    let row: ListedNote

    var body: some View {
        TrashButton(library: library, headers: library.trashTargets(row).map(\.header))
    }
}

/// Note R24: the runner's last report while it is of `header`'s note, being transcribed and not waiting for its engine; nil
/// for another note's, one kept from a run that ended, a note that waits (`TranscriptionApp.pendingByNote`), or while
/// the `call` holds the queue, whose stopped run reports nothing more (`TranscriptionApp.callOn`).
func runningProgress(_ header: NoteHeader, _ last: RunProgress?, waiting: Set<String>, call: Bool) -> RunProgress? {
    !call && header.status == .processing && !waiting.contains(header.id) && last?.token.id == header.id ? last : nil
}

/// Recording R45, note R24: whether `header`'s note is paused during the call: being transcribed and not waiting for its
/// engine while the `call` holds the queue.
func pausedForCall(_ header: NoteHeader, waiting: Set<String>, call: Bool) -> Bool {
    call && header.status == .processing && !waiting.contains(header.id)
}

/// Note R7, R21, R24: a row's line: its start, its call's length once the call has an end and the note no longer says
/// Recording, as it still does from Stop to the save that ends the recording, and what it is at.
func rowLine(_ header: NoteHeader, day: Bool, recording: String?, running: RunProgress?, paused: Bool = false) -> String {
    startShown(header.startLocal, day: day) + lengthShown(header) + " · " + rowStatus(header, recording: recording, running: running, paused: paused)
}

/// Note R7, R24: the line under the note page's title: its start, its call's length as its row says it, and its status, none
/// while the call holds its transcription, as the progress line alone then says what it is at (recording R45).
func pageLine(_ header: NoteHeader, recording: String?, paused: Bool) -> String {
    startShown(header.startLocal) + lengthShown(header) + (paused ? "" : " · " + statusText(header, recording: recording))
}

/// Note R7: " · " and the call's length once the call has an end and the note no longer says Recording; else nothing.
private func lengthShown(_ header: NoteHeader) -> String {
    guard header.status != .recording, let end = header.endMs else { return "" }
    return " · " + callLength(startMs: header.startMs, endMs: end)
}
/// Note R7: a call's length in words.
func callLength(startMs: Int64, endMs: Int64) -> String {
    lengthText(callMinutes(startMs: startMs, endMs: endMs), minutes: S.notesLengthMinutes, hours: S.notesLengthHours, hoursEven: S.notesLengthHoursEven)
}

/// Note R24: what a row says a note is at: that it is paused during the call (`pausedForCall`), else the stage it is
/// transcribed at, else its status.
func rowStatus(_ header: NoteHeader, recording: String?, running: RunProgress?, paused: Bool = false) -> String {
    paused ? S.notesStagePaused() : running.flatMap { stageShort($0, recorded: header.recorded) } ?? statusText(header, recording: recording)
}

/// Note R24: the sidebar's line while notes are transcribed: the note transcribed now, else the first one listed, what it is
/// at and how many more wait; nil while none is. It holds no count, so it changes only with a stage or a count.
func activity(_ rows: [ListedNote], last: RunProgress?, waiting: Set<String>, call: Bool) -> (note: ListedNote, text: String)? {
    let busy = rows.filter { $0.header.status == .processing }
    guard let note = busy.first(where: { runningProgress($0.header, last, waiting: waiting, call: call) != nil }) ?? busy.first else { return nil }
    let text = rowStatus(note.header, recording: nil, running: runningProgress(note.header, last, waiting: waiting, call: call),
                         paused: pausedForCall(note.header, waiting: waiting, call: call))
    return (note, busy.count > 1 ? S.notesActivityQueued(text, String(busy.count - 1)) : text)
}

/// `recording` is the recording in progress, the feed's note: another note saved recording, as one a failed launch
/// recovery left for the next launch (recording R22), is waiting to be finished.
func statusText(_ header: NoteHeader, recording: String?) -> String {
    switch header.status {
    case .recording: header.id == recording ? S.notesStatusRecording() : S.notesStatusWaiting()
    case .processing: S.notesStatusWriting()
    case .ready: header.isDraft ? S.notesStatusDraft() : S.notesStatusReady()
    case .failed: S.notesStatusFailed()
    }
}
