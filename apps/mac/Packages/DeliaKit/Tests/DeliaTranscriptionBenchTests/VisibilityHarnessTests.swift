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
        let inputs=["--microphone","/tmp/a","--system","/tmp/b"],arm=mode=="hidden-recording" ? ["--control","true"]:[]
        #expect(throws:MetricError.self){try BenchArguments([mode]+common+arm)}
        #expect(try BenchArguments([mode]+common+inputs+arm).mode==mode)
        #expect(throws:MetricError.self){try BenchArguments([mode]+common+inputs+["--seconds","60"]+arm)}
    }
    #expect(throws:MetricError.self){try BenchArguments(["hidden-recording"]+common+["--microphone","/tmp/a","--system","/tmp/b"])}
    try settings().validate()
    for change:(inout [String:Any])->Void in [{$0["recordSeconds"]=60},{$0["catchUpPositions"]=[60]},{$0["maximumUncertaintyWhPerHour"]=0.06},
        {$0["blockSeconds"]=0.2},{$0["scaleOpenTargetSeconds"]=0},{$0["quietSeconds"]=0},{$0["stopAfterSeconds"] = -0.2}] {
        #expect(throws:(any Error).self){try settings(change).validate()}
    }
}
private struct FixtureDecoder:SpeechEngine {
    let chunkPlan:ChunkPlan
    /// No words for sound below speech level, else one word ending with the audio.
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
        guard audio.contains(where:{abs($0)>=0.05}) else {return []}
        let end=offset+Double(audio.count)/16000;return [TimedWord(text:"tail",start:end-0.1,end:end)]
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
    let harness=VisibilityHarness(store:store,parameters:p,live:t.live,settings:s,factory:{FixtureDecoder(chunkPlan:plan)})
    let wav=root.appending(path:"shared/fixtures/speech/two-voices.wav")
    let cases=try await harness.cases(input:[.microphone:wav,.system:wav])
    #expect(cases.map(\.name)==["silent-tail","missing-tail","blank-tail","consumed-tail","immediate-reopen","continued-visible"])
    for item in cases {#expect(item.pass,"\(item.name)")}
    #expect(cases.first{$0.name=="blank-tail"}?.blankSamples ?? 0>0)
    #expect(cases.first{$0.name=="continued-visible"}?.lineEndLatency != nil)
}
