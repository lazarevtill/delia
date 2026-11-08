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
    /// Each note's latest run started in this session.
    private var started:[String:RunToken]=[:]
    public init() {}
    public func expect(_ token:RunToken){expected=token;value=nil}
    /// Remembers a run that started, and expects it at once when its note is selected.
    public func runStarted(_ token:RunToken,selected:Bool){started[token.id]=token;if selected {expect(token)}}
    /// Expects the selected note's run: the latest one started in this session, never an older one a snapshot read
    /// before a restart names, else the snapshot's.
    public func select(_ id:String,snapshot:RunToken?){if let token=started[id] ?? snapshot {expect(token)}}
    public func receive(_ event:RunProgress) {
        guard expected==event.token,event.sequence>(value?.sequence ?? 0),event.completed>=0,event.total>=event.completed else {return}
        value=event
    }
}
