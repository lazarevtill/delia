// A copy of each call's audio in a folder the user chooses (docs/specs/recording.md R47), on the test-only runtime and in
// temporary folders: the copy's sound and name, a name taken, a stopped recording copied and an import not, a folder that
// fails and Try again, and the sweep held off while a copy is written.
import AVFoundation
@testable import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Testing

/// A folder of the test's own, and the choice Settings keeps for it.
private func chosenFolder() throws -> (url: URL, folder: AudioCopyFolder) {
    let url = FileManager.default.temporaryDirectory.appending(path: "copies-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return (url, try #require(AudioCopyFolder(url.bookmarkData())))
}
private func files(_ url: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }

/// A processing note "1" with both sources' WAVs, `samples` long: a tone on the microphone in the first half, and on the call's
/// sound in the second.
private func recordedNote(_ store: NoteStore, samples: Int = 32000) async throws -> StoredNote {
    var note = try await store.create(startMs: 1, title: "Weekly sync", startLocal: "2026-12-01 09:30", status: .processing)
    note.header.recorded = [.microphone, .system]; note.header.stopSamples = samples
    try await store.save(note)
    for (source, heard) in [(CaptureSource.microphone, 0..<samples / 2), (.system, samples / 2..<samples)] {
        let tone = (0..<samples).map { heard.contains($0) ? Int16(sin(Double($0) * 0.2) * 8000) : 0 }
        try (wavHeader(samples) + tone.withUnsafeBufferPointer { Data(buffer: $0) }).write(to: store.folder("1").appending(path: source.file))
    }
    return note
}
/// The note's own files, to show a copy changed none of them.
private func noteFiles(_ store: NoteStore) throws -> [Data] {
    try ["note.json", "mic.wav", "system.wav"].map { try Data(contentsOf: store.folder("1").appending(path: $0)) }
}
@MainActor private func waitUntil(_ done: () -> Bool) async throws {
    while !done() { try await Task.sleep(for: .milliseconds(10)) }
}

// The whole call, both sides mixed into one track, named after the note's title and start, a second copy taking the next name;
// an unfinished copy a quit left is Delia's own and goes, and every other file in the folder stays as it was.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyIsTheWholeCallMixedIntoOneTrackNamedAfterTheNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    try Data("mine".utf8).write(to: url.appending(path: "notes.txt"))
    try Data("cut short".utf8).write(to: url.appending(path: ".delia-unfinished-copy-old.m4a"))
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    let note = try await recordedNote(store), before = try noteFiles(store)
    await (try #require(runtime.audioCopies.copy(note.header, to: folder))).value
    let name = "Weekly sync 2026-12-01 09.30.m4a", copy = url.appending(path: name)
    #expect(try files(url) == [name, "notes.txt"] && Data(contentsOf: url.appending(path: "notes.txt")) == Data("mine".utf8))
    let asset = AVURLAsset(url: copy)
    #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    #expect(abs(try await asset.load(.duration).seconds - 2) < 1024.0 / 16000, "the call's length, within an AAC frame")
    let file = try AVAudioFile(forReading: copy)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    let samples = Array(UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))
    func heard(_ range: Range<Int>) -> Bool { samples[range].reduce(0) { $0 + $1 * $1 } / Float(range.count) > 0.01 }
    #expect(file.fileFormat.channelCount == 1 && heard(4000..<12000) && heard(20000..<28000), "both sides, in one track")
    #expect(try noteFiles(store) == before && runtime.audioCopies.failed.isEmpty)
    await (try #require(runtime.audioCopies.copy(note.header, to: folder))).value
    #expect(try files(url) == ["Weekly sync 2026-12-01 09.30 2.m4a", name, "notes.txt"])
}

// spec: recording R47
@Test func aCopysNameHoldsOnlyWhatAFileNameCan() {
    #expect(callCopyName("Q4: plan/budget", startLocal: "2026-12-01 09:30", fallback: "Note") == "Q4- plan-budget 2026-12-01 09.30")
    #expect(callCopyName("..hidden\tcall ", startLocal: "2026-12-01 09:30", fallback: "Note") == "hidden-call 2026-12-01 09.30")
    #expect(callCopyName(" . ", startLocal: "2026-12-01 09:30", fallback: "Note") == "Note 2026-12-01 09.30")
    let long = callCopyName(String(repeating: "é", count: 300), startLocal: "2026-12-01 09:30", fallback: "Note")
    #expect(long.utf8.count <= 200 + " 2026-12-01 09.30".utf8.count && long.hasSuffix(" 2026-12-01 09.30"))
}

// A recording that stops complete is copied once, of its length; with no folder chosen nothing is asked.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func aStoppedRecordingIsCopiedOnceIntoTheChosenFolder() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), controller = runtime.recording, gate = SourceOpenGate()
    controller.allowed = { [.microphone, .system] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source, sounding: true) } }
    controller.record(); try await waitUntil { controller.state == .recording }
    controller.stop(); try await waitUntil { controller.state == .idle }
    #expect(runtime.audioCopies.last == nil, "no folder, no copy")
    try await runtime.appSettings.update { $0.audioCopyFolder = folder.bookmark }
    controller.record(); try await waitUntil { controller.state == .recording }
    try await Task.sleep(for: .milliseconds(300))
    controller.stop(); try await waitUntil { controller.state == .idle }
    await (try #require(runtime.audioCopies.last)).value
    let header = try await controller.store.load(try #require(controller.lastID)).header
    let name = callCopyName(header.title, startLocal: header.startLocal, fallback: S.exportDefaultName()) + ".m4a"
    #expect(try files(url) == [name])
    let seconds = try await AVURLAsset(url: url.appending(path: name)).load(.duration).seconds
    #expect(abs(seconds - Double(try #require(header.stopSamples)) / Double(sampleRate)) < 1024.0 / 16000)
}

// spec: recording R47: an imported file is already the user's, so its note is not copied
@MainActor @Test(.timeLimit(.minutes(1))) func anImportedNoteIsNotCopied() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false)
    try await runtime.appSettings.update { $0.audioCopyFolder = folder.bookmark }
    await runtime.library.reload()
    let sound = dir.root.appending(path: "call.wav")
    let file = try AVAudioFile(forWriting: sound, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                                           AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true])
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8000)); buffer.frameLength = 8000
    try file.write(from: buffer); file.close()
    runtime.importer.add([sound])
    try await waitUntil { runtime.importer.importing == nil && !runtime.library.rows.isEmpty }
    #expect(try runtime.audioCopies.last == nil && files(url).isEmpty)
}

// A folder that cannot be written leaves nothing in it and the note says so; Try again saves the copy once it can be written, and
// the note and its audio stay as they were. A folder that is gone, as on a disk not connected, says so too.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyThatFailsLeavesNothingSaysSoAndTryAgainSavesIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, copies = runtime.audioCopies
    let note = try await recordedNote(store), before = try noteFiles(store)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    await (try #require(copies.copy(note.header, to: folder))).value
    #expect(try copies.failed["1"] == folder && files(url).isEmpty && noteFiles(store) == before)
    #expect(S.noteAudioCopyFailedMac(folder.name) == "Delia couldn't save this call's audio to \(url.lastPathComponent).")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    await (try #require(copies.retry(note.header))).value
    #expect(try copies.failed.isEmpty && files(url) == ["Weekly sync 2026-12-01 09.30.m4a"] && noteFiles(store) == before)
    let (gone, goneFolder) = try chosenFolder()
    try FileManager.default.removeItem(at: gone)
    await (try #require(copies.copy(note.header, to: goneFolder))).value
    #expect(try copies.failed["1"]?.name == gone.lastPathComponent && noteFiles(store) == before)
}

// spec: recording R47: a copy whose last step fails leaves nothing behind, neither its unfinished file nor the name it claimed
@Test func aCopyWhoseLastStepFailsLeavesNothingBehind() throws {
    let (url, _) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let wav = url.appending(path: "mic.wav")
    try (wavHeader(1600) + Data(repeating: 1, count: 3200)).write(to: wav)
    let tracks = try openTracks([wav])
    #expect(throws: (any Error).self) { try writeCallCopy(tracks, part: 16000, in: url, name: "call", rename: { _, _ in EIO }) }
    #expect(try files(url) == ["mic.wav"])
}

// The sweep never takes a note's audio while its copy is being written, also once its run made it ready; the copy ends with a
// sweep, which then takes it.
// spec: recording R47 R31
@MainActor @Test(.timeLimit(.minutes(1))) func theSweepNeverTakesANotesAudioWhileItsCopyIsWritten() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    let writing = AsyncGate(), proceed = AsyncGate()
    let copies = AudioCopies(store: store, part: 16000, write: { tracks, part, folder, name in
        await writing.open(); await proceed.wait()
        return try writeCallCopy(tracks, part: part, in: folder, name: name)
    })
    copies.sweep = { _ = try? await store.sweep(budget: 0) }
    let note = try await recordedNote(store)
    let copy = try #require(copies.copy(note.header, to: folder))
    _ = try await store.update("1") { $0.header.status = .ready } // its run made it ready meanwhile
    await writing.wait()
    #expect(try await store.sweep(budget: 0).changed.isEmpty)
    func kept() throws -> Bool { try ["mic.wav", "system.wav"].allSatisfy { FileManager.default.fileExists(atPath: try store.folder("1").appending(path: $0).path) } }
    #expect(try kept())
    await proceed.open(); await copy.value
    #expect(try files(url).count == 1 && !kept(), "the copy is whole, and its own sweep took the audio after it")
}
