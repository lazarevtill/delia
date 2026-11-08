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
    /// `-DeliaUICheck` needs a validated isolated data root; without one the launch is refused.
    static func requireIsolated(checkData: String?, uiCheck: String?) throws {
        if uiCheck != nil && checkData == nil { throw UICheckFailure.notIsolated }
    }
    /// The reader's place survived: the same line's time, and the same offset from it to within a point.
    static func anchorKept(before: ViewportAnchor?, after: ViewportAnchor?) -> Bool {
        guard let before, let after else { return false }
        return before.timeMs == after.timeMs && abs(before.offset - after.offset) < 1
    }
    /// `text` is on screen: a node's label or value holds it, alone or combined with its row's other texts.
    static func shows(_ nodes: [AccessibilityNode], _ text: String) -> Bool {
        nodes.contains { $0.label.contains(text) || $0.value.contains(text) }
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
