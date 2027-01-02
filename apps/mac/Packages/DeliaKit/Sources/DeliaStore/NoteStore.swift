import Darwin
import DeliaCore
import Foundation
import os
import Synchronization

public struct NoteListing: Sendable {
    public var notes: [ListedNote]
    public var unreadable: Int
}
public struct ListedNote: Sendable, Identifiable {
    public let header: NoteHeader
    public let audioKept: Bool
    public var id: String { header.id }
    public init(header: NoteHeader, audioKept: Bool) { self.header = header; self.audioKept = audioKept }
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
/// What Delete audio did (recording R31): the sources whose WAV went to the Trash, those whose move failed, whether a WAV of
/// the note is still in its folder, and whether its audio is still kept.
public struct AudioTrashResult: Sendable, Equatable {
    public var moved: [CaptureSource] = [], failed: [CaptureSource] = []
    public var left = false, kept = false
    public init(moved: [CaptureSource] = [], failed: [CaptureSource] = [], left: Bool = false, kept: Bool = false) {
        self.moved = moved; self.failed = failed; self.left = left; self.kept = kept
    }
}
public struct RecoveryResult: Sendable {
    public var pending: [ResumeCandidate] = []
    public var failures: [NoteStoreFailure] = []
    /// The notes saved as recording, as a crash leaves them, that recovery saved complete (processing): Stop's work (R47).
    public var recovered: [NoteHeader] = []
}
/// One serial owner of every note mutation. Recording and note consumers call these methods, never write note.json directly.
public actor NoteStore {
    public let root: URL
    private let limit: Int
    private let atomicWrite: @Sendable (Data, URL) throws -> Void
    private let removeRetainedFile: @Sendable (URL) throws -> Void
    private let trashItem: @Sendable (URL) throws -> URL?
    private let liveSave: Duration
    private var progressSnapshot: NoteCodec.ProgressSnapshot?
    /// The note being recorded as its last live window left it, and since when a line of it waits to be saved (recording R34), so
    /// a long call's whole note is neither read nor written at each window. `load` gives it, so any other change of the note
    /// saves its lines too, Stop's among them.
    private var live: (note: StoredNote, waitingSince: ContinuousClock.Instant?)?
    /// `liveSaveSeconds` is how long a live line may wait to be saved; 0 saves each live window. The closures let tests fail a write or a deletion, or keep the Trash in a folder of their own; the defaults are the
    /// production operations.
    public init(dir: DataDir, headerLimit: Int, liveSaveSeconds: Double = 0,
                atomicWrite: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) },
                removeRetainedFile: @escaping @Sendable (URL) throws -> Void = { url in
                    // Removing a recorded source or stop file must never recurse into a directory.
                    try url.withUnsafeFileSystemRepresentation { path in
                        guard let path else { throw NoteFileError.invalid }
                        guard unlink(path) == 0 else {
                            if errno == ENOENT { throw CocoaError(.fileNoSuchFile) }
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                    }
                },
                trashItem: @escaping @Sendable (URL) throws -> URL? = { url in
                    var moved: NSURL?
                    try FileManager.default.trashItem(at: url, resultingItemURL: &moved)
                    return moved as URL?
                }) throws {
        liveSave = .seconds(liveSaveSeconds)
        self.atomicWrite = atomicWrite; self.removeRetainedFile = removeRetainedFile; self.trashItem = trashItem
        root = dir.root.appending(path: "notes", directoryHint: .isDirectory); limit = headerLimit
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let found = try folders()
        DispatchQueue.concurrentPerform(iterations: found.count) { removeStaleTemps(in: found[$0]) }
        // The sound of an import a quit cut short (import R3); Delia runs once at a time, so none is being written. Only the
        // exact name `importTemp` gives, as a plain file: another file, a folder or a link is not Delia's, and stays.
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))
        where name.hasPrefix("import-") && name.hasSuffix(".wav") && UUID(uuidString: String(name.dropFirst(7).dropLast(4))) != nil {
            let url = root.appending(path: name), values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isRegularFile == true && values?.isSymbolicLink != true { unlink(url.path(percentEncoded: false)) }
        }
    }
    /// import R3: a new temp file for an imported file's sound, `import-<UUID>.wav` in the notes folder, where no listing
    /// reads it.
    public nonisolated func importTemp() -> URL { root.appending(path: "import-\(UUID().uuidString).wav") }
    /// import R3, R4: a note made from an imported file's sound: saved processing with the computer's sound as what it
    /// recorded, `samples` long, then `audio` moved in as its `system.wav`. One that cannot be made leaves no note and no
    /// `audio`.
    public func importNote(title: String, startMs: Int64, startLocal: String, audio: URL, samples: Int) throws -> StoredNote {
        var made: String?
        do {
            let endMs = try recoveryEnd(startMs: startMs, samples: samples)
            var note = try create(startMs: startMs, title: title, startLocal: startLocal, status: .processing)
            made = note.header.id
            note.header.endMs = endMs; note.header.stopSamples = samples; note.header.recorded = [.system]
            note.header.sources = note.header.sources.map { var s = $0; s.received = s.kind == .system; return s }
            note = try save(note)
            try FileManager.default.moveItem(at: audio, to: folder(note.header.id).appending(path: CaptureSource.system.file))
            return note
        } catch {
            try? FileManager.default.removeItem(at: audio)
            if let made, let folder = try? folder(made) { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
    }
    private nonisolated func folders() throws -> [URL] { try noteFolders(root) }
    public nonisolated func folder(_ id: String) throws -> URL { try noteFolder(root, id) }
    /// `status: .ready` makes a draft (note R16); the default is a recording's note. `ownTitle` marks `title` as the one Record
    /// gives a note itself (summary R27), in the same write.
    public func create(startMs: Int64, title: String, startLocal: String, status: NoteStatus = .recording, ownTitle: Bool = false) throws -> StoredNote {
        var number = startMs
        while true {
            let id = String(number), directory = try folder(String(number))
            if mkdir(directory.path, 0o700) == 0 {
                var note = StoredNote(header: NoteHeader(id: id, title: title, startMs: startMs, startLocal: startLocal))
                note.header.status = status
                if ownTitle { note.header.titleOwn = true }
                do { return try save(note) }
                catch { try? FileManager.default.removeItem(at: directory); throw error }
            }
            guard errno == EEXIST, number < Int64.max else { throw POSIXError(.EIO) }
            number += 1
        }
    }
    /// Every write is schema 2, 3 for a note holding the user's changes to its transcript, or 4 while it has the mark of a
    /// title Delia gave (`NoteCodec.version`); a
    /// schema 1 note is upgraded by its next successful save, never by a read. Returns the note as written.
    @discardableResult public func save(_ note: StoredNote) throws -> StoredNote {
        var note = note; note.header.schemaVersion = NoteCodec.version(note)
        let bytes = try NoteCodec.encode(note, limit: limit)
        try writeNote(bytes, header: note.header)
        if live?.note.header.id == note.header.id {
            live = note.header.status == .recording && note.header.endMs == nil ? (note, nil) : nil
        }
        return note
    }
    private func writeNote(_ bytes: Data, header: NoteHeader) throws {
        try atomicWrite(bytes, folder(header.id).appending(path: "note.json"))
        if header.status == .processing, header.runGeneration != nil {
            progressSnapshot = NoteCodec.ProgressSnapshot(header: header, saved: bytes)
        } else if progressSnapshot?.header.id == header.id {
            progressSnapshot = nil
        }
    }
    public func update(_ id: String, _ change: @Sendable (inout StoredNote) throws -> Void) throws -> StoredNote {
        var note = try load(id); try change(&note); return try save(note)
    }
    public func load(_ id: String) throws -> StoredNote {
        if let live, live.note.header.id == id { return live.note }
        let url = try folder(id).appending(path: "note.json")
        let data = try Data(contentsOf: url) // I/O failures never rename a file.
        do {
            let note = try NoteCodec.decode(data)
            guard note.header.id == id else { throw NoteFileError.invalid }
            return note
        } catch NoteFileError.newer { throw NoteFileError.newer }
        catch {
            // If quarantine fails, preserve the original and report the error; never overwrite it with defaults.
            guard Darwin.rename(url.path, url.path + ".bad") == 0 else { throw POSIXError(.EIO) }
            throw NoteFileError.invalid
        }
    }
    /// The note as its file holds it, read off the actor and changing nothing, not even an invalid file's quarantine: for
    /// search, which reads many notes and must never hold a save (search R1). Atomic writes let it read beside them.
    public nonisolated func read(_ id: String) throws -> StoredNote { try readNote(folder(id)) }
    private nonisolated func readHeader(_ folder: URL) throws -> NoteHeader { try readNoteHeader(folder, limit: limit) }
    public func list() async throws -> NoteListing {
        let folders = try folders()
        // Suspend the caller while independent bounded header reads use the system pool.
        // Atomic note writes permit concurrent readers; no body, index or cache is loaded.
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let listing = scanHeaders(in: folders, limit: self.limit) { header in
                    ListedNote(header: header, audioKept: try self.audioKeptOnDisk(header))
                }
                continuation.resume(returning: Self.sorted(NoteListing(notes: listing.rows, unreadable: listing.unreadable)))
            }
        }
    }
    private nonisolated static func sorted(_ value: NoteListing) -> NoteListing {
        var listing = value
        listing.notes.sort { listedFirst($0.header, $1.header) }
        return listing
    }
    /// The listing's order (note R7): the later start first, then the longer id, then the greater one.
    public nonisolated static func listedFirst(_ a: NoteHeader, _ b: NoteHeader) -> Bool {
        if a.startMs != b.startMs { return a.startMs > b.startMs }
        return a.id.count == b.id.count ? a.id > b.id : a.id.count > b.id.count
    }
    public func audioKept(_ h: NoteHeader) throws -> Bool { try audioKeptOnDisk(h) }
    private nonisolated func audioKeptOnDisk(_ h: NoteHeader) throws -> Bool {
        guard !h.recorded.isEmpty else { return false }
        let dir = try folder(h.id)
        return h.recorded.allSatisfy { source in
            (Self.recordingBytes(dir.appending(path: source.file, directoryHint: .notDirectory)) ?? 0) >= 44
        }
    }
    /// R31. One metadata read for type and size. A symbolic link, even to a valid WAV,
    /// is neither retained audio nor a source to remove.
    public nonisolated static func recordingBytes(_ url: URL) -> Int64? {
        url.withUnsafeFileSystemRepresentation { path in
            var info = stat()
            guard let path, lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return info.st_size
        }
    }
    /// Persist processing before returning the queue. No model, task or timer starts here.
    public func recover(length: @Sendable (URL) throws -> Int,
                        reconcile: @Sendable (URL, Int) throws -> Void) throws -> RecoveryResult {
        var result = RecoveryResult()
        // Finish the scan synchronously on this actor before mutating any notes. Ready
        // calls need no audio check during recovery. Only unfinished notes are sorted.
        let unfinished = scanHeaders(in: try folders(), limit: limit) { header in
            header.status == .recording || header.status == .processing ? header : nil
        }
        for entry in unfinished.rows.sorted(by: Self.listedFirst) {
            var note: StoredNote
            // A note which fails to load (quarantined if malformed) is reported and skipped, never blocking the others.
            do { note = try load(entry.id) }
            catch { result.failures.append(NoteStoreFailure(id: entry.id, code: Self.loadFailureCode(error), source: nil)); continue }
            // A failed save, or an end time out of range, is reported and the note left as it is on disk for the next
            // launch; recovery goes on with the others (R22).
            do {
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
                // Save failures stay outside the audio error handlers: they are never audio-unreadable.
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
                if entry.status == .recording { result.recovered.append(note.header) }
            } catch {
                let code = (error as? POSIXError)?.code == .EOVERFLOW ? "note-invalid" : "save-failed"
                result.failures.append(NoteStoreFailure(id: entry.id, code: code, source: nil))
            }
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
    /// Record into a draft (note R16): it becomes the recording's note at the click's time, keeping its id and My notes,
    /// and takes the recording's `title` only while its own is still `untitled`, checked in the same turn as the save, so a
    /// name the user typed is never undone (note R18). The mark of a title Delia gave is set in that same branch, only when
    /// `ownTitle` says the recording's title is Record's own, and cleared there for a calendar meeting's (summary R27).
    public func attachCapture(_ id: String, startMs: Int64, startLocal: String, title: String, untitled: String,
                              generation: String, ownTitle: Bool) throws -> StoredNote {
        let attached = try update(id) { note in
            guard note.header.status == .ready, note.header.recorded.isEmpty, note.header.endMs == nil,
                  note.body.lines.isEmpty, note.body.speakers.isEmpty else { throw NoteFileError.invalid }
            note.header.startMs = startMs; note.header.startLocal = startLocal
            if let taken = CalendarRules.title(current: note.header.title, given: untitled, event: title) {
                note.header.title = taken; note.header.titleOwn = ownTitle ? true : nil
            }
            note.header.stopSamples = nil; note.header.status = .recording
            note.header.sources = CaptureSource.allCases.map(SourceInfo.init)
            note.header.captureGeneration = generation; note.header.captureSequence = 0
        }
        clearStop(id)
        return attached
    }
    /// Undoes a start in which no source delivered sound, for a draft Record attached to: it is the draft it was, with the
    /// My notes typed meanwhile (note R16). A source that enrolled and then never started delivered none. The unstarted
    /// capture's WAVs, which hold no audio, go first, so the next Record can create them again; a failed removal throws and
    /// leaves the note as it was. The draft's title comes back only while the note still has `recordingTitle`, the one
    /// Record gave it: a name the user typed meanwhile stays (note R18).
    public func revertUnstarted(_ id: String, to draft: NoteHeader, recordingTitle: String) throws -> StoredNote {
        let dir = try folder(id), remove = removeRetainedFile
        let reverted = try update(id) { note in
            guard draft.id == id, !note.header.sources.contains(where: \.received), note.header.status == .recording else {
                throw NoteFileError.invalid
            }
            for source in CaptureSource.allCases where FileManager.default.fileExists(atPath: dir.appending(path: source.file).path) {
                try remove(dir.appending(path: source.file))
            }
            if note.header.title == recordingTitle { note.header.title = draft.title }
            note.header.titleOwn = nil // a draft's title is no name Record gave (summary R27)
            note.header.startMs = draft.startMs; note.header.startLocal = draft.startLocal
            note.header.sources = draft.sources; note.header.recorded = []; note.header.status = .ready
            note.header.captureGeneration = nil; note.header.captureSequence = nil
            note.header.endMs = nil; note.header.stopSamples = nil
        }
        clearStop(id)
        return reverted
    }
    /// Undoes a start in which no source delivered sound, for a note Record made (note R16, recording R25): it becomes a draft
    /// titled `title`, with fresh sources, keeping its id and whatever My notes it holds, through `revertUnstarted`, and
    /// a name the user typed instead of `recordingTitle`. It is never removed, so text typed while the start was undone
    /// always has a note to save into.
    public func draftUnstarted(_ id: String, title: String, recordingTitle: String) throws -> StoredNote {
        var draft = try load(id).header
        draft.title = title; draft.sources = CaptureSource.allCases.map(SourceInfo.init)
        return try revertUnstarted(id, to: draft, recordingTitle: recordingTitle)
    }
    /// The user's title, in any status (note R18): it changes only the title of the latest saved note, in one actor turn,
    /// so neither the recording's nor the transcription's saves undo it, nor it theirs. A blank title is refused. The title is
    /// the user's from then on: the mark of one Delia gave goes (summary R27).
    public func rename(_ id: String, to title: String) throws -> StoredNote {
        guard !Self.blank(title) else { throw NoteFileError.invalid }
        return try update(id) { $0.header.title = title; $0.header.titleOwn = nil }
    }
    /// Summary R27: Delia's name for a note, in one actor turn, only while `gate` is open and the note still has the title
    /// `from` it was read with, compared scalar by scalar; and, unless the user asked for it (`asked`, Name the call), the mark
    /// of a title Delia gave, and its meeting file names no calendar meeting: none, or one with no event. The title is Delia's
    /// from then on, so a later summary names the call again; the user's mark of their changes stays as it is. Nil, and
    /// nothing written, otherwise.
    public func renameIf(_ id: String, from: String, to: String, limits: MeetingLimits, gate: RunGate, asked: Bool = false) throws -> StoredNote? {
        guard gate.isOpen, !Self.blank(to) else { return nil }
        var note = try load(id)
        guard note.header.title.unicodeScalars.elementsEqual(from.unicodeScalars) else { return nil }
        if !asked {
            guard note.header.titleOwn == true else { return nil }
            switch readMeeting(id, limits: limits) {
            case .none: break
            case .file(let file) where file.event == nil: break
            default: return nil
            }
        }
        note.header.title = to; note.header.titleOwn = true
        return try save(note)
    }
    /// The name the user gave a speaker of a ready note, for this note only (note R19); refused while the note records or
    /// is written, as the transcription builds its speakers again then.
    public func renameSpeaker(_ id: String, speaker: String, to name: String) throws -> StoredNote {
        guard !Self.blank(name) else { throw NoteFileError.invalid }
        return try update(id) { note in
            guard note.header.status == .ready, let index = note.body.speakers.firstIndex(where: { $0.id == speaker }) else {
                throw NoteFileError.invalid
            }
            note.body.speakers[index].name = name; note.body.edited = true
        }
    }
    /// Two speakers of a ready note are one person (note R19): `from`'s lines go to `into`; `automatic` tells a name Delia gave.
    /// With the note as saved, what Undo takes back.
    public func mergeSpeakers(_ id: String, from: String, into: String, automatic: @Sendable (NoteSpeaker) -> Bool) throws -> (note: StoredNote, merge: SpeakerMerge) {
        var note = try load(id)
        guard note.header.status == .ready, let merge = DeliaCore.mergeSpeakers(&note.body, from: from, into: into, automatic: automatic) else {
            throw NoteFileError.invalid
        }
        note.body.edited = true
        return (try save(note), merge)
    }
    /// Undo of `merge` (note R19); refused with `invalid` once the note no longer has its speakers, as after a new transcript.
    public func unmergeSpeakers(_ id: String, _ merge: SpeakerMerge) throws -> StoredNote {
        try update(id) { note in
            guard note.header.status == .ready, DeliaCore.unmergeSpeakers(&note.body, merge) else { throw NoteFileError.invalid }
            note.body.edited = true
        }
    }
    /// The words the user fixed in one line of a ready note (note R20). Its id, speaker and times stay: nothing else in
    /// the note is made from the words.
    public func editLine(_ id: String, line: String, text: String) throws -> StoredNote {
        guard !Self.blank(text) else { throw NoteFileError.invalid }
        return try update(id) { note in
            guard note.header.status == .ready, let index = note.body.lines.firstIndex(where: { $0.id == line }) else {
                throw NoteFileError.invalid
            }
            note.body.lines[index].text = text; note.body.edited = true
        }
    }
    private nonisolated static func blank(_ text: String) -> Bool { text.allSatisfy { $0.isWhitespace } }
    /// Moves the note's folder, note.json and its recording, to the Trash, where Finder can put it back (note R17).
    /// Refused while the note records or is written, checked in the same actor turn as the move, so every later save of it
    /// fails instead of making the folder again. A move that fails deletes nothing. Returns where the Trash put it.
    @discardableResult public func trash(_ id: String) throws -> URL? {
        let dir = try folder(id)
        let status = try readHeader(dir).status
        guard status != .recording, status != .processing else { throw NoteFileError.invalid }
        return try trashItem(dir)
    }
    /// Recording R31: Delete audio moves each WAV of a ready note that is in its folder to the Trash, where Finder can put it
    /// back, each on its own: a move that fails leaves that file and is reported by its source, one moved before it staying
    /// moved. Refused with `invalidState`, moving nothing, unless the note is ready, checked in the same actor turn as the moves.
    public func trashAudio(_ id: String) throws -> AudioTrashResult {
        let dir = try folder(id), header = try readHeader(dir)
        guard header.status == .ready else { throw RunStoreError.invalidState }
        var result = AudioTrashResult()
        for source in wavs(dir) {
            do { _ = try trashItem(dir.appending(path: source.file)); result.moved.append(source) }
            catch { result.failed.append(source) }
        }
        result.left = !wavs(dir).isEmpty; result.kept = try audioKeptOnDisk(header)
        return result
    }
    /// Recording R31: a WAV of the note is in its folder, whole or a file a failed move or a sweep left; read off the actor.
    public nonisolated func audioFilesLeft(_ id: String) -> Bool { (try? folder(id)).map { !wavs($0).isEmpty } ?? false }
    /// The sources whose WAV is in `dir` as a plain file, never a link.
    private nonisolated func wavs(_ dir: URL) -> [CaptureSource] {
        CaptureSource.allCases.filter { source in
            Self.recordingBytes(dir.appending(path: source.file, directoryHint: .notDirectory)) != nil
        }
    }
    /// Recording R47: the notes whose audio a copy owes, which no sweep takes, as it takes no stuck note's, until it is released.
    private nonisolated let copying = Mutex<Set<String>>([])
    /// Recording R47: no sweep takes note `id`'s audio from now until `releaseAudio`; taken at once, off the actor, so a copy
    /// holds it before its note can be ready, and a sweep under way sees it before it deletes that note's audio.
    public nonisolated func holdAudio(_ id: String) { _ = copying.withLock { $0.insert(id) } }
    public nonisolated func releaseAudio(_ id: String) { _ = copying.withLock { $0.remove(id) } }
    /// Recording R31, and R43 with `before`: the ready notes' audio over `budget` goes, oldest first, and before that the
    /// audio of each ready note that started before `before`, whatever the budget; a note a copy holds keeps it (R47).
    public func sweep(budget: Int64, before: Int64? = nil) throws -> RetentionResult {
        var result = RetentionResult()
        // Only the metadata reads run concurrently. The actor stays occupied until
        // validation, copy checks and file removal have all finished, as in recovery.
        let audio = scanNoteFiles(try folders()) { dir -> (URL, Int64)? in
            // Partial leftovers still count, including an unlisted source.
            let bytes = CaptureSource.allCases.reduce(Int64(0)) { sum, source in
                sum + (Self.recordingBytes(dir.appending(path: source.file, directoryHint: .notDirectory)) ?? 0)
            }
            return bytes > 0 ? (dir, bytes) : nil
        }.rows
        // If all sources together fit, the ready subset fits too. Only read headers
        // for notes with audio and only when size or age could require a deletion.
        guard before != nil || audio.reduce(Int128(0), { $0 + Int128($1.1) }) > budget else { return result }
        let ready = scanNoteFiles(audio) { dir, bytes -> RetainedAudio? in
            let header = try readNoteHeader(dir, limit: self.limit)
            guard header.status == .ready else { return nil }
            return RetainedAudio(id: header.id, startMs: header.startMs, status: .ready, bytes: bytes)
        }
        try sweepInOrder(ready.rows, budget: budget, before: before) { note in
            let id = note.id
            do {
                // Header listing is not proof that the note's transcript and other body fields are valid.
                guard try load(id).header.status == .ready else { throw NoteFileError.invalid }
            } catch {
                result.failures.append(NoteStoreFailure(id: id, code: Self.loadFailureCode(error), source: nil))
                return note.bytes
            }
            let dir = try folder(id)
            var left: Int64 = 0
            var removed = false
            let sources = wavs(dir)
            // A hold taken since the rows were read, as Try again's while this sweep runs, keeps the note's audio (R47).
            if copying.withLock({ $0.contains(id) }) { return note.bytes }
            for source in sources {
                let url = dir.appending(path: source.file, directoryHint: .notDirectory)
                do { try removeRetainedFile(url); removed = true }
                catch CocoaError.fileNoSuchFile {}
                catch {
                    result.failures.append(NoteStoreFailure(id: id, code: "delete-failed", source: source))
                    left += Self.recordingBytes(url) ?? 0
                }
            }
            if removed { result.changed.append(id) }
            return left
        }
        return result
    }
}

/// One accepted transcription run: its note, its generation and the language revision it was accepted with.
public struct RunToken: Sendable, Equatable {
    public let id: String, generation: String
    public let languageRevision: Int
    public init(id: String, generation: String, languageRevision: Int) {
        self.id = id; self.generation = generation; self.languageRevision = languageRevision
    }
    fileprivate func matches(_ header: NoteHeader) -> Bool {
        header.id == id && header.status == .processing && header.runGeneration == generation
            && (header.languageRevision ?? 0) == languageRevision
    }
}
/// Why a run starts: Stop or launch recovery, Retry of a failed note, or re-transcription of a ready one.
public enum RunPurpose: Sendable { case stopped, retry, retranscribe(MeetingLanguage) }
public enum RunStoreError: Error { case stale, unavailable, invalidState, revisionOverflow }
/// The language revision and run generation a queued request saw; a request that no longer matches is stale.
public struct RunExpectation: Sendable {
    public let revision: Int, generation: String?
    public init(_ header: NoteHeader) { revision = header.languageRevision ?? 0; generation = header.runGeneration }
}
public struct RetentionUpdate: Sendable {
    public let availability: [AudioAvailability], failures: [NoteStoreFailure]
    public init(availability: [AudioAvailability] = [], failures: [NoteStoreFailure] = []) {
        self.availability = availability; self.failures = failures
    }
}
public struct AudioAvailability: Sendable, Equatable {
    public let id: String, audioKept: Bool
    public init(id: String, audioKept: Bool) { self.id = id; self.audioKept = audioKept }
}
// Kept in this file so the run operations can use the actor's private header reader.
// Each operation validates and saves in one actor turn, with no suspension between its check and its save.
extension NoteStore {
    /// Never materialize an oversized replacement before its header has been checked.
    private func progressBytes(in dir: URL, expected: Int) throws -> Data? {
        let file = try FileHandle(forReadingFrom: dir.appending(path: "note.json"))
        defer { try? file.close() }
        guard try file.seekToEnd() == UInt64(expected) else { return nil }
        try file.seek(toOffset: 0)
        return try file.read(upToCount: expected + 1)
    }
    public func recordProgress(_ token: RunToken, sequence: Int) throws -> Bool {
        let dir = try folder(token.id)
        func accepts(_ header: NoteHeader) -> Bool {
            token.matches(header) && sequence > (header.runSequence ?? 0)
        }
        if let snapshot = progressSnapshot, accepts(snapshot.header),
           let data = try progressBytes(in: dir, expected: snapshot.byteCount),
           let (header, bytes) = try snapshot.advancing(to: sequence, in: data, limit: limit) {
            try writeNote(bytes, header: header)
            return true
        }
        // A stale event must leave even a damaged body alone. Check the header before loading it.
        guard try accepts(readHeader(dir)) else { return false }
        var note = try load(token.id)
        guard accepts(note.header) else { return false }
        note.header.runSequence = sequence
        try save(note)
        return true
    }
    /// Each changed note's audioKept, after the sweep's own failures. A note that cannot be reloaded is added to the
    /// failures with its load code; it never discards the rest of the result.
    public func availability(after result: RetentionResult) -> RetentionUpdate {
        var availability: [AudioAvailability] = [], failures = result.failures
        for id in result.changed {
            do { availability.append(AudioAvailability(id: id, audioKept: try audioKept(load(id).header))) }
            catch { failures.append(NoteStoreFailure(id: id, code: Self.loadFailureCode(error), source: nil)) }
        }
        return RetentionUpdate(availability: availability, failures: failures)
    }
    /// The sweep on its own, after a separate ready save: a failed sweep never turns that save into a failure.
    public func sweepAvailability(budget: Int64, before: Int64? = nil) throws -> RetentionUpdate {
        availability(after: try sweep(budget: budget, before: before))
    }
    /// Saves the language and its next revision before anyone uses it; a failed save changes nothing.
    /// After Stop has saved its cutoff, the language changes only with a re-transcription.
    public func setLanguage(_ id: String, expectedRevision: Int, to language: MeetingLanguage) throws -> StoredNote {
        try update(id) { note in
            guard (note.header.languageRevision ?? 0) == expectedRevision else { throw RunStoreError.stale }
            guard (note.header.status == .recording && note.header.endMs == nil) || note.header.status == .failed else {
                throw RunStoreError.invalidState
            }
            guard expectedRevision >= 0, expectedRevision < Int.max else { throw RunStoreError.revisionOverflow }
            note.header.language = language; note.header.languageRevision = expectedRevision + 1
            note.header.detectedLanguage = nil
        }
    }
    /// Admits a run only over every recorded source at its exact Stop length, then saves processing with the new generation.
    public func beginRun(_ id: String, generation: String, purpose: RunPurpose,
                         length: @Sendable (URL) throws -> Int, expected: RunExpectation? = nil) throws -> (RunToken, StoredNote) {
        var note = try load(id)
        if let expected {
            guard (note.header.languageRevision ?? 0) == expected.revision,
                  note.header.runGeneration == expected.generation else { throw RunStoreError.stale }
        }
        switch purpose {
        case .stopped: guard note.header.status == .processing, note.header.endMs != nil else { throw RunStoreError.invalidState }
        case .retry: guard note.header.status == .failed else { throw RunStoreError.invalidState }
        case .retranscribe: guard note.header.status == .ready else { throw RunStoreError.invalidState }
        }
        var audioFailure: String?
        if !(try audioKept(note.header)) { audioFailure = "audio-missing" }
        else if let samples = note.header.stopSamples {
            let directory = try folder(id)
            do {
                for source in note.header.recorded where try length(directory.appending(path: source.file)) != samples {
                    audioFailure = "audio-unreadable"; break
                }
            } catch { audioFailure = "audio-unreadable" }
        } else { audioFailure = "audio-unreadable" }
        if let audioFailure {
            // Only a dequeued run records the loss; a refused Retry or re-transcription leaves the note as it was.
            if case .stopped = purpose {
                note.header.status = .failed; note.body.error = NoteFailure(code: audioFailure)
                try save(note) // outside the WAV checks: a save failure propagates unchanged
            }
            throw RunStoreError.unavailable
        }
        if case .retranscribe(let language) = purpose {
            let revision = note.header.languageRevision ?? 0
            guard revision >= 0, revision < Int.max else { throw RunStoreError.revisionOverflow }
            note.header.language = language; note.header.languageRevision = revision + 1
        }
        note.header.status = .processing; note.header.runGeneration = generation; note.header.runSequence = 0
        note.body.error = nil
        note = try save(note)
        return (RunToken(id: id, generation: generation, languageRevision: note.header.languageRevision ?? 0), note)
    }
    public func runIsCurrent(_ token: RunToken) throws -> Bool {
        try token.matches(readHeader(folder(token.id)))
    }
    /// Replaces lines and speakers as a unit on the latest saved note, keeping My notes, title and warnings.
    /// A cancelled caller saves nothing: the check runs in the same actor turn as the save.
    public func finishRun(_ token: RunToken, transcript: BuiltTranscript, detected: DetectedLanguage) throws -> StoredNote {
        try Task.checkCancellation()
        guard try runIsCurrent(token) else { throw RunStoreError.stale }
        return try update(token.id) { note in
            note.header.status = .ready; note.header.detectedLanguage = detected
            note.body.lines = transcript.lines; note.body.speakers = transcript.speakers; note.body.error = nil
            note.body.edited = nil // the new transcript replaces the user's changes to the old one (note R20)
        }
    }
    /// Marks a current run failed, keeping its transcript and audio; a stale run changes nothing and gets nil.
    public func failRun(_ token: RunToken, code: String) throws -> StoredNote? {
        guard try runIsCurrent(token) else { return nil }
        return try update(token.id) { $0.header.status = .failed; $0.body.error = NoteFailure(code: code) }
    }
    /// Replaces one source's live lines while the note records; after Stop, or for a stale generation, revision or
    /// sequence, it changes nothing and returns nil. The lines are in the note at once and in its file once one has waited
    /// `liveSaveSeconds`; a save that fails leaves the note without them.
    public func replaceLive(_ id: String, captureGeneration: String, languageRevision: Int, sequence: Int,
                            source: CaptureSource, lines: [NoteLine], speakers: [NoteSpeaker]) throws -> StoredNote? {
        var note = try load(id)
        guard note.header.status == .recording, note.header.endMs == nil,
              note.header.captureGeneration == captureGeneration, (note.header.languageRevision ?? 0) == languageRevision,
              sequence > (note.header.liveSequence ?? 0) else { return nil }
        let prefix = "live-" + source.rawValue + "-"
        guard Set(lines.map(\.id)).count == lines.count, lines.allSatisfy({ $0.id.hasPrefix(prefix) }) else {
            throw RunStoreError.invalidState
        }
        note.header.liveSequence = sequence; note.body.speakers = speakers
        note.body.lines.removeAll { $0.id.hasPrefix(prefix) }
        note.body.lines = (note.body.lines + lines).sorted { ($0.startMs, $0.id) < ($1.startMs, $1.id) }
        let now = ContinuousClock.now, since = (live?.note.header.id == id ? live?.waitingSince : nil) ?? now
        guard now - since < liveSave else { note = try save(note); live = (note, nil); return note }
        note.header.schemaVersion = NoteCodec.version(note)
        try NoteCodec.validate(note) // a line refused here can never make a later save, as Stop's, fail
        live = (note, since)
        return note
    }
}

/// What a read of a note's highlights found (marks R1): its marks, none for no file or one set aside, or a file a newer
/// version wrote, left as it is.
public enum MarksRead: Sendable, Equatable { case marks([Mark]), newer }
// A note's highlights, `marks.json` beside its note file (docs/specs/marks.md R1, R2): read and changed on this actor, one
// change at a time, each saved whole before it returns.
extension NoteStore {
    /// R1: a missing file is no marks; one this version cannot read is renamed to `marks.json.bad` and is none; one a newer
    /// version wrote is left as it is. One that cannot be set aside throws, so no change ever writes over it.
    public func marks(_ id: String, limits: MarkLimits) throws -> MarksRead {
        let url = try folder(id).appending(path: "marks.json")
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return .marks([]) }
        if let version = Marks.version(data), version > Marks.version { return .newer }
        if let marks = Marks.parse(data, limits: limits) { return .marks(marks) }
        guard Darwin.rename(url.path, url.path + ".bad") == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return .marks([])
    }
    /// R2: highlights the line `line` starting at `startMs` of the ready note `id` with `comment`, or takes its highlight off,
    /// and returns the marks as saved. A highlight is refused for a line the note does not have now by both, and drops the
    /// marks of lines the note no longer has, so they fill no limit; a file a newer version wrote is never written over.
    public func mark(_ id: String, line: String, startMs: Int64, marked: Bool, comment: String?, limits: MarkLimits) throws -> [Mark] {
        let note = try load(id)
        let has = { (line: String, startMs: Int64) in
            note.header.status == .ready && note.body.lines.contains { $0.id == line && $0.startMs == startMs }
        }
        if marked, !has(line, startMs) { throw MarkError.lineGone }
        guard case .marks(var before) = try marks(id, limits: limits) else { throw MarkError.newer }
        if marked { before.removeAll { !has($0.line, $0.startMs) } }
        let after = try Marks.changed(before, line: line, startMs: startMs, marked: marked, comment: comment, limits: limits)
        try atomicWrite(Marks.encode(after), folder(id).appending(path: "marks.json"))
        return after
    }
}

/// What a read of a note's summary file found (summary R10, R11): the file, empty for none or one set aside, or a file a
/// newer version wrote, left as it is.
public enum SummaryRead: Sendable, Equatable { case file(SummaryFile), newer }
/// Where an answer goes in the file: the summary, or the follow-up of that id.
public enum SummarySlot: Sendable, Equatable, Hashable { case summary, followUp(String) }
/// Why a save or a tick is refused: the note changed since the run read it, a newer version's file, the answer ticked is
/// not the one shown, no such task, or a file R10 would refuse.
/// An automatic save is refused too when its run was stopped (`stopped`) or the slot holds an answer already (`present`).
public enum SummaryStoreError: Error, Sendable, Equatable { case changed, newer, answerChanged, noTask, invalid, stopped, present }
// A note's summary, `summary.json` beside its note file (docs/specs/summary.md R10, R11, R14, R18): read and changed on this
// actor, each change saved whole before it returns.
extension NoteStore {
    /// R11: a missing file is no summary; one this version cannot read is renamed to `summary.json.bad` and is none; one a
    /// newer version wrote is left as it is. One that cannot be set aside throws, so nothing ever writes over it.
    public func summary(_ id: String) throws -> SummaryRead {
        let url = try folder(id).appending(path: "summary.json")
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return .file(SummaryFile()) }
        if let version = SummaryFile.version(data), version > SummaryFile.newest { return .newer }
        if let file = SummaryFile.parse(data) { return .file(file) }
        guard Darwin.rename(url.path, url.path + ".bad") == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return .file(SummaryFile())
    }
    /// Search R1: the saved summary's text, off the actor; nil for none, and for a file this version cannot read or a newer
    /// one wrote, which it leaves as it is: only `summary` sets a file aside.
    public nonisolated func readSummary(_ id: String) -> String? { (try? folder(id)).flatMap(readSummaryText) }
    /// R14, R15: `answer` saved in `slot`, the rest of the file as it was, only while the note is ready with the title, My
    /// notes, speakers and lines it was `readWith`, its meeting file still has the `people` and `agenda` the run read, a
    /// file a newer version wrote or one that cannot be read being none, and `gate` still counts `edits` changes typed into
    /// it: checked and written under the gate's lock in one turn of the actor, so neither typing nor another change, a
    /// people change too, lands between the two. `changed` otherwise, and the earlier file stays. An automatic run's save
    /// (R24) is refused in the same turn while its gate `run` is closed (`stopped`) and, with `onlyIfNone`, while the slot holds
    /// an answer (`present`).
    public func saveAnswer(_ id: String, slot: SummarySlot, answer: SummaryAnswer, readWith read: StoredNote, people: [String],
                           agenda: String?, limits: MeetingLimits, edits: Int, gate: EditGate, onlyIfNone: Bool = false,
                           gate run: RunGate? = nil) throws -> SummaryFile {
        let saved = try gate.ifUnchanged(id, edits) { () throws -> SummaryFile in
            if let run, !run.isOpen { throw SummaryStoreError.stopped }
            let note = try load(id)
            let meeting = if case .file(let file)? = try? meeting(id, limits: limits) { file } else { MeetingFile() }
            // Names as Windows compares them, scalar by scalar.
            let scalars = { (text: String) in Array(text.unicodeScalars) }
            guard note.header.status == .ready, note.header.title == read.header.title, note.body.myNotes == read.body.myNotes,
                  note.body.speakers == read.body.speakers, note.body.lines == read.body.lines,
                  meeting.attendees.map(scalars) == people.map(scalars), meeting.agenda.map(scalars) == agenda.map(scalars) else {
                throw SummaryStoreError.changed
            }
            guard case .file(var file) = try summary(id) else { throw SummaryStoreError.newer }
            if onlyIfNone, file[slot] != nil { throw SummaryStoreError.present }
            file[slot] = answer
            guard let data = file.encoded() else { throw SummaryStoreError.invalid }
            try atomicWrite(data, folder(id).appending(path: "summary.json"))
            return file
        }
        guard let saved else { throw SummaryStoreError.changed }
        return saved
    }
    /// R18: the `task`-th task of the answer in `slot` ticked or not, only while that answer is the one written at
    /// `createdMs`; nothing else of it changes.
    public func tick(_ id: String, slot: SummarySlot, createdMs: Int64, task: Int, checked: Bool) throws -> SummaryFile {
        guard case .file(var file) = try summary(id) else { throw SummaryStoreError.newer }
        guard var answer = file[slot], answer.createdMs == createdMs else { throw SummaryStoreError.answerChanged }
        guard let text = ticked(answer.text, task: task, checked: checked) else { throw SummaryStoreError.noTask }
        answer.text = text; file[slot] = answer
        guard let data = file.encoded() else { throw SummaryStoreError.invalid }
        try atomicWrite(data, folder(id).appending(path: "summary.json"))
        return file
    }
}

private extension SummaryFile {
    subscript(slot: SummarySlot) -> SummaryAnswer? {
        get { switch slot { case .summary: summary; case .followUp(let kind): followUps[kind] } }
        set { switch slot { case .summary: summary = newValue; case .followUp(let kind): followUps[kind] = newValue } }
    }
}

/// What a read of a note's meeting file found (people R2): the file, empty for none or one set aside, or a file a newer
/// version wrote, left as it is.
public enum MeetingRead: Sendable, Equatable { case file(MeetingFile), newer }
/// Why a change of the people is refused: a file a newer version wrote, or one R1 would refuse, which is never written.
public enum MeetingStoreError: Error, Sendable, Equatable { case newer, invalid }
// A note's meeting file, `meeting.json` beside its note file (docs/specs/people.md R1 to R4): read and changed on this actor,
// each change applied to what is saved when its turn comes and saved whole before it returns.
extension NoteStore {
    /// R2: a missing file is none; one this version cannot read, by the strict reader too, is renamed to `meeting.json.bad`,
    /// replacing an earlier one, and is none; one a newer version wrote is left as it is, whatever syntax it holds. One that
    /// cannot be set aside throws, so nothing writes over it.
    public func meeting(_ id: String, limits: MeetingLimits) throws -> MeetingRead {
        let url = try folder(id).appending(path: "meeting.json")
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return .file(MeetingFile()) }
        if let version = MeetingFile.version(data), version > MeetingFile.version { return .newer }
        if (try? JSONGuard.check(data)) != nil, let file = MeetingFile.parse(data, limits: limits) { return .file(file) }
        guard Darwin.rename(url.path, url.path + ".bad") == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return .file(MeetingFile())
    }
    /// R1, R3: `change` applied to the file as saved now, in the same turn of the actor as the write, of a note in any
    /// status, a draft too; the file is written whole and returned, with whether it was written. A change that gives nil
    /// writes nothing and returns the file as saved; `newer` for a file a newer version wrote and `invalid` for one R1 would
    /// refuse, and the earlier file stays.
    public func changePeople(_ id: String, limits: MeetingLimits, _ change: @Sendable (MeetingFile) throws -> MeetingFile?) throws
        -> (file: MeetingFile, wrote: Bool) {
        _ = try load(id)
        guard case .file(let before) = try meeting(id, limits: limits) else { throw MeetingStoreError.newer }
        guard let after = try change(before) else { return (before, false) }
        guard let data = after.encoded(limits) else { throw MeetingStoreError.invalid }
        try atomicWrite(data, folder(id).appending(path: "meeting.json"))
        return (after, true)
    }
    /// R4: the event a recording took, brought to the note's meeting file.
    public func takeEvent(_ id: String, event: EventPeople, limits: MeetingLimits) throws -> MeetingFile {
        try changePeople(id, limits: limits) { $0.taking(event, limits: limits) }.file
    }
    /// People R2, search R2: the note's meeting file, off the actor, changing nothing: a broken or newer file is
    /// `unreadable` and stays as it is; only `meeting` sets a file aside.
    public nonisolated func readMeeting(_ id: String, limits: MeetingLimits) -> MeetingState {
        guard let folder = try? folder(id) else { return .unreadable }
        return DeliaStore.readMeeting(folder, limits: limits)
    }
    /// Ask R2: the call a question reads, off the actor, changing nothing and never waiting for a save: a ready note that is
    /// no draft, with its summary and its people and agenda, its lines by their speakers' names. Nil when it is no call, cannot
    /// be read now, or its summary file cannot be, so it never goes by its transcript in place of a summary it has; a meeting
    /// file it cannot read is no people.
    public nonisolated func readAskCall(_ id: String, limits: MeetingLimits) -> AskCall? {
        guard let folder = try? folder(id), let note = try? readNote(folder), note.header.status == .ready, !note.header.isDraft else { return nil }
        let summary: String?
        switch readSummaryState(folder) {
        case .none: summary = nil
        case .text(let text): summary = text
        case .unreadable: return nil
        }
        let meeting = if case .file(let file) = DeliaStore.readMeeting(folder, limits: limits) { file } else { MeetingFile() }
        let names = Dictionary(note.body.speakers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return AskCall(title: note.header.title, start: note.header.startLocal, minutes: callMinutes(startMs: note.header.startMs, endMs: note.header.endMs),
                       people: meeting.attendees, agenda: meeting.agenda, myNotes: note.body.myNotes, summary: summary,
                       lines: note.body.lines.map { SummaryLine(speaker: names[$0.speaker] ?? $0.speaker, startMs: $0.startMs, text: $0.text) })
    }
}

private let stopLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "store")
// Why a note's recording stopped by itself, `stop.json` beside its note file (docs/specs/note.md R25): written whole on this
// actor, read off it without changing anything.
extension NoteStore {
    /// R25: the stop file of a recording stopped at its call's end, or with `quiet` after a long quiet (recording R34), written
    /// whole through the store's atomic write; a file a newer version wrote is never written over (`StopFileError.newer`), and
    /// nothing is written then.
    public func saveStop(_ id: String, quiet: Bool = false) throws {
        if readStop(id) == .newer { throw StopFileError.newer }
        try atomicWrite(StopFile.bytes(quiet: quiet), folder(id).appending(path: "stop.json"))
    }
    /// R25: the note's stop file, changing nothing: none for no file, unreadable for one this version cannot read or cannot
    /// read now, newer for one a newer version wrote.
    public nonisolated func readStop(_ id: String) -> StopRead {
        guard let url = try? folder(id).appending(path: "stop.json") else { return .unreadable }
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return .none } catch { return .unreadable }
        return StopFile.read(data)
    }
    /// R25: a note made a draft again or given a new capture loses its version 1 stop file after its save, in the same turn,
    /// so a later recording into it never shows a stale line. A file this version cannot read stays as it is, and one that
    /// cannot be removed is logged and stays, so the save that called it succeeds as it would without it.
    fileprivate func clearStop(_ id: String) {
        guard [.callEnded, .quiet].contains(readStop(id)), let url = try? folder(id).appending(path: "stop.json") else { return }
        do { try removeRetainedFile(url) } catch { stopLog.error("stop-file-remove-failed") }
    }
}
