// The note's processing stages after Stop (docs/specs/recording.md R1 to R12): a stage and an event give the next
// stage and the effects the runner carries out, then reports back as the next event. No I/O here.

public enum PipelineStage: Equatable, Sendable {
    case recording, preparing, transcribing(Int, Int), diarizing, saving, deletingAudio, done, failed
}
public enum PipelineEvent: Equatable, Sendable {
    case stop, retry, audioPrepared([[Bool]], diarize: Bool), chunkDone(Int, Int)
    case diarized, saved, audioDeleted, stepFailed(String, String)
}
public enum PipelineEffect: Equatable, Sendable {
    case markProcessing, prepareAudio, decode(Int, Int), diarize, saveReady, deleteAudio
    case markFailed(String, String)
}
public struct Pipeline: Sendable {
    public private(set) var stage: PipelineStage
    /// `delete-failed` when the retention sweep after the ready save failed: nonfatal, the note stays ready and the
    /// stage done with no effect (R8). Nil after a successful sweep and before one.
    public private(set) var sweepFailure: String?
    private var flags: [[Bool]] = []
    private var needsDiarization = false
    public init(status: NoteStatus) {
        switch status {
        case .recording, .processing: stage = .recording
        case .ready: stage = .done
        case .failed: stage = .failed
        }
    }
    public mutating func handle(_ event: PipelineEvent) -> [PipelineEffect] {
        switch (stage, event) {
        case (.recording, .stop), (.failed, .retry):
            stage = .preparing; return [.markProcessing, .prepareAudio]
        case (.preparing, .audioPrepared(let flags, let diarize)):
            guard !flags.isEmpty else { stage = .failed; return [.markFailed("audio-missing", "")] }
            self.flags = flags; needsDiarization = diarize; return next(after: nil)
        case (.transcribing(let source, let chunk), .chunkDone(let s, let c)) where source == s && chunk == c:
            return next(after: (s,c))
        case (.diarizing, .diarized): stage = .saving; return [.saveReady]
        case (.saving, .saved): stage = .deletingAudio; return [.deleteAudio]
        case (.deletingAudio, .audioDeleted): stage = .done; return []
        case (.deletingAudio, .stepFailed): stage = .done; sweepFailure = "delete-failed"; return []
        case (.preparing, .stepFailed(let code, let detail)), (.transcribing, .stepFailed(let code, let detail)),
             (.diarizing, .stepFailed(let code, let detail)), (.saving, .stepFailed(let code, let detail)):
            stage = .failed; return [.markFailed(code, detail)]
        default: return []
        }
    }
    private mutating func next(after: (Int,Int)?) -> [PipelineEffect] {
        for s in flags.indices {
            for c in flags[s].indices where !flags[s][c] && (after == nil || (s,c) > after!) {
                stage = .transcribing(s,c); return [.decode(s,c)]
            }
        }
        stage = needsDiarization ? .diarizing : .saving
        return [needsDiarization ? .diarize : .saveReady]
    }
}
