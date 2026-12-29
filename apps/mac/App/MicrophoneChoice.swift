// The microphone choice (recording R41): Automatic or one microphone a person would recognise, by a plain name and an
// SF Symbol, saved in `settings.json`; the composition that hands it to recording and the setup microphone test.

import DeliaAudio
import DeliaCore
import Foundation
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
    /// The one read in flight, and the callers waiting for it.
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    init(limit: Int, read: @escaping @Sendable () -> AudioDevices = readAudioDevices) { self.limit = limit; self.read = read }
    /// A read is in flight.
    var scanning: Bool { scan != nil }
    /// Reads the devices again. One read runs at a time and the callers meanwhile share it, however often a view comes
    /// and goes. A cancelled caller stops waiting at once; once no caller waits, the read is cancelled too, stops between
    /// devices and shows nothing. Callers that come while a cancelled read ends get a new one.
    func refresh() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting[id] = continuation
                if scan == nil { startScan() }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.leave(id) }
        }
    }
    private func startScan() {
        let read = read
        scan = Task { [weak self] in
            let reading = Task.detached(priority: .userInitiated) { read() }
            let found = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
            guard let self else { return }
            scan = nil
            guard !Task.isCancelled else { if !waiting.isEmpty { startScan() }; return }
            devices = found
            let done = waiting; waiting = [:]
            for continuation in done.values { continuation.resume() }
        }
    }
    private func leave(_ id: UUID) {
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        continuation.resume()
        if waiting.isEmpty { scan?.cancel() }
    }
    var options: [MicrophoneOption] { microphoneChoices(devices.all, limit: limit).map { microphoneOption($0.device, $0.kind) } }
    /// What Automatic uses now, when it is a microphone a person would recognise; otherwise Automatic shows alone.
    var automatic: MicrophoneOption? { devices.defaultInput.flatMap { input in microphoneKind(input).map { microphoneOption(input, $0) } } }
    /// A microphone a person would recognise, connected now, from every device, not only the ones the list shows.
    func option(_ uid: String) -> MicrophoneOption? {
        devices.all.first { $0.uid == uid }.flatMap { device in microphoneKind(device).map { microphoneOption(device, $0) } }
    }
    /// The plain name of the microphone recording now, by its capture UID, or nil for one a person would not recognise.
    func standIn(_ uid: String?) -> String? { uid.flatMap { option($0)?.name } }
}

extension MicrophoneList {
    /// The headphones tip: the microphone in use is the built-in one and the sound plays from the built-in speakers.
    func headphonesTip(chosen: String?) -> Bool {
        let inUse = chosen.flatMap { uid in devices.all.first { $0.uid == uid && $0.inputStreams > 0 } } ?? devices.defaultInput
        return suggestsHeadphones(microphone: inUse, output: devices.defaultOutput)
    }
}

/// The app's composition of the choice, which `DeliaApp.swift` and the controller host's runtime both call: recording
/// and the setup microphone test read it from `settings.json`. Without `realAudio` (`launchUsesRealAudio`) the permission
/// check has no probe, so it opens nothing, no source is allowed and Record opens none.
@MainActor func connectMicrophone(settings: AppSettings, recording: RecordingController, permissions: PermissionController, realAudio: Bool,
    probe: @escaping (CaptureSource, CaptureConfig, String, String?) async -> PermissionProbeResult = {
        await probeSource($0, config: $1, name: $2, preferredMicrophone: $3)
    }) {
    recording.preferredMicrophone = { settings.value.microphone?.uid }
    recording.recordsCallSound = { settings.value.recordCallSound }
    permissions.probe = realAudio ? { source, config, name in await probe(source, config, name, settings.value.microphone?.uid) } : nil
    settings.microphoneChanged = { [weak permissions, weak recording] in
        permissions?.microphoneChanged(recording: recording?.state != .idle)
    }
}

extension AppRuntime {
    /// Saves a choice before it is taken, then hands it to the running recording; one that cannot be saved changes
    /// nothing, the pickers show the setting as it stays, and the controls and Settings say so.
    func choose(_ change: (inout MacSettings) -> Void) async {
        do { try await appSettings.update(change); recording.choiceSaved(); recording.choicesChanged() }
        catch { appLog.error("settings-save-failed"); recording.choiceNotSaved() }
    }
}

extension AppRuntime {
    /// The headphones tip shows once per note (recording R41): the first time that note's controls appear with the tip
    /// due, until they go. The notes that saw it are kept in `settings.json`, only while they can still show controls
    /// (a draft or the recording), so the list stays short; the save runs off the main thread.
    func tipAppeared(_ id: String) {
        guard !appSettings.value.tipHeadphonesNotes.contains(id), ui.tipSeen.insert(id).inserted else { return }
        let open = Set(library.rows.filter { $0.header.isDraft || $0.header.status == .recording }.map(\.id))
        appSettings.keep { $0.tipHeadphonesNotes = $0.tipHeadphonesNotes.filter { open.contains($0) && $0 != id } + [id] }
        ui.tipNote = id
    }
    func tipDisappeared(_ id: String) { if ui.tipNote == id { ui.tipNote = nil } }
}
