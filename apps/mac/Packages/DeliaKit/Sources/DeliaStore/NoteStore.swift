import DeliaCore
import Foundation
import Synchronization

public struct NoteListing: Sendable {
    public var notes: [ListedNote]
    public var unreadable: Int
}
public struct ListedNote: Sendable, Identifiable {
    public let header: NoteHeader
    public let audioKept: Bool
    public var id: String { header.id }
}
public struct ResumeCandidate: Sendable {
    public let id: String
    public let endMs: Int64
    public init(id: String, endMs: Int64) { self.id = id; self.endMs = endMs }
}
public struct NoteStoreFailure: Sendable {
    public let id: String
    public let code: String
    public let source: CaptureSource?
}
public struct RetentionResult: Sendable {
    public var changed: [String] = []
    public var failures: [NoteStoreFailure] = []
}
public struct RecoveryResult: Sendable {
    public var pending: [ResumeCandidate] = []
    public var failures: [NoteStoreFailure] = []
}
/// One serial owner of every note mutation. Recording and note consumers call these methods, never write note.json directly.
public actor NoteStore {
    public let root: URL
    private let limit: Int
    public init(dir: DataDir, headerLimit: Int) throws {
        root = dir.root.appending(path: "notes", directoryHint: .isDirectory); limit = headerLimit
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for folder in try folders() { removeStaleTemps(in: folder) }
    }
    private nonisolated func folders() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]).filter {
            let v = try $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return v.isDirectory == true && v.isSymbolicLink != true && NoteCodec.validID($0.lastPathComponent)
        }
    }
    public nonisolated func folder(_ id: String) throws -> URL {
        guard NoteCodec.validID(id) else { throw NoteFileError.invalid }
        let url = root.appending(path: id, directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: url.path), try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            throw NoteFileError.invalid
        }
        return url
    }
    public func create(startMs: Int64, title: String, startLocal: String) throws -> StoredNote {
        var number = startMs
        while true {
            let id = String(number), directory = try folder(String(number))
            if mkdir(directory.path, 0o700) == 0 {
                let note = StoredNote(header: NoteHeader(id: id, title: title, startMs: startMs, startLocal: startLocal))
                do { try save(note); return note }
                catch { try? FileManager.default.removeItem(at: directory); throw error }
            }
            guard errno == EEXIST, number < Int64.max else { throw POSIXError(.EIO) }
            number += 1
        }
    }
    public func save(_ note: StoredNote) throws {
        let bytes = try NoteCodec.encode(note, limit: limit)
        _ = try NoteCodec.decode(bytes)
        try writeAtomic(bytes, to: folder(note.header.id).appending(path: "note.json"))
    }
    public func update(_ id: String, _ change: @Sendable (inout StoredNote) throws -> Void) throws -> StoredNote {
        var note = try load(id); try change(&note); try save(note); return note
    }
    public func load(_ id: String) throws -> StoredNote {
        let url = try folder(id).appending(path: "note.json")
        let data = try Data(contentsOf: url) // I/O failures never rename a file.
        do {
            let note = try NoteCodec.decode(data)
            guard note.header.id == id else { throw NoteFileError.invalid }
            return note
        } catch NoteFileError.newer { throw NoteFileError.newer }
        catch {
            // If quarantine fails, preserve the original and report the error; never overwrite it with defaults.
            guard rename(url.path, url.path + ".bad") == 0 else { throw POSIXError(.EIO) }
            throw NoteFileError.invalid
        }
    }
    private nonisolated func readHeader(_ folder: URL) throws -> NoteHeader {
        let file = try FileHandle(forReadingFrom: folder.appending(path: "note.json"))
        defer { try? file.close() }
        var bytes = Data()
        while bytes.count <= limit {
            guard let block = try file.read(upToCount: min(4096, limit + 1 - bytes.count)), !block.isEmpty else { throw NoteFileError.invalid }
            if let newline = block.firstIndex(of: 10) {
                bytes += block[..<newline]
                let h = try NoteCodec.header(bytes)
                guard h.id == folder.lastPathComponent else { throw NoteFileError.invalid }
                return h
            }
            bytes += block
        }
        throw NoteFileError.tooLarge
    }
    public func list() async throws -> NoteListing {
        let folders = try folders()
        // Suspend the caller while independent bounded header reads use the system pool.
        // Atomic note writes permit concurrent readers; no body, index or cache is loaded.
        return await withCheckedContinuation { continuation in
            let result = Mutex(NoteListing(notes: [], unreadable: 0))
            let work = DispatchGroup()
            for folder in folders {
                DispatchQueue.global().async(group: work) {
                    do {
                        let h = try self.readHeader(folder)
                        let row = ListedNote(header: h, audioKept: try self.audioKeptOnDisk(h))
                        result.withLock { $0.notes.append(row) }
                    } catch { result.withLock { $0.unreadable += 1 } }
                }
            }
            work.notify(queue: .global()) {
                continuation.resume(returning: Self.sorted(result.withLock { $0 }))
            }
        }
    }
    // Recovery and retention must keep their read-modify-write operation on this actor.
    private func mutationListing() throws -> NoteListing {
        var listing = NoteListing(notes: [], unreadable: 0)
        for folder in try folders() {
            do {
                let h = try readHeader(folder)
                listing.notes.append(ListedNote(header: h, audioKept: try audioKeptOnDisk(h)))
            } catch { listing.unreadable += 1 }
        }
        return Self.sorted(listing)
    }
    private nonisolated static func sorted(_ value: NoteListing) -> NoteListing {
        var listing = value
        listing.notes.sort {
            if $0.header.startMs != $1.header.startMs { return $0.header.startMs > $1.header.startMs }
            let a = $0.id, b = $1.id
            return a.count == b.count ? a > b : a.count > b.count
        }
        return listing
    }
    public func audioKept(_ h: NoteHeader) throws -> Bool { try audioKeptOnDisk(h) }
    private nonisolated func audioKeptOnDisk(_ h: NoteHeader) throws -> Bool {
        guard !h.recorded.isEmpty else { return false }
        let dir = try folder(h.id)
        return h.recorded.allSatisfy { source in
            let v = try? dir.appending(path: source.file).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            return v?.isRegularFile == true && v?.isSymbolicLink != true && (v?.fileSize ?? 0) >= 44
        }
    }
    /// Persist processing before returning the queue. No model, task or timer starts here.
    public func recover(length: @Sendable (URL) throws -> Int,
                        reconcile: @Sendable (URL, Int) throws -> Void) throws -> RecoveryResult {
        var result = RecoveryResult()
        for entry in try mutationListing().notes where entry.header.status == .recording || entry.header.status == .processing {
            var note: StoredNote
            // A note which fails to load (quarantined if malformed) is reported and skipped, never blocking the others.
            do { note = try load(entry.id) }
            catch { result.failures.append(NoteStoreFailure(id: entry.id, code: Self.loadFailureCode(error), source: nil)); continue }
            let dir = try folder(entry.id)
            // Participation is durable enrollment, never the set of files which happened to survive.
            guard try audioKept(note.header) else {
                note.header.status = .failed; note.body.error = NoteFailure(code: "audio-missing")
                try save(note); continue
            }
            let longest: Int
            do { longest = try note.header.recorded.map { try length(dir.appending(path: $0.file)) }.max() ?? 0 }
            catch {
                note.header.status = .failed; note.body.error = NoteFailure(code: "audio-unreadable")
                try save(note); continue
            }
            let target = note.header.stopSamples ?? longest
            note.header.endMs = try recoveryEnd(startMs: note.header.startMs, samples: target)
            note.header.stopSamples = target
            // Save failures propagate unchanged, outside the audio error handlers.
            // Persist the exact boundary before reconciling; a second crash repeats the same work.
            try save(note)
            do {
                for source in note.header.recorded { try reconcile(dir.appending(path: source.file), target) }
            } catch {
                note.header.status = .failed; note.body.error = NoteFailure(code: "audio-unreadable")
                try save(note); continue
            }
            note.header.status = .processing; note.body.error = nil
            try save(note)
            result.pending.append(ResumeCandidate(id: entry.id, endMs: note.header.endMs!))
        }
        return result
    }
    private nonisolated static func loadFailureCode(_ error: any Error) -> String {
        switch error {
        case NoteFileError.newer: "note-newer"
        case NoteFileError.invalid: "note-invalid"
        default: "note-unreadable"
        }
    }
    private func recoveryEnd(startMs: Int64, samples: Int) throws -> Int64 {
        guard samples >= 0, let count = Int64(exactly: samples) else { throw NoteFileError.invalid }
        let (scaled, multiplyOverflow) = count.multipliedReportingOverflow(by: 1000)
        guard !multiplyOverflow else { throw POSIXError(.EOVERFLOW) }
        let (rounded, roundingOverflow) = scaled.addingReportingOverflow(Int64(sampleRate) - 1)
        guard !roundingOverflow else { throw POSIXError(.EOVERFLOW) }
        let (end, endOverflow) = startMs.addingReportingOverflow(rounded / Int64(sampleRate))
        guard !endOverflow else { throw POSIXError(.EOVERFLOW) }
        return end
    }
    public func beginCapture(_ id: String, generation: String) throws -> StoredNote {
        try update(id) { $0.header.captureGeneration = generation; $0.header.captureSequence = 0 }
    }
    public func participate(_ id: String, generation: String, source: CaptureSource) throws {
        _ = try update(id) { note in
            guard note.header.captureGeneration == generation, note.header.endMs == nil,
                  note.header.status == .recording else { throw NoteFileError.invalid }
            if !note.header.recorded.contains(source) { note.header.recorded.append(source) }
        }
    }
    public func captureStatus(_ id: String, generation: String, sequence: Int,
                              sources: [SourceInfo]) throws -> StoredNote? {
        var note = try load(id)
        guard note.header.captureGeneration == generation, sequence > (note.header.captureSequence ?? 0),
              note.header.endMs == nil, note.header.status == .recording else { return nil }
        note.header.captureSequence = sequence; note.header.sources = sources
        try save(note); return note
    }
    public func removeUnstarted(_ id: String) throws {
        let note = try load(id)
        guard note.header.recorded.isEmpty && note.header.status == .recording else { throw NoteFileError.invalid }
        try FileManager.default.removeItem(at: folder(id))
    }
    public func saveReadyThenSweep(_ note: StoredNote, budget: Int64) throws -> RetentionResult {
        guard note.header.status == .ready else { throw NoteFileError.invalid }
        try save(note)
        return try sweep(budget: budget)
    }
    public func sweep(budget: Int64) throws -> RetentionResult {
        var result = RetentionResult()
        var rows: [RetainedAudio] = []
        for entry in try mutationListing().notes where entry.header.status == .ready {
            let dir = try folder(entry.id)
            // Partial leftovers still occupy the budget even though audioKept is false.
            let bytes = CaptureSource.allCases.reduce(Int64(0)) { sum, s in
                sum + Int64((try? dir.appending(path: s.file).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            rows.append(RetainedAudio(id: entry.id, startMs: entry.header.startMs, status: .ready, bytes: bytes))
        }
        while let id = retentionOrder(rows, budget: budget).first {
            let index = rows.firstIndex { $0.id == id }!
            do {
                // Header listing is not proof that the note's transcript and other body fields are valid.
                guard try load(id).header.status == .ready else { throw NoteFileError.invalid }
            } catch {
                result.failures.append(NoteStoreFailure(id: id, code: Self.loadFailureCode(error), source: nil))
                rows[index].stuck = true
                continue
            }
            let dir = try folder(id)
            var left: Int64 = 0
            var removed = false, failed = false
            for source in CaptureSource.allCases {
                let url = dir.appending(path: source.file)
                do { try FileManager.default.removeItem(at: url); removed = true }
                catch CocoaError.fileNoSuchFile {}
                catch {
                    failed = true
                    result.failures.append(NoteStoreFailure(id: id, code: "delete-failed", source: source))
                    left += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
            }
            rows[index].bytes = left; rows[index].stuck = failed
            if removed { result.changed.append(id) }
        }
        return result
    }
}
