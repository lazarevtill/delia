// The microphone choice (recording R41): Automatic or one microphone a person would recognise, by a plain name and an
// SF Symbol, saved in `settings.json`; the composition that hands it to recording and the setup microphone test.

import DeliaAudio
import DeliaCore
import Observation

/// What `settings.json` keeps of a chosen microphone; the name only shows a choice that is not connected.
struct ChosenMicrophone: Codable, Equatable, Sendable {
    var uid: String
    var name: String
}

/// One entry of the choice.
struct MicrophoneOption: Identifiable, Equatable {
    let uid: String
    let name: String
    let symbol: String
    var id: String { uid }
}

/// The plain name and symbol of a microphone a person would recognise.
func microphoneOption(_ device: AudioDevice, _ kind: MicrophoneKind) -> MicrophoneOption {
    let macBook = device.name.contains("MacBook")
    switch kind {
    case .builtIn: return MicrophoneOption(uid: device.uid, name: macBook ? S.microphoneMacbook() : device.name,
                                           symbol: macBook ? "laptopcomputer" : "desktopcomputer")
    case .headphones: return MicrophoneOption(uid: device.uid, name: S.microphoneHeadphones(), symbol: "headphones")
    case .airpods: return MicrophoneOption(uid: device.uid, name: device.name, symbol: "airpods")
    case .bluetooth: return MicrophoneOption(uid: device.uid, name: device.name, symbol: "headphones")
    case .wired: return MicrophoneOption(uid: device.uid, name: device.name, symbol: "mic")
    case .iphone: return MicrophoneOption(uid: device.uid, name: S.microphoneIphone(), symbol: "iphone")
    }
}

/// The microphones connected now, read off the main thread when a choice is shown; never polled.
@MainActor @Observable final class MicrophoneList {
    private(set) var devices = AudioDevices()
    private let limit: Int
    private let read: @Sendable () -> AudioDevices
    init(limit: Int, read: @escaping @Sendable () -> AudioDevices = readAudioDevices) { self.limit = limit; self.read = read }
    func refresh() async {
        let read = read
        devices = await Task.detached(priority: .userInitiated) { read() }.value
    }
    var options: [MicrophoneOption] { microphoneChoices(devices.all, limit: limit).map { microphoneOption($0.device, $0.kind) } }
    /// What Automatic uses now, by its plain name when it is one a person would recognise.
    var automatic: MicrophoneOption? {
        guard let input = devices.defaultInput else { return nil }
        return microphoneKind(input).map { microphoneOption(input, $0) } ?? MicrophoneOption(uid: input.uid, name: input.name, symbol: "mic")
    }
    func connected(_ uid: String) -> Bool { devices.all.contains { $0.uid == uid && $0.inputStreams > 0 } }
}

extension MicrophoneList {
    /// The headphones tip: the microphone in use is the built-in one and the sound plays from the built-in speakers.
    func headphonesTip(chosen: String?) -> Bool {
        let inUse = chosen.flatMap { uid in devices.all.first { $0.uid == uid && $0.inputStreams > 0 } } ?? devices.defaultInput
        return suggestsHeadphones(microphone: inUse, output: devices.defaultOutput)
    }
}

/// The app's composition of the choice, which `DeliaApp.swift` and the controller host's runtime both call: recording
/// and the setup microphone test read it from `settings.json`.
@MainActor func connectMicrophone(settings: AppSettings, recording: RecordingController, permissions: PermissionController) {
    recording.preferredMicrophone = { settings.value.microphone?.uid }
    recording.recordsCallSound = { settings.value.recordCallSound }
    permissions.probe = { source, config, name in
        await probeSource(source, config: config, name: name, preferredMicrophone: settings.value.microphone?.uid)
    }
}

extension AppRuntime {
    /// Saves a choice before it is taken, then hands it to the running recording; one that cannot be saved changes
    /// nothing, the pickers show the setting as it stays, and the controls and Settings say so.
    func choose(_ change: (inout MacSettings) -> Void) {
        do { try appSettings.update(change); recording.choicesChanged() }
        catch { appLog.error("settings-save-failed"); recording.choiceNotSaved() }
    }
}
