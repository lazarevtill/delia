// How a transcript is compared with its reference: normalized words and the word error count
// (docs/specs/speech.md R7).

/// Lowercase, `ё` as `е`, every character that is not a letter or a digit as a space, split on whitespace.
public func normalizedWords(_ s: String) -> [String] {
    var words: [String] = []
    var word = ""
    for scalar in s.lowercased().unicodeScalars {
        let p = scalar.properties
        if scalar == "ё" {
            word.unicodeScalars.append("е")
        } else if p.isAlphabetic || p.numericType != nil {
            word.unicodeScalars.append(scalar)
        } else if !word.isEmpty {
            words.append(word)
            word = ""
        }
    }
    if !word.isEmpty {
        words.append(word)
    }
    return words
}

/// The word-level Levenshtein distance: the fewest substitutions, deletions and insertions that turn `reference`
/// into `hypothesis`.
public func wordDistance(_ reference: [String], _ hypothesis: [String]) -> Int {
    // One row of the edit table: row[j] is the distance between the reference so far and hypothesis[..<j].
    var row = Array(0...hypothesis.count)
    for (i, r) in reference.enumerated() {
        var diagonal = row[0]
        row[0] = i + 1
        for (j, h) in hypothesis.enumerated() {
            // Scalar by scalar, as the Rust compares bytes: "é" and "e\u{301}" are two words.
            let substitution = diagonal + (r.unicodeScalars.elementsEqual(h.unicodeScalars) ? 0 : 1)
            diagonal = row[j + 1]
            row[j + 1] = min(substitution, row[j] + 1, diagonal + 1)
        }
    }
    return row[hypothesis.count]
}
