// Export as Markdown (docs/specs/note.md R4, R9, R11): the pending My notes are saved first, through the one save
// chain, and the file is written whole from a snapshot of the saved note, off the main actor; the note never changes.
// While Hide filler words is on, the lines go without their filler words (docs/specs/fillers.md R2). The lines highlighted
// go under Highlights, once the highlight changes asked for are saved (docs/specs/marks.md R3), and the saved summary after My
// notes (docs/specs/summary.md R17).

import AppKit
import DeliaCore
import DeliaStore
import Foundation
import UniformTypeIdentifiers

/// An immutable copy of what the export reads, so the worker never touches the note or the model.
struct ExportSnapshot: Sendable {
    let title: String, startLocal: String, startMs: Int64, endMs: Int64?, myNotes: String
    let speakers: [NoteSpeaker], lines: [NoteLine], labels: ExportLabels
    /// The filler words the lines go without, nil while Hide filler words is off.
    let fillers: [String]?
    /// The note's highlights (marks R3).
    let marks: [Mark]
    /// The note's saved summary (summary R17), nil for none.
    let summary: String?
    @MainActor init(_ note: StoredNote, fillers: [String]? = nil, marks: [Mark] = [], summary: String? = nil) {
        title = note.header.title; startLocal = note.header.startLocal; startMs = note.header.startMs; endMs = note.header.endMs
        myNotes = note.body.myNotes; speakers = note.body.speakers; lines = note.body.lines
        labels = ExportLabels(transcript: S.exportTranscript(), minutes: S.exportMinutes(), myNotes: S.exportMyNotes(), highlights: S.exportHighlights(),
                              summary: S.exportSummaryMac())
        self.fillers = fillers; self.marks = marks; self.summary = summary
    }
}

/// R4 and R9: the Markdown is built and written whole, through a temp beside the target, off the main actor.
func exportMarkdown(_ snapshot: ExportSnapshot, to url: URL) async throws {
    try await Task.detached(priority: .userInitiated) {
        // Fillers R2: each line by R1, and a line left with no word goes.
        let lines = snapshot.fillers.map { words in
            snapshot.lines.compactMap { line in
                var line = line; line.text = withoutFillers(line.text, fillers: words)
                return line.text.isEmpty ? nil : line
            }
        } ?? snapshot.lines
        let text = markdownExport(title: snapshot.title, startLocal: snapshot.startLocal, startMs: snapshot.startMs, endMs: snapshot.endMs,
            myNotes: snapshot.myNotes, speakers: snapshot.speakers, lines: lines, labels: snapshot.labels, summary: snapshot.summary,
            marks: snapshot.marks)
        try writeAtomic(Data(text.utf8), to: url)
    }.value
}

/// What an export starts from: the note as saved after the pending My notes went to disk, with its saved summary, or the
/// message to show.
enum ExportPreparation { case ready(StoredNote, summary: String?), failed(String) }

/// Export waits for the My notes save and stops if it failed (note R11, as Windows does): the pending buffer is
/// flushed through the one save chain, a failure shows its message and exports nothing, and the snapshot is taken
/// from the stored note after the flush. The summary is the saved one (summary R17): a file a newer Delia wrote exports as
/// none, and one that can be neither read nor set aside stops the export.
@MainActor func prepareExport(_ note: StoredNote, saver: NoteSaver, store: NoteStore) async -> ExportPreparation {
    await saver.flush()
    guard !saver.failed.contains(note.header.id) else { return .failed(S.noteExportUnsaved()) }
    let saved: StoredNote
    do { saved = try await store.load(note.header.id) }
    catch { appLog.error("export-load-failed \((error as NSError).code, privacy: .public)"); return .failed(S.noteActionFailed()) }
    do {
        guard case .file(let file) = try await store.summary(note.header.id) else { return .ready(saved, summary: nil) }
        return .ready(saved, summary: file.summary?.text)
    } catch { appLog.error("export-summary-failed \((error as NSError).code, privacy: .public)"); return .failed(S.noteExportFailed()) }
}

/// Export from the toolbar or ⌘E: the flush first, then the note's highlights once their changes are saved, then Save As on
/// the saved note. The result is the message the page shows, nil when cancelled.
@MainActor func exportNote(_ note: StoredNote, runtime: AppRuntime, window: NSWindow?) async -> String? {
    switch await prepareExport(note, saver: runtime.saver, store: runtime.recording.store) {
    case .failed(let message): return message
    case .ready(let saved, let summary):
        let marks = await runtime.marks.exported(saved.header.id)
        return await exportWithSheet(saved, fillers: runtime.appSettings.value.hideFillers ? runtime.fillerWords : nil, marks: marks, summary: summary,
                                     window: window)
    }
}

/// Save As as a sheet on the window (modal without one), which confirms before overwriting; cancelling writes
/// nothing. The result is the message the page shows, nil when cancelled.
@MainActor func exportWithSheet(_ note: StoredNote, fillers: [String]?, marks: [Mark] = [], summary: String? = nil, window: NSWindow?) async -> String? {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = exportFileName(note.header.title, fallback: S.exportDefaultName())
    panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
    let response: NSApplication.ModalResponse
    if let window { response = await panel.beginSheetModal(for: window) } else { response = panel.runModal() }
    guard response == .OK, let url = panel.url else { return nil }
    let snapshot = ExportSnapshot(note, fillers: fillers, marks: marks, summary: summary)
    do { try await exportMarkdown(snapshot, to: url); return S.notesExported(url.lastPathComponent) }
    catch {
        appLog.error("export-failed \((error as NSError).code, privacy: .public)")
        return S.noteExportFailed()
    }
}
