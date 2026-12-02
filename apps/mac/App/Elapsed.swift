import DeliaCore
import DeliaStore
import SwiftUI

/// The elapsed time, ticking once a second only while on screen (`visible` pauses the schedule), and stopped at a Stop taken.
struct ElapsedText: View {
    let startMs: Int64
    /// The Stop's time once a Stop is taken: the time stops there and says the recording is saving (recording R40).
    var endMs: Int64? = nil
    let paused: Bool
    let visible: Bool
    /// Only the clock, for the island, whose mascot shows recording or paused; VoiceOver still reads the whole line.
    var compact = false
    var font = Font.system(.caption, design: .monospaced)
    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !visible || endMs != nil)) { context in
            let clock = clockText(max(0, (endMs ?? Int64(context.date.timeIntervalSince1970 * 1000)) - startMs))
            let line = endMs != nil ? S.recordSavingElapsed(clock) : paused ? S.recordPausedElapsed(clock) : S.recordElapsed(clock)
            Text(compact ? clock : line)
                .font(font).lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityLabel(line)
        }
    }
}

/// Note R21: a note's start as the window shows it, in Delia's language and the system's regional format while that is in
/// it, the year only when it is not this year's; with `day` false only the hour and the minute, under the list's day.
func startShown(_ startLocal: String, day: Bool = true) -> String {
    startText(startLocal, thisYear: startYear(now: .now, calendar: .current), locale: startShownLocale(), day: day)
}
/// Note R21: the locale a start is written in.
func startShownLocale() -> Locale { startLocale(language: S.appLanguage(), system: .current) }
/// Note R7, R21: a day's header in the Notes list, in the locale its rows' times are written in, today by `now` on the Mac's clock.
func dayShown(_ day: String, now: Date) -> String {
    dayHeader(day, now: now, calendar: .current, locale: startShownLocale(), today: S.notesDayToday(), yesterday: S.notesDayYesterday())
}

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
/// Note R23: a recorded note's warnings, one line each, microphone first; one both sources have is one line naming both, in
/// the microphone's place.
func noteWarnings(_ sources: [SourceInfo]) -> [String] {
    let microphone = sources.filter { $0.kind == .microphone }.flatMap(\.warnings), system = sources.filter { $0.kind == .system }.flatMap(\.warnings)
    return microphone.map { system.contains($0) ? bothWarningText($0) : warningText($0, source: .microphone) }
        + system.filter { !microphone.contains($0) }.map { warningText($0, source: .system) }
}
/// Note R25: the line of a recording that stopped by itself at its call's end, the note's end, the stop's own time, in local
/// `HH:mm`, or after a long quiet, its `quietMinutes` (recording R34); none for no file, one this version cannot read or a newer
/// one, a call's end with no note's end, or a quiet stop with no minutes given.
func stopLine(_ read: StopRead, endMs: Int64?, quietMinutes: Int? = nil) -> String? {
    if read == .quiet { return quietMinutes.map { S.notesStoppedQuiet(String($0)) } }
    guard read == .callEnded, let endMs else { return nil }
    let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "HH:mm"
    return S.notesStoppedCallEnded(formatter.string(from: Date(timeIntervalSince1970: Double(endMs) / 1000)))
}
/// Note R23: a warning both sources have, as one sentence naming both.
func bothWarningText(_ warning: CaptureWarning) -> String {
    switch warning {
    case .interrupted: S.notesWarningBothInterruptedMac()
    case .disconnected: S.notesWarningBothDisconnectedMac()
    case .unavailable: S.notesWarningBothUnavailableMac()
    case .overrun: S.notesWarningBothOverrunMac()
    case .writeFailed: S.notesWarningBothWriteFailedMac()
    }
}
