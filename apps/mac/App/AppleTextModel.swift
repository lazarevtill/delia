import DeliaCore
import Foundation
import FoundationModels
import NaturalLanguage
import Observation

/// Apple's on-device model, `SystemLanguageModel`: nothing it reads leaves this Mac (docs/platforms/mac.md, Apple's
/// on-device model). The only app file that imports FoundationModels.
struct AppleTextModel: GuidedNotes {
    /// What the adapter asks of the model: Apple's own (`apple`), or a test's stand-ins.
    struct Operations: Sendable {
        var availability: @Sendable () -> SystemLanguageModel.Availability
        /// The availability when first read, then after each change.
        var availabilities: @Sendable () -> any AsyncSequence<SystemLanguageModel.Availability, Never>
        var contextSize: @Sendable () -> Int
        /// The codes of the languages the model writes, such as `es` and `zh`.
        var languages: @Sendable () -> Set<String>
        /// The tokens of the instructions, of the request and of its notes' schema, which goes into the prompt, when given;
        /// nil where this macOS cannot count, or the count fails (the request's too when the schema's does).
        var count: @Sendable (_ system: String, _ user: String, _ schema: GenerationSchema?) async -> (instructions: Int?, prompt: Int?, schema: Int?)
        /// The answer as it is written: the whole text so far after each part.
        var write: @Sendable (_ system: String, _ user: String) -> any AsyncSequence<String, any Error>
        /// Notes guided by `schema`, of at most `maxTokens` tokens in all, as they are written: the whole points so far and
        /// whether any output came, after each part.
        var notes: @Sendable (_ system: String, _ user: String, _ schema: GenerationSchema, _ maxTokens: Int) -> any AsyncSequence<Notes, any Error>
    }

    /// Notes as they are written: the whole points so far, and whether the model wrote anything yet, a point not yet whole
    /// included, which tells an overflow `cut` from `tooLong`.
    struct Notes: Equatable, Sendable {
        /// The whole points of each group: a part's one, a round's one a note it read, in order.
        var groups: [[NotePoint]], began: Bool
        init(groups: [[NotePoint]], began: Bool) { self.groups = groups; self.began = began }
        init(points: [NotePoint], began: Bool) { self.init(groups: [points], began: began) }
        var points: [NotePoint] { groups.flatMap { $0 } }
    }

    static func apple(_ model: SystemLanguageModel = .default) -> Operations {
        Operations(
            availability: { model.availability },
            // Observations yields after a change; withObservationTracking's onChange runs before it, with the old value.
            availabilities: { Observations { model.availability } },
            contextSize: { model.contextSize },
            languages: { Set(model.supportedLanguages.compactMap { $0.languageCode?.identifier }) },
            count: { system, user, schema in
                guard #available(macOS 26.4, *) else { return (nil, nil, nil) }
                let instructions = try? await model.tokenCount(for: Instructions(system))
                let prompt = try? await model.tokenCount(for: Prompt(user))
                guard let schema else { return (instructions, prompt, nil) }
                guard let schemaTokens = try? await model.tokenCount(for: schema) else { return (instructions, nil, nil) }
                return (instructions, prompt, schemaTokens)
            },
            // A session for this request alone, and no maximumResponseTokens: an answer cut short would end without an error.
            write: { system, user in LanguageModelSession(model: model, instructions: system).streamResponse(to: user).map { $0.content } },
            // Guided notes show whether they were cut, so they may have maximumResponseTokens: the points cut off are dropped.
            notes: { system, user, schema, maxTokens in
                notesStream(model, system: system, user: user, schema: schema, maxTokens: maxTokens).map { notes($0.rawContent) }
            })
    }

    /// The model's guided notes as it writes them, at most `maxTokens` tokens, in a session for this request alone.
    static func notesStream(_ model: SystemLanguageModel, system: String, user: String, schema: GenerationSchema,
                            maxTokens: Int) -> LanguageModelSession.ResponseStream<GeneratedContent> {
        LanguageModelSession(model: model, instructions: system).streamResponse(to: user, schema: schema, options: GenerationOptions(maximumResponseTokens: maxTokens))
    }

    /// Guided notes: one array `points` of at most `maxPoints` items, each a `time`, one of `times`, the times the request
    /// holds as it writes them (any text when it holds none), and a `point`. The decoder keeps to it. Neither has a pattern:
    /// this model refuses a pattern guide (`unsupportedGuide`), so a choice of times guides the time, and the request's
    /// maximumResponseTokens bounds the notes.
    static func notesSchema(maxPoints: Int, times: [String]) throws -> GenerationSchema {
        try GenerationSchema(root: DynamicGenerationSchema(name: "notes", properties: [.init(name: "points", schema: points(maxPoints, times, ""))]),
                             dependencies: [])
    }

    /// A round's guided notes: for each note it reads, in order, a property `note<i>` of at most `maxPoints` points whose
    /// times are only `times[i]`, that note's own, so each group can only draw on its note.
    static func roundSchema(maxPoints: Int, times: [[String]]) throws -> GenerationSchema {
        let notes = times.enumerated().map { i, times in DynamicGenerationSchema.Property(name: "note\(i + 1)", schema: points(maxPoints, times, "\(i + 1)")) }
        return try GenerationSchema(root: DynamicGenerationSchema(name: "notes", properties: notes), dependencies: [])
    }

    /// An array of 1 to `most` points, each a `time` of `times` (any text for none) and a `point`; `name` tells the schemas
    /// of a round's notes apart.
    private static func points(_ most: Int, _ times: [String], _ name: String) -> DynamicGenerationSchema {
        let time = times.isEmpty ? DynamicGenerationSchema(type: String.self) : DynamicGenerationSchema(name: "time" + name, anyOf: times)
        let item = DynamicGenerationSchema(name: "point" + name, properties: [.init(name: "time", schema: time), .init(name: "point", schema: DynamicGenerationSchema(type: String.self))])
        return DynamicGenerationSchema(arrayOf: item, minimumElements: 1, maximumElements: most)
    }

    /// The schema of a part's notes, or of a round's that reads `notes`, with at most `timeChoices` times in all.
    static func schema(user: String, maxPoints: Int, notes: [String]?, timeChoices: Int) throws -> GenerationSchema {
        guard let notes else { return try notesSchema(maxPoints: maxPoints, times: times(in: user, most: timeChoices)) }
        return try roundSchema(maxPoints: maxPoints, times: noteTimes(notes, most: timeChoices))
    }

    /// Each note's times, thinned to its share of `most`, at least one.
    static func noteTimes(_ notes: [String], most: Int) -> [[String]] {
        notes.map { times(in: $0, most: max(1, most / max(1, notes.count))) }
    }

    /// The times in parentheses `text` holds, `m:ss` or `h:mm:ss` as a transcript line or a note writes them, each once,
    /// in order; past `most`, only the first in each window of seconds stays, so a dense call's choices still fit the
    /// context, and a point then names a real time a few seconds before what it says.
    static func times(in text: String, most: Int) -> [String] {
        var seen = Set<String>()
        // A time too large to count in seconds is no choice.
        let all = text.matches(of: /\((\d+:[0-5]\d(?::[0-5]\d)?)\)/).map { String($0.1) }.filter { seen.insert($0).inserted }
            .compactMap { time in seconds(time).map { (time, $0) } }
        guard all.count > most, most > 0 else { return all.map(\.0) }
        let timed = all.sorted { $0.1 < $1.1 }
        let first = timed[0].1, width = (timed[timed.count - 1].1 - first) / most + 1
        var windows = Set<Int>()
        return timed.filter { windows.insert(($0.1 - first) / width).inserted }.map(\.0)
    }

    /// A time's seconds, `m:ss` or `h:mm:ss`; nil when it does not fit a whole number.
    static func seconds(_ time: String) -> Int? {
        var total = 0
        for part in time.split(separator: ":") {
            guard let value = Int(part) else { return nil }
            let (scaled, over) = total.multipliedReportingOverflow(by: 60), (sum, past) = scaled.addingReportingOverflow(value)
            guard !over, !past else { return nil }
            total = sum
        }
        return total
    }

    /// The config's most time choices, times the whole multiples of its context this Mac's model has, at least once.
    static func timeChoices(contextSize: Int, limits: SummaryMacConfig.Apple) -> Int {
        limits.timeChoices * max(1, contextSize / limits.contextTokens)
    }

    /// Notes written so far: their whole points, a round's note by note, one not yet whole, or cut off, left out, and
    /// whether anything was written.
    static func notes(_ content: GeneratedContent) -> Notes {
        guard case .structure(let properties, _) = content.kind else { return Notes(points: [], began: content.kind != .null) }
        var arrays: [GeneratedContent] = []
        if let points = properties["points"] { arrays = [points] }
        else { while let note = properties["note\(arrays.count + 1)"] { arrays.append(note) } }
        guard !arrays.isEmpty else { return Notes(points: [], began: !properties.isEmpty) }
        return Notes(groups: arrays.map { array -> [NotePoint] in
            guard case .array(let items) = array.kind else { return [] }
            return items.compactMap { item in
                guard item.isComplete, case .structure(let fields, _) = item.kind, case .string(let time)? = fields["time"]?.kind,
                      case .string(let point)? = fields["point"]?.kind else { return nil }
                return NotePoint(time: time, point: point)
            }
        }, began: true)
    }

    private let operations: Operations
    private let limits: SummaryMacConfig.Apple

    init(limits: SummaryMacConfig.Apple, operations: Operations? = nil) {
        self.limits = limits
        self.operations = operations ?? Self.apple()
    }

    var engine: String { SummaryEngines.apple }
    var state: TextModelState { Self.state(operations.availability()) }

    var states: AsyncStream<TextModelState> {
        let availabilities = operations.availabilities
        return AsyncStream { continuation in
            let reading = Task {
                var last: TextModelState?
                for await availability in availabilities() where Self.state(availability) != last {
                    last = Self.state(availability)
                    continuation.yield(Self.state(availability))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
    }

    var maxRequestChars: Int { Self.maxRequestChars(contextSize: operations.contextSize(), limits: limits) }
    var languages: Set<String>? { operations.languages() }

    func answer(system: String, user: String) async -> Result<String, TextModelFailure> {
        let written = await generate(system, user, schema: nil, reserve: limits.responseTokens, { operations.write(system, user) }, began: { !$0.isEmpty })
        return written.flatMap { text in
            let answer = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return answer.isEmpty ? .failure(.empty) : .success(answer)
        }
    }

    func notes(system: String, user: String, maxPoints: Int, notes: [String]?) async -> Result<[NotePoint], TextModelFailure> {
        let most = Self.timeChoices(contextSize: operations.contextSize(), limits: limits)
        guard let schema = try? Self.schema(user: user, maxPoints: maxPoints, notes: notes, timeChoices: most) else { return .failure(.failed) }
        let written = await generate(system, user, schema: schema, reserve: limits.noteTokens, { operations.notes(system, user, schema, limits.noteTokens) },
                                     began: \.began)
        return written.flatMap { written in
            let groups = (written?.groups ?? []).map { $0.filter { !whiteSpaceTrimmed($0.point).isEmpty } }
            // A round goes on only with a group for every note it read, so no note is lost to a blank group or the cap.
            if let notes { return groups.count == notes.count && groups.allSatisfy { !$0.isEmpty } ? .success(groups.flatMap { $0 }) : .failure(.cut) }
            let kept = groups.flatMap { $0 }
            return kept.isEmpty ? .failure(.empty) : .success(kept)
        }
    }

    /// One request, after the state, the language and the counts with `reserve` kept for the answer allow it: the last of
    /// what `write` wrote, nil for none, or why there is none; `began` tells when the answer has begun, for an overflow.
    private func generate<Output>(_ system: String, _ user: String, schema: GenerationSchema?, reserve: Int, _ write: () -> any AsyncSequence<Output, any Error>,
                                  began: (Output) -> Bool) async -> Result<Output?, TextModelFailure> {
        switch state {
        case .ready: break
        case .off: return .failure(.off)
        case .downloading: return .failure(.downloading)
        case .unsupportedMac: return .failure(.unsupportedMac)
        case .call: return .failure(.call) // never Apple's own state
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(user)
        if Self.refuses(recognizer.languageHypotheses(withMaximum: 5), written: operations.languages(), limits: limits) {
            return .failure(.unsupportedLanguage)
        }
        // macOS 26.0 cannot count, so the character limit is the rule and the count only a guard: one it cannot make goes on.
        let counts = await operations.count(system, user, schema)
        if let refused = Self.room(counts, reserve: reserve, contextSize: operations.contextSize()) { return .failure(refused) }
        var last: Output?, begun = false
        do {
            try Task.checkCancellation()
            for try await written in write() {
                try Task.checkCancellation()
                last = written
                begun = begun || began(written)
            }
            // A stream may end without an error when its task is cancelled: what was written so far is not the answer.
            try Task.checkCancellation()
        } catch {
            return .failure(Self.failure(error, began: begun))
        }
        return .success(last)
    }

    /// Whether the counted request leaves `reserve` tokens of the context for the answer: the instructions alone over it
    /// are a template too long, and with the request and its schema, a request too long; a count not made says nothing.
    static func room(_ counts: (instructions: Int?, prompt: Int?, schema: Int?), reserve: Int, contextSize: Int) -> TextModelFailure? {
        guard let instructions = counts.instructions else { return nil }
        if instructions + reserve > contextSize { return .instructionsTooLong }
        guard let prompt = counts.prompt else { return nil }
        return instructions + prompt + (counts.schema ?? 0) + reserve > contextSize ? .tooLong : nil
    }

    static func state(_ availability: SystemLanguageModel.Availability) -> TextModelState {
        switch availability {
        case .available: .ready
        case .unavailable(.appleIntelligenceNotEnabled): .off
        case .unavailable(.modelNotReady): .downloading
        case .unavailable: .unsupportedMac // deviceNotEligible, and a reason this version does not know
        }
    }

    /// The config's limit, times the whole multiples of its context this Mac's model has, at least once.
    static func maxRequestChars(contextSize: Int, limits: SummaryMacConfig.Apple) -> Int {
        limits.maxRequestChars * max(1, contextSize / limits.contextTokens)
    }

    /// Whether to refuse a request's language: only when the recognizer is sure of one the model does not write and gives
    /// none it writes a fair chance, so a short call it cannot tell apart, such as Spanish read as Catalan, goes on.
    static func refuses(_ hypotheses: [NLLanguage: Double], written: Set<String>, limits: SummaryMacConfig.Apple) -> Bool {
        func writes(_ language: NLLanguage) -> Bool { written.contains(Locale.Language(identifier: language.rawValue).languageCode?.identifier ?? "") }
        guard let top = hypotheses.max(by: { $0.value < $1.value }), top.value >= limits.languageRefuseConfidence, !writes(top.key)
        else { return false }
        return !hypotheses.contains { writes($0.key) && $0.value >= limits.languageSupportedFloor }
    }

    /// The failure of an error the model threw; one this version does not know, a cancellation included, is `failed`. The
    /// context running out before any of the answer came is the request's length (`tooLong`), after it the answer's (`cut`).
    static func failure(_ error: any Error, began: Bool) -> TextModelFailure {
        let overflow: TextModelFailure = began ? .cut : .tooLong
        if #available(macOS 27, *) {
            switch error {
            case LanguageModelError.contextSizeExceeded: return overflow
            case LanguageModelError.guardrailViolation, LanguageModelError.refusal: return .refused
            case LanguageModelError.unsupportedLanguageOrLocale: return .unsupportedLanguage
            case LanguageModelError.rateLimited, LanguageModelSession.Error.concurrentRequests: return .busy
            case SystemLanguageModel.Error.assetsUnavailable: return .downloading
            case is LanguageModelError, is LanguageModelSession.Error: return .failed
            default: break
            }
        }
        switch error as? LanguageModelSession.GenerationError {
        case .exceededContextWindowSize: return overflow
        case .guardrailViolation, .refusal: return .refused
        case .unsupportedLanguageOrLocale: return .unsupportedLanguage
        case .assetsUnavailable: return .downloading
        case .rateLimited, .concurrentRequests: return .busy
        default: return .failed
        }
    }
}
