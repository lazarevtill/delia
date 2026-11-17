// Spec: docs/specs/insights.md
// Speaker insights (R1): each speaker's share of the talk, talk time, longest monologue, pace and questions, and the runs
// of their talk, from a note's transcript lines.

/// `shared/config/insights.json`.
public struct InsightLimits: Codable, Sendable, Equatable {
    public var monologueGapMs: Int64
    public var minPaceSeconds: Int64
    public var fastWpm: Int
    public init(monologueGapMs: Int64, minPaceSeconds: Int64, fastWpm: Int) {
        self.monologueGapMs = monologueGapMs; self.minPaceSeconds = minPaceSeconds; self.fastWpm = fastWpm
    }
}

/// R1: one speaker's insights.
public struct SpeakerInsight: Codable, Sendable, Equatable {
    public var speaker: String
    public var talkMs: Int64
    /// Whole percent of all the talk.
    public var share: Int
    public var words: Int
    /// Words a minute; none under `minPaceSeconds` of talk.
    public var wpm: Int?
    public var fast: Bool
    public var longestMs: Int64
    public var questions: Int
    /// The runs of the speaker's talk, `[start, end]` in ms from the start of the recording.
    public var segments: [[Int64]]
}

/// R1: the insights of each speaker with a line, most talk first, then in the order the speakers first speak.
public func insights(_ lines: [NoteLine], limits: InsightLimits) -> [SpeakerInsight] {
    let ordered = lines.enumerated().sorted { a, b in
        a.element.startMs == b.element.startMs ? a.offset < b.offset : a.element.startMs < b.element.startMs
    }.map(\.element)
    var all: [SpeakerInsight] = [], index: [String: Int] = [:]
    // The run going on: the speaker's index in `all`, its start and its end.
    var run: (at: Int, start: Int64, end: Int64)?
    func close() {
        guard let run else { return }
        all[run.at].segments.append([run.start, run.end])
        all[run.at].longestMs = max(all[run.at].longestMs, run.end - run.start)
    }
    for line in ordered {
        let at = index[line.speaker] ?? {
            all.append(SpeakerInsight(speaker: line.speaker, talkMs: 0, share: 0, words: 0, wpm: nil, fast: false, longestMs: 0,
                                      questions: 0, segments: []))
            index[line.speaker] = all.count - 1
            return all.count - 1
        }()
        let end = max(line.endMs, line.startMs)
        all[at].talkMs = saturated(all[at].talkMs, end - line.startMs)
        all[at].words += line.text.unicodeScalars.split(whereSeparator: \.properties.isWhitespace).filter { $0.contains(where: isAlphanumeric) }.count
        all[at].questions += questions(line.text)
        if let current = run, current.at == at, line.startMs - current.end <= limits.monologueGapMs {
            run?.end = max(current.end, end)
        } else {
            close()
            run = (at, line.startMs, end)
        }
    }
    close()
    let total = all.reduce(0) { saturated($0, $1.talkMs) }
    for i in all.indices {
        all[i].share = total == 0 ? 0 : Int((100 * Double(all[i].talkMs) / Double(total)).rounded())
        if all[i].talkMs > 0, all[i].talkMs >= limits.minPaceSeconds * 1000 {
            let wpm = Int((Double(all[i].words) / (Double(all[i].talkMs) / 60_000)).rounded())
            all[i].wpm = wpm
            all[i].fast = wpm > limits.fastWpm
        }
    }
    // Equal talk keeps the order of first speech.
    return all.enumerated().sorted { a, b in
        a.element.talkMs == b.element.talkMs ? a.offset < b.offset : a.element.talkMs > b.element.talkMs
    }.map(\.element)
}

/// A hand-edited note can hold any times, so the sums stop at the largest instead of trapping.
private func saturated(_ a: Int64, _ b: Int64) -> Int64 {
    let (sum, overflow) = a.addingReportingOverflow(b)
    return overflow ? .max : sum
}

/// R1: the runs of `?` or `？` in `text`.
private func questions(_ text: String) -> Int {
    var count = 0, inRun = false
    for scalar in text.unicodeScalars {
        let mark = scalar == "?" || scalar == "？"
        if mark && !inRun { count += 1 }
        inRun = mark
    }
    return count
}

/// A letter or a digit, as Rust's `char::is_alphanumeric` is: alphabetic, or a number of any kind.
func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.isAlphabetic || [.decimalNumber, .letterNumber, .otherNumber].contains(scalar.properties.generalCategory)
}
