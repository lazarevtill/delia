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
    let fastSpeakers:FastSpeakers
    let transcript=TranscriptModel(),progress=ProgressModel()
    /// The download of the model that reads Chinese (speech R14); the app starts it, a check launch and a test do not.
    @ObservationIgnored private(set) var chinese:ChineseModel!
    private(set) var retentionFailures:[String]=[]
    private(set) var availability:[String:Bool]=[:]
    /// Counts each sweep's or Delete audio's result that names a note, so its page reads its leftover files again (recording R31).
    private(set) var retained:[String:Int]=[:]
    private(set) var gaps:[CaptureSource:Int]=[:]
    /// Samples per source of live windows that stayed blank after their recovery decode.
    private(set) var blanks:[CaptureSource:Int]=[:]
    /// The code of the last failure that stopped live work, until a live view opens again.
    private(set) var liveWarning:String?
    private var bridge:SetupModelBridge?
    /// Each note the transcription saves, and each change to whether a note keeps its audio, for the notes list.
    var noteSaved:(StoredNote)->Void = {_ in}
    /// Told of a note right before a run saves it ready, as the automatic summary takes its consent then (summary R25).
    var beforeReady:(String)->Void = {_ in}
    var availabilityChanged:(String,Bool)->Void = {_,_ in}
    // Per note, so a selection restores it; `progress` keeps each note's current run and its last progress.
    /// The notes waiting for their engine; the list and the sidebar show no progress for them (note R24).
    private(set) var pendingByNote:Set<String>=[]
    /// The call holds the final queue (recording R45): a recording from Record until the controller is idle again, or a meeting
    /// app's call detection sees (`detectedCall`); the run it stopped reports nothing more (recording R30), so meanwhile no
    /// report is a running one and a note being transcribed is paused (note R24).
    var callOn:Bool {recording.state != .idle || detectedCall()}
    /// `MeetingDetection.inCall`, read under observation; false until `connectCall` wires it.
    @ObservationIgnored var detectedCall:@MainActor ()->Bool = {false}
    private let recording:RecordingController
    var atBottom=true
    var anchor:ViewportAnchor?
    /// `manifestData` is `models-mac.json`, and `sharedModels` `models.json`, which has the set that reads Chinese (speech R13).
    init(store:NoteStore,models:URL,settings:TranscriptionSettings,speech:Data,manifestData:Data,sharedModels:Data,
        transfer:TransferSettings,storage:StorageSettings,steps:[ModelStep],recording:RecordingController,setup:SetupController,appSettings:AppSettings,
        reconcileModels:Bool=true) throws {
        self.recording=recording
        let config=try SpeechConfig(json:speech).withParakeet(version:settings.variant)
        let manifest=try ModelManifest(json:manifestData),sharedManifest=try ModelManifest(json:sharedModels)
        let me=S.notesSpeakerMe(),others=S.notesSpeakerOthers()
        let parameters=try settings.parameters(speechData:speech,manifestData:manifestData,me:me,person:{S.notesSpeakerPerson(String($0))})
        // The pool knows the engine's chunk plan from the same speech settings its engine loads with.
        let pool=DecoderPool(plans:[parameters.engineKey:config.chunkPlan(.parakeet)],
            factory:{_ in try ParakeetEngine.load(modelsDir:models,config:config,manifest:manifest,
                chinese:SenseVoice(modelsDir:models,config:config,manifest:sharedManifest))})
        try FileManager.default.createDirectory(at:models,withIntermediateDirectories:true)
        let downloader=ModelDownloader(root:models,config:transfer.config(storage:storage))
        let catalog=try ModelCatalog(json:manifestData,root:models,downloader:downloader,installed:{_ in})
        let sharedCatalog=try ModelCatalog(json:sharedModels,root:models,downloader:downloader,installed:{_ in}),chineseSet=config.chinese.set
        let engine=SherpaDiarizationEngine(modelsDir:models,manifest:manifest,set:settings.diarizerSet,parameters:settings.diarization,threads:settings.threads,clusterDistance:settings.clusterDistance)
        let optional = settings.nemotron.set
        fastSpeakers = FastSpeakers(settings: appSettings, size: manifest.files(of: optional).reduce(0) { $0 + $1.size },
            roomy: { [weak setup] in setup?.hasRoom ?? false },
            files: { try await catalog.downloadState(set: optional) },
            download: { try await catalog.verifyAndInstall(set: optional, progress: $0) },
            cancel: { await catalog.cancel(set: optional) }, remove: { try await catalog.removeDownloads(set: optional) })
        let speakers = SpeakerEngine(regular: engine, optional: fastSpeakers, rules: settings.nemotron)
        let loader=ModelLoader(pool:pool,minimum:{_ in samples(settings.live.minimumInputSeconds)},isDiarizer:{$0==settings.diarizerSet},
            firstDiarizerLoad:{_ in try await engine.prepare()})
        // A relay breaks initialization cycles without giving model actors ownership of the app.
        let relay=AppRelay()
        coordinator=TranscriptionCoordinator(store:store,pool:pool,parameters:parameters,live:settings.live,budget:recording.config.audioRetentionBytes,
            download:{set in try await catalog.verifyAndInstall(set:set,progress:{done,total in await setup.modelProgress(set,done:done,total:total)})},
            cancelDownload:{await catalog.cancel(set:$0)},
            loader:loader,diarizerSet:settings.diarizerSet,diarizer:{speakers},speakerNames:liveSpeakers(me:me,others:others),
            saved:{relay.owner?.receive($0)},progress:{relay.owner?.receive($0)},retained:{relay.owner?.retention($0.availability);relay.owner?.retentionFailures=$0.failures.map(\.code)},
            modelState:{set,generation,state in relay.owner?.bridge?.changed(set,generation:generation,state:state)})
        relay.owner=self
        coordinator.beforeReady={[weak self] in self?.beforeReady($0)}
        bridge=SetupModelBridge(steps:steps,request:{[weak self] in self?.coordinator.retryModels($0)},event:{[weak setup] in setup?.modelEvent($0)},
            availability:{[weak setup] set,state in setup?.modelAvailability(set,state:state)})
        setup.modelStart={[weak self] in self?.bridge?.start($0) ?? false}
        // Speech R14: once the engine's own set is in place, its share shown on that set's download step.
        let engineStep=steps.first{!$0.load && $0.set==config.parakeetVariant?.set}?.id
        chinese=ChineseModel(installed:{(try? await sharedCatalog.installed(set:chineseSet)) ?? false},
            download:{try await sharedCatalog.verifyAndInstall(set:chineseSet,progress:$0)},cancel:{await sharedCatalog.cancel(set:chineseSet)},
            roomy:{[weak setup] in setup?.hasRoom ?? false},watch:watchConnection,
            wanted:{[weak self,weak setup] in
                guard let self,let setup else{return false}
                return setup.isComplete && setup.states.contains{$0.0==engineStep && $0.1 == .done} && !self.callOn
            })
        setup.behind={[weak self] in $0==engineStep ? self?.chinese.percent : nil}
        recording.transcription=coordinator
        recording.retentionChanged={[weak self] in self?.retention($0)}
        coordinator.waiting={[weak self] id,value in
            guard let self else{return}
            if value {self.pendingByNote.insert(id)} else {self.pendingByNote.remove(id)}
            guard let stamp=self.transcript.stamp(id) else{return};self.transcript.pending(value,stamp:stamp)
        }
        // Each saved note reaches the selected transcript with the stamp its work took before it started.
        coordinator.observe(transcript){[weak self] in (atBottom:self?.atBottom ?? true,anchor:self?.anchor)}
        setup.modelSkipped={[weak self] id in
            if steps.contains(where:{$0.id==id && $0.set==settings.diarizerSet}) {self?.coordinator.separationEnabled(false)}
        }
        if steps.contains(where:{step in step.set==settings.diarizerSet && setup.states.contains{$0.0==step.id && $0.1 == .skipped}}) {
            coordinator.separationEnabled(false)
        }
        // R15 and R21 at launch: a done set that is missing runs its steps again; one that is present is verified and
        // loaded again, once, before it counts as ready. The UI check's runtime does none of it (`reconcileModels`).
        if reconcileModels { Task { [weak self,weak setup] in
            guard let self,let setup else{return}
            // A set with a step the user skipped is left as it is: neither loaded nor run again, so the skip stays.
            let skipped=Set(steps.filter{step in setup.states.contains{$0.0==step.id && $0.1 == .skipped}}.map(\.set))
            for step in steps where !step.load && !skipped.contains(step.set) && setup.states.contains(where:{$0.0==step.id && $0.1 == .done}) {
                if (try? await catalog.installed(set:step.set)) != true {setup.rerun(step.id)}
                else {self.coordinator.retryModels(step.set)}
            }
        } }
        coordinator.runStarted={[weak self] token in guard let self else{return};self.progress.runStarted(token,selected:self.transcript.noteID==token.id)}
        coordinator.liveGap={[weak self] source,count in self?.gaps[source,default:0]+=count}
        coordinator.liveBlank={[weak self] source,count in self?.blanks[source,default:0]+=count}
        coordinator.liveWarning={[weak self] in self?.liveWarning=$0}
    }
    // Plan 4 aggregates the two visible surfaces and calls this on visibility transitions.
    func setLiveViewVisible(_ visible:Bool){if visible {liveWarning=nil};coordinator.setLiveViewVisible(visible)}
    func select(_ note:StoredNote){
        transcript.select(note);refreshAvailability(note)
        let id=note.header.id
        if pendingByNote.contains(id),let stamp=transcript.stamp(id) {transcript.pending(true,stamp:stamp)}
        // The run that started last on the note, else the one a processing note's snapshot names, with its latest progress.
        progress.select(id,snapshot:note.header.status == .processing ? note.header.runGeneration.map{RunToken(id:id,generation:$0,languageRevision:note.header.languageRevision ?? 0)} : nil)
        // A recording or processing note can be saved again between its read and this selection: read it once more.
        if note.header.status == .recording || note.header.status == .processing {coordinator.refresh(id)}
    }
    private func refreshAvailability(_ note:StoredNote) {
        Task {
            let kept=(try? await coordinator.store.audioKept(note.header)) ?? false
            availability[note.header.id]=kept;availabilityChanged(note.header.id,kept)
        }
    }
    private func retention(_ values:[AudioAvailability]){for value in values{availability[value.id]=value.audioKept;retained[value.id,default:0]+=1;availabilityChanged(value.id,value.audioKept)}}
    private func receive(_ event:RunProgress) {progress.receive(event)}
    // The coordinator shows a saved note in the selected transcript itself (observe); the list and audio state follow here.
    private func receive(_ note:StoredNote) {noteSaved(note);refreshAvailability(note)}
}
@MainActor private final class AppRelay {weak var owner:TranscriptionApp?}
