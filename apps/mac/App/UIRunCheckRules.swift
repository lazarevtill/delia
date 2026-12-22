// The UI check's own assertions (docs/platforms/mac.md, The UI check), kept apart from the app wiring so the controller
// host tests them.

import DeliaCore
import Foundation

enum UICheckFailure: Error, Equatable {
    /// `-DeliaUICheck` without a validated `-DeliaCheckData`.
    case notIsolated
    /// The named step of the check did not hold.
    case step(String)
}

/// `shared/config/plain-language.json`: the words, the Russian word starts and the code pattern no visible text holds.
struct PlainWords: Decodable {
    let words: [String]
    let stems: [String]
    let code: String
}

enum UIRunCheckRules {
    /// The stop file the check gives a note for its page to show no line (note R25): `shared/fixtures/auto-stop/file/newer.json`.
    static let newerStop = Data("{\n  \"version\": 2,\n  \"reason\": \"call-ended\",\n  \"atMs\": 1763380000000\n}\n".utf8)
    /// The steps a pass names, in their order; `auto` is last, so no step before it sees an automatic summary (summary R24).
    static let steps = ["welcome", "home", "notes-empty", "select", "line", "close", "reopen", "anchor", "progress", "call", "settings", "summaries", "ai-apps", "rename", "trash",
                        "find", "highlight", "people", "summary", "ask", "ask-call", "search", "sidebar-search", "calendar", "heads-up", "brief", "meetings", "notification", "on-this-mac", "auto"]
    /// `-DeliaUICheck` needs a validated isolated data root; without one the launch is refused.
    static func requireIsolated(checkData: String?, uiCheck: String?) throws {
        if uiCheck != nil && checkData == nil { throw UICheckFailure.notIsolated }
    }
    /// The reader's place survived: the same line's time, and the same offset from it to within a point.
    static func anchorKept(before: ViewportAnchor?, after: ViewportAnchor?) -> Bool {
        guard let before, let after else { return false }
        return before.timeMs == after.timeMs && abs(before.offset - after.offset) < 1
    }
    /// Note R21: the start of the check's sample notes, a day of the clock's year, so the start they show never has a year
    /// and the plain-words rule reads it the same in every year.
    static func sampleStart(now: Date, calendar: Calendar) -> String {
        String(format: "%04d-11-06 10:00", startYear(now: now, calendar: calendar))
    }
    /// `text` is on screen: a node's label or value holds it, alone or combined with its row's other texts.
    static func shows(_ nodes: [AccessibilityNode], _ text: String) -> Bool {
        nodes.contains { $0.label.contains(text) || $0.value.contains(text) }
    }
    /// Writes one of the check's diagnostic files. A write that fails is reported by its fixed code, and the check's
    /// own result, pass or fail, stays as it is.
    @discardableResult static func writeDiagnostic(_ data: Data, to url: URL,
                                                   failed: (String) -> Void = { appLog.error("\($0, privacy: .public)") }) -> Bool {
        do { try data.write(to: url); return true } catch { failed("ui-check-artifact-write"); return false }
    }
    /// The texts of `node` the plain-words rule reads: none of one marked external (`external.`), an answer's text, a
    /// field's value or an engine's message, which are not Delia's own words.
    static func ownTexts(_ node: AccessibilityNode) -> [String] {
        node.identifier.hasPrefix("external.") ? [] : [node.label, node.value]
    }
    /// Why a visible text is not plain (docs/development/strings.md, Plain words on the Mac): a technical word or
    /// word start, a code, or a second sentence. Empty when it is plain.
    static func problems(_ text: String, _ plain: PlainWords) -> [String] {
        func found(_ pattern: String, _ options: NSRegularExpression.Options = [.caseInsensitive]) -> [String] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [pattern] }
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
        }
        var all = plain.words.flatMap { found("(?<!\\w)" + NSRegularExpression.escapedPattern(for: $0) + "(?!\\w)") }
        all += plain.stems.flatMap { found("(?<!\\w)" + NSRegularExpression.escapedPattern(for: $0)) }
        all += found("(?<![\\w{}])" + plain.code + "(?!\\w)", [])
        if !found("[.!?…]\\s+\\S", []).isEmpty { all.append("two sentences") }
        return all
    }
}
