import AppKit
import AVFoundation
import DeliaAudio
import DeliaCore
import Observation

@MainActor @Observable final class PermissionController {
    /// `notChecked`: a check launch without the hardware opt-in, which asks and opens nothing.
    enum State { case pending, checking, available, muted, denied, unavailable, notChecked }
    private(set) var microphone: State = .pending
    private(set) var system: State = .pending
    private(set) var microphoneAccess = SourceAccess()
    private(set) var systemAccess = SourceAccess()
    /// The latest check found the Mac's sound system refusing to run a source; the controls say so once, for both.
    private(set) var soundSystemStopped = false
    private let config: CaptureConfig
    private let name: String
    private var running = false
    private var recordingStarts = 0
    private var microphoneRevision = 0
    private var pendingSources = Set<CaptureSource>()
    private var recheckSources = Set<CaptureSource>()
    private var waitingForRelease = Set<CaptureSource>()
    var authorizationStatus: () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) }
    /// Opens a source briefly to see that it works. Nil in a check launch without the hardware opt-in: nothing is asked or
    /// opened, each source is `.notChecked`, and none may record.
    var probe: ((CaptureSource, CaptureConfig, String) async -> PermissionProbeResult)? = { await probeSource($0, config: $1, name: $2) }
    var onSourceRelease: (CaptureSource, @escaping @Sendable () -> Void) -> Void = whenSourceReleased
    var update: ((CaptureSource, State) -> Void)?
    init(config: CaptureConfig, name: String) { self.config = config; self.name = name }
    var allowed: Set<CaptureSource> {
        var result = Set<CaptureSource>()
        if microphoneAccess.mayRecord && !sourceProbeOutstanding(.microphone) { result.insert(.microphone) }
        if systemAccess.mayRecord && !sourceProbeOutstanding(.system) { result.insert(.system) }
        return result
    }
    /// At least one selected source has authorized access and passed a real probe. A blocked or
    /// outstanding probe is not readiness. Muted is an opened source, not a failed permission check.
    func captureReady(recordCallSound: Bool) -> Bool {
        let usable = allowed
        return (usable.contains(.microphone) && (microphone == .available || microphone == .muted)) ||
            (recordCallSound && usable.contains(.system) && (system == .available || system == .muted))
    }
    func firstLaunch() async { await check(request: true) }
    /// The welcome screen's Get started: macOS's own dialog for one source at a time (setup R16).
    func ask(_ source: CaptureSource) async { await check(request: true, sources: [source]) }
    func becameActive() async {
        guard microphone != .pending, system != .pending else { return }
        await check(request: false)
    }
    func recordingWillStart() { recordingStarts += 1 }
    func recordingStartFinished() {
        recordingStarts -= 1
        if recordingStarts == 0 && !recheckSources.isEmpty { Task { await recheckPending() } }
    }
    func recordingEnded() async {
        recheckSources.formUnion(pendingSources)
        await recheckPending()
    }
    /// The saved microphone owns the next probe. An active recording switches devices itself,
    /// including on Resume, so its permission check waits for recordingEnded().
    func microphoneChanged(recording: Bool) {
        guard probe != nil else { return }
        microphoneRevision += 1
        microphone = .checking
        pendingSources.insert(.microphone)
        guard !recording else { return }
        recheckSources.insert(.microphone)
        Task { await recheckPending() }
    }
    private func recheckPending() async {
        guard !running, recordingStarts == 0 else { return }
        let sources = recheckSources.intersection(pendingSources)
        recheckSources.removeAll()
        guard !sources.isEmpty else { return }
        await check(request: false, sources: sources)
    }
    private func check(request: Bool, sources: Set<CaptureSource> = Set(CaptureSource.allCases)) async {
        guard let probe else {
            for source in sources {
                if source == .microphone { microphone = .notChecked } else { system = .notChecked }
                update?(source, .notChecked)
            }
            return
        }
        guard !running else { return }; running = true
        defer {
            running = false
            if !recheckSources.isEmpty { Task { await recheckPending() } }
        }
        if sources.contains(.microphone) {
            pendingSources.remove(.microphone); recheckSources.remove(.microphone)
            let auth = authorizationStatus()
            // Clear stale authorization before any suspension in a not-determined OS request.
            microphoneAccess.authorization = auth == .authorized ? .authorized : (auth == .notDetermined ? .unknown : .denied)
            var granted = auth == .authorized
            if request && auth == .notDetermined { granted = await requestMicrophone() }
            microphoneAccess.authorization = granted ? .authorized : (auth == .notDetermined && !request ? .unknown : .denied)
            if granted {
                await checkSource(.microphone, probe)
            } else {
                microphone = microphoneAccess.needsSettings ? .denied : .pending
                update?(.microphone, microphone)
            }
        }
        if sources.contains(.system) { await checkSource(.system, probe) }
    }
    private func checkSource(_ source: CaptureSource, _ probe: (CaptureSource, CaptureConfig, String) async -> PermissionProbeResult) async {
        // Record owns the interval from its click through cleanup retries and source opens.
        guard recordingStarts == 0 else {
            pendingSources.insert(source); recheckSources.insert(source)
            return
        }
        pendingSources.remove(source); recheckSources.remove(source)
        let previous = source == .microphone ? microphone : system
        if previous == .pending {
            if source == .microphone { microphone = .checking } else { system = .checking }
        }
        let revision = microphoneRevision
        let result = await probe(source, config, name)
        guard source != .microphone || revision == microphoneRevision else { return }
        guard let state = state(result) else {
            if source == .microphone { microphone = previous } else { system = previous }
            pendingSources.insert(source)
            if waitingForRelease.insert(source).inserted {
                onSourceRelease(source) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        waitingForRelease.remove(source)
                        recheckSources.insert(source)
                        await recheckPending()
                    }
                }
            }
            return // Capture owns this source; do not change health, warnings or completed setup steps.
        }
        soundSystemStopped = result.soundSystemStopped
        if source == .microphone { microphoneAccess.apply(result); microphone = state }
        else { systemAccess.apply(result); system = state }
        update?(source, state)
    }
    private func state(_ result: PermissionProbeResult) -> State? {
        switch result.state {
        case .opened: .available; case .muted: .muted; case .denied: .denied; case .unavailable: .unavailable; case .occupied: nil
        }
    }
    func openSettings(_ source: CaptureSource) {
        let text = source == .microphone ? config.mac.microphoneSettings : config.mac.systemAudioSettings
        if let url = URL(string: text) { NSWorkspace.shared.open(url) }
    }
}
