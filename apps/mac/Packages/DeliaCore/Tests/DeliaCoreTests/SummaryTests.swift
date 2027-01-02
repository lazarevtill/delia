// Replays `shared/fixtures/summary/` request.json, protocol.json, url.json, model-choices.json and engine.json (docs/specs/summary.md,
// Fixtures) through the Mac's request builder and wire rules, each fixture read whole; `summary-closing/request.json` and
// `summary-language/request.json` through the builder, and `summary-language/language.json` through the transcript's language.
import DeliaCore
import Foundation
import Testing

private let shared = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared")
/// A fixture's bytes, once it has its shape.
private func fixture(_ name: String, _ shape: Shape) throws -> Data {
    try shaped(Data(contentsOf: shared.appending(path: "fixtures/summary").appending(path: name)), shape, name)
}
private func json(_ name: String, _ shape: Shape) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: fixture(name, shape)) as? [String: Any])
}
private func shippedConfig() throws -> SummaryConfig {
    try JSONDecoder().decode(SummaryConfig.self, from: Data(contentsOf: shared.appending(path: "config/summary.json")))
}

private struct RequestFixture: Decodable {
    struct Prompt: Decodable {
        let system, partSystem: String
        let closing, writtenClosing, named: String?
        let labels: SummaryPrompt.Labels
    }
    struct Note: Decodable { let title: String; let attendees: [String]?; let agenda: String?; let myNotes: String; let lines: [SummaryLine]; let summary: String? }
    struct Request: Decodable, Equatable { let system: String; let user: String }
    struct Final: Decodable { let system: String?; let user: String?; let error: String? }
    struct Expected: Decodable { let single: Request?; let parts: [Request]?; let final: Final?; let error: String? }
    struct Case: Decodable {
        let name: String; let instructions: String; let maxRequestChars: Int; let partShare: Double; let note: Note
        let answers: [String]?; let language: String?; let expected: Expected
    }
    let rules: [String]; let prompt: Prompt; let cases: [Case]
}

// spec: summary R1 R2 R3
@Test func requestsReplayEveryFixtureCase() throws {
    let f = try JSONDecoder().decode(RequestFixture.self, from: fixture("request.json", SummaryShapes.requests))
    #expect(f.rules == ["R1", "R2", "R3"] && f.prompt.closing == nil)
    try replay(f)
}

// spec: summary R2 R3: a summary's and a follow-up's system text ends with the closing line after the instructions, a part's request has none
@Test func requestsEndWithTheClosingLine() throws {
    let f = try JSONDecoder().decode(RequestFixture.self, from: shaped(Data(contentsOf: shared.appending(path: "fixtures/summary-closing/request.json")), SummaryShapes.requests, "request.json"))
    #expect(f.rules == ["R2", "R3"] && f.prompt.closing != nil)
    try replay(f)
}

// spec: summary R2 R3: a language named puts the named line in the closing line's place, and after every part's system text
@Test func requestsNameTheLanguageNamed() throws {
    let data = try Data(contentsOf: shared.appending(path: "fixtures/summary-language/request.json"))
    let f = try JSONDecoder().decode(RequestFixture.self, from: shaped(data, SummaryShapes.requests, "request.json"))
    #expect(f.rules == ["R2", "R3"] && f.prompt.closing != nil && f.prompt.writtenClosing != nil && f.prompt.named != nil)
    #expect(f.cases.contains { $0.language == nil } && f.cases.contains { $0.expected.parts != nil && $0.language != nil })
    try replay(f)
}

// spec: summary R1 R3: the limit counts scalar values, including line breaks and the speaker, in every section.
@Test func requestsUseTheScalarLimit() throws {
    let prompt = try shippedConfig().prompt
    let lines = [SummaryLine(speaker: "Ю", startMs: 0, text: "☀️"), SummaryLine(speaker: "Me", startMs: 1000, text: "e\u{301}")]
    let note = SummaryNote(title: "T", people: ["A"], agenda: "Цена", myNotes: "  1", lines: lines, summary: "🌍")
    let transcript = ["Ю (0:00): ☀️", "Me (0:01): e\u{301}"]
    let full = "Title: T\n\nAttendees: A\n\nAgenda:\nЦена\n\nMy notes:\n  1\n\nSummary:\n🌍\n\nTranscript:\n" + transcript.joined(separator: "\n")
    func plan(_ room: Int) throws -> SummaryPlan {
        try summaryPlan(note, instructions: "I", prompt: prompt, maxRequestChars: room, partShare: 0.8)
    }
    let count = full.unicodeScalars.count
    #expect(try plan(count) == .single(EngineRequest(system: prompt.systemText("I"), user: full)))
    #expect(try plan(count - 1) == .parts([transcript]))
}

/// Replay each request using the same optional closing lines as the shipped config.
private func replay(_ f: RequestFixture) throws {
    #expect(!f.cases.isEmpty)
    let prompt = SummaryPrompt(system: f.prompt.system, partSystem: f.prompt.partSystem, labels: f.prompt.labels, closing: f.prompt.closing,
                               writtenClosing: f.prompt.writtenClosing, named: f.prompt.named)
    for c in f.cases {
        let note = SummaryNote(title: c.note.title, people: c.note.attendees ?? [], agenda: c.note.agenda, myNotes: c.note.myNotes,
                               lines: c.note.lines, summary: c.note.summary, language: c.language)
        let request = { (r: EngineRequest) in RequestFixture.Request(system: r.system, user: r.user) }
        let plan: SummaryPlan
        do { plan = try summaryPlan(note, instructions: c.instructions, prompt: prompt, maxRequestChars: c.maxRequestChars, partShare: c.partShare) }
        catch { #expect(error.rawValue == c.expected.error, "\(c.name)"); continue }
        switch plan {
        case .single(let single): #expect(request(single) == c.expected.single, "\(c.name)")
        case .parts(let parts):
            let asked = parts.enumerated().map { partRequest(note, prompt: prompt, part: $1, $0 + 1, of: parts.count) }
            #expect(asked.map(request) == c.expected.parts, "\(c.name)")
            let final = try #require(c.expected.final, "\(c.name)")
            do {
                let last = try summaryFinal(note, instructions: c.instructions, prompt: prompt, answers: c.answers ?? [], maxRequestChars: c.maxRequestChars)
                #expect(last.system == final.system && last.user == final.user, "\(c.name)")
            } catch { #expect(error.rawValue == final.error, "\(c.name)") }
        }
    }
}

// spec: summary R3: `shared/fixtures/summary-halves/halves.json`: the two parts a part whose notes were cut is read again as
@Test func halvesReplayEveryFixtureCase() throws {
    struct Case: Decodable { let name: String; let lines: [String]; let expected: [[String]]? }
    struct Fixture: Decodable { let rules: [String]; let cases: [Case] }
    let shape = Shape.object(["rules": .list(.string), "cases": .list(.object(["name": .string, "lines": .list(.string), "expected": .null(.list(.list(.string)))]))])
    let data = try Data(contentsOf: shared.appending(path: "fixtures/summary-halves/halves.json"))
    let f = try JSONDecoder().decode(Fixture.self, from: shaped(data, shape, "halves.json"))
    #expect(f.rules == ["R3"] && !f.cases.isEmpty)
    for c in f.cases { #expect(halves(c.lines).map { [$0.first, $0.rest] } == c.expected, "\(c.name)") }
}

// spec: summary R3: the Mac's rounds over the parts' notes pack each note whole, a note longer than a part being a part of
// its own, at most `maxNotes` notes a part, separated by blank lines, and name the title and the part in each request
@Test func notesArePackedWholeForAnotherRound() throws {
    #expect(packed(["aaaa", "bb", "cc", "dddddddddd", "e"], maxChars: 7) == [["aaaa", "bb"], ["cc"], ["dddddddddd"], ["e"]])
    #expect(packed(["Привет", "мир"], maxChars: 10) == [["Привет", "мир"]], "Unicode characters, not bytes")
    #expect(packed([], maxChars: 10).isEmpty)
    #expect(packed(["aa", "bb", "cc"], maxChars: 6, separatorChars: 2) == [["aa", "bb"], ["cc"]])
    #expect(packed(["a", "b", "c", "d", "e"], maxChars: 100, maxUnits: 2) == [["a", "b"], ["c", "d"], ["e"]])
    var prompt = try shippedConfig().prompt
    prompt.partSystem = "Write notes on this part."
    let notes = [" Point one (0:05).\n", "Point two (1:10).", String(repeating: "x", count: 30)]
    let parts = mergeParts(notes: notes, maxRequestChars: 50, partShare: 0.8)
    #expect(parts == [["Point one (0:05).", "Point two (1:10)."], [notes[2]]])
    #expect(mergeParts(notes: notes, maxRequestChars: 50, partShare: 0.8, maxNotes: 1).count == 3)
    #expect(mergeRequests(title: "Plan", parts: parts, prompt: prompt, label: "Notes on the transcript, part {0} of {1}:") == [
        EngineRequest(system: "Write notes on this part.",
                      user: "Title: Plan\n\nNotes on the transcript, part 1 of 2:\nPoint one (0:05).\n\nPoint two (1:10)."),
        EngineRequest(system: "Write notes on this part.", user: "Title: Plan\n\nNotes on the transcript, part 2 of 2:\n" + notes[2]),
    ])
}

// spec: summary R2 R3: on the Mac a round names the language a run names too, after its system text with a blank line
@Test func aRoundNamesTheLanguageNamed() throws {
    var prompt = try shippedConfig().prompt
    prompt.partSystem = "Write notes on this part."
    let named = "Write in Spanish, whatever language the transcript is in."
    #expect(prompt.named?.replacingOccurrences(of: "{0}", with: "Spanish") == named, "the shipped line")
    let requests = mergeRequests(title: "Plan", parts: [["Uno."], ["Dos."]], prompt: prompt, label: "Part {0} of {1}:", language: "Spanish")
    #expect(requests.map(\.system) == Array(repeating: "Write notes on this part.\n\n" + named, count: 2))
    #expect(requests.map(\.user) == ["Title: Plan\n\nPart 1 of 2:\nUno.", "Title: Plan\n\nPart 2 of 2:\nDos."])
    #expect(mergeRequests(title: "Plan", parts: [["Uno."]], prompt: prompt, label: "Part {0} of {1}:").map(\.system) == ["Write notes on this part."])
}

// spec: summary R2: with no named line in the config, a language named leaves the closing line, and a part's text, as they are
@Test func withoutANamedLineTheClosingLineStays() throws {
    var prompt = try shippedConfig().prompt
    prompt.named = nil
    #expect(prompt.systemText("I", language: "Russian") == prompt.systemText("I") && prompt.systemText("I").hasSuffix("\n\n" + (prompt.closing ?? "")))
    #expect(prompt.partText("Russian") == prompt.partSystem)
}

// spec: summary R2 R3: the Mac's launch stops on a `partShare` or `cyrillicShare` not over 0 and at most 1, or a named line
// without `{0}`, the place of the language's name
@Test func aBadShareOrNamedLineStopsTheLaunch() throws {
    let shipped = try shippedConfig()
    try shipped.validate()
    for share in [0, -0.5, 1.1, .nan] {
        var config = shipped; config.cyrillicShare = share
        #expect(throws: CaptureRuleError.self, "cyrillicShare \(share)") { try config.validate() }
        config = shipped; config.partShare = share
        #expect(throws: CaptureRuleError.self, "partShare \(share)") { try config.validate() }
    }
    var config = shipped
    config.prompt.named = "Write in the language you were asked for."
    #expect(throws: CaptureRuleError.self) { try config.validate() }
    config.prompt.named = nil
    try config.validate() // a config with no named line names no language
}

// spec: summary R2: a transcript is told to be Russian by its letters, and no other language is told
@Test func transcriptLanguageReplaysEveryFixtureCase() throws {
    let data = try Data(contentsOf: shared.appending(path: "fixtures/summary-language/language.json"))
    let f = try #require(JSONSerialization.jsonObject(with: shaped(data, SummaryShapes.languages, "language.json")) as? [String: Any])
    let share = try #require(f["cyrillicShare"] as? Double), cases = try #require(f["cases"] as? [[String: Any]])
    #expect(f["rules"] as? [String] == ["R2"] && !cases.isEmpty)
    #expect(try shippedConfig().cyrillicShare == share, "the shipped share")
    for c in cases {
        let lines = try #require(c["lines"] as? [String]).map { SummaryLine(speaker: "Me", startMs: 0, text: $0) }
        #expect(transcriptLanguage(lines, cyrillicShare: share) == c["language"] as? String, "\(c["name"] ?? "")")
    }
}

// spec: summary R4 R5
@Test func wireRequestsReplayEveryFixtureCase() throws {
    let cases = try #require(json("protocol.json", SummaryShapes.wireProtocol)["requests"] as? [[String: Any]])
    #expect(!cases.isEmpty)
    for c in cases {
        let name = try #require(c["name"] as? String)
        var config = try shippedConfig()
        if let anthropic = c["anthropic"] {
            config.anthropic = try JSONDecoder().decode(SummaryConfig.Anthropic.self, from: JSONSerialization.data(withJSONObject: anthropic))
        }
        if let path = c["openaiPath"] as? String {
            if c["protocol"] as? String == "responses" { config.openai.responsesPath = path }
            else { config.openai.path = path }
        }
        let engine = try #require((c["protocol"] as? String).flatMap(EngineProtocol.init))
        let wire = wireRequest(EngineRequest(system: try #require(c["system"] as? String), user: try #require(c["user"] as? String)),
                               engine: engine, base: try #require(c["base"] as? String), model: try #require(c["model"] as? String),
                               key: c["key"] as? String, config: config)
        let expected = try #require(c["expected"] as? [String: Any])
        #expect(wire.url == expected["url"] as? String, "\(name)")
        #expect(wire.headers == expected["headers"] as? [String: String], "\(name)")
        let body = try #require(JSONSerialization.jsonObject(with: wire.body) as? NSDictionary)
        #expect(body == expected["body"] as? NSDictionary, "\(name)")
    }
}

// spec: summary R5 R12 R16. Compare the actual requests with the address the picker must preview.
@Test func providerChoicesUseTheExpectedEndpointAndKeepTypedNames() throws {
    struct Cases: Decodable {
        struct Row: Decodable { let id, base, endpoint, other: String, choices: [String] }
        let rules: [String], cases: [Row]
    }
    let shape = Shape.object(["rules": .list(.string), "cases": .list(.object([
        "id": .string, "base": .string, "choices": .list(.string), "endpoint": .string, "other": .string
    ]))])
    let rows = try JSONDecoder().decode(Cases.self, from: fixture("model-choices.json", shape))
    #expect(rows.rules == ["R5", "R12", "R16"])
    let config = try shippedConfig()
    #expect(rows.cases.map(\.id) == config.presets.filter { $0.modelChoices != nil }.map(\.id))
    for row in rows.cases {
        let preset = try #require(config.presets.first { $0.id == row.id })
        #expect(preset.baseUrl == row.base && preset.modelChoices == row.choices)
        #expect((preset.firstModel ?? preset.model) == row.choices.first)
        for model in row.choices + ["custom"] {
            let request = wireRequest(EngineRequest(system: "English", user: "Check"),
                                      engine: preset.wireProtocol(base: row.base, model: model), base: row.base,
                                      model: model, key: nil, config: config)
            #expect(request.url == (model == "custom" ? row.other : row.endpoint))
            if row.id == "anthropic" {
                let fallback = ["claude-opus-5-5", "claude-sonnet-5-5"].contains(model)
                let body = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
                #expect(body["model"] as? String == model)
                #expect(body["output_config"] as? [String: String] == ["effort": "medium"])
                #expect(body["fallbacks"] as? String == (fallback ? config.anthropic.fallback.value : nil))
                #expect(request.headers["anthropic-version"] == config.anthropic.version)
                #expect(request.headers["anthropic-beta"] == (fallback ? config.anthropic.fallback.beta : nil))
            }
        }
    }
}

// spec: summary R5 R12
@Test func responsesStayWithTheProviderAndModelsThatSupportThem() throws {
    let config = try shippedConfig()
    let openai = try #require(config.presets.first { $0.id == "openai" })
    let explicit = try #require(config.presets.first { $0.id == "responses" })
    #expect(explicit.baseUrl.isEmpty && explicit.model.isEmpty && explicit.key == "optional")
    #expect(explicit.wireProtocol(base: "http://127.0.0.1:11434/v1", model: "local") == .responses)
    let models = try #require(openai.modelChoices)
    #expect(config.openai.responsesPath == "/responses")
    #expect(models.first == openai.firstModel && models.contains("gpt-6.3-astra"))
    for model in models {
        #expect(openai.wireProtocol(base: openai.baseUrl, model: model) == .responses)
        #expect(openai.wireProtocol(base: "https://gateway.example.com/v1", model: model) == .openai)
        #expect(openai.wireProtocol(base: openai.baseUrl + "/other", model: model) == .openai)
        #expect(openai.wireProtocol(base: "https://API.openai.com:443/v1", model: model) == .responses)
        #expect(openai.wireProtocol(base: "https://API.openai.com:443/V1", model: model) == .openai)
        #expect(openai.wireProtocol(base: "https://api.openai.com:8443/v1", model: model) == .openai)
        for preset in config.presets where preset.id != openai.id {
            #expect(preset.wireProtocol(base: openai.baseUrl, model: model) == preset.protocol)
        }
    }
    #expect(openai.wireProtocol(base: openai.baseUrl, model: "gpt-3.5-turbo") == .openai)
}

// spec: summary R6
@Test func answersReplayEveryFixtureCase() throws {
    let cases = try #require(json("protocol.json", SummaryShapes.wireProtocol)["responses"] as? [[String: Any]])
    #expect(!cases.isEmpty)
    for c in cases {
        let name = try #require(c["name"] as? String), raw = try #require(c["body"])
        // A string is the raw text a server sent; any other value goes as JSON.
        let body = try (raw as? String).map { Data($0.utf8) } ?? JSONSerialization.data(withJSONObject: raw)
        let answer = engineAnswer(status: try #require(c["status"] as? Int), body: body,
                                  engine: try #require((c["protocol"] as? String).flatMap(EngineProtocol.init)),
                                  key: c["key"] as? String, detailChars: try #require(c["detailChars"] as? Int))
        let expected = try #require(c["expected"] as? [String: Any])
        switch answer {
        case .success(let text): #expect(text == expected["text"] as? String, "\(name)")
        case .failure(let refusal):
            #expect(refusal.failure.rawValue == expected["error"] as? String, "\(name)")
            #expect(refusal.detail == expected["detail"] as? String, "\(name)")
        }
    }
}

// spec: summary R6 (Mac line): the engine's message is masked, and one whose masked text still holds the whole key, as `sk-sk-***`
// does for the key `sk-***`, is dropped, so only the fixed failure is left
@Test func aMessageThatStillHoldsTheKeyAfterMaskingIsDropped() throws {
    func detail(_ message: String, key: String) -> String?? {
        let body = try! JSONSerialization.data(withJSONObject: ["error": ["message": message]])
        guard case .failure(let refusal) = engineAnswer(status: 401, body: body, engine: .openai, key: key, detailChars: 500) else { return .none }
        #expect(refusal.failure == .unauthorized)
        return .some(refusal.detail)
    }
    #expect(detail("sk-sk-***", key: "sk-***") == .some(nil))
    #expect(detail("Bad key sk-1, try another", key: "sk-1") == .some("Bad key ***, try another"))
    #expect(detail("Bad key", key: "sk-1") == .some("Bad key"))
}

// spec: summary R7
@Test func baseURLsReplayEveryFixtureCase() throws {
    let cases = try #require(json("url.json", SummaryShapes.urls)["cases"] as? [[String: Any]])
    #expect(!cases.isEmpty)
    for c in cases {
        let text = try #require(c["text"] as? String), expected = try #require(c["expected"] as? [String: String])
        switch engineBase(text) {
        case .success(let base): #expect(base == expected["base"], "\(text)")
        case .failure(let error): #expect(error.rawValue == expected["error"], "\(text)")
        }
    }
}

// spec: summary R12
@Test func typedBasesReplayEveryFixtureCase() throws {
    let cases = try #require(json("engine.json", SummaryShapes.engines)["cases"] as? [[String: Any]])
    #expect(!cases.isEmpty)
    for c in cases {
        let name = try #require(c["name"] as? String), expected = try #require(c["expected"] as? [String: Any])
        switch editedBase(before: try #require(c["before"] as? String), typed: try #require(c["text"] as? String)) {
        case .success(let edit):
            #expect(edit.base == expected["base"] as? String && edit.dropKey == expected["dropKey"] as? Bool, "\(name)")
        case .failure(let error): #expect(error.rawValue == expected["error"] as? String, "\(name)")
        }
    }
    #expect(engineHost("http://LOCALHOST:1234/v1") == "localhost" && engineHost("http://8.8.8.8") == nil)
}

// The shipped config reads whole, with the seven presets, the three templates and the two follow-ups R2 names, and R23's
// speakers follow-up apart from them, with its name limit, and the automatic run's retries and title request.
// spec: summary R2 R12 R23 R24 R27
@Test func theShippedConfigReadsWhole() throws {
    let config = try shippedConfig()
    #expect(config.presets.map(\.id) == ["anthropic", "openai", "litellm", "llamacpp", "ollama", "lmstudio", "custom", "responses"])
    #expect(config.prompt.templates.map(\.id) == ["general", "one-on-one", "standup"] && config.prompt.followUps.map(\.id) == ["actions", "email"])
    #expect(config.prompt.speakers?.id == "speakers" && config.prompt.speakers?.instructions.contains("None") == true && config.speakerNameMaxChars == 60)
    #expect(config.customTemplates == TemplateLimits(maxTemplates: 50, maxNameChars: 60, maxInstructionsChars: 8000))
    #expect(config.autoRetries == 2 && config.title.system.contains("{0}") && config.title.languages["ru"] == "Russian")
    #expect(config.title.labels.contains("título") && config.title.maxChars == 80 && config.title.requestSeconds == 120)
}

// spec: summary R1 R3 R6 R7: R1's, R3's, R6's and R7's trims take Unicode's White_Space only, as Windows' do: a zero-width space
// stays
@Test func aZeroWidthSpaceStaysInWhatIsTrimmed() throws {
    #expect(engineBase("\u{200B}https://api.openai.com/v1") == .failure(.invalid))
    #expect(engineAnswer(status: 200, body: Data(#"{"choices": [{"message": {"content": " \u200b "}}]}"#.utf8), engine: .openai, key: nil,
                         detailChars: 500) == .success("\u{200B}"))
    let refused = engineAnswer(status: 200, body: Data(#"{"choices": [{"message": {"content": "x", "refusal": "\u200b"}}]}"#.utf8),
                               engine: .openai, key: nil, detailChars: 500)
    #expect(refused == .failure(EngineRefusal(failure: .refused, detail: nil)))
    let prompt = try shippedConfig().prompt
    let note = SummaryNote(title: "T", agenda: "\u{200B}", myNotes: "", lines: [SummaryLine(speaker: "Me", startMs: 0, text: "Hi")], summary: "\u{200B}")
    guard case .single(let request) = try summaryPlan(note, instructions: "I", prompt: prompt, maxRequestChars: 4000, partShare: 0.8) else {
        Issue.record("not one request"); return
    }
    #expect(request.user == "Title: T\n\nAgenda:\n\u{200B}\n\nSummary:\n\u{200B}\n\nTranscript:\nMe (0:00): Hi")
    let last = try summaryFinal(note, instructions: "I", prompt: prompt, answers: ["\u{200B}"], maxRequestChars: 4000)
    #expect(last.user.hasSuffix("Part 1 of 1:\n\u{200B}"))
}

// spec: summary R28: a request to the program on this Mac carries llama.cpp's grammar, which keeps out the letters of a script the
// request never used, as Windows' does; the cases are Windows' own (`script_grammar`'s test)
@Test func theProgramOnThisMacWritesNoLetterOfAScriptItsRequestNeverUsed() throws {
    #expect(scriptRange("0900-097F") == "\u{900}"..."\u{97f}")
    #expect(scriptRange("20000-2FA1F") == "\u{20000}"..."\u{2fa1f}")
    for bad in ["097F-0900", "0900", "0900-", "x-097F", "D800-DBFF", ""] { #expect(scriptRange(bad) == nil, "\(bad)") }
    let scripts: [[ClosedRange<Unicode.Scalar>]] = [["\u{900}"..."\u{97f}"], ["\u{3040}"..."\u{30ff}", "\u{4e00}"..."\u{9fff}", "\u{20000}"..."\u{2fa1f}"]]
    // A Russian call: both scripts are left out of the answer, whichever range of one the request touches.
    #expect(scriptGrammar("Write in Russian.\n\nОбсудили релиз.", scripts: scripts)
            == #"root ::= [^\u0900-\u097F\u3040-\u30FF\u4E00-\u9FFF\U00020000-\U0002FA1F]*"#)
    // A call with a word in Hindi may answer with it; one with a kanji keeps the whole script.
    #expect(scriptGrammar("Обсудили चर्चा.", scripts: scripts) == #"root ::= [^\u3040-\u30FF\u4E00-\u9FFF\U00020000-\U0002FA1F]*"#)
    #expect(scriptGrammar("चर्चा 会議", scripts: scripts) == nil)
    #expect(scriptGrammar("anything", scripts: []) == nil)
    // A danda or a middle dot is no letter of its script, which stays left out but for them.
    #expect(scriptGrammar("Обсудили релиз । ・ ।", scripts: scripts)
            == #"root ::= ([^\u0900-\u097F\u3040-\u30FF\u4E00-\u9FFF\U00020000-\U0002FA1F] | [\u0964\u30FB])*"#)
    // The shipped table: every range reads, in the order of the scripts' names, as Windows reads it.
    let shipped = try JSONDecoder().decode(LlamaScripts.self, from: Data(contentsOf: shared.appending(path: "config/llama-server.json")))
    let ranges = try #require(shipped.ranges)
    #expect(ranges.count == shipped.run.scripts.count && ranges.count > 20)
    #expect(scriptGrammar("Обсудили релиз.", scripts: ranges)?.hasPrefix(#"root ::= [^\u0600-\u06FF"#) == true, "Arabic first")
}

// spec: summary R28. Script names do not put ranges in scalar order. Only an actual letter opens a block.
@Test func aLateLetterAndRepeatedSignsSurviveTheWholeLocalRequest() {
    let scripts: [[ClosedRange<Unicode.Scalar>]] = [[], ["\u{20000}"..."\u{2fa1f}"], ["A"..."Z"], ["0"..."9"]]
    let lines = String(repeating: "\u{20000} 30 ", count: 10_000)
    #expect(scriptGrammar(lines + "A", scripts: scripts) == #"root ::= ([^\u0030-\u0039] | [\u0030\u0033])*"#)
    #expect(scriptGrammar("", scripts: [[]]) == nil)
}

// spec: summary R28. The hardware test and the app use one request to the running program.
@Test func theMeasuredLocalRequestUsesTheConfiguredModelAndBothMessagesForItsGrammar() throws {
    var config = try shippedConfig()
    config.onThisPc.model = "measured"
    let scripts: [[ClosedRange<Unicode.Scalar>]] = [["\u{900}"..."\u{97f}"], ["\u{4e00}"..."\u{9fff}"]]
    let request = EngineRequest(system: "会議", user: "Обсудили релиз ।")
    let wire = try #require(localWireRequest(request, port: 55432, key: "", config: config, scripts: scripts))
    #expect(wire.url == "http://127.0.0.1:55432/v1/responses")
    let body = try #require(JSONSerialization.jsonObject(with: wire.body) as? [String: Any])
    #expect(body["model"] as? String == "measured")
    #expect(body["instructions"] as? String == request.system)
    #expect(body["input"] as? String == request.user)
    #expect(body["store"] as? Bool == false)
    #expect(body["messages"] == nil && body["grammar"] == nil)
    #expect((body["extra_params"] as? [String: String])?["grammar"] == #"root ::= ([^\u0900-\u097F] | [\u0964])*"#)
}

// spec: summary R5 R28. Ordinary server requests never carry local generation options.
@Test func aServerReceivesNoLocalModelOptions() throws {
    let config = try shippedConfig(), request = EngineRequest(system: "s", user: "Обсудили релиз.")
    for engine: EngineProtocol in [.openai, .responses, .anthropic] {
        let wire = wireRequest(request, engine: engine, base: "http://127.0.0.1:5000/v1", model: "", key: nil, config: config)
        let body = try #require(JSONSerialization.jsonObject(with: wire.body) as? [String: Any])
        #expect(body["grammar"] == nil && body["extra_params"] == nil)
    }
    let plain = try #require(localWireRequest(request, port: 5000, key: "", config: config, scripts: []))
    let body = try #require(JSONSerialization.jsonObject(with: plain.body) as? [String: Any])
    #expect(body["extra_params"] == nil)
}
