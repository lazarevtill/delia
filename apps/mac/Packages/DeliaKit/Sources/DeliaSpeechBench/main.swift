// delia-speech-bench: the engine stage's measurements (Mac design 4, 7), one run per process, written as JSON.
// It never ships: the app does not link it, and the GigaAM reference export lives only here. Built in
// Release and run as the binary, so no test host, no rebuild and no Debug code is measured
// (docs/development/hardware-tests.md).
//
// delia-speech-bench <engine> <mode> <wav> <models folder> <checkout> <output.json> [--reference <txt>] [--hour] [--variant <v3|ultra>]
//   engine: parakeet-coreml
//   mode:   transcribe   load the engine, warm it up, transcribe the WAV through a reader, one chunk in memory
//           load         load the engine twice and warm it up after each load, nothing else
//           placement    for parakeet-coreml: the preferred compute device of each operation of each model
// Every path is absolute. An hour run (`--hour`) refuses a WAV shorter than 3,600 s. A run that fails writes no
// JSON and exits 1. The work runs in one detached task at the `.utility` priority of the run after Stop
// (Mac design 4); nothing awaits it, so nothing can raise its priority, and the JSON records the priority seen
// while decoding, which must be utility.

import CoreML
import Darwin
import DeliaAudio
import DeliaCore
import DeliaSpeech
import Foundation

struct BenchError: Error, CustomStringConvertible {
    let description: String
}

/// The process's memory footprint in bytes, as Activity Monitor counts it: `phys_footprint` now and its lifetime
/// peak, from `proc_pid_rusage`.
func footprint() throws -> (now: UInt64, peak: UInt64) {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    guard ok == 0 else { throw BenchError(description: "proc_pid_rusage failed; no memory numbers") }
    return (info.ri_phys_footprint, info.ri_lifetime_max_phys_footprint)
}

/// The process's CPU time so far, user plus system, in seconds, from `getrusage`.
func cpuSeconds(read: (UnsafeMutablePointer<rusage>) -> Int32 = { getrusage(RUSAGE_SELF, $0) }) throws -> Double {
    var usage = rusage()
    guard read(&usage) == 0 else { throw BenchError(description: "getrusage failed; no CPU numbers") }
    func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
}

/// Swap in use in bytes, from `sysctl vm.swapusage`; a failed read fails the run.
func swapUsed(read: (UnsafeMutableRawPointer, UnsafeMutablePointer<Int>) -> Int32 = { sysctlbyname("vm.swapusage", $0, $1, nil, 0) }) throws -> UInt64 {
    var usage = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    guard withUnsafeMutablePointer(to: &usage, { read($0, &size) }) == 0, size == MemoryLayout<xsw_usage>.size else {
        throw BenchError(description: "sysctl vm.swapusage failed; no swap numbers")
    }
    return usage.xsu_used
}

/// The priority the current task runs at: the QoS class of the thread and Swift's task priority. The measurement
/// is valid only at utility.
func priority() -> (qos: String, task: String) {
    let qos: String = switch qos_class_self() {
    case QOS_CLASS_USER_INTERACTIVE: "userInteractive"
    case QOS_CLASS_USER_INITIATED: "userInitiated"
    case QOS_CLASS_DEFAULT: "default"
    case QOS_CLASS_UTILITY: "utility"
    case QOS_CLASS_BACKGROUND: "background"
    default: "unspecified"
    }
    let task: String = switch Task.currentPriority {
    case .userInitiated: "userInitiated"
    case .utility: "utility"
    case .background: "background"
    default: "other(\(Task.currentPriority.rawValue))"
    }
    return (qos, task)
}

func now() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1e9
}

func load(_ engine: String, modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) throws -> any SpeechEngine {
    switch engine {
    case "parakeet-coreml": try ParakeetEngine.load(modelsDir: modelsDir, config: config, manifest: manifest)
    default: throw BenchError(description: "the engine is parakeet-coreml, not \(engine)")
    }
}

/// Loads the engine and warms it up: the load time, and the time until the first decode answers, which is when a
/// live transcript could start (first-decode readiness). A first decode that gives no result fails the run.
func loadAndWarm(_ engine: String, modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) async throws
    -> (engine: any SpeechEngine, loadSeconds: Double, readySeconds: Double)
{
    let started = now()
    let loaded = try load(engine, modelsDir: modelsDir, config: config, manifest: manifest)
    let loadSeconds = now() - started
    try await warmUp(loaded, minDecodeSamples: config.minDecodeSamples(.parakeet))
    return (loaded, loadSeconds, now() - started)
}

/// Per Parakeet Core ML model, from `MLComputePlan` with the compute units FluidAudio's `loadLocal` gives it (the
/// preprocessor CPU only, the rest CPU and Neural Engine): the operations with a preferred device, the share of
/// those on each device in percent, and the unassigned operations (constants and the like) counted apart.
func placement(modelsDir: URL, config: SpeechConfig) async throws -> [String: Any] {
    var out: [String: Any] = [:]
    for file in ParakeetEngine.files where file.hasSuffix(".mlmodelc") {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = file == "Preprocessor.mlmodelc" ? .cpuOnly : .cpuAndNeuralEngine
        guard let set = config.parakeetVariant?.set else { throw BenchError(description: "no Parakeet variant") }
        let url = modelsDir.appending(path: set).appending(path: file)
        let plan = try await MLComputePlan.load(contentsOf: url, configuration: configuration)
        guard case .program(let program) = plan.modelStructure else {
            throw BenchError(description: "\(file) is not an ML program; MLComputePlan gives no placement for it: use the Instruments Core ML template (docs/development/hardware-tests.md)")
        }
        var counts = ["neuralEngine": 0, "gpu": 0, "cpu": 0]
        var unassigned = 0
        for (_, function) in program.functions {
            for operation in function.block.operations {
                switch plan.deviceUsage(for: operation)?.preferred {
                case .cpu: counts["cpu"]! += 1
                case .gpu: counts["gpu"]! += 1
                case .neuralEngine: counts["neuralEngine"]! += 1
                default: unassigned += 1
                }
            }
        }
        let assigned = counts.values.reduce(0, +)
        var percent: [String: Double] = [:]
        for (device, n) in counts {
            percent[device] = assigned == 0 ? 0 : (Double(n) * 1000 / Double(assigned)).rounded() / 10
        }
        out[file] = ["assignedOperations": assigned, "unassignedOperations": unassigned, "operations": counts, "percentOfAssigned": percent] as [String: Any]
    }
    return out
}

func run() async throws {
    let arguments = try BenchArguments(Array(CommandLine.arguments.dropFirst()))
    let (engine, mode) = (arguments.engine, arguments.mode)
    let modelsDir = URL(filePath: arguments.models), checkout = URL(filePath: arguments.checkout), output = URL(filePath: arguments.output)
    try requireNew(output)
    let variant = arguments.variant, referencePath = arguments.reference, energyReady = arguments.energyReady, hour = arguments.hour
    var config = try SpeechConfig(json: Data(contentsOf: checkout.appending(path: "shared/config/speech.json")))
    if let variant {
        config = config.withParakeet(version: variant)
    }
    guard let parakeet = config.parakeetVariant else { throw BenchError(description: "the Parakeet variant must be v3 or ultra") }
    let manifest = try ModelManifest(json: Data(contentsOf: checkout.appending(path: "shared/config/models-mac.json")))

    if arguments.manifest != nil {
        try await runMeetings(arguments, config: config, modelsManifest: manifest)
        return
    }
    let wav = URL(filePath: arguments.wav!)

    var result: [String: Any] = [
        "engine": engine, "mode": mode, "parakeetVariant": parakeet.version, "wav": wav.path(percentEncoded: false), "footprintSource": "phys_footprint",
        "swapUsedBefore": try swapUsed(), "date": ISO8601DateFormatter().string(from: Date()),
    ]
    let wallStart = now()
    switch mode {
    case "transcribe":
        let total = try strictWavSamples(wav)
        if hour && seconds(total) < 3600 {
            throw BenchError(description: "the hour run needs at least 3600 s of audio; the WAV holds \(seconds(total)) s")
        }
        let loaded = try await loadAndWarm(engine, modelsDir: modelsDir, config: config, manifest: manifest)
        let cpuStart = try cpuSeconds()
        let decodeStart = now()
        var seen: (qos: String, task: String)?
        guard let words = try await transcribe(total: total, with: loaded.engine, read: { offset, count in
            // The priority seen while the audio is read for decoding, on the task that decodes.
            try requireUtility()
            seen = priority()
            return try readWav(wav, offset: offset, count: count)
        })
        else { throw BenchError(description: "a chunk gave no result") }
        let decodeSeconds = now() - decodeStart
        let decodeCpuSeconds = try cpuSeconds() - cpuStart
        guard let seen, seen.qos == "utility", seen.task == "utility" else {
            throw BenchError(description: "the decode ran at \(String(describing: seen)), not at utility; the measurement is invalid")
        }
        result["priority"] = ["qos": seen.qos, "task": seen.task]
        result["audioSeconds"] = seconds(total)
        result["loadSeconds"] = loaded.loadSeconds
        result["readySeconds"] = loaded.readySeconds
        result["decodeSeconds"] = decodeSeconds
        result["decodeCpuSeconds"] = decodeCpuSeconds
        result["realTimeFactor"] = seconds(total) / decodeSeconds
        result["words"] = words.count
        if let referencePath {
            let expected = normalizedWords(try String(contentsOf: URL(filePath: referencePath), encoding: .utf8))
            guard !expected.isEmpty else { throw BenchError(description: "the reference holds no words") }
            let errors = wordDistance(expected, normalizedWords(words.map(\.text).joined(separator: " ")))
            result["referenceWords"] = expected.count
            result["wordErrors"] = errors
            result["wer"] = Double(errors) / Double(expected.count)
        }
    case "load":
        let first = try await loadAndWarm(engine, modelsDir: modelsDir, config: config, manifest: manifest)
        let second = try await loadAndWarm(engine, modelsDir: modelsDir, config: config, manifest: manifest)
        let seen = priority()
        guard seen.qos == "utility", seen.task == "utility" else {
            throw BenchError(description: "the loads ran at \(seen), not at utility; the measurement is invalid")
        }
        result["priority"] = ["qos": seen.qos, "task": seen.task]
        result["loadSeconds"] = first.loadSeconds
        result["readySeconds"] = first.readySeconds
        result["secondLoadSeconds"] = second.loadSeconds
        result["secondReadySeconds"] = second.readySeconds
    case "placement":
        guard engine == "parakeet-coreml" else { throw BenchError(description: "placement is for parakeet-coreml") }
        result["placement"] = try await placement(modelsDir: modelsDir, config: config)
    default:
        throw BenchError(description: "the mode is transcribe, load or placement, not \(mode)")
    }
    let memory = try footprint()
    result["wallSeconds"] = now() - wallStart
    result["cpuSeconds"] = try cpuSeconds()
    result["peakFootprintBytes"] = memory.peak
    result["footprintBytes"] = memory.now
    result["swapUsedAfter"] = try swapUsed()
    try writeResult(result, output: output, energyReady: energyReady.map { URL(filePath: $0) })
}

// Meeting files are validated and hashed before a model is loaded. Audio is streamed for hashing and read one
// Delia chunk at a time for decoding; reference text is the only input held whole.
import CryptoKit

func fileSHA256(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hash = SHA256()
    while let data = try file.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

func jsonObject<T: Encodable>(_ value: T) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
}

func requireNew(_ url: URL) throws {
    // Include dangling symlinks: an artifact name is never reused.
    guard !FileManager.default.fileExists(atPath: url.path),
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil
    else { throw BenchError(description: "the output already exists") }
}

func writeResult(
    _ result: [String: Any], output: URL, energyReady: URL? = nil,
    flush: (Data) throws -> Void = { try FileHandle.standardOutput.write(contentsOf: $0) },
    acknowledge: () -> String? = { readLine() }
) throws {
    try requireNew(output)
    if let energyReady {
        guard output.standardizedFileURL.resolvingSymlinksInPath() != energyReady.standardizedFileURL.resolvingSymlinksInPath() else {
            throw BenchError(description: "ready and output paths must differ")
        }
        try requireNew(energyReady)
    }
    let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) + Data("\n".utf8)
    try flush(data)
    if let energyReady {
        try Data("ready\n".utf8).write(to: energyReady, options: .atomic)
        guard acknowledge() == "sampled" else {
            throw BenchError(description: "no terminal-sample acknowledgement; no measurement")
        }
    }
    try requireNew(output)
    try data.write(to: output, options: .atomic)
}

/// The corpus/export contract is canonical PCM16, unlike the recording reader's crash recovery format.
func strictWavSamples(_ url: URL) throws -> Int {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let size = try file.seekToEnd()
    try file.seek(toOffset: 0)
    guard let h = try file.read(upToCount: 44), h.count == 44 else { throw BenchError(description: "short WAV header") }
    func ascii(_ start: Int, _ value: String) -> Bool { h[start..<start + value.utf8.count] == Data(value.utf8) }
    func u16(_ start: Int) -> UInt32 { UInt32(h[start]) | UInt32(h[start + 1]) << 8 }
    func u32(_ start: Int) -> UInt32 { u16(start) | u16(start + 2) << 16 }
    guard ascii(0, "RIFF"), ascii(8, "WAVEfmt "), u32(16) == 16,
        u16(20) == 1, u16(22) == 1, u32(24) == 16000, u32(28) == 32000,
        u16(32) == 2, u16(34) == 16, ascii(36, "data"), size >= 44,
        UInt64(u32(4)) + 8 == size, UInt64(u32(40)) + 44 == size, u32(40) % 2 == 0
    else { throw BenchError(description: "a WAV must be complete canonical 16 kHz mono PCM16") }
    return Int(u32(40) / 2)
}

func safeID(_ id: String) -> Bool {
    !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
}

struct MeetingItem: Codable, Sendable {
    let id: String
    let language: String
    let title: String
    let sourceUrl: String
    let license: String
    let attribution: String
    let startSeconds: Double
    let endSeconds: Double
    let speakers: Int
    let referenceKind: String
    let words: Int
    let seconds: Double
}

struct MeetingInput: Sendable {
    let metadata: MeetingItem
    let wav: URL
    let reference: [String]
    let samples: Int
}

struct MeetingSet: Sendable {
    let manifest: URL
    let manifestSha256: String
    let inputHashes: [String: String]
    let items: [MeetingInput]

    static func load(_ manifest: URL) throws -> MeetingSet {
        struct Manifest: Decodable { let items: [MeetingItem] }
        let data = try Data(contentsOf: manifest)
        let rows = try JSONDecoder().decode(Manifest.self, from: data).items
        guard !rows.isEmpty else { throw BenchError(description: "the meeting set is empty") }
        var ids = Set<String>(), items: [MeetingInput] = [], hashes: [String: String] = [:]
        for row in rows {
            guard safeID(row.id), ids.insert(row.id.lowercased()).inserted,
                ["en", "es", "ru", "de", "fr"].contains(row.language),
                [row.title, row.sourceUrl, row.license, row.attribution, row.referenceKind].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                row.sourceUrl.hasPrefix("https://") || row.sourceUrl.hasPrefix("http://"),
                row.startSeconds.isFinite, row.endSeconds.isFinite, row.seconds.isFinite,
                row.startSeconds >= 0, row.endSeconds > row.startSeconds, row.seconds > 0,
                row.speakers > 0, row.words > 0
            else { throw BenchError(description: "invalid meeting metadata or duplicate id") }
            let wav = manifest.deletingLastPathComponent().appending(path: "\(row.id).wav")
            let text = manifest.deletingLastPathComponent().appending(path: "\(row.id).txt")
            let count = try strictWavSamples(wav)
            guard abs(row.seconds - seconds(count)) <= 1.0 / 16000 + 1e-12,
                abs(row.endSeconds - row.startSeconds - row.seconds) <= 1.0 / 16000 + 1e-9
            else { throw BenchError(description: "meeting duration differs by more than one sample") }
            let reference = normalizedWords(try String(contentsOf: text, encoding: .utf8))
            guard !reference.isEmpty else { throw BenchError(description: "the meeting reference holds no normalized words") }
            hashes[wav.path] = try fileSHA256(wav)
            hashes[text.path] = try fileSHA256(text)
            items.append(MeetingInput(metadata: row, wav: wav, reference: reference, samples: count))
        }
        return MeetingSet(manifest: manifest, manifestSha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), inputHashes: hashes, items: items)
    }
}

struct ItemScore: Encodable {
    let id: String
    let language: String
    let manifest: MeetingItem
    let referenceWords: Int
    let wordErrors: Int
    let wer: Double
    let decodedWords: Int
}

struct LanguageScore: Encodable {
    var referenceWords = 0
    var wordErrors = 0
    var items = 0
    var wer: Double { Double(wordErrors) / Double(referenceWords) }
    enum CodingKeys: String, CodingKey { case referenceWords, wordErrors, items, wer }
    func encode(to encoder: any Encoder) throws {
        var out = encoder.container(keyedBy: CodingKeys.self)
        try out.encode(referenceWords, forKey: .referenceWords)
        try out.encode(wordErrors, forKey: .wordErrors)
        try out.encode(items, forKey: .items)
        try out.encode(wer, forKey: .wer)
    }
}

struct MeetingScores: Encodable {
    let items: [ItemScore]
    let languages: [String: LanguageScore]
    let threeLanguageMean: Double?
    let wordWeightedWER: Double
    let manifestSha256: String
    let inputHashes: [String: String]
}

func scoreTexts(_ set: MeetingSet, texts: [String: String], russianOnly: Bool = false) throws -> MeetingScores {
    let inputs = set.items.filter { !russianOnly || $0.metadata.language == "ru" }
    guard !inputs.isEmpty, Set(texts.keys) == Set(inputs.map { $0.metadata.id }) else {
        throw BenchError(description: "hypotheses must name every item exactly once")
    }
    var items: [ItemScore] = [], languages: [String: LanguageScore] = [:]
    for input in inputs {
        let row = input.metadata, hypothesis = normalizedWords(texts[input.metadata.id]!)
        let errors = wordDistance(input.reference, hypothesis)
        items.append(ItemScore(id: row.id, language: row.language, manifest: row, referenceWords: input.reference.count,
                               wordErrors: errors, wer: Double(errors) / Double(input.reference.count), decodedWords: hypothesis.count))
        languages[row.language, default: LanguageScore()].referenceWords += input.reference.count
        languages[row.language, default: LanguageScore()].wordErrors += errors
        languages[row.language, default: LanguageScore()].items += 1
    }
    let mean = ["en", "es", "ru"].allSatisfy { languages[$0] != nil }
        ? ["en", "es", "ru"].reduce(0.0) { $0 + languages[$1]!.wer } / 3 : nil
    return MeetingScores(items: items, languages: languages, threeLanguageMean: mean,
        wordWeightedWER: Double(items.reduce(0) { $0 + $1.wordErrors }) / Double(items.reduce(0) { $0 + $1.referenceWords }),
        manifestSha256: set.manifestSha256, inputHashes: set.inputHashes)
}

func requireUtility() throws {
    let seen = priority()
    guard seen.qos == "utility", seen.task == "utility" else {
        throw BenchError(description: "the decode ran at \(seen), not at utility; the measurement is invalid")
    }
}

struct MeasuredMeetings {
    let scores: MeetingScores
    let decodeSeconds: Double
    let decodeCpuSeconds: Double
}

/// Sum only the reader-based transcription calls, stopping both clocks before text joining, normalization,
/// scoring or JSON conversion. The injected clocks and scorer let tests isolate those boundaries.
func scoreMeetings(
    _ set: MeetingSet, engine: any SpeechEngine, checkPriority: () throws -> Void = requireUtility,
    wall: () -> Double = now, cpu: () throws -> Double = { try cpuSeconds() },
    score: (MeetingSet, [String: String]) throws -> MeetingScores = { try scoreTexts($0, texts: $1) }
) async throws -> MeasuredMeetings {
    var texts: [String: String] = [:]
    var decodeSeconds = 0.0, decodeCpuSeconds = 0.0
    for item in set.items {
        let cpuStart = try cpu(), decodeStart = wall()
        guard let words = try await transcribe(total: item.samples, with: engine, read: { offset, count in
            try checkPriority()
            return try readWav(item.wav, offset: offset, count: count)
        }) else { throw BenchError(description: "a meeting chunk gave no result") }
        decodeSeconds += wall() - decodeStart
        decodeCpuSeconds += try cpu() - cpuStart
        texts[item.metadata.id] = words.map(\.text).joined(separator: " ")
    }
    return try MeasuredMeetings(scores: score(set, texts), decodeSeconds: decodeSeconds, decodeCpuSeconds: decodeCpuSeconds)
}

struct ReferenceChunk: Codable, Equatable {
    let sequence: Int
    let offset: Int
    let samples: Int
    let minDecodeSamples: Int
    let wav: String
    let sha256: String
}
struct ReferenceItem: Codable { let id: String; let chunks: [ReferenceChunk] }
struct ReferenceJobs: Codable {
    let schema: Int
    let testedSHA: String
    let checkout: String
    let manifest: String
    let manifestSha256: String
    let speechConfig: String
    let speechConfigSha256: String
    let inputHashes: [String: String]
    let threads: Int
    let items: [ReferenceItem]
}

func writePCM16(_ samples: [Float], to url: URL) throws {
    var data = Data()
    func text(_ value: String) { data.append(contentsOf: value.utf8) }
    func u16(_ n: UInt16) { data.append(UInt8(n & 255)); data.append(UInt8(n >> 8)) }
    func u32(_ n: UInt32) { u16(UInt16(n & 65535)); u16(UInt16(n >> 16)) }
    text("RIFF"); u32(UInt32(36 + 2 * samples.count)); text("WAVEfmt "); u32(16)
    u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16); text("data"); u32(UInt32(2 * samples.count))
    for sample in samples { u16(UInt16(bitPattern: Int16(clamping: Int((sample * 32768).rounded())))) }
    try data.write(to: url, options: .atomic)
}

func exportChunks(_ set: MeetingSet, config: SpeechConfig, configURL: URL, checkout: URL, jobsURL: URL, testedSHA: String) throws -> ReferenceJobs {
    try requireNew(jobsURL)
    let folder = jobsURL.deletingPathExtension().appendingPathExtension("chunks")
    try requireNew(folder)
    let russian = set.items.filter { $0.metadata.language == "ru" }
    guard !russian.isEmpty else { throw BenchError(description: "no Russian meeting items") }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    var complete = false
    defer { if !complete { try? FileManager.default.removeItem(at: folder) } }
    var items: [ReferenceItem] = []
    for item in russian {
        var chunks: [ReferenceChunk] = []
        let plan = try planChunks(total: item.samples, plan: config.chunkPlan(.gigaam)) { try readWav(item.wav, offset: $0, count: $1) }
        for (sequence, chunk) in plan.filter({ !$0.silent }).enumerated() {
            let path = folder.appending(path: "\(item.metadata.id)-\(sequence).wav")
            let pcm = try readWav(item.wav, offset: chunk.offset, count: chunk.count)
            guard pcm.count == chunk.count else { throw BenchError(description: "short export read") }
            try writePCM16(pcm, to: path)
            chunks.append(ReferenceChunk(sequence: sequence, offset: chunk.offset, samples: chunk.count,
                minDecodeSamples: config.minDecodeSamples(.gigaam), wav: path.path, sha256: try fileSHA256(path)))
        }
        items.append(ReferenceItem(id: item.metadata.id, chunks: chunks))
    }
    let jobs = ReferenceJobs(schema: 1, testedSHA: testedSHA, checkout: checkout.path, manifest: set.manifest.path,
        manifestSha256: set.manifestSha256, speechConfig: configURL.path, speechConfigSha256: try fileSHA256(configURL),
        inputHashes: set.inputHashes, threads: config.threads, items: items)
    try (JSONEncoder().encode(jobs) + Data("\n".utf8)).write(to: jobsURL, options: .atomic)
    complete = true
    return jobs
}

struct ReferenceHypotheses: Decodable {
    struct Chunk: Decodable {
        let sequence: Int; let offset: Int; let samples: Int; let minDecodeSamples: Int
        let sha256: String; let status: String; let text: String
    }
    struct Item: Decodable { let id: String; let text: String; let chunks: [Chunk] }
    let jobs: String
    let jobsSha256: String
    let manifestSha256: String
    let speechConfigSha256: String
    let inputHashes: [String: String]
    let testedSHA: String
    let modelSet: String
    let wheelVersion: String
    let coreWheelVersion: String
    let items: [Item]
}

/// Read the same exact pins that the isolated reference decoder checks before loading a model.
func referenceWheelVersion(configURL: URL) throws -> String {
    let file = configURL.deletingLastPathComponent().appending(path: "gigaam-reference-requirements.txt")
    let lines = try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline)
    func version(_ package: String) throws -> String {
        let prefix = package + "=="
        let pins = lines.filter { $0.hasPrefix(prefix) }
        guard pins.count == 1,
              let value = pins[0].dropFirst(prefix.count).split(
                  maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isWhitespace
              ).first,
              value.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else {
            throw BenchError(description: "missing or invalid reference pin for \(package)")
        }
        return String(value)
    }
    let wheel = try version("sherpa-onnx")
    guard try version("sherpa-onnx-core") == wheel else { throw BenchError(description: "reference wheel pins differ") }
    return wheel
}

func scoreHypotheses(_ set: MeetingSet, hypothesesURL: URL, configURL: URL) throws -> MeetingScores {
    let hypotheses = try JSONDecoder().decode(ReferenceHypotheses.self, from: Data(contentsOf: hypothesesURL))
    guard hypotheses.jobs.hasPrefix("/") else { throw BenchError(description: "jobs path must be absolute") }
    let jobsURL = URL(filePath: hypotheses.jobs)
    let jobs = try JSONDecoder().decode(ReferenceJobs.self, from: Data(contentsOf: jobsURL))
    guard jobs.schema == 1, hypotheses.wheelVersion == (try referenceWheelVersion(configURL: configURL)),
        hypotheses.coreWheelVersion == hypotheses.wheelVersion,
        ["gigaam-v3-e2e-rnnt", "gigaam-v3-rnnt"].contains(hypotheses.modelSet),
        hypotheses.jobsSha256 == (try fileSHA256(jobsURL)), hypotheses.testedSHA == jobs.testedSHA,
        hypotheses.manifestSha256 == set.manifestSha256, jobs.manifestSha256 == set.manifestSha256,
        hypotheses.inputHashes == set.inputHashes, jobs.inputHashes == set.inputHashes,
        hypotheses.speechConfigSha256 == jobs.speechConfigSha256, jobs.speechConfigSha256 == (try fileSHA256(configURL)),
        jobs.items.map(\.id) == set.items.filter({ $0.metadata.language == "ru" }).map({ $0.metadata.id }),
        hypotheses.items.count == jobs.items.count, Set(hypotheses.items.map(\.id)).count == hypotheses.items.count
    else { throw BenchError(description: "reference hashes, ids or provenance differ from the export") }
    var texts: [String: String] = [:]
    for item in jobs.items {
        guard let result = hypotheses.items.first(where: { $0.id == item.id }), result.chunks.count == item.chunks.count else {
            throw BenchError(description: "missing reference item or chunk")
        }
        for (chunk, decoded) in zip(item.chunks, result.chunks) {
            guard chunk.sequence == decoded.sequence, chunk.offset == decoded.offset, chunk.samples == decoded.samples,
                chunk.minDecodeSamples == decoded.minDecodeSamples, chunk.sha256 == decoded.sha256,
                decoded.status == "ok", chunk.wav.hasPrefix("/"), chunk.sha256 == (try fileSHA256(URL(filePath: chunk.wav)))
            else { throw BenchError(description: "failed or mismatched reference chunk") }
        }
        guard result.text == result.chunks.map(\.text).joined(separator: " ") else {
            throw BenchError(description: "item text differs from its decoded chunks")
        }
        texts[item.id] = result.text
    }
    return try scoreTexts(set, texts: texts, russianOnly: true)
}

struct BenchArguments {
    let engine: String; let mode: String
    let wav: String?; let models: String; let checkout: String; let output: String
    let reference: String?; let manifest: String?; let variant: String?
    let energyReady: String?; let exportChunks: String?; let hypotheses: String?
    let hour: Bool

    init(_ raw: [String]) throws {
        var positional: [String] = [], options: [String: String] = [:], hour = false, i = 0
        let valued = ["--reference", "--manifest", "--variant", "--energy-ready", "--export-chunks", "--hypotheses"]
        while i < raw.count {
            let arg = raw[i]
            if arg == "--hour" {
                guard !hour else { throw BenchError(description: "duplicate --hour") }; hour = true
            } else if valued.contains(arg) {
                guard options[arg] == nil, i + 1 < raw.count, !raw[i + 1].hasPrefix("--") else {
                    throw BenchError(description: "missing or duplicate option value")
                }
                i += 1; options[arg] = raw[i]
            } else {
                guard !arg.hasPrefix("--") else { throw BenchError(description: "unknown bench option") }
                positional.append(arg)
            }
            i += 1
        }
        let meeting = options["--manifest"] != nil
        guard positional.count == (meeting ? 5 : 6) else {
            throw BenchError(description: "delia-speech-bench <engine> <mode> [<wav>] <models folder> <checkout> <output.json> [--manifest <path>] [--reference <txt>] [--hour] [--variant <v3|ultra>]")
        }
        engine = positional[0]; mode = positional[1]
        guard ["transcribe", "load", "placement"].contains(mode) else { throw BenchError(description: "unknown bench mode") }
        variant = options["--variant"]
        guard variant == nil || ["v3", "ultra"].contains(variant!) else { throw BenchError(description: "--variant needs v3 or ultra") }
        reference = options["--reference"]; manifest = options["--manifest"]; energyReady = options["--energy-ready"]
        exportChunks = options["--export-chunks"]; hypotheses = options["--hypotheses"]
        let referenceMode = exportChunks != nil || hypotheses != nil
        guard !(exportChunks != nil && hypotheses != nil),
            !meeting || (mode == "transcribe" && reference == nil && !hour && energyReady == nil),
            !referenceMode || (meeting && engine == "gigaam-reference" && variant == nil),
            engine == (referenceMode ? "gigaam-reference" : "parakeet-coreml"),
            mode == "transcribe" || (!hour && reference == nil)
        else { throw BenchError(description: "incompatible bench options or engine") }
        wav = meeting ? nil : positional[2]
        models = positional[meeting ? 2 : 3]; checkout = positional[meeting ? 3 : 4]; output = positional[meeting ? 4 : 5]
        self.hour = hour
        let paths = Array(positional.dropFirst(2)) + options.filter { $0.key != "--variant" }.map(\.value)
        for path in paths where !path.hasPrefix("/") || path.utf8.contains(0) {
            throw BenchError(description: "every path is absolute: \(path)")
        }
        let outputPaths = [output, energyReady, exportChunks].compactMap { $0 }
        guard Set(outputPaths.map { URL(filePath: $0).standardizedFileURL.resolvingSymlinksInPath() }).count == outputPaths.count else { throw BenchError(description: "output paths must differ") }
    }
}

func checkoutSHA(_ checkout: URL) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/git")
    process.arguments = ["-C", checkout.path, "rev-parse", "HEAD"]
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let sha = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard process.terminationStatus == 0, sha.count == 40, sha.allSatisfy(\.isHexDigit) else {
        throw BenchError(description: "cannot read the tested checkout SHA")
    }
    return sha
}

func runMeetings(_ arguments: BenchArguments, config: SpeechConfig, modelsManifest: ModelManifest) async throws {
    let output = URL(filePath: arguments.output)
    try requireNew(output)
    let set = try MeetingSet.load(URL(filePath: arguments.manifest!))
    let checkout = URL(filePath: arguments.checkout), models = URL(filePath: arguments.models)
    let configURL = checkout.appending(path: "shared/config/speech.json")
    let sha = try checkoutSHA(checkout)
    var result: [String: Any] = ["engine": arguments.engine, "mode": "transcribe", "testedSHA": sha,
        "date": ISO8601DateFormatter().string(from: Date()), "manifest": set.manifest.path,
        "speechConfigSha256": try fileSHA256(configURL)]
    if let jobsPath = arguments.exportChunks {
        let jobsURL = URL(filePath: jobsPath)
        let jobs = try exportChunks(set, config: config, configURL: configURL, checkout: checkout, jobsURL: jobsURL, testedSHA: sha)
        result["jobs"] = jobsURL.path; result["jobsSha256"] = try fileSHA256(jobsURL)
        result["manifestSha256"] = jobs.manifestSha256; result["inputHashes"] = jobs.inputHashes
        result["chunks"] = jobs.items.reduce(0) { $0 + $1.chunks.count }
    } else if let hypotheses = arguments.hypotheses {
        let url = URL(filePath: hypotheses)
        result.merge(try jsonObject(scoreHypotheses(set, hypothesesURL: url, configURL: configURL))) { _, new in new }
        result["hypotheses"] = hypotheses; result["hypothesesSha256"] = try fileSHA256(url)
        let reference = try JSONDecoder().decode(ReferenceHypotheses.self, from: Data(contentsOf: url))
        result["modelSet"] = reference.modelSet; result["referenceTestedSHA"] = reference.testedSHA
        result["wheelVersion"] = reference.wheelVersion
        result["coreWheelVersion"] = reference.coreWheelVersion
        result["informational"] = reference.modelSet == "gigaam-v3-rnnt"
    } else {
        let start = now(), swapBefore = try swapUsed()
        let loaded = try await loadAndWarm(arguments.engine, modelsDir: models, config: config, manifest: modelsManifest)
        var seen: (qos: String, task: String)?
        let scores = try await scoreMeetings(set, engine: loaded.engine, checkPriority: {
            try requireUtility()
            seen = priority()
        })
        guard let seen else { throw BenchError(description: "no meeting audio was read") }
        let duration = scores.decodeSeconds
        result.merge(try jsonObject(scores.scores)) { _, new in new }
        result["parakeetVariant"] = config.parakeetVariant!.version
        result["loadSeconds"] = loaded.loadSeconds; result["readySeconds"] = loaded.readySeconds
        result["decodeSeconds"] = duration; result["decodeCpuSeconds"] = scores.decodeCpuSeconds
        let audio = set.items.reduce(0.0) { $0 + seconds($1.samples) }
        result["audioSeconds"] = audio; result["realTimeFactor"] = audio / duration
        result["priority"] = ["qos": seen.qos, "task": seen.task]
        let memory = try footprint()
        result["wallSeconds"] = now() - start; result["cpuSeconds"] = try cpuSeconds()
        result["footprintSource"] = "phys_footprint"; result["peakFootprintBytes"] = memory.peak; result["footprintBytes"] = memory.now
        result["swapUsedBefore"] = swapBefore; result["swapUsedAfter"] = try swapUsed()
    }
    try writeResult(result, output: output)
}

/// stderr is developer diagnostics. Framework error descriptions may contain private inputs, including when
/// wrapped by SpeechError, so emit only their stable domain and code. Bench errors contain our own diagnostics.
func benchDiagnostic(_ error: any Error) -> String {
    let detail: String
    if let error = error as? BenchError {
        detail = error.description
    } else {
        let error = error as NSError
        detail = "\(error.domain) code=\(error.code)"
    }
    return "delia-speech-bench: \(detail)\n"
}

// A synchronous entry: the work runs in one detached utility task that nothing awaits, so no task can escalate its
// priority, and the process exits from inside it. `dispatchMain()` parks the main thread.
Task.detached(priority: .utility) {
    do {
        try await run()
        exit(0)
    } catch {
        FileHandle.standardError.write(Data(benchDiagnostic(error).utf8))
        exit(1)
    }
}
dispatchMain()
