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
    /// The runner's last report, of whichever note, for the list and the sidebar (note R24); `value` stays the selected note's.
    public private(set) var last:RunProgress?
    private var expected:RunToken?
    /// Each note's latest run started in this session, and that run's latest event, so a selection restores it.
    private var started:[String:RunToken]=[:]
    private var latest:[String:RunProgress]=[:]
    public init() {}
    public func expect(_ token:RunToken){expected=token;value=nil}
    public func clear(){expected=nil;value=nil}
    /// Remembers a run that started, dropping its note's earlier progress, and expects it at once when its note is selected.
    public func runStarted(_ token:RunToken,selected:Bool){started[token.id]=token;latest[token.id]=nil;last=nil;if selected {expect(token)}}
    /// Expects the selected note's run: the latest one started in this session, never an older one a snapshot read
    /// before a restart names, else the snapshot's, and shows that run's latest event at once. A note with neither shows none.
    public func select(_ id:String,snapshot:RunToken?){
        guard let token=started[id] ?? snapshot else {clear();return}
        expect(token);if let last=latest[id] {receive(last)}
    }
    public func receive(_ event:RunProgress) {
        guard event.completed>=0,event.total>=event.completed else {return}
        if started[event.token.id]==event.token,event.sequence>(latest[event.token.id]?.sequence ?? 0) {latest[event.token.id]=event;last=event}
        guard expected==event.token,event.sequence>(value?.sequence ?? 0) else {return}
        value=event
    }
}
