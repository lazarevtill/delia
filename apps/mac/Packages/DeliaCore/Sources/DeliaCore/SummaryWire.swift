// Spec: docs/specs/summary.md
// What a summary request looks like on the wire (R4, R5), what its answer means (R6), which base URLs an engine may have
// (R7) and what a typed base does to its key (R12), with `shared/config/summary.json` read whole.

import Foundation

/// R4, R5: the wire formats an engine speaks.
public enum EngineProtocol: String, Codable, Sendable { case anthropic, openai, responses }

/// `shared/config/summary.json`.
public struct SummaryConfig: Sendable, Decodable {
    /// An engine the user can choose: its protocol, default base URL and model, whether it needs a key (`required` or
    /// `optional`) and the most characters a request's user text may hold (R3).
    public struct Preset: Sendable, Decodable {
        public var id: String, `protocol`: EngineProtocol, baseUrl: String, model: String, key: String, maxRequestChars: Int
        /// A model filled only on a first explicit choice, and the provider's page for creating a key.
        public var firstModel: String?, keyPage: String?
        public var modelChoices: [String]?

        /// R5 R7: use an already validated base. Only the HTTPS authority can differ in case
        /// or spell out the default port. The API path stays case-sensitive.
        public func isProviderBase(_ base: String) -> Bool {
            if base == baseUrl { return true }
            let scheme = "https://"
            guard base.hasPrefix(scheme) else { return false }
            let rest = base.dropFirst(scheme.count), authority = rest.prefix { $0 != "/" }
            guard authority.utf8.allSatisfy({ $0 < 128 }) else { return false }
            let host = authority.hasSuffix(":443") ? authority.dropLast(4) : authority
            return scheme + host.lowercased() + rest.dropFirst(authority.count) == baseUrl
        }

        /// Gate Responses on both the preset address and a supported model. An edited gateway
        /// can use the same model names and support only Chat Completions.
        public func wireProtocol(base: String, model: String) -> EngineProtocol {
            self.protocol == .openai && modelChoices?.contains(model) == true && isProviderBase(base) ? .responses : self.protocol
        }
    }
    public struct Anthropic: Sendable, Decodable {
        public struct Fallback: Sendable, Decodable { public var beta: String, value: String, models: [String] }
        public var path: String, version: String, maxTokens: Int, effort: String, fallback: Fallback
    }
    public struct OpenAI: Sendable, Decodable { public var path, responsesPath: String }
    public struct Mailto: Sendable, Decodable { public var maxChars: Int, subjectLabels: [String] }
    public struct Check: Sendable, Decodable { public var system: String, user: String }
    /// R27: the title request: its system text, `{0}` a language of `languages` by its code, the labels and the limit of
    /// `cleanTitle`, and its own deadline.
    public struct Title: Sendable, Decodable {
        public var system: String, languages: [String: String], labels: [String], maxChars: Int, requestSeconds: Double
    }
    /// R29: the engine that writes on this computer, the program of R28, which is no preset: its id, its address before a
    /// start's port goes after its host, its AI, the longest request's user text and a request's own limit, from the moment it
    /// holds the program.
    public struct OnThisComputer: Sendable, Decodable {
        public var id: String, `protocol`: EngineProtocol, baseUrl: String, model: String, maxRequestChars: Int, requestSeconds: Double
    }
    public var presets: [Preset], onThisPc: OnThisComputer, anthropic: Anthropic, openai: OpenAI, partShare: Double, detailChars: Int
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

/// R28. Send to the port held by this run, using the same script filter in the app and in hardware trials.
public func localWireRequest(_ request: EngineRequest, port: Int, key: String, config: SummaryConfig,
                             scripts: [[ClosedRange<Unicode.Scalar>]]) -> WireRequest? {
    guard var base = URLComponents(string: config.onThisPc.baseUrl) else { return nil }
    base.port = port
    guard let address = base.string else { return nil }
    return wireRequest(request, engine: config.onThisPc.protocol, base: address, model: config.onThisPc.model, key: key, config: config,
                       grammar: scriptGrammar(request.system + "\n" + request.user, scripts: scripts))
}

/// R4, R5: `request` for an engine of `engine` at `base` with `model`, its key when it has one; R28: llama.cpp's `grammar`
/// goes in `extra_params` for the bundled server alone.
public func wireRequest(_ request: EngineRequest, engine: EngineProtocol, base: String, model: String, key: String?,
                        config: SummaryConfig, grammar: String? = nil) -> WireRequest {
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
    case .responses:
        path = config.openai.responsesPath
        if let key { headers["authorization"] = "Bearer " + key }
        body["instructions"] = request.system
        body["input"] = request.user
        body["store"] = false
        if let grammar { body["extra_params"] = ["grammar": grammar] }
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
        switch object["stop_reason"] as? String {
        case "refusal": return fail(.refused)
        case "max_tokens", "model_context_window_exceeded", "server_timeout", "pause_turn": return fail(.cut)
        case "end_turn", "stop_sequence": break
        default: return fail(.invalid)
        }
        guard object["role"] == nil || object["role"] as? String == "assistant",
              let blocks = object["content"] as? [[String: Any]] else { return fail(.invalid) }
        var answer = ""
        for block in blocks {
            switch block["type"] as? String {
            case "thinking", "redacted_thinking": continue
            case "text":
                guard let part = block["text"] as? String else { return fail(.invalid) }
                answer += part
            default: return fail(.invalid)
            }
        }
        text = answer
    case .responses:
        switch responseText(object) {
        case .success(let answer): text = answer
        case .failure(let reason): return fail(reason)
        }
    case .openai:
        guard let choice = (object["choices"] as? [Any])?.first as? [String: Any] else { return fail(.invalid) }
        let message = choice["message"] as? [String: Any]
        if let refusal = message?["refusal"] as? String, !whiteSpaceTrimmed(refusal).isEmpty { return fail(.refused) }
        switch choice["finish_reason"] as? String {
        case "content_filter": return fail(.refused)
        case "length": return fail(.cut)
        case "stop", "eos_token", "stop_sequence": break
        case nil where choice["finish_reason"] == nil: break // Some compatible servers omit the field.
        default: return fail(.invalid)
        }
        guard let message, message["role"] == nil || message["role"] as? String == "assistant",
              let content = message["content"] as? String else { return fail(.invalid) }
        text = content
    }
    let trimmed = whiteSpaceTrimmed(text)
    return trimmed.isEmpty ? fail(.empty) : .success(trimmed)
}

/// R6: accept only final assistant text from a completed response. Reasoning and progress
/// messages can precede the answer. Never save a partial, filtered or refused answer.
private func responseText(_ response: [String: Any]) -> Result<String, EngineFailure> {
    switch response["status"] as? String {
    case "incomplete":
        let reason = (response["incomplete_details"] as? [String: Any])?["reason"] as? String
        return .failure(reason == "content_filter" ? .refused : .cut)
    case "failed": return .failure(.server)
    case "completed": break
    default: return .failure(.invalid)
    }
    guard let output = response["output"] as? [[String: Any]] else { return .failure(.invalid) }
    var messages: [String] = []
    for item in output {
        guard let type = item["type"] as? String else { return .failure(.invalid) }
        if type == "reasoning" { continue }
        guard type == "message", item["role"] as? String == "assistant" else { return .failure(.invalid) }
        if item["status"] as? String == "incomplete" { return .failure(.cut) }
        guard item["status"] as? String == "completed", let blocks = item["content"] as? [[String: Any]] else { return .failure(.invalid) }
        let commentary = item["phase"] as? String == "commentary"
        if let phase = item["phase"], !(phase is NSNull), !commentary, phase as? String != "final_answer" {
            return .failure(.invalid)
        }
        var text = ""
        for block in blocks {
            if block["type"] as? String == "refusal" { return .failure(.refused) }
            guard block["type"] as? String == "output_text", let value = block["text"] as? String else { return .failure(.invalid) }
            if !commentary { text += value }
        }
        if !commentary { messages.append(text) }
    }
    return .success(messages.joined(separator: "\n"))
}

/// R28: `run.scripts` of `shared/config/llama-server.json`, the letters of each script by its name.
public struct LlamaScripts: Decodable, Sendable {
    public struct Run: Decodable, Sendable { public var scripts: [String: [String]] }
    public var run: Run
    /// Each script's ranges, in the order of the scripts' names, as Windows reads the table; nil when a range does not read.
    public var ranges: [[ClosedRange<Unicode.Scalar>]]? {
        let read = run.scripts.keys.sorted().map { run.scripts[$0, default: []].map(scriptRange) }
        return read.allSatisfy { $0.allSatisfy { $0 != nil } } ? read.map { $0.compactMap { $0 } } : nil
    }
}

/// R28: one range of a script's letters as `run.scripts` writes it, `0900-097F`; nil when it is not two code points in
/// hexadecimal, the first not after the second.
public func scriptRange(_ text: String) -> ClosedRange<Unicode.Scalar>? {
    let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, let from = UInt32(parts[0], radix: 16).flatMap(Unicode.Scalar.init),
          let to = UInt32(parts[1], radix: 16).flatMap(Unicode.Scalar.init), from <= to else { return nil }
    return from...to
}

/// R28: the grammar, in llama.cpp's GBNF, under which the program on this Mac writes its answer: any text without a character
/// of a script of `scripts` that `request` has no letter of, but those `request` has, as a digit or a sign of its block, as a
/// small model otherwise slips a word of a script the call never used into its answer; nil when the request has a letter of
/// each.
public func scriptGrammar(_ request: String, scripts: [[ClosedRange<Unicode.Scalar>]]) -> String? {
    func within(_ c: Unicode.Scalar, _ ranges: [ClosedRange<Unicode.Scalar>]) -> Bool { ranges.contains { $0.contains(c) } }
    func point(_ c: Unicode.Scalar) -> String {
        c.value <= 0xFFFF ? "\\u" + String(format: "%04X", c.value) : "\\U" + String(format: "%08X", c.value)
    }
    // The table is ordered by script name. Check each distinct scalar that could belong to
    // one of its ranges once, even if the whole transcript repeats the same alphabet.
    guard let first = scripts.joined().lazy.map(\.lowerBound).min() else { return nil }
    let present = Set(request.unicodeScalars.lazy.filter { $0 >= first })
    let letters = present.filter(\.properties.isAlphabetic)
    let leftOut = scripts.filter { ranges in !letters.contains { within($0, ranges) } }.flatMap { $0 }
    guard !leftOut.isEmpty else { return nil }
    let notThese = leftOut.map { point($0.lowerBound) + "-" + point($0.upperBound) }.joined()
    // What the request itself writes from those blocks, a digit or a sign, it may write back.
    let kept = present.filter { within($0, leftOut) }.sorted().map(point).joined()
    return kept.isEmpty ? "root ::= [^\(notThese)]*" : "root ::= ([^\(notThese)] | [\(kept)])*"
}
