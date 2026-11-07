import CoreML
import Testing
import FluidAudio
@testable import DeliaSpeech
@testable import DeliaFluidDiarizer
import DeliaCore
// spec: recording R4 R6 voice-prints R1 R2
@Test func noSpeechIsAnEmptyPartButInferenceFailureIsFatal() async throws {
    let result:[VoiceTurn]?=try await optionalSpeechPart {throw OfflineDiarizationError.noSpeechDetected}
    #expect(result==nil)
    do {let _:Int?=try await optionalSpeechPart{throw SpeechError.loadFailed("inference")};Issue.record("expected inference failure")}
    catch SpeechError.loadFailed {}
}
// spec: voice-prints R1 R2
@Test func nonfinitePrintRetainsTheTurnForTemporalFallback() throws {
    var turn=VoiceTurn(speaker:"fragment",start:1,end:3)
    turn.print=try checkedEmbedding([Float](repeating:.nan,count:256),dimensions:256)
    #expect(turn.print==nil);#expect(turn.start==1 && turn.end==3)
    let merged=mergingFragments([VoiceTurn(speaker:"solid",start:0,end:4),turn],parameters:.init(longest:3,total:20,share:0.1))
    #expect(merged.count==2);#expect(merged[1].speaker=="solid")
}
// FluidAudio's own FBank and embedding warm-up discards its failures, so the load runs one of each itself.
// spec: recording R6
@Test func aFailedOrNonfiniteWarmUpPredictionIsFatal() throws {
    func result(_ name:String,_ values:[Float])->MLFeatureProvider {
        try! MLDictionaryFeatureProvider(dictionary:[name:MLMultiArray(MLShapedArray<Float>(scalars:values,shape:[values.count]))])
    }
    let fbank:Prediction={_ in result("fbank_features",[0.1,0.2])},embedding:Prediction={_ in result("embedding",[0.6,0.8])}
    try warmUpEmbedding(audio:[1,1,160],weights:[1,4],fbank:fbank,embedding:embedding)
    struct Inference:Error {}
    let failing:[(Prediction,Prediction)]=[
        ({_ in throw Inference()},embedding),({_ in result("fbank_features",[0.1,.nan])},embedding),
        ({_ in result("other",[0.1])},embedding),(fbank,{_ in throw Inference()}),
        (fbank,{_ in result("embedding",[.infinity,0])}),(fbank,{_ in try MLDictionaryFeatureProvider(dictionary:[:])}),
    ]
    for (f,e) in failing {#expect(throws:(any Error).self) {try warmUpEmbedding(audio:[1,1,160],weights:[1,4],fbank:f,embedding:e)}}
}
