// Spec: docs/specs/summary.md
// What a summary or a follow-up asks the engine (R1 to R3): the system text, the user's text in its fixed order, and, for
// a transcript too long for one request, the parts it is read in and the request built from their notes; and, on the Mac,
// the rounds that read those notes in parts again while they do not fit (R3's Mac line); the language a request names, and the
// transcript's when Delia can tell it (R2). Characters are Unicode scalars.

import Foundation

/// R1: one transcript line: the speaker's name, its start on the recording and its text.
public struct SummaryLine: Sendable, Equatable, Decodable {
    public var speaker: String, startMs: Int64, text: String
    public init(speaker: String, startMs: Int64, text: String) { self.speaker = speaker; self.startMs = startMs; self.text = text }
}

/// R1: what a request is built from: the note with its people and agenda, and for a follow-up the note's summary; R2: the
/// language to write in, by its English name, when the run names one.
public struct SummaryNote: Sendable, Equatable {
    public var title: String, people: [String], agenda: String?, myNotes: String, lines: [SummaryLine], summary: String?, language: String?
    public init(title: String, people: [String] = [], agenda: String? = nil, myNotes: String, lines: [SummaryLine], summary: String? = nil,
                language: String? = nil) {
        self.title = title; self.people = people; self.agenda = agenda; self.myNotes = myNotes; self.lines = lines; self.summary = summary
        self.language = language
    }
}

/// `prompt` of `shared/config/summary.json`: the system texts, the labels, the built-in templates, the follow-ups and the
/// speakers follow-up.
public struct SummaryPrompt: Sendable, Equatable, Decodable {
    /// The section labels of the user's text; `{0}` and `{1}` are a part's number and the number of parts.
    public struct Labels: Sendable, Equatable, Decodable {
        public var title, attendees, agenda, myNotes, summary, transcript, transcriptPart, partNotes, part: String
    }
    /// A built-in template or a follow-up: its id and its instructions (R2).
    public struct Instructions: Sendable, Equatable, Decodable {
        public var id, instructions: String
        public var system: String?
    }
    /// R2, R15. A follow-up can have a task-specific role. Keep the part prompts,
    /// labels and language choice. A summary template with the same words stays a summary.
    public func forFollowUp(_ id: String) -> Self {
        var result = self
        if let role = followUps.first(where: { $0.id == id })?.system {
            result.system = role
        }
        return result
    }
    public var system: String, partSystem: String, labels: Labels, templates: [Instructions], followUps: [Instructions]
    /// R2: the line that ends a summary's and a follow-up's system text, after the instructions; a part's request has none.
    public var closing: String?
    /// R2: use the language of My notes when there are no transcript lines or explicit language.
    public var writtenClosing: String?
    /// R2: the line naming the language a request names, `{0}` its English name: in the closing line's place, and after a
    /// part's or a round's system text.
    public var named: String?
    /// R23: the follow-up that suggests speaker names, kept apart from `followUps`, so it is never one of the page's answers.
    public var speakers: Instructions?
    public init(system: String, partSystem: String, labels: Labels, templates: [Instructions] = [], followUps: [Instructions] = [],
                closing: String? = nil, writtenClosing: String? = nil, named: String? = nil) {
        self.closing = closing; self.system = system; self.partSystem = partSystem; self.labels = labels; self.templates = templates; self.followUps = followUps
        self.writtenClosing = writtenClosing; self.named = named
    }
    /// R2: the system text of a whole summary or a follow-up: `system`, the instructions and the line naming `language` when
    /// one is named, else the closing line when there is one.
    public func systemText(_ instructions: String, language: String? = nil, writtenOnly: Bool = false) -> String {
        let last = namedLine(language) ?? (writtenOnly ? writtenClosing : nil) ?? closing
        return system + "\n\n" + instructions + (last.map { "\n\n" + $0 } ?? "")
    }
    /// R2, R3: a part's or a round's system text: `partSystem` and, when a language is named, a blank line and its line.
    public func partText(_ language: String?) -> String {
        partSystem + (namedLine(language).map { "\n\n" + $0 } ?? "")
    }
    private func namedLine(_ language: String?) -> String? {
        guard let named, let language else { return nil }
        return named.replacingOccurrences(of: "{0}", with: language)
    }
}

/// One request: its system text and the user's text.
public struct EngineRequest: Sendable, Equatable {
    public var system: String, user: String
    public init(system: String, user: String) { self.system = system; self.user = user }
}

/// Why no request can be made: R1's note with neither a transcript line nor My notes, or R3's last request still too long.
public enum SummaryRequestError: String, Error, Sendable { case nothing, tooLong }

/// R3: one request, or the parts' lines, each part asked by `partRequest`, whose answers `summaryFinal` turns into the last one.
public enum SummaryPlan: Sendable, Equatable { case single(EngineRequest), parts([[String]]) }

/// R1 to R3: the requests that summarize `note` with `instructions`, a template's or a follow-up's, for an engine that takes
/// at most `maxRequestChars` of the user's text, a part's transcript at most `partShare` of that.
public func summaryPlan(_ note: SummaryNote, instructions: String, prompt: SummaryPrompt, maxRequestChars: Int,
                        partShare: Double) throws(SummaryRequestError) -> SummaryPlan {
    let lines = note.lines.map { $0.speaker + " (" + clockText($0.startMs) + "): " + $0.text }
    guard !lines.isEmpty || trimmedNotes(note.myNotes) != nil else { throw .nothing }
    var user = head(note, prompt).joined(separator: "\n\n")
    if !lines.isEmpty {
        // Include the breaks between lines. Stop counting as soon as the call needs parts,
        // without joining a whole transcript that would then be thrown away.
        user += "\n\n" + prompt.labels.transcript + ":\n"
        var count = user.unicodeScalars.count + lines.count - 1
        for line in lines {
            count += line.unicodeScalars.count
            if count > maxRequestChars {
                return .parts(packed(lines, maxChars: Int(Double(maxRequestChars) * partShare)))
            }
        }
        user += lines.joined(separator: "\n")
    }
    let system = prompt.systemText(instructions, language: note.language, writtenOnly: lines.isEmpty)
    return .single(EngineRequest(system: system, user: user))
}

/// R3: the request of part `i` of `n`, from 1, whose lines are `part`.
public func partRequest(_ note: SummaryNote, prompt: SummaryPrompt, part: [String], _ i: Int, of n: Int) -> EngineRequest {
    EngineRequest(system: prompt.partText(note.language), user: prompt.labels.title + ": " + note.title + "\n\n"
        + numbered(prompt.labels.transcriptPart, i, n) + ":\n" + part.joined(separator: "\n"))
}

/// R3: a part whose notes the engine cut, as the two parts read in its place: its lines while their text, joined by line
/// breaks, is at most half the part's, at least one, then the rest; nil for a part of one line.
public func halves(_ part: [String]) -> (first: [String], rest: [String])? {
    guard part.count > 1 else { return nil }
    let chars = part.map(\.unicodeScalars.count), half = (chars.reduce(0, +) + part.count - 1) / 2
    var at = 1, length = chars[0]
    while at < part.count - 1, length + 1 + chars[at] <= half { length += 1 + chars[at]; at += 1 }
    return (Array(part[..<at]), Array(part[at...]))
}

/// R3: the last request, built from the part requests' answers in order; `tooLong` when it is still longer than
/// `maxRequestChars`.
public func summaryFinal(_ note: SummaryNote, instructions: String, prompt: SummaryPrompt, answers: [String],
                         maxRequestChars: Int) throws(SummaryRequestError) -> EngineRequest {
    let notes = answers.enumerated().map { i, answer in
        numbered(prompt.labels.part, i + 1, answers.count) + ":\n" + whiteSpaceTrimmed(answer)
    }
    let user = (head(note, prompt) + [prompt.labels.partNotes + ":\n\n" + notes.joined(separator: "\n\n")]).joined(separator: "\n\n")
    guard user.unicodeScalars.count <= maxRequestChars else { throw .tooLong }
    return EngineRequest(system: prompt.systemText(instructions, language: note.language), user: user)
}

/// R3's Mac line: the parts' notes, read in parts again when the last request does not fit. Each note, trimmed, is a unit,
/// never cut, packed as R3 packs lines, with a blank line between notes and at most `maxNotes` notes a part.
public func mergeParts(notes: [String], maxRequestChars: Int, partShare: Double, maxNotes: Int = .max) -> [[String]] {
    packed(notes.map(whiteSpaceTrimmed), maxChars: Int(Double(maxRequestChars) * partShare), separatorChars: 2, maxUnits: maxNotes)
}

/// R3's Mac line: each part of `mergeParts` goes with `partSystem`, and the line naming `language` when one is named (R2),
/// and `Title: <title>`, a blank line, `label` and its notes, separated by blank lines.
public func mergeRequests(title: String, parts: [[String]], prompt: SummaryPrompt, label: String, language: String? = nil) -> [EngineRequest] {
    parts.enumerated().map { i, part in
        EngineRequest(system: prompt.partText(language), user: prompt.labels.title + ": " + title + "\n\n"
            + numbered(label, i + 1, parts.count) + "\n" + part.joined(separator: "\n\n"))
    }
}

/// R3: the units in order, in parts whose text, the units joined by `separatorChars` characters (a line break), is at most
/// `maxChars` characters and holds at most `maxUnits` units; a unit longer than that is a part of its own, never cut.
public func packed(_ units: [String], maxChars: Int, separatorChars: Int = 1, maxUnits: Int = .max) -> [[String]] {
    var parts: [[String]] = [], length = 0
    for unit in units {
        let chars = unit.unicodeScalars.count
        if let last = parts.last, last.count < maxUnits, length + separatorChars + chars <= maxChars {
            parts[parts.count - 1].append(unit); length += separatorChars + chars
        } else { parts.append([unit]); length = chars }
    }
    return parts
}

/// R2: the code of the language `lines` are in, when Delia can tell it: `ru` when at least `cyrillicShare` of their letters
/// are Cyrillic (U+0400 to U+04FF) and more of them are Russian's own (ы, э, ё) than Ukrainian's (і, ї, є, ґ), so a Ukrainian
/// or a Bulgarian call is not taken for a Russian one; nil otherwise, as no other language is told.
public func transcriptLanguage(_ lines: [SummaryLine], cyrillicShare: Double) -> String? {
    var letters = 0, cyrillic = 0, russian = 0, ukrainian = 0
    for line in lines {
        for scalar in line.text.unicodeScalars {
            // Most calls use ASCII or the contiguous Russian alphabet. Other scripts and
            // the rest of the Cyrillic block still use Unicode's Alphabetic property.
            switch scalar {
            case "A"..."Z", "a"..."z": break
            case "ы", "Ы", "э", "Э", "ё", "Ё": cyrillic += 1; russian += 1
            case "і", "І", "ї", "Ї", "є", "Є", "ґ", "Ґ": cyrillic += 1; ukrainian += 1
            case "А"..."я": cyrillic += 1
            default:
                guard !scalar.isASCII && scalar.properties.isAlphabetic else { continue }
                if (0x400...0x4ff).contains(scalar.value) { cyrillic += 1 }
            }
            letters += 1
        }
    }
    return letters > 0 && Double(cyrillic) / Double(letters) >= cyrillicShare && russian > ukrainian ? "ru" : nil
}

/// R1: the sections before the transcript: the title, the people, the agenda, My notes and, for a follow-up, the summary.
private func head(_ note: SummaryNote, _ prompt: SummaryPrompt) -> [String] {
    let labels = prompt.labels
    var sections = [labels.title + ": " + note.title]
    if !note.people.isEmpty { sections.append(labels.attendees + ": " + note.people.joined(separator: ", ")) }
    if let agenda = note.agenda.map(whiteSpaceTrimmed), !agenda.isEmpty { sections.append(labels.agenda + ":\n" + agenda) }
    if let notes = trimmedNotes(note.myNotes) { sections.append(labels.myNotes + ":\n" + notes) }
    if let summary = note.summary.map(whiteSpaceTrimmed), !summary.isEmpty { sections.append(labels.summary + ":\n" + summary) }
    return sections
}

/// The text without Unicode White_Space at either end, as Windows' `trim` takes it. Foundation's `.whitespacesAndNewlines`
/// also takes a zero-width space, which is text.
public func whiteSpaceTrimmed(_ text: String) -> String {
    let scalars = text.unicodeScalars.drop { $0.properties.isWhitespace }
    var end = scalars.endIndex
    while end > scalars.startIndex, scalars[scalars.index(before: end)].properties.isWhitespace { end = scalars.index(before: end) }
    return String(Substring(scalars[..<end]))
}

private func numbered(_ label: String, _ i: Int, _ n: Int) -> String {
    label.replacingOccurrences(of: "{0}", with: String(i)).replacingOccurrences(of: "{1}", with: String(n))
}
