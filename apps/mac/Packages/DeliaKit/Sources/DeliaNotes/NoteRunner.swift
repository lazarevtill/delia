// One note's final run after Stop, launch recovery, Retry or re-transcription (docs/specs/recording.md R1 to R12, R18
// to R24, R29, R33, R35): the effects of the stage machine carried out on the note's recorded WAVs, the decoder pool and
// the note store's run transactions.
import Foundation
import DeliaCore
import DeliaStore
import DeliaSpeech

/// What a run is composed from: the engine and its chunks, the transcript, Auto and R33 settings, the voice-print
/// fingerprint, the generated names and the activity's fixed reason.
public struct RunParameters: Sendable {
    public let engineKey:String, chunkPlan:ChunkPlan, transcript:TranscriptParameters
    public let autoSeconds:Double, cyrillicShare:Double, callWords:Int, roomWords:Int
    public let fingerprint:String, meName:String, activityReason:String
    public let personName:@Sendable(Int)->String
    /// False when speaker separation was skipped or is not installed: the computer's sound stays one Others voice.
    public var needsDiarization:Bool
    public init(engineKey:String,chunkPlan:ChunkPlan,transcript:TranscriptParameters,
        autoSeconds:Double,cyrillicShare:Double,callWords:Int,roomWords:Int,fingerprint:String,
        meName:String,activityReason:String,personName:@escaping @Sendable(Int)->String,needsDiarization:Bool) {
        self.engineKey=engineKey;self.chunkPlan=chunkPlan;self.transcript=transcript
        self.autoSeconds=autoSeconds;self.cyrillicShare=cyrillicShare;self.callWords=callWords;self.roomWords=roomWords
        self.fingerprint=fingerprint;self.meName=meName;self.activityReason=activityReason;self.personName=personName;self.needsDiarization=needsDiarization
    }
}
/// A run's I/O. In the app `length` is `recordedSampleCount`, `read` is `readWav(_:offset:count:)`, `diarize` calls the
/// diarizer with a WAV reader, and `sweep` is the store's `sweepAvailability`. `publish` gets each note the run saves,
/// after its store transaction; the observer checks its own selection and revision. `vocabulary` is the user's, as saved
/// when the run saves the note ready (vocabulary R3). `beforeReady` is awaited with the note's id right before the ready save,
/// and never by a run that fails, so the app can take what holds at that moment (summary R25).
public struct RunIO: Sendable {
    public let length:@Sendable(URL)throws->Int
    public let read:@Sendable(URL,Int,Int)throws->[Float]
    public let diarize:@Sendable(URL,Int,@Sendable(Int,Int)async->Void)async throws->[VoiceTurn]
    public let sweep:@Sendable()async throws->RetentionUpdate
    public let publish:@Sendable(StoredNote)async->Void
    public let started:@Sendable(RunToken)async->Void
    public let progress:@Sendable(RunProgress)async->Void
    public let retention:@Sendable(RetentionUpdate)async->Void
    public let vocabulary:@Sendable()async->[VocabularyEntry]
    public let beforeReady:@Sendable(String)async->Void
    public init(length:@escaping @Sendable(URL)throws->Int,read:@escaping @Sendable(URL,Int,Int)throws->[Float],
        diarize:@escaping @Sendable(URL,Int,@Sendable(Int,Int)async->Void)async throws->[VoiceTurn],sweep:@escaping @Sendable()async throws->RetentionUpdate,
        publish:@escaping @Sendable(StoredNote)async->Void,started:@escaping @Sendable(RunToken)async->Void = {_ in},progress:@escaping @Sendable(RunProgress)async->Void = {_ in},retention:@escaping @Sendable(RetentionUpdate)async->Void = {_ in},
        vocabulary:@escaping @Sendable()async->[VocabularyEntry] = {[]},beforeReady:@escaping @Sendable(String)async->Void = {_ in}) {
        self.length=length;self.read=read;self.diarize=diarize;self.sweep=sweep;self.publish=publish;self.started=started;self.progress=progress;self.retention=retention
        self.vocabulary=vocabulary;self.beforeReady=beforeReady
    }
}
/// One admitted run's state. Every step checks that the run is still the note's current one before and after each
/// suspension, so a stale run never saves over a newer run, language or recording.
private actor RunContext {
    let store:NoteStore,pool:DecoderPool,token:RunToken,note:StoredNote,p:RunParameters,io:RunIO,directory:URL
    let sources:[CaptureSource]
    var sequence=0
    var plans:[[Chunk]]=[],words:[[TimedWord]]=[],lease:DecoderLease?,turns:[VoiceTurn]=[],room=false
    /// The diarization in progress and the first error of its progress, which stops it.
    var diarization:Task<[VoiceTurn],any Error>?,progressFailure:(any Error)?
    init(store:NoteStore,pool:DecoderPool,token:RunToken,note:StoredNote,p:RunParameters,io:RunIO) throws {
        self.store=store;self.pool=pool;self.token=token;self.note=note;self.p=p;self.io=io
        directory=try store.folder(token.id)
        sources=CaptureSource.allCases.filter{note.header.recorded.contains($0)}
    }
    /// The recording's length, saved at Stop; `beginRun` admits no run without it.
    var total:Int {get throws {guard let samples=note.header.stopSamples else {throw RunnerFailure("audio-unreadable")};return samples}}
    func current() async throws {
        try Task.checkCancellation()
        guard try await store.runIsCurrent(token) else {throw RunStoreError.stale}
    }
    /// Saves the next progress sequence, then reports it. Progress that cannot be saved fails the run as a save.
    func emit(_ stage:PipelineStage,completed:Int=0,total:Int=0) async throws {
        sequence+=1
        let event=RunProgress(token:token,sequence:sequence,stage:stage,completed:completed,total:total)
        let saved:Bool
        do {saved=try await store.recordProgress(token,sequence:sequence)} catch {throw RunnerFailure("save-failed")}
        guard saved else {throw RunStoreError.stale}
        try await current();await io.progress(event)
        try Task.checkCancellation() // a cancel delivered while the observer ran stops the next step too
    }
    /// Save intermediate parts here. Only `diarize` can report completion, after the parts' voices are joined.
    func diarized(_ done:Int,_ total:Int) async {
        guard progressFailure==nil,done<total else {return}
        do {try await emit(.diarizing,completed:done,total:total)} catch {progressFailure=error;diarization?.cancel()}
    }
    func prepare() async throws -> ([[Bool]],Bool) {
        try await current()
        try await emit(.preparing)
        let expected=try total
        // The complete recorded set, checked again here; never whichever files survived.
        for source in sources {
            let url=directory.appending(path:source.file)
            guard try io.length(url)==expected else {throw RunnerFailure("audio-unreadable")}
            let read=io.read
            plans.append(try planChunks(total:expected,plan:p.chunkPlan,read:{try read(url,$0,$1)}))
        }
        words=plans.map{_ in []}
        return (plans.map{$0.map(\.silent)},p.needsDiarization)
    }
    func decode(_ source:Int,_ index:Int) async throws {
        try await current()
        // The first chunk to decode loads the engine; an all-silent run never does.
        if lease==nil {lease=try await pool.acquire(p.engineKey,priority:.utility)}
        try await current()
        let chunk=plans[source][index],url=directory.appending(path:sources[source].file)
        let audio=try io.read(url,chunk.offset,chunk.count)
        guard audio.count==chunk.count else {throw RunnerFailure("audio-unreadable")}
        let decoded=try await pool.decode(lease!,audio,at:seconds(chunk.offset),priority:.utility)
        try await current();words[source]+=decoded
        try await emit(.transcribing(source,index),completed:index+1,total:plans[source].count)
    }
    func release() async {
        if let old=lease {lease=nil;await pool.release(old)}
    }
    func collected(_ source:CaptureSource)->[TimedWord] {
        sources.firstIndex(of:source).map{words[$0]} ?? []
    }
    /// R33: the computer's sound with at least `callWords` words, else the microphone with at least `roomWords`, else
    /// nothing is diarized. The engine is let go first, and the diarizer holds the admission alone.
    func diarize() async throws {
        await release();try await current()
        let mic=collected(.microphone),system=collected(.system)
        let source:CaptureSource
        if system.count>=p.callWords {source = .system}
        else if mic.count>=p.roomWords {source = .microphone}
        else {return}
        try await emit(.diarizing)
        let length=try total
        let permit=try await pool.admission.acquire(.diarizer(p.fingerprint))
        do {
            let io=io,url=directory.appending(path:source.file)
            // Its own task, so a failed progress save can cancel it without cancelling the run.
            let work=Task {try await io.diarize(url,length) {done,total in await self.diarized(done,total)}}
            diarization=work
            let result=await withTaskCancellationHandler {await work.result} onCancel:{work.cancel()}
            diarization=nil
            if let progressFailure {throw progressFailure}
            turns=try result.get()
            await pool.admission.release(permit)
        } catch {await pool.admission.release(permit);throw error}
        try await emit(.diarizing,completed:length,total:length)
        try await current()
        // A microphone with one voice is no room recording: it stays Me.
        if source == .microphone {
            room=Set(turns.map(\.speaker)).count>1
            if !room {turns=[]}
        }
    }
    func save() async throws {
        await release();try await current()
        let mic=collected(.microphone),system=collected(.system)
        try await emit(.saving)
        var built=buildTranscript(microphone:mic,system:system,turns:turns,room:room,parameters:p.transcript,
            fingerprint:p.fingerprint,meName:p.meName,personName:p.personName)
        // Vocabulary R3: each line written by the user's vocabulary as it is saved now.
        let vocabulary=await io.vocabulary()
        for i in built.lines.indices where !vocabulary.isEmpty {built.lines[i].text=vocabularyReplaced(built.lines[i].text,entries:vocabulary)}
        let detected:DetectedLanguage=note.header.language == .ru ? .ru :
            autoLabel(microphone:mic,system:system,detectSeconds:p.autoSeconds,cyrillicShare:p.cyrillicShare)
        await io.beforeReady(token.id)
        let saved=try await store.finishRun(token,transcript:built,detected:detected)
        await io.publish(saved)
    }
    func fail(_ code:String) async throws {
        await release()
        if let saved=try await store.failRun(token,code:code) {await io.publish(saved)}
    }
    nonisolated func services()->PipelineServices {
        PipelineServices(markProcessing:{try await self.current()},prepare:{try await self.prepare()},
            decode:{try await self.decode($0,$1)},diarize:{try await self.diarize()},save:{try await self.save()},
            sweep:{let changes=try await self.io.sweep();await self.io.retention(changes)},fail:{try await self.fail($0)})
    }
}
public struct NoteRunner: Sendable {
    let store:NoteStore,pool:DecoderPool
    public init(store:NoteStore,pool:DecoderPool) {self.store=store;self.pool=pool}
    /// Checks the run's chunk plan against the engine's, admits the run through `beginRun`, then carries out its effects inside a processing activity that ends on every
    /// exit. Call only once the engine is available and this is the one final run admitted: no model wait belongs
    /// inside the activity. Returns `delete-failed` when the sweep after the ready save failed, else nil.
    @discardableResult @concurrent public func run(id:String,purpose:RunPurpose,parameters:RunParameters,io:RunIO,
        activity:ActivityHooks?=nil,expected:RunExpectation?=nil) async throws->String? {
        // Chunks are planned as the engine cuts them, checked before admission so a refused run changes nothing.
        guard pool.plan(parameters.engineKey)==parameters.chunkPlan else {throw LiveRuleError.config}
        let (token,note)=try await store.beginRun(id,generation:UUID().uuidString,purpose:purpose,length:io.length,expected:expected)
        await io.started(token)
        let context=try RunContext(store:store,pool:pool,token:token,note:note,p:parameters,io:io)
        let operation:@Sendable()async throws->String? = {
            do {let result=try await drivePipeline(status:.processing,services:context.services());await context.release();return result}
            catch {await context.release();throw error}
        }
        if let activity {return try await withProcessingActivity(activity,operation:operation)}
        return try await withSystemProcessingActivity(reason:parameters.activityReason,operation:operation)
    }
}
