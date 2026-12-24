// What Home says about setup (docs/specs/setup.md R13, R20, R21): at most one problem card, with one sentence and at
// most one button, and one quiet line while the automatic steps run. Never a step list or a count.

import DeliaCore

enum HomeAction: Equatable {
    /// Opens that source's pane of System Settings.
    case openSettings(CaptureSource)
    /// Retries these failed setup steps.
    case retry([String])
}

struct HomeProblem: Equatable {
    let text: String
    let action: HomeAction?
}

/// The one card Home shows, the most important first: the microphone turned off, then the call's sound (only while it
/// is recorded), then the Mac's sound system not responding, then a failed automatic step: no space, a failed download,
/// or anything else that stops getting ready. A permission step that waits is no problem: macOS asks, and a denial is the
/// card.
@MainActor func homeProblem(microphoneDenied: Bool, callSoundDenied: Bool, recordCallSound: Bool, soundSystemStopped: Bool = false,
                            steps: [(String, StepState)]) -> HomeProblem? {
    if microphoneDenied { return HomeProblem(text: S.homeProblemMicrophone(), action: .openSettings(.microphone)) }
    if callSoundDenied && recordCallSound { return HomeProblem(text: S.homeProblemCallSound(), action: .openSettings(.system)) }
    if soundSystemStopped { return HomeProblem(text: S.captureSoundSystem(), action: nil) }
    let failed = steps.compactMap { id, state -> (id: String, reason: String)? in
        guard !SetupController.permissionSteps.contains(id), case .failed(let reason) = state else { return nil }
        return (id, reason)
    }
    guard !failed.isEmpty else { return nil }
    let retry = HomeAction.retry(failed.map(\.id))
    if failed.allSatisfy({ $0.id == "disk-space" && $0.reason != S.setupFailSpaceUnknown() }) {
        return HomeProblem(text: S.homeProblemSpace(), action: retry)
    }
    if failed.allSatisfy({ $0.reason == S.setupFailModelDownload() }) { return HomeProblem(text: S.homeProblemDownload(), action: retry) }
    return HomeProblem(text: S.homeProblemGettingReady(), action: retry)
}

enum ReadyLine: Equatable {
    case hidden
    /// How much of the automatic steps is done, 0 to 1, a download counting by its percent.
    case preparing(Double)
    /// Everything became ready during this launch; the line says so once, then fades.
    case ready
    /// On this Mac's file downloads, by its whole percent (summary R30).
    case summaries(Int)
}

/// The quiet line under Record: getting ready while an automatic step runs or waits its turn, "Ready" when they all end
/// during this launch, until it has `faded`; then, or at once when they were ready at launch, how far On this Mac's download is
/// (`summaries`), and nothing without one or when a step failed (its card says so).
@MainActor func readyLine(steps: [(String, StepState)], percent: (String) -> Int?, readyAtLaunch: Bool, faded: Bool = false, summaries: Int? = nil) -> ReadyLine {
    let automatic = steps.filter { !SetupController.permissionSteps.contains($0.0) }
    if automatic.contains(where: { if case .failed = $0.1 { true } else { false } }) { return .hidden }
    let finished = automatic.filter { $0.1 == .done || $0.1 == .skipped }.count
    if finished == automatic.count { return readyAtLaunch || faded ? summaries.map(ReadyLine.summaries) ?? .hidden : .ready }
    let partial = automatic.reduce(0.0) { sum, step in sum + (step.1 == .running ? Double(percent(step.0) ?? 0) / 100 : 0) }
    return .preparing((Double(finished) + partial) / Double(automatic.count))
}
