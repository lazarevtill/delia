import Foundation
import Testing
import DeliaCore
@testable import DeliaAudio
import DeliaStore

// spec: recording R6 R9 R12 R22 R32
@Test func dequeueAudioLossIsDurableAndStaleRequestsCannotFailANewerRun() async throws {
    for unreadable in [false, true] {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NoteStore(dir: DataDir.at(root), headerLimit: 65536)
        var note = try await store.create(startMs: 1, title: "kept", startLocal: "")
        note.header.status = .processing; note.header.recorded = CaptureSource.allCases
        note.header.endMs = 2; note.header.stopSamples = 1; note.header.runGeneration = "current"; note.header.languageRevision = 2
        note.body.myNotes = "kept"; note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
        note.body.lines = [NoteLine(id: "old", speaker: "me", startMs: 0, endMs: 1, text: "kept")]
        try await store.save(note)
        let folder = try store.folder(note.header.id), remaining = folder.appending(path: CaptureSource.microphone.file)
        try writeWav(remaining, samples: 1)
        let kept = try Data(contentsOf: remaining)
        // Present but not a WAV: the production sample count rejects it.
        if unreadable { try Data(repeating: 0, count: 46).write(to: folder.appending(path: CaptureSource.system.file)) }
        var stale = note.header; stale.runGeneration = "old"
        do { _ = try await store.beginRun(note.header.id, generation: "next", purpose: .stopped, length: recordedSampleCount, expected: RunExpectation(stale)); Issue.record("stale accepted") }
        catch RunStoreError.stale {}
        #expect(try await store.load(note.header.id) == note)
        do { _ = try await store.beginRun(note.header.id, generation: "next", purpose: .stopped, length: recordedSampleCount, expected: RunExpectation(note.header)); Issue.record("bad audio accepted") }
        catch RunStoreError.unavailable {}
        let saved = try await store.load(note.header.id)
        #expect(saved.header.status == .failed); #expect(saved.body.error?.code == (unreadable ? "audio-unreadable" : "audio-missing"))
        #expect(saved.body.lines == note.body.lines); #expect(saved.body.speakers == note.body.speakers); #expect(saved.body.myNotes == note.body.myNotes)
        #expect(try Data(contentsOf: remaining) == kept)
    }
}

// spec: recording R6 R32
@Test func missingSourceAtDequeueCannotPublish() async throws {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let note = try await savedNote(store, status: .ready), id = note.header.id
    let (accepted, queued) = try await store.beginRun(id, generation: "accepted", purpose: .retranscribe(.ru), length: recordedSampleCount)
    // The source disappears while the accepted note waits in the queue.
    try FileManager.default.removeItem(at: store.folder(id).appending(path: CaptureSource.system.file))
    do { _ = try await store.beginRun(id, generation: "dequeued", purpose: .stopped, length: recordedSampleCount, expected: RunExpectation(queued.header)); Issue.record("partial set dequeued") }
    catch RunStoreError.unavailable {}
    let failed = try await store.load(id)
    #expect(failed.header.status == .failed && failed.body.error?.code == "audio-missing")
    #expect(failed.header.language == .ru && failed.header.languageRevision == 1, "the chosen language stays")
    #expect(failed.body.lines == note.body.lines && failed.body.myNotes == note.body.myNotes)
    let built = BuiltTranscript(speakers: note.body.speakers, lines: [NoteLine(id: "l1", speaker: "me", startMs: 0, endMs: 1, text: "partial")])
    do { _ = try await store.finishRun(accepted, transcript: built, detected: .und); Issue.record("accepted run published") }
    catch RunStoreError.stale {}
    #expect(try await store.failRun(accepted, code: "decode-failed") == nil)
    #expect(try await store.load(id) == failed)
    #expect(FileManager.default.fileExists(atPath: try store.folder(id).appending(path: CaptureSource.microphone.file).path))
}
