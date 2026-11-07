// Which microphones a person is offered (recording R41): the pure rule over what the HAL says about each device, so the
// fixture in `shared/fixtures/mac-capture/devices.json` pins it without any device.

/// One audio device as the microphone choice sees it.
public struct AudioDevice: Codable, Sendable, Equatable {
    public var uid: String
    public var name: String
    /// The transport type's four characters, as `bltn`, `blue`, `usb ` or `virt`.
    public var transport: String
    public var inputStreams: Int
    public var aggregate: Bool
    public init(uid: String, name: String, transport: String, inputStreams: Int, aggregate: Bool) {
        self.uid = uid; self.name = name; self.transport = transport; self.inputStreams = inputStreams; self.aggregate = aggregate
    }
}

/// What a person would recognise a microphone as, in the order they are offered.
public enum MicrophoneKind: String, Codable, Sendable, CaseIterable {
    case builtIn, airpods, bluetooth, wired, iphone, headphones
}

/// A device's kind, or nil for one never offered: no input, an aggregate (Delia's own private one too), or one apps
/// make (`virt`, as BlackHole, Zoom, Teams and Loopback are), AirPlay or an unknown transport.
public func microphoneKind(_ device: AudioDevice) -> MicrophoneKind? {
    guard device.inputStreams > 0, !device.aggregate else { return nil }
    switch device.transport {
    case "bltn": return device.uid.contains("Headphone") ? .headphones : .builtIn
    case "blue", "blea": return device.name.localizedCaseInsensitiveContains("AirPods") ? .airpods : .bluetooth
    case "usb ", "thun", "1394", "pci ", "eavb", "hdmi", "dprt": return .wired
    case "ccwd", "ccwl": return .iphone
    default: return nil
    }
}

/// The microphones offered after Automatic: by kind, in the HAL's order within a kind, at most `limit`.
public func microphoneChoices(_ devices: [AudioDevice], limit: Int) -> [(device: AudioDevice, kind: MicrophoneKind)] {
    let offered = devices.compactMap { device in microphoneKind(device).map { (device: device, kind: $0) } }
    let order = MicrophoneKind.allCases
    return Array(offered.enumerated().sorted {
        (order.firstIndex(of: $0.element.kind)!, $0.offset) < (order.firstIndex(of: $1.element.kind)!, $1.offset)
    }.map(\.element).prefix(limit))
}

/// The headphones tip: the microphone in use is the built-in one and the sound plays from the built-in speakers.
public func suggestsHeadphones(microphone: AudioDevice?, output: AudioDevice?) -> Bool {
    guard let microphone, let output else { return false }
    return microphoneKind(microphone) == .builtIn && output.transport == "bltn" && !output.uid.contains("Headphone")
}
