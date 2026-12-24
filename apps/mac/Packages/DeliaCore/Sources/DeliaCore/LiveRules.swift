// The live transcript's pure rules (docs/specs/recording.md R34, R35): where a closed live window ends, the words each
// window adds once, their live lines and where the view follows. The worker that decodes the windows is in DeliaNotes.
import Foundation

/// The `live` object of `shared/config/transcription-mac.json`.
public struct LiveParameters: Codable, Sendable {
    public let intervalMs: Int
    public let maximumSeconds: Double, minimumWindowSeconds: Double, maximumLatencySeconds: Double, pauseSeconds: Double
    public let minimumProgressSeconds: Double, cutSearchSeconds: Double, cutWindowSeconds: Double
    public let quietPeak: Float, minimumInputSeconds: Double, keepSeconds: Double, blankRecoverySeconds: Double
    public init(intervalMs:Int,maximumSeconds:Double,minimumWindowSeconds:Double,maximumLatencySeconds:Double,pauseSeconds:Double,
        minimumProgressSeconds:Double,cutSearchSeconds:Double,cutWindowSeconds:Double,quietPeak:Float,
        minimumInputSeconds:Double,keepSeconds:Double,blankRecoverySeconds:Double) {
        self.intervalMs=intervalMs;self.maximumSeconds=maximumSeconds;self.minimumWindowSeconds=minimumWindowSeconds;self.maximumLatencySeconds=maximumLatencySeconds;self.pauseSeconds=pauseSeconds
        self.minimumProgressSeconds=minimumProgressSeconds
        self.cutSearchSeconds=cutSearchSeconds;self.cutWindowSeconds=cutWindowSeconds;self.quietPeak=quietPeak
        self.minimumInputSeconds=minimumInputSeconds;self.keepSeconds=keepSeconds;self.blankRecoverySeconds=blankRecoverySeconds
    }
    /// The bounds the live latency and blank-recovery measurements were taken within; anything else is a config error.
    public func validate() throws {
        let values=[maximumSeconds,minimumWindowSeconds,maximumLatencySeconds,pauseSeconds,minimumProgressSeconds,cutSearchSeconds,
                    cutWindowSeconds,minimumInputSeconds,keepSeconds,blankRecoverySeconds]
        guard values.allSatisfy({$0.isFinite && $0>0}),intervalMs==250,
              (0.3...0.5).contains(pauseSeconds),(4...6).contains(maximumSeconds),minimumWindowSeconds>=4,minimumWindowSeconds<=maximumSeconds,maximumLatencySeconds==6,
              minimumProgressSeconds>=0.25,minimumProgressSeconds<=pauseSeconds,minimumInputSeconds==0.3,
              cutSearchSeconds<=0.25,cutWindowSeconds<=cutSearchSeconds,keepSeconds==30,
              blankRecoverySeconds==0.3,quietPeak.isFinite,quietPeak>0 else {throw LiveRuleError.config}
    }
}
/// A configuration outside its rules: the transcription settings are not composed and no run starts.
public enum LiveRuleError:Error {case config}
/// One closed live window, `start..<end` in samples on the recording's timeline; `silent` when every sample is under
/// the quiet peak, so it is consumed without a decode.
public struct LiveDecision:Sendable,Equatable {
    public let start:Int,end:Int,silent:Bool
    public init(start:Int,end:Int,silent:Bool){self.start=start;self.end=end;self.silent=silent}
    public var count:Int {end-start}
}
/// The next window of `audio`, which starts at sample `start`, from the first unconsumed sample `cursor`: closed by the
/// first pause after `minimumWindowSeconds`, else cut near the quietest point once `maximumSeconds` have arrived, else
/// nil. `flush` closes whatever is left. Windows are disjoint; a tick alone never requests inference.
public func liveDecision(start:Int,audio:[Float],cursor:Int,config:LiveParameters,flush:Bool=false)->LiveDecision? {
    let available=start+audio.count,from=max(cursor,start),progress=samples(config.minimumProgressSeconds)
    guard start>=0,from>=start,available>from,!audio.isEmpty,audio.count<=samples(config.keepSeconds),
          flush || available-from>=progress else {return nil}
    let limit=min(available,from+samples(config.maximumSeconds)),tail=samples(config.pauseSeconds)
    // The first completed pause in unconsumed input, even if decoding the other source delayed this tick.
    var quiet=0,pauseEnd:Int?
    for i in from..<limit {
        quiet = abs(audio[i-start])<config.quietPeak ? quiet+1:0
        if quiet>=tail && i+1-from>=samples(config.minimumWindowSeconds) {pauseEnd=i+1;break}
    }
    guard flush || pauseEnd != nil || limit-from>=samples(config.maximumSeconds) else {return nil}
    var cut=pauseEnd ?? limit
    if pauseEnd==nil && cut-from>=samples(config.maximumSeconds) {
        let lo=max(from+progress,cut-samples(config.cutSearchSeconds))
        let suffix=Array(audio[(lo-start)..<(cut-start)])
        if suffix.count>=samples(config.cutWindowSeconds) {
            cut=max(from+progress,lo+quietest(suffix,window:samples(config.cutWindowSeconds),search:suffix.count))
        }
    }
    let part=audio[(from-start)..<(cut-start)]
    return LiveDecision(start:from,end:cut,silent:part.allSatisfy{abs($0)<config.quietPeak})
}
/// A live word with its id, which is never reused, and whether it starts a line.
public struct LiveWord:Sendable,Equatable {
    public let id:Int
    public let word:TimedWord
    public let lineStart:Bool
    public init(id:Int,word:TimedWord,lineStart:Bool=false){self.id=id;self.word=word;self.lineStart=lineStart}
}
/// One source's live words. A closed window's words append once; there is no mutable hypothesis tail.
public struct LiveTranscript:Sendable {
    public private(set) var words:[LiveWord]=[]
    private var nextID=0
    private var acceptedEnd=0
    public init() {}
    /// Adds the words of `window` that start inside it and after every word accepted before, their ends clipped to it,
    /// once; an earlier or repeated window changes nothing. The first of them starts a line.
    public mutating func accept(_ incoming:[TimedWord],window:LiveDecision)->[LiveWord] {
        guard window.end>acceptedEnd else {return words}
        // A window decoded again after its publication failed overlaps the accepted end: only its later words are new.
        let from=max(window.start,acceptedEnd);acceptedEnd=window.end
        var first=true
        for word in incoming where word.start>=seconds(from) && word.start<seconds(window.end) {
            let clipped=TimedWord(text:word.text,start:word.start,end:min(word.end,seconds(window.end)))
            words.append(LiveWord(id:nextID,word:clipped,lineStart:first));nextID+=1;first=false
        }
        return words
    }
}
/// R34: one source's live words as lines, Me for the microphone and Others for the computer's sound, each with the id
/// `live-<source>-<id of its first word>`. A word joins the line before it as R18 joins them, unless it starts a line.
public func liveLines(_ words:[LiveWord],source:CaptureSource,parameters p:TranscriptParameters)->[NoteLine] {
    var lines:[NoteLine]=[]
    for item in words {
        let w=item.word,start=Int64((w.start*1000).rounded()),end=Int64((w.end*1000).rounded())
        if !item.lineStart,let last=lines.last,Double(start-last.endMs)/1000<p.pauseSeconds,Double(end-last.startMs)/1000<p.maxLineSeconds {
            lines[lines.count-1].endMs=end;pushWord(&lines[lines.count-1].text,w.text)
        } else {
            lines.append(NoteLine(id:"live-"+source.rawValue+"-"+String(item.id),speaker:source == .microphone ? "me":"others",startMs:start,endMs:end,text:w.text))
        }
    }
    return lines
}
/// Where the viewer was reading: the time of the line at the top and its offset.
public struct ViewportAnchor:Sendable,Equatable {
    public let timeMs:Int64,offset:Double
    public init(timeMs:Int64,offset:Double){self.timeMs=timeMs;self.offset=offset}
}
public enum FollowAction:Sendable,Equatable {case none,bottom,anchor(lineID:String,offset:Double)}
/// R35: after the lines change, follow the bottom only when the viewer was at the bottom; otherwise keep the line that
/// holds the anchor's time, so a final transcript with new ids keeps the place by time.
public func followAction(wasAtBottom:Bool,anchor:ViewportAnchor?,lines:[NoteLine])->FollowAction {
    if wasAtBottom {return .bottom}
    guard let anchor,!lines.isEmpty else {return .none}
    let line=lines.last(where:{$0.startMs<=anchor.timeMs}) ?? lines[0]
    return .anchor(lineID:line.id,offset:anchor.offset)
}
