import Testing
import FluidAudio
@testable import DeliaSpeech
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
