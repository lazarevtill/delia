import DeliaCore
import Foundation
import Synchronization

/// `shared/config/summary-mac.json`: Apple's on-device model's limits and its settings pane, and the Mac's rounds for a
/// long call's notes (docs/platforms/mac.md, Apple's on-device model).
struct SummaryMacConfig: Decodable, Sendable {
    struct Apple: Decodable, Sendable {
        let contextTokens: Int
        let maxRequestChars: Int
        /// Room kept free for an answer; never a cap on it.
        let responseTokens: Int
        /// Apple's own instructions for a long call's parts and rounds, in place of `partSystem` (summary R3).
        let partSystem: String
        /// Apple's own instructions for a long call's rounds: a group of points for each note (summary R3).
        let roundSystem: String
        /// The most points one part's notes may hold, which the decoder keeps to.
        let notePoints: Int
        /// The most notes one round reads, and the points its notes may hold in all, `max(1, roundPoints / notes)` a note.
        let roundPoints: Int
        /// The most tokens a part's or a round's notes may write, and the room kept for them.
        let noteTokens: Int
        /// The most times a part's or a round's notes may choose from, for a context of `contextTokens`; more are thinned.
        let timeChoices: Int
        /// A request's language is refused only when the recognizer is this sure of one the model does not write…
        let languageRefuseConfidence: Double
        /// …and gives no language it writes this much.
        let languageSupportedFloor: Double
        let settingsUrl: String
        let settingsPath: String
    }
    struct Labels: Decodable, Sendable { let notesPart: String }
    /// The automatic summary's activity, named by `activityReason` (summary R24, ruling 4).
    struct Auto: Decodable, Sendable { let activityReason: String }
    let apple: Apple
    let auto: Auto
    let mergeRounds: Int
    let labels: Labels
    /// The page where a person gets a key, by engine: Claude's and ChatGPT's, opened only on a click (summary R12).
    let keyPages: [String: String]
}

/// Whether a model on this Mac can write now: `off`, `downloading` and, for On this Mac, `call` keep a run waiting,
/// `unsupportedMac` fails it (summary R28, R30).
enum TextModelState: Equatable, Sendable { case ready, off, downloading, unsupportedMac, call }

/// Why a model on this Mac wrote nothing; On this Mac's own: a call cut the request (`call`), its program is missing or
/// damaged (`program`), or it did not start on the processor either (`start`) (summary R28).
enum TextModelFailure: String, Error, Sendable {
    case off, downloading, unsupportedMac, unsupportedLanguage, tooLong, instructionsTooLong, refused, cut, empty, busy, failed
    case call, program, start
}

/// A model's state as it is set, and each change, for its readers (`TextModel.states`).
final class ModelStates: Sendable {
    private struct Box {
        var state: TextModelState
        var readers: [UUID: AsyncStream<TextModelState>.Continuation] = [:]
    }
    private let box: Mutex<Box>
    init(_ state: TextModelState) { box = Mutex(Box(state: state)) }
    var state: TextModelState { box.withLock { $0.state } }
    /// The state when it is first read, then each state after it changed; it ends when its reader is cancelled.
    var states: AsyncStream<TextModelState> {
        let (stream, continuation) = AsyncStream.makeStream(of: TextModelState.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in _ = self?.box.withLock { $0.readers.removeValue(forKey: id) } }
        box.withLock { box in
            box.readers[id] = continuation
            continuation.yield(box.state)
        }
        return stream
    }
    func set(_ state: TextModelState) {
        box.withLock { box in
            guard box.state != state else { return }
            box.state = state
            for reader in box.readers.values { reader.yield(state) }
        }
    }
}

/// One point of a part's or a round's notes: the time it first came up, as the transcript writes it, and one sentence.
struct NotePoint: Equatable, Sendable {
    let time: String, point: String
}

/// The notes Delia writes from the points, one line each, `- <point> (<time>)`, so each keeps one time (summary R3, R22).
/// Every run of white space in a point or its time, line breaks included, is one space, so nothing a point holds, such
/// as a label or a heading, stands on a line of its own in the last request.
func noteText(_ points: [NotePoint]) -> String {
    func oneLine(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    return points.map { "- " + oneLine($0.point) + " (" + oneLine($0.time) + ")" }.joined(separator: "\n")
}

/// A model that writes on this Mac: Apple's (`AppleTextModel`), or `FakeTextModel` in tests and check launches.
protocol TextModel: Sendable {
    /// The engine it is, as a saved answer and a run's problem name it: `apple` (summary R12).
    var engine: String { get }
    var state: TextModelState { get }
    /// The state when it is first read, then each state after it changed; it ends when its reader is cancelled.
    var states: AsyncStream<TextModelState> { get }
    /// The longest user text of a request, in Unicode characters (summary R3).
    var maxRequestChars: Int { get }
    /// The codes of the languages it writes, such as `en` and `es`, which the summary row offers with it; nil when it writes
    /// any (summary R2).
    var languages: Set<String>? { get }
    /// The answer, trimmed, to one request seen by no other. A request whose task is cancelled is `failed`, never the
    /// text written so far.
    func answer(system: String, user: String) async -> Result<String, TextModelFailure>
}

/// Apple's guided notes for a long call's parts and rounds (summary R3's Mac rounds), which only Apple's model writes.
protocol GuidedNotes: TextModel {
    /// The notes of a part, guided to at most `maxPoints` points, each one sentence with one time, or of a round that reads
    /// `notes`, guided to a group of at most `maxPoints` points for each note, in order, offering only that note's times;
    /// failing as `answer` does.
    func notes(system: String, user: String, maxPoints: Int, notes: [String]?) async -> Result<[NotePoint], TextModelFailure>
}

extension TextModel {
    var languages: Set<String>? { nil }
}

/// The follow-up, or R23's speakers, whose system text `system` is, for the check launch's stand-in: `prompt.system` and its
/// instructions, then nothing or a blank line and the closing line or the line naming a language (summary R2).
func followUpKind(_ system: String, prompt: SummaryPrompt) -> String? {
    (prompt.followUps + [prompt.speakers].compactMap { $0 }).first { kind in
        let head = prompt.system + "\n\n" + kind.instructions
        return system == head || system.hasPrefix(head + "\n\n")
    }?.id
}

/// A model a test or a check launch drives: its state changes when told, and each request gets `reply`'s answer, or
/// `points`' notes, held while `hold()` holds it.
final class FakeTextModel: GuidedNotes {
    private struct Box {
        var requests: [(system: String, user: String)] = []
        var held = false
        var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    }
    private let box = Mutex(Box()), feed: ModelStates
    private let reply: @Sendable (_ system: String, _ user: String) -> Result<String, TextModelFailure>
    private let points: @Sendable (_ system: String, _ user: String, _ maxPoints: Int, _ notes: [String]?) -> Result<[NotePoint], TextModelFailure>
    let maxRequestChars: Int
    let languages: Set<String>?
    let engine: String

    init(engine: String = SummaryEngines.apple, state: TextModelState = .ready, maxRequestChars: Int = 5000, languages: Set<String>? = nil,
         reply: @escaping @Sendable (_ system: String, _ user: String) -> Result<String, TextModelFailure> = { _, _ in .success("Summary.") },
         points: @escaping @Sendable (_ system: String, _ user: String, _ maxPoints: Int, _ notes: [String]?) -> Result<[NotePoint], TextModelFailure>
            = { _, _, _, _ in .success([NotePoint(time: "0:00", point: "Notes.")]) }) {
        feed = ModelStates(state)
        self.engine = engine; self.maxRequestChars = maxRequestChars
        self.languages = languages
        self.points = points
        self.reply = reply
    }

    var state: TextModelState { feed.state }
    /// Each request asked, in order.
    var requests: [(system: String, user: String)] { box.withLock { $0.requests } }
    var states: AsyncStream<TextModelState> { feed.states }
    func set(_ state: TextModelState) { feed.set(state) }

    func hold() { box.withLock { $0.held = true } }
    func release() {
        let waiting = box.withLock { box in
            box.held = false
            defer { box.waiting = [:] }
            return Array(box.waiting.values)
        }
        for waiter in waiting { waiter.resume() }
    }

    func answer(system: String, user: String) async -> Result<String, TextModelFailure> {
        await asked(system, user) ? .failure(.failed) : reply(system, user)
    }
    func notes(system: String, user: String, maxPoints: Int, notes: [String]?) async -> Result<[NotePoint], TextModelFailure> {
        await asked(system, user) ? .failure(.failed) : points(system, user, maxPoints, notes)
    }
    /// Records a request and waits while it is held; true when its task was cancelled, as Apple's model stops then.
    private func asked(_ system: String, _ user: String) async -> Bool {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                // Counted in the same turn it waits or goes, so a request a test sees counted is already held or let go.
                let go = box.withLock { box in
                    box.requests.append((system, user))
                    guard box.held && !Task.isCancelled else { return true }
                    box.waiting[id] = waiter
                    return false
                }
                if go { waiter.resume() }
            }
        } onCancel: {
            box.withLock { $0.waiting.removeValue(forKey: id) }?.resume()
        }
        return Task.isCancelled
    }
}
