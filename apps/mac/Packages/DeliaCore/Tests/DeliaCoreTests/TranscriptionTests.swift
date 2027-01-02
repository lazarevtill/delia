// Replays the shared recording and voice-print fixtures and the Mac live and transcript fixtures strictly: an unknown or
// missing key, a wrong type, an omitted nullable field, an empty case list or trace, an unknown rule and a missing or
// extra file all throw BadFixture (docs/specs/recording.md and docs/specs/voice-prints.md, section Fixtures).
import CoreFoundation
import Foundation
import Testing
@testable import DeliaCore
private let fixtureRoot = (0..<7).reduce(URL(filePath:#filePath)) { p,_ in p.deletingLastPathComponent() }
private enum BadFixture: Error { case shape }
private struct J {
    let value: Any
    init(_ value: Any) { self.value=value }
    func object(_ keys: Set<String>, optional: Set<String> = []) throws -> [String:J] {
        guard let d=value as? [String:Any], keys.isSubset(of:Set(d.keys)), Set(d.keys).isSubset(of:keys.union(optional)) else {throw BadFixture.shape}
        return d.mapValues(J.init)
    }
    func array() throws -> [J] {guard let a=value as? [Any] else {throw BadFixture.shape};return a.map(J.init)}
    func string() throws -> String {guard let s=value as? String else {throw BadFixture.shape};return s}
    func bool() throws -> Bool {guard let n=value as? NSNumber, CFGetTypeID(n)==CFBooleanGetTypeID() else {throw BadFixture.shape};return n.boolValue}
    func number() throws -> Double {guard let n=value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {throw BadFixture.shape};return n.doubleValue}
    func integer() throws -> Int {let n=try number();guard n.rounded(.towardZero)==n, n>=Double(Int.min), n<Double(Int.max) else {throw BadFixture.shape};return Int(n)}
    var null: Bool {value is NSNull}
}
private func check(_ ok: Bool) throws {guard ok else {throw BadFixture.shape}}
private func jsonFiles(_ folder: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter{$0.pathExtension=="json"}
}
/// A fixture file whose `rules` is a non-empty list of rules of its spec: R1 to R`last`.
private func read(_ file: URL, rules last: Int) throws -> J {
    let raw=try JSONSerialization.jsonObject(with:Data(contentsOf:file))
    guard let d=raw as? [String:Any],let rules=d["rules"] as? [String],!rules.isEmpty,
          rules.allSatisfy({(1...last).map{"R\($0)"}.contains($0)}) else {throw BadFixture.shape}
    return J(raw)
}
// The rules of docs/specs/recording.md, and those of docs/specs/voice-prints.md its voice-prints fixtures pin (R7 to R9 are
// the voices fixtures', VoicesTests.swift).
private let recordingRules=40, voicePrintRules=6
private func status(_ j:J) throws -> NoteStatus {guard let s=NoteStatus(rawValue:try j.string()) else {throw BadFixture.shape};return s}
private func stage(_ j:J) throws -> PipelineStage {
    guard let d=j.value as? [String:Any],let t=d["type"] as? String else {throw BadFixture.shape}
    let o=try j.object(t=="transcribing" ? ["type","source","chunk"] : ["type"])
    switch t {
    case "recording":return .recording
    case "preparing":return .preparing
    case "transcribing":return try .transcribing(o["source"]!.integer(),o["chunk"]!.integer())
    case "diarizing":return .diarizing
    case "saving":return .saving
    case "deletingAudio":return .deletingAudio
    case "done":return .done
    case "failed":return .failed
    default:throw BadFixture.shape
    }
}
private func event(_ j:J) throws -> PipelineEvent {
    guard let d=j.value as? [String:Any],let t=d["type"] as? String else {throw BadFixture.shape}
    let keys:Set<String>
    switch t {case "audioPrepared":keys=["type","silent","diarize"];case "chunkDone":keys=["type","source","chunk"];case "stepFailed":keys=["type","code","detail"];default:keys=["type"]}
    let o=try j.object(keys)
    switch t {
    case "stop":return .stop
    case "retry":return .retry
    case "audioPrepared":return try .audioPrepared(o["silent"]!.array().map {try $0.array().map {try $0.bool()}},diarize:o["diarize"]!.bool())
    case "chunkDone":return try .chunkDone(o["source"]!.integer(),o["chunk"]!.integer())
    case "diarized":return .diarized
    case "saved":return .saved
    case "audioDeleted":return .audioDeleted
    case "stepFailed":return try .stepFailed(o["code"]!.string(),o["detail"]!.string())
    default:throw BadFixture.shape
    }
}
private func effect(_ j:J) throws -> PipelineEffect {
    guard let d=j.value as? [String:Any],let t=d["type"] as? String else {throw BadFixture.shape}
    let o=try j.object(t=="decode" ? ["type","source","chunk"] : t=="markFailed" ? ["type","code","detail"] : ["type"])
    switch t {
    case "markProcessing":return .markProcessing
    case "prepareAudio":return .prepareAudio
    case "decode":return try .decode(o["source"]!.integer(),o["chunk"]!.integer())
    case "diarize":return .diarize
    case "saveReady":return .saveReady
    case "deleteAudio":return .deleteAudio
    case "markFailed":return try .markFailed(o["code"]!.string(),o["detail"]!.string())
    default:throw BadFixture.shape
    }
}
private func words(_ j:J) throws -> [TimedWord] {
    try j.array().map {let o=try $0.object(["text","start","end"]);return try TimedWord(text:o["text"]!.string(),start:o["start"]!.number(),end:o["end"]!.number())}
}
private func replayRecording(_ folder: URL) throws {
    var seen:Set<String>=[]
    for file in try jsonFiles(folder) {
        seen.insert(file.lastPathComponent);let root=try read(file,rules:recordingRules)
        if file.lastPathComponent=="auto-language.json" {
            let o=try root.object(["rules","detectSeconds","cyrillicShare","cases"]);let cases=try o["cases"]!.array();try check(!cases.isEmpty)
            for c in cases {let c=try c.object(["name","words","enough","russian"]);_=try c["name"]!.string();let w=try words(c["words"]!);#expect(try heardEnough(w,detectSeconds:o["detectSeconds"]!.number())==c["enough"]!.bool());#expect(try soundsRussian(w,detectSeconds:o["detectSeconds"]!.number(),cyrillicShare:o["cyrillicShare"]!.number())==c["russian"]!.bool())}
        } else if file.lastPathComponent=="start-stages.json" {
            let o=try root.object(["rules","cases"]);let cases=try o["cases"]!.array();try check(!cases.isEmpty)
            // A draft is a Windows note status; the Mac has none.
            for c in cases {let c=try c.object(["status","stage"]);if try c["status"]!.string()=="draft" {continue};#expect(try Pipeline(status:status(c["status"]!)).stage==stage(c["stage"]!))}
        } else if file.lastPathComponent=="retention.json" {
            let o=try root.object(["rules","cases"]);let cases=try o["cases"]!.array();try check(!cases.isEmpty)
            for c in cases {
                let c=try c.object(["name","budget","notes","swept"]);_=try c["name"]!.string()
                let notes=try c["notes"]!.array().map {n in let n=try n.object(["id","startMs","status","bytes"],optional:["stuck"]);return try RetainedAudio(id:n["id"]!.string(),startMs:Int64(n["startMs"]!.integer()),status:status(n["status"]!),bytes:Int64(n["bytes"]!.integer()),stuck:n["stuck"]?.bool() ?? false)}
                #expect(try retentionOrder(notes,budget:Int64(c["budget"]!.integer()))==c["swept"]!.array().map{try $0.string()})
            }
        } else if ["island.json","pause.json","sleep.json","tray-menu.json"].contains(file.lastPathComponent) {
            // Windows only: its island, its WAV through a pause and a sleep (the Mac's is in mac-capture) and its tray menu.
        } else {
            let o=try root.object(["rules","status","start","trace"]);var p=try Pipeline(status:status(o["status"]!))
            #expect(try p.stage==stage(o["start"]!));let trace=try o["trace"]!.array();try check(!trace.isEmpty)
            for entry in trace {let e=try entry.object(["event","effects","stage"]);#expect(try p.handle(event(e["event"]!))==e["effects"]!.array().map(effect));#expect(try p.stage==stage(e["stage"]!))}
        }
    }
    try check(Set(["all-silent-diarize.json","all-silent.json","auto-language.json","delete-fails.json","diarize.json","failed-chunk.json","failed-diarize.json","failed-prepare.json","failed-save.json","happy-path.json","island.json","muted-start.json","no-audio.json","one-source.json","pause.json","retention.json","retry.json","silence.json","sleep.json","start-stages.json","stray-events.json","tray-menu.json"])==seen)
}
// spec: recording R1 R2 R3 R4 R5 R6 R7 R8 R9 R10 R11 R12 R29 R31
@Test func everyRecordingFixture() throws {
    try replayRecording(fixtureRoot.appending(path:"shared/fixtures/recording"))
}
// spec: recording R20 R21 R24 R29
@Test func echoUsesNearbyWordsAndAutoDoesNotInventEnglish() {
    let p=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
    let mine=[TimedWord(text:"yes",start:25,end:25.2)]
    let system=[TimedWord(text:"yes",start:0,end:0.2)]+(1...30).map {TimedWord(text:"word",start:Double($0),end:Double($0)+0.2)}
    let result=buildTranscript(microphone:mine,system:system,turns:[],room:false,parameters:p,fingerprint:"",meName:"Me",personName:{"Person \($0)"})
    #expect(result.lines.contains{$0.speaker=="me" && $0.text=="yes"})
    #expect(autoLabel(microphone:[],system:[TimedWord(text:"hola",start:0,end:1)],detectSeconds:20,cyrillicShare:0.6) == .und)
}
// spec: recording R12
@Test func fixtureSchemaRejectsUnknownMissingAndWrongTypes() {
    #expect(throws:BadFixture.self) {try J(["type":"stop","extra":0]).object(["type"])}
    #expect(throws:BadFixture.self) {try J(["type":"decode"]).object(["type","source","chunk"])}
    #expect(throws:BadFixture.self) {try J(true).number()}
    #expect(throws:BadFixture.self) {try J(1).bool()}
    #expect(throws:BadFixture.self) {try J(1.5).integer()}
}
private func vector(_ j:J) throws -> [Float]? {j.null ? nil : try j.array().map{Float(try $0.number())}}
private func turns(_ j:J) throws -> [VoiceTurn] {
    try j.array().map {let t=try $0.object(["speaker","start","end","print"]);return try VoiceTurn(speaker:t["speaker"]!.string(),start:t["start"]!.number(),end:t["end"]!.number(),print:vector(t["print"]!))}
}
private func close(_ a:[Float]?,_ b:[Float]?) -> Bool {
    guard let a,let b else {return a==nil && b==nil}
    return a.count==b.count && zip(a,b).allSatisfy{abs($0-$1)<=1e-6}
}
private func replayVoicePrints(_ folder: URL) throws {
    var seen:Set<String>=[]
    for file in try jsonFiles(folder) {
        let j=try read(file,rules:voicePrintRules);let name=file.lastPathComponent;seen.insert(name)
        switch name {
        case "prints.json":
            let o=try j.object(["rules","params","spans","embeddings"]),p=try o["params"]!.object(["min_print_s","print_max_s"])
            let spans=try o["spans"]!.array(),embeddings=try o["embeddings"]!.array();try check(!spans.isEmpty && !embeddings.isEmpty)
            for span in spans {
                let s=try span.object(["start","end","span"]),t=try VoiceTurn(speaker:"a",start:s["start"]!.number(),end:s["end"]!.number())
                let actual=try printSpan(t,minimum:p["min_print_s"]!.number(),maximum:p["print_max_s"]!.number())
                if s["span"]!.null {#expect(actual==nil)} else {let expected=try s["span"]!.array().map{try $0.number()};guard expected.count==2 else {throw BadFixture.shape};#expect(actual?.lowerBound==expected[0] && actual?.upperBound==expected[1])}
            }
            for embedding in embeddings {
                let e=try embedding.object(["embedding","print"])
                let values=try e["embedding"]!.array().map{$0.null ? Float.nan : Float(try $0.number())}
                #expect(try close(printOf(values),vector(e["print"]!)))
            }
        case "centroid.json":
            let o=try j.object(["rules","cases"]);let cases=try o["cases"]!.array();try check(!cases.isEmpty)
            for c in cases {let c=try c.object(["speaker","turns","expected"]);#expect(try close(voiceCentroid(turns(c["turns"]!),speaker:c["speaker"]!.string()),vector(c["expected"]!)))}
        case "q15.json":
            let o=try j.object(["rules","cases"]);let cases=try o["cases"]!.array();try check(!cases.isEmpty)
            for c in cases {let c=try c.object(["unit","q15"]);let v=try #require(try vector(c["unit"]!));#expect(try quantizeQ15(v)==c["q15"]!.array().map{try $0.integer()})}
        default:
            if name.hasPrefix("link-") {
                let o=try j.object(["rules","min_similarity","parts","expected"])
                let parts=try o["parts"]!.array().map(turns);try check(!parts.isEmpty)
                #expect(try linkingParts(parts,similarity:o["min_similarity"]!.number()).map(\.speaker)==o["expected"]!.array().map{try $0.string()})
            } else {
                let o=try j.object(["rules","params","turns","expected"]),p=try o["params"]!.object(["longest_s","total_s","share"])
                let parameters=try FragmentParameters(longest:p["longest_s"]!.number(),total:p["total_s"]!.number(),share:p["share"]!.number())
                let given=try turns(o["turns"]!);try check(!given.isEmpty)
                #expect(try mergingFragments(given,parameters:parameters).map(\.speaker)==o["expected"]!.array().map{try $0.string()})
            }
        }
    }
    try check(Set(["centroid.json","link-centroid-so-far.json","link-new-voices.json","link-one-per-part.json","link-same-voices.json","merge-by-centroid.json","merge-by-print.json","merge-by-time.json","merge-solid-by-total.json","merge-without-centroid.json","no-solid-voice.json","prints.json","q15.json"])==seen)
}
// spec: voice-prints R1 R2 R3 R4 R5 R6
@Test func everyVoicePrintFixture() throws {
    try replayVoicePrints(fixtureRoot.appending(path:"shared/fixtures/voice-prints"))
}
private func voicePrint(_ j:J) throws -> StoredVoicePrint? {
    if j.null {return nil}
    let p=try j.object(["model","q15"]);return try StoredVoicePrint(model:p["model"]!.string(),q15:p["q15"]!.array().map{try $0.integer()})
}
private func speaker(_ j:J) throws -> NoteSpeaker {
    let s=try j.object(["id","name","color","isMe","voicePrint"])
    return try NoteSpeaker(id:s["id"]!.string(),name:s["name"]!.string(),color:s["color"]!.integer(),isMe:s["isMe"]!.bool(),voicePrint:voicePrint(s["voicePrint"]!))
}
private func line(_ j:J) throws -> NoteLine {
    let l=try j.object(["id","speaker","startMs","endMs","text"])
    return try NoteLine(id:l["id"]!.string(),speaker:l["speaker"]!.string(),startMs:Int64(l["startMs"]!.integer()),endMs:Int64(l["endMs"]!.integer()),text:l["text"]!.string())
}
private func replayMacTranscript(_ folder: URL) throws {
    let files=try jsonFiles(folder);try check(files.map(\.lastPathComponent)==["build.json"])
    let o=try read(files[0],rules:recordingRules).object(["rules","params","fingerprint","cases"])
    let p=try o["params"]!.object(["pauseSeconds","maxLineSeconds","assignWithinSeconds","echoMarginSeconds","echoMarginOneWordSeconds","echoShare"])
    let parameters=try TranscriptParameters(pauseSeconds:p["pauseSeconds"]!.number(),maxLineSeconds:p["maxLineSeconds"]!.number(),
        assignWithinSeconds:p["assignWithinSeconds"]!.number(),echoMarginSeconds:p["echoMarginSeconds"]!.number(),
        echoMarginOneWordSeconds:p["echoMarginOneWordSeconds"]!.number(),echoShare:p["echoShare"]!.number())
    let fingerprint=try o["fingerprint"]!.string(),cases=try o["cases"]!.array();try check(!cases.isEmpty)
    for c in cases {
        let c=try c.object(["name","room","microphone","system","turns","speakers","lines"]),name=try c["name"]!.string()
        let built=try buildTranscript(microphone:words(c["microphone"]!),system:words(c["system"]!),turns:turns(c["turns"]!),room:c["room"]!.bool(),
            parameters:parameters,fingerprint:fingerprint,meName:"Me",personName:{"Person \($0)"})
        #expect(try built.speakers==c["speakers"]!.array().map(speaker),"\(name)")
        #expect(try built.lines==c["lines"]!.array().map(line),"\(name)")
    }
}
// spec: recording R18 R19 R20 R21 R24
// spec: voice-prints R4
@Test func everyMacTranscriptFixture() throws {
    try replayMacTranscript(fixtureRoot.appending(path:"shared/fixtures/mac-transcript"))
}

/// A short turn can end before an earlier, longer one. Inside, outside and between turns the same ties apply.
// spec: recording R19 R33
@Test func speakerLookupKeepsOverlapsEqualDistancesAndStrictLimits() {
    let turns = [
        VoiceTurn(speaker: "later", start: 14, end: 16),
        VoiceTurn(speaker: "short", start: 6, end: 7),
        VoiceTurn(speaker: "b", start: 1, end: 10),
        VoiceTurn(speaker: "a", start: 1, end: 9),
        VoiceTurn(speaker: "early", start: 0, end: 2)
    ]
    let index = TranscriptIndex(turns)
    func voice(_ start: Double, _ end: Double, within: Double = 2) -> LineVoice {
        assignedVoice(TimedWord(text: "yes", start: start, end: end), turns: index, within: within)
    }
    #expect(voice(6, 8) == .diarized("a"))
    #expect(voice(8, 10) == .diarized("b"))
    #expect(voice(12, 12) == .others)
    #expect(voice(12, 12, within: .infinity) == .diarized("b"))
    #expect(voice(8, 16, within: .infinity) == .diarized("b"))
    #expect(voice(0, 0, within: 0) == .diarized("early"))
    #expect(voice(18, 18, within: .infinity) == .diarized("later"))
}

// spec: recording R20
@Test func nearbyWordsCanOverlapAndArriveOutOfOrderButTheMarginIsStrict() {
    let p = TranscriptParameters(pauseSeconds: 1, maxLineSeconds: 30, assignWithinSeconds: 1,
        echoMarginSeconds: 2, echoMarginOneWordSeconds: 1, echoShare: 0.6)
    let words = [TimedWord(text: "right", start: 12, end: 13), TimedWord(text: "left", start: 6, end: 9),
                 TimedWord(text: "long", start: 1, end: 11), TimedWord(text: "short", start: 7, end: 8)]
    let index = TranscriptIndex(words)
    func echo(_ text: String) -> Bool {
        isEcho(LineDraft(voice: .me, start: 10, end: 11, text: text), otherWords: index, p: p)
    }
    #expect(echo("long"))
    #expect(!echo("left"))
    #expect(!echo("right"))
    #expect(echo("left right"))
    #expect(!echo("long short"))
}
/// Prints tie by label. Equal time distances keep the first solid turn in the original input.
// spec: voice-prints R2 R3
@Test func fragmentsUseOriginalSolidTurnsAndDeterministicTies() {
    let turns = [
        VoiceTurn(speaker: "z", start: 0, end: 4, print: [1, 0]),
        VoiceTurn(speaker: "brief", start: 5, end: 6),
        VoiceTurn(speaker: "a", start: 7, end: 11, print: [0, 1]),
        VoiceTurn(speaker: "brief", start: 12, end: 13, print: [1, 1])
    ]
    let result = mergingFragments(turns, parameters: .init(longest: 3, total: 20, share: 0.1))
    #expect(result.map(\.speaker) == ["z", "z", "a", "a"])
    #expect(result.map(\.print) == turns.map(\.print))
}

// spec: voice-prints R3 R5 R6
@Test func printsOfDifferentSizesAreNeverCompared() {
    #expect(voiceCosine([1,0],[1,0,0])==nil)
    #expect(voiceCentroid([VoiceTurn(speaker:"a",start:0,end:2,print:[1,0]),VoiceTurn(speaker:"a",start:2,end:4,print:[1,0,0])],speaker:"a")==nil)
    #expect(linkingParts([[VoiceTurn(speaker:"a",start:0,end:2,print:[1,0])],[VoiceTurn(speaker:"b",start:0,end:2,print:[1,0,0])]],similarity:0.5).map(\.speaker)==["0:a","1:b"])
}
// spec: voice-prints R10
@Test func everyVoiceMergeFixture() throws {
    let file=fixtureRoot.appending(path:"shared/fixtures/voice-merge/merge-alike.json")
    let o=try read(file,rules:10).object(["rules","cases"]),cases=try o["cases"]!.array();try check(!cases.isEmpty)
    for c in cases {
        let c=try c.object(["name","min_similarity","turns","expected"]),name=try c["name"]!.string(),before=try turns(c["turns"]!)
        let after=mergingAlike(before,similarity:try c["min_similarity"]!.number())
        #expect(try after.map(\.speaker)==c["expected"]!.array().map{try $0.string()},"\(name)")
        #expect(zip(after,before).allSatisfy{$0.start==$1.start && $0.end==$1.end && $0.print==$1.print},"\(name)")
    }
    #expect(mergingAlike([VoiceTurn(speaker:"a",start:0,end:2,print:[1,0]),VoiceTurn(speaker:"b",start:2,end:4,print:[1,0,0])],similarity:0).map(\.speaker)==["a","b"])
}
// spec: recording R34
@Test func liveLinesKeepTheirSourceInTheirIDs() {
    let p=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
    var transcript=LiveTranscript()
    _=transcript.accept([TimedWord(text:"a",start:0,end:0.5),TimedWord(text:"b",start:0.6,end:1)],window:LiveDecision(start:0,end:16000,silent:false))
    let words=transcript.accept([TimedWord(text:"c",start:1.2,end:1.5)],window:LiveDecision(start:16000,end:32000,silent:false))
    // Each closed window starts a line, whose id is its source and its first word's id.
    #expect(liveLines(words,source:.microphone,parameters:p).map(\.id)==["live-microphone-0","live-microphone-2"])
    #expect(liveLines(words,source:.system,parameters:p).map(\.id)==["live-system-0","live-system-2"])
    #expect(liveLines(words,source:.microphone,parameters:p).map(\.speaker)==["me","me"])
    #expect(liveLines(words,source:.system,parameters:p).map(\.speaker)==["others","others"])
    #expect(liveSpeakers(me:"Me",others:"Others").map(\.id)==["me","others"])
}
// spec: recording R34
@Test func liveWindowOverlappingAcceptedWordsAddsOnlyTheLaterOnes() {
    var transcript=LiveTranscript()
    _=transcript.accept([TimedWord(text:"a",start:0.5,end:0.8)],window:LiveDecision(start:0,end:16000,silent:false))
    // A window that starts inside the accepted one, as one decoded again after its publication failed before the
    // window was consumed: the accepted word is not added twice and the later word is not lost.
    let words=transcript.accept([TimedWord(text:"a",start:0.5,end:0.8),TimedWord(text:"b",start:1.5,end:1.8)],window:LiveDecision(start:8000,end:32000,silent:false))
    #expect(words.map(\.word.text)==["a","b"]);#expect(words.map(\.id)==[0,1]);#expect(words.map(\.lineStart)==[true,true])
    #expect(transcript.accept([TimedWord(text:"b",start:1.5,end:1.8)],window:LiveDecision(start:16000,end:32000,silent:false))==words)
}
private func replayMacLive(_ folder: URL) throws {
    let files=try jsonFiles(folder);try check(files.map(\.lastPathComponent)==["decisions.json"])
    let o=try read(files[0],rules:recordingRules).object(["rules","params","cases"])
    let p=try o["params"]!.object(["intervalMs","maximumSeconds","minimumWindowSeconds","maximumLatencySeconds","pauseSeconds","minimumProgressSeconds",
        "cutSearchSeconds","cutWindowSeconds","quietPeak","minimumInputSeconds","keepSeconds","blankRecoverySeconds"])
    let config=try LiveParameters(intervalMs:p["intervalMs"]!.integer(),maximumSeconds:p["maximumSeconds"]!.number(),
        minimumWindowSeconds:p["minimumWindowSeconds"]!.number(),maximumLatencySeconds:p["maximumLatencySeconds"]!.number(),
        pauseSeconds:p["pauseSeconds"]!.number(),minimumProgressSeconds:p["minimumProgressSeconds"]!.number(),
        cutSearchSeconds:p["cutSearchSeconds"]!.number(),cutWindowSeconds:p["cutWindowSeconds"]!.number(),quietPeak:Float(p["quietPeak"]!.number()),
        minimumInputSeconds:p["minimumInputSeconds"]!.number(),keepSeconds:p["keepSeconds"]!.number(),blankRecoverySeconds:p["blankRecoverySeconds"]!.number())
    try check((try? config.validate()) != nil)
    let cases=try o["cases"]!.array();try check(!cases.isEmpty)
    for c in cases {
        let c=try c.object(["name","start","cursor","flush","audio","expected"]),name=try c["name"]!.string()
        let audio=try c["audio"]!.array().flatMap{run in
            let r=try run.object(["value","samples"]),count=try r["samples"]!.integer();try check(count>0)
            return [Float](repeating:Float(try r["value"]!.number()),count:count)
        }
        var expected:LiveDecision?
        if !c["expected"]!.null {
            let e=try c["expected"]!.object(["start","end","silent"])
            expected=try LiveDecision(start:e["start"]!.integer(),end:e["end"]!.integer(),silent:e["silent"]!.bool())
        }
        #expect(try liveDecision(start:c["start"]!.integer(),audio:audio,cursor:c["cursor"]!.integer(),config:config,flush:c["flush"]!.bool())==expected,"\(name)")
    }
}
// spec: recording R34
@Test func liveDecisionsReplayTheMacLiveFixtures() throws {
    try replayMacLive(fixtureRoot.appending(path:"shared/fixtures/mac-live"))
}
/// `root` with the value at `path` replaced by `value`; a nil value removes that key or element.
private func setting(_ root: Any, _ path: [Any], _ value: Any?) -> Any? {
    guard let key=path.first else {return value}
    let rest=Array(path.dropFirst())
    if var a=root as? [Any], let i=key as? Int {
        if let v=setting(a[i],rest,value) {a[i]=v} else {a.remove(at:i)}
        return a
    }
    var d=root as? [String:Any] ?? [:]
    d["\(key)"]=setting(d["\(key)"] ?? NSNull(),rest,value)
    return d
}
private typealias Mutation=(file: String, path: [Any], value: Any?)
/// Replays a temporary copy of the fixture folder `original` with one change in `m.file` (an empty path with a nil
/// value removes the file), expecting BadFixture, then removes the copy.
private func expectCopyRejected(_ original: URL, _ m: Mutation, _ replay: (URL) throws -> Void) throws {
    let copy=FileManager.default.temporaryDirectory.appending(path:"delia-fixtures-\(UUID().uuidString)")
    defer {do {try FileManager.default.removeItem(at:copy)} catch {Issue.record(error,"fixture copy \(copy.lastPathComponent) not removed")}}
    try FileManager.default.copyItem(at:original,to:copy)
    let file=copy.appending(path:m.file)
    if let changed=setting(try JSONSerialization.jsonObject(with:Data(contentsOf:file)),m.path,m.value) {
        try JSONSerialization.data(withJSONObject:changed).write(to:file)
    } else {try FileManager.default.removeItem(at:file)}
    #expect(throws:BadFixture.self,"\(original.lastPathComponent)/\(m.file) \(m.path)") {try replay(copy)}
}
/// Each mutation of the fixture folder `folder` is rejected, and the unchanged folder still replays.
private func expectRejected(_ folder: String, _ replay: (URL) throws -> Void, _ mutations: [Mutation]) throws {
    let original=fixtureRoot.appending(path:folder)
    for m in mutations {try expectCopyRejected(original,m,replay)}
    try replay(original)
}
@Test func malformedFixtureCopiesAreRejected() throws {
    try expectRejected("shared/fixtures/recording",replayRecording,[
        ("happy-path.json",["extra"],1),
        ("happy-path.json",["trace"],nil),
        ("happy-path.json",["trace"],[] as [Any]),
        ("happy-path.json",["status"],1),
        ("happy-path.json",["status"],"done"),
        ("happy-path.json",["rules"],[] as [Any]),
        ("happy-path.json",["rules"],["R99"]),
        ("happy-path.json",["trace",0,"event","type"],"pause"),
        ("happy-path.json",["trace",0,"event","extra"],0),
        ("happy-path.json",["trace",1,"event","silent"],[[0]]),
        ("happy-path.json",["trace",1,"stage","source"],nil),
        ("happy-path.json",["trace",0,"effects",0,"type"],"explode"),
        ("retention.json",["cases"],[] as [Any]),
        ("retention.json",["cases",0,"notes",0,"bytes"],1.5),
        ("auto-language.json",["cases",0,"words",0,"end"],nil),
        ("auto-language.json",["cases",0,"name"],123),
        ("retention.json",["cases",0,"name"],123),
        ("happy-path.json",["rules"],["R41"]),
        ("start-stages.json",[],nil),
    ])
    try expectRejected("shared/fixtures/voice-prints",replayVoicePrints,[
        ("merge-by-print.json",["turns",0,"print"],nil),
        ("merge-by-print.json",["turns",0,"extra"],0),
        ("merge-by-print.json",["turns",0,"start"],true),
        ("merge-by-print.json",["turns"],[] as [Any]),
        ("merge-by-print.json",["params","longest_s"],"3"),
        ("merge-by-print.json",["params","extra"],1),
        ("merge-by-print.json",["expected"],nil),
        ("prints.json",["spans",0,"span"],nil),
        ("prints.json",["spans",1,"span"],[4]),
        ("prints.json",["embeddings",0,"print"],nil),
        ("prints.json",["spans"],[] as [Any]),
        ("prints.json",["embeddings"],[] as [Any]),
        ("centroid.json",["cases",0,"expected"],nil),
        ("centroid.json",["cases"],[] as [Any]),
        ("q15.json",["cases",0,"q15",0],1.5),
        ("link-same-voices.json",["parts"],[] as [Any]),
        ("link-same-voices.json",["parts",0,0,"print",0],"1"),
        ("link-same-voices.json",["min_similarity"],nil),
        ("q15.json",[],nil),
        ("q15.json",["rules"],["R36"]),
        ("prints.json",["rules"],["R7"]),
    ])
    try expectRejected("shared/fixtures/mac-live",replayMacLive,[
        ("decisions.json",["params","extra"],1),
        ("decisions.json",["params","quietPeak"],nil),
        ("decisions.json",["params","maximumSeconds"],60),
        ("decisions.json",["cases"],[] as [Any]),
        ("decisions.json",["cases",0,"extra"],1),
        ("decisions.json",["cases",0,"expected"],nil),
        ("decisions.json",["cases",0,"flush"],0),
        ("decisions.json",["cases",0,"start"],0.5),
        ("decisions.json",["cases",0,"audio",0,"samples"],1.5),
        ("decisions.json",["cases",0,"audio",0,"samples"],-1),
        ("decisions.json",["cases",0,"audio",0,"value"],"0.2"),
        ("decisions.json",["cases",1,"expected","silent"],"no"),
        ("decisions.json",["cases",1,"expected","extra"],1),
        ("decisions.json",["cases",0,"name"],123),
        ("decisions.json",["rules"],["R41"]),
        ("decisions.json",[],nil),
    ])
    try expectRejected("shared/fixtures/mac-transcript",replayMacTranscript,[
        ("build.json",["fingerprint"],nil),
        ("build.json",["params","echoShare"],nil),
        ("build.json",["params","extra"],1),
        ("build.json",["cases"],[] as [Any]),
        ("build.json",["cases",0,"room"],0),
        ("build.json",["cases",0,"extra"],1),
        ("build.json",["cases",0,"microphone",0,"text"],1),
        ("build.json",["cases",5,"turns",0,"print"],nil),
        ("build.json",["cases",0,"speakers",0,"voicePrint"],nil),
        ("build.json",["cases",6,"speakers",0,"voicePrint","q15",0],1.5),
        ("build.json",["cases",0,"lines",0,"startMs"],1.5),
        ("build.json",[],nil),
        ("build.json",["rules"],["R41"]),
        ("build.json",["cases",0,"name"],123),
    ])
}
@Test func aFixtureCopyThatCannotBeRemovedIsAnIssue() throws {
    try withKnownIssue {
        // The replay removes its own copy, so the cleanup after it must fail and say so.
        try expectCopyRejected(fixtureRoot.appending(path:"shared/fixtures/mac-transcript"),("build.json",["cases"],[] as [Any])) { copy in
            try FileManager.default.removeItem(at:copy)
            throw BadFixture.shape
        }
    } matching: { issue in (issue.error as? CocoaError)?.code == .fileNoSuchFile }
}
