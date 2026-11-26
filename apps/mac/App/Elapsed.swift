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

/// Note R21: a note's start as the window shows it, in Delia's language and the system's regional format while that is in
/// it, the year only when it is not this year's; with `day` false only the hour and the minute, under the list's day.
func startShown(_ startLocal: String, day: Bool = true) -> String {
    startText(startLocal, thisYear: Calendar.current.component(.year, from: .now), locale: startShownLocale(), day: day)
}
/// Note R21: the locale a start is written in.
func startShownLocale() -> Locale { startLocale(language: S.appLanguage(), system: .current) }

/// A source's warning, naming that source in plain words: the microphone, or the computer's sound.
func warningText(_ warning: CaptureWarning, source: CaptureSource) -> String {
    let name = source == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem()
    return switch warning {
    case .interrupted: S.captureWarningInterrupted(name)
    case .disconnected: S.captureWarningDisconnected(name)
    case .unavailable: source == .microphone ? S.captureWarningUnavailableMicrophone() : S.captureWarningUnavailableSystem()
    case .overrun: S.captureWarningOverrun(name)
    case .writeFailed: S.captureWarningWriteFailed(name)
    }
}
