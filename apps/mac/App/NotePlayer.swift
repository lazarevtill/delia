// Playback on the note page (docs/specs/playback.md R2 to R4): the kept recording's two tracks played as one through
// AVFoundation, a line's time, a speaker's runs in turn, the lines chosen for a clip, and the clip written as a WAV of the
// mix. At rest it does nothing: the time is watched only while the recording plays.

import AVFoundation
import DeliaCore
import DeliaStore
import Foundation

/// `shared/config/playback.json`: the speeds offered (R2) and the sound a clip is mixed and written by at a time (R4).
struct PlaybackConfig: Decodable { let speeds: [Double]; let clipPartSeconds: Int }

@MainActor @Observable final class NotePlayer {
    /// The note whose recording is loaded, its player, the line being heard in it, and the lines chosen for a clip.
    private(set) var noteID: String?
    private(set) var player: AVPlayer?
    private(set) var heard: String?
    private(set) var clip: Set<String> = []
    let config: PlaybackConfig
    /// The shown note's lines, for the line being heard.
    @ObservationIgnored private let lines: @MainActor () -> [NoteLine]
    /// Starts the player; a test holds it, so nothing is heard.
    @ObservationIgnored var start: @MainActor (AVPlayer) -> Void = { $0.play() }
    /// A speaker's runs being played in turn (R3), and the observers that exist only while the recording plays.
    @ObservationIgnored private var runs: [[Int64]]?
    @ObservationIgnored private var ticks: Any?
    @ObservationIgnored private var runEnd: Any?
    @ObservationIgnored private var playing: NSKeyValueObservation?
    @ObservationIgnored private var opening = 0
    /// The page that loaded the recording: a page going away lets go only of its own, never one another page loaded since.
    @ObservationIgnored private var owner: UUID?
    init(config: PlaybackConfig, lines: @escaping @MainActor () -> [NoteLine]) { self.config = config; self.lines = lines }

    /// Loads note `id`'s kept tracks as one: each an audio track of a composition from the start, which AVFoundation plays
    /// mixed, at the speed chosen with the pitch kept. A track that cannot be read is left out.
    func open(_ id: String, tracks: [URL], owner: UUID? = nil) async {
        close()
        opening += 1
        let token = opening, composition = AVMutableComposition()
        noteID = id; self.owner = owner
        for url in tracks {
            // The asset is held until its track is in the composition: one let go meanwhile stops loading.
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let range = try? await track.load(.timeRange) else { continue }
            try? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)?.insertTimeRange(range, of: track, at: .zero)
            withExtendedLifetime(asset) {}
        }
        guard token == opening, noteID == id else { return }
        let item = AVPlayerItem(asset: composition)
        item.audioTimePitchAlgorithm = .timeDomain
        let player = AVPlayer(playerItem: item)
        playing = player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.playingChanged() } }
        self.player = player
    }
    /// The page leaves the note: the player is paused first and let go, with every observer (R2); a page that did not load
    /// it (`owner`) changes nothing.
    func close(owner: UUID? = nil) {
        if let owner, owner != self.owner { return }
        opening += 1
        player?.pause(); stopWatching(); playing = nil
        player = nil; noteID = nil; heard = nil; clip = []; runs = nil
    }
    /// R2: plays from a line's start; a speaker's runs stop playing in turn.
    func playFrom(_ ms: Int64) { runs = nil; play(at: ms) }
    /// R3: plays a speaker's runs in turn, from the first.
    func playRuns(_ runs: [[Int64]]) {
        guard let first = runs.first else { return }
        self.runs = runs; play(at: first[0])
    }
    /// R4: a line is chosen for the clip, or no longer.
    func toggleClip(_ id: String) { if clip.remove(id) == nil { clip.insert(id) } }

    /// The player's time reached `ms`: the line heard follows, and a speaker's runs go on, jump to the next or stop (R3).
    func reached(_ ms: Int64) {
        let now = heardLine(lines(), at: ms)
        if heard != now { heard = now }
        guard let runs, let player else { return }
        switch nextRun(runs, at: ms) {
        case .on: watchRunEnd(ms)
        case .to(let next): seek(next); watchRunEnd(next)
        case .stop: self.runs = nil; removeRunEnd(); player.pause()
        }
    }

    private func play(at ms: Int64) {
        guard let player else { return }
        seek(ms); start(player)
        if player.timeControlStatus != .paused { watchRunEnd(ms) }
    }
    private func seek(_ ms: Int64) { player?.seek(to: CMTime(value: ms, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) }
    /// The time is watched only while the recording plays: four times a second for the line heard, and at the end of the run
    /// being played, at the playing speed, so another speaker is not heard in between (R3).
    private func playingChanged() {
        guard let player, player.timeControlStatus != .paused else { stopWatching(); return }
        guard ticks == nil else { return }
        ticks = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.reached(milliseconds(time)) }
        }
        watchRunEnd(milliseconds(player.currentTime()))
    }
    private func watchRunEnd(_ ms: Int64) {
        removeRunEnd()
        guard let player, ticks != nil, let run = runs?.first(where: { $0[0] <= ms && ms < $0[1] }) else { return }
        runEnd = player.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(value: run[1], timescale: 1000))], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.reached(run[1]) }
        }
    }
    private func removeRunEnd() { if let runEnd { player?.removeTimeObserver(runEnd); self.runEnd = nil } }
    private func stopWatching() {
        removeRunEnd()
        if let ticks { player?.removeTimeObserver(ticks); self.ticks = nil }
    }
}

private func milliseconds(_ time: CMTime) -> Int64 { time.seconds.isFinite ? Int64((time.seconds * 1000).rounded()) : 0 }

/// R4: the note's kept tracks, opened before the audio is checked to be still kept, so a sweep after takes nothing from the
/// clip; a track that is not there is silence.
nonisolated func openTracks(_ urls: [URL]) throws -> [FileHandle] {
    try urls.compactMap { url in
        do { return try FileHandle(forReadingFrom: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
    }
}

/// R4: writes the mix of `tracks` over `span`, to the end of the longer track at most, as a WAV at `out`: mixed `part`
/// samples at a time, so a long clip is never held whole, into a file beside it that then takes its place, so a write that
/// fails leaves an earlier file there as it was.
nonisolated func writeClip(_ tracks: [FileHandle], span: ClipSpan, part: Int, to out: URL) throws {
    // Each track's samples, to the end of its data whatever its header says.
    let lengths = try tracks.map { Int(max(0, Int64(try $0.seekToEnd()) - 44) / 2) }
    let range = clipRange(startMs: span.startMs, endMs: span.endMs, samples: lengths.max() ?? 0)
    let temp = out.deletingLastPathComponent().appending(path: "." + out.lastPathComponent + "." + UUID().uuidString + ".tmp")
    guard FileManager.default.createFile(atPath: temp.path, contents: wavHeader(range.count)) else { throw CocoaError(.fileWriteNoPermission) }
    do {
        let file = try FileHandle(forWritingTo: temp)
        defer { try? file.close() }
        try file.seekToEnd()
        var offset = range.lowerBound
        while offset < range.upperBound {
            let count = min(max(1, part), range.upperBound - offset)
            let samples = mixed(try zip(tracks, lengths).map { track, length in try readSamples(track, from: offset, count: min(count, max(0, length - offset))) })
            try file.write(contentsOf: samples.map(\.littleEndian).withUnsafeBufferPointer { Data(buffer: $0) })
            offset += count
        }
        try file.synchronize()
        guard rename(temp.path, out.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    } catch {
        try? FileManager.default.removeItem(at: temp)
        throw error
    }
}

/// `count` 16-bit samples of a track from sample `offset`, read through its handle.
private nonisolated func readSamples(_ track: FileHandle, from offset: Int, count: Int) throws -> [Int16] {
    guard count > 0 else { return [] }
    try track.seek(toOffset: UInt64(44 + offset * 2))
    let data = try track.read(upToCount: count * 2) ?? Data()
    return data.withUnsafeBytes { bytes in (0..<data.count / 2).map { Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) } }
}
