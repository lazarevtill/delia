// An hour-long call on Apple's on-device model (docs/specs/summary.md R3, docs/platforms/mac.md, Apple's on-device model):
// opt-in with DELIA_MODEL_TESTS=1, as it generates text on this Mac for minutes. It touches no audio and sends no input.
import DeliaCore
import DeliaStore
import Foundation
import FoundationModels
import Synchronization
import Testing

/// Apple's model, with each request it was asked counted and printed: its kind, its characters, the tokens of its
/// instructions and prompt (a schema included), and its answer's characters and tokens with the sum of the three, or its
/// failure with what was written before it, then that text, which is synthetic.
private final class Counted: GuidedNotes {
    let model: any GuidedNotes
    var engine: String { model.engine }
    let operations: AppleTextModel.Operations
    /// The answer or the notes so far of the request being written, and the notes as the model wrote them, raw.
    let text: Shared<String>, points: Shared<AppleTextModel.Notes>, raw: Shared<String>
    /// The error the request being written ended with, if any.
    let failure: Shared<String>
    let asked = Mutex<[String]>([])
    /// The most tokens a request held: its instructions, its prompt and its answer.
    let worst = Mutex(0)
    let partSystem: String, timeChoices: Int
    init(_ model: any GuidedNotes, operations: AppleTextModel.Operations, text: Shared<String>, points: Shared<AppleTextModel.Notes>, raw: Shared<String>,
         failure: Shared<String>, partSystem: String, timeChoices: Int) {
        self.model = model; self.operations = operations; self.text = text; self.points = points; self.raw = raw; self.failure = failure
        self.partSystem = partSystem
        self.timeChoices = timeChoices
    }
    var state: TextModelState { model.state }
    var states: AsyncStream<TextModelState> { model.states }
    var maxRequestChars: Int { model.maxRequestChars }
    func answer(system: String, user: String) async -> Result<String, TextModelFailure> {
        text.value = ""
        return await counted(system, user, maxPoints: nil, notes: nil, { await self.model.answer(system: system, user: user) }) { (self.text.value, self.text.value) }
    }
    func notes(system: String, user: String, maxPoints: Int, notes: [String]?) async -> Result<[NotePoint], TextModelFailure> {
        points.value = AppleTextModel.Notes(points: [], began: false)
        raw.value = ""
        return await counted(system, user, maxPoints: maxPoints, notes: notes, {
            await self.model.notes(system: system, user: user, maxPoints: maxPoints, notes: notes)
        }) { (noteText(self.points.value.points), self.raw.value) } // counted as the model wrote it, groups and a part point included
    }
    /// One request, printed: `written` gives what was written, as the notes read and as the model wrote it.
    private func counted<Output>(_ system: String, _ user: String, maxPoints: Int?, notes: [String]?, _ run: () async -> Result<Output, TextModelFailure>,
                                 written: () -> (text: String, raw: String)) async -> Result<Output, TextModelFailure> {
        let number = asked.withLock { $0.append(user); return $0.count }
        let kind = system == partSystem ? "part" : user.contains("part by part") ? "final" : "merge"
        let schema = maxPoints.flatMap { try? AppleTextModel.schema(user: user, maxPoints: $0, notes: notes, timeChoices: timeChoices) }
        let counts = await operations.count(system, user, schema)
        failure.value = ""
        let begun = ContinuousClock.now
        let result = await run()
        let seconds = (ContinuousClock.now - begun).components.seconds, (text, raw) = written()
        let tokens = await operations.count("", raw, nil).prompt
        let prompt = counts.prompt.map { $0 + (counts.schema ?? 0) } // the schema goes into the prompt
        let sum = (counts.instructions ?? 0) + (prompt ?? 0) + (tokens ?? 0)
        worst.withLock { $0 = max($0, sum) }
        let outcome = switch result {
        case .success: "answer"
        case .failure(let failure): "failed \(failure.rawValue) (\(self.failure.value)) after"
        }
        print("apple-long-call request \(number) \(kind) chars \(user.unicodeScalars.count) instructions \(counts.instructions ?? -1) "
              + "prompt \(prompt ?? -1) \(outcome) chars \(text.unicodeScalars.count) tokens \(tokens ?? -1) sum \(sum) seconds \(seconds)")
        print("apple-long-call text \(number) <<<\n\(text)\n>>>")
        return result
    }
}

/// The model's guided notes as it writes them, each step's notes kept in `notes` and its raw output in `raw`, and the error
/// it ends with in `failure`.
private struct RawRecorded: AsyncSequence {
    let stream: LanguageModelSession.ResponseStream<GeneratedContent>, notes: Shared<AppleTextModel.Notes>, raw: Shared<String>, failure: Shared<String>
    struct AsyncIterator: AsyncIteratorProtocol {
        var stream: LanguageModelSession.ResponseStream<GeneratedContent>.AsyncIterator
        let notes: Shared<AppleTextModel.Notes>, raw: Shared<String>, failure: Shared<String>
        mutating func next() async throws -> AppleTextModel.Notes? {
            do {
                guard let snapshot = try await stream.next() else { return nil }
                raw.value = snapshot.rawContent.jsonString
                notes.value = AppleTextModel.notes(snapshot.rawContent)
                return notes.value
            } catch {
                failure.value = String(reflecting: error)
                throw error
            }
        }
    }
    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(stream: stream.makeAsyncIterator(), notes: notes, raw: raw, failure: failure) }
}

/// What the model writes, each step so far also kept in `written`, and the error it ends with in `failure`.
private struct Recorded<Element: Sendable>: AsyncSequence {
    let answer: any AsyncSequence<Element, any Error>, written: Shared<Element>, failure: Shared<String>
    struct AsyncIterator: AsyncIteratorProtocol {
        var answer: any AsyncIteratorProtocol<Element, any Error>
        let written: Shared<Element>, failure: Shared<String>
        mutating func next() async throws -> Element? {
            do {
                let step = try await answer.next()
                if let step { written.value = step }
                return step
            } catch {
                failure.value = String(reflecting: error)
                throw error
            }
        }
    }
    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(answer: answer.makeAsyncIterator(), written: written, failure: failure) }
}

/// A model whose notes write `raw`, as a round's model might before the cap, for the counted payload's regression.
private struct Writes: GuidedNotes {
    let raw: String, recorded: Shared<String>, notes: Shared<AppleTextModel.Notes>
    var engine: String { SummaryEngines.apple }
    var state: TextModelState { .ready }
    var states: AsyncStream<TextModelState> { AsyncStream { $0.finish() } }
    var maxRequestChars: Int { 5000 }
    func answer(system: String, user: String) async -> Result<String, TextModelFailure> { .success("Summary.") }
    func notes(system: String, user: String, maxPoints: Int, notes: [String]?) async -> Result<[NotePoint], TextModelFailure> {
        recorded.value = raw
        self.notes.value = AppleTextModel.notes((try? GeneratedContent(json: raw)) ?? GeneratedContent(kind: .null))
        return .failure(.cut)
    }
}

// spec: summary R3: the hour-long tests count a round's answer as the model wrote it, its groups and a point not yet whole
// included, never the points rebuilt as one list
@Test func theLongCallCountsTheNotesAsTheModelWroteThem() async throws {
    let raw = #"{"note1":[{"time":"0:05","point":"Ship."}],"note2":[{"time":"1:00","point":"Anna te"#
    let counted = Shared<[String]>([]), recorded = Shared(""), notes = Shared(AppleTextModel.Notes(points: [], began: false))
    let operations = AppleTextModel.Operations(
        availability: { .available }, availabilities: { AsyncStream { $0.finish() } }, contextSize: { 4096 }, languages: { ["en"] },
        count: { _, user, _ in counted.value.append(user); return (1, 1, nil) },
        write: { _, _ in AsyncThrowingStream { $0.finish() } }, notes: { _, _, _, _ in AsyncThrowingStream { $0.finish() } })
    let model = Counted(Writes(raw: raw, recorded: recorded, notes: notes), operations: operations, text: Shared(""), points: notes, raw: recorded,
                        failure: Shared(""), partSystem: "P", timeChoices: 40)
    _ = await model.notes(system: "R", user: "Title: Sync", maxPoints: 1, notes: ["- Ship. (0:05)", "- Anna tests. (1:00)"])
    #expect(counted.value == ["Title: Sync", raw])
}

private let people = ["Anna", "Sam", "Priya", "Leo"]

/// A realistic synthetic hour of a product team's call, about 54,000 characters: eight topics in turn, each with its own
/// facts said in varied words, with small talk and fillers between, by four people, no line said twice.
private func realisticHour() -> [(speaker: Int, text: String)] {
    let topics: [(name: String, facts: [String])] = [
        ("the spring launch", ["the launch moves to April 14 because the app review took nine days", "the press kit is about 80 percent done",
                               "Marta wants the demo video by April 2", "we still need two beta testers from the Lisbon office",
                               "the landing page copy is approved except the pricing paragraph", "the launch email goes to 42,000 subscribers",
                               "legal signed off on the terms on Tuesday", "the App Store screenshots need the new dark mode"]),
        ("pricing", ["the team plan stays at 12 euros a seat", "annual billing gets a 15 percent discount",
                     "three customers asked for a nonprofit price", "the free tier keeps five projects",
                     "the old Pro plan is retired on June 30", "churn went from 4.1 to 3.6 percent after the last change",
                     "finance wants the new prices in the system by May 1", "students get the team plan at half price"]),
        ("the onboarding flow", ["only 38 percent finish the second step of onboarding", "the import from spreadsheets confuses people",
                                 "Leo's prototype cuts onboarding from seven screens to four", "the welcome video is watched by 11 percent",
                                 "support gets about 30 tickets a week about invitations", "the checklist test starts next Monday",
                                 "we drop the mandatory team name field", "the tooltip library adds 200 kilobytes to the bundle"]),
        ("the support backlog", ["the backlog is at 312 open tickets", "the median first reply is 19 hours",
                                 "two people from sales help on Thursdays", "the refund requests doubled since the outage",
                                 "the help center search returns nothing for invoice", "Priya rewrites the ten most viewed articles",
                                 "a weekend rota starts in May", "the chat widget goes away on the free tier"]),
        ("hiring", ["the data engineer role has 64 applicants", "the final interview for the designer is on Wednesday",
                    "the budget allows one more backend hire this year", "the recruiter fee is 18 percent of the first salary",
                    "Sam runs the take-home review", "the offer for the support lead was accepted",
                    "we need a second interviewer who speaks Spanish", "the job post for the mobile role goes live Friday"]),
        ("the conference", ["the booth in Berlin costs 9,500 euros", "we have four passes and five people who want to go",
                            "the talk was accepted for the second day at 11", "the banners must be printed by May 20",
                            "the hotel block is held until the end of the month", "we bring the new tablet demo",
                            "Anna rehearses the talk with the team on May 28", "the giveaway is stickers and notebooks only"]),
        ("the mobile crash", ["the crash hits Android 15 on Samsung phones", "it affects about 2 percent of daily users",
                              "the fix is in review and ships in build 4.8.2", "the crash comes from the photo picker",
                              "the store rating dropped from 4.6 to 4.3", "we reply to every one-star review this week",
                              "QA adds three Samsung models to the test lab", "the hotfix needs a sign-off from Leo"]),
        ("the budget", ["next quarter's budget is 420,000 euros", "cloud costs grew 22 percent with the new region",
                        "the analytics tool contract renews in August", "we cut the second monitoring service",
                        "travel stays at last year's level", "the CFO wants a forecast by the 15th",
                        "the design tool seats go from 14 to 10", "a reserve of 30,000 is kept for the launch"]),
    ]
    let leads = ["So", "Okay, so", "Just to confirm,", "From what I saw,", "Um, I think", "Yeah, and", "Right,", "Honestly,",
                 "If I remember correctly,", "Quick update:", "For the record,", "As far as I know,"]
    let tails = [".", ", right?", ", so let's keep an eye on it.", ", which is good news.", ", which worries me a bit.", ". I'll write it down.",
                 ", at least last time I looked.", ". Any objections?", ", and I'd like a decision today.", ". Let's revisit it next week."]
    let smallTalk = ["Sorry, can you hear me? My connection keeps dropping.", "Hang on, my dog is barking at the mail carrier.",
                     "Did anyone see the game last night?", "I'm on my phone today, so I might be slow on the chat.",
                     "Coffee machine is broken again on the third floor, by the way.", "Can someone share the screen? I lost the doc.",
                     "Sorry, I was on mute.", "It's raining so hard here I can barely hear myself.", "Give me one second, someone's at the door.",
                     "Is it just me or is the video lagging?", "We should do this call earlier next time, I'm starving.",
                     "Happy birthday to Leo, by the way!", "Okay, I'm back, what did I miss?", "Let me close some tabs, my laptop is dying."]
    var seed: UInt64 = 2026
    func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
    var lines: [(speaker: Int, text: String)] = [], said = Set<String>(), chars = 0, talk = 0
    func say(_ speaker: Int, _ text: String) { guard said.insert(text).inserted else { return }; lines.append((speaker, text)); chars += text.count }
    for (index, topic) in topics.enumerated() {
        say(index % people.count, "Okay, next up is \(topic.name).")
        while chars < 54_000 * (index + 1) / topics.count {
            if next(7) == 0, talk < smallTalk.count { say(next(people.count), smallTalk[talk]); talk += 1; continue }
            let fact = topic.facts[next(topic.facts.count)], other = people[next(people.count)]
            let tail = tails[next(tails.count)].replacingOccurrences(of: "I'd", with: next(2) == 0 ? "I'd" : "\(other) would")
            say(next(people.count), leads[next(leads.count)] + " " + fact + tail)
        }
    }
    return lines
}

/// The stress case: a call that repeats every 12 lines, every line a decision, about 54,000 characters.
private func repetitiveHour() -> [(speaker: Int, text: String)] {
    let topics = ["the launch plan", "the pricing page", "the beta group", "the support rota", "the hiring plan", "the budget"]
    var lines: [(speaker: Int, text: String)] = [], chars = 0
    while chars < 54_000 {
        let i = lines.count
        let line = "About \(topics[i % topics.count]), \(people[i % people.count]) said we should decide by week \(i % 12 + 1) and write down who does what next."
        lines.append((i % people.count, line)); chars += line.count
    }
    return lines
}

/// A dense call: a line a second for 4,000 seconds, past the first hour, mostly short replies, with a decision every
/// twelfth line, so a part holds hundreds of times.
private func denseHour() -> [(speaker: Int, text: String)] {
    let replies = ["Yes.", "Right.", "Okay.", "Sure.", "No.", "Mm-hm.", "Got it.", "Agreed.", "Fine.", "Good.", "Exactly."]
    let decisions = ["We ship build 4.8.2 on Friday.", "Anna owns the release notes.", "The beta closes on May 3.",
                     "Pricing stays at 12 euros a seat.", "Leo books the Berlin booth.", "Support gets two more people in June."]
    return (0..<4000).map { i in (i % people.count, i % 12 == 11 ? decisions[i / 12 % decisions.count] : replies[i % replies.count]) }
}

// spec: summary R3: a realistic hour through the runner's requests on Apple's model, in the context this Mac's model has
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_MODEL_TESTS"] == "1", "runs Apple's on-device model; DELIA_MODEL_TESTS=1"),
                 .timeLimit(.minutes(60)))
func anHourLongCallOnApplesModel() async throws { try await anHourLongCall(realisticHour(), context: nil) }

// spec: summary R3: the realistic hour as a Mac with a context of 4096 tokens (macOS 26) plans it: the limit and the token
// guard read 4096, while the model here still has its own, so each request is counted against 4096 instead of running out
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_MODEL_TESTS"] == "1", "runs Apple's on-device model; DELIA_MODEL_TESTS=1"),
                 .timeLimit(.minutes(60)))
func anHourLongCallInA4096TokenContext() async throws { try await anHourLongCall(realisticHour(), context: 4096) }

// spec: summary R3: the stress case, a call that repeats every 12 lines, in the model's own context
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_MODEL_TESTS"] == "1", "runs Apple's on-device model; DELIA_MODEL_TESTS=1"),
                 .timeLimit(.minutes(60)))
func aRepetitiveHourOnApplesModel() async throws { try await anHourLongCall(repetitiveHour(), context: nil) }

// spec: summary R3: the stress case in a context of 4096 tokens
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_MODEL_TESTS"] == "1", "runs Apple's on-device model; DELIA_MODEL_TESTS=1"),
                 .timeLimit(.minutes(60)))
func aRepetitiveHourInA4096TokenContext() async throws { try await anHourLongCall(repetitiveHour(), context: 4096) }

// spec: summary R3: a dense call, a line a second, in a context of 4096 tokens: its parts' hundreds of times are thinned
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_MODEL_TESTS"] == "1", "runs Apple's on-device model; DELIA_MODEL_TESTS=1"),
                 .timeLimit(.minutes(60)))
func aDenseHourInA4096TokenContext() async throws { try await anHourLongCall(denseHour(), context: 4096, everyMs: 1000) }

/// `lines`, a line every `everyMs`, through the runner on Apple's model with its context `context` tokens, or the model's own;
/// it prints each request, then the parts, the rounds, the time, the largest sum and whether it fit, and fails when no
/// summary is saved or a request's tokens, its answer's included, are more than that context.
@MainActor private func anHourLongCall(_ lines: [(speaker: Int, text: String)], context: Int?, everyMs: Int = 6500) async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let mac = try JSONDecoder().decode(SummaryMacConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary-mac.json")))
    let apple = AppleTextModel.apple(), text = Shared(""), points = Shared(AppleTextModel.Notes(points: [], began: false)), failure = Shared(""), raw = Shared("")
    let size = context ?? apple.contextSize()
    var operations = apple
    operations.contextSize = { size }
    operations.write = { system, user in Recorded(answer: apple.write(system, user), written: text, failure: failure) }
    operations.notes = { system, user, schema, cap in
        RawRecorded(stream: AppleTextModel.notesStream(.default, system: system, user: user, schema: schema, maxTokens: cap), notes: points, raw: raw, failure: failure)
    }
    let model = Counted(AppleTextModel(limits: mac.apple, operations: operations), operations: apple, text: text, points: points, raw: raw,
                        failure: failure, partSystem: mac.apple.partSystem, timeChoices: AppleTextModel.timeChoices(contextSize: size, limits: mac.apple))
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model), runner = runtime.summaries, store = runtime.recording.store
    var note = try await store.create(startMs: 1, title: "Product sync", startLocal: "2026-11-18 09:00", status: .ready)
    note.body.speakers = people.enumerated().map { NoteSpeaker(id: "s\($0)", name: $1, color: $0, isMe: $0 == 0) }
    note.body.lines = lines.enumerated().map { i, line in
        NoteLine(id: "l\(i)", speaker: "s\(line.speaker)", startMs: Int64(i * everyMs), endMs: Int64(i * everyMs + everyMs * 9 / 10), text: line.text)
    }
    note.body.myNotes = "Launch date?\nPricing for nonprofits"
    let id = try await store.save(note).header.id, chars = lines.reduce(0) { $0 + $1.text.count }
    print("apple-long-call context \(size) of the model's \(apple.contextSize()) responseTokens \(mac.apple.responseTokens) lines \(lines.count)")
    let begun = ContinuousClock.now
    runner.write(id, template: "general")
    await runner.runs[id]?.value
    let asked = model.asked.withLock { $0 }, worst = model.worst.withLock { $0 }
    let parts = asked.filter { $0.contains("Transcript, part") }.count
    let rounds = asked.filter { $0.contains(mac.labels.notesPart.replacingOccurrences(of: "{0} of {1}:", with: "1 of")) }.count
    let fit = runner.problems[id] == nil && runner.saved[id] == 1
    print("apple-long-call context \(size) chars \(chars) limit \(model.maxRequestChars) parts \(parts) rounds \(rounds) requests \(asked.count) "
          + "seconds \((ContinuousClock.now - begun).components.seconds) worst \(worst) fit \(fit) problem \(runner.problems[id]?.code ?? "-")")
    #expect(fit && worst <= size)
}

// spec: summary R3 calendar R1: a Teams or Zoom invitation's joining text, taken as a meeting's agenda, keeps at most the Mac's
// `agendaChars`, and on Apple's 5,000-character window the call's summary asks at most one request more than with no agenda.
@MainActor @Test(.timeLimit(.minutes(1))) func aLongInvitationLeavesRoomForTheCall() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(maxRequestChars: 5000), runtime = try summaryRuntime(dir, model: model), store = runtime.recording.store
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let mac = try JSONDecoder().decode(CalendarMacConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/calendar-mac.json")))
    let agendaChars = mac.agendaChars
    let invitation = String(repeating: "Join Microsoft Teams Meeting. Meeting ID 123 456 789. Passcode abc. Dial in by phone. ", count: 40)
    #expect(invitation.unicodeScalars.count >= 3000)
    let raw = calendarMeeting("sync", "Weekly sync", start: 1, end: 3_600_001, people: ["Ana Ruiz"], notes: invitation)
    let event = try #require(calendarEvent(raw, config: try shippedCalendarConfig(), agendaChars: agendaChars, titleChars: mac.titleChars))
    let lines = (0..<160).map { "Line \($0): we went through the numbers for the launch in Lisbon and who books the venue." }
    func requests(agenda: Bool) async throws -> Int {
        let id = try await readySummaryNote(runtime, lines: lines)
        if agenda {
            let file = try await store.takeEvent(id, event: EventPeople(id: event.id, startMs: event.startMs, endMs: event.endMs,
                                                                         attendees: event.attendees, agenda: event.agenda), limits: runtime.people.limits)
            #expect((file.agenda?.unicodeScalars.count ?? 0) <= agendaChars && (file.agenda?.unicodeScalars.count ?? 0) > 0)
        }
        let before = model.requests.count
        runtime.summaries.write(id, template: "general")
        await runtime.summaries.runs[id]?.value
        #expect(runtime.summaries.saved[id] == 1)
        return model.requests.count - before
    }
    let plain = try await requests(agenda: false), invited = try await requests(agenda: true)
    #expect(plain > 1, "the call is long enough to be read in parts")
    #expect(invited <= plain + 1)
}

// spec: summary R2: with the closing line after an English template, Apple's model writes a Spanish call's summary in Spanish.
// It plays and records nothing; it sends the model one short synthetic call and prints the answer.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_MODEL_TESTS"] == "1", "runs Apple's on-device model; DELIA_MODEL_TESTS=1"),
                 .timeLimit(.minutes(5)))
func aSpanishCallWithAnEnglishTemplateIsSummarisedInSpanish() async throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let config = try JSONDecoder().decode(SummaryConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary.json")))
    let mac = try JSONDecoder().decode(SummaryMacConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary-mac.json")))
    let model = AppleTextModel(limits: mac.apple)
    guard model.state == .ready else { print("apple-closing: Apple's model is not ready here, so nothing was asked"); return }
    let lines = ["Buenos días a todos. Hoy vamos a decidir la fecha de lanzamiento del producto.",
                 "Yo propongo el viernes quince, porque el equipo de ventas ya tiene preparada la presentación.",
                 "De acuerdo, pero necesitamos que Marta termine las pruebas antes del jueves.",
                 "Marta dice que sí llega a tiempo. Entonces lanzamos el viernes y Pedro avisa a los clientes."]
    let note = SummaryNote(title: "Lanzamiento", myNotes: "", lines: lines.enumerated().map { SummaryLine(speaker: "Persona \($0 % 2 + 1)", startMs: Int64($0 * 6000), text: $1) })
    let instructions = try #require(config.prompt.templates.first { $0.id == "general" }).instructions
    guard case .single(let request) = try summaryPlan(note, instructions: instructions, prompt: config.prompt, maxRequestChars: model.maxRequestChars, partShare: config.partShare)
    else { Issue.record("one request was expected"); return }
    #expect(request.system.hasSuffix(try #require(config.prompt.closing)))
    let answer = try await model.answer(system: request.system, user: request.user).get()
    print("apple-closing answer: \(answer)")
    let words = Set(answer.lowercased().split { !$0.isLetter }.map(String.init))
    let spanish = words.intersection(["el", "la", "los", "de", "que", "y", "para", "con", "viernes", "lanzamiento"]).count
    let english = words.intersection(["the", "and", "of", "to", "with", "will", "decisions", "launch"]).count
    #expect(spanish > english, "spanish \(spanish) english \(english)")
}
