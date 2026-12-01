// A copy of each recorded call's audio in a folder the user chooses (docs/specs/recording.md R47): Settings' choice, kept as a
// bookmark; the copies, one at a time, off the main actor at low priority, as each recording stops; and the note page's line
// for one that could not be saved. In that folder Delia only adds a copy: it never replaces, moves or changes a file there, and
// removes only Delia's unfinished copies, or any older than a day, and a claim of its own.

import AppKit
import AVFoundation
import DeliaCore
import DeliaStore
import SwiftUI

/// R47: the folder the copies go to, as `settings.json` keeps it, a bookmark, with its name, read from the bookmark itself, so a
/// folder on a disk not connected still has one; a bookmark with no name in it is no folder.
struct AudioCopyFolder: Equatable, Sendable {
    let bookmark: Data, name: String
    init?(_ bookmark: Data?) {
        guard let bookmark, let name = URL.resourceValues(forKeys: [.nameKey], fromBookmarkData: bookmark)?.name else { return nil }
        self.bookmark = bookmark; self.name = name
    }
}

/// R47: a copy's name, before ` 2`, ` 3`… and `.m4a`: the note's title and its local start, `<title> <YYYY-MM-DD HH.mm>`, with
/// `-` for each character a file name on any disk cannot hold, `/ \ : ? " * < > |` and the control characters; the title starts
/// with no dot, so the file never hides, and holds at most 200 bytes, so the name fits; a title with nothing left is `fallback`.
func callCopyName(_ title: String, startLocal: String, fallback: String) -> String {
    func held(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { "/\\:?\"*<>|".unicodeScalars.contains($0) || $0.properties.generalCategory == .control ? "-" : $0 }))
    }
    var name = held(title)
    while let first = name.first, first == "." || first.isWhitespace { name.removeFirst() }
    while let last = name.last, last.isWhitespace || name.utf8.count > 200 { name.removeLast() }
    return (name.isEmpty ? fallback : name) + " " + held(startLocal.replacing(":", with: "."))
}

/// R47: the name an unfinished copy starts with in the chosen folder, followed by the install's mark that wrote it
/// (`audioCopyWriter`), `-` and its own id.
let unfinishedCopy = ".delia-unfinished-copy-"

/// R47: the unfinished copies left in `folder`, as when Delia quit or crashed while one was written: a plain file of that name
/// this install wrote (`writer`), or another's not changed for `olderThan` seconds, as one whose Mac stopped writing it; never a
/// folder or a link, and never another Mac's copy under way.
nonisolated func removeLeftoverCopies(in folder: URL, writer: String, olderThan: TimeInterval, now: Date = Date()) {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
    for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(unfinishedCopy) {
        let url = folder.appending(path: name)
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true, values.isSymbolicLink != true else { continue }
        let abandoned = values.contentModificationDate.map { now.timeIntervalSince($0) > olderThan } ?? false
        if name.hasPrefix(unfinishedCopy + writer + "-") || abandoned { try? FileManager.default.removeItem(at: url) }
    }
}

/// R47: a file as the volume knows it, to tell Delia's own claim from a file put in its place.
struct FileID: Equatable, Sendable { let device: dev_t, inode: ino_t }
/// R47: `out` is still the empty file Delia's claim made.
nonisolated func isEmptyClaim(_ out: URL, _ claim: FileID) -> Bool {
    var info = stat()
    return lstat(out.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_size == 0
        && FileID(device: info.st_dev, inode: info.st_ino) == claim
}
/// R47: the finished file at `url` reads back as `frames` samples, so a copy whose end never landed, as on a disk that filled, is
/// never published.
nonisolated func copyIsWhole(_ url: URL, frames: Int) -> Bool { (try? AVAudioFile(forReading: url))?.length == Int64(frames) }

/// R47: puts a file's bytes on the disk itself, through its descriptor: `F_FULLFSYNC`, or `fsync` on a volume without it.
typealias CopyFlush = @Sendable (Int32) throws -> Void
let flushToDisk: CopyFlush = { fd in
    if fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
/// R47: keeps where a copy is being published in its owed entry, on the disk, before it is.
typealias CopyRecord = @Sendable (PublishedCopy) async -> Void

/// R47: writes the whole mix of `tracks` (playback R1), to the end of the longest, as AAC in an `.m4a`, mixed `part` samples at a
/// time, into an unfinished file in `folder` marked with `writer`, flushes it to the disk and reads it back whole, then publishes
/// it (`publishCopy`). Whatever fails, the unfinished file goes. Returns the copy.
nonisolated func writeCallCopy(_ tracks: [FileHandle], part: Int, in folder: URL, name: String, writer: String,
                               record: @escaping CopyRecord = { _ in }, rename: ClipRename = clipRename,
                               flush: CopyFlush = flushToDisk) async throws -> URL {
    // Each track's samples, to the end of its data whatever its header says.
    let lengths = try tracks.map { Int(max(0, Int64(try $0.seekToEnd()) - 44) / 2) }, total = lengths.max() ?? 0
    let temp = folder.appending(path: unfinishedCopy + writer + "-" + UUID().uuidString + ".m4a")
    do {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Double(sampleRate), AVNumberOfChannelsKey: 1]
        let file = try AVAudioFile(forWriting: temp, settings: settings, commonFormat: .pcmFormatInt16, interleaved: false)
        var offset = 0
        while offset < total {
            let count = min(max(1, part), total - offset)
            let samples = mixed(try zip(tracks, lengths).map { track, length in try readSamples(track, from: offset, count: min(count, max(0, length - offset))) })
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)),
                  let channel = buffer.int16ChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
            for (i, sample) in samples.enumerated() { channel[i] = sample }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            try file.write(from: buffer)
            offset += count
        }
        file.close()
        let made = Darwin.open(temp.path, O_RDWR)
        guard made >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(made) }
        try flush(made)
        guard copyIsWhole(temp, frames: total) else { throw CocoaError(.fileWriteUnknown) }
        return try await publishCopy(temp, in: folder, name: name, record: record, rename: rename, flush: flush)
    } catch {
        try? FileManager.default.removeItem(at: temp)
        throw error
    }
}

/// R47: publishes the finished file `temp` under the first free name of `name`, `name 2`, `name 3`…, keeping first in its owed entry
/// the name, the file's id and its length (`record`), so a relaunch knows the file as this copy. It is published by an exclusive
/// rename, which never replaces a file. On a volume without one, as exFAT, the name is claimed by creating a file of Delia's own
/// there, which fails on any file there, the finished copy is written into that file through its descriptor and flushed, and the
/// unfinished file goes: a file another program puts at that name is never written or replaced. A claim whose writing fails is
/// emptied through its descriptor and removed while it is still Delia's empty file.
nonisolated func publishCopy(_ temp: URL, in folder: URL, name: String, record: CopyRecord, rename: ClipRename,
                             flush: CopyFlush) async throws -> URL {
    var info = stat()
    guard lstat(temp.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let bytes = Int64(info.st_size)
    var exclusive = true, number = 0
    while true {
        number += 1
        let file = (number == 1 ? name : "\(name) \(number)") + ".m4a", out = folder.appending(path: file)
        if exclusive {
            await record(PublishedCopy(name: file, inode: UInt64(info.st_ino), bytes: bytes))
            let failed = rename(temp.path, out.path, UInt32(RENAME_EXCL))
            if failed == 0 { return out }
            if failed == EEXIST { continue }
            guard failed == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: failed) ?? .EIO) }
            exclusive = false
        }
        let claim = Darwin.open(out.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
        if claim < 0 {
            let code = errno
            if code == EEXIST { continue }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        var made = stat()
        guard fstat(claim, &made) == 0 else { Darwin.close(claim); throw POSIXError(.EIO) }
        do {
            await record(PublishedCopy(name: file, inode: UInt64(made.st_ino), bytes: bytes))
            let reader = try FileHandle(forReadingFrom: temp), writer = FileHandle(fileDescriptor: claim, closeOnDealloc: false)
            while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty { try writer.write(contentsOf: chunk) }
            try flush(claim)
            Darwin.close(claim)
            try? FileManager.default.removeItem(at: temp)
            return out
        } catch {
            ftruncate(claim, 0); Darwin.close(claim)
            if isEmptyClaim(out, FileID(device: made.st_dev, inode: made.st_ino)) { unlink(out.path) }
            throw error
        }
    }
}

/// R47: a copy published before a quit or a crash cut its bookkeeping short: the recorded file is in the folder, the same file,
/// whole; one cut short while it was written through its claim, still the same file and shorter, is removed so it is written
/// again; anything else at that name is another's, and the copy takes the next name.
enum PublishedState: Equatable { case whole, cutShort, other }
nonisolated func publishedState(_ copy: PublishedCopy, in folder: URL) -> PublishedState {
    var info = stat()
    guard lstat(folder.appending(path: copy.name).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, UInt64(info.st_ino) == copy.inode else {
        return .other
    }
    return Int64(info.st_size) == copy.bytes ? .whole : Int64(info.st_size) < copy.bytes ? .cutShort : .other
}

/// R47: where the chosen folder is now: its bookmark resolved without asking or mounting, with a fresh bookmark when the folder
/// was moved or renamed; a folder in a Trash is a folder gone.
nonisolated func resolveFolder(_ folder: AudioCopyFolder) throws -> (url: URL, fresh: Data?) {
    var stale = false
    let url = try URL(resolvingBookmarkData: folder.bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
    guard !url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) else { throw CocoaError(.fileNoSuchFile) }
    return (url, stale ? try? url.bookmarkData() : nil)
}

/// How a copy ended, and the folder's fresh bookmark when it was moved or renamed.
struct CopyOutcome: Sendable {
    enum End: Sendable { case copied, gone, failed }
    let end: End, fresh: Data?
}
/// The writer a copy publishes with: `writeCallCopy` unless a test holds it.
typealias CopyWrite = @Sendable (_ tracks: [FileHandle], _ part: Int, _ folder: URL, _ name: String, _ writer: String,
                                 _ record: @escaping CopyRecord) async throws -> URL

/// R47: one copy, off the main actor. A copy published before a quit is done. Otherwise the note's tracks are opened before its
/// audio is checked to be kept, as Save clip… opens them, so a note whose audio is gone ends `gone` whatever the folder; then the
/// folder is found, the copy's own cut-short file and the unfinished copies left there removed, and the copy written. A failure
/// is logged by its code.
nonisolated func copyCall(_ header: NoteHeader, store: NoteStore, folder: AudioCopyFolder, published: PublishedCopy?, name: String,
                          writer: String, part: Int, leftover: TimeInterval, write: CopyWrite, record: @escaping CopyRecord) async -> CopyOutcome {
    var fresh: Data?
    do {
        var cutShort: URL?
        if let published, let place = try? resolveFolder(folder) {
            fresh = place.fresh
            switch publishedState(published, in: place.url) {
            case .whole: return CopyOutcome(end: .copied, fresh: fresh)
            case .cutShort: cutShort = place.url.appending(path: published.name)
            case .other: break
            }
        }
        let dir = try store.folder(header.id)
        let tracks = try openTracks(header.recorded.map { dir.appending(path: $0.file) })
        guard !tracks.isEmpty, try await store.audioKept(header) else { return CopyOutcome(end: .gone, fresh: nil) }
        let place = try resolveFolder(folder)
        fresh = place.fresh ?? fresh
        if let cutShort { unlink(cutShort.path) }
        removeLeftoverCopies(in: place.url, writer: writer, olderThan: leftover)
        _ = try await write(tracks, part, place.url, name, writer, record)
        return CopyOutcome(end: .copied, fresh: fresh)
    } catch {
        appLog.error("audio-copy-failed \((error as NSError).code, privacy: .public)")
        return CopyOutcome(end: .failed, fresh: fresh)
    }
}

/// R47: the copies, each after the ones asked for before it, off the main actor at background priority, so Stop, the run and the
/// note becoming ready never wait for one. A copy is owed from before its note is saved complete until it is in the folder or its
/// audio is gone, in `settings.json` (`audioCopiesOwed`, kept across a quit or a crash), and its note's audio is held from the
/// sweep while it is owed, also after a failure; each copy ends with a sweep, as one meanwhile passed that audio by.
@MainActor @Observable final class AudioCopies {
    /// The notes whose copy failed, or whose audio was gone before it was copied, with the folder it was for: the note page says so,
    /// with Try again while the audio is kept.
    private(set) var failed: [String: AudioCopyFolder] = [:]
    /// The copy asked for last, which ends after every one before it.
    @ObservationIgnored private(set) var last: Task<Void, Never>?
    /// The sweep each copy ends with: the store's, by the user's choices (`connectAudioCopies`).
    @ObservationIgnored var sweep: @MainActor () async -> Void = {}
    @ObservationIgnored private let store: NoteStore
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let part: Int
    @ObservationIgnored private let leftover: TimeInterval
    @ObservationIgnored private let write: CopyWrite
    /// The notes this holds from the sweep, and those with a copy asked for that has not ended, by the choice it was asked under.
    @ObservationIgnored private var held: Set<String> = []
    @ObservationIgnored private var asked: [String: Int] = [:]
    /// Counts the folder choices, each twice, as it starts and once it is saved: a copy asked for under an earlier count is not
    /// written. A copy waits for a choice being saved before it looks.
    @ObservationIgnored private var choice = 0
    @ObservationIgnored private var saving: Task<Bool, Never>?
    /// `part` is how many samples are mixed and written at a time and `leftoverHours` how long another install's unfinished copy
    /// stays; the copies owed from before are held from the sweep at once, before any sweep can run.
    init(store: NoteStore, settings: AppSettings, part: Int, leftoverHours: Int,
         write: @escaping CopyWrite = { try await writeCallCopy($0, part: $1, in: $2, name: $3, writer: $4, record: $5) }) {
        self.store = store; self.settings = settings; self.part = part; leftover = TimeInterval(leftoverHours) * 3600; self.write = write
        for entry in settings.value.audioCopiesOwed { hold(entry.id) }
    }
    private func hold(_ id: String) { if held.insert(id).inserted { store.holdAudio(id) } }
    private func release(_ id: String) { if held.remove(id) != nil { store.releaseAudio(id) } }
    /// Owed or no longer, saved as Delia's own bookkeeping, so Quit waits for it. A copy owed while no folder is saved when its turn
    /// comes, as one asked while Stop saving copies was being saved, is not taken; one asked under another folder is asked again
    /// into the new one (`choose`), so its entry stands.
    private func owe(_ id: String, _ owed: Bool) {
        settings.keep {
            if !owed { $0.audioCopiesOwed.removeAll { $0.id == id } }
            else if $0.audioCopyFolder != nil, !$0.audioCopiesOwed.contains(where: { $0.id == id }) { $0.audioCopiesOwed.append(OwedCopy(id: id)) }
        }
    }
    private func forget(_ id: String) { owe(id, false); release(id) }
    /// This install's mark in its unfinished copies' names, saved with the folder; made here for a folder saved before it.
    private func writer() -> String {
        if let mark = settings.value.audioCopyWriter { return mark }
        let mark = UUID().uuidString
        settings.keep { $0.audioCopyWriter = $0.audioCopyWriter ?? mark }
        return settings.value.audioCopyWriter ?? mark
    }
    /// R47: Stop's, and launch recovery's: the copies of notes about to be saved complete, owed and on the disk first.
    func owe(before ids: [String]) async {
        guard AudioCopyFolder(settings.value.audioCopyFolder) != nil, !ids.isEmpty else { return }
        for id in ids { hold(id); owe(id, true) }
        await settings.settle()
    }
    /// R47, at launch before recovery: the notes a crash left recording, owed before recovery saves them complete.
    func oweUnfinished() async -> [String] {
        guard AudioCopyFolder(settings.value.audioCopyFolder) != nil else { return [] }
        let ids = ((try? await store.list())?.notes ?? []).filter { $0.header.status == .recording }.map(\.id)
        await owe(before: ids)
        return ids
    }
    /// R47: note `header`'s call copied into the folder chosen, owed and its audio held at once; nothing without a folder, or while
    /// a copy of the note is asked for under this choice.
    @discardableResult func copy(_ header: NoteHeader) -> Task<Void, Never>? {
        let id = header.id
        guard let folder = AudioCopyFolder(settings.value.audioCopyFolder), asked[id] != choice else { return nil }
        let chosen = choice
        asked[id] = chosen; failed[id] = nil; hold(id); owe(id, true)
        let name = callCopyName(header.title, startLocal: header.startLocal, fallback: S.exportDefaultName())
        let writer = writer(), before = last, store = store, part = part, leftover = leftover, write = write, settings = settings
        // Where it is being published is kept whatever the choice since: it names a file that is there.
        let record: CopyRecord = { copy in
            await MainActor.run { settings.keep { if let at = $0.audioCopiesOwed.firstIndex(where: { $0.id == id }) { $0.audioCopiesOwed[at].published = copy } } }
            await settings.settle()
        }
        let task = Task(priority: .background) {
            await before?.value
            _ = await saving?.value
            defer { if asked[id] == chosen { asked[id] = nil } }
            guard chosen == choice else { return }
            let published = settings.value.audioCopiesOwed.first { $0.id == id }?.published
            let outcome = await Task.detached(priority: .background) {
                await copyCall(header, store: store, folder: folder, published: published, name: name, writer: writer, part: part,
                               leftover: leftover, write: write, record: record)
            }.value
            if let fresh = outcome.fresh { settings.keep { if $0.audioCopyFolder == folder.bookmark { $0.audioCopyFolder = fresh } } }
            if chosen == choice {
                if outcome.end != .failed { forget(id) }
                failed[id] = outcome.end == .copied ? nil : AudioCopyFolder(outcome.fresh) ?? folder
            }
            await sweep()
        }
        last = task
        return task
    }
    /// R47: Try again: the copy that failed, once more.
    @discardableResult func retry(_ header: NoteHeader) -> Task<Void, Never>? { copy(header) }
    /// Asks again, in order, the copies owed and the ones held, as when a folder is chosen or at launch; a note whose files are not
    /// there leaves the list, while one that is there and cannot be read stays owed and held and says so.
    private func askAgain(_ ids: [String]) async {
        for id in ids {
            do { copy(try await store.load(id).header) }
            catch {
                let note = try? store.folder(id).appending(path: "note.json")
                if let note, FileManager.default.fileExists(atPath: note.path) {
                    appLog.error("audio-copy-note-unreadable \((error as NSError).code, privacy: .public)")
                    if let folder = AudioCopyFolder(settings.value.audioCopyFolder) { failed[id] = folder }
                } else { forget(id) }
            }
        }
    }
    /// R47, at launch after recovery and before its sweep: the recordings a crash left that recovery did not save complete owe
    /// nothing; the copies owed, in their order, are asked again, then those of the recordings recovery saved complete.
    func resume(_ recovered: [NoteHeader], unfinished: [String]) async {
        let done = Set(unfinished).subtracting(recovered.map(\.id))
        for id in done { forget(id) }
        let owed = settings.value.audioCopiesOwed.map(\.id).filter { !done.contains($0) }
        guard AudioCopyFolder(settings.value.audioCopyFolder) != nil else { for id in owed { forget(id) }; return }
        await askAgain(owed)
        for header in recovered { copy(header) }
    }
    /// R47: Choose folder… and Stop saving copies, saved before taken. A folder chosen, the same or another, keeps every copy owed
    /// and its hold, and asks them again into it, in order. Stop saving copies forgets them in the same save and lets their audio go
    /// to the sweep. Either way the copies asked under the earlier choice are not written, while one being written ends in its folder
    /// from the files it opened. False when it could not be saved, which changes nothing.
    func choose(_ bookmark: Data?) async -> Bool {
        choice += 1
        let mark = UUID().uuidString, settings = settings
        let save = Task { () -> Bool in
            defer { choice += 1 }
            do {
                try await settings.update {
                    $0.audioCopyFolder = bookmark
                    if bookmark == nil { $0.audioCopiesOwed = [] } else { $0.audioCopyWriter = $0.audioCopyWriter ?? mark }
                }
                return true
            } catch { appLog.error("settings-save-failed"); return false }
        }
        saving = save
        let saved = await save.value
        if saving == save { saving = nil }
        if saved && bookmark == nil {
            failed = [:]
            for id in held { store.releaseAudio(id) }
            held = []
            await sweep()
        } else {
            let owed = settings.value.audioCopiesOwed.map(\.id)
            await askAgain(owed + held.subtracting(owed).sorted())
        }
        return saved
    }
    /// R47: Settings names the folder as it is now: a folder moved or renamed since is saved under its fresh bookmark, read off the
    /// main actor.
    func refreshFolder() async {
        guard let folder = AudioCopyFolder(settings.value.audioCopyFolder),
              let fresh = await Task.detached(priority: .utility, operation: { (try? resolveFolder(folder))?.fresh }).value else { return }
        settings.keep { if $0.audioCopyFolder == folder.bookmark { $0.audioCopyFolder = fresh } }
    }
}

/// R47: each recording Stop saves complete is owed before that save and copied into the folder chosen then; at launch, before
/// recovery, the recordings a crash left are owed, and after it, before its sweep, the copies owed are asked again; each copy ends
/// with the sweep by the user's choices.
@MainActor func connectAudioCopies(_ copies: AudioCopies, recording: RecordingController) {
    recording.owesCopy = { [weak copies] in await copies?.owe(before: [$0]) }
    recording.savedComplete = { [weak copies] in copies?.copy($0.header) }
    recording.launchOwes = { [weak copies] in await copies?.oweUnfinished() ?? [] }
    recording.launchCopies = { [weak copies] in await copies?.resume($0, unfinished: $1) }
    copies.sweep = { [weak recording] in await recording?.sweepAudio() }
}

/// Settings' "Also save each call's audio to" (R47): the folder's name, as it is now, once one is chosen, Choose folder…, which asks
/// with the open panel as a sheet on the window, and Stop saving copies. A choice is saved before it is taken, on the settings
/// worker, so Quit waits for it; one that cannot be saved changes nothing and says so.
struct AudioCopyRows: View {
    let runtime: AppRuntime
    @State private var notSaved = false
    var body: some View {
        let folder = AudioCopyFolder(runtime.appSettings.value.audioCopyFolder)
        LabeledContent(S.settingsAudioCopyMac()) {
            HStack {
                if let folder { Text(folder.name).lineLimit(1).truncationMode(.middle) }
                Button(S.settingsAudioCopyChooseMac()) { choose() }
            }
        }
        .task { await runtime.audioCopies.refreshFolder() }
        if folder != nil { Button(S.settingsAudioCopyClearMac()) { save(nil) } }
        if notSaved { Text(S.captureChoiceNotSaved()).font(.caption) }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        let answer: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do { save(try url.bookmarkData()) }
            catch { appLog.error("audio-copy-bookmark-failed \((error as NSError).code, privacy: .public)"); notSaved = true }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: answer) } else { answer(panel.runModal()) }
    }
    private func save(_ bookmark: Data?) {
        runtime.settingsWork.run { notSaved = await !runtime.audioCopies.choose(bookmark) }
    }
}
