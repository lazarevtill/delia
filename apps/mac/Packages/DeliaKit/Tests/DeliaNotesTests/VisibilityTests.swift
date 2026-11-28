// Live work only while a live view is visible (docs/specs/recording.md R34, R35): a hidden recording reads, loads and
// decodes nothing for live lines, whatever else happens; showing a view catches up the newest tail at once; hiding it,
// Pause and Stop reject late results; a publication that cannot be saved stops live work with a code.
import Foundation
import Testing
import Synchronization
import DeliaCore
@testable import DeliaSpeech
@testable import DeliaAudio
import DeliaStore
@testable import DeliaNotes
private let config=LiveParameters(intervalMs:250,maximumSeconds:6,minimumWindowSeconds:4,maximumLatencySeconds:6,pauseSeconds:0.4,minimumProgressSeconds:0.25,cutSearchSeconds:0.25,cutWindowSeconds:0.1,quietPeak:0.01,minimumInputSeconds:0.3,keepSeconds:30,blankRecoverySeconds:0.3)
private let transcript=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
private final class Decoder:SpeechEngine,Sendable {
 let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000)
 let calls=Mutex([(Double,Int)]())
 func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
  calls.withLock{$0.append((offset,audio.count))}
  return [TimedWord(text:"tail",start:offset,end:offset+0.1)]
 }
}
// spec: recording R34 R35
@Test(.timeLimit(.minutes(1))) func visibilityCatchUpDecodesNewestTailBeforeSleeping() async throws {
 let decoder=Decoder(),pool=DecoderPool(plans:["test":decoder.chunkPlan],factory:{_ in decoder}),done=Mutex(false),progress=LiveProgress()
 let inputs=LiveInputs(read:{_ in .init(start:samples(3570),samples:[Float](repeating:0.2,count:samples(30)))},current:{!done.withLock{$0}},publish:{_,_ in done.withLock{$0=true}},gap:{_,_ in Issue.record("hidden interval is intentional, not capture loss")})
 let clock=LiveClock(now:{0},sleepUntil:{_ in #expect(done.withLock{$0})})
 try await runLive(pool:pool,key:"test",sources:[.microphone],config:config,transcript:transcript,progress:progress,inputs:inputs,clock:clock,catchUp:true)
 let calls=decoder.calls.withLock{$0}
 #expect(calls.count==1);#expect(calls.first?.0==3594);#expect(calls.first?.1==96000)
 #expect(await progress.cursor(.microphone)==samples(3600))
 #expect(await pool.admission.occupancy().isEmpty)
}
// spec: recording R34 R35
@Test(.timeLimit(.minutes(1))) func invisibleWorkerDoesNotLoadModel() async throws {
 let loads=Mutex(0),pool=DecoderPool(plans:["test":Decoder().chunkPlan],factory:{_ in loads.withLock{$0+=1};return Decoder()})
 let inputs=LiveInputs(read:{_ in Issue.record("hidden read");return .init(start:0,samples:[])},current:{false},publish:{_,_ in Issue.record("hidden publish")},gap:{_,_ in})
 try await runLive(pool:pool,key:"test",sources:[.microphone],config:config,transcript:transcript,progress:LiveProgress(),inputs:inputs,catchUp:true)
 #expect(loads.withLock{$0}==0)
}
private actor Gate {
 var open=false,waiters:[CheckedContinuation<Void,Never>]=[]
 func wait() async {if open{return};await withCheckedContinuation{waiters.append($0)}}
 func release(){open=true;let all=waiters;waiters=[];for w in all{w.resume()}}
}
// spec: recording R34 R35
@Test(.timeLimit(.minutes(1))) @MainActor func visibilityCoordinatorIgnoresHiddenHourAndRejectsLateDecode() async throws {
 let root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
 defer{try? FileManager.default.removeItem(at:root)}
 let store=try NoteStore(dir:DataDir.at(root),headerLimit:65536),note=try await store.create(startMs:1,title:"test",startLocal:"test")
 _=try await store.beginCapture(note.header.id,generation:"test")
 let started=Gate(),release=Gate(),ready=Gate(),block=Mutex(false),reads=Mutex(0),pubs=Mutex(0),loads=Mutex(0)
 final class HeldDecoder:SpeechEngine,Sendable {
  let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000)
  let started:Gate,release:Gate
  let blocked:@Sendable()->Bool
  init(_ a:Gate,_ b:Gate,_ c:@escaping @Sendable()->Bool){started=a;release=b;blocked=c}
  func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
   if blocked() {await started.release();await release.wait()}
   return [TimedWord(text:"tail",start:offset,end:offset+0.1)]
  }
 }
 let decoder=HeldDecoder(started,release,{block.withLock{$0}}),pool=DecoderPool(plans:["test":decoder.chunkPlan],factory:{_ in loads.withLock{$0+=1};return decoder})
 let parameters=RunParameters(engineKey:"test",chunkPlan:decoder.chunkPlan,transcript:transcript,autoSeconds:20,cyrillicShare:0.6,callWords:1,roomWords:20,fingerprint:String(repeating:"a",count:64),meName:"Me",activityReason:"test",personName:{"Person \($0)"},needsDiarization:false)
 let coordinator=TranscriptionCoordinator(store:store,pool:pool,parameters:parameters,live:config,budget:0,download:{_ in},cancelDownload:{_ in},loader:ModelLoader(pool:pool,minimum:{_ in 4800},isDiarizer:{_ in false},firstDiarizerLoad:{_ in}),diarizerSet:"diarizer",diarizer:{throw CancellationError()},speakerNames:liveSpeakers(me:"Me",others:"Others"),saved:{_ in pubs.withLock{$0+=1}},progress:{_ in},retained:{_ in},modelState:{_,_,state in if state == .ready {Task{await ready.release()}}})
 // Explicit Setup load precedes recording; hidden recording must never start another one.
 await coordinator.models.request("test");await ready.wait();let before=loads.withLock{$0}
 coordinator.captureRequested();coordinator.captureStarted(id:note.header.id,generation:"test",read:{_ in reads.withLock{$0+=1};return .init(start:samples(3570),samples:[Float](repeating:0.2,count:samples(30)))})
 for _ in 0..<3600 {await Task.yield()}
 coordinator.capturePaused(true);coordinator.capturePaused(false)
 for _ in 0..<100 {await Task.yield()}
 #expect(reads.withLock{$0}==0);#expect(loads.withLock{$0}==before)
 block.withLock{$0=true};coordinator.setLiveViewVisible(true);await started.wait()
 coordinator.setLiveViewVisible(false);await release.release()
 try await until{await pool.admission.occupancy().isEmpty}
 #expect(pubs.withLock{$0}==0);#expect(await pool.admission.occupancy().isEmpty)
 block.withLock{$0=false};coordinator.setLiveViewVisible(true)
 try await until{pubs.withLock{$0}>0}
 #expect(pubs.withLock{$0}>0)
 // A read or save the worker began before Stop can end after it: count once the cancelled worker has ended.
 let shown=pubs.withLock{$0};coordinator.stopAccepting();await coordinator.drainLive();let after=reads.withLock{$0}
 #expect(pubs.withLock{$0}==shown,"nothing is published after Stop")
 coordinator.setLiveViewVisible(false);coordinator.setLiveViewVisible(true)
 for _ in 0..<2000 {await Task.yield()}
 #expect(reads.withLock{$0}==after)
 coordinator.captureEnded()
}

// spec: recording R34 R35
@Test(.timeLimit(.minutes(1))) func visibilityCatchUpPadsShortTailAndThenKeepsDisjointPauseCuts() async throws {
 let decoder=Decoder(),pool=DecoderPool(plans:["test":decoder.chunkPlan],factory:{_ in decoder}),time=Mutex(0.1),publications=Mutex(0)
 let inputs=LiveInputs(read:{_ in .init(start:0,samples:[Float](repeating:0.2,count:samples(time.withLock{$0})))},current:{publications.withLock{$0}<2},publish:{_,_ in publications.withLock{$0+=1}},gap:{_,_ in})
 let clock=LiveClock(now:{time.withLock{$0}},sleepUntil:{deadline in time.withLock{$0=deadline}})
 try await runLive(pool:pool,key:"test",sources:[.microphone],config:config,transcript:transcript,progress:LiveProgress(),inputs:inputs,clock:clock,catchUp:true)
 let calls=decoder.calls.withLock{$0}
 #expect(calls.count==2);#expect(calls[0].0==0);#expect(calls[0].1==4800)
 #expect(calls[1].0==0.1);#expect(calls[1].1<=96000)
}
// spec: recording R34
@Test(.timeLimit(.minutes(1))) func visibilityCatchUpSkipsSilentTailWithoutInference() async throws {
 let decoder=Decoder(),pool=DecoderPool(plans:["test":decoder.chunkPlan],factory:{_ in decoder}),active=Mutex(true),progress=LiveProgress()
 let inputs=LiveInputs(read:{_ in .init(start:samples(30),samples:[Float](repeating:0,count:samples(30)))},current:{active.withLock{$0}},publish:{_,_ in Issue.record("silent line")},gap:{_,_ in Issue.record("intentional hidden history")})
 let clock=LiveClock(now:{0},sleepUntil:{_ in active.withLock{$0=false}})
 try await runLive(pool:pool,key:"test",sources:[.microphone],config:config,transcript:transcript,progress:progress,inputs:inputs,clock:clock,catchUp:true)
 #expect(decoder.calls.withLock{$0.isEmpty});#expect(await progress.cursor(.microphone)==samples(60))
}

/// Permits a held decode waits for, one each; it waits through a cancel, as a native decode already running does.
private actor Permits {
    var count=0,waiters:[CheckedContinuation<Void,Never>]=[]
    func pass() async {if count>0 {count-=1;return};await withCheckedContinuation{waiters.append($0)}}
    func allow(_ n:Int=1) {for _ in 0..<n {if waiters.isEmpty {count+=1} else {waiters.removeFirst().resume()}}}
}
/// What the coordinator rig counts, shared with its fakes: buffer reads, engine loads and decodes, and switches that
/// fail note writes or hold the next engine load, note write, ready save or decode until the test lets it go.
private final class Flags:Sendable {
    let reads=Mutex(0),loads=Mutex(0),decodes=Mutex(0),failWrites=Mutex(false),holdLoad=Mutex(false),loading=Mutex(false)
    let failReads=Mutex(false),failDecodes=Mutex(false),holdWrites=Mutex(false),heldWrites=Mutex(0),blankDecodes=Mutex(false),sliceStart=Mutex(0)
    let holdReady=Mutex(false),heldReady=Mutex(0),holdDecodes=Mutex(false),heldDecodes=Mutex(0)
    let loadGate=DispatchSemaphore(value:0),writeGate=DispatchSemaphore(value:0),decodeGate=Permits()
}
private final class Words:SpeechEngine,Sendable {
    let chunkPlan=ChunkPlan(maxSamples:240000,quietWindow:1600,search:4000),flags:Flags
    init(_ flags:Flags){self.flags=flags}
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
        flags.decodes.withLock{$0+=1}
        if flags.holdDecodes.withLock({$0}) {flags.heldDecodes.withLock{$0+=1};await flags.decodeGate.pass()}
        if flags.blankDecodes.withLock({$0}) {return []}
        return flags.failDecodes.withLock{$0} ? nil : [TimedWord(text:"words",start:offset+0.1,end:offset+0.4)]
    }
}
@MainActor private final class Seen {
    var saved:[StoredNote]=[],warnings:[String]=[],blanks:[String]=[],ready=false
    /// The notes saved with live lines, in order.
    var live:[StoredNote] {saved.filter{$0.body.lines.contains{$0.id.hasPrefix("live-")}}}
}
/// A coordinator over a recording note whose buffers hold 10 s of speech on both sources, with its engine ready after
/// one setup load and decode, and a live clock that waits after each pass until the worker is cancelled.
@MainActor private func rig() async throws->(TranscriptionCoordinator,NoteStore,DecoderPool,Flags,Seen,String,URL) {
    let flags=Flags(),seen=Seen(),root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    let store=try NoteStore(dir:DataDir.at(root),headerLimit:65536,atomicWrite:{data,url in
        if flags.failWrites.withLock({$0}) {throw CocoaError(.fileWriteUnknown)}
        if flags.holdWrites.withLock({$0}) {flags.heldWrites.withLock{$0+=1};flags.writeGate.wait()}
        if flags.holdReady.withLock({$0}),String(decoding:data,as:UTF8.self).contains(#""status":"ready""#) {flags.heldReady.withLock{$0+=1};flags.writeGate.wait()}
        try writeAtomic(data,to:url)
    })
    let note=try await store.create(startMs:1,title:"test",startLocal:"test");_=try await store.beginCapture(note.header.id,generation:"capture")
    let engine=Words(flags)
    let pool=DecoderPool(plans:["test":engine.chunkPlan],factory:{_ in
        flags.loads.withLock{$0+=1}
        if flags.holdLoad.withLock({$0}) {flags.loading.withLock{$0=true};flags.loadGate.wait()}
        return engine
    })
    let parameters=RunParameters(engineKey:"test",chunkPlan:engine.chunkPlan,transcript:transcript,autoSeconds:20,cyrillicShare:0.6,callWords:1,roomWords:20,fingerprint:String(repeating:"a",count:64),meName:"Me",activityReason:"test",personName:{"Person \($0)"},needsDiarization:false)
    let coordinator=TranscriptionCoordinator(store:store,pool:pool,parameters:parameters,live:config,budget:0,download:{_ in},cancelDownload:{_ in},
        loader:ModelLoader(pool:pool,minimum:{_ in 4800},isDiarizer:{_ in false},firstDiarizerLoad:{_ in}),diarizerSet:"diarizer",diarizer:{throw CancellationError()},
        speakerNames:liveSpeakers(me:"Me",others:"Others"),saved:{seen.saved.append($0)},progress:{_ in},retained:{_ in},
        modelState:{_,_,state in if state == .ready {seen.ready=true}},
        liveClock:LiveClock(now:{0},sleepUntil:{_ in try await Task.sleep(for:.seconds(3600))}))
    coordinator.liveWarning={seen.warnings.append($0)}
    coordinator.liveBlank={seen.blanks.append("\($0.rawValue) \($1)")}
    return (coordinator,store,pool,flags,seen,note.header.id,root)
}
@MainActor private func start(_ c:TranscriptionCoordinator,_ id:String,_ flags:Flags) {
    c.captureRequested()
    c.captureStarted(id:id,generation:"capture",read:{_ in
        flags.reads.withLock{$0+=1}
        if flags.failReads.withLock({$0}) {throw CocoaError(.fileReadUnknown)}
        return TranscriptionSlice(start:flags.sliceStart.withLock{$0},samples:[Float](repeating:0.2,count:samples(10)))
    })
}
@MainActor private func ready(_ c:TranscriptionCoordinator,_ seen:Seen) async throws {
    await c.models.request("test");try await until{seen.ready}
}
/// The rig's note as Stop leaves it: processing, both sources recorded with sound, and live lines of both.
private func stopped(_ store:NoteStore,_ id:String) async throws {
    _=try await store.update(id) {n in
        n.header.status = .processing;n.header.endMs=3;n.header.stopSamples=32000;n.header.recorded=CaptureSource.allCases
        n.body.speakers=liveSpeakers(me:"Me",others:"Others")
        n.body.lines=[NoteLine(id:"live-microphone-0",speaker:"me",startMs:100,endMs:400,text:"words"),
            NoteLine(id:"live-system-0",speaker:"others",startMs:1500,endMs:1800,text:"other")]
    }
    for source in CaptureSource.allCases {
        let wav=try WavWriter(store.folder(id).appending(path:source.file))
        try wav.append([Float](repeating:0.2,count:32000));try wav.end(at:32000)
    }
}
/// Waits until no lease or admission is held.
private func idle(_ pool:DecoderPool) async throws {
    try await until{let free=await pool.admission.occupancy().isEmpty,leases=await pool.leaseCount;return free && leases==0}
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct VisibilityTests {
    // spec: recording R34 R35
    @Test func aPublicationWhoseSaveSpansAReselectionIsReadAgainNotBlessed() async throws {
        let (c,store,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);start(c,id,flags)
        let model=TranscriptModel(),note=try await store.load(id)
        c.observe(model){(atBottom:true,anchor:nil)};model.select(note)
        // The microphone's decode passes and its save is held; the system's decode waits, so nothing else is saved.
        flags.holdDecodes.withLock{$0=true};flags.holdWrites.withLock{$0=true}
        c.setLiveViewVisible(true);try await until{flags.heldDecodes.withLock{$0}==1}
        await flags.decodeGate.allow();try await until{flags.heldWrites.withLock{$0}==1}
        // The note is selected again while that save runs.
        model.select(note)
        flags.holdWrites.withLock{$0=false};flags.writeGate.signal()
        // The result's stamp is obsolete: it is not shown as it is, the note is read again under a fresh stamp instead.
        try await until{!model.lines.isEmpty}
        #expect(seen.saved.count==2,"the publication, then the reload");#expect(seen.saved.map{$0.header.liveSequence}==[1,1])
        #expect(model.lines.map(\.id)==["live-microphone-0"])
        // The system's window closes after the microphone's line, and its decode waits.
        try await until{flags.heldDecodes.withLock{$0}==2}
        await flags.decodeGate.allow(8);c.setLiveViewVisible(false);try await idle(pool)
        c.captureEnded()
    }
    // spec: recording R35
    @Test func theFinalTranscriptReachesTheModelThroughThePublisherAndKeepsThePlace() async throws {
        let (c,store,pool,_,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);try await stopped(store,id)
        let model=TranscriptModel()
        c.observe(model){(atBottom:false,anchor:ViewportAnchor(timeMs:200,offset:12))};model.select(try await store.load(id))
        c.captureFinished(ResumeCandidate(id:id,endMs:3))
        try await until{!model.lines.isEmpty && !model.lines.contains{$0.id.hasPrefix("live-")}}
        #expect(model.lines.map(\.id)==["l1"]);#expect(!model.speakers.contains{$0.id=="others"})
        #expect(model.follow == .anchor(lineID:"l1",offset:12));#expect(try await store.load(id).header.status == .ready)
        try await idle(pool)
    }
    // spec: recording R34 R35
    @Test func aWindowWhoseDecodeSpansAReselectionIsReadAgainNotBlessed() async throws {
        let (c,store,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);start(c,id,flags)
        let model=TranscriptModel(),note=try await store.load(id)
        c.observe(model){(atBottom:true,anchor:nil)};model.select(note)
        flags.holdDecodes.withLock{$0=true}
        c.setLiveViewVisible(true);try await until{flags.heldDecodes.withLock{$0}==1}
        // The note is selected again while the microphone's window is being decoded: its stamp, taken when the window
        // closed, is obsolete by the time the line is saved.
        model.select(note)
        await flags.decodeGate.allow()
        try await until{!model.lines.isEmpty}
        #expect(seen.saved.count==2,"the publication, then the reload");#expect(seen.saved.map{$0.header.liveSequence}==[1,1])
        #expect(model.lines.map(\.id)==["live-microphone-0"])
        try await until{flags.heldDecodes.withLock{$0}==2}
        await flags.decodeGate.allow(8);c.setLiveViewVisible(false);try await idle(pool)
        c.captureEnded()
    }
    // spec: recording R35
    @Test func aFinalTranscriptRacingAReselectionStillShows() async throws {
        let (c,store,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);try await stopped(store,id)
        let model=TranscriptModel();c.observe(model){(atBottom:true,anchor:nil)}
        let read=try await store.load(id);model.select(read)
        flags.holdReady.withLock{$0=true};c.captureFinished(ResumeCandidate(id:id,endMs:3))
        try await until{flags.heldReady.withLock{$0}==1}
        // A selection made from a read of the still-processing note lands while the final save runs; the run took its
        // stamp before it started, so its publication is refused and the note is read again.
        model.select(read)
        flags.holdReady.withLock{$0=false};flags.writeGate.signal()
        try await until{model.lines.map(\.id)==["l1"]}
        #expect(seen.saved.filter{$0.header.status == .ready}.count==2,"the final publication, refused, then its read again")
        try await idle(pool)
    }
    // spec: recording R35
    @Test func aFinalTranscriptSavedBeforeItsNoteIsSelectedFromAnOlderReadStillShows() async throws {
        let (c,store,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);try await stopped(store,id)
        let model=TranscriptModel();c.observe(model){(atBottom:true,anchor:nil)}
        // A selection's read of the note, while it is still processing, finishes before the final save does; the
        // final result is published while the note is not selected yet, and the selection then shows the older read.
        let read=try await store.load(id)
        flags.holdReady.withLock{$0=true};c.captureFinished(ResumeCandidate(id:id,endMs:3))
        try await until{flags.heldReady.withLock{$0}==1}
        flags.holdReady.withLock{$0=false};flags.writeGate.signal()
        try await until{seen.saved.contains{$0.header.status == .ready}}
        model.select(read);c.refresh(id)
        try await until{model.lines.map(\.id)==["l1"]}
        #expect(!model.speakers.contains{$0.id=="others"});try await idle(pool)
    }
    // spec: recording R34
    @Test func speechThatStaysBlankAfterItsRecoveryIsReportedApartEachTime() async throws {
        let (c,_,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);start(c,id,flags)
        flags.blankDecodes.withLock{$0=true};let decodes=flags.decodes.withLock{$0}
        c.setLiveViewVisible(true);try await until{seen.blanks.count==2}
        c.setLiveViewVisible(false);try await idle(pool)
        // New audio that stays blank too: reported again, after one recovery each, and live work goes on.
        flags.sliceStart.withLock{$0=samples(10)}
        c.setLiveViewVisible(true);try await until{seen.blanks.count==4}
        c.setLiveViewVisible(false);try await idle(pool)
        #expect(seen.blanks==["microphone 96000","system 96000","microphone 96000","system 96000"])
        #expect(flags.decodes.withLock{$0}-decodes==8,"each window and its one recovery");#expect(seen.warnings.isEmpty);#expect(seen.live.isEmpty)
        c.captureEnded()
    }
    // spec: recording R34
    @Test func repeatedVisibilityAndASecondSurfaceStartOneWorker() async throws {
        let (c,_,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);start(c,id,flags)
        let loads=flags.loads.withLock{$0},decodes=flags.decodes.withLock{$0}
        // The inspector opens, then the island's card while it is still open: the aggregate stays true.
        c.setLiveViewVisible(true);c.setLiveViewVisible(true)
        try await until{seen.live.count==2}
        for _ in 0..<500 {await Task.yield()}
        #expect(flags.decodes.withLock{$0}-decodes==2,"one catch-up decode per source");#expect(flags.loads.withLock{$0}-loads==1)
        #expect(seen.live.count==2);#expect(seen.live.last?.header.liveSequence==2)
        c.setLiveViewVisible(false);try await idle(pool)
        c.captureEnded()
    }
    // spec: recording R34
    @Test func resumeModelReadyAndLanguageWhileHiddenStartNothing() async throws {
        let (c,_,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        start(c,id,flags)
        try await ready(c,seen)
        c.capturePaused(true);c.capturePaused(false)
        try await c.setLanguage(id:id,to:.ru)
        for _ in 0..<2000 {await Task.yield()}
        #expect(flags.reads.withLock{$0}==0);#expect(flags.loads.withLock{$0}==1,"only the setup load");#expect(flags.decodes.withLock{$0}==1,"only the setup decode")
        #expect(seen.live.isEmpty);#expect(await pool.admission.occupancy().isEmpty)
        // Pause hides nothing but stops live work; the view opening during the pause waits for Resume.
        c.capturePaused(true);c.setLiveViewVisible(true)
        for _ in 0..<2000 {await Task.yield()}
        #expect(flags.reads.withLock{$0}==0)
        c.capturePaused(false);try await until{seen.live.count==2}
        #expect(seen.live.allSatisfy{$0.header.languageRevision==1})
        c.setLiveViewVisible(false);try await idle(pool)
        c.captureEnded()
    }
    // spec: recording R34
    @Test func hideAndReopenDuringLoadPublishesOnlyTheReopenedView() async throws {
        let (c,_,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);start(c,id,flags)
        flags.holdLoad.withLock{$0=true}
        c.setLiveViewVisible(true);try await until{flags.loading.withLock{$0}}
        c.setLiveViewVisible(false);c.setLiveViewVisible(true)
        // The reopened view joins the load in progress instead of starting another.
        try await until{await pool.leaseCount==2}
        flags.holdLoad.withLock{$0=false};flags.loadGate.signal()
        try await until{seen.live.count==2}
        for _ in 0..<500 {await Task.yield()}
        #expect(flags.loads.withLock{$0}==2,"the setup load and one live load");#expect(seen.live.count==2)
        #expect(seen.live.map{$0.header.liveSequence}==[1,2])
        c.setLiveViewVisible(false);try await idle(pool)
        c.captureEnded()
    }
    // spec: recording R34
    @Test func stopDuringTheLiveLoadPublishesNothingAndAdmitsNoMoreLiveWork() async throws {
        let (c,store,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);start(c,id,flags)
        flags.holdLoad.withLock{$0=true}
        c.setLiveViewVisible(true);try await until{flags.loading.withLock{$0}}
        c.stopAccepting()
        flags.holdLoad.withLock{$0=false};flags.loadGate.signal()
        try await idle(pool)
        c.setLiveViewVisible(false);c.setLiveViewVisible(true)
        for _ in 0..<2000 {await Task.yield()}
        #expect(seen.live.isEmpty);#expect(flags.reads.withLock{$0}==0);#expect(try await store.load(id).header.liveSequence==nil)
        c.captureEnded()
    }
    // spec: recording R34
    @Test func aLiveReadOrDecodeFailureWarnsWithItsCodeAndCancellationDoesNot() async throws {
        let (c,_,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);start(c,id,flags)
        flags.failReads.withLock{$0=true}
        c.setLiveViewVisible(true);try await until{seen.warnings.count==1};try await idle(pool)
        flags.failReads.withLock{$0=false};flags.failDecodes.withLock{$0=true}
        c.setLiveViewVisible(false);c.setLiveViewVisible(true);try await until{seen.warnings.count==2};try await idle(pool)
        #expect(seen.warnings==["live-read-failed","live-decode-failed"])
        // Hiding the view cancels live work in its sleep: that is no failure.
        flags.failDecodes.withLock{$0=false}
        c.setLiveViewVisible(false);c.setLiveViewVisible(true);try await until{seen.live.count==2}
        c.setLiveViewVisible(false);try await idle(pool)
        for _ in 0..<2000 {await Task.yield()}
        #expect(seen.warnings==["live-read-failed","live-decode-failed"])
        c.captureEnded()
    }
    // spec: recording R34
    @Test func aFailedLivePublicationStopsLiveWithACodeOnlyWarning() async throws {
        let (c,store,pool,flags,seen,id,root)=try await rig();defer{try? FileManager.default.removeItem(at:root)}
        try await ready(c,seen);start(c,id,flags)
        flags.failWrites.withLock{$0=true}
        c.setLiveViewVisible(true);try await until{!seen.warnings.isEmpty}
        try await idle(pool)
        let reads=flags.reads.withLock{$0}
        for _ in 0..<2000 {await Task.yield()}
        #expect(seen.warnings==["live-save-failed"]);#expect(flags.reads.withLock{$0}==reads,"live work stopped")
        #expect(seen.live.isEmpty);#expect(try await store.load(id).header.liveSequence==nil)
        // Opening the view again publishes the kept words; the failed write's sequence is not used again.
        flags.failWrites.withLock{$0=false}
        c.setLiveViewVisible(false);c.setLiveViewVisible(true)
        try await until{seen.live.count==2}
        #expect(seen.live.map{$0.header.liveSequence}==[2,3])
        #expect(seen.live.last?.body.lines.map(\.id)==["live-microphone-0","live-system-0"])
        #expect(seen.warnings==["live-save-failed"])
        c.setLiveViewVisible(false);try await idle(pool)
        c.captureEnded()
    }
}
