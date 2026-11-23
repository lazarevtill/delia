// A note's summary file beside its note file (docs/specs/summary.md R10, R11, R14, R18): read, set aside, left alone, saved
// under the edit gate and ticked by the store.
import DeliaCore
import DeliaStore
import Foundation
import Synchronization
import Testing

private let meetingLimits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)
private let answer = SummaryAnswer(text: "## Summary\nShip Friday.\n\n- [ ] Me: send the build", template: "general", preset: "ollama",
                                   model: "llama3", createdMs: 1763380800000)

/// A store over a fresh folder with one ready note of one line, its summary file's URL, and the cleanup.
private func readyNote(atomicWrite: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) })
    async throws -> (NoteStore, StoredNote, URL, () -> Void) {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    let store = try NoteStore(dir: dir, headerLimit: 262144, atomicWrite: atomicWrite)
    var note = try await store.create(startMs: 1, title: "Plan", startLocal: "2026-11-18 09:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 90000; note.body.myNotes = "Ship Friday"
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 75000, endMs: 78000, text: "We ship on Friday.")]
    note = try await store.save(note)
    return (store, note, try store.folder("1").appending(path: "summary.json"), { try? FileManager.default.removeItem(at: dir.root) })
}

// spec: summary R10 R11
@Test func noSummaryFileIsNoneAndASaveReadsBack() async throws {
    let (store, note, file, done) = try await readyNote(); defer { done() }
    let gate = EditGate()
    #expect(try await store.summary("1") == .file(SummaryFile()))
    let saved = try await store.saveAnswer("1", slot: .summary, answer: answer, readWith: note, people: [], agenda: nil, limits: meetingLimits, edits: 0, gate: gate)
    let follow = SummaryAnswer(text: "- [ ] Send the build", template: nil, preset: "ollama", model: "llama3", createdMs: 1763380900000)
    let both = try await store.saveAnswer("1", slot: .followUp("actions"), answer: follow, readWith: note, people: [], agenda: nil, limits: meetingLimits, edits: 0, gate: gate)
    #expect(saved == SummaryFile(summary: answer) && both == SummaryFile(summary: answer, followUps: ["actions": follow]))
    #expect(try await store.summary("1") == .file(both) && SummaryFile.parse(Data(contentsOf: file)) == both)
}

// spec: summary R11
@Test func aSummaryFileItCannotReadIsSetAsideAndANewerOneLeftAlone() async throws {
    let (store, note, file, done) = try await readyNote(); defer { done() }
    try Data("{\"version\": 1, \"summary\": \"Ship Friday.\", \"followUps\": {}}".utf8).write(to: file)
    #expect(try await store.summary("1") == .file(SummaryFile()))
    #expect(!FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: file.path + ".bad"))
    let newer = try Data(contentsOf: (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        .appending(path: "shared/fixtures/summary/file/newer.json"))
    try newer.write(to: file)
    #expect(try await store.summary("1") == .newer)
    await #expect(throws: SummaryStoreError.newer) {
        try await store.saveAnswer("1", slot: .summary, answer: answer, readWith: note, people: [], agenda: nil, limits: meetingLimits, edits: 0, gate: EditGate())
    }
    await #expect(throws: SummaryStoreError.newer) { try await store.tick("1", slot: .summary, createdMs: answer.createdMs, task: 0, checked: true) }
    #expect(try Data(contentsOf: file) == newer, "a newer version's file is never written over")
}

// spec: summary R11: a file that cannot be set aside, as when a folder takes the `.bad` name, is kept: the read throws and
// no save writes over it
@Test func aSummaryFileThatCannotBeSetAsideIsNeverWrittenOver() async throws {
    let (store, note, file, done) = try await readyNote(); defer { done() }
    let original = Data("{\"version\": 7".utf8)
    try original.write(to: file)
    try FileManager.default.createDirectory(at: URL(filePath: file.path + ".bad/full"), withIntermediateDirectories: true)
    await #expect(throws: (any Error).self) { try await store.summary("1") }
    await #expect(throws: (any Error).self) {
        try await store.saveAnswer("1", slot: .summary, answer: answer, readWith: note, people: [], agenda: nil, limits: meetingLimits, edits: 0, gate: EditGate())
    }
    #expect(try Data(contentsOf: file) == original)
}

// spec: summary R14: a save after the title, My notes, a line or the status changed is refused, and the earlier file stays
@Test func aSaveAfterTheNoteChangedIsRefused() async throws {
    let (store, note, file, done) = try await readyNote(); defer { done() }
    let gate = EditGate()
    _ = try await store.saveAnswer("1", slot: .summary, answer: answer, readWith: note, people: [], agenda: nil, limits: meetingLimits, edits: 0, gate: gate)
    let earlier = try Data(contentsOf: file)
    var later = answer; later.text = "Another summary."; later.createdMs += 1
    let changes: [@Sendable (inout StoredNote) -> Void] = [
        { $0.header.title = "Plan B" }, { $0.body.myNotes = "Ship Monday" }, { $0.body.lines[0].text = "We ship on Monday." },
        { $0.body.speakers[0].name = "Ana" }, { $0.header.status = .processing },
    ]
    for change in changes {
        _ = try await store.save(note)
        _ = try await store.update("1", change)
        await #expect(throws: SummaryStoreError.changed) {
            try await store.saveAnswer("1", slot: .summary, answer: later, readWith: note, people: [], agenda: nil, limits: meetingLimits, edits: 0, gate: gate)
        }
        #expect(try Data(contentsOf: file) == earlier)
    }
}

// spec: summary R14: typing counted after the run took its count drops the answer, and the earlier file stays byte for byte
@Test func typingAfterTheCountWasTakenIsChanged() async throws {
    let (store, note, file, done) = try await readyNote(); defer { done() }
    let gate = EditGate()
    _ = try await store.saveAnswer("1", slot: .summary, answer: answer, readWith: note, people: [], agenda: nil, limits: meetingLimits, edits: gate.count("1"), gate: gate)
    let earlier = try Data(contentsOf: file), taken = gate.count("1")
    gate.bump("1")
    var later = answer; later.text = "Another summary."; later.createdMs += 1
    await #expect(throws: SummaryStoreError.changed) {
        try await store.saveAnswer("1", slot: .summary, answer: later, readWith: note, people: [], agenda: nil, limits: meetingLimits, edits: taken, gate: gate)
    }
    #expect(try Data(contentsOf: file) == earlier && gate.count("1") == taken + 1 && gate.count("2") == 0)
}

// spec: summary R14: typing that comes while the save holds the gate waits for it: the save lands first, the count after
@Test func typingDuringTheWriteWaitsForIt() async throws {
    let gate = EditGate(), log = Mutex<[String]>([])
    let write: @Sendable (Data, URL) throws -> Void = { data, url in
        if url.lastPathComponent == "summary.json" {
            Thread.detachNewThread { log.withLock { $0.append("typed") }; gate.bump("1"); log.withLock { $0.append("counted") } }
            while !log.withLock({ $0.contains("typed") }) { usleep(1000) }
            usleep(100_000) // a bump that did not wait would be counted by now
            log.withLock { $0.append("written") }
        }
        try writeAtomic(data, to: url)
    }
    let (store, note, _, done) = try await readyNote(atomicWrite: write); defer { done() }
    _ = try await store.saveAnswer("1", slot: .summary, answer: answer, readWith: note, people: [], agenda: nil, limits: meetingLimits, edits: 0, gate: gate)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while gate.count("1") == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    while log.withLock({ $0.count }) < 3, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(log.withLock { $0 } == ["typed", "written", "counted"] && gate.count("1") == 1)
}

// spec: summary R18: a tick rewrites one box of the answer shown; one of an answer written again, or of a task that is not
// there, changes nothing
@Test func aTickRewritesOneBoxOfTheAnswerShown() async throws {
    let (store, note, file, done) = try await readyNote(); defer { done() }
    let gate = EditGate()
    _ = try await store.saveAnswer("1", slot: .summary, answer: answer, readWith: note, people: [], agenda: nil, limits: meetingLimits, edits: 0, gate: gate)
    let ticked = try await store.tick("1", slot: .summary, createdMs: answer.createdMs, task: 0, checked: true)
    var expected = answer; expected.text = "## Summary\nShip Friday.\n\n- [x] Me: send the build"
    #expect(try ticked == SummaryFile(summary: expected) && SummaryFile.parse(Data(contentsOf: file)) == ticked)
    let before = try Data(contentsOf: file)
    await #expect(throws: SummaryStoreError.noTask) { try await store.tick("1", slot: .summary, createdMs: answer.createdMs, task: 1, checked: true) }
    await #expect(throws: SummaryStoreError.answerChanged) {
        try await store.tick("1", slot: .summary, createdMs: answer.createdMs + 1, task: 0, checked: false)
    }
    await #expect(throws: SummaryStoreError.answerChanged) {
        try await store.tick("1", slot: .followUp("actions"), createdMs: answer.createdMs, task: 0, checked: true)
    }
    #expect(try Data(contentsOf: file) == before)
}

// spec: summary R14: an answer is saved only while the call still has the people and agenda its run read, compared in the same
// turn as the write
@Test func anAnswerIsSavedOnlyWhileThePeopleAndAgendaHold() async throws {
    let (store, note, file, done) = try await readyNote(); defer { done() }
    let limits = meetingLimits, gate = EditGate()
    _ = try await store.changePeople("1", limits: limits) { _ in MeetingFile(attendees: ["Ana", "Bo"], agenda: "Plan") }
    _ = try await store.saveAnswer("1", slot: .summary, answer: answer, readWith: note, people: ["Ana", "Bo"], agenda: "Plan", limits: limits,
                                   edits: 0, gate: gate)
    let before = try Data(contentsOf: file)
    let later = SummaryAnswer(text: "Later.", template: "general", preset: "ollama", model: "llama3", createdMs: 1763380900000)
    for (people, agenda) in [(["Ana"], "Plan"), (["Ana", "Bo"], nil), (["Bo", "Ana"], "Plan"), (["Ana", "Bo"], "Plan!")] as [([String], String?)] {
        await #expect(throws: SummaryStoreError.changed) {
            try await store.saveAnswer("1", slot: .summary, answer: later, readWith: note, people: people, agenda: agenda, limits: limits,
                                       edits: 0, gate: gate)
        }
    }
    #expect(try Data(contentsOf: file) == before)
    // A meeting file a newer Delia wrote is no people, as the run read it.
    try Data(#"{"version": 2}"#.utf8).write(to: store.folder("1").appending(path: "meeting.json"))
    _ = try await store.saveAnswer("1", slot: .summary, answer: later, readWith: note, people: [], agenda: nil, limits: limits, edits: 0, gate: gate)
    #expect(try await store.summary("1") == .file(SummaryFile(summary: later)))
}
