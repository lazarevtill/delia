// Spec: docs/specs/summary.md
// The automatic summary's queue on the Mac (R24 to R26): a note saved ready with consent in effect is sorted, then summarised
// and named by `SummaryRunner.writeAuto`, one note at a time, in order. No timer and no poll: the queue moves only on its
// admission events, a note published ready, the call ending (recording R45), a change of Settings, the
// states of the model on this Mac, Apple's or On this Mac's, and Delia becoming active, the last two read only while the first
// note waits for it. A call, Cancel, the Trash,
// the switch, a change that stops runs, Transcribe Again and Quit each win. Quit drops the queue and the pause, which live in
// memory; the notes an engine that sends nothing, Apple's model or On this Mac, still owes are kept in `settings.json`
// (`summaryAutoWaiting`) and wait again at the next launch while such an engine writes by itself.

import AppKit
import DeliaCore
import DeliaStore
import Foundation
import Observation

/// Ruling 13: the launch's order: the queue opens only once the notes' listing and the templates' and the collections' reads
/// have ended, so a note made ready meanwhile waits for them and takes the template they hold.
@MainActor func openAfterLaunchReads(_ auto: SummaryAuto, listing: () async -> Void, reads: [Task<Bool, Never>]) async {
    await listing()
    for read in reads { _ = await read.value }
    auto.open()
}

/// R25 on the Mac: the consent in effect when a note was saved ready: the engine chosen then with its saved address and AI,
/// or none when nothing wrote by itself, and the count of consent changes then (`SummaryEngines.consents`).
struct AutoTicket: Equatable {
    let engine: String?, base: String, model: String, consents: Int
}

/// R24: what holds a waiting note's automatic run back, as its page says.
enum AutoWait: Equatable { case call, queue }

@MainActor @Observable final class SummaryAuto {
    private typealias Entry = (ticket: AutoTicket, sorted: Task<Bool, Never>, tries: Int)
    /// R26: why automatic runs are paused, and who was asked; nil once Settings moved since (`SummaryEngines.moves`).
    var paused: (problem: SummaryProblem, writer: RunWriter)? {
        guard let pause, pause.moves == engines.moves else { return nil }
        return (pause.problem, pause.writer)
    }
    /// The notes waiting for their turn, first first.
    private(set) var waiting: [String] = []
    /// The note being admitted or written.
    var current: String? { active?.id }
    /// R24's Mac line: what holds note `id`, waiting while its engine writes by itself: a call while that engine writes on this
    /// Mac, else a note before it or another note's run; nil for a note not waiting, while the model on this Mac cannot write yet, or
    /// for the first note held by anything else.
    func wait(_ id: String) -> AutoWait? {
        guard let index = waiting.firstIndex(of: id), let entry = entries[id], holds(entry.ticket),
              case .success(let snapshot) = engines.snapshot() else { return nil }
        // shortcut: the model's state is read, not observed, so Apple Intelligence turned off during a call leaves an open page's
        // line until the call ends or the page shows again; observe the state if that ever matters.
        if case .onDevice(let model) = snapshot, model.state != .ready, model.state != .call { return nil }
        if call() && snapshot.onThisMac { return .call }
        return index > 0 || (active.map { $0.id != id } ?? false) ? .queue : nil
    }
    private var pause: (problem: SummaryProblem, writer: RunWriter, moves: Int)?
    /// The listener of the model's states and of Delia becoming active, only while the first note waits for the model.
    @ObservationIgnored private(set) var listening: Task<Void, Never>?
    @ObservationIgnored private var becameActive: NSObjectProtocol?
    /// The tickets taken before a ready save, by note, until the note is published.
    @ObservationIgnored private var tickets: [String: AutoTicket] = [:]
    /// Each waiting note's ticket, its sorting and the runs it has left after a change meanwhile.
    @ObservationIgnored private var entries: [String: Entry] = [:]
    /// The note being admitted or written, its gate, the count of moves when it was admitted, why it was stopped first, whether
    /// a model on this Mac writes it, and whether a stop that takes it off the queue came, also after a call's; observed, as a page's
    /// `wait` reads it.
    private var active: (id: String, gate: RunGate, moves: Int, stop: AutoStop?, owed: Bool, left: Bool)?
    /// Notes the model on this Mac answered busy, admitted only by an admission event after that answer (ruling 7).
    @ObservationIgnored private var busy: Set<String> = []
    @ObservationIgnored private var opened = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var begun = false
    /// R24: the notes a model on this Mac still owes as last kept, so the list is written only when it changes, and the count of
    /// consent changes at Quit; a check launch neither reads nor writes the list.
    @ObservationIgnored private var kept: [String] = []
    @ObservationIgnored private var consentsAtQuit = 0
    private let runner: SummaryRunner, engines: SummaryEngines, templates: NoteTemplates, collections: NoteCollections
    private let store: NoteStore, settings: AppSettings, retries: Int, keeps: Bool
    /// Whether the call is on (`TranscriptionApp.callOn`, recording R45): a recording, or a meeting app's call detection sees.
    private let call: @MainActor () -> Bool

    /// `retries` is `autoRetries`; `keeps` is false for a check launch, which keeps nothing until the UI check's `auto` step
    /// calls `begin()` (ruling 13).
    init(runner: SummaryRunner, engines: SummaryEngines, templates: NoteTemplates, collections: NoteCollections, store: NoteStore,
         settings: AppSettings, call: @escaping @MainActor () -> Bool, retries: Int, keeps: Bool) {
        self.runner = runner; self.engines = engines; self.templates = templates; self.collections = collections; self.store = store
        self.settings = settings; self.call = call; self.retries = retries; self.keeps = keeps
        runner.autoStopped = { [weak self] id, reason in self?.stopped(id, reason) }
        // R24: the notes a model on this Mac owed at the last Quit wait again, first, in their order, a repeated one in its first
        // place, with the consent in effect as Delia starts, so a change of it before they run drops them as it drops any
        // waiting note; with any other consent the list empties. A run skips one gone, not ready or with a summary by its turn.
        guard keeps else { return }
        kept = settings.value.summaryAutoWaiting
        let now = consent(), sorted = Task { true } // sorted at their ready save
        var listed = Set<String>()
        for id in kept where Self.sendsNothing(now.engine) && listed.insert(id).inserted { entries[id] = (now, sorted, retries); waiting.append(id) }
        keepOwed()
    }

    private var keeping: Bool { (keeps || begun) && !closed }

    /// Ruling 6: called before a run saves note `id` ready: the consent in effect now, kept for the note's publication.
    func ticket(_ id: String) {
        guard keeping else { return }
        tickets[id] = consent()
    }
    /// R24: note `note` was published ready, `sorted` its sorting; queued only with a ticket that is the consent in effect now.
    /// Another note becoming ready is an admission event.
    func ready(_ note: StoredNote, sorted: Task<Bool, Never>) {
        let id = note.header.id
        if let ticket = tickets.removeValue(forKey: id), keeping, paused == nil, holds(ticket), entries[id] == nil,
           active?.id != id || active?.stop != nil {
            entries[id] = (ticket, sorted, retries); waiting.append(id)
        }
        event()
    }
    /// A note published not ready: its run stops, as Transcribe Again does, and it is considered again when it becomes ready. Its
    /// ticket stays while it is processing, as when My notes are saved during the transcription, after the hook took it; any
    /// other status forgets it. A stale ticket dies by `consents`, and the next hook replaces it.
    func notReady(_ id: String, status: NoteStatus) {
        if status != .processing { tickets[id] = nil }
        drop(id); stop(id, .notReady); pump()
    }
    /// Note R17: a note gone to the Trash leaves the queue, and its run stops, also while it is being sorted.
    func trashed(_ id: String) {
        tickets[id] = nil
        drop(id); stop(id, .trash); pump()
    }
    /// Ruling 13: the launch's reads of the notes, the templates and the collections have ended.
    func open() { opened = true; pump() }
    /// The UI check's `auto` step: the queue keeps notes from now on, until `stop()`.
    func begin() { begun = true; opened = true; pump() }
    func stop() {
        begun = false
        tickets = [:]; entries = [:]; waiting = []; busy = []
        if let active { stop(active.id, .settings) }
        pump()
    }
    /// Ruling 5: a call starts, a recording or one detection sees (recording R45): a run with an engine on this Mac, being sorted
    /// or written, stops at once and its note waits again, first.
    func callStarts() {
        guard let active, onThisMac(active.id) else { return }
        stop(active.id, .recording)
    }
    func callEnded() { event() }
    /// Ruling 10: Settings moved; a change that stops runs stops the one going on and drops every waiting note whose ticket is
    /// no longer the consent in effect.
    func settingsMoved(stops: Bool) {
        if stops {
            for id in waiting where !(entries[id].map { holds($0.ticket) } ?? false) { drop(id) }
            if let active { stop(active.id, .settings) }
        }
        event()
    }
    /// Quit: admission ends for good and the run going on stops; closing twice is closing once.
    func close() {
        guard !closed else { return }
        closed = true; consentsAtQuit = engines.consents
        if let active { stop(active.id, .quit) }
        entries = [:]; waiting = []; busy = []
        listen(false)
    }

    /// The consent in effect now (ruling 6): the engine chosen with its saved address and AI, or none when it writes nothing
    /// by itself.
    private func consent() -> AutoTicket {
        let chosen = engines.chosen
        return engines.auto(chosen)
            ? AutoTicket(engine: chosen.id, base: chosen.base, model: chosen.model, consents: engines.consents)
            : AutoTicket(engine: nil, base: "", model: "", consents: engines.consents)
    }
    /// R24: the notes a model on this Mac still owes, in their order: the one being admitted or written unless something but a call
    /// stopped it, then the waiting ones; saved only when they change. Quit leaves them as they were, until a change of consent
    /// after it empties them.
    private func keepOwed() {
        guard keeps else { return }
        var owed: [String] = [], listed = Set<String>()
        if closed {
            guard engines.consents != consentsAtQuit else { return }
        } else {
            if let active, active.owed, !active.left { owed.append(active.id); listed.insert(active.id) }
            for id in waiting where Self.sendsNothing(entries[id]?.ticket.engine) && listed.insert(id).inserted { owed.append(id) }
        }
        guard owed != kept else { return }
        kept = owed
        settings.keep { $0.summaryAutoWaiting = owed }
    }
    /// An admission event: a note the model answered busy may be asked again.
    private func event() { busy = []; pump() }
    private func drop(_ id: String) {
        entries[id] = nil; waiting.removeAll { $0 == id }; busy.remove(id)
    }
    /// Note `id`'s run stops for `reason`, while it is sorted or written; a run stopped already keeps its first reason, so only a
    /// run the call stopped first (`.recording`) goes back.
    private func stop(_ id: String, _ reason: AutoStop) {
        guard active?.id == id else { return }
        stopped(id, reason)
        runner.stopAuto(id, reason)
    }
    /// The runner stopped note `id`'s run, as Cancel and the Trash do, or the queue did.
    private func stopped(_ id: String, _ reason: AutoStop) {
        guard active?.id == id else { return }
        if active?.stop == nil { active?.stop = reason }
        if reason != .recording && reason != .quit { active?.left = true }
        active?.gate.close()
        keepOwed() // R24: the stop is taken off the list as it is accepted, not once the run's task ends
    }
    /// Whether `ticket` is the consent in effect now and its engine writes by itself (ruling 6).
    private func holds(_ ticket: AutoTicket) -> Bool {
        let chosen = engines.chosen
        guard let engine = ticket.engine, ticket.consents == engines.consents, engines.auto(chosen) else { return false }
        return engine == chosen.id && ticket.base.unicodeScalars.elementsEqual(chosen.base.unicodeScalars)
            && ticket.model.unicodeScalars.elementsEqual(chosen.model.unicodeScalars)
    }
    /// Whether note `id`'s run writes on this Mac, so a call holds it (ruling 5).
    private func onThisMac(_ id: String) -> Bool {
        (runner.taken[id] ?? (try? engines.snapshot().get()))?.onThisMac == true
    }
    /// Ruling 10: the first note is admitted only while the queue is open, nothing is paused, its ticket holds, no call
    /// is in the way of an engine on this Mac, it is not marked busy and the model on this Mac, when one is the engine, is ready.
    private func pump() {
        defer { keepOwed() }
        while active == nil, opened, !closed, paused == nil, let id = waiting.first {
            guard let entry = entries[id], holds(entry.ticket), case .success(let snapshot) = engines.snapshot() else { drop(id); continue }
            if call() && snapshot.onThisMac { break }
            if busy.contains(id) { listen(true, busy: true); return }
            if case .onDevice(let model) = snapshot {
                switch model.state {
                case .ready: break
                case .unsupportedMac: pauseFor(.model(.unsupportedMac), by: snapshot.writer, moves: engines.moves); continue
                case .off, .downloading, .call: listen(true, busy: false); return
                }
            }
            listen(false)
            admit(id, entry)
            return
        }
        listen(false)
    }
    /// The gated unit of ruling 10: the gate made and the note registered, then its sorting awaited, then every condition
    /// checked again, then its run started with the engine its ticket names.
    private func admit(_ id: String, _ entry: Entry) {
        let gate = RunGate()
        active = (id, gate, engines.moves, nil, Self.sendsNothing(entry.ticket.engine), false)
        waiting.removeFirst(); entries[id] = nil
        Task {
            _ = await entry.sorted.value
            guard gate.isOpen else { return self.ended(id, entry, .stopped, snapshot: nil) }
            guard !self.closed, self.paused == nil, self.holds(entry.ticket), case .success(let snapshot) = self.engines.snapshot() else {
                return self.ended(id, entry, .skipped, snapshot: nil)
            }
            if self.call() && snapshot.onThisMac { self.stopped(id, .recording); return self.ended(id, entry, .stopped, snapshot: nil) }
            let template = self.templates.start(saved: nil, collection: self.collections.of(id)?.template)
            let end = await self.runner.writeAuto(id, template: template, snapshot: snapshot, gate: gate)?.value ?? .skipped
            self.ended(id, entry, end, snapshot: snapshot)
        }
    }
    /// Rulings 7, 8, 10: what an end does to the note and the queue.
    private func ended(_ id: String, _ entry: Entry, _ end: AutoEnd, snapshot: EngineSnapshot?) {
        guard let done = active, done.id == id else { return pump() }
        active = nil
        // Ruling 3: a run stopped for any reason but a call goes nowhere, also when its save then came back changed, and so does
        // one a call stopped first once a later stop took its note off (R24).
        if done.left { return pump() }
        if let stop = done.stop, stop != .recording { return pump() }
        let back = { (first: Bool, tries: Int) in
            guard self.entries[id] == nil, !self.closed else { return }
            self.entries[id] = (entry.ticket, entry.sorted, tries)
            if first { self.waiting.insert(id, at: 0) } else { self.waiting.append(id) }
        }
        switch end {
        case .written, .skipped: break
        case .stopped: if done.stop == .recording { back(true, entry.tries) }
        case .again(.changed):
            if entry.tries > 0 { back(false, entry.tries - 1) } else if let snapshot { runner.failed(id, .changed, by: snapshot.writer) }
        case .again:
            // A model that answered busy, off or getting ready while its state reads ready waits for a later event, never a loop.
            back(true, entry.tries)
            if case .onDevice(let model)? = snapshot, model.state == .ready { busy.insert(id) }
        case .failed(let problem):
            if let snapshot, Self.pauses(problem), done.moves == engines.moves { pauseFor(problem, by: snapshot.writer, moves: done.moves) }
        }
        pump()
    }
    /// R24: an engine on this Mac that sends nothing, Apple's model or On this Mac, whose notes are kept across a quit.
    static func sendsNothing(_ engine: String?) -> Bool { engine == SummaryEngines.apple || engine == SummaryEngines.delia }
    /// Ruling 7: a failure every later run would repeat; On this Mac's program missing or damaged, or failing to start on the
    /// processor too (R26, R28).
    static func pauses(_ problem: SummaryProblem) -> Bool {
        switch problem {
        case .engine(.unauthorized, _), .engine(.notFound, _), .engine(.insecure, _), .keyHost, .noKey, .keychain, .url, .template,
             .model(.instructionsTooLong), .model(.unsupportedMac), .model(.program), .model(.start): true
        default: false
        }
    }
    /// Ruling 7: the queue goes, and nothing runs until Settings moves.
    private func pauseFor(_ problem: SummaryProblem, by writer: RunWriter, moves: Int) {
        pause = (problem, writer, moves)
        entries = [:]; waiting = []; busy = []
        listen(false)
    }
    /// Ruling 7: the states of the model on this Mac, and Delia becoming active, while the first note waits for the model: a state that
    /// can write, or for a `busy` note any value after a reading's first, which is no change, and Delia becoming active are
    /// admission events.
    private func listen(_ on: Bool, busy: Bool = false) {
        guard on else {
            listening?.cancel(); listening = nil
            if let becameActive { NotificationCenter.default.removeObserver(becameActive); self.becameActive = nil }
            return
        }
        guard listening == nil, case .success(.onDevice(let model)) = engines.snapshot() else { return }
        listening = Task { [weak self] in
            var first = true
            for await state in model.states {
                defer { first = false }
                if busy ? first : !(state == .ready || state == .unsupportedMac) { continue }
                guard let self, !Task.isCancelled else { return }
                self.listen(false); self.event(); return
            }
        }
        becameActive = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.listen(false); self.event() }
        }
    }
}
