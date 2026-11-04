import SwiftUI

/// Notes: empty until recording lands in Mac phase 1.
struct NotesPage: View {
    var body: some View {
        ContentUnavailableView(S.notesEmpty(), systemImage: "doc.text")
            .navigationTitle(S.pageNotes())
    }
}
