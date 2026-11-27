// A note's start as the window shows it (docs/specs/note.md R21): the stored `startLocal` in the UI language, read as written.

import Foundation

/// R21: `startLocal`, `YYYY-MM-DD HH:MM`, as that wall time in UTC, so a format in UTC never moves it; nil when it is not
/// of that form or names no real day or time.
public func startInstant(_ startLocal: String) -> Date? {
    // Read on its bytes, not by a Regex, which took 50 µs a start: the notes list reads every note's start at each change (R7).
    let b = Array(startLocal.utf8)
    guard b.count == 16, b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"), b[10] == UInt8(ascii: " "), b[13] == UInt8(ascii: ":") else { return nil }
    var n: [Int] = []
    for range in [0..<4, 5..<7, 8..<10, 11..<13, 14..<16] {
        guard b[range].allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
        n.append(b[range].reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) })
    }
    guard n[3] < 24, n[4] < 60 else { return nil }
    var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
    let parts = DateComponents(year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4])
    return parts.isValidDate(in: utc) ? utc.date(from: parts) : nil
}

/// R21: the short month, the day, the hour and the minute in `locale`, the year only when it is not `thisYear`; with `day`
/// false only the hour and the minute. A start that names no real day or time shows as it is.
public func startText(_ startLocal: String, thisYear: Int, locale: Locale, day: Bool = true) -> String {
    guard let at = startInstant(startLocal) else { return startLocal }
    var style = Date.FormatStyle(locale: locale, timeZone: .gmt).hour().minute()
    if day { style = style.month(.abbreviated).day() }
    if day && !startLocal.hasPrefix(String(format: "%04d-", thisYear)) { style = style.year() }
    return at.formatted(style)
}

/// R21: the year a start's year is compared with: `now`'s year on the Gregorian calendar `startLocal` is written in, in the
/// time zone of the system's `calendar`, whatever calendar that is.
public func startYear(now: Date, calendar: Calendar) -> Int {
    var gregorian = Calendar(identifier: .gregorian); gregorian.timeZone = calendar.timeZone
    return gregorian.component(.year, from: now)
}

/// R21: the locale a start is written in: the system's regional format while its language is Delia's `language`, as en_GB
/// is in English, else that language's own.
public func startLocale(language: String, system: Locale) -> Locale {
    system.language.languageCode?.identifier == language ? system : Locale(identifier: language)
}

/// R7, R21: the header of a day of the notes list (`DayGroup.day`): `today` or `yesterday`, the weekday's full name for the five
/// days before them, else the month's full name and the day, with the year only when it is not `now`'s, in `locale`, a capital
/// first. Today is `now`'s day on the Gregorian calendar the starts are written in, in `calendar`'s time zone; a day not of R21's
/// form is its start as it is.
public func dayHeader(_ day: String, now: Date, calendar: Calendar, locale: Locale, today: String, yesterday: String) -> String {
    guard let midnight = startInstant(day + " 00:00") else { return day.hasPrefix("?") ? String(day.dropFirst()) : day }
    var local = Calendar(identifier: .gregorian); local.timeZone = calendar.timeZone
    var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
    let clock = local.dateComponents([.year, .month, .day], from: now)
    guard let ago = utc.date(from: clock).flatMap({ utc.dateComponents([.day], from: midnight, to: $0).day }) else { return day }
    if ago == 0 { return today }
    if ago == 1 { return yesterday }
    var style = Date.FormatStyle(locale: locale, calendar: utc, timeZone: .gmt)
    style = (2...6).contains(ago) ? style.weekday(.wide) : clock.year == Int(day.prefix(4)) ? style.month(.wide).day() : style.month(.wide).day().year()
    let text = midnight.formatted(style)
    return text.prefix(1).uppercased(with: locale) + text.dropFirst()
}
