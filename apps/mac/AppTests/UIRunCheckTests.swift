import DeliaCore
import Foundation
import Testing

// spec: recording R34: the UI check's assertions reject a moved anchor, a missing row and a launch without isolated data
@MainActor @Test func uiCheckAssertionsRejectWrongAnchorsAndMissingRows() {
    let kept = ViewportAnchor(timeMs: 1000, offset: 15)
    #expect(UIRunCheckRules.anchorKept(before: kept, after: ViewportAnchor(timeMs: 1000, offset: 15)))
    #expect(!UIRunCheckRules.anchorKept(before: kept, after: ViewportAnchor(timeMs: 2000, offset: 15)))
    #expect(!UIRunCheckRules.anchorKept(before: kept, after: ViewportAnchor(timeMs: 1000, offset: 40)))
    #expect(!UIRunCheckRules.anchorKept(before: kept, after: nil))
    let row = AccessibilityNode(depth: 3, role: "AXStaticText", label: "", value: "Synthetic line 0")
    let combined = AccessibilityNode(depth: 4, role: "AXRow", label: "Synthetic 3, 10:00 · Ready", value: "")
    #expect(UIRunCheckRules.shows([row], "Synthetic line 0") && UIRunCheckRules.shows([combined], "Synthetic 3"))
    #expect(!UIRunCheckRules.shows([AccessibilityNode(depth: 0, role: "AXGroup", label: "", value: "")], "Synthetic line 0"))
    #expect(throws: UICheckFailure.notIsolated) { try UIRunCheckRules.requireIsolated(checkData: nil, uiCheck: "/x") }
    #expect(throws: Never.self) { try UIRunCheckRules.requireIsolated(checkData: "/some/_prive/data", uiCheck: "/x") }
    #expect(throws: Never.self) { try UIRunCheckRules.requireIsolated(checkData: nil, uiCheck: nil) }
}

// spec: setup R12 R21: what the UI check reads off the screen fails on a technical word, a code or a second sentence,
// with the words of `shared/config/plain-language.json`
@MainActor @Test func uiCheckFindsTechnicalWordsCodesAndSecondSentences() throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/config/plain-language.json")
    let plain = try JSONDecoder().decode(PlainWords.self, from: Data(contentsOf: file))
    for text in ["Downloading the speech model", "Загрузка модели", "Свободно на диске", "Failed: model-unavailable", "It failed. Try again.",
                 "Export as Markdown", "the WAV file"] {
        #expect(!UIRunCheckRules.problems(text, plain).isEmpty, "\(text)")
    }
    for text in ["Getting Delia ready to transcribe", S.setupFailSpaceUnknown(), "Synthetic line 0", "{0}.{1} GB", "Status: Off", "10:00"] {
        #expect(UIRunCheckRules.problems(text, plain).isEmpty, "\(text)")
    }
}

// spec: recording R34: a diagnostic file the UI check cannot write is reported by its fixed code and never thrown, so
// the check's own result, pass or fail, stays as it is
@MainActor @Test func aDiagnosticThatCannotBeWrittenIsReportedNotThrown() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    var codes: [String] = []
    #expect(UIRunCheckRules.writeDiagnostic(Data("FAIL at list\n".utf8), to: dir.appending(path: "failed.txt"), failed: { codes.append($0) }))
    #expect(try String(contentsOf: dir.appending(path: "failed.txt"), encoding: .utf8) == "FAIL at list\n")
    #expect(!UIRunCheckRules.writeDiagnostic(Data("x".utf8), to: dir.appending(path: "gone/failed.txt"), failed: { codes.append($0) }))
    #expect(codes == ["ui-check-artifact-write"])
}

// spec: note R17: a check launch's Trash is a folder in its own data folder: a note goes there whole, and nothing reaches
// the user's Trash
@Test func aCheckLaunchTrashesIntoItsOwnDataFolder() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let note = root.appending(path: "notes/1000", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: note, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: note.appending(path: "note.json"))
    let moved = try #require(try checkTrash(root)(note))
    #expect(moved == root.appending(path: "check-trash/1000", directoryHint: .isDirectory))
    #expect(FileManager.default.fileExists(atPath: moved.appending(path: "note.json").path) && !FileManager.default.fileExists(atPath: note.path))
}
