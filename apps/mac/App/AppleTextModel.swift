import DeliaCore
import Foundation
import FoundationModels
import NaturalLanguage
import Observation

/// Apple's on-device model, `SystemLanguageModel`: nothing it reads leaves this Mac (docs/platforms/mac.md, Apple's
/// on-device model). The only app file that imports FoundationModels.
struct AppleTextModel: TextModel {
    /// What the adapter asks of the model: Apple's own (`apple`), or a test's stand-ins.
    struct Operations: Sendable {
        var availability: @Sendable () -> SystemLanguageModel.Availability
        /// The availability when first read, then after each change.
        var availabilities: @Sendable () -> any AsyncSequence<SystemLanguageModel.Availability, Never>
        var contextSize: @Sendable () -> Int
        /// The codes of the languages the model writes, such as `es` and `zh`.
        var languages: @Sendable () -> Set<String>
        /// The tokens of the instructions and of the request, with the schema of its notes when given; nil where this macOS
        /// cannot count, or the count fails.
        var count: @Sendable (_ system: String, _ user: String, _ schema: GenerationSchema?) async -> (instructions: Int?, prompt: Int?)
        /// The answer as it is written: the whole text so far after each part.
        var write: @Sendable (_ system: String, _ user: String) -> any AsyncSequence<String, any Error>
        /// Notes guided by `schema`, of at most `maxTokens` tokens in all, as they are written: the whole points so far and
        /// whether any output came, after each part.
        var notes: @Sendable (_ system: String, _ user: String, _ schema: GenerationSchema, _ maxTokens: Int) -> any AsyncSequence<Notes, any Error>
    }

    /// Notes as they are written: the whole points so far, and whether the model wrote anything yet, a point not yet whole
    /// included, which tells an overflow `cut` from `tooLong`.
    struct Notes: Equatable, Sendable {
        var points: [NotePoint], began: Bool
    }

    static func apple(_ model: SystemLanguageModel = .default) -> Operations {
        Operations(
            availability: { model.availability },
            // Observations yields after a change; withObservationTracking's onChange runs before it, with the old value.
            availabilities: { Observations { model.availability } },
            contextSize: { model.contextSize },
            languages: { Set(model.supportedLanguages.compactMap { $0.languageCode?.identifier }) },
            count: { system, user, schema in
                guard #available(macOS 26.4, *) else { return (nil, nil) }
                let instructions = try? await model.tokenCount(for: Instructions(system))
                var prompt = try? await model.tokenCount(for: Prompt(user))
                if let schema, let counted = prompt { prompt = try? await counted + model.tokenCount(for: schema) } // it goes into the prompt
                return (instructions, prompt)
            },
            // A session for this request alone, and no maximumResponseTokens: an answer cut short would end without an error.
            write: { system, user in LanguageModelSession(model: model, instructions: system).streamResponse(to: user).map { $0.content } },
            // Guided notes show whether they were cut, so they may have maximumResponseTokens: the points cut off are dropped.
            notes: { system, user, schema, maxTokens in
                LanguageModelSession(model: model, instructions: system)
                    .streamResponse(to: user, schema: schema, options: GenerationOptions(maximumResponseTokens: maxTokens)).map { notes($0.rawContent) }
            })
    }

    /// Guided notes: one array `points` of at most `maxPoints` items, each a `time`, one of `times`, the times the request
    /// holds as it writes them (any text when it holds none), and a `point`. The decoder keeps to it. Neither has a pattern:
    /// this model refuses a pattern guide (`unsupportedGuide`), so a choice of times guides the time, and the request's
    /// maximumResponseTokens bounds the notes.
    static func notesSchema(maxPoints: Int, times: [String]) throws -> GenerationSchema {
        let time = times.isEmpty ? DynamicGenerationSchema(type: String.self) : DynamicGenerationSchema(name: "time", anyOf: times)
        let point = DynamicGenerationSchema(type: String.self)
        let item = DynamicGenerationSchema(name: "point", properties: [.init(name: "time", schema: time), .init(name: "point", schema: point)])
        let points = DynamicGenerationSchema(arrayOf: item, minimumElements: 1, maximumElements: maxPoints)
        return try GenerationSchema(root: DynamicGenerationSchema(name: "notes", properties: [.init(name: "points", schema: points)]), dependencies: [])
    }

    /// The times in parentheses `text` holds, `m:ss` or `h:mm:ss` as a transcript line or a note writes them, each once.
    static func times(in text: String) -> [String] {
        var seen = Set<String>()
        return text.matches(of: /\((\d+:[0-5]\d(?::[0-5]\d)?)\)/).map { String($0.1) }.filter { seen.insert($0).inserted }
    }

    /// Notes written so far: their whole points, one not yet whole, or cut off, left out, and whether anything was written.
    static func notes(_ content: GeneratedContent) -> Notes {
        guard case .structure(let properties, _) = content.kind else { return Notes(points: [], began: content.kind != .null) }
        guard case .array(let items)? = properties["points"]?.kind else { return Notes(points: [], began: !properties.isEmpty) }
        return Notes(points: items.compactMap { item in
            guard item.isComplete, case .structure(let fields, _) = item.kind, case .string(let time)? = fields["time"]?.kind,
                  case .string(let point)? = fields["point"]?.kind else { return nil }
            return NotePoint(time: time, point: point)
        }, began: true)
    }

    private let operations: Operations
    private let limits: SummaryMacConfig.Apple

    init(limits: SummaryMacConfig.Apple, operations: Operations? = nil) {
        self.limits = limits
        self.operations = operations ?? Self.apple()
    }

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

    func answer(system: String, user: String) async -> Result<String, TextModelFailure> {
        let written = await generate(system, user, schema: nil, { operations.write(system, user) }, began: { !$0.isEmpty })
        return written.flatMap { text in
            let answer = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return answer.isEmpty ? .failure(.empty) : .success(answer)
        }
    }

    func notes(system: String, user: String, maxPoints: Int) async -> Result<[NotePoint], TextModelFailure> {
        guard let schema = try? Self.notesSchema(maxPoints: maxPoints, times: Self.times(in: user)) else { return .failure(.failed) }
        let written = await generate(system, user, schema: schema, { operations.notes(system, user, schema, limits.responseTokens) }, began: \.began)
        return written.flatMap { notes in
            let kept = (notes?.points ?? []).filter { !whiteSpaceTrimmed($0.point).isEmpty }
            return kept.isEmpty ? .failure(.empty) : .success(kept)
        }
    }

    /// One request, after the state, the language and the counts allow it: the last of what `write` wrote, nil for none,
    /// or why there is none; `began` tells when the answer has begun, for an overflow.
    private func generate<Output>(_ system: String, _ user: String, schema: GenerationSchema?, _ write: () -> any AsyncSequence<Output, any Error>,
                                  began: (Output) -> Bool) async -> Result<Output?, TextModelFailure> {
        switch state {
        case .ready: break
        case .off: return .failure(.off)
        case .downloading: return .failure(.downloading)
        case .unsupportedMac: return .failure(.unsupportedMac)
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(user)
        if Self.refuses(recognizer.languageHypotheses(withMaximum: 5), written: operations.languages(), limits: limits) {
            return .failure(.unsupportedLanguage)
        }
        // macOS 26.0 cannot count, so the character limit is the rule and the count only a guard: one it cannot make goes on.
        let counts = await operations.count(system, user, schema), contextSize = operations.contextSize()
        if let instructions = counts.instructions, instructions + limits.responseTokens > contextSize { return .failure(.instructionsTooLong) }
        if let instructions = counts.instructions, let prompt = counts.prompt,
           instructions + prompt + limits.responseTokens > contextSize { return .failure(.tooLong) }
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
