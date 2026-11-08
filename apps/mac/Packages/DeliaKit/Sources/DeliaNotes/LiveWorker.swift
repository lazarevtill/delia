// The live transcript's worker (docs/specs/recording.md R34): while a live view is visible, each source's closed windows
// are decoded once on the shared decoder lane and published as live lines. The timing is injected, so tests need no
// wall clock.
import Foundation
import DeliaCore
import DeliaSpeech

/// A source's newest samples, `start` being the first one's index on the recording's timeline.
public struct TranscriptionSlice:Sendable {public let start:Int,samples:[Float]
    public init(start:Int,samples:[Float]){self.start=start;self.samples=samples}}
public struct LiveClock:Sendable {
    public let now:@Sendable()->Double
    public let sleepUntil:@Sendable(Double)async throws->Void
    public init(now:@escaping @Sendable()->Double,sleepUntil:@escaping @Sendable(Double)async throws->Void){self.now=now;self.sleepUntil=sleepUntil}
    public static func continuous()->Self {
        let clock=ContinuousClock(),origin=ContinuousClock.now
        return Self(now:{let d=origin.duration(to:clock.now).components;return Double(d.seconds)+Double(d.attoseconds)/1e18},
            sleepUntil:{try await clock.sleep(until:origin.advanced(by:.seconds($0)))})
    }
}
/// What the worker reads and tells: `current` is false once the recording, its language or the view changed; `gap`
/// reports samples the buffer no longer held, `blank` a closed window that gave no words, `closed` each window as it
/// closes, before any decode of it.
public struct LiveInputs:Sendable {
    public let read:@Sendable(CaptureSource)async throws->TranscriptionSlice
    public let current:@Sendable()async->Bool
    public let publish:@Sendable(CaptureSource,[NoteLine])async throws->Void
    public let observed:@Sendable(CaptureSource,[LiveWord],Double)async->Void
    public let gap:@Sendable(CaptureSource,Int)async->Void
    public let blank:@Sendable(CaptureSource,Int)async->Void
    public let closed:@Sendable(CaptureSource,LiveDecision)async->Void
    public init(read:@escaping @Sendable(CaptureSource)async throws->TranscriptionSlice,
        current:@escaping @Sendable()async->Bool,publish:@escaping @Sendable(CaptureSource,[NoteLine])async throws->Void,
        gap:@escaping @Sendable(CaptureSource,Int)async->Void,observed:@escaping @Sendable(CaptureSource,[LiveWord],Double)async->Void = {_,_,_ in},
        blank:@escaping @Sendable(CaptureSource,Int)async->Void = {_,_ in},closed:@escaping @Sendable(CaptureSource,LiveDecision)async->Void = {_,_ in}) {
        self.read=read;self.current=current;self.publish=publish;self.gap=gap;self.observed=observed;self.blank=blank;self.closed=closed
    }
}
/// Each source's consumed position and live words, kept across Pause and Resume of one recording.
public actor LiveProgress {
    private var cursors:[CaptureSource:Int]=[:],text:[CaptureSource:LiveTranscript]=[:]
    public init() {}
    public func cursor(_ source:CaptureSource)->Int {cursors[source] ?? 0}
    public func snapshot(_ source:CaptureSource)->[LiveWord]{text[source]?.words ?? []}
    public func consumed(_ source:CaptureSource,_ end:Int){cursors[source]=max(cursors[source] ?? 0,end)}
    public func accept(_ words:[TimedWord],source:CaptureSource,window:LiveDecision,config:LiveParameters,
        transcript:TranscriptParameters)->[NoteLine] {
        var state=text[source] ?? LiveTranscript()
        let snapshot=state.accept(words,window:window);text[source]=state
        return liveLines(snapshot,source:source,parameters:transcript)
    }
}
/// Decodes each source's closed windows every `intervalMs` while `inputs.current` holds, holding one live lease on
/// `key`'s engine for the whole run and releasing it on every exit. Nothing is read or loaded while not current.
@concurrent public func runLive(pool:DecoderPool,key:String,sources:[CaptureSource],config:LiveParameters,
    transcript:TranscriptParameters,progress:LiveProgress,inputs:LiveInputs,clock:LiveClock = .continuous(),catchUp:Bool=false) async throws {
    try config.validate()
    try Task.checkCancellation();guard await inputs.current() else {return}
    let lease=try await pool.acquire(key,priority:.userInitiated,live:true)
    do {
        var deadline=clock.now(),catchUpSources=catchUp ? Set(sources):[]
        while !Task.isCancelled {
            guard await inputs.current() else {break}
            for source in sources {
                try Task.checkCancellation();let slice=try await inputs.read(source)
                // Capture keeps its own tail: one longer than these rules' keep would never close a window.
                guard slice.samples.count<=samples(config.keepSeconds) else {throw LiveRuleError.config}
                guard await inputs.current() else {throw CancellationError()}
                let old=await progress.cursor(source)
                let decision:LiveDecision?
                if catchUpSources.contains(source),!slice.samples.isEmpty {
                    // The latest bounded tail first, not a burst through all 30 seconds; the hidden history stays in the WAV.
                    let end=slice.start+slice.samples.count,from=max(old,slice.start,end-samples(config.maximumSeconds))
                    catchUpSources.remove(source)
                    if from<end {
                        let part=slice.samples[(from-slice.start)...]
                        decision=LiveDecision(start:from,end:end,silent:part.allSatisfy{abs($0)<config.quietPeak})
                    } else {decision=nil}
                } else {
                    if old<slice.start {await inputs.gap(source,slice.start-old);await progress.consumed(source,slice.start)}
                    decision=liveDecision(start:slice.start,audio:slice.samples,cursor:max(old,slice.start),config:config)
                }
                guard let window=decision else {continue}
                await inputs.closed(source,window)
                if !window.silent {
                    let from=window.start-slice.start,audio=Array(slice.samples[from..<(from+window.count)])
                    var words=try await pool.decode(lease,padded(audio,to:samples(config.minimumInputSeconds)),at:seconds(window.start),priority:.userInitiated)
                    try Task.checkCancellation();guard await inputs.current() else {throw CancellationError()}
                    // One recovery of this still-unpublished closed window, never a rolling re-decode. The added
                    // silence cannot publish past the cut: words starting after the window are dropped.
                    if words.isEmpty {
                        let recovery=padded(audio+[Float](repeating:0,count:samples(config.blankRecoverySeconds)),to:samples(config.minimumInputSeconds))
                        words=try await pool.decode(lease,recovery,at:seconds(window.start),priority:.userInitiated)
                        try Task.checkCancellation();guard await inputs.current() else {throw CancellationError()}
                        if words.isEmpty {await inputs.blank(source,window.count)}
                    }
                    if !words.isEmpty {
                        let lines=await progress.accept(words,source:source,window:window,config:config,transcript:transcript)
                        try await inputs.publish(source,lines)
                        await inputs.observed(source,await progress.snapshot(source),clock.now())
                    }
                }
                await progress.consumed(source,window.end)
            }
            deadline=max(deadline+Double(config.intervalMs)/1000,clock.now())
            try await clock.sleepUntil(deadline)
        }
        await pool.release(lease)
    } catch {await pool.release(lease);throw error}
}
