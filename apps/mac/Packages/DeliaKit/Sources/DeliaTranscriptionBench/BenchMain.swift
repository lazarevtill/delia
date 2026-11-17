// delia-transcription-bench: the system stage's measurements over the production capture, live, final, diarization and
// store path, one measurement per process, written as JSON (docs/development/hardware-tests.md#mac-transcription-bench).
// It never ships: the app does not link it. Built in Release with -DDELIA_MEASUREMENTS and run as the binary.
//
// delia-transcription-bench <mode> --checkout <repo> --models <folder> --work <new folder> --output <new.json> [mode options]
//   file-run, quiet, scale, live-file  --microphone <wav> --system <wav>
//   open               --prepared <a scale run's work folder>: each long note opened first in this fresh process
//   progress-saves     --prepared <a run's work folder> --saves <n>: the whole-note save, n times, on a copy
//   live-capture       --microphone <reference wav played through the speakers> --seconds <s> --permissions-already-granted true
//                      [--reference <its words.json>]; live-file takes --reference too: every reference word is scored
//   live-catch-up      also --reference <name.words.json>: <name>.wav is read in real time after a catch-up
//   hidden-recording   --microphone <wav> --system <wav> --control <true|false>
//   live-catch-up      --microphone <wav> --system <wav>
//   launch             (the launch's verification and reload of every model set)
// Every path is absolute; work and output must not exist; the checkout must be clean. `--energy-ready <path>` holds the
// result for the energy script's terminal sample. A run that fails writes no JSON and exits 1; a prerequisite the owner
// must provide (a permission, or a source the OS keeps silent) writes a not-run JSON and exits 2.
import Foundation
import AVFoundation
import Darwin
import CryptoKit
import Synchronization
import DeliaCore
import DeliaAudio
import DeliaSpeech
import DeliaStore
import DeliaNotes
import DeliaNet

struct BenchArguments {
    static let modes = ["file-run", "live-file", "live-capture", "hidden-recording", "live-catch-up", "scale", "quiet", "launch", "open", "progress-saves"]
    let mode: String, options: [String: String]
    init(_ args: [String]) throws {
        guard let first = args.first, Self.modes.contains(first), (args.count - 1) % 2 == 0 else { throw MetricError.invalid }
        var values: [String: String] = [:]
        let allowed = Set(["--checkout", "--models", "--work", "--output", "--microphone", "--system", "--seconds", "--energy-ready",
                           "--permissions-already-granted", "--control", "--prepared", "--saves", "--reference"])
        for i in stride(from: 1, to: args.count, by: 2) {
            guard allowed.contains(args[i]), values[args[i]] == nil else { throw MetricError.invalid }; values[args[i]] = args[i + 1]
        }
        for key in ["--checkout", "--models", "--work", "--output"] { guard values[key]?.hasPrefix("/") == true else { throw MetricError.invalid } }
        for key in ["--microphone", "--system", "--energy-ready", "--prepared", "--reference"] { if let v = values[key], !v.hasPrefix("/") { throw MetricError.invalid } }
        let outputs = ["--work", "--output", "--energy-ready"].compactMap { values[$0] }
        guard Set(outputs).count == outputs.count else { throw MetricError.invalid }
        if let control = values["--control"] { guard first == "hidden-recording", ["true", "false"].contains(control) else { throw MetricError.invalid } }
        if let granted = values["--permissions-already-granted"] { guard first == "live-capture", granted == "true" else { throw MetricError.invalid } }
        if let value = values["--saves"] {
            guard first == "progress-saves", let count = Int(value), count > 0 else { throw MetricError.invalid }
        }
        if values["--reference"] != nil { guard ["live-capture", "live-file", "live-catch-up"].contains(first) else { throw MetricError.invalid } }
        if first == "live-catch-up" { guard values["--reference"] != nil else { throw MetricError.invalid } }
        if values["--prepared"] != nil { guard ["open", "progress-saves"].contains(first) else { throw MetricError.invalid } }
        if let value = values["--seconds"] {
            guard first == "live-capture", let seconds = Double(value), seconds.isFinite, seconds > 0 else { throw MetricError.invalid }
        }
        switch first {
        case "live-capture": guard values["--microphone"] != nil, values["--seconds"] != nil, values["--system"] == nil else { throw MetricError.invalid }
        case "hidden-recording": guard values["--microphone"] != nil, values["--system"] != nil, values["--control"] != nil else { throw MetricError.invalid }
        case "launch": guard values["--microphone"] == nil, values["--system"] == nil else { throw MetricError.invalid }
        case "open", "progress-saves":
            guard values["--microphone"] == nil, values["--system"] == nil, values["--prepared"] != nil,
                  first == "open" || values["--saves"] != nil else { throw MetricError.invalid }
        default: guard values["--microphone"] != nil, values["--system"] != nil else { throw MetricError.invalid }
        }
        mode = first; options = values
    }
    func url(_ key: String) throws -> URL { guard let p = options[key] else { throw MetricError.invalid }; return URL(fileURLWithPath: p) }
}
/// An artifact name is never reused, dangling symlinks included.
func requireNew(_ url: URL) throws {
    guard !FileManager.default.fileExists(atPath: url.path), (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil
    else { throw MetricError.invalid }
}
/// The result, after the energy script's terminal sample when `ready` is given: flushed to stdout, `ready` written, and
/// the file written only once `sampled` is read.
func writeResult(_ data: Data, to output: URL, ready: URL?, acknowledge: () -> String? = { readLine() }) throws {
    try requireNew(output)
    if let ready {
        try requireNew(ready)
        try FileHandle.standardOutput.write(contentsOf: data + Data("\n".utf8))
        try Data("ready\n".utf8).write(to: ready, options: .atomic)
        guard acknowledge() == "sampled" else { throw MetricError.invalid }
        try requireNew(output)
    }
    try data.write(to: output, options: .atomic)
}
/// A `duration`-second copy of `input`, its blocks repeated from the start, streamed `copyBytes` at a time with the
/// RIFF and data lengths updated; never the whole recording in memory.
func repeatWav(_ input: URL, to output: URL, seconds duration: Int, minimum: Int, copyBytes: Int) throws {
    guard duration >= minimum, copyBytes > 0 else { throw MetricError.invalid }
    let count = try strictWavSamples(input); guard count > 0 else { throw MetricError.invalid }
    let source = try FileHandle(forReadingFrom: input); defer { try? source.close() }
    guard var header = try source.read(upToCount: 44), header.count == 44 else { throw MetricError.invalid }
    let total = duration * sampleRate, bytes = total * 2
    guard bytes + 36 <= Int(UInt32.max) else { throw MetricError.invalid }
    func put(_ value: UInt32, _ offset: Int) { var v = value.littleEndian; withUnsafeBytes(of: &v) { header.replaceSubrange(offset..<offset + 4, with: $0) } }
    put(UInt32(bytes + 36), 4); put(UInt32(bytes), 40); try requireNew(output)
    guard FileManager.default.createFile(atPath: output.path, contents: header) else { throw MetricError.invalid }
    let target = try FileHandle(forWritingTo: output); defer { try? target.close() }; try target.seekToEnd()
    var left = bytes
    while left > 0 {
        try source.seek(toOffset: 44); var part = min(left, count * 2)
        while part > 0 {
            // Its own pool frees each copied block, so the copy adds nothing to the run's measured footprint.
            try autoreleasepool {
                guard let data = try source.read(upToCount: min(part, copyBytes)), !data.isEmpty else { throw MetricError.invalid }
                try target.write(contentsOf: data); part -= data.count; left -= data.count
            }
        }
    }
    try target.synchronize()
}
/// The not-run reason of a failed capture measurement whose source the OS kept silent, `<source>-silent`; nil when
/// both sources have sound, and always nil after a failed Stop or cleanup, which must surface as itself.
func silentSourceReason(after error: any Error, folder: URL) throws -> String? {
    if error is CaptureCleanupFailure { return nil }
    return try silentSources(folder).first.map { $0.rawValue + "-silent" }
}
/// Why live capture cannot run without asking: nil once the owner attests that both permissions are granted and the
/// microphone's status, read without a prompt, is authorized.
func captureNotRun(granted: String?, microphoneAuthorized: Bool) -> String? {
    guard granted == "true" else { return "permissions-not-attested" }
    return microphoneAuthorized ? nil : "microphone-not-authorized"
}
private struct NotRun: Error { let reason: String }
/// The sources whose WAV in `folder` is missing or holds only zero samples: the OS gave this process silence, as it does
/// to a process whose microphone access is not in effect. Read a second at a time.
func silentSources(_ folder: URL) throws -> [CaptureSource] {
    try CaptureSource.allCases.filter { source in
        let url = folder.appending(path: source.file)
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        let total = try recordedSampleCount(url)
        for offset in stride(from: 0, to: total, by: sampleRate) where try readWav(url, offset: offset, count: min(sampleRate, total - offset)).contains(where: { $0 != 0 }) {
            return false
        }
        return true
    }
}
/// The bundled-equivalent settings read from the measured checkout's `shared/config`, composed as the app composes them.
struct BenchComposition {
    struct Identity: Decodable { let displayName: String }
    struct Net: Decodable { struct Mac: Decodable { let writeBufferBytes: Int }; let connectTimeoutSeconds: Double, readTimeoutSeconds: Double, maxRedirects: Int, userAgent: String, mac: Mac }
    struct Storage: Decodable { let heldAttempts: Int, heldRetryMs: Int }
    let settings: TranscriptionSettings, config: SpeechConfig, manifest: ModelManifest, manifestData: Data, parameters: RunParameters
    let capture: CaptureConfig, displayName: String, bench: BenchSettings, download: DownloadConfig, models: URL, configSHA256: [String: String]
    init(checkout: URL, models: URL) throws {
        let root = checkout.appending(path: "shared/config")
        func read(_ name: String) throws -> Data { try Data(contentsOf: root.appending(path: name)) }
        let names = ["speech.json", "transcription-mac.json", "models-mac.json", "transcription-bench-mac.json", "recording.json", "app.json", "net.json", "storage.json"]
        var hashes: [String: String] = [:]
        for name in names where FileManager.default.fileExists(atPath: root.appending(path: name).path) {
            hashes[name] = try fileSHA256(root.appending(path: name), blockBytes: 1 << 16)
        }
        let speech = try read("speech.json"), decoder = JSONDecoder()
        settings = try decoder.decode(TranscriptionSettings.self, from: read("transcription-mac.json"))
        config = try SpeechConfig(json: speech).withParakeet(version: settings.variant)
        manifestData = try read("models-mac.json"); manifest = try ModelManifest(json: manifestData)
        parameters = try settings.parameters(speechData: speech, manifestData: manifestData, me: "me", person: { "person-\($0)" })
        capture = try decoder.decode(CaptureConfig.self, from: read("recording.json")); try capture.validate()
        displayName = try decoder.decode(Identity.self, from: read("app.json")).displayName
        bench = try decoder.decode(BenchSettings.self, from: read("transcription-bench-mac.json")); try bench.validate()
        // As the app decodes them: a missing or malformed file fails the run, never a zero.
        let net = try decoder.decode(Net.self, from: read("net.json")), storage = try decoder.decode(Storage.self, from: read("storage.json"))
        guard net.connectTimeoutSeconds > 0, net.readTimeoutSeconds > 0, net.maxRedirects >= 0, net.mac.writeBufferBytes > 0, !net.userAgent.isEmpty,
              storage.heldAttempts > 0, storage.heldRetryMs >= 0 else { throw MetricError.invalid }
        download = DownloadConfig(connectSeconds: net.connectTimeoutSeconds, readSeconds: net.readTimeoutSeconds, redirects: net.maxRedirects,
            bufferBytes: net.mac.writeBufferBytes, renameAttempts: storage.heldAttempts, renameRetryMs: storage.heldRetryMs, userAgent: net.userAgent)
        self.models = models; configSHA256 = hashes
    }
    func engine() throws -> any SpeechEngine { try ParakeetEngine.load(modelsDir: models, config: config, manifest: manifest) }
    var diarizer: SherpaDiarizationEngine {
        SherpaDiarizationEngine(modelsDir: models, manifest: manifest, set: settings.diarizerSet, parameters: settings.diarization,
            threads: settings.threads, clusterDistance: settings.clusterDistance)
    }
    func harness(store: NoteStore) -> SystemHarness {
        let config = config, manifest = manifest, models = models, engine = diarizer
        return SystemHarness(store: store, parameters: parameters, budget: capture.audioRetentionBytes,
            factory: { _ in try ParakeetEngine.load(modelsDir: models, config: config, manifest: manifest) },
            diarize: { url, total, progress in try await engine.diarize(total: total, read: { try readWav(url, offset: $0, count: $1) }, progress: progress) })
    }
    /// The manifest rows of the engine and diarizer sets, as the catalog fingerprints an installed set.
    var modelFingerprint: String {
        let rows = (manifest.files(of: parameters.engineKey) + manifest.files(of: settings.diarizerSet)).sorted { $0.path < $1.path }
        return sha256Hex(Data(rows.map { $0.path + ":" + $0.sha256 }.joined(separator: "\n").utf8))
    }
}
func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
private func command(_ path: String, _ arguments: [String]) -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(filePath: path); process.arguments = arguments; process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    while process.isRunning { usleep(1000) }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
/// Chip, model, memory and OS, and the power source with the battery's charge, as the run saw them.
func machine() -> [String: Any] {
    func sysctl(_ name: String) -> String { command("/usr/sbin/sysctl", ["-n", name]) }
    let battery = command("/usr/bin/pmset", ["-g", "batt"])
    return ["chip": sysctl("machdep.cpu.brand_string"), "model": sysctl("hw.model"), "memoryBytes": Int(sysctl("hw.memsize")) ?? 0,
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "power": battery.contains("'AC Power'") ? "AC" : battery.contains("'Battery Power'") ? "battery" : "unknown",
            "batteryPercent": battery.split(separator: "\t").dropFirst().first.flatMap { $0.split(separator: "%").first }.map(String.init) ?? ""]
}
/// The threads of this process, from `task_threads`.
func threadCount() -> Int {
    var list: thread_act_array_t?, count: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return -1 }
    vm_deallocate(mach_task_self_, vm_address_t(bitPattern: list), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
    return Int(count)
}
/// A file-run's numbers: stages from admission, counts, durations and retention. No text, no paths.
func summary(_ r: FileRunResult, store: NoteStore) async throws -> [String: Any] {
    let note = r.note, start = r.markers["admitted"]!, folder = try store.folder(note.header.id)
    var durations: [String: Double] = [:]
    for source in note.header.recorded {
        let count = try strictWavSamples(folder.appending(path: source.file))
        guard count == note.header.stopSamples else { throw MetricError.invalid } // the complete set outlives the ready save
        durations[source.rawValue] = seconds(count)
    }
    // A file-run has no capture: this is admission to the durable ready save. Click to ready is the controller's.
    return ["status": note.header.status.rawValue, "admissionToReadySeconds": r.markers["ready-save"]! - start,
            "sweepSeconds": r.markers["sweep-end"]! - r.markers["ready-save"]!, "stages": r.markers.mapValues { $0 - start },
            "decodes": r.decodes, "progressEvents": r.progressEvents, "priorities": Set(r.priorities.map { $0.qos + "/" + $0.task }).sorted(),
            "words": note.body.lines.reduce(0) { $0 + normalizedWords($1.text).count }, "lines": note.body.lines.count,
            "people": note.body.speakers.filter { !$0.isMe }.count, "prints": note.body.speakers.filter { $0.voicePrint != nil }.count,
            "sources": note.header.recorded.map(\.rawValue), "sourceSeconds": durations, "audioKept": try await store.audioKept(note.header),
            "sweepFailure": r.sweepFailure ?? NSNull()]
}
/// A ready note `seconds` long with a line every `denseLineMs`, `denseWordsPerLine` words each, spread over
/// `densePeople` people with prints: the largest body a two-hour note could have.
func denseNote(_ store: NoteStore, seconds total: Int, settings: BenchSettings, fingerprint: String) async throws -> StoredNote {
    var note = try await store.create(startMs: nowMs(), title: denseTitle, startLocal: "")
    note.header.recorded = CaptureSource.allCases; note.header.stopSamples = total * sampleRate
    note.header.endMs = note.header.startMs + Int64(total) * 1000; note.header.status = .ready
    note.body.speakers = [NoteSpeaker(id: "me", name: "me", color: 0, isMe: true)] + (0..<settings.densePeople).map {
        NoteSpeaker(id: "person-\($0)", name: "person-\($0)", color: $0 + 1, isMe: false,
            voicePrint: StoredVoicePrint(model: fingerprint, q15: (0..<192).map { ($0 * 167) % 32768 - 16384 }))
    }
    let words = (0..<settings.denseWordsPerLine).map { "word\($0)" }.joined(separator: " ")
    note.body.lines = stride(from: 0, to: total * 1000, by: settings.denseLineMs).enumerated().map { index, ms in
        NoteLine(id: "l\(index)", speaker: note.body.speakers[index % note.body.speakers.count].id, startMs: Int64(ms),
                 endMs: Int64(ms + settings.denseLineMs), text: words)
    }
    try await store.save(note); return note
}
/// Every reference word of `reference` scored on both sources, the gate applied: a word published late or never fails it.
func scored(_ report: LiveReport, reference: URL, lead: Double, _ c: BenchComposition) throws -> Any {
    let truth = try JSONDecoder().decode(ReferenceWords.self, from: Data(contentsOf: reference)).words
    guard !truth.isEmpty else { throw MetricError.invalid }
    let scores = CaptureSource.allCases.map { scoreReference(truth, published: report.words, source: $0, lead: lead, window: c.bench.referenceMatchSeconds) }
    try requireReferenceLatency(scores, maximumSeconds: c.settings.live.maximumLatencySeconds)
    return try JSONSerialization.jsonObject(with: JSONEncoder().encode(scores))
}
@main struct TranscriptionBench {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        // Nothing awaits this task, so nothing raises its utility priority; the process exits from inside it.
        Task.detached(priority: .utility) {
            do { try await execute(BenchArguments(arguments)); exit(0) }
            catch let error as NotRun { FileHandle.standardError.write(Data("transcription-bench-not-run \(error.reason)\n".utf8)); exit(2) }
            catch { FileHandle.standardError.write(Data("transcription-bench-failed \(code(error))\n".utf8)); exit(1) }
        }
        dispatchMain()
    }
    /// A fixed code for stderr; never an error's description, which may hold a path.
    static func code(_ error: any Error) -> String {
        switch error {
        case is MetricError: "invalid"
        case is LiveRuleError: "config"
        case let error as ModelAvailabilityError: error == .unavailable(error.set) ? "model-unavailable" : "model-load-failed"
        case is SpeechError: "speech"
        case let error as RunnerFailure: error.code
        case let error as CaptureCleanupFailure: error.code
        case is CancellationError: "cancelled"
        default: "other"
        }
    }
    static func execute(_ a: BenchArguments, environment: [String: String] = ProcessInfo.processInfo.environment) async throws {
        guard environment["DELIA_HW_TESTS"] == "1" else { throw MetricError.invalid }
        let checkout = try a.url("--checkout"), models = try a.url("--models"), work = try a.url("--work"), output = try a.url("--output")
        try requireNew(work); try requireNew(output)
        let sha = try cleanCheckoutSHA(checkout), c = try BenchComposition(checkout: checkout, models: models)
        if a.mode == "live-capture",
           let reason = captureNotRun(granted: a.options["--permissions-already-granted"], microphoneAuthorized: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized) {
            try writeResult(try JSONSerialization.data(withJSONObject: ["status": "not-run", "reason": reason, "testedSHA": sha], options: .sortedKeys), to: output, ready: nil)
            throw NotRun(reason: reason)
        }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let store = try NoteStore(dir: DataDir.at(work), headerLimit: c.capture.mac.headerLimitBytes), harness = c.harness(store: store)
        let cpuBefore = try cpuSeconds(), swapBefore = try swapUsed(), began = now(), before = try footprint()
        var result: [String: Any] = [:]
        let inputs = [a.options["--microphone"], a.options["--system"]].compactMap { $0 }.map { URL(fileURLWithPath: $0) }
        switch a.mode {
        case "file-run", "quiet", "scale":
            var mic = try a.url("--microphone"), system = try a.url("--system")
            if a.mode == "scale" {
                let seconds = c.settings.measurement.scaleSeconds, m = work.appending(path: "microphone-2h.wav"), s = work.appending(path: "system-2h.wav")
                try repeatWav(mic, to: m, seconds: seconds, minimum: seconds, copyBytes: c.settings.measurement.copyBytes)
                try repeatWav(system, to: s, seconds: seconds, minimum: seconds, copyBytes: c.settings.measurement.copyBytes)
                mic = m; system = s
            }
            let run = try await harness.fileRun(microphone: mic, system: system)
            result = try await summary(run, store: store)
            if a.mode == "scale" {
                // Prepares the two notes `open` reads in a fresh process: this one and the dense synthetic one.
                let dense = try await denseNote(store, seconds: c.settings.measurement.scaleSeconds, settings: c.bench, fingerprint: c.settings.fingerprint)
                result["prepared"] = ["transcribedLines": run.note.body.lines.count, "denseLines": dense.body.lines.count]
            }
            if a.mode == "quiet" {
                guard await harness.pool.admission.occupancy().isEmpty else { throw MetricError.invalid }
                let start = try footprint(), cpu = try cpuSeconds(), threads = threadCount()
                try await Task.sleep(for: .seconds(c.bench.quietSeconds))
                let end = try footprint(), used = try cpuSeconds() - cpu, wakeups = Int(end.wakeups - start.wakeups)
                let held = await harness.pool.admission.occupancy().count
                result["quiet"] = ["seconds": c.bench.quietSeconds, "wakeups": wakeups, "cpuSeconds": used, "threadsBefore": threads, "threadsAfter": threadCount(),
                    "modelsHeld": held, "maximumWakeups": c.bench.quietMaximumWakeups, "maximumCpuSeconds": c.bench.quietMaximumCpuSeconds,
                    "pass": wakeups <= c.bench.quietMaximumWakeups && used <= c.bench.quietMaximumCpuSeconds && held == 0]
            }
        case "open":
            let opens = try await openPrepared(prepared: a.url("--prepared"), headerLimit: c.capture.mac.headerLimitBytes,
                minimumSeconds: Double(c.settings.measurement.scaleSeconds), repeats: c.bench.scaleOpenRepeats)
            result = ["targetSeconds": c.bench.scaleOpenTargetSeconds, "process": "fresh; OS file cache not purged",
                      "notes": try JSONSerialization.jsonObject(with: JSONEncoder().encode(opens)),
                      "pass": opens.allSatisfy { $0.coldSeconds <= c.bench.scaleOpenTargetSeconds }]
        case "progress-saves":
            result = try await progressSaveCost(prepared: a.url("--prepared"), work: work.appending(path: "copy"),
                headerLimit: c.capture.mac.headerLimitBytes, count: Int(a.options["--saves"]!)!)
        case "live-file":
            let report = try await harness.liveFile(microphone: a.url("--microphone"), system: a.url("--system"), config: c.settings.live)
            result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as! [String: Any]
            if let reference = a.options["--reference"] {
                result["reference"] = try scored(report, reference: URL(fileURLWithPath: reference), lead: 0, c)
            }
        case "live-capture":
            let duration = Double(a.options["--seconds"]!)!, reference = try a.url("--microphone"), folder = work.appending(path: "capture")
            _ = try strictWavSamples(reference)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let origin = CaptureClock()
            let session = try CaptureSession(folder: folder, clock: origin, config: c.capture, name: c.displayName) { _ in }
            // Capture's reference playback, afplay of the reference, starts `captureOnsetSeconds` after Record.
            let onset = Mutex<Double?>(nil), player = Mutex<Process?>(nil)
            let playback = Task {
                try await Task.sleep(for: .seconds(c.bench.captureOnsetSeconds))
                let process = Process(); process.executableURL = URL(filePath: "/usr/bin/afplay"); process.arguments = [reference.path]
                onset.withLock { $0 = seconds(origin.position(mach_continuous_time())) }; try process.run(); player.withLock { $0 = process }
            }
            let (captured, report, markers): (CaptureResult, LiveReport, [String: Double])
            do { (captured, report, markers) = try await harness.liveCapture(session: session, seconds: duration, config: c.settings.live) }
            catch {
                // The reference stops and its task is drained before anything else is reported.
                playback.cancel(); _ = await playback.result
                if let process = player.withLock({ $0 }), process.isRunning { process.terminate(); while process.isRunning { usleep(10_000) } }
                // A source the OS kept silent is the owner's prerequisite, not a failed measurement; a failed Stop or
                // cleanup is always the failure it is.
                if let reason = try silentSourceReason(after: error, folder: folder) {
                    try writeResult(try JSONSerialization.data(withJSONObject: ["status": "not-run", "reason": reason, "testedSHA": sha], options: .sortedKeys), to: output, ready: nil)
                    throw NotRun(reason: reason)
                }
                throw error
            }
            try await playback.value
            guard let process = player.withLock({ $0 }), let start = onset.withLock({ $0 }) else { throw MetricError.invalid }
            // A reference longer than the recording is stopped with it; one that ended by itself must have played whole.
            let stopped = process.isRunning
            if stopped { process.terminate() }
            while process.isRunning { try await Task.sleep(for: .milliseconds(c.bench.checkMs)) }
            guard stopped || process.terminationStatus == 0, captured.isComplete, captured.sources.count == 2,
                  captured.sources.allSatisfy({ $0.info.received && $0.packets > 0 }) else { throw MetricError.invalid }
            // Offsets are on the recording's timeline: no source publishes a word before the reference began.
            var firstWords: [String: Double] = [:]
            for source in CaptureSource.allCases {
                guard let first = report.words.filter({ $0.source == source.rawValue }).map(\.start).min(),
                      first >= start - c.bench.captureOnsetToleranceSeconds else { throw MetricError.invalid }
                firstWords[source.rawValue] = first
            }
            // Every reference word, on the recording's timeline from the onset, scored on both sources.
            let scores = try a.options["--reference"].map { try scored(report, reference: URL(fileURLWithPath: $0), lead: start, c) }
            let final = try await harness.fileRun(microphone: folder.appending(path: CaptureSource.microphone.file), system: folder.appending(path: CaptureSource.system.file))
            result = ["live": try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)), "liveStages": markers.mapValues { $0 - markers["record-request"]! },
                      "onsetSeconds": start, "firstWordSeconds": firstWords, "captureSamples": captured.samples, "reference": scores ?? "not-available",
                      "final": try await summary(final, store: store)]
        case "hidden-recording":
            let report = try await Self.visibility(c, store: store, input: [.microphone: a.url("--microphone"), .system: a.url("--system")], control: a.options["--control"] == "true", reference: nil)
            result = try JSONSerialization.jsonObject(with: report) as! [String: Any]
        case "live-catch-up":
            let report = try await Self.visibility(c, store: store, input: [.microphone: a.url("--microphone"), .system: a.url("--system")], control: nil,
                reference: VisibleReference(words: a.url("--reference")))
            result = try JSONSerialization.jsonObject(with: report) as! [String: Any]
        case "launch":
            // R15 and R21 at launch: every file of each set hashed again, then its first load, as TranscriptionApp does.
            let catalog = try ModelCatalog(json: c.manifestData, root: models, downloader: ModelDownloader(root: models, config: c.download), installed: { _ in })
            let loader = ModelLoader(pool: harness.pool, minimum: { _ in samples(c.settings.live.minimumInputSeconds) }, isDiarizer: { $0 == c.settings.diarizerSet },
                firstDiarizerLoad: { [engine = c.diarizer] _ in try await engine.prepare() })
            var sets: [String: Any] = [:]
            for set in [c.parameters.engineKey, c.settings.diarizerSet] {
                guard try await catalog.installed(set: set) else { throw ModelAvailabilityError.unavailable(set) }
                let t0 = now(), u0 = try cpuSeconds()
                try await catalog.verifyAndInstall(set: set, progress: { _, _ in })
                let t1 = now(), u1 = try cpuSeconds()
                try await loader.load(set)
                sets[set] = ["hashedBytes": await catalog.files(of: set).reduce(0) { $0 + $1.size }, "verifyWallSeconds": t1 - t0, "verifyCpuSeconds": u1 - u0,
                             "loadWallSeconds": now() - t1, "loadCpuSeconds": try cpuSeconds() - u1]
            }
            result = ["sets": sets]
        default: throw MetricError.invalid
        }
        let use = try footprint()
        let resources: [String: Any] = ["wallSeconds": now() - began, "cpuSeconds": try cpuSeconds() - cpuBefore, "peakFootprintBytes": use.peak,
            "footprintBytes": use.now, "bytesWritten": use.written - before.written, "swapBeforeBytes": swapBefore, "swapAfterBytes": try swapUsed()]
        var hashes: [String: String] = [:]
        for url in inputs { hashes[url.lastPathComponent] = try fileSHA256(url, blockBytes: 1 << 20) }
        let envelope: [String: Any] = ["mode": a.mode, "testedSHA": sha, "date": ISO8601DateFormatter().string(from: Date()), "machine": machine(),
            "variant": c.settings.variant, "engineSet": c.parameters.engineKey, "diarizerSet": c.settings.diarizerSet, "diarizerAccepted": c.settings.diarizerAccepted,
            "configSHA256": c.configSHA256, "modelFingerprint": c.modelFingerprint, "inputSHA256": hashes, "result": result, "resources": resources]
        try writeResult(JSONSerialization.data(withJSONObject: envelope, options: [.prettyPrinted, .sortedKeys]), to: output,
            ready: a.options["--energy-ready"].map { URL(fileURLWithPath: $0) })
    }
    @MainActor static func visibility(_ c: BenchComposition, store: NoteStore, input: [CaptureSource: URL], control: Bool?, reference: VisibleReference?) async throws -> Data {
        let config = c.config, manifest = c.manifest, models = c.models
        let harness = VisibilityHarness(store: store, parameters: c.parameters, live: c.settings.live, settings: c.bench,
            factory: { try ParakeetEngine.load(modelsDir: models, config: config, manifest: manifest) })
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        if let control { return try encoder.encode(try await harness.hidden(input: input, control: control)) }
        struct CatchUp: Encodable { let trials: CatchUpReport, cases: [CatchUpCase], pass: Bool }
        guard let reference else { throw MetricError.invalid }
        let trials = try await harness.catchUp(input: input), cases = try await harness.cases(input: input, reference: reference)
        return try encoder.encode(CatchUp(trials: trials, cases: cases, pass: cases.allSatisfy(\.pass)))
    }
}
