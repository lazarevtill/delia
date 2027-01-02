// Spec: docs/specs/mcp.md
// The local MCP server's reads of the data folder (R2, R7): its switch, its ready calls and their summaries, read without
// creating, renaming or setting aside anything, as Windows' `NoteStore::existing` and `mcp_server_on`.
import Darwin
import DeliaCore
import Foundation
import Synchronization

/// R2: whether `settings.json` in `root` turns the server on: an object of version 1 whose `mcpServer` is true, read as the
/// app's settings read it. No file, a file that cannot be read or one of another shape reads as off, and stays as it is.
public func mcpServerOn(root: URL) -> Bool {
    struct Switch: Decodable { let version: Int, mcpServer: Bool }
    guard let data = try? Data(contentsOf: root.appending(path: "settings.json")),
          let file = try? JSONDecoder().decode(Switch.self, from: data) else { return false }
    return file.version == 1 && file.mcpServer
}

/// R2, R7: the data folder at `root` read only, nil for none, which reads as the switch off. It never creates the folder,
/// sets a file aside or removes a temp, as `NoteStore` does when the app opens it, and reads each header up to
/// `headerLimit`, the bundled `recording.json`'s `mac.headerLimitBytes`.
public struct ReadOnlyLibrary: McpLibrary {
    let root: URL?, notes: URL?, headerLimit: Int
    public init(root: URL?, headerLimit: Int) {
        self.root = root; self.headerLimit = headerLimit
        notes = root?.appending(path: "notes", directoryHint: .isDirectory)
    }

    public func switchOn() -> Bool { root.map(mcpServerOn) ?? false }

    /// R7: the ready calls, newest first, as the notes list sorts them; a notes folder that is not there holds none, and a
    /// note that cannot be read is left out, as the list leaves it.
    public func calls(stoppingIf stopped: @Sendable () -> Bool = { false }) throws -> [NoteHeader] {
        guard let notes else { return [] }
        let folders: [URL]
        do { folders = try noteFolders(notes, stoppingIf: stopped) } catch CocoaError.fileReadNoSuchFile { return [] }
        let calls = scanHeaders(in: folders, limit: headerLimit, stoppingIf: stopped) { isCall($0) ? $0 : nil }
        if stopped() { throw CancellationError() }
        return calls.rows.sorted(by: NoteStore.listedFirst)
    }

    /// A ready call whole; nil for an id that is not a note's, has no file, or is no call.
    public func call(_ id: String) throws -> StoredNote? {
        guard let notes else { return nil }
        let folder: URL
        do { folder = try noteFolder(notes, id) } catch NoteFileError.invalid { return nil }
        do {
            let note = try readNote(folder)
            return isCall(note.header) ? note : nil
        } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// R7: the call's summary text; a summary file that is missing, broken or newer has none, and stays as it is.
    public func summary(_ id: String) -> String? { notes.flatMap { try? noteFolder($0, id) }.flatMap(readSummaryText) }

    /// R7: a ready note that is no draft, whose My notes were typed before any call.
    private func isCall(_ header: NoteHeader) -> Bool { header.status == .ready && !header.isDraft }
}

/// Read only the first line of independent files. The caller decides what to keep and
/// how to order the rows. A filtered row is not an unreadable note. No note is mutated.
func scanHeaders<Row: Sendable>(in folders: [URL], limit: Int, stoppingIf stopped: @Sendable () -> Bool = { false },
                                keep: @Sendable (NoteHeader) throws -> Row?) -> (rows: [Row], unreadable: Int) {
    scanNoteFiles(folders) { stopped() ? nil : try keep(readNoteHeader($0, limit: limit)) }
}

/// Wait for all independent reads before the caller starts any mutation.
func scanNoteFiles<Input: Sendable, Row: Sendable>(_ files: [Input], read: @Sendable (Input) throws -> Row?)
    -> (rows: [Row], unreadable: Int) {
    let result = Mutex((rows: [Row](), unreadable: 0))
    DispatchQueue.concurrentPerform(iterations: files.count) { index in
        autoreleasepool {
            do {
                if let row = try read(files[index]) { result.withLock { $0.rows.append(row) } }
            } catch { result.withLock { $0.unreadable += 1 } }
        }
    }
    return result.withLock { $0 }
}

/// The note folders in `notes`: folders, not links, named by a valid id. Reading only.
func noteFolders(_ notes: URL, stoppingIf stopped: () -> Bool = { false }) throws -> [URL] {
    let directory = try notes.withUnsafeFileSystemRepresentation { path in
        guard let path else { throw NoteFileError.invalid }
        guard let opened = opendir(path) else {
            switch errno {
            case ENOENT: throw CocoaError(.fileReadNoSuchFile)
            case EACCES, EPERM: throw CocoaError(.fileReadNoPermission)
            default: throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        return opened
    }
    defer { closedir(directory) }
    // APFS returns the type with the name. Check it separately only on a
    // filesystem that does not report it. A link never counts as a directory.
    var folders: [URL] = []
    while true {
        if stopped() { throw CancellationError() }
        errno = 0
        guard let item = readdir(directory) else {
            if errno == 0 { return folders }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let type = item.pointee.d_type
        guard type == DT_DIR || type == DT_UNKNOWN else { continue }
        let length = Int(item.pointee.d_namlen)
        let name = withUnsafeBytes(of: &item.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
        guard NoteCodec.validID(name) else { continue }
        let url = notes.appending(path: name, directoryHint: .isDirectory)
        if type == DT_UNKNOWN, try isNoteDirectory(url) != true { continue }
        folders.append(url)
    }
}

/// A missing folder can still be created. A link, including one whose target is
/// missing, is never a note. Check its own type in one filesystem read.
private func isNoteDirectory(_ url: URL) throws -> Bool? {
    try url.withUnsafeFileSystemRepresentation { path in
        guard let path else { throw NoteFileError.invalid }
        var info = stat()
        guard lstat(path, &info) == 0 else {
            switch errno {
            case ENOENT: return nil
            case EACCES, EPERM: throw CocoaError(.fileReadNoPermission)
            default: throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        return info.st_mode & S_IFMT == S_IFDIR
    }
}

/// The folder of note `id` in `notes`; an id that is not valid, or a folder that is a link, throws.
func noteFolder(_ notes: URL, _ id: String) throws -> URL {
    guard NoteCodec.validID(id) else { throw NoteFileError.invalid }
    let url = notes.appending(path: id, directoryHint: .isDirectory)
    if try isNoteDirectory(url) == false { throw NoteFileError.invalid }
    return url
}

/// The note in `folder` as its file holds it, changing nothing, not even an invalid file's quarantine: for search and the
/// MCP server, which read many notes and must never hold a save (search R1). Atomic writes let it read beside them.
func readNote(_ folder: URL) throws -> StoredNote {
    let note = try NoteCodec.decode(Data(contentsOf: folder.appending(path: "note.json", directoryHint: .notDirectory)))
    guard note.header.id == folder.lastPathComponent else { throw NoteFileError.invalid }
    return note
}

/// The header of the note in `folder`: its first line, read up to `limit` bytes, never the body.
func readNoteHeader(_ folder: URL, limit: Int) throws -> NoteHeader {
    let file = try FileHandle(forReadingFrom: folder.appending(path: "note.json", directoryHint: .notDirectory))
    defer { try? file.close() }
    var bytes = Data()
    while bytes.count <= limit {
        guard let block = try file.read(upToCount: min(4096, limit + 1 - bytes.count)), !block.isEmpty else {
            try NoteCodec.rejectIncompleteHeader(bytes)
        }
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

/// Search R1, mcp R7: the saved summary's text in `folder`; nil for none, and for a file this version cannot read or a newer
/// one wrote, which it leaves as it is: only `NoteStore.summary` sets a file aside.
func readSummaryText(_ folder: URL) -> String? { if case .text(let text) = readSummaryState(folder) { text } else { nil } }

/// What a read that changes nothing found of a note's summary file (ask R2): no summary, a missing file or one with none,
/// its text, or a file it cannot read now, broken or written by a newer version, which it leaves as it is.
public enum SummaryState: Sendable, Equatable { case none, text(String), unreadable }

/// Ask R2: the summary file in `folder`, read without setting anything aside.
func readSummaryState(_ folder: URL) -> SummaryState {
    let data: Data
    do { data = try Data(contentsOf: folder.appending(path: "summary.json")) } catch CocoaError.fileReadNoSuchFile { return .none } catch { return .unreadable }
    guard let file = SummaryFile.parse(data) else { return .unreadable }
    return file.summary.map { .text($0.text) } ?? .none
}

/// What a read that changes nothing found of a note's meeting file (people R2): none, the file, or one it cannot read now,
/// broken or written by a newer version, which it leaves as it is.
public enum MeetingState: Sendable, Equatable { case none, file(MeetingFile), unreadable }

/// People R2, search R2: the meeting file in `folder`, read as strictly as `NoteStore.meeting` reads it, without setting
/// anything aside: only `NoteStore.meeting` does.
func readMeeting(_ folder: URL, limits: MeetingLimits) -> MeetingState {
    let data: Data
    do { data = try Data(contentsOf: folder.appending(path: "meeting.json")) } catch CocoaError.fileReadNoSuchFile { return .none } catch { return .unreadable }
    guard (try? JSONGuard.check(data)) != nil else { return .unreadable }
    return MeetingFile.parse(data, limits: limits).map { .file($0) } ?? .unreadable
}
