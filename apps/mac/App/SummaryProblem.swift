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
    /// The call's people changes did not save, so nothing was asked (R16).
    case unsavedPeople
    /// The summary file could not be written or read, and the earlier one stays.
    case notSaved
    /// R27: Name the call's answer cleaned to nothing, so the call keeps its name.
    case noTitle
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

    /// The engine stopped at its length limit (R3, R6).
    var isCut: Bool {
        switch self {
        case .engine(.cut, _), .model(.cut): true
        default: false
        }
    }

    /// About the address or the AI's name an engine has, which Settings keeps under Advanced, so Advanced opens by itself.
    var aboutAddress: Bool {
        switch self {
        case .url, .keyHost, .engine(.notFound, _), .engine(.redirect, _), .engine(.insecure, _): true
        default: false
        }
    }

    /// One sentence, and the one way to fix it when there is one; `engine` is the id of who was asked, named as the user
    /// chose it, `onThisMac` whether it is a server the user runs on this Mac, which no internet connection reaches. On this Mac
    /// has words of its own, with Delia as who writes and this Mac as the place (R28).
    func words(_ engine: String, onThisMac: Bool = false) -> (text: String, fix: SummaryFix?) {
        if engine == SummaryEngines.delia, let local = localWords { return (local, nil) }
        let writer = engineName(engine)
        return switch self {
        case .engine(.network, _), .send(.network): (onThisMac ? S.summaryErrorNetworkThisMacMac() : S.summaryErrorNetworkMac(writer), .settings)
        case .engine(let failure, _): (engineText(failure, writer), .settings)
        case .send(.timeout): (S.summaryErrorTimeoutMac(writer), nil)
        case .send(.tooLarge): (S.summaryErrorTooLargeMac(writer), nil)
        case .model(.off): (S.summaryAppleOff(), .appleSettings)
        case .model(.downloading): (S.summaryAppleDownloading(), nil)
        case .model(.unsupportedMac): (S.summaryAppleUnsupportedMac(), .settings)
        case .model(.unsupportedLanguage): (S.summaryAppleLanguage(), .settings)
        case .model(.tooLong): (S.summaryAppleTooLong(), .settings)
        case .model(.instructionsTooLong): (S.summaryAppleTemplateLong(), nil) // the template picker is right above the card
        case .model(.refused): (S.summaryErrorRefusedMac(writer), nil)
        case .model(.cut): (S.summaryErrorCutMac(writer), nil)
        case .model(.empty): (S.summaryErrorEmptyMac(writer), nil)
        case .model(.busy): (S.summaryAppleBusy(), nil)
        case .model(.failed): (S.summaryAppleFailed(), nil)
        case .model(.call): (S.summaryLocalCallWaitMac(), nil)
        case .model(.program): (S.summaryErrorLocalProgramMac(), nil)
        case .model(.start): (S.summaryErrorLocalStartMac(), nil)
        case .request(.nothing): (S.summaryErrorNothingMac(), nil)
        case .request(.tooLong): (S.summaryErrorTooLongMac(writer), .settings)
        case .url(.invalid): (S.summaryUrlInvalidMac(), .settings)
        case .url(.scheme): (S.summaryUrlScheme(), .settings)
        case .url(.userinfo): (S.summaryUrlUserinfo(), .settings)
        case .url(.query): (S.summaryUrlQueryMac(), .settings)
        case .url(.insecure): (S.summaryErrorInsecure(), .settings)
        case .noKey: (S.summaryErrorNoKeyMac(writer), .settings)
        case .keyHost: (S.summaryErrorKeyHostMac(), .settings)
        case .keychain: (S.summaryKeychain(), nil)
        case .template: (S.summaryErrorTemplate(), nil)
        case .running: (S.summaryErrorRunningMac(), nil)
        case .changed: (S.summaryErrorChangedMac(), nil)
        case .answerChanged: (S.summaryErrorAnswerChangedMac(), nil)
        case .gone: (S.notesErrorGone(), nil)
        case .newer: (S.summaryErrorNewerMac(), nil)
        case .unsaved: (S.summaryUnsavedMac(), nil)
        case .unsavedPeople: (S.peopleUnsavedMac(), nil)
        case .notSaved: (S.noteChangeFailed(), nil)
        case .noTitle: (S.summaryErrorNoTitle(), nil)
        case .keyInAnswer: (S.summaryErrorKeyInAnswerMac(), nil)
        }
    }

    /// On this Mac's own sentences, where a sentence of another engine would name it as who writes.
    private var localWords: String? {
        switch self {
        case .model(.cut), .engine(.cut, _): S.summaryErrorLocalCutMac()
        case .model(.empty), .engine(.empty, _): S.summaryErrorLocalEmptyMac()
        case .model(.refused), .engine(.refused, _): S.summaryErrorLocalRefusedMac()
        case .model(.failed): S.summaryErrorLocalFailedMac()
        case .model(.downloading): S.summaryErrorLocalFileMac()
        default: nil
        }
    }

    private func engineText(_ failure: EngineFailure, _ writer: String) -> String {
        switch failure {
        case .refused: S.summaryErrorRefusedMac(writer)
        case .cut: S.summaryErrorCutMac(writer)
        case .empty: S.summaryErrorEmptyMac(writer)
        case .invalid: S.summaryErrorInvalidMac(writer)
        case .redirect: S.summaryErrorRedirectMac(writer)
        case .unauthorized: S.summaryErrorUnauthorizedNoteMac(writer)
        case .notFound: S.summaryErrorNotFoundMac(writer)
        case .rateLimited: S.summaryErrorRateLimitedMac(writer)
        case .server: S.summaryErrorServerMac(writer)
        case .rejected: S.summaryErrorRejectedMac(writer)
        case .timeout: S.summaryErrorTimeoutMac(writer)
        case .tooLarge: S.summaryErrorTooLargeMac(writer)
        case .network: S.summaryErrorNetworkMac(writer)
        case .insecure: S.summaryErrorInsecure()
        }
    }
}

/// The one button a problem's card has: Apple Intelligence's pane in System Settings, or Delia's Settings.
enum SummaryFix: Equatable { case appleSettings, settings }
