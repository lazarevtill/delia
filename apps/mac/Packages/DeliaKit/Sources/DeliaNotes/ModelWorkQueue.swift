// The Mac model setup work (docs/specs/setup.md R21, R22): one set at a time, the note's engine first, and a set
// ready only after its verified installation and a first load that succeeded.
import Foundation
import DeliaSpeech

public enum ModelState:Sendable,Equatable {case queued,downloading,loading,ready,failed(String)}
/// Installs then loads each requested set, one at a time. `changed` reports each state with the generation of the work
/// that reached it; a failure waits for the next `request`, the Retry click, and nothing retries by itself.
public actor ModelWorkQueue {
    public typealias Action = @Sendable(String)async throws->Void
    private var pending:[String]=[],ready:Set<String>=[],versions:[String:Int]=[:],active:(String,UUID,Task<Void,Never>)?
    private var preferred:String?
    private let download:Action,load:Action,cancelDownload:@Sendable(String)async->Void
    private let changed:@Sendable(String,Int,ModelState)async->Void
    public init(download:@escaping Action,load:@escaping Action,cancelDownload:@escaping @Sendable(String)async->Void,
        changed:@escaping @Sendable(String,Int,ModelState)async->Void) {
        self.download=download;self.load=load;self.cancelDownload=cancelDownload;self.changed=changed
    }
    public func request(_ set:String) {
        guard !ready.contains(set),active?.0 != set,!pending.contains(set) else {return}
        pending.append(set);startNext()
    }
    /// The note's engine goes first among the sets asked for: an optional transfer in progress stops, keeping its
    /// `.part` for a Range resume, and waits behind it. A set nobody asked for, as one whose steps were skipped or one
    /// that failed and waits for its Retry, is not fetched.
    public func prioritize(_ set:String) async {
        preferred=set
        if let current=active,current.0 != set,pending.contains(set) {current.2.cancel();await cancelDownload(current.0)}
        startNext()
    }
    /// Forgets that `set` is ready, after its files went missing or its load failed: only a new request, from a Retry,
    /// makes it ready again, under a higher generation, which is returned.
    @discardableResult public func invalidate(_ set:String)->Int {
        ready.remove(set);versions[set,default:0]+=1
        if active?.0==set {active?.2.cancel()}
        pending.removeAll{$0==set}
        return versions[set]!
    }
    private func startNext() {
        guard active==nil,!pending.isEmpty else {return}
        let index=preferred.flatMap{pending.firstIndex(of:$0)} ?? 0,set=pending.remove(at:index),ticket=UUID()
        versions[set,default:0]+=1;let generation=versions[set]!
        let task=Task(priority:.utility) {
            do {
                await changed(set,generation,.downloading);try await download(set);try Task.checkCancellation()
                await changed(set,generation,.loading);try await load(set);try Task.checkCancellation()
                await finished(set,ticket:ticket,generation:generation,result:.ready,preempted:false)
            } catch {
                let cancelled=Task.isCancelled || error is CancellationError
                await finished(set,ticket:ticket,generation:generation,result:.failed("model-load-or-download"),preempted:cancelled)
            }
        }
        active=(set,ticket,task)
    }
    private func finished(_ set:String,ticket:UUID,generation:Int,result:ModelState,preempted:Bool) async {
        guard active?.1==ticket else {return};active=nil
        guard versions[set]==generation else {startNext();return}
        if preempted {if !pending.contains(set) {pending.append(set)}}
        else {if result == .ready {ready.insert(set)};await changed(set,generation,result)}
        startNext()
    }
}
/// The only setup-load composition: ASR warm-up traverses DecoderPool's shared lane;
/// optional diarizer initialization requires the same coordinator as final diarization.
public struct ModelLoader:Sendable {
    public let pool:DecoderPool
    public let minimum:@Sendable(String)->Int
    public let isDiarizer:@Sendable(String)->Bool
    public let firstDiarizerLoad:@Sendable(String)async throws->Void
    public init(pool:DecoderPool,minimum:@escaping @Sendable(String)->Int,isDiarizer:@escaping @Sendable(String)->Bool,
        firstDiarizerLoad:@escaping @Sendable(String)async throws->Void) {
        self.pool=pool;self.minimum=minimum;self.isDiarizer=isDiarizer;self.firstDiarizerLoad=firstDiarizerLoad
    }
    public func load(_ set:String) async throws {
        if !isDiarizer(set) {try await pool.warm(set,minimum:minimum(set));return}
        let permit=try await pool.admission.acquire(.diarizer(set))
        do {try Task.checkCancellation();try await firstDiarizerLoad(set);try Task.checkCancellation();await pool.admission.release(permit)}
        catch {await pool.admission.release(permit);throw error}
    }
}
