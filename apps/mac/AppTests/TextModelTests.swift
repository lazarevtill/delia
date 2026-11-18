import Foundation
import FoundationModels
import Testing

/// The package root, where check-capture-controller.py puts `shared/config/`.
private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

private func appleLimits() throws -> SummaryMacConfig.Apple {
    try JSONDecoder().decode(SummaryMacConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary-mac.json"))).apple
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
}

// Off waits, downloading waits, and a Mac that cannot run it, or a reason this version does not know, does not.
// spec: summary R14
@Test func eachAvailabilityReasonIsAState() {
    #expect(AppleTextModel.state(.available) == .ready)
    #expect(AppleTextModel.state(.unavailable(.appleIntelligenceNotEnabled)) == .off)
    #expect(AppleTextModel.state(.unavailable(.modelNotReady)) == .downloading)
    #expect(AppleTextModel.state(.unavailable(.deviceNotEligible)) == .unsupportedMac)
}

// Each error Apple's model throws is one failure; the context running out while it writes is `cut`. A call in a language
// it cannot write, Russian on this macOS, is refused before anything is generated; one it cannot tell goes on.
// spec: summary R6
@Test func eachErrorIsAFailureAndALanguageItCannotWriteIsRefusedFirst() {
    typealias Generation = LanguageModelSession.GenerationError
    let context = Generation.Context(debugDescription: "")
    let generation: [(any Error, TextModelFailure)] = [
        (Generation.exceededContextWindowSize(context), .cut),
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
    for (error, failure) in generation { #expect(AppleTextModel.failure(error) == failure, "\(error)") }
    if #available(macOS 27, *) {
        let later: [(any Error, TextModelFailure)] = [
            (LanguageModelError.contextSizeExceeded(.init(contextSize: 4096, tokenCount: 4097, debugDescription: "")), .cut),
            (LanguageModelError.guardrailViolation(.init(debugDescription: "")), .refused),
            (LanguageModelError.refusal(.init(explanation: "", debugDescription: "")), .refused),
            (LanguageModelError.unsupportedLanguageOrLocale(.init(languageCode: "ru", debugDescription: "")), .unsupportedLanguage),
            (LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "")), .busy),
            (LanguageModelError.timeout(.init(debugDescription: "")), .failed),
            (SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "")), .downloading),
            (LanguageModelSession.Error.concurrentRequests, .busy),
            (LanguageModelSession.Error.transcriptMutationWhileResponding, .failed),
        ]
        for (error, failure) in later { #expect(AppleTextModel.failure(error) == failure, "\(error)") }
    }
    // The languages Apple's model writes on macOS 27.2 (docs/platforms/mac.md, Apple's on-device model).
    let written: Set<String> = ["en", "es", "de", "fr", "it", "pt", "nl", "da", "nb", "sv", "tr", "vi", "ja", "ko", "zh"]
    let supports = { (locale: Locale) in written.contains(locale.language.languageCode?.identifier ?? "") }
    func request(_ title: String, _ lines: String...) -> String { "Title: \(title)\n\nTranscript:\n" + lines.joined(separator: "\n") }
    #expect(!AppleTextModel.writes(request("Планирование релиза", "Анна (0:05): Давайте обсудим, что мы выпускаем в пятницу и кто отвечает за проверку.",
                                           "Борис (0:12): Я возьму проверку, а документацию допишем к четвергу."), supports: supports))
    #expect(AppleTextModel.writes(request("Release planning", "Anna (0:05): Let's go over what we ship on Friday and who checks it.",
                                          "Boris (0:12): I'll take the checks, and we finish the docs by Thursday."), supports: supports))
    #expect(AppleTextModel.writes(request("Planificación", "Ana (0:05): Repasemos qué lanzamos el viernes y quién lo revisa.",
                                          "Boris (0:12): Yo me encargo de revisarlo y terminamos la documentación el jueves."), supports: supports))
    #expect(AppleTextModel.writes("1 2 3", supports: { _ in false }))
}

// Before generating: the instructions alone with the room kept for the answer over the context are a template too long;
// with the request added and over, the request is too long.
// spec: summary R3
@Test func aRequestOverTheContextIsRefusedBeforeGenerating() {
    #expect(AppleTextModel.overflow(instructions: 2897, prompt: 0, responseTokens: 1200, contextSize: 4096) == .instructionsTooLong)
    #expect(AppleTextModel.overflow(instructions: 2896, prompt: 0, responseTokens: 1200, contextSize: 4096) == nil)
    #expect(AppleTextModel.overflow(instructions: 215, prompt: 2682, responseTokens: 1200, contextSize: 4096) == .tooLong)
    #expect(AppleTextModel.overflow(instructions: 215, prompt: 2681, responseTokens: 1200, contextSize: 4096) == nil)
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
