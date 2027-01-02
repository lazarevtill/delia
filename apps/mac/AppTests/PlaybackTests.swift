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

// spec: playback R1 R4, recording R31. A link named like the second track must not
// add another file's sound to either playback or a saved clip.
@MainActor @Test func onlyRegularSourcesCanBeHeardAndCopied() async throws {
    let (dir, urls) = try tracks(["mic.wav", "another.wav"])
    defer { try? FileManager.default.removeItem(at: dir) }
    let link = dir.appending(path: "system.wav")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: urls[1])
    let listed = [urls[0], link]
    #expect(try openTracks(listed).count == 1)
    let player = notePlayer()
    await player.open("n", tracks: listed)
    #expect(player.player != nil && player.partial)
    player.close()
    await player.open("m", tracks: [link])
    #expect(player.player == nil && player.unreadable == "m")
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
    let timeline = PlaybackTimeline(lines)
    let player = NotePlayer(config: PlaybackConfig(speeds: [1, 2], clipPartSeconds: 10, timeIntervalMs: 250),
                            lineAt: { _, ms in timeline.line(at: ms) })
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

// spec: playback R2 R3. A periodic callback can already be queued when the player removes its observer.
@MainActor @Test func aLatePlaybackTimeCannotMarkOrStopAnotherRecording() async throws {
    let line = NoteLine(id: "shared", speaker: "me", startMs: 5000, endMs: 6000, text: "Two")
    let player = notePlayer([line]), first = FakeTransport(), next = FakeTransport()
    player.start = { $0.play() }
    player.attach(first, id: "first")
    first.play()
    await turns()
    let stale = try #require(first.periodic.values.first)
    let time = CMTime(value: 5500, timescale: 1000)
    first.pause()
    await turns()
    stale(time)
    #expect(player.heard == nil)
    player.close()
    player.attach(next, id: "second")
    player.playRuns([[0, 1000]])
    await turns()
    stale(time)
    #expect(player.heard == nil && next.timeControlStatus == .playing)
    #expect(next.armed?.ms == 1000 && next.seeks == [0])
    player.close()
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
    let asset = try #require(player.player?.currentItem?.asset)
    let duration = try await asset.load(.duration)
    #expect(duration.seconds >= 6)
    let (singleDir, single) = try tracks(["mic.wav"])
    defer { try? FileManager.default.removeItem(at: singleDir) }
    await player.open("k", tracks: single)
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


// spec: recording R31: More offers Delete audio only for a ready note while a WAV of it is in its folder, its whole audio or a
// file left; never while it records, is written or failed, and never for a note with none there
@MainActor @Test func deleteAudioIsOfferedOnlyForAReadyNoteWithAWavInItsFolder() {
    var header = NoteHeader(id: "1", title: "Call", startMs: 1, startLocal: "2026-11-30 09:00")
    header.recorded = [.microphone, .system]; header.endMs = 2
    for status in [NoteStatus.recording, .processing, .failed, .ready] {
        header.status = status
        #expect(deleteAudioOffered(header, onDisk: true) == (status == .ready) && !deleteAudioOffered(header, onDisk: false), "\(status)")
    }
}

// Delete audio through the app's runtime, one test at a time (each builds a whole runtime). Nothing is heard and nothing goes to
// the user's Trash: the runtime's store moves into a folder of the test's own.
@MainActor @Suite(.serialized) struct DeleteAudio {
    /// A ready recorded note at `startMs` with a second of silence for each of `wavs`, and its folder.
    private func recorded(_ store: NoteStore, startMs: Int64, wavs: [CaptureSource] = CaptureSource.allCases,
                          status: NoteStatus = .ready) async throws -> (String, URL) {
        var note = try await store.create(startMs: startMs, title: "Call", startLocal: "2026-11-30 09:00", status: .ready)
        note.header.recorded = [.microphone, .system]; note.header.endMs = startMs + 1000; note.header.stopSamples = sampleRate
        note.header.status = status
        note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 900, text: "We ship.")]
        let id = try await store.save(note).header.id, folder = try store.folder(id)
        for source in wavs { try writeWav(Array(repeating: 0, count: sampleRate), to: folder.appending(path: source.file)) }
        return (id, folder)
    }
    private func there(_ folder: URL) -> [String] { CaptureSource.allCases.map(\.file).filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) } }

    // spec: recording R31: the click lets the player go first when it has the note, before anything moves, and leaves it when it
    // has another; the WAVs go to the Trash, the notes list's row and the page lose the audio at once, and the page says so,
    // which VoiceOver hears
    @Test(.timeLimit(.minutes(1))) func deleteAudioLetsThePlayerGoFirstAndTheNoteLosesItsAudio() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        let (a, folder) = try await recorded(store, startMs: 1000)
        await runtime.library.reload(); await runtime.library.select(a)
        try await waitUntil { runtime.transcription.availability[a] == true }
        #expect(runtime.library.rows.first { $0.id == a }?.audioKept == true)
        var heard: [String] = []
        runtime.ui.announce = { heard.append($0) }
        let fake = FakeTransport()
        runtime.player.attach(fake, id: a)
        let deleting = deleteAudio(a, runtime: runtime)
        #expect(runtime.player.noteID == nil && fake.watch == nil, "the player lets go at the click, before the store is asked")
        await deleting.value
        #expect(there(folder).isEmpty && runtime.ui.audioOnDisk[a] == false)
        #expect(runtime.library.rows.first { $0.id == a }?.audioKept == false && runtime.transcription.availability[a] == false)
        #expect(runtime.ui.noteMessage == S.playbackAudioDeletedMac() && heard == [S.playbackAudioDeletedMac()])
        #expect(try await store.load(a).body.lines.map(\.text) == ["We ship."], "the transcript stays")
        // The player has another note: it stays.
        let (b, _) = try await recorded(store, startMs: 2000)
        await runtime.library.select(b)
        let other = FakeTransport()
        runtime.player.attach(other, id: a)
        await deleteAudio(b, runtime: runtime).value
        #expect(runtime.player.noteID == a && other.watch != nil && runtime.transcription.availability[b] == false)
    }

    // spec: recording R31: a move that fails says so, what moved stays moved and the audio still kept stays kept; a note no longer
    // ready is refused with the page's word for a note that changed; each is heard; and a page showing another note by then says
    // and announces nothing of it
    @Test(.timeLimit(.minutes(1))) func deleteAudioSaysWhenAMoveFailsOrTheNoteChanged() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        let (kept, folder) = try await recorded(store, startMs: 1000)
        let (writing, _) = try await recorded(store, startMs: 2000, status: .processing)
        await runtime.library.reload(); await runtime.library.select(kept)
        try await waitUntil { runtime.transcription.availability[kept] == true }
        var heard: [String] = []
        runtime.ui.announce = { heard.append($0) }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) // no file can leave it
        await deleteAudio(kept, runtime: runtime).value
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(runtime.ui.noteMessage == S.playbackDeleteAudioFailedMac() && heard == [S.playbackDeleteAudioFailedMac()])
        #expect(there(folder).count == 2 && runtime.ui.audioOnDisk[kept] == true && runtime.transcription.availability[kept] == true)
        await runtime.library.select(writing)
        await deleteAudio(writing, runtime: runtime).value
        #expect(runtime.ui.noteMessage == S.noteChanged() && heard.last == S.noteChanged() && heard.count == 2)
        runtime.ui.noteMessage = "This page's line"
        await deleteAudio(kept, runtime: runtime).value // the page shows the note being written
        #expect(runtime.ui.noteMessage == "This page's line" && heard.count == 2 && there(folder).isEmpty)
        // spec: recording R31: a Delete audio that finds nothing there, as a second click or files gone meanwhile, says nothing,
        // takes away what an earlier click said, and takes the item and the leftover line away
        await runtime.library.select(kept)
        runtime.ui.noteMessage = S.playbackDeleteAudioFailedMac(); runtime.ui.audioOnDisk[kept] = true // as before the files went
        await deleteAudio(kept, runtime: runtime).value
        #expect(runtime.ui.noteMessage.isEmpty && heard.count == 2 && runtime.ui.audioOnDisk[kept] == false)
    }

    // spec: recording R31 note R17: while a failed Stop still holds the note's capture, Delete audio is off with Move to Trash's
    // reason, and a click moves nothing, leaves the player, and says that reason, which VoiceOver hears
    @Test(.timeLimit(.minutes(1))) func deleteAudioMovesNothingWhileAFailedStopHoldsTheCapture() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        let (id, folder) = try await recorded(store, startMs: 1000)
        await runtime.library.reload(); await runtime.library.select(id)
        try await waitUntil { runtime.transcription.availability[id] == true }
        var heard: [String] = []
        runtime.ui.announce = { heard.append($0) }
        runtime.library.captureRetained = { $0 == id } // as a failed Stop leaves it until the next Record finishes it
        #expect(deleteAudioRefusal(id, library: runtime.library) == S.noteTrashSaving())
        let fake = FakeTransport()
        runtime.player.attach(fake, id: id)
        await deleteAudio(id, runtime: runtime).value
        #expect(there(folder).count == 2 && runtime.player.noteID == id && fake.watch != nil)
        #expect(runtime.ui.noteMessage == S.noteTrashSaving() && heard == [S.noteTrashSaving()] && runtime.transcription.availability[id] == true)
        runtime.library.captureRetained = { _ in false }
        #expect(deleteAudioRefusal(id, library: runtime.library) == nil)
    }

    // spec: recording R31: where the player would be, a ready note with one of its WAVs left says part of its audio is still on
    // this Mac, until Delete audio takes it; and the page's player opens again over audio a failed move left whole. In a window of
    // the test process, off screen; no input is sent.
    @Test(.timeLimit(.minutes(1))) func theLeftoverLineGoesWithDeleteAudioAndThePlayerComesBackAfterAFailedMove() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        let (left, _) = try await recorded(store, startMs: 1000, wavs: [.microphone])
        let (whole, folder) = try await recorded(store, startMs: 2000)
        await runtime.library.reload(); await runtime.library.select(left)
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NotePage(runtime: runtime, library: runtime.library))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless()
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        let shows = { (text: String) in UIRunCheckRules.shows(accessibilityNodes(window), text) }
        try await waitUntil { shows(S.playbackAudioLeftMac()) && !shows(S.playbackGone()) }
        await deleteAudio(left, runtime: runtime).value
        try await waitUntil { !shows(S.playbackAudioLeftMac()) && shows(S.playbackGone()) }
        await runtime.library.select(whole)
        try await waitUntil { runtime.player.noteID == whole && runtime.player.player != nil }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let deleting = deleteAudio(whole, runtime: runtime)
        #expect(runtime.player.noteID == nil)
        await deleting.value
        try await waitUntil { runtime.player.noteID == whole && runtime.player.player != nil }
        #expect(!shows(S.playbackAudioLeftMac()) && there(folder).count == 2)
    }

    // spec: recording R31: a Delete audio whose result lands while another note shows leaves that note's player as it is: the same
    // player at its place, with its lines chosen for a clip. In a window of the test process, off screen; no input is sent.
    @Test(.timeLimit(.minutes(1))) func aDeleteAudioLandingWhileAnotherNoteShowsLeavesItsPlayer() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        runtime.player.start = { _ in } // nothing is heard
        let (a, _) = try await recorded(store, startMs: 1000)
        let (b, _) = try await recorded(store, startMs: 2000)
        await runtime.library.reload(); await runtime.library.select(b)
        let window = page(runtime); defer { window.close() }
        try await waitUntil { runtime.player.noteID == b && runtime.player.player != nil }
        let shown = try #require(runtime.player.player)
        runtime.player.toggleClip("l1")
        await deleteAudio(a, runtime: runtime).value
        try await Task.sleep(for: .milliseconds(500)) // the page's tasks run on what changed
        #expect(runtime.player.player === shown && runtime.player.noteID == b && runtime.player.clip == ["l1"])
        #expect(runtime.transcription.availability[a] == false)
    }

    // spec: recording R31: a sweep that takes a note's last leftover WAV while its page shows takes the leftover line away, though
    // its audio was not kept before either. In a window of the test process, off screen; no input is sent.
    @Test(.timeLimit(.minutes(1))) func aSweepThatTakesTheLastLeftoverTakesItsLineAway() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        let (left, folder) = try await recorded(store, startMs: 1000, wavs: [.microphone])
        await runtime.library.reload(); await runtime.library.select(left)
        let window = page(runtime); defer { window.close() }
        let shows = { (text: String) in UIRunCheckRules.shows(accessibilityNodes(window), text) }
        try await waitUntil { shows(S.playbackAudioLeftMac()) && runtime.transcription.availability[left] == false }
        runtime.recording.retentionLimits = { (0, nil) } // every ready note's audio goes
        await runtime.recording.sweepAudio()
        #expect(there(folder).isEmpty)
        try await waitUntil { !shows(S.playbackAudioLeftMac()) && shows(S.playbackGone()) && runtime.ui.audioOnDisk[left] == false }
    }

    /// The note page of the note selected, in a window of the test process, off screen; no input is sent.
    private func page(_ runtime: AppRuntime) -> NSWindow {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NotePage(runtime: runtime, library: runtime.library))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless()
        NSApp.finishLaunching(); askOwnAccessibility()
        return window
    }
}
