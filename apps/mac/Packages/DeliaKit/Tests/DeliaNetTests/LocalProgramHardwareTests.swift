// On this Mac's program on this Mac (docs/development/hardware-tests.md, Mac On this Mac): opt-in with DELIA_HW_TESTS=1,
// as it runs the staged llama.cpp server with Gemma 4 E4B on the graphics chip for minutes. It plays and records nothing,
// sends no input and reaches no other host, and runs only while no app uses a microphone, so never in a call.
import CoreAudio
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

/// One language's synthetic call: its people, the line that opens a topic (`{0}` its name), the topics with their facts,
/// the words a fact is said with, and small talk.
private struct CallWords {
    let title: String, people: [String], intro: String, topics: [(name: String, facts: [String])], leads: [String], tails: [String]
    let smallTalk: [String]

    /// About an hour, a line every 6.5 s by four people, as long as fits `maxChars` of transcript: the topics in turn, each
    /// fact said in varied words, small talk between, no line said twice.
    func call(maxChars: Int) -> [SummaryLine] {
        var seed: UInt64 = 2026
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        var lines: [SummaryLine] = [], said = Set<String>(), chars = 0, talk = 0
        func say(_ text: String) {
            guard said.insert(text).inserted else { return }
            let speaker = people[next(people.count)]
            lines.append(SummaryLine(speaker: speaker, startMs: Int64(lines.count) * 6500, text: text))
            chars += speaker.count + text.count + 12 // " (12:34): " and the line's end
        }
        for (index, topic) in topics.enumerated() {
            say(intro.replacingOccurrences(of: "{0}", with: topic.name))
            for _ in 0..<10_000 where chars < maxChars * (index + 1) / topics.count {
                if next(7) == 0, talk < smallTalk.count { say(smallTalk[talk]); talk += 1; continue }
                say(leads[next(leads.count)] + " " + topic.facts[next(topic.facts.count)] + tails[next(tails.count)])
            }
        }
        return lines
    }
}

private let english = CallWords(
    title: "Product sync", people: ["Anna", "Sam", "Priya", "Leo"], intro: "Okay, next up is {0}.",
    topics: [
        ("the spring launch", ["the launch moves to April 14 because the app review took nine days", "the press kit is about 80 percent done",
                               "Marta wants the demo video by April 2", "we still need two beta testers from the Lisbon office",
                               "the launch email goes to 42,000 subscribers", "legal signed off on the terms on Tuesday"]),
        ("pricing", ["the team plan stays at 12 euros a seat", "annual billing gets a 15 percent discount",
                     "three customers asked for a nonprofit price", "the free tier keeps five projects",
                     "the old Pro plan is retired on June 30", "churn went from 4.1 to 3.6 percent after the last change"]),
        ("the onboarding flow", ["only 38 percent finish the second step of onboarding", "the import from spreadsheets confuses people",
                                 "Leo's prototype cuts onboarding from seven screens to four", "the welcome video is watched by 11 percent",
                                 "support gets about 30 tickets a week about invitations", "the checklist test starts next Monday"]),
        ("hiring", ["the data engineer role has 64 applicants", "the final interview for the designer is on Wednesday",
                    "the budget allows one more backend hire this year", "Sam runs the take-home review",
                    "the offer for the support lead was accepted", "the job post for the mobile role goes live Friday"]),
        ("the mobile crash", ["the crash hits Android 15 on Samsung phones", "it affects about 2 percent of daily users",
                              "the fix is in review and ships in build 4.8.2", "the crash comes from the photo picker",
                              "the store rating dropped from 4.6 to 4.3", "we reply to every one-star review this week"]),
        ("the budget", ["next quarter's budget is 420,000 euros", "cloud costs grew 22 percent with the new region",
                        "the analytics tool contract renews in August", "we cut the second monitoring service",
                        "the CFO wants a forecast by the 15th", "a reserve of 30,000 is kept for the launch"]),
    ],
    leads: ["So", "Okay, so", "Just to confirm,", "From what I saw,", "Um, I think", "Yeah, and", "Right,", "Honestly,",
            "If I remember correctly,", "Quick update:"],
    tails: [".", ", right?", ", so let's keep an eye on it.", ", which is good news.", ", which worries me a bit.", ". I'll write it down.",
            ". Any objections?", ". Let's revisit it next week."],
    smallTalk: ["Sorry, can you hear me? My connection keeps dropping.", "Hang on, my dog is barking at the mail carrier.",
                "I'm on my phone today, so I might be slow on the chat.", "Can someone share the screen? I lost the doc.",
                "Sorry, I was on mute.", "Is it just me or is the video lagging?", "Okay, I'm back, what did I miss?"])

private let russian = CallWords(
    title: "Планёрка продукта", people: ["Анна", "Сергей", "Ольга", "Дмитрий"], intro: "Хорошо, следующая тема — {0}.",
    topics: [
        ("весенний запуск", ["запуск переносится на 14 апреля, потому что проверка в App Store заняла девять дней",
                             "пресс-кит готов примерно на 80 процентов", "Марта ждёт демо-ролик ко 2 апреля",
                             "нам всё ещё нужны два бета-тестера из лиссабонского офиса", "письмо о запуске уйдёт 42 тысячам подписчиков",
                             "юристы согласовали условия во вторник"]),
        ("цены", ["командный тариф остаётся по 12 евро за место", "годовая оплата даёт скидку 15 процентов",
                  "три клиента просили цену для некоммерческих организаций", "бесплатный тариф сохраняет пять проектов",
                  "старый тариф Pro закрываем 30 июня", "отток снизился с 4,1 до 3,6 процента после прошлого изменения"]),
        ("онбординг", ["только 38 процентов проходят второй шаг онбординга", "импорт из таблиц сбивает людей с толку",
                       "прототип Дмитрия сокращает онбординг с семи экранов до четырёх", "приветственное видео смотрят 11 процентов",
                       "поддержка получает около 30 обращений в неделю про приглашения", "тест чек-листа начинается в следующий понедельник"]),
        ("найм", ["на вакансию дата-инженера 64 отклика", "финальное собеседование с дизайнером в среду",
                  "бюджет позволяет взять ещё одного бэкенд-разработчика в этом году", "Сергей проверяет тестовые задания",
                  "оффер руководителю поддержки приняли", "вакансия мобильного разработчика выходит в пятницу"]),
        ("сбой в мобильном приложении", ["приложение падает на Android 15 на телефонах Samsung", "это затрагивает около 2 процентов пользователей в день",
                                         "исправление на ревью и выйдет в сборке 4.8.2", "причина в выборе фотографий",
                                         "рейтинг в магазине упал с 4,6 до 4,3", "на этой неделе отвечаем на каждый отзыв с одной звездой"]),
        ("бюджет", ["бюджет на следующий квартал 420 тысяч евро", "расходы на облако выросли на 22 процента из-за нового региона",
                    "договор с сервисом аналитики продлевается в августе", "отказываемся от второго сервиса мониторинга",
                    "финансовый директор ждёт прогноз к 15-му числу", "оставляем резерв 30 тысяч евро на запуск"]),
    ],
    leads: ["Итак,", "Хорошо, значит,", "Просто уточню:", "Насколько я видел,", "Мне кажется,", "Да, и", "Так,", "Честно говоря,",
            "Если я правильно помню,", "Коротко:"],
    tails: [".", ", верно?", ", так что давайте следить.", ", и это хорошая новость.", ", и меня это немного беспокоит.", ". Я запишу.",
            ". Есть возражения?", ". Вернёмся к этому на следующей неделе."],
    smallTalk: ["Извините, меня слышно? Связь всё время пропадает.", "Секунду, собака лает на курьера.",
                "Я сегодня с телефона, так что в чате могу отвечать медленно.", "Кто-нибудь может показать экран? Я потеряла документ.",
                "Простите, у меня был выключен микрофон.", "Это только у меня видео тормозит?", "Всё, я вернулся, что я пропустил?"])

// spec: summary R28: the staged program on this Mac's chip summarizes an hour-long English call and an hour-long Russian one,
// each in one request: the start's seconds, cold then warm, the tokens per second of the prompt and of the answer, the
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
    func requests(_ words: CallWords) throws -> (SummaryNote, EngineRequest)? {
        var note = SummaryNote(title: words.title, people: words.people, myNotes: "", lines: words.call(maxChars: onThisPc.maxRequestChars - 2000))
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
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], timings = json?["timings"] as? [String: Any]
            let choice = (json?["choices"] as? [Any])?.first as? [String: Any]
            row["finishReason"] = choice?["finish_reason"]; row["stopType"] = json?["stop_type"]; row["truncated"] = json?["truncated"]
            // The whole answer, cut or not, beside the JSON, so a reader can see whether it loops or rambles.
            if let text = (choice?["message"] as? [String: Any])?["content"] as? String {
                let file = URL(filePath: out.deletingPathExtension().path + ".\(language).txt")
                try text.write(to: file, atomically: true, encoding: .utf8)
                let (distinct, run) = repetition(text)
                row["answerFile"] = file.path; row["distinctLineShare"] = distinct; row["longestRepeatRun"] = run
            }
            row["promptTokens"] = timings?["prompt_n"]; row["promptTokensPerSecond"] = timings?["prompt_per_second"]
            row["answerTokens"] = timings?["predicted_n"]; row["answerTokensPerSecond"] = timings?["predicted_per_second"]
            switch engineAnswer(status: status, body: body, engine: .openai, key: nil, detailChars: config.detailChars) {
            case .success(let text): row["summary"] = text
            case .failure(let refusal): row["failure"] = refusal.failure.rawValue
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
    #expect(runs.count == 2 && runs.allSatisfy {
        $0["summary"] is String && $0["finishReason"] as? String == "stop"
    })
}
