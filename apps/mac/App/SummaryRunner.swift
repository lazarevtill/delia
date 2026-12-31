// Spec: docs/specs/summary.md
// A note's summary and follow-ups on the Mac (R2, R3, R13 to R15, R18, R23's speakers), on a click: the engine and the count of what was
// typed into My notes taken at the click; My notes and the people changes saved, the note and its people read, R1 to R3's requests in order and, for a long call,
// the Mac's rounds, all naming the language the page chose, else the transcript's; Apple's model waited for while it is off or
// getting ready, with no timer; the answer saved only while nothing was typed and the note did not change. A ready note's automatic summary and title (R24, R27) run the same way with
// the engine and the gate the queue gives, wait for nothing and end as `AutoEnd`. One run a note; a Cancel taken always wins.
// The log gets codes and durations only.

import AppKit
import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import Observation

/// What a run writes: the summary with a template, a follow-up by its id, or the call's name (R27).
enum SummaryJob: Equatable { case summary(template: String), followUp(String), title }
/// Where a run is: waiting for Apple's model, or writing a request, a part of a long call or its last request.
enum RunPhase: Equatable { case waiting(TextModelState), writing(part: Int, of: Int) }
/// The answer a run saved: the run, and the answer's time, which a tick keeps.
struct WrittenAnswer: Equatable { let run: UUID; let createdMs: Int64 }
/// How an automatic run ended (R24): its summary saved, with Delia's title or not; nothing to do, nothing sent; stopped; to be
/// tried again, with why; or a failure, shown on the note's page as a click's is.
enum AutoEnd: Equatable { case written(titled: Bool), skipped, stopped, again(SummaryProblem), failed(SummaryProblem) }
/// Who stopped an automatic run (ruling 10): Cancel on the page, the Trash, Settings, a call (recording R45), the note no longer ready,
/// Quit.
enum AutoStop { case user, trash, settings, recording, notReady, quit }
/// One automatic run's own state: why it was stopped first, kept with the run alone, so nothing of it outlives the run.
@MainActor final class AutoRun { var stop: AutoStop? }

/// R1 to R3: the saved call as read for this run. Resolve its speaker names, count the language's
/// letters and build the request or split the transcript away from the main actor.
private struct SummarySource: Sendable {
    let note: StoredNote, meeting: MeetingFile, summary: String?, language: String?

    @concurrent func prepare(_ instructions: String, prompt: SummaryPrompt, config: SummaryConfig, maxRequestChars: Int)
        async throws(SummaryRequestError) -> (SummaryNote, SummaryPlan) {
        let names = Dictionary(note.body.speakers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let lines = note.body.lines.map { SummaryLine(speaker: names[$0.speaker] ?? $0.speaker, startMs: $0.startMs, text: $0.text) }
        let languages = config.title.languages
        let chosen = language.flatMap { languages[$0] }
            ?? transcriptLanguage(lines, cyrillicShare: config.cyrillicShare).flatMap { languages[$0] }
        let request = SummaryNote(title: note.header.title, people: meeting.attendees, agenda: meeting.agenda,
                                  myNotes: note.body.myNotes, lines: lines, summary: summary, language: chosen)
        let plan = try summaryPlan(request, instructions: instructions, prompt: prompt,
                                   maxRequestChars: maxRequestChars, partShare: config.partShare)
        return (request, plan)
    }
}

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
    /// The automatic runs going on, by note: their gate and task, which a stop closes and cancels (ruling 10).
    @ObservationIgnored private var autos: [String: (gate: RunGate, task: Task<AutoEnd, Never>, run: AutoRun)] = [:]
    /// Told when an automatic run stops, with the first stop's reason, so the queue never takes a later stop for its cause.
    @ObservationIgnored var autoStopped: (_ id: String, _ reason: AutoStop) -> Void = { _, _ in }
    /// Begins an automatic run's activity and gives what ends it (ruling 4); a test counts them.
    @ObservationIgnored var beginActivity: (String) -> () -> Void = { reason in
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: reason)
        return { ProcessInfo.processInfo.endActivity(activity) }
    }
    /// Where an automatic run's durations and its title's failure codes go: the app's log, or a test's record; never a title
    /// or a host.
    @ObservationIgnored var autoLog: @MainActor (String) -> Void = { appLog.info("\($0, privacy: .public)") }
    /// Told right before an automatic run hands its summary (`title` false) or its title to be written, so a test can stop the
    /// run once that write is queued.
    @ObservationIgnored var willWrite: @MainActor (_ id: String, _ title: Bool) -> Void = { _, _ in }
    /// The bound of the title request to Apple's model, `title.requestSeconds` (ruling 12); a test holds or ends it.
    @ObservationIgnored var titleBound: @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    private let engines: SummaryEngines, templates: NoteTemplates, store: NoteStore, saver: NoteSaver, people: NotePeople
    let config: SummaryConfig, mac: SummaryMacConfig

    init(engines: SummaryEngines, templates: NoteTemplates, store: NoteStore, saver: NoteSaver, people: NotePeople, config: SummaryConfig,
         mac: SummaryMacConfig) {
        self.engines = engines; self.templates = templates; self.store = store; self.saver = saver; self.people = people
        self.config = config; self.mac = mac
        send = engines.send
    }

    /// R14: note `id`'s summary with `template`, on a click, in the language whose code is `language` when the page names one
    /// (R2); `running` when the note has a run already.
    @discardableResult func write(_ id: String, template: String, language: String? = nil) -> SummaryProblem? {
        start(id, .summary(template: template), instructions: templates.instructions(template), language: language)
    }
    /// R15: note `id`'s follow-up `followUp`, one of `prompt.followUps` or R23's speakers, on a click, in the language whose
    /// code is `language` when the page names one (R2); `running` when the note has a run already.
    @discardableResult func followUp(_ id: String, _ followUp: String, language: String? = nil) -> SummaryProblem? {
        let kinds = config.prompt.followUps + [config.prompt.speakers].compactMap { $0 }
        return start(id, .followUp(followUp), instructions: kinds.first { $0.id == followUp }?.instructions, language: language)
    }
    /// R27: Name the call: note `id`'s title from its saved summary, on a click, whatever its title is; `running` when the note
    /// has a run already.
    @discardableResult func name(_ id: String) -> SummaryProblem? { start(id, .title, instructions: "", language: nil) }
    /// R14: the run stops at once and saves nothing, unless it is saving its answer already; an automatic one stops at once,
    /// also while it saves, and a summary that committed stays.
    func cancel(_ id: String) {
        if autos[id] != nil { stopAuto(id, .user); return }
        guard running[id] != nil, !saving.contains(id) else { return }
        runs[id]?.cancel()
        runs[id] = nil; tokens[id] = nil; running[id] = nil; taken[id] = nil
    }
    /// Note R17: a note gone to the Trash: its run stops, also one saving its answer, whose end then changes nothing, and
    /// nothing of it stays.
    func forget(_ id: String) {
        stopAuto(id, .trash)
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

    /// R24: note `id`'s summary written by itself with `template`, by the engine `snapshot` the queue took from the note's
    /// consent, under `gate`; nil when the note has a run. In its own turn it sends nothing and is `skipped` when `snapshot`
    /// is no longer the engine chosen. It waits for nothing: Apple's model off or getting ready, a note changed and a busy
    /// model are `again`; it never brings its answer into view. One activity spans it, its title included (ruling 4).
    func writeAuto(_ id: String, template: String, snapshot: EngineSnapshot, gate: RunGate) -> Task<AutoEnd, Never>? {
        guard running[id] == nil else { return nil }
        problems[id] = nil; writers[id] = nil
        let instructions = templates.instructions(template), edits = saver.gate.count(id), token = UUID(), begun = ContinuousClock.now
        running[id] = (.summary(template: template), .writing(part: 1, of: 1)); tokens[id] = token; taken[id] = snapshot
        let ended = beginActivity(mac.auto.activityReason), run = AutoRun()
        let task = Task { () -> AutoEnd in
            let end = await self.auto(id, template, instructions, snapshot, gate, edits: edits, token, run)
            ended()
            if self.autos[id]?.gate === gate { self.autos[id] = nil }
            if self.tokens[id] == token {
                self.runs[id] = nil; self.tokens[id] = nil; self.running[id] = nil; self.taken[id] = nil
                switch end {
                case .failed(let problem): self.failed(id, problem, by: snapshot.writer)
                case .written: self.engines.noted(nil, by: snapshot.writer.engine)
                default: break
                }
            }
            let took = ContinuousClock.now - begun
            self.autoLog("summary-auto-ms \(took.components.seconds * 1000 + took.components.attoseconds / 1_000_000_000_000_000)")
            return end
        }
        autos[id] = (gate, task, run)
        runs[id] = Task { _ = await task.value }
        return task
    }
    /// Ruling 10: note `id`'s automatic run stops at once: its gate closes, so no later write lands, and its task is cancelled,
    /// so a request being held ends now. Its page shows no run from then on.
    func stopAuto(_ id: String, _ reason: AutoStop) {
        guard let auto = autos.removeValue(forKey: id) else { return }
        auto.run.stop = reason
        auto.gate.close(); auto.task.cancel()
        runs[id] = nil; tokens[id] = nil; running[id] = nil; taken[id] = nil
        autoStopped(id, reason)
    }

    /// R24, R27: the automatic run: the meeting file's veto first, a note with a summary or a newer file skipped before
    /// anything is sent, R1 to R3's requests with the gate and the typed count checked before each, the summary saved only
    /// while the note has none and the gate is open, then the title while the note still has the name Record gave it.
    private func auto(_ id: String, _ template: String, _ instructions: String?, _ snapshot: EngineSnapshot, _ gate: RunGate, edits: Int,
                      _ token: UUID, _ run: AutoRun) async -> AutoEnd {
        guard case .success(let chosen) = engines.snapshot(), sameEngine(chosen, snapshot) else { return .skipped }
        guard let instructions else { return .failed(.template) }
        let limits = people.limits, veto = await keepsTitle(id)
        await saver.flush()
        if saver.failed.contains(id) { return .failed(.unsaved) }
        guard await people.settle(id) else { return .failed(.unsavedPeople) }
        guard let note = try? await store.load(id), note.header.status == .ready else { return .skipped }
        switch try? await store.summary(id) {
        case nil: return .failed(.notSaved)
        case .newer?: return .skipped
        case .file(let file)?: if file.summary != nil { return .skipped }
        }
        let key: String?
        switch await engines.key(for: snapshot) {
        case .success(let found): key = found
        case .failure(let problem): return .failed(problem)
        }
        let meeting = if case .file(let file)? = try? await store.meeting(id, limits: limits) { file } else { MeetingFile() }
        let source = SummarySource(note: note, meeting: meeting, summary: nil, language: nil)
        let text: String
        switch await answers(id, token, source, instructions, snapshot, key, auto: (gate, edits)) {
        case .success(let written): text = written
        case .failure(let problem):
            guard gate.isOpen, !Task.isCancelled else { return .stopped }
            switch problem {
            case .model(.off), .model(.downloading), .model(.busy), .model(.call), .changed: return .again(problem)
            default: return .failed(problem)
            }
        }
        guard gate.isOpen, !Task.isCancelled else { return .stopped }
        guard saver.gate.count(id) == edits else { return .again(.changed) }
        let (preset, model) = snapshot.saved
        let answer = SummaryAnswer(text: text, template: template, preset: preset, model: model, createdMs: Int64(Date().timeIntervalSince1970 * 1000))
        willWrite(id, false)
        do {
            _ = try await store.saveAnswer(id, slot: .summary, answer: answer, readWith: note, people: meeting.attendees, agenda: meeting.agenda,
                                           limits: limits, edits: edits, gate: saver.gate, onlyIfNone: true, gate: gate)
        }
        catch SummaryStoreError.present, SummaryStoreError.newer { return .skipped }
        catch SummaryStoreError.stopped { return .stopped }
        catch SummaryStoreError.changed { return .again(.changed) }
        catch { return (try? await store.load(id)) == nil ? .skipped : .failed(.notSaved) }
        // Committed: the page reads the file again, also when a stop came meanwhile, unless the note went to the Trash.
        if run.stop != .trash { saved[id, default: 0] += 1 }
        guard gate.isOpen, !Task.isCancelled, !veto, note.header.titleOwn == true else { return .written(titled: false) }
        return .written(titled: (try? await title(id, note, summary: text, snapshot, key, gate).get()) ?? false)
    }
    /// R27: note `id`'s meeting file names a calendar meeting or cannot be read, so no summary renames the call. Read as it is,
    /// before the run's own read can set a broken file aside (ruling 11).
    private func keepsTitle(_ id: String) async -> Bool {
        let store = store, limits = people.limits
        return await Task.detached {
            switch store.readMeeting(id, limits: limits) {
            case .none: false
            case .file(let file): file.event != nil
            case .unreadable: true
            }
        }.value
    }

    /// R27, ruling 12: the title asked of the run's engine from the saved summary alone, in the note's language when it is
    /// known to be Russian, else the UI's, within `title.requestSeconds`; its answer cleaned and given to the note through the
    /// one chain while the gate is open, whatever the title is when the user `asked` for it. Nothing, or a failure, changes
    /// nothing and is logged by its code. True when it renamed the note.
    private func title(_ id: String, _ note: StoredNote, summary: String, _ snapshot: EngineSnapshot, _ key: String?, _ gate: RunGate,
                       asked: Bool = false) async -> Result<Bool, SummaryProblem> {
        let russian = note.header.language == .ru || note.header.detectedLanguage == .ru
        let language = config.title.languages[russian ? "ru" : S.appLanguage()] ?? config.title.languages["en"] ?? ""
        let request = EngineRequest(system: config.title.system.replacingOccurrences(of: "{0}", with: language),
                                    user: String(String.UnicodeScalarView(summary.unicodeScalars.prefix(snapshot.maxRequestChars))))
        let begun = ContinuousClock.now, seconds = config.title.requestSeconds
        let answer: Result<String, SummaryProblem>
        switch snapshot {
        case .onDevice(let model as LlamaTextModel):
            // On this Mac: the title's limit starts once its request holds the program, not while another request holds it.
            answer = await model.answer(system: request.system, user: request.user, requestSeconds: seconds).mapError { .model($0) }
        case .onDevice(let model):
            let bound = titleBound
            answer = await withTaskGroup(of: Result<String, SummaryProblem>?.self) { group in
                group.addTask { await model.answer(system: request.system, user: request.user).mapError { .model($0) } }
                group.addTask { await bound(seconds); return nil }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first ?? .failure(.send(.timeout))
            }
        case .server:
            let limits = EngineLimits(connectSeconds: engines.limits.connectSeconds, requestSeconds: seconds, maxAnswerBytes: engines.limits.maxAnswerBytes)
            answer = await ask(request, snapshot, key: key, config: config, limits: limits, send: send)
        }
        let took = ContinuousClock.now - begun
        autoLog("summary-title-ms \(took.components.seconds * 1000 + took.components.attoseconds / 1_000_000_000_000_000)")
        let text: String
        switch answer {
        case .success(let written): text = written
        case .failure(let problem): autoLog("summary-title-failed " + problem.code); return .failure(problem)
        }
        guard let title = cleanTitle(text, labels: config.title.labels, maxChars: config.title.maxChars) else {
            autoLog("summary-title-failed empty"); return .failure(.noTitle)
        }
        guard gate.isOpen, !Task.isCancelled else { return .success(false) }
        let naming = saver.name(id, from: note.header.title, to: title, limits: people.limits, gate: gate, asked: asked)
        willWrite(id, true)
        return .success(await naming.value)
    }
    /// The title of a run the user clicked, whose Cancel closes the gate it is written under, so none lands after it.
    private func clickedTitle(_ id: String, _ note: StoredNote, summary: String, _ snapshot: EngineSnapshot, _ key: String?,
                              asked: Bool) async -> Result<Bool, SummaryProblem> {
        let gate = RunGate()
        return await withTaskCancellationHandler { await title(id, note, summary: summary, snapshot, key, gate, asked: asked) } onCancel: { gate.close() }
    }
    /// R27: Name the call's run: the note and its saved summary read, and that summary alone sent.
    private func name(_ id: String, _ snapshot: EngineSnapshot, _ token: UUID) async -> SummaryProblem? {
        await saver.flush() // a title typed just before is saved, and read
        guard let note = try? await store.load(id) else { return .gone }
        guard note.header.status == .ready else { return .changed }
        let summary: String
        switch try? await store.summary(id) {
        case nil: return .notSaved
        case .newer?: return .newer
        case .file(let file)?:
            guard let saved = file.summary else { return .changed }
            summary = saved.text
        }
        let key: String?
        switch await engines.key(for: snapshot) {
        case .success(let found): key = found
        case .failure(let problem): return problem
        }
        while true {
            if case .onDevice(let model) = snapshot, let problem = await ready(id, token, model) { return problem }
            guard !Task.isCancelled else { return nil }
            phase(id, token, .writing(part: 1, of: 1))
            let result = await clickedTitle(id, note, summary: summary, snapshot, key, asked: true)
            if Self.asksAgain(result, snapshot) { continue }
            switch result {
            case .success(let named): return named || Task.isCancelled ? nil : .changed
            case .failure(let problem): return problem
            }
        }
    }
    /// Whether two snapshots are the same engine: the same model on this Mac, or the same server at the same address with the
    /// same AI.
    private func sameEngine(_ a: EngineSnapshot, _ b: EngineSnapshot) -> Bool {
        switch (a, b) {
        case (.onDevice(let one), .onDevice(let other)): one.engine == other.engine
        case (.server(let id, _, let base, let model, _, _, _), .server(let other, _, let otherBase, let otherModel, _, _, _)):
            id == other && base.unicodeScalars.elementsEqual(otherBase.unicodeScalars) && model.unicodeScalars.elementsEqual(otherModel.unicodeScalars)
        default: false
        }
    }

    /// Ruling 11: the engine and the edit count are taken here, before any wait, so a change of Settings after the click
    /// changes nothing of the run, and typing after it drops the answer.
    private func start(_ id: String, _ job: SummaryJob, instructions: String?, language: String?) -> SummaryProblem? {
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
            let problem = job == .title ? await self.name(id, snapshot, token) : await self.run(id, job, snapshot, instructions, language, edits: edits, token)
            guard self.tokens[id] == token else { return } // cancelled: the next run is not this one's
            self.runs[id] = nil; self.tokens[id] = nil; self.running[id] = nil; self.taken[id] = nil
            if let problem { self.failed(id, problem, by: snapshot.writer) } else { self.engines.noted(nil, by: snapshot.writer.engine) }
            let took = ContinuousClock.now - begun
            appLog.info("summary-run-ms \(took.components.seconds * 1000 + took.components.attoseconds / 1_000_000_000_000_000, privacy: .public)")
        }
        return nil
    }
    /// A run's problem shown on its note's page, naming who was asked; the queue shows an automatic run's this way too.
    func failed(_ id: String, _ problem: SummaryProblem, by writer: RunWriter) {
        problems[id] = problem; writers[id] = writer; engines.noted(problem, by: writer.engine)
        appLog.error("summary-failed \(problem.code, privacy: .public)")
    }

    /// R14, R15: My notes and the people changes saved, the note and its people read, its requests answered in the language
    /// `language` names (R2), and the answer saved only while it still holds; then, after a summary, the call's name while it is
    /// Delia's (R27).
    private func run(_ id: String, _ job: SummaryJob, _ snapshot: EngineSnapshot, _ instructions: String, _ language: String?, edits: Int,
                     _ token: UUID) async -> SummaryProblem? {
        let veto = await keepsTitle(id)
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
        let source = SummarySource(note: note, meeting: meeting, summary: summary, language: language)
        let text: String
        let followUp: String? = if case .followUp(let kind) = job { kind } else { nil }
        switch await answers(id, token, source, instructions, snapshot, key, followUp: followUp) {
        case .success(let written): text = written
        case .failure(let problem): return problem
        }
        // One synchronous stretch: a Cancel taken before it wins, and typing since the click drops the answer.
        guard !Task.isCancelled else { return nil }
        guard saver.gate.count(id) == edits else { return .changed }
        let (preset, model) = snapshot.saved, slot: SummarySlot, template: String?
        switch job {
        case .summary(let chosen): slot = .summary; template = chosen
        case .followUp(let kind): slot = .followUp(kind); template = nil
        case .title: return nil // never here: `name` runs it
        }
        let answer = SummaryAnswer(text: text, template: template, preset: preset, model: model, createdMs: Int64(Date().timeIntervalSince1970 * 1000))
        let refused: SummaryProblem?
        saving.insert(id)
        do {
            _ = try await store.saveAnswer(id, slot: slot, answer: answer, readWith: note, people: meeting.attendees, agenda: meeting.agenda,
                                           limits: people.limits, edits: edits, gate: saver.gate)
            refused = nil
        }
        catch SummaryStoreError.changed { refused = .changed }
        catch SummaryStoreError.newer { refused = .newer }
        catch { refused = (try? await store.load(id)) == nil ? .gone : .notSaved }
        saving.remove(id)
        if let refused { return refused }
        guard tokens[id] == token else { return nil } // its note went to the Trash while it saved
        saved[id, default: 0] += 1; written[id] = WrittenAnswer(run: token, createdMs: answer.createdMs)
        if slot == .summary, !veto, note.header.titleOwn == true { _ = await clickedTitle(id, note, summary: text, snapshot, key, asked: false) }
        return nil
    }

    /// R1 to R3, and the Mac's rounds for a long call: each part's notes, a part the engine cut read again as its two halves,
    /// then the notes read in parts again while the last request does
    /// not fit, at most `mergeRounds` times, and only while each round's notes are shorter than the round before's. Apple's
    /// model writes its parts' and rounds' notes with its own instructions and guided to a few points, as free notes copy
    /// what they read or loop; a round reads at most `roundPoints` notes and keeps a group of points for each.
    private func answers(_ id: String, _ token: UUID, _ source: SummarySource, _ instructions: String, _ snapshot: EngineSnapshot,
                         _ key: String?, followUp: String? = nil, auto: (gate: RunGate, edits: Int)? = nil) async -> Result<String, SummaryProblem> {
        var prompt = followUp.map { config.prompt.forFollowUp($0) } ?? config.prompt
        var roundPrompt = config.prompt, maxNotes = Int.max
        let chars = snapshot.maxRequestChars, share = config.partShare, guided = Self.guided(snapshot) != nil
        if guided { prompt.partSystem = mac.apple.partSystem; roundPrompt.partSystem = mac.apple.roundSystem; maxNotes = mac.apple.roundPoints }
        let tooLong: SummaryProblem = guided ? .model(.tooLong) : .request(.tooLong)
        guard !Task.isCancelled else { return .failure(.model(.failed)) }
        let note: SummaryNote, plan: SummaryPlan
        do { (note, plan) = try await source.prepare(instructions, prompt: prompt, config: config, maxRequestChars: chars) }
        catch { return .failure(error == .tooLong ? tooLong : .request(error)) }
        guard !Task.isCancelled else { return .failure(.model(.failed)) }
        var parts: [[String]]
        switch plan {
        case .single(let request): return await answer(id, token, request, snapshot, key, part: 1, of: 1, auto: auto)
        case .parts(let all): parts = all
        }
        var notes: [String] = []
        while notes.count < parts.count {
            let at = notes.count, request = partRequest(note, prompt: prompt, part: parts[at], at + 1, of: parts.count)
            switch await answer(id, token, request, snapshot, key, part: at + 1, of: parts.count, points: (mac.apple.notePoints, nil), auto: auto) {
            case .success(let written): notes.append(written)
            case .failure(let problem):
                // A part whose notes the engine cut is read again as its two halves; one line has none.
                guard problem.isCut, !Task.isCancelled, let (first, rest) = halves(parts[at]) else { return .failure(problem) }
                parts.replaceSubrange(at...at, with: [first, rest])
            }
        }
        for round in 0...mac.mergeRounds {
            if let last = try? summaryFinal(note, instructions: instructions, prompt: prompt, answers: notes, maxRequestChars: chars) {
                return await answer(id, token, last, snapshot, key, part: parts.count, of: parts.count, auto: auto)
            }
            guard round < mac.mergeRounds else { break }
            let groups = mergeParts(notes: notes, maxRequestChars: chars, partShare: share, maxNotes: maxNotes)
            let requests = mergeRequests(title: note.title, parts: groups, prompt: roundPrompt, label: mac.labels.notesPart, language: note.language)
            var merged: [String] = []
            for (index, request) in requests.enumerated() {
                switch await answer(id, token, request, snapshot, key, part: index + 1, of: requests.count,
                                    points: (max(1, mac.apple.roundPoints / groups[index].count), groups[index]), auto: auto) {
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
    /// points, a group of them for each of the `points.notes` a round reads, one line a point. An automatic run waits for
    /// nothing: before each request its gate and the typed count are checked and Apple's model must be ready, and a model that
    /// turns off while it writes ends it (R24, R26).
    private func answer(_ id: String, _ token: UUID, _ request: EngineRequest, _ snapshot: EngineSnapshot, _ key: String?,
                        part: Int, of count: Int, points: (most: Int, notes: [String]?)? = nil,
                        auto: (gate: RunGate, edits: Int)? = nil) async -> Result<String, SummaryProblem> {
        while true {
            if let auto {
                guard auto.gate.isOpen, !Task.isCancelled else { return .failure(.model(.failed)) } // the run reads it as stopped
                guard saver.gate.count(id) == auto.edits else { return .failure(.changed) }
                if case .onDevice(let model) = snapshot {
                    switch model.state {
                    case .ready: break
                    case .off: return .failure(.model(.off))
                    case .downloading: return .failure(.model(.downloading))
                    case .unsupportedMac: return .failure(.model(.unsupportedMac))
                    case .call: return .failure(.model(.call))
                    }
                }
            } else if case .onDevice(let model) = snapshot, let problem = await ready(id, token, model) { return .failure(problem) }
            guard !Task.isCancelled else { return .failure(.model(.failed)) } // dropped: a cancelled run saves nothing
            phase(id, token, .writing(part: part, of: count))
            let result: Result<String, SummaryProblem>
            if let points, let model = Self.guided(snapshot) {
                result = await model.notes(system: request.system, user: request.user, maxPoints: points.most, notes: points.notes)
                    .map(noteText).mapError { .model($0) }
            } else {
                result = await ask(request, snapshot, key: key, config: config, limits: engines.limits, send: send)
            }
            if auto == nil, Self.asksAgain(result, snapshot) { continue }
            return result
        }
    }
    /// A clicked run's request is asked again once its model is ready: one that went off or to get ready while it wrote
    /// (ruling 9), or one a call cut, once the call ends (R28).
    private static func asksAgain<T>(_ result: Result<T, SummaryProblem>, _ snapshot: EngineSnapshot) -> Bool {
        guard !Task.isCancelled, case .failure(.model(let failure)) = result else { return false }
        if failure == .call { return true }
        guard failure == .off || failure == .downloading, case .onDevice(let model) = snapshot else { return false }
        return model.state != .ready
    }
    /// R3: Apple's model, which writes a long call's parts and rounds as its guided notes; nil for any other engine.
    private static func guided(_ snapshot: EngineSnapshot) -> (any GuidedNotes)? {
        guard case .onDevice(let model) = snapshot, model.engine == SummaryEngines.apple else { return nil }
        return model as? any GuidedNotes
    }
    /// Ruling 9: while Apple's model is off or getting ready, or On this Mac is getting ready or waits for a call's end (R28,
    /// R30), the run waits, reading its states and its state again when Delia becomes active, with no timer; nil once it is
    /// ready or the run is cancelled, and `unsupportedMac` at once.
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
            case .off, .downloading, .call: phase(id, token, .waiting(state))
            }
        }
        return nil
    }
    private func phase(_ id: String, _ token: UUID, _ phase: RunPhase) {
        guard tokens[id] == token, let run = running[id], run.phase != phase else { return }
        running[id] = (run.job, phase)
    }
}

extension SummaryRunner {
    /// R30's Remove: every run on engine `engine` stops as Cancel stops it, an automatic one included.
    func cancelAll(engine: String) {
        for (id, snapshot) in taken where snapshot.saved.preset == engine { cancel(id) }
    }
}
