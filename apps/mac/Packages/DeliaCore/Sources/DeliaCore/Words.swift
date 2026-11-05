// A model's tokens as words with their times on the recording's timeline (docs/specs/speech.md R5).

/// A word with its start and end in seconds on the recording's timeline.
public struct TimedWord: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// R5: tokens (" Ne", " vous", " dem", "ande", "z") and their times in the chunk as words placed at the chunk's
/// `offset`, in seconds. `length` is the chunk's real length in seconds, before any padding: every token's time is
/// clamped to it, so no word starts or ends after the audio does. A token that starts with a space or `▁` starts
/// a word; a missing time counts as 0. The last word ends at most `lastWord` seconds after its last token
/// (`lastWordSeconds` of `shared/config/speech.json`).
public func wordsFromTokens(_ tokens: [String], times: [Double], offset: Double, length: Double, lastWord: Double) -> [TimedWord] {
    var words: [TimedWord] = []
    var lastPiece = offset
    for (i, token) in tokens.enumerated() {
        // A token the model placed in the padding is clamped to the real audio's end.
        let at = offset + min(max(i < times.count ? times[i] : 0, 0), length)
        // Scalars, not characters, as the Rust trims chars: a combining mark after the marker stays in the piece.
        let piece = String(String.UnicodeScalarView(token.unicodeScalars.drop { $0 == " " || $0 == "▁" }))
        if !words.isEmpty, piece.unicodeScalars.count == token.unicodeScalars.count {
            words[words.count - 1].text += piece
        } else {
            // A bare space starts a word too: the pieces after it are that word, not the end of the one before.
            words.append(TimedWord(text: piece, start: at, end: at))
        }
        if !piece.isEmpty {
            lastPiece = at
        }
    }
    words.removeAll { $0.text.isEmpty }
    // Each word ends at the next retained word, not at an empty word that was dropped.
    for i in words.indices.dropLast() {
        words[i].end = max(words[i + 1].start, words[i].start)
    }
    if !words.isEmpty {
        let last = words.count - 1
        words[last].end = max(min(lastPiece + lastWord, offset + length), words[last].start)
    }
    return words
}
