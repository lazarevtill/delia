import DeliaCore
import DeliaStore
import SwiftUI

/// The note as a document (Mac design 6): title, date and status, setup's progress, and the capture controls for a
/// draft and for the note being recorded.
struct NotePage: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    var body: some View {
        if let note = library.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(note.header.title).font(.title2).bold().textSelection(.enabled)
                    Text(note.header.startLocal + " · " + statusText(note.header)).font(.caption).foregroundStyle(.secondary)
                    SetupSummary(setup: runtime.setup, library: library)
                    if isDraft(note.header) || runtime.recording.lastID == note.header.id && runtime.recording.state != .idle {
                        CaptureControls(runtime: runtime, library: library, visible: runtime.ui.windowOnScreen)
                    }
                }
                .padding(24)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .navigationTitle(note.header.title)
        } else if library.loadFailed != nil {
            ContentUnavailableView(S.notesErrorGone(), systemImage: "doc.text")
        } else {
            Color.clear // the note's bounded read is still running
        }
    }
}
