import DeliaCore
import SwiftUI

/// The elapsed time, ticking once a second only while on screen (`visible` pauses the schedule).
struct ElapsedText: View {
    let startMs: Int64
    let paused: Bool
    let visible: Bool
    /// Only the clock, for the island, whose mascot shows recording or paused; VoiceOver still reads the whole line.
    var compact = false
    var font = Font.system(.caption, design: .monospaced)
    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !visible)) { context in
            let clock = clockText(max(0, Int64(context.date.timeIntervalSince1970 * 1000) - startMs))
            let line = paused ? S.recordPausedElapsed(clock) : S.recordElapsed(clock)
            Text(compact ? clock : line)
                .font(font).lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityLabel(line)
        }
    }
}

func warningText(_ warning: CaptureWarning, name: String) -> String {
    switch warning {
    case .interrupted: S.captureWarningInterrupted(name)
    case .disconnected: S.captureWarningDisconnected(name)
    case .unavailable: S.captureWarningUnavailable(name)
    case .overrun: S.captureWarningOverrun(name)
    case .writeFailed: S.captureWarningWriteFailed(name)
    }
}
