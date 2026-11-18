// Spec: docs/specs/summary.md
// The note page's summary file (R16): read for the note shown, and again each time a run or a tick saves it; only the newest
// read of that note shows, so a read that answers late never brings back an earlier answer and one of the note shown before
// never shows on the next. A copy and a link go through `copy` and `openLink`, which a test or a check launch holds.

import AppKit
import DeliaCore
import DeliaStore
import Foundation
import Observation

@MainActor @Observable final class NoteSummary {
    /// The newest read of the note shown: its id and what its file holds; nil until the read ends.
    private(set) var read: (id: String, file: SummaryRead)?
    /// The store's `summary`, which sets aside a file it cannot read; a test holds it.
    @ObservationIgnored var reader: @Sendable (String) async throws -> SummaryRead
    /// Puts text on the pasteboard (R16, R21).
    @ObservationIgnored var copy: @MainActor (String) -> Void = { text in
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
    /// Opens a link Delia made itself: a mail draft or Apple Intelligence's settings.
    @ObservationIgnored var openLink: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored private var generation = 0

    init(store: NoteStore) { reader = { try await store.summary($0) } }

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
            guard mine == generation else { return }
            read = (id, file)
        }
    }
    /// What the page shows of note `id`: its newest read, nil while it is not read.
    func file(_ id: String) -> SummaryRead? { read?.id == id ? read?.file : nil }
}
