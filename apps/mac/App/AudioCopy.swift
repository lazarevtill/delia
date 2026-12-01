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
/// `-` for each character a file name cannot hold, `/`, `:` and the control characters; the title starts with no dot, so the
/// file never hides, and holds at most 200 bytes, so the name fits; a title with nothing left is `fallback`.
func callCopyName(_ title: String, startLocal: String, fallback: String) -> String {
    func held(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { $0 == "/" || $0 == ":" || $0.properties.generalCategory == .control ? "-" : $0 }))
    }
    var name = held(title)
    while let first = name.first, first == "." || first.isWhitespace { name.removeFirst() }
    while let last = name.last, last.isWhitespace || name.utf8.count > 200 { name.removeLast() }
    return (name.isEmpty ? fallback : name) + " " + held(startLocal.replacing(":", with: "."))
}

/// R47: the name an unfinished copy starts with in the chosen folder: one left there, as when Delia quit while it was written,
/// is Delia's own to remove.
let unfinishedCopy = ".delia-unfinished-copy-"

/// R47: writes the whole mix of `tracks` (playback R1), to the end of the longest, as AAC in an `.m4a`, mixed `part` samples at a
/// time, into an unfinished file in `folder`, which then takes the first free name of `name`, `name 2`, `name 3`…: the name is
/// claimed by creating it where no file has it, which every volume can do, and the finished file is renamed over that empty
/// claim, so no file is ever replaced. Whatever fails, the unfinished file and the claim go, and nothing else in `folder` is
/// touched. Returns the copy.
nonisolated func writeCallCopy(_ tracks: [FileHandle], part: Int, in folder: URL, name: String,
                               rename: @Sendable (String, String) -> Int32 = { Darwin.rename($0, $1) == 0 ? 0 : errno }) throws -> URL {
    // Each track's samples, to the end of its data whatever its header says.
    let lengths = try tracks.map { Int(max(0, Int64(try $0.seekToEnd()) - 44) / 2) }, total = lengths.max() ?? 0
    let temp = folder.appending(path: unfinishedCopy + UUID().uuidString + ".m4a")
    var claim: URL?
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
        var number = 1
        while true {
            let out = folder.appending(path: (number == 1 ? name : "\(name) \(number)") + ".m4a")
            let made = Darwin.open(out.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if made < 0 {
                let code = errno
                if code == EEXIST { number += 1; continue }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            Darwin.close(made); claim = out
            let failed = rename(temp.path, out.path)
            if failed != 0 { throw POSIXError(POSIXErrorCode(rawValue: failed) ?? .EIO) }
            return out
        }
    } catch {
        try? FileManager.default.removeItem(at: temp)
        if let claim { try? FileManager.default.removeItem(at: claim) }
        throw error
    }
}

/// R47: the copies, each after the ones asked for before it, off the main actor at low priority, so Stop, the run and the note
/// becoming ready never wait for one. Each holds its note's audio from the sweep from the moment it is asked for until it ends,
/// then sweeps once, as a sweep meanwhile passed that audio by.
@MainActor @Observable final class AudioCopies {
    /// The notes whose copy failed while Delia runs, with the folder it was for: the note page says so, with Try again.
    private(set) var failed: [String: AudioCopyFolder] = [:]
    /// The copy asked for last, which ends after every one before it.
    @ObservationIgnored private(set) var last: Task<Void, Never>?
    /// The sweep each copy ends with: the store's, by the user's choices (`connectAudioCopies`).
    @ObservationIgnored var sweep: @MainActor () async -> Void = {}
    @ObservationIgnored private let store: NoteStore
    @ObservationIgnored private let part: Int
    @ObservationIgnored private let write: @Sendable ([FileHandle], Int, URL, String) async throws -> URL
    /// The notes with a copy asked for that has not ended.
    @ObservationIgnored private var asked: Set<String> = []
    /// `part` is how many samples are mixed and written at a time; `write` is `writeCallCopy` unless a test holds it.
    init(store: NoteStore, part: Int,
         write: @escaping @Sendable ([FileHandle], Int, URL, String) async throws -> URL = { try writeCallCopy($0, part: $1, in: $2, name: $3) }) {
        self.store = store; self.part = part; self.write = write
    }
    /// R47: note `header`'s call copied into `folder`, its audio held from the sweep at once; nothing without a folder, or while a
    /// copy of the note is asked for. A copy that fails is logged by its code and kept in `failed`.
    @discardableResult func copy(_ header: NoteHeader, to folder: AudioCopyFolder?) -> Task<Void, Never>? {
        guard let folder, asked.insert(header.id).inserted else { return nil }
        failed[header.id] = nil
        store.holdAudio(header.id)
        let name = callCopyName(header.title, startLocal: header.startLocal, fallback: S.exportDefaultName())
        let before = last, store = store, part = part, write = write
        let task = Task {
            await before?.value
            do {
                try await Task.detached(priority: .background) {
                    var stale = false
                    let place = try URL(resolvingBookmarkData: folder.bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                                        bookmarkDataIsStale: &stale)
                    let dir = try store.folder(header.id)
                    // Opened before the audio is checked to be kept, as Save clip… opens them.
                    let tracks = try openTracks(header.recorded.map { dir.appending(path: $0.file) })
                    guard !tracks.isEmpty, try await store.audioKept(header) else { throw CocoaError(.fileReadNoSuchFile) }
                    removeUnfinishedClips(in: place, prefix: unfinishedCopy) // one copy is written at a time, so these are left over
                    _ = try await write(tracks, part, place, name)
                }.value
            } catch {
                appLog.error("audio-copy-failed \((error as NSError).code, privacy: .public)")
                failed[header.id] = folder
            }
            store.releaseAudio(header.id); asked.remove(header.id)
            await sweep()
        }
        last = task
        return task
    }
    /// R47: Try again: the copy that failed, once more, into the folder it was for.
    @discardableResult func retry(_ header: NoteHeader) -> Task<Void, Never>? { copy(header, to: failed[header.id]) }
}

/// R47: each recording Stop saves complete is copied into the folder chosen then, and each copy ends with the sweep by the user's
/// choices.
@MainActor func connectAudioCopies(_ copies: AudioCopies, recording: RecordingController, settings: AppSettings) {
    recording.savedComplete = { [weak copies] in copies?.copy($0.header, to: AudioCopyFolder(settings.value.audioCopyFolder)) }
    copies.sweep = { [weak recording] in await recording?.sweepAudio() }
}

/// Settings' "Also save each call's audio to" (R47): the folder's name once one is chosen, Choose folder…, which asks with the
/// open panel as a sheet on the window, and Stop saving copies. A choice is saved before it is taken, on the settings worker, so
/// Quit waits for it; one that cannot be saved changes nothing and says so.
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
        runtime.settingsWork.run {
            do { try await runtime.appSettings.update { $0.audioCopyFolder = bookmark }; notSaved = false }
            catch { appLog.error("settings-save-failed"); notSaved = true }
        }
    }
}
