// Replays `shared/fixtures/summary/file/` and templates.json (docs/specs/summary.md, Fixtures): a note's summary file and
// the user's own templates, and where the template picker starts.
import DeliaCore
import Foundation
import Testing

private let folder = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    .appending(path: "shared").appending(path: "fixtures/summary")
private func files(_ sub: String) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: folder.appending(path: sub), includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
}

// spec: summary R10 R11: a valid file reads and writes back byte for byte, each invalid one is refused, and a newer one is
// told apart by its version
@Test func summaryFilesReplayEveryFixture() throws {
    let valid = try files("file/valid"), invalid = try files("file/invalid")
    #expect(valid.count >= 5 && invalid.count >= 13)
    for url in valid {
        let bytes = try Data(contentsOf: url)
        let file = try #require(SummaryFile.parse(bytes), "\(url.lastPathComponent)")
        #expect(file.encoded() == bytes, "\(url.lastPathComponent)")
    }
    for url in invalid { #expect(SummaryFile.parse(try Data(contentsOf: url)) == nil, "\(url.lastPathComponent)") }
    let newer = try Data(contentsOf: folder.appending(path: "file/newer.json"))
    #expect(SummaryFile.parse(newer) == nil && SummaryFile.version(newer) == 3 && SummaryFile.newest == 2)
    // A file R10 refuses is never written.
    let blank = SummaryAnswer(text: " \n", template: "general", preset: "ollama", model: "", createdMs: 1)
    #expect(SummaryFile(summary: blank).encoded() == nil)
    #expect(SummaryFile(followUps: ["actions": SummaryAnswer(text: "x", template: "general", preset: "ollama", model: "", createdMs: 1)]).encoded() == nil)
    #expect(SummaryFile(summary: SummaryAnswer(text: "x", template: nil, preset: "ollama", model: "", createdMs: 1)).encoded() == nil)
}

// spec: summary R10: the version is the whole file's: Apple's answer with a template of the user's is version 2, and so is
// a follow-up saved beside such a summary
@Test func theVersionIsTheWholeFiles() throws {
    let apple = SummaryAnswer(text: "Ship Friday.", template: "custom-12", preset: "apple", model: "", createdMs: 1)
    var file = SummaryFile(summary: apple)
    #expect(SummaryFile.version(try #require(file.encoded())) == 2)
    file.followUps["actions"] = SummaryAnswer(text: "- [ ] Ship", template: nil, preset: "apple", model: "", createdMs: 2)
    let bytes = try #require(file.encoded())
    #expect(SummaryFile.version(bytes) == 2 && SummaryFile.parse(bytes) == file)
    file.summary?.template = "general"
    #expect(SummaryFile.version(try #require(file.encoded())) == 1)
}

private struct TemplatesFixture: Decodable {
    struct Start: Decodable {
        let name: String; let builtIn: [String]; let custom: [String]; let `default`: String?; let saved: String?
        let collection: String?; let start: String
    }
    let rules: [String]; let limits: TemplateLimits; let starts: [Start]
}

// spec: summary R19: files with whether they read, and each change with the file after or why it is refused
@Test func templatesReplayEveryFileAndChange() throws {
    let data = try shaped(Data(contentsOf: folder.appending(path: "templates.json")), SummaryShapes.templates, "templates.json")
    let f = try JSONDecoder().decode(TemplatesFixture.self, from: data)
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let cases = try #require(root["files"] as? [[String: Any]]), changes = try #require(root["changes"] as? [[String: Any]])
    #expect(!cases.isEmpty && !changes.isEmpty && f.rules == ["R19", "R20"])
    let bytes = { (object: Any?) throws in try JSONSerialization.data(withJSONObject: object ?? NSNull(), options: .fragmentsAllowed) }
    for c in cases {
        let read = Templates.parse(try bytes(c["file"]), limits: f.limits)
        #expect((read != nil) == (c["valid"] as? Bool), "\(c["name"] ?? "")")
        if let read { #expect(Templates.parse(read.encoded(), limits: f.limits) == read, "\(c["name"] ?? "")") }
    }
    for c in changes {
        let name = try #require(c["name"] as? String)
        let before = try #require(Templates.parse(try bytes(c["before"]), limits: f.limits), "\(name)")
        let change = try #require(c["change"] as? [String: Any])
        let asked: TemplateChange
        if let id = change["delete"] as? String { asked = .delete(id: id) }
        else if let add = change["add"] as? [String: String] { asked = .add(name: add["name"] ?? "", instructions: add["instructions"] ?? "") }
        else {
            let edit = try #require(change["edit"] as? [String: String], "\(name)")
            asked = .edit(id: edit["id"] ?? "", name: edit["name"] ?? "", instructions: edit["instructions"] ?? "")
        }
        let expected = try #require(c["expected"] as? [String: Any])
        do {
            let after = try before.changed(asked, limits: f.limits)
            #expect(after == Templates.parse(try bytes(expected["after"]), limits: f.limits), "\(name)")
        } catch let error as TemplateError { #expect(error.rawValue == expected["error"] as? String, "\(name)") }
    }
}

// spec: summary R20, collections R4
@Test func thePickerStartsAsTheFixtureSays() throws {
    let f = try JSONDecoder().decode(TemplatesFixture.self, from: shaped(Data(contentsOf: folder.appending(path: "templates.json")),
                                                                         SummaryShapes.templates, "templates.json"))
    #expect(!f.starts.isEmpty)
    for s in f.starts {
        #expect(startTemplate(builtIn: s.builtIn, custom: s.custom, saved: s.saved, collection: s.collection, default: s.default) == s.start, "\(s.name)")
    }
}

// spec: summary R19: an Add when `next` is the largest whole number is refused before anything changes, as no new id is left
@Test func anAddWithNoIdLeftIsRefused() throws {
    let limits = TemplateLimits(maxTemplates: 50, maxNameChars: 60, maxInstructionsChars: 8000)
    let last = try #require(Templates.parse(Data("{\"version\": 1, \"next\": 9223372036854775807, \"templates\": []}".utf8), limits: limits))
    #expect(throws: TemplateError.noId) { try last.changed(.add(name: "Sales", instructions: "Notes"), limits: limits) }
    #expect(last == Templates(next: .max))
}

// spec: summary R10 R19: white space is Unicode's White_Space, so a zero-width space is text, as on Windows
@Test func aZeroWidthSpaceIsTextNotWhiteSpace() throws {
    let limits = TemplateLimits(maxTemplates: 2, maxNameChars: 8, maxInstructionsChars: 12)
    let file = Data("{\"version\": 1, \"next\": 2, \"templates\": [{\"id\": \"custom-1\", \"name\": \"\\u200bSales\", \"instructions\": \"Notes\\u200b\"}]}".utf8)
    let read = try #require(Templates.parse(file, limits: limits))
    #expect(read.templates.map(\.name) == ["\u{200B}Sales"])
    let added = try Templates().changed(.add(name: " \u{200B}Sales ", instructions: "\u{200B}"), limits: limits)
    #expect(added.templates == [UserTemplate(id: "custom-1", name: "\u{200B}Sales", instructions: "\u{200B}")])
    #expect(SummaryFile(summary: SummaryAnswer(text: "\u{200B}", template: "general", preset: "ollama", model: "", createdMs: 1)).encoded() != nil)
}
