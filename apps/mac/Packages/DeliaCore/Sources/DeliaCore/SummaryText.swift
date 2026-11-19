// Spec: docs/specs/summary.md
// What an answer's text means to the note page: the safe Markdown subset it is shown from (R16), its task boxes and the
// tick that rewrites one (R18), its transcript times (R22), and the follow-up email as a mail draft (R21). Whitespace is
// JavaScript's `\s`, as Windows' page reads it, and the lines end at `\r\n`, `\n` or `\r`.

import Foundation

/// R16: a run of text in a block: plain, bold, emphasis or code, and, outside code, a transcript time (R22).
public struct SummaryRun: Sendable, Equatable {
    public enum Style: Sendable, Equatable { case plain, bold, emphasis, code }
    public var text: String
    public var style: Style
    /// R22: the time this run shows, `text` being its `m:ss` or `h:mm:ss`; nil for text.
    public var ms: Int64?
    /// R22 Mac: a time that shares its parentheses with other words, which stay text around it; a time alone in them took
    /// them with it.
    public var listed: Bool
    public init(_ text: String, style: Style = .plain, ms: Int64? = nil, listed: Bool = false) {
        self.text = text; self.style = style; self.ms = ms; self.listed = listed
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

/// R16: the blocks of `text`. A tag, a link and an image stay text: nothing in an answer opens or runs by itself.
public func summaryBlocks(_ text: String) -> [SummaryBlock] {
    var out: [SummaryBlock] = [], paragraph: [String] = [], tasks = 0
    // A list is gathered here and added once it ends, so a long one costs no more than its lines.
    var list: (ordered: Bool, items: [SummaryItem])?
    func endList() { if let ended = list { out.append(.list(ordered: ended.ordered, items: ended.items)); list = nil } }
    func flush() { if !paragraph.isEmpty { out.append(.paragraph(runs(paragraph.joined(separator: " ")))); paragraph = [] } }
    for line in answerLines(text) {
        switch classified(line) {
        case .blank: flush() // a list goes on past a blank line
        case .heading(let level, let words): flush(); endList(); out.append(.heading(level: min(level, 3), runs: runs(withoutClosingHashes(words))))
        case .text(let words):
            if paragraph.isEmpty { endList() } // a paragraph after a list ends it
            paragraph.append(String(Substring(words)))
        case .item(let ordered, let body, let box):
            flush()
            let item = box.map { box in
                defer { tasks += 1 }
                return SummaryItem(runs: runs(String(Substring(body))), task: tasks, ticked: line[line.index(after: box)] != " ")
            } ?? SummaryItem(runs: runs(String(Substring(body))))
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
    let boxes = answerLines(text).compactMap { line -> String.Index? in
        if case .item(_, _, let box) = classified(line) { return box } else { return nil }
    }
    guard boxes.indices.contains(task) else { return nil }
    var scalars = text.unicodeScalars
    scalars.replaceSubrange(boxes[task]..<scalars.index(boxes[task], offsetBy: 3), with: (checked ? "[x]" : "[ ]").unicodeScalars)
    return String(scalars)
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
        let times = clockPattern.matches(in: text, range: NSRange(inside, in: text)).compactMap { match -> (Range<String.Index>, Int64)? in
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

/// Whitespace as the page reads an answer, JavaScript's `\s`: Unicode White_Space with U+FEFF and without U+0085.
func isPageSpace(_ scalar: Unicode.Scalar) -> Bool {
    (scalar.properties.isWhitespace && scalar != "\u{85}") || scalar == "\u{FEFF}"
}

/// One line of an answer as R16 reads it. `box` is where a task's `[ ]`, `[x]` or `[X]` starts in the answer's text.
enum AnswerLine {
    case blank
    case heading(Int, Substring.UnicodeScalarView)
    case text(Substring.UnicodeScalarView)
    case item(ordered: Bool, body: Substring.UnicodeScalarView, box: String.Index?)
}

/// The lines of `text`, each ending at `\r\n`, `\n` or `\r`, as slices of its scalars.
func answerLines(_ text: String) -> [Substring.UnicodeScalarView] {
    let scalars = Substring(text).unicodeScalars
    var lines: [Substring.UnicodeScalarView] = [], start = scalars.startIndex, i = scalars.startIndex
    while i < scalars.endIndex {
        let scalar = scalars[i]
        i = scalars.index(after: i)
        guard scalar == "\n" || scalar == "\r" else { continue }
        lines.append(scalars[start..<scalars.index(before: i)])
        if scalar == "\r", i < scalars.endIndex, scalars[i] == "\n" { i = scalars.index(after: i) }
        start = i
    }
    return lines + [scalars[start...]]
}

/// R16: a heading is, after its indent, one to six `#` and whitespace; an item a `-`, `*` or `+`, or digits and `.` or
/// `)`, then whitespace; a task an item whose text starts with a box and whitespace, then more text.
func classified(_ raw: Substring.UnicodeScalarView) -> AnswerLine {
    var line = raw
    while let last = line.last, isPageSpace(last) { line = line.dropLast() }
    let rest = line.drop(while: isPageSpace)
    guard let first = rest.first else { return .blank }
    let hashes = rest.prefix { $0 == "#" }.count
    if (1...6).contains(hashes), rest.dropFirst(hashes).first.map(isPageSpace) == true {
        return .heading(hashes, rest.dropFirst(hashes).drop(while: isPageSpace))
    }
    let digits = rest.prefix { ("0"..."9").contains($0) }
    let ordered = !digits.isEmpty && rest.dropFirst(digits.count).first.map { $0 == "." || $0 == ")" } == true
    guard ordered || "-*+".unicodeScalars.contains(first) else { return .text(rest) }
    let after = rest.dropFirst(ordered ? digits.count + 1 : 1), body = after.drop(while: isPageSpace)
    guard body.startIndex > after.startIndex else { return .text(rest) }
    let box = body.prefix(3)
    if ["[ ]", "[x]", "[X]"].contains(String(Substring(box))), body.dropFirst(3).first.map(isPageSpace) == true {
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
private let runPattern = try! NSRegularExpression(pattern: "`([^`]+)`|\\*\\*([^*]+)\\*\\*|\\*([^*" + space + "][^*]*)\\*"
    + "|(?<![A-Za-z0-9_])_([^_" + space + "][^_]*)_(?![A-Za-z0-9_])")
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

/// R16, R22: the runs of one line, its times split out of every run but code; no run is empty. A code span is taken first
/// and whole, then a link or an image, which is text as written; neither is searched for times or marks. Each mark is looked
/// at once, so no text, however many marks it holds, costs more than its length.
private func runs(_ text: String) -> [SummaryRun] {
    guard text.unicodeScalars.contains(where: { "[`*_(".unicodeScalars.contains($0) }) else { return text.isEmpty ? [] : [SummaryRun(text)] }
    let line = Array(text.unicodeScalars)
    var out: [SummaryRun] = [], plain = 0, at = 0
    while let open = line[at...].firstIndex(of: "`") {
        // A span is a mark, text with no mark, and a mark; with no text between, the second mark may open one.
        guard let close = line[(open + 1)...].firstIndex(of: "`") else { break }
        guard close > open + 1 else { at = close; continue }
        out += linked(line, plain..<open)
        out.append(SummaryRun(String(String.UnicodeScalarView(line[(open + 1)..<close])), style: .code))
        at = close + 1; plain = at
    }
    out += linked(line, plain..<line.count)
    // The text beside a link is one run with it, as it was written.
    return out.reduce(into: []) { joined, run in
        if let last = joined.last, last.style == .plain, last.ms == nil, run.style == .plain, run.ms == nil { joined[joined.count - 1].text += run.text }
        else { joined.append(run) }
    }
}
/// R16: the runs of `range` of `line`, which holds no code span: each link or image, `[text](address)` or `![text](address)`,
/// its text with no bracket and its address's parentheses balanced to any depth, is text as written; the rest is `marked`.
private func linked(_ line: [Unicode.Scalar], _ range: Range<Int>) -> [SummaryRun] {
    func text(_ part: Range<Int>) -> String { String(String.UnicodeScalarView(line[part])) }
    guard !range.isEmpty else { return [] }
    guard line[range].contains("[") else { return marked(text(range)) }
    // Each opening parenthesis's closing one, matched in one pass.
    var closing: [Int: Int] = [:], opened: [Int] = []
    for i in range {
        if line[i] == "(" { opened.append(i) } else if line[i] == ")", let o = opened.popLast() { closing[o] = i }
    }
    var out: [SummaryRun] = [], plain = range.lowerBound, i = range.lowerBound
    while i < range.upperBound {
        guard line[i] == "[" else { i += 1; continue }
        var end = i + 1
        while end < range.upperBound, line[end] != "]", line[end] != "[" { end += 1 } // a bracket inside ends the look here
        guard end < range.upperBound, line[end] == "]" else { i = end; continue }
        guard end + 1 < range.upperBound, line[end + 1] == "(", let last = closing[end + 1] else { i = end + 1; continue }
        if i > plain { out += marked(text(plain..<i)) }
        out.append(SummaryRun(text(i..<(last + 1))))
        i = last + 1; plain = i
    }
    if plain < range.upperBound { out += marked(text(plain..<range.upperBound)) }
    return out
}
/// R16, R22: the runs of text with no link: bold, emphasis and code, and the times of every run but code.
private func marked(_ text: String) -> [SummaryRun] {
    var out: [SummaryRun] = [], at = text.startIndex
    func push(_ part: String, _ style: SummaryRun.Style) {
        let pieces = style == .code ? [SummaryRun(part)] : timeParts(part)
        out += pieces.filter { !$0.text.isEmpty }.map { var run = $0; run.style = style; return run }
    }
    for match in runPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        guard let whole = Range(match.range, in: text) else { continue }
        push(scalars(text, at..<whole.lowerBound), .plain)
        for (group, style) in [(1, SummaryRun.Style.code), (2, .bold), (3, .emphasis), (4, .emphasis)] {
            if let range = Range(match.range(at: group), in: text) { push(scalars(text, range), style) }
        }
        at = whole.upperBound
    }
    push(scalars(text, at..<text.endIndex), .plain)
    return out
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
