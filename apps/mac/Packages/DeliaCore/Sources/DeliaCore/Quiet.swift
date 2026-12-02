// How long a recording has been quiet on the Mac (docs/specs/recording.md R34, detection.md R5), as Windows'
// `delia-core/src/quiet.rs`: from the newest moment a source was heard, or the newest the Mac could not vouch for the quiet, to
// now. Pure: the recording controller feeds it what its capture measured, in ms on the recording's timeline.
import Foundation

/// Where the quiet began.
public struct QuietClock: Sendable, Equatable {
    private var from = 0
    public init() {}
    /// Sound heard until `until`; an earlier one told late never moves it back.
    public mutating func spoke(_ until: Int) { from = max(from, until) }
    /// A moment the quiet cannot be vouched for: it starts again there.
    public mutating func restart(_ at: Int) { from = max(from, at) }
    /// How long it has been quiet at `now`.
    public func quietMs(_ now: Int) -> Int { max(0, now - from) }
}

/// Detection R5, recording R34: a stop that waits for `needMs` of quiet, quiet `quietMs` as a snapshot `ageMs` old measured it:
/// nil goes on now, also with nothing to vouch for the quiet (`quietMs` nil), but never from a snapshot older than twice
/// `minWaitMs`, the capture's interval, as newer sound may have come since; else the moment to look again, when the quiet would
/// reach `needMs` counted from that snapshot, never sooner than `minWaitMs` after now, when a newer one has come.
public func quietDeadline(quietMs: Int?, needMs: Int, now: Int, ageMs: Int = 0, minWaitMs: Int = 0) -> Int? {
    guard let quietMs else { return nil }
    if quietMs >= needMs, ageMs <= 2 * minWaitMs { return nil }
    return max(now - ageMs + needMs - quietMs, now + minWaitMs)
}

/// `shared/config/detection-mac.json`, the Mac's alone (Windows reads `detection.json` strictly): how long the computer's sound
/// must be quiet before a stop at a call's end, and heard during a call before it corroborates a recording (detection R5), and the
/// level at or above which a packet is heard (recording R34).
public struct DetectionMacConfig: Decodable, Sendable {
    public let callEndQuietSeconds: Int
    /// R5: how long the computer's sound must have been heard during a call's overlap before the call corroborates a recording.
    public let callHeardSeconds: Int
    public let heardLevelDbfs: Double
    /// An invalid file is a configuration fault.
    public func validate() throws {
        guard callEndQuietSeconds > 0, callHeardSeconds > 0, heardLevelDbfs.isFinite, heardLevelDbfs < 0 else { throw CaptureRuleError.invalid }
    }
    /// The RMS of a packet at `heardLevelDbfs`.
    public var heardRms: Float { Float(pow(10, heardLevelDbfs / 20)) }
}
