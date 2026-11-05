import AVFoundation
import CoreAudio
import DeliaAudioRT
import DeliaAudioControl
import DeliaCore
import Foundation

struct HALFailure: Error { let status: OSStatus }
func halCheck(_ status: OSStatus) throws { if status != noErr { throw HALFailure(status: status) } }
func halRead<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, initial: T) throws -> T {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var value = initial, size = UInt32(MemoryLayout<T>.size)
    try withUnsafeMutablePointer(to: &value) { try halCheck(AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)) }
    return value
}
/// Control-side exclusion only; never called by an IOProc or property callback.
/// A slot is retained through opening, use and the end of close, including timed-out probes.
final class SourceOpenGate: @unchecked Sendable {
    static let shared = SourceOpenGate()
    private let lock = NSLock()
    private var slots: [CaptureSource: Bool] = [:] // true for a permission probe
    func isProbing(_ source: CaptureSource) -> Bool { lock.withLock { slots[source] == true } }
    final class Lease: Sendable {
        let gate: SourceOpenGate
        let source: CaptureSource
        fileprivate init(gate: SourceOpenGate, source: CaptureSource) { self.gate = gate; self.source = source }
        func open(_ opening: () throws -> HALDevice) throws -> HALDevice {
            let handle = try opening()
            // The handle retains the lease until close has finished; errors release it with the worker.
            handle.releaseOpenSlot = { withExtendedLifetime(self) {} }
            return handle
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
    private func release(_ source: CaptureSource) { lock.withLock { _ = slots.removeValue(forKey: source) } }
}
/// Owned by one open/close worker. Its ring is shared with the writer and the HAL, never moved or resized.
final class HALDevice: @unchecked Sendable {
    let source: CaptureSource
    let format: AudioStreamBasicDescription
    let name: String
    let ring: PacketRing
    private var device: AudioObjectID
    private var tap: AudioObjectID
    private let closeLock = NSLock()
    private let listeners = HALListeners()
    private var closeAction: (@Sendable () -> Void)?
    fileprivate var releaseOpenSlot: (@Sendable () -> Void)?
    private var closed = false
    private var startAllowed = true
    private var proc: AudioDeviceIOProcID?
    private init(source: CaptureSource, watched: AudioObjectID, format: AudioStreamBasicDescription,
                 name: String, ring: PacketRing, device: AudioObjectID, tap: AudioObjectID) {
        self.source = source; self.format = format
        self.name = name; self.ring = ring; self.device = device; self.tap = tap
    }
    convenience init(testSource: CaptureSource, format: AudioStreamBasicDescription, ring: PacketRing,
                     closing: @escaping @Sendable () -> Void = {}) {
        self.init(source: testSource, watched: 0, format: format, name: "synthetic", ring: ring, device: 0, tap: 0)
        closeAction = closing
    }
    func disable() { closeLock.withLock { startAllowed = false; ring.enable(false) } }
    func start() throws {
        try closeLock.withLock {
            guard startAllowed, !closed else { throw CaptureRuleError.invalid }; ring.enable(true)
        }
        if device != 0 { try halCheck(AudioDeviceStart(device, proc)) }
    }
    static func open(_ source: CaptureSource, config: CaptureConfig, number: Int, name: String) throws -> HALDevice {
        if source == .microphone && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            throw HALFailure(status: kAudioDevicePermissionsError)
        }
        let selector = source == .microphone ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        let current: AudioObjectID = try halRead(AudioObjectID(kAudioObjectSystemObject), selector, initial: UInt32(0))
        guard current != 0 else { throw HALFailure(status: kAudioHardwareBadDeviceError) }
        let deviceName: CFString = try halRead(current, kAudioObjectPropertyName, initial: "" as CFString)
        var tap: AudioObjectID = 0, device = current
        var desc: CATapDescription?
        do {
            let format: AudioStreamBasicDescription
            var stream: AudioStreamID = 0, firstChannel: UInt32 = 1
            if source == .system {
                let uid: CFString = try halRead(current, kAudioDevicePropertyDeviceUID, initial: "" as CFString)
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
            let handle = HALDevice(source: source, watched: current, format: format, name: deviceName as String,
                ring: ring, device: device, tap: tap)
            // Ownership has transferred: on a start failure the handle cleans itself up exactly once.
            device = 0; tap = 0
            // Device listeners are installed before the IOProc is registered or started. Their C callbacks only set flags.
            for watch in captureWatches(source: source, device: handle.device, tap: handle.tap, stream: stream) {
                try handle.listeners.add(watch.id, watch.selector, scope: watch.scope, kind: watch.kind,
                    flags: DeliaRTRingFlags(ring.raw))
            }
            try halCheck(AudioDeviceCreateIOProcID(handle.device, DeliaAudioRTIOProc, UnsafeMutableRawPointer(ring.raw), &handle.proc))
            // Close both the default-change and format-change races across registration.
            let latest: AudioObjectID = try halRead(AudioObjectID(kAudioObjectSystemObject), selector, initial: UInt32(0))
            let latestFormat: AudioStreamBasicDescription = try source == .system
                ? halRead(handle.tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
                : halRead(stream, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
            try validateBinding(current == latest && sameFormat(format, latestFormat) && layout == halLayout(handle.device))
            guard ring.takeFlags() == 0 else { throw CaptureRuleError.invalid }
            withExtendedLifetime(desc) {}
            return handle
        } catch {
            if source == .system && device != 0 && device != current { AudioHardwareDestroyAggregateDevice(device) }
            if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
            throw error
        }
    }
    func close() {
        closeLock.lock(); defer { closeLock.unlock() }
        guard !closed else { return }; closed = true
        ring.enable(false)
        listeners.remove()
        closeAction?()
        if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
        proc = nil
        if source == .system && device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        device = 0; tap = 0
        releaseOpenSlot?(); releaseOpenSlot = nil
    }
    deinit { close() }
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
    let flags: OpaquePointer = DeliaRTCreateFlags()!
    private var entries: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerProc, OpaquePointer)] = []
    func add(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
             kind: Int = 0, flags supplied: OpaquePointer? = nil) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        let proc: AudioObjectPropertyListenerProc
        if kind == 1 { proc = DeliaAudioRTOverload }
        else if kind == 2 { proc = DeliaAudioRTAbnormal }
        else { proc = DeliaAudioRTChanged }
        let context = supplied ?? flags
        try halCheck(AudioObjectAddPropertyListener(id, &address, proc, UnsafeMutableRawPointer(context)))
        entries.append((id, address, proc, context))
    }
    func takeFlags() -> UInt32 { DeliaRTTakeFlags(flags) }
    func remove() {
        for (id, var address, proc, context) in entries {
            AudioObjectRemovePropertyListener(id, &address, proc, UnsafeMutableRawPointer(context))
        }
        entries.removeAll()
    }
    deinit { remove(); DeliaRTDestroyFlags(flags) }
}
