// Spec: docs/specs/note.md R26
// Find in a note's transcript (R26): where the find bar's text is in each line's shown words, which match is current, and
// the pieces a line's words are shown in, as Windows' `find.ts` finds them, in Unicode scalar offsets.
import Foundation

public enum Find {
    /// A match: in the line `line`, which starts at `startMs`, its shown words over `range`, in Unicode scalars.
    public struct Match: Sendable, Equatable {
        public let line: String, startMs: Int64, range: Range<Int>
        public init(line: String, startMs: Int64, range: Range<Int>) { self.line = line; self.startMs = startMs; self.range = range }
    }
    /// A line's match as it is shown, the current one marked apart.
    public struct Mark: Sendable, Equatable {
        public let range: Range<Int>, current: Bool
        public init(range: Range<Int>, current: Bool) { self.range = range; self.current = current }
    }
    /// A piece of a line's words: as they are, a match, or the current match.
    public struct Piece: Sendable, Equatable {
        public enum Kind: Sendable { case match, current }
        public let text: String, mark: Kind?
        public init(text: String, mark: Kind?) { self.text = text; self.mark = mark }
    }

    /// R26: the matches of `query` in `lines`, in their order, each line's `text` the words the transcript shows.
    public static func matches(_ lines: [NoteLine], _ query: String) -> [Match] {
        var folds: [Unicode.Scalar: [Unicode.Scalar]] = [:]
        let wanted = fold(whiteSpaceTrimmed(query), &folds).folded
        guard !wanted.isEmpty else { return [] }
        return lines.flatMap { line in ranges(line.text, wanted: wanted, &folds).map { Match(line: line.id, startMs: line.startMs, range: $0) } }
    }

    /// R26: the index of the current match in `found`: the one it was, by its line and place, as lines arrive or change;
    /// when that is gone, as when the final transcript replaces the live lines, the first from its line's start and place
    /// on, else the last; the first with none before; nil with no match.
    public static func current(_ found: [Match], was: Match?) -> Int? {
        guard !found.isEmpty else { return nil }
        guard let was else { return 0 }
        if let same = found.firstIndex(where: { $0.line == was.line && $0.range.lowerBound == was.range.lowerBound }) { return same }
        return found.firstIndex { $0.startMs > was.startMs || $0.startMs == was.startMs && $0.range.lowerBound >= was.range.lowerBound } ?? found.count - 1
    }

    /// R26: the match Next (1) or Previous (-1) goes to from `at` of `count`, wrapping at the ends.
    public static func step(_ at: Int, count: Int, by: Int) -> Int { (at + by + count) % count }

    /// R26: each line's matches, by line id, the one at `current` marked as current.
    public static func marks(_ found: [Match], current: Int?) -> [String: [Mark]] {
        var byLine: [String: [Mark]] = [:]
        for (i, match) in found.enumerated() { byLine[match.line, default: []].append(Mark(range: match.range, current: i == current)) }
        return byLine
    }

    /// R26: a line's words cut at its marks: the text between them as it is, each match marked, the current one apart. A mark
    /// that no longer fits the words, past their end or over the mark before it, is left out.
    public static func pieces(_ text: String, _ marks: [Mark]) -> [Piece] {
        let scalars = Array(text.unicodeScalars)
        func slice(_ range: Range<Int>) -> String { String(String.UnicodeScalarView(scalars[range])) }
        var out: [Piece] = [], at = 0
        for mark in marks where mark.range.lowerBound >= at && mark.range.upperBound <= scalars.count {
            if mark.range.lowerBound > at { out.append(Piece(text: slice(at..<mark.range.lowerBound), mark: nil)) }
            out.append(Piece(text: slice(mark.range), mark: mark.current ? .current : .match))
            at = mark.range.upperBound
        }
        if at < scalars.count || out.isEmpty { out.append(Piece(text: slice(at..<scalars.count), mark: nil)) }
        return out
    }

    /// R26: where `query`, without its leading and trailing white space, is in `text`, left to right and none overlapping,
    /// as `fold` compares them; none for a query with nothing to find. A match takes the marks after its last letter, and a
    /// whole character (grapheme) when it starts or ends inside one. Offsets are Unicode scalars of `text`.
    public static func ranges(_ text: String, _ query: String) -> [Range<Int>] {
        var folds: [Unicode.Scalar: [Unicode.Scalar]] = [:]
        return ranges(text, wanted: fold(whiteSpaceTrimmed(query), &folds).folded, &folds)
    }

    static func ranges(_ text: String, wanted: [Unicode.Scalar], _ folds: inout [Unicode.Scalar: [Unicode.Scalar]]) -> [Range<Int>] {
        guard !wanted.isEmpty else { return [] }
        let (folded, from) = fold(text, &folds)
        var found: [Range<Int>] = [], edges: [Int] = [], start = 0, end = 0, at = 0
        while at + wanted.count <= folded.count {
            guard folded[at..<at + wanted.count].elementsEqual(wanted) else { at += 1; continue }
            // Up to the next character that folds to something, so the marks after a letter stay with it.
            let last = from[at + wanted.count - 1], lower = from[at], upper = max(from[at + wanted.count], last + 1)
            // A whole character: the grapheme boundaries in scalars, worked out only for a line with a match, and walked
            // forward once, as matches only move right.
            if edges.isEmpty { edges = text.reduce(into: [0]) { $0.append($0.last! + $1.unicodeScalars.count) } }
            while start + 1 < edges.count, edges[start + 1] <= lower { start += 1 }
            end = max(end, start)
            while edges[end] < upper { end += 1 }
            if edges[start] >= (found.last?.upperBound ?? 0) { found.append(edges[start]..<edges[end]) }
            at += wanted.count
        }
        return found
    }

    /// R26: text as find compares it, each character lowered and stripped of its combining marks after its canonical
    /// decomposition, so É finds e, ñ finds n and ё finds е, as search R1 reads it, but й stays й, as R1 keeps it apart from
    /// и; `from` holds, for each folded scalar, the offset in `text` of the scalar it came from, then `text`'s count.
    /// `folds` keeps each scalar's fold once worked out: a transcript has few distinct characters.
    static func fold(_ text: String, _ folds: inout [Unicode.Scalar: [Unicode.Scalar]]) -> (folded: [Unicode.Scalar], from: [Int]) {
        let scalars = Array(text.unicodeScalars)
        var folded: [Unicode.Scalar] = [], from: [Int] = [], i = 0
        folded.reserveCapacity(scalars.count); from.reserveCapacity(scalars.count + 1)
        while i < scalars.count {
            let scalar = scalars[i]
            // A decomposed й (и and a combining breve) is й too, so the breve is not stripped from it.
            if scalar == "и" || scalar == "И", i + 1 < scalars.count, scalars[i + 1] == "\u{306}" {
                folded.append("й"); from.append(i); i += 2
                continue
            }
            let part: [Unicode.Scalar]
            if scalar.isASCII {
                part = [("A"..."Z").contains(scalar) ? Unicode.Scalar(scalar.value + 32)! : scalar]
            } else if let kept = folds[scalar] {
                part = kept
            } else {
                let lower = String(scalar).lowercased()
                part = lower.unicodeScalars.elementsEqual(["й"]) ? ["й"] : lower.decomposedStringWithCanonicalMapping.unicodeScalars.filter { !isMark($0) }
                folds[scalar] = part
            }
            folded += part
            from += repeatElement(i, count: part.count)
            i += 1
        }
        from.append(scalars.count)
        return (folded, from)
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }
}
