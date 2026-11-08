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
