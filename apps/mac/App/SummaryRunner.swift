// Spec: docs/specs/summary.md
// A note's summary and follow-ups on the Mac (R3, R13 to R15, R18, R23's speakers), only on a click: the engine and the count of what was
// typed into My notes taken at the click; My notes and the people changes saved, the note and its people read, R1 to R3's requests in order and, for a long call,
// the Mac's rounds; Apple's model waited for while it is off or getting ready, with no timer; the answer saved only while
// nothing was typed and the note did not change. One run a note; a Cancel taken always wins. The log gets codes and
// durations only.

import AppKit
import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import Observation

/// What a run writes: the summary with a template, or a follow-up by its id.
enum SummaryJob: Equatable { case summary(template: String), followUp(String) }
/// Where a run is: waiting for Apple's model, or writing a request, a part of a long call or its last request.
enum RunPhase: Equatable { case waiting(TextModelState), writing(part: Int, of: Int) }
/// The answer a run saved: the run, and the answer's time, which a tick keeps.
struct WrittenAnswer: Equatable { let run: UUID; let createdMs: Int64 }

@MainActor @Observable final class SummaryRunner {
    /// The runs going on, by note.
    private(set) var running: [String: (job: SummaryJob, phase: RunPhase)] = [:]
    /// The engine each run took at the click, while it goes on, so the page says where it was sent (ruling 11).
    private(set) var taken: [String: EngineSnapshot] = [:]
    /// Why a note's last run wrote nothing, until its next run starts.
    private(set) var problems: [String: SummaryProblem] = [:]
    /// Who each of those runs asked, so the problem names them whatever Settings chose since.
    private(set) var writers: [String: RunWriter] = [:]
    /// Counts each save and tick of a note's summary file, so a page reads it again.
    private(set) var saved: [String: Int] = [:]
    /// The answer a note's last run saved, by that run, so the page brings the answer it asked for into view (R15).
    private(set) var written: [String: WrittenAnswer] = [:]
    @ObservationIgnored var send: EngineSend
    /// Each run's task by its note, which a test awaits; a Cancel takes it away at once.
    @ObservationIgnored private(set) var runs: [String: Task<Void, Never>] = [:]
    /// Which run is a note's own: a run that was cancelled changes nothing of the next one. The page takes the one a click
    /// started, to know its answer.
    @ObservationIgnored private(set) var tokens: [String: UUID] = [:]
    /// The notes whose answer is being saved: a Cancel then comes too late and is not taken.
    @ObservationIgnored private var saving: Set<String> = []
    /// The ticks of each note being saved; a note gone to the Trash drops them, so one that ends after it changes nothing.
    @ObservationIgnored private var ticking: [String: Set<UUID>] = [:]
    private let engines: SummaryEngines, templates: NoteTemplates, store: NoteStore, saver: NoteSaver, people: NotePeople
    private let config: SummaryConfig, mac: SummaryMacConfig

    init(engines: SummaryEngines, templates: NoteTemplates, store: NoteStore, saver: NoteSaver, people: NotePeople, config: SummaryConfig,
         mac: SummaryMacConfig) {
        self.engines = engines; self.templates = templates; self.store = store; self.saver = saver; self.people = people
        self.config = config; self.mac = mac
        send = engines.send
    }

    /// R14: note `id`'s summary with `template`, on a click; `running` when the note has a run already.
    @discardableResult func write(_ id: String, template: String) -> SummaryProblem? {
        start(id, .summary(template: template), instructions: templates.instructions(template))
    }
    /// R15: note `id`'s follow-up `followUp`, one of `prompt.followUps` or R23's speakers, on a click; `running` when the note
    /// has a run already.
    @discardableResult func followUp(_ id: String, _ followUp: String) -> SummaryProblem? {
        let kinds = config.prompt.followUps + [config.prompt.speakers].compactMap { $0 }
        return start(id, .followUp(followUp), instructions: kinds.first { $0.id == followUp }?.instructions)
    }
    /// R14: the run stops at once and saves nothing, unless it is saving its answer already.
    func cancel(_ id: String) {
        guard running[id] != nil, !saving.contains(id) else { return }
        runs[id]?.cancel()
        runs[id] = nil; tokens[id] = nil; running[id] = nil; taken[id] = nil
    }
    /// Note R17: a note gone to the Trash: its run stops, also one saving its answer, whose end then changes nothing, and
    /// nothing of it stays.
    func forget(_ id: String) {
        runs[id]?.cancel()
        runs[id] = nil; tokens[id] = nil; running[id] = nil; taken[id] = nil
        problems[id] = nil; writers[id] = nil; saved[id] = nil; written[id] = nil; ticking[id] = nil
    }
    /// R18: the `task`-th task of the answer in `slot` ticked or not, only while that answer is the one written at
    /// `createdMs`; the page shows a refusal beside that answer.
    func tick(_ id: String, slot: SummarySlot, createdMs: Int64, task: Int, checked: Bool) async -> SummaryProblem? {
        let mine = UUID()
        ticking[id, default: []].insert(mine)
        let problem: SummaryProblem?
        do { _ = try await store.tick(id, slot: slot, createdMs: createdMs, task: task, checked: checked); problem = nil }
        catch SummaryStoreError.answerChanged, SummaryStoreError.noTask { problem = .answerChanged }
        catch SummaryStoreError.newer { problem = .newer }
        catch { appLog.error("summary-tick-failed"); problem = .notSaved }
        guard ticking[id]?.remove(mine) != nil else { return nil } // its note went to the Trash while it saved
        if ticking[id]?.isEmpty == true { ticking[id] = nil }
        if problem == nil { saved[id, default: 0] += 1 }
        return problem
    }

    /// Ruling 11: the engine and the edit count are taken here, before any wait, so a change of Settings after the click
    /// changes nothing of the run, and typing after it drops the answer.
    private func start(_ id: String, _ job: SummaryJob, instructions: String?) -> SummaryProblem? {
        guard running[id] == nil else { return .running }
        problems[id] = nil; writers[id] = nil
        let snapshot: EngineSnapshot
        switch engines.snapshot() {
        case .success(let taken): snapshot = taken
        case .failure(let problem): failed(id, problem, by: RunWriter(engine: engines.chosen.id, onThisMac: engines.chosen.onThisMac)); return nil
        }
        guard let instructions else { failed(id, .template, by: snapshot.writer); return nil }
        let edits = saver.gate.count(id), token = UUID(), begun = ContinuousClock.now
        running[id] = (job, .writing(part: 1, of: 1)); tokens[id] = token; taken[id] = snapshot
        runs[id] = Task {
            let problem = await self.run(id, job, snapshot, instructions, edits: edits, token)
            guard self.tokens[id] == token else { return } // cancelled: the next run is not this one's
            self.runs[id] = nil; self.tokens[id] = nil; self.running[id] = nil; self.taken[id] = nil
            if let problem { self.failed(id, problem, by: snapshot.writer) } else { self.engines.noted(nil, by: snapshot.writer.engine) }
            let took = ContinuousClock.now - begun
            appLog.info("summary-run-ms \(took.components.seconds * 1000 + took.components.attoseconds / 1_000_000_000_000_000, privacy: .public)")
        }
        return nil
    }
    private func failed(_ id: String, _ problem: SummaryProblem, by writer: RunWriter) {
        problems[id] = problem; writers[id] = writer; engines.noted(problem, by: writer.engine)
        appLog.error("summary-failed \(problem.code, privacy: .public)")
    }

    /// R14, R15: My notes and the people changes saved, the note and its people read, its requests answered, and the answer
    /// saved only while it still holds.
    private func run(_ id: String, _ job: SummaryJob, _ snapshot: EngineSnapshot, _ instructions: String, edits: Int,
                     _ token: UUID) async -> SummaryProblem? {
        await saver.flush()
        if saver.failed.contains(id) { return .unsaved }
        guard await people.settle(id) else { return .unsavedPeople } // R16: nothing goes with people the user did not mean
        guard let note = try? await store.load(id) else { return .gone }
        guard note.header.status == .ready else { return .changed }
        let summary: String?
        switch try? await store.summary(id) {
        case nil: return .notSaved
        case .newer?: return .newer
        case .file(let file)?: summary = if case .followUp = job { file.summary?.text } else { nil } // R1: a follow-up's only
        }
        let key: String?
        switch await engines.key(for: snapshot) {
        case .success(let found): key = found
        case .failure(let problem): return problem
        }
        // R1: the call's people and agenda as saved; a file a newer Delia wrote, or one that can be neither read nor set
        // aside, is none, and the run goes on.
        let meeting = if case .file(let file)? = try? await store.meeting(id, limits: people.limits) { file } else { MeetingFile() }
        let names = Dictionary(note.body.speakers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let request = SummaryNote(title: note.header.title, people: meeting.attendees, agenda: meeting.agenda, myNotes: note.body.myNotes,
                                  lines: note.body.lines.map { SummaryLine(speaker: names[$0.speaker] ?? $0.speaker, startMs: $0.startMs, text: $0.text) },
                                  summary: summary)
        let text: String
        switch await answers(id, token, request, instructions, snapshot, key) {
        case .success(let written): text = written
        case .failure(let problem): return problem
        }
        // One synchronous stretch: a Cancel taken before it wins, and typing since the click drops the answer.
        guard !Task.isCancelled else { return nil }
        guard saver.gate.count(id) == edits else { return .changed }
        saving.insert(id); defer { saving.remove(id) }
        let (preset, model) = snapshot.saved, slot: SummarySlot, template: String?
        switch job {
        case .summary(let chosen): slot = .summary; template = chosen
        case .followUp(let kind): slot = .followUp(kind); template = nil
        }
        let answer = SummaryAnswer(text: text, template: template, preset: preset, model: model, createdMs: Int64(Date().timeIntervalSince1970 * 1000))
        do {
            _ = try await store.saveAnswer(id, slot: slot, answer: answer, readWith: note, people: meeting.attendees, agenda: meeting.agenda,
                                           limits: people.limits, edits: edits, gate: saver.gate)
        }
        catch SummaryStoreError.changed { return .changed }
        catch SummaryStoreError.newer { return .newer }
        catch { return (try? await store.load(id)) == nil ? .gone : .notSaved }
        guard tokens[id] == token else { return nil } // its note went to the Trash while it saved
        saved[id, default: 0] += 1; written[id] = WrittenAnswer(run: token, createdMs: answer.createdMs)
        return nil
    }

    /// R1 to R3, and the Mac's rounds for a long call: each part's notes, read in parts again while the last request does
    /// not fit, at most `mergeRounds` times, and only while each round's notes are shorter than the round before's. Apple's
    /// model writes its parts' and rounds' notes with its own instructions and guided to a few points, as free notes copy
    /// what they read or loop; a round reads at most `roundPoints` notes and keeps a group of points for each.
    private func answers(_ id: String, _ token: UUID, _ note: SummaryNote, _ instructions: String, _ snapshot: EngineSnapshot,
                         _ key: String?) async -> Result<String, SummaryProblem> {
        var prompt = config.prompt, roundPrompt = config.prompt, maxNotes = Int.max
        let chars = snapshot.maxRequestChars, share = config.partShare, apple = if case .apple = snapshot { true } else { false }
        if apple { prompt.partSystem = mac.apple.partSystem; roundPrompt.partSystem = mac.apple.roundSystem; maxNotes = mac.apple.roundPoints }
        let tooLong: SummaryProblem = if case .apple = snapshot { .model(.tooLong) } else { .request(.tooLong) }
        let plan: SummaryPlan
        do { plan = try summaryPlan(note, instructions: instructions, prompt: prompt, maxRequestChars: chars, partShare: share) }
        catch { return .failure(error == .tooLong ? tooLong : .request(error)) }
        let parts: [EngineRequest]
        switch plan {
        case .single(let request): return await answer(id, token, request, snapshot, key, part: 1, of: 1)
        case .parts(let all): parts = all
        }
        var notes: [String] = []
        for (index, part) in parts.enumerated() {
            switch await answer(id, token, part, snapshot, key, part: index + 1, of: parts.count, points: (mac.apple.notePoints, nil)) {
            case .success(let written): notes.append(written)
            case .failure(let problem): return .failure(problem)
            }
        }
        for round in 0...mac.mergeRounds {
            if let last = try? summaryFinal(note, instructions: instructions, prompt: prompt, answers: notes, maxRequestChars: chars) {
                return await answer(id, token, last, snapshot, key, part: parts.count, of: parts.count)
            }
            guard round < mac.mergeRounds else { break }
            let groups = mergeParts(notes: notes, maxRequestChars: chars, partShare: share, maxNotes: maxNotes)
            let requests = mergeRequests(title: note.title, parts: groups, prompt: roundPrompt, label: mac.labels.notesPart)
            var merged: [String] = []
            for (index, request) in requests.enumerated() {
                switch await answer(id, token, request, snapshot, key, part: index + 1, of: requests.count,
                                    points: (max(1, mac.apple.roundPoints / groups[index].count), groups[index])) {
                case .success(let written): merged.append(written)
                case .failure(let problem): return .failure(problem)
                }
            }
            guard size(merged) < size(notes) else { return .failure(tooLong) }
            notes = merged
        }
        return .failure(tooLong)
    }
    private func size(_ notes: [String]) -> Int { notes.reduce(0) { $0 + whiteSpaceTrimmed($1).unicodeScalars.count } }

    /// One request, after Apple's model is ready; a model that turned off or went to get ready while it wrote is waited for
    /// again (ruling 9). A part's or a round's notes from Apple's model are its guided notes of at most `points.most`
    /// points, a group of them for each of the `points.notes` a round reads, one line a point.
    private func answer(_ id: String, _ token: UUID, _ request: EngineRequest, _ snapshot: EngineSnapshot, _ key: String?,
                        part: Int, of count: Int, points: (most: Int, notes: [String]?)? = nil) async -> Result<String, SummaryProblem> {
        while true {
            if case .apple(let model) = snapshot, let problem = await ready(id, token, model) { return .failure(problem) }
            guard !Task.isCancelled else { return .failure(.model(.failed)) } // dropped: a cancelled run saves nothing
            phase(id, token, .writing(part: part, of: count))
            let result: Result<String, SummaryProblem>
            if let points, case .apple(let model) = snapshot {
                result = await model.notes(system: request.system, user: request.user, maxPoints: points.most, notes: points.notes)
                    .map(noteText).mapError { .model($0) }
            } else {
                result = await ask(request, snapshot, key: key, config: config, limits: engines.limits, send: send)
            }
            if case .failure(.model(let failure)) = result, failure == .off || failure == .downloading, case .apple(let model) = snapshot,
               model.state != .ready, !Task.isCancelled { continue }
            return result
        }
    }
    /// Ruling 9: while Apple's model is off or getting ready the run waits, reading its states and its state again when
    /// Delia becomes active, with no timer; nil once it is ready or the run is cancelled, and `unsupportedMac` at once.
    private func ready(_ id: String, _ token: UUID, _ model: any TextModel) async -> SummaryProblem? {
        let (states, sink) = AsyncStream.makeStream(of: TextModelState.self)
        let feed = Task { for await state in model.states { sink.yield(state) } }
        let active = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
            sink.yield(model.state)
        }
        defer { feed.cancel(); NotificationCenter.default.removeObserver(active); sink.finish() }
        for await state in states {
            switch state {
            case .ready: return nil
            case .unsupportedMac: return .model(.unsupportedMac)
            case .off, .downloading: phase(id, token, .waiting(state))
            }
        }
        return nil
    }
    private func phase(_ id: String, _ token: UUID, _ phase: RunPhase) {
        guard tokens[id] == token, let run = running[id], run.phase != phase else { return }
        running[id] = (run.job, phase)
    }
}
