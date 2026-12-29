// A copy of each call's audio in a folder the user chooses (docs/specs/recording.md R47), on the test-only runtime and in
// temporary folders: the copy's sound and name, a user's file of that name, a stopped and a recovered recording copied and an
// import, a retry or a relaunch not copying again, a folder that fails, is gone, in a Trash or renamed, Try again, the copies
// owed across a relaunch, Stop saving copies, one copy at a time at background priority, a volume without an exclusive
// rename, and the sweep held off while a copy is owed.
import AVFoundation
@testable import DeliaAudio
import DeliaCore
import DeliaNotes
import DeliaSpeech
import DeliaStore
import Foundation
import Synchronization
import Testing

private let day: Int64 = 86_400_000

/// A folder of the test's own, and the choice Settings keeps for it.
private func chosenFolder() throws -> (url: URL, folder: AudioCopyFolder) {
    let url = FileManager.default.temporaryDirectory.appending(path: "copies-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return (url, try #require(AudioCopyFolder(url.bookmarkData())))
}
private func files(_ url: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }
/// A WAV of the recording's kind: `count` samples, a tone over `heard`.
private func wav(_ count: Int, heard: Range<Int>) -> Data {
    let tone = (0..<count).map { heard.contains($0) ? Int16(sin(Double($0) * 0.2) * 8000) : 0 }
    return wavHeader(count) + tone.withUnsafeBufferPointer { Data(buffer: $0) }
}

/// A note started at `start`, with both sources' WAVs: the microphone `mic` samples, a tone in its first half second, and the
/// call's sound `system` samples, a tone after the first second.
@discardableResult private func recordedNote(_ store: NoteStore, start: Int64 = 1, status: NoteStatus = .processing,
                                             mic: Int = 32000, system: Int = 32000) async throws -> StoredNote {
    var note = try await store.create(startMs: start, title: "Weekly sync", startLocal: "2026-12-01 09:30", status: status)
    note.header.recorded = [.microphone, .system]; note.header.stopSamples = max(mic, system)
    try await store.save(note)
    let folder = try store.folder(note.header.id)
    try wav(mic, heard: 0..<8000).write(to: folder.appending(path: "mic.wav"))
    try wav(system, heard: 16000..<system).write(to: folder.appending(path: "system.wav"))
    return note
}
/// The note's own files, to show a copy changed none of them.
private func noteFiles(_ store: NoteStore, _ id: String = "1") throws -> [Data] {
    try ["note.json", "mic.wav", "system.wav"].map { try Data(contentsOf: store.folder(id).appending(path: $0)) }
}
private func hasAudio(_ store: NoteStore, _ id: String) throws -> Bool {
    try ["mic.wav", "system.wav"].allSatisfy { FileManager.default.fileExists(atPath: try store.folder(id).appending(path: $0).path) }
}
/// The settings file as the next launch reads it, once Delia's own saves asked for so far ended.
@MainActor private func saved(_ runtime: AppRuntime, _ dir: DataDir) async -> MacSettings {
    await runtime.appSettings.settle()
    return AppSettings(dir: dir).value
}

// The whole call, both sides mixed into one track as long as the longer one, named after the note's title and start; a file of
// the user's with that name keeps its bytes and the copy takes ` 2`. Only this install's unfinished copies, and another's older
// than a day, go, never a folder or another file.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyIsTheWholeCallMixedIntoOneTrackBesideTheUsersOwnFiles() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    #expect(await runtime.audioCopies.choose(folder.bookmark))
    let name = "Weekly sync 2026-12-01 09.30"
    try Data("mine".utf8).write(to: url.appending(path: name + ".m4a"))
    try Data("notes".utf8).write(to: url.appending(path: "notes.txt"))
    let note = try await recordedNote(store, mic: 16000, system: 32000), before = try noteFiles(store)
    let writer = try #require(runtime.appSettings.value.audioCopyWriter, "this install's mark, saved with the folder")
    // This install's leftover, another install's fresh and stale ones, and a folder of that name.
    let own = url.appending(path: ".delia-unfinished-copy-\(writer)-old.m4a"), fresh = url.appending(path: ".delia-unfinished-copy-other-new.m4a")
    let stale = url.appending(path: ".delia-unfinished-copy-other-old.m4a"), folderLike = url.appending(path: ".delia-unfinished-copy-dir")
    for file in [own, fresh, stale] { try Data("cut short".utf8).write(to: file) }
    try FileManager.default.createDirectory(at: folderLike, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 86_400)], ofItemAtPath: stale.path)
    await (try #require(runtime.audioCopies.copy(note.header))).value
    #expect(try files(url) == [".delia-unfinished-copy-dir", ".delia-unfinished-copy-other-new.m4a", name + " 2.m4a", name + ".m4a", "notes.txt"])
    #expect(try Data(contentsOf: url.appending(path: name + ".m4a")) == Data("mine".utf8), "the user's file keeps its bytes")
    let copy = url.appending(path: name + " 2.m4a"), asset = AVURLAsset(url: copy)
    #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    #expect(abs(try await asset.load(.duration).seconds - 2) < 1024.0 / 16000, "as long as the longer track, within an AAC frame")
    let file = try AVAudioFile(forReading: copy)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    let samples = Array(UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))
    func heard(_ range: Range<Int>) -> Bool { samples[range].reduce(0) { $0 + $1 * $1 } / Float(range.count) > 0.01 }
    #expect(file.fileFormat.channelCount == 1 && heard(1000..<7000) && heard(20000..<30000), "both sides, in one track")
    #expect(try noteFiles(store) == before && runtime.audioCopies.failed.isEmpty)
    #expect(await saved(runtime, dir).audioCopiesOwed.isEmpty, "owed until it is in the folder, and no longer")
    #expect(copyIsWhole(copy, frames: 32000))
    let cut = url.appending(path: "cut.m4a")
    try Data(try Data(contentsOf: copy).prefix(600)).write(to: cut)
    #expect(!copyIsWhole(cut, frames: 32000), "a copy whose end never landed is not whole")
}

// spec: recording R47
@Test func aCopysNameHoldsOnlyWhatAnyDiskTakes() {
    #expect(callCopyName("Q4: plan/budget", startLocal: "2026-12-01 09:30", fallback: "Note") == "Q4- plan-budget 2026-12-01 09.30")
    #expect(callCopyName("Ready? \"A\" *B* <C> |D| \\E", startLocal: "2026-12-01 09:30", fallback: "Note")
            == "Ready- -A- -B- -C- -D- -E 2026-12-01 09.30")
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
    #expect(await runtime.audioCopies.choose(folder.bookmark))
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
    #expect(await runtime.audioCopies.choose(folder.bookmark))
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

// A folder that cannot be written leaves nothing in it and the note says so; the copy stays owed and its audio held, also over
// the days kept, until Try again saves it once the folder can be written, which lets the audio go to the sweep the app wires. A
// folder that is gone, or in a Trash, fails the same way; one renamed takes the copy, and Settings learns its new name.
// spec: recording R47 R43
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyThatFailsStaysOwedAndHeldUntilTryAgainSavesIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, copies = runtime.audioCopies
    try await runtime.appSettings.update { $0.keepAudioDays = 30 }
    #expect(await copies.choose(folder.bookmark))
    let old = nowMs() - 40 * day, id = String(old)
    let note = try await recordedNote(store, start: old, status: .ready), before = try noteFiles(store, id)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    await (try #require(copies.copy(note.header))).value
    #expect(try copies.failed[id] == folder && files(url).isEmpty && noteFiles(store, id) == before)
    let messages = S.each { S.noteAudioCopyFailed(folder.name) }
    #expect(messages.allSatisfy { $0.contains(url.lastPathComponent) })
    #expect(messages.first == "Delia couldn't save this call's audio to \(url.lastPathComponent).")
    await runtime.recording.sweepAudio()
    let owedThen = await saved(runtime, dir).audioCopiesOwed
    #expect(try hasAudio(store, id) && owedThen == [id], "owed and held, past the days kept")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    await (try #require(copies.retry(note.header))).value
    #expect(try copies.failed.isEmpty && files(url) == ["Weekly sync 2026-12-01 09.30.m4a"])
    #expect(try !hasAudio(store, id) && runtime.transcription.availability[id] == false, "the copy's own sweep took it after")
    #expect(await saved(runtime, dir).audioCopiesOwed.isEmpty)
    // Gone, in a Trash, renamed.
    let second = try await recordedNote(store, start: 5)
    let trash = url.appending(path: ".Trash", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    let (moved, movedFolder) = try chosenFolder()
    try FileManager.default.moveItem(at: moved, to: trash.appending(path: moved.lastPathComponent))
    #expect(await copies.choose(movedFolder.bookmark))
    await (try #require(copies.copy(second.header))).value
    #expect(try copies.failed["5"]?.name == moved.lastPathComponent && files(trash.appending(path: moved.lastPathComponent)).isEmpty,
            "a folder in a Trash is a folder gone")
    let (gone, goneFolder) = try chosenFolder()
    try FileManager.default.removeItem(at: gone)
    #expect(await copies.choose(goneFolder.bookmark)) // asks the copy owed again into it
    await copies.last?.value
    #expect(copies.failed["5"]?.name == gone.lastPathComponent)
    let (renamed, renamedFolder) = try chosenFolder()
    let newName = renamed.deletingLastPathComponent().appending(path: "Calls-" + UUID().uuidString)
    try FileManager.default.moveItem(at: renamed, to: newName); defer { try? FileManager.default.removeItem(at: newName) }
    #expect(await copies.choose(renamedFolder.bookmark))
    await copies.last?.value
    #expect(try copies.failed.isEmpty && files(newName) == ["Weekly sync 2026-12-01 09.30.m4a"])
    await runtime.appSettings.settle()
    #expect(AudioCopyFolder(runtime.appSettings.value.audioCopyFolder)?.name == newName.lastPathComponent, "Settings names it as it is now")
}

// A copy asked for and not made when Delia quit stays owed: the next launch holds its audio from its own sweep, makes it, then lets
// the sweep take it; its own unfinished file goes. One whose audio is gone leaves the list and says so, without Try again; one of
// a note no longer there leaves it silently; one that fails again keeps its line, with Try again.
// spec: recording R47 R43 R22
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyOwedWhenDeliaQuitIsMadeAtTheNextLaunch() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let first = try AppRuntime(dir: dir, reconcileModels: false), store = first.recording.store
    try await first.appSettings.update { $0.keepAudioDays = 30 }
    #expect(await first.audioCopies.choose(folder.bookmark))
    let old = nowMs() - 40 * day
    var owed: [StoredNote] = []
    for offset in Int64(0)..<3 { owed.append(try await recordedNote(store, start: old + offset, status: .ready)) }
    // Copies that never end, as at Quit: the first stops while it writes, its unfinished file left in the folder.
    let stuck = AsyncGate(), never = AsyncGate()
    let quitting = AudioCopies(store: store, settings: first.appSettings, part: 16000, leftoverHours: 24,
                               write: { _, _, _, _, _ in await stuck.open(); await never.wait(); throw CancellationError() })
    for note in owed { quitting.copy(note.header) }
    await stuck.wait()
    let writer = try #require(first.appSettings.value.audioCopyWriter)
    try Data("cut short".utf8).write(to: url.appending(path: ".delia-unfinished-copy-\(writer)-x.m4a"))
    #expect(await saved(first, dir).audioCopiesOwed == owed.map(\.header.id))
    let (kept, gone, deleted) = (owed[0].header.id, owed[1].header.id, owed[2].header.id)
    for source in ["mic.wav", "system.wav"] { try FileManager.default.removeItem(at: store.folder(gone).appending(path: source)) }
    try FileManager.default.removeItem(at: store.folder(deleted))
    let relaunch = try AppRuntime(dir: dir, reconcileModels: false)
    try await relaunch.recording.launch()
    await (try #require(relaunch.audioCopies.last)).value
    #expect(try files(url) == ["Weekly sync 2026-12-01 09.30.m4a"], "made, and its unfinished file gone")
    #expect(try !hasAudio(relaunch.recording.store, kept), "taken by the sweep once its copy was made")
    // The page shows Try again only once the note's audio is known kept (NotePage): selected, it is known gone.
    relaunch.transcription.select(try await relaunch.recording.store.load(gone))
    try await waitUntil { relaunch.transcription.availability[gone] != nil }
    #expect(relaunch.audioCopies.failed[gone] == folder && relaunch.transcription.availability[gone] == false, "said, without Try again")
    let owedAfter = await saved(relaunch, dir).audioCopiesOwed
    #expect(relaunch.audioCopies.failed[deleted] == nil && owedAfter.isEmpty)
}

// A copy that fails stays owed across a relaunch, held from every sweep, and its note says so again, with Try again.
// spec: recording R47 R43
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedCopyIsOwedAndSaidAgainAfterARelaunch() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let first = try AppRuntime(dir: dir, reconcileModels: false)
    try await first.appSettings.update { $0.keepAudioDays = 30 }
    #expect(await first.audioCopies.choose(folder.bookmark))
    let old = nowMs() - 40 * day, id = String(old)
    let note = try await recordedNote(first.recording.store, start: old, status: .ready)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    await (try #require(first.audioCopies.copy(note.header))).value
    let owedThen = await saved(first, dir).audioCopiesOwed
    #expect(first.audioCopies.failed[id] == folder && owedThen == [id])
    let relaunch = try AppRuntime(dir: dir, reconcileModels: false)
    try await relaunch.recording.launch()
    await (try #require(relaunch.audioCopies.last)).value
    #expect(try relaunch.audioCopies.failed[id] == folder && hasAudio(relaunch.recording.store, id))
    #expect(await saved(relaunch, dir).audioCopiesOwed == [id])
}

// Stop saving copies forgets the copies owed, in the same save, and lets their audio go; a copy queued is not written, while the
// one being written ends in its folder.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func stopSavingCopiesForgetsTheCopiesOwedAndStopsTheQueued() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    let writing = AsyncGate(), proceed = AsyncGate()
    let copies = AudioCopies(store: store, settings: runtime.appSettings, part: 16000, leftoverHours: 24, write: { tracks, part, place, name, writer in
        await writing.open(); await proceed.wait()
        return try await writeCallCopy(tracks, part: part, in: place, name: name, writer: writer)
    })
    copies.sweep = { _ = try? await store.sweep(budget: 0) }
    #expect(await copies.choose(folder.bookmark))
    let a = try await recordedNote(store, start: 1, status: .ready), b = try await recordedNote(store, start: 2, status: .ready)
    let firstCopy = try #require(copies.copy(a.header)), secondCopy = try #require(copies.copy(b.header))
    await writing.wait()
    #expect(await copies.choose(nil))
    #expect(await saved(runtime, dir).audioCopiesOwed.isEmpty && copies.failed.isEmpty)
    #expect(try !hasAudio(store, "1") && !hasAudio(store, "2"), "both let go to the sweep; the copy being written reads its open files")
    await proceed.open(); await firstCopy.value; await secondCopy.value
    #expect(try files(url) == ["Weekly sync 2026-12-01 09.30.m4a"] && copyIsWhole(url.appending(path: "Weekly sync 2026-12-01 09.30.m4a"), frames: 32000))
}

// One copy at a time: the second waits for the first to end before it starts writing.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func copiesAreWrittenOneAtATimeAtBackgroundPriority() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    let entered = Mutex<[TaskPriority]>([]), proceed = AsyncGate(), writing = AsyncGate()
    let copies = AudioCopies(store: store, settings: runtime.appSettings, part: 16000, leftoverHours: 24, write: { tracks, part, place, name, writer in
        entered.withLock { $0.append(Task.currentPriority) }
        await writing.open(); await proceed.wait()
        return try await writeCallCopy(tracks, part: part, in: place, name: name, writer: writer)
    })
    #expect(await copies.choose(folder.bookmark))
    let a = try await recordedNote(store, start: 1), b = try await recordedNote(store, start: 2)
    // Asked from a task of the user's priority, as Stop asks, and never awaited by it.
    await Task(priority: .userInitiated) { @MainActor in copies.copy(a.header); copies.copy(b.header) }.value
    await writing.wait()
    try await Task.sleep(for: .milliseconds(200)) // the second would have started by now
    #expect(entered.withLock { $0 } == [.background], "one at a time, at background priority")
    await proceed.open(); await copies.last?.value
    #expect(try entered.withLock { $0.count } == 2 && files(url).count == 2)
}

// The recording a launch recovers, as after a crash, is copied as Stop's is; a note that was processing at the relaunch, already
// copied, is not copied again, and neither is a Retry's or a Transcribe Again's run, whose saves reach the app's publication.
// spec: recording R47 R22
@MainActor @Test(.timeLimit(.minutes(1))) func everyRecordedCallIsCopiedOnceAndOnlyOnce() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let first = try AppRuntime(dir: dir, reconcileModels: false)
    #expect(await first.audioCopies.choose(folder.bookmark))
    try await recordedNote(first.recording.store, start: 1, status: .recording) // cut short by a crash
    try await recordedNote(first.recording.store, start: 2, status: .processing) // stopped, its copy made before the quit
    await first.appSettings.settle()
    let relaunch = try AppRuntime(dir: dir, reconcileModels: false)
    try await relaunch.recording.launch()
    await (try #require(relaunch.audioCopies.last)).value
    #expect(try files(url) == ["Weekly sync 2026-12-01 09.30.m4a"])
    #expect(try await relaunch.recording.store.load("1").header.status == .processing)
    // Retry and Transcribe Again run the transcription again through the coordinator, never through Stop.
    let store = relaunch.recording.store
    let pool = DecoderPool(plans: ["engine": ChunkPlan(maxSamples: 16000, quietWindow: 160, search: 1600)], factory: { _ in SaidHello() })
    // Each note those runs save is published as the app's own coordinator publishes it, so a copy hooked there would be made.
    let transcribed = IntegrationSignal(), coordinator = transcription(store, pool, transcribed: transcribed, published: { relaunch.transcription.noteSaved($0) })
    await coordinator.models.request("engine")
    // The engine is ready once its set has loaded, which a busy Mac can take a moment over.
    func accept(_ purpose: RunPurpose) async throws {
        while true {
            do { return try await coordinator.accept(id: "2", purpose: purpose) }
            catch let error as ModelAvailabilityError where error == .unavailable("engine") { try await Task.sleep(for: .milliseconds(20)) }
        }
    }
    _ = try await store.update("2") { $0.header.status = .failed }
    try await accept(.retry)
    await transcribed.wait()
    while try await store.load("2").header.status != .ready { try await Task.sleep(for: .milliseconds(10)) }
    try await accept(.retranscribe(.auto))
    while try await store.load("2").header.status != .ready { try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(100))
    await relaunch.audioCopies.last?.value
    #expect(try files(url) == ["Weekly sync 2026-12-01 09.30.m4a"])
}
private struct SaidHello: SpeechEngine {
    let chunkPlan = ChunkPlan(maxSamples: 16000, quietWindow: 160, search: 1600)
    func decode(_ audio: [Float], at offset: Double) async -> [TimedWord]? { [TimedWord(text: "hello", start: offset, end: offset + 0.2)] }
}

// spec: recording R47: a copy whose last step fails leaves nothing behind, neither its unfinished file nor the name it claimed
@Test func aCopyWhoseLastStepFailsLeavesNothingBehind() async throws {
    let (url, _) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let source = url.appending(path: "mic.wav")
    try wav(1600, heard: 0..<1600).write(to: source)
    await #expect(throws: (any Error).self) { try await writeCallCopy(openTracks([source]), part: 16000, in: url, name: "call", writer: "w", rename: { _, _, _ in EIO }) }
    #expect(try files(url) == ["mic.wav"])
}

// On a volume with no exclusive rename, as exFAT, the copy is written into a file it creates under the name, which a file of the
// user's there refuses, and never renamed over one. The finished file is flushed to the disk before it is read back and published,
// and the folder after, so a pulled disk cannot leave the whole copy under its unfinished name.
// spec: recording R47
@Test func withoutAnExclusiveRenameTheCopyIsWrittenIntoItsOwnNewFile() async throws {
    let (url, _) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let source = url.appending(path: "mic.wav")
    try wav(1600, heard: 0..<1600).write(to: source)
    try Data("mine".utf8).write(to: url.appending(path: "call.m4a"))
    let steps = Mutex<[String]>([])
    let noExclusive: ClipRename = { from, to, flags in
        steps.withLock { $0.append(flags & UInt32(RENAME_EXCL) != 0 ? "exclusive rename" : "rename") }
        return flags & UInt32(RENAME_EXCL) != 0 ? ENOTSUP : clipRename(from, to, flags)
    }
    let flush: CopyFlush = { fd in
        var info = stat(); fstat(fd, &info)
        steps.withLock { $0.append(info.st_mode & S_IFMT == S_IFDIR ? "flush folder" : "flush") }
        try flushToDisk(fd)
    }
    let out = try await writeCallCopy(openTracks([source]), part: 16000, in: url, name: "call", writer: "w", rename: noExclusive, flush: flush)
    #expect(out.lastPathComponent == "call 2.m4a" && copyIsWhole(out, frames: 1600))
    #expect(steps.withLock { $0 } == ["flush", "exclusive rename", "flush", "flush folder"],
            "flushed, refused, then written through its own file and flushed, then the folder; never renamed")
    #expect(try Data(contentsOf: url.appending(path: "call.m4a")) == Data("mine".utf8) && files(url) == ["call 2.m4a", "call.m4a", "mic.wav"])
    steps.withLock { $0 = [] }
    let exclusive: ClipRename = { from, to, flags in steps.withLock { $0.append("exclusive rename") }; return clipRename(from, to, flags) }
    let second = try await writeCallCopy(openTracks([source]), part: 16000, in: url, name: "call", writer: "w", rename: exclusive, flush: flush)
    #expect(second.lastPathComponent == "call 3.m4a")
    #expect(steps.withLock { $0 } == ["flush", "exclusive rename", "exclusive rename", "exclusive rename", "flush folder"])
    let claimed = url.appending(path: "claim.m4a")
    try Data().write(to: claimed)
    var info = stat()
    #expect(lstat(claimed.path, &info) == 0)
    let mine = FileID(device: info.st_dev, inode: info.st_ino)
    #expect(isEmptyClaim(claimed, mine))
    try Data("another writer".utf8).write(to: claimed)
    #expect(!isEmptyClaim(claimed, mine))
}

// The sweep never takes a note's audio while its copy is being written, also once its run made it ready; the copy ends with a
// sweep, which then takes it. A hold taken while a sweep runs is seen before that note's audio is deleted.
// spec: recording R47 R31
@MainActor @Test(.timeLimit(.minutes(1))) func theSweepNeverTakesANotesAudioWhileItsCopyIsOwed() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    let writing = AsyncGate(), proceed = AsyncGate()
    let copies = AudioCopies(store: store, settings: runtime.appSettings, part: 16000, leftoverHours: 24, write: { tracks, part, place, name, writer in
        await writing.open(); await proceed.wait()
        return try await writeCallCopy(tracks, part: part, in: place, name: name, writer: writer)
    })
    copies.sweep = { _ = try? await store.sweep(budget: 0) }
    #expect(await copies.choose(folder.bookmark))
    let note = try await recordedNote(store)
    let copy = try #require(copies.copy(note.header))
    _ = try await store.update("1") { $0.header.status = .ready } // its run made it ready meanwhile
    await writing.wait()
    #expect(try await store.sweep(budget: 0).changed.isEmpty)
    #expect(try hasAudio(store, "1"))
    await proceed.open(); await copy.value
    #expect(try files(url).count == 1 && !hasAudio(store, "1"), "the copy is whole, and its own sweep took the audio after it")
    // A hold taken while the sweep deletes an older note's audio.
    let later = Later()
    let heldDir = try tempDir(); defer { try? FileManager.default.removeItem(at: heldDir.root) }
    let held = try NoteStore(dir: heldDir, headerLimit: 262144, removeRetainedFile: { url in later.run(); try FileManager.default.removeItem(at: url) })
    later.run = { held.holdAudio("3") }
    try await recordedNote(held, start: 2, status: .ready); try await recordedNote(held, start: 3, status: .ready)
    #expect(try await held.sweep(budget: 0).changed == ["2"] && hasAudio(held, "3"))
}
private final class Later: @unchecked Sendable { var run: () -> Void = {} }

// Values of another shape read as none, and the file is never set aside for them.
// spec: recording R47 R43
@MainActor @Test func theCopySettingsOfAnotherShapeReadAsNone() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data(#"{"version": 1, "launchAtLoginRegistered": true, "audioCopyFolder": 5, "audioBudgetUnlimited": "yes", "audioCopiesOwed": "1", "audioCopyWriter": 7}"#.utf8)
        .write(to: file)
    let value = AppSettings(dir: dir).value
    #expect(value.launchAtLoginRegistered && value.audioCopyFolder == nil && !value.audioBudgetUnlimited && value.audioCopiesOwed.isEmpty)
    #expect(value.audioCopyWriter == nil && !value.retentionUnknown && !FileManager.default.fileExists(atPath: file.path + ".bad"))
    try Data(#"{"version": 1, "launchAtLoginRegistered": true, "audioCopyFolder": "not base64!"}"#.utf8).write(to: file)
    #expect(AppSettings(dir: dir).value.audioCopyFolder == nil && !FileManager.default.fileExists(atPath: file.path + ".bad"))
}

// Choosing a folder, the same one, as after plugging its disk in, or another, keeps the copies owed and asks them again into it;
// their audio is held until each is there, then goes to the sweep.
// spec: recording R47 R43
@MainActor @Test(.timeLimit(.minutes(1))) func choosingAFolderAsksTheCopiesOwedAgainIntoIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let (other, otherFolder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: other) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, copies = runtime.audioCopies
    try await runtime.appSettings.update { $0.keepAudioDays = 30 }
    #expect(await copies.choose(folder.bookmark))
    let old = nowMs() - 40 * day, name = "Weekly sync 2026-12-01 09.30"
    let a = try await recordedNote(store, start: old, status: .ready), b = try await recordedNote(store, start: old + 1, status: .ready)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    copies.copy(a.header); await (try #require(copies.copy(b.header))).value
    await runtime.recording.sweepAudio()
    #expect(try copies.failed.count == 2 && hasAudio(store, a.header.id) && hasAudio(store, b.header.id), "failed, owed and held")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    #expect(await copies.choose(folder.bookmark))
    await copies.last?.value
    #expect(try files(url) == [name + " 2.m4a", name + ".m4a"] && copies.failed.isEmpty)
    #expect(copyIsWhole(url.appending(path: name + ".m4a"), frames: 32000) && copyIsWhole(url.appending(path: name + " 2.m4a"), frames: 32000),
            "made from all of their audio, none swept before")
    #expect(try !hasAudio(store, a.header.id) && !hasAudio(store, b.header.id))
    #expect(await saved(runtime, dir).audioCopiesOwed.isEmpty)
    let c = try await recordedNote(store, start: old + 2, status: .ready), d = try await recordedNote(store, start: old + 3, status: .ready)
    let (gone, goneFolder) = try chosenFolder()
    try FileManager.default.removeItem(at: gone)
    #expect(await copies.choose(goneFolder.bookmark))
    copies.copy(c.header); await (try #require(copies.copy(d.header))).value
    #expect(copies.failed.count == 2)
    #expect(await copies.choose(otherFolder.bookmark))
    await copies.last?.value
    #expect(try files(other) == [name + " 2.m4a", name + ".m4a"] && copies.failed.isEmpty && !hasAudio(store, c.header.id))
}

// Quit during a call with a folder chosen: once Quit's wait ends, the copy the stopped recording owes is in settings.json.
// spec: recording R47 R13
@MainActor @Test(.timeLimit(.minutes(1))) func quitWhileRecordingLeavesTheCopyOwedOnTheDisk() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), controller = runtime.recording, gate = SourceOpenGate()
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source, sounding: true) } }
    #expect(await runtime.audioCopies.choose(folder.bookmark))
    // A folder that cannot be written, so the copy is still owed when the file is read.
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    controller.record(); try await waitUntil { controller.state == .recording }
    #expect(await settleBeforeQuit(runtime: runtime, ask: { .quitAnyway }))
    let id = try #require(controller.lastID)
    #expect(AppSettings(dir: dir).value.audioCopiesOwed == [id])
}

// The copy a recording owes is on the disk before its note is saved complete, at Stop and when launch recovery finishes the
// recordings a crash left; a recording owed and still recording at the relaunch is owed once.
// spec: recording R47 R22 R13
@MainActor @Test(.timeLimit(.minutes(1))) func theCopyIsOwedOnTheDiskBeforeItsNoteIsSavedComplete() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let settingsFile = dir.root.appending(path: "settings.json")
    let seen = Mutex<[String: Bool]>([:]) // each note's first save as complete, and whether its copy was owed on the disk then
    let watch: @Sendable (Data, URL) throws -> Void = { data, file in
        if file.lastPathComponent == "note.json", let note = try? NoteCodec.decode(data), note.header.status == .processing {
            let owed = (try? Data(contentsOf: settingsFile)).flatMap { try? JSONDecoder().decode(MacSettings.self, from: $0) }?.audioCopiesOwed ?? []
            seen.withLock { if $0[note.header.id] == nil { $0[note.header.id] = owed.contains(note.header.id) } }
        }
        try writeAtomic(data, to: file)
    }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: watch), controller = runtime.recording, gate = SourceOpenGate()
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening(gate: gate) { source, _, _, _ in try controllerHandle(source, sounding: true) } }
    #expect(await runtime.audioCopies.choose(folder.bookmark))
    controller.record(); try await waitUntil { controller.state == .recording }
    controller.stop(); try await waitUntil { controller.state == .idle }
    let stopped = try #require(controller.lastID)
    await runtime.audioCopies.last?.value
    // A crash left two recordings: one already owed, as when it came between that save and recovery's, and one not.
    try await recordedNote(runtime.recording.store, start: 1, status: .recording)
    try await recordedNote(runtime.recording.store, start: 2, status: .recording)
    await runtime.audioCopies.owe(before: ["1"])
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path) // so the copies stay owed
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    let relaunch = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: watch)
    try await relaunch.recording.launch()
    await relaunch.audioCopies.last?.value
    #expect(seen.withLock { $0 } == [stopped: true, "1": true, "2": true])
    #expect(await saved(relaunch, dir).audioCopiesOwed == ["1", "2"], "each owed once")
}

// A copy cut short under its final name, as a pulled disk leaves one on a volume without an exclusive rename, is never deleted,
// emptied or changed: the redo at the next launch writes the whole copy under the next name.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyCutShortStaysAndItsRedoTakesTheNextName() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let first = try AppRuntime(dir: dir, reconcileModels: false)
    #expect(await first.audioCopies.choose(folder.bookmark))
    try await recordedNote(first.recording.store, start: 1, status: .ready)
    await first.audioCopies.owe(before: ["1"])
    let name = "Weekly sync 2026-12-01 09.30.m4a", short = Data(repeating: 7, count: 600)
    try short.write(to: url.appending(path: name))
    let relaunch = try AppRuntime(dir: dir, reconcileModels: false)
    try await relaunch.recording.launch()
    await (try #require(relaunch.audioCopies.last)).value
    #expect(try files(url) == ["Weekly sync 2026-12-01 09.30 2.m4a", name] && Data(contentsOf: url.appending(path: name)) == short)
    #expect(copyIsWhole(url.appending(path: "Weekly sync 2026-12-01 09.30 2.m4a"), frames: 32000))
    #expect(await saved(relaunch, dir).audioCopiesOwed.isEmpty)
}

// On a volume without an exclusive rename, a copy whose writing into its own new file fails leaves the folder as it was: its new
// file emptied and removed, the unfinished one gone, the user's file of the name untouched.
// spec: recording R47
@Test func aCopyWhoseOwnNewFileFailsLeavesTheFolderAsItWas() async throws {
    let (url, _) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let source = url.appending(path: "mic.wav")
    try wav(1600, heard: 0..<1600).write(to: source)
    try Data("mine".utf8).write(to: url.appending(path: "call.m4a"))
    let noExclusive: ClipRename = { from, to, flags in flags & UInt32(RENAME_EXCL) != 0 ? ENOTSUP : clipRename(from, to, flags) }
    let flushes = Mutex(0)
    let failing: CopyFlush = { fd in
        if flushes.withLock({ $0 += 1; return $0 }) == 2 { throw POSIXError(.EIO) }
        try flushToDisk(fd)
    }
    await #expect(throws: (any Error).self) {
        try await writeCallCopy(openTracks([source]), part: 16000, in: url, name: "call", writer: "w", rename: noExclusive, flush: failing)
    }
    #expect(try files(url) == ["call.m4a", "mic.wav"] && Data(contentsOf: url.appending(path: "call.m4a")) == Data("mine".utf8))
}

// Another folder chosen while one copy is being written and one is queued: the one being written ends in the old folder and counts
// as made, the queued one lands in the new folder, and nothing stays owed.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func anotherFolderChosenWhileCopiesRunTakesTheQueuedOne() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let (other, otherFolder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: other) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    let writing = AsyncGate(), proceed = AsyncGate()
    let copies = AudioCopies(store: store, settings: runtime.appSettings, part: 16000, leftoverHours: 24, write: { tracks, part, place, name, writer in
        await writing.open(); await proceed.wait()
        return try await writeCallCopy(tracks, part: part, in: place, name: name, writer: writer)
    })
    #expect(await copies.choose(folder.bookmark))
    let a = try await recordedNote(store, start: 1), b = try await recordedNote(store, start: 2)
    copies.copy(a.header); copies.copy(b.header)
    await writing.wait()
    #expect(await copies.choose(otherFolder.bookmark))
    await proceed.open()
    await copies.last?.value
    let name = "Weekly sync 2026-12-01 09.30.m4a"
    #expect(try files(url) == [name] && files(other) == [name], "the one being written in the old folder, the queued one in the new")
    #expect(await saved(runtime, dir).audioCopiesOwed.isEmpty && copies.failed.isEmpty)
}

/// The settings write of a folder choice, the one saving `folder` (none for Stop saving copies), waits once armed until the test
/// lets it go, on the settings worker; Delia's other saves meanwhile, which keep the folder they found, go through.
private final class HeldWrite: @unchecked Sendable {
    private let armed = Mutex<String??>(nil)
    private let entering = DispatchSemaphore(value: 0), proceeding = DispatchSemaphore(value: 0)
    func arm(folder: Data? = nil) { armed.withLock { $0 = .some(folder?.base64EncodedString()) } }
    func write(_ data: Data, _ file: URL) throws {
        let saved = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["audioCopyFolder"] as? String
        if armed.withLock({ armed in guard case .some(let folder) = armed, folder == saved else { return false }; armed = nil; return true }) {
            entering.signal(); proceeding.wait()
        }
        try writeAtomic(data, to: file)
    }
    func entered() async { await withCheckedContinuation { done in DispatchQueue.global().async { self.entering.wait(); done.resume() } } }
    func release() { proceeding.signal() }
}

// A Stop landing while Stop saving copies is being saved: its copy is not written, nothing is owed after, and its audio goes to the
// sweep.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyAskedWhileStopSavingCopiesIsSavedOwesNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let held = HeldWrite()
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { try held.write($0, $1) })
    let store = runtime.recording.store, copies = runtime.audioCopies
    copies.sweep = { _ = try? await store.sweep(budget: 0) }
    #expect(await copies.choose(folder.bookmark))
    let note = try await recordedNote(store, start: 1, status: .ready)
    held.arm()
    let stopping = Task { await copies.choose(nil) }
    await held.entered()
    let late = copies.copy(note.header) // under the folder still saved
    held.release()
    #expect(await stopping.value)
    await late?.value
    await runtime.appSettings.settle()
    #expect(try runtime.appSettings.value.audioCopiesOwed.isEmpty && files(url).isEmpty && !hasAudio(store, "1"))
    #expect(AppSettings(dir: dir).value.audioCopiesOwed.isEmpty)
}

// At launch, an owed copy whose note's folder is there stays owed and held, also when its note.json cannot be read or was set
// aside as invalid; it has no page, so no line. Only a note whose folder is gone, moved to the Trash or deleted, leaves the list.
// spec: recording R47 R22
@MainActor @Test(.timeLimit(.minutes(1))) func anOwedCopyWhoseNoteCannotBeReadStaysOwed() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let first = try AppRuntime(dir: dir, reconcileModels: false), store = first.recording.store
    #expect(await first.audioCopies.choose(folder.bookmark))
    for start in Int64(1)...3 { try await recordedNote(store, start: start, status: .ready) }
    await first.audioCopies.owe(before: ["1", "2", "3"])
    let unreadable = try store.folder("1").appending(path: "note.json")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path) }
    try Data("{".utf8).write(to: store.folder("2").appending(path: "note.json")) // set aside as invalid when loaded
    try FileManager.default.removeItem(at: store.folder("3"))
    let relaunch = try AppRuntime(dir: dir, reconcileModels: false)
    try await relaunch.recording.launch()
    #expect(try relaunch.audioCopies.failed.isEmpty && hasAudio(relaunch.recording.store, "1") && hasAudio(relaunch.recording.store, "2") && files(url).isEmpty)
    #expect(await saved(relaunch, dir).audioCopiesOwed == ["1", "2"])
}

// A copy needs every recorded source: one there whose header is not the recording's own fails it, whether it is one of two, both,
// or a microphone-only recording's one. Nothing is written, the copy stays owed and its audio held, and the note says so.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyNeedsEveryRecordedSource() async throws {
    for (damaged, recorded) in [(["system.wav"], [CaptureSource.microphone, .system]), (["mic.wav", "system.wav"], [.microphone, .system]),
                                (["mic.wav"], [.microphone])] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store, copies = runtime.audioCopies
        #expect(await copies.choose(folder.bookmark))
        try await recordedNote(store, start: 1, status: .ready)
        let note = try await store.update("1") { $0.header.recorded = recorded }
        for name in damaged {
            let file = try FileHandle(forWritingTo: store.folder("1").appending(path: name))
            try file.write(contentsOf: Data("not a wav header".utf8)); try file.close()
        }
        await (try #require(copies.copy(note.header))).value
        #expect(try copies.failed["1"] == folder && files(url).isEmpty, "\(damaged)")
        #expect(try await store.sweep(budget: 0).changed.isEmpty && hasAudio(store, "1"), "held, \(damaged)")
        #expect(await saved(runtime, dir).audioCopiesOwed == ["1"], "\(damaged)")
    }
}

// The folder's own flush after the publish: a volume that refuses to flush a folder, as a network share, is passed over and the
// copy counts as made; any other failure keeps the copy owed. Either way the folder holds the one whole copy and nothing else.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func aFolderThatCannotBeFlushedAfterThePublish() async throws {
    for (error, made) in [(POSIXErrorCode.EINVAL, true), (.EIO, false)] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        let folderFlush: CopyFlush = { fd in
            var info = stat(); fstat(fd, &info)
            if info.st_mode & S_IFMT == S_IFDIR { throw POSIXError(error) }
            try flushToDisk(fd)
        }
        let copies = AudioCopies(store: store, settings: runtime.appSettings, part: 16000, leftoverHours: 24, write: { tracks, part, place, name, writer in
            try await writeCallCopy(tracks, part: part, in: place, name: name, writer: writer, flush: folderFlush)
        })
        #expect(await copies.choose(folder.bookmark))
        let note = try await recordedNote(store, start: 1)
        await (try #require(copies.copy(note.header))).value
        let name = "Weekly sync 2026-12-01 09.30.m4a"
        #expect(try files(url) == [name] && copyIsWhole(url.appending(path: name), frames: 32000))
        let owed = await saved(runtime, dir).audioCopiesOwed
        #expect(owed == (made ? [] : ["1"]) && (copies.failed["1"] == nil) == made, "\(error)")
    }
}

// The copy being written when another folder is chosen fails: it is asked again into the folder chosen now, and nothing stays owed.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyFailingAfterAnotherFolderWasChosenLandsInTheNewOne() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let (other, otherFolder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: other) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    let writing = AsyncGate(), proceed = AsyncGate(), calls = Mutex(0)
    let copies = AudioCopies(store: store, settings: runtime.appSettings, part: 16000, leftoverHours: 24, write: { tracks, part, place, name, writer in
        if calls.withLock({ $0 += 1; return $0 }) == 1 { await writing.open(); await proceed.wait(); throw POSIXError(.EIO) }
        return try await writeCallCopy(tracks, part: part, in: place, name: name, writer: writer)
    })
    #expect(await copies.choose(folder.bookmark))
    let note = try await recordedNote(store, start: 1)
    copies.copy(note.header)
    await writing.wait()
    #expect(await copies.choose(otherFolder.bookmark))
    await proceed.open()
    while calls.withLock({ $0 }) < 2 { try await Task.sleep(for: .milliseconds(10)) }
    await copies.last?.value
    #expect(try files(url).isEmpty && files(other) == ["Weekly sync 2026-12-01 09.30.m4a"] && copies.failed.isEmpty)
    #expect(await saved(runtime, dir).audioCopiesOwed.isEmpty)
}

// The cleanup of unfinished copies never removes a folder, also one put at a leftover's name after it was looked at: it unlinks,
// which a folder refuses, so that folder stays with what is in it.
// spec: recording R47
@Test func aFolderPutAtALeftoversNameStaysWithItsContents() throws {
    let (url, _) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let leftover = url.appending(path: ".delia-unfinished-copy-w-1.m4a")
    try Data("cut short".utf8).write(to: leftover)
    removeLeftoverCopies(in: url, writer: "w", olderThan: 86_400, beforeRemove: { file in
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        try? Data("theirs".utf8).write(to: file.appending(path: "inside.txt"))
    })
    #expect(try Data(contentsOf: leftover.appending(path: "inside.txt")) == Data("theirs".utf8))
}

// A copy that ends while another folder's choice is being saved counts as made: the choice does not ask it again into the new
// folder, also once the copy's own sweep took its audio, so there is no second file and no line saying it failed.
// spec: recording R47
@MainActor @Test(.timeLimit(.minutes(1))) func aCopyEndingWhileAFolderChoiceSavesIsNotAskedAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (url, folder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: url) }
    let (other, otherFolder) = try chosenFolder(); defer { try? FileManager.default.removeItem(at: other) }
    let held = HeldWrite()
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { try held.write($0, $1) })
    let store = runtime.recording.store, writing = AsyncGate(), proceed = AsyncGate()
    let copies = AudioCopies(store: store, settings: runtime.appSettings, part: 16000, leftoverHours: 24, write: { tracks, part, place, name, writer in
        await writing.open(); await proceed.wait()
        return try await writeCallCopy(tracks, part: part, in: place, name: name, writer: writer)
    })
    copies.sweep = { _ = try? await store.sweep(budget: 0) }
    #expect(await copies.choose(folder.bookmark))
    let note = try await recordedNote(store, start: 1, status: .ready)
    let copy = try #require(copies.copy(note.header))
    await writing.wait()
    held.arm(folder: otherFolder.bookmark)
    let choosing = Task { await copies.choose(otherFolder.bookmark) }
    await held.entered()
    await proceed.open(); await copy.value // made in the first folder, and its sweep took the audio
    #expect(try !hasAudio(store, "1"))
    held.release()
    #expect(await choosing.value)
    await copies.last?.value
    let name = "Weekly sync 2026-12-01 09.30.m4a"
    #expect(try files(url) == [name] && files(other).isEmpty && copies.failed.isEmpty)
    #expect(await saved(runtime, dir).audioCopiesOwed.isEmpty)
}
