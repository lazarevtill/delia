// Spec: docs/specs/ask.md
// What a question about the saved calls asks the engine (R1, R2, R6), as Windows' `ask.rs` builds it: the question, then the
// newest calls that fit, each never cut; and the brief's question and people (R5). Characters are Unicode scalars.

import Foundation

/// `shared/config/ask.json`.
public struct AskConfig: Sendable, Decodable {
    public var system: String, share: Double, maxQuestionChars: Int, planDelayMs: Int, labels: AskLabels
    public init(system: String, share: Double, maxQuestionChars: Int, planDelayMs: Int, labels: AskLabels) {
        self.system = system; self.share = share; self.maxQuestionChars = maxQuestionChars; self.planDelayMs = planDelayMs; self.labels = labels
    }
}

/// The words of the request (R1); `{0}` in `call` is the call's number.
public struct AskLabels: Sendable, Equatable, Decodable {
    public var question, call, minutes, people, agenda, myNotes, summary, transcript: String
    public init(question: String, call: String, minutes: String, people: String, agenda: String, myNotes: String, summary: String,
                transcript: String) {
        self.question = question; self.call = call; self.minutes = minutes; self.people = people; self.agenda = agenda
        self.myNotes = myNotes; self.summary = summary; self.transcript = transcript
    }
}

/// One saved call as the request reads it (R1), its lines' speakers by their names.
public struct AskCall: Sendable, Equatable {
    public var title, start: String, minutes: Int, people: [String], agenda: String?, myNotes: String, summary: String?, lines: [SummaryLine]
    public init(title: String, start: String, minutes: Int, people: [String], agenda: String?, myNotes: String, summary: String?,
                lines: [SummaryLine]) {
        self.title = title; self.start = start; self.minutes = minutes; self.people = people; self.agenda = agenda
        self.myNotes = myNotes; self.summary = summary; self.lines = lines
    }
    /// R1: a summary, My notes or a transcript line.
    public var hasSomething: Bool { summaryText != nil || trimmedNotes(myNotes) != nil || !lines.isEmpty }
    /// The summary without white space at either end; nil when it has none or a blank one.
    var summaryText: String? { summary.map(whiteSpaceTrimmed).flatMap { $0.isEmpty ? nil : $0 } }
}

/// R2: the user's text, how many calls it carries, and how many, from the first that did not fit on, it does not.
public struct Asked: Sendable, Equatable {
    public var user: String, taken: Int, left: Int
    public init(user: String, taken: Int, left: Int) { self.user = user; self.taken = taken; self.left = left }
}

/// What became of a call offered to a request (R2): carried, passed over for having nothing to say, or the request is full
/// and takes no later call.
public enum AskOffer: Sendable, Equatable { case carried, passed, full }

/// R1, R2: a request being built, the calls offered newest first, so a caller reads one call at a time and stops at the first
/// that does not fit.
public struct AskBuilding: Sendable {
    private let labels: AskLabels, maxChars: Int, questionLength: Int
    /// R6: a call's transcript goes after its summary.
    private let whole: Bool
    private var user: String, length: Int, taken = 0, full = false

    /// A request for `question`, trimmed, within `maxChars`; nil when the question's line alone is longer.
    public init?(labels: AskLabels, question: String, maxChars: Int, whole: Bool = false) {
        user = labels.question + ": " + whiteSpaceTrimmed(question)
        length = user.unicodeScalars.count
        guard length <= maxChars else { return nil }
        self.labels = labels; self.maxChars = maxChars; self.whole = whole; questionLength = length
    }

    /// R2: carries `call` when it says something and its block fits after what is carried; once one does not fit, the request
    /// is full and no later call is looked at.
    public mutating func offer(_ call: AskCall) -> AskOffer {
        guard !full else { return .full }
        guard call.hasSomething else { return .passed }
        let block = askBlock(labels, taken + 1, call, whole: whole), grown = length + 2 + block.unicodeScalars.count
        guard grown <= maxChars else { full = true; return .full }
        user += "\n\n" + block; length = grown; taken += 1
        return .carried
    }

    /// Whether `call`'s block, numbered 1, fits after the question's line alone; with `withoutTranscript`, with its transcript's
    /// lines taken away, which is the most a summary could save.
    public func fitsAlone(_ call: AskCall, withoutTranscript: Bool = false) -> Bool {
        var call = call
        if withoutTranscript { call.lines = [] }
        return questionLength + 2 + askBlock(labels, 1, call, whole: whole).unicodeScalars.count <= maxChars
    }

    /// The request, with `left` the calls from the first that did not fit to the last.
    public func finish(left: Int) -> Asked { Asked(user: user, taken: taken, left: left) }
}

/// R1, R2: the request for `question` over `calls`, newest first; nil when the question alone is longer than `maxChars`.
public func askRequest(labels: AskLabels, question: String, calls: [AskCall], maxChars: Int) -> Asked? {
    guard var building = AskBuilding(labels: labels, question: question, maxChars: maxChars) else { return nil }
    for (i, call) in calls.enumerated() where building.offer(call) == .full { return building.finish(left: calls.count - i) }
    return building.finish(left: 0)
}

/// R6: the request for `question` about `call` alone: its summary and its transcript when they fit, else as R1 and R2 build it.
public func askOne(labels: AskLabels, question: String, call: AskCall, maxChars: Int) -> Asked? {
    guard var building = AskBuilding(labels: labels, question: question, maxChars: maxChars, whole: true) else { return nil }
    if building.offer(call) == .carried { return building.finish(left: 0) }
    return askRequest(labels: labels, question: question, calls: [call], maxChars: maxChars)
}

/// R1: one call: its header, then its people, agenda and My notes, and its summary, or its transcript when it has none; R6:
/// with `whole`, its summary and then its transcript.
private func askBlock(_ labels: AskLabels, _ n: Int, _ call: AskCall, whole: Bool) -> String {
    var out = [labels.call.replacingOccurrences(of: "{0}", with: String(n)) + ": " + call.title + " (" + call.start + ", "
               + String(call.minutes) + " " + labels.minutes + ")"]
    if !call.people.isEmpty { out.append(labels.people + ": " + call.people.joined(separator: ", ")) }
    if let agenda = call.agenda.map(whiteSpaceTrimmed), !agenda.isEmpty { out.append(labels.agenda + ":\n" + agenda) }
    if let notes = trimmedNotes(call.myNotes) { out.append(labels.myNotes + ":\n" + notes) }
    let summary = call.summaryText
    if let summary { out.append(labels.summary + ":\n" + summary) }
    if summary == nil || whole, !call.lines.isEmpty {
        out.append(labels.transcript + ":\n" + call.lines.map { $0.speaker + " (" + clockText($0.startMs) + "): " + $0.text }.joined(separator: "\n"))
    }
    return out.joined(separator: "\n")
}

/// R5: the words of a brief's question: `brief.question` and `brief.meeting` in Delia's language, and the request's labels.
public struct BriefLabels: Sendable, Equatable {
    public var brief, meeting, people, agenda: String
    public init(brief: String, meeting: String, people: String, agenda: String) {
        self.brief = brief; self.meeting = meeting; self.people = people; self.agenda = agenda
    }
}

/// R5: a brief's question: its words, then the meeting's title, its people when it has any, and its agenda trimmed when it
/// is not blank, each on its own line.
public func briefQuestion(labels: BriefLabels, title: String, people: [String], agenda: String) -> String {
    var question = labels.brief + "\n" + labels.meeting + ": " + title
    if !people.isEmpty { question += "\n" + labels.people + ": " + people.joined(separator: ", ") }
    let agenda = whiteSpaceTrimmed(agenda)
    if !agenda.isEmpty { question += "\n" + labels.agenda + ":\n" + agenda }
    return question
}

/// R5: whether a call had someone the meeting has: a name both hold, trimmed and ignoring case, as Windows compares them; a
/// blank name matches none.
public func sharesPeople(meeting: [String], call: [String]) -> Bool {
    let others = call.map(whiteSpaceTrimmed)
    return meeting.map(whiteSpaceTrimmed).contains { name in !name.isEmpty && others.contains { sameName($0, name) } }
}
