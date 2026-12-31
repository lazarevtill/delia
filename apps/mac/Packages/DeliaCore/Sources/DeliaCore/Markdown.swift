import Foundation

/// The words the export needs in the user's language (docs/specs/note.md, Markdown export).
public struct ExportLabels: Sendable, Equatable {
    public var transcript: String
    public var minutes: String
    public var myNotes: String
    /// The heading of the lines the user highlighted (docs/specs/marks.md R3).
    public var highlights: String
    /// The heading of the note's summary (docs/specs/summary.md R17).
    public var summary: String
    public init(transcript: String, minutes: String, myNotes: String, highlights: String = "", summary: String = "") {
        self.transcript = transcript; self.minutes = minutes; self.myNotes = myNotes; self.highlights = highlights; self.summary = summary
    }
}

// Times are written for every transcript line. Reuse the padded fields instead of
// asking a general-purpose formatter to parse the same format for each line.
private let clockFields = (0..<60).map { ($0 < 10 ? ":0" : ":") + String($0) }

/// `m:ss` under an hour, `h:mm:ss` from one hour (75000 → "1:15", 3725000 → "1:02:05").
public func clockText(_ ms: Int64) -> String {
    let s = ms / 1000
    guard s >= 0 else { return String(format: "%lld:%02lld", s / 60, s % 60) }
    let seconds = clockFields[Int(s % 60)]
    if s < 3600 { return String(s / 60) + seconds }
    return String(s / 3600) + clockFields[Int(s / 60 % 60)] + seconds
}

/// A call's length in whole minutes, rounded, at least one, as the export and the webhook give it (note R4, webhook R2).
/// Int128: a hand-edited note can hold any two Int64 times, and their difference must not trap.
public func callMinutes(startMs: Int64, endMs: Int64?) -> Int {
    Int(max(1, (Int128(endMs ?? startMs) - Int128(startMs) + 30000) / 60000))
}

/// Note R7: a length of `total` whole minutes as a row says it: `minutes` under an hour, else the hours with the minutes left,
/// `hours`, or with none, `hoursEven` (`notes.length.*`).
public func lengthText(_ total: Int, minutes: (String) -> String, hours: (String, String) -> String, hoursEven: (String) -> String) -> String {
    let (whole, rest) = total.quotientAndRemainder(dividingBy: 60)
    return whole == 0 ? minutes(String(total)) : rest == 0 ? hoursEven(String(whole)) : hours(String(whole), String(rest))
}

// spec: note R4
// The rule works on Unicode scalars, not Characters: "\r\n" is one Character, and a space carrying a combining mark
// is a whitespace Character but not a White_Space scalar. The note's saved summary goes after My notes under
// `labels.summary`, its headings moved down (summary R17); the lines the user highlighted, each by its id and start with its
// comment, go under `labels.highlights` after it, in the transcript's order; a mark of a line the note no longer has, by
// both, is left out (marks R3).
public func markdownExport(title: String, startLocal: String, startMs: Int64, endMs: Int64?, myNotes: String,
                           speakers: [NoteSpeaker], lines: [NoteLine], labels: ExportLabels, summary: String? = nil,
                           marks: [Mark] = []) -> String {
    var out = "# " + title + "\n\n"
    out += "_" + startLocal + " · " + String(callMinutes(startMs: startMs, endMs: endMs)) + " " + labels.minutes + "_"
    if !speakers.isEmpty { out += "\n\n_" + speakers.map(\.name).joined(separator: ", ") + "_" }
    out += "\n"
    if let notes = trimmedNotes(myNotes) { out += "\n## " + labels.myNotes + "\n\n" + notes + "\n" }
    if let summary = summary.flatMap(trimmedNotes) { out += "\n## " + labels.summary + "\n\n" + nested(summary) + "\n" }
    if !lines.isEmpty {
        let names = speakerNames(speakers)
        func appendLine(_ line: NoteLine) {
            out += "**" + (names[line.speaker] ?? line.speaker) + "** (" + clockText(line.startMs) + "): "
            out += line.text
        }
        if !marks.isEmpty {
            let byTarget = Mark.byTarget(marks)
            var first = true
            for line in lines {
                guard let mark = byTarget[line.markTarget] else { continue }
                if first { out += "\n## " + labels.highlights + "\n\n"; first = false }
                out += "- "
                appendLine(line)
                if let comment = mark.comment { out += " — " + comment }
                out += "\n"
            }
        }
        out += "\n## " + labels.transcript + "\n"
        for line in lines {
            out += "\n"
            appendLine(line)
            out += "\n"
        }
    }
    return trimmedLines(out)
}

/// The first saved name wins even for a transcript assembled in memory with duplicate ids.
private func speakerNames(_ speakers: [NoteSpeaker]) -> [String: String] {
    Dictionary(speakers.lazy.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
}

/// `text` split at U+000A, each piece without the White_Space scalars at its end, as every line the export writes (R4).
private func trimmedLines(_ text: String) -> String {
    // Keep each unedited run together. A transcript with clean line ends can keep its original storage.
    let bytes = text.utf8, scalars = text.unicodeScalars
    var line = scalars.startIndex, pending = line, out = ""
    while line < scalars.endIndex {
        let end = bytes[line...].firstIndex(of: 10) ?? scalars.endIndex
        var keep = end
        while keep > line {
            let before = scalars.index(before: keep)
            guard scalars[before].properties.isWhitespace else { break }
            keep = before
        }
        if keep != end {
            if pending == scalars.startIndex { out.reserveCapacity(bytes.count) }
            out += Substring(scalars[pending..<keep])
            pending = end
        }
        if end == scalars.endIndex { break }
        line = scalars.index(after: end)
    }
    if pending == scalars.startIndex { return text }
    out += Substring(scalars[pending...])
    return out
}

// spec: note R27
/// Note R27: My notes as Copy My notes takes them: as typed, without the White_Space scalars at their end; nil when they hold
/// no text.
public func copiedNotes(_ text: String) -> String? {
    trimmedNotes(text) == nil ? nil : trimmedEnd(text.unicodeScalars[...])
}

// spec: note R27
/// Note R27: My notes as their formatted copy holds them: each run of lines between blank lines is one paragraph, its line feeds,
/// with a carriage return before one, line separators (U+2028), and the blank lines between runs stay as typed. A blank line
/// holds White_Space scalars alone.
public func formattedNotes(_ notes: String) -> String {
    let lines = notes.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
    let text = lines.map { $0.contains { !$0.properties.isWhitespace } }
    var out = String.UnicodeScalarView()
    for (index, line) in lines.enumerated() {
        let joined = index + 1 < lines.count && text[index] && text[index + 1]
        if index > 0 { out.append(text[index - 1] && text[index] ? "\u{2028}" : "\n") }
        out.append(contentsOf: joined && line.last == "\r" ? line.dropLast() : line)
    }
    return String(out)
}

// spec: note R27
/// Note R27: the transcript as Copy transcript takes it: a line each, `Speaker (1:15): words`, as the export writes a line (R4)
/// without its bold marks, and each line's speaker in UTF-16, as AppKit counts, to be bold in the formatted text. With
/// `fillers`, the filler words hidden, each line goes without them and a line left with no word goes, as in the export
/// (fillers R2).
public func copiedTranscript(speakers: [NoteSpeaker], lines: [NoteLine], fillers: [String]?) -> (text: String, bold: [NSRange]) {
    let names = speakerNames(speakers)
    var shown = "", bold: [NSRange] = [], at = 0
    bold.reserveCapacity(lines.count)
    for line in lines {
        let words = fillers.map { withoutFillers(line.text, fillers: $0) } ?? line.text
        if fillers != nil, words.isEmpty { continue }
        let rest = trimmedLines(" (" + clockText(line.startMs) + "): " + words)
        let name = names[line.speaker] ?? line.speaker
        // Only a name containing a line break can lose white space before the opening parenthesis.
        let whole = name.utf8.contains(10) ? trimmedLines(name + rest) : name + rest
        let count = whole.utf16.count
        bold.append(NSRange(location: at, length: count - rest.utf16.count))
        at += count + 1
        if bold.count > 1 { shown += "\n" }
        shown += whole
    }
    return (shown, bold)
}

/// My notes, or a summary, from the start of their first line with text, so its indent stays, to their last text: the blank
/// lines around them are dropped (note R4); nil when they hold no text. The export and a summary's request (summary R1) take
/// them so.
public func trimmedNotes(_ text: String) -> String? {
    let notes = text.unicodeScalars
    guard let first = notes.firstIndex(where: { !$0.properties.isWhitespace }) else { return nil }
    let from = notes[..<first].lastIndex(of: "\n").map(notes.index(after:)) ?? notes.startIndex
    return trimmedEnd(notes[from...])
}

/// summary R17: the summary with its headings moved down so the shallowest is the third level, under the export's own
/// section, and none past the sixth. A heading is a line, ending at CRLF, LF or CR, that the note page reads as one (R16);
/// its indent and everything else stay.
private func nested(_ text: String) -> String {
    let headings = answerLines(text).compactMap { line -> (at: String.Index, level: Int)? in
        guard case .heading(let level, _) = classified(line) else { return nil }
        return (line.prefix(while: isPageSpace).endIndex, level)
    }
    guard let shallowest = headings.map(\.level).min(), shallowest < 3 else { return text }
    var out = String.UnicodeScalarView(), from = text.unicodeScalars.startIndex
    for heading in headings {
        out += text.unicodeScalars[from..<heading.at]
        out += String(repeating: "#", count: min(heading.level + 3 - shallowest, 6) - heading.level).unicodeScalars
        from = heading.at
    }
    out += text.unicodeScalars[from...]
    return String(out)
}

/// The text without the Unicode White_Space scalars at its end.
private func trimmedEnd(_ text: Substring.UnicodeScalarView) -> String {
    var text = text
    while let last = text.last, last.properties.isWhitespace { text = text.dropLast() }
    return String(Substring(text))
}

/// The file name Export suggests: letters, digits and hyphens kept, every other character a space, spaces collapsed
/// and trimmed, then `.md`; an empty result is the fallback name plus `.md`.
public func exportFileName(_ title: String, fallback: String) -> String {
    let name = title.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : " " }.split(separator: " ").map { String($0) }.joined(separator: " ")
    return (name.isEmpty ? fallback : name) + ".md"
}

/// Note R7: the notes list under its days, in the list's order: a group starts wherever a note's day is not the day of the note
/// before it, so no note moves and a day can head two groups. A note's day is the `YYYY-MM-DD` its `startLocal` names, read as
/// written, so no clock or time zone is consulted; a start not of R21's form is a day of its own, `?` and the start.
public struct DayGroup: Sendable, Equatable, Identifiable {
    public var day: String
    /// How many times the day has come in the list, this group included: with the day, the group's identity, so a note added to
    /// a day keeps the group it joins and no start, however written, takes another group's.
    public var times: Int
    public var ids: [String]
    public var id: [String] { [day, String(times)] }
    public init(day: String, times: Int = 1, ids: [String]) { self.day = day; self.times = times; self.ids = ids }
}

public func groupByDay(_ notes: [(id: String, startLocal: String)]) -> [DayGroup] {
    // Days compare as Swift strings, as SwiftUI tells the sections apart by them; only a hand-written start could differ in form alone.
    var groups: [DayGroup] = [], seen: [String: Int] = [:]
    for note in notes {
        let day = startDay(note.startLocal)
        if groups.last?.day == day { groups[groups.count - 1].ids.append(note.id); continue }
        seen[day, default: 0] += 1
        groups.append(DayGroup(day: day, times: seen[day, default: 1], ids: [note.id]))
    }
    return groups
}
