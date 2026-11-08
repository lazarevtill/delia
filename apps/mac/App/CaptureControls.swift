import DeliaCore
import SwiftUI

/// Record/Stop, Pause/Resume, the elapsed time, each source's state with a labelled meter, the newest live line,
/// warnings and the permission cards; the menu, Home and the note page share it.
struct CaptureControls: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    /// The surface's own visibility: the menu passes true (its content exists only while open); a page passes the
    /// window's on-screen state.
    let visible: Bool
    /// The menu has the microphone in its own submenu and no tip.
    var menu = false
    private var shownNote: String? { if case .note(let id)? = library.selection { id } else { nil } }
    var body: some View {
        let recording = runtime.recording, permissions = runtime.permissions
        VStack(alignment: .leading) {
            HStack {
                Button(recording.state == .idle ? S.recordStart() : S.recordStop()) { toggleRecording(runtime, library) }
                    .disabled(recording.state == .stopping)
                if !menu { MicrophoneButton(runtime: runtime) }
            }
            if recording.state == .recording {
                // Pause while running or resuming (a Pause wins over a Resume still reopening), Resume only while paused.
                Button(recording.pauseState == .paused ? S.recordResume() : S.recordPause()) {
                    if recording.pauseState == .paused { recording.resume() } else { recording.pause() }
                }
                if let summary = runtime.feed.summary {
                    ElapsedText(startMs: summary.startMs, paused: recording.pauseState == .paused, visible: visible)
                    if !summary.newestLine.isEmpty { Text(summary.newestLine).lineLimit(2).font(.callout) }
                }
            }
            // The tip belongs to the note shown, or on Home to the note being recorded.
            MicrophoneLines(runtime: runtime, tipNote: menu ? nil : shownNote ?? runtime.feed.summary?.noteID)
            if !recording.message.isEmpty { Text(recording.message) }
            // The call's sound turned off has no line.
            ForEach(recording.snapshots.filter { $0.info.kind == .microphone || runtime.appSettings.value.recordCallSound }, id: \.info.kind) { source in
                let name = source.info.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem()
                Text(S.captureSourceState(name, source.connected ? S.notesStatusRecording() : S.recordSourceOff()))
                ProgressView(value: Double(source.level), total: 1).accessibilityLabel(name)
                ForEach(source.info.warnings, id: \.self) { Text(warningText($0, name: name)) }
            }
            if permissions.microphone == .unavailable { Text(S.captureWarningUnavailable(S.recordSourceMicrophone())) }
            if permissions.system == .unavailable { Text(S.captureWarningUnavailable(S.recordSourceSystem())) }
            if permissions.microphone == .muted { Text(S.captureMicMuted()) }
            if permissions.microphoneAccess.needsSettings {
                Text(S.captureMicDenied()); Button(S.captureOpenSettings()) { permissions.openSettings(.microphone) }.help(S.captureMicUsage())
            }
            if permissions.systemAccess.needsSettings {
                Text(S.captureSystemDenied()); Button(S.captureOpenSettings()) { permissions.openSettings(.system) }.help(S.captureSystemUsage())
            }
        }
    }
}

/// One Record/Stop for the buttons and the menu: Record goes into the last-opened note while it is a draft.
@MainActor func toggleRecording(_ runtime: AppRuntime, _ library: NotesLibrary) {
    if runtime.recording.state == .idle { runtime.recording.record(into: library.recordTarget) } else { runtime.recording.stop() }
}
