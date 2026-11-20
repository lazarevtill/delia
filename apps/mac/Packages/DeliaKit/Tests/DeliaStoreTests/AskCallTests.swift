// The calls a question reads (docs/specs/ask.md R2): each ready call that is no draft, read as it is saved with its summary
// file and meeting file, changing nothing in its folder; one whose summary file cannot be read is left out.
import DeliaCore
import DeliaStore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
private let limits = MeetingLimits(maxAttendees: 30, maxNameChars: 80, maxAgendaChars: 2000)

/// A store over a fresh folder with one ready call, `1`, of two lines by two speakers, and the clean-up.
private func readyCall(_ change: (inout StoredNote) -> Void = { _ in }) async throws -> (NoteStore, URL, () -> Void) {
    let dir = try DataDir.at(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    let store = try NoteStore(dir: dir, headerLimit: 262144)
    var note = try await store.create(startMs: 1, title: "Release planning", startLocal: "2026-11-17 11:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = 1 + 63 * 60000; note.body.myNotes = "\n  Ship Friday\n"
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true), NoteSpeaker(id: "s1", name: "Ana Ruiz", color: 1, isMe: false)]
    note.body.lines = [NoteLine(id: "l1", speaker: "me", startMs: 75000, endMs: 78000, text: "Budget stays."),
                       NoteLine(id: "l2", speaker: "s1", startMs: 80000, endMs: 81000, text: "Agreed.")]
    change(&note)
    try await store.save(note)
    return (store, try store.folder("1"), { try? FileManager.default.removeItem(at: dir.root) })
}
private func listing(_ folder: URL) throws -> [String: Data] {
    Dictionary(uniqueKeysWithValues: try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).map {
        ($0, try Data(contentsOf: folder.appending(path: $0)))
    })
}

/// A suite, so its tests keep their names beside the MCP reader's tests of the same rules.
@Suite struct AskCallTests {
    // spec: ask R2: a ready call is read whole: its title, start and length, its people and agenda, My notes, its summary and its
    // lines by their speakers' names
    @Test func aCallIsReadWithItsSummaryAndItsPeople() async throws {
        let (store, folder, done) = try await readyCall(); defer { done() }
        #expect(store.readAskCall("1", limits: limits) == AskCall(
            title: "Release planning", start: "2026-11-17 11:00", minutes: 63, people: [], agenda: nil, myNotes: "\n  Ship Friday\n", summary: nil,
            lines: [SummaryLine(speaker: "Me", startMs: 75000, text: "Budget stays."), SummaryLine(speaker: "Ana Ruiz", startMs: 80000, text: "Agreed.")]))
        _ = try await store.changePeople("1", limits: limits) { _ in MeetingFile(attendees: ["Ana Ruiz", "Боб"], agenda: " Ship date\n") }
        try Data(contentsOf: shared.appending(path: "fixtures/summary/file/valid/full.json")).write(to: folder.appending(path: "summary.json"))
        let summary = try #require(SummaryFile.parse(Data(contentsOf: folder.appending(path: "summary.json")))?.summary?.text)
        let call = try #require(store.readAskCall("1", limits: limits))
        #expect(call.people == ["Ana Ruiz", "Боб"] && call.agenda == " Ship date\n" && call.summary == summary)
        // A file with follow-ups and no summary has none, and the call goes by its transcript.
        try Data(contentsOf: shared.appending(path: "fixtures/summary/file/valid/follow-up-only.json")).write(to: folder.appending(path: "summary.json"))
        #expect(store.readAskCall("1", limits: limits)?.summary == nil)
    }

    // spec: ask R2: a summary file that is broken or a newer version wrote keeps the call out, so it never goes by its transcript in
    // place of a summary it has, and the file stays as it is
    @Test func aCallWhoseSummaryFileIsBrokenOrNewerIsLeftOutAndTheFileStays() async throws {
        let (store, folder, done) = try await readyCall(); defer { done() }
        let invalid = try FileManager.default.contentsOfDirectory(at: shared.appending(path: "fixtures/summary/file/invalid"), includingPropertiesForKeys: nil)
        #expect(invalid.count >= 5)
        for url in invalid + [shared.appending(path: "fixtures/summary/file/newer.json")] {
            try Data(contentsOf: url).write(to: folder.appending(path: "summary.json"))
            let before = try listing(folder)
            #expect(store.readAskCall("1", limits: limits) == nil, "\(url.lastPathComponent)")
            #expect(try listing(folder) == before, "\(url.lastPathComponent)")
        }
    }

    // spec: ask R2: only a ready note that is no draft is a call
    @Test func aDraftAndANoteBeingRecordedAreNoCalls() async throws {
        let (draft, _, doneDraft) = try await readyCall { $0.header.recorded = []; $0.header.endMs = nil }; defer { doneDraft() }
        #expect(draft.readAskCall("1", limits: limits) == nil)
        for status in [NoteStatus.recording, .processing, .failed] {
            let (store, _, done) = try await readyCall { $0.header.status = status }; defer { done() }
            #expect(store.readAskCall("1", limits: limits) == nil, "\(status)")
        }
    }

    // spec: ask R2: a note whose file cannot be read now, or an id that is no note's, is left out, and nothing is set aside
    @Test func aCallThatCannotBeReadNowIsLeftOut() async throws {
        let (store, folder, done) = try await readyCall(); defer { done() }
        #expect(store.readAskCall("2", limits: limits) == nil && store.readAskCall("../1", limits: limits) == nil)
        try Data("{".utf8).write(to: folder.appending(path: "note.json"))
        let before = try listing(folder)
        #expect(store.readAskCall("1", limits: limits) == nil)
        #expect(try listing(folder) == before)
    }

    // spec: ask R2: the read changes nothing in the folder: a broken meeting file is no people and stays, with no file set aside
    @Test func nothingInTheFolderChanges() async throws {
        let (store, folder, done) = try await readyCall(); defer { done() }
        try Data(#"{"version": 1, "attendees": [" Ana"], "agenda": null, "event": null}"#.utf8).write(to: folder.appending(path: "meeting.json"))
        try Data(contentsOf: shared.appending(path: "fixtures/summary/file/valid/summary-only.json")).write(to: folder.appending(path: "summary.json"))
        let before = try listing(folder)
        let call = try #require(store.readAskCall("1", limits: limits))
        #expect(call.people.isEmpty && call.agenda == nil && call.summary != nil)
        #expect(try listing(folder) == before)
    }
}
