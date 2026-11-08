// The test-only runtime: the fields of `DeliaApp.swift`'s `AppRuntime` that the views and tests read, built with the
// real controllers and transcription over a temporary data folder and the shared files the host copies (the host never
// compiles `DeliaApp.swift`). The composition is the app's own `connectNotes`.
import DeliaAudio
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation

@MainActor final class AppRuntime {
    let setup: SetupController
    let permissions: PermissionController
    let recording: RecordingController
    let mascot: MascotResources
    let transcription: TranscriptionApp
    let library: NotesLibrary
    let feed = RecordingFeed()
    let ui = UIState()
    let appSettings: AppSettings
    let shortcuts: ShortcutsConfig
    let microphones: MicrophoneList
    private(set) lazy var hotKeys = HotKey.Registry { [weak self] in if let self { toggleRecording(self, library) } }
    init(dir: DataDir) throws {
        let shared = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared")
        func data(_ path: String) throws -> Data { try Data(contentsOf: shared.appending(path: path)) }
        func json<T: Decodable>(_ path: String) throws -> T { try JSONDecoder().decode(T.self, from: data(path)) }
        // MascotResources reads one bundle folder, as the app's resources are.
        let bundle = dir.root.appending(path: "bundle", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: bundle) // a second runtime over the same folder stands for a relaunch
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        for path in ["brand/mascot/delia-base.svg", "brand/mascot/delia-recording.svg", "brand/mascot/delia-ready.svg",
                     "brand/tokens/delia-colours.json", "config/presence.json"] {
            try FileManager.default.copyItem(at: shared.appending(path: path), to: bundle.appending(path: URL(filePath: path).lastPathComponent))
        }
        guard let resources = Bundle(url: bundle) else { throw CocoaError(.fileNoSuchFile) }
        mascot = try MascotResources.load(resources)
        let config: CaptureConfig = try json("config/recording.json")
        let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes)
        appSettings = AppSettings(dir: dir)
        shortcuts = try json("config/shortcuts.json")
        let steps: ModelStepConfig = try json("config/model-steps-mac.json")
        setup = try SetupController(dir: dir, config: json("config/setup.json"), modelSteps: steps.steps)
        permissions = PermissionController(config: config, name: "test")
        recording = RecordingController(store: store, config: config, name: "test")
        transcription = try TranscriptionApp(store: store, models: dir.root.appending(path: "models", directoryHint: .isDirectory),
            settings: json("config/transcription-mac.json"), speech: data("config/speech.json"), manifestData: data("config/models-mac.json"),
            transfer: json("config/net.json"), storage: json("config/storage.json"), steps: steps.steps, recording: recording, setup: setup)
        library = NotesLibrary(store: store, load: { try await store.load($0) })
        connectNotes(recording: recording, transcription: transcription, library: library, feed: feed)
        microphones = MicrophoneList(limit: config.mac.microphoneChoices, read: { AudioDevices() }) // no HAL in the host
        connectMicrophone(settings: appSettings, recording: recording, permissions: permissions)
    }
}
