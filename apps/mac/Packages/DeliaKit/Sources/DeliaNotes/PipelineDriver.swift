// The effects of DeliaCore's `Pipeline` carried out in order (docs/specs/recording.md R1 to R12): each effect's service
// runs, and its result goes back to the stage machine as the next event, so the order is the pure rules' order.
import Foundation
import DeliaCore
import DeliaStore
import DeliaSpeech

/// A step's failure with the note failure code it records: one of recording's error codes, never an error's text.
public struct RunnerFailure: Error,Sendable {public let code:String;public init(_ code:String){self.code=code}}
/// The error codes a failed note stores (docs/specs/recording.md, note's `error`): a `RunnerFailure` with another code,
/// `delete-failed` included, records its step's code instead.
let failureCodes:Set<String>=["audio-missing","audio-unreadable","model-missing","decode-failed","diarize-failed","save-failed"]
public struct PipelineServices: Sendable {
    public var markProcessing:@Sendable()async throws->Void
    public var prepare:@Sendable()async throws->([[Bool]],Bool)
    public var decode:@Sendable(Int,Int)async throws->Void
    public var diarize:@Sendable()async throws->Void
    public var save:@Sendable()async throws->Void
    public var sweep:@Sendable()async throws->Void
    public var fail:@Sendable(String)async throws->Void
    public init(markProcessing:@escaping @Sendable()async throws->Void,prepare:@escaping @Sendable()async throws->([[Bool]],Bool),
                decode:@escaping @Sendable(Int,Int)async throws->Void,diarize:@escaping @Sendable()async throws->Void,
                save:@escaping @Sendable()async throws->Void,sweep:@escaping @Sendable()async throws->Void,
                fail:@escaping @Sendable(String)async throws->Void) {
        self.markProcessing=markProcessing;self.prepare=prepare;self.decode=decode;self.diarize=diarize
        self.save=save;self.sweep=sweep;self.fail=fail
    }
}
/// Runs a note's effects from `status` until the stage machine emits none. A step that fails records its code through
/// `fail` and nothing after it runs (R6). Cancellation, a stale run, a model that is not available and a configuration
/// error are thrown without recording anything, so the note keeps its status and audio. Returns `delete-failed` when
/// the sweep after the ready save failed, which leaves the note ready (R8), else nil.
@discardableResult @concurrent public func drivePipeline(status:NoteStatus,services s:PipelineServices) async throws->String? {
    var pipeline=Pipeline(status:status)
    var pending=pipeline.handle(status == .failed ? .retry : .stop)
    while !pending.isEmpty {
        try Task.checkCancellation()
        let effect=pending.removeFirst()
        do {
            let next:PipelineEvent?
            switch effect {
            case .markProcessing:try await s.markProcessing();next=nil
            case .prepareAudio:let (flags,diarize)=try await s.prepare();next = .audioPrepared(flags,diarize:diarize)
            case .decode(let source,let chunk):try await s.decode(source,chunk);next = .chunkDone(source,chunk)
            case .diarize:try await s.diarize();next = .diarized
            case .saveReady:try await s.save();next = .saved
            case .deleteAudio:try await s.sweep();next = .audioDeleted
            case .markFailed(let code,_):try await s.fail(code);return nil
            }
            if let next {pending+=pipeline.handle(next)}
        } catch is CancellationError {throw CancellationError()}
        catch let error as ModelAvailabilityError {throw error}
        catch RunStoreError.stale {throw RunStoreError.stale}
        catch LiveRuleError.config {throw LiveRuleError.config}
        catch {
            if case .markFailed=effect {throw error}
            let code=(error as? RunnerFailure).map(\.code).flatMap{failureCodes.contains($0) ? $0:nil} ?? {
                switch effect {
                case .markProcessing,.saveReady,.markFailed:return "save-failed"
                case .prepareAudio:return "audio-unreadable"
                case .decode:return "decode-failed"
                case .diarize:return "diarize-failed"
                case .deleteAudio:return "delete-failed"
                }
            }()
            // The failure replaces every queued effect, such as prepare after a failed markProcessing.
            pending=pipeline.handle(.stepFailed(code,""))
        }
    }
    return pipeline.sweepFailure
}
public struct ActivityHooks: Sendable {
    public let begin:@Sendable()->UUID
    public let end:@Sendable(UUID)->Void
    public init(begin:@escaping @Sendable()->UUID,end:@escaping @Sendable(UUID)->Void) {self.begin=begin;self.end=end}
}
/// `operation` between one `begin` and one `end`, whichever way it exits. Tests count them; production uses
/// `withSystemProcessingActivity`.
@concurrent public func withProcessingActivity<T:Sendable>(_ hooks:ActivityHooks,
    operation:@Sendable()async throws->T) async rethrows -> T {
    let token=hooks.begin();defer{hooks.end(token)}
    return try await operation()
}
/// `operation` inside a `ProcessInfo` activity that keeps the work going but lets the Mac sleep when idle, ended
/// whichever way it exits. `reason` is a fixed text, never a title or a path.
@concurrent public func withSystemProcessingActivity<T:Sendable>(reason:String,
    operation:@Sendable()async throws->T) async rethrows -> T {
    let token=ProcessInfo.processInfo.beginActivity(options:.userInitiatedAllowingIdleSystemSleep,reason:reason)
    defer{ProcessInfo.processInfo.endActivity(token)}
    return try await operation()
}
