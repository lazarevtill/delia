import DeliaCore
import DeliaStore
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

// spec: note R21: the UI check's sample notes start in the year of the clock, so the start the check reads has no year and
// passes the plain-words rule in every language in any year; a Russian start of another year, whose year follows the
// month's abbreviation, would read as two sentences
@MainActor @Test func theSampleNotesStartInTheClocksYear() throws {
    let plain = try JSONDecoder().decode(PlainWords.self, from: Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "shared/config/plain-language.json")))
    var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
    let past = try #require(utc.date(from: DateComponents(year: 2024, month: 3, day: 1, hour: 12)))
    let start = UIRunCheckRules.sampleStart(now: past, calendar: utc)
    #expect(start == "2024-11-06 10:00")
    for language in ["en_GB", "en_US", "ru_RU", "es_ES"] {
        let shown = startText(start, thisYear: startYear(now: past, calendar: utc), locale: Locale(identifier: language))
        #expect(!shown.contains("2024") && UIRunCheckRules.problems(shown, plain).isEmpty, "\(language): \(shown)")
    }
}

// spec: summary R16: an address, an AI's name, an answer or an engine's message marked `external.` is not Delia's own text,
// so the plain-words rule skips it
@MainActor @Test func aTextMarkedExternalIsSkipped() throws {
    let plain = try JSONDecoder().decode(PlainWords.self, from: Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "shared/config/plain-language.json")))
    let field = AccessibilityNode(depth: 5, role: "AXTextField", label: "AI to use", value: "claude-opus-5-5", identifier: "external.model")
    let answer = AccessibilityNode(depth: 5, role: "AXStaticText", label: "", value: "The model said no. Try again.", identifier: "external.check-detail")
    #expect(UIRunCheckRules.ownTexts(field).isEmpty && UIRunCheckRules.ownTexts(answer).isEmpty)
    #expect(UIRunCheckRules.ownTexts(AccessibilityNode(depth: 5, role: "AXStaticText", label: "", value: "Address", identifier: "address")) == ["", "Address"])
    #expect(UIRunCheckRules.ownTexts(field).flatMap { UIRunCheckRules.problems($0, plain) }.isEmpty)
}

// spec: summary R16: the same texts unmarked are Delia's own, and fail the plain-words rule
@MainActor @Test func theSameTextUnmarkedFails() throws {
    let plain = try JSONDecoder().decode(PlainWords.self, from: Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "shared/config/plain-language.json")))
    for node in [AccessibilityNode(depth: 5, role: "AXTextField", label: "AI to use", value: "claude-opus-5-5"),
                 AccessibilityNode(depth: 5, role: "AXStaticText", label: "", value: "The model said no. Try again.", identifier: "external")] {
        #expect(!UIRunCheckRules.ownTexts(node).flatMap { UIRunCheckRules.problems($0, plain) }.isEmpty, "\(node.value)")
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
    // spec: recording R31: a note's WAV goes there by its note, so two notes' files of one name both go
    for id in ["2000", "3000"] {
        let folder = root.appending(path: "notes/\(id)", directoryHint: .isDirectory), wav = folder.appending(path: "mic.wav")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(id.utf8).write(to: wav)
        #expect(try checkTrash(root)(wav) == root.appending(path: "check-trash/\(id)-mic.wav") && !FileManager.default.fileExists(atPath: wav.path))
    }
}

// spec: summary R24, recording R44: the UI check names its `auto` step once, last, so no step before it sees an automatic summary,
// and the ready notification's step right before it
@Test func theAutomaticSummaryStepIsRegisteredAndLast() {
    #expect(UIRunCheckRules.steps.last == "auto" && UIRunCheckRules.steps.filter { $0 == "auto" }.count == 1)
    #expect(Set(UIRunCheckRules.steps).count == UIRunCheckRules.steps.count && UIRunCheckRules.steps.dropLast().last == "notification")
}

// spec: note R25: the UI check's stop steps: the file it gives its second note, `newer.json`'s content, which the store's tests
// replay byte for byte, reads as newer and shows no line; the line it reads is a plain sentence
@MainActor @Test func theStopStepsGiveTheNewerFixtureAndReadAPlainLine() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let id = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-27 11:00").header.id
    try UIRunCheckRules.newerStop.write(to: store.folder(id).appending(path: "stop.json"))
    #expect(store.readStop(id) == .newer && stopLine(store.readStop(id), endMs: 60_000) == nil)
    let plain = try JSONDecoder().decode(PlainWords.self, from: Data(contentsOf: root.appending(path: "shared/config/plain-language.json")))
    let line = try #require(stopLine(.callEnded, endMs: 60_000))
    #expect(UIRunCheckRules.problems(line, plain).isEmpty, "\(line)")
}
