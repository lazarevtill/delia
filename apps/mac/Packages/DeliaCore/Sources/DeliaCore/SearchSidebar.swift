// Spec: docs/specs/search.md
// The sidebar's order and its question rule (R3), as Windows' `rank` in `delia-core/src/search.rs` and `askPlace` in
// `ui/src/lib/search.ts`.

extension Search {
    /// R3: where the sidebar offers Ask about this: before the notes, or after them.
    public enum AskPlace: String, Sendable { case first, last }

    /// R3: the place of a note that matches among the sidebar's results: 0 when its title holds one of the words, 1 when one of
    /// its people or its collection's name does, else 2; compared as `fold` gives them, byte for byte.
    public static func rank(title: String, people: [String], collection: String?, words: [String]) -> Int {
        let holds = { (text: String) in let folded = fold(text); return words.contains { offset(of: $0, in: folded) != nil } }
        return holds(title) ? 0 : people.contains(where: holds) || collection.map(holds) == true ? 1 : 2
    }

    /// R3: where the sidebar offers Ask about this for `text`: first when its words end with `?` or `？` or start with `¿`;
    /// after the notes when only its first word, folded, is one of `questionWords`, compared by Unicode scalars as Windows
    /// compares strings, with more words after it; else nowhere. A text of nothing but these marks is no question.
    public static func askPlace(_ text: String, questionWords: [String]) -> AskPlace? {
        let words = text.split(whereSeparator: \.isWhitespace), marks: Set<Unicode.Scalar> = ["?", "？", "¿"]
        guard words.contains(where: { $0.unicodeScalars.contains { !marks.contains($0) } }) else { return nil }
        if let end = words.last?.unicodeScalars.last, end == "?" || end == "？" { return .first }
        if words.first?.unicodeScalars.first == "¿" { return .first }
        guard words.count > 1 else { return nil }
        let first = Array(fold(String(words[0])).unicodeScalars)
        return questionWords.contains { Array($0.unicodeScalars) == first } ? .last : nil
    }
}
