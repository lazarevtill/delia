import DeliaCore
import DeliaNotes
import DeliaStore
import SwiftUI

/// Home and Notes (setup R13), then Settings at the bottom, which opens the Settings window: Setup and Settings are
/// not pages (setup R23). A note shows under Notes. While notes are transcribed, a line above Settings names the one
/// transcribed now (note R24).
struct Sidebar: View {
    @Bindable var library: NotesLibrary
    let transcription: TranscriptionApp
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        List(selection: Binding<Page?>(get: { library.selection?.sidebarPage ?? .home }, set: { library.selection = .page($0 ?? .home) })) {
            ForEach(Page.allCases) { page in Label(page.title, systemImage: page.symbol).tag(page) }
        }
        .accessibilityLabel(S.navLabel())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                ActivityLine(library: library, transcription: transcription)
                Button { openSettings() } label: { Label(S.pageSettings(), systemImage: "gearshape") }
                    .buttonStyle(.borderless).padding(.horizontal, 18).padding(.vertical, 12)
            }
        }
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
