// Spec: docs/specs/ask.md
// Ask anything on the Mac (R2 to R8): a question across the saved calls or about one call, or the brief before a calendar
// meeting, answered on a click by the engine summaries use, Apple's model on this Mac until the user chooses another. The plan
// names what goes before the click, and the click sends only that: the calls whose blocks fit, across calls those the question
// names first (R7), a call too long alone passed over and counted, one that would fit once summarised named. A question across
// calls asks for its sources, which its answer shows (R8). One question or brief at a time; nothing is saved, and the log keeps
// a duration or a code.

import DeliaCore
import DeliaStore
import Foundation
import Observation

/// What a question is about: the saved calls, one call by its note's id, or the brief of a calendar meeting by its id (R5).
enum AskScope: Hashable {
    case calls, call(String), brief(String)
    var isBrief: Bool { if case .brief = self { true } else { false } }
}

/// Where a question goes: Apple's model on this Mac, On this Mac (`local`), an AI server on this Mac, or a service or server by
/// its name or host.
enum AskTarget: Equatable { case onThisMac, local, thisMacServer, named(String) }

/// Why the plan carries nothing (Rulings 7, 8): the question is too long, no call has anything to say, the call cannot be read
/// now or its summary file cannot, the newest call would fit once summarised, every call offered is too long alone, Apple's
/// model is not ready, or the engine chosen cannot be used; for a brief (R5), its meeting is gone from the calendar, or its
/// question, from the meeting's title, people and agenda, does not fit the engine by itself.
enum AskBlock: Equatable {
    case tooLong, none, unreadable, needsSummary(title: String), callTooLong(title: String), model(TextModelState), engine(SummaryProblem)
    case gone, briefTooLong
}

/// The engine a plan was read for, with no secret in it: Apple's model, or a server by its preset, protocol, address as R7
/// takes it and AI, so a click sends only to the engine the page was read for, also when two are named alike.
struct AskEngine: Equatable {
    let preset: String, engine: EngineProtocol?, base: String, model: String
    init(_ snapshot: EngineSnapshot) {
        switch snapshot {
        case .onDevice(let writer): (preset, engine, base, model) = (writer.engine, nil, "", "")
        case .server(let id, let engine, let base, let model, _, _, _): (preset, self.engine, self.base, self.model) = (id, engine, base, model)
        }
    }
    /// Scalar by scalar, never Swift's `==`, which holds a composed and a decomposed "é" equal where a server sees two names.
    static func == (a: AskEngine, b: AskEngine) -> Bool {
        a.engine == b.engine && [(a.preset, b.preset), (a.base, b.base), (a.model, b.model)].allSatisfy { $0.unicodeScalars.elementsEqual($1.unicodeScalars) }
    }
}

extension AskBlock {
    /// The call's title the block's sentence holds, which is the user's own words.
    var title: String? {
        switch self {
        case .needsSummary(let title), .callTooLong(let title): title
        default: nil
        }
    }
}

/// R3: what a click would send, named before it: the calls by id and title, how many stay out, the request's user text and
/// where it goes, and the engine it was read for; or why nothing can go. R6: `withoutTranscript` when one call goes by its
/// summary alone, as its transcript does not fit with it.
struct AskPlan: Equatable {
    var ids: [String], titles: [String], left: Int, user: String, target: AskTarget, blocked: AskBlock?, engine: AskEngine?
    var withoutTranscript = false
    /// The calls' starts (`startLocal`), beside their titles.
    var starts: [String] = []
    /// R7: across calls, the order the ready calls were ranked in, which a click keeps while they are the same.
    var order: AskOrder? = nil
}

/// R7: the ready calls in the order `question` gave them, ranked from `from`, the ready calls then, with `names`, their
/// collections' names then, on the local day `today`.
struct AskOrder: Equatable {
    let question: String, from: [String], names: [String?], today: String, order: [String]
    /// Whether this order still holds for `question` over `ready` with `names` on `today`: the texts scalar by scalar.
    func holds(_ question: String, _ ready: [String], _ names: [String?], _ today: String) -> Bool {
        func same(_ a: String?, _ b: String?) -> Bool { a.map { a in b.map { a.unicodeScalars.elementsEqual($0.unicodeScalars) } ?? false } ?? (b == nil) }
        return from == ready && today == self.today && self.question.unicodeScalars.elementsEqual(question.unicodeScalars)
            && self.names.count == names.count && zip(self.names, names).allSatisfy { same($0.0, $0.1) }
    }
}

/// An answer, with its rows read once off the main actor, and the titles of the calls it was asked with; R8: their ids and
/// starts, which its sources open and name, and whether it shows a source.
struct AskAnswer {
    let id: UUID
    let question: String?, text: String, rows: [AnswerRow], titles: [String]
    var ids: [String] = [], starts: [String] = [], cites = false
}

/// Why a click asked nothing, or what the question ran into.
enum AskProblem: Equatable {
    case blank, running, changed, unsavedNotes, unsavedPeople, appleTooMuch, callTooLong(title: String), briefTooLong, planning
    case failed(SummaryProblem)
}

extension AskProblem {
    /// The call's title the problem's sentence holds, which is the user's own words.
    var title: String? { if case .callTooLong(let title) = self { title } else { nil } }
}

@MainActor @Observable final class AskRunner {
    /// The question being asked, about one call or across calls; one at a time in the whole app.
    private(set) var asking: AskScope?
    /// Each scope's answer, until its page is left or its next question is asked.
    var answers: [AskScope: AskAnswer] = [:]
    /// Each scope's problem, until its page is left or its next question is asked.
    var problems: [AskScope: AskProblem] = [:]
    /// The plan each page shows; none while it is read, so a click never sends a plan the page did not show.
    var plans: [AskScope: AskPlan] = [:]
    /// Who each scope's last question asked, so its problem names them whatever Settings chose since.
    private(set) var writers: [AskScope: RunWriter] = [:]
    /// Reads one call as a question takes it, off the main actor; a test holds it.
    @ObservationIgnored var readCall: @Sendable (String) async -> AskCall?
    /// Reads the people of one call's meeting file, off the main actor, which a brief's calls share with its meeting (R5).
    @ObservationIgnored var readPeople: @Sendable (String) async -> [String]
    /// The calendar's last read, which a brief's meeting comes from (R5); none until the app wires the calendar.
    @ObservationIgnored var meetings: @MainActor () -> [CalendarEvent] = { [] }
    /// The question's task, which Cancel cancels and a test awaits.
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var token: UUID?
    /// R7: what ranking read of each ready call, with the call's version then (`version`), kept between plans within
    /// `rankCacheBytes`, so a later plan reads to rank only the calls that changed or did not fit; the window's close lets it go.
    @ObservationIgnored private var rankTexts: [String: (version: [Int], text: AskRanking.Text)] = [:]
    /// Counts each time the window's close lets the kept texts go, so a plan that read before it keeps nothing.
    @ObservationIgnored private var rankReleases = 0
    let config: AskConfig
    private let engines: SummaryEngines, library: NotesLibrary, saver: NoteSaver, people: NotePeople, collections: NoteCollections
    private let summaries: SummaryRunner
    /// Where a question's duration or code goes: the app's log, or a test's record.
    @ObservationIgnored var log: @MainActor (String) -> Void

    init(engines: SummaryEngines, library: NotesLibrary, store: NoteStore, saver: NoteSaver, people: NotePeople, collections: NoteCollections,
         summaries: SummaryRunner, config: AskConfig, limits: MeetingLimits,
         log: @escaping @MainActor (String) -> Void = { appLog.info("\($0, privacy: .public)") }) {
        self.engines = engines; self.library = library; self.saver = saver; self.people = people; self.collections = collections
        self.summaries = summaries
        self.config = config; self.log = log
        readCall = { id in await Task.detached { store.readAskCall(id, limits: limits) }.value }
        readPeople = { id in
            await Task.detached { if case .file(let file) = store.readMeeting(id, limits: limits) { file.attendees } else { [] } }.value
        }
    }

    /// R2, R3, R6: what a click on Ask would send for `question` as typed; a blank one is planned with `?` in its place, so
    /// the page names the calls before anything is typed.
    func plan(_ scope: AskScope, question: String) async -> AskPlan { await read(scope, question).plan }

    /// R3 to R6: `question` sent to the engine chosen, with exactly the calls `named` holds, after My notes and the people of
    /// one call are saved; a brief's question is its meeting's, never typed. Otherwise nothing is sent and the page says why.
    func send(_ scope: AskScope, question: String, named: AskPlan) async {
        guard scope.isBrief || !whiteSpaceTrimmed(question).isEmpty else { problems[scope] = .blank; return }
        guard asking == nil else { problems[scope] = .running; return }
        let mine = UUID()
        token = mine; asking = scope; problems[scope] = nil
        // The last answer is the user's only copy. Keep it with its question until a new answer succeeds.
        if scope.isBrief { answers[scope] = nil }
        let work = Task { await self.run(scope, question, named, mine) }
        task = work
        await work.value
    }

    /// The question stops at once; what it answers afterwards is dropped, and nothing shows as a failure.
    func cancel() {
        task?.cancel()
        task = nil; token = nil; asking = nil
    }

    /// The page of `scope` is left: its question ends as Cancel ends it, so no other page waits on a Cancel it cannot see, and
    /// its plan, its answer and its problem go, so a row opened again starts clean. What ranking kept of the calls (R7) stays
    /// until the window closes (`leaveAll`), so Home shown again ranks without reading them.
    func leave(_ scope: AskScope) {
        if asking == scope { cancel() }
        answers[scope] = nil; plans[scope] = nil; problems[scope] = nil
    }
    /// The window closed: every page is left, and what ranking kept goes too.
    func leaveAll() {
        if asking != nil { cancel() }
        answers = [:]; plans = [:]; problems = [:]; rankTexts = [:]; rankReleases += 1
    }

    private func run(_ scope: AskScope, _ question: String, _ named: AskPlan, _ mine: UUID) async {
        defer { if token == mine { token = nil; asking = nil; task = nil } }
        if case .call(let id) = scope {
            await saver.flush()
            let notesSaved = !saver.failed.contains(id), peopleSaved = await people.settle(id)
            guard token == mine else { return }
            guard notesSaved else { problems[scope] = .unsavedNotes; return }
            guard peopleSaved else { problems[scope] = .unsavedPeople; return }
        }
        let (fresh, snapshot) = await read(scope, question, reuse: named)
        guard token == mine else { return }
        // What the line named: the calls, where they go, the engine, and for one call whether its transcript goes.
        guard let snapshot, fresh.blocked == nil, !fresh.ids.isEmpty, fresh.ids == named.ids, fresh.target == named.target,
              fresh.engine == named.engine, fresh.withoutTranscript == named.withoutTranscript else {
            plans[scope] = fresh
            // A model not ready, and a meeting gone, say so on the plan's line.
            switch fresh.blocked { case .model?, .gone?: break; default: problems[scope] = .changed }
            return
        }
        writers[scope] = snapshot.writer
        let key: String?
        switch await engines.key(for: snapshot) {
        case .success(let found): key = found
        case .failure(let problem):
            guard token == mine else { return }
            failed(scope, problem, snapshot, titles: fresh.titles); return
        }
        let began = ContinuousClock.now
        // R8: a question across calls asks for its sources; one about one call, or a brief, goes with `system`.
        let system = scope == .calls ? config.sourcesSystem : config.system
        let result = await ask(EngineRequest(system: system, user: fresh.user), snapshot, key: key, config: engines.config,
                               limits: engines.limits, send: engines.send)
        guard token == mine, !Task.isCancelled else { return }
        switch result {
        case .failure(let problem): failed(scope, problem, snapshot, titles: fresh.titles)
        case .success(let text):
            // R8: across calls, each mark of a call it was asked with is a source.
            let sources = scope == .calls ? fresh.ids.count : nil
            let (rows, cites) = await Task.detached {
                let blocks = summaryBlocks(text, sources: sources)
                return (answerRows(blocks), sources != nil && askCites(blocks))
            }.value
            guard token == mine else { return }
            answers[scope] = AskAnswer(id: mine, question: scope.isBrief ? nil : whiteSpaceTrimmed(question), text: text, rows: rows,
                                       titles: fresh.titles, ids: fresh.ids, starts: fresh.starts, cites: cites)
            let took = ContinuousClock.now - began
            log("ask-ms \(took.components.seconds * 1000 + took.components.attoseconds / 1_000_000_000_000_000)")
        }
    }

    /// Ruling 7: Apple's model refusing for size, before it wrote or after part of it, is the scope's size refusal, with no
    /// partial answer; anything else is said in the summary's words, Apple's states in Ask's own.
    private func failed(_ scope: AskScope, _ problem: SummaryProblem, _ snapshot: EngineSnapshot, titles: [String]) {
        log("ask-failed " + problem.code)
        let apple = if case .onDevice(let model) = snapshot { model.engine == SummaryEngines.apple } else { false }
        switch problem {
        case .model(.tooLong) where apple, .model(.cut) where apple:
            problems[scope] = switch scope {
            case .call: .callTooLong(title: titles.first ?? "")
            case .brief: .briefTooLong
            case .calls: .appleTooMuch
            }
        default: problems[scope] = .failed(problem)
        }
    }

    /// The plan and the engine it was read for: the engine's snapshot and size (Ruling 6), then the calls newest first, or across
    /// calls in the order the question gives them (R7), each read off the main actor when it is offered, until the list stops or
    /// the read's task is cancelled (Ruling 12). A click passes the plan it `reuse`s, whose order it keeps while it can (R7).
    private func read(_ scope: AskScope, _ question: String, reuse: AskPlan? = nil) async -> (plan: AskPlan, snapshot: EngineSnapshot?) {
        let snapshot: EngineSnapshot
        switch engines.snapshot() {
        case .success(let taken): snapshot = taken
        case .failure(let problem):
            let chosen = engines.chosen
            let target: AskTarget = chosen.id == SummaryEngines.delia ? .local : chosen.onDevice ? .onThisMac
                : chosen.onThisMac ? .thisMacServer : .named(engineTarget(chosen))
            return (AskPlan(ids: [], titles: [], left: 0, user: "", target: target, blocked: .engine(problem), engine: nil), nil)
        }
        let target = Self.target(snapshot), engine = AskEngine(snapshot)
        func blocked(_ block: AskBlock, left: Int = 0) -> (AskPlan, EngineSnapshot?) {
            (AskPlan(ids: [], titles: [], left: left, user: "", target: target, blocked: block, engine: engine), snapshot)
        }
        if case .onDevice(let model) = snapshot, model.state != .ready { return blocked(.model(model.state)) }
        let maxChars = Int(Double(snapshot.maxRequestChars) * config.share)
        var building: AskBuilding, typed = ""
        /// R5: whether a call's meeting file shares a person with the brief's meeting; nil for a question.
        var shares: (@Sendable (String) async -> Bool)?
        if case .brief(let event) = scope {
            // R5: the meeting as last read; its question, in Delia's language, is made, not typed, so only the engine's size bounds it.
            guard let meeting = meetings().first(where: { $0.id.unicodeScalars.elementsEqual(event.unicodeScalars) }) else { return blocked(.gone) }
            let labels = BriefLabels(brief: S.briefQuestion(), meeting: S.briefMeeting(), people: config.labels.people, agenda: config.labels.agenda)
            let question = briefQuestion(labels: labels, title: meeting.title, people: meeting.attendees, agenda: meeting.agenda)
            guard let made = AskBuilding(labels: config.labels, question: question, maxChars: maxChars) else { return blocked(.briefTooLong) }
            // A meeting with no people shares none with any call: no meeting file is read to say so.
            guard !meeting.attendees.isEmpty else { return blocked(.none) }
            building = made
            let people = meeting.attendees, readPeople = readPeople
            shares = { sharesPeople(meeting: people, call: await readPeople($0)) }
        } else {
            typed = whiteSpaceTrimmed(question).isEmpty ? "?" : question
            guard typed.unicodeScalars.count <= config.maxQuestionChars,
                  let made = AskBuilding(labels: config.labels, question: typed, maxChars: maxChars) else { return blocked(.tooLong) }
            building = made
            if case .call(let id) = scope {
                // R6: that call alone, its transcript after its summary when they fit.
                guard let call = await readCall(id) else { return blocked(.unreadable) }
                guard call.hasSomething else { return blocked(.none) }
                guard let asked = askOne(labels: config.labels, question: typed, call: call, maxChars: maxChars), asked.taken == 1
                else { return blocked(.callTooLong(title: call.title)) }
                return (AskPlan(ids: [id], titles: [call.title], left: 0, user: asked.user, target: target, blocked: nil, engine: engine,
                                withoutTranscript: asked.withoutTranscript), snapshot)
            }
        }
        let ready = library.callIDs
        var order: AskOrder?
        if scope == .calls {
            // R7: a click keeps the order its line was ranked in while the ready calls, their collections, the day, the question and
            // the engine are the same.
            let names = ready.map { collections.of($0)?.name }, today = localDay(.now)
            if let kept = reuse?.order, reuse?.engine == engine, kept.holds(typed, ready, names, today) {
                order = kept
            } else {
                order = AskOrder(question: typed, from: ready, names: names, today: today, order: await ranked(typed, ready, names: names, today: today))
            }
        }
        let ids = order?.order ?? ready
        var carried: [String] = [], titles: [String] = [], starts: [String] = [], passed = 0, unread = 0, firstPassed: String?
        var stopped: (at: Int, title: String)?
        for (index, id) in ids.enumerated() {
            guard !Task.isCancelled else { break }
            if let shares, await !shares(id) { continue } // R5: a call with none of the meeting's people is no earlier call
            // One that cannot be read now, or whose summary file cannot, is left out and counted.
            guard let call = await readCall(id) else { unread += 1; continue }
            guard call.hasSomething else { continue }
            // Ruling 7: a call nothing could make fit, by its summary or without its transcript, is passed over and counted.
            guard building.fitsAlone(call, withoutTranscript: true) else { passed += 1; firstPassed = firstPassed ?? call.title; continue }
            guard building.offer(call) == .carried else { stopped = (index, call.title); break }
            carried.append(id); titles.append(call.title); starts.append(call.start)
        }
        var after = stopped.map { ids.count - $0.at } ?? 0
        if let shares, let stopped {
            // R5: from the call that stopped the list on, only the calls with the meeting's people stay out.
            after = 1
            for id in ids[(stopped.at + 1)...] where !Task.isCancelled { if await shares(id) { after += 1 } }
        }
        let left = passed + unread + after
        guard !carried.isEmpty else {
            // Nothing carried: the call that stopped the list would fit once summarised, as it fits alone without its transcript.
            if let stopped { return blocked(.needsSummary(title: stopped.title), left: left) }
            return blocked(firstPassed.map { .callTooLong(title: $0) } ?? (unread > 0 ? .unreadable : .none), left: left)
        }
        return (AskPlan(ids: carried, titles: titles, left: left, user: building.finish(left: left).user, target: target, blocked: nil,
                        engine: engine, starts: starts, order: order), snapshot)
    }

    /// R7: the ready calls `ids`, newest first, in the order `question` gives them, with each call's collection as last read; a
    /// question with no word and no day keeps them newest first and reads none, as their order could not change. What ranking
    /// kept of a call counts while the call's version is the same; then it is kept again, with what this plan read that fits.
    private func ranked(_ question: String, _ ids: [String], names: [String?], today: String) async -> [String] {
        let ranking = AskRanking(question: question, dates: config.dates, today: today)
        guard ranking.ranks else { return ids }
        // Taken before any read: a change saved meanwhile counts after its save, so a text read then is kept under the version
        // before it and read again at the next plan.
        let versions = ids.map { version($0) }
        let known = zip(ids, versions).map { id, version in rankTexts[id].flatMap { $0.version == version ? $0.text : nil } }
        let room = config.rankCacheBytes - known.reduce(0) { $0 + ($1?.bytes ?? 0) }, releases = rankReleases
        let (order, read) = await Self.rank(ids, names: names, known: known, room: room, ranking: ranking, read: readCall)
        guard releases == rankReleases else { return order } // the window closed while it read: nothing is kept
        var kept: [String: (version: [Int], text: AskRanking.Text)] = [:]
        for (index, id) in ids.enumerated() { if let text = read[id] ?? known[index] { kept[id] = (versions[index], text) } }
        rankTexts = kept
        return order
    }
    /// R7: a call's version: its note's changes published, its summary's saves and its people's.
    private func version(_ id: String) -> [Int] { [library.versions[id] ?? 0, summaries.saved[id] ?? 0, people.saved[id] ?? 0] }
    /// R7: each call ranked by what was `known` of it, or else read off the main actor, ranked and let go unless it fits `room`,
    /// what the texts known leave of the budget, newest first; one that cannot be read now goes last, newest first. A cancelled
    /// read stops between calls, and its partial order is dropped with its plan (`aNewKeystrokeStopsTheReadBetweenCalls`); what
    /// it read and kept stays kept.
    @concurrent private nonisolated static func rank(_ ids: [String], names: [String?], known: [AskRanking.Text?], room: Int,
                                                    ranking: AskRanking, read: @escaping @Sendable (String) async -> AskCall?)
        async -> (order: [String], read: [String: AskRanking.Text]) {
        var ranking = ranking, ranked: [String] = [], unread: [String] = [], kept: [String: AskRanking.Text] = [:], room = room
        for (index, id) in ids.enumerated() {
            guard !Task.isCancelled else { break }
            let text: AskRanking.Text
            if let known = known[index] { text = known } else if let call = await read(id) {
                text = AskRanking.Text(call)
                if text.bytes <= room { kept[id] = text; room -= text.bytes }
            } else { unread.append(id); continue }
            ranking.add(text, collection: names[index]); ranked.append(id)
        }
        return (ranking.order().map { ranked[$0] } + unread, kept)
    }

    /// Where a request to `snapshot` goes, as the page names it.
    static func target(_ snapshot: EngineSnapshot) -> AskTarget {
        switch snapshot {
        case .onDevice(let model): model.engine == SummaryEngines.delia ? .local : .onThisMac
        case .server(let id, _, _, _, let host, let needsKey, _): !needsKey && isLoopbackHost(host) ? .thisMacServer : .named(needsKey ? engineName(id) : host)
        }
    }
}

extension NotesLibrary {
    /// R2: the ready calls, newest first: the ready notes that are no draft.
    var calls: [ListedNote] { rows.filter { $0.header.status == .ready && !$0.header.isDraft } }
    var callIDs: [String] { calls.map(\.id) }
}

/// Ruling 8: Apple's model not ready, or refusing a request's language, in Ask's own words, with its one button; a brief's row
/// names its own Send (`brief`).
private func appleWords(_ failure: TextModelFailure, brief: Bool) -> (text: String, fix: SummaryFix?)? {
    switch failure {
    case .off: (brief ? S.briefAppleOffMac() : S.askAppleOffMac(), .appleSettings)
    case .downloading: (brief ? S.briefAppleDownloadingMac() : S.askAppleDownloadingMac(), nil)
    case .unsupportedMac: (S.askAppleUnsupportedMac(), .settings)
    case .unsupportedLanguage: (S.askAppleLanguageMac(), .settings)
    default: nil
    }
}

/// A problem's one sentence and its one button; `writer` is who the question asked, and `brief` a brief's row, which has Send
/// and no field (ask R5).
func askWords(_ problem: AskProblem, writer: RunWriter, brief: Bool = false) -> (text: String, fix: SummaryFix?) {
    switch problem {
    case .blank: (S.askErrorBlank(), nil)
    case .planning: (S.askPlanningMac(), nil)
    case .running: (brief ? S.briefErrorRunningMac() : S.askErrorRunningMac(), nil)
    case .changed: (brief ? S.briefErrorChangedMac() : S.askErrorChangedContent(), nil)
    case .unsavedNotes: (S.askUnsavedNotesMac(), nil)
    case .unsavedPeople: (S.peopleUnsavedMac(), nil)
    case .appleTooMuch: (S.askAppleTooMuchMac(), .settings)
    case .callTooLong(let title): (S.askTooLongMac(title, engineName(writer.engine)), .settings)
    case .briefTooLong: (S.briefTooLongMac(engineName(writer.engine)), .settings)
    case .failed(let problem):
        if case .model(.call) = problem { (brief ? S.briefLocalCallMac() : S.askLocalCallMac(), nil) } // On this Mac during a call
        else if writer.engine == SummaryEngines.apple, case .model(let failure) = problem, let words = appleWords(failure, brief: brief) { words }
        else { problem.words(writer.engine, onThisMac: writer.onThisMac) }
    }
}

/// Why a plan carries nothing, in one sentence with its one button; `engine` is the one chosen.
func askBlockWords(_ block: AskBlock, scope: AskScope, engine: EngineView) -> (text: String, fix: SummaryFix?) {
    let name = engineName(engine.id), brief = scope.isBrief
    switch block {
    case .tooLong: return (S.askErrorTooLongMac(), nil)
    case .none: return (brief ? S.briefNone() : scope == .calls ? S.askNone() : S.askCallNoneMac(), nil)
    case .unreadable:
        if case .call = scope { return (S.askCallUnreadableMac(), nil) }
        return (brief ? S.briefUnreadableMac() : S.askUnreadableMac(), nil)
    case .needsSummary(let title): return (brief ? S.briefNeedsSummaryMac(title) : S.askNeedsSummaryMac(title), nil)
    case .callTooLong(let title): return (S.askTooLongMac(title, name), .settings)
    case .model(.off): return (brief ? S.briefAppleOffMac() : S.askAppleOffMac(), .appleSettings)
    case .model(.downloading): return (brief ? S.briefAppleDownloadingMac() : S.askAppleDownloadingMac(), nil)
    case .model(.call): return (brief ? S.briefLocalCallMac() : S.askLocalCallMac(), nil)
    case .model: return (S.askAppleUnsupportedMac(), .settings)
    case .engine(let problem): return problem.words(engine.id, onThisMac: engine.onThisMac)
    case .gone: return (S.briefErrorGone(), nil)
    case .briefTooLong: return (S.briefTooLongMac(name), .settings)
    }
}

/// R7: the local day of `date` in `zone`, `YYYY-MM-DD`, as a note's start writes it.
func localDay(_ date: Date, zone: TimeZone = .current) -> String {
    let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
    formatter.timeZone = zone
    return formatter.string(from: date)
}

/// R3, R7: the calls a plan names, each by its title and start as the note shows it, one to a line, in the request's order.
func askNames(_ plan: AskPlan) -> String {
    zip(plan.titles, plan.starts).map { $0 + " (" + startShown($1) + ")" }.joined(separator: "\n")
}

/// R8: a source's name for VoiceOver: its number, its call's title and start, and the time it opens at when it has one.
func askSourceName(_ source: AskSource, title: String, start: String) -> String {
    let number = String(source.call), shown = startShown(start)
    return source.time.map { S.askSourceTime(number, title, shown, $0) } ?? S.askSource(number, title, shown)
}

/// R8: a source opens its call on the Notes page, and with a time shows its line in the transcript, as a summary's time does.
/// The line is also the place the call's transcript keeps, so the transcript opens there whether it appears before or after
/// this runs, also for the call last viewed, whose old place its opening would otherwise restore.
@MainActor func openSource(_ id: String, at ms: Int64?, runtime: AppRuntime) async {
    await runtime.library.select(id)
    guard let ms, let note = runtime.library.selected, note.header.id == id else { return }
    let lines = shownLines(note, runtime: runtime)
    guard let line = lineForTime(ms, shown: lines) else { return }
    runtime.viewport.keep(id, at: line)
    showLine(line, of: id, shown: lines, runtime: runtime)
}
