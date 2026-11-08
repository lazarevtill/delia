import Foundation
import Testing
import Synchronization
import CoreAudio
@testable import DeliaAudio
import DeliaCore
import DeliaNotes
@testable import DeliaSpeech
import DeliaStore
/// A cancelled waiter goes on, so a test's time limit ends a deadlock instead of hanging the check.
private actor IntegrationSignal {
    private var released=false,waiters:[UUID:CheckedContinuation<Void,Never>]=[:]
    func wait() async {
        let id=UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation {c in if released || Task.isCancelled {c.resume()} else {waiters[id]=c}}
        } onCancel:{Task {await self.leave(id)}}
    }
    private func leave(_ id:UUID) {waiters.removeValue(forKey:id)?.resume()}
    func release(){released=true;let all=waiters.values;waiters=[:];for waiter in all{waiter.resume()}}
}
@MainActor private final class IntegrationModelRelay {var models:ModelWorkQueue?;func invalidate() async->Int {await models!.invalidate("ultra")}}
private struct IntegrationDecoder:SpeechEngine {
    let chunkPlan=ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {[]}
}
// spec: setup R14 R15 R21 R22 recording R22
@Test(.timeLimit(.minutes(1))) @MainActor func completedSetupMissingModelVisibleRetryResumesExactlyOnce() async throws {
    let dir=try DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString))
    defer{try? FileManager.default.removeItem(at:dir.root)}
    let steps=try JSONDecoder().decode([ModelStep].self,from:Data(#"[{"id":"model-parakeet","set":"ultra","load":false},{"id":"load-parakeet","set":"ultra","load":true}]"#.utf8))
    try saveSetupState(dir,["os-version","disk-space","mic-test","system-audio-test","model-parakeet","load-parakeet"].map{($0,StepState.done)})
    let setup=try SetupController(dir:dir,config:SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0")),modelSteps:steps)
    #expect(setup.completeAtLaunch && setup.isComplete)
    let installed=Mutex(true),attempts=Mutex(0),runs=Mutex(0),downloads=Mutex(0),parked=IntegrationSignal(),done=IntegrationSignal(),ready=IntegrationSignal()
    let pool=DecoderPool(plans:["ultra":IntegrationDecoder().chunkPlan],factory:{_ in
        guard installed.withLock({$0}) else{throw SpeechError.modelMissing("fixture")};return IntegrationDecoder()
    })
    let relay=IntegrationModelRelay()
    let bridge=SetupModelBridge(steps:steps,request:{set in Task{await relay.models?.request(set)}},event:{setup.modelEvent($0)},
        availability:{setup.modelAvailability($0,state:$1)})
    setup.modelStart={bridge.start($0)}
    let queue=TranscriptionQueue(run:{_ in
        attempts.withLock{$0+=1};let lease=try await pool.acquire("ultra",priority:.utility)
        await pool.release(lease);runs.withLock{$0+=1};await done.release()
    },failed:{_,_ in Issue.record("unexpected pipeline failure")},unavailable:{_,_ in
        let generation=await relay.invalidate()
        await bridge.changed("ultra",generation:generation,state:.failed("model-unavailable"));await parked.release();return generation
    })
    let models=ModelWorkQueue(download:{_ in downloads.withLock{$0+=1};installed.withLock{$0=true}},load:{try await pool.warm($0,minimum:4800)},cancelDownload:{_ in},changed:{set,generation,state in
        await bridge.changed(set,generation:generation,state:state)
        if state == .ready {await queue.modelReady(ModelReady(set:set,generation:generation));await ready.release()}
    })
    relay.models=models
    setup.start();await models.request("ultra");await ready.wait();installed.withLock{$0=false};downloads.withLock{$0=0}
    let request=PendingTranscription(id:"1",revision:0,engineSet:"ultra")
    await queue.enqueue(request);await parked.wait();await queue.waitForFinalRelease()
    #expect(!setup.isComplete)
    #expect(setup.states.contains{if case .failed=$0.1{return $0.0=="model-parakeet"};return false})
    #expect(downloads.withLock{$0}==0) // No automatic reconnect while the failed row exposes Retry.
    setup.retry("model-parakeet") // Exactly the action used by the visible StepList button: the runner starts the step.
    await done.wait();await queue.waitForFinalRelease()
    await queue.modelReady(ModelReady(set:"ultra",generation:3));await queue.enqueue(request)
    #expect(setup.isComplete);#expect(runs.withLock{$0}==1);#expect(attempts.withLock{$0}==2);#expect(downloads.withLock{$0}==1)
}

private struct Hello:SpeechEngine {
    let chunkPlan=ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {[TimedWord(text:"hello",start:offset,end:offset+0.2)]}
}
/// A coordinator over `store` whose engine loads only through `pool`, its download held by `download`; `transcribed`
/// opens when a note is saved ready.
@MainActor private func transcription(_ store:NoteStore,_ pool:DecoderPool,transcribed:IntegrationSignal,
    download:@escaping ModelWorkQueue.Action={_ in})->TranscriptionCoordinator {
    let transcript=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
    let live=LiveParameters(intervalMs:250,maximumSeconds:6,minimumWindowSeconds:4,maximumLatencySeconds:6,pauseSeconds:0.4,minimumProgressSeconds:0.25,
        cutSearchSeconds:0.25,cutWindowSeconds:0.1,quietPeak:0.01,minimumInputSeconds:0.3,keepSeconds:30,blankRecoverySeconds:0.3)
    let parameters=RunParameters(engineKey:"engine",chunkPlan:Hello().chunkPlan,transcript:transcript,autoSeconds:20,cyrillicShare:0.6,callWords:1,roomWords:20,
        fingerprint:String(repeating:"a",count:64),meName:"Me",activityReason:"test",personName:{"Person \($0)"},needsDiarization:false)
    return TranscriptionCoordinator(store:store,pool:pool,parameters:parameters,live:live,budget:Int64.max/2,download:download,cancelDownload:{_ in},
        loader:ModelLoader(pool:pool,minimum:{_ in 4800},isDiarizer:{_ in false},firstDiarizerLoad:{_ in}),diarizerSet:"diarizer",diarizer:{throw CancellationError()},
        speakerNames:liveSpeakers(me:"Me",others:"Others"),saved:{note in if note.header.status == .ready {Task{await transcribed.release()}}},
        progress:{_ in},retained:{_ in},modelState:{_,_,_ in})
}
// spec: setup R22 recording R25 R30
@MainActor @Test(.timeLimit(.minutes(1))) func recordDoesNotAwaitModels() async throws {
    let root=URL(filePath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
    let dir=try DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString))
    defer{try? FileManager.default.removeItem(at:dir.root)}
    let store=try NoteStore(dir:dir,headerLimit:262144)
    var json=try #require(JSONSerialization.jsonObject(with:Data(contentsOf:root.appending(path:"shared/config/recording.json"))) as? [String:Any])
    json["monitorIntervalMs"]=60000
    let config=try JSONDecoder().decode(CaptureConfig.self,from:JSONSerialization.data(withJSONObject:json))
    let controller=RecordingController(store:store,config:config,name:"test")
    controller.allowed={[.microphone]}
    controller.configure={session in
        await session.useOpening {source,_,_,_ in
            let f=AudioStreamBasicDescription(mSampleRate:Double(sampleRate),mFormatID:kAudioFormatLinearPCM,
                mFormatFlags:kAudioFormatFlagsNativeFloatPacked,mBytesPerPacket:4,mFramesPerPacket:1,
                mBytesPerFrame:4,mChannelsPerFrame:1,mBitsPerChannel:32,mReserved:0)
            return HALDevice(testSource:source,format:f,ring:try PacketRing(slots:4,frames:16,format:f,number:1))
        }
    }
    let held=IntegrationSignal(),asked=IntegrationSignal(),started=IntegrationSignal(),idle=IntegrationSignal(),transcribed=IntegrationSignal()
    let loads=Mutex(0),downloads=Mutex(0)
    let pool=DecoderPool(plans:["engine":Hello().chunkPlan],factory:{_ in loads.withLock{$0+=1};return Hello()})
    let coordinator=transcription(store,pool,transcribed:transcribed,download:{_ in
        downloads.withLock{$0+=1};await asked.release();await held.wait()
    })
    controller.transcription=coordinator
    controller.didFinishStarting={Task{await started.release()}};controller.didBecomeIdle={Task{await idle.release()}}
    // The engine's download is suspended for the whole recording: Record, Stop and the processing save go on.
    controller.record();await started.wait()
    #expect(controller.state == .recording)
    // The recording note's engine is asked for while it records, and Record has not waited for it.
    await asked.wait();#expect(downloads.withLock{$0}==1)
    let id=try #require(controller.lastID)
    controller.stop();await idle.wait()
    let stopped=try await store.load(id)
    #expect(stopped.header.status == .processing && stopped.header.stopSamples != nil)
    #expect(controller.pending.map(\.id)==[id])
    #expect(loads.withLock{$0}==0);#expect(await pool.admission.occupancy().isEmpty)
    await held.release();await transcribed.wait()
    #expect(try await store.load(id).header.status == .ready);#expect(loads.withLock{$0}>=1)
}
// spec: setup R22 recording R22
@MainActor @Test(.timeLimit(.minutes(1))) func launchRebuildsPendingQueue() async throws {
    let root=URL(filePath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
    let dir=try DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString))
    defer{try? FileManager.default.removeItem(at:dir.root)}
    let config=try JSONDecoder().decode(CaptureConfig.self,from:Data(contentsOf:root.appending(path:"shared/config/recording.json")))
    let store=try NoteStore(dir:dir,headerLimit:262144)
    var note=try await store.create(startMs:1,title:"test",startLocal:"test")
    note.header.recorded=[.microphone];try await store.save(note)
    let writer=try WavWriter(store.folder(note.header.id).appending(path:"mic.wav"))
    try writer.append([Float](repeating:0.25,count:32000));try writer.end(at:32000)
    let started=Mutex(0),transcribed=IntegrationSignal(),pool=DecoderPool(plans:["engine":Hello().chunkPlan],factory:{_ in Hello()})
    let coordinator=transcription(store,pool,transcribed:transcribed)
    coordinator.runStarted={_ in started.withLock{$0+=1}}
    let controller=RecordingController(store:store,config:config,name:"test")
    controller.transcription=coordinator
    try await controller.launch()
    #expect(controller.pending.map(\.id)==[note.header.id])
    await coordinator.models.request("engine")
    await transcribed.wait()
    // The same recovered note handed over again is not run again.
    coordinator.recovered(controller.pending)
    for _ in 0..<1000 {await Task.yield()};await coordinator.queue.waitForFinalRelease()
    #expect(started.withLock{$0}==1);#expect(try await store.load(note.header.id).body.lines.isEmpty==false)
}
