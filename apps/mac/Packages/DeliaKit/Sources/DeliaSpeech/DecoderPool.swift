// The Mac's decoders (Mac design 4): one engine per model set, shared by every lease that holds it, live and final, its
// decodes one at a time; each lease holds a `ModelAdmission` permit, and the engine is let go with the last lease.
import Foundation
import DeliaCore

/// One engine's decodes in order. An actor alone would let a second call in while `decode` awaits, so each call waits
/// for the one before it in a detached task.
public actor DecoderLane {
    private let engine:any SpeechEngine
    private var tail:Task<Void,Never>?
    public nonisolated let chunkPlan:ChunkPlan
    init(_ engine:any SpeechEngine){self.engine=engine;chunkPlan=engine.chunkPlan}
    func decode(_ samples:[Float],at offset:Double,priority:TaskPriority) async throws->[TimedWord] {
        let previous=tail,engine=engine
        let job=Task.detached(priority:priority) {
            await previous?.value;try Task.checkCancellation()
            guard let result=await engine.decode(samples,at:offset) else {throw SpeechError.loadFailed("decode-failed")}
            return result
        }
        tail=Task{_ = try? await job.value}
        return try await withTaskCancellationHandler {try await job.value} onCancel:{job.cancel()}
    }
    /// Waits for every decode queued so far.
    func drain() async {await tail?.value}
}
/// A hold on one set's engine. It never exposes the engine.
public struct DecoderLease:Sendable {public let key:String;let id:UUID}
public actor DecoderPool {
    private struct Entry {let load:Task<DecoderLane,Error>;var users:[UUID:Admission]}
    private var entries:[String:Entry]=[:]
    public let admission:ModelAdmission
    private let plans:[String:ChunkPlan]
    private let factory:@Sendable(String)throws->any SpeechEngine
    /// `plans` is each set's chunk plan, known before its engine loads: a run checks it before admission, and an
    /// engine that cuts chunks otherwise never loads.
    public init(admission:ModelAdmission=ModelAdmission(),plans:[String:ChunkPlan],factory:@escaping @Sendable(String)throws->any SpeechEngine) {
        self.admission=admission;self.plans=plans;self.factory=factory
    }
    /// The chunk plan of `key`'s engine, without loading it; nil for a set the pool has no engine for.
    public nonisolated func plan(_ key:String)->ChunkPlan? {plans[key]}
    /// A lease on `key`'s engine, loading it if no lease holds it: `unavailable` when its set is missing, `loadFailed`
    /// when it cannot be created, `LiveRuleError.config` for a set with no plan or an engine whose plan differs from it.
    /// A cancelled acquisition holds nothing once it throws.
    public func acquire(_ key:String,priority:TaskPriority,live:Bool=false) async throws->DecoderLease {
        guard let plan=plans[key] else {throw LiveRuleError.config}
        let permit=try await admission.acquire(.asr(key,live:live)),id=UUID()
        if entries[key]==nil {
            let factory=factory
            entries[key]=Entry(load:Task.detached(priority:priority){
                do {
                    let engine=try factory(key)
                    guard engine.chunkPlan==plan else {throw LiveRuleError.config}
                    return DecoderLane(engine)
                }
                catch SpeechError.modelMissing {throw ModelAvailabilityError.unavailable(key)}
                catch LiveRuleError.config {throw LiveRuleError.config}
                catch {throw ModelAvailabilityError.loadFailed(key)}
            },users:[:])
        }
        entries[key]!.users[id]=permit
        let load=entries[key]!.load
        do {_ = try await load.value;try Task.checkCancellation();return DecoderLease(key:key,id:id)}
        catch {await release(DecoderLease(key:key,id:id));throw error}
    }
    /// The words of one chunk, after every decode queued before it on this engine. An engine that gives no result is
    /// `loadFailed("decode-failed")`; a released lease is cancelled.
    public func decode(_ lease:DecoderLease,_ audio:[Float],at offset:Double,priority:TaskPriority) async throws->[TimedWord] {
        let lane=try await lane(lease)
        return try await lane.decode(audio,at:offset,priority:priority)
    }
    private func lane(_ lease:DecoderLease) async throws->DecoderLane {
        guard let entry=entries[lease.key],entry.users[lease.id] != nil else {throw CancellationError()}
        return try await entry.load.value
    }
    /// The first decode of a loaded engine, on its lane: an engine that gives no result is `loadFailed`.
    public func warm(_ key:String,minimum:Int) async throws {
        let lease=try await acquire(key,priority:.utility)
        do {_ = try await decode(lease,[Float](repeating:0.001,count:minimum),at:0,priority:.utility);await release(lease)}
        catch {await release(lease);throw ModelAvailabilityError.loadFailed(key)}
    }
    /// Lets the lease go once its engine's queued decodes finish; the last lease lets the engine go. A second release
    /// of the same lease does nothing.
    public func release(_ lease:DecoderLease) async {
        if let permit=await retire(lease) {await admission.release(permit)}
    }
    private func retire(_ lease:DecoderLease) async->Admission? {
        guard let loading=entries[lease.key]?.load else {return nil}
        if let lane=try? await loading.value {await lane.drain()}
        guard var entry=entries[lease.key],let permit=entry.users.removeValue(forKey:lease.id) else {return nil}
        if entry.users.isEmpty {entries[lease.key]=nil} else {entries[lease.key]=entry}
        return permit // All local references die before admission.release can grant the diarizer.
    }
    /// How many leases are held; tests check that a run leaves none.
    var leaseCount:Int {entries.values.reduce(0) {$0+$1.users.count}}
}
