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

/// `m:ss` under an hour, `h:mm:ss` from one hour (75000 → "1:15", 3725000 → "1:02:05").
public func clockText(_ ms: Int64) -> String {
    let s = ms / 1000
    return s >= 3600 ? String(format: "%lld:%02lld:%02lld", s / 3600, s % 3600 / 60, s % 60) : String(format: "%lld:%02lld", s / 60, s % 60)
}

/// A call's length in whole minutes, rounded, at least one, as the export and the webhook give it (note R4, webhook R2).
/// Int128: a hand-edited note can hold any two Int64 times, and their difference must not trap.
public func callMinutes(startMs: Int64, endMs: Int64?) -> Int {
    Int(max(1, (Int128(endMs ?? startMs) - Int128(startMs) + 30000) / 60000))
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
    let name = { (line: NoteLine) in speakers.first { $0.id == line.speaker }?.name ?? line.speaker }
    let marked = lines.compactMap { line in
        marks.first { $0.line == line.id && $0.startMs == line.startMs }.map { mark in
            "- **" + name(line) + "** (" + clockText(line.startMs) + "): " + line.text + (mark.comment.map { " — " + $0 } ?? "")
        }
    }
    if !marked.isEmpty { out += "\n## " + labels.highlights + "\n\n" + marked.joined(separator: "\n") + "\n" }
    if !lines.isEmpty {
        out += "\n## " + labels.transcript + "\n\n"
        out += lines.map { line in "**" + name(line) + "** (" + clockText(line.startMs) + "): " + line.text }.joined(separator: "\n\n")
        out += "\n"
    }
    return out.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(trimmedEnd).joined(separator: "\n")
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
/// section, and none past the sixth. A heading is a line that is, after its indent, one to six `#` and whitespace, as the
/// note page reads it (R16); its indent stays.
private func nested(_ text: String) -> String {
    let lines = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
    let level = { (line: Substring.UnicodeScalarView) -> Int? in
        let rest = line.drop(while: isPageSpace), n = rest.prefix(while: { $0 == "#" }).count
        return (1...6).contains(n) && rest.dropFirst(n).first.map(isPageSpace) == true ? n : nil
    }
    guard let shallowest = lines.compactMap(level).min(), shallowest < 3 else { return text }
    return lines.map { line in
        guard let n = level(line) else { return String(Substring(line)) }
        let indent = line.prefix(while: isPageSpace)
        return String(Substring(indent)) + String(repeating: "#", count: min(n + 3 - shallowest, 6) - n) + String(Substring(line[indent.endIndex...]))
    }.joined(separator: "\n")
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

/// The notes list grouped by local day (Mac design 6): the key is the `YYYY-MM-DD` prefix of `startLocal`, so no
/// clock or time zone is consulted; every note of a day joins the one section for that day, in list order, and the
/// sections keep the order of their first note, so a backward clock change never makes a second section.
public struct DayGroup: Sendable, Equatable, Identifiable {
    public var day: String
    public var ids: [String]
    public var id: String { day }
    public init(day: String, ids: [String]) { self.day = day; self.ids = ids }
}

public func groupByDay(_ notes: [(id: String, startLocal: String)]) -> [DayGroup] {
    var groups: [DayGroup] = [], index: [String: Int] = [:]
    for note in notes {
        let day = String(note.startLocal.prefix(10))
        if let i = index[day] { groups[i].ids.append(note.id) } else { index[day] = groups.count; groups.append(DayGroup(day: day, ids: [note.id])) }
    }
    return groups
}
