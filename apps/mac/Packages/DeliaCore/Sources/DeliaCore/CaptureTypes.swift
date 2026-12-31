import Foundation

public enum CaptureSource: String, Codable, Sendable, CaseIterable {
    case microphone, system
    public var file: String { self == .microphone ? "mic.wav" : "system.wav" }
}
public enum CaptureWarning: String, Codable, Sendable, CaseIterable {
    case interrupted, disconnected, unavailable, overrun
    case writeFailed = "write-failed"
}
public struct SourceInfo: Codable, Sendable, Equatable {
    public var kind: CaptureSource
    public var devices: [String] = []
    public var received = false
    public var peakPermille = 0
    public var warnings: [CaptureWarning] = []
    public init(_ kind: CaptureSource) { self.kind = kind }
    public mutating func warn(_ warning: CaptureWarning, limit: Int) {
        if !warnings.contains(warning) && warnings.count < limit { warnings.append(warning) }
    }
}
public enum NoteStatus: String, Codable, Sendable { case recording, processing, ready, failed }
public enum MeetingLanguage: String, Codable, Sendable { case auto, ru }
public struct NoteHeader: Codable, Sendable, Equatable, Identifiable {
    public var schemaVersion = 2
    // Schema 2 only; a missing revision or sequence counts as zero in comparisons.
    public var languageRevision: Int?
    public var runGeneration: String?
    public var runSequence: Int?
    public var liveSequence: Int?
    public var detectedLanguage: DetectedLanguage?
    public var id: String
    public var title: String
    /// Summary R27: true while the note has the title Record gave it itself, its default or a meeting app's name; absent
    /// otherwise, so every note without it is version 2 or 3 as before (`NoteCodec.version`).
    public var titleOwn: Bool?
    public var startMs: Int64
    public var endMs: Int64?
    public var stopSamples: Int?
    public var captureGeneration: String?
    public var captureSequence: Int?
    public var startLocal: String
    public var status: NoteStatus = .recording
    public var language: MeetingLanguage = .auto
    public var sources = CaptureSource.allCases.map(SourceInfo.init)
    /// Successful opens, including a silent source; never inferred from `received`.
    public var recorded: [CaptureSource] = []
    public init(id: String, title: String, startMs: Int64, startLocal: String) {
        self.id = id; self.title = title; self.startMs = startMs; self.startLocal = startLocal
    }
    /// A draft: ready, never recorded (note R16). Its My notes are no call's (mcp R7).
    public var isDraft: Bool { status == .ready && recorded.isEmpty && endMs == nil }
}
public struct NoteFailure: Codable, Sendable, Equatable {
    public var code: String
    public var detail: String
    public init(code: String, detail: String = "") { self.code = code; self.detail = detail }
}
public struct StoredVoicePrint: Codable, Sendable, Equatable {
    public var model: String
    public var q15: [Int]
    public init(model: String, q15: [Int]) { self.model = model; self.q15 = q15 }
}
public struct NoteSpeaker: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var color: Int
    public var isMe: Bool
    public var voicePrint: StoredVoicePrint?
    public init(id: String, name: String, color: Int, isMe: Bool, voicePrint: StoredVoicePrint? = nil) {
        self.id = id; self.name = name; self.color = color; self.isMe = isMe; self.voicePrint = voicePrint
    }
}
public struct NoteLine: Codable, Sendable, Equatable {
    public var id: String
    public var speaker: String
    public var startMs: Int64
    public var endMs: Int64
    public var text: String
    public init(id: String, speaker: String, startMs: Int64, endMs: Int64, text: String) {
        self.id = id; self.speaker = speaker; self.startMs = startMs; self.endMs = endMs; self.text = text
    }
}
public struct NoteBody: Codable, Sendable, Equatable {
    public var myNotes = ""
    /// True once the user renamed a speaker or changed a line's words (note R19, R20), until the next transcript; only
    /// in envelope version 3.
    public var edited: Bool?
    public var error: NoteFailure?
    public var speakers: [NoteSpeaker] = []
    public var lines: [NoteLine] = []
    public init() {}
}
public struct StoredNote: Codable, Sendable, Equatable {
    public var header: NoteHeader
    public var body: NoteBody
    public init(header: NoteHeader, body: NoteBody = NoteBody()) { self.header = header; self.body = body }
}
public struct CaptureConfig: Decodable, Sendable {
    public struct Live: Decodable, Sendable {
        public let keepSeconds: Double
        /// How long neither source may be heard before a recording stops by itself (R34).
        public let quietStopMinutes: Int
        /// How long a live line may wait to be saved in its note's file (R34).
        public let saveSeconds: Double
    }
    public struct Mac: Decodable, Sendable {
        public let ringFrames: Int
        public let ringChannels: Int
        public let writerPollMs: Int
        public let headerLimitBytes: Int
        public let instanceWaitMs: Int
        public let instanceRetryMs: Int
        public let microphoneSettings: String
        public let systemAudioSettings: String
        public let activityReason: String
        /// The most microphones the choice offers after Automatic (recording R41).
        public let microphoneChoices: Int
        /// How long a lookup of a returning chosen microphone may take before the window says it can't check (R41).
        public let lookupWatchdogMs: Int
        /// System Settings' Notifications page, followed by the app's identifier to open Delia's own (R44).
        public let notificationSettings: String
        /// How long another install's unfinished copy of a call's audio stays in the chosen folder before it counts as left (R47).
        public let leftoverCopyHours: Int
    }
    public let reopenAfterMs: Int
    public let deviceAnswerMs: Int
    public let writerQueue: Int
    public let alignToleranceMs: Int
    public let maxCaptureLatencyMs: Int
    public let maxWarningsPerSource: Int
    public let monitorIntervalMs: Int
    public let probeSeconds: Double
    public let audioRetentionBytes: Int64
    public let live: Live
    public let mac: Mac
    public func validate() throws {
        guard writerQueue > 1, mac.ringFrames > 0, mac.ringChannels > 0,
              mac.writerPollMs > 0, mac.headerLimitBytes > 0, mac.instanceWaitMs > 0,
              mac.instanceRetryMs > 0, mac.microphoneChoices > 0, mac.lookupWatchdogMs > 0, mac.leftoverCopyHours > 0, reopenAfterMs > 0, deviceAnswerMs > 0,
              maxCaptureLatencyMs > 0, alignToleranceMs >= 0, maxWarningsPerSource > 0,
              monitorIntervalMs > 0, probeSeconds > 0, live.keepSeconds > 0, live.quietStopMinutes > 0, live.saveSeconds >= 0,
              audioRetentionBytes >= 0 else { throw CaptureRuleError.invalid }
    }
}
public enum CaptureRuleError: Error { case invalid }
public struct RetainedAudio: Sendable {
    public var id: String
    public var startMs: Int64
    public var status: NoteStatus
    public var bytes: Int64
    public var stuck: Bool
    public init(id: String, startMs: Int64, status: NoteStatus, bytes: Int64, stuck: Bool = false) {
        self.id = id; self.startMs = startMs; self.status = status; self.bytes = bytes; self.stuck = stuck
    }
}
// spec: recording R31 R43
/// The ready notes whose audio goes, in order: oldest first, ties by id, each that started before `before` whatever the
/// budget (the days kept, R43), then each while the ready notes' audio is over `budget`. The ones before `before` are the
/// oldest, so one pass in start order gives both.
public func retentionOrder(_ notes: [RetainedAudio], budget: Int64, before: Int64? = nil) -> [String] {
    var result: [String] = []
    sweepInOrder(notes, budget: budget, before: before) { note in
        result.append(note.id)
        return 0
    }
    return result
}

/// R31, R43, R47. Visit each candidate at most once. A copy can take a hold during a sweep,
/// and one source can outlast the other. Charge the actual bytes left after each attempt.
public func sweepInOrder(_ notes: [RetainedAudio], budget: Int64, before: Int64? = nil,
                         bytesLeft: (RetainedAudio) throws -> Int64) rethrows {
    var ready = notes.filter { $0.status == .ready && $0.bytes > 0 }
    var total = ready.reduce(Int128(0)) { $0 + Int128($1.bytes) }
    guard total > budget || before != nil else { return }
    ready.sort { ($0.startMs, $0.id) < ($1.startMs, $1.id) }
    for note in ready where !note.stuck {
        guard total > budget || note.startMs < (before ?? .min) else { break }
        total += Int128(try bytesLeft(note)) - Int128(note.bytes)
    }
}
// spec: recording R13
public func alignedWrite(end: Int, at: Int, count: Int, tolerance: Int) -> (silence: Int, drop: Int) {
    let gap = end == 0 || at > end + tolerance ? max(0, at - end) : 0
    let prefix = at < 0 ? min(count, -at) : 0
    return (gap, max(prefix, end > at + tolerance ? min(count, end - at) : 0))
}
