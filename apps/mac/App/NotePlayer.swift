// Playback on the note page (docs/specs/playback.md R2 to R4): the kept recording's two tracks played as one through
// AVFoundation, a line's time, a speaker's runs in turn, the lines chosen for a clip, and the clip written as a WAV of the
// mix. At rest it does nothing: the time is watched only while the recording plays.

import AVFoundation
import DeliaCore
import DeliaStore
import Foundation

/// `shared/config/playback.json`: the speeds offered (R2) and the sound a clip is mixed and written by at a time (R4).
struct PlaybackConfig: Decodable { let speeds: [Double]; let clipPartSeconds: Int }

/// What the note's player is asked: AVPlayer's own calls, and a watch of whether it plays or its recording failed. A test
/// drives a stand-in, so nothing is heard.
@MainActor protocol Transport: AnyObject {
    var timeControlStatus: AVPlayer.TimeControlStatus { get }
    /// The recording could not be read once loaded.
    var itemFailed: Bool { get }
    func currentTime() -> CMTime
    func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime)
    func play()
    func pause()
    func addPeriodicTimeObserver(forInterval interval: CMTime, queue: DispatchQueue?, using block: @escaping @Sendable (CMTime) -> Void) -> Any
    func addBoundaryTimeObserver(forTimes times: [NSValue], queue: DispatchQueue?, using block: @escaping @Sendable () -> Void) -> Any
    func removeTimeObserver(_ observer: Any)
    /// Calls `changed` when it starts or stops playing or its recording fails, until the returned token goes.
    func watchStatus(_ changed: @escaping @Sendable () -> Void) -> AnyObject
}

extension AVPlayer: Transport {
    var itemFailed: Bool { currentItem?.status == .failed }
    func watchStatus(_ changed: @escaping @Sendable () -> Void) -> AnyObject {
        [observe(\.timeControlStatus) { _, _ in changed() }, observe(\.currentItem?.status) { _, _ in changed() }] as NSArray
    }
}

@MainActor @Observable final class NotePlayer {
    /// The note whose recording is loaded, its player for the page, the line being heard in it, and the lines chosen for a clip.
    private(set) var noteID: String?
    private(set) var player: AVPlayer?
    private(set) var heard: String?
    private(set) var clip: Set<String> = []
    /// The note whose recording could not be read, and whether only part of the loaded one can be heard (R2).
    private(set) var unreadable: String?
    private(set) var partial = false
    /// A clip is being written: Save clip… waits for it (R4).
    var exporting = false
    let config: PlaybackConfig
    /// What plays: the page's AVPlayer, or a test's stand-in.
    @ObservationIgnored private(set) var transport: Transport?
    /// The shown note's lines, for the line being heard.
    @ObservationIgnored private let lines: @MainActor () -> [NoteLine]
    /// Starts the player; a test holds it, so nothing is heard.
    @ObservationIgnored var start: @MainActor (Transport) -> Void = { $0.play() }
    /// A speaker's runs being played in turn (R3), and the observers that exist only while the recording plays.
    @ObservationIgnored private var runs: [[Int64]]?
    @ObservationIgnored private var ticks: Any?
    @ObservationIgnored private var runEnd: Any?
    /// Bumped by every run end armed or dropped, so a run's end that fires late, for a run or seek since superseded, does nothing.
    @ObservationIgnored private var armed = 0
    @ObservationIgnored private var status: AnyObject?
    @ObservationIgnored private var opening = 0
    /// The page that loaded the recording: a page going away lets go only of its own, never one another page loaded since.
    @ObservationIgnored private var owner: UUID?
    init(config: PlaybackConfig, lines: @escaping @MainActor () -> [NoteLine]) { self.config = config; self.lines = lines }

    /// Loads note `id`'s kept tracks as one: each an audio track of a composition from the start, which AVFoundation plays
    /// mixed, at the speed chosen with the pitch kept. A track that cannot be read is left out and the page says only part of
    /// the call can be heard; with none readable there is no player and the page says the recording is no longer kept.
    func open(_ id: String, tracks: [URL], owner: UUID? = nil) async {
        close()
        opening += 1
        let token = opening, composition = AVMutableComposition()
        var loaded = 0
        noteID = id; self.owner = owner
        for url in tracks {
            // The asset is held until its track is in the composition: one let go meanwhile stops loading.
            let asset = AVURLAsset(url: url)
            do {
                guard let track = try await asset.loadTracks(withMediaType: .audio).first,
                      let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try target.insertTimeRange(try await track.load(.timeRange), of: track, at: .zero)
                loaded += 1
            } catch { appLog.error("playback-track-unreadable \((error as NSError).code, privacy: .public)") }
            withExtendedLifetime(asset) {}
        }
        guard token == opening, noteID == id else { return }
        guard loaded > 0 else { noteID = nil; unreadable = id; return }
        let item = AVPlayerItem(asset: composition)
        item.audioTimePitchAlgorithm = .timeDomain
        let player = AVPlayer(playerItem: item)
        self.player = player
        attach(player, id: id)
        partial = loaded < tracks.count
    }
    /// Plays through `transport` for note `id`: AVPlayer for the page, a stand-in in tests.
    func attach(_ transport: Transport, id: String) {
        noteID = id; unreadable = nil
        self.transport = transport
        status = transport.watchStatus { [weak self] in Task { @MainActor in self?.statusChanged() } }
    }
    /// The page leaves the note: the player is paused first and let go, with every observer (R2); a page that did not load
    /// it (`owner`) changes nothing.
    func close(owner: UUID? = nil) {
        if let owner, owner != self.owner { return }
        opening += 1
        transport?.pause(); stopWatching(); status = nil
        transport = nil; player = nil; noteID = nil; heard = nil; clip = []; runs = nil; partial = false; unreadable = nil
    }
    /// R2: plays from a line's start; a speaker's runs stop playing in turn.
    func playFrom(_ ms: Int64) { runs = nil; removeRunEnd(); play(at: ms) }
    /// R3: plays a speaker's runs in turn, from the first.
    func playRuns(_ runs: [[Int64]]) {
        guard let first = runs.first else { return }
        self.runs = runs; play(at: first[0])
    }
    /// R4: a line is chosen for the clip, or no longer.
    func toggleClip(_ id: String) { if clip.remove(id) == nil { clip.insert(id) } }
    /// R4: only lines still shown stay chosen, as an edit or Hide filler words can take a chosen line from the transcript.
    func keepClip(_ shown: Set<String>) { if !clip.isSubset(of: shown) { clip.formIntersection(shown) } }
    /// R4: a new transcript, whose lines can reuse the ids, chooses none.
    func clearClip() { if !clip.isEmpty { clip = [] } }

    /// The player's time reached `ms`: the line heard follows, and a speaker's runs go on, jump to the next or stop (R3).
    func reached(_ ms: Int64) {
        let now = heardLine(lines(), at: ms)
        if heard != now { heard = now }
        guard let runs, let transport else { return }
        switch nextRun(runs, at: ms) {
        case .on: watchRunEnd(ms)
        case .to(let next): seek(next); watchRunEnd(next)
        case .stop: self.runs = nil; removeRunEnd(); transport.pause()
        }
    }

    private func play(at ms: Int64) {
        guard let transport else { return }
        seek(ms); start(transport)
        if ticks != nil { watchRunEnd(ms) }
    }
    private func seek(_ ms: Int64) { transport?.seek(to: CMTime(value: ms, timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) }
    /// It started or stopped playing, or its recording failed: the time is watched only while it plays, four times a second
    /// for the line heard and at the end of the run being played, at the playing speed, so another speaker is not heard in
    /// between (R3); a recording that fails lets the player go, and the page says so (R2).
    private func statusChanged() {
        guard let transport else { return }
        if transport.itemFailed { let id = noteID; close(); unreadable = id; return }
        guard transport.timeControlStatus != .paused else { stopWatching(); return }
        guard ticks == nil else { return }
        ticks = transport.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.reached(milliseconds(time)) }
        }
        watchRunEnd(milliseconds(transport.currentTime()))
    }
    /// The end of the run playing at `ms`, armed while the recording plays. It goes on from the player's own time when it
    /// fires, as Apple advises, and one armed before a later run or seek does nothing.
    private func watchRunEnd(_ ms: Int64) {
        removeRunEnd()
        guard let transport, ticks != nil, let run = runs?.first(where: { $0[0] <= ms && ms < $0[1] }) else { return }
        let token = armed
        runEnd = transport.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(value: run[1], timescale: 1000))], queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.armed == token, let transport = self.transport else { return }
                self.reached(milliseconds(transport.currentTime()))
            }
        }
    }
    private func removeRunEnd() {
        armed += 1
        if let runEnd { transport?.removeTimeObserver(runEnd); self.runEnd = nil }
    }
    private func stopWatching() {
        removeRunEnd()
        if let ticks { transport?.removeTimeObserver(ticks); self.ticks = nil }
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

/// R4: a clip's place the panel found free has a file in it by the time the clip is written.
enum ClipError: Error { case exists }
/// Renames a written clip into its place as `renamex_np` does, with its flags; 0 when done, else the error number.
typealias ClipRename = @Sendable (String, String, UInt32) -> Int32
let clipRename: ClipRename = { renamex_np($0, $1, $2) == 0 ? 0 : errno }

/// R4: writes the mix of `tracks` over `span`, to the end of the longer track at most, as a WAV at `out`: mixed `part`
/// samples at a time, so a long clip is never held whole, into a file beside it that then takes its place, so a write that
/// fails leaves an earlier file there as it was. A place the panel found free (`replace` false) is taken only while it still
/// is: a file that appeared there meanwhile, as another save's, is left as it was (`ClipError.exists`), also on a volume that
/// cannot rename only into a free place, where the clip is copied into a file made there only if none is.
nonisolated func writeClip(_ tracks: [FileHandle], span: ClipSpan, part: Int, replace: Bool, to out: URL, rename: ClipRename = clipRename) throws {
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
        let failed = rename(temp.path, out.path, replace ? 0 : UInt32(RENAME_EXCL))
        if failed == ENOTSUP, !replace { try copyExclusively(temp, to: out); try? FileManager.default.removeItem(at: temp) }
        else if failed != 0 { throw failed == EEXIST ? ClipError.exists : POSIXError(POSIXErrorCode(rawValue: failed) ?? .EIO) }
    } catch {
        try? FileManager.default.removeItem(at: temp)
        throw error
    }
}

/// R4: the written clip copied into a file made at `out` only if none is there; a copy that fails takes away only the file it made.
private nonisolated func copyExclusively(_ temp: URL, to out: URL) throws {
    let fd = Darwin.open(out.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
    guard fd >= 0 else { let code = errno; throw code == EEXIST ? ClipError.exists : POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
        let source = try FileHandle(forReadingFrom: temp)
        defer { try? source.close() }
        while let chunk = try source.read(upToCount: 1 << 20), !chunk.isEmpty { try file.write(contentsOf: chunk) }
        try file.synchronize()
        try file.close()
    } catch {
        try? file.close(); try? FileManager.default.removeItem(at: out)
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
