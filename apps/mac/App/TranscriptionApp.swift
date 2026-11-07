// The app's transcription (docs/platforms/mac.md, docs/specs/setup.md R21, R22): one decoder pool, the model catalog
// and the coordinator, wired to setup's model steps and the recording controller, and the selected note's observable
// transcript and progress.
import Foundation
import Observation
import DeliaCore
import DeliaStore
import DeliaAudio
import DeliaSpeech
import DeliaNet
import DeliaNotes
/// `shared/config/model-steps-mac.json`.
struct ModelStepConfig:Decodable {let steps:[ModelStep]}
/// The rename retries of `shared/config/storage.json`.
struct StorageSettings:Decodable {let heldAttempts:Int,heldRetryMs:Int}
/// `shared/config/net.json`.
struct TransferSettings:Decodable {
    struct Mac:Decodable {let writeBufferBytes:Int}
    let connectTimeoutSeconds:Double,readTimeoutSeconds:Double,maxRedirects:Int,userAgent:String
    let mac:Mac
    func config(storage:StorageSettings)->DownloadConfig {
        .init(connectSeconds:connectTimeoutSeconds,readSeconds:readTimeoutSeconds,redirects:maxRedirects,
              bufferBytes:mac.writeBufferBytes,renameAttempts:storage.heldAttempts,renameRetryMs:storage.heldRetryMs,userAgent:userAgent)
    }
}
@MainActor @Observable final class TranscriptionApp {
    let coordinator:TranscriptionCoordinator
    let transcript=TranscriptModel(),progress=ProgressModel()
    private(set) var retentionFailures:[String]=[]
    private(set) var availability:[String:Bool]=[:]
    private(set) var gaps:[CaptureSource:Int]=[:]
    private var bridge:SetupModelBridge?
    private var lastSequence=0
    /// Each note the transcription saves, and each change to whether a note keeps its audio, for the notes list.
    var noteSaved:(StoredNote)->Void = {_ in}
    var availabilityChanged:(String,Bool)->Void = {_,_ in}
    // Per note, so a selection restores what is current: the waiting flag, the current run's token and its last progress.
    private var pendingByNote:Set<String>=[]
    private var tokenByNote:[String:RunToken]=[:]
    private var progressByNote:[String:RunProgress]=[:]
    var atBottom=true
    var anchor:ViewportAnchor?
    init(store:NoteStore,models:URL,settings:TranscriptionSettings,speech:Data,manifestData:Data,
        transfer:TransferSettings,storage:StorageSettings,steps:[ModelStep],recording:RecordingController,setup:SetupController) throws {
        let config=try SpeechConfig(json:speech).withParakeet(version:settings.variant)
        let manifest=try ModelManifest(json:manifestData),me=S.notesSpeakerMe(),others=S.notesSpeakerOthers()
        let parameters=try settings.parameters(speechData:speech,manifestData:manifestData,me:me,person:{S.notesSpeakerPerson(String($0))})
        // The pool knows the engine's chunk plan from the same speech settings its engine loads with.
        let pool=DecoderPool(plans:[parameters.engineKey:config.chunkPlan(.parakeet)],
            factory:{_ in try ParakeetEngine.load(modelsDir:models,config:config,manifest:manifest)})
        try FileManager.default.createDirectory(at:models,withIntermediateDirectories:true)
        let downloader=ModelDownloader(root:models,config:transfer.config(storage:storage))
        let catalog=try ModelCatalog(json:manifestData,root:models,downloader:downloader,installed:{_ in})
        let engine=SherpaDiarizationEngine(modelsDir:models,manifest:manifest,set:settings.diarizerSet,parameters:settings.diarization,threads:settings.threads,clusterDistance:settings.clusterDistance)
        let loader=ModelLoader(pool:pool,minimum:{_ in samples(settings.live.minimumInputSeconds)},isDiarizer:{$0==settings.diarizerSet},
            firstDiarizerLoad:{_ in try await engine.prepare()})
        // A relay breaks initialization cycles without giving model actors ownership of the app.
        let relay=AppRelay()
        coordinator=TranscriptionCoordinator(store:store,pool:pool,parameters:parameters,live:settings.live,budget:settings.retentionBytes,
            download:{set in try await catalog.verifyAndInstall(set:set,progress:{done,total in await setup.modelProgress(set,done:done,total:total)})},
            cancelDownload:{await catalog.cancel(set:$0)},
            loader:loader,diarizer:{engine},speakerNames:liveSpeakers(me:me,others:others),
            saved:{relay.owner?.receive($0)},progress:{relay.owner?.receive($0)},retained:{relay.owner?.retention($0.availability);relay.owner?.retentionFailures=$0.failures.map(\.code)},
            modelState:{set,generation,state in relay.owner?.bridge?.changed(set,generation:generation,state:state)})
        relay.owner=self
        bridge=SetupModelBridge(steps:steps,request:{[weak self] in self?.coordinator.retryModels($0)},event:{[weak setup] in setup?.modelEvent($0)},
            availability:{[weak setup] set,state in setup?.modelAvailability(set,state:state)})
        setup.modelRetry={[weak self] in self?.coordinator.retryModels($0)}
        setup.modelStart={[weak self] in self?.bridge?.start($0) ?? false}
        recording.transcription=coordinator
        recording.retentionChanged={[weak self] in self?.retention($0)}
        coordinator.waiting={[weak self] id,value in
            guard let self else{return}
            if value {self.pendingByNote.insert(id)} else {self.pendingByNote.remove(id)}
            guard self.transcript.noteID==id else{return};self.lastSequence+=1
            self.transcript.pending(value,stamp:.init(noteID:id,epoch:self.transcript.epoch,sequence:self.lastSequence))
        }
        setup.modelSkipped={[weak self] id in
            if steps.contains(where:{$0.id==id && $0.set==settings.diarizerSet}) {self?.coordinator.separationEnabled(false)}
        }
        if steps.contains(where:{step in step.set==settings.diarizerSet && setup.states.contains{$0.0==step.id && $0.1 == .skipped}}) {
            coordinator.separationEnabled(false)
        }
        // R15 and R21 at launch: a done set that is missing runs its steps again; one that is present is verified and
        // loaded again, once, before it counts as ready.
        Task { [weak self,weak setup] in
            guard let self,let setup else{return}
            for step in steps where !step.load && setup.states.contains(where:{$0.0==step.id && $0.1 == .done}) {
                if (try? await catalog.installed(set:step.set)) != true {setup.rerun(step.id)}
                else {self.coordinator.retryModels(step.set)}
            }
        }
        coordinator.runStarted={[weak self] token in
            guard let self else{return}
            self.tokenByNote[token.id]=token;self.progressByNote[token.id]=nil // a new run: the note's earlier progress is gone
            if self.transcript.noteID==token.id {self.progress.expect(token)}
        }
        coordinator.liveGap={[weak self] source,count in self?.gaps[source,default:0]+=count}
    }
    // Plan 4 aggregates the two visible surfaces and calls this on visibility transitions.
    func setLiveViewVisible(_ visible:Bool){coordinator.setLiveViewVisible(visible)}
    func select(_ note:StoredNote){
        transcript.select(note);lastSequence=0;refreshAvailability(note)
        let id=note.header.id
        if pendingByNote.contains(id) {lastSequence+=1;transcript.pending(true,stamp:.init(noteID:id,epoch:transcript.epoch,sequence:lastSequence))}
        if let token=tokenByNote[id] {
            progress.expect(token)
            if let cached=progressByNote[id] {progress.receive(cached)}
        } else {progress.clear()}
    }
    private func refreshAvailability(_ note:StoredNote) {
        Task {
            let kept=(try? await coordinator.store.audioKept(note.header)) ?? false
            availability[note.header.id]=kept;availabilityChanged(note.header.id,kept)
        }
    }
    private func retention(_ values:[AudioAvailability]){for value in values{availability[value.id]=value.audioKept;availabilityChanged(value.id,value.audioKept)}}
    private func receive(_ event:RunProgress) {
        guard tokenByNote[event.token.id]==event.token else{return} // only the current run's events are kept
        if event.sequence>(progressByNote[event.token.id]?.sequence ?? 0) {progressByNote[event.token.id]=event}
        guard transcript.noteID==event.token.id else{return}
        progress.receive(event)
    }
    private func receive(_ note:StoredNote) {
        noteSaved(note)
        refreshAvailability(note)
        guard transcript.noteID==note.header.id else{return}
        lastSequence+=1
        let stamp=TranscriptStamp(noteID:note.header.id,epoch:transcript.epoch,sequence:lastSequence)
        if note.header.status == .ready {
            transcript.apply(.replace(BuiltTranscript(speakers:note.body.speakers,lines:note.body.lines)),stamp:stamp,wasAtBottom:atBottom,anchor:anchor)
        } else {
            for source in CaptureSource.allCases {
                lastSequence+=1
                transcript.apply(.live(source,note.body.lines.filter{$0.id.hasPrefix("live-"+source.rawValue+"-")},note.body.speakers),
                    stamp:TranscriptStamp(noteID:note.header.id,epoch:transcript.epoch,sequence:lastSequence),wasAtBottom:atBottom,anchor:anchor)
            }
            lastSequence+=1
            transcript.failure(note.body.error?.code,stamp:TranscriptStamp(noteID:note.header.id,epoch:transcript.epoch,sequence:lastSequence))
        }
    }
}
@MainActor private final class AppRelay {weak var owner:TranscriptionApp?}
