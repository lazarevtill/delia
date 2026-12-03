// Spec: docs/specs/summary.md
// On this Mac (R28, R29's Mac lines): the engine `delia`, llama.cpp's server on this Mac behind `TextModel`. Its state is
// On this Mac's (`OnThisMac`): ready once its file is in place, getting ready before, waiting during a call. Its answer is one
// R5 request to the program `LocalProgram` serves, with the start's key and llama.cpp's grammar, sent to 127.0.0.1 alone.

import DeliaCore
import DeliaNet
import Foundation

/// R28, R29: the program on this Mac behind `TextModel`: any language, `onThisPc`'s `maxRequestChars`, and no guided notes.
struct LlamaTextModel: TextModel {
    /// One request sent to the program once it runs and the request holds its one slot, given its port and this start's key:
    /// `LocalProgram.send`, or a test's stand-in. A request that throws ends the start it went to.
    typealias Serve = @Sendable (_ request: @escaping @Sendable (_ port: Int, _ key: String) async throws -> String) async throws -> String
    let feed: ModelStates
    let config: SummaryConfig
    /// `run.scripts` of `shared/config/llama-server.json`, in the order of their names.
    let scripts: [[ClosedRange<Unicode.Scalar>]]
    /// `onThisPc.requestSeconds`, from the moment the request holds the program.
    let limits: EngineLimits
    let serve: Serve, send: EngineSend

    var engine: String { SummaryEngines.delia }
    var state: TextModelState { feed.state }
    var states: AsyncStream<TextModelState> { feed.states }
    var maxRequestChars: Int { config.onThisPc.maxRequestChars }

    func answer(system: String, user: String) async -> Result<String, TextModelFailure> {
        await answer(system: system, user: user, requestSeconds: limits.requestSeconds)
    }
    /// One request whose own limit, `requestSeconds`, starts once it holds the program, as the title's does (R27, R28), never
    /// while it waits for the slot another request holds.
    func answer(system: String, user: String, requestSeconds: Double) async -> Result<String, TextModelFailure> {
        let limits = EngineLimits(connectSeconds: self.limits.connectSeconds, requestSeconds: requestSeconds, maxAnswerBytes: self.limits.maxAnswerBytes)
        let config = config, scripts = scripts, send = send
        do {
            return .success(try await serve { port, key in
                guard var base = URLComponents(string: config.onThisPc.baseUrl) else { throw TextModelFailure.failed }
                base.port = port
                let wire = wireRequest(EngineRequest(system: system, user: user), engine: .openai, base: base.string ?? "", model: config.onThisPc.model,
                                       key: key, config: config, grammar: scriptGrammar(system + "\n" + user, scripts: scripts))
                guard let url = URL(string: wire.url) else { throw TextModelFailure.failed }
                switch await send(url, wire.headers, wire.body, limits, true) {
                case .failure: throw TextModelFailure.failed
                case .success(let answer):
                    switch engineAnswer(status: answer.status, body: answer.body, engine: .openai, key: key, detailChars: config.detailChars) {
                    case .success(let text): return text
                    case .failure(let refusal): throw Self.failure(refusal.failure)
                    }
                }
            })
        } catch { return .failure(Self.failure(error)) }
    }

    /// R14, R28: an answer that ends by its length is `cut`, as on Windows, and so are a refusal and an empty answer what they
    /// are; any other failure of the request is `failed`.
    static func failure(_ refusal: EngineFailure) -> TextModelFailure {
        switch refusal {
        case .cut: .cut
        case .refused: .refused
        case .empty: .empty
        default: .failed
        }
    }
    /// R28: why the program served no request: a call is on or cut it, its file is not in place, it is missing or damaged, or it
    /// did not start on the processor either; a stop, a cancel or a failed request is `failed`.
    static func failure(_ error: any Error) -> TextModelFailure {
        switch error {
        case let failure as TextModelFailure: failure
        case LocalProgramError.call: .call
        case LocalProgramError.file: .downloading
        case LocalProgramError.program: .program
        case LocalProgramError.start: .start
        default: .failed
        }
    }
}
