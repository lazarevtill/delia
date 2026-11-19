// Spec: docs/specs/summary.md
// Why a summary, a follow-up, a tick or the engine check wrote nothing on the Mac (R6 to R8, R12 to R14, R18): one value the
// pages show in one plain sentence, with at most one way to fix it, and the log keeps by its code alone.

import DeliaCore
import DeliaNet

enum SummaryProblem: Error, Equatable {
    /// The engine answered with no summary; `detail` is its own message, shown in Settings only.
    case engine(EngineFailure, detail: String?)
    case send(EngineSendError)
    case model(TextModelFailure)
    case request(SummaryRequestError)
    case url(EngineURLError)
    case noKey, keyHost, keychain, template, running, changed, answerChanged, gone, newer, unsaved
    /// The summary file could not be written or read, and the earlier one stays.
    case notSaved
    /// R6, R9: the engine's answer held the request's whole key, so it was neither shown nor kept.
    case keyInAnswer

    /// The log's code: never an address, a model's name, a key, an engine's message or note text.
    var code: String {
        switch self {
        case .engine(let failure, _): "engine-" + failure.rawValue
        case .send(let error): "send-" + error.rawValue
        case .model(let failure): "model-" + failure.rawValue
        case .request(let error): "request-" + error.rawValue
        case .url(let error): "url-" + error.rawValue
        default: String(describing: self)
        }
    }

    /// About the address or the AI's name an engine has, which Settings keeps under Advanced, so Advanced opens by itself.
    var aboutAddress: Bool {
        switch self {
        case .url, .keyHost, .engine(.notFound, _), .engine(.redirect, _), .engine(.insecure, _): true
        default: false
        }
    }

    /// One sentence, and the one way to fix it when there is one.
    var words: (text: String, fix: SummaryFix?) {
        switch self {
        case .engine(let failure, _): (engineText(failure), .settings)
        case .send(.timeout): (S.summaryErrorTimeout(), nil)
        case .send(.tooLarge): (S.summaryErrorTooLarge(), nil)
        case .send(.network): (S.summaryErrorNetwork(), .settings)
        case .model(.off): (S.summaryAppleOff(), .appleSettings)
        case .model(.downloading): (S.summaryAppleDownloading(), nil)
        case .model(.unsupportedMac): (S.summaryAppleUnsupportedMac(), .settings)
        case .model(.unsupportedLanguage): (S.summaryAppleLanguage(), .settings)
        case .model(.tooLong): (S.summaryAppleTooLong(), .settings)
        case .model(.instructionsTooLong): (S.summaryAppleTemplateLong(), .settings)
        case .model(.refused): (S.summaryErrorRefused(), nil)
        case .model(.cut): (S.summaryErrorCut(), nil)
        case .model(.empty): (S.summaryErrorEmpty(), nil)
        case .model(.busy): (S.summaryAppleBusy(), nil)
        case .model(.failed): (S.summaryAppleFailed(), nil)
        case .request(.nothing): (S.summaryErrorNothingMac(), nil)
        case .request(.tooLong): (S.summaryErrorTooLong(), .settings)
        case .url(.invalid): (S.summaryUrlInvalid(), .settings)
        case .url(.scheme): (S.summaryUrlScheme(), .settings)
        case .url(.userinfo): (S.summaryUrlUserinfo(), .settings)
        case .url(.query): (S.summaryUrlQueryMac(), .settings)
        case .url(.insecure): (S.summaryErrorInsecure(), .settings)
        case .noKey: (S.summaryErrorNoKeyMac(), .settings)
        case .keyHost: (S.summaryErrorKeyHostMac(), .settings)
        case .keychain: (S.summaryKeychain(), nil)
        case .template: (S.summaryErrorTemplate(), nil)
        case .running: (S.summaryErrorRunning(), nil)
        case .changed: (S.summaryErrorChangedMac(), nil)
        case .answerChanged: (S.summaryErrorAnswerChangedMac(), nil)
        case .gone: (S.notesErrorGone(), nil)
        case .newer: (S.summaryErrorNewer(), nil)
        case .unsaved: (S.summaryUnsavedMac(), nil)
        case .notSaved: (S.noteChangeFailed(), nil)
        case .keyInAnswer: (S.summaryErrorKeyInAnswerMac(), nil)
        }
    }

    private func engineText(_ failure: EngineFailure) -> String {
        switch failure {
        case .refused: S.summaryErrorRefused()
        case .cut: S.summaryErrorCut()
        case .empty: S.summaryErrorEmpty()
        case .invalid: S.summaryErrorInvalid()
        case .redirect: S.summaryErrorRedirectMac()
        case .unauthorized: S.summaryErrorUnauthorized()
        case .notFound: S.summaryErrorNotFoundMac()
        case .rateLimited: S.summaryErrorRateLimitedMac()
        case .server: S.summaryErrorServerMac()
        case .rejected: S.summaryErrorRejected()
        case .timeout: S.summaryErrorTimeout()
        case .tooLarge: S.summaryErrorTooLarge()
        case .network: S.summaryErrorNetwork()
        case .insecure: S.summaryErrorInsecure()
        }
    }
}

/// The one button a problem's card has: Apple Intelligence's pane in System Settings, or Delia's Settings.
enum SummaryFix: Equatable { case appleSettings, settings }
