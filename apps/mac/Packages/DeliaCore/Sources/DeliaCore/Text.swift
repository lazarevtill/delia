// How a transcript is compared with its reference: normalized words and the word error count (docs/specs/speech.md R7), and
// how words of a script without spaces are joined (R5).

/// Whether `c` is a character of Chinese or Japanese writing, which puts no spaces between words. Hangul does.
func isCJK(_ c: Unicode.Scalar) -> Bool {
    switch c.value {
    case 0x3040...0x30ff, 0x3400...0x4dbf, 0x4e00...0x9fff, 0xf900...0xfaff, 0x20000...0x323af: true
    default: false
    }
}

/// A letter or a digit of any script, as Rust's `is_alphanumeric` tells them.
func isWordCharacter(_ c: Unicode.Scalar) -> Bool { c.properties.isAlphabetic || c.properties.numericType != nil }

/// R5: `word` put after `text`: with a space, but for Chinese characters, or one and a digit, and after their own wide
/// punctuation, which are written with none.
public func pushWord(_ text: inout String, _ word: String) {
    if let a = text.unicodeScalars.last, let b = word.unicodeScalars.first {
        func close(_ c: Unicode.Scalar) -> Bool { isCJK(c) || ("0"..."9").contains(c) }
        let wideMark = (0x3000...0x303f).contains(a.value) || (0xff00...0xffef).contains(a.value)
        if !(wideMark || (close(a) && close(b) && (isCJK(a) || isCJK(b)))) { text += " " }
    }
    text += word
}

/// Lowercase, `ё` as `е`, every character that is not a letter or a digit as a space, split on whitespace, with each
/// Chinese or Japanese character a word of its own.
public func normalizedWords(_ s: String) -> [String] {
    var words: [String] = []
    var word = ""
    for scalar in s.lowercased().unicodeScalars {
        if scalar == "ё" {
            word.unicodeScalars.append("е")
        } else if isWordCharacter(scalar), !isCJK(scalar) {
            word.unicodeScalars.append(scalar)
        } else {
            if !word.isEmpty { words.append(word); word = "" }
            if isCJK(scalar) { words.append(String(scalar)) }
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
