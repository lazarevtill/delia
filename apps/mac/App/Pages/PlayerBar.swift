// The note's recording under its title (docs/specs/playback.md R2, R4): the system's player with the speeds of
// `playback.json`, and Save clip… for the lines chosen in the transcript; or, for a recorded note whose audio is no longer
// kept, one line that says so.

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
        } else if note.header.status == .ready, !isDraft(note.header),
                  runtime.transcription.availability[id] == false || player.unreadable == id {
            Text(S.playbackGone()).font(.caption).foregroundStyle(.secondary)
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
@MainActor func saveClip(_ note: StoredNote, runtime: AppRuntime, window: NSWindow?) async -> String? {
    guard !runtime.player.exporting else { return nil } // one clip at a time
    // Over the lines shown: a chosen line Hide filler words took from the transcript never widens the clip.
    let words = runtime.appSettings.value.hideFillers ? runtime.fillerWords : nil
    let shown = runtime.transcription.transcript.lines.filter { line in words.map { !onlyFillers(line.text, fillers: $0) } ?? true }
    guard let span = clipSpan(shown, selected: runtime.player.clip) else { return S.playbackClipSelect() }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = String(exportFileName(note.header.title, fallback: S.exportDefaultName()).dropLast(3)) + ".wav"
    panel.allowedContentTypes = [.wav]
    let response = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
    guard response == .OK, let url = panel.url else { return nil }
    // A place the panel found free is taken only while it still is; one it confirmed replacing is replaced.
    return await saveClip(note, span: span, to: url, replace: FileManager.default.fileExists(atPath: url.path), runtime: runtime)
}

/// R4: the clip written once its place is chosen: the plain words of what happened.
@MainActor func saveClip(_ note: StoredNote, span: ClipSpan, to url: URL, replace: Bool, runtime: AppRuntime) async -> String {
    let store = runtime.recording.store, part = runtime.player.config.clipPartSeconds * sampleRate
    runtime.player.exporting = true
    defer { runtime.player.exporting = false }
    do {
        let folder = try store.folder(note.header.id)
        let tracks = try openTracks(note.header.recorded.map { folder.appending(path: $0.file) })
        guard (try? await store.audioKept(note.header)) == true else { return S.playbackGone() }
        try await Task.detached(priority: .userInitiated) { try writeClip(tracks, span: span, part: part, replace: replace, to: url) }.value
        return S.playbackClipSaved(url.lastPathComponent)
    } catch ClipError.exists {
        return S.playbackClipExists()
    } catch {
        appLog.error("clip-failed \((error as NSError).code, privacy: .public)")
        return S.playbackClipNotSaved()
    }
}
