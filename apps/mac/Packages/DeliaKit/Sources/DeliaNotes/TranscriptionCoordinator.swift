// The app's transcription composition (docs/specs/setup.md R21, R22, docs/specs/recording.md R22, R29, R30, R32, R34):
// capture's transitions, model setup work, the final queue and live work. Its capture callbacks schedule work and
// return, so Record and Stop never wait for a model.
import Foundation
import os
import DeliaCore
import DeliaAudio
import DeliaSpeech
import DeliaStore
private let log=Logger(subsystem:Bundle.main.bundleIdentifier ?? "",category:"live")
private let runLog=Logger(subsystem:Bundle.main.bundleIdentifier ?? "",category:"transcription")
/// The stamp each source's last window took when it closed, before its decode, for that window's publication.
@MainActor private final class WindowStamps {var bySource:[CaptureSource:TranscriptStamp]=[:]}
/// App-owned composition; callbacks do no model work on the Record/Stop stack.
@MainActor public final class TranscriptionCoordinator {
    public let store:NoteStore,pool:DecoderPool
    private var parameters:RunParameters
    private let liveConfig:LiveParameters
    /// The budget and the start before which a ready note's audio goes, of the sweep after a run's ready save, read when
    /// it sweeps (recording R31, R43); `budget` alone unless the app sets it from the user's choices.
    public var retention:@MainActor ()->(budget:Int64,before:Int64?)
    private let download:ModelWorkQueue.Action,cancelDownload:@Sendable(String)async->Void,loader:ModelLoader
    /// The diarizer's model set: a run that needs it waits for it before decoding anything.
    private let diarizerSet:String
    private let diarizer:@Sendable()throws->any DiarizationEngine
    private let speakerNames:[NoteSpeaker]
    private let saved:@MainActor (StoredNote)->Void,progress:@MainActor (RunProgress)->Void
    private let retained:@MainActor (RetentionUpdate)->Void,modelState:@MainActor (String,Int,ModelState)->Void
    private let liveClock:LiveClock
    private var liveDrain:Task<Void,Never>?
    private var transition:Task<Void,Never>?
    private var liveTask:Task<Void,Never>?,epoch=UUID(),recordingID:String?,captureGeneration="",revision=0
    private var reader:(@Sendable(CaptureSource)async throws->TranscriptionSlice)?
    public var runStarted:@MainActor (RunToken)->Void = {_ in}
    /// Awaited by every run right before it saves its note ready, with the note's id (summary R25).
    public var beforeReady:@MainActor (String)async->Void = {_ in}
    /// The user's vocabulary, which each run takes as it saves its note ready (vocabulary R3).
    public var vocabulary:[VocabularyEntry]=[]
    public var liveGap:@MainActor (CaptureSource,Int)->Void = {_,_ in}
    /// A code when live work stops on a failure that is not the view, Pause, Stop or the language: `live-read-failed`,
    /// `live-decode-failed`, `live-save-failed` or `live-failed`.
    public var liveWarning:@MainActor (String)->Void = {_ in}
    /// Samples of a closed window that gave no words even after its recovery decode: speech the live view did not show.
    public var liveBlank:@MainActor (CaptureSource,Int)->Void = {_,_ in}
    private var liveViewVisible=false,acceptsLive=false
    /// Whether a recording runs, from Record until it ends, and whether detection sees a meeting app's call (recording R45):
    /// either holds the final queue.
    private var recordingOn=false,detectedCall=false
    private var checkpoint=LiveProgress(),liveSequence=0,paused=false,ready=Set<String>()
    /// The latest generation each set's setup work reported.
    private var generations:[String:Int]=[:]
    public lazy var queue=TranscriptionQueue(run:{[weak self] request in
        // No coordinator, no run: a cancellation here would go back to the queue's front and run again at once, for ever.
        guard let self else {return};try await self.process(request)
    },failed:{[weak self] request,code in
        runLog.error("\(code,privacy:.public)") // a run that ended on an error no step recorded, as a failed admission save
        guard let self else{return};await self.noteFailed(request)
    },unavailable:{[weak self] request,error in
        guard let self else{return 0};return await self.invalidate(request,error:error)
    })
    public lazy var models=ModelWorkQueue(download:download,load:{[loader] in try await loader.load($0)},cancelDownload:cancelDownload,
        changed:{[weak self] set,generation,state in await self?.modelChanged(set,generation:generation,state:state)})
    public init(store:NoteStore,pool:DecoderPool,parameters:RunParameters,live:LiveParameters,budget:Int64,
        download:@escaping ModelWorkQueue.Action,cancelDownload:@escaping @Sendable(String)async->Void,loader:ModelLoader,diarizerSet:String,
        diarizer:@escaping @Sendable()throws->any DiarizationEngine,speakerNames:[NoteSpeaker],
        saved:@escaping @MainActor (StoredNote)->Void,progress:@escaping @MainActor (RunProgress)->Void,
        retained:@escaping @MainActor (RetentionUpdate)->Void,modelState:@escaping @MainActor (String,Int,ModelState)->Void,liveClock:LiveClock = .continuous()) {
        self.liveClock=liveClock
        self.store=store;self.pool=pool;self.parameters=parameters;liveConfig=live;retention={(budget,nil)}
        self.download=download;self.cancelDownload=cancelDownload;self.loader=loader;self.diarizerSet=diarizerSet;self.diarizer=diarizer
        self.speakerNames=speakerNames;self.saved=saved;self.progress=progress;self.retained=retained;self.modelState=modelState
    }
    public var waiting:@MainActor (String,Bool)->Void = {_,_ in}
    private var stamp:@MainActor (String)->TranscriptStamp? = {_ in nil}
    private var observed:@MainActor (StoredNote,TranscriptStamp)->Bool = {_,_ in true}
    private var selected:@MainActor ()->String? = {nil}
    /// Shows every note this coordinator saves in `model`. `viewport` is the reader's place, read just before each update.
    public func observe(_ model:TranscriptModel,viewport:@escaping @MainActor ()->(atBottom:Bool,anchor:ViewportAnchor?)) {
        stamp={[weak model] in model?.stamp($0,count:3)}
        observed={[weak model] note,stamp in let place=viewport();return model?.apply(note,stamp:stamp,wasAtBottom:place.atBottom,anchor:place.anchor) ?? true}
        selected={[weak model] in model?.noteID}
    }
    /// Every publication takes its stamp before its work starts, so a result that arrives after the note was selected
    /// again, or after a later publication, is not shown as it is. When that note is the selected one, it is read
    /// again under a fresh stamp instead, so its latest saved state still shows; `reloads` bounds those reads.
    private func deliver(_ note:StoredNote,_ stamp:TranscriptStamp?,reloads:Int=2) {
        saved(note)
        if let stamp,observed(note,stamp) {return}
        if reloads>0,selected()==note.header.id {reload(note.header.id,reloads:reloads-1)}
    }
    /// Reads the selected note `id` again under a stamp taken before the read: for a selection made from a read that a
    /// save may have overtaken, as of a recording or processing note.
    public func refresh(_ id:String) {if selected()==id {reload(id,reloads:2)}}
    private func reload(_ id:String,reloads:Int) {
        let stamp=self.stamp(id)
        Task {[weak self] in
            guard let self,let note=try? await self.store.load(id) else {return}
            self.deliver(note,stamp,reloads:reloads)
        }
    }
    /// Plan 4 sends the OR of recording-note inspector visibility and island hover-card visibility.
    /// Default false; opening a window or selecting a note alone is not live demand.
    public func setLiveViewVisible(_ visible:Bool) {
        guard liveViewVisible != visible else {return}
        liveViewVisible=visible;cancelLive()
        if visible {requestLive()}
    }
    private func requestLive() {
        guard let id=recordingID else {return};let expected=epoch
        Task {
            await transition?.value
            guard current(expected,id:id) else {return};await restartLive()
        }
    }
    /// Without speaker separation, runs skip the diarizer, and a note waiting for a missing one runs at once; with it
    /// again, the queue waits for the diarizer again. The returned task ends once the queue has taken the change.
    @discardableResult public func separationEnabled(_ value:Bool)->Task<Void,Never> {
        parameters.needsDiarization=value
        let isDiarizer=loader.isDiarizer
        return Task {await queue.stopWaiting(for:value ? nil:isDiarizer)}
    }
    public func recovered(_ values:[ResumeCandidate]) {for value in values {captureFinished(value)}}
    public func captureRequested() {
        stopAccepting();changeRecording(true)
    }
    private func changeRecording(_ active:Bool) {
        recordingOn=active;let previous=transition,held=active || detectedCall
        transition=Task {await previous?.value;await pool.admission.recordingChanged(active);await queue.callChanged(active:held)}
    }
    /// Recording R45: a meeting app's call detection sees holds the final queue as a recording does, after the changes before
    /// it. The returned task ends once the queue has taken the change.
    @discardableResult public func callDetected(_ on:Bool)->Task<Void,Never> {
        detectedCall=on;let previous=transition,held=recordingOn || on
        let task=Task {await previous?.value;await queue.callChanged(active:held)}
        transition=task;return task
    }
    public func captureStarted(id:String,generation:String,read:@escaping @Sendable(CaptureSource)async throws->TranscriptionSlice) {
        stopAccepting();recordingID=id;captureGeneration=generation;reader=read;checkpoint=LiveProgress();liveSequence=0;paused=false
        acceptsLive=true;requestLive()
        // The recording note's engine downloads first; Record has not waited for it.
        let key=parameters.engineKey;Task {await models.prioritize(key)}
    }

    /// Called synchronously after the capture controller reads its Stop tick.
    public func stopAccepting(){acceptsLive=false;cancelLive()}
    private func cancelLive(){
        epoch=UUID();let previous=liveDrain,task=liveTask;task?.cancel();liveTask=nil
        if task != nil {liveDrain=Task{await previous?.value;await task?.value}}
    }
    public func drainLive() async {await liveDrain?.value}
    public func captureEnded() {
        stopAccepting();recordingID=nil;reader=nil
        changeRecording(false)
    }
    /// Queues a note saved processing, after Stop or launch recovery, and puts its engine first.
    public func captureFinished(_ value:ResumeCandidate) {
        waiting(value.id,!ready.contains(parameters.engineKey))
        Task {
            guard let note=try? await store.load(value.id),note.header.status == .processing else{return}
            await queue.enqueue(PendingTranscription(id:value.id,revision:note.header.languageRevision ?? 0,engineSet:parameters.engineKey))
            await models.prioritize(parameters.engineKey)
        }
    }
    public func capturePaused(_ value:Bool){paused=value;cancelLive();if !value {requestLive()}}
    /// A setup step's start or its Retry click: asks for the set's download and first load.
    public func retryModels(_ set:String){Task{await models.request(set)}}
    /// Saves the note's language and its next revision first; a recording's live lines restart under it. The store
    /// refuses a change once Stop has saved its end (`invalidState`), and a failed save changes nothing.
    public func setLanguage(id:String,to language:MeetingLanguage) async throws {
        let stamp=self.stamp(id),note=try await store.load(id)
        let updated=try await store.setLanguage(id,expectedRevision:note.header.languageRevision ?? 0,to:language)
        deliver(updated,stamp)
        if recordingID==id {revision=updated.header.languageRevision ?? 0;cancelLive();requestLive()}
    }
    /// Retry of a failed note or re-transcription of a ready one: refused while the engine is not ready, then admitted
    /// by the store, which saves processing, before it is queued.
    public func accept(id:String,purpose:RunPurpose) async throws {
        guard ready.contains(parameters.engineKey) else {throw ModelAvailabilityError.unavailable(parameters.engineKey)}
        let stamp=self.stamp(id)
        let (_,note)=try await store.beginRun(id,generation:UUID().uuidString,purpose:purpose,length:{try recordedSampleCount($0)})
        deliver(note,stamp)
        await queue.retry(PendingTranscription(id:id,revision:note.header.languageRevision ?? 0,engineSet:parameters.engineKey))
    }
    private func modelChanged(_ set:String,generation:Int,state:ModelState) async {
        generations[set]=generation
        // The diarizer is ready only when its steps ran, as on Run again after a Skip: separation is back.
        if state == .ready,set==diarizerSet,!parameters.needsDiarization {await separationEnabled(true).value}
        // Observers hear of a ready set once the queue and live work have it, so nothing it starts comes after them.
        if state == .ready {ready.insert(set);await queue.modelReady(ModelReady(set:set,generation:generation));await restartLive()}
        else {ready.remove(set)}
        modelState(set,generation,state)
    }
    /// A set that was ready and went missing or failed to load is forgotten until a Retry readies it again. A set
    /// still on its way, or failed and waiting for its Retry, keeps its work: its next ready wakes the note.
    private func invalidate(_ request:PendingTranscription,error:ModelAvailabilityError) async->Int {
        waiting(request.id,true)
        guard ready.remove(error.set) != nil else {return (generations[error.set] ?? 1)-1}
        let generation=await models.invalidate(error.set)
        modelState(error.set,generation,.failed(error == .unavailable(error.set) ? "model-unavailable":"model-load-failed"))
        return generation
    }
    private func noteFailed(_ request:PendingTranscription) async {
        let stamp=self.stamp(request.id)
        guard let note=try? await store.load(request.id),(note.header.languageRevision ?? 0)==request.revision else{return}
        // NoteRunner persists actual pipeline failures. A stale/deleted request never damages another revision.
        deliver(note,stamp)
    }
    private func process(_ request:PendingTranscription) async throws {
        // The run's publication carries the stamp taken before any of its work.
        let stamp=self.stamp(request.id),note=try await store.load(request.id)
        waiting(request.id,false)
        // A stale request is dropped, and a note already saved ready, as by a run cancelled after that save, never
        // runs again from the start.
        guard (note.header.languageRevision ?? 0)==request.revision,note.header.status == .processing else{return}
        // A note that needs the diarizer waits for it before its first chunk, so it is never decoded twice. A set not
        // ready yet is no loss: nothing is invalidated.
        if parameters.needsDiarization,!ready.contains(diarizerSet) {waiting(request.id,true);throw ModelNotReady(diarizerSet)}
        let io=RunIO(length:{try recordedSampleCount($0)},read:{try readWav($0,offset:$1,count:$2)},diarize:{[diarizer] url,total,progress in
            let engine=try diarizer()
            return try await engine.diarize(total:total,read:{try readWav(url,offset:$0,count:$1)},progress:progress)
        },sweep:{[weak self,store] in
            guard let limits=await self?.retention() else{return RetentionUpdate()}
            return try await store.sweepAvailability(budget:limits.budget,before:limits.before)
        },publish:{[weak self] note in
            await self?.publishCurrent(note,stamp:stamp)
        },started:{[weak self] token in await self?.runStarted(token)},progress:{[weak self] value in await self?.publishProgress(value)},retention:{[weak self] values in await self?.retained(values)},
        vocabulary:{[weak self] in await self?.vocabulary ?? []},beforeReady:{[weak self] id in await self?.beforeReady(id)})
        try await NoteRunner(store:store,pool:pool).run(id:request.id,purpose:.stopped,parameters:parameters,io:io,expected:RunExpectation(note.header))
    }
    private func publishCurrent(_ note:StoredNote,stamp:TranscriptStamp?) async {
        guard let latest=try? await store.load(note.header.id),latest.header.runGeneration==note.header.runGeneration,
              latest.header.languageRevision==note.header.languageRevision else{return};deliver(latest,stamp)
    }
    private func publishProgress(_ event:RunProgress) async {
        guard (try? await store.runIsCurrent(event.token))==true else{return};progress(event)
    }
    private func current(_ expected:UUID,id:String)->Bool {epoch==expected && recordingID==id && !paused && acceptsLive && liveViewVisible}
    private func restartLive() async {
        if let id=recordingID {waiting(id,!ready.contains(parameters.engineKey))}
        guard liveTask==nil,liveViewVisible,acceptsLive,!paused,ready.contains(parameters.engineKey),let id=recordingID,let reader else{return}
        let expected=epoch,capture=captureGeneration
        guard let note=try? await store.load(id),current(expected,id:id),liveTask==nil else{return}
        revision=note.header.languageRevision ?? 0;let language=revision,checkpoint=checkpoint,stamps=WindowStamps()
        let inputs=LiveInputs(read:{source in
            do {return try await reader(source)}
            catch let error where error is CancellationError || Task.isCancelled {throw error}
            catch {throw RunnerFailure("live-read-failed")}
        },current:{[weak self] in await self?.current(expected,id:id) ?? false},publish:{[weak self] source,lines in
            guard let self else {throw CancellationError()}
            try await self.publishLive(lines,source:source,expected:expected,id:id,capture:capture,language:language,stamps:stamps)
        },gap:{[weak self] source,count in await self?.liveGap(source,count)},blank:{[weak self] source,count in await self?.blanked(source,count)},
        closed:{[weak self] source,_ in await self?.windowClosed(source,id:id,stamps:stamps)})
        liveTask=Task(priority:.userInitiated) {
            await queue.waitForFinalRelease()
            guard current(expected,id:id) else{return}
            do {try await runLive(pool:pool,key:parameters.engineKey,sources:CaptureSource.allCases,config:liveConfig,
                transcript:parameters.transcript,progress:checkpoint,inputs:inputs,clock:liveClock,catchUp:true)}
            // Hiding the view, Pause, Stop or a language change ended it: nothing failed.
            catch let error where error is CancellationError || Task.isCancelled {}
            catch let error as ModelAvailabilityError {_ = await invalidate(PendingTranscription(id:id,revision:language,engineSet:parameters.engineKey),error:error)}
            catch {
                // Capture and its WAVs go on; the view, Pause, Resume or the language starting live work again retries.
                let code=(error as? RunnerFailure)?.code ?? (error is SpeechError ? "live-decode-failed" : "live-failed")
                log.error("\(code,privacy:.public)");liveWarning(code)
            }
            if epoch==expected {liveTask=nil}
        }
    }
    /// Its own diagnostic, apart from warnings and gaps: the window was consumed and the WAV keeps it for the final run.
    private func blanked(_ source:CaptureSource,_ count:Int) {log.info("live-blank");liveBlank(source,count)}
    /// A window's publication carries the stamp taken when it closed, before its decode.
    private func windowClosed(_ source:CaptureSource,id:String,stamps:WindowStamps) {stamps.bySource[source]=stamp(id)}
    private func publishLive(_ lines:[NoteLine],source:CaptureSource,expected:UUID,id:String,capture:String,language:Int,stamps:WindowStamps) async throws {
        guard current(expected,id:id),revision==language else {throw CancellationError()}
        // The sequence is taken before the save, so one that failed is never used again.
        liveSequence+=1;let sequence=liveSequence,stamp=stamps.bySource[source]
        let note:StoredNote?
        do {note=try await store.replaceLive(id,captureGeneration:capture,languageRevision:language,sequence:sequence,
            source:source,lines:lines,speakers:speakerNames)}
        catch {throw RunnerFailure("live-save-failed")}
        // A refusal saved nothing: the recording, its Stop or its language moved on, so this worker is stale.
        guard let note else {throw CancellationError()}
        guard current(expected,id:id),revision==language else{return};deliver(note,stamp)
    }
}
