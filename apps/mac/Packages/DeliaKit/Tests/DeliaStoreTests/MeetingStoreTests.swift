// A note's meeting file beside its note file (docs/specs/people.md R1 to R3): read, set aside, left alone and changed by the
// store, and read without changing anything by the readers that may not.
import DeliaCore
import DeliaStore
import Foundation
import Synchronization
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private let limits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)
private func fixtures(_ sub: String) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: shared.appending(path: "fixtures/people/file").appending(path: sub), includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
}

/// A store over a fresh folder with one ready note, `1`, recorded, or a draft; its meeting file's URL; and the clean-up.
private func store(draft: Bool = false, atomicWrite: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) })
    async throws -> (NoteStore, URL, () -> Void) {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    let store = try NoteStore(dir: dir, headerLimit: 262144, atomicWrite: atomicWrite)
    var note = try await store.create(startMs: 1, title: "t", startLocal: "2026-11-18 09:00", status: .ready)
    if !draft { note.header.recorded = [.microphone]; note.header.endMs = 90000; try await store.save(note) }
    return (store, try store.folder("1").appending(path: "meeting.json"), { try? FileManager.default.removeItem(at: dir.root) })
}
private func listing(_ file: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path(percentEncoded: false)).sorted()
}

// spec: people R2: no file is none, to the reader that may set aside and to the one that changes nothing
@Test func aMissingFileIsNone() async throws {
    let (store, file, done) = try await store(); defer { done() }
    #expect(try await store.meeting("1", limits: limits) == .file(MeetingFile()))
    #expect(store.readMeeting("1", limits: limits) == .none)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

// spec: people R2: each invalid file is set aside by the read that may, its bytes kept in `meeting.json.bad`, and left in
// place, every byte of it and the folder's listing, by the read that changes nothing
@Test func eachInvalidFileIsSetAsideByAReadThatMayAndLeftByOneThatChangesNothing() async throws {
    let (store, file, done) = try await store(); defer { done() }
    let bad = URL(filePath: file.path + ".bad"), invalid = try fixtures("invalid")
    #expect(invalid.count >= 15)
    for url in invalid {
        let bytes = try Data(contentsOf: url)
        try? FileManager.default.removeItem(at: bad)
        try bytes.write(to: file)
        let before = try listing(file)
        #expect(store.readMeeting("1", limits: limits) == .unreadable, "\(url.lastPathComponent)")
        #expect(try Data(contentsOf: file) == bytes && listing(file) == before, "\(url.lastPathComponent)")
        #expect(try await store.meeting("1", limits: limits) == .file(MeetingFile()), "\(url.lastPathComponent)")
        #expect(!FileManager.default.fileExists(atPath: file.path) && (try? Data(contentsOf: bad)) == bytes, "\(url.lastPathComponent)")
    }
    // A valid file reads the same both ways.
    let people = try Data(contentsOf: shared.appending(path: "fixtures/people/file/valid/people.json"))
    try people.write(to: file)
    let parsed = try #require(MeetingFile.parse(people, limits: limits))
    #expect(store.readMeeting("1", limits: limits) == .file(parsed))
    #expect(try await store.meeting("1", limits: limits) == .file(parsed))
}

// spec: people R2: a second file set aside replaces the first one's `.bad`
@Test func aSecondBrokenFileReplacesTheEarlierBad() async throws {
    let (store, file, done) = try await store(); defer { done() }
    try Data("not json".utf8).write(to: file)
    _ = try await store.meeting("1", limits: limits)
    try Data("[]".utf8).write(to: file)
    #expect(try await store.meeting("1", limits: limits) == .file(MeetingFile()))
    #expect(try Data(contentsOf: URL(filePath: file.path + ".bad")) == Data("[]".utf8))
}

// spec: people R2: a file a newer version wrote is read as newer, left as it is and never written over; one that cannot be
// set aside throws, so nothing writes over it either
@Test func aNewerFileIsLeftAndNeverWrittenOver() async throws {
    let (store, file, done) = try await store(); defer { done() }
    let newer = try Data(contentsOf: shared.appending(path: "fixtures/people/file/newer.json"))
    try newer.write(to: file)
    #expect(try await store.meeting("1", limits: limits) == .newer)
    #expect(store.readMeeting("1", limits: limits) == .unreadable)
    await #expect(throws: MeetingStoreError.newer) { try await store.changePeople("1", limits: limits) { try $0.adding("Ana", limits: limits) } }
    await #expect(throws: MeetingStoreError.newer) {
        try await store.takeEvent("1", event: EventPeople(id: "e", startMs: 1, endMs: 2, attendees: ["Ana"], agenda: ""), limits: limits)
    }
    #expect(try Data(contentsOf: file) == newer)
    // A broken file whose `.bad` is a folder cannot be set aside: the read throws and the file stays.
    try Data("not json".utf8).write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    await #expect(throws: (any Error).self) { try await store.meeting("1", limits: limits) }
    await #expect(throws: (any Error).self) { try await store.changePeople("1", limits: limits) { try $0.adding("Ana", limits: limits) } }
    #expect(try Data(contentsOf: file) == Data("not json".utf8))
}

// spec: people R1: a change is written whole through a temp file, in the canonical form, and no temp is left; a change that
// gives nothing writes nothing, and one the reader would refuse is never written
@Test func aChangeIsWrittenWholeThroughATempFile() async throws {
    let writes = Mutex<[URL]>([])
    let (store, file, done) = try await store(atomicWrite: { data, url in writes.withLock { $0.append(url) }; try writeAtomic(data, to: url) })
    defer { done() }
    writes.withLock { $0 = [] }
    for name in ["Ana Ruiz", " Боб ", "x@example"] { _ = try await store.changePeople("1", limits: limits) { try $0.adding(name, limits: limits) } }
    #expect(try Data(contentsOf: file) == Data(contentsOf: shared.appending(path: "fixtures/people/file/valid/people.json")))
    #expect(writes.withLock { $0 } == [file, file, file])
    #expect(try listing(file).allSatisfy { !$0.hasSuffix(".tmp") })
    let before = try Data(contentsOf: file)
    let same = try await store.changePeople("1", limits: limits) { try $0.adding("ana ruiz", limits: limits) }
    #expect(same.file.attendees.count == 3 && !same.wrote, "a name already there writes nothing, and says so")
    await #expect(throws: MeetingStoreError.invalid) { try await store.changePeople("1", limits: limits) { _ in MeetingFile(attendees: [" x"]) } }
    let after = try Data(contentsOf: file)
    #expect(writes.withLock { $0.count } == 3 && after == before)
}

// spec: people R3: each change is applied to what is saved when its turn comes, so two changes made from the same read both
// land
@Test func aChangeIsAppliedToWhatIsSavedNow() async throws {
    let (store, _, done) = try await store(); defer { done() }
    guard case .file(let read) = try await store.meeting("1", limits: limits) else { Issue.record("not read"); return }
    #expect(read.attendees.isEmpty)
    async let a = store.changePeople("1", limits: limits) { try $0.adding("Ana", limits: limits) }
    async let b = store.changePeople("1", limits: limits) { try $0.adding("Bo", limits: limits) }
    _ = try await (a, b)
    let both = try await store.meeting("1", limits: limits)
    #expect(both == .file(MeetingFile(attendees: ["Ana", "Bo"])) || both == .file(MeetingFile(attendees: ["Bo", "Ana"])))
    let taken = try await store.takeEvent("1", event: EventPeople(id: "e", startMs: 1, endMs: 2, attendees: ["Cy"], agenda: "Plan"), limits: limits)
    #expect(taken.attendees.count == 2 && taken.agenda == "Plan" && taken.event == MeetingEvent(id: "e", startMs: 1, endMs: 2))
    #expect(try await store.changePeople("1", limits: limits) { $0.removing("Ana") }.file.agenda == "Plan")
}

// spec: people R3: a draft takes people, and a note that is not there takes none
@Test func aDraftTakesPeople() async throws {
    let (store, file, done) = try await store(draft: true); defer { done() }
    #expect(try await store.load("1").header.isDraft)
    let added = try await store.changePeople("1", limits: limits) { try $0.adding("Ana", limits: limits) }
    #expect(added.file.attendees == ["Ana"] && added.wrote)
    #expect(MeetingFile.parse(try Data(contentsOf: file), limits: limits)?.attendees == ["Ana"])
    await #expect(throws: (any Error).self) { try await store.changePeople("2", limits: limits) { try $0.adding("Ana", limits: limits) } }
    #expect(!FileManager.default.fileExists(atPath: try store.folder("2").path))
}

// spec: people R1: the temp file of a save a quit cut short is removed when the store opens
@Test func aTempOfAnInterruptedSaveIsRemovedAtLaunch() async throws {
    let (store, file, done) = try await store(); defer { done() }
    let temp = URL(filePath: file.path + ".4242.7.\(UUID().uuidString).tmp")
    try Data("{".utf8).write(to: temp)
    _ = try NoteStore(dir: DataDir.at(store.folder("1").deletingLastPathComponent().deletingLastPathComponent()), headerLimit: 262144)
    #expect(!FileManager.default.fileExists(atPath: temp.path))
}

// spec: people R1 R2: the file is read as strictly as Windows' serde reads it: a repeated key at any depth, a trailing comma,
// a byte-order mark or UTF-16, and a number that is not a whole number, a version among them, are refused: set aside by the read
// that may, and unreadable, with every byte left, to the read that changes nothing
@Test func whatWindowsRefusesIsRefused() async throws {
    let (store, file, done) = try await store(); defer { done() }
    let bad = URL(filePath: file.path + ".bad")
    let valid = #"{"version": 1, "attendees": ["Ana"], "agenda": null, "event": null}"#
    let refused: [(String, Data)] = [
        ("a repeated key", Data(#"{"version": 1, "attendees": ["Ana"], "attendees": ["Bo"], "agenda": null, "event": null}"#.utf8)),
        ("a repeated event key", Data(#"{"version": 1, "attendees": [], "agenda": null, "event": {"id": "e", "startMs": 1, "endMs": 2, "endMs": 3}}"#.utf8)),
        ("a trailing comma", Data(#"{"version": 1, "attendees": [], "agenda": null, "event": null,}"#.utf8)),
        ("a trailing comma in a list", Data(#"{"version": 1, "attendees": ["Ana",], "agenda": null, "event": null}"#.utf8)),
        ("a byte-order mark", Data([0xEF, 0xBB, 0xBF]) + Data(valid.utf8)),
        ("UTF-16", try #require(valid.data(using: .utf16LittleEndian))),
        ("a version of 1.0", Data(#"{"version": 1.0, "attendees": [], "agenda": null, "event": null}"#.utf8)),
        ("a version of 2.0", Data(#"{"version": 2.0, "attendees": [], "agenda": null, "event": null}"#.utf8)),
        ("a version of 2e0", Data(#"{"version": 2e0, "attendees": [], "agenda": null, "event": null}"#.utf8)),
        ("a start of 1e1", Data(#"{"version": 1, "attendees": [], "agenda": null, "event": {"id": "e", "startMs": 1e1, "endMs": 20}}"#.utf8)),
    ]
    #expect(MeetingFile.parse(Data(valid.utf8), limits: limits) != nil)
    for (name, bytes) in refused {
        try? FileManager.default.removeItem(at: bad)
        try bytes.write(to: file)
        #expect(store.readMeeting("1", limits: limits) == .unreadable, "\(name)")
        #expect(try Data(contentsOf: file) == bytes && !FileManager.default.fileExists(atPath: bad.path), "\(name)")
        #expect(try await store.meeting("1", limits: limits) == .file(MeetingFile()), "\(name)")
        #expect(!FileManager.default.fileExists(atPath: file.path) && (try? Data(contentsOf: bad)) == bytes, "\(name)")
    }
}
