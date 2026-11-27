import DeliaCore
import Foundation
import Testing

// spec: note R21: a note's start in the UI language, as macOS writes it: the short month, the day, the hour and the minute, the
// year only when it is not this year, read as written and never moved by a time zone; a start that names no real day or time
// shows as it is
@Test func aStartShowsInTheUILanguageAsWritten() {
    let gb = Locale(identifier: "en_GB"), ru = Locale(identifier: "ru_RU"), es = Locale(identifier: "es_ES")
    #expect(startText("2026-11-06 09:05", thisYear: 2026, locale: gb) == "6 Nov at 09:05")
    #expect(startText("2025-11-06 09:05", thisYear: 2026, locale: gb) == "6 Nov 2025 at 09:05")
    #expect(startText("2026-11-06 09:05", thisYear: 2026, locale: gb, day: false) == "09:05")
    for (locale, month) in [(ru, "нояб"), (es, "nov")] {
        let text = startText("2026-11-06 09:05", thisYear: 2026, locale: locale)
        #expect(text.contains(month) && text.contains("6") && text.contains("9:05") && !text.contains("2026"), "\(text)")
        #expect(startText("2025-11-06 09:05", thisYear: 2026, locale: locale).contains("2025"))
    }
    // A wall time that a time zone skips or repeats, and the last minute of a year, stay as written.
    #expect(startText("2026-03-29 02:30", thisYear: 2026, locale: gb) == "29 Mar at 02:30")
    #expect(startText("2026-03-08 02:30", thisYear: 2026, locale: gb) == "8 Mar at 02:30")
    #expect(startText("2026-12-31 23:59", thisYear: 2026, locale: gb) == "31 Dec at 23:59")
    #expect(startInstant("2026-11-06 09:05") == Date(timeIntervalSince1970: 1_793_955_900))
    for odd in ["2026-02-30 10:00", "2026-13-01 10:00", "2026-11-06 24:00", "2026-11-06 10:60", "2026-11-06T10:00", "2026-11-6 10:00",
                "2026-11-06 10:00 ", "２０２６-11-06 10:00", "", "Imported"] {
        #expect(startText(odd, thisYear: 2026, locale: gb) == odd && startInstant(odd) == nil, "\(odd)")
    }
}

// spec: note R21: this year is the Gregorian year `startLocal` is written in, in the system's time zone, whatever calendar the
// system uses, so a start of this year never shows its year on a Mac set to the Buddhist calendar
@Test func thisYearIsTheGregorianYearInTheSystemsTimeZone() {
    var buddhist = Calendar(identifier: .buddhist); buddhist.timeZone = TimeZone(identifier: "Asia/Bangkok")!
    let now = Date(timeIntervalSince1970: 1_793_955_900) // 2026-11-06 09:05 UTC
    #expect(startYear(now: now, calendar: buddhist) == 2026)
    #expect(startText("2026-11-06 09:05", thisYear: startYear(now: now, calendar: buddhist), locale: Locale(identifier: "en_GB")) == "6 Nov at 09:05")
    // The New Year comes by the system's time zone: 2026-12-31 20:00 UTC is already 2027 in Bangkok.
    #expect(startYear(now: Date(timeIntervalSince1970: 1_798_747_200), calendar: buddhist) == 2027)
}

// spec: note R21: the system's regional format while its language is the UI language, as en_GB is in English, else the UI
// language's own
@Test func aStartTakesTheSystemsFormatOnlyInTheUILanguage() {
    #expect(startLocale(language: "en", system: Locale(identifier: "en_GB")).identifier == "en_GB")
    #expect(startLocale(language: "ru", system: Locale(identifier: "ru_RU")).identifier == "ru_RU")
    #expect(startLocale(language: "en", system: Locale(identifier: "de_DE")).identifier == "en")
    #expect(startLocale(language: "es", system: Locale(identifier: "en_US")).identifier == "es")
}
