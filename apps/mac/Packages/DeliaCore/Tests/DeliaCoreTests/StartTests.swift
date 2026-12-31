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
                "2026-11-06 10:00 ", "２０２６-11-06 10:00", "2026-11-06 10:00\u{301}", "+026-11-06 10:00", "2026-11-06 -1:00",
                "2026-11-06 1a:00", "2026-11-06 10:é", "", "Imported"] {
        #expect(startText(odd, thisYear: 2026, locale: gb) == odd && startInstant(odd) == nil, "\(odd)")
        #expect(dayHeader(odd, now: .now, calendar: .current, locale: gb, today: "", yesterday: "") == odd, "\(odd)")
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

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
/// A header as the fixture writes it: every white space a plain space, as a format's no-break space is one.
private func plain(_ text: String) -> [Unicode.Scalar] { text.unicodeScalars.map { $0.properties.isWhitespace ? " " : $0 } }

// spec: note R7 R21: the list's notes under day headers in the list's order, a day heading each run of its notes: Today, Yesterday,
// the weekday for the five days before them, else the date, with the year only when it is not the clock's, a capital first; a
// note's day the one its start names, today the computer's clock's in each time zone; replayed from
// shared/fixtures/note-days/days.json, `{today}` and `{yesterday}` standing for the two words
@Test func theListsDaysAreHeadedAsTheSharedCasesSay() throws {
    let file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: shared.appending(path: "fixtures/note-days/days.json"))) as? [String: Any])
    let cases = try #require(file["cases"] as? [[String: Any]])
    #expect(file["rules"] as? [String] == ["R7", "R21"] && cases.count >= 13)
    for c in cases {
        let name = try #require(c["name"] as? String), lang = try #require(c["lang"] as? String)
        let notes = try #require(c["notes"] as? [[String]]).map { (id: $0[0], startLocal: $0[1]) }
        // `now` is the computer's local clock, so it is read in each zone.
        let clock = try #require(c["now"] as? String).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        #expect(c["days"] != nil || c["keys"] != nil || c["uniqueKeys"] != nil, "\(name) checks something")
        for zone in c["zones"] as? [String] ?? [TimeZone.current.identifier] {
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = try #require(TimeZone(identifier: zone))
            let now = try #require(calendar.date(from: DateComponents(year: clock[0], month: clock[1], day: clock[2], hour: clock[3],
                                                                       minute: clock[4], second: clock.count > 5 ? clock[5] : 0)))
            let groups = groupByDay(notes), where_ = "\(name) (\(zone))"
            if let days = c["days"] {
                let expected = try #require(days as? [[Any]]).map { (header: try #require($0[0] as? String), ids: try #require($0[1] as? [String])) }
                let headers = groups.map { plain(dayHeader($0.day, now: now, calendar: calendar, locale: Locale(identifier: lang),
                                                          today: "{today}", yesterday: "{yesterday}")) }
                #expect(headers == expected.map { plain($0.header) }, "\(where_)")
                #expect(groups.map(\.ids) == expected.map(\.ids), "\(where_)")
            }
            if let keys = c["keys"] {
                // Windows' key, its day and how many times the day has come, as JSON; compared by Unicode scalars.
                let expected = try #require(keys as? [String]).map { key in
                    let pair = try #require(try JSONSerialization.jsonObject(with: Data(key.utf8)) as? [Any])
                    return (day: try #require(pair[0] as? String), times: try #require(pair[1] as? Int))
                }
                #expect(groups.map { Array($0.day.unicodeScalars) } == expected.map { Array($0.day.unicodeScalars) }, "\(where_)")
                #expect(groups.map(\.times) == expected.map(\.times), "\(where_)")
            }
            if let unique = c["uniqueKeys"], try #require(unique as? Bool) { #expect(Set(groups.map(\.id)).count == groups.count, "\(where_)") }
        }
    }
}

// spec: note R7 R21. The list checks a calendar date without creating an instant for every row.
// The formatter and grouping must agree even at the Gregorian transition and the ends of leap centuries.
@Test func dayGroupsAndVisibleStartsAgreeAtMonthBoundaries() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    for year in [1500, 1582, 1583, 1600, 1900, 2000, 2024, 2100, 9999] {
        for month in 1...12 {
            for day in [0, 10, 28, 29, 30, 31, 32] {
                let start = String(format: "%04d-%02d-%02d 23:59", year, month, day)
                let parts = DateComponents(year: year, month: month, day: day, hour: 23, minute: 59)
                let time = parts.isValidDate(in: calendar) ? calendar.date(from: parts) : nil
                let key = time == nil ? "?" + start : String(start.prefix(10))
                #expect(startInstant(start) == time, "\(start)")
                #expect(groupByDay([("one", start)]).first?.day == key, "\(start)")
            }
        }
    }
}
