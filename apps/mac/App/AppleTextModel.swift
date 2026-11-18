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
        /// The tokens of the instructions and of the request; nil where this macOS cannot count, or the count fails.
        var count: @Sendable (_ system: String, _ user: String) async -> (instructions: Int?, prompt: Int?)
        /// The answer as it is written: the whole text so far after each part.
        var write: @Sendable (_ system: String, _ user: String) -> any AsyncSequence<String, any Error>
    }

    static func apple(_ model: SystemLanguageModel = .default) -> Operations {
        Operations(
            availability: { model.availability },
            // Observations yields after a change; withObservationTracking's onChange runs before it, with the old value.
            availabilities: { Observations { model.availability } },
            contextSize: { model.contextSize },
            languages: { Set(model.supportedLanguages.compactMap { $0.languageCode?.identifier }) },
            count: { system, user in
                guard #available(macOS 26.4, *) else { return (nil, nil) }
                let instructions = try? await model.tokenCount(for: Instructions(system))
                let prompt = try? await model.tokenCount(for: Prompt(user))
                return (instructions, prompt)
            },
            // A session for this request alone, and no maximumResponseTokens: an answer cut short would end without an error.
            write: { system, user in LanguageModelSession(model: model, instructions: system).streamResponse(to: user).map { $0.content } })
    }

    private let operations: Operations
    private let limits: SummaryMacConfig.Apple

    init(limits: SummaryMacConfig.Apple, operations: Operations = apple()) {
        self.limits = limits
        self.operations = operations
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
        let counts = await operations.count(system, user), contextSize = operations.contextSize()
        if let instructions = counts.instructions, instructions + limits.responseTokens > contextSize { return .failure(.instructionsTooLong) }
        if let instructions = counts.instructions, let prompt = counts.prompt,
           instructions + prompt + limits.responseTokens > contextSize { return .failure(.tooLong) }
        var text = "", began = false
        do {
            try Task.checkCancellation()
            for try await written in operations.write(system, user) {
                try Task.checkCancellation()
                text = written
                began = began || !written.isEmpty
            }
            // A stream may end without an error when its task is cancelled: the text so far is not the answer.
            try Task.checkCancellation()
        } catch {
            return .failure(Self.failure(error, began: began))
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .failure(.empty) : .success(text)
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
