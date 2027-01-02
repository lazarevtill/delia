// Voice prints, the merging of voices and remembered voices (docs/specs/voice-prints.md R1 to R10): pure math over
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
    let solidNames = Set(solid)
    let solidTurns = turns.filter { solidNames.contains($0.speaker) }
    let centers = Dictionary(uniqueKeysWithValues: solid.compactMap { name in voiceCentroid(turns,speaker:name).map { (name,$0) } })
    return turns.map { turn in
        guard !solidNames.contains(turn.speaker) else { return turn }
        var moved = turn
        if let print = turn.print, centers.count == solid.count {
            // Names are already sorted. The first maximum wins ties.
            var best = -Double.infinity
            for name in solid {
                if let score = voiceCosine(print,centers[name]!), score > best {
                    best = score
                    moved.speaker = name
                }
            }
            if best.isFinite { return moved }
        }
        let midpoint = (turn.start+turn.end)/2
        // The first minimum retains the input order for equally near turns.
        if let near = solidTurns.min(by: { turnDistance(midpoint,$0) < turnDistance(midpoint,$1) }) {
            moved.speaker = near.speaker
        }
        return moved
    }
}
/// R6: the voices of each part joined to earlier voices, most alike pair first against the centroids so far, at most
/// one voice of a part per earlier voice; any other voice becomes `<part>:<voice>`.
public func linkingParts(_ parts: [[VoiceTurn]], similarity: Double) -> [VoiceTurn] {
    var all: [VoiceTurn] = []
    for (index,part) in parts.enumerated() {
        let names = Set(part.map(\.speaker)).sorted()
        // Prior centroids change only between parts. Every voice in this part compares to the same set.
        let earlier = Set(all.map(\.speaker)).compactMap { prior in
            voiceCentroid(all,speaker:prior).map { (prior,$0) }
        }
        var pairs: [(score: Double,voice: String,prior: String)] = []
        for name in names where !earlier.isEmpty {
            guard let c = voiceCentroid(part,speaker:name) else { continue }
            for (prior,p) in earlier {
                if let score = voiceCosine(c,p), score >= similarity { pairs.append((score,name,prior)) }
            }
        }
        pairs.sort { a,b in a.score == b.score ? (a.voice,a.prior) < (b.voice,b.prior) : a.score > b.score }
        var joined: [String:String] = [:], taken: Set<String> = []
        for p in pairs where joined[p.voice] == nil && !taken.contains(p.prior) { joined[p.voice] = p.prior; taken.insert(p.prior) }
        all += part.map { t in var t = t; t.speaker = joined[t.speaker] ?? "\(index):\(t.speaker)"; return t }
    }
    return all
}
/// R10: persons whose centroids are at least `similarity` alike are one person, as the diarizer can split one voice into
/// several on a call's own sound: the most alike pair first, ties by name, under the name that sorts first, its centroid taken
/// again from all its turns before the next pair, until no two are that alike. A person with no centroid is never merged;
/// turn times and prints never change.
public func mergingAlike(_ turns: [VoiceTurn], similarity: Double) -> [VoiceTurn] {
    var turns = turns
    while true {
        let centers = Set(turns.map(\.speaker)).sorted().compactMap { name in voiceCentroid(turns,speaker:name).map { (name: name,center: $0) } }
        var best: (score: Double,kept: String,merged: String)?
        for (i,a) in centers.enumerated() {
            for b in centers[(i+1)...] {
                if let score = voiceCosine(a.center,b.center), score >= similarity, best.map({ score > $0.score }) ?? true { best = (score,a.name,b.name) }
            }
        }
        guard let best else { return turns }
        for i in turns.indices where turns[i].speaker == best.merged { turns[i].speaker = best.kept }
    }
}
/// R4: each component × 32767, rounded half away from zero and clamped to −32767…32767.
public func quantizeQ15(_ values: [Float]) -> [Int] { values.map { Int(max(-32767,min(32767,(Double($0)*32767).rounded(.toNearestOrAwayFromZero)))) } }
/// R4: a speaker's stored print, its centroid in q15 with the embedding model's fingerprint; never for Me.
public func storedPrint(_ turns: [VoiceTurn], speaker: String, fingerprint: String, isMe: Bool) -> StoredVoicePrint? {
    guard !isMe, let p = voiceCentroid(turns,speaker:speaker), p.allSatisfy(\.isFinite) else { return nil }
    return StoredVoicePrint(model:fingerprint,q15:quantizeQ15(p))
}

// Remembered voices (R7 to R9): the math alone, with the app's print fingerprint and `shared/config/voices.json` passed in.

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
/// `shared/config/voices.json`: the values of R8 and R9.
public struct VoicesConfig: Decodable, Sendable {
    public let similarity, margin, inviteeBonus, minSpeechSeconds: Double
    public let maxPrints, maxVoices: Int
    public init(similarity: Double, margin: Double, inviteeBonus: Double, minSpeechSeconds: Double, maxPrints: Int, maxVoices: Int) {
        self.similarity = similarity; self.margin = margin; self.inviteeBonus = inviteeBonus
        self.minSpeechSeconds = minSpeechSeconds; self.maxPrints = maxPrints; self.maxVoices = maxVoices
    }
}
/// A speaker of a note as R8 and R9 read it: whether it is Me, what its lines add up to in seconds, and its stored print.
public struct VoiceSpeaker: Sendable, Equatable {
    public var id: String
    public var isMe: Bool
    public var speechSeconds: Double
    public var print: StoredVoicePrint?
    public init(id: String, isMe: Bool, speechSeconds: Double, print: StoredVoicePrint?) {
        self.id = id; self.isMe = isMe; self.speechSeconds = speechSeconds; self.print = print
    }
}
/// R8: the name the user gave `speaker` of the note `note`, which started at `startMs`; nil for a name Delia gives. A new
/// voice of that name takes the id `newVoice`.
public struct VoiceNaming: Sendable, Equatable {
    public var note: String
    public var startMs: Int64
    public var speaker: VoiceSpeaker
    public var name: String?
    public var newVoice: String
    public init(note: String, startMs: Int64, speaker: VoiceSpeaker, name: String?, newVoice: String) {
        self.note = note; self.startMs = startMs; self.speaker = speaker; self.name = name; self.newVoice = newVoice
    }
}
/// R7: the sum of the prints of `model` as whole numbers, scaled to unit length; nil with none, prints of different sizes
/// or a sum of zeros. Summed as integers, prints that cancel give none whatever their order.
public func voiceCentroid(prints: [RememberedPrint], model: String) -> [Float]? {
    var sum: [Int]?
    for p in prints where p.model == model {
        if sum == nil { sum = Array(repeating: 0, count: p.q15.count) }
        guard sum!.count == p.q15.count else { return nil }
        for i in p.q15.indices { sum![i] += p.q15[i] }
    }
    guard let sum, sum.contains(where: { $0 != 0 }) else { return nil }
    let norm = sqrt(sum.reduce(0) { $0 + Double($1)*Double($1) })
    return sum.map { Float(Double($0)/norm) }
}
/// R8, R9: the speaker's print when it can be remembered or matched: not Me, a print of `model` and enough speech.
private func matchablePrint(_ s: VoiceSpeaker, model: String, minSpeechSeconds: Double) -> StoredVoicePrint? {
    guard !s.isMe, s.speechSeconds >= minSpeechSeconds, let print = s.print, print.model == model else { return nil }
    return print
}
/// R7: two names of voices the same, as people R1 compares names: trimmed, then ignoring case.
private func sameVoiceName(_ a: String, _ b: String) -> Bool { sameName(whiteSpaceTrimmed(a), whiteSpaceTrimmed(b)) }
/// R8: the voices once the user gave a speaker a name. Its print from that note leaves its voice; then, for a name that is
/// not blank and not Delia's, from a speaker that can be remembered, it joins the voice of that name, or a new one added
/// last. A voice left with no print is forgotten, and past `maxVoices` the one whose newest print is oldest.
public func remembering(_ voices: [StoredVoice], naming: VoiceNaming, model: String, parameters p: VoicesConfig) -> [StoredVoice] {
    var voices = voices.map { v in
        var v = v; v.prints.removeAll { $0.note == naming.note && $0.speaker == naming.speaker.id }; return v
    }
    if let name = naming.name.map(whiteSpaceTrimmed), !name.isEmpty,
       let print = matchablePrint(naming.speaker, model: model, minSpeechSeconds: p.minSpeechSeconds) {
        let i: Int
        if let found = voices.firstIndex(where: { sameVoiceName($0.name, name) }) { i = found } else {
            voices.append(StoredVoice(id: naming.newVoice, name: name, prints: [])); i = voices.count-1
        }
        var prints = voices[i].prints.filter { $0.model == model && $0.note != naming.note }
        prints.append(RememberedPrint(note: naming.note, speaker: naming.speaker.id, startMs: naming.startMs, model: model, q15: print.q15))
        prints.sort { ($0.startMs, $0.note) < ($1.startMs, $1.note) }
        voices[i].prints = Array(prints.suffix(max(0, p.maxPrints)))
    }
    // Forgotten only now, so a speaker named again under its voice's name keeps that voice and its id.
    voices.removeAll { $0.prints.isEmpty }
    func heard(_ v: StoredVoice) -> (Int64, String, String) {
        let newest = v.prints.map { ($0.startMs, $0.note) }.max { $0 < $1 }!
        return (newest.0, newest.1, v.id)
    }
    while voices.count > max(0, p.maxVoices), let oldest = voices.indices.min(by: { heard(voices[$0]) < heard(voices[$1]) }) {
        voices.remove(at: oldest)
    }
    return voices
}
/// R9: each matched speaker's guess, the id of a remembered voice; a speaker with none is left out.
public func recognising(speakers: [VoiceSpeaker], voices: [StoredVoice], people: [String], model: String,
                        parameters p: VoicesConfig) -> [String: String] {
    let centroids = voices.compactMap { v in voiceCentroid(prints: v.prints, model: model).map { (voice: v, centroid: $0) } }
    var pairs: [(score: Double, speaker: String, voice: String)] = []
    for speaker in speakers {
        guard let print = matchablePrint(speaker, model: model, minSpeechSeconds: p.minSpeechSeconds) else { continue }
        let scores = centroids.map { c in
            (voiceCosine(print.q15.map(Float.init), c.centroid) ?? -.infinity)
                + (people.contains { sameVoiceName($0, c.voice.name) } ? p.inviteeBonus : 0)
        }
        for (i, score) in scores.enumerated()
        where score >= p.similarity && scores.indices.allSatisfy({ $0 == i || score >= scores[$0]+p.margin }) {
            pairs.append((score, speaker.id, centroids[i].voice.id))
        }
    }
    pairs.sort { a, b in a.score == b.score ? (a.speaker, a.voice) < (b.speaker, b.voice) : a.score > b.score }
    var guesses: [String: String] = [:], taken: Set<String> = []
    for pair in pairs where guesses[pair.speaker] == nil && !taken.contains(pair.voice) {
        guesses[pair.speaker] = pair.voice; taken.insert(pair.voice)
    }
    return guesses
}
