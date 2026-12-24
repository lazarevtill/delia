import DeliaCore
import SwiftUI

/// Every setup step with its state, its reason and its actions (setup R14), in Settings' Troubleshooting.
struct StepList: View {
    let setup: SetupController

    var body: some View {
        ForEach(setup.states, id: \.0) { id, own in
            let behind = own == .done ? setup.behind(id) : nil, state = behind == nil ? own : .running
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(Self.name(id))
                    Spacer()
                    Text(Self.label(state))
                        .foregroundStyle(.secondary)
                    if let percent = behind ?? setup.percent(id) {
                        Text(S.unitPercent(String(percent)))
                            .foregroundStyle(.secondary)
                    }
                    switch state {
                    case .failed:
                        Button(S.setupActionRetry()) { setup.retry(id) }
                        Button(S.setupActionSkip()) { setup.skip(id) }
                    case .waitingForUser:
                        Button(S.setupActionSkip()) { setup.skip(id) }
                    case .done, .skipped:
                        Button(S.setupActionRunAgain()) { setup.rerun(id) }
                    case .pending, .running:
                        EmptyView()
                    }
                }
                if case .failed(let reason) = state {
                    Text(reason)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 28).padding(.vertical, 2)
        }
    }

    /// The step's name; every step `SetupController` defines has a case here.
    private static func name(_ id: String) -> String {
        switch id {
        case "os-version": S.setupStepOsVersion()
        case "disk-space": S.setupStepFreeSpace()
        case "model-parakeet": S.setupStepDownloadSpeech()
        case "load-parakeet": S.setupStepLoadParakeet()
        case "model-diarizer": S.setupStepDownloadVoices()
        case "load-diarizer": S.setupStepLoadDiarizer()
        case "mic-test": S.setupStepMicTest()
        case "system-audio-test": S.setupStepSystemAudioTest()
        default: id
        }
    }

    private static func label(_ state: StepState) -> String {
        switch state {
        case .pending: S.setupStatePending()
        case .running: S.setupStateRunning()
        case .waitingForUser: S.setupStateWaitingForUser()
        case .done: S.setupStateDone()
        case .failed: S.setupStateFailed()
        case .skipped: S.setupStateSkipped()
        }
    }
}
