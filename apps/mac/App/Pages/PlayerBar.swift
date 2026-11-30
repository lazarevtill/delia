// The note's recording under its title (docs/specs/playback.md R2, R4): the system's player with the speeds of
// `playback.json`, and Save clip… for the lines chosen in the transcript; or, for a recorded note whose audio is no longer
// kept, one line that says so, or that part of it is still on this Mac (recording R31).

import AppKit
import AVKit
import DeliaCore
import DeliaStore
import SwiftUI
import UniformTypeIdentifiers

struct PlayerBar: View {
    let runtime: AppRuntime
    let note: StoredNote
    var body: some View {
        let player = runtime.player, id = note.header.id
        if let av = player.player, player.noteID == id {
            // Save clip… beside the player while both fit, else under it, so the player's controls are never cut off.
            let save = Button(S.playbackClipAs()) {
                Task { runtime.ui.noteMessage = await saveClip(note, runtime: runtime, window: NSApp.keyWindow) ?? "" }
            }.fixedSize().disabled(player.exporting)
            let view = PlayerView(player: av, speeds: player.config.speeds)
                .frame(minWidth: 440, idealWidth: 440, maxWidth: .infinity).frame(height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityLabel(S.playbackPlayer())
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { view; save }
                VStack(alignment: .leading, spacing: 8) { view; save }
            }
            if player.partial { Text(S.playbackPartial()).font(.caption).foregroundStyle(.secondary) }
        } else if note.header.status == .ready, !note.header.isDraft,
                  runtime.transcription.availability[id] == false || player.unreadable == id {
            // A WAV still in the folder of audio no longer kept, as a failed move or sweep leaves it; More's Delete audio takes it
            // (recording R31).
            let left = runtime.transcription.availability[id] == false && runtime.ui.audioOnDisk[id] == true
            Text(left ? S.playbackAudioLeftMac() : S.playbackGone()).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// AVKit's player, inline: play and pause, the position, the volume and the speeds offered, the pitch kept (R2).
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    let speeds: [Double]
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.speeds = speeds.map { AVPlaybackSpeed(rate: Float($0), localizedName: $0.formatted() + "×") }
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { if view.player !== player { view.player = player } }
}

/// Save clip… (R4): the lines chosen in the transcript, from the first's start to the last's end, saved as a WAV of the mix
/// where Save As says, as a sheet on the window; none chosen says to choose them first, and a cancel writes nothing. The
/// tracks are opened once the panel closes, and a note whose audio is then no longer kept is refused. The result is the
/// message the page shows, nil when cancelled.
@MainActor func saveClip(_ note: StoredNote, runtime: AppRuntime, window: NSWindow?, present: ClipPanel? = nil) async -> String? {
    guard !runtime.player.exporting else { return nil } // one clip at a time
    // Over the lines shown: a chosen line Hide filler words took from the transcript never widens the clip.
    let words = runtime.appSettings.value.hideFillers ? runtime.fillerWords : nil
    let shown = runtime.transcription.transcript.lines.filter { line in words.map { !onlyFillers(line.text, fillers: $0) } ?? true }
    guard let span = clipSpan(shown, selected: runtime.player.clip) else { return S.playbackClipSelect() }
    let name = String(exportFileName(note.header.title, fallback: S.exportDefaultName()).dropLast(3)) + ".wav"
    guard let place = await askClipPlace(name, window, present: present) else { return nil }
    removeUnfinishedClips(in: place.url.deletingLastPathComponent()) // one clip is written at a time, so these are left over
    // A place the panel found free is taken only while it still is; only one it confirmed replacing is replaced.
    return await saveClip(note, span: span, to: place.url, replace: place.replace, runtime: runtime)
}

/// Where a clip goes, as the save panel answered: a new file, or one the user confirmed replacing (R4).
struct ClipPlace: Equatable { let url: URL; let replace: Bool }

/// R4: the panel's answer, taken as it closes, before anything else runs: a file is there then only when the panel asked and
/// the user confirmed replacing it, so a file another writer makes later never counts as that.
// shortcut: an outside writer creating this exact file between the panel's check and this handler is taken as consent to replace; upgrade if NSSavePanel exposes its own confirmation.
func clipPlace(_ response: NSApplication.ModalResponse, _ url: URL?) -> ClipPlace? {
    guard response == .OK, let url else { return nil }
    return ClipPlace(url: url, replace: FileManager.default.fileExists(atPath: url.path))
}

/// Shows the Save panel and hands its answer, as it closes, to the closure given; a test stands in for it.
typealias ClipPanel = @MainActor (_ answer: @escaping (NSApplication.ModalResponse, URL?) -> Void) -> Void

/// The Save panel, as a sheet on the window (modal without one), its answer taken in its own completion (`clipPlace`).
@MainActor func askClipPlace(_ name: String, _ window: NSWindow?, present: ClipPanel? = nil) async -> ClipPlace? {
    let show: ClipPanel = present ?? { answer in
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.wav]
        if let window { panel.beginSheetModal(for: window) { answer($0, panel.url) } } else { answer(panel.runModal(), panel.url) }
    }
    return await withCheckedContinuation { done in show { response, url in done.resume(returning: clipPlace(response, url)) } }
}

/// R4: the clip written once its place is chosen: the plain words of what happened.
@MainActor func saveClip(_ note: StoredNote, span: ClipSpan, to url: URL, replace: Bool, runtime: AppRuntime) async -> String {
    let store = runtime.recording.store, part = runtime.player.config.clipPartSeconds * sampleRate
    runtime.player.exporting = true
    defer { runtime.player.exporting = false }
    do {
        let folder = try store.folder(note.header.id)
        let tracks = try openTracks(note.header.recorded.map { folder.appending(path: $0.file) })
        guard !tracks.isEmpty, (try? await store.audioKept(note.header)) == true else { return S.playbackGone() }
        try await Task.detached(priority: .userInitiated) { try writeClip(tracks, span: span, part: part, replace: replace, to: url) }.value
        return S.playbackClipSaved(url.lastPathComponent)
    } catch ClipError.exists {
        return S.playbackClipExists()
    } catch ClipError.unsupported {
        return S.playbackClipPlace()
    } catch {
        appLog.error("clip-failed \((error as NSError).code, privacy: .public)")
        return S.playbackClipNotSaved()
    }
}
