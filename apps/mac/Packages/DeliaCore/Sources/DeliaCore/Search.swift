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

/// Whole-string lowercase without locale rules, also used to compare people's names. Preserve final
/// sigma and any text after a NUL, where String.lowercased(with: nil) can stop short on the Mac.
func lowercasedText(_ text: String) -> String {
    isASCII(text) ? text.lowercased() : lowercasedUnicode(text)
}

// No context-sensitive case conversion or ё replacement on ASCII transcripts.
private func isASCII(_ text: String) -> Bool {
    var source = text
    return source.withUTF8 { $0.reduce(UInt8(0), |) < 128 }
}

private func hasByte(_ byte: Int32, in text: String) -> Bool {
    var source = text
    return source.withUTF8 { bytes in
        guard let base = bytes.baseAddress else { return false }
        return memchr(base, byte, bytes.count) != nil
    }
}

private func lowercasedUnicode(_ text: String) -> String {
    hasByte(0, in: text) ? (text as NSString).lowercased : text.lowercased(with: nil)
}

public enum Search {
    /// A note's lines as written, in one string joined by line breaks, with each run of lines' field: one copy, far smaller
    /// than a string per line, folded again at each search. A line break inside a line is read as a space.
    public struct Text: Sendable {
        let joined: String
        // One scan per loaded note, even when the next keystroke searches the same text.
        fileprivate let ascii: Bool
        let runs: [(field: String, count: Int)]
        public init(_ lines: [SearchLine]) {
            self.init(lines, transcript: [], speakers: [])
        }

        /// Append the saved transcript directly so even a long call needs no array of formatted lines.
        public init(note: StoredNote, summary: String?) {
            self.init(Search.head(note, summary: summary), transcript: note.body.lines, speakers: note.body.speakers)
        }

        private init(_ lines: [SearchLine], transcript: [NoteLine], speakers: [NoteSpeaker]) {
            func oneLine(_ original: String) -> String {
                // Only LF separates fields. Embedded LF is a space, even next to a combining mark.
                guard hasByte(10, in: original) else { return original }
                return String(decoding: original.utf8.map { $0 == 10 ? 32 : $0 }, as: UTF8.self)
            }
            func prefix(_ name: String) -> String { "\n" + oneLine(name) + ": " }
            let names = Dictionary(speakers.map { ($0.id, prefix($0.name)) }, uniquingKeysWith: { first, _ in first })
            let headSize = lines.reduce(0) { $0 + $1.text.utf8.count + 1 }
            var text = ""
            // Include the speaker prefixes so the cache never needs to double a nearly full buffer.
            text.reserveCapacity(transcript.reduce(headSize) { total, line in
                total + (names[line.speaker]?.utf8.count ?? line.speaker.utf8.count + 3) + line.text.utf8.count
            })
            var runs: [(field: String, count: Int)] = []
            for line in lines {
                if !runs.isEmpty { text.append("\n") }
                text += oneLine(line.text)
                if runs.last?.field == line.field { runs[runs.count - 1].count += 1 } else { runs.append((line.field, 1)) }
            }
            if !transcript.isEmpty {
                for line in transcript {
                    text += names[line.speaker] ?? prefix(line.speaker)
                    text += oneLine(line.text)
                }
                runs.append(("transcript", transcript.count))
            }
            joined = text
            ascii = isASCII(text)
            self.runs = runs
        }
        /// The text's size in UTF-8 bytes, for a cache's budget.
        public var bytes: Int { joined.utf8.count }
    }

    /// R1: text as a search compares it: in lower case, the whole text at once so a letter's case can follow its place,
    /// as Greek's final sigma does (Foundation's lowering, not the standard library's, which ignores the place), with ё
    /// read as е.
    public static func fold(_ text: String) -> String {
        fold(text, ascii: isASCII(text))
    }

    private static func fold(_ text: String, ascii: Bool) -> String {
        if ascii { return text.lowercased() }
        var folded = lowercasedUnicode(text)
        folded.makeContiguousUTF8()
        // Replace only the exact scalar. Its UTF-8 and the replacement are both two bytes.
        if let first = offset(of: "ё", in: folded) {
            var bytes = Array(folded.utf8)
            for i in first..<(bytes.count - 1) where bytes[i] == 0xd1 && bytes[i + 1] == 0x91 {
                bytes[i] = 0xd0
                bytes[i + 1] = 0xb5
            }
            folded = String(decoding: bytes, as: UTF8.self)
        }
        return folded
    }

    /// R1: the query's words, split at white space, as `fold` gives them.
    public static func words(_ query: String) -> [String] {
        query.unicodeScalars.split { $0.properties.isWhitespace }.map { fold(String($0)) }
    }

    /// R1: the title, My notes and the saved summary always precede the transcript.
    private static func head(_ note: StoredNote, summary: String?) -> [SearchLine] {
        var lines = [SearchLine("title", note.header.title)]
        // Rust str::lines separates at LF or CRLF. Keep interior empty lines and a final lone CR.
        func append(_ field: String, _ value: String) {
            let bytes = value.utf8
            for line in bytes.split(separator: 10, omittingEmptySubsequences: false) where line.startIndex != bytes.endIndex {
                let content = line.endIndex != bytes.endIndex && line.last == 13 ? line.dropLast() : line
                lines.append(SearchLine(field, String(decoding: content, as: UTF8.self)))
            }
        }
        append("myNotes", note.body.myNotes)
        if let summary { append("summary", summary) }
        return lines
    }

    /// R1: the call's snippets when every word is in its text, else nil: the first `perCall` lines that hold a word, in
    /// the order of its lines, each trimmed and cut to `maxChars` characters around its first word. The text is folded
    /// whole, which is each line folded and joined, since a line break ends a letter's place as a line's end does.
    public static func found(_ text: Text, words: [String], maxChars: Int, perCall: Int) -> [SearchLine]? {
        guard !words.isEmpty else { return [] }
        var folded = fold(text.joined, ascii: text.ascii), original = text.joined
        var hits: [Int] = []
        for word in words {
            guard let hit = offset(of: word, in: folded) else { return nil }
            hits.append(hit)
        }
        guard perCall > 0, var first = hits.min() else { return [] }
        // Only make strings for lines with a hit. Folding can change a scalar's UTF-8 length, so walk
        // the two sets of line breaks together. The field runs still count the original, empty lines too.
        var snippets: [SearchLine] = []
        return original.withUTF8 { source in
            folded.withUTF8 { lower in
                var start = 0, from = 0
                for (field, count) in text.runs {
                    for _ in 0..<count {
                        let end = lower[from...].firstIndex(of: 10) ?? lower.endIndex
                        let stop = source[start...].firstIndex(of: 10) ?? source.endIndex
                        if first < end {
                            let line = String(decoding: source[start..<stop], as: UTF8.self)
                            if let cut = snippet(line, words: words, max: maxChars) { snippets.append(SearchLine(field, cut)) }
                            guard snippets.count < perCall, end < lower.endIndex else { return snippets }
                            // Only advance the words on this line. Never rescan for a word that ran out.
                            for i in hits.indices where hits[i] < end {
                                hits[i] = offset(of: words[i], in: lower, from: end + 1) ?? lower.endIndex
                            }
                            guard let next = hits.min(), next < lower.endIndex else { return snippets }
                            first = next
                        }
                        from = end + 1
                        start = stop + 1
                    }
                }
                return snippets
            }
        }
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
        let line = whiteSpaceTrimmed(line), folded = fold(line)
        guard let at = words.compactMap({ offset(of: $0, in: folded) }).min() else { return nil }
        let chars = Array(line.unicodeScalars)
        guard chars.count > max else { return line }
        // Back to the line's characters: each folds to as many bytes alone as in context, since Σ lowers to σ or ς of
        // the same length, and ё and е have the same length too.
        var end = 0
        let first = chars.firstIndex { c in
            let start = end
            end += c.isASCII ? 1 : c.properties.lowercaseMapping.utf8.count
            return start <= at && at < end
        } ?? 0
        let start = min(Swift.max(first - max / 2, 0), chars.count - max), stop = start + max
        var cut = String.UnicodeScalarView(); cut.append(contentsOf: chars[start..<stop])
        return (start > 0 ? "…" : "") + String(cut) + (stop < chars.count ? "…" : "")
    }

    /// The UTF-8 offset of `word` in `text`, compared byte for byte as Rust's `str::find`. memmem, as the standard
    /// library's generic search is about a hundred times slower over a library's text.
    static func offset(of word: String, in text: String) -> Int? {
        var text = text
        return text.withUTF8 { offset(of: word, in: $0, from: 0) }
    }

    private static func offset(of word: String, in hay: UnsafeBufferPointer<UInt8>, from: Int) -> Int? {
        var word = word
        return word.withUTF8 { needle -> Int? in
            guard let base = hay.baseAddress, let key = needle.baseAddress,
                  let hit = memmem(base + from, hay.count - from, key, needle.count) else { return nil }
            return base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
        }
    }
}
