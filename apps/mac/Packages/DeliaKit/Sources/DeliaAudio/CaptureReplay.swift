#if DEBUG || DELIA_MEASUREMENTS
// Measurement support only, absent from the shipped Release app: a recording replayed through capture's own WAV writer
// and live tail, for the system bench's hidden-recording and catch-up measurements (docs/development/hardware-tests.md).
import Foundation
import DeliaCore
@_spi(Measurement) public actor CaptureReplay {
    private var writers: [CaptureSource: WavWriter] = [:], tails: [CaptureSource: LiveTail] = [:]
    public init(folder: URL, capacity: Int) throws {
        guard capacity > 0 else { throw CaptureRuleError.invalid }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for source in CaptureSource.allCases {
            writers[source] = try WavWriter(folder.appending(path: source.file)); tails[source] = LiveTail(capacity: capacity)
        }
    }
    public func append(_ audio: [Float], source: CaptureSource) throws {
        try writers[source]!.append(audio); tails[source]!.append(audio)
    }
    public func snapshot(_ source: CaptureSource) -> LiveSlice { tails[source]!.snapshot() }
    public func finish() throws { for source in CaptureSource.allCases { try writers[source]!.end(at: tails[source]!.end) } }
}
#endif
