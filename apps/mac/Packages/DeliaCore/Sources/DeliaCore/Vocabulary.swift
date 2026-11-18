// Spec: docs/specs/vocabulary.md
// The user's vocabulary: its rows as Settings saves them (R1) and a transcript line written by them (R2). It works on
// Unicode scalars, as the Windows rule works on `char`s.

/// R1: a word or phrase as the transcript hears it, and as the user writes it.
public struct VocabularyEntry: Codable, Sendable, Equatable {
    public var heard: String
    public var written: String
    public init(heard: String, written: String) { self.heard = heard; self.written = written }
}

/// R1: `shared/config/vocabulary.json`.
public struct VocabularyLimits: Codable, Sendable, Equatable {
    public let maxEntries: Int
    public let maxChars: Int
    public init(maxEntries: Int, maxChars: Int) { self.maxEntries = maxEntries; self.maxChars = maxChars }
}

/// R1: why the rows the user saves are refused; the raw value is the fixture's code.
public enum VocabularyError: String, Error, Sendable { case blank, long, twice, full }

/// R1: the rows as typed, each trimmed and its heard words apart by one space; refused when there are more than
/// `maxEntries`, or a row is blank on either side, longer than `maxChars`, or heard as another row is, caselessly as R2
/// compares.
public func vocabularyChecked(_ entries: [VocabularyEntry], limits: VocabularyLimits) throws(VocabularyError) -> [VocabularyEntry] {
    guard entries.count <= limits.maxEntries else { throw .full }
    var heard = Set<[Unicode.Scalar]>(), kept: [VocabularyEntry] = []
    for entry in entries {
        let said = words(entry.heard).map { String(String.UnicodeScalarView($0)) }.joined(separator: " ")
        let scalars = Array(entry.written.unicodeScalars)
        let start = scalars.firstIndex { !$0.properties.isWhitespace } ?? scalars.endIndex
        let end = scalars.lastIndex { !$0.properties.isWhitespace }.map { $0 + 1 } ?? start
        let written = String(String.UnicodeScalarView(scalars[start..<max(start, end)]))
        guard !said.isEmpty, !written.isEmpty else { throw .blank }
        guard said.unicodeScalars.count <= limits.maxChars, written.unicodeScalars.count <= limits.maxChars else { throw .long }
        guard heard.insert(said.unicodeScalars.flatMap(fold)).inserted else { throw .twice }
        kept.append(VocabularyEntry(heard: said, written: written))
    }
    return kept
}

/// R2: `text` with each whole, caseless occurrence of a row's heard words, its words apart by any white space in the
/// text, written as the row writes them: one pass left to right, the first row in the user's order that matches at a
/// place taking it, and what a row wrote never matched again.
public func vocabularyReplaced(_ text: String, entries: [VocabularyEntry]) -> String {
    let rows = entries.map { (words: words($0.heard).map { $0.flatMap(fold) }, written: $0.written) }.filter { !$0.words.isEmpty }
    guard !rows.isEmpty else { return text }
    let chars = Array(text.unicodeScalars), folded = chars.map(fold)
    var out = String.UnicodeScalarView(), at = 0, copied = 0
    while at < chars.count {
        let startsWord = at == 0 || !wordCharacter(chars[at - 1])
        let found = !startsWord ? nil : rows.lazy.compactMap { row -> (Int, String)? in
            guard let end = matched(chars, folded, at, row.words), end == chars.count || !wordCharacter(chars[end]) else { return nil }
            return (end, row.written)
        }.first
        guard let (end, written) = found else { at += 1; continue }
        out.append(contentsOf: chars[copied..<at]); out.append(contentsOf: written.unicodeScalars)
        copied = end; at = end
    }
    out.append(contentsOf: chars[copied...])
    return String(out)
}

/// The words of `text`, apart by any white space.
private func words(_ text: String) -> [[Unicode.Scalar]] {
    text.unicodeScalars.split(whereSeparator: \.properties.isWhitespace).map(Array.init)
}

/// A character as the match compares it: in lower case, Greek's final sigma as any other.
private func fold(_ c: Unicode.Scalar) -> [Unicode.Scalar] {
    c.properties.lowercaseMapping.unicodeScalars.map { $0 == "ς" ? "σ" : $0 }
}

/// A letter or a digit, as Rust's `char::is_alphanumeric` is.
private func wordCharacter(_ c: Unicode.Scalar) -> Bool {
    c.properties.isAlphabetic || [.decimalNumber, .letterNumber, .otherNumber].contains(c.properties.generalCategory)
}

/// The index in `chars` just past `words` matched from `at`, caselessly, any white space between two words.
private func matched(_ chars: [Unicode.Scalar], _ folded: [[Unicode.Scalar]], _ at: Int, _ words: [[Unicode.Scalar]]) -> Int? {
    var i = at
    for (n, word) in words.enumerated() {
        if n > 0 {
            let before = i
            while i < chars.count, chars[i].properties.isWhitespace { i += 1 }
            guard i > before else { return nil }
        }
        var w = 0
        while w < word.count {
            // One character may fold to several, as `İ` does: the word goes on past all of them.
            guard i < chars.count else { return nil }
            for c in folded[i] {
                guard w < word.count, word[w] == c else { return nil }
                w += 1
            }
            i += 1
        }
    }
    return i
}
