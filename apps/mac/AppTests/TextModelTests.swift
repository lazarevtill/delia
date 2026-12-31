import DeliaCore
import Foundation
import FoundationModels
import NaturalLanguage
import Synchronization
import Testing

/// The package root, where check-capture-controller.py puts `shared/config/`.
private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

/// Identify a request by the shipped follow-up instead of a fragment of the English instructions.
private let shippedPrompt = try? JSONDecoder().decode(SummaryConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary.json"))).prompt
func testFollowUp(_ system: String) -> String? {
    shippedPrompt.flatMap { followUpKind(system, prompt: $0) }
}

private func appleLimits() throws -> SummaryMacConfig.Apple {
    try JSONDecoder().decode(SummaryMacConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary-mac.json"))).apple
}

/// The languages Apple's model writes on macOS 27.2 (docs/platforms/mac.md, Apple's on-device model).
private let written: Set<String> = ["da", "de", "en", "es", "fr", "it", "ja", "ko", "nb", "nl", "pt", "sv", "tr", "vi", "zh"]

private func request(_ title: String, _ lines: String...) -> String { "Title: \(title)\n\nTranscript:\n" + lines.joined(separator: "\n") }
private let russian = request("Планирование релиза", "Анна (0:05): Давайте обсудим, что мы выпускаем в пятницу и кто отвечает за проверку.",
                              "Борис (0:12): Я возьму проверку, а документацию допишем к четвергу.")

/// Apple's model as the adapter asks it, every part a test's: what was written for is recorded, and nothing generates.
private final class Stand: Sendable {
    let availability: Mutex<SystemLanguageModel.Availability>
    let counts: Mutex<(instructions: Int?, prompt: Int?)>
    /// The text written so far after each part, then the error the writing ends with, if any.
    let parts: Mutex<(texts: [String], error: (any Error)?)>
    /// The notes written so far after each part, then the error the writing ends with, if any.
    let points: Mutex<(lists: [AppleTextModel.Notes], error: (any Error)?)> =
        Mutex(([AppleTextModel.Notes(points: [NotePoint(time: "0:05", point: "Ship on Friday.")], began: true)], nil))
    let writes = Mutex<[String]>([])
    /// The most tokens each request of notes was allowed to write, and the times its schema offered.
    let caps = Mutex<[Int]>([]), choices = Mutex<[[String]]>([])
    init(_ availability: SystemLanguageModel.Availability = .available, counts: (Int?, Int?) = (215, 1000),
         parts: [String] = ["Summary."], error: (any Error)? = nil) {
        self.availability = Mutex(availability); self.counts = Mutex(counts); self.parts = Mutex((parts, error))
    }
    func operations(contextSize: Int = 4096) -> AppleTextModel.Operations {
        AppleTextModel.Operations(
            availability: { self.availability.withLock { $0 } },
            availabilities: { AsyncStream { $0.yield(self.availability.withLock { $0 }) } },
            contextSize: { contextSize },
            languages: { written },
            // A schema counts as this model counted one of `m:ss` times, 123 tokens and 7 a time, so dropping it shows.
            count: { _, _, schema in
                let (instructions, prompt) = self.counts.withLock { $0 }
                return (instructions, prompt, schema.map { 123 + 7 * timeChoices($0).count })
            },
            write: { _, user in
                self.writes.withLock { $0.append(user) }
                let (texts, error) = self.parts.withLock { ($0.texts, $0.error) }
                return AsyncThrowingStream { continuation in
                    for text in texts { continuation.yield(text) }
                    continuation.finish(throwing: error)
                }
            },
            notes: { _, user, schema, cap in
                self.writes.withLock { $0.append(user) }
                self.caps.withLock { $0.append(cap) }
                self.choices.withLock { $0.append(timeChoices(schema)) }
                let (lists, error) = self.points.withLock { ($0.lists, $0.error) }
                return AsyncThrowingStream { continuation in
                    for list in lists { continuation.yield(list) }
                    continuation.finish(throwing: error)
                }
            })
    }
    func model() throws -> AppleTextModel { AppleTextModel(limits: try appleLimits(), operations: operations()) }
}

/// The times a notes schema lets the model choose.
private func timeChoices(_ schema: GenerationSchema) -> [String] {
    let json = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(schema))) as? [String: Any]
    let item = ((json?["$defs"] as? [String: Any])?["point"] as? [String: Any])?["properties"] as? [String: [String: Any]]
    return item?["time"]?["enum"] as? [String] ?? []
}

/// `count` one-second lines of `Yes.` from `0:00`, as a dense call's part writes them.
private func denseLines(_ count: Int) -> String {
    "Title: Sync\n\nTranscript, part 1 of 9:\n" + (0..<count).map { "M (\(clockText(Int64($0) * 1000))): Yes." }.joined(separator: "\n")
}

private func contextExceeded() -> any Error {
    if #available(macOS 27, *) { return LanguageModelError.contextSizeExceeded(.init(contextSize: 4096, tokenCount: 4097, debugDescription: "")) }
    return LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: ""))
}

// spec: summary R2: the languages Apple's model writes, which the summary row offers with it, are its operations' own
@Test func appleModelsLanguagesAreTheOnesItWrites() throws {
    #expect(try Stand().model().languages == written)
    #expect(FakeTextModel().languages == nil && FakeTextModel(languages: ["en"]).languages == ["en"])
}

// spec: summary R2: the check launch's stand-in knows each follow-up by its instructions, with the closing line, the line
// naming a language or nothing after them, and a template's system text as no follow-up
@Test func theStandInKnowsEachFollowUpWhateverLineEndsIt() throws {
    var prompt = try JSONDecoder().decode(SummaryConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary.json"))).prompt
    let kinds = prompt.followUps + [try #require(prompt.speakers)]
    for _ in 0..<2 {
        for kind in kinds {
            let selected = prompt.forFollowUp(kind.id)
            #expect(followUpKind(selected.systemText(kind.instructions), prompt: prompt) == kind.id, "\(kind.id), closing \(prompt.closing != nil)")
            #expect(followUpKind(selected.systemText(kind.instructions, language: "Spanish"), prompt: prompt) == kind.id, "\(kind.id), named")
        }
        #expect(followUpKind(prompt.systemText(try #require(prompt.templates.first).instructions), prompt: prompt) == nil)
        prompt.closing = nil
    }
}

// The config's limit is for a context of `contextTokens`; a larger one scales it by whole multiples, never below once.
// spec: summary R3
@Test func theRequestLimitScalesWithTheContextInWholeMultiples() throws {
    let limits = try appleLimits()
    #expect(limits.contextTokens == 4096 && limits.maxRequestChars == 5000 && limits.responseTokens == 1200)
    #expect(AppleTextModel.maxRequestChars(contextSize: 4096, limits: limits) == 5000)
    #expect(AppleTextModel.maxRequestChars(contextSize: 8192, limits: limits) == 10000)
    #expect(AppleTextModel.maxRequestChars(contextSize: 12000, limits: limits) == 10000)
    #expect(AppleTextModel.maxRequestChars(contextSize: 2048, limits: limits) == 5000)
    #expect(AppleTextModel(limits: limits, operations: Stand().operations(contextSize: 8192)).maxRequestChars == 10000)
}

// Off waits, downloading waits, and a Mac that cannot run it, or a reason this version does not know, does not; a model
// that is not ready writes nothing.
// spec: summary R14
@Test func eachAvailabilityReasonIsAStateAndOnlyReadyWrites() async throws {
    #expect(AppleTextModel.state(.available) == .ready)
    #expect(AppleTextModel.state(.unavailable(.appleIntelligenceNotEnabled)) == .off)
    #expect(AppleTextModel.state(.unavailable(.modelNotReady)) == .downloading)
    #expect(AppleTextModel.state(.unavailable(.deviceNotEligible)) == .unsupportedMac)
    let stand = Stand(.unavailable(.appleIntelligenceNotEnabled)), model = try stand.model()
    #expect(model.state == .off)
    #expect(await model.answer(system: "S", user: "Title: Sync") == .failure(.off))
    stand.availability.withLock { $0 = .unavailable(.modelNotReady) }
    #expect(await model.answer(system: "S", user: "Title: Sync") == .failure(.downloading))
    stand.availability.withLock { $0 = .unavailable(.deviceNotEligible) }
    #expect(await model.answer(system: "S", user: "Title: Sync") == .failure(.unsupportedMac))
    #expect(stand.writes.withLock { $0.isEmpty })
    stand.availability.withLock { $0 = .available }
    #expect(await model.answer(system: "S", user: "Title: Sync") == .success("Summary."))
}

// Each error Apple's model throws is one failure. The context running out is `tooLong` before any of the answer came,
// since the request did not fit, and `cut` once it had begun.
// spec: summary R6
@Test func eachErrorIsAFailureAndAnOverflowIsTooLongUntilTheAnswerBegins() {
    typealias Generation = LanguageModelSession.GenerationError
    let context = Generation.Context(debugDescription: "")
    var cases: [(any Error, TextModelFailure)] = [
        (Generation.guardrailViolation(context), .refused),
        (Generation.refusal(Generation.Refusal(transcriptEntries: []), context), .refused),
        (Generation.unsupportedLanguageOrLocale(context), .unsupportedLanguage),
        (Generation.assetsUnavailable(context), .downloading),
        (Generation.rateLimited(context), .busy),
        (Generation.concurrentRequests(context), .busy),
        (Generation.decodingFailure(context), .failed),
        (Generation.unsupportedGuide(context), .failed),
        (CancellationError(), .failed),
        (POSIXError(.EIO), .failed),
    ]
    if #available(macOS 27, *) {
        cases += [
            (LanguageModelError.guardrailViolation(.init(debugDescription: "")), .refused),
            (LanguageModelError.refusal(.init(explanation: "", debugDescription: "")), .refused),
            (LanguageModelError.unsupportedLanguageOrLocale(.init(languageCode: "ru", debugDescription: "")), .unsupportedLanguage),
            (LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "")), .busy),
            (LanguageModelError.timeout(.init(debugDescription: "")), .failed),
            (SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "")), .downloading),
            (LanguageModelSession.Error.concurrentRequests, .busy),
            (LanguageModelSession.Error.transcriptMutationWhileResponding, .failed),
        ]
        let exceeded = LanguageModelError.contextSizeExceeded(.init(contextSize: 4096, tokenCount: 4097, debugDescription: ""))
        #expect(AppleTextModel.failure(exceeded, began: false) == .tooLong && AppleTextModel.failure(exceeded, began: true) == .cut)
    }
    for (error, failure) in cases {
        #expect(AppleTextModel.failure(error, began: false) == failure && AppleTextModel.failure(error, began: true) == failure, "\(error)")
    }
    let exceeded = Generation.exceededContextWindowSize(context)
    #expect(AppleTextModel.failure(exceeded, began: false) == .tooLong && AppleTextModel.failure(exceeded, began: true) == .cut)
}

// Counted before writing: the instructions with the room kept for the answer over the context are a template too long,
// and with the request added, a request too long; neither is written. A count this macOS cannot make goes on to writing,
// and the context running out there is still `tooLong` before the answer began and `cut` after.
// spec: summary R3
@Test func aRequestOverTheContextIsNeverWrittenAndAnOverflowWhileWritingIsStaged() async throws {
    let stand = Stand(counts: (2897, 0)), model = try stand.model()
    #expect(await model.answer(system: "S", user: "Title: Sync") == .failure(.instructionsTooLong))
    stand.counts.withLock { $0 = (215, 2682) }
    #expect(await model.answer(system: "S", user: "Title: Sync") == .failure(.tooLong))
    #expect(stand.writes.withLock { $0.isEmpty })
    stand.counts.withLock { $0 = (215, 2681) }
    #expect(await model.answer(system: "S", user: "Title: Sync") == .success("Summary."))
    stand.counts.withLock { $0 = (nil, nil) }
    #expect(await model.answer(system: "S", user: "Title: Sync") == .success("Summary."))
    stand.counts.withLock { $0 = (215, nil) }
    stand.parts.withLock { $0 = ([], contextExceeded()) }
    #expect(await model.answer(system: "S", user: "Title: Sync") == .failure(.tooLong))
    stand.parts.withLock { $0 = ([""], contextExceeded()) } // a part with no text is not the answer begun
    #expect(await model.answer(system: "S", user: "Title: Sync") == .failure(.tooLong))
    stand.parts.withLock { $0 = (["- Ship", "- Ship on Friday"], contextExceeded()) }
    #expect(await model.answer(system: "S", user: "Title: Sync") == .failure(.cut))
    stand.parts.withLock { $0 = (["  ", " \n "], nil) }
    #expect(await model.answer(system: "S", user: "Title: Sync") == .failure(.empty))
    stand.parts.withLock { $0 = (["\n- Ship", "\n- Ship on Friday.\n"], nil) }
    #expect(await model.answer(system: "S", user: "Title: Sync") == .success("- Ship on Friday."))
    #expect(stand.writes.withLock { $0.count } == 7)
}

// A question on Apple's model is counted before it is written: instructions, request and the room kept for the answer that
// fill the context exactly are written; one token more is too long, and nothing is written.
// spec: ask R2
@Test func aCountAtTheExactBoundaryNeverStartsWritingOverTheWindow() async throws {
    let limits = try appleLimits(), request = 4096 - 215 - limits.responseTokens
    let fits = Stand(counts: (215, request)), over = Stand(counts: (215, request + 1))
    #expect(await AppleTextModel(limits: limits, operations: fits.operations()).answer(system: "S", user: "Question: When?") == .success("Summary."))
    #expect(fits.writes.withLock { $0.count } == 1)
    #expect(await AppleTextModel(limits: limits, operations: over.operations()).answer(system: "S", user: "Question: When?") == .failure(.tooLong))
    #expect(over.writes.withLock { $0.isEmpty })
}

// Before macOS 26.4, or when the count fails, there is no count: the request goes on by its characters alone.
// spec: ask R2
@Test func withNoCountTheRequestGoesOnByItsCharacters() async throws {
    let long = "Question: When?\n\n" + String(repeating: "Call notes. ", count: 370) // about 4,500 characters
    for counts in [(Int?.none, Int?.none), (215, nil)] {
        let stand = Stand(counts: counts)
        #expect(await AppleTextModel(limits: try appleLimits(), operations: stand.operations()).answer(system: "S", user: long) == .success("Summary."))
        #expect(stand.writes.withLock { $0 } == [long])
    }
}

// Notes are guided: at most `maxPoints` points, each one sentence and a time chosen from the times the request holds, as
// it writes them, and a round's exactly one group of them for each note it reads; Delia reads the whole points the model
// wrote, group by group, one not yet whole left out, and writes each as one line.
// spec: summary R3
@Test func notesAreGuidedToAtMostTheirPointsWithOneTimeEach() throws {
    func json(_ schema: GenerationSchema) throws -> [String: Any]? { try JSONSerialization.jsonObject(with: JSONEncoder().encode(schema)) as? [String: Any] }
    let part = "Title: Sync\n\nTranscript, part 1 of 2:\nAnna (0:05): We ship on Friday.\nSam (12:05): Leo (sic) owns it.\nAnna (1:02:03): Ship (0:05) again."
    #expect(AppleTextModel.times(in: part, most: 40) == ["0:05", "12:05", "1:02:03"])
    #expect(AppleTextModel.times(in: "Title: Sync\n\nNotes on the transcript, part 1 of 1:\n- Ship on Friday. (0:05)\n- Leo owns it. (59:59)", most: 40) == ["0:05", "59:59"])
    let schema = try json(AppleTextModel.notesSchema(maxPoints: 7, times: ["0:05", "12:05"]))
    let points = (schema?["properties"] as? [String: Any])?["points"] as? [String: Any]
    #expect(points?["maxItems"] as? Int == 7 && points?["minItems"] as? Int == 1)
    let item = ((schema?["$defs"] as? [String: Any])?["point"] as? [String: Any])?["properties"] as? [String: [String: Any]]
    #expect(item?["time"]?["enum"] as? [String] == ["0:05", "12:05"] && item?["point"]?["type"] as? String == "string")
    let untimed = ((try json(AppleTextModel.notesSchema(maxPoints: 7, times: []))?["$defs"] as? [String: Any])?["point"] as? [String: Any])?["properties"] as? [String: [String: Any]]
    #expect(untimed?["time"]?["enum"] == nil && untimed?["time"]?["type"] as? String == "string")
    // A round: a property for each note, in order, whose points offer only that note's own times.
    let round = try json(AppleTextModel.roundSchema(maxPoints: 3, times: [["0:05", "0:09"], ["1:00"]]))
    #expect(round?["x-order"] as? [String] == ["note1", "note2"] && round?["required"] as? [String] == ["note1", "note2"])
    let defs = round?["$defs"] as? [String: [String: Any]]
    for (i, times) in [["0:05", "0:09"], ["1:00"]].enumerated() {
        let points = (round?["properties"] as? [String: [String: Any]])?["note\(i + 1)"]
        #expect(points?["maxItems"] as? Int == 3 && points?["minItems"] as? Int == 1)
        let ref = (points?["items"] as? [String: String])?["$ref"]?.split(separator: "/").last.map(String.init) ?? ""
        let time = (defs?[ref]?["properties"] as? [String: [String: Any]])?["time"]
        let named = (time?["$ref"] as? String)?.split(separator: "/").last.map(String.init)
        #expect((time?["enum"] ?? named.flatMap { defs?[$0]?["enum"] }) as? [String] == times, "note \(i + 1) offers only its own times")
    }
    let rounded = try GeneratedContent(json: #"{"note1":[{"time":"0:05","point":"Ship."}],"note2":[{"time":"1:00","point":"Leo owns it."},{"time":"1:00","point":"Anna te"#)
    #expect(AppleTextModel.notes(rounded) == AppleTextModel.Notes(groups: [[NotePoint(time: "0:05", point: "Ship.")], [NotePoint(time: "1:00", point: "Leo owns it.")]], began: true))
    // Each note's times are thinned to a share of the round's choices.
    let ten = (0..<10).map { "- Point \($0). (\(clockText(Int64($0) * 60_000)))" }.joined(separator: "\n")
    let shared = AppleTextModel.noteTimes(Array(repeating: ten, count: 12), most: 40)
    #expect(shared.count == 12 && shared.allSatisfy { $0.count == 3 && $0.first == "0:00" })
    #expect(AppleTextModel.noteTimes([ten, ten], most: 40).allSatisfy { $0.count == 10 })
    let partial = try GeneratedContent(json: #"{"points":[{"time":"0:05","point":"Ship on Friday."},{"time":"1:00","point":"Leo owns the rel"#)
    #expect(AppleTextModel.notes(partial) == AppleTextModel.Notes(points: [NotePoint(time: "0:05", point: "Ship on Friday.")], began: true))
    #expect(AppleTextModel.notes(try GeneratedContent(json: #"{"points":[{"time":"0:05","point":"Ship on Fri"#)) == AppleTextModel.Notes(points: [], began: true))
    #expect(AppleTextModel.notes(try GeneratedContent(json: "{}")).began == false)
    #expect(noteText([NotePoint(time: "0:05", point: " Ship on Friday. "), NotePoint(time: "1:02:03", point: "Anna owns the beta.")])
            == "- Ship on Friday. (0:05)\n- Anna owns the beta. (1:02:03)")
}

// A dense call's times are thinned before they become choices: past `apple.timeChoices` (times the context's whole
// multiples), only the first time in each window of seconds stays, in order, each still a time of the call.
// spec: summary R3
@Test func aDenseCallsTimesAreThinnedToTheFirstOfEachWindow() throws {
    let limits = try appleLimits(), most = AppleTextModel.timeChoices(contextSize: 4096, limits: limits)
    #expect(most == limits.timeChoices && AppleTextModel.timeChoices(contextSize: 8192, limits: limits) == 2 * limits.timeChoices)
    let all = AppleTextModel.times(in: denseLines(500), most: 1000), kept = AppleTextModel.times(in: denseLines(500), most: most)
    #expect(all.count == 500 && kept.count <= most && kept.count > most / 2 && kept.first == "0:00")
    let seconds = kept.map { all.firstIndex(of: $0)! } // a line a second
    #expect(seconds == seconds.sorted() && zip(seconds, seconds.dropFirst()).allSatisfy { $1 - $0 == 500 / most + 1 })
    #expect(AppleTextModel.times(in: denseLines(30), most: most) == Array(all.prefix(30)), "a part under the most keeps every time")
}

// A time too large to count in seconds is no choice and never stops the thinning, in the title or in a line.
// spec: summary R3
@Test func aTimeTooLargeToCountIsNoChoice() {
    let huge = "(9223372036854775807:00)", lines = (0..<40).map { "M (\(clockText(Int64($0) * 1000))): Yes." }
    let text = "Title: Sync \(huge)\n\nTranscript, part 1 of 9:\n" + lines.joined(separator: "\n") + "\nM \(huge): No."
    let thinned = AppleTextModel.times(in: text, most: 20), all = AppleTextModel.times(in: text, most: 100)
    #expect(!thinned.isEmpty && thinned.count <= 20 && !thinned.contains { $0.hasPrefix("9223") })
    #expect(all.count == 40 && !all.contains { $0.hasPrefix("9223") })
}

// The schema, its choices included, is counted with the instructions, the request and the room kept for notes,
// `apple.noteTokens`, before writing: a dense part's hundreds of times are thinned so it still fits 4096 tokens; a request
// that fits without its schema but not with it is refused unwritten; a count this macOS cannot make goes on.
// spec: summary R3
@Test func theSchemaIsCountedWithTheRequestAndTheRoomForNotes() async throws {
    let limits = try appleLimits(), stand = Stand(counts: (119, 2516)), model = try stand.model()
    #expect(await model.notes(system: "S", user: denseLines(500), maxPoints: 8, notes: nil) == .success([NotePoint(time: "0:05", point: "Ship on Friday.")]))
    #expect(stand.choices.withLock { $0 } .last?.count ?? 0 <= limits.timeChoices && stand.caps.withLock { $0 } == [limits.noteTokens])
    let room = 4096 - 119 - limits.noteTokens - 123 - 7 * 3 // three times leave this much for the request
    stand.counts.withLock { $0 = (119, room + 1) }
    let user = "Title: Sync\n\nTranscript, part 1 of 9:\nM (0:00): Yes.\nM (0:01): No.\nM (0:02): Yes."
    #expect(await model.notes(system: "S", user: user, maxPoints: 8, notes: nil) == .failure(.tooLong), "over only with its schema")
    stand.counts.withLock { $0 = (119, room) }
    #expect(await model.notes(system: "S", user: user, maxPoints: 8, notes: nil) == .success([NotePoint(time: "0:05", point: "Ship on Friday.")]))
    #expect(await model.answer(system: "S", user: user) == .failure(.tooLong), "an answer keeps the larger room")
    stand.counts.withLock { $0 = (nil, nil) }
    #expect(await model.notes(system: "S", user: user, maxPoints: 8, notes: nil) == .success([NotePoint(time: "0:05", point: "Ship on Friday.")]))
    #expect(stand.writes.withLock { $0.count } == 3)
}

// A round's answer counts only when every note it read has a group with a whole point that has words: a group blank,
// missing, or cut off at the cap before it came makes the round `cut`, and nothing of it goes on.
// spec: summary R3
@Test func aRoundWithoutEveryNotesGroupIsCut() async throws {
    let stand = Stand(), model = try stand.model()
    let ship = NotePoint(time: "0:05", point: "Ship."), leo = NotePoint(time: "1:00", point: "Leo owns it.")
    let notes = ["- Ship on Friday. (0:05)", "- Leo owns the release. (1:00)"]
    func round() async -> Result<[NotePoint], TextModelFailure> { await model.notes(system: "S", user: "Title: Sync", maxPoints: 6, notes: notes) }
    stand.points.withLock { $0 = ([AppleTextModel.Notes(groups: [[ship], [leo]], began: true)], nil) }
    #expect(await round() == .success([ship, leo]))
    let blank = try GeneratedContent(json: #"{"note1":[{"time":"0:05","point":"Ship."}],"note2":[{"time":"1:00","point":" "}]}"#)
    stand.points.withLock { $0 = ([AppleTextModel.notes(blank)], nil) }
    #expect(await round() == .failure(.cut), "a blank group")
    let capped = try GeneratedContent(json: #"{"note1":[{"time":"0:05","point":"Ship."}],"note2":[{"time":"1:00","point":"Leo ow"#)
    stand.points.withLock { $0 = ([AppleTextModel.notes(capped)], nil) } // the stream ends at the cap, inside note2
    #expect(await round() == .failure(.cut), "a group the cap cut off")
    stand.points.withLock { $0 = ([AppleTextModel.Notes(groups: [[ship]], began: true)], nil) }
    #expect(await round() == .failure(.cut), "a missing group")
}

// Notes are written as answers are: the context running out is `tooLong` before any output and `cut` once output began, inside the first point too;
// no point is `empty`, a point with no words is left out, and a cancel is `failed`.
// spec: summary R3, R6
@Test(.timeLimit(.minutes(1))) func notesFailAsAnswersDo() async throws {
    let stand = Stand(counts: (215, 1000)), model = try stand.model()
    let ship = NotePoint(time: "0:05", point: "Ship on Friday.")
    #expect(await model.notes(system: "S", user: "Title: Sync", maxPoints: 8, notes: nil) == .success([ship]))
    #expect(stand.caps.withLock { $0 } == [try appleLimits().noteTokens], "notes may write at most the room kept for them")
    stand.points.withLock { $0 = ([], contextExceeded()) } // before any output
    #expect(await model.notes(system: "S", user: "Title: Sync", maxPoints: 8, notes: nil) == .failure(.tooLong))
    stand.points.withLock { $0 = ([AppleTextModel.Notes(points: [], began: true)], contextExceeded()) } // inside the first point
    #expect(await model.notes(system: "S", user: "Title: Sync", maxPoints: 8, notes: nil) == .failure(.cut))
    stand.points.withLock { $0 = ([AppleTextModel.Notes(points: [], began: false)], contextExceeded()) }
    #expect(await model.notes(system: "S", user: "Title: Sync", maxPoints: 8, notes: nil) == .failure(.tooLong))
    stand.points.withLock { $0 = ([AppleTextModel.Notes(points: [ship], began: true)], contextExceeded()) } // after a whole point
    #expect(await model.notes(system: "S", user: "Title: Sync", maxPoints: 8, notes: nil) == .failure(.cut))
    stand.points.withLock { $0 = ([AppleTextModel.Notes(points: [NotePoint(time: "0:05", point: " ")], began: true)], nil) }
    #expect(await model.notes(system: "S", user: "Title: Sync", maxPoints: 8, notes: nil) == .failure(.empty))
    stand.points.withLock { $0 = ([AppleTextModel.Notes(points: [ship, NotePoint(time: "0:09", point: "\t")], began: true)], nil) }
    #expect(await model.notes(system: "S", user: "Title: Sync", maxPoints: 8, notes: nil) == .success([ship]))
    var operations = stand.operations()
    operations.notes = { _, _, _, _ in
        let first = Flag()
        return AsyncThrowingStream<AppleTextModel.Notes, any Error>(unfolding: {
            if first.raise() { return AppleTextModel.Notes(points: [ship], began: true) }
            try? await Task.sleep(for: .seconds(600)) // the cancel ends it early, and the stream with no error
            return nil
        })
    }
    let cancelled = AppleTextModel(limits: try appleLimits(), operations: operations)
    let noting = Task { await cancelled.notes(system: "S", user: "Title: Sync", maxPoints: 8, notes: nil) }
    try await Task.sleep(for: .milliseconds(50))
    noting.cancel()
    #expect(await noting.value == .failure(.failed))
}

// A request cancelled while its answer is being written is `failed`, never the text so far as an answer, also when the
// stream ends without an error on the cancel.
// spec: summary R6
@Test(.timeLimit(.minutes(1))) func anAnswerCancelledWhileWrittenIsNeverASuccess() async throws {
    let asked = AsyncStream.makeStream(of: Void.self)
    var operations = Stand().operations()
    operations.write = { _, _ in
        let first = Flag()
        return AsyncThrowingStream<String, any Error>(unfolding: {
            if first.raise() { return "- Ship" }
            asked.continuation.yield()
            try? await Task.sleep(for: .seconds(600)) // the cancel ends it early, and the stream with no error
            return nil
        })
    }
    let model = AppleTextModel(limits: try appleLimits(), operations: operations)
    let answering = Task { await model.answer(system: "S", user: "Title: Sync") }
    var waits = asked.stream.makeAsyncIterator()
    _ = await waits.next() // "- Ship" came, and the model is asked for more
    answering.cancel()
    #expect(await answering.value == .failure(.failed))
}

/// True the first time it is raised only.
private final class Flag: Sendable {
    private let raised = Mutex(false)
    func raise() -> Bool { raised.withLock { defer { $0 = true }; return !$0 } }
}

// A language is refused only when the recognizer is sure of one the model does not write and gives none it writes a
// fair chance; a short call it cannot tell apart goes on.
// spec: summary R6
@Test func onlyALanguageItIsSureTheModelDoesNotWriteIsRefused() throws {
    let limits = try appleLimits()
    #expect(limits.languageRefuseConfidence == 0.8 && limits.languageSupportedFloor == 0.1)
    func refuses(_ hypotheses: [NLLanguage: Double]) -> Bool { AppleTextModel.refuses(hypotheses, written: written, limits: limits) }
    #expect(refuses([.russian: 1.0]))
    #expect(refuses([.russian: 0.85, .ukrainian: 0.1, .english: 0.05]))
    #expect(!refuses([.russian: 0.79, .bulgarian: 0.21])) // not sure enough
    #expect(!refuses([.catalan: 0.85, .spanish: 0.1])) // a language it writes has a fair chance
    #expect(!refuses([.catalan: 0.505, .spanish: 0.489, .portuguese: 0.007])) // the short Spanish call below
    #expect(!refuses([.spanish: 0.979, .catalan: 0.021]))
    #expect(!refuses([.simplifiedChinese: 0.9])) // zh-Hans is Chinese, which it writes
    #expect(!refuses([.norwegian: 1.0]))
    #expect(!refuses([:]))
}

// Through the recognizer itself: a two-line Spanish call it is unsure of is written; a Russian one is refused before
// anything is written.
// spec: summary R6
@Test func aShortSpanishCallIsWrittenAndARussianOneRefusedBeforeWriting() async throws {
    let stand = Stand(), model = try stand.model()
    let spanish = request("Sync", "Ana (0:05): El plan funciona.", "Boris (0:12): Sí, funciona.")
    #expect(await model.answer(system: "S", user: spanish) == .success("Summary."))
    #expect(await model.answer(system: "S", user: russian) == .failure(.unsupportedLanguage))
    #expect(stand.writes.withLock { $0 } == [spanish])
}

// Apple's states: the availability when first read, then each change of state, and a reader that is cancelled ends the
// reading of the availability too.
// spec: summary R14
@Test(.timeLimit(.minutes(1))) func applesStatesFollowTheAvailabilityAndEndWithTheirReader() async throws {
    let feed = Mutex<AsyncStream<SystemLanguageModel.Availability>.Continuation?>(nil)
    let ended = AsyncStream.makeStream(of: Void.self)
    var operations = Stand().operations()
    operations.availabilities = {
        let (stream, continuation) = AsyncStream.makeStream(of: SystemLanguageModel.Availability.self)
        continuation.onTermination = { _ in ended.continuation.yield() }
        continuation.yield(.unavailable(.appleIntelligenceNotEnabled))
        feed.withLock { $0 = continuation }
        return stream
    }
    let model = AppleTextModel(limits: try appleLimits(), operations: operations)
    let seen = AsyncStream.makeStream(of: TextModelState.self)
    let reader = Task {
        for await state in model.states { seen.continuation.yield(state) }
        seen.continuation.finish()
    }
    var states = seen.stream.makeAsyncIterator()
    #expect(await states.next() == .off)
    feed.withLock { _ = $0?.yield(.unavailable(.appleIntelligenceNotEnabled)) } // the same state, not yielded again
    feed.withLock { _ = $0?.yield(.unavailable(.modelNotReady)) }
    #expect(await states.next() == .downloading)
    feed.withLock { _ = $0?.yield(.available) }
    #expect(await states.next() == .ready)
    reader.cancel()
    #expect(await states.next() == nil)
    var stops = ended.stream.makeAsyncIterator()
    #expect(await stops.next() != nil) // the reading of the availability ended
}

// A run reads the state, then each change, and its reading ends when the run is cancelled.
// spec: summary R14
@Test(.timeLimit(.minutes(1))) func theFakesStatesYieldEachChangeAndEndWhenCancelled() async {
    let model = FakeTextModel(state: .off)
    let seen = AsyncStream.makeStream(of: TextModelState.self)
    let reader = Task {
        for await state in model.states { seen.continuation.yield(state) }
        seen.continuation.finish()
    }
    var states = seen.stream.makeAsyncIterator()
    #expect(await states.next() == .off)
    model.set(.downloading)
    #expect(await states.next() == .downloading)
    model.set(.downloading) // no change, nothing yielded
    model.set(.ready)
    #expect(await states.next() == .ready && model.state == .ready)
    reader.cancel()
    #expect(await states.next() == nil)
    model.set(.off) // nobody reads it now
    #expect(model.state == .off)
}

// Summaries are written by `SystemLanguageModel` on this Mac and never by Apple's cloud model.
// spec: summary R14
@Test func noMacSourceNamesApplesCloudModel() throws {
    let checkout = URL(filePath: try #require(ProcessInfo.processInfo.environment["DELIA_CHECKOUT"]))
    let name = ["Private", "Cloud", "Compute"].joined() // not written whole, so this file does not name it either
    let skipped: Set = ["DerivedData", ".build", ".swiftpm", "Frameworks"]
    let files = try #require(FileManager.default.enumerator(at: checkout.appending(path: "apps/mac"), includingPropertiesForKeys: nil))
    var read = 0
    for case let file as URL in files {
        if skipped.contains(file.lastPathComponent) { files.skipDescendants(); continue }
        guard file.pathExtension == "swift" else { continue }
        read += 1
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains(name), "\(file.path)")
    }
    #expect(read > 100)
}

// A request the stand-in model counts is already held or let go, so a test that sees it, releases and holds again never
// leaves it held: the stand-in the summary tests and a check launch use (spec: summary R14).
@MainActor @Test(.timeLimit(.minutes(1))) func aRequestTheStandInCountsIsAlreadyWaitingOrGone() async throws {
    for _ in 0..<20 {
        let model = FakeTextModel(), done = Mutex(false)
        model.hold()
        let task = Task { _ = await model.answer(system: "s", user: "u"); done.withLock { $0 = true } }
        try await waitUntil { model.requests.count == 1 }
        model.release(); model.hold()
        try await waitUntil { done.withLock { $0 } }
        await task.value
    }
}
