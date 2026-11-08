// Auto's language decision from the words already decoded (docs/specs/recording.md R29). Decoding is the
// caller's job; on the Mac the result labels the note and never switches engines.

/// Whether the words span `detectSeconds`, from the first word's start to the last word's end: enough to decide.
public func heardEnough(_ words: [TimedWord], detectSeconds: Double) -> Bool {
    guard let first = words.first, let last = words.last else { return false }
    return last.end - first.start >= detectSeconds
}
/// Whether at least `cyrillicShare` of the letters of the words starting within `detectSeconds` of the first word
/// are Cyrillic (U+0400 to U+04FF). A quiet start does not use up the window; no letters is not Russian.
public func soundsRussian(_ words: [TimedWord], detectSeconds: Double, cyrillicShare: Double) -> Bool {
    guard let first = words.first else { return false }
    var letters = 0, cyrillic = 0
    for word in words where word.start < first.start + detectSeconds {
        for scalar in word.text.unicodeScalars where scalar.properties.isAlphabetic {
            letters += 1
            if (0x400...0x4ff).contains(scalar.value) { cyrillic += 1 }
        }
    }
    return letters > 0 && Double(cyrillic) / Double(letters) >= cyrillicShare
}
/// This labels only the supported Russian-vs-unspecified decision; it never calls non-Cyrillic text English.
public enum DetectedLanguage: String, Codable, Sendable { case ru, und }
/// The microphone decides when it has a word starting in the recording's first `detectSeconds`, or when the
/// computer's sound has no words; otherwise the computer's sound does.
public func autoLabel(microphone: [TimedWord], system: [TimedWord], detectSeconds: Double, cyrillicShare: Double) -> DetectedLanguage {
    let chosen = microphone.contains(where: { $0.start < detectSeconds }) || system.isEmpty ? microphone : system
    return soundsRussian(chosen, detectSeconds: detectSeconds, cyrillicShare: cyrillicShare) ? .ru : .und
}
