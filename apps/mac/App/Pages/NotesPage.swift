import DeliaStore
import SwiftUI

/// Notes: every note by day, newest first, headers only (Mac design 6); a click opens the note.
struct NotesPage: View {
    @Bindable var library: NotesLibrary
    /// The recording in progress (`statusText`).
    let recording: String?
    var body: some View {
        // One lookup per list change, so each row is found in constant time and each id gives exactly one row.
        let rows = Dictionary(library.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        List(selection: Binding<String?>(get: { nil }, set: { if let id = $0 { library.selection = .note(id) } })) {
            // A failed listing is not an empty library.
            if library.listFailed {
                Text(S.notesErrorList()).foregroundStyle(.secondary)
                Button(S.notesActionRetry()) { Task { await library.reload() } }.accessibilityHint(S.notesErrorList())
            } else if library.rows.isEmpty {
                Text(S.homeNoNotes()).foregroundStyle(.secondary)
            }
            // groupByDay joins every note of a day under one section, so a day never has two.
            ForEach(library.groups) { group in
                Section(dayTitle(group.day)) {
                    ForEach(group.ids.compactMap { rows[$0] }) { row in
                        NoteRow(row: row, recording: recording).padding(.vertical, 3).tag(row.id).noteActions(row, library: library)
                    }
                }
            }
            if library.unreadable > 0 { Text(S.noteUnreadable(String(library.unreadable))).foregroundStyle(.secondary) }
        }
        .listStyle(.inset)
        .navigationTitle(S.appName())
        .toolbar { Button(S.noteNew(), systemImage: "square.and.pencil") { Task { await library.newNote() } } }
    }
}

/// The day's section title in the user's locale; a prefix that is not a date is shown as it is. The day is read in the
/// local time zone, as `startLocal` was written.
private let dayParser = {
    let parser = DateFormatter(); parser.locale = Locale(identifier: "en_US_POSIX"); parser.dateFormat = "yyyy-MM-dd"; return parser
}()
@MainActor private func dayTitle(_ day: String) -> String {
    guard let date = dayParser.date(from: day) else { return day }
    return date.formatted(date: .long, time: .omitted)
}
