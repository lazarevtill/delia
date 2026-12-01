import DeliaAudio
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
            RecordingNotice(recording: recording)
            // The sound system's own failure is one sentence for both sources, said once with Record's.
            if permissions.soundSystemStopped && recording.notice != .soundSystemStopped { Text(S.captureSoundSystem()) }
            // Each source's lines stay together, so none sits under the other source's row: its state and meter while
            // recording, then its warnings. The call's sound turned off has no lines.
            ForEach(CaptureSource.allCases.filter { $0 == .microphone || runtime.appSettings.value.recordCallSound }, id: \.self) { kind in
                let name = kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem()
                let snapshot = recording.snapshots.first { $0.info.kind == kind }
                if let snapshot {
                    Text(S.captureSourceState(name, snapshot.connected ? S.notesStatusRecording() : S.recordSourceOff()))
                    ProgressView(value: Double(snapshot.level), total: 1).accessibilityLabel(name)
                }
                let checkFailed = !permissions.soundSystemStopped
                    && (kind == .microphone ? permissions.microphone : permissions.system) == .unavailable
                ForEach(sourceWarnings(kind, snapshot: snapshot, checkFailed: checkFailed), id: \.self) { Text($0) }
            }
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

/// A source's warnings, each naming that source: what the recording found, then the permission check's when it could not
/// open the source and the recording does not say so already.
func sourceWarnings(_ source: CaptureSource, snapshot: SourceSnapshot?, checkFailed: Bool) -> [String] {
    let warnings = snapshot?.info.warnings ?? []
    return (warnings + (checkFailed && !warnings.contains(.unavailable) ? [.unavailable] : [])).map { warningText($0, source: source) }
}

/// One Record/Stop for the buttons and the menu: Record goes into the last-opened note while it is a draft.
@MainActor func toggleRecording(_ runtime: AppRuntime, _ library: NotesLibrary) {
    if runtime.recording.state == .idle { runtime.recording.record(into: library.recordTarget) } else { runtime.recording.stop() }
}

/// The island's Record (recording R42), also the empty Notes page's (note R7): Home's own call, or with `meeting` detection's,
/// in a new note named after it (detection R5); with `event`, the calendar meeting Home's or the heads-up's Record names
/// (calendar R10), in the open draft as Home's Record. A start that fails, straight back to idle with its notice, selects Home,
/// the one page that says why whatever page the window last showed, and calls `failed` once, which shows the window; the start
/// is watched by observation, not polled.
@MainActor func recordFromIsland(_ recording: RecordingController, library: NotesLibrary, meeting: String? = nil, event: String? = nil,
                                 goesOn: Bool = false, failed: @escaping @MainActor () -> Void) {
    if let meeting { recording.record(meeting: meeting, event: event, goesOn: goesOn) } else { recording.record(into: library.recordTarget, event: event) }
    if recording.state == .starting { watchStart(recording) { library.selection = .page(.home); failed() } }
}
@MainActor private func watchStart(_ recording: RecordingController, failed: @escaping @MainActor () -> Void) {
    withObservationTracking { _ = recording.state } onChange: {
        Task { @MainActor in
            switch recording.state {
            case .starting: watchStart(recording, failed: failed)
            case .idle: failed()
            case .recording, .stopping: break
            }
        }
    }
}
