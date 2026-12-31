// Spec: docs/specs/summary.md
// What an answer's text means to the note page: the safe Markdown subset it is shown from (R16), its task boxes and the
// tick that rewrites one (R18), its transcript times (R22), the follow-up email as a mail draft (R21), and the names a
// speakers answer suggests (R23). Whitespace is JavaScript's `\s`, as Windows' page reads it, and the lines end at `\r\n`,
// `\n` or `\r`.

import Foundation

/// R16: a run of text in a block: plain, bold, emphasis or code, and, outside code, a transcript time (R22).
public struct SummaryRun: Sendable, Equatable {
    public struct Style: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let plain: Style = []
        public static let bold = Style(rawValue: 1)
        public static let emphasis = Style(rawValue: 2)
        public static let code = Style(rawValue: 4)
    }
    public var text: String
    public var style: Style
    /// R22: the time this run shows, `text` being its `m:ss` or `h:mm:ss`; nil for text.
    public var ms: Int64?
    /// R22 Mac: a time that shares its parentheses with other words, which stay text around it; a time alone in them took
    /// them with it.
    public var listed: Bool
    /// Ask R8: the source this run is, `text` being its call's number; nil for text.
    public var source: AskSource?
    public init(_ text: String, style: Style = .plain, ms: Int64? = nil, listed: Bool = false, source: AskSource? = nil) {
        self.text = text; self.style = style; self.ms = ms; self.listed = listed; self.source = source
    }
}

/// R16: a list item; `task` is its number among the answer's tasks, from 0, nil for an item with no box.
public struct SummaryItem: Sendable, Equatable {
    public var runs: [SummaryRun], task: Int?, ticked: Bool
    public init(runs: [SummaryRun], task: Int? = nil, ticked: Bool = false) { self.runs = runs; self.task = task; self.ticked = ticked }
}

/// R16: one block of an answer: a heading (deeper ones shown as the third level), a paragraph, or a list.
public enum SummaryBlock: Sendable, Equatable {
    case heading(level: Int, runs: [SummaryRun])
    case paragraph([SummaryRun])
    case list(ordered: Bool, items: [SummaryItem])
}

/// R16: the blocks of `text`. A tag, a link and an image stay text: nothing in an answer opens or runs by itself. Ask R8: with
/// `sources`, the number of calls an answer across calls was asked with, each mark of one of them is a source.
public func summaryBlocks(_ text: String, sources: Int? = nil) -> [SummaryBlock] {
    var out: [SummaryBlock] = [], paragraph: [String] = [], tasks = 0
    // A list is gathered here and added once it ends, so a long one costs no more than its lines.
    var list: (ordered: Bool, items: [SummaryItem])?
    func endList() { if let ended = list { out.append(.list(ordered: ended.ordered, items: ended.items)); list = nil } }
    func flush() { if !paragraph.isEmpty { out.append(.paragraph(runs(paragraph.joined(separator: " "), sources))); paragraph = [] } }
    for line in answerLines(text) {
        switch classified(line) {
        case .blank: flush() // a list goes on past a blank line
        case .heading(let level, let words): flush(); endList(); out.append(.heading(level: min(level, 3), runs: runs(withoutClosingHashes(words), sources)))
        case .text(let words):
            if paragraph.isEmpty { endList() } // a paragraph after a list ends it
            paragraph.append(String(Substring(words)))
        case .item(let ordered, let body, let box):
            flush()
            let item = box.map { box in
                defer { tasks += 1 }
                return SummaryItem(runs: runs(String(Substring(body)), sources), task: tasks, ticked: line[line.index(after: box)] != " ")
            } ?? SummaryItem(runs: runs(String(Substring(body)), sources))
            if list?.ordered != ordered { endList(); list = (ordered, []) }
            list?.items.append(item)
        }
    }
    flush(); endList()
    return out
}

/// R18: `text` with the box of its `task`-th task, counted from 0 as `summaryBlocks` numbers them, `[x]` when `checked`
/// and `[ ]` when not, and nothing else changed; nil when it has no such task.
public func ticked(_ text: String, task: Int, checked: Bool) -> String? {
    guard task >= 0 else { return nil }
    var index = 0
    for line in answerLines(text) {
        guard case .item(_, _, let box?) = classified(line) else { continue }
        guard index == task else { index += 1; continue }
        // The middle of [ ], [x] or [X] and its closing bracket are always separate characters.
        let mark = text.unicodeScalars.index(after: box)
        var result = text
        result.replaceSubrange(mark..<text.unicodeScalars.index(after: mark), with: checked ? "x" : " ")
        return result
    }
    return nil
}

/// R22: `text` split into its plain text and its times, `(m:ss)` or `(h:mm:ss)` as the transcript writes them, each a time
/// when its seconds, and with hours its minutes, are under 60. A time alone in its parentheses takes them with it.
/// Mac: in parentheses that hold more than one time, as a list (`(0:01, 0:07)`, `(0:01 and 0:07)`) or a range
/// (`(0:00–1:12)`), or a time and other words (`(2:30 onward)`), each time is one of its own (`listed`), and the
/// parentheses and every other word stay text.
public func timeParts(_ text: String) -> [SummaryRun] {
    guard text.unicodeScalars.contains("(") else { return [SummaryRun(text)] }
    var parts: [SummaryRun] = [], at = text.startIndex
    for group in groupPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        guard let whole = Range(group.range, in: text) else { continue }
        let inside = text.unicodeScalars.index(after: whole.lowerBound)..<text.unicodeScalars.index(before: whole.upperBound)
        let contents = NSRange(inside, in: text)
        guard wallClock.firstMatch(in: text, range: contents) == nil else { continue }
        let times = clockPattern.matches(in: text, range: contents).compactMap { match -> (Range<String.Index>, Int64)? in
            let number = { (g: Int) in Range(match.range(at: g), in: text).map { Int64(text[$0]) } }
            // Hours of any length, as `clockText` writes them; a time too large for a whole number of ms stays text.
            guard let range = Range(match.range, in: text), let minutes = number(2) ?? nil, let seconds = number(3) ?? nil,
                  seconds <= 59, let ms = milliseconds(number(1), minutes, seconds) else { return nil }
            return (range, ms)
        }
        guard !times.isEmpty else { continue }
        if whole.lowerBound > at { parts.append(SummaryRun(scalars(text, at..<whole.lowerBound))) }
        if times.count == 1, times[0].0 == inside {
            parts.append(SummaryRun(scalars(text, inside), ms: times[0].1))
        } else {
            var from = whole.lowerBound
            for (range, ms) in times {
                parts.append(SummaryRun(scalars(text, from..<range.lowerBound)))
                parts.append(SummaryRun(scalars(text, range), ms: ms, listed: true))
                from = range.upperBound
            }
            parts.append(SummaryRun(scalars(text, from..<whole.upperBound)))
        }
        at = whole.upperBound
    }
    if at < text.endIndex || parts.isEmpty { parts.append(SummaryRun(scalars(text, at..<text.endIndex))) }
    return parts
}

/// R22: the line a time shows among the lines the transcript shows: the last one started by the end of that second, else
/// the first.
public func lineForTime(_ ms: Int64, shown: [NoteLine]) -> NoteLine? {
    shown.last { Int128($0.startMs) < Int128(ms) + 1000 } ?? shown.first
}

/// R21: the follow-up email as a `mailto:` link: the text after its first line's label as the subject when that label,
/// trimmed and in lower case, is one of `subjectLabels`; the rest, trimmed, as the body; the people that are e-mail
/// addresses as the recipients. A link longer than `maxChars` leaves out the body, then the recipients, then the subject,
/// until it fits, and says it was cut.
public func mailDraft(_ text: String, people: [String], subjectLabels: [String], maxChars: Int) -> (url: String, cut: Bool) {
    // The lines end at `\n` or `\r\n`; the subject is the first line's text after its label's colon, which holds no other
    // line end once the whitespace after the colon is passed.
    var lines = pageTrimmed(text).unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.last == "\r" ? $0.dropLast() : $0 }
    var subject = ""
    if let colon = lines[0].firstIndex(of: ":"), colon > lines[0].startIndex,
       subjectLabels.contains(pageTrimmed(String(Substring(lines[0][..<colon]))).lowercased()) {
        let after = lines[0][lines[0].index(after: colon)...].drop(while: isPageSpace)
        if !after.contains(where: { "\n\r\u{2028}\u{2029}".unicodeScalars.contains($0) }) {
            subject = pageTrimmed(String(Substring(after)))
            lines.removeFirst()
        }
    }
    let body = pageTrimmed(lines.map { String(Substring($0)) }.joined(separator: "\n"))
    let to = people.map(pageTrimmed).filter(isAddress).map(uriEncoded).joined(separator: ",")
    let tries = ["mailto:" + to + "?subject=" + uriEncoded(subject) + "&body=" + uriEncoded(body),
                 "mailto:" + to + "?subject=" + uriEncoded(subject), "mailto:?subject=" + uriEncoded(subject), "mailto:"]
    let at = tries.firstIndex { $0.utf8.count <= maxChars } ?? tries.count - 1
    return (tries[at], at > 0)
}

/// R23: a note's speaker as the transcript shows it: its name now, the name Delia gives it by itself, and whether it is the
/// user's own.
public struct SpeakerLabel: Sendable, Equatable, Decodable {
    public var id: String, name: String, automatic: String, isMe: Bool
    public init(id: String, name: String, automatic: String, isMe: Bool) {
        self.id = id; self.name = name; self.automatic = automatic; self.isMe = isMe
    }
    /// A speaker other than the user's own that still has the name Delia gave it, so a name can be suggested for it.
    public var unnamed: Bool { !isMe && name.unicodeScalars.elementsEqual(automatic.unicodeScalars) }
}

/// R23: by speaker id, the name each line `<label>: <name>` of a speakers answer suggests, its list mark, and bold and quotes
/// around either part, dropped, and a period after the name. The label is matched, whatever its case, against a speaker's
/// automatic name, for a speaker that still has it and is not the user's own. The first suggestion for a speaker and for a
/// name wins, also when that speaker has been named since; a name a speaker of the note has now, Me's and the automatic
/// ones included, is taken. A name that is empty, longer than `maxNameChars`, holds a question mark or is the label itself
/// suggests nothing. Text is compared scalar by scalar, as Windows' page compares strings.
public func suggestedNames(_ answer: String, speakers: [SpeakerLabel], maxNameChars: Int) -> [String: String] {
    func key(_ text: String) -> [Unicode.Scalar] { Array(text.lowercased().unicodeScalars) }
    let byLabel = Dictionary(speakers.filter { !$0.isMe }.map { (key($0.automatic), $0) }, uniquingKeysWith: { _, last in last })
    var found: [String: String] = [:], claimed: Set<String> = [], taken = Set(speakers.map { key($0.name) })
    for raw in answer.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
        let line = withoutListMark(pageTrimmed(String(String.UnicodeScalarView(raw))).unicodeScalars[...])
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "\u{FF1A}" }) else { continue }
        let label = key(bare(line[..<colon])), name = bare(withoutPeriod(bare(line[line.index(after: colon)...])))
        let nameKey = key(name)
        guard let speaker = byLabel[label], !claimed.contains(speaker.id), !name.isEmpty, name.unicodeScalars.count <= maxNameChars,
              !name.unicodeScalars.contains("?"), nameKey != label else { continue }
        claimed.insert(speaker.id)
        // A speaker named since took this name with a click: it stays taken, and nobody else gets it.
        if taken.contains(nameKey) && key(speaker.name) != nameKey { continue }
        taken.insert(nameKey)
        if speaker.unnamed { found[speaker.id] = name }
    }
    return found
}

/// R23: a line without its list mark, `-`, `*`, `•` or digits and `.` or `)`, and the whitespace after it.
private func withoutListMark(_ line: Substring.UnicodeScalarView) -> Substring.UnicodeScalarView {
    let digits = line.prefix { ("0"..."9").contains($0) }.count
    let mark = digits > 0 ? (line.dropFirst(digits).first.map { $0 == "." || $0 == ")" } == true ? digits + 1 : 0)
        : (line.first.map { "-*•".unicodeScalars.contains($0) } == true ? 1 : 0)
    let after = line.dropFirst(mark)
    return mark > 0 && after.first.map(isPageSpace) == true ? after.drop(while: isPageSpace) : line
}
/// R23: a part trimmed, without the bold and the quotes a model may put around it, and trimmed again.
private func bare(_ part: Substring.UnicodeScalarView) -> String {
    var part = Substring(pageTrimmed(String(String.UnicodeScalarView(part)))).unicodeScalars[...]
    let quotes = "\"'“”«»„‘’".unicodeScalars
    func doubled(_ s: Substring.UnicodeScalarView) -> Bool { s.count == 2 && s.first == s.last && (s.first == "*" || s.first == "_") }
    while let first = part.first {
        if doubled(part.prefix(2)) { part = part.dropFirst(2) } else if quotes.contains(first) { part = part.dropFirst() } else { break }
    }
    while let last = part.last {
        if doubled(part.suffix(2)) { part = part.dropLast(2) } else if quotes.contains(last) { part = part.dropLast() } else { break }
    }
    return pageTrimmed(String(String.UnicodeScalarView(part)))
}
private func withoutPeriod(_ text: String) -> Substring.UnicodeScalarView {
    let scalars = Substring(text).unicodeScalars
    return scalars.last == "." ? scalars.dropLast() : scalars
}

/// Whitespace as the page reads an answer, JavaScript's `\s`: Unicode White_Space with U+FEFF and without U+0085.
func isPageSpace(_ scalar: Unicode.Scalar) -> Bool {
    if scalar.isASCII { return scalar == " " || (9...13).contains(scalar.value) }
    return (scalar.properties.isWhitespace && scalar != "\u{85}") || scalar == "\u{FEFF}"
}

/// One line of an answer as R16 reads it. `box` is where a task's `[ ]`, `[x]` or `[X]` starts in the answer's text.
enum AnswerLine {
    case blank
    case heading(Int, Substring.UnicodeScalarView)
    case text(Substring.UnicodeScalarView)
    case item(ordered: Bool, body: Substring.UnicodeScalarView, box: String.Index?)
}

/// The lines of `text`, each ending at `\r\n`, `\n` or `\r`, as slices of its scalars.
/// A reader can stop at the requested checkbox. The UTF-8 bytes for CR and LF are always scalar boundaries.
func answerLines(_ text: String) -> some Sequence<Substring.UnicodeScalarView> {
    let bytes = text.utf8, scalars = Substring(text).unicodeScalars
    return sequence(state: Optional(bytes.startIndex)) { start -> Substring.UnicodeScalarView? in
        guard let first = start else { return nil }
        var i = first
        while i < bytes.endIndex {
            let byte = bytes[i]
            let end = i
            bytes.formIndex(after: &i)
            guard byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") else { continue }
            if byte == UInt8(ascii: "\r"), i < bytes.endIndex, bytes[i] == UInt8(ascii: "\n") { bytes.formIndex(after: &i) }
            start = i
            return scalars[first..<end]
        }
        start = nil
        return scalars[first...]
    }
}

/// R16: a heading is, after its indent, one to six `#` and whitespace; an item a `-`, `*` or `+`, or digits and `.` or
/// `)`, then whitespace; a task an item whose text starts with a box and whitespace, then more text.
func classified(_ raw: Substring.UnicodeScalarView) -> AnswerLine {
    var line = raw
    while let last = line.last, isPageSpace(last) { line = line.dropLast() }
    let rest = line.drop(while: isPageSpace)
    guard let first = rest.first else { return .blank }
    let after: Substring.UnicodeScalarView, ordered: Bool
    switch first {
    case "#":
        let words = rest.drop(while: { $0 == "#" })
        let level = rest.distance(from: rest.startIndex, to: words.startIndex)
        guard level <= 6, words.first.map(isPageSpace) == true else { return .text(rest) }
        return .heading(level, words.drop(while: isPageSpace))
    case "-", "*", "+":
        after = rest.dropFirst(); ordered = false
    case "0"..."9":
        let mark = rest.drop { ("0"..."9").contains($0) }
        guard mark.first == "." || mark.first == ")" else { return .text(rest) }
        after = mark.dropFirst(); ordered = true
    default: return .text(rest)
    }
    let body = after.drop(while: isPageSpace)
    guard body.startIndex > after.startIndex else { return .text(rest) }
    if body.first == "[", ["[ ]", "[x]", "[X]"].contains(String(Substring(body.prefix(3)))),
       body.dropFirst(3).first.map(isPageSpace) == true {
        return .item(ordered: ordered, body: body.dropFirst(3).drop(while: isPageSpace), box: body.startIndex)
    }
    return .item(ordered: ordered, body: body, box: nil)
}

/// A heading's text without the closing `#`s that follow whitespace at its end.
private func withoutClosingHashes(_ words: Substring.UnicodeScalarView) -> String {
    let hashes = words.reversed().prefix { $0 == "#" }.count
    let before = words.dropLast(hashes)
    guard hashes > 0, let last = before.last, isPageSpace(last) else { return String(Substring(words)) }
    var kept = before
    while let last = kept.last, isPageSpace(last) { kept = kept.dropLast() }
    return String(Substring(kept))
}

// `**strong**`, `*em*` or `_em_` and `` `code` ``, as Windows' page reads them: any other mark stays text, and so does an
// underscore inside a word. ICU's `\s` and `\w` are not JavaScript's, so the classes are spelled out.
private let space = #"\t\n\u000B\f\r    -     　﻿"#
// Constant patterns: they always compile.
private let runPattern = try! NSRegularExpression(pattern: "\\*\\*([^*]+)\\*\\*|\\*([^*" + space + "][^*]*)\\*"
    + "|(?<![A-Za-z0-9_])_([^_" + space + "][^_]*)_(?![A-Za-z0-9_])")
// A clock suffix, including Spanish a. m. or p. m., makes the whole appointment a wall time.
private let wallClock = try! NSRegularExpression(pattern: #"(?i)[0-9]:[0-9]{2}\s*[ap]\.?\s*m\b"#)
// R22: a pair of parentheses with no other inside, and in it a time as the transcript writes it, not part of a longer one.
private let groupPattern = try! NSRegularExpression(pattern: #"\([^()]*\)"#)
private let clockPattern = try! NSRegularExpression(pattern: #"(?<![0-9:])(?:([0-9]+):)?([0-9]{1,3}):([0-9]{2})(?![0-9:])"#)


/// R22: a time's ms, with its minutes under 60 when it has hours; nil for hours that are no whole number or a time past the
/// largest whole number of ms.
private func milliseconds(_ hours: Int64??, _ minutes: Int64, _ seconds: Int64) -> Int64? {
    guard let hours else { return (minutes * 60 + seconds) * 1000 }
    guard let hours, minutes <= 59 else { return nil }
    let (h, a) = hours.multipliedReportingOverflow(by: 3_600_000), (total, b) = h.addingReportingOverflow((minutes * 60 + seconds) * 1000)
    return a || b ? nil : total
}

/// R16: a code span or a literal link, whichever opens first. Index parentheses once so nested addresses
/// and many unclosed links still cost only a scan. Each search for a tick or bracket ends at the next one.
private func literals(_ line: [UInt16]) -> [(range: Range<Int>, code: Bool)] {
    let tick = "`".utf16.first!, open = "[".utf16.first!, close = "]".utf16.first!
    let left = "(".utf16.first!, right = ")".utf16.first!
    var pairs: [Int: Int] = [:], stack: [Int] = []
    if line.contains(open) {
        for i in line.indices {
            if line[i] == left { stack.append(i) }
            if line[i] == right, let start = stack.popLast() { pairs[start] = i }
        }
    }
    var spans: [(Range<Int>, Bool)] = [], i = 0
    while i < line.count {
        if line[i] == tick, let end = line[(i + 1)...].firstIndex(of: tick), end > i + 1 {
            spans.append((i..<(end + 1), true))
            i = end + 1
        } else if line[i] == open, let label = line[(i + 1)...].firstIndex(where: { $0 == open || $0 == close }),
                  line[label] == close, let end = pairs[label + 1] {
            spans.append((i..<(end + 1), false))
            i = end + 1
        } else {
            i += 1
        }
    }
    return spans
}

/// R16, R22, Ask R8: read emphasis around code and links, never inside them. The mask keeps the UTF-16
/// offsets of the original. Only ASCII delimiters split a run, so even a combining mark keeps its place.
private func runs(_ text: String, _ sources: Int?) -> [SummaryRun] {
    guard text.utf8.contains(where: {
        switch $0 {
        case UInt8(ascii: "["), UInt8(ascii: "`"), UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "("): true
        default: false
        }
    }) else { return text.isEmpty ? [] : [SummaryRun(text)] }
    let line = Array(text.utf16), held = literals(line)
    func part(_ range: Range<Int>) -> String { String(decoding: line[range], as: UTF16.self) }
    var mask = line
    for span in held {
        for i in span.range { mask[i] = 0xFFFC } // object replacement character
    }
    var out: [SummaryRun] = [], before: [Unicode.Scalar] = [], next = 0
    func marked(_ range: Range<Int>, _ style: SummaryRun.Style) {
        guard !range.isEmpty else { return }
        let value = part(range)
        let split = sources.map { askSources(value, calls: $0, before: &before) } ?? [.text(value)]
        for piece in split {
            switch piece {
            case .source(let source): out.append(SummaryRun(String(source.call), style: style, source: source))
            case .text(let words):
                for var run in timeParts(words) where !run.text.isEmpty {
                    run.style = style
                    out.append(run)
                }
            }
        }
    }
    func push(_ range: Range<Int>, _ style: SummaryRun.Style) {
        var start = range.lowerBound
        while next < held.count, held[next].range.lowerBound < range.upperBound {
            let (span, code) = held[next]
            marked(start..<span.lowerBound, style)
            if sources != nil { before.append("\u{FFFC}") }
            if code {
                out.append(SummaryRun(part((span.lowerBound + 1)..<(span.upperBound - 1)), style: style.union(.code)))
            } else {
                out.append(SummaryRun(part(span), style: style))
            }
            start = span.upperBound
            next += 1
        }
        marked(start..<range.upperBound, style)
    }
    var at = 0
    for match in runPattern.matches(in: String(decoding: mask, as: UTF16.self), range: NSRange(location: 0, length: mask.count)) {
        push(at..<match.range.location, .plain)
        let bold = match.range(at: 1).location != NSNotFound, width = bold ? 2 : 1
        at = NSMaxRange(match.range)
        push((match.range.location + width)..<(at - width), bold ? .bold : .emphasis)
    }
    push(at..<line.count, .plain)
    // The text beside a link is one run with it, as it was written.
    guard !held.isEmpty else { return out }
    func plain(_ run: SummaryRun) -> Bool { run.style == .plain && run.ms == nil && run.source == nil }
    return out.reduce(into: []) { joined, run in
        if plain(run), joined.last.map(plain) == true { joined[joined.count - 1].text += run.text }
        else { joined.append(run) }
    }
}

/// The scalars of `text` in `range`: a match can end inside a Character, as before a combining mark, which a String slice
/// would round to the Character's start.
private func scalars(_ text: String, _ range: Range<String.Index>) -> String { String(Substring(text.unicodeScalars[range])) }

/// The text without JavaScript's `\s` at either end, as `trim()` takes it.
private func pageTrimmed(_ text: String) -> String {
    let scalars = text.unicodeScalars.drop(while: isPageSpace)
    var end = scalars.endIndex
    while end > scalars.startIndex, isPageSpace(scalars[scalars.index(before: end)]) { end = scalars.index(before: end) }
    return String(String.UnicodeScalarView(scalars[..<end]))
}

/// R21: a recipient: no whitespace, one `@` with text before it, and a `.` with text on both sides after it.
private func isAddress(_ text: String) -> Bool {
    let parts = text.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, !text.unicodeScalars.contains(where: isPageSpace) else { return false }
    let domain = parts[1].unicodeScalars
    return domain.indices.contains { domain[$0] == "." && $0 > domain.startIndex && domain.index(after: $0) < domain.endIndex }
}

/// JavaScript's `encodeURIComponent`: UTF-8, every byte but letters, digits and `-_.!~*'()` percent-encoded.
private func uriEncoded(_ text: String) -> String {
    let kept = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
    return text.addingPercentEncoding(withAllowedCharacters: kept) ?? ""
}
