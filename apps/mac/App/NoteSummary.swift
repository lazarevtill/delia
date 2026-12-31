// Spec: docs/specs/summary.md
// The note page's summary file (R16): read for the note shown, and again each time a run or a tick saves it; only the newest
// read of that note shows, so a read that answers late never brings back an earlier answer and one of the note shown before
// never shows on the next. Each answer is read into the rows the page draws once, off the main actor, as the file is read,
// never while a view is drawn. A copy and a link go through `copy`, `copyParts` and `openLink`, which a test or a check launch
// holds.

import AppKit
import DeliaCore
import DeliaStore
import Foundation
import Observation

@MainActor @Observable final class NoteSummary {
    /// The newest read of the note shown: its id and what its file holds; nil until the read ends.
    private(set) var read: (id: String, file: SummaryRead)?
    /// The rows of each answer of that read, by the answer's text, and the answers with a task ticked.
    @ObservationIgnored private var parsed: [String: [AnswerRow]] = [:]
    @ObservationIgnored private var ticks: Set<String> = []
    /// The store's `summary`, which sets aside a file it cannot read; a test holds it.
    @ObservationIgnored var reader: @Sendable (String) async throws -> SummaryRead
    /// Puts text on the pasteboard (R16, R21).
    @ObservationIgnored var copy: @MainActor (String) -> Void = { text in
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
    /// Puts More's Copy My notes or Copy transcript on the pasteboard, plain and formatted in one write (note R27); none in a
    /// check launch.
    @ObservationIgnored var copyParts: (@MainActor (String, NSAttributedString) -> Void)? = pasteboardCopy
    /// Opens a link Delia made itself or keeps in its config: a mail draft, Apple Intelligence's settings or a key page.
    @ObservationIgnored var openLink: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// A check launch's page, whichever check it runs (`isCheckLaunch`): it opens no link and leaves the pasteboard alone.
    let holdsOutside: Bool
    /// The follow-up asked for on each note's page, brought into view once the answer its run saved is read (R15).
    var revealing: [String: PendingReveal] = [:]
    @ObservationIgnored private var generation = 0

    /// `launch` is the launch's arguments, which say whether it is a check launch.
    init(store: NoteStore, launch: [String]) {
        reader = { try await store.summary($0) }
        holdsOutside = isCheckLaunch(launch)
        if holdsOutside { copy = { _ in }; copyParts = nil; openLink = { _ in } }
    }

    /// Reads note `id`'s summary file; a read started before it, or for another note, is dropped when it answers. A file
    /// that can be neither read nor set aside reads as no summary, and a run then says why.
    func open(_ id: String) {
        generation += 1
        let mine = generation, reader = reader
        if read?.id != id { read = nil }
        Task {
            let file: SummaryRead
            do { file = try await reader(id) }
            catch { appLog.error("summary-read-failed \((error as NSError).code, privacy: .public)"); file = .file(SummaryFile()) }
            let texts = if case .file(let saved) = file { [saved.summary?.text].compactMap { $0 } + saved.followUps.values.map(\.text) } else { [String]() }
            let rows = await Task.detached { Dictionary(texts.map { ($0, answerRows($0)) }, uniquingKeysWith: { a, _ in a }) }.value
            let ticked = await Task.detached {
                Set(rows.filter { $0.value.contains { if case .item(let item, _) = $0.kind { item.task != nil && item.ticked } else { false } } }.keys)
            }.value
            guard mine == generation else { return }
            parsed = rows; ticks = ticked; read = (id, file)
        }
    }
    /// What the page shows of note `id`: its newest read, nil while it is not read.
    func file(_ id: String) -> SummaryRead? { read?.id == id ? read?.file : nil }
    /// The rows of an answer of the newest read; none for a text it did not read.
    func rows(_ text: String) -> [AnswerRow] { parsed[text] ?? [] }
    /// Whether an answer of the newest read has a task ticked.
    func ticked(_ text: String) -> Bool { ticks.contains(text) }
}

/// One row of an answer as the page draws it (R16): a heading, a paragraph, or one item of a list, with its number when the
/// list is numbered.
struct AnswerRow: Sendable, Identifiable {
    enum Kind: Sendable { case heading(level: Int, runs: [SummaryRun]), paragraph([SummaryRun]), item(SummaryItem, number: Int?) }
    let id: Int
    let kind: Kind
}

/// R16: `text`'s blocks as rows, each list item a row of its own, so the page builds only the rows it shows; ask R8: with
/// `sources`, an answer across calls' marks of its calls as sources.
nonisolated func answerRows(_ text: String, sources: Int? = nil) -> [AnswerRow] {
    answerRows(summaryBlocks(text, sources: sources))
}

/// Ask R8: share the parsing of an answer with the check for source links.
nonisolated func answerRows(_ blocks: [SummaryBlock]) -> [AnswerRow] {
    var rows: [AnswerRow] = []
    for block in blocks {
        switch block {
        case .heading(let level, let runs): rows.append(AnswerRow(id: rows.count, kind: .heading(level: level, runs: runs)))
        case .paragraph(let runs): rows.append(AnswerRow(id: rows.count, kind: .paragraph(runs)))
        case .list(let ordered, let items):
            for (index, item) in items.enumerated() { rows.append(AnswerRow(id: rows.count, kind: .item(item, number: ordered ? index + 1 : nil))) }
        }
    }
    return rows
}
