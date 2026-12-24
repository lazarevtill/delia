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

/// The token the model gives for a sound it has no letters for.
private let unknownToken = "<unk>"

/// R5: tokens (" Ne", " vous", " dem", "ande", "z") and their times in the chunk as words placed at the chunk's
/// `offset`, in seconds. `length` is the chunk's real length in seconds, before any padding: every token's time is
/// clamped to it, so no word starts or ends after the audio does. A token that starts with a space or `▁` starts
/// a word; a missing time counts as 0. A word ends at the next one's start, and at most `lastWord` seconds after its
/// own last token (`lastWordSeconds` of `shared/config/speech.json`), so a pause after it is none of it. The model's
/// mark for a sound it has no letters for is no text. Each Chinese or Japanese character is a word, and so is what
/// follows one but punctuation, as their writing has no spaces to tell words by.
public func wordsFromTokens(_ tokens: [String], times: [Double], offset: Double, length: Double, lastWord: Double) -> [TimedWord] {
    // Each word with its last token's time.
    var words: [(word: TimedWord, last: Double)] = []
    for (i, token) in tokens.enumerated() {
        // A token the model placed in the padding is clamped to the real audio's end.
        let at = offset + min(max(i < times.count ? times[i] : 0, 0), length)
        // Scalars, not characters, as the Rust trims chars: a combining mark after the marker stays in the piece.
        let piece = String(String.UnicodeScalarView(token.unicodeScalars.drop { $0 == " " || $0 == "▁" }))
        let text = piece == unknownToken ? "" : piece
        if let word = words.last?.word.text, piece.unicodeScalars.count == token.unicodeScalars.count, !partsWords(word, piece) {
            words[words.count - 1].word.text += text
            if !text.isEmpty { words[words.count - 1].last = at }
        } else {
            // A bare space starts a word too: the pieces after it are that word, not the end of the one before.
            words.append((TimedWord(text: text, start: at, end: at), at))
        }
    }
    words.removeAll { $0.word.text.isEmpty }
    // Each word ends at the next retained word, not at an empty word that was dropped.
    var next = offset + length
    for i in words.indices.reversed() {
        words[i].word.end = max(min(words[i].last + lastWord, next), words[i].word.start)
        next = words[i].word.start
    }
    return words.map(\.word)
}

/// Whether `piece`, with no space before it, starts a word after `word`.
private func partsWords(_ word: String, _ piece: String) -> Bool {
    guard let first = piece.unicodeScalars.first else { return false }
    return isCJK(first) || (word.unicodeScalars.last.map(isCJK) == true && isWordCharacter(first))
}
