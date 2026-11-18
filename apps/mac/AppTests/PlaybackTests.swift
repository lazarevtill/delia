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
    try writeClip(openTracks([mic, system]), span: ClipSpan(startMs: 1, endMs: 5), part: 3, to: out)
    let written = try readWav(out)
    #expect(written.header == wavHeader(4) && written.samples == [18, 19, 19, 20])
    try writeClip(openTracks([dir.appending(path: "gone.wav"), system]), span: ClipSpan(startMs: 0, endMs: 1), part: 5, to: out)
    #expect(try readWav(out).samples == Array(repeating: 1, count: 16))
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["clip.wav", "mic.wav", "system.wav"])
    let locked = dir.appending(path: "locked", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
    try writeWav([7], to: locked.appending(path: "clip.wav"))
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
    #expect(throws: (any Error).self) { try writeClip(openTracks([mic]), span: ClipSpan(startMs: 0, endMs: 1), part: 5, to: locked.appending(path: "clip.wav")) }
    #expect(try readWav(locked.appending(path: "clip.wav")).samples == [7])
}

/// A player over two seconds of each track, loaded for note `id`, which never starts.
@MainActor private func loadedPlayer(_ lines: [NoteLine] = []) async throws -> (NotePlayer, URL) {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let mic = dir.appending(path: "mic.wav"), system = dir.appending(path: "system.wav")
    try writeWav(Array(repeating: 0, count: 6 * sampleRate), to: mic); try writeWav(Array(repeating: 0, count: 6 * sampleRate), to: system)
    let player = NotePlayer(config: PlaybackConfig(speeds: [1, 2], clipPartSeconds: 10), lines: { lines })
    var started = 0
    player.start = { _ in started += 1 } // nothing is heard
    await player.open("n", tracks: [mic, system])
    return (player, dir)
}
@MainActor private func at(_ player: NotePlayer, _ ms: Int64) async -> Bool {
    for _ in 0..<200 {
        if let time = player.player?.currentTime(), abs(time.seconds * 1000 - Double(ms)) < 2 { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

// spec: playback R2 R3: a line plays from its start; a speaker's Play starts at their first run, goes on to the next run's start
// when one ends and pauses after the last; playing from a line ends it; the line heard follows the time. The player is never
// started, so nothing is heard
@MainActor @Test(.timeLimit(.minutes(1))) func aSpeakersRunsPlayInTurnAndALinePlaysFromItsStart() async throws {
    let lines = [NoteLine(id: "a", speaker: "me", startMs: 0, endMs: 1500, text: "One"), NoteLine(id: "b", speaker: "p2", startMs: 2000, endMs: 3000, text: "Two")]
    let (player, dir) = try await loadedPlayer(lines)
    defer { player.close(); try? FileManager.default.removeItem(at: dir) }
    #expect(player.player != nil && player.noteID == "n")
    player.playRuns([[1000, 2000], [3000, 4000]])
    #expect(await at(player, 1000))
    player.reached(2000) // the first run ended
    #expect(await at(player, 3000))
    player.reached(4000) // the last run ended: paused
    #expect(player.player?.timeControlStatus == .paused)
    player.reached(5000)
    #expect(await at(player, 3000), "no run is played any more")
    player.playRuns([[1000, 2000]]); player.playFrom(2500); player.reached(2600)
    #expect(await at(player, 2500), "a line's play ended the runs")
    player.reached(2100)
    #expect(player.heard == "b")
    player.reached(1700)
    #expect(player.heard == nil)
    player.toggleClip("a"); player.toggleClip("b"); player.toggleClip("a")
    #expect(player.clip == ["b"])
    player.close(owner: UUID())
    #expect(player.player != nil, "a page that did not load it lets nothing go")
    player.close()
    #expect(player.player == nil && player.noteID == nil && player.clip.isEmpty)
}
