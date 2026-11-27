import DeliaCore
import DeliaStore
import SwiftUI

/// Notes: every note under its day's header, Today, Yesterday, the weekday or the date (note R7, R21), newest first, headers only
/// (Mac design 6); a click opens the note. The toolbar's search field
/// and its person and day filter narrow it to the notes that match, each with the first line a word was found in (search R1, R2), and its
/// Collection filter, while the user has collections, to the notes of one (collections R5). Its Import Audio or Video… adds a
/// file to the imports, whose progress and last failure head the list (import R1, R5).
struct NotesPage: View {
    @Bindable var library: NotesLibrary
    @Bindable var search: NoteSearch
    let collections: NoteCollections
    /// The recording in progress (`statusText`).
    let recording: String?
    let importer: Importer
    /// The runner's last report, for the stage of the note transcribed (note R24).
    let transcription: TranscriptionApp
    /// The Mac's clock the day headers are read against; a test gives its own.
    var clock: () -> Date = { .now }
    @State private var filterShown = false
    /// The clock as the list last read it: when it shows and at each change of the system's day, never on a timer (note R21).
    @State private var now: Date?
    var body: some View {
        // One lookup per list change, so each row is found in constant time and each id gives exactly one row.
        let rows = Dictionary(library.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matches = search.matches
        // A filter whose collection was deleted shows every note again.
        let filter = search.collection.flatMap { id in collections.list.contains { $0.id == id } ? id : nil }
        // Only the notes shown, grouped again while some are hidden, so a section is there or not by its own identity, never as
        // empty content, and a day's two runs that a hidden note parted are one again (note R7).
        let days = matches == nil && filter == nil ? library.groups : groupByDay(library.rows.filter {
            (matches?.contains($0.id) ?? true) && (filter == nil || collections.of($0.id)?.id == filter)
        }.map { ($0.id, $0.header.startLocal) })
        let today = now ?? clock()
        List(selection: Binding<String?>(get: { nil }, set: { if let id = $0 { library.selection = .note(id) } })) {
            if let importing = importer.importing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(S.notesImporting(importing))
                    if importer.waiting > 0 { Text(S.notesImportWaiting(String(importer.waiting))).foregroundStyle(.secondary) }
                }
            }
            if let error = importer.error { Text(error).foregroundStyle(.secondary) }
            // A failed listing is not an empty library.
            if library.listFailed {
                Text(S.notesErrorList()).foregroundStyle(.secondary)
                Button(S.notesActionRetry()) { Task { await library.reload() } }.accessibilityHint(S.notesErrorList())
            } else if library.rows.isEmpty {
                Text(S.homeNoNotes()).foregroundStyle(.secondary)
            } else if search.tooLong {
                Text(S.notesSearchLong(String(search.limits.queryMaxChars))).foregroundStyle(.secondary)
            } else if days.isEmpty, matches != nil || filter != nil {
                Text(S.notesSearchNone()).foregroundStyle(.secondary)
                Button(S.notesSearchClear()) { search.clear() }
            }
            // Each run of a day is a section of its own, told apart by how many times its day has come (note R7).
            ForEach(days) { group in
                Section(dayShown(group.day, now: today)) {
                    ForEach(group.ids.compactMap { rows[$0] }) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            NoteRow(row: row, recording: recording, transcription: transcription)
                            if let snippet = search.snippets[row.id] {
                                Text(snippet).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .padding(.vertical, 3).tag(row.id).noteActions(row, library: library)
                    }
                }
            }
            if library.unreadable > 0 { Text(S.noteUnreadable(String(library.unreadable))).foregroundStyle(.secondary) }
        }
        .listStyle(.inset)
        .task {
            now = clock()
            for await _ in notices(.NSCalendarDayChanged) { now = clock() }
        }
        // A new set of matches is a new list, never rows inserted around the ones kept, which AppKit's table refuses
        // to take from SwiftUI while it is updating (a reentrant operation in its delegate).
        .id(Shown(matches: matches, filter: filter))
        .navigationTitle(S.appName())
        .searchable(text: $search.query, prompt: S.notesSearch())
        .toolbar {
            Button(S.noteNew(), systemImage: "square.and.pencil") { Task { await library.newNote() } }
            Button(S.notesImport(), systemImage: "square.and.arrow.down") { Task { await chooseImport(importer, window: NSApp.keyWindow) } }
                .help(S.notesImportHint())
            Button(S.notesSearchFilterMac(), systemImage: search.person == nil && search.from == nil && search.to == nil ? "calendar" : "calendar.badge.checkmark") {
                filterShown.toggle()
            }
            .popover(isPresented: $filterShown, arrowEdge: .bottom) { SearchFilters(search: search) }
            if !collections.list.isEmpty {
                Menu {
                    Picker(S.notesCollection(), selection: $search.collection) {
                        Text(S.notesSearchAnyCollection()).tag(String?.none)
                        ForEach(collections.list) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.inline)
                } label: { Label(S.notesCollection(), systemImage: filter == nil ? "folder" : "folder.fill") }
            }
        }
    }
    /// What the list shows: a new one is a new list.
    private struct Shown: Hashable { let matches: Set<String>?; let filter: String? }
}

/// The filter's person, Anyone or one of the calls' people, whose list is read while the filter is open, its first and last
/// day, each off until it is turned on (search R2), and Clear, which also empties the search field.
private struct SearchFilters: View {
    @Bindable var search: NoteSearch
    var body: some View {
        Form {
            // A person's name is not Delia's words.
            Picker(S.notesSearchPerson(), selection: $search.picked) {
                Text(S.notesSearchAnyone()).tag([UInt8]?.none)
                ForEach(Array(search.people.enumerated()), id: \.offset) { Text($0.element).tag(Optional(NoteSearch.pickerKey($0.element))) }
            }
            .accessibilityIdentifier("external.person-filter")
            day(S.notesSearchFrom(), \.from)
            day(S.notesSearchTo(), \.to)
            Button(S.notesSearchClear()) { search.clear() }.disabled(!search.isSet && search.collection == nil)
        }
        .formStyle(.grouped).frame(width: 320).fixedSize(horizontal: false, vertical: true)
        .onAppear { search.filterShown = true }.onDisappear { search.filterShown = false }
    }
    private func day(_ title: String, _ key: ReferenceWritableKeyPath<NoteSearch, String?>) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { search[keyPath: key] != nil },
                                        set: { search[keyPath: key] = $0 ? dayParser.string(from: .now) : nil }))
            Spacer()
            DatePicker(title, selection: Binding(get: { search[keyPath: key].flatMap { dayParser.date(from: $0) } ?? .now },
                                                 set: { search[keyPath: key] = dayParser.string(from: $0) }),
                       displayedComponents: .date)
                .labelsHidden().disabled(search[keyPath: key] == nil)
        }
    }
}

/// The day filter's `YYYY-MM-DD`, read and written in the local time zone.
private let dayParser = {
    let parser = DateFormatter(); parser.locale = Locale(identifier: "en_US_POSIX"); parser.dateFormat = "yyyy-MM-dd"; return parser
}()
