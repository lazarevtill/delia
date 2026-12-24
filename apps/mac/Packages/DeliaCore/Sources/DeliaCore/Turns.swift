// Spec: docs/specs/note.md
// The transcript as it reads (R28): each speaker's lines in a row as one turn, in paragraphs.

/// What a line starts: its speaker's turn, a paragraph of that turn, or nothing, as it goes on with the line before.
public enum LineStart: Sendable, Equatable { case turn, paragraph, none }

/// R28: what each of `lines` starts. A paragraph ends with the line that ends a sentence once it has `paragraphChars`
/// characters, counted as Windows counts them, so a sentence the transcription cut into two lines reads on.
public func lineStarts(_ lines: [NoteLine], paragraphChars: Int) -> [LineStart] {
    var starts: [LineStart] = [], length = 0
    for (i, line) in lines.enumerated() {
        if i == 0 || lines[i - 1].speaker != line.speaker {
            starts.append(.turn); length = 0
        } else if length >= paragraphChars, endsSentence(lines[i - 1].text) {
            starts.append(.paragraph); length = 0
        } else { starts.append(.none) }
        length += line.text.utf16.count
    }
    return starts
}
/// A sentence's end, also inside a quote or a bracket.
private func endsSentence(_ text: String) -> Bool {
    let closers = "\"'”’»)]".unicodeScalars
    return whiteSpaceTrimmed(text).unicodeScalars.reversed().first { !closers.contains($0) }.map { ".!?…".unicodeScalars.contains($0) } ?? false
}
