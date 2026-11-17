// Spec: docs/specs/fillers.md
// Filler words taken out of a transcript line as it is shown and exported (R1): the line's words, without the ones on
// the list, with their sentence's end and its first capital kept. It works on Unicode scalars, as the Windows rule
// works on `char`s.

/// `shared/config/fillers.json`.
public struct FillerWords: Codable, Sendable, Equatable {
    public var words: [String]
    public init(words: [String]) { self.words = words }
}

/// R1: `text` without the words of `fillers` (lower case), each a word between white space once its punctuation at either
/// end is set apart; the words left are joined by single spaces, and a line with no filler stays as it is. A filler's
/// `.`, `!`, `?` or `…` goes to the word before it, in place of a comma, colon or semicolon there, and so does its
/// punctuation from its first closing quote or bracket on; a filler that opened the line gives its capital to the first
/// word left, and its opening punctuation, as a quote or a bracket, to the next word left; a pair around the filler alone
/// goes with it.
public func withoutFillers(_ text: String, fillers: [String]) -> String {
    var kept: [[Unicode.Scalar]] = [], capital = false, any = false
    // A filler's opening punctuation, as a quote or a bracket, goes to the next word left.
    var opening: [Unicode.Scalar] = []
    for slice in text.unicodeScalars.split(whereSeparator: \.properties.isWhitespace) {
        let word = Array(slice)
        guard let core = filler(word, fillers) else {
            let next = opening + word
            opening = []
            kept.append(capital && kept.isEmpty ? capitalized(next) : next)
            capital = false
            continue
        }
        any = true
        if kept.isEmpty, word[core.lowerBound].properties.isUppercase { capital = true }
        opening += word[..<core.lowerBound]
        let tail = word[core.upperBound...]
        // The tail up to its first closing quote or bracket is the filler's own; from it on, the text around it.
        let split = tail.firstIndex(where: closing.contains) ?? tail.endIndex
        var close = tail[split...]
        // A pair around fillers alone goes with them.
        while let o = opening.last, let c = close.first, pairs[o] == c { opening.removeLast(); close = close.dropFirst() }
        let end = tail[..<split].filter(sentenceEnds.contains)
        guard var before = kept.popLast() else { continue }
        // A word that already ends its sentence, inside its closing quotes or brackets too, keeps its own end; else the end
        // goes after them, in place of a comma, colon or semicolon before them.
        let body = before.count - before.reversed().prefix(while: closing.contains).count
        if !end.isEmpty, !(body > 0 && sentenceEnds.contains(before[body - 1])) {
            before = withoutPause(Array(before[..<body])) + before[body...] + end
        }
        // A comma never comes before a closing bracket; a closing quote keeps the one before it.
        if let c = close.first, [")", "]", "}"].contains(c) { before = withoutPause(before) }
        kept.append(before + close)
    }
    guard any else { return text }
    return kept.map { String(String.UnicodeScalarView($0)) }.joined(separator: " ")
}

/// R1: whether `withoutFillers` leaves the line empty: it is empty, or it has words and every one is a filler; white space
/// alone stays as it is. It checks the words only up to the first other one, so a long transcript is sifted cheaply.
public func onlyFillers(_ text: String, fillers: [String]) -> Bool {
    let words = text.unicodeScalars.split(whereSeparator: \.properties.isWhitespace)
    return text.isEmpty || !words.isEmpty && words.allSatisfy { filler(Array($0), fillers) != nil }
}

/// The range of the word's letters and digits when they are one of `fillers` in lower case, nil for any other word. A word
/// in capitals of two letters or more is an abbreviation, as "ER", never a filler.
private func filler(_ word: [Unicode.Scalar], _ fillers: [String]) -> Range<Int>? {
    guard let first = word.firstIndex(where: isAlphanumeric), let last = word.lastIndex(where: isAlphanumeric) else { return nil }
    let core = word[first...last]
    if core.count > 1, core.allSatisfy({ !$0.properties.isLowercase }) { return nil }
    return fillers.contains(String(String.UnicodeScalarView(core)).lowercased()) ? first..<last + 1 : nil
}

/// The closing quotes and brackets.
private let closing: Set<Unicode.Scalar> = [")", "]", "}", "\"", "'", "»", "”", "’"]
/// The closing quote or bracket of an opening one.
private let pairs: [Unicode.Scalar: Unicode.Scalar] = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'", "«": "»", "“": "”", "‘": "’"]
private let sentenceEnds: Set<Unicode.Scalar> = [".", "!", "?", "…"]

/// The word without the commas, colons and semicolons at its end.
private func withoutPause(_ word: [Unicode.Scalar]) -> [Unicode.Scalar] {
    Array(word[..<(word.lastIndex { ![",", ";", ":"].contains($0) }.map { $0 + 1 } ?? 0)])
}

/// The word with its first letter in capitals.
private func capitalized(_ word: [Unicode.Scalar]) -> [Unicode.Scalar] {
    guard let at = word.firstIndex(where: \.properties.isAlphabetic) else { return word }
    return Array(word[..<at]) + Array(String(word[at]).uppercased().unicodeScalars) + word[(at + 1)...]
}
