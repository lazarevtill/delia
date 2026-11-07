// The selected note's transcript as the window shows it (docs/specs/recording.md R34, R35): live lines replace their
// source's live lines, the final transcript replaces them all, and each update carries the selection's epoch and a
// sequence, so an update for another note, selection or an older sequence, or live lines after the final transcript,
// change nothing.
import Foundation
import Observation
import DeliaCore

public struct TranscriptStamp:Sendable,Equatable {
    public let noteID:String,epoch:UUID,sequence:Int
    public init(noteID:String,epoch:UUID,sequence:Int){self.noteID=noteID;self.epoch=epoch;self.sequence=sequence}
}
public enum TranscriptDelta:Sendable {case append([NoteLine],[NoteSpeaker]),live(CaptureSource,[NoteLine],[NoteSpeaker]),replace(BuiltTranscript)}
@MainActor @Observable public final class TranscriptModel {
    public private(set) var noteID:String?
    public private(set) var epoch=UUID()
    public private(set) var lines:[NoteLine]=[]
    public private(set) var speakers:[NoteSpeaker]=[]
    public private(set) var follow:FollowAction = .none
    public private(set) var followRevision=0
    public private(set) var transcriptionPending=false
    public private(set) var failureCode:String?
    private var sequence=0
    /// The final transcript is shown: a ready note, or one replaced since it was selected; live lines no longer apply.
    private var final=false
    public init() {}
    /// Shows `note` and starts a new epoch, which every later update must carry.
    @discardableResult public func select(_ note:StoredNote)->UUID {
        noteID=note.header.id;epoch=UUID();sequence=0;lines=note.body.lines;speakers=note.body.speakers;final=note.header.status == .ready
        follow = .none;transcriptionPending=false;failureCode=note.body.error?.code;return epoch
    }
    public func expect(epoch:UUID,noteID:String) {
        guard self.noteID==noteID else {return}
        self.epoch=epoch;sequence=0
    }
    public func pending(_ value:Bool,stamp:TranscriptStamp) {
        guard valid(stamp) else {return};sequence=stamp.sequence;transcriptionPending=value
    }
    public func failure(_ code:String?,stamp:TranscriptStamp) {
        guard valid(stamp) else {return};sequence=stamp.sequence;failureCode=code
    }
    public func apply(_ delta:TranscriptDelta,stamp:TranscriptStamp,wasAtBottom:Bool,anchor:ViewportAnchor?) {
        guard valid(stamp) else {return}
        switch delta {
        case .append(let incoming,let people):
            let existing=Set(lines.map(\.id))
            guard Set(incoming.map(\.id)).count==incoming.count,!incoming.contains(where:{existing.contains($0.id)}) else {return}
            lines=(lines+incoming).enumerated().sorted{a,b in
                a.element.startMs==b.element.startMs ? a.offset<b.offset : a.element.startMs<b.element.startMs
            }.map(\.element);speakers=people
        case .live(let source,let incoming,let people):
            guard !final else {return}
            let prefix="live-"+source.rawValue+"-"
            guard incoming.allSatisfy({$0.id.hasPrefix(prefix)}),Set(incoming.map(\.id)).count==incoming.count else{return}
            lines=(lines.filter{!$0.id.hasPrefix(prefix)}+incoming).sorted{a,b in a.startMs==b.startMs ? a.id<b.id:a.startMs<b.startMs}
            speakers=people
        case .replace(let transcript):lines=transcript.lines;speakers=transcript.speakers;transcriptionPending=false;failureCode=nil;final=true
        }
        sequence=stamp.sequence;follow=followAction(wasAtBottom:wasAtBottom,anchor:anchor,lines:lines);followRevision+=1
    }
    private func valid(_ stamp:TranscriptStamp)->Bool {noteID==stamp.noteID && epoch==stamp.epoch && stamp.sequence>sequence}
}
