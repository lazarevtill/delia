// On this Mac's program on this Mac (docs/development/hardware-tests.md, Mac On this Mac): opt-in with DELIA_HW_TESTS=1,
// as it runs the staged llama.cpp server with Gemma 4 E4B on the graphics chip for minutes. It plays and records nothing,
// sends no input and reaches no other host, and runs only while no app uses a microphone, so never in a call.
import CoreAudio
import CryptoKit
import Darwin
import DeliaCore
import Foundation
import Synchronization
import Testing
@testable import DeliaNet

private let checkout = (0..<7).reduce(URL(filePath: #filePath)) { p, _ in p.deletingLastPathComponent() }

/// Why the program must not run now: an app is using a microphone, any of them, as in a call, or macOS does not say; nil
/// when it may. It reads each audio process's input state, as meeting detection does, and opens nothing.
private func microphoneBusy() -> String? {
    let system = AudioObjectID(kAudioObjectSystemObject)
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return "macOS did not list the apps that use audio" }
    var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return "macOS did not list the apps that use audio" }
    for process in processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
        var running: UInt32 = 0, pid: pid_t = -1, valueSize = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioProcessPropertyIsRunningInput
        let status = AudioObjectGetPropertyData(process, &address, 0, nil, &valueSize, &running)
        if status == kAudioHardwareBadObjectError { continue } // it went away meanwhile
        guard status == noErr else { return "macOS did not say whether an app uses a microphone" }
        guard running != 0 else { continue }
        address.mSelector = kAudioProcessPropertyPID; valueSize = UInt32(MemoryLayout<pid_t>.size)
        _ = AudioObjectGetPropertyData(process, &address, 0, nil, &valueSize, &pid)
        return "process \(pid) is using a microphone, as in a call; run it again once the call has ended"
    }
    return nil
}

/// The lifetime peak of `pid`'s memory footprint, as Activity Monitor counts it.
private func peakFootprint(_ pid: pid_t) -> UInt64? {
    var info = rusage_info_v4()
    let read = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return read == 0 ? info.ri_lifetime_max_phys_footprint : nil
}

/// How much `text` repeats itself: the share of its lines, blank ones aside, that are distinct, and the longest run of one
/// line said again and again.
private func repetition(_ text: String) -> (distinctShare: Double, longestRun: Int) {
    let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    var longest = 0, run = 0, last: String?
    for line in lines { run = line == last ? run + 1 : 1; last = line; longest = max(longest, run) }
    return (lines.isEmpty ? 0 : Double(Set(lines).count) / Double(lines.count), longest)
}

private func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

/// The same synthetic words and bounds as tools/model-research.py's long trials.
private struct LongCalls: Decodable {
    let seed: UInt64, gapMs: Int64, reserveChars: Int, attemptsPerTopic: Int, calls: [CallWords]

    static func load() throws -> LongCalls {
        struct Study: Decodable { let longCalls: LongCalls }
        let data = try Data(contentsOf: checkout.appending(path: "shared/config/model-research.json"))
        return try JSONDecoder().decode(Study.self, from: data).longCalls
    }
}

/// One language's synthetic call: its people, the line that opens a topic (`{0}` its name), the topics with their facts,
/// the words a fact is said with, and small talk.
private struct CallWords: Decodable {
    struct Topic: Decodable { let name: String, facts: [String] }
    let language: String, title: String, people: [String], intro: String, topics: [Topic], leads: [String], tails: [String]
    let smallTalk: [String], userSha256: String

    /// About an hour, a line every 6.5 s by four people, as long as fits `maxChars` of transcript: the topics in turn, each
    /// fact said in varied words, small talk between, no line said twice.
    func call(_ study: LongCalls, limit: Int) -> [SummaryLine] {
        let maxChars = limit - study.reserveChars
        var seed = study.seed
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        var lines: [SummaryLine] = [], said = Set<String>(), chars = 0, talk = 0
        func say(_ text: String) {
            guard said.insert(text).inserted else { return }
            let speaker = people[next(people.count)]
            lines.append(SummaryLine(speaker: speaker, startMs: Int64(lines.count) * study.gapMs, text: text))
            chars += speaker.count + text.count + 12 // " (12:34): " and the line's end
        }
        for (index, topic) in topics.enumerated() {
            say(intro.replacingOccurrences(of: "{0}", with: topic.name))
            for _ in 0..<study.attemptsPerTopic {
                if chars >= maxChars * (index + 1) / topics.count { break }
                if next(7) == 0, talk < smallTalk.count { say(smallTalk[talk]); talk += 1; continue }
                say(leads[next(leads.count)] + " " + topic.facts[next(topic.facts.count)] + tails[next(tails.count)])
            }
        }
        return lines
    }
}

// spec: summary R1 R3 R28. Text only. Check all three languages against the local trials without starting a model.
@Test func longCallSamplesFitTheLocalRequest() throws {
    let study = try LongCalls.load()
    let data = try Data(contentsOf: checkout.appending(path: "shared/config/summary.json"))
    let config = try JSONDecoder().decode(SummaryConfig.self, from: data), limit = config.onThisPc.maxRequestChars
    let general = try #require(config.prompt.templates.first { $0.id == "general" }).instructions
    #expect(study.calls.map(\.language) == ["en", "ru", "es"])
    for words in study.calls {
        let lines = words.call(study, limit: limit)
        var note = SummaryNote(title: words.title, people: words.people, myNotes: "", lines: lines)
        note.language = transcriptLanguage(lines, cyrillicShare: config.cyrillicShare).flatMap { config.title.languages[$0] }
        guard case .single(let request) = try summaryPlan(note, instructions: general, prompt: config.prompt,
                                                          maxRequestChars: limit, partShare: config.partShare) else {
            Issue.record("Long call split in \(words.language)"); continue
        }
        #expect(lines.count == ["en": 642, "ru": 601, "es": 606][words.language])
        #expect(Set(lines.map(\.text)).count == lines.count)
        #expect(request.user.unicodeScalars.count == ["en": 57515, "ru": 57570, "es": 57527][words.language])
        #expect(request.user.contains(" (1:00:01): "))
        #expect(request.system.contains(general))
        #expect(request.system.contains("Write in Russian") == (words.language == "ru"))
        let digest = SHA256.hash(data: Data(request.user.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(digest == words.userSha256)
    }
}

private func measuredLocalAnswer(status: Int, body: Data, config: SummaryConfig, row: inout [String: Any]) -> String {
    let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let usage = json?["usage"] as? [String: Any]
    row["promptTokens"] = usage?["input_tokens"]
    row["cachedTokens"] = (usage?["input_tokens_details"] as? [String: Any])?["cached_tokens"]
    row["answerTokens"] = usage?["output_tokens"]
    row["finishReason"] = (json?["incomplete_details"] as? [String: Any])?["reason"] ?? json?["status"]
    // Keep even cut output from this synthetic run for diagnosis. Never treat it as a finished summary.
    let output = json?["output"] as? [[String: Any]] ?? []
    let messages = output.filter { item in
        item["type"] as? String == "message" && item["role"] as? String == "assistant" && item["phase"] as? String != "commentary"
    }
    let text = messages.map { item in
        let blocks = item["content"] as? [[String: Any]] ?? []
        return blocks.compactMap { $0["type"] as? String == "output_text" ? $0["text"] as? String : nil }.joined()
    }.joined(separator: "\n")
    switch engineAnswer(status: status, body: body, engine: config.onThisPc.protocol, key: nil, detailChars: config.detailChars) {
    case .success(let text): row["summary"] = text
    case .failure(let refusal): row["failure"] = refusal.failure.rawValue
    }
    return text
}

private func accepted(_ row: [String: Any]) -> Bool {
    row["summary"] is String && row["finishReason"] as? String == "completed"
}

// spec: summary R6 R28. This report check uses synthetic output without starting a server or inspecting devices.
@Test func onlyCompleteLocalAnswersPassTheHardwareReport() throws {
    let data = try Data(contentsOf: checkout.appending(path: "shared/config/summary.json"))
    let config = try JSONDecoder().decode(SummaryConfig.self, from: data)
    for state in ["completed", "incomplete"] {
        var reply: [String: Any] = [
            "status": state,
            "usage": ["input_tokens": 51, "input_tokens_details": ["cached_tokens": 7], "output_tokens": 2] as [String: Any],
            "output": [["type": "message", "role": "assistant", "status": state, "content": [["type": "output_text", "text": "Answer."]]]],
        ]
        if state == "incomplete" { reply["incomplete_details"] = ["reason": "max_output_tokens"] }
        var row: [String: Any] = [:]
        let body = try JSONSerialization.data(withJSONObject: reply)
        #expect(measuredLocalAnswer(status: 200, body: body, config: config, row: &row) == "Answer.")
        #expect(accepted(row) == (state == "completed"))
        #expect(row["promptTokens"] as? Int == 51 && row["answerTokens"] as? Int == 2)
        #expect(row["cachedTokens"] as? Int == 7)
        if state == "incomplete" {
            #expect(row["failure"] as? String == "cut" && row["summary"] == nil)
            #expect(row["finishReason"] as? String == "max_output_tokens")
        }
    }
}

// spec: summary R28: the staged program on this Mac's chip summarizes an hour-long English call and an hour-long Russian one,
// each in one request: the start's seconds, cold then warm, the counts of input, cached and output tokens, the
// child's peak footprint and whether the start fell back to the processor; then how long a call's end takes while it
// writes; all written as JSON to DELIA_HW_OUT. A microphone in use, before or during a request, ends the program as a call does.
@Test(.enabled(if: ProcessInfo.processInfo.environment["DELIA_HW_TESTS"] == "1", "runs llama.cpp's server with Gemma; DELIA_HW_TESTS=1"),
      .timeLimit(.minutes(90)))
func anHourLongCallOnThisMacsProgram() async throws {
    let environment = ProcessInfo.processInfo.environment
    let model = URL(filePath: try #require(environment["DELIA_GEMMA_PATH"], "DELIA_GEMMA_PATH names the Gemma 4 E4B file"))
    let out = URL(filePath: try #require(environment["DELIA_HW_OUT"], "DELIA_HW_OUT names the JSON file to write"))
    try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
    let program = checkout.appending(path: "apps/mac/Vendor/llama/llama-server")
    try #require(FileManager.default.isExecutableFile(atPath: program.path), "apps/mac/scripts/fetch-llama-server.py stages the program")
    struct Shipped: Decodable {
        struct Download: Decodable { let minMemoryBytes: UInt64 }
        let version: String, run: LocalProgramRun, download: Download
    }
    struct Net: Decodable { let connectTimeoutSeconds: Double, userAgent: String }
    struct Row: Decodable { let name: String, size: Int }
    func read<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: checkout.appending(path: "shared/config/" + name)))
    }
    let shipped = try read(Shipped.self, "llama-server-mac.json"), config = try read(SummaryConfig.self, "summary.json")
    let onThisPc = config.onThisPc, net = try read(Net.self, "net.json")
    let scripts = try #require(try read(LlamaScripts.self, "llama-server.json").ranges)
    let gemma = try #require(try read([Row].self, "models.json").first { $0.name.hasPrefix("gemma-4-e4b-it/") })
    let size = try #require(try FileManager.default.attributesOfItem(atPath: model.path)[.size] as? Int)
    try #require(size == gemma.size, "DELIA_GEMMA_PATH is the pinned file of \(gemma.size) bytes")
    let general = try #require(config.prompt.templates.first { $0.id == "general" }).instructions
    let limits = EngineLimits(connectSeconds: net.connectTimeoutSeconds, requestSeconds: onThisPc.requestSeconds, maxAnswerBytes: config.maxAnswerBytes)
    let local = LocalProgram(program: program, model: model, run: shipped.run)
    await local.endOrphans() // a run of this test that was interrupted left its program
    func refused(_ why: String) { print("local-program refused: \(why)"); Issue.record("refused: \(why)") }
    /// `request` to the program, with its port and key, ended as a call ends it should a microphone come into use meanwhile.
    func watched<T: Sendable>(_ request: @escaping @Sendable (Int, String) async throws -> T) async throws -> T {
        let watcher = Task {
            while (try? await Task.sleep(for: .seconds(2))) != nil {
                if let busy = microphoneBusy() { refused(busy); await local.callStarts(); return }
            }
        }
        defer { watcher.cancel() }
        return try await local.send(request)
    }
    let study = try LongCalls.load()
    let english = try #require(study.calls.first { $0.language == "en" })
    let russian = try #require(study.calls.first { $0.language == "ru" })
    func requests(_ words: CallWords) throws -> (SummaryNote, EngineRequest)? {
        var note = SummaryNote(title: words.title, people: words.people, myNotes: "", lines: words.call(study, limit: onThisPc.maxRequestChars))
        note.language = transcriptLanguage(note.lines, cyrillicShare: config.cyrillicShare).flatMap { config.title.languages[$0] }
        guard case .single(let request) = try summaryPlan(note, instructions: general, prompt: config.prompt, maxRequestChars: onThisPc.maxRequestChars,
                                                         partShare: config.partShare) else { return nil }
        return (note, request)
    }
    var runs: [[String: Any]] = []
    for (index, (language, words)) in [("en", english), ("ru", russian)].enumerated() {
        if let busy = microphoneBusy() { refused(busy); break }
        guard let (note, request) = try requests(words) else {
            Issue.record("the \(language) call does not fit one request")
            continue
        }
        let asked = ContinuousClock.now
        let measured: (Duration, Result<(status: Int, body: Data), EngineSendError>, UInt64?)
        do {
            measured = try await watched { port, key in
                let started = ContinuousClock.now - asked
                guard let wire = localWireRequest(request, port: port, key: key, config: config, scripts: scripts),
                      let url = URL(string: wire.url) else { throw URLError(.badURL) }
                let answer = await postEngine(url, headers: wire.headers, body: wire.body, userAgent: net.userAgent, limits: limits, direct: true)
                let pid = await local.pid
                return (started, answer, pid.flatMap(peakFootprint))
            }
        } catch {
            print("local-program \(language): no answer: \(error)")
            runs.append(["language": language, "failure": "\(error)"])
            if error as? LocalProgramError == .call { break }
            continue
        }
        let (started, answer, peak) = measured
        var row: [String: Any] = ["language": language, "lines": note.lines.count, "userChars": request.user.unicodeScalars.count,
                                  "start": index == 0 ? "cold" : "warm", "startSeconds": seconds(started),
                                  "totalSeconds": seconds(ContinuousClock.now - asked), "peakFootprintBytes": peak.map { Int($0) } ?? -1]
        switch answer {
        case .failure(let failure): row["failure"] = failure.rawValue
        case .success(let (status, body)):
            let text = measuredLocalAnswer(status: status, body: body, config: config, row: &row)
            if !text.isEmpty {
                let file = URL(filePath: out.deletingPathExtension().path + ".\(language).txt")
                try text.write(to: file, atomically: true, encoding: .utf8)
                let (distinct, run) = repetition(text)
                row["answerFile"] = file.path; row["distinctLineShare"] = distinct; row["longestRepeatRun"] = run
            }
        }
        print("local-program \(language): \(row)")
        runs.append(row)
        await local.stop(final: false) // the next start is warm: the file is in macOS's cache and Metal's shaders are compiled
    }
    // A call that starts while it writes: how long from the call to the program's exit, SIGKILL at once.
    var callEnd: [String: Any] = [:]
    if runs.count == 2, microphoneBusy() == nil, let (_, request) = try requests(english) {
        let sent = Mutex(false)
        let cut = Task {
            try await watched { port, key in
                guard let wire = localWireRequest(request, port: port, key: key, config: config, scripts: scripts),
                      let url = URL(string: wire.url) else { throw URLError(.badURL) }
                sent.withLock { $0 = true }
                _ = await postEngine(url, headers: wire.headers, body: wire.body, userAgent: net.userAgent, limits: limits, direct: true)
            }
        }
        // Up to both starts' time for the request to be sent.
        for _ in 0..<Int(shipped.run.startSeconds * 10) where !sent.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(200)) }
        if sent.withLock({ $0 }) {
            try await Task.sleep(for: .seconds(10)) // well into the prompt
            let called = ContinuousClock.now
            await local.callStarts()
            callEnd["seconds"] = seconds(ContinuousClock.now - called)
        }
        callEnd["request"] = await { do { try await cut.value; return "answered" } catch { return "\(error)" } }()
        await local.callEnded()
        print("local-program call's end: \(callEnd)")
        #expect((callEnd["seconds"] as? Double).map { $0 < 1 } == true, "a call ends the program at once: \(callEnd)")
    }
    await local.stop()
    let memory = ProcessInfo.processInfo.physicalMemory, processor = await local.processorOnly
    #expect(await local.pid == nil, "the program ended")
    let result: [String: Any] = [
        "llama": shipped.version, "modelBytes": size, "memoryBytes": memory,
        "meetsMemoryFloor": meetsMemoryFloor(installed: memory, floor: shipped.download.minMemoryBytes),
        "performanceCores": performanceCores() ?? -1,
        "threads": programThreads(performanceCores: performanceCores(), processors: ProcessInfo.processInfo.activeProcessorCount),
        "processorFallback": processor, "runs": runs, "callEnd": callEnd,
    ]
    try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: out)
    print("local-program wrote \(out.path): processorFallback \(processor)")
    // R6: length is a refusal. Keep the timing and partial text above for diagnosis, but
    // require a complete summary for each language before accepting this configuration.
    #expect(runs.count == 2 && runs.allSatisfy(accepted))
}
