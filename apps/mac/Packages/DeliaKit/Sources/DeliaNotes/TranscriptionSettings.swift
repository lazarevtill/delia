// The Mac transcription settings, `shared/config/transcription-mac.json`, with the transcript, Auto and R33 settings of
// `shared/config/speech.json` and the model sets of `shared/config/models-mac.json` (docs/architecture/configuration.md):
// decoded from the bundled bytes and checked before any run is composed from them.
import Foundation
import DeliaCore
import DeliaSpeech

public struct TranscriptionSettings:Decodable,Sendable {
    /// The system measurements' settings; the live file replay reads the last three.
    public struct Measurement:Decodable,Sendable {
        public let captureSeconds:Int,scaleSeconds:Int,copyBytes:Int,liveShiftSeconds:Double,liveTailSeconds:Double,liveFeedMs:Int
    }
    public let measurement:Measurement
    public let variant:String,diarizerSet:String,fingerprint:String,activityReason:String
    public let live:LiveParameters,diarization:DiarizationParameters
    public let nemotron:NemotronSettings
    public let threads:Int,clusterDistance:Double
    public let diarizerAccepted:Bool
    private struct SpeechFields:Decodable {
        struct Auto:Decodable{let detectSeconds:Double,cyrillicShare:Double}
        struct Diarizer:Decodable{let callWords:Int,roomWords:Int}
        let transcript:TranscriptParameters,`auto`:Auto,diarizer:Diarizer
    }
    /// The parameters of every final run, with the generated names. Every duration must be finite and positive, every
    /// share within 0...1, every word count nonnegative, the chunk within Parakeet's window with its cut windows inside
    /// it, the diarizer's cut windows inside its part, and all named sets in the manifest; anything else, or a diarizer
    /// that has not passed its acceptance gates, is `LiveRuleError.config`.
    public func parameters(speechData:Data,manifestData:Data,me:String,person:@escaping @Sendable(Int)->String) throws->RunParameters {
        try live.validate()
        let d=diarization
        guard (1...Int(Int32.max)).contains(threads),clusterDistance.isFinite,clusterDistance>0,
            d.fragmentLongestLimitSeconds.isFinite,d.fragmentLongestLimitSeconds>=d.fragmentLongestSeconds,
            (0...1).contains(d.fragmentLongestShare),d.fragmentTotalSeconds>=d.minPrintSeconds,
            [d.partSeconds,d.minSeconds,d.minPrintSeconds,d.printMaxSeconds,d.fragmentLongestSeconds,d.fragmentTotalSeconds,d.quietWindowSeconds,d.cutSearchSeconds].allSatisfy({$0.isFinite && $0>0}),
            d.partSeconds<=1800,d.quietWindowSeconds<=d.partSeconds,d.cutSearchSeconds<=d.partSeconds,d.printMaxSeconds>=d.minPrintSeconds,(0...1).contains(d.fragmentShare),(-1...1).contains(d.linkSimilarity),(-1...1).contains(d.mergeSimilarity),
            d.segmentationBatch>0,d.embeddingBatch>0,d.segmentationStepRatio>0,d.segmentationStepRatio<=1,
            measurement.captureSeconds>=3600,measurement.scaleSeconds>=7200,measurement.copyBytes>0,
            measurement.liveShiftSeconds>0,measurement.liveShiftSeconds<=live.keepSeconds,measurement.liveTailSeconds>0,
            measurement.liveTailSeconds<=live.keepSeconds,(1...1000).contains(measurement.liveFeedMs),
            fingerprint.count==64,fingerprint.allSatisfy(\.isHexDigit),!activityReason.isEmpty else {throw LiveRuleError.config}
        let config=try SpeechConfig(json:speechData).withParakeet(version:variant),fields=try JSONDecoder().decode(SpeechFields.self,from:speechData)
        // Bounded before any conversion to samples: a finite but huge duration does not fit an Int.
        let maxChunk=config.engine(.parakeet).maxChunkSeconds
        guard maxChunk.isFinite,maxChunk>0,maxChunk*Double(sampleRate)<=Double(ParakeetEngine.maxSamples),
              [config.cut.quietWindowSeconds,config.cut.searchSeconds].allSatisfy({$0.isFinite && $0>0 && $0<=maxChunk}) else {throw LiveRuleError.config}
        let manifest=try ModelManifest(json:manifestData),t=fields.transcript,plan=config.chunkPlan(.parakeet)
        do { try nemotron.validate(manifest:manifest) } catch { throw LiveRuleError.config }
        guard let selected=config.parakeetVariant,variant=="ultra",
              [t.pauseSeconds,t.maxLineSeconds,t.assignWithinSeconds,t.echoMarginSeconds,t.echoMarginOneWordSeconds].allSatisfy({$0.isFinite && $0>0}),
              (0...1).contains(t.echoShare),
              fields.auto.detectSeconds.isFinite,fields.auto.detectSeconds>0,(0...1).contains(fields.auto.cyrillicShare),
              fields.diarizer.callWords>=0,fields.diarizer.roomWords>=0,
              !manifest.files(of:selected.set).isEmpty,!manifest.files(of:diarizerSet).isEmpty,
              diarizerAccepted else {throw LiveRuleError.config}
        return RunParameters(engineKey:selected.set,chunkPlan:plan,transcript:t,
            autoSeconds:fields.auto.detectSeconds,cyrillicShare:fields.auto.cyrillicShare,callWords:fields.diarizer.callWords,
            roomWords:fields.diarizer.roomWords,fingerprint:fingerprint,meName:me,activityReason:activityReason,personName:person,needsDiarization:true)
    }
}
