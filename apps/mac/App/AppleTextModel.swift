import Foundation
import FoundationModels
import NaturalLanguage
import Observation

/// Apple's on-device model, `SystemLanguageModel`: nothing it reads leaves this Mac (docs/platforms/mac.md, Apple's
/// on-device model). The only file that imports FoundationModels.
struct AppleTextModel: TextModel {
    private let model = SystemLanguageModel.default
    private let limits: SummaryMacConfig.Apple

    init(limits: SummaryMacConfig.Apple) { self.limits = limits }

    var state: TextModelState { Self.state(model.availability) }

    var states: AsyncStream<TextModelState> {
        // Observations yields after a change; withObservationTracking's onChange runs before it, with the old value.
        let model = model, observed = Observations { Self.state(model.availability) }
        return AsyncStream { continuation in
            let reading = Task {
                var last: TextModelState?
                for await state in observed where state != last {
                    last = state
                    continuation.yield(state)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
    }

    var maxRequestChars: Int { Self.maxRequestChars(contextSize: model.contextSize, limits: limits) }

    func answer(system: String, user: String) async -> Result<String, TextModelFailure> {
        switch state {
        case .ready: break
        case .off: return .failure(.off)
        case .downloading: return .failure(.downloading)
        case .unsupportedMac: return .failure(.unsupportedMac)
        }
        guard Self.writes(user, supports: { model.supportsLocale($0) }) else { return .failure(.unsupportedLanguage) }
        // macOS 26.0 cannot count, so the character limit is the rule and the count only a guard: one it cannot make goes on.
        if #available(macOS 26.4, *), let instructions = try? await model.tokenCount(for: Instructions(system)) {
            let prompt = (try? await model.tokenCount(for: Prompt(user))) ?? 0
            if let failure = Self.overflow(instructions: instructions, prompt: prompt, responseTokens: limits.responseTokens,
                                           contextSize: model.contextSize) { return .failure(failure) }
        }
        do {
            try Task.checkCancellation()
            // A session for this request alone, and no maximumResponseTokens: an answer cut short would end without an error.
            let text = try await LanguageModelSession(model: model, instructions: system).respond(to: user).content
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? .failure(.empty) : .success(text)
        } catch {
            return .failure(Self.failure(error))
        }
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

    /// Whether the model writes the language most of `text` is in; one the recognizer cannot tell goes on.
    static func writes(_ text: String, supports: (Locale) -> Bool) -> Bool {
        guard let language = NLLanguageRecognizer.dominantLanguage(for: text), language != .undetermined else { return true }
        return supports(Locale(identifier: language.rawValue))
    }

    /// Why a request does not fit before generating: the instructions with the answer's room alone, then with the request.
    static func overflow(instructions: Int, prompt: Int, responseTokens: Int, contextSize: Int) -> TextModelFailure? {
        if instructions + responseTokens > contextSize { return .instructionsTooLong }
        if instructions + prompt + responseTokens > contextSize { return .tooLong }
        return nil
    }

    /// The failure of an error the model threw; one this version does not know, a cancellation included, is `failed`.
    static func failure(_ error: any Error) -> TextModelFailure {
        if #available(macOS 27, *) {
            switch error {
            case LanguageModelError.contextSizeExceeded: return .cut
            case LanguageModelError.guardrailViolation, LanguageModelError.refusal: return .refused
            case LanguageModelError.unsupportedLanguageOrLocale: return .unsupportedLanguage
            case LanguageModelError.rateLimited, LanguageModelSession.Error.concurrentRequests: return .busy
            case SystemLanguageModel.Error.assetsUnavailable: return .downloading
            case is LanguageModelError, is LanguageModelSession.Error: return .failed
            default: break
            }
        }
        switch error as? LanguageModelSession.GenerationError {
        case .exceededContextWindowSize: return .cut
        case .guardrailViolation, .refusal: return .refused
        case .unsupportedLanguageOrLocale: return .unsupportedLanguage
        case .assetsUnavailable: return .downloading
        case .rateLimited, .concurrentRequests: return .busy
        default: return .failed
        }
    }
}
