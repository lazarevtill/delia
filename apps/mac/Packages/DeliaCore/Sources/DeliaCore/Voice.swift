// Voice prints, the merging of voices and remembered voices (docs/specs/voice-prints.md R1 to R7): pure math over
// whatever vectors the caller's embedding model gives. Vectors of different sizes are never compared.
import Foundation

/// A stretch of audio where one voice speaks, in seconds on the recording's timeline, with its print when it has one.
public struct VoiceTurn: Sendable, Equatable {
    public var speaker: String
    public var start: Double
    public var end: Double
    public var print: [Float]?
    public init(speaker: String, start: Double, end: Double, print: [Float]? = nil) {
        self.speaker = speaker; self.start = start; self.end = end; self.print = print
    }
}
/// R2's thresholds: `fragmentLongestSeconds`, `fragmentTotalSeconds` and `fragmentShare`.
public struct FragmentParameters: Sendable {
    public let longest: Double, total: Double, share: Double
    public init(longest: Double, total: Double, share: Double) { self.longest = longest; self.total = total; self.share = share }
}
/// `values` scaled to unit length, unchanged when its norm is zero.
public func voiceUnit(_ values: [Float]) -> [Float] {
    let norm = sqrt(values.reduce(0.0) { $0 + Double($1)*Double($1) })
    return norm == 0 ? values : values.map { Float(Double($0)/norm) }
}
/// R1: the print of an embedding, or nil when a component is not finite.
public func printOf(_ values: [Float]) -> [Float]? { values.allSatisfy(\.isFinite) ? voiceUnit(values) : nil }
/// R1: the part of a turn its print is taken from, its first `maximum` seconds; nil for a turn shorter than `minimum`.
public func printSpan(_ turn: VoiceTurn, minimum: Double, maximum: Double) -> Range<Double>? {
    guard turn.end - turn.start >= minimum else { return nil }
    return turn.start..<min(turn.end, turn.start + maximum)
}
/// R3: the unit mean of a voice's prints weighted by turn length; nil with no printed turn or prints of different sizes.
public func voiceCentroid(_ turns: [VoiceTurn], speaker: String) -> [Float]? {
    var sum: [Double]?
    for t in turns where t.speaker == speaker {
        guard let p = t.print else { continue }
        if sum == nil { sum = Array(repeating: 0, count: p.count) }
        guard sum!.count == p.count else { return nil }
        for i in p.indices { sum![i] += Double(p[i])*max(0,t.end-t.start) }
    }
    return sum.map { voiceUnit($0.map(Float.init)) }
}
/// The cosine of two prints; nil when their sizes differ, either is empty or a component is not finite.
public func voiceCosine(_ a: [Float], _ b: [Float]) -> Double? {
    guard a.count == b.count, !a.isEmpty, a.allSatisfy(\.isFinite), b.allSatisfy(\.isFinite) else { return nil }
    return zip(voiceUnit(a), voiceUnit(b)).reduce(0) { $0 + Double($1.0)*Double($1.1) }
}
/// How far `time` is from the turn: 0 inside it.
public func turnDistance(_ time: Double, _ turn: VoiceTurn) -> Double { max(0, turn.start-time, time-turn.end) }
/// R2: each turn of a voice that is not solid moves to a solid voice, by print to the most alike centroid when every
/// solid voice has one, else to the voice of the nearest solid turn; turn times never change.
public func mergingFragments(_ turns: [VoiceTurn], parameters p: FragmentParameters) -> [VoiceTurn] {
    let names = Set(turns.map(\.speaker)).sorted()
    let speech = turns.reduce(0) { $0 + max(0,$1.end-$1.start) }
    let solid = names.filter { name in
        let durations = turns.filter { $0.speaker == name }.map { max(0,$0.end-$0.start) }
        return (durations.max() ?? 0) >= p.longest || durations.reduce(0,+) >= max(p.total,p.share*speech)
    }
    guard !solid.isEmpty, solid.count < names.count else { return turns }
    let centers = Dictionary(uniqueKeysWithValues: solid.compactMap { name in voiceCentroid(turns,speaker:name).map { (name,$0) } })
    return turns.map { turn in
        guard !solid.contains(turn.speaker) else { return turn }
        var moved = turn
        if let print = turn.print, centers.count == solid.count {
            var ranked: [(String,Double)] = []
            for name in solid { if let score = voiceCosine(print,centers[name]!) { ranked.append((name,score)) } }
            ranked.sort { a,b in a.1 == b.1 ? a.0 < b.0 : a.1 > b.1 }
            if let first = ranked.first { moved.speaker = first.0; return moved }
        }
        let midpoint = (turn.start+turn.end)/2
        if let near = turns.enumerated().filter({solid.contains($0.element.speaker)}).min(by: {
            let a = turnDistance(midpoint,$0.element), b = turnDistance(midpoint,$1.element)
            return a == b ? $0.offset < $1.offset : a < b
        }) { moved.speaker = near.element.speaker }
        return moved
    }
}
/// R6: the voices of each part joined to earlier voices, most alike pair first against the centroids so far, at most
/// one voice of a part per earlier voice; any other voice becomes `<part>:<voice>`.
public func linkingParts(_ parts: [[VoiceTurn]], similarity: Double) -> [VoiceTurn] {
    var all: [VoiceTurn] = []
    for (index,part) in parts.enumerated() {
        let names = Set(part.map(\.speaker)).sorted(), earlier = Set(all.map(\.speaker)).sorted()
        var pairs: [(score: Double,voice: String,prior: String)] = []
        for name in names {
            guard let c = voiceCentroid(part,speaker:name) else { continue }
            for prior in earlier {
                if let p = voiceCentroid(all,speaker:prior), let score = voiceCosine(c,p), score >= similarity { pairs.append((score,name,prior)) }
            }
        }
        pairs.sort { a,b in a.score == b.score ? (a.voice,a.prior) < (b.voice,b.prior) : a.score > b.score }
        var joined: [String:String] = [:], taken: Set<String> = []
        for p in pairs where joined[p.voice] == nil && !taken.contains(p.prior) { joined[p.voice] = p.prior; taken.insert(p.prior) }
        all += part.map { t in var t = t; t.speaker = joined[t.speaker] ?? "\(index):\(t.speaker)"; return t }
    }
    return all
}
/// R4: each component × 32767, rounded half away from zero and clamped to −32767…32767.
public func quantizeQ15(_ values: [Float]) -> [Int] { values.map { Int(max(-32767,min(32767,(Double($0)*32767).rounded(.toNearestOrAwayFromZero)))) } }
/// R4: a speaker's stored print, its centroid in q15 with the embedding model's fingerprint; never for Me.
public func storedPrint(_ turns: [VoiceTurn], speaker: String, fingerprint: String, isMe: Bool) -> StoredVoicePrint? {
    guard !isMe, let p = voiceCentroid(turns,speaker:speaker), p.allSatisfy(\.isFinite) else { return nil }
    return StoredVoicePrint(model:fingerprint,q15:quantizeQ15(p))
}

// Remembered voices (R7): the math alone, with the app's print fingerprint passed in.

/// R7: a print a remembered voice keeps, a speaker's stored print (R4) with the note it came from, the speaker's id there and
/// the call's start.
public struct RememberedPrint: Codable, Sendable, Equatable {
    public var note: String
    public var speaker: String
    public var startMs: Int64
    public var model: String
    public var q15: [Int]
    public init(note: String, speaker: String, startMs: Int64, model: String, q15: [Int]) {
        self.note = note; self.speaker = speaker; self.startMs = startMs; self.model = model; self.q15 = q15
    }
}
/// R7: a voice Delia remembers, under a name the user gave.
public struct StoredVoice: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var prints: [RememberedPrint]
    public init(id: String, name: String, prints: [RememberedPrint]) { self.id = id; self.name = name; self.prints = prints }
}
/// R7: the unit mean of the prints of `model`, each read as q15 / 32767 with equal weight; nil with none, prints of
/// different sizes or a zero mean.
public func voiceCentroid(prints: [RememberedPrint], model: String) -> [Float]? {
    var sum: [Double]?
    for p in prints where p.model == model {
        if sum == nil { sum = Array(repeating: 0, count: p.q15.count) }
        guard sum!.count == p.q15.count else { return nil }
        for i in p.q15.indices { sum![i] += Double(p.q15[i])/32767 }
    }
    guard let sum else { return nil }
    let norm = sqrt(sum.reduce(0) { $0 + $1*$1 })
    return norm > 0 ? sum.map { Float($0/norm) } : nil
}
