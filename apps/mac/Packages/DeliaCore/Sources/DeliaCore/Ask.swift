// Spec: docs/specs/ask.md
// What a question about the saved calls asks the engine (R1, R2, R6), as Windows' `ask.rs` builds it: the question, then the
// calls that fit, each never cut; the order a question across calls offers them in (R7); the brief's question and people (R5);
// and an answer's sources (R8), as Windows' `sources.ts` reads them. Characters are Unicode scalars.

import Foundation

/// `shared/config/ask.json`; `sourcesSystem` is a question across calls' system text (R8).
public struct AskConfig: Sendable, Decodable {
    public var system: String, sourcesSystem: String, share: Double, maxQuestionChars: Int, planDelayMs: Int, labels: AskLabels, dates: AskDates
    /// R7, the Mac's own: the most UTF-8 a question's ranking keeps of the calls it read, between plans.
    public var rankCacheBytes: Int
    public init(system: String, sourcesSystem: String, share: Double, maxQuestionChars: Int, planDelayMs: Int, labels: AskLabels, dates: AskDates,
                rankCacheBytes: Int) {
        self.system = system; self.sourcesSystem = sourcesSystem; self.share = share; self.maxQuestionChars = maxQuestionChars
        self.planDelayMs = planDelayMs; self.labels = labels; self.dates = dates; self.rankCacheBytes = rankCacheBytes
    }
}

/// R7: the words that name a day in a question: today's, yesterday's, January to December each with its words, and the words
/// that may stand between a day's number and its month, as `de` in `3 de marzo`.
public struct AskDates: Sendable, Equatable, Decodable {
    public var today, yesterday: [String], months: [[String]], joiners: [String]
    public init(today: [String], yesterday: [String], months: [[String]], joiners: [String]) {
        self.today = today; self.yesterday = yesterday; self.months = months; self.joiners = joiners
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
    /// R6: a question about one call left its transcript out to fit.
    public var withoutTranscript: Bool
    public init(user: String, taken: Int, left: Int, withoutTranscript: Bool = false) {
        self.user = user; self.taken = taken; self.left = left; self.withoutTranscript = withoutTranscript
    }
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
        guard let block = askBlock(labels, taken + 1, call, whole: whole, limit: maxChars - length - 2)
        else { full = true; return .full }
        user += "\n\n"; user += block.text; length += 2 + block.count; taken += 1
        return .carried
    }

    /// Whether `call`'s block, numbered 1, fits after the question's line alone; with `withoutTranscript`, with its transcript's
    /// lines taken away, which is the most a summary could save.
    public func fitsAlone(_ call: AskCall, withoutTranscript: Bool = false) -> Bool {
        var call = call
        if withoutTranscript { call.lines = [] }
        return askBlock(labels, 1, call, whole: whole, limit: maxChars - questionLength - 2) != nil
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
    guard building.offer(call) == .full else { return building.finish(left: 0) }
    // Only a summary lets us drop a transcript. Otherwise a second try would be identical.
    guard !call.lines.isEmpty, call.summaryText != nil else { return building.finish(left: 1) }
    var shorter = askRequest(labels: labels, question: question, calls: [call], maxChars: maxChars)
    if shorter?.taken == 1 { shorter?.withoutTranscript = true }
    return shorter
}

/// R1: one call: its header, then its people, agenda and My notes, and its summary, or its transcript when it has none; R6:
/// with `whole`, its summary and then its transcript.
private func askBlock(_ labels: AskLabels, _ n: Int, _ call: AskCall, whole: Bool, limit: Int) -> (text: String, count: Int)? {
    var out = [labels.call.replacingOccurrences(of: "{0}", with: String(n)) + ": " + call.title + " (" + call.start + ", "
               + String(call.minutes) + " " + labels.minutes + ")"]
    if !call.people.isEmpty { out.append(labels.people + ": " + call.people.joined(separator: ", ")) }
    if let agenda = call.agenda.map(whiteSpaceTrimmed), !agenda.isEmpty { out.append(labels.agenda + ":\n" + agenda) }
    if let notes = trimmedNotes(call.myNotes) { out.append(labels.myNotes + ":\n" + notes) }
    let summary = call.summaryText
    if let summary { out.append(labels.summary + ":\n" + summary) }
    var text = out.joined(separator: "\n"), count = text.unicodeScalars.count
    guard count <= limit else { return nil }
    // Stop at the first line that does not fit. Never carry a partial transcript.
    if summary == nil || whole, !call.lines.isEmpty {
        let heading = "\n" + labels.transcript + ":"
        count += heading.unicodeScalars.count
        guard count <= limit else { return nil }
        text += heading
        for line in call.lines {
            let prefix = "\n" + line.speaker + " (" + clockText(line.startMs) + "): "
            count += prefix.unicodeScalars.count + line.text.unicodeScalars.count
            guard count <= limit else { return nil }
            text += prefix; text += line.text
        }
    }
    return (text, count)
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

/// R7: the calls a question across calls offers, ranked by it, as Windows' `Ranking`: those on a day it names first, then by
/// the weight of its words in each, then newest first. Each call is added in turn, newest first, and only where it holds each
/// word is kept, so no call's text is held after it is added. Words and texts are compared byte for byte, as Rust's `contains`
/// and `==`, never by Swift's string equality.
public struct AskRanking: Sendable {
    /// A day a question names: that day (`YYYY-MM-DD`), or that day of a month in any year (`MM-DD`).
    private enum Day: Sendable { case on(String), every(String) }
    private let words: [String], days: [Day]
    /// Per call: whether it is on a day named, and for each word 2 when it is in its head, 1 in its body, else 0.
    private var calls: [(named: Bool, hits: [UInt8])] = []

    /// R7: a ranking for `question`, `today` being the local day (`YYYY-MM-DD`) the plan is read.
    public init(question: String, dates: AskDates, today: String) {
        // A word without the characters that are not letters or digits at its ends, as `pricing` in `pricing?`.
        let all = Search.words(question).map(alphanumericTrimmed).filter { !$0.isEmpty }
        days = Self.namedDays(all, dates, today)
        var unique: [String] = []
        for word in all where !unique.contains(where: { $0.utf8.elementsEqual(word.utf8) }) { unique.append(word) }
        words = unique
    }

    /// Whether the order can differ from newest first: the question has a word or names a day. With neither, no call needs
    /// to be read to rank it.
    public var ranks: Bool { !words.isEmpty || !days.isEmpty }

    /// R7: keep the folded head and body, and the original start. The collection may change
    /// independently of the call and is supplied on each read.
    public struct Text: Sendable {
        let head, start, body: String
        public init(_ call: AskCall) {
            head = Search.fold(([call.title] + call.people).joined(separator: "\n"))
            start = call.start
            var text = call.myNotes
            if let summary = call.summary { text += "\n"; text += summary }
            text.reserveCapacity(call.lines.reduce(text.utf8.count) { $0 + $1.speaker.utf8.count + $1.text.utf8.count + 3 })
            for line in call.lines {
                text += "\n"; text += line.speaker; text += ": "; text += line.text
            }
            body = Search.fold(text)
        }
        /// Its size in UTF-8 bytes, for a cache's budget.
        public var bytes: Int { head.utf8.count + start.utf8.count + body.utf8.count }
    }

    /// R7: the next call, newest first: its head is its title, its people and its collection's name; its body My notes, its
    /// summary and its transcript lines as `<speaker's name>: <text>`.
    public mutating func add(_ call: AskCall, collection: String?) { add(Text(call), collection: collection) }
    /// R7: the next call, newest first, by what ranking read of it.
    public mutating func add(_ call: Text, collection: String?) {
        let extra = collection.map(Search.fold)
        let hits = words.map { word -> UInt8 in
            if Search.offset(of: word, in: call.head) != nil { return 2 }
            if let extra, Search.offset(of: word, in: extra) != nil { return 2 }
            return Search.offset(of: word, in: call.body) != nil ? 1 : 0
        }
        let start = days.isEmpty ? [] : Array(call.start.utf8)
        let named = days.contains { day in
            switch day {
            case .on(let d): start.count >= 10 && start[0..<10].elementsEqual(d.utf8)
            case .every(let d): start.count >= 10 && start[5..<10].elementsEqual(d.utf8)
            }
        }
        calls.append((named, hits))
    }

    /// R7: the calls added, by their place in turn: those on a day named first, then by score, highest first, in the order
    /// they were added among equals. A word weighs the number of calls that do not hold it.
    public func order() -> [Int] {
        var weights = Array(repeating: calls.count, count: words.count)
        for call in calls {
            for w in words.indices where call.hits[w] > 0 { weights[w] -= 1 }
        }
        let keys = calls.map { call in
            var score = 0
            for w in words.indices { score += Int(call.hits[w]) * weights[w] }
            return (call.named, score)
        }
        return calls.indices.sorted { a, b in
            keys[a].0 != keys[b].0 ? keys[a].0 : keys[a].1 != keys[b].1 ? keys[a].1 > keys[b].1 : a < b
        }
    }

    /// R7: the days `words` name: a date `YYYY-MM-DD`; today or the day before, by their words; a month with a day's number
    /// right before or after it, or with one joining word between, the number before it looked for first.
    private static func namedDays(_ words: [String], _ dates: AskDates, _ today: String) -> [Day] {
        func has(_ list: [String], _ word: String) -> Bool { list.contains { Search.fold($0).utf8.elementsEqual(word.utf8) } }
        var days: [Day] = []
        for (i, word) in words.enumerated() {
            if isDate(word) { days.append(.on(word)) }
            if has(dates.today, word) { days.append(.on(today)) }
            if has(dates.yesterday, word), let before = dayBefore(today) { days.append(.on(before)) }
            guard let month = dates.months.firstIndex(where: { has($0, word) }) else { continue }
            func near(_ step: Int) -> Int? {
                func at(_ k: Int) -> String? { words.indices.contains(i + step * k) ? words[i + step * k] : nil }
                guard let next = at(1) else { return nil }
                return dayNumber(next) ?? (has(dates.joiners, next) ? at(2).flatMap(dayNumber) : nil)
            }
            if let day = near(-1) ?? near(1) { days.append(.every(String(format: "%02d-%02d", month + 1, day))) }
        }
        return days
    }
}

/// R7: a day's number: one or two ASCII digits, 1 to 31, maybe followed by characters that are not digits, as `3rd` or `3-го`.
private func dayNumber(_ word: String) -> Int? {
    let bytes = Array(word.utf8), digits = bytes.prefix { (48...57).contains($0) }.count
    guard (1...2).contains(digits), !bytes[digits...].contains(where: { (48...57).contains($0) }),
          let day = Int(String(decoding: bytes[..<digits], as: UTF8.self)), (1...31).contains(day) else { return nil }
    return day
}

/// R7: a date `YYYY-MM-DD`, its month 1 to 12 and its day 1 to 31.
private func isDate(_ word: String) -> Bool {
    let b = Array(word.utf8)
    func number(_ range: Range<Int>) -> Int? {
        b[range].allSatisfy({ (48...57).contains($0) }) ? Int(String(decoding: b[range], as: UTF8.self)) : nil
    }
    guard b.count == 10, b[4] == 45, b[7] == 45, number(0..<4) != nil, let month = number(5..<7), let day = number(8..<10) else { return false }
    return (1...12).contains(month) && (1...31).contains(day)
}

/// R7: the day before `day` (`YYYY-MM-DD`), leap years counted.
private func dayBefore(_ day: String) -> String? {
    let b = Array(day.utf8)
    guard b.count >= 10, let year = Int(String(decoding: b[0..<4], as: UTF8.self)), let month = Int(String(decoding: b[5..<7], as: UTF8.self)),
          let date = Int(String(decoding: b[8..<10], as: UTF8.self)) else { return nil }
    let (y, m, d): (Int, Int, Int)
    switch (month, date) {
    case (1, 1): (y, m, d) = (year - 1, 12, 31)
    case (_, 1):
        (y, m, d) = (year, month - 1, daysInGregorianMonth(year: year, month: month - 1))
    default: (y, m, d) = (year, month, date - 1)
    }
    return String(format: "%04d-%02d-%02d", y, m, d)
}

/// R7: `word` without the characters that are not letters or digits at its ends, each a Unicode scalar as Rust's `char`:
/// a letter is `Alphabetic` and a digit a number of any kind, as Rust's `is_alphanumeric`.
private func alphanumericTrimmed(_ word: String) -> String {
    func kept(_ s: Unicode.Scalar) -> Bool {
        s.properties.isAlphabetic || [.decimalNumber, .letterNumber, .otherNumber].contains(s.properties.generalCategory)
    }
    let scalars = word.unicodeScalars
    guard let first = scalars.firstIndex(where: kept), let last = scalars.lastIndex(where: kept) else { return "" }
    return String(scalars[first...last])
}

/// R8: a source of an answer across calls: its call's number, from 1, and, for a mark of one number, the first time of the
/// sentence it ends, as the transcript writes it (`time`) and in ms; nil when that sentence gives none.
public struct AskSource: Sendable, Equatable {
    public var call: Int, time: String?, ms: Int64?
    public init(call: Int, time: String? = nil, ms: Int64? = nil) { self.call = call; self.time = time; self.ms = ms }
}

/// R8: a part of an answer's run of text: text, or a source.
public enum AskSourcePart: Sendable, Equatable { case text(String), source(AskSource) }

/// R8: `text` split into its text and its marks, as Windows' `splitSources`: a mark is square brackets holding a number, or
/// numbers separated by commas, with white space around each, and each number of a mark whose numbers are all from 1 to
/// `calls` is a source; any other bracket stays text. A mark of one number takes the first time of the sentence it ends: the
/// text from the mark before it, or from the start, back to the last full stop, question or exclamation mark followed by white
/// space. Characters are Unicode scalars and white space JavaScript's `\s`, as Windows' page reads them.
public func askSources(_ text: String, calls: Int) -> [AskSourcePart] {
    var before: [Unicode.Scalar] = []
    return askSources(text, calls: calls, before: &before)
}

/// R8: carry the preceding text of the current sentence through changes of style, up to the next source.
func askSources(_ text: String, calls: Int, before: inout [Unicode.Scalar]) -> [AskSourcePart] {
    let s = Array(text.unicodeScalars)
    func part(_ range: Range<Int>) -> String { String(String.UnicodeScalarView(s[range])) }
    var parts: [AskSourcePart] = [], at = 0, start = 0
    while start < s.count {
        guard let (numbers, end) = mark(s, at: start) else { start += 1; continue }
        defer { start = end }
        guard numbers.allSatisfy({ $0 >= 1 && $0 <= calls }) else { continue }
        if start > at { parts.append(.text(part(at..<start))) }
        // Only a mark of one call takes a time: a sentence of several calls does not say whose moment it is.
        before.append(contentsOf: s[at..<start])
        let time = numbers.count == 1 ? firstTime(before[...]) : nil
        before.removeAll(keepingCapacity: true)
        parts += numbers.map { .source(AskSource(call: $0, time: time?.text, ms: time?.ms)) }
        at = end
    }
    if at < s.count || parts.isEmpty {
        before.append(contentsOf: s[at...])
        parts.append(.text(part(at..<s.count)))
    }
    return parts
}

/// R8: whether an answer shows a source: a mark in the text of its blocks, a code span's text being no mark.
public func askCites(_ text: String, calls: Int) -> Bool {
    askCites(summaryBlocks(text, sources: calls))
}

/// R8: which answers already show their sources, without reading the Markdown a second time.
public func askCites(_ blocks: [SummaryBlock]) -> Bool {
    blocks.contains { block in
        switch block {
        case .heading(_, let runs), .paragraph(let runs): runs.contains { $0.source != nil }
        case .list(_, let items): items.contains { $0.runs.contains { $0.source != nil } }
        }
    }
}

/// R8: the mark that starts at `start`, `[`, white space, numbers separated by commas with white space around each, white
/// space and `]`, with its numbers and where it ends; nil when none starts there. A number too large for an `Int` is no call.
private func mark(_ s: [Unicode.Scalar], at start: Int) -> (numbers: [Int], end: Int)? {
    guard s[start] == "[" else { return nil }
    var i = start + 1, numbers: [Int] = []
    func spaces() { while i < s.count, isPageSpace(s[i]) { i += 1 } }
    while true {
        spaces()
        let digits = i
        while i < s.count, ("0"..."9").contains(s[i]) { i += 1 }
        guard i > digits else { return nil }
        numbers.append(Int(String(String.UnicodeScalarView(s[digits..<i]))) ?? .max)
        spaces()
        guard i < s.count else { return nil }
        if s[i] == "]" { return (numbers, i + 1) }
        guard s[i] == "," else { return nil }
        i += 1
    }
}

/// R8: the first time (summary R22) of the sentence `before` ends with: back to the last full stop, question or exclamation
/// mark followed by white space that has text after it.
private func firstTime(_ before: ArraySlice<Unicode.Scalar>) -> (text: String, ms: Int64)? {
    func ends(_ c: Unicode.Scalar) -> Bool { c == "." || c == "!" || c == "?" }
    var sentence = before
    while let last = sentence.last, isPageSpace(last) || ends(last) { sentence = sentence.dropLast() }
    if let end = sentence.indices.dropLast().last(where: { ends(sentence[$0]) && isPageSpace(sentence[$0 + 1]) }) {
        sentence = sentence[(end + 2)...]
    }
    return timeParts(String(String.UnicodeScalarView(sentence))).first { $0.ms != nil }.map { ($0.text, $0.ms ?? 0) }
}
