import DeliaCore
import DeliaNotes
import DeliaStore
import SwiftUI

/// Home and Notes (setup R13), then Settings at the bottom, which opens the Settings window: Setup and Settings are
/// not pages (setup R23). A note shows under Notes. While notes are transcribed, a line above Settings names the one
/// transcribed now (note R24). The search field at the top lists, while it has the cursor and holds a word, the notes it
/// finds in place of the pages (search R3).
struct Sidebar: View {
    @Bindable var library: NotesLibrary
    let transcription: TranscriptionApp
    let search: NoteSearch
    let collections: NoteCollections
    let ui: UIState
    @Environment(\.openSettings) private var openSettings
    /// R3: the option Return opens, the first after each change of the words.
    @State private var active = 0
    /// R3: Return pressed before the answer for its words came: it opens the active option once it comes.
    @State private var entered: Task<Void, Never>?
    var body: some View {
        // One container, so the field on top stays the same view as the list under it changes.
        VStack(spacing: 0) {
            if search.sidebarOpen {
                let options = options()
                SidebarResults(options: options, active: min(active, options.count - 1), words: whiteSpaceTrimmed(search.sidebarQuery), open: open,
                               message: search.sidebarTooLong ? S.notesSearchLong(String(search.limits.queryMaxChars))
                                   : search.sidebarAnswered && !options.contains { $0.id != "ask" } ? S.notesSearchNone() : nil)
            } else {
                List(selection: Binding<Page?>(get: { library.selection?.sidebarPage ?? .home }, set: { library.selection = .page($0 ?? .home) })) {
                    ForEach(Page.allCases) { page in Label(page.title, systemImage: page.symbol).tag(page) }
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
                Button { openSettings() } label: { Label(S.pageSettings(), systemImage: "gearshape") }
                    .buttonStyle(.borderless).padding(.horizontal, 18).padding(.vertical, 12)
            }
        }
        .onChange(of: search.sidebarQuery) { active = 0; entered?.cancel() }
        .onChange(of: search.sidebarOpen) { if !$1 { entered?.cancel() } }
    }

    private func options() -> [SidebarOption] { search.sidebarOptions { collections.of($0)?.name } }
    /// R3: a key the field's editor took: Up and Down move through the options, around at either end, and VoiceOver says the
    /// one reached; Return opens the active one, or, while the answer for the words is on its way, searches at once and opens
    /// it once it comes; Escape empties the field and leaves it. False leaves the key to the field.
    private func key(_ key: SidebarKey) -> Bool {
        // The field emptied first, so the end of its editing hands back no words.
        if key == .escape { ui.sidebarField?.stringValue = ""; search.sidebarQuery = ""; leaveField(); return true }
        guard search.sidebarOpen else { return false }
        let options = options()
        switch key {
        case .up, .down:
            guard !options.isEmpty else { return true }
            active = (min(active, options.count - 1) + (key == .down ? 1 : -1) + options.count) % options.count
            let said = optionWords(options[active], words: whiteSpaceTrimmed(search.sidebarQuery))
            AccessibilityNotification.Announcement(said.label + ", " + said.value).post()
        case .enter:
            if search.sidebarAnswered || search.sidebarTooLong {
                if options.indices.contains(active) { open(options[active]) }
            } else {
                let words = search.sidebarQuery
                entered?.cancel()
                entered = Task {
                    await search.runSidebarNow()
                    let options = self.options()
                    guard !Task.isCancelled, search.sidebarOpen, search.sidebarQuery == words, options.indices.contains(active) else { return }
                    open(options[active])
                }
            }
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
/// The field, telling when it takes the cursor and when it is put in a window.
final class SidebarSearchField: NSSearchField {
    var took: (@MainActor () -> Void)?
    var moved: (@MainActor () -> Void)?
    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { self.took?() }
        return took
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); moved?() }
}
/// Shortcuts R7: ⌘K puts the cursor in the sidebar's field with its words selected, or once the field is in the window.
@MainActor func focusSidebarSearch(_ ui: UIState) {
    guard let field = ui.sidebarField, let window = field.window, window.makeFirstResponder(field) else { ui.sidebarSearchAsked = true; return }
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
                            .background(index == active ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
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
            if case .ask = option { Label(said.label, systemImage: "bubble.left.and.text.bubble.right") } else { Text(said.label).lineLimit(1) }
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
                                   recording: transcription.heldByRecording) {
            Button { library.selection = .note(shown.note.id) } label: {
                Label(shown.text, systemImage: "waveform").font(.callout).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.borderless).help(shown.note.header.title)
            .padding(.horizontal, 18).padding(.top, 12)
        }
    }
}

/// One note in a list, under its day: its title, then its start's hour and minute (note R21) and status, or the stage it is
/// transcribed at over a thin bar that screen readers skip, as the row is read by its text (note R24).
struct NoteRow: View {
    let row: ListedNote
    let recording: String?
    let transcription: TranscriptionApp
    var body: some View {
        let running = runningProgress(row.header, transcription.progress.last, waiting: transcription.pendingByNote,
                                      recording: transcription.heldByRecording)
        VStack(alignment: .leading, spacing: 2) {
            Text(row.header.title).lineLimit(1)
            Text(startShown(row.header.startLocal, day: false) + " · " + rowStatus(row.header, recording: recording, running: running))
                .font(.caption).foregroundStyle(.secondary)
            if let running { ProgressBar(value: running).controlSize(.mini).accessibilityHidden(true).padding(.top, 2) }
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// A note's row in a list: right-click, or VoiceOver's actions, offer Rename, which opens the note with its title being
    /// edited, and Move to Trash, which asks first (note R17, R18).
    func noteActions(_ row: ListedNote, library: NotesLibrary) -> some View {
        contextMenu {
            Button(S.noteRename(), systemImage: "pencil") { library.rename(row.id) }
            TrashButton(library: library, header: row.header)
        }
        .accessibilityAction(named: S.noteRename()) { library.rename(row.id) }
        .accessibilityAction(named: S.noteTrash()) { if library.trashRefusal(row.header) == nil { library.trashAsked = row } }
    }
}

/// Note R24: the runner's last report while it is of `header`'s note, being transcribed and not waiting for its engine; nil
/// for another note's, one kept from a run that ended, a note that waits (`TranscriptionApp.pendingByNote`), or while
/// `recording` holds the queue, whose stopped run reports nothing more (`TranscriptionApp.heldByRecording`).
func runningProgress(_ header: NoteHeader, _ last: RunProgress?, waiting: Set<String>, recording: Bool) -> RunProgress? {
    !recording && header.status == .processing && !waiting.contains(header.id) && last?.token.id == header.id ? last : nil
}

/// Note R24: what a row says a note is at: the stage it is transcribed at, else its status.
func rowStatus(_ header: NoteHeader, recording: String?, running: RunProgress?) -> String {
    running.flatMap { stageShort($0, recorded: header.recorded) } ?? statusText(header, recording: recording)
}

/// Note R24: the sidebar's line while notes are transcribed: the note transcribed now, else the first one listed, what it is
/// at and how many more wait; nil while none is. It holds no count, so it changes only with a stage or a count.
func activity(_ rows: [ListedNote], last: RunProgress?, waiting: Set<String>, recording: Bool) -> (note: ListedNote, text: String)? {
    let busy = rows.filter { $0.header.status == .processing }
    guard let note = busy.first(where: { runningProgress($0.header, last, waiting: waiting, recording: recording) != nil }) ?? busy.first else { return nil }
    let text = rowStatus(note.header, recording: nil, running: runningProgress(note.header, last, waiting: waiting, recording: recording))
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
