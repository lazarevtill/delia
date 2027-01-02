// On this Mac (docs/specs/summary.md R12, R24 to R30's Mac lines; ask.md R3, R5, R6; recording.md R45): the engine `delia`,
// listed by memory, its file's download over a held stand-in that downloads nothing, its program's request over a stand-in that
// serves on no port, and the waits a call and the download make. No socket opens and no program starts.
import DeliaCore
import DeliaNet
import DeliaNotes
import DeliaStore
import Foundation
import Synchronization
import Testing

/// On this Mac over a held stand-in, chosen while `chosen` says so, a call on while `callOn` says so.
@MainActor private func local(_ held: HeldOnThisMac, listed: Bool = true, chosen: Shared<Bool> = Shared(true), callOn: Shared<Bool> = Shared(false)) -> OnThisMac {
    let local = OnThisMac(listed: listed, size: 5_000_000_000, reserve: 2_000_000_000, operations: held.operations(size: 5_000_000_000),
                          callOn: { callOn.value })
    local.chosen = { chosen.value }
    return local
}
/// A runtime whose Mac lists On this Mac, chosen.
@MainActor private func chosenRuntime(_ dir: DataDir, local: (any TextModel)? = nil) async throws -> AppRuntime {
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, local: local)
    runtime.onThisMac.listed = true
    #expect(await runtime.engines.choose(SummaryEngines.delia))
    return runtime
}

// MARK: R12, R29: the engine

// spec: summary R12 R29: On this Mac is listed first only on a Mac that lists it, needs no address, AI or key, and `delia` on a
// Mac that does not list it reads as Apple's model
@MainActor @Test(.timeLimit(.minutes(1))) func onThisMacIsListedFirstOnlyOnAMacThatListsIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), engines = runtime.engines
    #expect(engines.list.first?.id == SummaryEngines.apple && !engines.list.contains { $0.id == SummaryEngines.delia })
    #expect(await !engines.choose(SummaryEngines.delia), "not offered below the floor")
    try await runtime.appSettings.update { $0.summaryEngine = SummaryEngines.delia }
    #expect(engines.chosen.id == SummaryEngines.apple, "a hand-written delia reads as Apple's model")
    guard case .success(.onDevice(let apple)) = engines.snapshot(), apple.engine == SummaryEngines.apple else { Issue.record("not Apple's model"); return }
    runtime.onThisMac.listed = true
    #expect(engines.list.map(\.id).prefix(2) == [SummaryEngines.delia, SummaryEngines.apple])
    let shown = engines.chosen
    #expect(shown.id == SummaryEngines.delia && shown.onDevice && shown.base.isEmpty && shown.model.isEmpty && !shown.needsKey && shown.host == nil)
    guard case .success(.onDevice(let model)) = engines.snapshot(), model.engine == SummaryEngines.delia else { Issue.record("not On this Mac"); return }
    #expect(model.maxRequestChars == 60_000 && model.languages == nil)
    #expect(engines.auto(shown), "R25: it writes by itself with no choice made, as Apple's model does")
    #expect(engineName(SummaryEngines.delia) == S.summaryEngineDeliaMac())
}

// spec: summary R12 R25: with nothing chosen, a Mac that lists On this Mac writes with it by itself and any other Mac with Apple's
// model; choosing Apple Intelligence is saved, so it stays chosen; an id no config names is still Apple's model
@MainActor @Test(.timeLimit(.minutes(1))) func nothingChosenIsOnThisMacWhereItIsListedAndAChoiceOfAppleStays() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), engines = runtime.engines
    #expect(engines.chosen.id == SummaryEngines.apple, "a Mac without the memory keeps Apple's model")
    runtime.onThisMac.listed = true
    #expect(engines.chosen.id == SummaryEngines.delia && engines.auto(engines.chosen) && runtime.appSettings.value.summaryEngine == nil)
    guard case .success(.onDevice(let model)) = engines.snapshot(), model.engine == SummaryEngines.delia else { Issue.record("not On this Mac"); return }
    #expect(await engines.choose(SummaryEngines.apple))
    #expect(engines.chosen.id == SummaryEngines.apple && runtime.appSettings.value.summaryEngine == SummaryEngines.apple)
    let again = try AppRuntime(dir: dir, reconcileModels: false)
    again.onThisMac.listed = true
    #expect(again.engines.chosen.id == SummaryEngines.apple, "kept at the next launch")
    try await again.appSettings.update { $0.summaryEngine = "mistral" }
    #expect(again.engines.chosen.id == SummaryEngines.apple)
}

// spec: summary R12 R25 R30: a settings file from before On this Mac was the default whose user had chosen Apple Intelligence, removed On
// this Mac's file or turned Apple's switch off keeps Apple's model, and nothing downloads against that choice
@MainActor @Test(.timeLimit(.minutes(1))) func anEarlierChoiceOfAppleOrRemoveKeepsAppleAndDownloadsNothing() async throws {
    for (auto, on) in [(#"{"apple": {"host": null, "on": true}}"#, true), // chosen
                       (#"{"apple": {"host": null, "on": true}, "delia": {"host": null, "on": true}}"#, true), // On this Mac, then Remove
                       (#"{"apple": {"host": null, "on": false}}"#, false)] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        try Data(#"{"version": 1, "launchAtLoginRegistered": false, "mcpServer": true, "summaryEngine": null, "summaryAuto": \#(auto)}"#.utf8)
            .write(to: dir.root.appending(path: "settings.json"))
        let runtime = try AppRuntime(dir: dir, reconcileModels: false), engines = runtime.engines
        runtime.onThisMac.listed = true
        await runtime.onThisMac.load()
        #expect(engines.chosen.id == SummaryEngines.apple && engines.auto(engines.chosen) == on, "\(auto)")
        #expect(runtime.heldOnThisMac.steps.isEmpty && !runtime.onThisMac.asked, "\(auto)")
    }
}

// MARK: R28, R29: the request

/// One request On this Mac's model sent: where, its headers and its body.
private final class Sent: Sendable {
    let requests = Mutex<[(url: URL, headers: [String: String], body: Data)]>([])
    let answer: Data
    init(_ answer: [String: Any]) { self.answer = try! JSONSerialization.data(withJSONObject: answer) }
    var send: EngineSend {
        { url, headers, body, _, direct in
            #expect(direct, "to 127.0.0.1 directly, around any proxy")
            self.requests.withLock { $0.append((url, headers, body)) }
            return .success((200, self.answer))
        }
    }
}
private func llama(_ sent: Sent, serve: LlamaTextModel.Serve? = nil) throws -> LlamaTextModel {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let config = try JSONDecoder().decode(SummaryConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary.json")))
    let scripts = try #require(try JSONDecoder().decode(LlamaScripts.self, from: Data(contentsOf: root.appending(path: "shared/config/llama-server.json"))).ranges)
    return LlamaTextModel(feed: ModelStates(.ready), config: config, scripts: scripts,
                          limits: EngineLimits(connectSeconds: 5, requestSeconds: config.onThisPc.requestSeconds, maxAnswerBytes: config.maxAnswerBytes),
                          serve: serve ?? { try await $0(4321, "start-key") }, send: sent.send)
}
private func answer(_ text: String, status: String = "completed") -> [String: Any] {
    ["status": status, "output": [["type": "message", "role": "assistant", "status": status,
                                   "content": [["type": "output_text", "text": text]]]]]
}

// spec: summary R5 R28 R29: a request is R5's wire to the start's port on 127.0.0.1 with the start's key as its bearer key and
// llama.cpp's grammar, which keeps out the letters of a script the request never used
@Test func aRequestIsR5sWireWithTheStartsKeyAndTheGrammar() async throws {
    let sent = Sent(answer("Итоги.")), model = try llama(sent)
    #expect(await model.answer(system: "Write notes.", user: "Обсудили релиз.") == .success("Итоги."))
    let request = try #require(sent.requests.withLock { $0.first })
    #expect(request.url.absoluteString == "http://127.0.0.1:4321/v1/responses")
    #expect(request.headers["authorization"] == "Bearer start-key")
    let body = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
    let grammar = try #require((body["extra_params"] as? [String: String])?["grammar"])
    #expect(grammar.hasPrefix("root ::= [^") && grammar.contains("AC00") && !grammar.contains("0400"), "Hangul out, Cyrillic in")
    #expect(body["input"] as? String == "Обсудили релиз.")
    #expect(body["instructions"] as? String == "Write notes.")
    #expect(body["store"] as? Bool == false)
}

// spec: summary R14 R28: an answer that ends by its length is cut, as on Windows, and keeps no summary; a program's failures are
// the problems they pause or wait for
@Test func aCutAnswerIsCutAndTheProgramsFailuresAreTheirOwn() async throws {
    #expect(try await llama(Sent(answer("Half of it", status: "incomplete"))).answer(system: "S", user: "U") == .failure(.cut))
    #expect(try await llama(Sent(["error": ["message": "boom"]])).answer(system: "S", user: "U") == .failure(.failed))
    let cases: [(LocalProgramError, TextModelFailure)] = [(.call, .call), (.file, .downloading), (.program, .program), (.start, .start), (.stopped, .failed)]
    for (error, failure) in cases {
        let model = try llama(Sent(answer("x")), serve: { _ in throw error })
        #expect(await model.answer(system: "S", user: "U") == .failure(failure), "\(error)")
    }
    #expect(SummaryProblem.model(.program).words("x").text == S.summaryErrorLocalProgramMac())
    #expect(SummaryProblem.model(.start).words("x").text == S.summaryErrorLocalStartMac())
    // Delia writes, and this Mac is the place: never On this Mac as who writes, by the engine's id.
    let delia = SummaryEngines.delia
    #expect(SummaryProblem.model(.cut).words(delia).text == S.summaryErrorLocalCutMac())
    #expect(SummaryProblem.engine(.cut, detail: nil).words(delia).text == S.summaryErrorLocalCutMac())
    #expect(SummaryProblem.model(.empty).words(delia).text == S.summaryErrorLocalEmptyMac())
    #expect(SummaryProblem.model(.refused).words(delia).text == S.summaryErrorLocalRefusedMac())
    #expect(SummaryProblem.model(.failed).words(delia).text == S.summaryErrorLocalFailedMac())
    #expect(SummaryProblem.model(.downloading).words(delia).text == S.summaryErrorLocalFileMac())
    #expect(SummaryProblem.model(.failed).words(SummaryEngines.apple).text == S.summaryAppleFailed())
    #expect(SummaryProblem.model(.cut).words(SummaryEngines.apple).text == S.summaryErrorCutMac(S.summaryEngineApple()))
    #expect(problemCard(.model(.cut), engine: delia).text == S.summaryErrorLocalCutMac() && problemCard(.model(.cut), engine: delia).button == nil)
}

// MARK: R30: the download

// spec: summary R30: the download runs only while On this Mac is the engine chosen and a click asked for it, and choosing another
// stops it, keeping its bytes; the connection's monitor runs only while it wants to run
@MainActor @Test(.timeLimit(.minutes(1))) func theDownloadRunsOnlyWhileOnThisMacIsChosen() async throws {
    let held = HeldOnThisMac(), chosen = Shared(false), local = local(held, chosen: chosen)
    local.download()
    #expect(held.steps.isEmpty && local.line == .idle, "another engine is chosen")
    chosen.value = true
    local.chose(SummaryEngines.delia)
    try await waitUntil { held.downloading }
    #expect(held.steps == ["watch", "download"] && local.line == .running(done: 2_000_000_000, total: 5_000_000_000))
    #expect(local.state == .downloading)
    chosen.value = false
    local.chose(SummaryEngines.apple)
    try await waitUntil { held.steps.count == 4 }
    #expect(held.steps == ["watch", "download", "unwatch", "cancel"] && local.line == .idle, "stopped, nothing deleted")
}

// spec: summary R30: an expensive, constrained or missing connection waits, a change starts the download again, and Download
// anyway ignores the cost until the download ends
@MainActor @Test(.timeLimit(.minutes(1))) func aCostlyConnectionWaitsAndDownloadAnywayIgnoresIt() async throws {
    let held = HeldOnThisMac(), local = local(held)
    held.allow(false)
    local.chose(SummaryEngines.delia)
    try await waitUntil { local.line == .metered }
    #expect(held.steps == ["watch"] && local.connection == false)
    held.allow(true)
    try await waitUntil { held.downloading }
    held.allow(false)
    try await waitUntil { held.steps.last == "cancel" }
    #expect(local.line == .metered)
    local.download(anyway: true)
    try await waitUntil { held.downloading }
    held.allow(false)
    #expect(held.steps.filter { $0 == "cancel" }.count == 1 && local.anyway, "no cost stops it")
    held.land()
    try await waitUntil { local.inPlace }
    #expect(!local.anyway && local.line == .ready && local.state == .ready && held.steps.last == "unwatch")
}

// spec: summary R30 recording R45: a call stops the download, keeping its bytes, and ends the program at once; its end, once no
// other call holds it, lets the program start and the download go on
@MainActor @Test(.timeLimit(.minutes(1))) func aCallStopsTheDownloadAndTheProgramAndItsEndStartsThemAgain() async throws {
    let held = HeldOnThisMac(), callOn = Shared(false), local = local(held, callOn: callOn)
    local.chose(SummaryEngines.delia)
    try await waitUntil { held.downloading }
    callOn.value = true
    local.callStarts()
    try await waitUntil { held.steps.contains("call-starts") && held.steps.contains("cancel") }
    #expect(Set(held.steps.dropFirst(2)) == ["unwatch", "cancel", "call-starts"] && local.line == .call && local.state == .call)
    local.callEnded()
    #expect(local.call, "the recording ended while detection still holds the call")
    callOn.value = false
    local.callEnded()
    try await waitUntil { held.downloading }
    #expect(held.steps.suffix(3) == ["call-ended", "watch", "download"] && local.state == .downloading)
}

// spec: summary R30: too little free space for the bytes still missing and the reserve refuses the download and says so, until a
// click on Download; nothing happens while the file is in place; a failure asks for a click again
@MainActor @Test(.timeLimit(.minutes(1))) func spaceIsRefusedAndAFileInPlaceAsksForNothing() async throws {
    let held = HeldOnThisMac(), local = local(held)
    held.missing = 3_000_000_000; held.free = 4_000_000_000
    local.chose(SummaryEngines.delia)
    try await waitUntil { local.line == .space(need: 5_000_000_000, free: 4_000_000_000) }
    #expect(!held.steps.contains("download") && !local.asked)
    held.free = nil
    local.download()
    try await waitUntil { local.line == .space(need: 5_000_000_000, free: nil) }
    #expect(onThisMacSentence(local) == S.summaryLocalSpaceUnknownMac(SetupController.gigabytesText(5_000_000_000)), "never a number macOS did not give")
    held.free = 6_000_000_000
    local.download()
    try await waitUntil { held.downloading }
    held.fail(.checksum)
    try await waitUntil { local.line == .failed && !local.asked }
    #expect(!local.inPlace && onThisMacSentence(local) == S.summaryLocalFailedMac())

    let inPlace = HeldOnThisMac(), ready = OnThisMac(listed: true, size: 5, reserve: 0, operations: inPlace.operations(size: 5), callOn: { false })
    inPlace.inPlace = true; ready.chosen = { true }
    await ready.load()
    ready.chose(SummaryEngines.delia)
    #expect(ready.state == .ready && ready.line == .ready && inPlace.steps.isEmpty)
}

// spec: summary R30: a stop that comes while the download stopped before it still unwinds is that next download's stop too, so
// three changes of the connection in one turn start nothing
@MainActor @Test(.timeLimit(.minutes(1))) func aStopWhileTheLastDownloadUnwindsStartsNothing() async throws {
    let held = HeldOnThisMac(), local = local(held)
    local.chose(SummaryEngines.delia)
    try await waitUntil { held.downloading }
    held.allow(false); held.allow(true); held.allow(false)
    try await waitUntil { held.steps.filter { $0 == "cancel" }.count == 2 && !held.downloading }
    try await Task.sleep(for: .milliseconds(200)) // the queued start's turn
    #expect(held.steps.filter { $0 == "download" }.count == 1 && !held.downloading && local.line == .metered)
}

// spec: summary R30: a download stopped by a connection change and started again at the next waits for that stop's cancel, so a
// cancel that arrives late never cancels the download that replaced it
@MainActor @Test(.timeLimit(.minutes(1))) func aLateCancelNeverStopsTheDownloadThatReplacedIt() async throws {
    let held = HeldOnThisMac(), local = local(held)
    local.chose(SummaryEngines.delia)
    try await waitUntil { held.downloading }
    held.holdCancel = true
    held.fail(.download); held.allow(false); held.allow(true) // the transfer ends as the connection blinks
    try await Task.sleep(for: .milliseconds(100))
    held.releaseCancel()
    try await waitUntil { held.steps.filter { $0 == "download" }.count == 2 && held.downloading }
    try await Task.sleep(for: .milliseconds(100))
    #expect(held.downloading && local.line == .running(done: 2_000_000_000, total: 5_000_000_000), "the late cancel stopped the old one only")
}

// spec: summary R28 R30 recording R45: a call that starts while Remove waits for the program's graceful stop ends the program at
// once, not after that stop's grace
@MainActor @Test(.timeLimit(.minutes(1))) func aCallDuringRemoveEndsTheProgramAtOnce() async throws {
    let held = HeldOnThisMac(), local = local(held)
    held.inPlace = true; await local.load()
    held.holdStop = true
    let removing = Task { await local.remove() }
    try await waitUntil { held.steps.contains("stop") }
    local.callStarts()
    try await waitUntil { held.steps.contains("call-starts") }
    #expect(!held.steps.contains("remove"), "while the graceful stop still waits")
    held.releaseStop()
    await removing.value
}

// spec: summary R30: a transfer the connection cut keeps the click and the monitor, says so, and goes on from its `.part` at the
// connection's next change; any other failure takes the click back and says the download failed or could not be saved
@MainActor @Test(.timeLimit(.minutes(1))) func aTransferTheConnectionCutGoesOnAtItsNextChange() async throws {
    let held = HeldOnThisMac(), local = local(held)
    local.chose(SummaryEngines.delia)
    try await waitUntil { held.downloading }
    held.fail(.download)
    try await waitUntil { local.line == .interrupted }
    #expect(local.asked && !held.steps.contains("unwatch") && onThisMacSentence(local) == S.summaryLocalInterruptedMac())
    held.allow(false)
    try await waitUntil { local.line == .metered }
    held.allow(true)
    try await waitUntil { held.downloading }
    #expect(held.steps.filter { $0 == "download" }.count == 2)
    held.fail(.path)
    try await waitUntil { local.line == .unsaved && !local.asked }
    #expect(held.steps.last == "unwatch" && onThisMacSentence(local) == S.summaryLocalUnsavedMac())
}

// spec: summary R30: at launch, a chosen On this Mac whose file is not in place goes on downloading by itself, as choosing it asked
// for it; another engine chosen, or the file in place, asks for nothing
@MainActor @Test(.timeLimit(.minutes(1))) func aLaunchGoesOnWithAChosenOnThisMacsDownload() async throws {
    let held = HeldOnThisMac(), local = local(held)
    await local.load()
    try await waitUntil { held.downloading }
    #expect(held.steps == ["watch", "download"] && local.asked)
    let other = HeldOnThisMac(), unchosen = OnThisMac(listed: true, size: 5, reserve: 0, operations: other.operations(size: 5), callOn: { false })
    await unchosen.load()
    #expect(other.steps.isEmpty && !unchosen.asked && unchosen.line == .idle)
}

// spec: summary R30: the download waits for setup's own speech downloads, reading not even the connection, starts by itself once
// they end, and stops, keeping its bytes, when one of them starts again
@MainActor @Test(.timeLimit(.minutes(1))) func theDownloadStartsByItselfOnceSetupsSpeechDownloadsEnd() async throws {
    let held = HeldOnThisMac(), local = local(held), setup = SpeechDownloads()
    local.follow { setup.running }
    await local.load()
    #expect(held.steps.isEmpty && local.asked && local.line == .waiting)
    #expect(onThisMacSentence(local) == S.summaryLocalWaitingMac(SetupController.gigabytesText(5_000_000_000)))
    local.download()
    #expect(held.steps.isEmpty && local.line == .waiting, "a click waits for them too")
    setup.running = false
    try await waitUntil { held.downloading }
    #expect(held.steps == ["watch", "download"] && local.percent == 40)
    setup.running = true // a speech set gone missing downloads again
    try await waitUntil { held.steps.last == "cancel" && local.line == .waiting && local.percent == nil }
    setup.running = false
    try await waitUntil { held.downloading }
    held.land()
    try await waitUntil { local.line == .ready }
    #expect(!held.steps.contains("remove"))
}
/// Whether setup's speech downloads run, observed as setup's own state is.
@MainActor @Observable private final class SpeechDownloads { var running = true }

// spec: summary R30: setup's speech downloads have ended once each download step is done or skipped; opening the sets, checking one in
// place again, as each launch does, or a permission macOS still asks for, holds nothing; one that is gone downloads again
@MainActor @Test func setupsSpeechDownloadsEndWithEachStepDoneOrSkipped() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let steps = [ModelStep(id: "model-a", set: "a", load: false), ModelStep(id: "load-a", set: "a", load: true), ModelStep(id: "model-b", set: "b", load: false)]
    let setup = try SetupController(dir: dir, config: SetupConfig(maxParallel: 9, minFreeDiskBytes: 0, minVersions: .init(macos: "26.0.0")), modelSteps: steps)
    setup.modelStart = { _ in true }
    #expect(setup.speechDownloading, "not started")
    setup.start(); setup.modelEvent(.finished("os-version")); setup.modelEvent(.finished("disk-space"))
    setup.modelEvent(.finished("model-a")); setup.modelEvent(.failed("model-b", "no network"))
    #expect(setup.speechDownloading, "a failed one is not here yet")
    setup.skip("model-b")
    #expect(!setup.speechDownloading && !setup.isComplete, "the set still opens and macOS still asks")
    setup.modelEvent(.finished("load-a"))
    for state: ModelState in [.queued, .downloading, .loading, .ready] {
        setup.modelAvailability("a", state: state)
        #expect(!setup.speechDownloading, "a set in place is only checked: \(state)")
    }
    setup.rerun("model-a")
    #expect(setup.speechDownloading, "gone, so it downloads again")
}

// spec: summary R12 R30: after settings that could not be read, or were set aside, what the user chose is unknown, so Apple's model is the
// engine and nothing downloads, also at later launches and once the audio's settings were chosen again; choosing On this Mac does
@MainActor @Test(.timeLimit(.minutes(1))) func settingsThatCouldNotBeReadStartNoDownloadByThemselves() async throws {
    for readable in [true, false] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let file = dir.root.appending(path: "settings.json")
        try Data("not settings".utf8).write(to: file)
        if !readable { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path) }
        for launch in 1...3 {
            let runtime = try AppRuntime(dir: dir, reconcileModels: false), engines = runtime.engines
            runtime.onThisMac.listed = true
            await runtime.onThisMac.load()
            #expect(engines.chosen.id == SummaryEngines.apple && runtime.heldOnThisMac.steps.isEmpty && !runtime.onThisMac.asked,
                    "readable \(readable), launch \(launch)")
            await runtime.appSettings.settle()
            guard readable else { continue }
            if launch == 1 { try await runtime.appSettings.update { $0.keepAudioDays = 30; $0.retentionUnknown = false } }
            guard launch == 3 else { continue }
            #expect(await engines.choose(SummaryEngines.delia))
            try await waitUntil { runtime.heldOnThisMac.downloading }
        }
    }
}

// spec: summary R30: Remove stops the download and waits for its stop before it deletes the file
@MainActor @Test(.timeLimit(.minutes(1))) func removeWaitsForTheDownloadsStopBeforeItDeletes() async throws {
    let held = HeldOnThisMac(), local = local(held)
    local.chose(SummaryEngines.delia)
    try await waitUntil { held.downloading }
    await local.remove()
    let steps = held.steps
    let cancel = try #require(steps.firstIndex(of: "cancel")), stop = try #require(steps.firstIndex(of: "stop")), remove = try #require(steps.firstIndex(of: "remove"))
    #expect(cancel < stop && stop < remove && !held.downloading && local.line == .idle)
}

// spec: summary R30 R12 R25: Remove stops the download and every run on it as Cancel does, ends the program, deletes the file and
// chooses Apple Intelligence with its consent in one save
@MainActor @Test(.timeLimit(.minutes(1))) func removeFollowsItsOrderAndChoosesApple() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(engine: SummaryEngines.delia, state: .downloading, maxRequestChars: 60_000)
    let runtime = try await chosenRuntime(dir, local: model), held = runtime.heldOnThisMac, local = runtime.onThisMac
    try await waitUntil { held.downloading }
    held.land()
    try await waitUntil { local.inPlace && model.state == .ready }
    let id = try await readySummaryNote(runtime)
    model.hold()
    runtime.summaries.write(id, template: "general")
    try await waitUntil { model.requests.count == 1 }
    let saves = Shared(0)
    runtime.appSettings.saved = { _ in saves.value += 1 }
    await local.remove()
    #expect(runtime.summaries.running[id] == nil && runtime.summaries.problems[id] == nil, "stopped as Cancel stops it")
    #expect(held.steps.suffix(3) == ["stop", "remove", "open"] && !local.inPlace && local.line == .idle)
    #expect(runtime.engines.chosen.id == SummaryEngines.apple && runtime.appSettings.value.summaryEngine == SummaryEngines.apple && saves.value == 1)
    #expect(runtime.appSettings.value.autoChoice(SummaryEngines.apple)?.on == true)
}

// spec: summary R30 R12: from Remove's start to its end no request is let in: the model reads as not ready and the program's
// admission is closed, through the program's end, the saved choice of Apple Intelligence and the deletion, which comes only
// after that choice saved
@MainActor @Test(.timeLimit(.minutes(1))) func removeLetsNoRequestInAndDeletesOnlyOnceTheChoiceSaved() async throws {
    let held = HeldOnThisMac(), local = local(held)
    held.inPlace = true; await local.load()
    #expect(local.state == .ready)
    var atChoice: (state: TextModelState, steps: [String])?
    local.chooseApple = { atChoice = (local.state, held.steps); return true }
    await local.remove()
    let seen = try #require(atChoice)
    #expect(seen.state == .downloading && seen.steps.first == "close" && seen.steps.contains("stop") && !seen.steps.contains("remove"))
    #expect(held.steps.suffix(2) == ["remove", "open"] && !local.inPlace && local.state == .downloading)
}

// spec: summary R30: a Remove whose choice of Apple Intelligence could not be saved deletes nothing, so On this Mac stays chosen
// with its file, and no launch downloads it again
@MainActor @Test(.timeLimit(.minutes(1))) func aRemoveWhoseChoiceDidNotSaveKeepsTheFile() async throws {
    let held = HeldOnThisMac(), local = local(held)
    held.inPlace = true; await local.load()
    local.chooseApple = { false }
    await local.remove()
    #expect(!held.steps.contains("remove") && held.steps.last == "open" && local.inPlace && local.state == .ready)
}

// spec: summary R28: Quit's first step closes the program's admission, also before it served anything in this launch, so a
// clicked summary waiting for a call's end, which Quit's wait lets end, starts no program during shutdown
@MainActor @Test(.timeLimit(.minutes(1))) func quitClosesTheProgramBeforeAWaitingSummaryCanStartIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(engine: SummaryEngines.delia, state: .downloading, maxRequestChars: 60_000)
    let runtime = try await chosenRuntime(dir, local: model), runner = runtime.summaries, local = runtime.onThisMac
    runtime.heldOnThisMac.inPlace = true; await local.load()
    local.callStarts()
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general")
    try await waitUntil { runner.running[id]?.phase == .waiting(.call) }
    #expect(!local.used)
    _ = closeThenMustWait(runtime)
    #expect(runtime.heldOnThisMac.steps.contains("close") && !runtime.heldOnThisMac.steps.contains("call-ended"), "closed at once, before the call ends")
    #expect(local.ending == nil, "nothing to end: it never started")
    runner.cancel(id)
}

// spec: summary R27 R28: on On this Mac the title's limit starts once its request holds the program, so a title that waits for
// the slot another request holds is not cut by its deadline, and is sent with the title's own limit
@MainActor @Test(.timeLimit(.minutes(1))) func theTitleOnThisMacWaitsForTheSlotBeforeItsLimit() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let gate = AsyncGate(), served = Shared(0), limits = Mutex<[Double]>([])
    let send: EngineSend = { _, _, body, sent, _ in
        limits.withLock { $0.append(sent.requestSeconds) }
        let system = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["instructions"] as? String ?? ""
        let text = system.hasPrefix("You name meetings") ? "Friday release" : "Summary."
        return .success((200, try! JSONSerialization.data(withJSONObject: answer(text))))
    }
    // The second request, the title's, waits for the slot until the gate opens, as behind another request.
    let serve: LlamaTextModel.Serve = { request in
        if served.value > 0 { await gate.wait() }
        served.value += 1
        return try await request(4321, "start-key")
    }
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let config = try JSONDecoder().decode(SummaryConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/summary.json")))
    let llama = LlamaTextModel(feed: ModelStates(.downloading), config: config, scripts: [],
                               limits: EngineLimits(connectSeconds: 5, requestSeconds: config.onThisPc.requestSeconds, maxAnswerBytes: config.maxAnswerBytes),
                               serve: serve, send: send)
    let runtime = try await chosenRuntime(dir, local: llama), auto = autoQueue(runtime), store = runtime.recording.store
    runtime.heldOnThisMac.inPlace = true; await runtime.onThisMac.load()
    runtime.summaries.titleBound = { _ in } // a deadline that has passed at once: only a request's own limit may bound it
    var note = try await store.create(startMs: 7, title: "Call · 11-25 10:01", startLocal: "2026-11-25 10:01", status: .ready, ownTitle: true)
    note.body.speakers = [NoteSpeaker(id: "me", name: "Me", color: 0, isMe: true)]
    note.body.lines = [NoteLine(id: "l0", speaker: "me", startMs: 0, endMs: 900, text: "We ship on Friday.")]
    note = try await store.save(note)
    madeReady(auto, note)
    try await waitUntil { runtime.summaries.saved[note.header.id] == 1 && served.value == 1 }
    try await Task.sleep(for: .milliseconds(100)) // the title waits for the slot
    await gate.open()
    try await waitUntil { auto.current == nil }
    #expect(try await store.load(note.header.id).header.title == "Friday release")
    #expect(limits.withLock { $0 } == [config.onThisPc.requestSeconds, config.title.requestSeconds])
}

// MARK: R3, R28: a click's run

// spec: summary R28 R30: a click's run waits while the file downloads and through a call, saying so with Cancel, a request a call
// cut is asked again once the call ends, and Cancel ends the wait
@MainActor @Test(.timeLimit(.minutes(1))) func aClickedRunWaitsForTheFileAndTheCallAndAskesAgainAfterIt() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let cut = Shared(true)
    let model = FakeTextModel(engine: SummaryEngines.delia, state: .downloading, maxRequestChars: 60_000, reply: { _, _ in
        cut.value ? .failure(.call) : .success("Summary.")
    })
    let runtime = try await chosenRuntime(dir, local: model), runner = runtime.summaries, local = runtime.onThisMac
    let id = try await readySummaryNote(runtime)
    runner.write(id, template: "general")
    try await waitUntil { runner.running[id]?.phase == .waiting(.downloading) }
    #expect(model.requests.isEmpty)
    model.hold()
    runtime.heldOnThisMac.land()
    try await waitUntil { model.requests.count == 1 }
    // A call cuts the request the program serves: the run waits for the call's end, then asks again.
    local.callStarts()
    model.release()
    try await waitUntil { runner.running[id]?.phase == .waiting(.call) }
    #expect(SummaryProblem.model(.call).words("x").text == S.summaryLocalCallWaitMac())
    cut.value = false
    local.callEnded()
    await runner.runs[id]?.value
    #expect(model.requests.count == 2 && runner.problems[id] == nil)
    guard case .file(let file) = try await runtime.recording.store.summary(id) else { Issue.record("no file"); return }
    #expect(file.summary?.text == "Summary." && file.summary?.preset == SummaryEngines.delia)
    // A call that holds a click's run: Cancel ends the wait, and nothing is asked.
    local.callStarts()
    let again = try await readySummaryNote(runtime)
    runner.write(again, template: "general")
    try await waitUntil { runner.running[again]?.phase == .waiting(.call) }
    runner.cancel(again)
    #expect(runner.running[again] == nil && model.requests.count == 2)
}

// spec: summary R3: a long call's parts on On this Mac take `partSystem`, never Apple's guided points
@MainActor @Test(.timeLimit(.minutes(1))) func onThisMacsPartsTakePartSystem() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(engine: SummaryEngines.delia, state: .ready, maxRequestChars: 60_000)
    let runtime = try await chosenRuntime(dir, local: model)
    runtime.heldOnThisMac.inPlace = true; await runtime.onThisMac.load()
    let line = String(repeating: "We ship on Friday and test on Thursday. ", count: 20)
    let id = try await readySummaryNote(runtime, lines: Array(repeating: line, count: 120))
    runtime.summaries.write(id, template: "general"); await runtime.summaries.runs[id]?.value
    let systems = model.requests.map(\.system)
    #expect(systems.count > 2 && systems.dropLast().allSatisfy { $0.hasPrefix(runtime.engines.config.prompt.partSystem) })
    #expect(!systems.contains { $0.hasPrefix(runtime.summaries.mac.apple.partSystem) })
}

// MARK: R24 to R26: by itself

// spec: summary R24 R25: a chosen On this Mac writes a ready note by itself once its file lands, and its notes are kept across a
// quit as Apple's model's are; a call stops its run, and its end runs it again
@MainActor @Test(.timeLimit(.minutes(1))) func onThisMacsNotesWaitForItsFileAndAreKeptAcrossAQuit() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let model = FakeTextModel(engine: SummaryEngines.delia, state: .downloading, maxRequestChars: 60_000)
    let runtime = try await chosenRuntime(dir, local: model), auto = autoQueue(runtime)
    let id = try await readySummaryNote(runtime)
    madeReady(auto, try await runtime.recording.store.load(id))
    try await waitUntil { runtime.appSettings.value.summaryAutoWaiting == [id] }
    #expect(auto.current == nil && model.requests.isEmpty, "it waits while the file downloads")
    model.hold()
    runtime.heldOnThisMac.land()
    try await waitUntil { model.requests.count == 1 }
    try await startCall(runtime)
    try await waitUntil { runtime.onThisMac.call && runtime.heldOnThisMac.steps.contains("call-starts") }
    try await waitUntil { auto.current == nil && auto.waiting == [id] }
    model.release()
    try await endCall(runtime)
    try await waitUntil { runtime.appSettings.value.summaryAutoWaiting.isEmpty && !runtime.onThisMac.call }
    guard case .file(let file) = try await runtime.recording.store.summary(id) else { Issue.record("no file"); return }
    #expect(file.summary?.preset == SummaryEngines.delia)
}

// spec: summary R24: the notes On this Mac still owes at a quit wait again at the next launch while it is still the engine
@MainActor @Test(.timeLimit(.minutes(1))) func onThisMacsOwedNotesWaitAgainAtTheNextLaunch() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try await chosenRuntime(dir), auto = autoQueue(runtime)
    let id = try await readySummaryNote(runtime)
    madeReady(auto, try await runtime.recording.store.load(id))
    try await waitUntil { runtime.appSettings.value.summaryAutoWaiting == [id] }
    auto.close(); await runtime.appSettings.settle()
    let again = try AppRuntime(dir: dir, reconcileModels: false)
    again.onThisMac.listed = true
    #expect(autoQueue(again, open: false).waiting == [id])
}

// spec: summary R12 R24: on a fresh install with nothing chosen, a note saved ready waits for On this Mac's file and is written and
// named once it lands; a note Apple's model owed at the last quit is written by On this Mac when nothing chosen is that now
@MainActor @Test(.timeLimit(.minutes(1))) func withNothingChosenAReadyNoteWaitsForTheFileAndIsWrittenOnceItLands() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let before = try AppRuntime(dir: dir, reconcileModels: false), owed = try await readySummaryNote(before)
    try await before.appSettings.update { $0.summaryAutoWaiting = [owed] }
    let model = FakeTextModel(engine: SummaryEngines.delia, state: .downloading, maxRequestChars: 60_000)
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, local: model)
    runtime.onThisMac.listed = true
    await runtime.onThisMac.load()
    try await waitUntil { runtime.heldOnThisMac.downloading }
    let auto = autoQueue(runtime), id = try await readySummaryNote(runtime)
    #expect(auto.waiting == [owed])
    madeReady(auto, try await runtime.recording.store.load(id))
    #expect(auto.waiting == [owed, id] && auto.current == nil && model.requests.isEmpty)
    runtime.heldOnThisMac.land()
    try await waitUntil { runtime.appSettings.value.summaryAutoWaiting.isEmpty && auto.current == nil }
    for note in [owed, id] {
        guard case .file(let file) = try await runtime.recording.store.summary(note) else { Issue.record("no summary of \(note)"); continue }
        #expect(file.summary?.preset == SummaryEngines.delia)
    }
}

// spec: summary R26: On this Mac's program missing or damaged, or failing to start on the processor too, pauses; its file not in
// place, its download and a call do not
@MainActor @Test func theProgramsFailuresPauseAndTheDownloadAndACallDoNot() {
    #expect(SummaryAuto.pauses(.model(.program)) && SummaryAuto.pauses(.model(.start)))
    #expect(!SummaryAuto.pauses(.model(.downloading)) && !SummaryAuto.pauses(.model(.call)) && !SummaryAuto.pauses(.model(.cut)))
}

// MARK: Ask

// spec: ask R3 R5 R6: a question or a brief names On this Mac as answering on this Mac; while its file is not in place or a call is
// on, it asks nothing and says why
@MainActor @Test(.timeLimit(.minutes(1))) func askNamesOnThisMacAndWaitsForItsFileAndTheCall() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try await chosenRuntime(dir), ask = runtime.ask
    let id = try await readySummaryNote(runtime) // a call, not a draft: recorded, with its end
    runtime.library.noteChanged(try await runtime.recording.store.update(id) { $0.header.recorded = [.microphone]; $0.header.endMs = $0.header.startMs + 60_000 })
    #expect(await ask.plan(.calls, question: "When?").blocked == .model(.downloading))
    runtime.heldOnThisMac.inPlace = true; await runtime.onThisMac.load()
    let plan = await ask.plan(.calls, question: "When?")
    #expect(plan.blocked == nil && plan.target == .local)
    #expect(askLine(plan, scope: .calls).first == S.askOnThisMacMac("1"))
    #expect(askLine(AskPlan(ids: ["a"], titles: ["A"], left: 0, user: "", target: .local, blocked: nil, engine: nil), scope: .call("a")).first
            == S.askCallOnThisMacMac())
    #expect(askLine(AskPlan(ids: ["a"], titles: ["A"], left: 0, user: "", target: .local, blocked: nil, engine: nil), scope: .brief("e")).first
            == S.briefOnThisMacMac("1"))
    runtime.onThisMac.callStarts()
    #expect(await ask.plan(.calls, question: "When?").blocked == .model(.call))
    #expect(askBlockWords(.model(.call), scope: .calls, engine: runtime.engines.chosen).text == S.askLocalCallMac())
    #expect(askBlockWords(.model(.call), scope: .brief("e"), engine: runtime.engines.chosen).text == S.briefLocalCallMac())
    #expect(askWords(.failed(.model(.call)), writer: RunWriter(engine: SummaryEngines.delia, onThisMac: false)).text == S.askLocalCallMac())
}
