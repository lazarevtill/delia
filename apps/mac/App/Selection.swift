// What the sidebar selects: Home, Meetings, Notes or a note. Shared by the library, the window and the run check.

enum Page: String, CaseIterable, Identifiable {
    case home, meetings, notes
    var id: Self { self }
    var title: String {
        switch self {
        case .home: S.pageHome()
        case .meetings: S.pageMeetings()
        case .notes: S.pageNotes()
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .meetings: "calendar"
        case .notes: "doc.text"
        }
    }
}

enum Selection: Hashable {
    case page(Page)
    case note(String)
    /// The sidebar row that shows this selection: a note is under Notes.
    var sidebarPage: Page {
        switch self {
        case .page(let page): page
        case .note: .notes
        }
    }
}

/// What the window shows, for the run check (`-DeliaRunCheck`): `welcome` until Get started, then `home`, `meetings`, `notes`
/// or `note`.
func windowReport(welcomed: Bool, selection: Selection?) -> String {
    guard welcomed else { return "welcome" }
    switch selection ?? .page(.home) {
    case .page(let page): return page.rawValue
    case .note: return "note"
    }
}
