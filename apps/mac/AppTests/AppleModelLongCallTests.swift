// An hour-long call on Apple's on-device model (docs/specs/summary.md R3, docs/platforms/mac.md, Apple's on-device model):
// opt-in with DELIA_MODEL_TESTS=1, as it generates text on this Mac for minutes. It touches no audio and sends no input.
import DeliaCore
import Foundation
import Synchronization
import Testing

/// Apple's model, with each request it was asked counted and printed: its kind, its characters, the tokens of its
/// instructions and prompt, and its answer's characters and tokens, or its failure with what was written before it, then
/// that text, which is synthetic.
private final class Counted: TextModel {
    let model: any TextModel
    let operations: AppleTextModel.Operations
    /// The answer so far of the request being written.
    let written: Shared<String>
    let asked = Mutex<[String]>([])
    /// The most tokens a request held: its instructions, its prompt and its answer.
    let worst = Mutex(0)
    let prompt: SummaryPrompt
    init(_ model: any TextModel, operations: AppleTextModel.Operations, written: Shared<String>, prompt: SummaryPrompt) {
        self.model = model; self.operations = operations; self.written = written; self.prompt = prompt
    }
    var state: TextModelState { model.state }
    var states: AsyncStream<TextModelState> { model.states }
    var maxRequestChars: Int { model.maxRequestChars }
    func answer(system: String, user: String) async -> Result<String, TextModelFailure> {
        let number = asked.withLock { $0.append(user); return $0.count }
        let kind = !system.hasPrefix(prompt.partSystem) ? "final" : user.contains(prompt.labels.transcriptPart.prefix(16)) ? "part" : "merge"
        let counts = await operations.count(system, user, nil)
        written.value = ""
        let begun = ContinuousClock.now
        let result = await model.answer(system: system, user: user)
        let seconds = (ContinuousClock.now - begun).components.seconds, text = written.value
        let tokens = await operations.count("", text, nil).prompt
        let sum = (counts.instructions ?? 0) + (counts.prompt ?? 0) + (tokens ?? 0)
        worst.withLock { $0 = max($0, sum) }
        let outcome = switch result {
        case .success: "answer"
        case .failure(let failure): "failed \(failure.rawValue) after"
        }
        print("apple-long-call request \(number) \(kind) chars \(user.unicodeScalars.count) instructions \(counts.instructions ?? -1) "
              + "prompt \(counts.prompt ?? -1) \(outcome) chars \(text.unicodeScalars.count) tokens \(tokens ?? -1) sum \(sum) seconds \(seconds)")
        print("apple-long-call text \(number) <<<\n\(text)\n>>>")
        return result
    }
    func notes(system: String, user: String, maxPoints: Int) async -> Result<[NotePoint], TextModelFailure> {
        await model.notes(system: system, user: user, maxPoints: maxPoints)
    }
}

/// The answer as it is written, each text so far also kept in `written`.
private struct Recorded: AsyncSequence {
    let answer: any AsyncSequence<String, any Error>, written: Shared<String>
    struct AsyncIterator: AsyncIteratorProtocol {
        var answer: any AsyncIteratorProtocol<String, any Error>
        let written: Shared<String>
        mutating func next() async throws -> String? {
            let text = try await answer.next()
            if let text { written.value = text }
            return text
        }
    }
    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(answer: answer.makeAsyncIterator(), written: written) }
}

// spec: summary R3: a synthetic English transcript of 54,000 characters through the runner's requests on Apple's model, in
// the context this Mac's model has: it prints each request, then the parts, the rounds, the time and whether it fit
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_MODEL_TESTS"] == "1", "runs Apple's on-device model; DELIA_MODEL_TESTS=1"),
                 .timeLimit(.minutes(60)))
func anHourLongCallOnApplesModel() async throws { try await anHourLongCall(context: nil) }

// spec: summary R3: the same call as a Mac with a context of 4096 tokens (macOS 26) plans it: the limit and the token guard
// read 4096, while the model here still has its own, so each request's instructions, prompt and answer are counted against
// 4096 instead of running out
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_MODEL_TESTS"] == "1", "runs Apple's on-device model; DELIA_MODEL_TESTS=1"),
                 .timeLimit(.minutes(60)))
func anHourLongCallInA4096TokenContext() async throws { try await anHourLongCall(context: 4096) }

/// The hour-long call on Apple's model, with its context `context` tokens, or the model's own; it fails when no summary is
/// saved or a request's tokens, its answer's included, are more than that context.
@MainActor private func anHourLongCall(context: Int?) async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let mac = try JSONDecoder().decode(SummaryMacConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary-mac.json")))
    let config = try JSONDecoder().decode(SummaryConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary.json")))
    let apple = AppleTextModel.apple(pointChars: mac.apple.pointChars), written = Shared(""), size = context ?? apple.contextSize()
    var operations = apple
    operations.contextSize = { size }
    operations.write = { system, user in Recorded(answer: apple.write(system, user), written: written) }
    let model = Counted(AppleTextModel(limits: mac.apple, operations: operations), operations: apple, written: written, prompt: config.prompt)
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: model), runner = runtime.summaries
    let topics = ["the launch plan", "the pricing page", "the beta group", "the support rota", "the hiring plan", "the budget"]
    let people = ["Anna", "Sam", "Priya", "Leo"]
    var lines: [String] = [], chars = 0
    while chars < 54_000 {
        let i = lines.count, topic = topics[i % topics.count], person = people[i % people.count]
        let line = "About \(topic), \(person) said we should decide by week \(i % 12 + 1) and write down who does what next."
        lines.append(line); chars += line.count
    }
    let id = try await readySummaryNote(runtime, lines: lines, myNotes: "Launch on Thursday\nOne price for now")
    print("apple-long-call context \(size) of the model's \(apple.contextSize()) responseTokens \(mac.apple.responseTokens)")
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
