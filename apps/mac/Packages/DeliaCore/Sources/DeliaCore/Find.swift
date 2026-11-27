// Spec: docs/specs/note.md R26
// Find in a note's transcript (R26): where the find bar's text is in a line's shown words, as Windows' `find.ts` finds it,
// in Unicode scalar offsets.
import Foundation

public enum Find {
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
        var found: [Range<Int>] = [], bounds: [Int]?, at = 0
        while at + wanted.count <= folded.count {
            guard folded[at..<at + wanted.count].elementsEqual(wanted) else { at += 1; continue }
            // Up to the next character that folds to something, so the marks after a letter stay with it.
            let last = from[at + wanted.count - 1]
            var range = from[at]..<max(from[at + wanted.count], last + 1)
            // A whole character: the grapheme boundaries in scalars, worked out only for a line with a match.
            let edges = bounds ?? text.reduce(into: [0]) { $0.append($0.last! + $1.unicodeScalars.count) }
            bounds = edges
            range = edges.last { $0 <= range.lowerBound }!..<edges.first { $0 >= range.upperBound }!
            if range.lowerBound >= (found.last?.upperBound ?? 0) { found.append(range) }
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
