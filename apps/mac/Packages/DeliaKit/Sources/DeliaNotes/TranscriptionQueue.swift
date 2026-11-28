// The final runs after Stop, launch recovery, Retry and re-transcription (docs/specs/setup.md R22, docs/specs/recording.md
// R22, R30, R45): one at a time, each once its engine is ready, woken by model events rather than a timer, and stopped
// while a call is on.
import Foundation
import DeliaSpeech

/// A run's refusal to start before a set it needs is ready, as the diarizer still loading: the request waits for that
/// set's ready event and keeps any readiness already reported. It is no model failure.
public struct ModelNotReady:Error,Equatable,Sendable {public let set:String;public init(_ set:String){self.set=set}}
public struct ModelReady:Sendable,Equatable {public let set:String,generation:Int
    public init(set:String,generation:Int){self.set=set;self.generation=generation}}
/// One note's run as it was asked for: its id, the language revision it saw and the engine it needs.
public struct PendingTranscription:Sendable,Equatable {
    public let id:String,revision:Int,engineSet:String
    public init(id:String,revision:Int,engineSet:String){self.id=id;self.revision=revision;self.engineSet=engineSet}
}
public actor TranscriptionQueue {
    private var waitingFor:[String:Set<String>]=[:]
    private var pending:[PendingTranscription]=[],ready:[String:Int]=[:],blocked:[String:Int]=[:],completed=Set<String>(),callOn=false
    private var active:(PendingTranscription,UUID,Task<Void,Never>)?
    /// The sets no note waits for any more, as the diarizer once speaker separation is skipped.
    private var skipped:@Sendable(String)->Bool = {_ in false}
    private let run:@Sendable(PendingTranscription)async throws->Void
    private let failed:@Sendable(PendingTranscription,String)async->Void
    private let unavailable:@Sendable(PendingTranscription,ModelAvailabilityError)async->Int
    /// `unavailable` returns the generation a set must pass before it counts as ready again.
    public init(run:@escaping @Sendable(PendingTranscription)async throws->Void,
        failed:@escaping @Sendable(PendingTranscription,String)async->Void,
        unavailable:@escaping @Sendable(PendingTranscription,ModelAvailabilityError)async->Int) {
        self.run=run;self.failed=failed;self.unavailable=unavailable
    }
    private func key(_ item:PendingTranscription)->String {item.id+":"+String(item.revision)}
    /// Queues a request once: a request already queued, running or done for the same revision changes nothing, and a
    /// newer request of a note replaces its older one.
    public func enqueue(_ request:PendingTranscription) {
        guard !completed.contains(key(request)),active?.0 != request,!pending.contains(request) else {return}
        pending.removeAll{$0.id==request.id};pending.append(request);startNext()
    }
    /// Queues an accepted Retry or re-transcription, which may repeat a revision already done or still ending: the store
    /// has saved it processing, so it runs after the attempt in progress, never merged into it.
    public func retry(_ request:PendingTranscription) {
        completed.remove(key(request))
        pending.removeAll{$0.id==request.id};pending.append(request);startNext()
    }
    public func modelReady(_ event:ModelReady) {
        guard event.generation>(blocked[event.set] ?? -1),event.generation>(ready[event.set] ?? -1) else {return}
        ready[event.set]=event.generation;startNext()
    }
    /// Forgets readiness up to `generation`; a ready event of a newer one, as from a Retry while the loss was being
    /// reported, stays.
    public func modelUnavailable(_ set:String,generation:Int) {
        if let current=ready[set],current<=generation {ready[set]=nil}
        blocked[set]=max(blocked[set] ?? -1,generation)
    }
    /// Stops waiting for every set `skipped` names, as for the diarizer when speaker separation is skipped, and runs
    /// what can now run.
    /// A run already started without the change that then misses such a set runs again rather than waiting for it.
    /// With nil, every set is waited for again, as when speaker separation comes back.
    public func stopWaiting(for sets:(@Sendable(String)->Bool)?) {
        guard let sets else {skipped={_ in false};return}
        let earlier=skipped;skipped={earlier($0) || sets($0)}
        waitingFor=waitingFor.mapValues{$0.filter{!sets($0)}};startNext()
    }
    /// A call, a recording among them (recording R45), stops the final run in progress, which goes back to the front of the
    /// queue, and holds the queue until it ends.
    public func callChanged(active:Bool) {callOn=active;if active {self.active?.2.cancel()} else {startNext()}}
    /// Waits for the final run in progress, its decode and lease included, to end.
    public func waitForFinalRelease() async {let task=active?.2;await task?.value}
    private func startNext() {
        guard active==nil,!callOn,let index=pending.firstIndex(where:{Set([$0.engineSet]).union(waitingFor[key($0)] ?? []).allSatisfy{ready[$0] != nil}}) else {return}
        let item=pending.remove(at:index),ticket=UUID()
        let task=Task.detached(priority:.utility) {
            var requeue=false,done=false
            do {try await self.run(item);done=true}
            catch let wait as ModelNotReady {
                // Not ready yet: wait for it, keeping a ready event that came meanwhile, which runs the note again at once.
                if await !self.isSkipped(wait.set) {await self.wait(item,for:wait.set)}
                requeue=true
            }
            catch let error as ModelAvailabilityError {
                // A skipped set parks nothing: the run goes again without it.
                if await !self.isSkipped(error.set) {
                    // Remove this cache *before* awaiting the second cache's invalidation.
                    await self.park(item,set:error.set)
                    let generation=await self.unavailable(item,error)
                    await self.modelUnavailable(error.set,generation:generation)
                }
                requeue=true
            } catch {
                if Task.isCancelled || error is CancellationError {requeue=true}
                else {await self.failed(item,"transcription-failed")}
            }
            await self.finished(item,ticket:ticket,requeue:requeue,done:done)
        }
        active=(item,ticket,task)
    }
    private func isSkipped(_ set:String)->Bool {skipped(set)}
    private func wait(_ item:PendingTranscription,for set:String) {waitingFor[key(item),default:[]].insert(set)}
    private func park(_ item:PendingTranscription,set:String) {ready[set]=nil;waitingFor[key(item),default:[]].insert(set)}
    private func finished(_ item:PendingTranscription,ticket:UUID,requeue:Bool,done:Bool) {
        guard active?.1==ticket else {return};active=nil
        if done {completed.insert(key(item))}
        if requeue,!pending.contains(where:{$0.id==item.id}) {pending.insert(item,at:0)}
        startNext()
    }
}
