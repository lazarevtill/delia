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

func statusText(_ header: NoteHeader) -> String {
    switch header.status {
    case .recording: S.notesStatusRecording()
    case .processing: S.notesStatusWriting()
    case .ready: isDraft(header) ? S.notesStatusDraft() : S.notesStatusReady()
    case .failed: S.notesStatusFailed()
    }
}
