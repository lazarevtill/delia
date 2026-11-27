import DeliaCore
import DeliaStore
import SwiftUI

/// Home and Notes (setup R13), then Settings at the bottom, which opens the Settings window: Setup and Settings are
/// not pages (setup R23). A note shows under Notes.
struct Sidebar: View {
    @Bindable var library: NotesLibrary
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        List(selection: Binding<Page?>(get: { library.selection?.sidebarPage ?? .home }, set: { library.selection = .page($0 ?? .home) })) {
            ForEach(Page.allCases) { page in Label(page.title, systemImage: page.symbol).tag(page) }
        }
        .accessibilityLabel(S.navLabel())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                Button { openSettings() } label: { Label(S.pageSettings(), systemImage: "gearshape") }
                    .buttonStyle(.borderless).padding(.horizontal, 18).padding(.vertical, 12)
            }
        }
    }
}

/// One note in a list, under its day: its title, then its start's hour and minute (note R21) and status.
struct NoteRow: View {
    let row: ListedNote
    let recording: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.header.title).lineLimit(1)
            Text(startShown(row.header.startLocal, day: false) + " · " + statusText(row.header, recording: recording)).font(.caption).foregroundStyle(.secondary)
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
