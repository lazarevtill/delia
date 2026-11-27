// The live transcript (docs/specs/recording.md R34, R35): closed windows, the worker with an injected clock and the
// serialized decoder lane, the observable progress and the selected transcript.
import Foundation
import Testing
import Synchronization
@testable import DeliaNotes
import DeliaCore
import DeliaStore
@testable import DeliaSpeech

private let lp=LiveParameters(intervalMs:250,maximumSeconds:6,minimumWindowSeconds:4,maximumLatencySeconds:6,pauseSeconds:0.4,minimumProgressSeconds:0.25,
    cutSearchSeconds:0.25,cutWindowSeconds:0.1,quietPeak:0.01,minimumInputSeconds:0.3,keepSeconds:30,blankRecoverySeconds:0.3)
private let p=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)

// spec: recording R12 R35
@Test(.timeLimit(.minutes(1))) @MainActor func selectingAnOlderSnapshotKeepsTheRunThatStarted() {
    let model=ProgressModel(),old=RunToken(id:"1",generation:"old",languageRevision:0),new=RunToken(id:"1",generation:"new",languageRevision:0)
    // A run restarted while another note was selected; then a snapshot read before the restart is selected.
    model.runStarted(new,selected:false);model.select("1",snapshot:old)
    model.receive(RunProgress(token:new,sequence:1,stage:.preparing,completed:0,total:0))
    #expect(model.value?.token==new)
    // A note with no run started in this session expects the run its snapshot names.
    model.select("2",snapshot:RunToken(id:"2",generation:"g",languageRevision:0))
    model.receive(RunProgress(token:RunToken(id:"2",generation:"g",languageRevision:0),sequence:1,stage:.preparing,completed:0,total:0))
    #expect(model.value?.token.id=="2")
}
// spec: recording R12 R35
@Test(.timeLimit(.minutes(1))) @MainActor func selectingANoteAgainRestoresItsRunsLatestProgress() {
    let model=ProgressModel(),old=RunToken(id:"1",generation:"old",languageRevision:0),new=RunToken(id:"1",generation:"new",languageRevision:0)
    model.runStarted(old,selected:true)
    model.receive(RunProgress(token:old,sequence:3,stage:.preparing,completed:1,total:4))
    // Another note is selected while the run goes on; selecting the note again shows its latest event at once.
    model.select("2",snapshot:nil);#expect(model.value==nil)
    model.receive(RunProgress(token:old,sequence:4,stage:.preparing,completed:2,total:4))
    model.select("1",snapshot:nil);#expect(model.value?.sequence==4)
    // A new run drops the earlier run's progress.
    model.runStarted(new,selected:false);model.select("2",snapshot:nil);model.select("1",snapshot:nil);#expect(model.value==nil)
}
// spec: note R24: the runner's last report, of whichever note, while another is selected; never an older or unstarted run's;
// a run that starts drops it until it reports
@Test(.timeLimit(.minutes(1))) @MainActor func theLastReportIsTheRunnersWhicheverNoteIsSelected() {
    let model=ProgressModel(),a=RunToken(id:"1",generation:"g",languageRevision:0),b=RunToken(id:"2",generation:"g",languageRevision:0)
    model.runStarted(a,selected:false);model.select("2",snapshot:nil)
    model.receive(RunProgress(token:a,sequence:2,stage:.transcribing(0,1),completed:1,total:4))
    #expect(model.last?.token==a && model.last?.sequence==2 && model.value==nil)
    model.receive(RunProgress(token:a,sequence:1,stage:.preparing,completed:0,total:0));#expect(model.last?.sequence==2)
    model.receive(RunProgress(token:RunToken(id:"1",generation:"old",languageRevision:0),sequence:9,stage:.saving,completed:0,total:0))
    #expect(model.last?.sequence==2)
    model.runStarted(b,selected:true);#expect(model.last==nil)
    model.receive(RunProgress(token:b,sequence:1,stage:.saving,completed:0,total:0));#expect(model.last?.token==b)
}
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
// spec: recording R34
@Test(.timeLimit(.minutes(1))) func aBufferLongerThanTheLiveRulesKeepIsAConfigurationError() async throws {
    final class Mute:SpeechEngine,Sendable {
        let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000)
        func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {[]}
    }
    // Capture's tail and the live rules each have a keep; a longer tail than the rules allow is refused, not ignored.
    let pool=DecoderPool(plans:["test":Mute().chunkPlan],factory:{_ in Mute()})
    let inputs=LiveInputs(read:{_ in .init(start:0,samples:[Float](repeating:0.2,count:samples(lp.keepSeconds+1)))},current:{true},
        publish:{_,_ in Issue.record("no publication")},gap:{_,_ in})
    await #expect(throws:LiveRuleError.config) {
        try await runLive(pool:pool,key:"test",sources:[.microphone],config:lp,transcript:p,progress:LiveProgress(),inputs:inputs,
            clock:LiveClock(now:{0},sleepUntil:{_ in throw CancellationError()}))
    }
    #expect(await pool.admission.occupancy().isEmpty)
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
/// A decoder that answers each window with one word half a second into it, its offset added once, as the engine adds
/// a chunk's offset, and records each call's offset, length and the injected time.
private final class Offsets:SpeechEngine,Sendable {
    let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000)
    let calls=Mutex([(offset:Double,count:Int,at:Double)]()),now:@Sendable()->Double
    init(now:@escaping @Sendable()->Double={0}){self.now=now}
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
        let at=now();calls.withLock{$0.append((offset,audio.count,at))}
        return [TimedWord(text:"w",start:offset+0.5,end:offset+0.8)]
    }
}
private struct PublishFailed:Error {}
// spec: recording R34
@Test(.timeLimit(.minutes(1))) @MainActor func liveUsesAbsoluteOffsetsAndStableIDs() async throws {
    let time=Mutex(0.0),decoder=Offsets(),pool=DecoderPool(plans:["ultra":decoder.chunkPlan],factory:{_ in decoder}),progress=LiveProgress()
    let published=Mutex([CaptureSource:[NoteLine]]()),clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=deadline}})
    // Both sources speak from the start; the system's first publication fails, which stops the worker.
    let first=LiveInputs(read:{_ in TranscriptionSlice(start:0,samples:[Float](repeating:0.2,count:samples(time.withLock{$0})))},current:{true},
        publish:{source,lines in
            if source == .system {throw PublishFailed()}
            published.withLock{$0[source]=lines}
        },gap:{_,_ in Issue.record("no audio expired")})
    await #expect(throws:PublishFailed.self) {
        try await runLive(pool:pool,key:"ultra",sources:[.microphone,.system],config:lp,transcript:p,progress:progress,inputs:first,clock:clock)
    }
    #expect(await progress.cursor(.microphone)==92800);#expect(await progress.cursor(.system)==0,"a failed publication consumes nothing")
    // After a pause the buffer starts at 20 s; the same progress catches up its newest 6 s, ids continuing.
    let second=LiveInputs(read:{_ in TranscriptionSlice(start:samples(20),samples:[Float](repeating:0.2,count:samples(6)))},
        current:{published.withLock{$0.count}<2 || published.withLock{$0[.system]==nil}},
        publish:{source,lines in published.withLock{$0[source]=lines}},gap:{_,_ in Issue.record("hidden audio is not a gap")})
    try await runLive(pool:pool,key:"ultra",sources:[.microphone,.system],config:lp,transcript:p,progress:progress,inputs:second,clock:clock,catchUp:true)
    let calls=decoder.calls.withLock{$0}
    #expect(calls.map(\.offset)==[0,0,20,20]);#expect(calls.map(\.count)==[92800,92800,96000,96000])
    let lines=published.withLock{$0}
    #expect(lines[.microphone]?.map(\.id)==["live-microphone-0","live-microphone-1"]);#expect(lines[.microphone]?.map(\.startMs)==[500,20500])
    // The system's word from the failed publication keeps its id 0 and is published now; nothing reuses it.
    #expect(lines[.system]?.map(\.id)==["live-system-0","live-system-1"]);#expect(lines[.system]?.map(\.startMs)==[500,20500])
    #expect(await progress.cursor(.microphone)==samples(26));#expect(await progress.cursor(.system)==samples(26))
    // Lines of both sources with the same start are in one order: by start, then id.
    let model=TranscriptModel(),epoch=model.select(StoredNote(header:NoteHeader(id:"1",title:"",startMs:0,startLocal:"")))
    model.apply(.live(.system,lines[.system] ?? [],[]),stamp:.init(noteID:"1",epoch:epoch,sequence:1),wasAtBottom:true,anchor:nil)
    model.apply(.live(.microphone,lines[.microphone] ?? [],[]),stamp:.init(noteID:"1",epoch:epoch,sequence:2),wasAtBottom:true,anchor:nil)
    #expect(model.lines.map(\.id)==["live-microphone-0","live-system-0","live-microphone-1","live-system-1"])
    #expect(await pool.admission.occupancy().isEmpty)
}
// spec: recording R34
@Test(.timeLimit(.minutes(1))) func liveDecodesOnlyClosedDisjointWindows() async throws {
    let time=Mutex(0.0),decoder=Offsets(now:{time.withLock{$0}}),pool=DecoderPool(plans:["ultra":decoder.chunkPlan],factory:{_ in decoder})
    // Speech 2 s, a .5 s pause too early to close, speech to 5.5 s, a pause to 6.5 s, then speech.
    @Sendable func level(_ i:Int)->Float {let s=seconds(i);return (2..<2.5).contains(s) || (5.5..<6.5).contains(s) ? 0:0.2}
    let clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=deadline}})
    let inputs=LiveInputs(read:{_ in TranscriptionSlice(start:0,samples:(0..<samples(time.withLock{$0})).map(level))},current:{time.withLock{$0}<12.1},
        publish:{_,_ in},gap:{_,_ in Issue.record("no audio expired")})
    try await runLive(pool:pool,key:"ultra",sources:[.microphone],config:lp,transcript:p,progress:LiveProgress(),inputs:inputs,clock:clock)
    let calls=decoder.calls.withLock{$0}
    // The first window closes when the pause after 4 s completes at 5.9 s; the second at the maximum, 6 s later.
    #expect(calls.map(\.offset)==[0,seconds(94400)]);#expect(calls.map(\.count)==[94400,92800])
    #expect(calls[0].at>=5.9);#expect(calls[1].at>=11.9,"no inference before a window closes")
}
// spec: recording R34
@Test(.timeLimit(.minutes(1))) func liveOverrunSkipsOnlyExpiredLiveAudio() async throws {
    let decoder=Offsets(),pool=DecoderPool(plans:["ultra":decoder.chunkPlan],factory:{_ in decoder}),progress=LiveProgress(),done=Mutex(false),gaps=Mutex([Int]())
    await progress.consumed(.microphone,samples(10))
    // The worker fell 35 s behind: the 30 s buffer now starts at 45 s and holds 4 s of silence and then speech.
    let inputs=LiveInputs(read:{_ in TranscriptionSlice(start:samples(45),samples:[Float](repeating:0,count:samples(4))+[Float](repeating:0.2,count:samples(26)))},
        current:{!done.withLock{$0}},publish:{_,_ in},gap:{source,count in #expect(source == .microphone);gaps.withLock{$0.append(count)}})
    let clock=LiveClock(now:{0},sleepUntil:{_ in done.withLock{$0=true}})
    try await runLive(pool:pool,key:"ultra",sources:[.microphone],config:lp,transcript:p,progress:progress,inputs:inputs,clock:clock)
    // Only the expired 35 s is a gap; the live cursor moves to the buffer's start and the window after it is closed
    // from there. The worker never touches the WAV, which keeps every sample.
    #expect(gaps.withLock{$0}==[samples(35)]);#expect(decoder.calls.withLock{$0}.isEmpty)
    #expect(await progress.cursor(.microphone)==samples(49))
}
// spec: recording R34
@Test(.timeLimit(.minutes(1))) func liveStoppedDuringLoadDoesNotPublish() async throws {
    let stopped=Mutex(false),decoder=Offsets()
    let pool=DecoderPool(plans:["ultra":decoder.chunkPlan],factory:{_ in stopped.withLock{$0=true};return decoder})
    let inputs=LiveInputs(read:{_ in Issue.record("read after Stop");return .init(start:0,samples:[])},current:{!stopped.withLock{$0}},
        publish:{_,_ in Issue.record("published after Stop")},gap:{_,_ in})
    try await runLive(pool:pool,key:"ultra",sources:[.microphone,.system],config:lp,transcript:p,progress:LiveProgress(),inputs:inputs,catchUp:true)
    #expect(decoder.calls.withLock{$0}.isEmpty);#expect(await pool.admission.occupancy().isEmpty);#expect(await pool.leaseCount==0)
}
// spec: recording R34
@Test(.timeLimit(.minutes(1))) func liveCatchUpPublishesTheFirstSourceBeforeDecodingTheSecond() async throws {
    let events=Mutex([String]())
    final class Logged:SpeechEngine,Sendable {
        let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000),log:@Sendable(String)->Void
        init(_ log:@escaping @Sendable(String)->Void){self.log=log}
        func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
            log("decode \(offset) \(audio.count)");return [TimedWord(text:"w",start:offset,end:offset+0.2)]
        }
    }
    let decoder=Logged({event in events.withLock{$0.append(event)}}),pool=DecoderPool(plans:["ultra":decoder.chunkPlan],factory:{_ in decoder})
    let inputs=LiveInputs(read:{source in TranscriptionSlice(start:0,samples:[Float](repeating:0.2,count:samples(source == .microphone ? 10:3)))},
        current:{events.withLock{$0.count}<4},publish:{source,_ in events.withLock{$0.append("publish \(source.rawValue)")}},gap:{_,_ in})
    try await runLive(pool:pool,key:"ultra",sources:[.microphone,.system],config:lp,transcript:p,progress:LiveProgress(),inputs:inputs,
        clock:LiveClock(now:{0},sleepUntil:{_ in}),catchUp:true)
    // Each source's newest tail, at most 6 s, at once: no wait for a pause or the 4 s minimum.
    #expect(events.withLock{$0}==["decode 4.0 96000","publish microphone","decode 0.0 48000","publish system"])
}
// spec: recording R34
@Test(.timeLimit(.minutes(1))) func liveCatchUpWaitsForAudioWhenTheTailIsEmpty() async throws {
    let time=Mutex(0.0),decoder=Offsets(),pool=DecoderPool(plans:["ultra":decoder.chunkPlan],factory:{_ in decoder}),published=Mutex(0)
    // Nothing is buffered when the view opens; 2 s arrive by the next tick and are caught up then, without the minimum.
    let inputs=LiveInputs(read:{_ in TranscriptionSlice(start:0,samples:[Float](repeating:0.2,count:time.withLock{$0}>0 ? samples(2):0))},
        current:{published.withLock{$0}==0},publish:{_,_ in published.withLock{$0+=1}},gap:{_,_ in})
    let clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=deadline}})
    try await runLive(pool:pool,key:"ultra",sources:[.microphone],config:lp,transcript:p,progress:LiveProgress(),inputs:inputs,clock:clock,catchUp:true)
    #expect(decoder.calls.withLock{$0}.map(\.count)==[32000]);#expect(decoder.calls.withLock{$0}.map(\.offset)==[0])
}
// spec: recording R34
@Test(.timeLimit(.minutes(1))) func liveReportsEachClosedWindowBeforeDecodingIt() async throws {
    let time=Mutex(0.0),decoder=Offsets(now:{time.withLock{$0}}),pool=DecoderPool(plans:["ultra":decoder.chunkPlan],factory:{_ in decoder})
    let closed=Mutex([(start:Int,end:Int,silent:Bool,at:Double)]())
    // Silence to 4.5 s, speech to 9.5 s, then a pause: one silent window, then one with speech.
    @Sendable func level(_ i:Int)->Float {let s=seconds(i);return (4.5..<9.5).contains(s) ? 0.2:0}
    let clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=deadline}})
    let inputs=LiveInputs(read:{_ in TranscriptionSlice(start:0,samples:(0..<samples(time.withLock{$0})).map(level))},current:{time.withLock{$0}<10.1},
        publish:{_,_ in},gap:{_,_ in},closed:{_,window in let at=time.withLock{$0};closed.withLock{$0.append((window.start,window.end,window.silent,at))}})
    try await runLive(pool:pool,key:"ultra",sources:[.microphone],config:lp,transcript:p,progress:LiveProgress(),inputs:inputs,clock:clock)
    let windows=closed.withLock{$0},calls=decoder.calls.withLock{$0}
    #expect(windows.map(\.start)==[0,64000]);#expect(windows.map(\.end)==[64000,158400]);#expect(windows.map(\.silent)==[true,false])
    // The window with speech is the one decoded, after it closed; the silent one is never decoded.
    #expect(calls.map(\.offset)==[seconds(64000)]);#expect(calls.map(\.count)==[94400]);#expect(windows[1].at<=calls[0].at)
}
