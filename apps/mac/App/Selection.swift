// What the sidebar selects: a page or a note. Shared by the library, the window and the run check.

enum Page: String, CaseIterable, Identifiable {
    case home, settings, setup
    var id: Self { self }
    var title: String {
        switch self {
        case .home: S.pageHome()
        case .settings: S.pageSettings()
        case .setup: S.pageSetup()
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .settings: "gearshape"
        case .setup: "checklist"
        }
    }
}

enum Selection: Hashable {
    case page(Page)
    case note(String)
}
