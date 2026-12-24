// The diarizer interface every Mac diarizer implements (docs/specs/recording.md R33, docs/specs/voice-prints.md R1, R2):
// its parameters, the print fingerprint over model hashes and pipeline version, and the print check.
import Foundation
import CryptoKit
import DeliaCore
public struct DiarizationParameters: Decodable, Sendable {
    public let partSeconds: Double, minSeconds: Double, minPrintSeconds: Double, printMaxSeconds: Double
    public let fragmentLongestSeconds: Double, fragmentTotalSeconds: Double, fragmentShare: Double, linkSimilarity: Double, mergeSimilarity: Double
    public let segmentationBatch: Int, embeddingBatch: Int
    public let clusteringThreshold: Double, warmStartFa: Double, warmStartFb: Double
    public let embeddingMinimum: Double, segmentationStepRatio:Double, reembedZeroVotes: Bool
    public let quietWindowSeconds: Double, cutSearchSeconds: Double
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
