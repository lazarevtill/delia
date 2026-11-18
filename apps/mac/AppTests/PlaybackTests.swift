// Playback on the note page (docs/specs/playback.md): a clip written from WAV files, a speaker's runs and the line heard
// over a player that is never started, and the page's player, Play and Save clip. Nothing is heard: every test holds the
// player's start, and the files are made here.
import AppKit
import AVFoundation
import DeliaCore
import DeliaStore
import Foundation
import SwiftUI
import Testing

/// A 16 kHz mono 16-bit WAV of `samples` at `url`.
func writeWav(_ samples: [Int16], to url: URL) throws {
    try (wavHeader(samples.count) + samples.map(\.littleEndian).withUnsafeBufferPointer { Data(buffer: $0) }).write(to: url)
}
private func readWav(_ url: URL) throws -> (header: Data, samples: [Int16]) {
    let data = try Data(contentsOf: url)
    let samples = data.dropFirst(44).withUnsafeBytes { b in (0..<b.count / 2).map { Int16(littleEndian: b.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) } }
    return (data.prefix(44), samples)
}

// spec: playback R4: a clip is the mix of the tracks from its start to its end, to the end of the longer track at most, written
// part by part beside its place and then in it; a track that is not there is silence, and a write that fails leaves an earlier
// file as it was
@MainActor @Test func aClipIsTheMixOfItsSpanWrittenBesideThenInPlace() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let mic = dir.appending(path: "mic.wav"), system = dir.appending(path: "system.wav"), out = dir.appending(path: "clip.wav")
    try writeWav(Array(1...20), to: mic); try writeWav(Array(repeating: 1, count: 18), to: system)
    try writeClip(openTracks([mic, system]), span: ClipSpan(startMs: 1, endMs: 5), part: 3, replace: false, to: out)
    let written = try readWav(out)
    #expect(written.header == wavHeader(4) && written.samples == [18, 19, 19, 20])
    try writeClip(openTracks([dir.appending(path: "gone.wav"), system]), span: ClipSpan(startMs: 0, endMs: 1), part: 5, replace: true, to: out)
    #expect(try readWav(out).samples == Array(repeating: 1, count: 16))
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["clip.wav", "mic.wav", "system.wav"])
    let locked = dir.appending(path: "locked", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
    try writeWav([7], to: locked.appending(path: "clip.wav"))
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
    #expect(throws: (any Error).self) { try writeClip(openTracks([mic]), span: ClipSpan(startMs: 0, endMs: 1), part: 5, replace: true, to: locked.appending(path: "clip.wav")) }
    #expect(try readWav(locked.appending(path: "clip.wav")).samples == [7])
}

/// A player for the tests, over the given lines, whose start is held so nothing is heard.
@MainActor private func notePlayer(_ lines: [NoteLine] = []) -> NotePlayer {
    let player = NotePlayer(config: PlaybackConfig(speeds: [1, 2], clipPartSeconds: 10, timeIntervalMs: 250), lines: { lines })
    player.start = { _ in } // nothing is heard
    return player
}
/// A folder with WAVs of `seconds` of silence for each name, and the files that are not WAVs.
private func tracks(_ names: [String], seconds: Int = 6, unreadable: [String] = []) throws -> (URL, [URL]) {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let urls = names.map { dir.appending(path: $0) }
    for url in urls {
        if unreadable.contains(url.lastPathComponent) { try Data(repeating: 7, count: 4096).write(to: url) }
        else { try writeWav(Array(repeating: 0, count: seconds * sampleRate), to: url) }
    }
    return (dir, urls)
}

/// AVPlayer's part a test drives itself: what it was asked to play, pause and seek to, and the observers it holds, whose
/// callbacks the test runs. Nothing is heard.
final class FakeTransport: Transport {
    var timeControlStatus: AVPlayer.TimeControlStatus = .paused
    var itemFailed = false
    var ms: Int64 = 0
    var seeks: [Int64] = []
    private var next = 0
    var periodic: [Int: @Sendable (CMTime) -> Void] = [:]
    var boundaries: [Int: (ms: Int64, fire: @Sendable () -> Void)] = [:]
    /// The status watcher, held weakly as the player's token is: the player letting it go stops the watch.
    final class Watch { let changed: @Sendable () -> Void; init(_ changed: @escaping @Sendable () -> Void) { self.changed = changed } }
    weak var watch: Watch?
    var observers: Int { periodic.count + boundaries.count }
    func currentTime() -> CMTime { CMTime(value: ms, timescale: 1000) }
    func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) { ms = time.value * 1000 / Int64(time.timescale); seeks.append(ms) }
    func play() { timeControlStatus = .playing; watch?.changed() }
    func pause() { timeControlStatus = .paused; watch?.changed() }
    func addPeriodicTimeObserver(forInterval interval: CMTime, queue: DispatchQueue?, using block: @escaping @Sendable (CMTime) -> Void) -> Any {
        next += 1; periodic[next] = block; return next
    }
    func addBoundaryTimeObserver(forTimes times: [NSValue], queue: DispatchQueue?, using block: @escaping @Sendable () -> Void) -> Any {
        next += 1; boundaries[next] = (times[0].timeValue.value, block); return next
    }
    func removeTimeObserver(_ observer: Any) { if let id = observer as? Int { periodic[id] = nil; boundaries[id] = nil } }
    func watchStatus(_ changed: @escaping @Sendable () -> Void) -> AnyObject { let watch = Watch(changed); self.watch = watch; return watch }
    /// The boundary armed now, at most one.
    var armed: (ms: Int64, fire: @Sendable () -> Void)? { boundaries.values.first }
}
/// Lets the player's hops to the main actor run.
@MainActor private func turns() async { for _ in 0..<5 { await Task.yield() } }

// spec: playback R2 R3: over a transport the test drives: a speaker's Play seeks to their first run and starts; the time is watched
// only while it plays, with the run's end armed; at a run's end it goes on to the next run's start, from the player's own time, so
// a late or superseded end never seeks back; a pause leaves no observer; after the last run it pauses with none left; playing from
// a line ends the runs; the line heard follows the time; and the page going lets the player go, paused, with no watch left
@MainActor @Test func aSpeakersPlayGoesRunToRunAndLeavesNoObserverAtRest() async throws {
    let lines = [NoteLine(id: "a", speaker: "me", startMs: 0, endMs: 1500, text: "One"), NoteLine(id: "b", speaker: "p2", startMs: 5000, endMs: 6000, text: "Two")]
    let player = notePlayer(lines), fake = FakeTransport()
    player.start = { $0.play() }
    player.attach(fake, id: "n")
    #expect(fake.observers == 0 && fake.watch != nil, "at rest: no time observer")
    player.playRuns([[1000, 2000], [5000, 6000], [8000, 9000]])
    await turns()
    #expect(fake.seeks == [1000] && fake.timeControlStatus == .playing && fake.periodic.count == 1 && fake.armed?.ms == 2000)
    let late = try #require(fake.armed?.fire)
    fake.ms = 2000; late() // the first run's end
    await turns()
    #expect(fake.seeks == [1000, 5000] && fake.armed?.ms == 6000)
    fake.ms = 8500 // the reader drags into the third run
    late() // a late end of the first run, superseded
    fake.armed?.fire() // the second run's end, arriving after the drag
    await turns()
    #expect(fake.seeks == [1000, 5000] && fake.armed?.ms == 9000, "never back to an earlier run")
    fake.periodic.values.first?(CMTime(value: 5500, timescale: 1000))
    #expect(player.heard == "b")
    fake.pause()
    await turns()
    #expect(fake.observers == 0, "paused: no time observer")
    fake.play()
    await turns()
    #expect(fake.periodic.count == 1 && fake.armed?.ms == 9000)
    fake.ms = 9000; fake.armed?.fire() // the last run's end
    await turns()
    #expect(fake.timeControlStatus == .paused && fake.observers == 0, "after the last run: paused, nothing watched")
    player.playRuns([[1000, 2000]]); player.playFrom(3000)
    await turns()
    #expect(fake.seeks.last == 3000 && fake.boundaries.isEmpty, "a line's play ends the runs")
    player.close(owner: UUID())
    #expect(player.transport != nil, "a page that did not load it lets nothing go")
    player.toggleClip("a")
    player.close() // the page going, or the audio
    #expect(fake.timeControlStatus == .paused && fake.observers == 0 && fake.watch == nil)
    #expect(player.transport == nil && player.noteID == nil && player.clip.isEmpty)
}

// spec: playback R2: a recording that fails once loaded lets the player go and the page says the audio is no longer kept
@MainActor @Test func aRecordingThatFailsLetsThePlayerGo() async throws {
    let player = notePlayer(), fake = FakeTransport()
    player.attach(fake, id: "n")
    fake.itemFailed = true; fake.watch?.changed()
    await turns()
    #expect(player.transport == nil && player.unreadable == "n" && fake.watch == nil)
}

// spec: playback R2: tracks that cannot be read give no player and the page says so; with one track readable the player plays it
// and says only part of the call can be heard
@MainActor @Test(.timeLimit(.minutes(1))) func unreadableTracksGiveNoPlayerAndOneReadableTrackPlaysPart() async throws {
    let (dir, urls) = try tracks(["mic.wav", "system.wav"], unreadable: ["mic.wav", "system.wav"])
    defer { try? FileManager.default.removeItem(at: dir) }
    let player = notePlayer()
    await player.open("n", tracks: urls)
    #expect(player.player == nil && player.unreadable == "n")
    let (other, half) = try tracks(["mic.wav", "system.wav"], unreadable: ["system.wav"])
    defer { try? FileManager.default.removeItem(at: other) }
    await player.open("m", tracks: half)
    #expect(player.player != nil && player.partial && player.unreadable == nil)
    #expect((player.player?.currentItem?.asset.duration.seconds ?? 0) >= 6)
    await player.open("k", tracks: try tracks(["mic.wav"]).1)
    #expect(player.player != nil && !player.partial)
    player.close()
}

// spec: playback R4: a clip saved to a place the panel found free never replaces a file that appeared there meanwhile, as when two
// saves chose it: one is written and the other refused, the first's file as it was; a place the panel confirmed replacing is
// replaced
@MainActor @Test func aClipNeverReplacesAFileThatAppearedMeanwhile() throws {
    let (dir, urls) = try tracks(["mic.wav"])
    defer { try? FileManager.default.removeItem(at: dir) }
    let out = dir.appending(path: "clip.wav")
    try writeClip(openTracks(urls), span: ClipSpan(startMs: 0, endMs: 1), part: 5, replace: false, to: out)
    #expect(throws: ClipError.exists) { try writeClip(openTracks(urls), span: ClipSpan(startMs: 0, endMs: 2), part: 5, replace: false, to: out) }
    #expect(try readWav(out).samples.count == 16, "the first clip as it was")
    try writeClip(openTracks(urls), span: ClipSpan(startMs: 0, endMs: 2), part: 5, replace: true, to: out)
    #expect(try readWav(out).samples.count == 32)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["clip.wav", "mic.wav"])
}

// spec: playback R4: a finished clip is published from its unfinished file beside its place, never written at the place itself:
// where a volume cannot rename only into a free place, it is linked there, which never replaces a file; a file there by then is left
// as it was; and where neither can be done, the save is refused with the place untouched. Only Delia's own unfinished file is ever
// removed, and one an earlier save left, as at Quit, goes at the next save
@MainActor @Test func aClipIsPublishedOnlyFromItsUnfinishedFileAndNeverOverAFile() throws {
    let (dir, urls) = try tracks(["mic.wav"])
    defer { try? FileManager.default.removeItem(at: dir) }
    let out = dir.appending(path: "clip.wav"), leftover = dir.appending(path: unfinishedClip + "old-clip.wav")
    try Data([1, 2, 3]).write(to: leftover)
    removeUnfinishedClips(in: dir) // as the next save does
    let noExclusive: ClipRename = { from, to, flags in flags == 0 ? clipRename(from, to, flags) : ENOTSUP }
    try writeClip(openTracks(urls), span: ClipSpan(startMs: 0, endMs: 1), part: 5, replace: false, to: out, rename: noExclusive)
    #expect(try readWav(out).header == wavHeader(16) && readWav(out).samples.count == 16, "linked into place")
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["clip.wav", "mic.wav"], "the unfinished files gone")
    #expect(throws: ClipError.exists) { try writeClip(openTracks(urls), span: ClipSpan(startMs: 0, endMs: 2), part: 5, replace: false, to: out, rename: noExclusive) }
    #expect(try readWav(out).samples.count == 16, "a file there as it was")
    let other = dir.appending(path: "other.wav")
    #expect(throws: ClipError.unsupported) {
        try writeClip(openTracks(urls), span: ClipSpan(startMs: 0, endMs: 1), part: 5, replace: false, to: other, rename: noExclusive, link: { _, _ in ENOTSUP })
    }
    #expect(!FileManager.default.fileExists(atPath: other.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["clip.wav", "mic.wav"])
}

// spec: playback R4: a clip takes only the tracks the player can read, each a WAV of the recording's own kind: one that is not
// is left out, as the player leaves it out, and with none the clip is refused
@MainActor @Test func aClipLeavesOutATrackThatIsNotAWavOfTheRecording() throws {
    let (dir, urls) = try tracks(["mic.wav", "system.wav"], seconds: 1, unreadable: ["system.wav"])
    defer { try? FileManager.default.removeItem(at: dir) }
    let readable = try openTracks(urls)
    #expect(readable.count == 1)
    let out = dir.appending(path: "clip.wav")
    try writeClip(readable, span: ClipSpan(startMs: 0, endMs: 2), part: 5, replace: false, to: out)
    #expect(try readWav(out).samples == Array(repeating: 0, count: 32), "the silent track alone, nothing of the other")
    #expect(try openTracks([urls[1]]).isEmpty)
}

// spec: playback R2: the player's time is looked at `timeIntervalMs` apart while it plays, from `playback.json`, whose values are
// checked at launch
@Test func thePlaybackSettingsAreChecked() throws {
    let shared = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared")
    let config = try JSONDecoder().decode(PlaybackConfig.self, from: Data(contentsOf: shared.appending(path: "config/playback.json")))
    #expect(config.timeIntervalMs == 250)
    try config.validate()
    #expect(throws: (any Error).self) { try PlaybackConfig(speeds: [1], clipPartSeconds: 10, timeIntervalMs: 0).validate() }
    #expect(throws: (any Error).self) { try PlaybackConfig(speeds: [], clipPartSeconds: 10, timeIntervalMs: 250).validate() }
    #expect(throws: (any Error).self) { try PlaybackConfig(speeds: [1], clipPartSeconds: 0, timeIntervalMs: 250).validate() }
}

// spec: playback R4: the save panel's answer is taken as it closes: a place it found free is a new file, and only a place it asked
// about and the user confirmed replacing is replaced; a cancel is nothing
@MainActor @Test func theSavePanelsAnswerIsTakenAsItCloses() throws {
    let (dir, _) = try tracks([])
    defer { try? FileManager.default.removeItem(at: dir) }
    let free = dir.appending(path: "new.wav"), taken = dir.appending(path: "old.wav")
    try writeWav([1], to: taken)
    #expect(clipPlace(.OK, free) == ClipPlace(url: free, replace: false))
    #expect(clipPlace(.OK, taken) == ClipPlace(url: taken, replace: true))
    #expect(clipPlace(.cancel, free) == nil && clipPlace(.OK, nil) == nil)
}

