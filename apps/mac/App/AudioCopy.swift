// A copy of each recorded call's audio in a folder the user chooses (docs/specs/recording.md R47): Settings' choice, kept as a
// bookmark; the copies, one at a time, off the main actor at low priority, as each recording stops; and the note page's line
// for one that could not be saved. In that folder Delia only adds a copy: it never replaces, moves or changes a file there, and
// removes only an unfinished copy of its own.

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
/// R47: claims `out` with a new empty file, which fails on any file there; nil when one is.
nonisolated func claimName(_ out: URL) throws -> FileID? {
    let made = Darwin.open(out.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
    if made < 0 {
        let code = errno
        if code == EEXIST { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    defer { Darwin.close(made) }
    var info = stat()
    guard fstat(made, &info) == 0 else { unlink(out.path); throw POSIXError(.EIO) }
    return FileID(device: info.st_dev, inode: info.st_ino)
}
/// R47: `out` is still the empty file Delia's claim made.
nonisolated func isEmptyClaim(_ out: URL, _ claim: FileID) -> Bool {
    var info = stat()
    return lstat(out.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_size == 0
        && FileID(device: info.st_dev, inode: info.st_ino) == claim
}
/// R47: the finished file at `url` reads back as `frames` samples, so a copy whose end never landed, as on a disk that filled, is
/// never published.
nonisolated func copyIsWhole(_ url: URL, frames: Int) -> Bool { (try? AVAudioFile(forReading: url))?.length == Int64(frames) }

/// R47: writes the whole mix of `tracks` (playback R1), to the end of the longest, as AAC in an `.m4a`, mixed `part` samples at a
/// time, into an unfinished file in `folder` marked with `writer`, reads it back whole, then publishes it under the first free name
/// of `name`, `name 2`, `name 3`…, by an exclusive rename, which never replaces a file. On a volume without one, as exFAT, the
/// name is claimed with an empty file of Delia's own, and the finished file is renamed over it only while it is still that empty
/// file. Whatever fails, the unfinished file goes, and so does the claim while it is still Delia's; nothing else in `folder` is
/// touched. Returns the copy.
nonisolated func writeCallCopy(_ tracks: [FileHandle], part: Int, in folder: URL, name: String, writer: String,
                               rename: ClipRename = clipRename) throws -> URL {
    // Each track's samples, to the end of its data whatever its header says.
    let lengths = try tracks.map { Int(max(0, Int64(try $0.seekToEnd()) - 44) / 2) }, total = lengths.max() ?? 0
    let temp = folder.appending(path: unfinishedCopy + writer + "-" + UUID().uuidString + ".m4a")
    var claim: (url: URL, id: FileID)?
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
        guard copyIsWhole(temp, frames: total) else { throw CocoaError(.fileWriteUnknown) }
        var number = 1
        while true {
            let out = folder.appending(path: (number == 1 ? name : "\(name) \(number)") + ".m4a")
            var failed = rename(temp.path, out.path, UInt32(RENAME_EXCL))
            if failed == ENOTSUP {
                guard let made = try claimName(out) else { number += 1; continue }
                claim = (out, made)
                guard isEmptyClaim(out, made) else { throw ClipError.exists }
                failed = rename(temp.path, out.path, 0)
            }
            if failed == EEXIST { number += 1; continue }
            if failed != 0 { throw POSIXError(POSIXErrorCode(rawValue: failed) ?? .EIO) }
            return out
        }
    } catch {
        try? FileManager.default.removeItem(at: temp)
        if let claim, isEmptyClaim(claim.url, claim.id) { unlink(claim.url.path) }
        throw error
    }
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
typealias CopyWrite = @Sendable (_ tracks: [FileHandle], _ part: Int, _ folder: URL, _ name: String, _ writer: String) async throws -> URL

/// R47: one copy, off the main actor: the note's tracks opened before its audio is checked to be kept, as Save clip… opens them,
/// so a note whose audio is gone ends `gone` whatever the folder; then the folder found, this install's leftovers removed, and the
/// copy written. A failure is logged by its code.
nonisolated func copyCall(_ header: NoteHeader, store: NoteStore, folder: AudioCopyFolder, name: String, writer: String, part: Int,
                          leftover: TimeInterval, write: CopyWrite) async -> CopyOutcome {
    var fresh: Data?
    do {
        let dir = try store.folder(header.id)
        let tracks = try openTracks(header.recorded.map { dir.appending(path: $0.file) })
        guard !tracks.isEmpty, try await store.audioKept(header) else { return CopyOutcome(end: .gone, fresh: nil) }
        let place = try resolveFolder(folder)
        fresh = place.fresh
        removeLeftoverCopies(in: place.url, writer: writer, olderThan: leftover)
        _ = try await write(tracks, part, place.url, name, writer)
        return CopyOutcome(end: .copied, fresh: fresh)
    } catch {
        appLog.error("audio-copy-failed \((error as NSError).code, privacy: .public)")
        return CopyOutcome(end: .failed, fresh: fresh)
    }
}

/// R47: the copies, each after the ones asked for before it, off the main actor at background priority, so Stop, the run and the
/// note becoming ready never wait for one. A copy is owed from the moment it is asked for until it is in the folder or its audio is
/// gone, in `settings.json` (`audioCopiesOwed`, kept across a quit or a crash), and its note's audio is held from the sweep while
/// it is owed, also after a failure; each copy ends with a sweep, as one meanwhile passed that audio by.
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
    /// The notes this holds from the sweep, and those with a copy asked for that has not ended.
    @ObservationIgnored private var held: Set<String> = []
    @ObservationIgnored private var asked: Set<String> = []
    /// Counts the folders chosen: a copy asked for under an earlier choice is not written.
    @ObservationIgnored private var choice = 0
    /// `part` is how many samples are mixed and written at a time and `leftoverHours` how long another install's unfinished copy
    /// stays; the copies owed from before are held from the sweep at once, before any sweep can run.
    init(store: NoteStore, settings: AppSettings, part: Int, leftoverHours: Int,
         write: @escaping CopyWrite = { try writeCallCopy($0, part: $1, in: $2, name: $3, writer: $4) }) {
        self.store = store; self.settings = settings; self.part = part; leftover = TimeInterval(leftoverHours) * 3600; self.write = write
        for id in settings.value.audioCopiesOwed { hold(id) }
    }
    private func hold(_ id: String) { if held.insert(id).inserted { store.holdAudio(id) } }
    private func release(_ id: String) { if held.remove(id) != nil { store.releaseAudio(id) } }
    /// Owed or no longer, saved as Delia's own bookkeeping, so Quit waits for it.
    private func owe(_ id: String, _ owed: Bool) {
        settings.keep { if owed { if !$0.audioCopiesOwed.contains(id) { $0.audioCopiesOwed.append(id) } } else { $0.audioCopiesOwed.removeAll { $0 == id } } }
    }
    /// This install's mark in its unfinished copies' names, saved with the folder; made here for a folder saved before it.
    private func writer() -> String {
        if let mark = settings.value.audioCopyWriter { return mark }
        let mark = UUID().uuidString
        settings.keep { $0.audioCopyWriter = $0.audioCopyWriter ?? mark }
        return settings.value.audioCopyWriter ?? mark
    }
    /// R47: note `header`'s call copied into the folder chosen, owed and its audio held at once; nothing without a folder, or while
    /// a copy of the note is asked for.
    @discardableResult func copy(_ header: NoteHeader) -> Task<Void, Never>? {
        guard let folder = AudioCopyFolder(settings.value.audioCopyFolder), asked.insert(header.id).inserted else { return nil }
        let id = header.id
        failed[id] = nil; hold(id); owe(id, true)
        let name = callCopyName(header.title, startLocal: header.startLocal, fallback: S.exportDefaultName())
        let writer = writer(), before = last, chosen = choice, store = store, part = part, leftover = leftover, write = write
        let task = Task(priority: .background) {
            await before?.value
            guard chosen == choice else { asked.remove(id); return }
            let outcome = await Task.detached(priority: .background) {
                await copyCall(header, store: store, folder: folder, name: name, writer: writer, part: part, leftover: leftover, write: write)
            }.value
            asked.remove(id)
            if let fresh = outcome.fresh { settings.keep { if $0.audioCopyFolder == folder.bookmark { $0.audioCopyFolder = fresh } } }
            if chosen == choice {
                if outcome.end != .failed { owe(id, false); release(id) }
                failed[id] = outcome.end == .copied ? nil : AudioCopyFolder(outcome.fresh) ?? folder
            }
            await sweep()
        }
        last = task
        return task
    }
    /// R47: Try again: the copy that failed, once more.
    @discardableResult func retry(_ header: NoteHeader) -> Task<Void, Never>? { copy(header) }
    /// R47, at launch before its sweep: the copies owed from before, in their order, then those of the recordings launch recovery
    /// saved complete; a note no longer there leaves the list.
    func resume(_ recovered: [NoteHeader]) async {
        for id in settings.value.audioCopiesOwed {
            if AudioCopyFolder(settings.value.audioCopyFolder) != nil, let note = try? await store.load(id) { copy(note.header) }
            else { owe(id, false); release(id) }
        }
        for header in recovered { copy(header) }
    }
    /// R47: Choose folder… and Stop saving copies: the folder saved with the copies owed forgotten, in one save before it is
    /// taken; then the copies queued are not written and the notes held for them go to the sweep, while a copy being written ends in
    /// its folder from the files it opened. False when it could not be saved, which changes nothing.
    func choose(_ bookmark: Data?) async -> Bool {
        let mark = UUID().uuidString
        do {
            try await settings.update {
                $0.audioCopyFolder = bookmark; $0.audioCopiesOwed = []
                if bookmark != nil { $0.audioCopyWriter = $0.audioCopyWriter ?? mark }
            }
        } catch { appLog.error("settings-save-failed"); return false }
        choice += 1; failed = [:]
        for id in held { store.releaseAudio(id) }
        held = []
        await sweep()
        return true
    }
    /// R47: Settings names the folder as it is now: a folder moved or renamed since is saved under its fresh bookmark, read off the
    /// main actor.
    func refreshFolder() async {
        guard let folder = AudioCopyFolder(settings.value.audioCopyFolder),
              let fresh = await Task.detached(priority: .utility, operation: { (try? resolveFolder(folder))?.fresh }).value else { return }
        settings.keep { if $0.audioCopyFolder == folder.bookmark { $0.audioCopyFolder = fresh } }
    }
}

/// R47: each recording Stop saves complete is copied into the folder chosen then, and at launch, before its sweep, the copies owed
/// and those of the recordings launch recovery finished; each copy ends with the sweep by the user's choices.
@MainActor func connectAudioCopies(_ copies: AudioCopies, recording: RecordingController) {
    recording.savedComplete = { [weak copies] in copies?.copy($0.header) }
    recording.launchCopies = { [weak copies] in await copies?.resume($0) }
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
