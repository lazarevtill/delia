// The final run of a note through DeliaNotes (docs/specs/recording.md R1 to R12, R18 to R24, R33, R35): the effects
// with a fake engine that counts its real loads and decodes, failure and cancellation at every step, and the
// configuration the runner is composed from.
import Foundation
import Testing
import Synchronization
@testable import DeliaNotes
import DeliaCore
import DeliaStore
@testable import DeliaSpeech

private final class Counts:Sendable {
    struct Value:Sendable {var acquired=0,decoded=0,alive=0,begun=0,ended=0,swept=0,published=0;var releasedBeforeDiarize=false}
    let state=Mutex(Value())
}
private final class FakeDecoder:SpeechEngine,Sendable {
    let count:Counts,failing:Bool,gate:Gate?
    let chunkPlan=ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)
    init(_ count:Counts,failing:Bool=false,gate:Gate?=nil){
        self.count=count;self.failing=failing;self.gate=gate;count.state.withLock{$0.acquired+=1;$0.alive+=1}
    }
    deinit {count.state.withLock{$0.alive-=1}}
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
        count.state.withLock{$0.decoded+=1}
        await gate?.wait()
        return failing ? nil : [TimedWord(text:"hello",start:offset+0.1,end:offset+0.4)]
    }
}
/// A door a fake waits at until the test opens it.
private actor Gate {
    private var open=false,waiters:[CheckedContinuation<Void,Never>]=[]
    private(set) var arrived=0
    func wait() async {arrived+=1;if open {return};await withCheckedContinuation{waiters.append($0)}}
    func release() {open=true;let all=waiters;waiters=[];for w in all {w.resume()}}
}
/// Waits up to five seconds for `condition`.
private func until(_ condition:@Sendable()async->Bool) async throws {
    let clock=ContinuousClock(),deadline=clock.now.advanced(by:.seconds(5))
    while !(await condition()) {
        try #require(clock.now<deadline,"condition within 5 s")
        try await Task.sleep(for:.milliseconds(1))
    }
}
/// The fake engine's chunk plan, as the pool knows it before loading.
private let fakePlans=["fixture":ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)]
private let transcriptParameters=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,
    echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
private func parameters(diarize:Bool,plan:ChunkPlan = .init(maxSamples:16000,quietWindow:160,search:1600))->RunParameters {
    RunParameters(engineKey:"fixture",chunkPlan:plan,
        transcript:transcriptParameters,autoSeconds:20,cyrillicShare:0.6,callWords:1,roomWords:20,
        fingerprint:String(repeating:"a",count:64),meName:"Me",activityReason:"test",personName:{"Person \($0)"},needsDiarization:diarize)
}
private func fixtureStore(atomicWrite:@escaping @Sendable(Data,URL)throws->Void = {try writeAtomic($0,to:$1)}) async throws ->(NoteStore,URL,String) {
    let root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    let store=try NoteStore(dir:DataDir.at(root),headerLimit:65536,atomicWrite:atomicWrite)
    let note=try await store.create(startMs:1,title:"fixture",startLocal:"fixture")
    let folder=try store.folder(note.header.id)
    for source in CaptureSource.allCases {try Data(repeating:0,count:44).write(to:folder.appending(path:source.file))}
    _=try await store.update(note.header.id) {n in
        n.header.status = .processing;n.header.endMs=3001;n.header.stopSamples=40000;n.header.recorded=CaptureSource.allCases
        n.body.myNotes="owner notes"
        n.body.lines=liveLines([LiveWord(id:0,word:TimedWord(text:"old",start:0,end:1),lineStart:true)],source:.system,parameters:transcriptParameters)
        n.body.speakers=liveSpeakers(me:"Me",others:"Others")
    }
    return(store,root,note.header.id)
}
private let speech:@Sendable(URL,Int,Int)throws->[Float]={_,_,n in [Float](repeating:0.2,count:n)}
private func fakeIO(_ count:Counts,read:@escaping @Sendable(URL,Int,Int)throws->[Float]=speech,
    diarize:@escaping @Sendable()async throws->[VoiceTurn]={[VoiceTurn(speaker:"a",start:0,end:3)]},
    sweep:@escaping @Sendable()async throws->RetentionUpdate={RetentionUpdate()})->RunIO {
    RunIO(length:{_ in 40000},read:read,diarize:{_,_,_ in try await diarize()},sweep:{
        count.state.withLock{$0.swept+=1};return try await sweep()
    },publish:{_ in count.state.withLock{$0.published+=1}})
}
private func hooks(_ count:Counts)->ActivityHooks {
    ActivityHooks(begin:{count.state.withLock{$0.begun+=1};return UUID()},end:{_ in count.state.withLock{$0.ended+=1}})
}
/// Nothing of the run is left: no lease, no admission and no engine.
private func released(_ pool:DecoderPool,_ count:Counts) async {
    #expect(await pool.leaseCount==0)
    #expect(await pool.admission.occupancy().isEmpty)
    #expect(count.state.withLock{$0.alive}==0)
}

// Every test has a one-minute limit: a run that deadlocks, as one holding a decoder lease into diarization would,
// fails instead of hanging the gate.
// spec: recording R2 R29 R33 R35
@Test(.timeLimit(.minutes(1))) func autoDecodesEachChunkOnceAndAcquiresOneDecoderPerRun() async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    let count=Counts(),pool=DecoderPool(plans:fakePlans,factory:{_ in FakeDecoder(count)})
    let reader:@Sendable(URL,Int,Int)throws->[Float]={_,_,n in [Float](repeating:0.2,count:n)}
    let chunks=try planChunks(total:40000,plan:parameters(diarize:true).chunkPlan,read:{_,n in [Float](repeating:0.2,count:n)})
    let io=RunIO(length:{_ in 40000},read:reader,diarize:{_,_,_ in
        count.state.withLock{$0.releasedBeforeDiarize = $0.alive==0}
        return [VoiceTurn(speaker:"a",start:0,end:3)]
    },sweep:{count.state.withLock{$0.swept+=1};return RetentionUpdate()},publish:{_ in})
    let hooks=ActivityHooks(begin:{count.state.withLock{$0.begun+=1};return UUID()},end:{_ in count.state.withLock{$0.ended+=1}})
    try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:true),io:io,activity:hooks)
    let v=count.state.withLock{$0}
    #expect(v.acquired==1);#expect(v.decoded==chunks.count*2);#expect(v.releasedBeforeDiarize)
    #expect(v.begun==1 && v.ended==1 && v.swept==1)
    let saved=try await store.load(id)
    #expect(saved.header.status == .ready);#expect(saved.body.myNotes=="owner notes")
    #expect(saved.body.lines.allSatisfy{!$0.id.hasPrefix("live-")})
    #expect(!saved.body.speakers.contains{$0.id=="others"})
}
/// The user's vocabulary as the app holds it, which a test changes while a run is held.
private final class SavedWords:Sendable {let state=Mutex<[VocabularyEntry]>([])}
// spec: vocabulary R3: a run writes its lines once by the vocabulary saved as it saves them ready, not as it began, and a
// re-transcription writes the words heard again the same way; the live lines before were not written by it
@Test(.timeLimit(.minutes(1))) func aRunWritesItsLinesOnceByTheVocabularySavedAsItSaves() async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    #expect(try await store.load(id).body.lines.map(\.text)==["old"])
    let gate=Gate(),words=SavedWords()
    words.state.withLock{$0=[VocabularyEntry(heard:"hello",written:"Hi")]}
    let pool=DecoderPool(plans:fakePlans,factory:{_ in FakeDecoder(Counts(),gate:gate)})
    let io=RunIO(length:{_ in 40000},read:speech,diarize:{_,_,_ in []},sweep:{RetentionUpdate()},publish:{_ in},
        vocabulary:{words.state.withLock{$0}})
    let run=Task{try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:false),io:io)}
    try await until{await gate.arrived>0}
    // Saved while the run decodes: the run takes this one. It writes more than it matches, so a second pass would show.
    words.state.withLock{$0=[VocabularyEntry(heard:"hello",written:"hello hello")]}
    await gate.release()
    #expect(try await run.value == nil)
    // The three words heard, each written as the vocabulary saved last writes it, once.
    let written=["hello hello hello hello hello hello"]
    #expect(try await store.load(id).body.lines.map(\.text)==written)
    try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.retranscribe(.auto),parameters:parameters(diarize:false),io:io)
    #expect(try await store.load(id).body.lines.map(\.text)==written)
}
// spec: recording R5 R8 R31
@Test(.timeLimit(.minutes(1))) func saveBeforeSweepAndDeleteFailureStaysReady() async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    let pool=DecoderPool(plans:fakePlans,factory:{_ in FakeDecoder(Counts())})
    let io=RunIO(length:{_ in 40000},read:{_,_,n in [Float](repeating:0,count:n)},diarize:{_,_,_ in []},sweep:{
        let saved=try await store.load(id);#expect(saved.header.status == .ready)
        throw RunnerFailure("delete-failed")
    },publish:{_ in})
    try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:false),io:io)
    let saved=try await store.load(id);#expect(saved.header.status == .ready)
}
// spec: recording R32
@Test(.timeLimit(.minutes(1))) func missingRecordedSourcePreservesTranscript() async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    _=try await store.update(id){$0.header.status = .ready}
    let before=try await store.load(id)
    try FileManager.default.removeItem(at:store.folder(id).appending(path:CaptureSource.system.file))
    do {_=try await store.beginRun(id,generation:"g",purpose:.retranscribe(.ru),length:{_ in 40000});Issue.record("expected missing source")}
    catch RunStoreError.unavailable {}
    #expect(try await store.load(id)==before)
}
// spec: recording R34 R35
@Test(.timeLimit(.minutes(1))) func followOnlyIfPreviouslyAtBottomAndFinalAnchorsByTime() {
    let lines=liveLines([LiveWord(id:0,word:TimedWord(text:"a",start:1,end:2),lineStart:true),LiveWord(id:1,word:TimedWord(text:"b",start:10,end:11),lineStart:true)],
        source:.microphone,parameters:transcriptParameters)
    #expect(followAction(wasAtBottom:true,anchor:nil,lines:lines) == .bottom)
    #expect(followAction(wasAtBottom:false,anchor:.init(timeMs:10500,offset:7),lines:lines) == .anchor(lineID:lines[1].id,offset:7))
}
// spec: recording R5 R31; one failed unlink still reports the affected note and disables re-transcription.
@Test(.timeLimit(.minutes(1))) func partialRetentionPublishesAffectedIDWithoutUndoingReady() async throws {
    let root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    defer{try? FileManager.default.removeItem(at:root)}
    let store=try NoteStore(dir:DataDir.at(root),headerLimit:65536,removeRetainedFile:{url in
        if url.lastPathComponent==CaptureSource.system.file {throw RunnerFailure("delete-failed")}
        try FileManager.default.removeItem(at:url)
    })
    var note=try await store.create(startMs:1,title:"",startLocal:"")
    note.header.recorded=CaptureSource.allCases;note.header.status = .ready;note.header.endMs=2;note.header.stopSamples=0
    try await store.save(note)
    let folder=try store.folder(note.header.id)
    for source in CaptureSource.allCases {try Data(repeating:0,count:44).write(to:folder.appending(path:source.file))}
    let events=try await store.sweepAvailability(budget:0)
    #expect(events.availability==[AudioAvailability(id:note.header.id,audioKept:false)])
    #expect(events.failures.count==1);#expect(events.failures.first?.code=="delete-failed")
    #expect(try await store.load(note.header.id).header.status == .ready)
    #expect(FileManager.default.fileExists(atPath:folder.appending(path:CaptureSource.system.file).path))
    #expect(!FileManager.default.fileExists(atPath:folder.appending(path:CaptureSource.microphone.file).path))
}

// spec: recording R3 R4 R24
@Test(.timeLimit(.minutes(1))) func oneDecoderAcquisitionPerRun() async throws {
    // Exact digital silence decodes nothing and loads no engine; speech loads one, shared by both sources.
    for silent in [true,false] {
        let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
        let count=Counts(),pool=DecoderPool(plans:fakePlans,factory:{_ in FakeDecoder(count)})
        let read:@Sendable(URL,Int,Int)throws->[Float]={_,_,n in [Float](repeating:silent ? 0:0.2,count:n)}
        let result=try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:false),
            io:fakeIO(count,read:read),activity:hooks(count))
        #expect(result==nil)
        let v=count.state.withLock{$0}
        #expect(v.acquired==(silent ? 0:1));#expect((v.decoded==0)==silent)
        #expect(v.begun==1 && v.ended==1 && v.swept==1 && v.published==1)
        await released(pool,count)
        let saved=try await store.load(id)
        #expect(saved.header.status == .ready)
        if silent {
            #expect(saved.body.lines.isEmpty);#expect(saved.body.speakers.map(\.id)==["me"])
            #expect(saved.header.detectedLanguage == .und)
        }
    }
}

/// Where a run fails: a read while planning, a source whose length changed after admission, a chunk, the progress
/// saved after a chunk, the diarizer, the ready save or the sweep after it.
enum RunFault:CaseIterable {case prepare,length,decode,progress,diarize,save,sweep}
// spec: recording R5 R6 R7 R8 R32 R35
@Test(.timeLimit(.minutes(1)),arguments:RunFault.allCases) func activityEndsOnEveryExit(_ fault:RunFault) async throws {
    let failReady=Mutex(fault == .save)
    let(store,root,id)=try await fixtureStore(atomicWrite:{data,url in
        let header=(try? NoteCodec.decode(data))?.header
        if failReady.withLock({$0}),header?.status == .ready {throw POSIXError(.EIO)}
        // Sequence 1 is preparing, 2 the first chunk's progress.
        if fault == .progress,header?.status == .processing,header?.runSequence==2 {throw POSIXError(.EIO)}
        try writeAtomic(data,to:url)
    });defer{try? FileManager.default.removeItem(at:root)}
    let count=Counts(),pool=DecoderPool(plans:fakePlans,factory:{_ in FakeDecoder(count,failing:fault == .decode)})
    let lengths=Mutex(0)
    let faulty=fakeIO(count,read:{url,offset,n in
        // Not a code a failed note stores: the step's own code is recorded instead.
        if fault == .prepare {throw RunnerFailure("delete-failed")};return try speech(url,offset,n)
    },diarize:{
        if fault == .diarize {throw POSIXError(.EIO)};return [VoiceTurn(speaker:"a",start:0,end:3)]
    },sweep:{
        if fault == .sweep {throw POSIXError(.EIO)};return RetentionUpdate()
    })
    // Admission checks both sources' lengths; the system WAV is one sample short when the run checks them again.
    let io=RunIO(length:{url in
        lengths.withLock{$0+=1;return fault == .length && $0>2 && url.lastPathComponent==CaptureSource.system.file ? 39999:40000}
    },read:faulty.read,diarize:faulty.diarize,sweep:faulty.sweep,publish:faulty.publish)
    let before=try await store.load(id)
    let result=try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:true),
        io:io,activity:hooks(count))
    let v=count.state.withLock{$0},saved=try await store.load(id)
    #expect(v.begun==1 && v.ended==1);#expect(v.published==1)
    await released(pool,count)
    switch fault {
    case .prepare,.length:#expect(v.acquired==0 && v.decoded==0)
    case .decode,.progress:#expect(v.acquired==1 && v.decoded==1,"no inference after the failed chunk")
    default:#expect(v.acquired==1)
    }
    if fault == .sweep {
        #expect(result=="delete-failed");#expect(saved.header.status == .ready);#expect(v.swept==1)
    } else {
        let code=[RunFault.prepare:"audio-unreadable",.length:"audio-unreadable",.decode:"decode-failed",.progress:"save-failed",.diarize:"diarize-failed",.save:"save-failed"][fault]!
        #expect(result==nil);#expect(v.swept==0,"no sweep after a failure")
        #expect(saved.header.status == .failed);#expect(saved.body.error==NoteFailure(code:code))
        #expect(saved.body.lines==before.body.lines && saved.body.speakers==before.body.speakers,"a failed run keeps the live lines")
        #expect(saved.body.myNotes=="owner notes")
    }
}

/// The last part is followed by linking voices. Save and show completion only once, after that succeeds.
// spec: recording R6 R33
@Test(.timeLimit(.minutes(1))) func speakerProgressCompletesOnceAfterLinkingVoices() async throws {
    let (store, root, id) = try await fixtureStore()
    defer { try? FileManager.default.removeItem(at: root) }
    let count = Counts(), pool = DecoderPool(plans: fakePlans, factory: { _ in FakeDecoder(count) })
    let counts = Mutex([Int]())
    let io = RunIO(length: { _ in 40000 }, read: speech, diarize: { _, total, progress in
        await progress(total / 2, total)
        await progress(total, total)
        #expect(counts.withLock { $0 } == [0, total / 2])
        return [VoiceTurn(speaker: "a", start: 0, end: 3)]
    }, sweep: { RetentionUpdate() }, publish: { _ in }, progress: { event in
        if case .diarizing = event.stage { counts.withLock { $0.append(event.completed) } }
    })
    try await NoteRunner(store: store, pool: pool).run(id: id, purpose: .stopped, parameters: parameters(diarize: true),
        io: io, activity: hooks(count))
    #expect(counts.withLock { $0 } == [0, 20000, 40000])
}

// spec: recording R6 R33
@Test(.timeLimit(.minutes(1))) func aProgressWriteFailureStopsTheDiarizer() async throws {
    let failNext=Mutex(false),parts=Mutex(0)
    let(store,root,id)=try await fixtureStore(atomicWrite:{data,url in
        if failNext.withLock({defer{$0=false};return $0}) {throw POSIXError(.EIO)}
        try writeAtomic(data,to:url)
    });defer{try? FileManager.default.removeItem(at:root)}
    let count=Counts(),pool=DecoderPool(plans:fakePlans,factory:{_ in FakeDecoder(count)})
    let io=RunIO(length:{_ in 40000},read:speech,diarize:{_,_,progress in
        failNext.withLock{$0=true} // the first part's progress cannot be saved
        for part in 1...3 {
            try Task.checkCancellation();parts.withLock{$0+=1}
            await progress(part,3)
        }
        return [VoiceTurn(speaker:"a",start:0,end:3)]
    },sweep:{count.state.withLock{$0.swept+=1};return RetentionUpdate()},publish:{_ in count.state.withLock{$0.published+=1}})
    let result=try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:true),io:io,activity:hooks(count))
    #expect(result==nil);#expect(parts.withLock{$0}==1,"no diarization after the failed progress save")
    let v=count.state.withLock{$0},saved=try await store.load(id)
    #expect(v.swept==0 && v.published==1);#expect(v.begun==1 && v.ended==1)
    await released(pool,count)
    #expect(saved.header.status == .failed);#expect(saved.body.error==NoteFailure(code:"save-failed"))
    #expect(saved.body.lines.map(\.text)==["old"])
}

enum RunBoundary:CaseIterable {case load,decode,save}
// spec: recording R12 R22 R35
@Test(.timeLimit(.minutes(1)),arguments:RunBoundary.allCases) func cancellationLeavesTheNoteProcessing(_ boundary:RunBoundary) async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    let count=Counts(),gate=Gate(),loading=Mutex(false),loaded=DispatchSemaphore(value:0)
    let pool=DecoderPool(plans:fakePlans,factory:{_ in
        if boundary == .load {loading.withLock{$0=true};loaded.wait()}
        return FakeDecoder(count,gate:boundary == .decode ? gate:nil)
    })
    let io=fakeIO(count,diarize:{
        if boundary == .save {await gate.wait()};return [VoiceTurn(speaker:"a",start:0,end:3)]
    })
    let before=try await store.load(id)
    let run=Task {try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:true),io:io,activity:hooks(count))}
    if boundary == .load {try await until{loading.withLock{$0}}} else {try await until{await gate.arrived==1}}
    run.cancel()
    loaded.signal();await gate.release()
    await #expect(throws:CancellationError.self) {try await run.value}
    let v=count.state.withLock{$0},saved=try await store.load(id)
    #expect(v.begun==1 && v.ended==1);#expect(v.swept==0);#expect(v.published==0)
    let chunks=try planChunks(total:40000,plan:parameters(diarize:true).chunkPlan,read:{_,n in [Float](repeating:0.2,count:n)}).count
    #expect(v.decoded==[RunBoundary.load:0,.decode:1,.save:chunks*2][boundary]!,"no inference after cancellation")
    await released(pool,count)
    #expect(saved.header.status == .processing,"launch recovery runs it again");#expect(saved.body.error==nil)
    #expect(saved.body.lines==before.body.lines)
}
// spec: recording R22 R35
@Test(.timeLimit(.minutes(1))) func aCancelDuringTheSavingProgressSavesNothing() async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    let count=Counts(),gate=Gate(),pool=DecoderPool(plans:fakePlans,factory:{_ in FakeDecoder(count)})
    let quiet=fakeIO(count)
    let io=RunIO(length:quiet.length,read:quiet.read,diarize:quiet.diarize,sweep:quiet.sweep,publish:quiet.publish,progress:{event in
        if event.stage == .saving {await gate.wait()}
    })
    let before=try await store.load(id)
    let run=Task {try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:true),io:io,activity:hooks(count))}
    try await until{await gate.arrived==1}
    run.cancel();await gate.release()
    await #expect(throws:CancellationError.self) {try await run.value}
    let v=count.state.withLock{$0},saved=try await store.load(id)
    #expect(v.published==0 && v.swept==0);#expect(v.begun==1 && v.ended==1)
    await released(pool,count)
    #expect(saved.header.status == .processing);#expect(saved.body.lines==before.body.lines)
}
// spec: recording R35
@Test(.timeLimit(.minutes(1))) func aCancelledCallerCannotFinishARun() async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    let (token,_)=try await store.beginRun(id,generation:"g",purpose:.stopped,length:{_ in 40000})
    let before=try await store.load(id)
    let finish=Task {
        withUnsafeCurrentTask {$0?.cancel()}
        return try await store.finishRun(token,transcript:BuiltTranscript(speakers:[],lines:[]),detected:.und)
    }
    await #expect(throws:CancellationError.self) {try await finish.value}
    #expect(try await store.load(id)==before)
}
// spec: recording R9 R35
@Test(.timeLimit(.minutes(1))) func staleRunCannotOverwriteANewerRun() async throws {
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    let count=Counts(),gate=Gate(),pool=DecoderPool(plans:fakePlans,factory:{_ in FakeDecoder(count,gate:gate)})
    let run=Task {try await NoteRunner(store:store,pool:pool).run(id:id,purpose:.stopped,parameters:parameters(diarize:true),io:fakeIO(count),activity:hooks(count))}
    try await until{await gate.arrived==1}
    let (newer,_)=try await store.beginRun(id,generation:"newer",purpose:.stopped,length:{_ in 40000})
    await gate.release()
    await #expect(throws:RunStoreError.stale) {try await run.value}
    let v=count.state.withLock{$0},saved=try await store.load(id)
    #expect(v.decoded==1);#expect(v.swept==0);#expect(v.published==0,"nothing published over the newer run")
    #expect(v.begun==1 && v.ended==1)
    await released(pool,count)
    #expect(saved.header.runGeneration==newer.generation);#expect(saved.header.status == .processing)
    #expect(saved.body.lines.map(\.text)==["old"]);#expect(saved.body.error==nil)
}
// spec: speech R2; spec: recording R9 R32
@Test(.timeLimit(.minutes(1)),arguments:[true,false]) func aChunkPlanOtherThanTheEnginesIsRefusedBeforeAdmission(silent:Bool) async throws {
    // A silent re-transcription would decode nothing; a run with sound would load the engine. Neither may start.
    let(store,root,id)=try await fixtureStore();defer{try? FileManager.default.removeItem(at:root)}
    if silent {_=try await store.update(id){$0.header.status = .ready}}
    let count=Counts(),pool=DecoderPool(plans:fakePlans,factory:{_ in FakeDecoder(count)})
    let wrong=parameters(diarize:false,plan:.init(maxSamples:8000,quietWindow:160,search:1600))
    let read:@Sendable(URL,Int,Int)throws->[Float]={_,_,n in [Float](repeating:silent ? 0:0.2,count:n)}
    let before=try await store.load(id)
    await #expect(throws:LiveRuleError.config) {
        try await NoteRunner(store:store,pool:pool).run(id:id,purpose:silent ? .retranscribe(.ru):.stopped,parameters:wrong,
            io:fakeIO(count,read:read),activity:hooks(count))
    }
    let v=count.state.withLock{$0}
    #expect(v.acquired==0 && v.decoded==0);#expect(v.begun==0 && v.ended==0);#expect(v.published==0 && v.swept==0)
    await released(pool,count)
    #expect(try await store.load(id)==before,"a refused run leaves the note as it was")
}

private let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func shared(_ name:String) throws->Data {try Data(contentsOf:root.appending(path:"shared/config/"+name))}
/// The JSON of `data` with `change` applied to its top-level object.
private func edited(_ data:Data,_ change:(inout [String:Any])->Void) throws->Data {
    var object=try #require(try JSONSerialization.jsonObject(with:data) as? [String:Any])
    change(&object);return try JSONSerialization.data(withJSONObject:object)
}
private func nested(_ object:inout [String:Any],_ key:String,_ change:(inout [String:Any])->Void) {
    var inner=object[key] as! [String:Any];change(&inner);object[key]=inner
}
private func compose(settings:Data,speech:Data,manifest:Data) throws->RunParameters {
    try JSONDecoder().decode(TranscriptionSettings.self,from:settings)
        .parameters(speechData:speech,manifestData:manifest,me:"Me",person:{"Person \($0)"})
}
// spec: recording R33
@Test(.timeLimit(.minutes(1))) func settingsRefuseAnUnacceptedDiarizer() throws {
    let unaccepted=try edited(shared("transcription-mac.json")){$0["diarizerAccepted"]=false}
    #expect(throws:LiveRuleError.config) {
        try compose(settings:unaccepted,speech:shared("speech.json"),manifest:shared("models-mac.json"))
    }
}
// spec: recording R29 R33; spec: speech R2; spec: voice-prints R4
@Test(.timeLimit(.minutes(1))) func theCheckedInSettingsCompose() throws {
    let data=try shared("transcription-mac.json"),manifest=try shared("models-mac.json")
    let settings=try JSONDecoder().decode(TranscriptionSettings.self,from:data)
    #expect(settings.diarizerAccepted)
    let p=try compose(settings:data,speech:shared("speech.json"),manifest:manifest)
    let config=try SpeechConfig(json:shared("speech.json"))
    #expect(p.engineKey=="parakeet-ultra-coreml");#expect(p.chunkPlan==config.chunkPlan(.parakeet))
    #expect(p.callWords==5 && p.roomWords==20);#expect(p.autoSeconds==20 && p.cyrillicShare==0.6)
    #expect(p.transcript.pauseSeconds==1.4);#expect(p.activityReason=="Transcribing a recording")
    #expect(p.needsDiarization);#expect(p.personName(2)=="Person 2");#expect(p.meName=="Me")
    // The print fingerprint the runner stores is the configured one, derived from its inputs.
    #expect(p.fingerprint==settings.fingerprint)
    #expect(p.fingerprint==sherpaPrintFingerprint(manifest:try ModelManifest(json:manifest),set:settings.diarizerSet,printMaxSeconds:settings.diarization.printMaxSeconds))
}
// spec: speech R2; spec: recording R33
@Test(.timeLimit(.minutes(1))) func invalidSettingsAreConfigurationErrors() throws {
    let settings=try shared("transcription-mac.json"),speech=try shared("speech.json"),manifest=try shared("models-mac.json")
    let rows=try #require(try JSONSerialization.jsonObject(with:manifest) as? [[String:Any]])
    let withoutDiarizer=try JSONSerialization.data(withJSONObject:rows.filter{!(($0["name"] as? String) ?? "").hasPrefix("diarizer-pyannote3-campplus/")})
    let cases:[(Data,Data,Data)]=[
        (try edited(settings){nested(&$0,"live"){$0["pauseSeconds"]=0}},speech,manifest),
        (try edited(settings){nested(&$0,"diarization"){$0["fragmentShare"]=2}},speech,manifest),
        (try edited(settings){nested(&$0,"diarization"){$0["fragmentLongestShare"]=(-0.01)}},speech,manifest),
        (try edited(settings){nested(&$0,"diarization"){$0["fragmentLongestShare"]=1.01}},speech,manifest),
        (try edited(settings){nested(&$0,"diarization"){$0["fragmentLongestLimitSeconds"]=1}},speech,manifest),
        (try edited(settings){nested(&$0,"diarization"){$0["fragmentTotalSeconds"]=1}},speech,manifest),
        (try edited(settings){$0["threads"]=0},speech,manifest),
        (try edited(settings){$0["variant"]="v3"},speech,manifest),
        (try edited(settings){nested(&$0,"nemotron"){$0["set"]="absent"}},speech,manifest),
        (try edited(settings){nested(&$0,"nemotron"){$0["preset"]="absent"}},speech,manifest),
        (try edited(settings){nested(&$0,"nemotron"){$0["threshold"]=0}},speech,manifest),
        (try edited(settings){nested(&$0,"nemotron"){$0["paddingFrames"]=400}},speech,manifest),
        (try edited(settings){$0["diarizerSet"]="absent"},speech,manifest),
        (settings,try edited(speech){nested(&$0,"transcript"){$0["echoShare"]=1.5}},manifest),
        (settings,try edited(speech){nested(&$0,"transcript"){$0["pauseSeconds"]=0}},manifest),
        (settings,try edited(speech){nested(&$0,"auto"){$0["cyrillicShare"]=2}},manifest),
        (settings,try edited(speech){nested(&$0,"diarizer"){$0["callWords"]=(-1)}},manifest),
        (settings,try edited(speech){nested(&$0,"cut"){$0["quietWindowSeconds"]=0}},manifest),
        (settings,try edited(speech){nested(&$0,"engines"){nested(&$0,"mac"){nested(&$0,"parakeet"){$0["maxChunkSeconds"]=20}}}},manifest),
        (settings,speech,withoutDiarizer),
        (try edited(settings){nested(&$0,"measurement"){$0["liveFeedMs"]=0}},speech,manifest),
        (try edited(settings){nested(&$0,"measurement"){$0["liveShiftSeconds"]=1e20}},speech,manifest),
        (try edited(settings){nested(&$0,"measurement"){$0["liveTailSeconds"]=(-1)}},speech,manifest),
    ]
    for (index,(s,sp,m)) in cases.enumerated() {
        #expect(throws:LiveRuleError.config,"case \(index)") {try compose(settings:s,speech:sp,manifest:m)}
    }
}
// spec: speech R2; spec: recording R33
@Test(.timeLimit(.minutes(1))) func durationsTooLargeForSamplesAreConfigurationErrors() throws {
    // Finite, positive and far too large: converting any of them to a sample count would trap.
    let settings=try shared("transcription-mac.json"),speech=try shared("speech.json"),manifest=try shared("models-mac.json")
    let cases:[(Data,Data)]=[
        (settings,try edited(speech){nested(&$0,"engines"){nested(&$0,"mac"){nested(&$0,"parakeet"){$0["maxChunkSeconds"]=1e20}}}}),
        (settings,try edited(speech){nested(&$0,"cut"){$0["quietWindowSeconds"]=1e20}}),
        (settings,try edited(speech){nested(&$0,"cut"){$0["searchSeconds"]=1e20}}),
        (try edited(settings){nested(&$0,"diarization"){$0["quietWindowSeconds"]=1e20}},speech),
        (try edited(settings){nested(&$0,"diarization"){$0["cutSearchSeconds"]=1e20}},speech),
    ]
    for (index,(s,sp)) in cases.enumerated() {
        #expect(throws:LiveRuleError.config,"case \(index)") {try compose(settings:s,speech:sp,manifest:manifest)}
    }
}
