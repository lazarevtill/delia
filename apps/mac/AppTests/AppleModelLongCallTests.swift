// An hour-long call on Apple's on-device model (docs/specs/summary.md R3, docs/platforms/mac.md, Apple's on-device model):
// opt-in with DELIA_MODEL_TESTS=1, as it generates text on this Mac for minutes. It touches no audio and sends no input.
import DeliaCore
import Foundation
import Synchronization
import Testing

/// Apple's model, with each request it was asked counted.
private final class Counted: TextModel {
    let model: any TextModel
    let asked = Mutex<[String]>([])
    init(_ model: any TextModel) { self.model = model }
    var state: TextModelState { model.state }
    var states: AsyncStream<TextModelState> { model.states }
    var maxRequestChars: Int { model.maxRequestChars }
    func answer(system: String, user: String) async -> Result<String, TextModelFailure> {
        asked.withLock { $0.append(user) }
        return await model.answer(system: system, user: user)
    }
}

// spec: summary R3: a synthetic English transcript of 54,000 characters through the runner's requests on Apple's model:
// it prints the parts, the rounds, the time and whether it fit
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_MODEL_TESTS"] == "1", "runs Apple's on-device model; DELIA_MODEL_TESTS=1"),
                 .timeLimit(.minutes(60)))
func anHourLongCallOnApplesModel() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let shared = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/config/summary-mac.json")
    let mac = try JSONDecoder().decode(SummaryMacConfig.self, from: Data(contentsOf: shared))
    let model = Counted(AppleTextModel(limits: mac.apple))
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
    let begun = ContinuousClock.now
    runner.write(id, template: "general")
    await runner.runs[id]?.value
    let asked = model.asked.withLock { $0 }
    let parts = asked.filter { $0.contains("Transcript, part") }.count
    let rounds = asked.filter { $0.contains(mac.labels.notesPart.replacingOccurrences(of: "{0} of {1}:", with: "1 of")) }.count
    let fit = runner.problems[id] == nil && runner.saved[id] == 1
    print("apple-long-call chars \(chars) limit \(model.maxRequestChars) parts \(parts) rounds \(rounds) requests \(asked.count) "
          + "seconds \((ContinuousClock.now - begun).components.seconds) fit \(fit) problem \(runner.problems[id]?.code ?? "-")")
}
