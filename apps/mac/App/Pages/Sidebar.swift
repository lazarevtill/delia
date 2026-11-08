import DeliaCore
import DeliaStore
import SwiftUI

/// Home, the notes by day, Settings, and Setup while setup was not complete at launch (the row stays until the next
/// launch, so a page never vanishes under the user).
struct Sidebar: View {
    let runtime: AppRuntime
    @Bindable var library: NotesLibrary
    private var pages: [Page] { [.settings] + (runtime.setup.completeAtLaunch ? [] : [.setup]) }

    var body: some View {
        // One lookup per list change, so each row is found in constant time and each id gives exactly one row.
        let rows = Dictionary(library.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        List(selection: $library.selection) {
            Label(Page.home.title, systemImage: Page.home.symbol).tag(Selection.page(.home))
            // A failed listing is not an empty library, and a New note that could not be saved says so.
            if library.listFailed {
                Text(S.notesErrorList()).font(.caption).foregroundStyle(.secondary)
                Button(S.notesActionRetry()) { Task { await library.reload() } }.accessibilityHint(S.notesErrorList())
            }
            if library.newNoteFailed { Text(S.noteNewFailed()).font(.caption).foregroundStyle(.secondary) }
            // groupByDay joins every note of a day under one section, so a day never has two.
            ForEach(library.groups) { group in
                Section(Self.dayTitle(group.day)) {
                    ForEach(group.ids.compactMap { rows[$0] }) { row in NoteRow(row: row).tag(Selection.note(row.id)) }
                }
            }
            if library.unreadable > 0 { Text(S.noteUnreadable(String(library.unreadable))).font(.caption).foregroundStyle(.secondary) }
            Section {
                ForEach(pages) { page in Label(page.title, systemImage: page.symbol).tag(Selection.page(page)) }
            }
        }
        .accessibilityLabel(S.navLabel())
        .toolbar { Button(S.noteNew(), systemImage: "square.and.pencil") { Task { await library.newNote() } } }
    }
    /// The day's section title in the user's locale; a prefix that is not a date is shown as it is. The day is read
    /// in the local time zone, as `startLocal` was written.
    private static let parser = {
        let parser = DateFormatter(); parser.locale = Locale(identifier: "en_US_POSIX"); parser.dateFormat = "yyyy-MM-dd"; return parser
    }()
    private static func dayTitle(_ day: String) -> String {
        guard let date = parser.date(from: day) else { return day }
        return date.formatted(date: .long, time: .omitted)
    }
}

/// One note in the list: its title, then its local start time and status.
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
    case .processing: S.notesStatusProcessing()
    case .ready: isDraft(header) ? S.notesStatusDraft() : S.notesStatusReady()
    case .failed: S.notesStatusFailed()
    }
}
