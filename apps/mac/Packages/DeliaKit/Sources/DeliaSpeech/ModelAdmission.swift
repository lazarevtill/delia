import Foundation
public enum ModelUse:Sendable,Equatable {
    case asr(String,live:Bool),diarizer(String)
    var key:String {switch self {case .asr(let k,_),.diarizer(let k):return k}}
}
public struct Admission:Sendable {let id:UUID;let use:ModelUse}
public actor ModelAdmission {
    private struct Waiter {let id:UUID,use:ModelUse,continuation:CheckedContinuation<Admission,Error>}
    private var owners:[UUID:ModelUse]=[:],waiting:[Waiter]=[]
    private var recording=false
    public init() {}
    public func recordingChanged(_ value:Bool) {recording=value;pump()}
    public func acquire(_ use:ModelUse) async throws->Admission {
        try Task.checkCancellation();let id=UUID()
        let result=try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append(Waiter(id:id,use:use,continuation:continuation));pump()
            }
        } onCancel:{Task{await self.cancel(id)}}
        do {try Task.checkCancellation();return result} catch {release(result);throw error}
    }
    public func release(_ value:Admission) {owners[value.id]=nil;pump()}
    private func cancel(_ id:UUID) {
        if let i=waiting.firstIndex(where:{$0.id==id}) {waiting.remove(at:i).continuation.resume(throwing:CancellationError())}
    }
    private func allowed(_ use:ModelUse)->Bool {
        switch use {
        case .diarizer:return !recording && owners.isEmpty
        case .asr(let key,_):
            return owners.values.allSatisfy {if case .asr(let k,_)=$0 {return k==key};return false}
        }
    }
    private func pump() {
        // Recording blocks *all* optional diarizer first loads, including after a completed download.
        while let index=waiting.firstIndex(where:{allowed($0.use)}) {
            let next=waiting.remove(at:index);owners[next.id]=next.use
            next.continuation.resume(returning:Admission(id:next.id,use:next.use))
        }
    }
    public func occupancy()->[ModelUse] {Array(owners.values)}
    /// How many requests wait; tests poll it to know a request is queued.
    var waitingCount:Int {waiting.count}
}
public enum ModelAvailabilityError:Error,Equatable,Sendable {
    case unavailable(String),loadFailed(String)
    public var set:String {switch self {case .unavailable(let s),.loadFailed(let s):return s}}
}
