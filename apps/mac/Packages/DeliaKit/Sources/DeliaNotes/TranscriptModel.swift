// The selected note's transcript as the window shows it (docs/specs/recording.md R34, R35): live lines replace their
// source's live lines, the final transcript replaces them all, and each update carries the selection's epoch and a
// sequence, so an update for another note, selection or an older sequence changes nothing.
import Foundation
import Observation
import DeliaCore

public struct TranscriptStamp:Sendable,Equatable {
    public let noteID:String,epoch:UUID,sequence:Int
    public init(noteID:String,epoch:UUID,sequence:Int){self.noteID=noteID;self.epoch=epoch;self.sequence=sequence}
}
public enum TranscriptDelta:Sendable {case append([NoteLine],[NoteSpeaker]),live(CaptureSource,[NoteLine],[NoteSpeaker]),replace(BuiltTranscript)}

/// The rows for one layout of the selected transcript (fillers R2, note R20, R28). Edits take the saved
/// line. Paragraphs, highlights and find take the words the reader sees.
public final class TranscriptDisplay: Sendable {
    public let lines: [NoteLine]
    public let ids: [String]
    public let words: [String]
    public let starts: [LineStart]
    fileprivate let fillers: [String]?
    fileprivate let paragraphChars: Int

    fileprivate func uses(_ list: [String]?) -> Bool {
        guard let fillers, let list else { return fillers == nil && list == nil }
        return fillers.elementsEqual(list) { $0.utf8.elementsEqual($1.utf8) }
    }

    fileprivate init(_ original: [NoteLine], fillers: [String]?, paragraphChars: Int, previous: TranscriptDisplay?) {
        self.fillers = fillers
        self.paragraphChars = paragraphChars
        let shown: [NoteLine]
        if let fillers {
            let prior = previous?.uses(fillers) == true ? previous : nil
            var kept: [NoteLine] = [], cleaned: [NoteLine] = []
            kept.reserveCapacity(original.count)
            cleaned.reserveCapacity(original.count)
            for line in original {
                var visible = line
                // Live windows mostly extend the tail. Match the next visible row, so a hidden
                // filler in the middle does not invalidate the rest. Only the text is reusable.
                let index = kept.count
                if let prior, index < prior.lines.count, prior.lines[index].text.utf8.elementsEqual(line.text.utf8) {
                    visible.text = prior.words[index]
                } else {
                    visible.text = withoutFillers(line.text, fillers: fillers)
                }
                if visible.text.isEmpty { continue }
                kept.append(line)
                cleaned.append(visible)
            }
            lines = kept
            shown = cleaned
        } else {
            lines = original
            shown = original
        }
        ids = lines.map(\.id)
        words = shown.map(\.text)
        starts = lineStarts(shown, paragraphChars: paragraphChars)
    }
}

@MainActor @Observable public final class TranscriptModel {
    public private(set) var noteID:String?
    public private(set) var epoch=UUID()
    public private(set) var lines:[NoteLine]=[] {
        didSet { displayRows = nil; previousLiveRows = nil; onlyLive = false; playback = nil }
    }
    @ObservationIgnored private var playback: PlaybackTimeline?
    /// Playback R2: prepare only when the selected note plays. Replacement and edits invalidate the times.
    public func heard(in note: String, at ms: Int64) -> String? {
        guard note == noteID else { return nil }
        if playback == nil { playback = PlaybackTimeline(lines) }
        return playback?.line(at: ms)
    }
    // True only after we have checked every row in this array. Any replacement resets it.
    @ObservationIgnored private var onlyLive = false
    @ObservationIgnored private var displayRows: TranscriptDisplay?
    @ObservationIgnored private var previousLiveRows: TranscriptDisplay?
    /// Playhead, scrolling and pointer changes reuse the same rows. Read lines even on a hit so the view
    /// keeps observing edits, live lines, a final transcript and a change of selection.
    public func display(fillers: [String]?, paragraphChars: Int) -> TranscriptDisplay {
        let original = lines
        if let displayRows, displayRows.uses(fillers), displayRows.paragraphChars == paragraphChars { return displayRows }
        let rows = TranscriptDisplay(original, fillers: fillers, paragraphChars: paragraphChars, previous: previousLiveRows)
        previousLiveRows = nil
        displayRows = rows
        return rows
    }
    public private(set) var speakers:[NoteSpeaker]=[]
    public private(set) var follow:FollowAction = .none
    public private(set) var followRevision=0
    public private(set) var transcriptionPending=false
    public private(set) var failureCode:String?
    private var sequence=0
    @ObservationIgnored private var issued=0
    public init() {}
    /// Shows `note` and starts a new epoch, which every later update must carry.
    @discardableResult public func select(_ note:StoredNote)->UUID {
        noteID=note.header.id;epoch=UUID();sequence=0;issued=0;lines=note.body.lines;speakers=note.body.speakers
        follow = .none;transcriptionPending=false;failureCode=note.body.error?.code;return epoch
    }
    public func expect(epoch:UUID,noteID:String) {
        guard self.noteID==noteID else {return}
        self.epoch=epoch;sequence=0;issued=0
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
            let prefix="live-"+source.rawValue+"-"
            guard incoming.allSatisfy({$0.id.hasPrefix(prefix)}),Set(incoming.map(\.id)).count==incoming.count else{return}
            lines=(lines.filter{!$0.id.hasPrefix(prefix)}+incoming).sorted{a,b in a.startMs==b.startMs ? a.id<b.id:a.startMs<b.startMs}
            speakers=people
        case .replace(let transcript):lines=transcript.lines;speakers=transcript.speakers;transcriptionPending=false;failureCode=nil
        }
        sequence=stamp.sequence;follow=followAction(wasAtBottom:wasAtBottom,anchor:anchor,lines:lines);followRevision+=1
    }
    /// The stamp of work about to start for `noteID`, taken before it starts: this selection's epoch and the next
    /// `count` sequences, so its result changes nothing once the note is selected again or later work was shown. Nil
    /// while another note is selected.
    public func stamp(_ noteID:String,count:Int=1)->TranscriptStamp? {
        guard self.noteID==noteID,count>0 else {return nil}
        issued=max(issued,sequence)+1;defer{issued+=count-1}
        return TranscriptStamp(noteID:noteID,epoch:epoch,sequence:issued)
    }
    /// A saved note as the updates of one `stamp(_:count:3)`: a ready note's final transcript, else each source's live
    /// lines and the failure code. `wasAtBottom` and `anchor` are the reader's place just before.
    /// False when the stamp is not this selection's or is older than an update already shown: nothing changes then.
    @discardableResult public func apply(_ note:StoredNote,stamp:TranscriptStamp,wasAtBottom:Bool,anchor:ViewportAnchor?)->Bool {
        func next(_ n:Int)->TranscriptStamp {TranscriptStamp(noteID:stamp.noteID,epoch:stamp.epoch,sequence:stamp.sequence+n)}
        guard note.header.id==stamp.noteID,valid(stamp) else {return false}
        if note.header.status == .ready {
            apply(.replace(BuiltTranscript(speakers:note.body.speakers,lines:note.body.lines)),stamp:stamp,wasAtBottom:wasAtBottom,anchor:anchor);return true
        }
        // replaceLive has already interleaved both sources. Share its array and follow
        // once, preserving the revision and sequence advances of the individual deltas.
        if canUseSnapshot(note.body.lines) {
            // Equal Swift strings may have different code units. Preserve the saved
            // wording, including the original spelling of each accent.
            if lines != note.body.lines || !lines.elementsEqual(note.body.lines, by: { $0.text.utf8.elementsEqual($1.text.utf8) }) {
                // Both sources may publish before the view next asks for the rows.
                let previous = displayRows ?? previousLiveRows
                lines = note.body.lines
                if previous?.fillers != nil { previousLiveRows = previous }
            }
            onlyLive = true
            speakers = note.body.speakers
            follow = followAction(wasAtBottom: wasAtBottom, anchor: anchor, lines: lines)
            followRevision += CaptureSource.allCases.count
        } else {
            for (n, source) in CaptureSource.allCases.enumerated() {
                let prefix = Self.livePrefixes[n]
                apply(.live(source, note.body.lines.filter { $0.id.hasPrefix(prefix) }, note.body.speakers),
                      stamp: next(n), wasAtBottom: wasAtBottom, anchor: anchor)
            }
        }
        failure(note.body.error?.code,stamp:next(CaptureSource.allCases.count))
        return true
    }
    private static let livePrefixes = CaptureSource.allCases.map { "live-" + $0.rawValue + "-" }
    /// A non-live row already displayed must survive. Unsorted lines, duplicate ids or
    /// other sources still need the per-source checks and ordering of a live delta.
    private func canUseSnapshot(_ incoming: [NoteLine]) -> Bool {
        func live(_ id: String) -> Bool { Self.livePrefixes.contains { id.hasPrefix($0) } }
        guard onlyLive || lines.allSatisfy({ live($0.id) }) else { return false }
        var ids = Set<String>(minimumCapacity: incoming.count)
        for i in incoming.indices {
            let line = incoming[i]
            guard live(line.id), ids.insert(line.id).inserted else { return false }
            if i > 0 {
                let start = incoming[i - 1].startMs
                if line.startMs < start || (line.startMs == start && line.id < incoming[i - 1].id) { return false }
            }
        }
        return true
    }
    /// The user's own change to the shown ready note, a speaker's name or a line's words (docs/specs/note.md R19, R20),
    /// with the stamp taken before its save: shown in place, with no follow action and no restore, so the reader stays
    /// where they are and only the changed row lays out again.
    public func edited(_ note:StoredNote,stamp:TranscriptStamp) {
        guard note.header.id==stamp.noteID,valid(stamp) else {return}
        sequence=stamp.sequence
        if lines != note.body.lines {lines=note.body.lines}
        if speakers != note.body.speakers {speakers=note.body.speakers}
    }
    private func valid(_ stamp:TranscriptStamp)->Bool {noteID==stamp.noteID && epoch==stamp.epoch && stamp.sequence>sequence}
}
