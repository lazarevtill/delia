// A run's progress as the note shows it (docs/specs/recording.md R1 to R12): each event carries its run's token and a
// sequence taken before the work it reports, so a late or stale event never replaces a newer one.
import Foundation
import Observation
import DeliaCore
import DeliaStore

public struct RunProgress:Sendable,Equatable {
    public let token:RunToken,sequence:Int,stage:PipelineStage,completed:Int,total:Int
    public init(token:RunToken,sequence:Int,stage:PipelineStage,completed:Int,total:Int) {
        self.token=token;self.sequence=sequence;self.stage=stage;self.completed=completed;self.total=total
    }
}
/// The selected note's progress: only the expected run's events, each newer than the last.
@MainActor @Observable public final class ProgressModel {
    public private(set) var value:RunProgress?
    private var expected:RunToken?
    public init() {}
    public func expect(_ token:RunToken){expected=token;value=nil}
    public func clear(){expected=nil;value=nil}
    public func receive(_ event:RunProgress) {
        guard expected==event.token,event.sequence>(value?.sequence ?? 0),event.completed>=0,event.total>=event.completed else {return}
        value=event
    }
}
