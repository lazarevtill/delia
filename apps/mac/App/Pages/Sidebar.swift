import DeliaCore
import DeliaStore
import SwiftUI

/// Home and Notes, nothing else (setup R13, R14): Setup and Settings are not pages. A note shows under Notes.
struct Sidebar: View {
    @Bindable var library: NotesLibrary
    var body: some View {
        List(selection: Binding<Page?>(get: { library.selection?.sidebarPage ?? .home }, set: { library.selection = .page($0 ?? .home) })) {
            ForEach(Page.allCases) { page in Label(page.title, systemImage: page.symbol).tag(page) }
        }
        .accessibilityLabel(S.navLabel())
    }
}

/// One note in a list: its title, then its local start time and status.
struct NoteRow: View {
    let row: ListedNote
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.header.title).lineLimit(1)
            Text(String(row.header.startLocal.suffix(5)) + " · " + statusText(row.header)).font(.caption).foregroundStyle(.secondary)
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

func statusText(_ header: NoteHeader) -> String {
    switch header.status {
    case .recording: S.notesStatusRecording()
    case .processing: S.notesStatusWriting()
    case .ready: isDraft(header) ? S.notesStatusDraft() : S.notesStatusReady()
    case .failed: S.notesStatusFailed()
    }
}
