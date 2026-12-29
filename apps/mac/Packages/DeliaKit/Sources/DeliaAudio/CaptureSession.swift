import CoreAudio
import DeliaAudioRT
import DeliaCore
import Foundation
import Darwin

public struct CaptureSnapshot: Sendable {
    public let recordingID: String
    public let generation: String
    public let sequence: Int
    public let sources: [SourceSnapshot]
    /// A lookup of a returning chosen microphone is past `mac.lookupWatchdogMs` without an answer (recording R41).
    public let lookupStalled: Bool
    /// The moment it was taken, in samples on the timeline: what the sources heard is vouched for up to it (recording R34).
    public let at: Int
    public init(recordingID: String, generation: String, sequence: Int, sources: [SourceSnapshot], lookupStalled: Bool = false, at: Int = 0) {
        self.recordingID = recordingID; self.generation = generation; self.sequence = sequence; self.sources = sources
        self.lookupStalled = lookupStalled; self.at = at
    }
}
public enum CaptureFinalization: Sendable, Equatable {
    case complete
    case incomplete([CaptureSource])
}
public struct CaptureResult: Sendable {
    public var finalization: CaptureFinalization = .complete
    public var cleanupPendingSources: [CaptureSource] = []
    public var isComplete: Bool { finalization == .complete && cleanupFailures.isEmpty && cleanupPendingSources.isEmpty }
    public var cleanupFailures: [HALCleanupFailure] { sources.flatMap(\.cleanupFailures) }
    /// Requested boundary of the first Stop click; check finalization before treating WAVs as complete.
    public let samples: Int
    public let sources: [SourceSnapshot]
}
public actor CaptureSession {
    public nonisolated let clock: CaptureClock
    private let config: CaptureConfig
    private let name: String
    /// The note this capture records into; the app keeps a failed capture's note from the Trash while the capture is held.
    public nonisolated let recordingID: String
    private let generation: String
    private let writer: CaptureWriter
    private let changed: @Sendable (CaptureSnapshot) async -> Void
    private let participating: @Sendable (CaptureSource) async throws -> Void
    private enum Phase { case opening(Int), attached(Int, HALDevice), closing(Int, HALDevice) }
    private var prepared: [CaptureSource: HALDevice] = [:]
    private var phases: [CaptureSource: Phase] = [:]
    private var serial = 0
    private var sequence = 0
    private var epoch = 0
    private var retry: [CaptureSource: Task<Void, Never>] = [:]
    private var deadline: [CaptureSource: Task<Void, Never>] = [:]
    private var waiting: [CaptureSource: CheckedContinuation<Bool, Never>] = [:]
    private var expired = Set<CaptureSource>()
    private var opening: @Sendable (CaptureSource, CaptureConfig, Int, String, String?) throws -> HALDevice = {
        try HALDevice.open($0, config: $1, number: $2, name: $3, preferred: $4)
    }
    /// The microphone the user chose (recording R41), nil for Automatic; `present` says whether it is connected.
    private var preferredMicrophone: String?
    private var present: @Sendable (String) -> Bool = { inputDevice(uid: $0) != nil }
    /// While a microphone is chosen, the device list is watched, so one that comes back takes over from the default.
    private var deviceList: HALListeners?
    /// The newest revision of the microphone choice and of the permitted sources applied: one older arriving later
    /// changes nothing, so a slow change never undoes a newer one (recording R41).
    private var microphoneRevision = Int.min
    private var permittedRevision = Int.min
    /// One presence lookup at a time: the changes that arrive while it runs are looked at once more after it returns.
    private var lookingUp = false
    private var lookAgain = false
    /// The newest lookup's number, and whether it is past its watchdog without an answer.
    private var lookupNumber = 0
    private var lookupStalled = false
    private var openGate = SourceOpenGate.shared
    /// The HAL status the latest failed open or start of a source returned, so the controls can name the cause (R25).
    public private(set) var openFailure: OSStatus?
    private var closing: @Sendable (HALDevice) -> [HALCleanupFailure] = { $0.close() }
    func useClosing(_ value: @escaping @Sendable (HALDevice) -> [HALCleanupFailure]) { precondition(!started); closing = value }
    private var pendingCleanup: [CaptureSource: HALResources] = [:]
    private var defaultCleanupErrors: [CaptureSource: [HALCleanupFailure]] = [:]
    private var cleanupErrors: [CaptureSource: [HALCleanupFailure]] = [:]
    private var defaults: [CaptureSource: HALListeners] = [:]
    private var watchDefaults = true
    private var listenerCalls = HALCalls()
    func useDefaultListeners(_ calls: HALCalls) { precondition(!started); listenerCalls = calls; watchDefaults = true }
    private var permitted: Set<CaptureSource>
    private var active = true
    private var paused = false
    private var reopening = false
    private var suspended = false
    private var started = false
    private var monitor: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var stopped: CaptureResult?
    private var stopAttempt: CaptureResult?
    private var stopTarget: Int?
    private var stopPause: Int?
    private var writerRunning = false
    private var finalTails: [CaptureSource: LiveSlice] = [:]
    // An actor alone is reentrant at await. This FIFO gate serializes complete transitions, including cleanup.
    private var transitioning = false
    private var transitions: [CheckedContinuation<Void, Never>] = []
    func queuedTransitionsForTest() -> Int { transitions.count }
    private func enter() async {
        if !transitioning { transitioning = true; return }
        await withCheckedContinuation { transitions.append($0) }
    }
    private func leave() {
        if transitions.isEmpty { transitioning = false }
        else { transitions.removeFirst().resume() }
    }
    func useOpening(gate: SourceOpenGate = SourceOpenGate(),
                    _ opening: @escaping @Sendable (CaptureSource, CaptureConfig, Int, String) throws -> HALDevice) {
        useMicrophoneOpening(gate: gate) { source, config, number, name, _ in try opening(source, config, number, name) }
    }
    /// The test seam of the microphone choice: the opening gets the preferred UID, and `present` stands in for the HAL.
    func useMicrophoneOpening(gate: SourceOpenGate = SourceOpenGate(), present: @escaping @Sendable (String) -> Bool = { _ in false },
                              _ opening: @escaping @Sendable (CaptureSource, CaptureConfig, Int, String, String?) throws -> HALDevice) {
        precondition(!started); self.opening = opening; self.present = present; openGate = gate; watchDefaults = false
    }
    /// `heardRms`: the RMS at or above which a packet is heard (recording R34, detection R5); by default none is.
    public init(folder: URL, clock: CaptureClock, config: CaptureConfig, name: String,
                recordingID: String = UUID().uuidString, generation: String = UUID().uuidString,
                permitted: Set<CaptureSource> = Set(CaptureSource.allCases), heardRms: Float = .infinity,
                participating: @escaping @Sendable (CaptureSource) async throws -> Void = { _ in },
                changed: @escaping @Sendable (CaptureSnapshot) async -> Void) throws {
        try self.init(folder: folder, clock: clock, config: config, name: name, recordingID: recordingID,
            generation: generation, permitted: permitted, heardRms: heardRms, participating: participating,
            makeFile: { try TimelineFile(url: $0, config: $1) }, changed: changed)
    }
    init(folder: URL, clock: CaptureClock, config: CaptureConfig, name: String,
         recordingID: String = UUID().uuidString, generation: String = UUID().uuidString,
         permitted: Set<CaptureSource> = Set(CaptureSource.allCases), heardRms: Float = .infinity,
         participating: @escaping @Sendable (CaptureSource) async throws -> Void = { _ in },
         makeFile: CaptureFileFactory, changed: @escaping @Sendable (CaptureSnapshot) async -> Void) throws {
        try config.validate()
        self.clock = clock; self.config = config; self.name = name; self.changed = changed
        self.recordingID = recordingID; self.generation = generation; self.participating = participating
        self.permitted = permitted; writer = try CaptureWriter(folder: folder, clock: clock, config: config, heardRms: heardRms, makeFile: makeFile)
    }
    private func installDefaults() throws {
        // Each successful registration stays owned if a subsequent installation fails.
        for source in CaptureSource.allCases where defaults[source] == nil {
            let watch = HALListeners(calls: listenerCalls)
            if watchDefaults {
                let selector = source == .microphone
                    ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
                try watch.add(AudioObjectID(kAudioObjectSystemObject), selector)
            }
            defaults[source] = watch
        }
        if preferredMicrophone != nil && deviceList == nil {
            let watch = HALListeners(calls: listenerCalls)
            if watchDefaults { try watch.add(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices) }
            deviceList = watch
        }
    }
    func deviceListChangedForTest() async throws {
        guard let watch = deviceList else { throw CaptureRuleError.invalid }
        var address = AudioObjectPropertyAddress()
        _ = DeliaAudioRTChanged(0, 1, &address, UnsafeMutableRawPointer(watch.flags))
        await publish()
    }
    func defaultChangedForTest(source: CaptureSource = .system) async throws {
        guard let watch = defaults[source] else { throw CaptureRuleError.invalid }
        var address = AudioObjectPropertyAddress()
        _ = DeliaAudioRTChanged(0, 1, &address, UnsafeMutableRawPointer(watch.flags))
        await publish()
    }
    public func start() async -> Bool {
        await enter()
        guard active, !started else { leave(); return false }
        started = true; writer.start(); writerRunning = true
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: config.mac.activityReason)
        do { try installDefaults() } catch { leave(); return false }
        beginMonitor(); leave()
        async let mic = open(.microphone)
        async let system = open(.system)
        let result = await (mic, system)
        return result.0 || result.1
    }
    private func beginMonitor() {
        monitor?.cancel()
        let interval = config.monitorIntervalMs
        monitor = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(interval)) } catch { return }
                await self.publish()
            }
        }
    }
    private func open(_ source: CaptureSource) async -> Bool {
        await enter()
        guard active, !suspended, permitted.contains(source), phases[source] == nil else { leave(); return false }
        guard let lease = openGate.claim(source) else { schedule(source); leave(); return false }
        serial += 1
        let number = serial, current = epoch, config = config, name = name, opening = opening
        let preferred = source == .microphone ? preferredMicrophone : nil
        phases[source] = .opening(number); expired.remove(source)
        return await withCheckedContinuation { continuation in
            waiting[source] = continuation
            // Dedicated OS worker, never a cooperative executor blocked in a driver.
            Thread.detachNewThread {
                let result = Result { try lease.open { try opening(source, config, number, name, preferred) } }
                Task { await self.opened(source, number: number, epoch: current, result: result) }
            }
            deadline[source] = Task {
                do { try await Task.sleep(for: .milliseconds(config.deviceAnswerMs)) } catch { return }
                await self.timedOut(source, number: number)
            }
            leave()
        }
    }
    private func timedOut(_ source: CaptureSource, number: Int) async {
        await enter(); defer { leave() }
        guard case .opening(let openingNumber) = phases[source], openingNumber == number else { return }
        expired.insert(source); waiting.removeValue(forKey: source)?.resume(returning: false)
        if active { try? await writer.warn(source, .unavailable) }
        // Keep the opening generation occupied until its worker actually returns.
    }
    private func opened(_ source: CaptureSource, number: Int, epoch current: Int, result: Result<HALDevice, Error>) async {
        await enter(); defer { leave() }
        guard case .opening(let openingNumber) = phases[source], openingNumber == number else {
            if case .success(let handle) = result { await closeOffThread(handle) }; return
        }
        let acceptable = active && !suspended && epoch == current && !expired.contains(source) && permitted.contains(source)
        switch result {
        case .success(let handle) where acceptable:
            do {
                // Application enrollment may suspend indefinitely. Neither the deadline nor Stop
                // may queue behind it; the opening generation and lease remain reserved meanwhile.
                leave()
                let enrollment: Result<Void, Error>
                do { try await participating(source); enrollment = .success(()) }
                catch { enrollment = .failure(error) }
                await enter()
                try enrollment.get()
                guard case .opening(let pendingNumber) = phases[source], pendingNumber == number,
                      active, !suspended, epoch == current, !expired.contains(source), permitted.contains(source)
                else { throw CaptureRuleError.invalid }
                // Enrollment is durable before the first callback can publish audio.
                try await writer.attach(handle, generation: number)
                prepared[source] = handle
                Thread.detachNewThread {
                    let started = Result { try handle.start() }
                    Task { await self.activated(source, number: number, epoch: current, handle: handle, result: started) }
                }
                return // The open deadline still covers a driver blocked in AudioDeviceStart.

            } catch {
                phases[source] = .closing(number, handle)
                await closeOffThread(handle); try? await writer.detach(handle)
            }
        case .success(let handle):
            phases[source] = .closing(number, handle); await closeOffThread(handle)
        case .failure(let error):
            if let status = halStatus(error) { openFailure = status }
            if let failure = error as? HALOpenFailure {
                pendingCleanup[source] = failure.resources
                cleanupErrors[source] = failure.failures
                await reportCleanup(source)
            }
        }
        deadline.removeValue(forKey: source)?.cancel()
        phases.removeValue(forKey: source); expired.remove(source)
        waiting.removeValue(forKey: source)?.resume(returning: false)
        if active { try? await writer.warn(source, .unavailable) }; schedule(source)
    }
    private func activated(_ source: CaptureSource, number: Int, epoch current: Int,
                           handle: HALDevice, result: Result<Void, Error>) async {
        await enter(); defer { leave() }
        guard case .opening(let openingNumber) = phases[source], openingNumber == number,
              prepared[source] === handle else { await closeOffThread(handle); return }
        prepared.removeValue(forKey: source); deadline.removeValue(forKey: source)?.cancel()
        if case .success = result, active, !suspended, epoch == current,
           !expired.contains(source), permitted.contains(source) {
            phases[source] = .attached(number, handle)
            waiting.removeValue(forKey: source)?.resume(returning: true)
            // A device-list change while this stand-in opened was spent: look once now.
            if source == .microphone { recheckChoice() }
            return
        }
        if case .failure(let error) = result, let status = halStatus(error) { openFailure = status }
        phases[source] = .closing(number, handle)
        await closeOffThread(handle)
        if stopped == nil { try? await writer.detach(handle) }
        if case .closing(let closingNumber, let closingHandle) = phases[source],
           closingNumber == number, closingHandle === handle { phases.removeValue(forKey: source) }
        expired.remove(source); waiting.removeValue(forKey: source)?.resume(returning: false)
        if active { try? await writer.warn(source, .unavailable) }; schedule(source)
    }
    private func reportCleanup(_ source: CaptureSource) async {
        try? await writer.cleanupFailures(source, (cleanupErrors[source] ?? []) + (defaultCleanupErrors[source] ?? []))
    }
    private func closeOffThread(_ handle: HALDevice) async {
        let closing = closing
        let failures = await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: closing(handle)) }
        }
        pendingCleanup[handle.source] = failures.isEmpty ? nil : handle.resources
        cleanupErrors[handle.source] = failures
        await reportCleanup(handle.source)
    }
    private func retryCleanup(_ source: CaptureSource) async {
        guard let resource = pendingCleanup[source] else { return }
        let failures = await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: resource.close()) }
        }
        pendingCleanup[source] = failures.isEmpty ? nil : resource
        cleanupErrors[source] = failures
        await reportCleanup(source)
    }
    private func closeAttached(_ source: CaptureSource) async {
        guard case .attached(let number, let handle) = phases[source] else { return }
        phases[source] = .closing(number, handle); handle.disable()
        await closeOffThread(handle)
        // The independent cleanup owner keeps the ring, registrations and lease if close failed.
        guard case .closing(let closingNumber, let closingHandle) = phases[source],
              closingNumber == number, closingHandle === handle else { return }
        try? await writer.detach(handle); phases.removeValue(forKey: source)
    }
    private func cancelWaiting() {
        for task in retry.values { task.cancel() }; retry.removeAll()
        for task in deadline.values { task.cancel() }; deadline.removeAll()
        for source in waiting.keys { expired.insert(source) }
        for continuation in waiting.values { continuation.resume(returning: false) }; waiting.removeAll()
    }
    private func schedule(_ source: CaptureSource) {
        guard active, started, !suspended, permitted.contains(source), retry[source] == nil, phases[source] == nil else { return }
        let current = epoch, delay = config.reopenAfterMs
        retry[source] = Task {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            await self.retryNow(source, epoch: current)
        }
    }
    private func retryNow(_ source: CaptureSource, epoch current: Int) async {
        await enter()
        guard epoch == current else { leave(); return }
        retry.removeValue(forKey: source)
        await retryCleanup(source)
        let ready = pendingCleanup[source] == nil
        if !ready { schedule(source) }
        leave()
        if ready { _ = await open(source) }
    }
    /// `revision`, when given, drops a change older than one already applied (recording R41).
    public func setPermissions(_ allowed: Set<CaptureSource>, revision: Int? = nil) async {
        await enter(); defer { leave() }
        if let revision { guard revision > permittedRevision else { return }; permittedRevision = revision }
        let removed = permitted.subtracting(allowed); permitted = allowed
        for source in removed {
            expired.insert(source); retry.removeValue(forKey: source)?.cancel()
            await closeAttached(source)
        }
        for source in allowed { schedule(source) }
    }
    private func suspendLocked() async {
        epoch += 1; suspended = true; reopening = false; monitor?.cancel(); monitor = nil
        for phase in phases.values { if case .attached(_, let handle) = phase { handle.disable() } }
        for handle in prepared.values { handle.disable() }
        for source in Array(defaults.keys) {
            let failures = defaults[source]!.remove()
            if failures.isEmpty { defaults.removeValue(forKey: source) }
            defaultCleanupErrors[source] = failures
            await reportCleanup(source)
        }
        if let watch = deviceList {
            let failures = watch.remove()
            if failures.isEmpty { deviceList = nil } else { defaultCleanupErrors[.microphone, default: []] += failures; await reportCleanup(.microphone) }
        }
        cancelWaiting()
        for source in CaptureSource.allCases { await retryCleanup(source) }
        for source in CaptureSource.allCases { await closeAttached(source) }
        writer.park(true)
    }
    /// `tick` is the Pause's instant, read at the click (R36): once both producers are quiet, both WAVs and their live
    /// tails end there, so audio a device delivered after the click, as while a Resume was still reopening, goes. A cut
    /// that fails is thrown and kept: Resume and Stop retry it first.
    public func pause(at tick: UInt64) async throws {
        await enter(); defer { leave() }
        guard active, !paused || reopening else { return }; paused = true; await suspendLocked()
        try await writer.end(at: max(0, clock.position(tick)))
    }
    /// The microphone the user chose (recording R41), nil for Automatic. While recording it takes over at once, through
    /// the device-change reopen; while paused, at Resume. The timeline and the WAVs go on, the gap being silence. When
    /// the device list cannot be watched, the choice still applies and the failure is thrown, so the user hears that a
    /// return of the microphone will not be noticed.
    public func setPreferredMicrophone(uid: String?, revision: Int? = nil) async throws {
        await enter()
        if let revision { guard revision > microphoneRevision else { leave(); return }; microphoneRevision = revision }
        guard uid != preferredMicrophone else {
            // Unchanged: a watching that is missing is installed again, so a success means the choice is watched.
            defer { leave() }
            if uid != nil, active, started, !suspended { try installDefaults() }
            return
        }
        preferredMicrophone = uid
        guard active, started, !suspended else { leave(); return }
        var watching: Error?
        do { try installDefaults() } catch { watching = error } // the device list, now that a microphone is chosen
        switch phases[.microphone] {
        case .attached?:
            await closeAttached(.microphone)
            leave()
            _ = await open(.microphone) // a failed open schedules its own retry
        case .opening?:
            // The open in flight used the old choice: its result is dropped and the microphone opened again.
            expired.insert(.microphone); leave()
        default: leave()
        }
        if let watching { throw watching }
    }
    /// Retry after the watching of a chosen microphone failed (recording R41): it is installed again, and the microphone
    /// is looked for at once, though the choice is unchanged. A failure is thrown again.
    public func rewatchMicrophone() async throws {
        await enter(); defer { leave() }
        guard active, started, !suspended, preferredMicrophone != nil else { return }
        try installDefaults()
        // A lookup past its watchdog stays reserved and its answer still counts; Retry starts a fresh one beside it.
        if lookupStalled { lookupStalled = false; lookingUp = true; Task { await lookUp() } } else { recheckChoice() }
    }
    /// The chosen microphone, while the default stands in for it.
    private func standInForChoice() -> String? {
        guard let preferred = preferredMicrophone, case .attached(_, let handle) = phases[.microphone], handle.binding == .fallback else { return nil }
        return preferred
    }
    /// Looks whether a chosen microphone came back, to take over from the default standing in for it. Any other change
    /// of the device list, Delia's own private devices included, reopens nothing. One worker looks at a time; a change
    /// while it runs is looked at once more after it returns.
    private func recheckChoice() {
        guard standInForChoice() != nil else { return }
        if lookingUp { lookAgain = true; return }
        lookingUp = true
        Task { await lookUp() }
    }
    /// The HAL lookup runs on its own thread, outside the transition gate, so Pause and Stop never wait for it; nothing
    /// waits for it either, so an answer that comes late is still acted on. The microphone is reopened only while the
    /// default still stands in for the same choice.
    private func lookUp() async {
        var mine = 0
        while let preferred = standInForChoice() {
            lookAgain = false
            lookupNumber += 1; mine = lookupNumber
            let present = present, number = mine, watchdog = config.mac.lookupWatchdogMs
            // The watchdog runs on its own task, outside the transition gate; it only reports, the worker stays reserved.
            let watch = Task {
                do { try await Task.sleep(for: .milliseconds(watchdog)) } catch { return }
                await self.lookupOverdue(number)
            }
            let back = await withCheckedContinuation { continuation in
                Thread.detachNewThread { continuation.resume(returning: present(preferred)) }
            }
            watch.cancel()
            if mine == lookupNumber { lookupStalled = false }
            if back {
                await enter()
                let takeOver = active && !suspended && standInForChoice() == preferred
                if takeOver { await closeAttached(.microphone); schedule(.microphone) }
                leave()
                if takeOver { break }
            }
            // A Retry started a newer lookup while this one hung: its late answer was used above, and the newer one goes on.
            guard mine == lookupNumber else { return }
            if !lookAgain { break } // else the choice or the list changed meanwhile: look again
        }
        if mine == 0 || mine == lookupNumber { lookingUp = false }
    }
    private func lookupOverdue(_ number: Int) { if number == lookupNumber, lookingUp { lookupStalled = true } }
    public func willSleep() async {
        await enter(); defer { leave() }
        if active && !suspended { await suspendLocked() }
    }
    @discardableResult public func resume() async throws -> Bool {
        await enter()
        guard active, paused, !reopening else { leave(); return false }
        // No device reopens over audio a failed Pause cut left after its boundary (R36).
        do { try await writer.repair() } catch { leave(); throw error }
        do { try reopenLocked() } catch { await suspendLocked(); leave(); throw error }
        reopening = true
        let current = epoch
        leave()
        async let mic = open(.microphone)
        async let system = open(.system)
        let result = await (mic, system)
        await enter(); defer { leave() }
        guard active, epoch == current, !suspended else { return false }
        reopening = false
        if result.0 || result.1 { paused = false; return true }
        await suspendLocked() // No source reopened, permitted or not: preserve the explicit pause for another Resume.
        return false
    }
    public func didWake() async throws {
        await enter(); defer { leave() }
        if active && suspended && !paused {
            try reopenLocked()
            for source in CaptureSource.allCases { schedule(source) }
        }
    }
    private func reopenLocked() throws {
        try installDefaults()
        suspended = false; writer.park(false); beginMonitor()
    }
    public func snapshot() async throws -> [SourceSnapshot] {
        await enter(); defer { leave() }
        if let stopAttempt { return currentResult(stopAttempt).sources }
        // Before the start no writer runs: waiting for one here, gate held, would hold the start itself for ever.
        guard writerRunning else { return [] }
        return try await writer.snapshot(now: mach_continuous_time())
    }
    public func live(_ source: CaptureSource) async throws -> LiveSlice {
        await enter(); defer { leave() }
        if let tail = finalTails[source] { return tail }
        return try await writer.live(source, now: mach_continuous_time())
    }
    private func currentResult(_ result: CaptureResult) -> CaptureResult {
        var sources = result.sources
        for index in sources.indices {
            let source = sources[index].info.kind
            sources[index].cleanupFailures = (cleanupErrors[source] ?? []) + (defaultCleanupErrors[source] ?? [])
        }
        let pending = CaptureSource.allCases.filter {
            phases[$0] != nil || pendingCleanup[$0] != nil || defaults[$0] != nil || ($0 == .microphone && deviceList != nil)
        }
        return CaptureResult(finalization: result.finalization, cleanupPendingSources: pending, samples: result.samples, sources: sources)
    }
    /// `pausedAt` is the instant of a Pause this Stop overtook: the audio after it goes, as the Pause would have dropped it.
    public func stop(at tick: UInt64, pausedAt pause: UInt64? = nil) async throws -> CaptureResult {
        await enter(); defer { leave() }
        if let stopped { return stopped }
        if stopTarget == nil {
            stopTarget = max(0, clock.position(tick))
            stopPause = pause.map { min(stopTarget!, max(0, clock.position($0))) }
        }
        if !writerRunning { started = true; writer.start(); writerRunning = true }
        active = false; await suspendLocked()
        let samples = stopTarget!
        let finished = try await writer.finish(at: samples, silentFrom: stopPause)
        let result = currentResult(CaptureResult(finalization: finished.incomplete.isEmpty ? .complete : .incomplete(finished.incomplete),
            samples: samples, sources: finished.sources))
        finalTails = try await writer.tails()
        // Even an incomplete finalization releases the worker and recording activity. A later Stop
        // restarts only this writer, with the original target and retained files; no device reopens.
        await writer.halt(); writerRunning = false
        if let activity { ProcessInfo.processInfo.endActivity(activity) }; activity = nil
        stopAttempt = result
        if result.isComplete { stopped = result }
        return result
    }
    private func publish() async {
        await enter()
        guard active, !suspended else { leave(); return }
        let changedDefaults = Set(defaults.compactMap { source, watch in watch.takeFlags() != 0 ? source : nil })
        let listChanged = (deviceList?.takeFlags() ?? 0) != 0
        for source in changedDefaults {
            if case .opening = phases[source] {
                expired.insert(source); waiting.removeValue(forKey: source)?.resume(returning: false)
            }
        }
        if let values = try? await writer.snapshot(now: mach_continuous_time()) {
            for value in values where changedDefaults.contains(value.info.kind) || value.requiresReopen {
                // A chosen microphone that is connected does not follow the default input.
                if case .attached(let number, let handle) = phases[value.info.kind], number == value.generation,
                   value.requiresReopen || handle.binding != .preferred {
                    try? await writer.warn(value.info.kind, .disconnected)
                    await closeAttached(value.info.kind); schedule(value.info.kind)
                }
            }
        }
        if listChanged { recheckChoice() }
        let now = mach_continuous_time()
        guard let values = try? await writer.snapshot(now: now) else { leave(); return }
        sequence += 1
        let snapshot = CaptureSnapshot(recordingID: recordingID, generation: generation, sequence: sequence, sources: values,
                                       lookupStalled: lookupStalled, at: clock.position(now))
        leave() // Never call application code with the transition gate held.
        await changed(snapshot)
    }
}

