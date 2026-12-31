import AppKit
import Foundation
import SwiftUI
import Testing
import Synchronization
import CoreAudio
@testable import DeliaAudio
import DeliaCore
import DeliaNotes
@testable import DeliaSpeech
import DeliaStore
/// A cancelled waiter goes on, so a test's time limit ends a deadlock instead of hanging the check.
actor IntegrationSignal {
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
/// opens when a note is saved ready, and `published` is told of each note it saves, as the app's publication is. The import
/// and audio copy tests use it too.
@MainActor func transcription(_ store:NoteStore,_ pool:DecoderPool,transcribed:IntegrationSignal,
    download:@escaping ModelWorkQueue.Action={_ in},published:@escaping @MainActor (StoredNote)->Void={_ in})->TranscriptionCoordinator {
    let transcript=TranscriptParameters(pauseSeconds:1.4,maxLineSeconds:40,assignWithinSeconds:2,echoMarginSeconds:1.5,echoMarginOneWordSeconds:0.8,echoShare:0.6)
    let live=LiveParameters(intervalMs:250,maximumSeconds:6,minimumWindowSeconds:4,maximumLatencySeconds:6,pauseSeconds:0.4,minimumProgressSeconds:0.25,
        cutSearchSeconds:0.25,cutWindowSeconds:0.1,quietPeak:0.01,minimumInputSeconds:0.3,keepSeconds:30,blankRecoverySeconds:0.3)
    let parameters=RunParameters(engineKey:"engine",chunkPlan:Hello().chunkPlan,transcript:transcript,autoSeconds:20,cyrillicShare:0.6,callWords:1,roomWords:20,
        fingerprint:String(repeating:"a",count:64),meName:"Me",activityReason:"test",personName:{"Person \($0)"},needsDiarization:false)
    return TranscriptionCoordinator(store:store,pool:pool,parameters:parameters,live:live,budget:Int64.max/2,download:download,cancelDownload:{_ in},
        loader:ModelLoader(pool:pool,minimum:{_ in 4800},isDiarizer:{_ in false},firstDiarizerLoad:{_ in}),diarizerSet:"diarizer",diarizer:{throw CancellationError()},
        speakerNames:liveSpeakers(me:"Me",others:"Others"),saved:{note in published(note);if note.header.status == .ready {Task{await transcribed.release()}}},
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
    controller.startAllowed = { false }
    controller.record()
    #expect(controller.state == .idle && controller.lastID == nil && controller.notice == .setupWaiting)
    #expect(try await store.list().notes.isEmpty)
    controller.configure={session in
        await session.useOpening {source,_,_,_ in try controllerHandle(source,sounding:true)}
    }
    let held=IntegrationSignal(),asked=IntegrationSignal(),started=IntegrationSignal(),idle=IntegrationSignal(),transcribed=IntegrationSignal()
    let loads=Mutex(0),downloads=Mutex(0)
    let pool=DecoderPool(plans:["engine":Hello().chunkPlan],factory:{_ in loads.withLock{$0+=1};return Hello()})
    let coordinator=transcription(store,pool,transcribed:transcribed,download:{_ in
        downloads.withLock{$0+=1};await asked.release();await held.wait()
    })
    controller.transcription=coordinator
    controller.didFinishStarting={Task{await started.release()}};controller.didBecomeIdle={Task{await idle.release()}}
    // Setup's step asks for the engine; its download is suspended for the whole recording: Record, Stop and the
    // processing save go on.
    await coordinator.models.request("engine");await asked.wait()
    controller.startAllowed = { true }
    controller.record();await started.wait()
    #expect(controller.state == .recording);#expect(downloads.withLock{$0}==1)
    let id=try #require(controller.lastID)
    controller.stop();await idle.wait()
    let stopped=try await store.load(id)
    #expect(stopped.header.status == .processing && stopped.header.stopSamples != nil)
    #expect(controller.pending.map(\.id)==[id])
    let audio = try store.folder(id).appending(path: "mic.wav")
    let savedAudio = try Data(contentsOf: audio)
    #expect(savedAudio.count > 44, "durable audio exists before the ASR model is ready")
    #expect(loads.withLock{$0}==0);#expect(await pool.admission.occupancy().isEmpty)
    await held.release();await transcribed.wait()
    #expect(try Data(contentsOf: audio) == savedAudio, "transcription must not replace captured audio")
    #expect(try await store.load(id).header.status == .ready);#expect(loads.withLock{$0}>=1)
}
// A stale automatic start must not open a source after consent/call readiness changed while its
// provisional note and device configuration were asynchronous. No real device is opened.
// spec: setup R13 R22 detection R5 R6
@MainActor @Test(.timeLimit(.minutes(1))) func withdrawnAutomaticStartDoesNotOpenAudio() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let config = try JSONDecoder().decode(CaptureConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/recording.json")))
    let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
    let controller = RecordingController(store: store, config: config, name: "test")
    controller.allowed = { [.microphone] }
    let entered = IntegrationSignal(), released = IntegrationSignal(), finished = IntegrationSignal()
    let openings = Mutex(0)
    controller.configure = { _ in await entered.release(); await released.wait() }
    controller.startSession = { _ in openings.withLock { $0 += 1 }; return false }
    controller.didFinishStarting = { Task { await finished.release() } }
    let allowed = Shared(true)
    controller.record(admission: { allowed.value })
    await entered.wait()
    allowed.value = false
    controller.recheckPendingAdmission()
    await released.release(); await finished.wait()
    #expect(controller.state == .idle && controller.lastID == nil)
    #expect(openings.withLock { $0 } == 0)
    #expect(try await store.list().notes.allSatisfy { $0.header.isDraft })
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

/// A note saved processing, both sources recorded with sound, as Stop leaves it.
@MainActor private func processingNote(_ store:NoteStore,title:String="Call") async throws->String {
    var note=try await store.create(startMs:Int64.random(in:1...1_000_000),title:title,startLocal:"2026-11-28 10:00")
    note.header.status = .processing;note.header.recorded=[.microphone,.system];note.header.stopSamples=32000;note.header.endMs=note.header.startMs+2000
    try await store.save(note)
    for source in CaptureSource.allCases {
        let wav=try WavWriter(store.folder(note.header.id).appending(path:source.file))
        try wav.append([Float](repeating:0.2,count:32000));try wav.end(at:32000)
    }
    return note.header.id
}
/// The progress indicators AppKit draws under `view`.
@MainActor private func bars(_ view:NSView)->[NSProgressIndicator] {[view as? NSProgressIndicator].compactMap{$0}+view.subviews.flatMap(bars)}
/// A decoder whose first decode after `hold` is set waits until its run is cancelled, as the call cancels it, counting each one
/// that entered that wait and each one the cancel let go.
private final class CallDecoder:SpeechEngine,Sendable {
    let chunkPlan=ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)
    let hold=Mutex(false),entered=Mutex(0),stopped=Mutex(0)
    func decode(_ audio:[Float],at offset:Double) async->[TimedWord]? {
        if hold.withLock({held in defer{held=false};return held}) {
            entered.withLock{$0+=1}
            await IntegrationSignal().wait() // never released: only the run's cancel lets it go
            stopped.withLock{$0+=1}
        }
        return [TimedWord(text:"hello",start:offset,end:offset+0.2)]
    }
}
/// The notes whose runs started, in order.
@MainActor private final class StartedRuns {var ids:[String]=[]}

/// Recording R45 through the app's own wiring (`connectCall`), on the host's microphone watch, clock and timer. One test at a
/// time, as each builds a whole runtime.
@MainActor @Suite(.serialized) struct CallPauseTests {
    // spec: recording R45 R30: a call detection sees stops the final run going on, which goes back first; nothing starts during
    // the call; the run starts again, first, once the call ends at grace, and also when detection is turned off during a call
    @Test(.timeLimit(.minutes(1))) func aDetectedCallHoldsTheFinalQueueThroughTheAppsWiring() async throws {
        let dir=try tempDir();defer{try? FileManager.default.removeItem(at:dir.root)}
        let runtime=try AppRuntime(dir:dir,reconcileModels:false),store=runtime.recording.store
        defer{runtime.detection.follow(false)}
        let decoder=CallDecoder(),runs=StartedRuns()
        let coordinator=transcription(store,DecoderPool(plans:["engine":decoder.chunkPlan],factory:{_ in decoder}),transcribed:IntegrationSignal())
        coordinator.runStarted={runs.ids.append($0.id)}
        connectCall(runtime.detection,transcription:runtime.transcription,coordinator:coordinator,auto:runtime.auto)
        await coordinator.queue.modelReady(ModelReady(set:"engine",generation:1))
        let ends:[@MainActor () async throws->Void]=[{try await endCall(runtime)},{runtime.detection.follow(false)}]
        for (round,end) in ends.enumerated() {
            let first=try await processingNote(store),second=try await processingNote(store),before=runs.ids.count
            decoder.hold.withLock{$0=true}
            await coordinator.queue.enqueue(PendingTranscription(id:first,revision:0,engineSet:"engine"))
            await coordinator.queue.enqueue(PendingTranscription(id:second,revision:0,engineSet:"engine"))
            try await waitUntil{decoder.entered.withLock{$0}==round+1}
            try await startCall(runtime)
            try await waitUntil{decoder.stopped.withLock{$0}==round+1} // the call stopped the run going on
            await coordinator.queue.waitForFinalRelease()
            #expect(Array(runs.ids.dropFirst(before))==[first],"round \(round): nothing starts during the call")
            for id in [first,second] {#expect(try await store.load(id).header.status == .processing)}
            try await end()
            try await waitUntil{runs.ids.count==before+3}
            await coordinator.queue.waitForFinalRelease()
            #expect(Array(runs.ids.dropFirst(before))==[first,first,second],"round \(round): the stopped run goes first")
            for id in [first,second] {#expect(try await store.load(id).header.status == .ready)}
        }
    }
    // spec: recording R45: the call's wiring holds each side weakly, so it keeps nothing alive: a detection the notes read goes
    // once nothing else holds it, and so do a final queue and automatic summaries a living detection tells. (The test runtime
    // itself goes; its controllers are kept by the other wiring, with or without this one.)
    @Test(.timeLimit(.minutes(1))) func theCallsWiringKeepsNothingAlive() async throws {
        let dir=try tempDir();defer{try? FileManager.default.removeItem(at:dir.root)}
        let runtime=try AppRuntime(dir:dir,reconcileModels:false),store=runtime.recording.store,rules=runtime.detection.rules
        func queue()->TranscriptionCoordinator {transcription(store,DecoderPool(plans:[:],factory:{_ in Hello()}),transcribed:IntegrationSignal())}
        func summaries()->SummaryAuto {
            SummaryAuto(runner:runtime.summaries,engines:runtime.engines,templates:runtime.templates,collections:runtime.collections,store:store,
                        settings:runtime.appSettings,call:{false},retries:0,keeps:false)
        }
        let kept=MeetingDetection(rules:rules,snapshotMs:1000,watch:{_ in ({},nil)}),keptQueue=queue(),keptSummaries=summaries()
        weak var detection:MeetingDetection?,coordinator:TranscriptionCoordinator?,auto:SummaryAuto?
        do {
            let told=queue(),asked=summaries()
            connectCall(kept,transcription:runtime.transcription,coordinator:told,auto:asked)
            let read=MeetingDetection(rules:rules,snapshotMs:1000,watch:{_ in ({},nil)})
            connectCall(read,transcription:runtime.transcription,coordinator:keptQueue,auto:keptSummaries)
            detection=read;coordinator=told;auto=asked
        }
        try await waitUntil{detection==nil && coordinator==nil && auto==nil}
        #expect(!runtime.transcription.callOn && !kept.inCall)
    }
    // spec: recording R45 note R24: the paused note's page says it once: the paused words over the still, full bar, which
    // VoiceOver skips, and no "Writing your notes…" above them; once the call ends, the stage over its bar again
    @Test(.timeLimit(.minutes(1))) func thePausedPageSaysItOnceOverItsStillBar() async throws {
        let dir=try tempDir();defer{try? FileManager.default.removeItem(at:dir.root)}
        let runtime=try AppRuntime(dir:dir,reconcileModels:false),store=runtime.recording.store
        defer{runtime.detection.follow(false)}
        runtime.appSettings.keep{$0.welcomed=true}
        let id=try await processingNote(store)
        runtime.library.noteChanged(try await store.load(id))
        let token=RunToken(id:id,generation:"g",languageRevision:0)
        runtime.transcription.progress.runStarted(token,selected:false)
        runtime.transcription.progress.receive(RunProgress(token:token,sequence:1,stage:.transcribing(0,1),completed:1,total:4))
        await runtime.library.select(id)
        _=NSApplication.shared;NSApp.setActivationPolicy(.prohibited)
        let window=makeMainWindow(NSHostingView(rootView:MainWindow(runtime:runtime,library:runtime.library)));defer{window.close()}
        window.setFrameOrigin(NSPoint(x:-4000,y:0));window.orderFrontRegardless() // off screen; no input
        NSApp.finishLaunching();askOwnAccessibility()
        let words=S.notesStageMicrophone("1","4"),paused=S.notesStagePaused()
        try await waitUntil{accessibilityNodes(window).contains{$0.role=="AXProgressIndicator" && $0.label==words}}
        try await startCall(runtime)
        try await waitUntil{UIRunCheckRules.shows(accessibilityNodes(window),paused) && bars(window.contentView!).count==1}
        let all=accessibilityNodes(window),bar=try #require(bars(window.contentView!).first)
        #expect(!bar.isIndeterminate && bar.doubleValue==bar.maxValue,"a still, full bar")
        #expect(!all.contains{$0.role=="AXProgressIndicator"},"the still bar is hidden from VoiceOver")
        #expect(all.filter{$0.role=="AXStaticText" && ($0.label==paused || $0.value==paused)}.count==1)
        #expect(!UIRunCheckRules.shows(all,S.notesStatusWriting()),"one line says what the note is at")
        try await endCall(runtime)
        try await waitUntil{accessibilityNodes(window).contains{$0.role=="AXProgressIndicator" && $0.label==words}}
        #expect(UIRunCheckRules.shows(accessibilityNodes(window),S.notesStatusWriting()))
    }
}
