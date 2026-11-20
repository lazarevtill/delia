// Spec: docs/specs/search.md
// Finding calls by their words and narrowing them by day (R1, R2): what a search reads, which call matches, the
// snippets it shows, and the Notes list's filters, as Windows' `delia-core/src/search.rs`.
import Foundation

/// One line a search reads, with the field it is in: `title`, `myNotes`, `summary` or `transcript` (R1).
public struct SearchLine: Sendable, Equatable {
    public let field: String, text: String
    public init(_ field: String, _ text: String) { self.field = field; self.text = text }
}

/// R2: the Notes list's filters: a person and the first and last day (`YYYY-MM-DD`), each optional.
public struct SearchFilter: Sendable, Equatable {
    public var person: String?, from: String?, to: String?
    public init(person: String? = nil, from: String? = nil, to: String? = nil) { self.person = person; self.from = from; self.to = to }
}

public enum Search {
    /// A note's lines as written, in one string joined by line breaks, with each run of lines' field: one copy, far smaller
    /// than a string per line, folded again at each search. A line break inside a line is read as a space.
    public struct Text: Sendable {
        let joined: String
        let runs: [(field: String, count: Int)]
        public init(_ lines: [SearchLine]) {
            joined = lines.map { $0.text.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n")
            var runs: [(field: String, count: Int)] = []
            for line in lines {
                if runs.last?.field == line.field { runs[runs.count - 1].count += 1 } else { runs.append((line.field, 1)) }
            }
            self.runs = runs
        }
        /// The text's size in UTF-8 bytes, for a cache's budget.
        public var bytes: Int { joined.utf8.count }
        /// The lines again, each with its field.
        var lines: [SearchLine] {
            let texts = joined.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(Substring($0)) }
            return zip(runs.flatMap { Array(repeating: $0.field, count: $0.count) }, texts).map { SearchLine($0, $1) }
        }
    }

    /// R1: text as a search compares it: in lower case, the whole text at once so a letter's case can follow its place,
    /// as Greek's final sigma does (Foundation's lowering, not the standard library's, which ignores the place), with ё
    /// read as е.
    public static func fold(_ text: String) -> String {
        var folded = text.lowercased(with: nil).replacingOccurrences(of: "ё", with: "е", options: .literal)
        folded.makeContiguousUTF8()
        return folded
    }

    /// R1: the query's words, split at white space, as `fold` gives them.
    public static func words(_ query: String) -> [String] { query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) } }

    /// R1: the lines a search reads: the title, the lines of My notes, of the note's saved `summary`, and the transcript lines
    /// read as `<speaker's name>: <text>`.
    public static func fields(_ note: StoredNote, summary: String?) -> [SearchLine] {
        var lines = [SearchLine("title", note.header.title)]
        lines += note.body.myNotes.split(whereSeparator: \.isNewline).map { SearchLine("myNotes", String($0)) }
        lines += (summary ?? "").split(whereSeparator: \.isNewline).map { SearchLine("summary", String($0)) }
        let names = Dictionary(note.body.speakers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        lines += note.body.lines.map { SearchLine("transcript", "\(names[$0.speaker] ?? $0.speaker): \($0.text)") }
        return lines
    }

    /// R1: the call's snippets when every word is in its text, else nil: the first `perCall` lines that hold a word, in
    /// the order of its lines, each trimmed and cut to `maxChars` characters around its first word. The text is folded
    /// whole, which is each line folded and joined, since a line break ends a letter's place as a line's end does.
    public static func found(_ text: Text, words: [String], maxChars: Int, perCall: Int) -> [SearchLine]? {
        let folded = fold(text.joined)
        guard words.allSatisfy({ offset(of: $0, in: folded) != nil }) else { return nil }
        var snippets: [SearchLine] = []
        for line in text.lines where snippets.count < perCall {
            if let cut = snippet(line.text, words: words, max: maxChars) { snippets.append(SearchLine(line.field, cut)) }
        }
        return snippets
    }

    /// R2: whether a call that started at `startLocal` (`YYYY-MM-DD HH:MM`) with `people` passes the filter: its day is
    /// within `from` and `to`, both included, and one of its people is the person, compared as `personKey` gives them.
    public static func passes(startLocal: String, people: [String], filter: SearchFilter) -> Bool {
        let day = String(startLocal.prefix(10))
        return filter.from.map { day >= $0 } ?? true && filter.to.map { day <= $0 } ?? true
            && filter.person.map { person in let key = personKey(person); return people.contains { personKey($0) == key } } ?? true
    }
    /// R2: a person as the filter compares one, as Windows does: trimmed of Unicode white space (`whiteSpaceTrimmed`, as Rust's
    /// `trim`), folded, and then byte for byte, never by Swift's string equality, which holds a composed and a decomposed
    /// accent equal.
    public static func personKey(_ name: String) -> [UInt8] { Array(fold(whiteSpaceTrimmed(name)).utf8) }

    /// R1: the line, trimmed, when it holds a word, cut to `max` characters around its first word that matches. A
    /// character is a Unicode scalar, as Rust's `char`, so the cut is the one Windows makes.
    private static func snippet(_ line: String, words: [String], max: Int) -> String? {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines), folded = fold(line)
        guard let at = words.compactMap({ offset(of: $0, in: folded) }).min() else { return nil }
        let chars = Array(line.unicodeScalars)
        guard chars.count > max else { return line }
        // Back to the line's characters: each folds to as many bytes alone as in context, since Σ lowers to σ or ς of
        // the same length, and ё and е have the same length too.
        var end = 0
        let first = chars.firstIndex { c in
            let start = end; end += fold(String(c)).utf8.count
            return start <= at && at < end
        } ?? 0
        let start = min(Swift.max(first - max / 2, 0), chars.count - max), stop = start + max
        var cut = String.UnicodeScalarView(); cut.append(contentsOf: chars[start..<stop])
        return (start > 0 ? "…" : "") + String(cut) + (stop < chars.count ? "…" : "")
    }

    /// The UTF-8 offset of `word` in `text`, compared byte for byte as Rust's `str::find`. memmem, as the standard
    /// library's generic search is about a hundred times slower over a library's text.
    static func offset(of word: String, in text: String) -> Int? {
        var text = text, word = word
        text.makeContiguousUTF8(); word.makeContiguousUTF8()
        return text.utf8.withContiguousStorageIfAvailable { hay in
            word.utf8.withContiguousStorageIfAvailable { needle -> Int? in
                guard let base = hay.baseAddress, let key = needle.baseAddress,
                      let hit = memmem(base, hay.count, key, needle.count) else { return nil }
                return base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            } ?? nil
        } ?? nil
    }
}
