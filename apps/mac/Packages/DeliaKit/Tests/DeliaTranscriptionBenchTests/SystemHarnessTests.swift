// The system bench's contracts without models, devices or real audio beyond the shared fixtures: its metrics, traces,
// arguments, refusals and the production run it drives (docs/development/hardware-tests.md#mac-transcription-bench).
import Foundation
import Testing
import Synchronization
import DeliaCore
import DeliaSpeech
import DeliaStore
@testable import DeliaAudio
import DeliaNotes
@testable import DeliaTranscriptionBench

private let root=(0..<7).reduce(URL(filePath:#filePath)){p,_ in p.deletingLastPathComponent()}
private let twoVoices=root.appending(path:"shared/fixtures/speech/two-voices.wav")
private func scratch()throws->URL {
    let url=FileManager.default.temporaryDirectory.appending(path:"delia-bench-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true);return url
}
private let transcript=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
private func parameters(_ plan:ChunkPlan)->RunParameters {
    RunParameters(engineKey:"fake",chunkPlan:plan,transcript:transcript,autoSeconds:20,cyrillicShare:0.6,callWords:5,roomWords:20,
        fingerprint:String(repeating:"a",count:64),meName:"me",activityReason:"test",personName:{"p\($0)"},needsDiarization:true)
}
private final class Decoder:SpeechEngine,Sendable {
    let chunkPlan=ChunkPlan(maxSamples:32000,quietWindow:1600,search:4000)
    let fail:Bool,hold:Mutex<Bool>
    init(fail:Bool=false,hold:Bool=false){self.fail=fail;self.hold=Mutex(hold)}
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
        while hold.withLock({$0}) {try? await Task.sleep(for:.milliseconds(5))}
        // One word ending with the audio, as speech at the end of a window would.
        let end=offset+Double(audio.count)/16000
        return fail ? nil:[TimedWord(text:"hello",start:end-0.2,end:end)]
    }
}
private func harness(_ store:NoteStore,_ decoder:Decoder,activity:ActivityHooks?=nil)->SystemHarness {
    SystemHarness(store:store,parameters:parameters(decoder.chunkPlan),budget:Int64.max,activity:activity,factory:{_ in decoder},
        diarize:{_,total,progress in await progress(total,total);return [VoiceTurn(speaker:"a",start:0,end:1)]})
}

// spec: recording R34
@Test(.timeLimit(.minutes(1))) func perWordMetricsRejectMissingSourcesAndEnforceTheBoundary() async throws {
    #expect(throws:MetricError.self){try Distribution([])}
    #expect(throws:MetricError.self){try Distribution([.nan])}
    #expect(throws:MetricError.self){try Distribution([-1])}
    #expect(try Distribution([0,1,2]).p95==2)
    let trace=LiveTrace()
    await trace.observe(.microphone,[LiveWord(id:0,word:TimedWord(text:"x",start:0,end:1))],at:2)
    do {_ = try await trace.report();Issue.record("missing system accepted")}catch MetricError.invalid{}
    await trace.observe(.system,[LiveWord(id:0,word:TimedWord(text:"x",start:0,end:1))],at:3)
    await trace.blank(64000)
    #expect(try await trace.report().sources.count==2)
    #expect(try await trace.report().droppedSamples==0)
    #expect(try await trace.report().unrecoveredBlankSamples==64000)
    await trace.gap(1)
    do {_ = try await trace.report();Issue.record("a dropped sample accepted")}catch MetricError.invalid{}
    let atBoundary=LiveReport(words:[],sources:try CaptureSource.allCases.map{SourceLatency(source:$0.rawValue,latency:try Distribution([6]))},droppedSamples:0)
    try requireLiveLatency(atBoundary,maximumSeconds:6)
    let above=LiveReport(words:[],sources:try CaptureSource.allCases.map{SourceLatency(source:$0.rawValue,latency:try Distribution([6.001]))},droppedSamples:0)
    #expect(throws:MetricError.self){try requireLiveLatency(above,maximumSeconds:6)}
}
// spec: recording R12 R35
@Test(.timeLimit(.minutes(1))) func systemTraceRejectsOutOfOrderDuplicateMissingAndUnsavedRuns() async throws {
    let trace=RunTrace(),token=RunToken(id:"1",generation:"g",languageRevision:0)
    await trace.bind(token)
    let value=RunProgress(token:token,sequence:1,stage:.preparing,completed:0,total:0)
    try await trace.progress(value)
    do {try await trace.progress(value);Issue.record("duplicate accepted")}catch MetricError.invalid{}
    do {_ = try await trace.result();Issue.record("unsaved run accepted")}catch MetricError.invalid{}
    let order=["admitted","asr-release","ready-save"]
    func marked(_ rows:[(String,Double)])->Timeline {let t=Timeline();for (name,time) in rows {t.mark(name,at:time)};return t}
    #expect(try marked([("admitted",1),("asr-release",2),("ready-save",3)]).milestones(order)["ready-save"]==3)
    #expect(throws:MetricError.self){try marked([("admitted",1),("ready-save",3)]).milestones(order)}
    #expect(throws:MetricError.self){try marked([("admitted",1),("asr-release",4),("ready-save",3)]).milestones(order)}
    #expect(throws:MetricError.self){try marked([("admitted",1),("asr-release",2),("asr-release",2),("ready-save",3)]).milestones(order)}
    #expect(throws:MetricError.self){try marked([("admitted",1),("asr-release",.nan),("ready-save",3)]).milestones(order)}
}
// spec: recording R35
@Test(.timeLimit(.minutes(1))) func terminalHandshakeCannotOverwriteAndArgumentsAreStrict() throws {
    let common=["--checkout","/c","--models","/m","--work","/w","--output","/o"]
    #expect(throws:MetricError.self){try BenchArguments(["file-run","--work","relative"])}
    #expect(throws:MetricError.self){try BenchArguments(["unknown"]+common)}
    #expect(throws:MetricError.self){try BenchArguments(["file-run"]+common+["--work","/again"])}
    #expect(throws:MetricError.self){try BenchArguments(["file-run"]+common+["--bogus","/x"])}
    #expect(throws:MetricError.self){try BenchArguments(["live-capture"]+common+["--seconds","nan"])}
    #expect(throws:MetricError.self){try BenchArguments(["live-capture"]+common+["--seconds","-1"])}
    #expect(throws:MetricError.self){try BenchArguments(["file-run"]+common+["--control","true"])}
    #expect(try BenchArguments(["live-capture"]+common+["--seconds","50","--microphone","/r"]).mode=="live-capture")
    let folder=try scratch();defer{try? FileManager.default.removeItem(at:folder)}
    let output=folder.appending(path:"report.json"),ready=folder.appending(path:"ready")
    try writeResult(Data("{}".utf8),to:output,ready:nil)
    #expect(throws:MetricError.self){try writeResult(Data("bad".utf8),to:output,ready:nil)}
    #expect(try Data(contentsOf:output)==Data("{}".utf8))
    // Without the terminal sample's acknowledgement no result is written.
    let other=folder.appending(path:"other.json")
    #expect(throws:MetricError.self){try writeResult(Data("{}".utf8),to:other,ready:ready,acknowledge:{nil})}
    #expect(!FileManager.default.fileExists(atPath:other.path))
}
// spec: recording R2 R5 R33 R35; the actual closed-WAV, store and runner composition without a model.
@Test(.timeLimit(.minutes(1))) @MainActor func fileHarnessSavesBothSourcesAndOpensItsResult() async throws {
    let work=try scratch();defer{try? FileManager.default.removeItem(at:work)}
    let store=try NoteStore(dir:DataDir.at(work),headerLimit:262144),decoder=Decoder()
    let runner=harness(store,decoder)
    let result=try await runner.fileRun(microphone:twoVoices,system:twoVoices)
    #expect(result.note.header.status == .ready);#expect(result.note.header.recorded.count==2)
    #expect(result.progressEvents>0);#expect(result.decodes>0)
    #expect(result.priorities.allSatisfy{$0==Priority(qos:"utility",task:"utility")})
    #expect(result.markers["ready-save"]! <= result.markers["sweep-end"]!)
    #expect(await runner.pool.admission.occupancy().isEmpty)
    // The two-hour open finds no note that long.
    do {_ = try await openPrepared(prepared:work,headerLimit:262144,minimumSeconds:7200,repeats:2);Issue.record("a short note was opened as two hours")}
    catch MetricError.invalid{}
}
// spec: recording R12 R35
@Test(.timeLimit(.minutes(1))) func aFailedDecodeOrReadySaveWritesNoResult() async throws {
    let work=try scratch();defer{try? FileManager.default.removeItem(at:work)}
    let store=try NoteStore(dir:DataDir.at(work),headerLimit:262144)
    do {_ = try await harness(store,Decoder(fail:true)).fileRun(microphone:twoVoices,system:twoVoices);Issue.record("a failed decode was a result")}
    catch MetricError.invalid {}
    let refusing=try NoteStore(dir:DataDir.at(work.appending(path:"refusing")),headerLimit:262144,atomicWrite:{data,url in
        if String(decoding:data,as:UTF8.self).contains("\"ready\"") {throw POSIXError(.EIO)}
        try writeAtomic(data,to:url)
    })
    do {_ = try await harness(refusing,Decoder()).fileRun(microphone:twoVoices,system:twoVoices);Issue.record("a failed ready save was a result")}
    catch MetricError.invalid {}
}
// spec: recording R35
@Test(.timeLimit(.minutes(1))) func aCancelledRunEndsItsActivityAndReleasesItsModel() async throws {
    let work=try scratch();defer{try? FileManager.default.removeItem(at:work)}
    let store=try NoteStore(dir:DataDir.at(work),headerLimit:262144),decoder=Decoder(hold:true)
    let begun=Mutex(0),ended=Mutex(0)
    let runner=harness(store,decoder,activity:ActivityHooks(begin:{begun.withLock{$0+=1};return UUID()},end:{_ in ended.withLock{$0+=1}}))
    let task=Task {try await runner.fileRun(microphone:twoVoices,system:twoVoices)}
    while begun.withLock({$0})==0 {try await Task.sleep(for:.milliseconds(5))}
    task.cancel();decoder.hold.withLock{$0=false}
    do {_ = try await task.value;Issue.record("a cancelled run was a result")}catch {}
    #expect(begun.withLock{$0}==1 && ended.withLock{$0}==1)
    #expect(await runner.pool.admission.occupancy().isEmpty)
}
// spec: recording R35
@Test func aDecodeAtAnotherPriorityIsRefused() throws {
    let utility=Priority(qos:"utility",task:"utility")
    try requirePriority([utility,utility],utility)
    #expect(throws:MetricError.self){try requirePriority([],utility)}
    #expect(throws:MetricError.self){try requirePriority([utility,Priority(qos:"userInitiated",task:"utility")],utility)}
}
// spec: recording R14 R35
@Test(.timeLimit(.minutes(1))) func scaleFixturesStreamWholeCopiesAndCorruptWAVsAreRefused() throws {
    let folder=try scratch();defer{try? FileManager.default.removeItem(at:folder)}
    #expect(throws:MetricError.self){try repeatWav(twoVoices,to:folder.appending(path:"short.wav"),seconds:7199,minimum:7200,copyBytes:65536)}
    let copy=folder.appending(path:"copy.wav")
    try repeatWav(twoVoices,to:copy,seconds:120,minimum:120,copyBytes:4096)
    let source=try readWav(twoVoices),repeated=try readWav(copy)
    #expect(try strictWavSamples(copy)==samples(120))
    #expect(repeated[source.count..<(source.count+100)]==source[0..<100])
    #expect(repeated[(2*source.count+7)]==source[7])
    // A header that claims more than the file holds is refused, never padded.
    var bytes=try Data(contentsOf:twoVoices);bytes.removeLast(2)
    let cut=folder.appending(path:"cut.wav");try bytes.write(to:cut)
    #expect(throws:MetricError.self){try strictWavSamples(cut)}
}
// spec: recording R2 R35
@Test(.timeLimit(.minutes(1))) func unequalSourcesAreRefusedBeforeAnyNote() async throws {
    let work=try scratch();defer{try? FileManager.default.removeItem(at:work)}
    let store=try NoteStore(dir:DataDir.at(work),headerLimit:262144)
    let other=root.appending(path:"shared/fixtures/speech/librispeech-6930-75918.wav")
    do {_ = try await harness(store,Decoder()).fileRun(microphone:twoVoices,system:other);Issue.record("unequal sources accepted")}
    catch MetricError.invalid {}
    #expect(try await store.list().notes.isEmpty)
}
// spec: recording R33 R35
@Test func theBenchNeedsTheHardwareFlagAnAcceptedDiarizerAndGrantedPermissions() async throws {
    let folder=try scratch();defer{try? FileManager.default.removeItem(at:folder)}
    let args=try BenchArguments(["file-run","--checkout",root.path,"--models","/m","--work",folder.appending(path:"w").path,
        "--output",folder.appending(path:"o.json").path,"--microphone",twoVoices.path,"--system",twoVoices.path])
    do {try await TranscriptionBench.execute(args,environment:[:]);Issue.record("ran without DELIA_HW_TESTS")}catch MetricError.invalid{}
    #expect(!FileManager.default.fileExists(atPath:folder.appending(path:"o.json").path))
    // A configuration whose diarizer has not passed its gates composes nothing.
    let config=folder.appending(path:"shared/config")
    try FileManager.default.createDirectory(at:config,withIntermediateDirectories:true)
    for name in ["speech.json","models-mac.json","recording.json","app.json","transcription-bench-mac.json"] {
        try FileManager.default.copyItem(at:root.appending(path:"shared/config/"+name),to:config.appending(path:name))
    }
    var json=try #require(JSONSerialization.jsonObject(with:Data(contentsOf:root.appending(path:"shared/config/transcription-mac.json"))) as? [String:Any])
    _=try BenchComposition(checkout:root,models:folder)
    json["diarizerAccepted"]=false
    try JSONSerialization.data(withJSONObject:json).write(to:config.appending(path:"transcription-mac.json"))
    #expect(throws:LiveRuleError.config){try BenchComposition(checkout:folder,models:folder)}
    #expect(captureNotRun(granted:"true",microphoneAuthorized:true)==nil)
    #expect(captureNotRun(granted:nil,microphoneAuthorized:true)=="permissions-not-attested")
    #expect(captureNotRun(granted:"true",microphoneAuthorized:false)=="microphone-not-authorized")
}
// spec: recording R14 R25; a source the OS gave only zeros is a prerequisite not met, not a measurement.
@Test func aSourceRecordedAsDigitalSilenceIsNamed() throws {
    let folder=try scratch();defer{try? FileManager.default.removeItem(at:folder)}
    try FileManager.default.copyItem(at:twoVoices,to:folder.appending(path:CaptureSource.system.file))
    var silent=try Data(contentsOf:twoVoices);silent.replaceSubrange(44..<silent.count,with:Data(count:silent.count-44))
    try silent.write(to:folder.appending(path:CaptureSource.microphone.file))
    #expect(try silentSources(folder)==[.microphone])
    try FileManager.default.removeItem(at:folder.appending(path:CaptureSource.microphone.file))
    #expect(try silentSources(folder)==[.microphone]) // a missing file is silent too
}
// spec: recording R35; a malformed network or storage file is a configuration error, never zeros.
@Test func malformedTransferSettingsAreRefused() throws {
    let folder=try scratch();defer{try? FileManager.default.removeItem(at:folder)}
    let config=folder.appending(path:"shared/config")
    try FileManager.default.createDirectory(at:config,withIntermediateDirectories:true)
    for name in ["speech.json","models-mac.json","recording.json","app.json","transcription-bench-mac.json","transcription-mac.json","net.json","storage.json"] {
        try FileManager.default.copyItem(at:root.appending(path:"shared/config/"+name),to:config.appending(path:name))
    }
    _=try BenchComposition(checkout:folder,models:folder)
    for name in ["net.json","storage.json"] {
        let url=config.appending(path:name),good=try Data(contentsOf:url)
        try Data("{}".utf8).write(to:url)
        #expect(throws:(any Error).self){try BenchComposition(checkout:folder,models:folder)}
        try FileManager.default.removeItem(at:url)
        #expect(throws:(any Error).self){try BenchComposition(checkout:folder,models:folder)}
        try good.write(to:url)
    }
}
// spec: recording R35; diagnostics run in their own process on a copy of a prepared note, never inside a measured run.
@Test(.timeLimit(.minutes(1))) @MainActor func progressSavesAndOpensUseAPreparedNoteInTheirOwnStore() async throws {
    let common=["--checkout","/c","--models","/m","--work","/w","--output","/o"]
    #expect(try BenchArguments(["progress-saves"]+common+["--prepared","/p","--saves","3"]).mode=="progress-saves")
    #expect(try BenchArguments(["open"]+common+["--prepared","/p"]).mode=="open")
    for bad in [["progress-saves","--prepared","/p"],["progress-saves","--prepared","/p","--saves","0"],["progress-saves","--saves","3"],
                ["open"],["open","--prepared","relative"],["file-run","--microphone","/a","--system","/b","--prepared","/p"],
                ["file-run","--microphone","/a","--system","/b","--saves","3"]] {
        #expect(throws:MetricError.self){try BenchArguments([bad[0]]+common+Array(bad.dropFirst()))}
    }
    let prepared=try scratch(),work=try scratch();defer{try? FileManager.default.removeItem(at:prepared);try? FileManager.default.removeItem(at:work)}
    let store=try NoteStore(dir:DataDir.at(prepared),headerLimit:262144)
    let run=try await harness(store,Decoder()).fileRun(microphone:twoVoices,system:twoVoices)
    try FileManager.default.removeItem(at:work)
    let cost=try await progressSaveCost(prepared:prepared,work:work,headerLimit:262144,count:5)
    #expect(cost["saves"]==5 && (cost["wallSeconds"] ?? -1)>=0)
    #expect(try await store.load(run.note.header.id).header.status == .ready) // the prepared note is untouched
    let opens=try await openPrepared(prepared:prepared,headerLimit:262144,minimumSeconds:50,repeats:3)
    #expect(opens.count==1 && opens[0].warmSeconds.count==2 && opens[0].lines==run.note.body.lines.count)
}
// spec: recording R34; every reference word is scored, an omission counts against the p95, so missing words fail the gate.
@Test func everyReferenceWordIsScoredAndOmissionsFailTheGate() throws {
    let truth=(0..<20).map{ReferenceWord(text:"w\($0)",startMs:$0*500,endMs:$0*500+400)}
    func heard(_ ids:[Int],source:String="system",shift:Double=0,text:(Int)->String={"w\($0)"})->[WordPublication] {
        ids.map{WordPublication(source:source,id:$0,text:text($0),start:Double($0)*0.5+shift,end:Double($0)*0.5+0.4+shift,published:Double($0)*0.5+1.4+shift)}
    }
    let one=scoreReference(truth,published:heard(Array(0..<19)),source:.system,lead:0,window:1)
    #expect(one.matched==19 && one.unmatched==1 && one.coverage==0.95)
    #expect(one.p95WithOmissions.map{abs($0-1.0)<1e-9}==true)
    let two=scoreReference(truth,published:heard(Array(0..<18)),source:.system,lead:0,window:1)
    #expect(two.unmatched==2 && two.p95WithOmissions==nil)
    // Wrong text, a word too far from its reference time and another source never match.
    #expect(scoreReference(truth,published:heard([0],text:{_ in "other"}),source:.system,lead:0,window:1).matched==0)
    #expect(scoreReference(truth,published:heard([0],shift:1.5),source:.system,lead:0,window:1).matched==0)
    #expect(scoreReference(truth,published:heard([0],source:"microphone"),source:.system,lead:0,window:1).matched==0)
    // The lead moves the reference onto the recording's timeline.
    #expect(scoreReference(truth,published:heard([3],shift:2),source:.system,lead:2,window:1).matched==1)
    let mic=scoreReference(truth,published:heard(Array(0..<19),source:"microphone"),source:.microphone,lead:0,window:1)
    try requireReferenceLatency([one,mic],maximumSeconds:6)
    #expect(throws:MetricError.self){try requireReferenceLatency([one,two],maximumSeconds:6)}
    #expect(throws:MetricError.self){try requireReferenceLatency([one],maximumSeconds:6)}
    #expect(throws:MetricError.self){try requireReferenceLatency([one,mic],maximumSeconds:0.5)}
}
// spec: recording R34; a live publication counts once the store has it in the note, not yet always in its file, and the transcript
// model shows it.
@Test(.timeLimit(.minutes(1))) @MainActor func aLivePublicationIsInTheNoteAndShown() async throws {
    let work=try scratch();defer{try? FileManager.default.removeItem(at:work)}
    let store=try NoteStore(dir:DataDir.at(work),headerLimit:262144),decoder=Decoder(),runner=harness(store,decoder)
    let settings=try JSONDecoder().decode(TranscriptionSettings.self,from:Data(contentsOf:root.appending(path:"shared/config/transcription-mac.json")))
    let time=Mutex(0.0)
    let clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=max($0,deadline)};await Task.yield()})
    let report=try await runner.liveFile(microphone:twoVoices,system:twoVoices,config:settings.live,clock:clock)
    #expect(report.sources.count==2)
    let notes=try await store.list().notes
    let live=try await store.load(try #require(notes.first).header.id)
    #expect(CaptureSource.allCases.allSatisfy{source in live.body.lines.contains{$0.id.hasPrefix("live-"+source.rawValue+"-")}})
    // A save the store refuses is no publication.
    let note=try await store.create(startMs:9,title:"",startLocal:"")
    _=try await store.beginCapture(note.header.id,generation:"g")
    let delivery=LiveDelivery(store:store,note:note,generation:"another recording")
    do {try await delivery.publish(.microphone,[NoteLine(id:"live-microphone-0",speaker:"me",startMs:0,endMs:1,text:"x")]);Issue.record("a refused save was published")}
    catch MetricError.invalid {}
}
// spec: recording R13 R25; a capture measurement that fails still stops its session, and a Stop that fails or leaves
// the capture incomplete is reported with the original failure, never discarded.
@Test func aFailedCaptureMeasurementReportsItsStop() async throws {
    struct Original:Error {}
    let complete=CaptureResult(samples:0,sources:[]),incomplete=CaptureResult(finalization:.incomplete([.microphone]),samples:0,sources:[])
    var stops=0
    #expect(await cleanupCapture(after:Original()){stops+=1;return complete} is Original)
    let left=await cleanupCapture(after:Original()){stops+=1;return incomplete}
    #expect((left as? CaptureCleanupFailure)?.code=="capture-incomplete" && (left as? CaptureCleanupFailure)?.original is Original)
    let thrown=await cleanupCapture(after:Original()){stops+=1;throw POSIXError(.EIO)}
    #expect((thrown as? CaptureCleanupFailure)?.code=="capture-stop-failed" && (thrown as? CaptureCleanupFailure)?.original is Original)
    #expect(stops==3)
    #expect(TranscriptionBench.code(CaptureCleanupFailure(code:"capture-stop-failed",original:Original()))=="capture-stop-failed")
}
// spec: recording R13 R25; a failed Stop or cleanup stays a failure even when a source is also silent: never not-run.
@Test func aCleanupFailureIsNeverReportedAsASilentSource() throws {
    let folder=try scratch();defer{try? FileManager.default.removeItem(at:folder)}
    var silent=try Data(contentsOf:twoVoices);silent.replaceSubrange(44..<silent.count,with:Data(count:silent.count-44))
    try silent.write(to:folder.appending(path:CaptureSource.microphone.file))
    try FileManager.default.copyItem(at:twoVoices,to:folder.appending(path:CaptureSource.system.file))
    for code in ["capture-incomplete","capture-stop-failed"] {
        #expect(try silentSourceReason(after:CaptureCleanupFailure(code:code,original:MetricError.invalid),folder:folder)==nil)
    }
    #expect(try silentSourceReason(after:MetricError.invalid,folder:folder)=="microphone-silent")
    try FileManager.default.removeItem(at:folder.appending(path:CaptureSource.microphone.file))
    try FileManager.default.copyItem(at:twoVoices,to:folder.appending(path:CaptureSource.microphone.file))
    #expect(try silentSourceReason(after:MetricError.invalid,folder:folder)==nil)
}
