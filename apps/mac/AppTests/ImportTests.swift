// Import audio or video on the test-only runtime (docs/specs/import.md R1, R2, R5): files join in order, a folder and a
// missing path are left out, each file becomes a note named after it at the time it was made, which opens, and one that
// cannot be read says why without leaving anything behind.
import AVFoundation
import DeliaCore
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
