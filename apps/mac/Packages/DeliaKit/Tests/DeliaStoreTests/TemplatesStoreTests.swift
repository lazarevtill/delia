// The user's own summary templates in the data folder (docs/specs/summary.md R19): read, set aside, left alone and changed by
// the store.
import DeliaCore
import DeliaStore
import Foundation
import Testing

private let limits = TemplateLimits(maxTemplates: 2, maxNameChars: 8, maxInstructionsChars: 12)

private func store() throws -> (TemplatesStore, URL, () -> Void) {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    return (TemplatesStore(dir: dir, limits: limits), dir.root.appending(path: "templates.json"), { try? FileManager.default.removeItem(at: dir.root) })
}

// spec: summary R19
@Test func noTemplatesFileIsNoneAndAChangeReadsBack() async throws {
    let (store, file, done) = try store(); defer { done() }
    #expect(try await store.read() == .templates(Templates()))
    let added = try await store.change(.add(name: " Sales ", instructions: "Ask: budget?"))
    #expect(added == Templates(next: 2, templates: [UserTemplate(id: "custom-1", name: "Sales", instructions: "Ask: budget?")]))
    #expect(try await store.read() == .templates(added) && Templates.parse(Data(contentsOf: file), limits: limits) == added)
    await #expect(throws: TemplateError.nameTaken) { try await store.change(.add(name: "sales", instructions: "Notes")) }
    #expect(try await store.change(.delete(id: "custom-1")) == Templates(next: 2))
}

// spec: summary R19
@Test func aTemplatesFileItCannotReadIsSetAsideAndANewerOneLeftAlone() async throws {
    let (store, file, done) = try store(); defer { done() }
    try Data("{\"version\": 1, \"next\": 0, \"templates\": []}".utf8).write(to: file)
    #expect(try await store.read() == .templates(Templates()))
    #expect(!FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: file.path + ".bad"))
    let newer = Data("{\"version\": 2, \"next\": 1, \"templates\": [], \"folders\": []}".utf8)
    try newer.write(to: file)
    #expect(try await store.read() == .newer)
    await #expect(throws: TemplateError.newer) { try await store.change(.add(name: "Sales", instructions: "Notes")) }
    #expect(try Data(contentsOf: file) == newer, "a newer version's file is never written over")
}

// spec: summary R19: a file that cannot be set aside, as when a folder takes the `.bad` name, is kept: the read fails and no
// change writes over it
@Test func aTemplatesFileThatCannotBeSetAsideIsNeverWrittenOver() async throws {
    let (store, file, done) = try store(); defer { done() }
    let original = Data("{\"version\": 1".utf8)
    try original.write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    await #expect(throws: TemplateError.unreadable) { try await store.read() }
    await #expect(throws: TemplateError.unreadable) { try await store.change(.add(name: "Sales", instructions: "Notes")) }
    #expect(try Data(contentsOf: file) == original)
}
