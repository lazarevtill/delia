import DeliaCore
import DeliaStore
import Foundation
import Testing

// The observation bridge re-arms and compares against the previous state
@MainActor @Test(.timeLimit(.minutes(1))) func observationBridgeFiresOnEachChangeUntilCancelled() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    var seen: [Int] = [], previous = -1
    let token = Observed { let n = library.rows.count; if n != previous { previous = n; seen.append(n) } }
    library.noteChanged(StoredNote(header: NoteHeader(id: "1", title: "", startMs: 1, startLocal: "2026-11-06 09:00")))
    while seen.count < 2 { await Task.yield() }
    library.noteChanged(StoredNote(header: NoteHeader(id: "2", title: "", startMs: 2, startLocal: "2026-11-06 09:00")))
    while seen.count < 3 { await Task.yield() }
    token.cancel()
    library.noteChanged(StoredNote(header: NoteHeader(id: "3", title: "", startMs: 3, startLocal: "2026-11-06 09:00")))
    try await Task.sleep(for: .milliseconds(30))
    #expect(seen == [0, 1, 2])
}
