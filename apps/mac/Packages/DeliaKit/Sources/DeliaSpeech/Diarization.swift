// The diarizer interface every Mac diarizer implements (docs/specs/recording.md R33, docs/specs/voice-prints.md R1, R2):
// its parameters, the print fingerprint over model hashes and pipeline version, and the print check.
import Foundation
import CryptoKit
import DeliaCore
public struct DiarizationParameters: Decodable, Sendable {
    public let partSeconds: Double, minSeconds: Double, minPrintSeconds: Double, printMaxSeconds: Double
    public let fragmentLongestSeconds: Double, fragmentLongestShare: Double, fragmentLongestLimitSeconds: Double
    public let fragmentTotalSeconds: Double, fragmentShare: Double, linkSimilarity: Double, mergeSimilarity: Double
    public let segmentationBatch: Int, embeddingBatch: Int
    public let clusteringThreshold: Double, warmStartFa: Double, warmStartFb: Double
    public let embeddingMinimum: Double, segmentationStepRatio:Double, reembedZeroVotes: Bool
    public let quietWindowSeconds: Double, cutSearchSeconds: Double

    /// R2 uses the sum of turn lengths, so long pauses add nothing and an overlap counts for both voices.
    public func fragments(in turns: [VoiceTurn]) -> FragmentParameters {
        let speech = turns.reduce(0) { $0 + max(0, $1.end - $1.start) }
        let longest = max(fragmentLongestSeconds, min(fragmentLongestLimitSeconds, speech * fragmentLongestShare))
        return FragmentParameters(longest: longest, total: fragmentTotalSeconds, share: fragmentShare)
    }
}
public func embeddingFingerprint(rows: [(path:String,sha256:String)], pipelineVersion: String) -> String {
    let canonical=pipelineVersion+"\n"+rows.sorted{$0.path<$1.path}.map{$0.path+":"+$0.sha256}.joined(separator:"\n")+"\n"
    return SHA256.hash(data:Data(canonical.utf8)).map{String(format:"%02x",$0)}.joined()
}
public protocol DiarizationEngine:Sendable {
    func diarize(total:Int,read:@Sendable(Int,Int)throws->[Float],progress:@Sendable(Int,Int)async->Void) async throws->[VoiceTurn]
}
public func checkedEmbedding(_ vector:[Float],dimensions:Int) throws->[Float]? {
    guard vector.count==dimensions else {throw SpeechError.loadFailed("diarize-failed")}
    return printOf(vector)
}
