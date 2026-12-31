// The final queue and its coordinator (docs/specs/setup.md R22, docs/specs/recording.md R9, R22, R29, R30, R32): a note
// waiting for its engine runs once when the engine is ready, a lost engine parks it until a fresh ready, recording takes
// the decoder back, and Retry, re-transcription and a language change go through the store's transactions.
import Foundation
import Testing
import Synchronization
import DeliaCore
@testable import DeliaAudio
@testable import DeliaSpeech
import DeliaStore
@testable import DeliaNotes

private let plan=ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)
private final class Words:SpeechEngine,Sendable {
    let chunkPlan:ChunkPlan
    let entered:Door?,held:Door?,calls=Mutex(0)
    init(plan:ChunkPlan=plan,entered:Door?=nil,held:Door?=nil){chunkPlan=plan;self.entered=entered;self.held=held}
    func decode(_ samples:[Float],at offset:Double) async->[TimedWord]? {
        if calls.withLock({$0+=1;return $0})==1,let held {await entered?.release();await held.hold()}
        return [TimedWord(text:"hello",start:offset+0.1,end:offset+0.4)]
    }
}
private struct Turns:DiarizationEngine {
    let missing:@Sendable()->Bool
    func diarize(total:Int,read:@Sendable(Int,Int)throws->[Float],progress:@Sendable(Int,Int)async->Void) async throws->[VoiceTurn] {
        if missing() {throw ModelAvailabilityError.unavailable("diarizer")}
        return [VoiceTurn(speaker:"a",start:0,end:2)]
    }
}
/// What the coordinator told the app.
@MainActor private final class Seen {
    var saved:[StoredNote]=[],started=0,models:Set<String>=[],failed:Set<String>=[],parked=0,runs:[String]=[]
    var ready:Door?
    func note(_ note:StoredNote) {saved.append(note);if note.header.status == .ready,let ready {Task{await ready.release()}}}
}
/// Asks for `set` and waits until the coordinator and its queue both have it ready, from generation 1.
@MainActor private func ready(_ c:TranscriptionCoordinator,_ seen:Seen,_ set:String="engine") async throws {
    await c.models.request(set);try await until{seen.models.contains(set)}
    await c.queue.modelReady(ModelReady(set:set,generation:1))
}
private let transcript=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
private let live=LiveParameters(intervalMs:250,maximumSeconds:6,minimumWindowSeconds:4,maximumLatencySeconds:6,pauseSeconds:0.4,minimumProgressSeconds:0.25,
    cutSearchSeconds:0.25,cutWindowSeconds:0.1,quietPeak:0.01,minimumInputSeconds:0.3,keepSeconds:30,blankRecoverySeconds:0.3)
@MainActor private func coordinator(_ store:NoteStore,_ pool:DecoderPool,_ seen:Seen,diarize:Bool=false,
    download:@escaping ModelWorkQueue.Action={_ in},cancelDownload:@escaping @Sendable(String)async->Void={_ in},
    diarizer:@escaping @Sendable()throws->any DiarizationEngine={throw CancellationError()})->TranscriptionCoordinator {
    let parameters=RunParameters(engineKey:"engine",chunkPlan:plan,transcript:transcript,autoSeconds:20,cyrillicShare:0.6,callWords:1,roomWords:20,
        fingerprint:String(repeating:"a",count:64),meName:"Me",activityReason:"test",personName:{"Person \($0)"},needsDiarization:diarize)
    let c=TranscriptionCoordinator(store:store,pool:pool,parameters:parameters,live:live,budget:Int64.max/2,download:download,cancelDownload:cancelDownload,
        loader:ModelLoader(pool:pool,minimum:{_ in 4800},isDiarizer:{$0=="diarizer"},firstDiarizerLoad:{_ in}),diarizerSet:"diarizer",diarizer:diarizer,
        speakerNames:liveSpeakers(me:"Me",others:"Others"),saved:{seen.note($0)},progress:{_ in},retained:{_ in},
        modelState:{set,_,state in
            if state == .ready {seen.models.insert(set)}
            if case .failed = state {seen.failed.insert(set)}
        })
    c.runStarted={seen.started+=1;seen.runs.append($0.id)}
    c.waiting={_,waits in if waits {seen.parked+=1}}
    return c
}
private func store() throws->NoteStore {
    try NoteStore(dir:DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)),headerLimit:262144)
}
/// A note as Stop leaves it, both sources recorded with sound, or with the given status.
private func note(_ store:NoteStore,_ status:NoteStatus = .processing,samples:Int=32000) async throws->String {
    var note=try await store.create(startMs:1,title:"test",startLocal:"test")
    note.header.status=status;note.header.recorded=[.microphone,.system]
    if status != .recording {note.header.stopSamples=samples;note.header.endMs=3}
    note.body.speakers=[NoteSpeaker(id:"me",name:"Me",color:0,isMe:true)]
    note.body.lines=[NoteLine(id:"old",speaker:"me",startMs:0,endMs:1,text:"old transcript")]
    try await store.save(note)
    for source in CaptureSource.allCases {
        let wav=try WavWriter(store.folder(note.header.id).appending(path:source.file))
        try wav.append([Float](repeating:0.2,count:samples));try wav.end(at:samples)
    }
    return note.header.id
}

@Suite(.timeLimit(.minutes(1))) struct TranscriptionQueueTests {
    // spec: setup R22 recording R30
    @Test @MainActor func installEventRunsPendingNotesOnce() async throws {
        let store=try store(),id=try await note(store),seen=Seen(),done=Door();seen.ready=done
        let loads=Mutex(0),pool=DecoderPool(plans:["engine":plan],factory:{_ in loads.withLock{$0+=1};return Words()})
        let c=coordinator(store,pool,seen),candidate=ResumeCandidate(id:id,endMs:3)
        c.recovered([candidate]);c.recovered([candidate])
        await c.models.request("engine");await done.wait();await c.queue.waitForFinalRelease()
        // The same install event again, and the same note again, admit nothing more.
        await c.queue.modelReady(ModelReady(set:"engine",generation:1))
        c.recovered([candidate]);for _ in 0..<1000 {await Task.yield()};await c.queue.waitForFinalRelease()
        #expect(seen.started==1);#expect(try await store.load(id).header.status == .ready)
        #expect(await pool.admission.occupancy().isEmpty)
    }
    // spec: setup R22 recording R30
    @Test @MainActor func noTimerWhileWaitingForModel() async throws {
        let store=try store(),id=try await note(store),seen=Seen(),done=Door(),held=Door();seen.ready=done
        let downloads=Mutex(0),pool=DecoderPool(plans:["engine":plan],factory:{_ in Words()})
        let c=coordinator(store,pool,seen,download:{_ in downloads.withLock{$0+=1};await held.wait()})
        await c.models.request("engine") // setup's step asks for it
        c.captureFinished(ResumeCandidate(id:id,endMs:3))
        for _ in 0..<10000 {await Task.yield()}
        // One download asked for the note's engine, and nothing else runs while it waits: no poll, no retry, no run.
        #expect(downloads.withLock{$0}==1);#expect(seen.started==0)
        #expect(try await store.load(id).header.status == .processing)
        await held.release();await done.wait()
        #expect(seen.started==1);#expect(downloads.withLock{$0}==1)
    }
    // spec: setup R22 recording R29 R30
    @Test @MainActor func staleLanguageInstallDoesNotSelectEngine() async throws {
        let runs=Mutex(0),done=Door()
        let q=TranscriptionQueue(run:{_ in runs.withLock{$0+=1};await done.release()},failed:{_,_ in},unavailable:{_,_ in 0})
        await q.modelUnavailable("engine",generation:2)
        await q.enqueue(PendingTranscription(id:"1",revision:0,engineSet:"engine"))
        // An install from before the engine was lost does not make it ready again.
        await q.modelReady(ModelReady(set:"engine",generation:1));for _ in 0..<1000 {await Task.yield()}
        #expect(runs.withLock{$0}==0)
        await q.modelReady(ModelReady(set:"engine",generation:3));await done.wait()
        #expect(runs.withLock{$0}==1)
        // A request of an older language revision is dropped when it reaches the front, without a run.
        let store=try store(),id=try await note(store),seen=Seen()
        _=try await store.update(id){$0.header.languageRevision=1}
        let before=try await store.load(id),loads=Mutex(0)
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in loads.withLock{$0+=1};return Words()}),seen)
        await c.queue.enqueue(PendingTranscription(id:id,revision:0,engineSet:"engine"))
        try await ready(c,seen)
        await c.queue.waitForFinalRelease()
        #expect(seen.started==0);#expect(try await store.load(id)==before);#expect(loads.withLock{$0}==1) // the first load only
    }
    // spec: recording R30 R34
    @Test func recordPreemptsFinalAndReleasesBeforeLive() async throws {
        let entered=Door(),held=Door(),done=Door(),attempts=Mutex(0)
        let pool=DecoderPool(plans:["engine":plan],factory:{_ in Words(entered:entered,held:held)})
        let q=TranscriptionQueue(run:{_ in
            attempts.withLock{$0+=1}
            let lease=try await pool.acquire("engine",priority:.utility)
            do {_=try await pool.decode(lease,[0.2],at:0,priority:.utility);try Task.checkCancellation();await pool.release(lease)}
            catch {await pool.release(lease);throw error}
            await done.release()
        },failed:{_,_ in Issue.record("a preempted run is not a failure")},unavailable:{_,_ in 0})
        await q.modelReady(ModelReady(set:"engine",generation:1))
        await q.enqueue(PendingTranscription(id:"1",revision:0,engineSet:"engine"));await entered.wait()
        await q.callChanged(active:true)
        let released=Mutex(false),release=Task {await q.waitForFinalRelease();released.withLock{$0=true}}
        for _ in 0..<1000 {await Task.yield()}
        // The decode already running finishes first; only then is the final lease gone.
        #expect(!released.withLock{$0})
        await held.release();await release.value
        #expect(await pool.admission.occupancy().isEmpty)
        let lease=try await pool.acquire("engine",priority:.userInitiated,live:true)
        #expect(attempts.withLock{$0}==1);await pool.release(lease)
        await q.callChanged(active:false);await done.wait()
        #expect(attempts.withLock{$0}==2)
    }
    // spec: recording R45: a meeting app's call detection sees holds the final queue as a recording does, and its end lets
    // the run go on
    @Test @MainActor func aDetectedCallHoldsTheQueueUntilItEnds() async throws {
        let store=try store(),id=try await note(store),seen=Seen(),done=Door();seen.ready=done
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in Words()}),seen)
        await c.callDetected(true).value
        await c.queue.enqueue(PendingTranscription(id:id,revision:0,engineSet:"engine"))
        try await ready(c,seen);await c.queue.waitForFinalRelease()
        #expect(seen.started==0);#expect(try await store.load(id).header.status == .processing)
        await c.callDetected(false).value;await done.wait()
        #expect(seen.started==1);#expect(try await store.load(id).header.status == .ready)
    }
    // spec: recording R45: a recording is a call: the queue goes on only once neither it nor the call detection sees holds it
    @Test @MainActor func theQueueGoesOnOnlyOnceTheRecordingAndTheDetectedCallBothEnded() async throws {
        let store=try store(),id=try await note(store),seen=Seen(),done=Door();seen.ready=done
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in Words()}),seen)
        c.captureRequested();await c.callDetected(true).value
        await c.queue.enqueue(PendingTranscription(id:id,revision:0,engineSet:"engine"))
        try await ready(c,seen)
        await c.callDetected(false).value;await c.queue.waitForFinalRelease()
        #expect(seen.started==0,"the recording still holds it")
        await c.callDetected(true).value;c.captureEnded()
        await c.callDetected(true).value // after the recording's end, so the queue has taken it
        await c.queue.waitForFinalRelease()
        #expect(seen.started==0,"the call still holds it")
        await c.callDetected(false).value;await done.wait()
        #expect(seen.started==1)
    }
    // spec: recording R45 R30: a call detection sees that starts while a run goes stops it after its current part, and the
    // run goes back first, running again from the start once the call ends, before the notes queued behind it
    @Test @MainActor func aDetectedCallStopsTheRunGoingWhichGoesBackFirst() async throws {
        let store=try store(),first=try await note(store),second=try await note(store),seen=Seen()
        let entered=Door(),held=Door(),hold=Mutex(false)
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in hold.withLock{$0} ? Words(entered:entered,held:held):Words()}),seen)
        try await ready(c,seen);hold.withLock{$0=true}
        await c.queue.enqueue(PendingTranscription(id:first,revision:0,engineSet:"engine"))
        await c.queue.enqueue(PendingTranscription(id:second,revision:0,engineSet:"engine"))
        await entered.wait()
        await c.callDetected(true).value;await held.release();await c.queue.waitForFinalRelease()
        #expect(seen.runs==[first]);#expect(try await store.load(first).header.status == .processing)
        await c.callDetected(false).value
        try await until{seen.saved.filter{$0.header.status == .ready}.count==2}
        #expect(seen.runs==[first,first,second])
    }
    // spec: recording R9 R30
    @Test func aRetryAcceptedWhileItsFailedRunEndsIsKept() async throws {
        let failedSaved=Door(),finish=Door(),runs=Mutex(0)
        let q=TranscriptionQueue(run:{_ in
            // The first run saves and publishes its failure, and its task has not ended yet.
            if runs.withLock({$0+=1;return $0})==1 {await failedSaved.release();await finish.wait()}
        },failed:{_,_ in},unavailable:{_,_ in 0})
        let item=PendingTranscription(id:"1",revision:0,engineSet:"engine")
        await q.modelReady(ModelReady(set:"engine",generation:1));await q.enqueue(item);await failedSaved.wait()
        // Retry saves processing again under the same revision.
        await q.retry(item);await finish.release()
        await q.waitForFinalRelease();await q.waitForFinalRelease()
        #expect(runs.withLock{$0}==2)
    }
    // spec: setup R22 recording R33
    @Test func aSetReadyWhileItsWaitIsHandledRunsTheNoteAtOnce() async throws {
        let inRun=Door(),proceed=Door(),runs=Mutex(0)
        let q=TranscriptionQueue(run:{_ in
            // The first run finds the diarizer not ready; its ready event lands before the queue takes the refusal.
            if runs.withLock({$0+=1;return $0})==1 {await inRun.release();await proceed.wait();throw ModelNotReady("diarizer")}
        },failed:{_,_ in Issue.record("waiting for a set is no failure")},unavailable:{_,_ in Issue.record("nothing was lost");return 0})
        await q.modelReady(ModelReady(set:"engine",generation:1))
        await q.enqueue(PendingTranscription(id:"1",revision:0,engineSet:"engine"));await inRun.wait()
        await q.modelReady(ModelReady(set:"diarizer",generation:1))
        await proceed.release()
        await q.waitForFinalRelease();await q.waitForFinalRelease()
        #expect(runs.withLock{$0}==2)
    }
    // spec: setup R21 R22
    @Test func aFreshReadyDuringTheLossReportIsKept() async throws {
        let reporting=Door(),proceed=Door(),runs=Mutex(0)
        let q=TranscriptionQueue(run:{_ in
            if runs.withLock({$0+=1;return $0})==1 {throw ModelAvailabilityError.unavailable("engine")}
        },failed:{_,_ in Issue.record("a lost engine is not a failure")},unavailable:{_,_ in
            await reporting.release();await proceed.wait();return 2
        })
        await q.modelReady(ModelReady(set:"engine",generation:1))
        await q.enqueue(PendingTranscription(id:"1",revision:0,engineSet:"engine"));await reporting.wait()
        // While the loss of generation 1 is reported as generation 2, a Retry's work reports generation 3 ready.
        await q.modelReady(ModelReady(set:"engine",generation:3))
        await proceed.release()
        await q.waitForFinalRelease();await q.waitForFinalRelease()
        #expect(runs.withLock{$0}==2)
    }
    // spec: setup R15 R21 R22 recording R22
    @Test func parakeetDisappearingAfterReadyParksAndFreshReadyResumesExactlyOnce() async throws {
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let c=try SpeechConfig(json:Data(contentsOf:root.appending(path:"shared/config/speech.json")))
        let manifest=try ModelManifest(json:Data(contentsOf:root.appending(path:"shared/config/models-mac.json")))
        let installed=Mutex(false),attempts=Mutex(0),runs=Mutex(0),parked=Door(),done=Door(),invalidations=Mutex(0)
        let empty=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString),cut=c.chunkPlan(.parakeet)
        let pool=DecoderPool(plans:["parakeet-ultra-coreml":cut],factory:{_ in
            if installed.withLock({$0}) {return Words(plan:cut)}
            return try ParakeetEngine.load(modelsDir:empty,config:c,manifest:manifest)
        })
        let q=TranscriptionQueue(run:{_ in
            attempts.withLock{$0+=1}
            let lease=try await pool.acquire("parakeet-ultra-coreml",priority:.utility)
            await pool.release(lease);runs.withLock{$0+=1};await done.release()
        },failed:{_,_ in Issue.record("model missing was mapped to generic failure")},unavailable:{_,error in
            #expect(error == .unavailable("parakeet-ultra-coreml"));invalidations.withLock{$0+=1};await parked.release();return 2
        })
        let item=PendingTranscription(id:"1",revision:0,engineSet:"parakeet-ultra-coreml")
        await q.modelReady(ModelReady(set:item.engineSet,generation:1));await q.enqueue(item);await parked.wait()
        await q.waitForFinalRelease()
        await q.modelReady(ModelReady(set:item.engineSet,generation:1));await q.enqueue(item)
        #expect(attempts.withLock{$0}==1);#expect(runs.withLock{$0}==0)
        installed.withLock{$0=true}
        await q.modelReady(ModelReady(set:item.engineSet,generation:3));await q.modelReady(ModelReady(set:item.engineSet,generation:3))
        await done.wait();await q.waitForFinalRelease();await q.enqueue(item)
        #expect(runs.withLock{$0}==1);#expect(invalidations.withLock{$0}==1)
    }
    // spec: recording R9 R30 R32
    @Test @MainActor func retryAndRetranscriptionNeedAReadyEngineAndRunOnce() async throws {
        let store=try store(),id=try await note(store,.ready),seen=Seen()
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in Words()}),seen),before=try await store.load(id)
        // Refused before the engine is ready, and a Retry of a ready note is refused by the store: nothing changes.
        await #expect(throws:ModelAvailabilityError.unavailable("engine")) {try await c.accept(id:id,purpose:.retranscribe(.ru))}
        try await ready(c,seen)
        await #expect(throws:RunStoreError.invalidState) {try await c.accept(id:id,purpose:.retry)}
        #expect(try await store.load(id)==before)
        var done=Door();seen.ready=done
        try await c.accept(id:id,purpose:.retranscribe(.ru));await done.wait();await c.queue.waitForFinalRelease()
        var after=try await store.load(id)
        #expect(after.header.language == .ru && after.header.languageRevision==1);#expect(after.header.status == .ready)
        #expect(!after.body.lines.isEmpty && !after.body.lines.contains{$0.text=="old transcript"});#expect(seen.started==1)
        // A failed note's Retry runs it again from the start, under the same revision.
        _=try await store.update(id){$0.header.status = .failed;$0.body.error=NoteFailure(code:"decode-failed")}
        done=Door();seen.ready=done
        try await c.accept(id:id,purpose:.retry);await done.wait();await c.queue.waitForFinalRelease()
        after=try await store.load(id)
        #expect(after.header.status == .ready && after.body.error==nil);#expect(seen.started==2)
    }
    // spec: recording R29
    @Test @MainActor func aLanguageChangeThatCannotBeSavedChangesNothing() async throws {
        let failing=Mutex(false)
        let store=try NoteStore(dir:DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)),headerLimit:262144,
            atomicWrite:{data,url in if failing.withLock({$0}) {throw CocoaError(.fileWriteUnknown)};try writeAtomic(data,to:url)})
        let recording=try await note(store,.recording),stopped=try await note(store),seen=Seen()
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in Words()}),seen)
        failing.withLock{$0=true}
        await #expect(throws:CocoaError.self) {try await c.setLanguage(id:recording,to:.ru)}
        failing.withLock{$0=false}
        #expect(try await store.load(recording).header.language == .auto);#expect(seen.saved.isEmpty)
        // Once Stop has saved its end, the language changes only with a re-transcription.
        await #expect(throws:RunStoreError.invalidState) {try await c.setLanguage(id:stopped,to:.ru)}
        #expect(try await store.load(stopped).header.language == .auto);#expect(seen.saved.isEmpty)
        try await c.setLanguage(id:recording,to:.ru)
        #expect(seen.saved.map(\.header.languageRevision)==[1]);#expect(try await store.load(recording).header.language == .ru)
    }
    // spec: recording R22 R35
    @Test @MainActor func aQueuedReadyNoteIsNeverRunAgain() async throws {
        let store=try store(),id=try await note(store,.ready),seen=Seen(),before=try await store.load(id)
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in Words()}),seen)
        try await ready(c,seen)
        // As a run cancelled after its ready save is queued again: nothing is admitted, failed or published.
        await c.queue.enqueue(PendingTranscription(id:id,revision:0,engineSet:"engine"));await c.queue.waitForFinalRelease()
        #expect(seen.saved.isEmpty && seen.started==0);#expect(try await store.load(id)==before)
    }
    // spec: setup R22 recording R33
    @Test @MainActor func aNoteNeedingADiarizerNotReadyDecodesNothingUntilItIs() async throws {
        let store=try store(),id=try await note(store),seen=Seen(),done=Door(),held=Door(),decodes=Mutex(0),installed=Mutex(false)
        seen.ready=done
        final class Counted:SpeechEngine,Sendable {
            let chunkPlan=plan,counted:@Sendable()->Void
            init(_ counted:@escaping @Sendable()->Void){self.counted=counted}
            func decode(_ samples:[Float],at offset:Double) async->[TimedWord]? {
                counted();return [TimedWord(text:"hello",start:offset+0.1,end:offset+0.4)]
            }
        }
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in Counted{decodes.withLock{$0+=1}}}),seen,diarize:true,
            download:{set in if set=="diarizer" {await held.wait();installed.withLock{$0=true}}},
            diarizer:{Turns(missing:{!installed.withLock{$0}})})
        try await ready(c,seen);let warm=decodes.withLock{$0}
        await c.models.request("diarizer")
        c.recovered([ResumeCandidate(id:id,endMs:3)]);try await until{seen.parked==1}
        // The engine is ready and the diarizer not: the note waits before its first chunk.
        #expect(decodes.withLock{$0}==warm);#expect(seen.started==0)
        await held.release();await done.wait()
        #expect(seen.started==1);#expect(decodes.withLock{$0}>warm)
        #expect(seen.failed.isEmpty) // waiting for the diarizer reported no model failure and invalidated nothing
    }
    // spec: setup R22 recording R33
    @Test @MainActor func runningTheDiarizerAgainAfterASkipBringsSeparationBack() async throws {
        let store=try store(),id=try await note(store),seen=Seen(),done=Door(),diarized=Mutex(0)
        seen.ready=done
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in Words()}),seen,diarize:true,
            diarizer:{diarized.withLock{$0+=1};return Turns(missing:{false})})
        // The user skipped speaker separation, then ran its steps again, which made the diarizer ready.
        await c.separationEnabled(false).value
        try await ready(c,seen);try await ready(c,seen,"diarizer")
        c.recovered([ResumeCandidate(id:id,endMs:3)]);await done.wait()
        #expect(diarized.withLock{$0}==1)
        #expect(try await store.load(id).body.speakers.contains{$0.name.hasPrefix("Person")})
    }
    // spec: setup R22 recording R33
    @Test @MainActor func skippingSeparationRunsANoteWaitingForTheDiarizerAtOnce() async throws {
        let store=try store(),id=try await note(store),seen=Seen(),done=Door(),held=Door()
        seen.ready=done
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in Words()}),seen,diarize:true,
            download:{set in if set=="diarizer" {await held.wait()}},diarizer:{Turns(missing:{true})})
        try await ready(c,seen);await c.models.request("diarizer")
        c.recovered([ResumeCandidate(id:id,endMs:3)])
        try await until{seen.parked==1};await c.queue.waitForFinalRelease()
        #expect(try await store.load(id).header.status == .processing);#expect(seen.started==0)
        // Skip of speaker separation: the waiting note runs now, without the diarizer still downloading.
        c.separationEnabled(false);await done.wait()
        #expect(seen.started==1);#expect(try await store.load(id).header.status == .ready)
        await held.release()
    }
    // spec: setup R22 recording R33
    @Test @MainActor func skippingSeparationDuringARunStillFinishesTheNote() async throws {
        let store=try store(),id=try await note(store),seen=Seen(),done=Door(),entered=Door(),held=Door(),hold=Mutex(false)
        seen.ready=done
        let pool=DecoderPool(plans:["engine":plan],factory:{_ in hold.withLock{$0} ? Words(entered:entered,held:held):Words()})
        let c=coordinator(store,pool,seen,diarize:true,diarizer:{Turns(missing:{true})})
        // Both sets are ready when the run starts; the diarizer's files are gone by the time it is needed.
        try await ready(c,seen);try await ready(c,seen,"diarizer");hold.withLock{$0=true}
        c.recovered([ResumeCandidate(id:id,endMs:3)]);await entered.wait()
        // Skip lands while the run, composed with speaker separation, is decoding; its diarizer then turns out missing.
        await c.separationEnabled(false).value
        await held.release();await done.wait()
        #expect(seen.started==2);#expect(try await store.load(id).header.status == .ready)
    }
    // spec: setup R22 recording R33
    @Test @MainActor func aDiarizerStillOnItsWayIsWaitedForNotCancelled() async throws {
        let store=try store(),id=try await note(store),seen=Seen(),done=Door(),held=Door(),cancels=Mutex(0),missing=Mutex(true)
        seen.ready=done
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in Words()}),seen,diarize:true,
            download:{set in if set=="diarizer" {await held.wait()}},cancelDownload:{_ in cancels.withLock{$0+=1}},
            diarizer:{Turns(missing:{missing.withLock{$0}})})
        try await ready(c,seen)
        await c.models.request("diarizer")
        c.recovered([ResumeCandidate(id:id,endMs:3)])
        try await until{seen.parked==1};await c.queue.waitForFinalRelease()
        // The note waits for the diarizer before decoding, and its download goes on.
        #expect(try await store.load(id).header.status == .processing);#expect(cancels.withLock{$0}==0);#expect(seen.started==0)
        #expect(seen.failed.isEmpty) // its step goes on running, with no Retry asked for
        missing.withLock{$0=false};await held.release();await done.wait()
        #expect(seen.started==1);#expect(cancels.withLock{$0}==0)
        #expect(try await store.load(id).header.status == .ready) // the diarizer ran: a missing one would park it again
    }
    // spec: recording R30
    @Test @MainActor func aQueueWhoseCoordinatorIsGoneStopsRunning() async throws {
        let pool=DecoderPool(plans:["engine":plan],factory:{_ in Words()})
        var c:TranscriptionCoordinator?=coordinator(try store(),pool,Seen())
        var queue:TranscriptionQueue?=c?.queue;c=nil
        await queue?.modelReady(ModelReady(set:"engine",generation:1))
        await queue?.enqueue(PendingTranscription(id:"gone",revision:0,engineSet:"engine"))
        // With nothing left to run it, the request ends and the queue goes too, rather than retrying for ever.
        let gone = { [weak queue] in queue == nil }
        queue = nil
        try await until(gone)
    }
}

/// Words, the first chunk of a run held: the warm-up's decode, its first call, goes at once.
private final class HeldRun:SpeechEngine,Sendable {
    let chunkPlan=plan,entered:Door,held:Door,calls=Mutex(0)
    init(entered:Door,held:Door){self.entered=entered;self.held=held}
    func decode(_ samples:[Float],at offset:Double) async->[TimedWord]? {
        if calls.withLock({$0+=1;return $0})==2 {await entered.release();await held.hold()}
        return [TimedWord(text:"hello",start:offset+0.1,end:offset+0.4)]
    }
}
/// The runs' hook before the ready save (summary R25), through the coordinator.
@Suite(.timeLimit(.minutes(1))) struct BeforeReadyTests {
    // spec: summary R25: every run, after Stop, a Retry, Transcribe Again, an import and the recovery of an unfinished note,
    // awaits the hook right before its ready save: held, the note is still processing in the store, and the ready save follows
    // its release; a run that fails never calls it
    @Test @MainActor func beforeReadyIsAwaitedBeforeTheReadySaveInEveryRun() async throws {
        let store=try store(),seen=Seen()
        let c=coordinator(store,DecoderPool(plans:["engine":plan],factory:{_ in Words()}),seen)
        try await ready(c,seen)
        var hooked:[String]=[],gate=Door()
        c.beforeReady={id in hooked.append(id);await gate.wait()}
        func run(_ id:String,_ start:()async throws->Void) async throws {
            gate=Door();let done=Door();seen.ready=done
            try await start()
            try await until{hooked.last==id}
            #expect(try await store.load(id).header.status == .processing,"\(id): held before the ready save")
            await gate.release();await done.wait();await c.queue.waitForFinalRelease()
            #expect(try await store.load(id).header.status == .ready)
        }
        let stopped=try await note(store)
        try await run(stopped){c.captureFinished(ResumeCandidate(id:stopped,endMs:3))}
        let unfinished=try await note(store)
        try await run(unfinished){c.recovered([ResumeCandidate(id:unfinished,endMs:3)])}
        let failed=try await note(store,.failed)
        try await run(failed){try await c.accept(id:failed,purpose:.retry)}
        let again=try await note(store,.ready)
        try await run(again){try await c.accept(id:again,purpose:.retranscribe(.auto))}
        let sound=FileManager.default.temporaryDirectory.appending(path:"import-\(UUID().uuidString).wav")
        let wav=try WavWriter(sound);try wav.append([Float](repeating:0.2,count:32000));try wav.end(at:32000)
        let imported=try await store.importNote(title:"Call",startMs:5,startLocal:"2026-11-25 10:00",audio:sound,samples:32000).header.id
        try await run(imported){c.captureFinished(ResumeCandidate(id:imported,endMs:2005))}
        #expect(hooked==[stopped,unfinished,failed,again,imported])
        // A run that fails never calls it: its computer's sound goes while its first chunk is decoded.
        let broken=try NoteStore(dir:DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)),headerLimit:262144)
        let brokenSeen=Seen(),id=try await note(broken),entered=Door(),held=Door()
        let failing=coordinator(broken,DecoderPool(plans:["engine":plan],factory:{_ in HeldRun(entered:entered,held:held)}),brokenSeen)
        try await ready(failing,brokenSeen)
        var called=false
        failing.beforeReady={_ in called=true}
        failing.captureFinished(ResumeCandidate(id:id,endMs:3))
        await entered.wait()
        try Data("not a sound".utf8).write(to:broken.folder(id).appending(path:CaptureSource.system.file))
        await held.release()
        try await until{brokenSeen.saved.contains{$0.header.status == .failed}}
        let status=try await broken.load(id).header.status
        #expect(!called && status == .failed)
    }
}
