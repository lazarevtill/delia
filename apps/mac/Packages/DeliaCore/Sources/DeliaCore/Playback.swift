// Spec: docs/specs/playback.md
// The note page's player (R2 to R4): the line being heard, where a speaker's runs go next and the span a clip's lines
// cover; and a call's two tracks heard as one (R1, R4): the mix of their 16-bit samples, a clip's part of it and the WAV
// header it is written with.

import Foundation

/// R2: the line being heard at `ms`: the last line that started at or before it and has not ended, else none.
public func heardLine(_ lines: [NoteLine], at ms: Int64) -> String? {
    lines.last { $0.startMs <= ms && ms < $0.endMs }?.id
}

/// R2: prepare the moments when the line heard changes, including returns to an earlier speaker.
/// Each line enters the stack once. It can return only if it ends later than the line above it.
public struct PlaybackTimeline: Sendable {
    private let changes: [(at: Int64, id: String?)]
    private let unordered: [NoteLine]?

    public init(_ lines: [NoteLine]) {
        var changes: [(at: Int64, id: String?)] = []
        var active: [(end: Int64, id: String)] = []
        var previous = Int64.min
        for line in lines {
            guard line.startMs >= previous else {
                // A transcript saved out of time order still uses its original last matching line.
                self.changes = []; unordered = lines
                return
            }
            previous = line.startMs
            guard line.startMs < line.endMs else { continue }
            while let last = active.last, last.end <= line.startMs {
                active.removeLast()
                changes.append((last.end, active.last?.id))
            }
            while let last = active.last, last.end <= line.endMs { active.removeLast() }
            active.append((line.endMs, line.id))
            changes.append((line.startMs, line.id))
        }
        while let last = active.popLast() { changes.append((last.end, active.last?.id)) }
        self.changes = changes
        unordered = nil
    }

    public func line(at ms: Int64) -> String? {
        if let unordered { return heardLine(unordered, at: ms) }
        var low = 0, high = changes.count
        while low < high {
            let mid = low + (high - low) / 2
            if changes[mid].at <= ms { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : changes[low - 1].id
    }
}

/// R3: where a speaker's playback goes at a time: on inside one of their runs, to the next run's start, or stop after the last.
public enum RunStep: Equatable, Sendable { case on, to(Int64), stop }

/// R3: the step at `ms` among `runs`, each `[start, end]` in ms, in order.
public func nextRun(_ runs: [[Int64]], at ms: Int64) -> RunStep {
    if runs.contains(where: { $0[0] <= ms && ms < $0[1] }) { return .on }
    return runs.first { $0[0] > ms }.map { .to($0[0]) } ?? .stop
}

/// R4: the part of the call the selected lines span, from the earliest start to the latest end.
public struct ClipSpan: Codable, Equatable, Sendable {
    public var startMs: Int64
    public var endMs: Int64
    public init(startMs: Int64, endMs: Int64) { self.startMs = startMs; self.endMs = endMs }
}

/// R4: the span of the lines `selected` names; none without a selected line.
public func clipSpan(_ lines: [NoteLine], selected: Set<String>) -> ClipSpan? {
    var span: ClipSpan?
    for line in lines where selected.contains(line.id) {
        span = ClipSpan(startMs: min(span?.startMs ?? line.startMs, line.startMs),
                        endMs: max(span?.endMs ?? line.endMs, line.endMs))
    }
    return span
}

/// R1: the tracks heard as one: each sample the sum of the tracks' samples at that place, held within full scale, as long
/// as the longest track, a track that has ended adding silence.
public func mixed(_ tracks: [[Int16]]) -> [Int16] {
    var out = [Int16](repeating: 0, count: tracks.map(\.count).max() ?? 0)
    for track in tracks {
        for (i, sample) in track.enumerated() {
            let (sum, overflow) = out[i].addingReportingOverflow(sample)
            out[i] = overflow ? (sample < 0 ? .min : .max) : sum
        }
    }
    return out
}

/// R4: the samples of a clip from `startMs` to `endMs` of a mix `samples` long, at most to its end.
public func clipRange(startMs: Int64, endMs: Int64, samples: Int) -> Range<Int> {
    // A hand-edited note can hold any time: it is held where the product cannot overflow.
    func at(_ ms: Int64) -> Int { Int(clamping: min(max(0, ms), .max / Int64(sampleRate)) * Int64(sampleRate) / 1000) }
    let last = min(at(endMs), samples)
    return min(at(startMs), last)..<last
}

/// R4: the 44-byte header of a 16 kHz mono 16-bit WAV of `count` samples.
public func wavHeader(_ count: Int) -> Data {
    var d = Data("RIFF".utf8)
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    let bytes = UInt32(clamping: count * 2)
    u32(bytes &+ 36); d += Data("WAVEfmt ".utf8); u32(16)
    u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
    d += Data("data".utf8); u32(bytes)
    return d
}
