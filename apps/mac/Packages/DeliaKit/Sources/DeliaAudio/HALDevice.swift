import AVFoundation
import CoreAudio
import DeliaAudioRT
import DeliaAudioControl
import DeliaCore
import Foundation

struct HALFailure: Error { let status: OSStatus }
func halCheck(_ status: OSStatus) throws { if status != noErr { throw HALFailure(status: status) } }
/// The HAL status an open or a start failed with, also when the cleanup after it failed too.
func halStatus(_ error: Error) -> OSStatus? { (((error as? HALOpenFailure)?.underlying ?? error) as? HALFailure)?.status }
func halRead<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, initial: T) throws -> T {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var value = initial, size = UInt32(MemoryLayout<T>.size)
    try withUnsafeMutablePointer(to: &value) { try halCheck(AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)) }
    return value
}
public struct HALCleanupFailure: Sendable, Equatable {
    public enum Operation: String, Sendable { case stop, destroyIOProc, destroyAggregate, destroyTap, removeListener }
    public let operation: Operation
    public let object: AudioObjectID
    public let status: OSStatus
}
struct HALCalls: Sendable {
    /// A test's handle has no device: its own `start` stands in for the driver's.
    var start: @Sendable (AudioObjectID, AudioDeviceIOProcID?) -> OSStatus = { $0 == 0 ? noErr : AudioDeviceStart($0, $1) }
    var stop: @Sendable (AudioObjectID, AudioDeviceIOProcID) -> OSStatus = { AudioDeviceStop($0, $1) }
    var destroyIOProc: @Sendable (AudioObjectID, AudioDeviceIOProcID) -> OSStatus = { AudioDeviceDestroyIOProcID($0, $1) }
    var destroyAggregate: @Sendable (AudioObjectID) -> OSStatus = { AudioHardwareDestroyAggregateDevice($0) }
    var destroyTap: @Sendable (AudioObjectID) -> OSStatus = { AudioHardwareDestroyProcessTap($0) }
    var addListener: @Sendable (AudioObjectID, UnsafePointer<AudioObjectPropertyAddress>, AudioObjectPropertyListenerProc, UnsafeMutableRawPointer) -> OSStatus = {
        AudioObjectAddPropertyListener($0, $1, $2, $3)
    }
    var removeListener: @Sendable (AudioObjectID, UnsafePointer<AudioObjectPropertyAddress>, AudioObjectPropertyListenerProc, UnsafeMutableRawPointer) -> OSStatus = {
        AudioObjectRemovePropertyListener($0, $1, $2, $3)
    }
}
/// Control-side exclusion only; never called by an IOProc or property callback.
/// A slot is retained through opening, use and the end of close, including timed-out probes.
final class SourceOpenGate: @unchecked Sendable {
    static let shared = SourceOpenGate()
    private let lock = NSLock()
    private var slots: [CaptureSource: Bool] = [:] // true for a permission probe
    private var releaseWaiters: [CaptureSource: [@Sendable () -> Void]] = [:]
    func isProbing(_ source: CaptureSource) -> Bool { lock.withLock { slots[source] == true } }
    func whenReleased(_ source: CaptureSource, _ retry: @escaping @Sendable () -> Void) {
        let available = lock.withLock {
            guard slots[source] != nil else { return true }
            releaseWaiters[source, default: []].append(retry)
            return false
        }
        // Registration and the free-slot check are atomic, so a release cannot be missed.
        if available { retry() }
    }
    final class Lease: Sendable {
        let gate: SourceOpenGate
        let source: CaptureSource
        fileprivate init(gate: SourceOpenGate, source: CaptureSource) { self.gate = gate; self.source = source }
        func open(_ opening: () throws -> HALDevice) throws -> HALDevice {
            do {
                let handle = try opening()
                handle.resources.releaseOpenSlot = { withExtendedLifetime(self) {} }
                return handle
            } catch let failure as HALOpenFailure {
                // Even a partially constructed handle can still own callbacks or a tap.
                failure.resources.releaseOpenSlot = { withExtendedLifetime(self) {} }
                throw failure
            }
        }
        deinit { gate.release(source) }
    }
    func claim(_ source: CaptureSource, probe: Bool = false) -> Lease? {
        lock.withLock {
            guard slots[source] == nil else { return nil }
            slots[source] = probe
            return Lease(gate: self, source: source)
        }
    }
    private func release(_ source: CaptureSource) {
        let waiters = lock.withLock {
            slots.removeValue(forKey: source)
            return releaseWaiters.removeValue(forKey: source) ?? []
        }
        for retry in waiters { retry() } // Callers may claim the source; never call them under the lock.
    }
}
/// Owned by one open/close worker. Its ring is shared with the writer and the HAL, never moved or resized.
final class HALDevice: @unchecked Sendable {
    let source: CaptureSource
    let format: AudioStreamBasicDescription
    let name: String
    let ring: PacketRing
    let resources: HALResources
    /// For the microphone: whether it follows the default input, is the preferred device, or the default because the
    /// preferred one is missing (recording R41).
    let binding: MicrophoneBinding
    /// The capturing device's UID, so the window can name the microphone actually recording (recording R41).
    let uid: String
    private var device: AudioObjectID { resources.device }
    private var tap: AudioObjectID { resources.tap }
    private var listeners: HALListeners { resources.listeners }
    private init(source: CaptureSource, format: AudioStreamBasicDescription,
                 name: String, ring: PacketRing, resources: HALResources, binding: MicrophoneBinding, uid: String) {
        self.source = source; self.format = format; self.name = name; self.ring = ring
        self.resources = resources; self.binding = binding; self.uid = uid; resources.ring = ring
    }
    convenience init(testSource: CaptureSource, format: AudioStreamBasicDescription, ring: PacketRing,
                     closing: @escaping @Sendable () -> Void = {}, calls: HALCalls = HALCalls(),
                     device: AudioObjectID = 0, tap: AudioObjectID = 0, proc: AudioDeviceIOProcID? = nil,
                     binding: MicrophoneBinding = .followsDefault, uid: String = "synthetic") {
        let resources = HALResources(source: testSource, calls: calls)
        resources.device = device; resources.tap = tap; resources.proc = proc; resources.closeAction = closing
        self.init(source: testSource, format: format, name: "synthetic", ring: ring, resources: resources, binding: binding, uid: uid)
    }
    func disable() { resources.lock.withLock { resources.startAllowed = false; ring.enable(false) } }
    func start() throws {
        try resources.lock.withLock {
            guard resources.startAllowed, !resources.closed else { throw CaptureRuleError.invalid }; ring.enable(true)
        }
        try halCheck(resources.calls.start(device, resources.proc))
    }
    /// `preferred` is the UID of the microphone the user chose; the default input stands in while it is missing.
    static func open(_ source: CaptureSource, config: CaptureConfig, number: Int, name: String, preferred: String? = nil) throws -> HALDevice {
        if source == .microphone && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            throw HALFailure(status: kAudioDevicePermissionsError)
        }
        let selector = source == .microphone ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        let defaultDevice: AudioObjectID = try halRead(AudioObjectID(kAudioObjectSystemObject), selector, initial: UInt32(0))
        let (current, binding) = source == .microphone
            ? microphoneBinding(preferred: preferred, defaultDevice: defaultDevice, find: inputDevice(uid:)) : (defaultDevice, .followsDefault)
        guard current != 0 else { throw HALFailure(status: kAudioHardwareBadDeviceError) }
        let deviceName: CFString = try halRead(current, kAudioObjectPropertyName, initial: "" as CFString)
        let deviceUID: CFString = try halRead(current, kAudioDevicePropertyDeviceUID, initial: "" as CFString)
        var tap: AudioObjectID = 0, device = current
        let resources = HALResources(source: source)
        var desc: CATapDescription?
        do {
            let format: AudioStreamBasicDescription
            var stream: AudioStreamID = 0, firstChannel: UInt32 = 1
            if source == .system {
                let uid = deviceUID
                var pid = getpid(), own: AudioObjectID = 0, size = UInt32(MemoryLayout<AudioObjectID>.size)
                var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                try halCheck(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                    UInt32(MemoryLayout<pid_t>.size), &pid, &size, &own))
                guard own != 0 else { throw HALFailure(status: kAudioHardwareBadObjectError) }
                let description = CATapDescription(excludingProcesses: [own], deviceUID: uid as String, stream: 0)
                description.name = name; description.isPrivate = true; description.muteBehavior = .unmuted
                desc = description
                try halCheck(AudioHardwareCreateProcessTap(description, &tap))
                format = try halRead(tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
                let composition: [String: Any] = [
                    kAudioAggregateDeviceNameKey: name,
                    kAudioAggregateDeviceUIDKey: UUID().uuidString,
                    kAudioAggregateDeviceIsPrivateKey: true,
                    kAudioAggregateDeviceIsStackedKey: false,
                    kAudioAggregateDeviceMainSubDeviceKey: uid,
                    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
                    kAudioAggregateDeviceTapAutoStartKey: false,
                    kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                      kAudioSubTapDriftCompensationKey: true]]
                ]
                device = 0
                try halCheck(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device))
            } else {
                let streams: [AudioStreamID] = try halArray(current, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
                guard let first = streams.first else { throw CaptureRuleError.invalid }; stream = first
                format = try halRead(stream, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
                firstChannel = try halRead(stream, kAudioStreamPropertyStartingChannel, initial: UInt32(1))
            }
            guard format.mSampleRate > 0, format.mChannelsPerFrame > 0,
                  format.mChannelsPerFrame <= config.mac.ringChannels, format.mBytesPerFrame > 0,
                  format.mFormatID == kAudioFormatLinearPCM,
                  format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else { throw CaptureRuleError.invalid }
            _ = try SourceConverter(format) // validate before registering the callback
            let layout = try halLayout(device)
            let mapping = try bufferMapping(source: source, format: format, layout: layout, firstChannel: Int(firstChannel))
            let ring = try PacketRing(slots: config.writerQueue, frames: config.mac.ringFrames, format: format, number: number,
                mapping: mapping, totalBuffers: layout.count)
            resources.device = device; resources.tap = tap
            let handle = HALDevice(source: source, format: format, name: deviceName as String, ring: ring, resources: resources, binding: binding, uid: deviceUID as String)
            // Ownership has transferred: on a start failure the handle cleans itself up exactly once.
            device = 0; tap = 0
            // Device listeners are installed before the IOProc is registered or started. Their C callbacks only set flags.
            for watch in captureWatches(source: source, device: handle.device, tap: handle.tap, stream: stream) {
                try handle.listeners.add(watch.id, watch.selector, scope: watch.scope, kind: watch.kind,
                    flags: DeliaRTRingFlags(ring.raw))
            }
            try halCheck(AudioDeviceCreateIOProcID(handle.device, DeliaAudioRTIOProc, UnsafeMutableRawPointer(ring.raw), &resources.proc))
            // Close both the default-change (or the preferred device's removal) and format-change races across registration.
            let latest: AudioObjectID = binding == .preferred ? preferred.flatMap(inputDevice(uid:)) ?? 0
                : try halRead(AudioObjectID(kAudioObjectSystemObject), selector, initial: UInt32(0))
            let latestFormat: AudioStreamBasicDescription = try source == .system
                ? halRead(handle.tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
                : halRead(stream, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
            try validateBinding(current == latest && sameFormat(format, latestFormat) && layout == halLayout(handle.device))
            guard ring.takeFlags() == 0 else { throw CaptureRuleError.invalid }
            withExtendedLifetime(desc) {}
            return handle
        } catch {
            if source == .system && device != 0 && device != current { resources.device = device }
            if tap != 0 { resources.tap = tap }
            let failures = resources.close()
            if !failures.isEmpty { throw HALOpenFailure(underlying: error, resources: resources, failures: failures) }
            throw error
        }
    }
    @discardableResult func close() -> [HALCleanupFailure] { resources.close() }
    deinit { if !resources.cleanupAttempted { resources.close() } }
}
struct HALOpenFailure: Error {
    let underlying: Error
    let resources: HALResources
    let failures: [HALCleanupFailure]
}
/// Failed cleanup has an explicit owner even after an open fails or the Swift handle is released.
/// Retrying is control-side only; no background polling or real-time allocation is introduced.
protocol HALPendingCleanup: AnyObject, Sendable {
    func close() -> [HALCleanupFailure]
}
final class HALCleanupRetainer: @unchecked Sendable {
    static let shared = HALCleanupRetainer()
    private let lock = NSLock()
    private var pending: [ObjectIdentifier: any HALPendingCleanup] = [:]
    func update(_ resource: any HALPendingCleanup, failed: Bool) {
        lock.withLock { pending[ObjectIdentifier(resource)] = failed ? resource : nil }
    }
    func retry(_ id: ObjectIdentifier) -> [HALCleanupFailure] {
        let resource = lock.withLock { pending[id] }
        return resource?.close() ?? []
    }
}
final class HALResources: HALPendingCleanup, @unchecked Sendable {
    let lock = NSLock()
    let source: CaptureSource
    let calls: HALCalls
    let listeners: HALListeners
    var ring: PacketRing?
    var device: AudioObjectID = 0
    var tap: AudioObjectID = 0
    var proc: AudioDeviceIOProcID?
    var stopped = false
    var startAllowed = true
    var closed = false
    var cleanupAttempted = false
    var closeAction: (@Sendable () -> Void)?
    var releaseOpenSlot: (@Sendable () -> Void)?
    init(source: CaptureSource, calls: HALCalls = HALCalls()) {
        self.source = source; self.calls = calls; listeners = HALListeners(calls: calls)
    }
    @discardableResult func close() -> [HALCleanupFailure] {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return [] }
        cleanupAttempted = true
        startAllowed = false; ring?.enable(false)
        var failures = listeners.remove()
        func checked(_ status: OSStatus, _ operation: HALCleanupFailure.Operation, _ object: AudioObjectID) -> Bool {
            if status == noErr { return true }
            failures.append(HALCleanupFailure(operation: operation, object: object, status: status)); return false
        }
        closeAction?(); closeAction = nil
        if let proc {
            if !stopped { stopped = checked(calls.stop(device, proc), .stop, device) }
            if stopped && checked(calls.destroyIOProc(device, proc), .destroyIOProc, device) { self.proc = nil }
        }
        // Never destroy an object while a registration still references its callback context.
        if self.proc == nil && listeners.isEmpty {
            if source != .system { device = 0 }
            else if device != 0 && checked(calls.destroyAggregate(device), .destroyAggregate, device) { device = 0 }
            if device == 0 && tap != 0 && checked(calls.destroyTap(tap), .destroyTap, tap) { tap = 0 }
        }
        closed = failures.isEmpty && self.proc == nil && device == 0 && tap == 0 && listeners.isEmpty
        HALCleanupRetainer.shared.update(self, failed: !closed)
        if closed { releaseOpenSlot?(); releaseOpenSlot = nil }
        return failures
    }
}

struct HALWatch {
    let id: AudioObjectID
    let selector: AudioObjectPropertySelector
    var scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    var kind: Int = 0
}
func captureWatches(source: CaptureSource, device: AudioObjectID, tap: AudioObjectID, stream: AudioStreamID) -> [HALWatch] {
    var result = [HALWatch(id: device, selector: kAudioDevicePropertyDeviceIsAlive),
        HALWatch(id: device, selector: kAudioDevicePropertyIOStoppedAbnormally, kind: 2),
        HALWatch(id: device, selector: kAudioDeviceProcessorOverload, kind: 1),
        HALWatch(id: device, selector: kAudioDevicePropertyNominalSampleRate),
        HALWatch(id: device, selector: kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)]
    if source == .system { result.append(HALWatch(id: tap, selector: kAudioTapPropertyFormat)) }
    else { result.append(HALWatch(id: stream, selector: kAudioStreamPropertyVirtualFormat)) }
    return result
}
func validateBinding(_ unchanged: Bool) throws { if !unchanged { throw CaptureRuleError.invalid } }
func sameFormat(_ a: AudioStreamBasicDescription, _ b: AudioStreamBasicDescription) -> Bool {
    a.mSampleRate == b.mSampleRate && a.mFormatID == b.mFormatID && a.mFormatFlags == b.mFormatFlags &&
        a.mBytesPerPacket == b.mBytesPerPacket && a.mFramesPerPacket == b.mFramesPerPacket &&
        a.mBytesPerFrame == b.mBytesPerFrame && a.mChannelsPerFrame == b.mChannelsPerFrame && a.mBitsPerChannel == b.mBitsPerChannel
}
func halArray<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) throws -> [T] {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0; try halCheck(AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size))
    guard Int(size) % MemoryLayout<T>.stride == 0 else { throw CaptureRuleError.invalid }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: max(1, Int(size)), alignment: MemoryLayout<T>.alignment)
    defer { raw.deallocate() }; try halCheck(AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw))
    return Array(UnsafeBufferPointer(start: raw.assumingMemoryBound(to: T.self), count: Int(size) / MemoryLayout<T>.stride))
}
func halLayout(_ device: AudioObjectID) throws -> [UInt32] {
    var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
        mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0; try halCheck(AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size))
    guard size >= MemoryLayout<AudioBufferList>.size else { throw CaptureRuleError.invalid }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }; try halCheck(AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw))
    return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).map(\.mNumberChannels)
}
/// All property callbacks, including overload and abnormal-stop, are plain C and only set a flag.
final class HALListeners: @unchecked Sendable {
    private let storage: HALListenerStorage
    var flags: OpaquePointer { storage.flags }
    var isEmpty: Bool { storage.entries.isEmpty }
    init(calls: HALCalls = HALCalls()) { storage = HALListenerStorage(calls: calls) }
    func add(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
             kind: Int = 0, flags supplied: OpaquePointer? = nil) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        let proc: AudioObjectPropertyListenerProc
        if kind == 1 { proc = DeliaAudioRTOverload }
        else if kind == 2 { proc = DeliaAudioRTAbnormal }
        else { proc = DeliaAudioRTChanged }
        let context = supplied ?? flags
        try halCheck(storage.calls.addListener(id, &address, proc, UnsafeMutableRawPointer(context)))
        storage.entries.append((id, address, proc, context))
    }
    func takeFlags() -> UInt32 { DeliaRTTakeFlags(flags) }
    @discardableResult func remove() -> [HALCleanupFailure] { storage.close() }
    deinit { storage.close() }
}
private final class HALListenerStorage: HALPendingCleanup, @unchecked Sendable {
    let flags: OpaquePointer = DeliaRTCreateFlags()!
    let calls: HALCalls
    var entries: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerProc, OpaquePointer)] = []
    init(calls: HALCalls) { self.calls = calls }
    @discardableResult func close() -> [HALCleanupFailure] {
        var failures: [HALCleanupFailure] = []
        entries = entries.filter { id, address, proc, context in
            var address = address
            let status = calls.removeListener(id, &address, proc, UnsafeMutableRawPointer(context))
            if status != noErr { failures.append(HALCleanupFailure(operation: .removeListener, object: id, status: status)) }
            return status != noErr
        }
        HALCleanupRetainer.shared.update(self, failed: !entries.isEmpty)
        return failures
    }
    deinit { DeliaRTDestroyFlags(flags) }
}
