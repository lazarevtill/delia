// Import audio or video on the test-only runtime (docs/specs/import.md R1, R2, R5): files join in order, a folder and a
// missing path are left out, each file becomes a note named after it at the time it was made, which opens, and one that
// cannot be read says why without leaving anything behind.
import AVFoundation
@testable import DeliaAudio
import DeliaCore
import DeliaNotes
import DeliaSpeech
import DeliaStore
import Foundation
import Testing

// spec: import R1 R2 R3 R5
@MainActor @Test(.timeLimit(.minutes(1))) func filesJoinTheImportsInOrderAndEachBecomesANoteThatOpens() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let files = dir.root.appending(path: "files")
    try FileManager.default.createDirectory(at: files.appending(path: "folder"), withIntermediateDirectories: true)
    let runtime = try AppRuntime(dir: dir, reconcileModels: false)
    await runtime.library.reload()
    let sound = files.appending(path: "  Team sync .wav"), text = files.appending(path: "notes.mp3")
    let file = try AVAudioFile(forWriting: sound, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                                           AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true])
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8000)); buffer.frameLength = 8000
    try file.write(from: buffer); file.close()
    // A copy keeps the change time of the call, earlier than its own creation.
    let changed = Date(timeIntervalSince1970: 1_762_070_400)
    try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: sound.path)
    try Data("not a sound".utf8).write(to: text)
    var shown = 0; runtime.importer.show = { shown += 1 }
    runtime.importer.add([text, files.appending(path: "folder"), files.appending(path: "gone.wav"), sound])
    #expect(runtime.importer.waiting == 2)
    while runtime.importer.importing != nil || runtime.library.selection == .page(.notes) || runtime.library.selection == nil {
        try await Task.sleep(for: .milliseconds(10))
    }
    let row = try #require(runtime.library.rows.first)
    let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd HH:mm"
    #expect(row.header.title == "Team sync" && row.header.startMs == 1_762_070_400_000 && row.header.startLocal == formatter.string(from: changed))
    #expect(row.header.status == .processing && row.header.recorded == [.system] && row.header.stopSamples == 8000)
    #expect(runtime.library.selection == .note(row.id) && shown == 3 && runtime.library.rows.count == 1)
    #expect(runtime.importer.error == S.importUnreadable("notes.mp3"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: await runtime.recording.store.root.path) == [row.id]) // no temp file left
    // A file that joins clears the error; one that fails says so again and makes no note.
    runtime.importer.add([text])
    #expect(runtime.importer.error == nil)
    while runtime.importer.importing != nil || runtime.importer.error == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(runtime.library.rows.count == 1 && runtime.importer.error == S.importUnreadable("notes.mp3"))
}

// spec: import R3 R5: the new note is transcribed as a stopped recording is: at once with a ready engine, and only after Stop
// while a recording runs
@MainActor @Test(.timeLimit(.minutes(1))) func anImportedNoteIsTranscribedAndWaitsForARecordingToStop() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let shared = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared")
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: shared.appending(path: "config/recording.json"))) as? [String: Any])
    json["monitorIntervalMs"] = 60000
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let controller = RecordingController(store: store, config: try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json)), name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in await session.useOpening { source, _, _, _ in try controllerHandle(source, sounding: true) } }
    let pool = DecoderPool(plans: ["engine": ChunkPlan(maxSamples: 16000, quietWindow: 160, search: 1600)], factory: { _ in HeardHello() })
    let coordinator = transcription(store, pool, transcribed: IntegrationSignal())
    controller.transcription = coordinator
    let library = NotesLibrary(store: store, load: { try await store.load($0) })
    let importer = Importer(store: store, library: library, coordinator: coordinator, publish: { library.noteChanged($0) },
                            config: ImportConfig(extensions: ["wav"], maxSampleRate: 384000))
    await coordinator.models.request("engine")
    let sound = dir.root.appending(path: "call.wav")
    let file = try AVAudioFile(forWriting: sound, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                                           AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true])
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16000)); buffer.frameLength = 16000
    for frame in 0..<16000 { buffer.floatChannelData![0][frame] = 0.2 }
    try file.write(from: buffer); file.close()
    func imported() async throws -> String {
        let before = Set(library.rows.map(\.id))
        importer.add([sound])
        while importer.importing != nil || library.rows.count == before.count { try await Task.sleep(for: .milliseconds(10)) }
        return try #require(library.rows.first { !before.contains($0.id) }).id
    }
    func ready(_ id: String) async throws { while try await store.load(id).header.status != .ready { try await Task.sleep(for: .milliseconds(10)) } }
    let first = try await imported()
    try await ready(first)
    #expect(try await store.load(first).body.lines.map(\.text) == ["hello"])
    // While recording, the import still makes its note at once; its transcript waits for Stop.
    controller.record()
    while controller.state != .recording { try await Task.sleep(for: .milliseconds(10)) }
    let second = try await imported()
    try await Task.sleep(for: .milliseconds(300)) // a run would have ended long since, as the first one did
    #expect(try await store.load(second).header.status == .processing)
    controller.stop()
    try await ready(second)
    #expect(try await store.load(second).body.lines.map(\.text) == ["hello"])
}
private struct HeardHello: SpeechEngine {
    let chunkPlan = ChunkPlan(maxSamples: 16000, quietWindow: 160, search: 1600)
    func decode(_ audio: [Float], at offset: Double) async -> [TimedWord]? { [TimedWord(text: "hello", start: offset, end: offset + 0.2)] }
}

// spec: summary R27: an imported file's note has no mark of a title Delia gave, even when its name reads as one
@MainActor @Test(.timeLimit(.minutes(1))) func anImportIsNeverMarked() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let files = dir.root.appending(path: "files")
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    let runtime = try AppRuntime(dir: dir, reconcileModels: false)
    await runtime.library.reload()
    let sound = files.appending(path: "Call · 11-25 10:01.wav")
    let file = try AVAudioFile(forWriting: sound, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                                           AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true])
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8000)); buffer.frameLength = 8000
    try file.write(from: buffer); file.close()
    runtime.importer.add([sound])
    try await waitUntil { runtime.importer.importing == nil && runtime.importer.waiting == 0 && !runtime.library.rows.isEmpty }
    let row = try #require(runtime.library.rows.first)
    let note = try await runtime.recording.store.load(row.id)
    #expect(row.header.title == "Call · 11-25 10:01" && note.header.titleOwn == nil && note.header.schemaVersion == 2)
}
