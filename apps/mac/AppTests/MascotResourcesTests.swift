import Foundation
import Testing

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
private let files = ["shared/brand/mascot/delia-base.svg", "shared/brand/mascot/delia-recording.svg", "shared/brand/mascot/delia-ready.svg",
                     "shared/brand/tokens/delia-colours.json", "shared/config/presence.json"]

/// A fresh bundle folder (Bundle caches by path) holding the five files the mascot reads, one of them left out or edited.
private func bundle(without: String? = nil, editing file: String? = nil, _ old: String = "", _ new: String = "") throws -> Bundle {
    let dir = FileManager.default.temporaryDirectory.appending(path: "delia-mascot-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for path in files {
        let name = URL(filePath: path).lastPathComponent
        guard name != without else { continue }
        var text = try String(contentsOf: root.appending(path: path), encoding: .utf8)
        if name == file {
            #expect(text.contains(old), "\(name) has no \(old)")
            text = text.replacingOccurrences(of: old, with: new)
        }
        try Data(text.utf8).write(to: dir.appending(path: name))
    }
    return try #require(Bundle(url: dir))
}

// docs/brand/identity.md, Mac: the app reads the mascot once at startup
@Test func startupReadsTheMascotArtColoursAndTimingsFromTheBundle() throws {
    let loaded = try MascotResources.load(try bundle())
    #expect(loaded.art.base.circles.count == 2 && loaded.art.recording.groupTransform.scale == 0.9375 && loaded.art.ready.path(cls: "check") != nil)
    #expect(loaded.colours.tokens.brand.eyes == "#252530" && loaded.presence.waveFps == 30 && loaded.presence.blinkMs == 120
           && loaded.presence.hoverCardTransitionMs == 150 && loaded.presence.readyFadeMs == 600 && loaded.presence.island.openWidthPoints == 460
           && loaded.presence.island.springDamping == 0.72)
}

// docs/brand/identity.md, Mac: a missing, unreadable or invalid file stops startup with check-configuration
@Test func aMissingOrInvalidMascotFileIsAConfigurationFault() throws {
    let faults = [
        try bundle(without: "delia-ready.svg"), try bundle(without: "delia-colours.json"), try bundle(without: "presence.json"),
        try bundle(editing: "delia-recording.svg", "translate(4 10)", "rotate(4)"),
        try bundle(editing: "delia-base.svg", "stop-color=\"#FF8575\"", "stop-color=\"coral\""),
        try bundle(editing: "delia-colours.json", "\"eyes\": \"#252530\"", "\"eyes\": \"#25253\""),
        try bundle(editing: "presence.json", "\"blinkMs\": 120", "\"blinkMs\": 0"),
        try bundle(editing: "presence.json", "\"levelIntervalMs\": 100", "\"levelIntervalMs\": 33"),
        try bundle(editing: "presence.json", "\"hoverCardTransitionMs\": 150", "\"hoverCardTransitionMs\": 0"),
        try bundle(editing: "presence.json", "\"hoverCardTransitionMs\": 150", "\"hoverCardTransitionMs\": 1.5"),
        try bundle(editing: "presence.json", "\"readyFadeMs\": 600", "\"readyFadeMs\": 0"),
        try bundle(editing: "presence.json", "\"readyFadeMs\": 600", "\"readyFadeMs\": 0.5"),
        try bundle(editing: "presence.json", "\"openWidthPoints\": 460", "\"openWidthPoints\": 0"),
        try bundle(editing: "presence.json", "\"springDamping\": 0.72", "\"springDamping\": 1.5"),
        try bundle(editing: "presence.json", "\"springResponseMs\": 500", "\"springResponseMs\": 0.5"),
        try bundle(editing: "presence.json", "\"recordingOpenHeightPoints\": 204", "\"recordingOpenHeightPoints\": 100"),
        try bundle(editing: "presence.json", "\"island\": {", "\"islands\": {"),
        try bundle(editing: "presence.json", "\"meterHeightPoints\": 3", "\"meterHeightPoints\": 0"),
    ]
    for fault in faults {
        #expect(throws: StartupFailure.checkConfiguration, "\(fault.bundleURL.lastPathComponent)") { try MascotResources.load(fault) }
    }
}

// docs/brand/motion.md, Mac mascot view: the level is read no faster than the wave may redraw
@Test func presenceRequiresTheLevelReadNoFasterThanTheWave() throws {
    let file = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "shared/config/presence.json"))) as? [String: Any]
    func presence(levelIntervalMs: Int, waveFps: Int) throws -> PresenceConfig {
        var json = try #require(file); json["levelIntervalMs"] = levelIntervalMs; json["waveFps"] = waveFps
        return try JSONDecoder().decode(PresenceConfig.self, from: JSONSerialization.data(withJSONObject: json))
    }
    for (interval, fps) in [(100, 30), (34, 30), (125, 8), (1000, 1)] { #expect(throws: Never.self) { try presence(levelIntervalMs: interval, waveFps: fps).validate() } }
    for (interval, fps) in [(33, 30), (100, 5), (124, 8), (100, 0)] {
        #expect(throws: (any Error).self, "\(interval) ms at \(fps) fps") { try presence(levelIntervalMs: interval, waveFps: fps).validate() }
    }
}
