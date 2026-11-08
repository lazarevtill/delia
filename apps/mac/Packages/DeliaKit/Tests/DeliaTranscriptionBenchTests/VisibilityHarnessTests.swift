// The hidden-recording and catch-up harness over the real coordinator, file writer, live tail, pool and store, with
// a fixture decoder instead of a model (docs/development/hardware-tests.md#mac-transcription-bench).
import Foundation
import Testing
import DeliaCore
import DeliaSpeech
import DeliaStore
import DeliaNotes
@testable import DeliaTranscriptionBench

private let root=(0..<7).reduce(URL(filePath:#filePath)){p,_ in p.deletingLastPathComponent()}
private func settings(_ change:@escaping (inout [String:Any])->Void={_ in}) throws->BenchSettings {
    var json=try #require(JSONSerialization.jsonObject(with:Data(contentsOf:root.appending(path:"shared/config/transcription-bench-mac.json"))) as? [String:Any])
    change(&json);return try JSONDecoder().decode(BenchSettings.self,from:JSONSerialization.data(withJSONObject:json))
}
// spec: recording R34 R35
@Test func visibilityModesRejectMissingInputsAndInvalidConfiguration() throws {
    let common=["--checkout","/tmp/c","--models","/tmp/m","--work","/tmp/w","--output","/tmp/o"]
    for mode in ["hidden-recording","live-catch-up"] {
        let inputs=["--microphone","/tmp/a","--system","/tmp/b"],arm=mode=="hidden-recording" ? ["--control","true"]:["--reference","/tmp/r.words.json"]
        #expect(throws:MetricError.self){try BenchArguments([mode]+common+arm)}
        #expect(try BenchArguments([mode]+common+inputs+arm).mode==mode)
        #expect(throws:MetricError.self){try BenchArguments([mode]+common+inputs+["--seconds","60"]+arm)}
    }
    #expect(throws:MetricError.self){try BenchArguments(["hidden-recording"]+common+["--microphone","/tmp/a","--system","/tmp/b"])}
    // Catch-up reads its reference after the catch-up: without one it is refused.
    #expect(throws:MetricError.self){try BenchArguments(["live-catch-up"]+common+["--microphone","/tmp/a","--system","/tmp/b"])}
    try settings().validate()
    for change:(inout [String:Any])->Void in [{$0["recordSeconds"]=60},{$0["catchUpPositions"]=[60]},{$0["maximumUncertaintyWhPerHour"]=0.06},
        {$0["blockSeconds"]=0.2},{$0["scaleOpenTargetSeconds"]=0},{$0["quietSeconds"]=0},{$0["stopAfterSeconds"] = -0.2}] {
        #expect(throws:(any Error).self){try settings(change).validate()}
    }
}
private struct FixtureDecoder:SpeechEngine {
    let chunkPlan:ChunkPlan
    /// Reference words on the recording's timeline, given back as decoded where a window holds them.
    var words:[TimedWord]=[]
    /// No words for sound below speech level; the reference's words in the window; else one word ending with the audio.
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
        guard audio.contains(where:{abs($0)>=0.05}) else {return []}
        let end=offset+Double(audio.count)/16000,heard=words.filter{$0.start>=offset && $0.start<end}
        return heard.isEmpty ? [TimedWord(text:"tail",start:end-0.1,end:end)]:heard
    }
}
// spec: recording R34 R35; uses the real coordinator, file writer, live ring, pool and store.
@Test(.timeLimit(.minutes(2))) @MainActor func visibilityHarnessRequiresReadyMatchesWAVsAndPublishesBothSourcesOnFirstDecode() async throws {
    let work=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    defer{try? FileManager.default.removeItem(at:work)}
    let store=try NoteStore(dir:DataDir.at(work),headerLimit:262144)
    let speech=try Data(contentsOf:root.appending(path:"shared/config/speech.json"))
    let manifest=try Data(contentsOf:root.appending(path:"shared/config/models-mac.json"))
    let t=try JSONDecoder().decode(TranscriptionSettings.self,from:Data(contentsOf:root.appending(path:"shared/config/transcription-mac.json")))
    var p=try t.parameters(speechData:speech,manifestData:manifest,me:"me",person:{"person-\($0)"});p.needsDiarization=false
    var s=try settings();s.timeoutSeconds=3;s.checkMs=1
    let plan=p.chunkPlan
    let harness=VisibilityHarness(store:store,parameters:p,live:t.live,settings:s,factory:{FixtureDecoder(chunkPlan:plan)})
    let wav=root.appending(path:"shared/fixtures/speech/two-voices.wav"),inputs:[CaptureSource:URL]=[.microphone:wav,.system:wav]
    let hidden=try await harness.hidden(input:inputs,control:false,realtime:false,duration:31)
    let control=try await harness.hidden(input:inputs,control:true,realtime:false,duration:31)
    #expect(hidden.modelReady && control.modelReady);#expect(hidden.setupLoads==1 && hidden.setupDecodes==1)
    #expect(hidden.liveLoads==0 && hidden.liveDecodes==0 && hidden.liveReads==0 && hidden.liveTimerWakes==0 && hidden.publications==0)
    #expect(hidden.wavSHA256==control.wavSHA256);#expect(hidden.completeWAVs && hidden.tailSeconds==30)
    let report=try await harness.catchUp(input:inputs,positions:[31])
    #expect(report.trials.count==2);#expect(report.firstSuccessfulDecodePublishes && !report.waitedForPause)
    #expect(report.trials.allSatisfy{$0.latePublications==0 && $0.perSourceSeconds.count==2})
    #expect(report.trials.map(\.loads)==[1,0]) // reloaded, then resident
    let failing=VisibilityHarness(store:store,parameters:p,live:t.live,settings:s,factory:{throw SpeechError.modelMissing("fixture")})
    do {_=try await failing.hidden(input:inputs,control:false,realtime:false,duration:1);Issue.record("not-ready measurement accepted")}
    catch MetricError.invalid {}
}
// spec: recording R34 R35; the catch-up cases, with the real coordinator, writer, live tail, pool and store.
@Test(.timeLimit(.minutes(2))) @MainActor func catchUpCoversSilentMissingBlankConsumedReopenedAndContinuedViews() async throws {
    let work=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    defer{try? FileManager.default.removeItem(at:work)}
    let store=try NoteStore(dir:DataDir.at(work),headerLimit:262144)
    let speech=try Data(contentsOf:root.appending(path:"shared/config/speech.json"))
    let manifest=try Data(contentsOf:root.appending(path:"shared/config/models-mac.json"))
    let t=try JSONDecoder().decode(TranscriptionSettings.self,from:Data(contentsOf:root.appending(path:"shared/config/transcription-mac.json")))
    var p=try t.parameters(speechData:speech,manifestData:manifest,me:"me",person:{"person-\($0)"});p.needsDiarization=false
    var s=try settings();s.timeoutSeconds=10;s.checkMs=5;s.catchUpObserveSeconds=0.6;s.catchUpContinueSeconds=8;s.hiddenSeconds=31
    let plan=p.chunkPlan
    // The first 10 s of the R27 reference, read after the catch-up at `hiddenSeconds`.
    let reference=root.appending(path:"shared/fixtures/speech/librispeech-6930-75918")
    let truth=try JSONDecoder().decode(ReferenceWords.self,from:Data(contentsOf:reference.appendingPathExtension("words.json"))).words.filter{$0.endMs<=9_500}
    let shifted=truth.map{TimedWord(text:$0.text,start:31+Double($0.startMs)/1000,end:31+Double($0.endMs)/1000)}
    let harness=VisibilityHarness(store:store,parameters:p,live:t.live,settings:s,factory:{FixtureDecoder(chunkPlan:plan,words:shifted)})
    let wav=root.appending(path:"shared/fixtures/speech/two-voices.wav")
    let cases=try await harness.cases(input:[.microphone:wav,.system:wav],
        reference:VisibleReference(wav:reference.appendingPathExtension("wav"),seconds:10,words:truth))
    #expect(cases.map(\.name)==["silent-tail","missing-tail","blank-tail","consumed-tail","immediate-reopen","continued-visible"])
    for item in cases {#expect(item.pass,"\(item.name)")}
    #expect(cases.first{$0.name=="blank-tail"}?.blankSamples ?? 0>0)
    let perWord=try #require(cases.first{$0.name=="continued-visible"}?.perWord)
    #expect(perWord.map(\.source)==["microphone","system"])
    #expect(perWord.allSatisfy{$0.unmatched==0 && $0.matched==truth.count && ($0.p95WithOmissions ?? .infinity)<=6})
}
// spec: recording R34; each word counts at its first durable publication, per source, and an omission never passes.
@Test func visibleWordsAreScoredByTheirFirstPublicationPerSource() {
    let truth=(0..<20).map{ReferenceWord(text:"w\($0)",startMs:$0*500,endMs:$0*500+400)}
    // The system's line grows a word at a time, each published 1 s after the word ends; the last word never is.
    var notes:[(at:Double,lines:[NoteLine])]=[]
    for n in 0..<19 {
        let text=(0...n).map{"w\($0)"}.joined(separator:" "),end=Int64(10_000+n*500+400),at=10+Double(n)*0.5+1.4
        notes.append((at:at,lines:[NoteLine(id:"live-system-0",speaker:"others",startMs:10_000,endMs:end,text:text)]))
    }
    let system=scoreVisible(truth,published:notes,source:.system,offset:10,fed:10,window:1)
    #expect(system.matched==19 && system.unmatched==1)
    #expect(system.p95WithOmissions.map{abs($0-1)<1e-6}==true)
    // The microphone published nothing, so every word of it is an omission: no pooled score can hide it.
    #expect(scoreVisible(truth,published:notes,source:.microphone,offset:10,fed:10,window:1).p95WithOmissions==nil)
    // A later, repeated publication of the same lines changes no word's latency.
    let again=scoreVisible(truth,published:notes+[(at:99,lines:notes[18].lines)],source:.system,offset:10,fed:10,window:1)
    #expect(again.latency==system.latency)
    // Two more omissions push the 95th percentile onto one.
    #expect(scoreVisible(truth,published:Array(notes.prefix(17)),source:.system,offset:10,fed:10,window:1).p95WithOmissions==nil)
}
