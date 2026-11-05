@testable import DeliaAudio
import CoreAudio
import DeliaCore
import DeliaStore
import Foundation
import Testing

private actor ReplyGate {
    var waiting: CheckedContinuation<Void, Never>?
    var entered = false
    func hold() async { entered = true; await withCheckedContinuation { waiting = $0 } }
    func release() { waiting?.resume(); waiting = nil }
}
@MainActor private func waitFor(_ predicate: () async throws -> Bool) async throws {
    for _ in 0..<1000 {
        if try await predicate() { return }; try await Task.sleep(for: .milliseconds(2))
    }
    throw CaptureRuleError.invalid
}
// spec: recording R13 R17 R25
@MainActor @Test func lateSnapshotsAndStoreRepliesCannotReplaceANewRecord() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/config/recording.json"))) as? [String: Any])
    json["monitorIntervalMs"] = 60000
    let config = try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: json))
    let controller = RecordingController(store: store, config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in
        await session.useOpening { source, _, _, _ in
            let f = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
                mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
            return HALDevice(testSource: source, format: f, ring: try PacketRing(slots: 4, frames: 16, format: f, number: 1))
        }
    }
    controller.record(); try await waitFor { controller.state == .recording }
    let oldID = try #require(controller.lastID), oldGeneration = controller.generation
    let originalSave = controller.persistStatus, gate = ReplyGate()
    controller.persistStatus = { value in
        let saved = try await originalSave(value); await gate.hold(); return saved
    }
    let old = CaptureSnapshot(recordingID: oldID, generation: oldGeneration, sequence: 1, sources: [])
    let pending = Task { await controller.statusChanged(old) }
    try await waitFor { await gate.entered }
    controller.stop(); try await waitFor { controller.state == .idle }
    controller.persistStatus = originalSave
    controller.record(); try await waitFor { controller.state == .recording }
    let newID = try #require(controller.lastID), newGeneration = controller.generation
    try #require(newID != oldID && newGeneration != oldGeneration)
    // Match sequence numbers across recordings so the sequence guard cannot mask a missing identity check.
    await controller.statusChanged(CaptureSnapshot(recordingID: newID, generation: newGeneration, sequence: 1, sources: []))
    #expect(try await store.load(newID).header.captureSequence == 1)
    await gate.release(); await pending.value
    await controller.statusChanged(CaptureSnapshot(recordingID: oldID, generation: oldGeneration, sequence: 99, sources: []))
    // A fresh valid update must still address the new note after the old store reply arrived.
    await controller.statusChanged(CaptureSnapshot(recordingID: newID, generation: newGeneration, sequence: 2, sources: []))
    #expect(try await store.load(newID).header.captureSequence == 2)
    #expect(try await store.load(oldID).header.captureSequence == 1)
    #expect(try await store.captureStatus(newID, generation: oldGeneration, sequence: 100, sources: []) == nil)
    #expect(try await store.captureStatus(newID, generation: newGeneration, sequence: 1, sources: []) == nil)
    #expect(controller.lastID == newID && controller.state == .recording)
    controller.stop(); try await waitFor { controller.state == .idle }
}

// spec: recording R17 R25
@MainActor @Test func incompleteTeardownCannotBecomeProcessing() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: dir.root) }
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    let config = try JSONDecoder().decode(CaptureConfig.self,
        from: Data(contentsOf: root.appending(path: "shared/config/recording.json")))
    let controller = RecordingController(store: store, config: config, name: "test")
    controller.allowed = { [.microphone] }
    controller.configure = { session in
        await session.useOpening { source, _, _, _ in
            let f = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
                mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
            return HALDevice(testSource: source, format: f, ring: try PacketRing(slots: 4, frames: 16, format: f, number: 1))
        }
        await session.useClosing { handle in
            _ = handle.close()
            return [HALCleanupFailure(operation: .stop, object: 1, status: kAudioHardwareUnspecifiedError)]
        }
    }
    controller.record(); try await waitFor { controller.state == .recording }
    let id = try #require(controller.lastID)
    controller.stop(); try await waitFor { controller.state == .idle }
    let note = try await store.load(id)
    let samples = try #require(note.header.stopSamples)
    #expect(try recordedSampleCount(store.folder(id).appending(path: "mic.wav")) == samples)
    #expect(note.header.status == .failed)
    #expect(controller.pending.isEmpty)
    #expect(controller.message == S.captureSaveFailed())
}
