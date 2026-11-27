// Spec: docs/specs/summary.md
// R27: an answer cleaned into a note's title, step for step as Windows' `clean_title`, counted in Unicode scalars as Windows
// counts characters; R25 on the Mac: whether an engine writes a ready note's summary by itself.

private typealias Scalars = [Unicode.Scalar]

/// R27: the title an engine's answer gives, or nil when nothing with a letter or a digit is left: the answer without a
/// thinking block, its first line with text, or the line under it when that one is a lead-in ending in a colon; control and
/// invisible marks dropped, white space as one space; quotes, Markdown marks, a list's mark, a label of `labels` and a
/// trailing mark taken off its ends; cut to `maxChars` at the last word that fits, or at the limit for one longer word.
public func cleanTitle(_ answer: String, labels: [String], maxChars: Int) -> String? {
    guard let body = unthought(Scalars(answer.unicodeScalars)) else { return nil }
    var lines = body.split(separator: "\n", omittingEmptySubsequences: false).filter { $0.contains { !white($0) } }.makeIterator()
    guard let first = lines.next() else { return nil }
    let leadIn = trimmedEnd(Scalars(first)) { white($0) || around.contains($0) }.last == ":"
    guard let line = leadIn ? lines.next() : first else { return nil }
    // Marks first, so one between two spaces leaves one space.
    let words = line.filter { white($0) || !($0.properties.generalCategory == .control || directionMark($0)) }.split(whereSeparator: white)
    var text = tidy(Scalars(words.joined(separator: [" "])), labels)
    if text.count > maxChars {
        let head = text.prefix(maxChars + 1)
        if let at = head.lastIndex(of: " "), at > 0 { text = Scalars(head[..<at]) } else { text = Scalars(text.prefix(maxChars)) }
    }
    let title = tidy(text, labels)
    return title.contains(where: alphanumeric) ? String(String.UnicodeScalarView(title)) : nil
}

/// R25 on the Mac: whether an engine writes a ready note's summary by itself. Turned off, never; turned on, while the engine's
/// saved address is at `host`, the host it was turned on for; with no entry, or one turned on for another host, only an engine
/// on this Mac (`writesOnThisMac`, or Apple's model). Hosts are compared scalar by scalar.
public func autoOn(onThisMac: Bool, host: String?, chosen: (host: String?, on: Bool)?) -> Bool {
    guard let chosen else { return onThisMac }
    guard chosen.on else { return false }
    if let saved = chosen.host, let host, saved.unicodeScalars.elementsEqual(host.unicodeScalars) { return true }
    return onThisMac
}

/// R27: the quotes and Markdown marks taken from around a title.
private let around: Set<Unicode.Scalar> = ["\"", "'", "`", "*", "_", "«", "»", "“", "”", "„", "‘", "’"]

private func white(_ c: Unicode.Scalar) -> Bool { c.properties.isWhitespace }

/// A letter or a number, as Rust's `char::is_alphanumeric`.
private func alphanumeric(_ c: Unicode.Scalar) -> Bool {
    c.properties.isAlphabetic || [.decimalNumber, .letterNumber, .otherNumber].contains(c.properties.generalCategory)
}

/// R27: a mark that shows nothing or changes the direction text is shown in.
private func directionMark(_ c: Unicode.Scalar) -> Bool {
    switch c.value {
    case 0xAD, 0x61C, 0x180E, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF: true
    default: false
    }
}

/// R27: the answer without a reasoning model's thinking: a `<think>` or `<thinking>` block at its start, in any case,
/// nothing left when it is never closed, or everything after the first closing tag.
private func unthought(_ answer: Scalars) -> ArraySlice<Unicode.Scalar>? {
    let lower = answer.map { ("A"..."Z").contains($0) ? Unicode.Scalar($0.value + 32)! : $0 }
    let start = lower.drop(while: white)
    let opened = ["<think>", "<thinking>"].contains { start.starts(with: $0.unicodeScalars) }
    let closed = ["</think>", "</thinking>"].compactMap { lower.firstRange(of: Scalars($0.unicodeScalars))?.upperBound }.min()
    if let closed { return answer[closed...] }
    return opened ? nil : answer[...]
}

/// R27: `text` without a list's or a quote's mark at its start (`-`, `+`, `>`, or a number and `.` or `)`) when white space
/// follows it, so "2027 budget" stays.
private func unlisted(_ text: Scalars) -> Scalars {
    let mark: Int
    if let first = text.first, ["-", "+", ">"].contains(first) {
        mark = 1
    } else {
        let digits = text.prefix { ("0"..."9").contains($0) }.count
        guard digits > 0, digits < text.count, [".", ")"].contains(text[digits]) else { return text }
        mark = digits + 1
    }
    return mark < text.count && white(text[mark]) ? Scalars(text[mark...]) : text
}

private func trimmedEnd(_ text: Scalars, _ drop: (Unicode.Scalar) -> Bool) -> Scalars {
    var end = text.endIndex
    while end > 0, drop(text[end - 1]) { end -= 1 }
    return Scalars(text[..<end])
}

private func trimmed(_ text: some Collection<Unicode.Scalar>, _ drop: (Unicode.Scalar) -> Bool) -> Scalars {
    trimmedEnd(Scalars(text.drop(while: drop)), drop)
}

/// R27: `text` without what `cleanTitle` takes off its ends, again until nothing changes.
private func tidy(_ text: Scalars, _ labels: [String]) -> Scalars {
    let end: Set<Unicode.Scalar> = [".", ",", ";", ":", "!", "?", "…"], isAround = { white($0) || around.contains($0) }
    var text = text
    while true {
        var next = Scalars(unlisted(trimmed(text, isAround)).drop { $0 == "#" })
        if let colon = next.firstIndex(of: ":") {
            let head = String(String.UnicodeScalarView(trimmed(next[..<colon], isAround))).lowercased()
            if labels.contains(where: { $0.unicodeScalars.elementsEqual(head.unicodeScalars) }) { next = Scalars(next[(colon + 1)...]) }
        }
        next = trimmedEnd(next) { white($0) || end.contains($0) }
        if next == text { return text }
        text = next
    }
}
