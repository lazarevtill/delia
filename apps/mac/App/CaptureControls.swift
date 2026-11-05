import DeliaCore
import SwiftUI

struct CaptureControls: View {
    let recording: RecordingController
    let permissions: PermissionController
    var body: some View {
        VStack(alignment: .leading) {
            Button(recording.state == .idle ? S.recordStart() : S.recordStop()) {
                if recording.state == .idle { recording.record() } else { recording.stop() }
            }
            .disabled(recording.state == .stopping)
            if !recording.message.isEmpty { Text(recording.message) }
            ForEach(recording.snapshots, id: \.info.kind) { source in
                Text(S.captureSourceState(source.info.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem(),
                    source.connected ? S.notesStatusRecording() : S.recordSourceOff()))
                ProgressView(value: Double(source.level), total: 1)
                ForEach(source.info.warnings, id: \.self) { Text(warning($0, name: source.info.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem())) }
            }
            if permissions.microphone == .unavailable { Text(S.notesWarningUnavailable(S.recordSourceMicrophone())) }
            if permissions.system == .unavailable { Text(S.notesWarningUnavailable(S.recordSourceSystem())) }
            if permissions.microphone == .muted { Text(S.setupFailMicMuted()) }
            if permissions.microphoneAccess.needsSettings {
                Text(S.captureMicDenied())
                Button(S.captureOpenSettings()) { permissions.openSettings(.microphone) }.help(S.captureMicUsage())
            }
            if permissions.systemAccess.needsSettings {
                Text(S.captureSystemDenied())
                Button(S.captureOpenSettings()) { permissions.openSettings(.system) }.help(S.captureSystemUsage())
            }
        }
    }
    private func warning(_ warning: CaptureWarning, name: String) -> String {
        switch warning {
        case .interrupted: S.notesWarningInterrupted(name)
        case .disconnected: S.notesWarningDisconnected(name)
        case .unavailable: S.notesWarningUnavailable(name)
        case .overrun: S.notesWarningOverrun(name)
        case .writeFailed: S.notesWarningWriteFailed(name)
        }
    }
}
