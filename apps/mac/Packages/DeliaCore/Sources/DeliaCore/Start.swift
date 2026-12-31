// A note's start as the window shows it (docs/specs/note.md R21): the stored `startLocal` in the UI language, read as written.

import Foundation

/// R7, R21. Read the stored wall clock in UTC so the user's current time zone cannot move a call.
private let startCalendar: Calendar = {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = .gmt
    return utc
}()

/// The notes list needs the day on every row, but only visible rows need a Date.
private struct LocalStart {
    let year, month, day, hour, minute: Int

    static func read(_ text: String) -> LocalStart? {
        var text = text
        return text.withUTF8 { b in
            guard b.count == 16, b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"),
                  b[10] == UInt8(ascii: " "), b[13] == UInt8(ascii: ":") else { return nil }
            func digits(_ range: Range<Int>) -> Int? {
                var n = 0
                for i in range {
                    let digit = b[i] &- UInt8(ascii: "0")
                    guard digit <= 9 else { return nil }
                    n = n * 10 + Int(digit)
                }
                return n
            }
            guard let year = digits(0..<4), let month = digits(5..<7), let day = digits(8..<10),
                  let hour = digits(11..<13), hour < 24, let minute = digits(14..<16), minute < 60 else { return nil }
            let start = LocalStart(year: year, month: month, day: day, hour: hour, minute: minute)
            // Preserve Foundation's calendar transition and its treatment of earlier years.
            if year <= 1582 { return start.parts.isValidDate(in: startCalendar) ? start : nil }
            guard (1...12).contains(month), (1...daysInGregorianMonth(year: year, month: month)).contains(day) else { return nil }
            return start
        }
    }

    var parts: DateComponents {
        DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
    }
}

func daysInGregorianMonth(year: Int, month: Int) -> Int {
    switch month {
    case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
    case 4, 6, 9, 11: 30
    default: 31
    }
}

/// R7. Grouping needs a valid day, without turning every start into an instant on the main actor.
func startDay(_ text: String) -> String {
    guard LocalStart.read(text) != nil else { return "?" + text }
    return String(decoding: text.utf8.prefix(10), as: UTF8.self)
}

/// R21: read a valid stored wall clock as UTC, so formatting in UTC preserves the original time.
public func startInstant(_ startLocal: String) -> Date? {
    LocalStart.read(startLocal).flatMap { startCalendar.date(from: $0.parts) }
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
