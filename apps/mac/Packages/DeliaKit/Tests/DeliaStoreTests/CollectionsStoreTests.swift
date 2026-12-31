// The user's collections in the data folder (docs/specs/collections.md R1, R3): read, set aside, left alone, changed and
// sorted into by the store.
import DeliaCore
import DeliaStore
import Foundation
import Synchronization
import Testing

private let limits = CollectionLimits(maxCollections: 2, maxNameChars: 8, maxRules: 2, maxRuleChars: 12)

private func store() throws -> (CollectionsStore, URL, () -> Void) {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    return (CollectionsStore(dir: dir, limits: limits), dir.root.appending(path: "collections.json"),
            { try? FileManager.default.removeItem(at: dir.root) })
}

// spec: collections R5. Move thousands of notes with one write. A refusal or a failed save moves none.
@Test func movingASelectionReplacesTheCollectionsFileOnceOrNotAtAll() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let writes = Mutex(0), refuse = Mutex(false)
    let store = CollectionsStore(dir: dir, limits: limits) { data, url in
        writes.withLock { $0 += 1 }
        if refuse.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        try writeAtomic(data, to: url)
    }
    let destination = "collection-1", ids = (1...10_000).map(String.init)
    _ = try await store.change(.add(name: "Sales"))
    writes.withLock { $0 = 0 }
    let moved = try await store.change(.moveMany(notes: ids, collection: destination))
    #expect(moved.notes.count == ids.count && moved.notes.values.allSatisfy { $0 == destination })
    #expect(writes.withLock { $0 } == 1)
    await #expect(throws: CollectionError.missing) {
        _ = try await store.change(.moveMany(notes: ["1", "invalid"], collection: nil))
    }
    #expect(writes.withLock { $0 } == 1)
    refuse.withLock { $0 = true }
    await #expect(throws: CocoaError.self) {
        _ = try await store.change(.moveMany(notes: ids, collection: nil))
    }
    #expect(writes.withLock { $0 } == 2)
    #expect(try await store.read() == .collections(moved))
}

// spec: collections R1
@Test func noCollectionsFileIsNoneAndAChangeReadsBack() async throws {
    let (store, file, done) = try store(); defer { done() }
    #expect(try await store.read() == .collections(Collections()))
    let added = try await store.change(.add(name: " Sales "))
    #expect(added.collections.map(\.name) == ["Sales"] && added.next == 2)
    #expect(try await store.read() == .collections(added) && Collections.parse(Data(contentsOf: file), limits: limits) == added)
    await #expect(throws: CollectionError.nameTaken) { try await store.change(.add(name: "sales")) }
}

// spec: collections R1
@Test func aCollectionsFileItCannotReadIsSetAsideAndANewerOneLeftAlone() async throws {
    let (store, file, done) = try store(); defer { done() }
    try Data("{\"version\": 1, \"next\": 0, \"collections\": [], \"notes\": {}}".utf8).write(to: file)
    #expect(try await store.read() == .collections(Collections()))
    #expect(!FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: file.path + ".bad"))
    let newer = Data("{\"version\": 2, \"next\": 1, \"collections\": [], \"notes\": {}, \"smart\": []}".utf8)
    try newer.write(to: file)
    #expect(try await store.read() == .newer)
    await #expect(throws: CollectionError.newer) { try await store.change(.add(name: "Sales")) }
    #expect(try await store.sort(note: "1", title: "Sales call", people: []) == nil)
    #expect(try Data(contentsOf: file) == newer, "a newer version's file is never written over")
}

// spec: collections R3
@Test func aNoteIsSortedOnceIntoTheFirstCollectionWithARuleItMatches() async throws {
    let (store, _, done) = try store(); defer { done() }
    #expect(try await store.sort(note: "1", title: "Demo", people: []) == nil, "no collections: nothing is recorded")
    #expect(try await store.read() == .collections(Collections()))
    _ = try await store.change(.add(name: "Sales")); _ = try await store.change(.add(name: "Demos"))
    _ = try await store.change(.rules(id: "collection-2", rules: [CollectionRule(kind: "title", text: "demo")]))
    #expect(try await store.sort(note: "1", title: "Product DEMO", people: [])?.notes == ["1": "collection-2"])
    let none: String? = nil
    #expect(try await store.sort(note: "2", title: "Lunch", people: [])?.notes == ["1": "collection-2", "2": none])
    // Sorted once: the rules never move it again, nor a note the user moved.
    _ = try await store.change(.rules(id: "collection-1", rules: [CollectionRule(kind: "title", text: "lunch")]))
    _ = try await store.change(.move(note: "3", collection: nil))
    #expect(try await store.sort(note: "2", title: "Lunch", people: []) == nil)
    #expect(try await store.sort(note: "3", title: "Lunch", people: []) == nil)
    guard case .collections(let saved) = try await store.read() else { Issue.record("not read"); return }
    #expect(saved.notes == ["1": "collection-2", "2": none, "3": none])
}

// spec: collections R1: a file that cannot be set aside, as when a folder takes the `.bad` name, is kept: the read fails and
// neither a change nor a sorting writes over it
@Test func aCollectionsFileThatCannotBeSetAsideIsNeverWrittenOver() async throws {
    let (store, file, done) = try store(); defer { done() }
    let original = Data("{\"version\": 1, \"next\": 0, \"collections\": [], \"notes\": {}}".utf8)
    try original.write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    await #expect(throws: CollectionError.unreadable) { try await store.read() }
    await #expect(throws: CollectionError.unreadable) { try await store.change(.add(name: "Sales")) }
    await #expect(throws: CollectionError.unreadable) { try await store.sort(note: "1", title: "Sales", people: []) }
    #expect(try Data(contentsOf: file) == original)
}
