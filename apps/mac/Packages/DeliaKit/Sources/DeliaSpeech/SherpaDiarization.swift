// The Mac diarizer (docs/specs/recording.md R33, docs/specs/voice-prints.md R1, R2, R6): sherpa-onnx 2.0.4's
// pyannote segmentation 3.0 and CAM++ embedding, the Windows diarizer's two files, on the CPU through the C API.
import Foundation
import CryptoKit
import DeliaCore
import SherpaDiarizationC
public struct SherpaDiarizationEngine:DiarizationEngine {
    public let modelsDir:URL,manifest:ModelManifest,set:String,parameters:DiarizationParameters,threads:Int,clusterDistance:Double
    public init(modelsDir:URL,manifest:ModelManifest,set:String,parameters:DiarizationParameters,threads:Int,clusterDistance:Double) {
        self.modelsDir=modelsDir;self.manifest=manifest;self.set=set;self.parameters=parameters;self.threads=threads;self.clusterDistance=clusterDistance
    }
    private func handles(_ body:(OpaquePointer,OpaquePointer)throws->Void) throws {
        let root=try verifiedSetDir(modelsDir,set:set,manifest:manifest)
        try root.appending(path:"segmentation.int8.onnx").path.withCString {seg in
            try root.appending(path:"embedding.onnx").path.withCString {emb in
                try "cpu".withCString {cpu in
                    var c=SherpaOnnxOfflineSpeakerDiarizationConfig()
                    c.segmentation.pyannote.model=seg;c.segmentation.num_threads=Int32(threads);c.segmentation.provider=cpu
                    c.segmentation.pyannote.window_shift_ratio=Float(parameters.segmentationStepRatio)
                    c.embedding.model=emb;c.embedding.num_threads=Int32(threads);c.embedding.provider=cpu
                    c.clustering.num_clusters = -1;c.clustering.threshold=Float(clusterDistance)
                    c.min_duration_on=0;c.min_duration_off=0
                    guard let d=SherpaOnnxCreateOfflineSpeakerDiarization(&c) else{throw ModelAvailabilityError.loadFailed(set)}
                    defer{SherpaOnnxDestroyOfflineSpeakerDiarization(d)}
                    guard let e=SherpaOnnxCreateSpeakerEmbeddingExtractor(&c.embedding) else{throw ModelAvailabilityError.loadFailed(set)}
                    defer{SherpaOnnxDestroySpeakerEmbeddingExtractor(e)}
                    guard SherpaOnnxSpeakerEmbeddingExtractorDim(e)==192,SherpaOnnxOfflineSpeakerDiarizationGetSampleRate(d)==sampleRate else{throw ModelAvailabilityError.loadFailed(set)}
                    try body(d,e)
                }
            }
        }
    }
    /// Loads both models once and releases them: `unavailable` when the set is not installed, `loadFailed` when
    /// sherpa-onnx cannot create them.
    @concurrent public func prepare() async throws {try handles{_,_ in}}
    /// One part's turns, each with the CAM++ print of its `printSpan` when the model has enough audio for one. The part
    /// creates and releases its own native handles.
    @concurrent private func part(_ audio:[Float]) async throws->[VoiceTurn] {
        try Task.checkCancellation()
        var turns:[VoiceTurn]=[]
        try handles {d,e in
            try Task.checkCancellation()
            let result=audio.withUnsafeBufferPointer{SherpaOnnxOfflineSpeakerDiarizationProcess(d,$0.baseAddress,Int32($0.count))}
            guard let result else{throw SpeechError.loadFailed("diarize-failed")}
            defer{SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result)}
            // Native inference is synchronous. A cancelled run must skip the separate per-turn print pass.
            try Task.checkCancellation()
            let count=Int(SherpaOnnxOfflineSpeakerDiarizationResultGetNumSegments(result))
            guard count>=0 else{throw SpeechError.loadFailed("diarize-failed")};if count==0{return}
            guard let segments=SherpaOnnxOfflineSpeakerDiarizationResultSortByStartTime(result) else{throw SpeechError.loadFailed("diarize-failed")}
            defer{SherpaOnnxOfflineSpeakerDiarizationDestroySegment(segments)}
            for i in 0..<count {
                try Task.checkCancellation()
                let segment=segments[i]
                guard var turn=try segmentTurn(speaker:segment.speaker,start:segment.start,end:segment.end,partSeconds:seconds(audio.count)) else{continue}
                if let span=printSpan(turn,minimum:parameters.minPrintSeconds,maximum:parameters.printMaxSeconds) {
                    let lo=samples(span.lowerBound),hi=min(audio.count,samples(span.upperBound))
                    turn.print=try audio.withUnsafeBufferPointer { try embedding(.init(rebasing:$0[lo..<hi]),extractor:e) }
                }
                turns.append(turn)
            }
        }
        return turns
    }
    /// Delia uses the same CAM++ input, normalization and fingerprint whichever model found the turns.
    private func embedding(_ audio: UnsafeBufferPointer<Float>, extractor: OpaquePointer) throws -> [Float]? {
        try Task.checkCancellation()
        guard !audio.isEmpty, let stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor) else {
            throw SpeechError.loadFailed("diarize-failed")
        }
        defer { SherpaOnnxDestroyOnlineStream(stream) }
        SherpaOnnxOnlineStreamAcceptWaveform(stream, Int32(sampleRate), audio.baseAddress, Int32(audio.count))
        SherpaOnnxOnlineStreamInputFinished(stream)
        guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor, stream) == 1 else { return nil }
        guard let vector = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractor, stream) else {
            throw SpeechError.loadFailed("diarize-failed")
        }
        defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(vector) }
        return try checkedEmbedding(Array(UnsafeBufferPointer(start: vector, count: 192)), dimensions: 192)
    }

    /// One extractor for the whole source. Do not load the segmentation model or read an entire call into memory.
    func printed(_ turns: [VoiceTurn], total: Int, read: @Sendable (Int, Int) throws -> [Float],
                 progress: @Sendable (Int, Int) async -> Void) async throws -> [VoiceTurn] {
        try Task.checkCancellation()
        guard turns.contains(where: { $0.end - $0.start >= parameters.minPrintSeconds }) else { return turns }
        let root = try verifiedSetDir(modelsDir, set: set, manifest: manifest)
        try Task.checkCancellation()
        let handle = root.appending(path: "embedding.onnx").path.withCString { file in
            "cpu".withCString { cpu in
                var config = SherpaOnnxOfflineSpeakerDiarizationConfig().embedding
                config.model = file
                config.num_threads = Int32(threads)
                config.provider = cpu
                return SherpaOnnxCreateSpeakerEmbeddingExtractor(&config)
            }
        }
        guard let extractor = handle else { throw ModelAvailabilityError.loadFailed(set) }
        defer { SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor) }
        guard SherpaOnnxSpeakerEmbeddingExtractorDim(extractor) == 192 else { throw ModelAvailabilityError.loadFailed(set) }
        var result = turns, reported = 0
        let step = samples(parameters.partSeconds)
        for i in turns.indices {
            try Task.checkCancellation()
            guard let span = printSpan(turns[i], minimum: parameters.minPrintSeconds, maximum: parameters.printMaxSeconds) else { continue }
            let offset = samples(span.lowerBound), count = min(total, samples(span.upperBound)) - offset
            result[i].print = try autoreleasepool {
                let audio = try read(offset, count)
                guard audio.count == count else { throw SpeechError.loadFailed("audio-unreadable") }
                return try audio.withUnsafeBufferPointer { try embedding($0, extractor: extractor) }
            }
            try Task.checkCancellation()
            if offset - reported >= step {
                await progress(offset, total)
                reported = offset
            }
        }
        return result
    }
    public func diarize(total:Int,read:@Sendable(Int,Int)throws->[Float],progress:@Sendable(Int,Int)async->Void) async throws->[VoiceTurn] {
        try await diarizeParts(total:total,read:read,parameters:parameters,progress:progress) {try await part($0)}
    }
}
/// The set's folder when every file is a regular file of its manifest size and SHA-256 (models R6): only the
/// manifest's bytes ever reach sherpa-onnx, which logs a missing file's path and ends the process on a damaged one.
/// An absent or invalid installation is `unavailable`; a file or folder that cannot be read is `model-unreadable`.
func verifiedSetDir(_ modelsDir:URL,set:String,manifest:ModelManifest) throws->URL {
    let dir=modelsDir.appending(path:set,directoryHint:.isDirectory),files=manifest.files(of:set)
    guard !files.isEmpty else {throw ModelAvailabilityError.unavailable(set)}
    for file in files {
        let url=dir.appending(path:file.path);var info=stat()
        guard lstat(url.path(percentEncoded:false),&info)==0 else {
            if errno==ENOENT||errno==ENOTDIR {throw ModelAvailabilityError.unavailable(set)}
            throw SpeechError.loadFailed("model-unreadable")
        }
        guard info.st_mode & S_IFMT==S_IFREG,info.st_size==off_t(file.size) else {throw ModelAvailabilityError.unavailable(set)}
        let data:Data
        do {data=try Data(contentsOf:url,options:.alwaysMapped)} catch {throw SpeechError.loadFailed("model-unreadable")}
        guard SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==file.sha256 else {throw ModelAvailabilityError.unavailable(set)}
    }
    return dir
}
/// The version of the linked sherpa-onnx, as the library reports it.
public func sherpaOnnxVersion()->String {String(cString:SherpaOnnxGetVersionStr())}
/// The fingerprint stored with this diarizer's prints (voice-prints R4): `embeddingFingerprint` over every file of the
/// set with its manifest SHA-256, and a pipeline version naming how a print is made: Delia's Mac print pipeline 1, the
/// sherpa-onnx `version` (the linked one by default), 16 kHz mono samples, the first `printMaxSeconds` of a turn, and
/// the 192 CAM++ values scaled to unit length. A change to any of these changes it.
public func sherpaPrintFingerprint(manifest:ModelManifest,set:String,printMaxSeconds:Double,version:String=sherpaOnnxVersion())->String {
    embeddingFingerprint(rows:manifest.files(of:set).map{(set+"/"+$0.path,$0.sha256)},
        pipelineVersion:"delia-mac-prints 1; sherpa-onnx \(version); \(sampleRate) Hz mono; first \(printMaxSeconds) s of a turn; CAM++ 192; unit length")
}
/// A segment of a part as its turn. sherpa-onnx times whole segmentation frames, so the last turn can end a little past
/// the part: it ends with the part, and a turn wholly past it, in the padding of the last window, is none. A time that
/// is not finite, negative or not after the start is a failed diarization.
func segmentTurn(speaker:Int32,start:Float,end:Float,partSeconds:Double) throws->VoiceTurn? {
    let start=Double(start),end=Double(end)
    guard start.isFinite,end.isFinite,start>=0,end>start else{throw SpeechError.loadFailed("diarize-failed")}
    return start<partSeconds ? VoiceTurn(speaker:String(speaker),start:start,end:min(end,partSeconds)) : nil
}
/// R33: the recording cut into parts of at most `partSeconds`, where a chunk is cut; each part that is not silent and
/// lasts at least `minSeconds` goes to `part`, its turns, overlaps kept, move onto the recording and are merged
/// (voice-prints R2), the parts are joined into persons (voice-prints R6), and persons whose prints are alike are one
/// (voice-prints R10). A silent recording never calls `part`;
/// a part's error fails the whole run.
func diarizeParts(total:Int,read:@Sendable(Int,Int)throws->[Float],parameters p:DiarizationParameters,
    progress:@Sendable(Int,Int)async->Void,part:([Float])async throws->[VoiceTurn]) async throws->[VoiceTurn] {
    try Task.checkCancellation()
    let plan=ChunkPlan(maxSamples:samples(p.partSeconds),quietWindow:samples(p.quietWindowSeconds),search:samples(p.cutSearchSeconds))
    let chunks=try planChunks(total:total,plan:plan) { offset,count in
        try Task.checkCancellation()
        return try read(offset,count)
    }
    var parts:[[VoiceTurn]]=[]
    for chunk in chunks {
        try Task.checkCancellation()
        if !chunk.silent,seconds(chunk.count)>=p.minSeconds {
            let audio=try read(chunk.offset,chunk.count);guard audio.count==chunk.count else{throw SpeechError.loadFailed("audio-unreadable")}
            var turns=try await part(audio)
            try Task.checkCancellation()
            for i in turns.indices{turns[i].start+=seconds(chunk.offset);turns[i].end+=seconds(chunk.offset)}
            parts.append(mergingFragments(turns,parameters:p.fragments(in:turns)))
        }
        await progress(chunk.offset+chunk.count,total)
        try Task.checkCancellation()
    }
    return mergingAlike(linkingParts(parts,similarity:p.linkSimilarity),similarity:p.mergeSimilarity)
}
