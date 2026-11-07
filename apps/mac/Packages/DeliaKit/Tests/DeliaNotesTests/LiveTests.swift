// The live transcript (docs/specs/recording.md R34, R35): closed windows, the worker with an injected clock and the
// serialized decoder lane, the observable progress and the selected transcript.
import Foundation
import Testing
import Synchronization
@testable import DeliaNotes
import DeliaCore
import DeliaStore
import DeliaSpeech

private let lp=LiveParameters(intervalMs:250,maximumSeconds:6,minimumWindowSeconds:4,maximumLatencySeconds:6,pauseSeconds:0.4,minimumProgressSeconds:0.25,
    cutSearchSeconds:0.25,cutWindowSeconds:0.1,quietPeak:0.01,minimumInputSeconds:0.3,keepSeconds:30,blankRecoverySeconds:0.3)
private let p=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)

// spec: recording R12 R29 R35
@Test(.timeLimit(.minutes(1))) @MainActor func progressRejectsStaleGenerationAndSequence() {
    let model=ProgressModel(),a=RunToken(id:"1",generation:"old",languageRevision:0),b=RunToken(id:"1",generation:"new",languageRevision:1)
    model.expect(b)
    model.receive(RunProgress(token:a,sequence:99,stage:.diarizing,completed:10,total:10));#expect(model.value==nil)
    model.receive(RunProgress(token:b,sequence:2,stage:.transcribing(0,1),completed:2,total:3))
    model.receive(RunProgress(token:b,sequence:1,stage:.preparing,completed:0,total:0))
    #expect(model.value?.sequence==2)
}
// spec: recording R34 R35; spec: speech R4
@Test(.timeLimit(.minutes(1))) func closedWindowsBoundedCutsAndResidualPadding() throws {
    try lp.validate()
    let speech=[Float](repeating:0.2,count:samples(6))
    #expect(liveDecision(start:0,audio:Array(speech.prefix(samples(5))),cursor:0,config:lp)==nil)
    let first=try #require(liveDecision(start:0,audio:speech,cursor:0,config:lp))
    #expect(first.start==0);#expect(first.end>=samples(5.75));#expect(first.end<=samples(6))
    let next=try #require(liveDecision(start:0,audio:speech+speech,cursor:first.end,config:lp))
    #expect(next.start==first.end);#expect(next.count<=samples(6))
    var transcript=LiveTranscript()
    let early=transcript.accept([TimedWord(text:"meeting",start:1,end:1.3)],window:first)
    #expect(transcript.accept([TimedWord(text:"duplicate",start:1,end:1.3)],window:first)==early)
    let later=transcript.accept([TimedWord(text:"today",start:7,end:7.3)],window:next)
    #expect(later.count==2);#expect(later[0]==early[0]);#expect(later[1].id>later[0].id)
    let noise=try #require(liveDecision(start:0,audio:[Float](repeating:0.002,count:samples(4)),cursor:0,config:lp));#expect(noise.silent)
    #expect(liveDecision(start:0,audio:[Float](repeating:0.2,count:samples(1))+[Float](repeating:0,count:samples(0.4)),cursor:0,config:lp)==nil)
    let pause=try #require(liveDecision(start:0,audio:[Float](repeating:0.2,count:samples(1))+[Float](repeating:0,count:samples(3)),cursor:0,config:lp));#expect(pause.end==samples(4))
    let residual=try #require(liveDecision(start:0,audio:[Float](repeating:0.2,count:50),cursor:0,config:lp,flush:true))
    #expect(residual.count==50);#expect(padded([Float](repeating:0.2,count:50),to:samples(lp.minimumInputSeconds)).count==4800)
}
// spec: recording R34
@Test(.timeLimit(.minutes(1))) func liveSettingsOutsideTheirBoundsAreRefused() throws {
    let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let settings=try JSONDecoder().decode(TranscriptionSettings.self,from:Data(contentsOf:root.appending(path:"shared/config/transcription-mac.json")))
    try settings.live.validate()
    let bad=LiveParameters(intervalMs:250,maximumSeconds:6,minimumWindowSeconds:4,maximumLatencySeconds:6,pauseSeconds:0.4,minimumProgressSeconds:0.25,
        cutSearchSeconds:0.25,cutWindowSeconds:0.1,quietPeak:.nan,minimumInputSeconds:0.3,keepSeconds:30,blankRecoverySeconds:0.3)
    #expect(throws:LiveRuleError.config) {try bad.validate()}
}
// spec: recording R34 R35; no wall-clock sleeps, real worker + serialized decoder lane.
@Test(.timeLimit(.minutes(1))) func injectedClockWaitsForMaximumAndStopsWithoutLatePublication() async throws {
    let time=Mutex(0.0),published=Mutex(0)
    final class ClockDecoder:SpeechEngine,Sendable {
        let chunkPlan=ChunkPlan(maxSamples:100800,quietWindow:1600,search:4000)
        let calls=Mutex([Int]())
        func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {calls.withLock{$0.append(audio.count)};return [TimedWord(text:"meeting",start:offset,end:offset+0.2)]}
    }
    let decoder=ClockDecoder(),pool=DecoderPool(plans:["ultra":decoder.chunkPlan],factory:{_ in decoder})
    let clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=deadline}})
    let inputs=LiveInputs(read:{_ in let count=samples(time.withLock{$0});return TranscriptionSlice(start:0,samples:[Float](repeating:0.2,count:count))},
        current:{time.withLock{$0}<6.1},publish:{_,_ in published.withLock{$0+=1}},gap:{_,_ in Issue.record("unexpected gap")})
    try await runLive(pool:pool,key:"ultra",sources:[.microphone,.system],config:lp,transcript:p,progress:LiveProgress(),inputs:inputs,clock:clock)
    #expect(published.withLock{$0}==2);#expect(decoder.calls.withLock{$0.allSatisfy{$0>=4800 && $0<=96000}})
    #expect(await pool.admission.occupancy().isEmpty)
}
// spec: recording R34; spec: speech R4
@Test(.timeLimit(.minutes(1))) func blankRecoveryIsOneClosedWindowRetryAndThenProgresses() async throws {
    let time=Mutex(0.0),published=Mutex(0),gaps=Mutex(0)
    final class BlankDecoder:SpeechEngine,Sendable {
        let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000)
        let calls=Mutex([(Int,Double)]())
        func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
            let n=calls.withLock{$0.append((audio.count,offset));return $0.count}
            return n==2 ? [TimedWord(text:"recovered",start:offset,end:offset+0.2)]:[]
        }
    }
    let decoder=BlankDecoder(),pool=DecoderPool(plans:["ultra":decoder.chunkPlan],factory:{_ in decoder})
    let clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=deadline}})
    let inputs=LiveInputs(read:{_ in TranscriptionSlice(start:0,samples:[Float](repeating:0.2,count:samples(time.withLock{$0})))},
        current:{time.withLock{$0}<12.1},publish:{_,_ in published.withLock{$0+=1}},gap:{_,_ in Issue.record("blank is not a buffer overrun")},blank:{_,n in gaps.withLock{$0+=n}})
    let progress=LiveProgress()
    try await runLive(pool:pool,key:"ultra",sources:[.microphone],config:lp,transcript:p,progress:progress,inputs:inputs,clock:clock)
    let calls=decoder.calls.withLock{$0}
    #expect(calls.count==4);#expect(calls[0].1==calls[1].1);#expect(calls[2].1==calls[3].1)
    #expect(calls[1].0-calls[0].0==4800);#expect(calls[2].1>=Double(calls[0].0)/16000)
    #expect(published.withLock{$0}==1);#expect(gaps.withLock{$0}>0);#expect(await progress.cursor(.microphone)>samples(11))
}
// spec: recording R34 R35
@Test(.timeLimit(.minutes(1))) func hiddenWorkerLoadsNoModel() async throws {
    let loads=Mutex(0)
    final class Hidden:SpeechEngine,Sendable {
        let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000)
        func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {Issue.record("hidden decode");return []}
    }
    let pool=DecoderPool(plans:["test":Hidden().chunkPlan],factory:{_ in loads.withLock{$0+=1};return Hidden()})
    let inputs=LiveInputs(read:{_ in Issue.record("hidden read");return .init(start:0,samples:[])},current:{false},
        publish:{_,_ in Issue.record("hidden publish")},gap:{_,_ in})
    try await runLive(pool:pool,key:"test",sources:[.microphone],config:lp,transcript:p,progress:LiveProgress(),inputs:inputs,catchUp:true)
    #expect(loads.withLock{$0}==0)
}
// spec: recording R34 R35
@Test(.timeLimit(.minutes(1))) @MainActor func closedLiveLinesKeepIDsAndFinalRemovesOthers() throws {
    let model=TranscriptModel(),note=StoredNote(header:NoteHeader(id:"1",title:"",startMs:0,startLocal:""))
    let epoch=model.select(note)
    var transcript=LiveTranscript()
    for (i,text) in ["meeting","today"].enumerated() {
        let window=LiveDecision(start:i*16000,end:(i+1)*16000,silent:false)
        let words=transcript.accept([TimedWord(text:text,start:Double(i)+0.2,end:Double(i)+0.5)],window:window)
        model.apply(.live(.microphone,liveLines(words,source:.microphone,parameters:p),liveSpeakers(me:"m",others:"o")),stamp:.init(noteID:"1",epoch:epoch,sequence:i+1),wasAtBottom:false,anchor:nil)
    }
    #expect(model.lines.count==2);#expect(model.lines[0].text=="meeting");#expect(model.lines[0].id=="live-microphone-0")
    model.apply(.append([NoteLine(id:"x",speaker:"me",startMs:0,endMs:1,text:"stale")],[]),stamp:.init(noteID:"1",epoch:epoch,sequence:2),wasAtBottom:true,anchor:nil)
    #expect(model.lines.count==2,"an old sequence changes nothing")
    model.apply(.replace(.init(speakers:[],lines:[])),stamp:.init(noteID:"1",epoch:epoch,sequence:3),wasAtBottom:true,anchor:nil)
    #expect(model.lines.isEmpty);#expect(model.speakers.isEmpty);#expect(model.follow == .bottom)
}
