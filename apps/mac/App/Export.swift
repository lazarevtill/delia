// Export as Markdown (docs/specs/note.md R4, R9, R11): the pending My notes are saved first, through the one save
// chain, and the file is written whole from a snapshot of the saved note, off the main actor; the note never changes.
// While Hide filler words is on, the lines go without their filler words (docs/specs/fillers.md R2). The lines highlighted
// go under Highlights, once the highlight changes asked for are saved (docs/specs/marks.md R3), and the saved summary after My
// notes (docs/specs/summary.md R17). Copy My notes and Copy transcript read the saved note the same way
// (docs/specs/note.md R27).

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

/// Note R27: the part of a note More's Copy takes.
enum NotePart { case myNotes, transcript }

/// Note R27: which of Copy My notes and Copy transcript More offers: My notes while they hold more than blank space as typed,
/// the transcript while it shows a line, a line of filler words alone not counting while they are hidden (`fillers`, fillers R2).
func copyOffers(myNotes: String, lines: [NoteLine], fillers: [String]?) -> (notes: Bool, transcript: Bool) {
    (trimmedNotes(myNotes) != nil, lines.contains { line in fillers.map { !onlyFillers(line.text, fillers: $0) } ?? true })
}

/// Note R27: Copy My notes or Copy transcript of note `id`, clicked now, from the note as saved: My notes once the typing not
/// saved yet is saved through the one chain, the transcript once the changes to its names and words asked for until the click
/// are, taken at the click, each copying nothing and saying why when that save failed; then, while it is still the copy's turn
/// (`current`), `write` gets the plain text and the formatted text in one call. The task gives the page's message: nil once
/// copied, empty when nothing was, as in a check launch, whose page has no `write`.
@MainActor func copyPart(_ part: NotePart, of id: String, saver: NoteSaver, store: NoteStore, fillers: [String]?,
                         write: (@MainActor (String, NSAttributedString) -> Void)?,
                         current: @escaping @MainActor () -> Bool = { true }) -> Task<String?, Never> {
    let changes = part == .transcript ? saver.settle(id) : nil
    return Task {
        if let changes {
            if !(await changes.value) { return S.noteChangeFailed() }
        } else {
            await saver.flush()
            if saver.failed.contains(id) { return S.noteCopyUnsavedMac() }
        }
        let note: StoredNote
        do { note = try await store.load(id) }
        catch { appLog.error("copy-load-failed \((error as NSError).code, privacy: .public)"); return S.noteActionFailed() }
        let (text, bold) = switch part {
        case .myNotes: (copiedNotes(note.body.myNotes) ?? "", [NSRange]())
        case .transcript: copiedTranscript(speakers: note.body.speakers, lines: note.body.lines, fillers: fillers)
        }
        guard !text.isEmpty, let write, current() else { return "" }
        write(text, formattedCopy(part == .myNotes ? formattedNotes(text) : text, bold: bold))
        return nil
    }
}

/// Note R27: `text` as formatted text, in the user's font for documents, `bold` in its bold.
@MainActor func formattedCopy(_ text: String, bold: [NSRange]) -> NSAttributedString {
    let font = NSFont.userFont(ofSize: 0) ?? .systemFont(ofSize: 0)
    let out = NSMutableAttributedString(string: text, attributes: [.font: font])
    for range in bold { out.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask), range: range) }
    return out
}

/// Note R27: a copy on the pasteboard in one write, the plain text and the formatted text as RTF, the Mac's own rich type, which
/// its apps read and its browsers turn into HTML for a web page, so no HTML is written.
@MainActor func pasteboardCopy(_ plain: String, _ formatted: NSAttributedString) {
    let item = NSPasteboardItem()
    item.setString(plain, forType: .string)
    if let rtf = formatted.rtf(from: NSRange(location: 0, length: formatted.length), documentAttributes: [:]) { item.setData(rtf, forType: .rtf) }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([item])
}

/// Note R27: a Copy on the page other than More's, as the one beside a summary's or an Ask's answer: it takes the copy turn
/// first, so a More copy still waiting never lands after it, then puts `text` on the pasteboard.
@MainActor func copyOnPage(_ text: String, runtime: AppRuntime) {
    _ = runtime.library.copyTurn()
    runtime.noteSummary.copy(text)
}

/// Note R27: More's Copy My notes or Copy transcript of note `id`, clicked now: VoiceOver hears "Copied" once it is copied, and
/// nothing on the page shows it, as the system's own Copy shows nothing, but the message of a copy that failed goes; else the
/// page says why. A newer copy or another note or
/// page shown meanwhile ends it, and then it copies, says and announces nothing.
@MainActor @discardableResult func copyFromMore(_ part: NotePart, of id: String, runtime: AppRuntime) -> Task<Void, Never> {
    let ui = runtime.ui, current = runtime.library.copyTurn()
    // A line's words or a speaker's name still being typed in the note ends first, as Return would, so the copy waits for it.
    if part == .transcript { for field in ["line ", "speaker "] { ui.openEdits[field + id]?() } }
    let fillers = runtime.appSettings.value.hideFillers ? runtime.fillerWords : nil
    let copying = copyPart(part, of: id, saver: runtime.saver, store: runtime.recording.store, fillers: fillers,
                           write: runtime.noteSummary.copyParts, current: current)
    return Task {
        let message = await copying.value
        guard current() else { return } // a copy whose turn ended says and announces nothing
        ui.noteMessage = message ?? "" // a copy made takes away what one that failed said
        if message == nil { ui.announce(S.summaryCopied()) }
    }
}
