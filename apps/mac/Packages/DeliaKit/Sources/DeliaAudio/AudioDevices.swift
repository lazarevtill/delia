// The devices the microphone choice offers, read from the HAL (recording R41). Every read here may wait on the audio
// server, so callers run it off the main thread; nothing here runs in a real-time callback.

import CoreAudio
import DeliaCore

/// Every audio device, and the default input and output, as the HAL reports them now.
public struct AudioDevices: Sendable, Equatable {
    public var all: [AudioDevice] = []
    public var defaultInput: AudioDevice?
    public var defaultOutput: AudioDevice?
    public init(all: [AudioDevice] = [], defaultInput: AudioDevice? = nil, defaultOutput: AudioDevice? = nil) {
        self.all = all; self.defaultInput = defaultInput; self.defaultOutput = defaultOutput
    }
}

/// Reads the devices; a device whose properties cannot be read is left out. Once its task is cancelled it asks the sound
/// system nothing more, the default devices included, so a slow sound system does not keep a read nobody waits for.
public func readAudioDevices() -> AudioDevices {
    guard !Task.isCancelled else { return AudioDevices() }
    let system = AudioObjectID(kAudioObjectSystemObject)
    let ids: [AudioObjectID] = (try? halArray(system, kAudioHardwarePropertyDevices, scope: kAudioObjectPropertyScopeGlobal)) ?? []
    let all = ids.compactMap { Task.isCancelled ? nil : audioDevice($0) }
    func current(_ selector: AudioObjectPropertySelector) -> AudioDevice? {
        guard !Task.isCancelled, let id = try? halRead(system, selector, initial: AudioObjectID(0)), !Task.isCancelled else { return nil }
        return audioDevice(id)
    }
    return AudioDevices(all: all, defaultInput: current(kAudioHardwarePropertyDefaultInputDevice),
                        defaultOutput: current(kAudioHardwarePropertyDefaultOutputDevice))
}

func audioDevice(_ id: AudioObjectID) -> AudioDevice? {
    guard id != 0, let uid: CFString = try? halRead(id, kAudioDevicePropertyDeviceUID, initial: "" as CFString),
          let name: CFString = try? halRead(id, kAudioObjectPropertyName, initial: "" as CFString) else { return nil }
    let transport = (try? halRead(id, kAudioDevicePropertyTransportType, initial: UInt32(0))) ?? 0
    let kind = (try? halRead(id, kAudioObjectPropertyClass, initial: AudioClassID(0))) ?? 0
    let streams: [AudioStreamID] = (try? halArray(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)) ?? []
    return AudioDevice(uid: uid as String, name: name as String, transport: fourCharacters(transport), inputStreams: streams.count,
                       aggregate: kind == kAudioAggregateDeviceClassID || transport == kAudioDeviceTransportTypeAggregate)
}

func fourCharacters(_ value: UInt32) -> String {
    String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }, as: UTF8.self)
}

/// The device with this UID while it has an input stream, else nil.
func inputDevice(uid: String) -> AudioObjectID? {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var qualifier = uid as CFString, id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = withUnsafeMutablePointer(to: &qualifier) {
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
    }
    guard status == noErr, id != 0,
          let streams: [AudioStreamID] = try? halArray(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput),
          !streams.isEmpty else { return nil }
    return id
}

/// Which input a microphone open binds: the preferred device while it exists with input, else the default, and
/// whether that default is a fallback from a preferred device that is missing.
public enum MicrophoneBinding: Sendable { case followsDefault, preferred, fallback }
func microphoneBinding(preferred: String?, defaultDevice: AudioObjectID,
                       find: (String) -> AudioObjectID?) -> (device: AudioObjectID, binding: MicrophoneBinding) {
    guard let preferred else { return (defaultDevice, .followsDefault) }
    if let id = find(preferred) { return (id, .preferred) }
    return (defaultDevice, .fallback)
}
