import Foundation
import CoreML
import CryptoKit
import FluidAudio
import DeliaCore
public struct DiarizationParameters: Decodable, Sendable {
    public let partSeconds: Double, minSeconds: Double, minPrintSeconds: Double, printMaxSeconds: Double
    public let fragmentLongestSeconds: Double, fragmentTotalSeconds: Double, fragmentShare: Double, linkSimilarity: Double
    public let segmentationBatch: Int, embeddingBatch: Int
    public let clusteringThreshold: Double, warmStartFa: Double, warmStartFb: Double
    public let embeddingMinimum: Double, segmentationStepRatio:Double, reembedZeroVotes: Bool
    public let quietWindowSeconds: Double, cutSearchSeconds: Double
}
public func embeddingFingerprint(rows: [(path:String,sha256:String)], pipelineVersion: String) -> String {
    let canonical=pipelineVersion+"\n"+rows.sorted{$0.path<$1.path}.map{$0.path+":"+$0.sha256}.joined(separator:"\n")+"\n"
    return SHA256.hash(data:Data(canonical.utf8)).map{String(format:"%02x",$0)}.joined()
}
/// One Core ML prediction: the seam through which tests make the warm-up fail.
typealias Prediction=(MLFeatureProvider) throws->MLFeatureProvider
/// One FBank and one embedding prediction on a fixed input, each output nonempty and finite. FluidAudio's own warm-up
/// discards these failures, so a model that cannot run fails here, at load.
func warmUpEmbedding(audio:[Int],weights:[Int],fbank:Prediction,embedding:Prediction) throws {
    func input(_ shape:[Int],_ value:(Int)->Float)->MLMultiArray {
        MLMultiArray(MLShapedArray<Float>(scalars:(0..<shape.reduce(1,*)).map(value),shape:shape))
    }
    func output(_ result:MLFeatureProvider,_ name:String) throws->MLMultiArray {
        guard let array=result.featureValue(for:name)?.multiArrayValue,array.count>0,
              MLShapedArray<Float>(converting:array).scalars.allSatisfy(\.isFinite) else {throw SpeechError.loadFailed("diarizer-warm-up")}
        return array
    }
    // A quiet 440 Hz tone: digital silence could drive a log-mel frontend to a nonfinite output.
    let tone={(i:Int) in Float(0.1*sin(2*Double.pi*440*Double(i)/Double(sampleRate)))}
    let features=try output(fbank(MLDictionaryFeatureProvider(dictionary:["audio":input(audio,tone)])),"fbank_features")
    _=try output(embedding(MLDictionaryFeatureProvider(dictionary:["fbank_features":features,"weights":input(weights){_ in 1}])),"embedding")
}
func loadOfflineModels(_ root: URL, predict:(MLModel,MLFeatureProvider) throws->MLFeatureProvider={try $0.prediction(from:$1)}) throws -> OfflineDiarizerModels {
    func model(_ name: String, cpu: Bool = false) throws -> MLModel {
        let c=MLModelConfiguration();c.computeUnits=cpu ? .cpuOnly : .all
        return try MLModel(contentsOf:root.appending(path:name+".mlmodelc"),configuration:c)
    }
    let raw=try JSONSerialization.jsonObject(with:Data(contentsOf:root.appending(path:"plda-parameters.json")))
    guard let json=raw as? [String:Any],let tensors=json["tensors"] as? [String:Any],let psi=tensors["psi"] as? [String:Any],
          let base64=psi["data_base64"] as? String,let data=Data(base64Encoded:base64),!data.isEmpty,data.count%4==0 else {throw SpeechError.loadFailed("diarizer-parameters")}
    let values=data.withUnsafeBytes { b in stride(from:0,to:b.count,by:4).map {
        Double(Float(bitPattern:UInt32(littleEndian:b.loadUnaligned(fromByteOffset:$0,as:UInt32.self))))
    }}
    guard values.allSatisfy(\.isFinite) else {throw SpeechError.loadFailed("diarizer-parameters")}
    func shape(_ model:MLModel,_ input:String) throws->[Int] {
        guard let shape=model.modelDescription.inputDescriptionsByName[input]?.multiArrayConstraint?.shape.map(\.intValue),
              !shape.isEmpty,shape.allSatisfy({$0>0}) else {throw SpeechError.loadFailed("diarizer-warm-up")}
        return shape
    }
    let fbank=try model("FBank",cpu:true),embedding=try model("Embedding")
    try warmUpEmbedding(audio:shape(fbank,"audio"),weights:shape(embedding,"weights"),
        fbank:{try predict(fbank,$0)},embedding:{try predict(embedding,$0)})
    return try OfflineDiarizerModels(segmentationModel:model("Segmentation"),fbankModel:fbank,
        embeddingModel:embedding,pldaRhoModel:model("PldaRho"),pldaPsi:values,compilationDuration:0)
}
/// A single invocation owns its manager. The residency coordinator admits at most one such invocation.
/// The caller verifies both complete sets first and passes a reader of a closed, reconciled WAV.
@concurrent public func diarizeWithFluid(total:Int,read:@Sendable(Int,Int)throws->[Float],
    offlineDirectory:URL,set:String,parameters p:DiarizationParameters,
    progress:@Sendable(Int,Int) async->Void) async throws -> [VoiceTurn] {
    let plan=ChunkPlan(maxSamples:samples(p.partSeconds),quietWindow:samples(p.quietWindowSeconds),search:samples(p.cutSearchSeconds))
    let chunks=try planChunks(total:total,plan:plan,read:read)
    if chunks.allSatisfy(\.silent) {return []}
    ParakeetEngine.silenceFluidAudio()
    let models:OfflineDiarizerModels
    do {models=try loadOfflineModels(offlineDirectory)} catch {throw ModelAvailabilityError.loadFailed(set)}
    var config=OfflineDiarizerConfig.default
    config.segmentation.stepRatio=p.segmentationStepRatio
    config.segmentation.batchSize=p.segmentationBatch;config.embedding.batchSize=p.embeddingBatch
    config.clustering.threshold=p.clusteringThreshold;config.clustering.warmStartFa=p.warmStartFa;config.clustering.warmStartFb=p.warmStartFb
    config.embedding.minSegmentDurationSeconds=p.embeddingMinimum
    config.postProcessing.exclusiveSegments=false;config.zeroVoteReembed.enabled=p.reembedZeroVotes
    let manager=OfflineDiarizerManager(config:config);manager.initialize(models:models)
    var parts:[[VoiceTurn]]=[]
    for chunk in chunks {
        try Task.checkCancellation()
        guard !chunk.silent,seconds(chunk.count)>=p.minSeconds else {await progress(chunk.offset+chunk.count,total);continue}
        let audio=try read(chunk.offset,chunk.count)
        guard audio.count==chunk.count else {throw SpeechError.loadFailed("audio-unreadable")}
        guard let result=try await optionalSpeechPart({try await manager.process(audio:audio)}) else {await progress(chunk.offset+chunk.count,total);continue}
        var turns:[VoiceTurn]=[]
        for segment in result.segments {
            let start=max(0,Double(segment.startTimeSeconds)),end=min(seconds(chunk.count),Double(segment.endTimeSeconds))
            guard start.isFinite,end.isFinite,end>start else {continue}
            var turn=VoiceTurn(speaker:segment.speakerId,start:start,end:end)
            if let span=printSpan(turn,minimum:p.minPrintSeconds,maximum:p.printMaxSeconds) {
                let lo=max(0,samples(span.lowerBound)),hi=min(audio.count,samples(span.upperBound))
                guard hi>lo else {throw SpeechError.loadFailed("diarize-failed")}
                let vector=try await manager.embedSpans(audioSource:ArrayAudioSampleSource(samples:audio),spans:[span])[0]
                turn.print=try checkedEmbedding(vector,dimensions:256) // Nonfinite/zero prints are absent; the turn survives for temporal fallback.
            }
            turn.start+=seconds(chunk.offset);turn.end+=seconds(chunk.offset);turns.append(turn)
        }
        parts.append(mergingFragments(turns,parameters:.init(longest:p.fragmentLongestSeconds,total:p.fragmentTotalSeconds,share:p.fragmentShare)))
        await progress(chunk.offset+chunk.count,total)
    }
    return linkingParts(parts,similarity:p.linkSimilarity)
}

public protocol DiarizationEngine:Sendable {
    func diarize(total:Int,read:@Sendable(Int,Int)throws->[Float],progress:@Sendable(Int,Int)async->Void) async throws->[VoiceTurn]
}
public struct FluidDiarizationEngine:DiarizationEngine {
    public let modelsDir:URL,manifest:ModelManifest,set:String,parameters:DiarizationParameters
    public init(modelsDir:URL,manifest:ModelManifest,set:String,parameters:DiarizationParameters) {
        self.modelsDir=modelsDir;self.manifest=manifest;self.set=set;self.parameters=parameters
    }
    @concurrent public func prepare() async throws {
        let directory:URL
        do {directory=try setDir(modelsDir,set:set,manifest:manifest)} catch {throw ModelAvailabilityError.unavailable(set)}
        do {_ = try loadOfflineModels(directory)} catch {throw ModelAvailabilityError.loadFailed(set)}
    }
    public func diarize(total:Int,read:@Sendable(Int,Int)throws->[Float],progress:@Sendable(Int,Int)async->Void) async throws->[VoiceTurn] {
        let directory:URL
        do {directory=try setDir(modelsDir,set:set,manifest:manifest)}
        catch {throw ModelAvailabilityError.unavailable(set)}
        return try await diarizeWithFluid(total:total,read:read,offlineDirectory:directory,set:set,parameters:parameters,progress:progress)
    }
}
public func optionalSpeechPart<T:Sendable>(_ operation:()async throws->T) async throws->T? {
    do {return try await operation()} catch OfflineDiarizationError.noSpeechDetected {return nil}
}
public func checkedEmbedding(_ vector:[Float],dimensions:Int) throws->[Float]? {
    guard vector.count==dimensions else {throw SpeechError.loadFailed("diarize-failed")}
    return printOf(vector)
}
