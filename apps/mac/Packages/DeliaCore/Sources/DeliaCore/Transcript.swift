// The transcript built from the two sources (docs/specs/recording.md R18 to R21, R24, R33's room mode) and the live
// speakers (R34); the live lines are in LiveRules.swift. Names come in as arguments, from the generated strings; no I/O here.
import Foundation

/// The transcript settings of `shared/config/speech.json`, under `transcript`.
public struct TranscriptParameters: Decodable, Sendable {
    public let pauseSeconds: Double, maxLineSeconds: Double, assignWithinSeconds: Double
    public let echoMarginSeconds: Double, echoMarginOneWordSeconds: Double, echoShare: Double
    public init(pauseSeconds: Double, maxLineSeconds: Double, assignWithinSeconds: Double,
                echoMarginSeconds: Double, echoMarginOneWordSeconds: Double, echoShare: Double) {
        self.pauseSeconds=pauseSeconds; self.maxLineSeconds=maxLineSeconds; self.assignWithinSeconds=assignWithinSeconds
        self.echoMarginSeconds=echoMarginSeconds; self.echoMarginOneWordSeconds=echoMarginOneWordSeconds; self.echoShare=echoShare
    }
}
/// The live transcript's two speakers: Me (`me`, colour 0) and Others (`others`, colour 1).
public func liveSpeakers(me:String,others:String)->[NoteSpeaker] {
    [NoteSpeaker(id:"me",name:me,color:0,isMe:true,voicePrint:nil),NoteSpeaker(id:"others",name:others,color:1,isMe:false,voicePrint:nil)]
}
/// A finished transcript: the speakers in the order they are listed and the lines in time order.
public struct BuiltTranscript: Sendable {
    public init(speakers:[NoteSpeaker],lines:[NoteLine]){self.speakers=speakers;self.lines=lines}
    public var speakers: [NoteSpeaker]
    public var lines: [NoteLine]
}
/// Whose a line is: the user, the computer's sound that no turn claims, or a diarizer voice. A diarizer label is only
/// ever `.diarized`, so a voice the diarizer calls "me" or "others" never joins Me or the computer's sound.
enum LineVoice: Hashable { case me, others, diarized(String) }
struct LineDraft { var voice: LineVoice; var start: Double; var end: Double; var text: String }
/// R18: a word joins the line before it when it has the same voice, starts less than `pauseSeconds` after the line
/// ends and keeps the line under `maxLineSeconds`; equality at either limit starts a new line.
func draftLines(_ words: [(LineVoice,TimedWord)], _ p: TranscriptParameters) -> [LineDraft] {
    var lines: [LineDraft] = []
    for (voice,w) in words {
        if let last = lines.last, last.voice == voice, w.start-last.end < p.pauseSeconds, w.end-last.start < p.maxLineSeconds {
            lines[lines.count-1].end=w.end; pushWord(&lines[lines.count-1].text,w.text)
        } else { lines.append(LineDraft(voice:voice,start:w.start,end:w.end,text:w.text)) }
    }
    return lines
}
protocol TranscriptInterval {
    var start: Double { get }
    var end: Double { get }
}
extension VoiceTurn: TranscriptInterval {}
extension TimedWord: TranscriptInterval {}

/// Overlapping intervals can end out of order. Keep the furthest end seen through each start, so a lookup
/// can stop as soon as no earlier turn or word can reach it. The source arrays keep their original order.
struct TranscriptIndex<Interval: TranscriptInterval> {
    private let intervals: [Interval]
    private let latestEnd: [Double]

    init(_ input: [Interval]) {
        intervals = input.sorted { $0.start < $1.start }
        var end = -Double.infinity
        latestEnd = intervals.map { end = max(end, $0.end); return end }
    }

    private func firstStart(after time: Double) -> Int {
        var low = 0, high = intervals.count
        while low < high {
            let mid = low + (high - low) / 2
            if intervals[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Include every tie on either side of the midpoint, even in a gap between speakers.
    func nearestCandidates(to time: Double) -> ArraySlice<Interval> {
        let split = firstStart(after: time)
        let left = split > 0 ? max(0, time - latestEnd[split - 1]) : Double.infinity
        let right = split < intervals.count ? intervals[split].start - time : Double.infinity
        let distance = min(left, right)
        var lower = split, upper = split
        while lower > 0, time - latestEnd[lower - 1] <= distance { lower -= 1 }
        while upper < intervals.count, intervals[upper].start - time <= distance { upper += 1 }
        return intervals[lower..<upper]
    }

    /// A word on either margin is excluded by R20's strict overlap test below.
    func echoCandidates(for line: LineDraft, margin: Double) -> ArraySlice<Interval> {
        let upper = firstStart(after: line.end + margin)
        var lower = upper
        while lower > 0, line.start < latestEnd[lower - 1] + margin { lower -= 1 }
        return intervals[lower..<upper]
    }
}

/// R19: the voice of the turn holding the word's midpoint, else of the nearest turn less than `within` away, else
/// `others`.
func assignedVoice(_ word: TimedWord, turns: TranscriptIndex<VoiceTurn>, within: Double) -> LineVoice {
    let midpoint=(word.start+word.end)/2
    // Keep all overlapping turns. A word has one label: longest overlap, then earliest turn and lexical id.
    let nearest=turns.nearestCandidates(to: midpoint).min { a,b in
        let da=turnDistance(midpoint,a), db=turnDistance(midpoint,b)
        if da != db { return da < db }
        let oa=max(0,min(word.end,a.end)-max(word.start,a.start)), ob=max(0,min(word.end,b.end)-max(word.start,b.start))
        return oa == ob ? (a.start,a.speaker) < (b.start,b.speaker) : oa > ob
    }
    guard let turn=nearest else { return .others }
    let distance=turnDistance(midpoint,turn)
    return distance == 0 || distance < within ? .diarized(turn.speaker) : .others
}
/// R20: whether a microphone line is echo of the system words near it, word by word, within the margin.
func isEcho(_ line: LineDraft, otherWords: TranscriptIndex<TimedWord>, p: TranscriptParameters) -> Bool {
    let mine=normalizedWords(line.text)
    guard !mine.isEmpty else { return false }
    let margin=mine.count == 1 ? p.echoMarginOneWordSeconds : p.echoMarginSeconds
    let near=Set(otherWords.echoCandidates(for: line, margin: margin)
        .filter { $0.start < line.end+margin && line.start < $0.end+margin }.flatMap { normalizedWords($0.text) })
    let shared=mine.filter { near.contains($0) }.count
    return mine.count == 1 ? shared == 1 : Double(shared)/Double(mine.count) >= p.echoShare
}
/// R18 to R21 and R24: the whole transcript. In a call the microphone is Me and the computer's sound is told apart by
/// `turns`; in a room recording (`room`) the microphone is told apart by `turns` with no distance limit and the
/// computer's sound is one more person.
public func buildTranscript(microphone: [TimedWord], system: [TimedWord], turns: [VoiceTurn], room: Bool,
                            parameters: TranscriptParameters, fingerprint: String, meName: String,
                            personName: (Int)->String) -> BuiltTranscript {
    let voices = TranscriptIndex(turns)
    let mine=draftLines(microphone.map { (room ? assignedVoice($0,turns:voices,within:.infinity) : .me,$0) },parameters)
    let others=draftLines(system.map { (room ? .others : assignedVoice($0,turns:voices,within:parameters.assignWithinSeconds),$0) },parameters)
    let echoWords = TranscriptIndex(mine.isEmpty ? [] : system)
    let kept = mine.filter { !isEcho($0,otherWords:echoWords,p:parameters) }
    let all=(kept+others).enumerated().sorted { a,b in a.element.start == b.element.start ? a.offset < b.offset : a.element.start < b.element.start }.map(\.element)
    var speakers: [NoteSpeaker] = []
    if !room && (!kept.isEmpty || system.isEmpty) { speakers.append(NoteSpeaker(id:"me",name:meName,color:0,isMe:true,voicePrint:nil)) }
    var ids: [LineVoice:String] = [:]
    var lines: [NoteLine] = []
    for draft in all {
        let id: String
        if draft.voice == .me { id="me" }
        else if let known=ids[draft.voice] { id=known }
        else {
            let number=ids.count+(room ? 1 : 2);id="p\(number)";ids[draft.voice]=id
            var stored: StoredVoicePrint?
            if case .diarized(let label)=draft.voice { stored=storedPrint(turns,speaker:label,fingerprint:fingerprint,isMe:false) }
            speakers.append(NoteSpeaker(id:id,name:personName(number),color:number-1,isMe:false,voicePrint:stored))
        }
        lines.append(NoteLine(id:"l\(lines.count+1)",speaker:id,startMs:Int64((draft.start*1000).rounded()),endMs:Int64((draft.end*1000).rounded()),text:draft.text))
    }
    // R24 is independent of call-vs-room inference.
    if lines.isEmpty { speakers=[NoteSpeaker(id:"me",name:meName,color:0,isMe:true,voicePrint:nil)] }
    return BuiltTranscript(speakers:speakers,lines:lines)
}
