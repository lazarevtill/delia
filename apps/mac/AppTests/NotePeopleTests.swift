// The note page's people (docs/specs/people.md R3): read when the page shows a note, each change saved at once, in the order
// made, to the note it was made in; a failure said and the saved list shown; Quit and the runs that send a call waiting.
import AppKit
@testable import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Synchronization
import SwiftUI
import Testing

/// Holds each people save the page asks for while `value` is set, counting in `held` the saves that reached it, with no
/// thread waiting: a thread held in a test starves the others the suite runs beside it.
final class PeopleHold: Sendable {
    private let state = Mutex<(on: Bool, held: Int, calls: Int, waiting: [CheckedContinuation<Void, Never>])>((false, 0, 0, []))
    var held: Int { state.withLock { $0.held } }
    /// Every save that reached the hold, held or not.
    var calls: Int { state.withLock { $0.calls } }
    /// Lets the saves waiting now go, and holds the next ones.
    func pass() { state.withLock { s in defer { s.waiting = [] }; return s.waiting }.forEach { $0.resume() } }
    var value: Bool {
        get { state.withLock { $0.on } }
        set {
            let go = state.withLock { s in s.on = newValue; defer { if !newValue { s.waiting = [] } }; return newValue ? [] : s.waiting }
            go.forEach { $0.resume() }
        }
    }
    /// Puts the hold in front of `people`'s saves.
    @MainActor func install(_ people: NotePeople) {
        let save = people.save
        people.save = { id, limits, change in
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let go = self.state.withLock { s in
                    s.calls += 1
                    guard s.on else { return true }
                    s.held += 1; s.waiting.append(waiter); return false
                }
                if go { waiter.resume() }
            }
            return try await save(id, limits, change)
        }
    }
}

/// A runtime whose people saves wait while `holding` is set, counting each in `held`, and whose meeting-file writes fail while
/// `failing` is.
@MainActor private func peopleRuntime(_ dir: DataDir, holding: PeopleHold = PeopleHold(), failing: Shared<Bool> = Shared(false)) throws -> AppRuntime {
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
        if failing.value, url.lastPathComponent == "meeting.json" { throw POSIXError(.EIO) }
        try writeAtomic(data, to: url)
    })
    holding.install(runtime.people)
    return runtime
}
/// A ready call that was recorded, by its id.
@MainActor private func call(_ runtime: AppRuntime, _ startMs: Int64 = 1) async throws -> String {
    var note = try await runtime.recording.store.create(startMs: startMs, title: "Call", startLocal: "2026-11-18 09:00", status: .ready)
    note.header.recorded = [.microphone]; note.header.endMs = startMs + 60000
    return try await runtime.recording.store.save(note).header.id
}
@MainActor private func saved(_ runtime: AppRuntime, _ id: String) -> MeetingState { runtime.recording.store.readMeeting(id, limits: runtime.people.limits) }

// spec: people R3: the page offers no change before it has read the file, also while the read waits for a change queued
@MainActor @Test(.timeLimit(.minutes(1))) func noChangeIsOfferedBeforeTheFileIsRead() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let holding = PeopleHold(), runtime = try peopleRuntime(dir, holding: holding)
    let people = runtime.people, id = try await call(runtime)
    #expect(people.people(id) == nil)
    holding.value = true
    people.add(id, "Ana")
    try await waitUntil { holding.held == 1 }
    let opening = Task { await people.open(id) }
    try await Task.sleep(for: .milliseconds(50))
    #expect(people.people(id) == nil, "the read waits for the change queued")
    holding.value = false
    await opening.value
    #expect(people.people(id) == ["Ana"] && people.people("2") == nil)
}

// spec: people R3: a name is saved at once, trimmed, shown as saved, counted, and is there after a relaunch
@MainActor @Test(.timeLimit(.minutes(1))) func aNameIsSavedAtOnceAndShownAsSaved() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try peopleRuntime(dir), people = runtime.people, id = try await call(runtime)
    await people.open(id)
    #expect(people.people(id) == [] && people.saved[id] == nil)
    let saving = people.add(id, "  Ana Ruiz ")
    #expect(quitMustWait(runtime), "a change being saved is pending")
    #expect(await saving.value)
    #expect(people.people(id) == ["Ana Ruiz"] && people.saved[id] == 1 && people.notice(id) == nil)
    #expect(saved(runtime, id) == .file(MeetingFile(attendees: ["Ana Ruiz"])))
    let again = try AppRuntime(dir: dir, reconcileModels: false)
    await again.people.open(id)
    #expect(again.people.people(id) == ["Ana Ruiz"])
}

// spec: people R3: changes made while one is still being saved land after it, in the order made
@MainActor @Test(.timeLimit(.minutes(1))) func changesLandInTheOrderMade() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let holding = PeopleHold(), runtime = try peopleRuntime(dir, holding: holding)
    let people = runtime.people, id = try await call(runtime)
    await people.open(id)
    holding.value = true
    people.add(id, "Ana"); people.add(id, "Bo"); people.remove(id, "Ana"); people.add(id, "Cy")
    try await waitUntil { holding.held == 1 }
    holding.value = false
    await runtime.settingsWork.settle()
    #expect(people.people(id) == ["Bo", "Cy"] && saved(runtime, id) == .file(MeetingFile(attendees: ["Bo", "Cy"])) && people.saved[id] == 4)
}

// spec: people R3: a change made before another note opens lands in its own note, and the page shows the note it opened
@MainActor @Test(.timeLimit(.minutes(1))) func aChangeMadeBeforeAnotherNoteOpensLandsInItsOwnNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let holding = PeopleHold(), runtime = try peopleRuntime(dir, holding: holding)
    let people = runtime.people, one = try await call(runtime, 1), two = try await call(runtime, 2)
    await people.open(one)
    holding.value = true
    people.add(one, "Ana")
    try await waitUntil { holding.held == 1 }
    let opening = Task { await people.open(two) }
    holding.value = false
    await opening.value; await runtime.settingsWork.settle()
    #expect(people.people(two) == [] && people.people(one) == nil)
    #expect(saved(runtime, one) == .file(MeetingFile(attendees: ["Ana"])) && saved(runtime, two) == MeetingState.none)
}

// spec: people R3: a page opened on the note before its change is saved shows it once saved, and hears how a later one ended:
// its failure said, and the list as saved shown
@MainActor @Test(.timeLimit(.minutes(1))) func aPageOpenedBeforeASaveEndsShowsItAndHearsHowItEnded() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let holding = PeopleHold(), failing = Shared(false)
    let runtime = try peopleRuntime(dir, holding: holding, failing: failing), people = runtime.people
    let id = try await call(runtime), other = try await call(runtime, 2)
    await people.open(other)
    holding.value = true
    people.add(id, "Ana")
    try await waitUntil { holding.held == 1 }
    let opening = Task { await people.open(id) }
    holding.value = false
    await opening.value
    #expect(people.people(id) == ["Ana"])
    await people.open(other)
    holding.value = true; failing.value = true
    people.remove(id, "Ana")
    try await waitUntil { holding.held == 2 }
    let back = Task { await people.open(id) }
    holding.value = false
    await back.value
    #expect(people.notice(id) == S.noteChangeFailed() && people.people(id) == ["Ana"] && people.unsaved == [id])
}

// spec: people R3: a save that fails says why and shows the file as it is, until a change of that note is saved; a name too
// long or one too many is refused, saying so, and is no failed save
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedSaveSaysWhyAndShowsTheFileAsItIs() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let failing = Shared(false), runtime = try peopleRuntime(dir, failing: failing), people = runtime.people, id = try await call(runtime)
    await people.open(id)
    #expect(await people.add(id, "Ana").value)
    failing.value = true
    #expect(await !people.remove(id, "Ana").value)
    #expect(people.notice(id) == S.noteChangeFailed() && people.people(id) == ["Ana"] && people.unsaved.contains(id))
    failing.value = false
    #expect(await people.add(id, "Bo").value)
    #expect(people.notice(id) == nil && people.unsaved.isEmpty && people.people(id) == ["Ana", "Bo"])
    let long = String(repeating: "x", count: people.limits.maxNameChars + 1)
    #expect(await !people.add(id, long).value)
    #expect(people.notice(id) == S.peopleErrorTooLong(String(people.limits.maxNameChars)) && people.unsaved.isEmpty)
    for n in 2..<people.limits.maxAttendees { #expect(await people.add(id, "P\(n)").value) }
    #expect(await !people.add(id, "One more").value)
    #expect(people.notice(id) == S.peopleErrorTooMany(String(people.limits.maxAttendees)) && people.unsaved.isEmpty)
}

// spec: people R3: a file a newer version wrote shows no people, says so and takes no change
@MainActor @Test(.timeLimit(.minutes(1))) func aNewerFileShowsNoPeopleAndTakesNoChange() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try peopleRuntime(dir), people = runtime.people, id = try await call(runtime)
    let file = try runtime.recording.store.folder(id).appending(path: "meeting.json"), newer = Data(#"{"version": 2, "people": []}"#.utf8)
    try newer.write(to: file)
    await people.open(id)
    #expect(people.people(id) == nil && people.notice(id) == S.peopleErrorNewer())
    #expect(await !people.add(id, "Ana").value)
    let bytes = try Data(contentsOf: file)
    #expect(people.notice(id) == S.peopleErrorNewer() && people.unsaved.isEmpty && bytes == newer)
}

// spec: people R3: Quit waits for every change queued, and the name is on disk before Delia ends
@MainActor @Test(.timeLimit(.minutes(1))) func quitWaitsForEveryChangeQueued() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let holding = PeopleHold(), runtime = try peopleRuntime(dir, holding: holding)
    let people = runtime.people, id = try await call(runtime)
    #expect(!quitMustWait(runtime))
    holding.value = true
    people.add(id, "Ana"); people.add(id, "Bo")
    #expect(quitMustWait(runtime))
    var finished = false
    let quitting = Task { let allowed = await settleBeforeQuit(runtime: runtime) { Issue.record("asked about My notes"); return .quitAnyway }; finished = true; return allowed }
    try await waitUntil { holding.held == 1 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(!finished)
    holding.value = false
    #expect(await quitting.value && finished)
    #expect(saved(runtime, id) == .file(MeetingFile(attendees: ["Ana", "Bo"])) && !quitMustWait(runtime))
}

// spec: people R3 note R17: a note gone to the Trash drops the changes queued for it, and one saving as it went puts nothing
// back in the page
@MainActor @Test(.timeLimit(.minutes(1))) func aNoteInTheTrashDropsItsChanges() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let holding = PeopleHold(), runtime = try peopleRuntime(dir, holding: holding)
    let people = runtime.people, id = try await call(runtime)
    holding.value = true
    let writing = people.add(id, "Ana"), queued = people.add(id, "Bo")
    try await waitUntil { holding.held == 1 }
    runtime.library.didTrash(id) // as a move to the Trash that went through says so
    holding.value = false
    let (wrote, queuedSaved) = (await writing.value, await queued.value)
    #expect(!wrote && !queuedSaved)
    #expect(saved(runtime, id) == .file(MeetingFile(attendees: ["Ana"])), "the write under way ends; the one queued is dropped")
    #expect(people.saved[id] == nil && people.notice(id) == nil && people.unsaved.isEmpty)
}

// spec: people R3 summary R16: settle waits for a note's changes queued, and is false only for a note whose last save failed
@MainActor @Test(.timeLimit(.minutes(1))) func settleTellsWhetherThatNotesPeopleWereSaved() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let failing = Shared(true), runtime = try peopleRuntime(dir, failing: failing), people = runtime.people
    let one = try await call(runtime, 1), two = try await call(runtime, 2)
    people.add(one, "Ana")
    #expect(await !people.settle(one))
    #expect(await people.settle(two))
    failing.value = false
    people.add(one, "Ana")
    #expect(await people.settle(one) && saved(runtime, one) == .file(MeetingFile(attendees: ["Ana"])))
}

// spec: people R3: a change that failed leaves the people Add person checks against: they are the file as it is with only the
// changes still queued, so the same name again is queued, not taken as already there, and both land
@MainActor @Test(.timeLimit(.minutes(1))) func aFailedChangeLeavesThePeopleAddPersonChecks() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let holding = PeopleHold(), failing = Shared(true)
    let runtime = try peopleRuntime(dir, holding: holding, failing: failing), people = runtime.people, id = try await call(runtime)
    await people.open(id)
    holding.value = true
    #expect(people.take(id, "Ana") && people.take(id, "Bo"))
    try await waitUntil { holding.held == 1 } // Ana's save waits; Bo's is queued after it
    holding.pass()
    try await waitUntil { holding.held == 2 } // Ana's save failed; Bo's waits
    #expect(people.notice(id) == S.noteChangeFailed() && people.people(id) == [])
    failing.value = false
    let calls = holding.calls
    #expect(people.take(id, "Ana"))
    holding.value = false
    await runtime.settingsWork.settle()
    #expect(holding.calls == calls + 1, "Ana again is queued")
    #expect(Set(people.people(id) ?? []) == ["Ana", "Bo"] && saved(runtime, id) == .file(MeetingFile(attendees: ["Bo", "Ana"])))
}

// spec: people R3 summary R16: a change that writes nothing, a blank name or one already there, leaves a failed save as it was:
// the note stays unsaved, its notice stays, nothing is counted as saved, and a run that sends the call sends nothing
@MainActor @Test(.timeLimit(.minutes(1))) func aChangeThatWritesNothingLeavesAFailedSave() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let failing = Shared(false), runtime = try peopleRuntime(dir, failing: failing), people = runtime.people, id = try await call(runtime)
    await people.open(id)
    #expect(await people.add(id, "bo@example.com").value && people.saved[id] == 1)
    failing.value = true
    #expect(await !people.remove(id, "bo@example.com").value)
    #expect(await people.add(id, " \n").value, "a blank name adds nothing and empties the field")
    #expect(await people.add(id, "BO@example.com").value, "one already there adds nothing and empties the field")
    #expect(people.unsaved == [id] && people.notice(id) == S.noteChangeFailed() && people.saved[id] == 1)
    #expect(await !people.settle(id))
    runtime.summaries.write(id, template: "general")
    await runtime.summaries.runs[id]?.value
    #expect(runtime.summaries.problems[id] == .unsavedPeople)
}

/// In the focus tests' serialized suite, one window at a time.
extension FocusedPageTests {
    // spec: people R3 summary R16: as many long names as a call holds wrap and scroll in their own row, so the note page stays
    // laid out in a 1100 by 700 window: My notes' editor and Summary lie whole in it, also once a notice shows under the row, and
    // once a summary gives My notes and Summary the split, both panes, at their 110 and 240 points
    @Test(.timeLimit(.minutes(1))) func thirtyLongNamesScrollInTheirOwnRow() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try summaryRuntime(dir), id = try await readySummaryNote(runtime, myNotes: "Plan the launch")
        runtime.appSettings.keep { $0.welcomed = true } // the window opens on its pages, not the welcome screen
        let names = (1...runtime.people.limits.maxAttendees).map { "Person \($0), Head of Customer Partnerships at the Bakery" }
        _ = try await runtime.recording.store.changePeople(id, limits: runtime.people.limits) { _ in MeetingFile(attendees: names) }
        await runtime.library.reload()
        await runtime.library.select(id)
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
        let window = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: runtime, library: runtime.library)))
        window.setContentSize(NSSize(width: 1100, height: 700))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
        defer { window.close() }
        NSApp.finishLaunching(); askOwnAccessibility()
        try await waitUntil { runtime.people.people(id)?.count == names.count && runtime.noteSummary.file(id) != nil }
        let people = S.peopleHeading(), notes = S.notesMyNotes(), summary = S.summaryHeadingMac()
        // The frames of the three headings, read in one walk of the window's tree that stops once it has them, so the main
        // actor is free for the tests beside this one.
        func frames() -> [String: CGRect] {
            let labels: Set = [people, notes, summary]
            var found: [String: CGRect] = [:]
            _ = accessibilityNodes(window, stop: { node, object in
                guard node.role == "AXHeading", labels.contains(node.label) else { return false }
                found[node.label] = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
                return found.count == labels.count
            })
            return found
        }
        /// The headings once the page's layout is done for what `done` waits for: the same in two reads a frame apart. The
        /// clock only bounds a failure.
        func settled(_ done: ([String: CGRect]) -> Bool) async throws -> [String: CGRect] {
            let limit = ContinuousClock.now + .seconds(10)
            var last: [String: CGRect] = [:]
            while true {
                for _ in 0..<2 { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
                let now = frames()
                if now.count == 3, now == last, done(now) { return now }
                guard ContinuousClock.now < limit else { throw WaitTimedOut(line: #line) }
                last = now
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        // The window's content rectangle in screen coordinates, as the accessibility frames are: a rectangle lies whole in
        // the window when all four of its edges are inside it.
        let content = window.convertToScreen(window.contentLayoutRect), bottom = content.minY
        func inWindow(_ frame: CGRect?) -> Bool { frame.map { content.contains($0) } ?? false }
        // The panes' own rectangles: My notes' scroll area, the scroll area of the summary's answers, the line under Write
        // summary, and Summary's controls (the template, Write summary or Rewrite summary), read in one walk of the window's tree.
        let controls: Set = [S.summaryTemplate(), S.summaryWriteMac(), S.summaryRewriteMac()]
        func panes() -> (notes: CGRect?, answers: CGRect?, line: CGRect?, controls: [String: CGRect]) {
            var stack: [(depth: Int, frame: CGRect?)] = []
            var found: (notes: CGRect?, answers: CGRect?, line: CGRect?, controls: [String: CGRect]) = (nil, nil, nil, [:])
            func frame(_ object: NSObject) -> CGRect? { (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue }
            _ = accessibilityNodes(window, stop: { node, object in
                while let last = stack.last, last.depth >= node.depth { stack.removeLast() }
                if node.role == "AXScrollArea" { stack.append((node.depth, frame(object))) }
                if node.role == "AXTextArea", node.label == notes, found.notes == nil { found.notes = stack.last?.frame }
                if node.identifier == "external.summary-text", found.answers == nil { found.answers = stack.last?.frame }
                if node.role == "AXStaticText", node.label == S.summaryStaysMac() || node.value == S.summaryStaysMac() { found.line = frame(object) }
                if ["AXButton", "AXPopUpButton"].contains(node.role), controls.contains(node.label) { found.controls[node.label] = frame(object) }
                return false
            })
            return found
        }
        // Compact: My notes fills the column, with Write summary under it.
        let first = try await settled { _ in true }
        #expect(first[people]!.maxY - first[notes]!.maxY <= 160, "the row scrolls in its own height")
        #expect(first[notes]!.maxY - first[summary]!.maxY >= 110, "My notes keeps room to type")
        #expect(inWindow(first[summary]) && first[summary]!.minY - bottom > 40, "Summary stays in the window")
        let compact = panes()
        #expect(inWindow(compact.notes) && (compact.notes?.height ?? 0) >= 60, "My notes' editor whole in the window: \(String(describing: compact.notes))")
        #expect(inWindow(compact.line), "Summary's line whole in the window: \(String(describing: compact.line))")
        for label in [S.summaryTemplate(), S.summaryWriteMac()] {
            #expect(inWindow(compact.controls[label]), "\(label) whole in the window: \(String(describing: compact.controls[label]))")
        }
        // A name refused for its length says so under the row, and the page still lays out.
        #expect(await !runtime.people.add(id, String(repeating: "n", count: runtime.people.limits.maxNameChars + 1)).value)
        let then = try await settled { $0[notes]!.maxY < first[notes]!.maxY } // the notice takes its line
        #expect(inWindow(then[summary]) && then[summary]!.minY - bottom > 40, "Summary stays in the window")
        // A summary written: My notes and Summary share the column in the split, at least 110 and 240 points.
        runtime.summaries.write(id, template: "general")
        try await waitUntil { runtime.summaries.saved[id] == 1 && runtime.noteSummary.file(id).map { if case .file(let f) = $0 { f.summary != nil } else { false } } == true }
        let split = try await settled { UIRunCheckRules.shows(accessibilityNodes(window), S.summaryRewriteMac()) && $0[summary]!.maxY != then[summary]!.maxY }
        #expect(inWindow(split[people]) && inWindow(split[notes]) && inWindow(split[summary]), "every heading in the window")
        #expect(split[notes]!.maxY - split[summary]!.maxY >= 110, "My notes keeps its 110 points")
        #expect(split[summary]!.maxY - bottom >= 200, "Summary keeps its room: \(split[summary]!.maxY - bottom)")
        let shared = panes()
        // Each pane at its minimum or more: My notes from its heading to its editor's bottom padding of 10, and Summary from its
        // top padding of 10 to the bottom of its answers.
        #expect(inWindow(shared.notes) && split[notes]!.maxY - ((shared.notes?.minY ?? .infinity) - 10) >= 100,
                "My notes' pane whole in the window, at its 110 points: \(String(describing: shared.notes)) under \(split[notes]!)")
        #expect(inWindow(shared.answers) && split[summary]!.maxY + 10 - (shared.answers?.minY ?? .infinity) >= 240,
                "the answers' pane whole in the window, at its 240 points: \(String(describing: shared.answers)) under \(split[summary]!)")
        for label in [S.summaryTemplate(), S.summaryRewriteMac()] {
            #expect(inWindow(shared.controls[label]), "\(label) whole in the window: \(String(describing: shared.controls[label]))")
        }
    }

    // spec: people R3: Add person checks the name at the click against the people shown with the changes still queued, as
    // Windows' `addPerson` does: a name too long, or one past the most a call holds counting a change still saving, stays in
    // the field, says why and queues nothing; a name taken empties the field at once, and nothing later touches it
    @Test(.timeLimit(.minutes(1))) func aNameRefusedAtTheClickStaysInTheFieldAndQueuesNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = PeopleHold(), runtime = try peopleRuntime(dir, holding: holding), id = try await call(runtime)
        let limits = runtime.people.limits
        _ = try await runtime.recording.store.changePeople(id, limits: limits) { _ in MeetingFile(attendees: (1..<limits.maxAttendees).map { "P\($0)" }) }
        let window = try await pageWindow(runtime, id); defer { window.close() }
        holding.value = true
        let long = String(repeating: "n", count: limits.maxNameChars + 1)
        // Each field is read right after its Return, before anything else runs.
        #expect(submit(window, long) && addField(window) == long, "the long name stays")
        #expect(runtime.people.notice(id) == S.peopleErrorTooLong(String(limits.maxNameChars)) && runtime.settingsWork.isEmpty)
        #expect(submit(window, "Ana") && addField(window) == "", "the 30th is taken: the field empties at once")
        try await waitUntil { holding.held == 1 } // its save waits
        let calls = holding.calls
        #expect(submit(window, "Bo") && addField(window) == "Bo", "a 31st, counting Ana still saving, stays")
        #expect(runtime.people.notice(id) == S.peopleErrorTooMany(String(limits.maxAttendees)))
        holding.value = false
        await runtime.settingsWork.settle()
        #expect(holding.calls == calls, "the 31st queued no save")
        #expect(runtime.people.people(id)?.count == limits.maxAttendees && addField(window) == "Bo" && runtime.people.unsaved.isEmpty)
    }

    // spec: people R3: a save that fails when its turn comes says so; the name taken is not put back, and what was typed since
    // stays in the field, as on Windows
    @Test(.timeLimit(.minutes(1))) func aFailedSaveSaysSoAndLeavesTheFieldAlone() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let holding = PeopleHold(), failing = Shared(true)
        let runtime = try peopleRuntime(dir, holding: holding, failing: failing), id = try await call(runtime)
        let window = try await pageWindow(runtime, id); defer { window.close() }
        holding.value = true
        #expect(submit(window, "Ana"))
        try await waitUntil { holding.held == 1 && addField(window) == "" }
        #expect(typeIntoField(window, label: S.peopleAdd(), "Bo"))
        try await waitUntil { addField(window) == "Bo" }
        holding.value = false
        await runtime.settingsWork.settle()
        #expect(runtime.people.notice(id) == S.noteChangeFailed() && runtime.people.unsaved == [id] && runtime.people.people(id) == [])
        #expect(addField(window) == "Bo")
    }
}

/// The main window on note `id`'s page, off screen, once its Add person field is laid out in its row.
@MainActor private func pageWindow(_ runtime: AppRuntime, _ id: String) async throws -> NSWindow {
    runtime.appSettings.keep { $0.welcomed = true } // the window opens on its pages, not the welcome screen
    await runtime.library.reload()
    await runtime.library.select(id)
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: runtime, library: runtime.library)))
    window.setContentSize(NSSize(width: 1100, height: 700))
    window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
    NSApp.finishLaunching(); askOwnAccessibility()
    try await waitUntil {
        var frame = CGRect.zero
        _ = accessibilityNodes(window, stop: { node, object in
            guard node.role == "AXTextField", node.label == S.peopleAdd() else { return false }
            frame = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero; return true
        })
        return frame.height > 0
    }
    return window
}
/// What Add person holds.
@MainActor private func addField(_ window: NSWindow) -> String? {
    accessibilityNodes(window).first { $0.role == "AXTextField" && $0.label == S.peopleAdd() }?.value
}
/// `text` typed into Add person through its own editor, then its own Return, and the window drawn again at once, with no
/// suspension, so what the Return did to the field shows; no event is posted.
@MainActor private func submit(_ window: NSWindow, _ text: String) -> Bool {
    guard typeIntoField(window, label: S.peopleAdd(), text), let editor = window.firstResponder as? NSTextView else { return false }
    editor.insertNewline(nil)
    window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
    return true
}

/// What a recording during a calendar meeting brings to its note's meeting file (people R4), over the stand-in calendar and a
/// stand-in microphone that sounds as it starts; one recording at a time.
@MainActor @Suite(.serialized) struct EventPeopleTests {
    /// The meeting under way, with two people and its notes as its agenda.
    static func meeting(people: [String] = ["Ana Ruiz", "Bob Lee"], notes: String? = "Numbers for Lisbon") -> RawEvent {
        let now = nowMs()
        return calendarMeeting("sync", "Weekly sync", start: now - 60_000, end: now + 3_600_000, people: people, notes: notes)
    }
    /// Records into `draft`, or a new note, until the meeting file was filled or the start undone, and returns the note's id.
    func record(_ runtime: AppRuntime, into draft: String? = nil, filled: Bool = true) async throws -> String {
        let before = runtime.people.saved
        runtime.recording.record(into: draft)
        if filled {
            try await waitUntil { runtime.recording.lastID.map { runtime.people.saved[$0, default: 0] > before[$0, default: 0] } == true }
        } else {
            try await waitUntil { runtime.recording.state == .idle }
        }
        return try #require(runtime.recording.lastID ?? draft)
    }
    func stop(_ runtime: AppRuntime) async throws {
        runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
        await runtime.settingsWork.settle()
    }

    // spec: people R4: the meeting's people, its agenda and the event, at the first sound received, while it records
    @Test(.timeLimit(.minutes(1))) func aRecordingsMeetingFileTakesTheEventsPeopleAgendaAndEvent() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), meeting = Self.meeting()
        soundingRecording(runtime); try await allowCalendar(runtime, [meeting])
        let id = try await record(runtime)
        #expect(runtime.recording.state == .recording)
        let file = MeetingFile(attendees: ["Ana Ruiz", "Bob Lee"], agenda: "Numbers for Lisbon",
                               event: MeetingEvent(id: "sync:\(meeting.startMs)", startMs: meeting.startMs, endMs: meeting.endMs))
        #expect(saved(runtime, id) == .file(file))
        try await stop(runtime)
        #expect(saved(runtime, id) == .file(file) && runtime.people.saved[id] == 1)
    }

    // spec: people R4: people and an agenda a draft holds stay; the event is the meeting's
    @Test(.timeLimit(.minutes(1))) func peopleAndAnAgendaADraftHoldsStay() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), meeting = Self.meeting(), store = runtime.recording.store
        soundingRecording(runtime); try await allowCalendar(runtime, [meeting])
        let draft = try await store.create(startMs: 1, title: S.noteNew(), startLocal: "2026-11-20 09:00", status: .ready).header.id
        _ = try await store.changePeople(draft, limits: runtime.people.limits) { _ in MeetingFile(attendees: ["Cy"], agenda: "Ours") }
        let id = try await record(runtime, into: draft)
        #expect(id == draft)
        guard case .file(let file) = saved(runtime, id) else { Issue.record("no file"); return }
        #expect(file.attendees == ["Cy"] && file.agenda == "Ours" && file.event?.id == "sync:\(meeting.startMs)")
        try await stop(runtime)
    }

    // spec: people R4: a start undone, no source having opened, fills nothing and leaves the draft's file as it was
    @Test(.timeLimit(.minutes(1))) func anUndoneStartFillsNothing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        try await allowCalendar(runtime, [Self.meeting()])
        runtime.recording.allowed = { [] }
        let draft = try await store.create(startMs: 1, title: S.noteNew(), startLocal: "2026-11-20 09:00", status: .ready).header.id
        _ = try await store.changePeople(draft, limits: runtime.people.limits) { _ in MeetingFile(attendees: ["Cy"]) }
        _ = try await record(runtime, into: draft, filled: false)
        await runtime.settingsWork.settle()
        #expect(saved(runtime, draft) == .file(MeetingFile(attendees: ["Cy"])) && runtime.people.saved[draft] == nil)
        #expect(try await store.load(draft).header.title == S.noteNew())
    }

    // spec: people R4: a meeting file that cannot be saved leaves the recording going and says nothing on the page
    @Test(.timeLimit(.minutes(1))) func aFailedSaveLeavesTheRecordingGoing() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let attempts = Shared(0)
        let runtime = try AppRuntime(dir: dir, reconcileModels: false, noteWrite: { data, url in
            if url.lastPathComponent == "meeting.json" { attempts.value += 1; throw POSIXError(.EIO) }
            try writeAtomic(data, to: url)
        })
        soundingRecording(runtime); try await allowCalendar(runtime, [Self.meeting()])
        runtime.recording.record()
        try await waitUntil { attempts.value == 1 }
        await runtime.settingsWork.settle()
        let id = try #require(runtime.recording.lastID)
        #expect(runtime.recording.state == .recording && runtime.recording.notice == nil)
        #expect(runtime.people.notice(id) == nil && runtime.people.saved[id] == nil)
        #expect(await runtime.people.settle(id), "nothing the user changed is held back")
        try await stop(runtime)
        #expect(saved(runtime, id) == MeetingState.none, "nothing was written")
    }

    // spec: people R4 R3: a page showing the note shows the people the meeting brought
    @Test(.timeLimit(.minutes(1))) func anOpenPageShowsThePeopleTheEventBrought() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        soundingRecording(runtime); try await allowCalendar(runtime, [Self.meeting()])
        let draft = try await store.create(startMs: 1, title: S.noteNew(), startLocal: "2026-11-20 09:00", status: .ready).header.id
        await runtime.people.open(draft)
        #expect(runtime.people.people(draft) == [])
        _ = try await record(runtime, into: draft)
        #expect(runtime.people.people(draft) == ["Ana Ruiz", "Bob Lee"])
        try await stop(runtime)
    }

    // spec: people R4 R2: a meeting file a newer version wrote stays as it is
    @Test(.timeLimit(.minutes(1))) func aNewerFileStaysAsItIs() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
        soundingRecording(runtime); try await allowCalendar(runtime, [Self.meeting()])
        let draft = try await store.create(startMs: 1, title: S.noteNew(), startLocal: "2026-11-20 09:00", status: .ready).header.id
        let newer = Data(#"{"version": 2, "attendees": ["Dee"], "rooms": []}"#.utf8), url = try store.folder(draft).appending(path: "meeting.json")
        try newer.write(to: url)
        runtime.recording.record(into: draft)
        try await waitUntil { runtime.recording.state == .recording }
        await runtime.recording.statusChanged(CaptureSnapshot(recordingID: draft, generation: runtime.recording.generation, sequence: 1_000,
            sources: [SourceSnapshot(info: { var info = SourceInfo(.microphone); info.received = true; return info }(), connected: true, level: 0)]))
        await runtime.settingsWork.settle()
        #expect(try Data(contentsOf: url) == newer && runtime.people.saved[draft] == nil)
        try await stop(runtime)
        #expect(try Data(contentsOf: url) == newer)
    }
}
