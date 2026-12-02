// Spec: docs/specs/summary.md
// What a summary request looks like on the wire (R4, R5), what its answer means (R6), which base URLs an engine may have
// (R7) and what a typed base does to its key (R12), with `shared/config/summary.json` read whole.

import Foundation

/// R4, R5: the two protocols an engine speaks.
public enum EngineProtocol: String, Codable, Sendable { case anthropic, openai }

/// `shared/config/summary.json`.
public struct SummaryConfig: Sendable, Decodable {
    /// An engine the user can choose: its protocol, default base URL and model, whether it needs a key (`required` or
    /// `optional`) and the most characters a request's user text may hold (R3).
    public struct Preset: Sendable, Decodable {
        public var id: String, `protocol`: EngineProtocol, baseUrl: String, model: String, key: String, maxRequestChars: Int
    }
    public struct Anthropic: Sendable, Decodable {
        public struct Fallback: Sendable, Decodable { public var beta: String, value: String, models: [String] }
        public var path: String, version: String, maxTokens: Int, effort: String, fallback: Fallback
    }
    public struct OpenAI: Sendable, Decodable { public var path: String }
    public struct Mailto: Sendable, Decodable { public var maxChars: Int, subjectLabels: [String] }
    public struct Check: Sendable, Decodable { public var system: String, user: String }
    /// R27: the title request: its system text, `{0}` a language of `languages` by its code, the labels and the limit of
    /// `cleanTitle`, and its own deadline.
    public struct Title: Sendable, Decodable {
        public var system: String, languages: [String: String], labels: [String], maxChars: Int, requestSeconds: Double
    }
    public var presets: [Preset], anthropic: Anthropic, openai: OpenAI, partShare: Double, detailChars: Int
    /// R2: the share of a transcript's letters that must be Cyrillic for a run to name Russian as its language.
    public var cyrillicShare: Double
    public var requestSeconds: Double, maxAnswerBytes: Int, mailto: Mailto, customTemplates: TemplateLimits, check: Check
    public var prompt: SummaryPrompt
    /// R23: the longest name a speaker name suggestion may give.
    public var speakerNameMaxChars: Int
    /// R24: how many times an automatic run of a note changed meanwhile runs again, each time the note becomes ready.
    public var autoRetries: Int
    public var title: Title
}

extension SummaryConfig {
    /// What the Mac's launch requires: `partShare` and `cyrillicShare` over 0 and at most 1 (R2, R3), and a `prompt.named`, when
    /// there is one, that holds `{0}`, the place of the language's name (R2).
    public func validate() throws {
        guard partShare > 0, partShare <= 1, cyrillicShare > 0, cyrillicShare <= 1, prompt.named?.contains("{0}") != false else {
            throw CaptureRuleError.invalid
        }
    }
}

/// R7: why a base URL is refused.
public enum EngineURLError: String, Error, Sendable { case invalid, scheme, userinfo, query, insecure }

/// R7: the base URL as it is used, trimmed, its scheme in lower case and no slash at the end; or why it is refused: not a
/// URL with a host, a scheme other than `https`, or `http` to a host outside this computer and the user's own network, a
/// user name or password, or a query or fragment.
public func engineBase(_ text: String) -> Result<String, EngineURLError> {
    let text = whiteSpaceTrimmed(text)
    if text.contains("#") { return .failure(.query) }
    guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
          text.lowercased().hasPrefix(scheme + "://") else { return .failure(.invalid) }
    if parts.user != nil || parts.password != nil { return .failure(.userinfo) }
    if parts.query != nil { return .failure(.query) }
    guard let host = parts.host, !host.isEmpty else { return .failure(.invalid) }
    switch scheme {
    case "https": break
    case "http" where isLocalHost(host): break
    case "http": return .failure(.insecure)
    default: return .failure(.scheme)
    }
    var base = scheme + text.dropFirst(scheme.count)
    while base.hasSuffix("/") { base.removeLast() }
    return .success(base)
}

/// R12: the host of a base URL R7 takes, in lower case: the one an engine's key is saved for.
public func engineHost(_ base: String) -> String? {
    guard case .success(let base) = engineBase(base) else { return nil }
    return URLComponents(string: base)?.host?.lowercased()
}

/// R12: an engine's base URL typed over `before`: the base as kept, empty when the text is blank, and whether the key goes
/// first because the host is another one; or why R7 refuses it.
public func editedBase(before: String, typed: String) -> Result<(base: String, dropKey: Bool), EngineURLError> {
    var base = ""
    if !whiteSpaceTrimmed(typed).isEmpty {
        switch engineBase(typed) {
        case .success(let taken): base = taken
        case .failure(let error): return .failure(error)
        }
    }
    return .success((base, engineHost(before) != engineHost(base)))
}

/// One request on the wire: where it goes, its headers in lower case and its JSON body. It carries the engine's key, so it
/// is never written to a log.
public struct WireRequest: Sendable {
    public var url: String, headers: [String: String], body: Data
}

/// R4, R5: `request` for an engine of `engine` at `base` with `model`, its key when it has one.
public func wireRequest(_ request: EngineRequest, engine: EngineProtocol, base: String, model: String, key: String?,
                        config: SummaryConfig) -> WireRequest {
    var headers = ["content-type": "application/json"], body: [String: Any] = ["model": model], path: String
    switch engine {
    case .anthropic:
        let anthropic = config.anthropic
        path = anthropic.path; headers["anthropic-version"] = anthropic.version
        if let key { headers["x-api-key"] = key }
        body["max_tokens"] = anthropic.maxTokens; body["system"] = request.system
        body["messages"] = [["role": "user", "content": request.user]]
        if !anthropic.effort.isEmpty { body["output_config"] = ["effort": anthropic.effort] }
        if anthropic.fallback.models.contains(model) { headers["anthropic-beta"] = anthropic.fallback.beta; body["fallbacks"] = anthropic.fallback.value }
    case .openai:
        path = config.openai.path
        if let key { headers["authorization"] = "Bearer " + key }
        body["messages"] = [["role": "system", "content": request.system], ["role": "user", "content": request.user]]
    }
    // Strings, numbers, arrays and objects only: it always serializes.
    return WireRequest(url: base + path, headers: headers,
                       body: try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]))
}

/// R6, R8: why an answer is no summary.
public enum EngineFailure: String, Error, Sendable {
    case refused, cut, empty, invalid, redirect, unauthorized, notFound, rateLimited, server, rejected, timeout, tooLarge, network, insecure
}

/// R6: a failure with the engine's own message, if it gave one, its key masked and cut to `detailChars`.
public struct EngineRefusal: Error, Sendable, Equatable {
    public var failure: EngineFailure, detail: String?
    public init(failure: EngineFailure, detail: String?) { self.failure = failure; self.detail = detail }
}

/// R6: the text of an answer, or why there is none. The engine's message is `error.message` of a JSON body, trimmed, every
/// copy of `key` replaced by `***`, then cut to `detailChars` characters; nothing else of the body is kept. A message that,
/// masked, still holds the whole key is dropped (R6's Mac line).
public func engineAnswer(status: Int, body: Data, engine: EngineProtocol, key: String?, detailChars: Int) -> Result<String, EngineRefusal> {
    let json = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])
    let object = json as? [String: Any]
    var detail = ((object?["error"] as? [String: Any])?["message"] as? String).map(whiteSpaceTrimmed)
    if let key, !key.isEmpty {
        detail = detail?.replacingOccurrences(of: key, with: "***")
        if detail?.contains(key) == true { detail = nil } // as `sk-sk-***` masked for the key `sk-***`
    }
    detail = detail.flatMap { $0.isEmpty ? nil : String(String.UnicodeScalarView($0.unicodeScalars.prefix(detailChars))) }
    let fail = { (failure: EngineFailure) in Result<String, EngineRefusal>.failure(EngineRefusal(failure: failure, detail: detail)) }
    switch status {
    case 200...299: break
    case 300...399: return fail(.redirect)
    case 401, 403: return fail(.unauthorized)
    case 404: return fail(.notFound)
    case 429: return fail(.rateLimited)
    case 500...: return fail(.server)
    default: return fail(.rejected)
    }
    guard let object else { return fail(.invalid) }
    let text: String
    switch engine {
    case .anthropic:
        guard let blocks = object["content"] as? [Any] else { return fail(.invalid) }
        text = blocks.compactMap { ($0 as? [String: Any]).flatMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil } }.joined()
        switch object["stop_reason"] as? String {
        case "refusal": return fail(.refused)
        case "max_tokens": return fail(.cut)
        default: break
        }
    case .openai:
        let choice = (object["choices"] as? [Any])?.first as? [String: Any], message = choice?["message"] as? [String: Any]
        if let refusal = message?["refusal"] as? String, !whiteSpaceTrimmed(refusal).isEmpty { return fail(.refused) }
        switch choice?["finish_reason"] as? String {
        case "content_filter": return fail(.refused)
        case "length": return fail(.cut)
        default: break
        }
        guard let content = message?["content"] as? String else { return fail(.invalid) }
        text = content
    }
    let trimmed = whiteSpaceTrimmed(text)
    return trimmed.isEmpty ? fail(.empty) : .success(trimmed)
}
