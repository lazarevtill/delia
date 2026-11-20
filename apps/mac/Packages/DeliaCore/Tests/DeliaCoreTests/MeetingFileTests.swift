// Replays `shared/fixtures/people/` (docs/specs/people.md, Fixtures): a note's meeting file read and written back byte for
// byte, each broken one refused, a newer one told apart, and what the note page and a calendar event change in it.
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private let folder = shared.appending(path: "fixtures/people")
private func files(_ sub: String) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: folder.appending(path: sub), includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
}
/// The shipped `people.json`, which the Windows test reads the files against too.
private func shipped() throws -> MeetingLimits {
    try JSONDecoder().decode(MeetingLimits.self, from: Data(contentsOf: shared.appending(path: "config/people.json")))
}

// spec: people R1: every valid file reads, and writes back byte for byte
@Test func validFilesAreReadAndWrittenBackByteForByte() throws {
    let limits = try shipped(), valid = try files("file/valid")
    #expect(valid.count >= 4)
    for url in valid {
        let bytes = try Data(contentsOf: url)
        let file = try #require(MeetingFile.parse(bytes, limits: limits), "\(url.lastPathComponent)")
        #expect(file.encoded(limits) == bytes, "\(url.lastPathComponent)")
    }
}

// spec: people R1: a control character is written as Windows' serde_json writes it: `\u00xx` in lower-case hex, or its short
// escape; U+007F and `/` as they are; `"` and `\` escaped
@Test func anAgendaIsEscapedAsWindowsWritesIt() throws {
    let limits = try shipped(), file = MeetingFile(agenda: "a\u{1}\u{1F}\u{7F}/\"\\\u{8}\u{C}\n\r\t")
    let bytes = try #require(file.encoded(limits))
    let expected = #"  "agenda": "a\u0001\u001f"# + "\u{7F}" + #"/\"\\\b\f\n\r\t","# + "\n"
    #expect(String(decoding: bytes, as: UTF8.self).contains(expected))
    #expect(MeetingFile.parse(bytes, limits: limits) == file)
}

// spec: people R1: each invalid file, one fault each, is refused
@Test func eachInvalidFileIsRefused() throws {
    let limits = try shipped(), invalid = try files("file/invalid")
    #expect(invalid.count >= 15)
    for url in invalid { #expect(MeetingFile.parse(try Data(contentsOf: url), limits: limits) == nil, "\(url.lastPathComponent)") }
    // A value of another type: a fraction or a boolean for a number, and a number for a name.
    for text in [#"{"version": 1.0, "attendees": [], "agenda": null, "event": null}"#,
                 #"{"version": true, "attendees": [], "agenda": null, "event": null}"#,
                 #"{"version": 1, "attendees": [1], "agenda": null, "event": null}"#,
                 #"{"version": 1, "attendees": [], "agenda": 1, "event": null}"#,
                 #"{"version": 1, "attendees": [], "agenda": null, "event": {"id": "e", "startMs": 1.5, "endMs": 20}}"#,
                 #"{"version": 1, "attendees": [], "agenda": null, "event": {"id": "e", "startMs": 1}}"#,
                 #"{"version": 1, "agenda": null, "event": null}"#, "[]"] {
        #expect(MeetingFile.parse(Data(text.utf8), limits: limits) == nil, "\(text)")
    }
    // As Windows reads it, an agenda and an event left out are none.
    #expect(MeetingFile.parse(Data(#"{"version": 1, "attendees": ["Ana"]}"#.utf8), limits: limits) == MeetingFile(attendees: ["Ana"]))
}

// spec: people R2: a file a newer version wrote is told apart by its version and is not this version's
@Test func aNewerFileIsNotThisVersions() throws {
    let newer = try Data(contentsOf: folder.appending(path: "file/newer.json"))
    #expect(MeetingFile.version(newer) == 2 && MeetingFile.version > 0 && MeetingFile.version < 2)
    #expect(MeetingFile.parse(newer, limits: try shipped()) == nil)
    // A version is a JSON whole number only, as Windows' `as_i64` reads it: `2.0`, `2e0` and `true` are none.
    for text in [#"{"version": 2.0, "attendees": []}"#, #"{"version": 2e0, "attendees": []}"#, #"{"version": true}"#, "[2]"] {
        #expect(MeetingFile.version(Data(text.utf8)) == nil, "\(text)")
    }
}

// spec: people R1: a file the reader would refuse is never encoded, so it is never written
@Test func aFileTheReaderWouldRefuseIsNeverEncoded() throws {
    let limits = MeetingLimits(maxAttendees: 2, maxNameChars: 4, maxAgendaChars: 3)
    for file in [MeetingFile(attendees: ["Ana", "Bo", "Cy"]), MeetingFile(attendees: ["Anna5"]), MeetingFile(attendees: [" Ana"]),
                 MeetingFile(attendees: [""]), MeetingFile(attendees: ["Ana", "ANA"]), MeetingFile(agenda: " \n"),
                 MeetingFile(agenda: "four"), MeetingFile(event: MeetingEvent(id: "", startMs: 1, endMs: 2)),
                 MeetingFile(event: MeetingEvent(id: "e", startMs: 2, endMs: 2))] {
        #expect(!file.valid(limits) && file.encoded(limits) == nil, "\(file)")
    }
    let fine = MeetingFile(attendees: ["Ana", "Bo"], agenda: "abc", event: MeetingEvent(id: "e", startMs: 1, endMs: 2))
    #expect(MeetingFile.parse(try #require(fine.encoded(limits)), limits: limits) == fine)
}

// spec: people R1: a composed and a decomposed "é" are two names, as Rust compares them, so a file Windows wrote with both
// reads; a final sigma lowers as Rust lowers it
@Test func aComposedAndADecomposedNameAreTwoNamesAsWindowsCountsThem() throws {
    let limits = try shipped()
    let both = MeetingFile(attendees: ["Ren\u{E9}", "Rene\u{301}"])
    #expect(both.valid(limits))
    let bytes = try #require(both.encoded(limits))
    #expect(MeetingFile.parse(bytes, limits: limits)?.attendees.map { Array($0.unicodeScalars) } == both.attendees.map { Array($0.unicodeScalars) })
    #expect(!MeetingFile(attendees: ["ΟΔΥΣΣΕΥΣ", "οδυσσευς"]).valid(limits))
    #expect(try both.adding("rene\u{301}", limits: limits) == nil)
    #expect(try MeetingFile(attendees: ["Ren\u{E9}"]).adding("Rene\u{301}", limits: limits)?.attendees.count == 2)
}

private struct EventFixture: Decodable {
    struct File: Decodable {
        let attendees: [String]; let agenda: String?; let event: Event?
        var file: MeetingFile { MeetingFile(attendees: attendees, agenda: agenda, event: event.map { MeetingEvent(id: $0.id, startMs: $0.startMs, endMs: $0.endMs) }) }
    }
    struct Event: Decodable { let id: String; let startMs: Int64; let endMs: Int64 }
    struct Taken: Decodable { let id: String; let startMs: Int64; let endMs: Int64; let attendees: [String]; let agenda: String }
    struct Case: Decodable { let name: String; let file: File; let event: Taken; let expected: File }
    let rules: [String]; let limits: MeetingLimits; let cases: [Case]
}

// spec: people R4: what the event a recording took brings to the file, with the fixture's own limits
@Test func eventFixturesMatch() throws {
    let f = try JSONDecoder().decode(EventFixture.self, from: Data(contentsOf: folder.appending(path: "event.json")))
    #expect(f.rules == ["R4"] && f.cases.count >= 4)
    for c in f.cases {
        let e = c.event
        let taken = c.file.file.taking(EventPeople(id: e.id, startMs: e.startMs, endMs: e.endMs, attendees: e.attendees, agenda: e.agenda), limits: f.limits)
        #expect(taken == c.expected.file, "\(c.name)")
    }
}

// spec: people R3: a blank name, or one already there ignoring case, adds nothing; the name is trimmed
@Test func aBlankOrRepeatedNameAddsNothing() throws {
    let limits = try shipped(), file = MeetingFile(attendees: ["Ana Ruiz"], agenda: "Plan", event: MeetingEvent(id: "e", startMs: 1, endMs: 2))
    #expect(try file.adding(" \n\u{3000}", limits: limits) == nil)
    #expect(try file.adding("  ana ruiz ", limits: limits) == nil)
    let added = try #require(try file.adding("  Боб\t", limits: limits))
    #expect(added == MeetingFile(attendees: ["Ana Ruiz", "Боб"], agenda: "Plan", event: file.event))
}

// spec: people R3: a name past `maxNameChars`, or one past `maxAttendees`, is refused, saying which
@Test func aNameTooLongOrOneTooManyIsRefused() throws {
    let limits = MeetingLimits(maxAttendees: 2, maxNameChars: 4, maxAgendaChars: 10)
    #expect(throws: PeopleError.tooLong) { try MeetingFile().adding("Annie", limits: limits) }
    #expect(try MeetingFile().adding(" Anna ", limits: limits)?.attendees == ["Anna"])
    #expect(throws: PeopleError.tooMany) { try MeetingFile(attendees: ["A", "B"]).adding("C", limits: limits) }
    // One already there is no change, even at the limit.
    #expect(try MeetingFile(attendees: ["A", "B"]).adding("b", limits: limits) == nil)
}

// spec: people R3: a name's length is its Unicode scalars, as Rust counts `chars`
@Test func aNameIsCountedInScalars() throws {
    let limits = try shipped()
    let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}" // seven scalars, one character
    let fits = String(repeating: family, count: 11) + "abc" // 80 scalars
    #expect(fits.unicodeScalars.count == limits.maxNameChars)
    #expect(try MeetingFile().adding(fits, limits: limits)?.attendees == [fits])
    #expect(throws: PeopleError.tooLong) { try MeetingFile().adding(fits + "d", limits: limits) }
}

// spec: people R3: Remove takes away that name, compared exactly, and keeps the agenda and the event
@Test func removingKeepsTheAgendaAndTheEvent() {
    let event = MeetingEvent(id: "e", startMs: 1, endMs: 2)
    let file = MeetingFile(attendees: ["Ana", "Bo"], agenda: "Plan", event: event)
    #expect(file.removing("Ana") == MeetingFile(attendees: ["Bo"], agenda: "Plan", event: event))
    #expect(file.removing("ana") == file)
}
