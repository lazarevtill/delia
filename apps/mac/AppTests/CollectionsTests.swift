// The user's collections in the app (docs/specs/collections.md R1, R3, R5): a note sorted once as it becomes ready, Settings'
// and the note page's changes saved in turn with their refusals, and the Notes list's filter cleared with the others.
import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import SwiftUI
import Testing

// spec: collections R3: a note goes, once, to the first collection with a rule its title matches as its run saves it ready, a
// re-transcription's too; a note ready again without a run, or sorted already, stays where it is
@MainActor @Test(.timeLimit(.minutes(1))) func aNoteIsSortedOnceAsItBecomesReady() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), collections = runtime.collections
    collections.change(.add(name: "Sales")); collections.change(.add(name: "Demos"))
    collections.change(.rules(id: "collection-2", rules: [CollectionRule(kind: "title", text: "demo")]))
    var note = try await runtime.recording.store.create(startMs: 1, title: "Acme demo", startLocal: "2026-11-18 09:00", status: .processing)
    runtime.transcription.noteSaved(note)
    note.header.status = .ready; runtime.transcription.noteSaved(note)
    #expect(quitMustWait(runtime), "the sort is queued, and Quit waits for it")
    await runtime.settingsWork.settle()
    #expect(collections.of(note.header.id)?.name == "Demos")
    // Moved by hand, then written again by Transcribe Again with rules that would move it: it stays where the user put it.
    collections.change(.move(note: note.header.id, collection: "collection-1"))
    collections.change(.rules(id: "collection-2", rules: [CollectionRule(kind: "title", text: "acme")]))
    note.header.status = .processing; runtime.transcription.noteSaved(note)
    note.header.status = .ready; runtime.transcription.noteSaved(note)
    await runtime.settingsWork.settle()
    #expect(collections.of(note.header.id)?.name == "Sales")
}

// spec: collections R1 R5: a change refused says why in plain words and shows what is saved; a deleted collection leaves its
// notes in none; Clear clears the Notes list's collection filter with the others
@MainActor @Test(.timeLimit(.minutes(1))) func aRefusedChangeSaysWhyAndClearTakesTheCollectionFilter() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), collections = runtime.collections
    #expect(await collections.change(.add(name: " Sales ")).value && collections.list.map(\.name) == ["Sales"])
    #expect(await !collections.change(.add(name: "sales")).value)
    #expect(collections.message == S.collectionsErrorNameTaken() && collections.list.map(\.name) == ["Sales"])
    #expect(await !collections.change(.move(note: "1", collection: "collection-9")).value && collections.message == S.collectionsErrorMissing())
    #expect(await collections.change(.move(note: "1", collection: "collection-1")).value && collections.message == nil)
    #expect(collections.of("1")?.name == "Sales")
    #expect(await collections.change(.delete(id: "collection-1")).value && collections.of("1") == nil && collections.list.isEmpty)
    // The collections as saved are what a new launch reads.
    let again = try AppRuntime(dir: dir)
    _ = await again.collections.load().value
    guard case .collections(let saved)? = again.collections.read else { Issue.record("not read"); return }
    #expect(saved.next == 2 && saved.notes["1"] == .some(nil))
    runtime.search.collection = "collection-2"; runtime.search.query = "x"
    runtime.search.clear()
    #expect(runtime.search.collection == nil && runtime.search.query.isEmpty)
}

// spec: collections R1: a file that cannot be set aside is kept: Settings says so in plain words, and Add collection writes
// nothing over it
@MainActor @Test(.timeLimit(.minutes(1))) func aCollectionsFileThatCannotBeSetAsideIsKeptAndSettingsSaysSo() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "collections.json"), original = Data("{\"version\": 1, \"next\": 0, \"collections\": [], \"notes\": {}}".utf8)
    try original.write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    let runtime = try AppRuntime(dir: dir), collections = runtime.collections
    _ = await collections.load().value
    #expect(collections.unreadable && collections.read == nil && collections.list.isEmpty)
    #expect(await !collections.change(.add(name: "Sales")).value && collections.message == S.collectionsUnreadable() && collections.unreadable)
    #expect(try Data(contentsOf: file) == original)
}

// spec: collections R1 R3: a file that turns unreadable, and cannot be set aside, before a note becomes ready: the sorting
// drops the collections shown and Settings says so, as the launch's read does; the note stays ready and unsorted, and nothing
// is tried again
@MainActor @Test(.timeLimit(.minutes(1))) func aSortingThatCannotReadTheFileSaysSoAndLeavesTheNoteReady() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), collections = runtime.collections
    collections.change(.add(name: "Demos")); collections.change(.rules(id: "collection-1", rules: [CollectionRule(kind: "title", text: "demo")]))
    await runtime.settingsWork.settle()
    #expect(collections.list.map(\.name) == ["Demos"] && !collections.unreadable)
    let file = dir.root.appending(path: "collections.json"), broken = Data("{\"version\": 1, \"next\": 0, \"collections\": [], \"notes\": {}}".utf8)
    try broken.write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    var note = try await runtime.recording.store.create(startMs: 1, title: "Acme demo", startLocal: "2026-11-18 09:00", status: .processing)
    runtime.transcription.noteSaved(note)
    note.header.status = .ready; note = try await runtime.recording.store.save(note); runtime.transcription.noteSaved(note)
    await runtime.settingsWork.settle()
    #expect(collections.unreadable && collections.read == nil && collections.list.isEmpty && collections.of(note.header.id) == nil)
    #expect(runtime.settingsWork.isEmpty && !quitMustWait(runtime), "nothing is tried again")
    #expect(try await runtime.recording.store.load(note.header.id).header.status == .ready)
    #expect(runtime.library.rows.first { $0.id == note.header.id }?.header.status == .ready)
    #expect(try Data(contentsOf: file) == broken)
}

// spec: collections R3: a note saved ready goes to the first collection with a rule its people match, an address under a
// domain too; a meeting file that cannot be read leaves the note unsorted, and stays as it is
@MainActor @Test(.timeLimit(.minutes(1))) func aReadyNoteIsSortedByItsPeople() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), collections = runtime.collections, store = runtime.recording.store
    collections.change(.add(name: "Acme")); collections.change(.add(name: "Syncs"))
    collections.change(.rules(id: "collection-1", rules: [CollectionRule(kind: "person", text: "@acme.com")]))
    collections.change(.rules(id: "collection-2", rules: [CollectionRule(kind: "title", text: "sync")]))
    var note = try await store.create(startMs: 1, title: "Weekly sync", startLocal: "2026-11-18 09:00", status: .processing)
    runtime.transcription.noteSaved(note)
    _ = try await store.changePeople(note.header.id, limits: runtime.people.limits) { _ in MeetingFile(attendees: ["Ana", "ana@sales.acme.com"]) }
    note.header.status = .ready; runtime.transcription.noteSaved(note)
    await runtime.settingsWork.settle()
    #expect(collections.of(note.header.id)?.name == "Acme")
    var other = try await store.create(startMs: 2, title: "Weekly sync", startLocal: "2026-11-18 10:00", status: .processing)
    runtime.transcription.noteSaved(other)
    let file = try store.folder(other.header.id).appending(path: "meeting.json"), broken = Data("not json".utf8)
    try broken.write(to: file)
    other.header.status = .ready; runtime.transcription.noteSaved(other)
    await runtime.settingsWork.settle()
    guard case .collections(let saved)? = collections.read else { Issue.record("not read"); return }
    let bytes = try Data(contentsOf: file)
    #expect(saved.notes[other.header.id] == nil && bytes == broken)
    #expect(!FileManager.default.fileExists(atPath: file.path + ".bad"))
}

// spec: collections R2: Add rule offers a person's rule beside the title rule, each named as its row names it
@MainActor @Test func addRuleOffersAPerson() {
    #expect(ruleKinds == ["title", "person"])
    #expect(ruleKinds.map(ruleName) == [S.settingsCollectionsRuleTitle(), S.settingsCollectionsRulePerson()])
}

// spec: collections R6: Delete collection asks first, naming the collection in plain words, and deletes nothing until the
// question is answered; Settings' section in a window of the test process, pressed through its own accessibility, so no input
// is sent; the question itself is the Settings window's, so none opens here
@MainActor @Test(.timeLimit(.minutes(1))) func deleteCollectionAsksFirst() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), collections = runtime.collections
    #expect(await collections.change(.add(name: "Sales")).value)
    #expect(await collections.change(.move(note: "1", collection: "collection-1")).value)
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; defer { window.close() }
    window.contentView = NSHostingView(rootView: Form { CollectionsSection(collections: collections, templates: runtime.templates) }.formStyle(.grouped).frame(width: 480))
    window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
    NSApp.finishLaunching(); askOwnAccessibility()
    try await waitUntil { pressAccessibilityElement(window, label: S.settingsCollectionsDelete()) }
    await runtime.settingsWork.settle()
    #expect(collections.deleteAsked?.id == "collection-1" && collections.list.map(\.name) == ["Sales"] && collections.of("1")?.name == "Sales")
    let words = try JSONDecoder().decode(PlainWords.self, from: Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "shared/config/plain-language.json")))
    let question = try #require(collections.deleteAsked.map { S.settingsCollectionsDeleteAskMac($0.name) })
    #expect(question.contains("Sales") && UIRunCheckRules.problems(question, words).isEmpty)
}

// spec: collections R5: the sidebar counts each collection's notes among those the window lists, with no read of its own; a
// collection opens Notes filtered by it, which the sidebar then shows as current, and Notes is every note again
@MainActor @Test(.timeLimit(.minutes(1))) func theSidebarCountsEachCollectionsNotesAndOpensNotesFilteredByIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir), collections = runtime.collections, library = runtime.library, search = runtime.search
    for start in 1...3 { _ = try await runtime.recording.store.create(startMs: Int64(start), title: "Call \(start)", startLocal: "2026-11-18 09:00", status: .ready) }
    await library.reload()
    #expect(await collections.change(.add(name: "Sales")).value)
    #expect(await collections.change(.add(name: "Demos")).value)
    #expect(await collections.change(.move(note: "1", collection: "collection-1")).value)
    #expect(await collections.change(.move(note: "2", collection: "collection-1")).value)
    #expect(await collections.change(.move(note: "9", collection: "collection-2")).value, "a note the window does not list")
    try await waitUntil { runtime.search.collectionCounts == ["collection-1": 2] }
    chooseInSidebar(.collection("collection-1"), library: library, search: search)
    #expect(library.selection == .page(.notes) && search.collection == "collection-1")
    #expect(sidebarItem(library.selection, filter: search.collection) == .collection("collection-1"))
    #expect(sidebarItem(.note("1"), filter: search.collection) == .collection("collection-1"), "a note shows under it")
    #expect(sidebarItem(.page(.home), filter: search.collection) == .page(.home))
    chooseInSidebar(.page(.notes), library: library, search: search)
    #expect(library.selection == .page(.notes) && search.collection == nil && sidebarItem(library.selection, filter: nil) == .page(.notes))
}
