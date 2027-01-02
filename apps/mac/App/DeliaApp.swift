import AppKit
import DeliaAudio
import DeliaCore
import DeliaNet
import DeliaNotes
import DeliaStore
import SwiftUI

func bundled<T: Decodable>(_ name: String) throws -> T {
    guard let url = Bundle.main.url(forResource: name, withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
}
struct AppConfig: Decodable { let identifier: String; let displayName: String }

@MainActor final class AppRuntime {
    static let shared = make()
    let gate: SingleInstance
    let setup: SetupController
    let permissions: PermissionController
    let recording: RecordingController
    /// The mascot's art, colours and timings, read once here (docs/brand/identity.md).
    let mascot: MascotResources
    let transcription: TranscriptionApp
    /// The notes list (headers only) and what the menu knows of the recording.
    let library: NotesLibrary
    /// The Notes list's search and day filter (search R1, R2).
    let search: NoteSearch
    /// The webhook: its host, Settings' section and the note page's Send (webhook R1 to R4).
    let webhook: WebhookController
    let feed: RecordingFeed
    let ui = UIState()
    /// The settings changes, and the highlights and collections changes, Quit waits for.
    let settingsWork: SettingsWork
    /// The note page: where the reader is in the transcript, the My notes saver, and the live view's demand.
    let viewport = TranscriptViewport()
    let saver: NoteSaver
    let liveVisibility: LiveVisibility
    let timings: AppTimings
    /// The notch island: the recording while it runs, then notes-ready, then at rest (Mac design 6, recording R42).
    let island: IslandController
    /// The ready notification: macOS's notifications, or a check launch's stand-in, which asks and shows nothing (recording R44).
    let ready: ReadyNotification
    /// `settings.json`, the Record/Stop shortcut's default and registration, and launch at login, which records its
    /// registration there (setup R18, R19).
    let appSettings: AppSettings
    let shortcuts: ShortcutsConfig
    /// The audio budgets and days kept Settings offers (recording R43).
    let retention: RetentionChoices
    let microphones: MicrophoneList
    let login: LaunchAtLogin
    /// Meeting detection (docs/specs/detection.md): what it offers now, and the watch it runs while "Detect meetings" is on.
    let detection: MeetingDetection
    /// The UI check's stand-in for that watch, which its `call` step tells (recording R45); nil in any other launch.
    let checkMicrophone: CheckMicrophone?
    /// The note page's filler words and the speaker insights' limits (docs/specs/fillers.md, docs/specs/insights.md).
    let fillerWords: [String]
    let insightLimits: InsightLimits
    /// The note page's player over a kept recording (docs/specs/playback.md).
    let player: NotePlayer
    /// Each recorded call's audio saved also to the folder the user chose (docs/specs/recording.md R47).
    let audioCopies: AudioCopies
    /// The note page's highlights and their limits (docs/specs/marks.md).
    let markLimits: MarkLimits
    private(set) lazy var marks = NoteMarks(store: recording.store, limits: markLimits, work: settingsWork)
    /// The note page's people, which the runs that send a call wait for (docs/specs/people.md R3).
    let people: NotePeople
    /// The user's collections (docs/specs/collections.md).
    let collections: NoteCollections
    /// The user's vocabulary, which each run that saves a note ready writes its lines by (docs/specs/vocabulary.md).
    let vocabulary: VocabularySettings
    /// Sound and video files made into notes, one at a time (docs/specs/import.md).
    let importer: Importer
    /// Who writes summaries, the user's templates and the summary runs (docs/specs/summary.md).
    let engines: SummaryEngines
    let templates: NoteTemplates
    let summaries: SummaryRunner
    /// A ready note's summary and title written by itself, one at a time (docs/specs/summary.md R24 to R27).
    let auto: SummaryAuto
    /// The launch's reads of the templates and the collections, which the automatic summary waits for (ruling 13).
    let launchReads: [Task<Bool, Never>]
    /// Ask about the calls on Home and about one call on its page (docs/specs/ask.md).
    let ask: AskRunner
    /// Settings › AI apps: the switch and each app's Connect and Copy; a check launch's runs, opens and copies nothing
    /// (docs/specs/mcp.md R1).
    let aiApps: AiApps
    /// macOS Calendar: today's meetings and the event a recording takes; every check launch reads the stand-in
    /// (docs/specs/calendar.md R9).
    let calendar: CalendarWatch
    /// On this Mac's file and program (docs/specs/summary.md R28 to R30).
    let onThisMac: OnThisMac
    /// A check launch's stand-in for On this Mac's file, connection and program, which the UI check's step drives; nil in any
    /// other launch.
    let heldOnThisMac: HeldOnThisMac?
    /// The note page's summary file; a check launch of any kind opens no link and leaves the pasteboard alone.
    private(set) lazy var noteSummary = NoteSummary(store: recording.store, launch: ProcessInfo.processInfo.arguments)
    /// Delia's own updates, in a build that has them; the UI check's runtime shows them over stand-ins (docs/specs/updates.md).
    let updates: Updates?
    /// The UI check's runtime (`-DeliaUICheck`, docs/platforms/mac.md): no setup steps until the check fails one, and no
    /// permission probes or requests, login registration, island bridges or global hot key; the check drives the app itself.
    let synthetic: Bool
    private(set) lazy var hotKeys = HotKey.Registry { [unowned self] in toggleRecording(self, library) }
    private var observations: [Observed] = []
    private init(gate: SingleInstance, setup: SetupController, permissions: PermissionController, recording: RecordingController,
                 mascot: MascotResources, transcription: TranscriptionApp, library: NotesLibrary, search: NoteSearch, webhook: WebhookController, feed: RecordingFeed,
                 saver: NoteSaver, liveVisibility: LiveVisibility, timings: AppTimings, island: IslandController, ready: ReadyNotification,
                 appSettings: AppSettings, shortcuts: ShortcutsConfig, retention: RetentionChoices, microphones: MicrophoneList, login: LaunchAtLogin,
                 detection: MeetingDetection, checkMicrophone: CheckMicrophone?, fillerWords: [String], insightLimits: InsightLimits, player: NotePlayer, audioCopies: AudioCopies,
                 markLimits: MarkLimits, settingsWork: SettingsWork, collections: NoteCollections, vocabulary: VocabularySettings, importer: Importer,
                 engines: SummaryEngines, templates: NoteTemplates, summaries: SummaryRunner, auto: SummaryAuto, launchReads: [Task<Bool, Never>],
                 ask: AskRunner, aiApps: AiApps, people: NotePeople, calendar: CalendarWatch, onThisMac: OnThisMac, heldOnThisMac: HeldOnThisMac?,
                 updates: Updates?, synthetic: Bool) {
        self.gate = gate; self.setup = setup; self.permissions = permissions; self.recording = recording; self.mascot = mascot
        self.transcription = transcription; self.library = library; self.search = search; self.webhook = webhook; self.feed = feed
        self.saver = saver; self.liveVisibility = liveVisibility; self.timings = timings; self.island = island; self.ready = ready
        self.appSettings = appSettings; self.shortcuts = shortcuts; self.retention = retention; self.microphones = microphones; self.login = login
        self.detection = detection; self.checkMicrophone = checkMicrophone; self.fillerWords = fillerWords; self.insightLimits = insightLimits; self.player = player
        self.audioCopies = audioCopies
        self.markLimits = markLimits; self.settingsWork = settingsWork; self.collections = collections
        self.vocabulary = vocabulary; self.importer = importer; self.synthetic = synthetic
        self.engines = engines; self.templates = templates; self.summaries = summaries; self.ask = ask; self.aiApps = aiApps; self.people = people
        self.auto = auto; self.launchReads = launchReads
        self.calendar = calendar; self.onThisMac = onThisMac; self.heldOnThisMac = heldOnThisMac; self.updates = updates
    }
    /// Keeps an observation bridge for the life of the app.
    func install(_ observed: Observed) { observations.append(observed) }
    private static func make() -> AppRuntime {
        do {
            let candidate = try checkDataURL(UserDefaults.standard.string(forKey: "DeliaCheckData"),
                supplied: ProcessInfo.processInfo.arguments.contains("-DeliaCheckData"))
            #if DEBUG || DELIA_UI_CHECK
            let uiCheck = UserDefaults.standard.string(forKey: "DeliaUICheck")
            do { try UIRunCheckRules.requireIsolated(checkData: candidate?.path, uiCheck: uiCheck) } catch { throw StartupFailure.checkDataInvalid }
            let synthetic = uiCheck != nil
            // Before any controller exists: the check's folder is new, so nothing in it is recovered or downloaded.
            if synthetic, let candidate { try requireFreshCheckData(candidate) }
            #else
            let synthetic = false
            #endif
            let app: AppConfig = try bundled("app")
            do { let window: WindowMacConfig = try bundled("window-mac"); try window.validate(); _ = windowSizes } catch { throw StartupFailure.checkConfiguration }
            let config: CaptureConfig
            do { config = try bundled("recording"); try config.validate() }
            catch { throw StartupFailure.checkConfiguration }
            let shortcuts: ShortcutsConfig, retention: RetentionChoices
            do { shortcuts = try bundled("shortcuts"); retention = try bundled("retention") } catch { throw StartupFailure.checkConfiguration }
            let mascot = try MascotResources.load(.main)
            let meetings: MeetingRules, detectionConfig: DetectionConfig, detectionMac: DetectionMacConfig
            do {
                detectionMac = try bundled("detection-mac"); try detectionMac.validate()
                detectionConfig = try bundled("detection"); meetings = try detectionConfig.macRules(minHeard: detectionMac.callHeardSeconds * 1000)
            } catch { throw StartupFailure.checkConfiguration }
            let fillers: FillerWords, insightLimits: InsightLimits, playback: PlaybackConfig, markLimits: MarkLimits
            let collectionLimits: CollectionLimits, vocabularyLimits: VocabularyLimits, importConfig: ImportConfig, peopleLimits: MeetingLimits
            let summaryConfig: SummaryConfig, summaryMac: SummaryMacConfig, net: TransferSettings, aiAppsConfig: AiAppsConfig, askConfig: AskConfig
            let calendarConfig: CalendarConfig, calendarMac: CalendarMacConfig
            do {
                calendarConfig = try bundled("calendar"); calendarMac = try bundled("calendar-mac")
                guard calendarConfig.leadMinutes >= 0, calendarConfig.overrunMinutes >= 0, calendarConfig.headsUpMinutes > 0, calendarConfig.windowHours > 0, calendarConfig.maxEvents > 0,
                      calendarConfig.maxAttendees > 0, calendarConfig.link.maxValueChars > 0, calendarMac.agendaChars > 0, calendarMac.titleChars > 0,
                      calendarMac.pastDays >= 0, calendarMac.aheadDays >= 0 else { throw CocoaError(.fileReadCorruptFile) }
                aiAppsConfig = try bundled("mcp-mac")
                summaryConfig = try bundled("summary"); try summaryConfig.validate(); summaryMac = try bundled("summary-mac"); net = try bundled("net")
                guard summaryMac.apple.contextTokens > 0 else { throw CocoaError(.fileReadCorruptFile) }
                askConfig = try bundled("ask")
                guard askConfig.share > 0, askConfig.share <= 1, askConfig.maxQuestionChars > 0, askConfig.planDelayMs >= 0,
                      askConfig.rankCacheBytes >= 0 else { throw CocoaError(.fileReadCorruptFile) }
                fillers = try bundled("fillers"); insightLimits = try bundled("insights"); playback = try bundled("playback"); try playback.validate()
                markLimits = try bundled("marks"); collectionLimits = try bundled("collections")
                vocabularyLimits = try bundled("vocabulary"); importConfig = try bundled("import"); peopleLimits = try bundled("people")
            }
            catch { throw StartupFailure.checkConfiguration }
            guard let gate = try SingleInstance.acquire(identifier: app.identifier, config: config) else { exit(0) }
            // Application data is opened or created only after path validation and the instance lease.
            let dir: DataDir
            if let candidate { dir = try DataDir.at(candidate) }
            else { dir = try DataDir.system(identifier: app.identifier) }
            // Before anything of the data folder is read: an update downloaded earlier takes this app's place (updates R3).
            let updateConfig: UpdatesConfig, updateTools: UpdatesMacConfig
            do { updateConfig = try bundled("updates"); updateTools = try bundled("updates-mac") } catch { throw StartupFailure.checkConfiguration }
            let update = candidate == nil && !synthetic && !isCheckLaunch(ProcessInfo.processInfo.arguments)
                ? updateSource(data: dir.root, tools: updateTools) : nil
            if let update, canReplace(Bundle.main.bundleURL), let executable = Bundle.main.executableURL {
                update.folder.atLaunch(app: Bundle.main.bundleURL, executable: executable)
            }
            // A check launch's notes go to a Trash in its own data folder, never the user's.
            let limit = config.mac.headerLimitBytes, liveSave = config.live.saveSeconds
            let store = candidate == nil ? try NoteStore(dir: dir, headerLimit: limit, liveSaveSeconds: liveSave)
                : try NoteStore(dir: dir, headerLimit: limit, liveSaveSeconds: liveSave, trashItem: checkTrash(dir.root))
            let appSettings = AppSettings(dir: dir)
            let settingsWork = SettingsWork()
            let people = NotePeople(store: store, limits: peopleLimits, work: settingsWork)
            let permissions = PermissionController(config: config, name: app.displayName)
            let modelSteps: ModelStepConfig = try bundled("model-steps-mac")
            let setup = try SetupController(dir: dir, config: bundled("setup"), modelSteps: modelSteps.steps)
            let login = LaunchAtLogin(settings: appSettings, setupComplete: { setup.isComplete })
            let recording = RecordingController(store: store, config: config, name: app.displayName)
            recording.heardRms = detectionMac.heardRms // detection R5, recording R34
            recording.allowed = { permissions.allowed }
            recording.willStart = { permissions.recordingWillStart() }
            recording.didFinishStarting = { permissions.recordingStartFinished() }
            recording.didBecomeIdle = { Task { await permissions.recordingEnded() } }
            permissions.update = { source, state in
                setup.permissionChanged(source, state: state)
                recording.permissionsChanged(permissions.allowed)
            }
            setup.permissionCheck = { Task { await permissions.firstLaunch() } }
            // Transcription comes after capture's composition and reads only bundled settings; Record never waits for it.
            let settings: TranscriptionSettings = try bundled("transcription-mac")
            guard let speech = Bundle.main.url(forResource: "speech", withExtension: "json"),
                  let manifest = Bundle.main.url(forResource: "models-mac", withExtension: "json"),
                  let sharedModels = Bundle.main.url(forResource: "models", withExtension: "json") else { throw StartupFailure.checkConfiguration }
            let transcription = try TranscriptionApp(store: store, models: dir.root.appending(path: "models", directoryHint: .isDirectory),
                settings: settings, speech: Data(contentsOf: speech), manifestData: Data(contentsOf: manifest), sharedModels: Data(contentsOf: sharedModels), transfer: bundled("net"),
                storage: bundled("storage"), steps: modelSteps.steps, recording: recording, setup: setup, appSettings: appSettings, reconcileModels: !synthetic)
            // Before launch recovery queues a run: the notes left unfinished take the saved vocabulary too (vocabulary R3).
            let vocabulary = VocabularySettings(dir: dir, limits: vocabularyLimits, taken: { transcription.coordinator.vocabulary = $0 })
            let library = NotesLibrary(store: store, load: { try await store.load($0) }), feed = RecordingFeed()
            let notesConfig: NotesConfig
            do { notesConfig = try bundled("notes") } catch { throw StartupFailure.checkConfiguration }
            guard notesConfig.search.valid, notesConfig.deleteUndoMs > 0, notesConfig.trashNamed > 0, notesConfig.paragraphChars > 0 else { throw StartupFailure.checkConfiguration }
            library.undoMs = notesConfig.deleteUndoMs; library.trashNamed = notesConfig.trashNamed; library.paragraphChars = notesConfig.paragraphChars
            let search = NoteSearch(library: library, limits: notesConfig.search, read: { try store.read($0) }, summary: { store.readSummary($0) },
                                    meeting: { if case .file(let file) = store.readMeeting($0, limits: peopleLimits) { file.attendees } else { [] } })
            let timings: AppTimings = try bundled("mac-capture-checks")
            let saver = NoteSaver(store: store, delayMs: timings.uiAutosaveMs)
            let webhookConfig: WebhookConfig
            do { webhookConfig = try bundled("webhook") } catch { throw StartupFailure.checkConfiguration }
            // A check launch never reads the user's Keychain.
            let webhook = WebhookController(keys: candidate == nil && !synthetic ? .keychain(service: "webhook." + app.identifier) : .memory(),
                                            settings: appSettings, config: webhookConfig, store: store, saver: saver, people: people)
            Task { await webhook.load() }
            let liveVisibility = LiveVisibility { transcription.setLiveViewVisible($0) }
            // Open and Record are set by the app delegate, which shows the window.
            let microphones = MicrophoneList(limit: config.mac.microphoneChoices)
            let island = IslandController(presence: mascot.presence,
                actions: IslandActions(stop: { recording.stop() }, pause: { recording.pause() }, resume: { recording.resume() }),
                makeView: { AnyView(IslandView(island: $0, art: mascot.art, colours: mascot.colours,
                                               microphone: MicrophoneLine(list: microphones, settings: appSettings), recording: recording)) })
            island.levels = { try await recording.readLevels() }
            let collections = NoteCollections(store: CollectionsStore(dir: dir, limits: collectionLimits), limits: collectionLimits, work: settingsWork)
            let collectionsRead = collections.load()
            // A check launch writes with a stand-in model, keeps keys in memory and sends nothing: the UI check answers its
            // sends itself.
            let checkLaunch = candidate != nil || synthetic
            let prompt = summaryConfig.prompt
            let checkSystem = summaryConfig.check.system
            let askSystem = askConfig.system, sourcesSystem = askConfig.sourcesSystem
            let titleSystem = summaryConfig.title.system.components(separatedBy: "{0}")[0]
            let textModel: any TextModel = checkLaunch
                ? FakeTextModel(reply: { system, _ in
                    .success(checkLaunchAnswer(system == checkSystem ? "check" : system == askSystem ? "ask" : system == sourcesSystem ? "ask-sources"
                                               : system.hasPrefix(titleSystem) ? "title"
                                               : followUpKind(system, prompt: prompt) ?? "summary"))
                })
                : AppleTextModel(limits: summaryMac.apple)
            let userAgent = net.userAgent
            let send: EngineSend
            if checkLaunch { send = { _, _, _, _, _ in .failure(.network) } }
            else { send = { await postEngine($0, headers: $1, body: $2, userAgent: userAgent, limits: $3, direct: $4) } }
            // R28 to R30: On this Mac, listed on a Mac with the memory it needs; a check launch holds stand-ins, so it lists nothing
            // until the UI check's step says so, downloads nothing and starts no program (docs/platforms/mac.md, The UI check).
            let llama: LlamaServerMac, scripts: [[ClosedRange<Unicode.Scalar>]], modelFile: LlamaModelFile, gemma: [DownloadRow]
            do {
                llama = try bundled("llama-server-mac"); modelFile = try bundled("llama-server")
                guard let ranges = (try bundled("llama-server") as LlamaScripts).ranges, llama.download.reserveBytes >= 0 else { throw CocoaError(.fileReadCorruptFile) }
                scripts = ranges
                gemma = (try bundled("models") as [DownloadRow]).filter { $0.name.hasPrefix(modelFile.set + "/") }
                guard !gemma.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            } catch { throw StartupFailure.checkConfiguration }
            let models = dir.root.appending(path: "models", directoryHint: .isDirectory), localSize = gemma.reduce(Int64(0)) { $0 + Int64($1.size) }
            let onThisMac: OnThisMac, localModel: any TextModel, heldOnThisMac: HeldOnThisMac?
            if checkLaunch {
                let held = HeldOnThisMac(), fake = FakeTextModel(engine: SummaryEngines.delia, state: .downloading,
                                                                  maxRequestChars: summaryConfig.onThisPc.maxRequestChars, reply: { system, _ in
                    .success(checkLaunchAnswer(system == checkSystem ? "check" : system == askSystem ? "ask" : system == sourcesSystem ? "ask-sources"
                                               : system.hasPrefix(titleSystem) ? "title" : followUpKind(system, prompt: prompt) ?? "summary"))
                })
                onThisMac = OnThisMac(listed: false, size: localSize, reserve: llama.download.reserveBytes, operations: held.operations(size: localSize),
                                      callOn: { transcription.callOn })
                onThisMac.stateChanged = { fake.set($0) }
                localModel = fake; heldOnThisMac = held
            } else {
                let program = LocalProgram(program: Bundle.main.bundleURL.appending(path: "Contents/Helpers/llama/llama-server"),
                                           model: models.appending(path: modelFile.run.model), run: llama.run)
                let catalog = try ModelCatalog(json: JSONEncoder().encode(gemma), root: models,
                                               downloader: ModelDownloader(root: models, config: net.config(storage: bundled("storage"))), installed: { _ in })
                let files = onThisMacFiles(catalog, rows: gemma, set: modelFile.set, models: models), set = modelFile.set
                onThisMac = OnThisMac(listed: meetsMemoryFloor(installed: ProcessInfo.processInfo.physicalMemory, floor: llama.download.minMemoryBytes),
                    size: localSize, reserve: llama.download.reserveBytes,
                    operations: OnThisMacOperations(installed: files.installed, missing: files.missing,
                        download: { try await catalog.verifyAndInstall(set: set, progress: $0) }, cancel: { await catalog.cancel(set: set) },
                        remove: files.remove, free: { try? freeBytes(models) }, watch: watchConnection, admit: { program.admit($0) },
                        callStarts: { await program.callStarts() }, callEnded: { await program.callEnded() }, stop: { await program.stop(final: $0) }),
                    callOn: { transcription.callOn })
                let feed = ModelStates(.downloading), local = onThisMac
                onThisMac.stateChanged = { feed.set($0) }
                localModel = LlamaTextModel(feed: feed, config: summaryConfig, scripts: scripts,
                    limits: EngineLimits(connectSeconds: net.connectTimeoutSeconds, requestSeconds: summaryConfig.onThisPc.requestSeconds,
                                         maxAnswerBytes: summaryConfig.maxAnswerBytes),
                    serve: { request in
                        await MainActor.run { local.used = true }
                        do { return try await program.send(request) }
                        catch LocalProgramError.file { await local.load(); throw LocalProgramError.file } // gone: it waits for its download again
                    }, send: send)
                heldOnThisMac = nil
                Task {
                    await program.watchMemoryPressure()
                    await program.endOrphans() // R28: a program a Delia that ended without ending it left
                }
            }
            Task { await onThisMac.load() }
            let engines = SummaryEngines(settings: appSettings, config: summaryConfig, model: textModel,
                local: (localModel, { onThisMac.listed }),
                limits: EngineLimits(connectSeconds: net.connectTimeoutSeconds, requestSeconds: summaryConfig.requestSeconds, maxAnswerBytes: summaryConfig.maxAnswerBytes),
                appleSettingsURL: summaryMac.apple.settingsUrl, work: settingsWork, keys: { summaryKeys(engine: $0, identifier: app.identifier, synthetic: checkLaunch) }, send: send)
            let templates = NoteTemplates(store: TemplatesStore(dir: dir, limits: summaryConfig.customTemplates), limits: summaryConfig.customTemplates,
                                          prompt: summaryConfig.prompt, settings: appSettings, work: settingsWork)
            let templatesRead = templates.load()
            let summaries = SummaryRunner(engines: engines, templates: templates, store: store, saver: saver, people: people, config: summaryConfig, mac: summaryMac)
            // R24 to R27: the consent taken before each ready save, Settings' moves, and a check launch keeping nothing until the
            // UI check's own step asks for it.
            let auto = SummaryAuto(runner: summaries, engines: engines, templates: templates, collections: collections, store: store,
                                   settings: appSettings, call: { transcription.callOn }, retries: summaryConfig.autoRetries, keeps: !isCheckLaunch(ProcessInfo.processInfo.arguments))
            engines.moved = { [weak auto] in auto?.settingsMoved(stops: $0) }
            templates.changed = { [weak engines] in engines?.pauseMoved() }
            transcription.beforeReady = { [weak auto] in auto?.ticket($0) }
            let ask = AskRunner(engines: engines, library: library, store: store, saver: saver, people: people, collections: collections,
                                summaries: summaries, config: askConfig, limits: peopleLimits)
            connectOnThisMac(onThisMac, engines: engines, summaries: summaries, ask: ask)
            onThisMac.follow { setup.speechDownloading } // R30: after setup's own speech downloads
            let root = dir.root
            let aiApps = AiApps(settings: appSettings, config: aiAppsConfig, work: settingsWork, launch: ProcessInfo.processInfo.arguments,
                                helperReads: { mcpServerOn(root: root) })
            search.follow { summaries.saved }
            search.followPeople { people.saved }
            search.followCollections { collections.membership }
            // A check data folder, the UI check and any check launch hold the stand-in, so no check asks macOS or posts.
            let notifier = readyNotifier(checkData: candidate != nil, synthetic: synthetic, launch: ProcessInfo.processInfo.arguments) { SystemNotifier() }
            let ready = ReadyNotification(notifier: notifier, settings: appSettings, recording: recording, library: library,
                                          settingsURL: URL(string: config.mac.notificationSettings + app.identifier))
            connectNotes(recording: recording, transcription: transcription, library: library, feed: feed, saver: saver, live: liveVisibility,
                         island: island, collections: collections, summaries: summaries, people: people, auto: auto, ready: ready,
                         workspace: NSWorkspace.shared.notificationCenter, onThisMac: onThisMac)
            // A check launch opens no real audio device unless it opts in (docs/development/hardware-tests.md).
            let realAudio = launchUsesRealAudio(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment,
                                                hardware: UserDefaults.standard.bool(forKey: "DeliaHardware"))
            connectMicrophone(settings: appSettings, recording: recording, permissions: permissions, realAudio: realAudio)
            connectRetention(settings: appSettings, recording: recording, choices: retention)
            let audioCopies = AudioCopies(store: store, settings: appSettings, part: playback.clipPartSeconds * sampleRate,
                                          leftoverHours: config.mac.leftoverCopyHours)
            connectAudioCopies(audioCopies, recording: recording)
            // The UI check's runtime never listens to the audio server: its detection hears only the check's stand-in.
            let checkMicrophone = synthetic ? CheckMicrophone() : nil
            let detection = MeetingDetection(rules: meetings, snapshotMs: config.monitorIntervalMs, watch: { told in
                if let checkMicrophone { return checkMicrophone.start(told) }
                let watch = MicrophoneWatch(changed: told)
                return (stop: { watch.stop() }, recheck: { watch.recheck($0) })
            })
            detection.runningApps = { NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier) } // R1's call service
            detection.callEndQuietMs = detectionConfig.callEndQuietMs; detection.quietStopMs = config.live.quietStopMinutes * 60_000
            island.promptMs = detectionConfig.promptSeconds * 1000
            connectPrompt(island, detection: detection)
            connectCall(detection, transcription: transcription, coordinator: transcription.coordinator, auto: auto, onThisMac: onThisMac) // recording R45
            if !checkLaunch { Task { await transcription.chinese.start() } } // speech R14
            // Only a launch that is no check launch makes the real calendar; every check launch reads the stand-in.
            let calendar = CalendarWatch(source: calendarSource(launch: ProcessInfo.processInfo.arguments) { EventKitSource() }, config: calendarConfig,
                                         mac: calendarMac, notifications: .system(), now: { nowMs() },
                                         sleep: { try await Task.sleep(for: .milliseconds($0)) }, dayEnd: localDayEnd)
            let recordingOn = { recording.state != .idle }, callOn = { transcription.callOn }
            let updates: Updates? = if let update {
                Updates(stuck: !canReplace(Bundle.main.bundleURL), config: updateConfig, settings: appSettings,
                        operations: .real(server: update.server, data: dir.root, folder: update.folder, maxBytes: updateConfig.manifestMaxBytes,
                                          net: try net.config(storage: bundled("storage")), quit: { NSApp.terminate(nil) }), callOn: callOn, recording: recordingOn)
            } else if synthetic { Updates(config: updateConfig, settings: appSettings, operations: .held(), callOn: callOn, recording: recordingOn) } else { nil }
            // A meeting about to start is the island's offer too, one prompt at a time (calendar R12).
            connectHeadsUp(island, calendar: calendar, recording: recording)
            let runtime = AppRuntime(gate: gate, setup: setup, permissions: permissions, recording: recording, mascot: mascot,
                              transcription: transcription, library: library, search: search, webhook: webhook, feed: feed, saver: saver, liveVisibility: liveVisibility, timings: timings,
                              island: island, ready: ready, appSettings: appSettings, shortcuts: shortcuts, retention: retention,
                              microphones: microphones, login: login, detection: detection, checkMicrophone: checkMicrophone, fillerWords: fillers.words,
                              insightLimits: insightLimits, player: NotePlayer(config: playback, lineAt: transcription.transcript.heard(in:at:)),
                              audioCopies: audioCopies, markLimits: markLimits, settingsWork: settingsWork, collections: collections, vocabulary: vocabulary,
                              importer: Importer(store: store, library: library, coordinator: transcription.coordinator,
                                                 publish: { transcription.noteSaved($0) }, config: importConfig),
                              engines: engines, templates: templates, summaries: summaries, auto: auto, launchReads: [templatesRead, collectionsRead],
                              ask: ask, aiApps: aiApps, people: people, calendar: calendar, onThisMac: onThisMac, heldOnThisMac: heldOnThisMac,
                              updates: updates, synthetic: synthetic)
            if !checkLaunch || synthetic {
                let ui = runtime.ui
                recording.startAllowed = {
                    ui.captureRecovered && appSettings.value.welcomed && (synthetic || (setup.captureChecksReady &&
                        permissions.captureReady(recordCallSound: appSettings.value.recordCallSound)))
                }
            }
            return runtime
        } catch {
            let failure = error as? StartupFailure ?? .startupFailed
            RunCheckReport.shared.fail(failure)
            if failure == .checkDataRelease || failure == .checkDataInvalid || failure == .instanceTimeout
                || UserDefaults.standard.string(forKey: "DeliaRunCheck") != nil
                || UserDefaults.standard.string(forKey: "DeliaCheckData") != nil
                || UserDefaults.standard.bool(forKey: "DeliaInstanceCheck") { exit(1) }
            NSApp.activate()
            let alert = NSAlert(); alert.messageText = S.appName()
            alert.informativeText = S.errorStartFailed(); alert.runModal(); exit(1)
        }
    }
}
@main struct DeliaApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    init() { _ = AppRuntime.shared }
    var body: some Scene {
        MenuBarExtra {
            // The menu's content exists only while the menu is open.
            CaptureControls(runtime: AppRuntime.shared, library: AppRuntime.shared.library, visible: true, menu: true)
            MicrophonePicker(runtime: AppRuntime.shared)
            Divider()
            Button(S.trayOpen()) { delegate.showWindow() }
            TrayItems(delegate: delegate, library: AppRuntime.shared.library)
            Button(S.trayQuit()) { NSApp.terminate(nil) }
        } label: { TrayLabel(recording: AppRuntime.shared.recording) }
        .commands { AppCommands(runtime: AppRuntime.shared, show: { delegate.showWindow() }) }
        // The standard Settings window: ⌘, and the app menu's own item (setup R14, R19).
        Settings { SettingsPage(runtime: AppRuntime.shared) }
            .defaultSize(width: 480, height: 640) // a laptop's screen holds it; it scrolls, and can be made taller
    }
}
/// Open last note and Settings (recording R37).
private struct TrayItems: View {
    let delegate: AppDelegate
    let library: NotesLibrary
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        let last = library.lastCallID
        Button(S.trayLastNote()) { if let last { delegate.openNote(last) } }.disabled(last == nil)
        Button(S.pageSettings()) { delegate.showSettings(openSettings) }
    }
}
/// The solid art at rest and the recording art from Record to Stop, paused or not, as templates (recording R37).
private struct TrayLabel: View {
    let recording: RecordingController
    var body: some View {
        let idle = recording.state == .idle
        Image(nsImage: idle ? trayIcon : trayRecordingIcon).accessibilityLabel(idle ? S.appName() : S.trayLabelRecording())
    }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var instanceCheckTask: Task<Void, Never>?
    /// Whether text has the cursor, for the menu's Move to Trash (note R17).
    private var textFocus: TextFocus?
    private var observers: [NSObjectProtocol] = []
    /// Before a file the Dock or Finder hands over can arrive: an import shows the window (import R5).
    func applicationWillFinishLaunching(_ notification: Notification) {
        AppRuntime.shared.importer.show = { [weak self] in self?.showWindow() }
    }
    /// Files dropped on the Dock icon, or opened with Delia from Finder, join the imports (import R1).
    func application(_ application: NSApplication, open urls: [URL]) { AppRuntime.shared.importer.add(urls) }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let runtime = AppRuntime.shared
        // Settings is the system's window, so its close is seen here; the main window's own close goes through its delegate.
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            nonisolated(unsafe) let note = note // delivered on the main queue (`queue: .main`)
            MainActor.assumeIsolated {
                guard let self, let closing = note.object as? NSWindow, closing.delegate !== self, closing.styleMask.contains(.titled) else { return }
                self.leaveDockIfNoWindowIsOpen(closing: closing)
            }
        })
        runtime.gate.install { [weak self] in self?.showWindow() }
        textFocus = TextFocus(window: { [weak self] in NSApp.keyWindow ?? self?.window }) { runtime.ui.textFocused = $0 }
        let synthetic = runtime.synthetic
        if !synthetic { runtime.setup.start() }
        runtime.installHotKey()
        if !synthetic, let updates = runtime.updates { Task { await updates.follow() } } // updates R1
        // Launch at login is registered once setup is complete: at this launch, or when its last step ends (setup R18).
        // A check launch over its own data folder never registers the build it tests.
        if UserDefaults.standard.string(forKey: "DeliaCheckData") == nil { runtime.install(runtime.login.followSetup()) }
        // The window opens if setup or the welcome screen was incomplete at launch (setup R13).
        if (!runtime.setup.completeAtLaunch || !runtime.appSettings.value.welcomed) && !synthetic { showWindow() }
        runtime.install(Observed { runtime.feed.pauseStateChanged(runtime.recording.pauseState) })
        runtime.install(Observed { runtime.liveVisibility.window(onScreen: runtime.ui.windowOnScreen) })
        // The calendar reads and is armed only while macOS allows it; Home's next change counts only while the window shows.
        runtime.calendar.start()
        runtime.install(Observed { runtime.calendar.windowOnScreen = runtime.ui.windowOnScreen })
        // The island follows the recording feed; showing the same summary again changes nothing.
        runtime.island.actions.open = { [weak self] in self?.openNote($0) }
        connectReadyClicks(runtime.ready) { [weak self] in self?.showWindow() } // a click on the ready notification (recording R44)
        // Home's own Record; a failed start shows the window, where Home says why (recording R42).
        runtime.island.actions.record = { [weak self] in
            recordFromIsland(runtime.recording, library: runtime.library) { self?.showWindow() }
        }
        // A recording takes its calendar meeting, and Home's Record of a meeting records it (calendar R10, people R4).
        connectCalendar(runtime.calendar, recording: runtime.recording, library: runtime.library, people: runtime.people, ask: runtime.ask,
                        linkHosts: { runtime.detection.linkHosts(of: $0) }) { [weak self] in self?.showWindow() }
        if !synthetic {
            runtime.install(Observed {
                if let summary = runtime.feed.summary { runtime.island.showRecording(summary, stopping: runtime.recording.stopAsked) }
                else if runtime.island.recording != nil { runtime.island.hide() }
            })
            // The island rests at the notch after the welcome choice, except at a check launch (recording R42).
            let checkLaunch = isCheckLaunch(ProcessInfo.processInfo.arguments)
            runtime.install(Observed { runtime.island.keepAtRest(!checkLaunch && runtime.appSettings.value.welcomed) })
            // Detection follows its saved switches; a check launch never watches the microphone (detection R6).
            connectDetection(runtime.detection, recording: runtime.recording, library: runtime.library) { [weak self] in self?.showWindow() }
            connectStopByItself(runtime.detection, recording: runtime.recording, island: runtime.island, feed: runtime.feed) // detection R5, note R25
            runtime.install(followSettings(runtime.detection, settings: runtime.appSettings, allowed: !checkLaunch,
                ready: { runtime.recording.canStart }, recordingActive: { runtime.recording.state != .idle }))
        }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DeliaInstanceCheck") {
            instanceCheckTask = Task {
                defer { instanceCheckTask = nil }
                await prepareInstanceCheck(config: runtime.recording.config, close: { window?.performClose(nil) },
                    fail: { RunCheckReport.shared.fail($0) })
            }
        }
        #endif
        if !synthetic {
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in runtime.login.refresh(); await runtime.permissions.becameActive() }
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in runtime.recording.willSleep() }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in runtime.recording.didWake() }
        })
        Task { [self] in
            // The UI check's new folder holds nothing to recover, and its runtime recovers and sweeps nothing.
            do { if !synthetic { try await runtime.recording.launch() } }
            catch {
                appLog.error("launch-failed \((error as NSError).code, privacy: .public)")
                showWindow()
                let alert = NSAlert(); alert.messageText = S.appName(); alert.informativeText = S.errorStartFailed()
                alert.runModal(); NSApp.terminate(nil); return
            }
            runtime.ui.captureRecovered = true
            // One listing, after recovery saved its notes; the automatic summary goes once it and the templates' and the
            // collections' reads have ended (summary R24).
            // A click on a ready notification that launched Delia opens its note once the notes are listed (recording R44).
            await openAfterLaunchReads(runtime.auto, listing: { await runtime.library.reload(); runtime.ready.notesListed() }, reads: runtime.launchReads)
            #if DEBUG || DELIA_UI_CHECK
            if synthetic, let file = UserDefaults.standard.string(forKey: "DeliaUICheck") {
                let outcome = await UIRunCheck.run(runtime: runtime, report: URL(filePath: file), scale: UserDefaults.standard.bool(forKey: "DeliaUIScale"),
                    config: { try bundled("mac-capture-checks") }, plain: { try bundled("plain-language") },
                    show: { [weak self] in self?.showWindow() }, window: { [weak self] in self?.window },
                    settings: { [weak self] in self?.showSettings($0) })
                exit(outcome.exitStatus)
            }
            #endif
            // Until Get started, macOS is asked nothing: the welcome screen asks (setup R16).
            if runtime.appSettings.value.welcomed { await runtime.permissions.firstLaunch() }
            #if DEBUG
            if let file = UserDefaults.standard.string(forKey: "DeliaCaptureCheck") {
                await runtime.permissions.firstLaunch()
                let outcome = await CaptureRunCheck.run(recording: runtime.recording, report: URL(filePath: file),
                    config: { try bundled("mac-capture-checks") }, show: showWindow)
                await runtime.saver.flush()
                exit(outcome.exitStatus)
            }
            if let file = UserDefaults.standard.string(forKey: "DeliaTranscriptionCheck") {
                await runtime.permissions.firstLaunch()
                let recording = runtime.recording, store = runtime.recording.store, origin = ContinuousClock.now
                var line = ""
                let outcome = await CaptureRunCheck.execute(report: URL(filePath: file), pass: { line }, fail: "FAIL transcription check\n") {
                    let config: TranscriptionCheckConfig = try bundled("transcription-bench-mac")
                    showWindow()
                    line = try await TranscriptionRunCheck.check(record: { recording.record() }, stop: { recording.stop() },
                        idle: { recording.state == .idle }, lastID: { recording.lastID }, load: { try await store.load($0) },
                        wavSamples: { note in
                            let folder = try store.folder(note.header.id)
                            return try note.header.recorded.map { try recordedSampleCount(folder.appending(path: $0.file)) }
                        },
                        usage: { try TranscriptionRunCheck.processUsage() },
                        now: { let d = ContinuousClock.now - origin; return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 },
                        sleep: { try await Task.sleep(for: .seconds($0)) }, config: config)
                }
                exit(outcome.exitStatus)
            }
            #endif
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        // Quit does not wait for a Connect; the AI apps' programs and the login shell it started are stopped now.
        AppRuntime.shared.aiApps.endPrograms()
        AppRuntime.shared.updates?.quitting() // updates R4
        if let instanceCheckTask {
            // Termination may exit before the cancelled task gets another turn.
            RunCheckReport.shared.fail(.checkCancelled)
            instanceCheckTask.cancel()
        }
    }

    func showWindow() {
        if window == nil {
            let w = makeMainWindow(NSHostingView(rootView: MainWindow(runtime: AppRuntime.shared, library: AppRuntime.shared.library)))
            w.delegate = self; w.center(); window = w
            AppRuntime.shared.ui.windowOpen = true
            AppRuntime.shared.search.resume() // the list shows again, searched again
        }
        NSApp.setActivationPolicy(.regular); NSApp.unhide(nil); window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil); NSApp.activate()
        textFocus?.follow() // a new window, key or not
    }
    /// Settings from the menu bar, in front also while Delia has no window (setup R23): Delia becomes a regular app
    /// first, as for its window, so Settings does not open behind another app's windows; closing it returns Delia to the
    /// menu bar (`leaveDockIfNoWindowIsOpen`).
    func showSettings(_ open: OpenSettingsAction) {
        NSApp.setActivationPolicy(.regular); NSApp.unhide(nil)
        open(); NSApp.activate()
    }
    /// Shows the window on note `id`, for the island and the menu's Open last note; a missing note ends in the page's
    /// error state.
    func openNote(_ id: String?) {
        showWindow()
        guard let id else { return }
        Task { await AppRuntime.shared.library.select(id) }
    }
    /// The sheets on the main window, which macOS's calendar dialog waits for (calendar R9).
    func windowWillBeginSheet(_ notification: Notification) { AppRuntime.shared.ui.sheets += 1 }
    func windowDidEndSheet(_ notification: Notification) { AppRuntime.shared.ui.sheets = max(0, AppRuntime.shared.ui.sheets - 1) }
    func windowWillClose(_ notification: Notification) {
        AppRuntime.shared.ui.windowOnScreen = false; AppRuntime.shared.ui.windowOpen = false; AppRuntime.shared.ui.sheets = 0
        AppRuntime.shared.calendar.pageShown = false // its meetings go with the window, whatever the views' teardown does (calendar R16)
        AppRuntime.shared.ask.leaveAll(); AppRuntime.shared.library.askOpen = nil // nothing of Ask stays for pages nobody sees
        AppRuntime.shared.viewport.close() // the views' teardown is not where the reader is
        AppRuntime.shared.search.suspend() // nothing searches, and no text is held, for a list nobody sees
        Task { await AppRuntime.shared.saver.flush() } // the note page's text goes to disk with the window
        window?.contentView = nil; window = nil
        leaveDockIfNoWindowIsOpen(closing: notification.object as? NSWindow)
    }
    /// The one place Delia goes back to its menu-bar icon: when the main window and Settings are both closed. Hiding
    /// first activates the app in line before Delia, so leaving the Dock takes no focus away.
    private func leaveDockIfNoWindowIsOpen(closing: NSWindow?) {
        guard !windowKeepsDock(NSApp.windows, closing: closing) else { return }
        NSApp.hide(nil); NSApp.setActivationPolicy(.accessory)
    }
    // The window is on screen while it is visible and not miniaturized; the elapsed time ticks only then.
    func windowDidChangeOcclusionState(_ notification: Notification) { windowVisibilityChanged() }
    func windowDidMiniaturize(_ notification: Notification) { windowVisibilityChanged() }
    func windowDidDeminiaturize(_ notification: Notification) { windowVisibilityChanged() }
    private func windowVisibilityChanged() {
        AppRuntime.shared.ui.windowOnScreen = window.map { $0.occlusionState.contains(.visible) && !$0.isMiniaturized } ?? false
    }
    /// Quit waits for a recording to stop and the settings changes to be saved and applied, then saves My notes, then waits
    /// for the saves `AppSettings.keep` was asked for before it (`AppSettings.settle`); a My notes save that still fails asks
    /// Retry or Quit Anyway.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let runtime = AppRuntime.shared
        guard closeThenMustWait(runtime) else { return .terminateNow }
        Task { NSApp.reply(toApplicationShouldTerminate: await settleBeforeQuit(runtime: runtime, ask: askAboutUnsavedNotes)) }
        return .terminateLater
    }
}
@MainActor private let trayIcon = trayImage("delia-tray-solid-18")
@MainActor private let trayRecordingIcon = trayImage("delia-tray-recording-18")
private func trayImage(_ name: String) -> NSImage {
    guard let image = NSImage(named: name) else { preconditionFailure("tray resource missing") }
    image.size = NSSize(width: 18, height: 18); image.isTemplate = true; return image
}

/// A check launch's stand-in answers (docs/platforms/mac.md, The UI check): Check's one word, a note's title, and a summary, a
/// task list and an email of two sentences each, with tasks and transcript times where the note page shows them.
private func checkLaunchAnswer(_ kind: String) -> String {
    switch kind {
    case "check": "OK"
    case "actions": "Two tasks came up. Both are due this week.\n\n- [ ] Book the venue (0:01)\n- [ ] Send the draft (0:02)"
    case "email": "Subject: Next steps\n\nThanks for today. We ship on Friday."
    case "ask": "The calls say we ship on Friday (0:01)."
    case "ask-sources": "The calls say we ship on Friday (0:01) [1]."
    case "title": "Friday release"
    case "speakers": automaticSpeakerName("p2") + ": Ana Ruiz"
    default: "We ship on Friday. Anna books the venue.\n\n## Action items\n\n- [ ] Book the venue (0:01)\n- [x] Send the draft (0:00)"
    }
}
