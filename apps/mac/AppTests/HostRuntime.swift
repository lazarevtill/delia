// The test-only runtime: the fields of `DeliaApp.swift`'s `AppRuntime` that the views and tests read, built with the
// real controllers and transcription over a temporary data folder and the shared files the host copies (the host never
// compiles `DeliaApp.swift`). The composition is the app's own `connectNotes`.
import DeliaAudio
import DeliaCore
import DeliaNet
import DeliaNotes
import DeliaStore
import Foundation
import ServiceManagement
import SwiftUI
import Synchronization

@MainActor final class AppRuntime {
    let setup: SetupController
    let permissions: PermissionController
    let recording: RecordingController
    let mascot: MascotResources
    let transcription: TranscriptionApp
    let library: NotesLibrary
    let search: NoteSearch
    let webhook: WebhookController
    let feed = RecordingFeed()
    /// The Mac's workspace notices, as sleep, in a center of the test's own: a test posts them, and the Mac's never reach it.
    let workspace = NotificationCenter()
    let ui = UIState()
    let settingsWork: SettingsWork
    let viewport = TranscriptViewport()
    let saver: NoteSaver
    let liveVisibility: LiveVisibility
    let timings: AppTimings
    let island: IslandController
    let appSettings: AppSettings
    let shortcuts: ShortcutsConfig
    let retention: RetentionChoices
    let microphones: MicrophoneList
    let fillerWords: [String]
    let insightLimits: InsightLimits
    let player: NotePlayer
    let audioCopies: AudioCopies
    let markLimits: MarkLimits
    private(set) lazy var marks = NoteMarks(store: recording.store, limits: markLimits, work: settingsWork)
    let people: NotePeople
    let collections: NoteCollections
    let vocabulary: VocabularySettings
    let importer: Importer
    let engines: SummaryEngines
    let templates: NoteTemplates
    let summaries: SummaryRunner
    /// The automatic summary as the app makes it, keeping nothing, as a check launch's: a test begins it or makes its own.
    let auto: SummaryAuto
    /// Ask over the same stand-in model and `send` as the summaries.
    let ask: AskRunner
    /// Settings › AI apps, held: it runs, opens, reveals and copies nothing, and finds no app.
    let aiApps: AiApps
    /// The calendar over the stand-in source and notifications the test posts, on the real clock; a test starts it.
    let calendar: CalendarWatch
    /// On this Mac over the stand-in a test drives (`heldOnThisMac`), its model `localModel`, not listed until a test lists it
    /// (summary R28 to R30).
    let onThisMac: OnThisMac
    let heldOnThisMac = HeldOnThisMac()
    let localModel: any TextModel
    let calendarNotices = FakeNotices()
    /// Detection with the shipped apps, off until a test turns it on, over a microphone's watch the test tells (detection R1), on
    /// the test's clock and a timer's sleep the test wakes; wired to the recording and the island as the app wires it.
    let detection: MeetingDetection
    let microphoneWatch: HostMicrophoneWatch
    let detectionClock: HostClock
    let detectionSleeper: TestSleeper
    /// The ready notification over the stand-in notifier, which asks macOS nothing and shows nothing (recording R44).
    let ready: ReadyNotification
    /// How often a click on a ready notification showed the window, which the host has none of.
    private(set) var windowShows = 0
    var calendarSource: FakeCalendarSource { calendar.source as! FakeCalendarSource }
    /// The note page's summary file, which reads through the store unless a test holds `reader`; it opens no link and leaves
    /// the pasteboard alone, keeping what it was given for a test to read.
    private(set) lazy var noteSummary: NoteSummary = {
        let summary = NoteSummary(store: recording.store, launch: [])
        summary.copy = { [weak self] in self?.copied.append($0) }; summary.openLink = { [weak self] in self?.opened.append($0) }
        summary.copyParts = { [weak self] in self?.copiedParts.append(($0, $1)) }
        return summary
    }()
    var copied: [String] = [], opened: [URL] = []
    /// What Copy My notes and Copy transcript gave the pasteboard, plain and formatted (note R27).
    var copiedParts: [(plain: String, formatted: NSAttributedString)] = []
    private(set) lazy var hotKeys = HotKey.Registry { [weak self] in if let self { toggleRecording(self, library) } }
    /// Launch at login over stand-ins, so the host never registers with macOS.
    let login: LaunchAtLogin
    /// Delia's own updates: a test build has none, unless a test sets them.
    var updates: Updates?
    /// The host is never the UI check's runtime.
    let synthetic = false
    /// `list` stands in for the library's listing, and `noteWrite` and `removeRetainedFile` are the store's, so a test can
    /// hold or count them. Summaries are written by `textModel`, a stand-in unless a test gives Apple's, with each engine's
    /// keys in memory unless `summaryKeys` opens them, and send nothing until a test holds `send`.
    init(dir: DataDir, list: ((NoteStore) async throws -> NoteListing)? = nil, reconcileModels: Bool = true,
         noteWrite: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) },
         removeRetainedFile: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
         settingsWrite: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) },
         webhookKeys: WebhookKeys = .memory(), textModel: any TextModel = FakeTextModel(), local: (any TextModel)? = nil,
         summaryKeys: @escaping (String) -> WebhookKeys = { _ in .memory() }) throws {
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
        let store = try NoteStore(dir: dir, headerLimit: config.mac.headerLimitBytes, atomicWrite: noteWrite, removeRetainedFile: removeRetainedFile,
                                  trashItem: checkTrash(dir.root)) // never the user's Trash
        shortcuts = try json("config/shortcuts.json")
        fillerWords = try (json("config/fillers.json") as FillerWords).words
        insightLimits = try json("config/insights.json")
        markLimits = try json("config/marks.json")
        let work = SettingsWork(), collectionLimits: CollectionLimits = try json("config/collections.json")
        settingsWork = work
        people = NotePeople(store: store, limits: try json("config/people.json"), work: work)
        collections = NoteCollections(store: CollectionsStore(dir: dir, limits: collectionLimits), limits: collectionLimits, work: work)
        collections.load()
        retention = try json("config/retention.json")
        let steps: ModelStepConfig = try json("config/model-steps-mac.json")
        setup = try SetupController(dir: dir, config: json("config/setup.json"), modelSteps: steps.steps)
        appSettings = AppSettings(dir: dir, write: settingsWrite)
        login = LaunchAtLogin(settings: appSettings, setupComplete: { false }, register: {}, unregister: {}, readStatus: { .notRegistered })
        permissions = PermissionController(config: config, name: "test")
        recording = RecordingController(store: store, config: config, name: "test")
        try useWindowSizes(shared)
        let detectionMac: DetectionMacConfig = try json("config/detection-mac.json")
        try detectionMac.validate()
        recording.heardRms = detectionMac.heardRms
        timings = try json("config/mac-capture-checks.json")
        saver = NoteSaver(store: store, delayMs: timings.uiAutosaveMs)
        webhook = WebhookController(keys: webhookKeys, settings: appSettings, config: try json("config/webhook.json"), store: store, saver: saver,
                                    people: people)
        let transcription = try TranscriptionApp(store: store, models: dir.root.appending(path: "models", directoryHint: .isDirectory),
            settings: json("config/transcription-mac.json"), speech: data("config/speech.json"), manifestData: data("config/models-mac.json"), sharedModels: data("config/models.json"),
            transfer: json("config/net.json"), storage: json("config/storage.json"), steps: steps.steps, recording: recording, setup: setup,
            reconcileModels: reconcileModels)
        self.transcription = transcription
        let playback: PlaybackConfig = try json("config/playback.json")
        try playback.validate()
        player = NotePlayer(config: playback, lines: { transcription.transcript.lines })
        audioCopies = AudioCopies(store: store, settings: appSettings, part: playback.clipPartSeconds * sampleRate,
                                  leftoverHours: config.mac.leftoverCopyHours)
        vocabulary = VocabularySettings(dir: dir, limits: try json("config/vocabulary.json"), taken: { transcription.coordinator.vocabulary = $0 })
        liveVisibility = LiveVisibility { transcription.setLiveViewVisible($0) }
        library = NotesLibrary(store: store, load: { try await store.load($0) }, list: list.map { list in { try await list(store) } })
        let peopleLimits = people.limits, notesConfig: NotesConfig = try json("config/notes.json")
        library.trashNamed = notesConfig.trashNamed; library.paragraphChars = notesConfig.paragraphChars
        search = NoteSearch(library: library, limits: notesConfig.search, read: { try store.read($0) },
                            summary: { store.readSummary($0) },
                            meeting: { if case .file(let file) = store.readMeeting($0, limits: peopleLimits) { file.attendees } else { [] } })
        importer = Importer(store: store, library: library, coordinator: transcription.coordinator, publish: { transcription.noteSaved($0) },
                            config: try json("config/import.json"))
        let summaryConfig: SummaryConfig = try json("config/summary.json"), summaryMac: SummaryMacConfig = try json("config/summary-mac.json")
        let net: TransferSettings = try json("config/net.json")
        let llama: LlamaServerMac = try json("config/llama-server-mac.json")
        let localModel: any TextModel = local ?? FakeTextModel(engine: SummaryEngines.delia, state: .downloading, maxRequestChars: summaryConfig.onThisPc.maxRequestChars)
        let onThisMac = OnThisMac(listed: false, size: 5_154_941_280, reserve: llama.download.reserveBytes,
                                  operations: heldOnThisMac.operations(size: 5_154_941_280), callOn: { transcription.callOn })
        // The stand-in's state, or On this Mac's own model's feed.
        let tell: (TextModelState) -> Void = { (localModel as? FakeTextModel)?.set($0); (localModel as? LlamaTextModel)?.feed.set($0) }
        onThisMac.stateChanged = tell; tell(onThisMac.state)
        self.localModel = localModel; self.onThisMac = onThisMac
        engines = SummaryEngines(settings: appSettings, config: summaryConfig, model: textModel, local: (localModel, { onThisMac.listed }),
            limits: EngineLimits(connectSeconds: net.connectTimeoutSeconds, requestSeconds: summaryConfig.requestSeconds, maxAnswerBytes: summaryConfig.maxAnswerBytes),
            appleSettingsURL: summaryMac.apple.settingsUrl, keyPages: summaryMac.keyPages, work: work, keys: summaryKeys, send: { _, _, _, _, _ in .failure(.network) })
        templates = NoteTemplates(store: TemplatesStore(dir: dir, limits: summaryConfig.customTemplates), limits: summaryConfig.customTemplates,
                                  prompt: summaryConfig.prompt, settings: appSettings, work: work)
        templates.load()
        summaries = SummaryRunner(engines: engines, templates: templates, store: store, saver: saver, people: people, config: summaryConfig, mac: summaryMac)
        let auto = SummaryAuto(runner: summaries, engines: engines, templates: templates, collections: collections, store: store,
                               settings: appSettings, call: { transcription.callOn }, retries: summaryConfig.autoRetries, keeps: false)
        self.auto = auto
        engines.moved = { [weak auto] in auto?.settingsMoved(stops: $0) }
        templates.changed = { [weak engines] in engines?.pauseMoved() }
        transcription.beforeReady = { [weak auto] in auto?.ticket($0) }
        ask = AskRunner(engines: engines, library: library, store: store, saver: saver, people: people, collections: collections,
                        summaries: summaries, config: try json("config/ask.json"), limits: people.limits)
        connectOnThisMac(onThisMac, engines: engines, summaries: summaries, ask: ask)
        search.follow { [summaries] in summaries.saved }
        search.followPeople { [people] in people.saved }
        search.followCollections { [collections] in collections.membership }
        let root = dir.root
        aiApps = AiApps(settings: appSettings, config: try json("config/mcp-mac.json"), work: work, launch: [], helperReads: { mcpServerOn(root: root) })
        aiApps.hold()
        let calendarMac: CalendarMacConfig = try json("config/calendar-mac.json")
        calendar = CalendarWatch(source: FakeCalendarSource(), config: try json("config/calendar.json"), mac: calendarMac,
                                 notifications: calendarNotices.notifications, now: { nowMs() }, sleep: { try await Task.sleep(for: .milliseconds($0)) },
                                 dayEnd: localDayEnd)
        // The shipped apps, over the test's microphone watch: a recording's call is the app it names, or the one detection last saw
        // on the microphone (calendar R2), as the app wires it.
        let watch = HostMicrophoneWatch(), clock = HostClock(), sleeper = TestSleeper()
        let detectionConfig: DetectionConfig = try json("config/detection.json")
        let detection = MeetingDetection(rules: try detectionConfig.macRules(minHeard: detectionMac.callHeardSeconds * 1000), snapshotMs: config.monitorIntervalMs,
                                         watch: { told in watch.start(told) }, now: { clock.ms }, sleep: { try await sleeper.sleep($0) })
        detection.callEndQuietMs = detectionConfig.callEndQuietMs; detection.quietStopMs = config.live.quietStopMinutes * 60_000
        self.detection = detection; microphoneWatch = watch; detectionClock = clock; detectionSleeper = sleeper
        connectCalendar(calendar, recording: recording, library: library, people: people, ask: ask, linkHosts: { detection.linkHosts(of: $0) },
                        showWindow: {})
        let art = mascot.art, colours = mascot.colours, settings = appSettings, controller = recording
        let microphones = MicrophoneList(limit: config.mac.microphoneChoices, read: { AudioDevices() }) // no HAL in the host
        self.microphones = microphones
        island = IslandController(presence: mascot.presence, actions: IslandActions(),
                                  makeView: { AnyView(IslandView(island: $0, art: art, colours: colours,
                                                                 microphone: MicrophoneLine(list: microphones, settings: settings), recording: controller)) })
        ready = ReadyNotification(notifier: HeldNotifier(), settings: appSettings, recording: recording, library: library,
                                  settingsURL: URL(string: config.mac.notificationSettings + "test"))
        connectNotes(recording: recording, transcription: transcription, library: library, feed: feed, saver: saver, live: liveVisibility,
                     island: island, collections: collections, summaries: summaries, people: people, auto: auto, ready: ready,
                     workspace: workspace, onThisMac: onThisMac)
        connectHeadsUp(island, calendar: calendar, recording: recording)
        connectDetection(detection, recording: recording, library: library, failed: {})
        connectStopByItself(detection, recording: recording, island: island, feed: feed)
        connectCall(detection, transcription: transcription, coordinator: transcription.coordinator, auto: auto, onThisMac: onThisMac)
        connectMicrophone(settings: appSettings, recording: recording, permissions: permissions, realAudio: false) // no audio in the host
        connectRetention(settings: appSettings, recording: recording, choices: retention)
        connectAudioCopies(audioCopies, recording: recording)
        connectReadyClicks(ready) { [weak self] in self?.windowShows += 1 }
    }
}

/// The test runtime's detection clock, in ms, which a test moves.
@MainActor final class HostClock { var ms = 0 }

/// The test runtime's microphone watch: it tells detection what the test says, as the audio server would, and a fresh read
/// (detection R5) answers at once with what it last told, unless a test holds the answers (`holds`) to give them itself.
@MainActor final class HostMicrophoneWatch {
    var tell: (@Sendable ([String]?) -> Void)?
    var holds = false
    /// The fresh reads a held watch still owes, oldest first.
    private(set) var asked: [@Sendable (FreshRead) -> Void] = []
    private nonisolated let last = Mutex<[String]>([])
    func start(_ told: @escaping @Sendable ([String]?) -> Void) -> (stop: @MainActor () -> Void, recheck: FreshReadAsk?) {
        tell = { [weak self] ids in self?.last.withLock { $0 = ids ?? [] }; told(ids) }
        let recheck: FreshReadAsk = { [weak self] answer in
            guard let self else { return }
            if holds { asked.append(answer) } else { answer(.holding(last.withLock { $0 })) }
        }
        return (stop: {}, recheck: recheck)
    }
    /// The oldest fresh read still owed answers.
    func answer(_ read: FreshRead) { if !asked.isEmpty { asked.removeFirst()(read) } }
}

/// The window's sizes from the checkout's `shared/` (`shared` is its URL), as the package host, which has no app bundle, needs them.
func useWindowSizes(_ shared: URL = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared")) throws {
    let config = try JSONDecoder().decode(WindowMacConfig.self, from: Data(contentsOf: shared.appending(path: "config/window-mac.json")))
    try config.validate(); windowSizesGiven = config
}
