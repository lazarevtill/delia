import Foundation
import Testing
@testable import DeliaCore
import DeliaNotes
import DeliaStore
// Compiled in the existing CaptureControllerTests host harness; no DeliaAppIntegration module.
// spec: setup R21 R22
@Test @MainActor func setupRetryDoesNotReplayAnOldFailureAndLoadCanFinishBeforeItsStepStarts() throws {
    let steps=try JSONDecoder().decode([ModelStep].self,from:Data(#"[{"id":"download","set":"engine","load":false},{"id":"load","set":"engine","load":true}]"#.utf8))
    var events:[String]=[],requests=0
    let bridge=SetupModelBridge(steps:steps,request:{_ in requests+=1},event:{event in
        switch event {case .finished(let id):events.append("done:"+id);case .failed(let id,_):events.append("failed:"+id);default:break}
    })
    #expect(bridge.start("download"));bridge.changed("engine",generation:1,state:.failed("model-unavailable"))
    #expect(events==["failed:download"]);#expect(bridge.start("download"));#expect(events.count==1)
    bridge.changed("engine",generation:2,state:.ready);#expect(events.last=="done:download")
    #expect(bridge.start("load"));#expect(events.last=="done:load");#expect(requests==3)
}
// spec: setup R21
@Test @MainActor func aDownloadShowsItsByteProgressOnItsOwnStep() throws {
    let dir=try DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString))
    defer{try? FileManager.default.removeItem(at:dir.root)}
    let steps=try JSONDecoder().decode([ModelStep].self,from:Data(#"[{"id":"model-parakeet","set":"ultra","load":false},{"id":"load-parakeet","set":"ultra","load":true}]"#.utf8))
    let setup=try SetupController(dir:dir,config:SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0")),modelSteps:steps)
    setup.modelAvailability("ultra",state:.downloading);setup.modelProgress("ultra",done:50,total:200)
    #expect(setup.percent("model-parakeet")==25);#expect(setup.percent("load-parakeet")==nil)
    setup.modelAvailability("ultra",state:.loading);#expect(setup.percent("model-parakeet")==nil)
    // A later download, as after a Retry, shows nothing until its own first report.
    setup.modelAvailability("ultra",state:.downloading);#expect(setup.percent("model-parakeet")==nil)
}
// spec: setup R21: a failed model step says one plain sentence, never its code, from the bridge and on a done step
@Test @MainActor func aFailedModelStepSaysOnePlainSentenceAndNotItsCode() throws {
    let steps=try JSONDecoder().decode([ModelStep].self,from:Data(#"[{"id":"model-parakeet","set":"ultra","load":false}]"#.utf8))
    let sentences=["model-load-or-download":S.setupFailModelDownload(),"model-unavailable":S.setupFailModelMissing(),
                   "model-load-failed":S.setupFailModelOpen(),"a-new-code":S.setupFailModelDownload()]
    for (code,sentence) in sentences {
        var reason:String?
        let bridge=SetupModelBridge(steps:steps,request:{_ in},event:{if case .failed(_,let text)=$0{reason=text}})
        #expect(bridge.start("model-parakeet"));bridge.changed("ultra",generation:1,state:.failed(code))
        #expect(reason==sentence && reason?.contains(code)==false)
        let dir=try tempDir();defer{try? FileManager.default.removeItem(at:dir.root)}
        try saveSetupState(dir,["os-version","disk-space","mic-test","system-audio-test","model-parakeet"].map{($0,StepState.done)})
        let setup=try SetupController(dir:dir,config:SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0")),modelSteps:steps)
        setup.modelStart={_ in true};setup.start()
        setup.modelAvailability("ultra",state:.failed(code))
        #expect(setup.states.first{$0.0=="model-parakeet"}?.1 == .failed(sentence))
    }
}
// spec: setup R13: the automatic steps were ready at launch while a permission step still waits, so Home never says
// "Ready" this launch; with one automatic step left they were not
@Test @MainActor func theAutomaticStepsReadyAtLaunchIgnoreThePermissionSteps() throws {
    let dir=try tempDir();defer{try? FileManager.default.removeItem(at:dir.root)}
    let config=SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0"))
    try saveSetupState(dir,[("os-version",.done),("disk-space",.skipped),("mic-test",.waitingForUser)])
    let ready=try SetupController(dir:dir,config:config)
    #expect(ready.readyAtLaunch && !ready.completeAtLaunch)
    try saveSetupState(dir,[("os-version",.done),("mic-test",.done),("system-audio-test",.done)])
    #expect(try !SetupController(dir:dir,config:config).readyAtLaunch)
}
// spec: setup R4 R5 R8 R21
@Test @MainActor func aFailedSetFailsItsDoneStepsInTheRunnerSoSkipCompletesSetup() throws {
    let dir=try DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString))
    defer{try? FileManager.default.removeItem(at:dir.root)}
    let steps=try JSONDecoder().decode([ModelStep].self,from:Data(#"[{"id":"model-parakeet","set":"ultra","load":false},{"id":"load-parakeet","set":"ultra","load":true}]"#.utf8))
    try saveSetupState(dir,["os-version","disk-space","mic-test","system-audio-test","model-parakeet","load-parakeet"].map{($0,StepState.done)})
    let setup=try SetupController(dir:dir,config:SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0")),modelSteps:steps)
    var started:[String]=[],skipped:[String]=[]
    setup.modelStart={started.append($0);return true};setup.modelSkipped={skipped.append($0)}
    setup.start()
    // A set that was ready goes missing: its done steps fail in the runner itself, and no work starts without Retry.
    setup.modelAvailability("ultra",state:.failed("model-unavailable"))
    #expect(started.isEmpty);#expect(!setup.isComplete)
    #expect(setup.states.first{$0.0=="model-parakeet"}?.1 == .failed(S.setupFailModelMissing()))
    setup.skip("model-parakeet")
    #expect(setup.states.filter{$0.0.hasSuffix("-parakeet")}.allSatisfy{$0.1 == .skipped});#expect(setup.isComplete)
    #expect(skipped==["model-parakeet"]);#expect(try loadSetupState(dir)["model-parakeet"] == .skipped)
    // A skipped step stays skipped whatever its set reports later, and a refused Skip reports nothing.
    setup.modelAvailability("ultra",state:.failed("model-load-failed"));#expect(setup.isComplete)
    setup.skip("os-version");#expect(skipped==["model-parakeet"])
}
// spec: setup R5 R7 R21
@Test @MainActor func aFailedSetKeepsItsSkippedStepsSkippedAndSaved() throws {
    let dir=try DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString))
    defer{try? FileManager.default.removeItem(at:dir.root)}
    let steps=try JSONDecoder().decode([ModelStep].self,from:Data(#"[{"id":"model-parakeet","set":"ultra","load":false},{"id":"load-parakeet","set":"ultra","load":true}]"#.utf8))
    try saveSetupState(dir,["os-version","disk-space","mic-test","system-audio-test","model-parakeet"].map{($0,StepState.done)}+[("load-parakeet",.skipped)])
    let setup=try SetupController(dir:dir,config:SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0")),modelSteps:steps)
    var started:[String]=[]
    setup.modelStart={started.append($0);return true}
    setup.start();#expect(setup.isComplete)
    // The load the user skipped fails again, as at a launch's check: the skip stays, on screen and on disk.
    setup.modelAvailability("ultra",state:.failed("model-load-failed"))
    #expect(setup.states.first{$0.0=="load-parakeet"}?.1 == .skipped);#expect(setup.states.first{$0.0=="model-parakeet"}?.1 == .done)
    #expect(setup.isComplete);#expect(started.isEmpty)
    let saved=try loadSetupState(dir)
    #expect(saved["load-parakeet"] == .skipped);#expect(saved["model-parakeet"] == .done)
}
// spec: setup R12: on the Mac, a free-space read that fails says one plain sentence, never macOS's own error text
@Test @MainActor func aFreeSpaceReadThatFailsSaysOnePlainSentence() async throws {
    let dir=try tempDir();defer{try? FileManager.default.removeItem(at:dir.root)}
    try saveSetupState(dir,["os-version","mic-test","system-audio-test"].map{($0,StepState.done)})
    let setup=try SetupController(dir:dir,config:SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0")))
    try FileManager.default.removeItem(at:dir.root) // the data folder's volume can no longer be read
    setup.start()
    let limit=ContinuousClock.now + .seconds(10)
    while case .running? = setup.states.first(where:{$0.0=="disk-space"})?.1, ContinuousClock.now<limit {try await Task.sleep(for:.milliseconds(10))}
    #expect(setup.states.first{$0.0=="disk-space"}?.1 == .failed(S.setupFailSpaceUnknown()))
}
// spec: setup R15 R21: the UI check's runtime reconciles no model set at launch: sets saved as done and missing are
// neither checked again nor downloaded, and setup stays as saved
@Test @MainActor func theCheckRuntimeAsksForNoModelWork() async throws {
    let dir=try tempDir();defer{try? FileManager.default.removeItem(at:dir.root)}
    let steps=["os-version","disk-space","mic-test","system-audio-test","model-parakeet","load-parakeet","model-diarizer","load-diarizer"]
    try saveSetupState(dir,steps.map{($0,StepState.done)})
    let runtime=try AppRuntime(dir:dir,reconcileModels:false)
    for _ in 0..<20 {await Task.yield();try await Task.sleep(for:.milliseconds(10))}
    #expect(runtime.setup.states.allSatisfy{$0.1 == .done})
    let models=dir.root.appending(path:"models")
    #expect(((try? FileManager.default.contentsOfDirectory(atPath:models.path)) ?? []).isEmpty)
}
// spec: setup R4 R5 R6 R21
@Test @MainActor func runAgainAfterAFailureAndASkipAsksForTheSetAgain() throws {
    let dir=try DataDir.at(FileManager.default.temporaryDirectory.appending(path:UUID().uuidString))
    defer{try? FileManager.default.removeItem(at:dir.root)}
    let steps=try JSONDecoder().decode([ModelStep].self,from:Data(#"[{"id":"model-parakeet","set":"ultra","load":false},{"id":"load-parakeet","set":"ultra","load":true}]"#.utf8))
    try saveSetupState(dir,["os-version","disk-space","mic-test","system-audio-test","model-parakeet","load-parakeet"].map{($0,StepState.done)})
    let setup=try SetupController(dir:dir,config:SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0")),modelSteps:steps)
    var started:[String]=[]
    setup.modelStart={started.append($0);return true}
    setup.start()
    setup.modelAvailability("ultra",state:.failed("model-unavailable"));setup.skip("model-parakeet")
    // Run again, in the same session: the step asks for its set's work instead of failing on the old result.
    setup.rerun("model-parakeet")
    #expect(started==["model-parakeet"]);#expect(setup.states.first{$0.0=="model-parakeet"}?.1 == .running)
}

// spec: summary R24: Quit that terminates at once closes admission first: the request going on ends, with the model still
// held, and a later note is admitted no more
@Test(.timeLimit(.minutes(1))) @MainActor func quitThatTerminatesAtOnceClosesAdmissionWithARequestGoingOn() async throws {
    let dir=try tempDir();defer{try? FileManager.default.removeItem(at:dir.root)}
    let model=titling(),runtime=try AppRuntime(dir:dir,reconcileModels:false,textModel:model)
    runtime.auto.begin()
    let note=try await autoNote(runtime),later=try await autoNote(runtime)
    model.hold()
    madeReady(runtime.auto,note)
    try await waitUntil{model.requests.count==1}
    #expect(!closeThenMustWait(runtime),"nothing else to wait for")
    try await waitUntil{runtime.auto.current==nil && runtime.summaries.running[note.header.id]==nil}
    madeReady(runtime.auto,later)
    #expect(runtime.auto.current==nil && runtime.auto.waiting.isEmpty)
    model.release()
    for _ in 0..<200 {await Task.yield()}
    #expect(model.requests.count==1)
}

// spec: summary R25: a run through the host's transcription takes its ticket by the hook every run awaits before its ready
// save, and its ready publication is queued, summarised and named; a ready publication with no hook call is not
@Test(.timeLimit(.minutes(1))) @MainActor func aRunThroughTheHostsTranscriptionLeavesATicketAndIsQueued() async throws {
    let dir=try tempDir();defer{try? FileManager.default.removeItem(at:dir.root)}
    let model=titling(),runtime=try AppRuntime(dir:dir,reconcileModels:false,textModel:model),store=runtime.recording.store
    runtime.auto.begin()
    func completed(hook:Bool) async throws->String {
        var note=try await store.create(startMs:Int64.random(in:1...1_000_000),title:"Call · 11-25 10:01",startLocal:"2026-11-25 10:01",status:.processing,ownTitle:true)
        note.body.speakers=[NoteSpeaker(id:"me",name:"Me",color:0,isMe:true)]
        note.body.lines=[NoteLine(id:"l0",speaker:"me",startMs:0,endMs:900,text:"We ship on Friday.")]
        note=try await store.save(note)
        runtime.transcription.noteSaved(note) // as a run's start publishes it
        if hook {await runtime.transcription.coordinator.beforeReady(note.header.id)}
        runtime.transcription.noteSaved(try await store.update(note.header.id){$0.header.status = .ready})
        return note.header.id
    }
    let unhooked=try await completed(hook:false)
    #expect(runtime.auto.waiting.isEmpty && runtime.auto.current==nil)
    let hooked=try await completed(hook:true)
    try await waitUntil{runtime.summaries.saved[hooked]==1 && runtime.auto.current==nil}
    let named=try await store.load(hooked).header.title,kept=try await store.load(unhooked).header.title
    #expect(named=="Release planning" && kept=="Call · 11-25 10:01" && runtime.summaries.saved[unhooked]==nil)
}
// Through the app's own wiring (`connectDetection`, `connectStopByItself`), driven by the host's microphone events and its test
// clock alone, with the recording on stand-in devices: a call detection recorded stops at its app's episode end once the fresh
// read finds the microphone free, its note keeps why, and the island says so with the note's end.
// spec: detection R5, spec: note R25
@Test(.timeLimit(.minutes(1))) @MainActor func aCallThatEndsOnTheMicrophoneStopsTheRecordingAndShowsTheLine() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), island = runtime.island, detection = runtime.detection
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }; island.announce = { _ in } // off screen, and nothing is announced
    defer { island.hide(); detection.follow(false) }
    soundingRecording(runtime)
    detection.automatic = { true }
    detection.follow(true)
    runtime.microphoneWatch.tell?(["us.zoom.xos"])
    try await waitUntil { detection.wakeAt == 5000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 5000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .recording }
    let id = try #require(runtime.recording.lastID)
    runtime.microphoneWatch.tell?([])
    try await waitUntil { detection.wakeAt == 25000 && runtime.detectionSleeper.asleep == [20000] }
    runtime.detectionClock.ms = 25000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .idle && island.prompt?.kind == .stopped }
    let note = try await runtime.recording.store.load(id)
    #expect(note.header.status == .processing && runtime.recording.store.readStop(id) == .callEnded)
    #expect(island.prompt == .stopped(StoppedCall(noteID: id, endMs: try #require(note.header.endMs))))
}
// The same wiring with Teams' call begun during Zoom's: when Zoom's ends, its note stops whole and keeps why, and a new note records
// Teams' call at once, named after it; the stop's line shows on the new recording's card in place of its live line, read out
// once, never as the island's stop prompt, until the first live line replaces it (note R25).
// spec: detection R5, spec: note R25
@Test(.timeLimit(.minutes(1))) @MainActor func aCallBegunDuringTheRecordingGoesOnInANewNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), island = runtime.island, detection = runtime.detection
    var announced: [String] = []
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }; island.announce = { announced.append($0) } // off screen
    defer { island.hide(); detection.follow(false) }
    soundingRecording(runtime)
    detection.automatic = { true }
    detection.follow(true)
    runtime.microphoneWatch.tell?(["us.zoom.xos"])
    try await waitUntil { detection.wakeAt == 5000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 5000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .recording }
    let zoom = try #require(runtime.recording.lastID)
    runtime.detectionClock.ms = 6000; runtime.microphoneWatch.tell?(["us.zoom.xos", "com.microsoft.teams2"])
    try await waitUntil { detection.wakeAt == 11000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 11000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { detection.inCall && runtime.detectionSleeper.asleep.isEmpty }
    runtime.detectionClock.ms = 20000; runtime.microphoneWatch.tell?(["com.microsoft.teams2"])
    try await waitUntil { detection.wakeAt == 40000 && runtime.detectionSleeper.asleep == [20000] }
    runtime.detectionClock.ms = 40000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .recording && runtime.recording.lastID != zoom }
    let teams = try #require(runtime.recording.lastID), stopped = try await runtime.recording.store.load(zoom)
    #expect(stopped.header.status == .processing && runtime.recording.store.readStop(zoom) == .callEnded)
    #expect(try await runtime.recording.store.load(teams).header.title.hasPrefix(S.notesTitleApp("Teams", "")) && island.prompt == nil)
    let line = try #require(stopLine(.callEnded, endMs: stopped.header.endMs))
    try await waitUntil { runtime.feed.summary?.noteID == teams }
    island.showRecording(try #require(runtime.feed.summary)) // as the app's island follows the feed
    #expect(island.recording?.newestLine == line && announced == [line])
    var live = try await runtime.recording.store.load(teams)
    live.body.lines = [NoteLine(id: "live-microphone-0", speaker: "me", startMs: 1000, endMs: 2000, text: "hello")]
    runtime.transcription.noteSaved(live)
    #expect(runtime.feed.summary?.newestLine == "hello")
    runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
}
// Quit while the old note stops with the next call's note pending: Quit's own Stop cancels it, Quit ends as it does with no
// continuation, and no new note starts.
// spec: detection R5
@Test(.timeLimit(.minutes(1))) @MainActor func quitWhileTheOldNoteStopsStartsNoNewNoteAndEnds() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), island = runtime.island, detection = runtime.detection
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }; island.announce = { _ in } // off screen, and nothing is announced
    defer { island.hide(); detection.follow(false) }
    soundingRecording(runtime)
    runtime.microphoneWatch.holds = true
    detection.automatic = { true }
    detection.follow(true)
    runtime.microphoneWatch.tell?(["us.zoom.xos"])
    try await waitUntil { detection.wakeAt == 5000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 5000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .recording }
    let zoom = try #require(runtime.recording.lastID)
    runtime.detectionClock.ms = 6000; runtime.microphoneWatch.tell?(["us.zoom.xos", "com.microsoft.teams2"])
    try await waitUntil { detection.wakeAt == 11000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 11000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { detection.inCall && runtime.detectionSleeper.asleep.isEmpty }
    runtime.detectionClock.ms = 20000; runtime.microphoneWatch.tell?(["com.microsoft.teams2"])
    try await waitUntil { detection.wakeAt == 40000 && runtime.detectionSleeper.asleep == [20000] }
    runtime.detectionClock.ms = 40000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.microphoneWatch.asked.count == 1 }
    runtime.microphoneWatch.answer(.holding(["com.microsoft.teams2"]))
    var finished = false
    // After the answer's own turn, which stops the recording at its call's end.
    let quitting = Task { #expect(runtime.recording.state == .stopping); let allowed = await settleBeforeQuit(runtime: runtime) { Issue.record("asked about My notes"); return .quitAnyway }; finished = true; return allowed }
    defer { if !finished { runtime.recording.stop() } }
    try await waitUntil { finished }
    #expect(await quitting.value && runtime.recording.state == .idle && runtime.recording.lastID == zoom)
    #expect(try await runtime.recording.store.load(zoom).header.status == .processing && runtime.recording.store.readStop(zoom) == .callEnded)
}
// Quit while a stop at a call's end waits for the call's sound to go quiet: Quit's own Stop ends the wait, the note stops by the
// user's hand with no why, and the wait's moment, after it, asks for no read and stops nothing.
// spec: detection R5
@Test(.timeLimit(.minutes(1))) @MainActor func quitWhileAStopWaitsForQuietEndsTheWait() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), island = runtime.island, detection = runtime.detection
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }; island.announce = { _ in } // off screen, and nothing is announced
    defer { island.hide(); detection.follow(false) }
    soundingRecording(runtime)
    runtime.microphoneWatch.holds = true
    detection.quiet = { RecordingQuiet(callSoundMs: 0) } // the call's sound just heard, as the capture would tell
    detection.automatic = { true }
    detection.follow(true)
    runtime.microphoneWatch.tell?(["us.zoom.xos"])
    try await waitUntil { detection.wakeAt == 5000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 5000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .recording }
    let zoom = try #require(runtime.recording.lastID)
    runtime.microphoneWatch.tell?([])
    try await waitUntil { detection.wakeAt == 25000 && runtime.detectionSleeper.asleep == [20000] }
    runtime.detectionClock.ms = 25000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { detection.wakeAt == 85000 && runtime.detectionSleeper.asleep == [60000] }
    #expect(runtime.microphoneWatch.asked.isEmpty, "it waits")
    let allowed = await settleBeforeQuit(runtime: runtime) { Issue.record("asked about My notes"); return .quitAnyway }
    #expect(allowed && runtime.recording.state == .idle)
    detection.quiet = { RecordingQuiet(callSoundMs: 600_000) }
    runtime.detectionClock.ms = 85000; runtime.detectionSleeper.wakeAll()
    for _ in 0..<20 { await Task.yield() }
    #expect(runtime.microphoneWatch.asked.isEmpty && runtime.recording.store.readStop(zoom) == .none)
    #expect(try await runtime.recording.store.load(zoom).header.status == .processing)
}
// The next call's note takes only a calendar meeting of its own call, by its app's link hosts, never the one the stopped note took:
// Zoom's note takes "Weekly sync". After the user accepts the browser prompt, Chrome's ad hoc call is named after
// Chrome, though its hosts include Zoom's and "Lunch", with no link, is under way too.
// spec: detection R4 R5, spec: calendar R2
@Test(.timeLimit(.minutes(1))) @MainActor func theNextCallsNoteNeverTakesTheStoppedNotesMeeting() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), island = runtime.island, detection = runtime.detection, now = nowMs()
    connectPrompt(island, detection: detection)
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }; island.announce = { _ in } // off screen, and nothing is announced
    defer { island.hide(); detection.follow(false) }
    try await allowCalendar(runtime, [calendarMeeting("sync", "Weekly sync", start: now - 600_000, end: now + 3_000_000,
                                                     link: true, people: ["Ana Ruiz"], notes: "Plan the week."),
                                      calendarMeeting("lunch", "Lunch", start: now - 600_000, end: now + 3_000_000)])
    soundingRecording(runtime)
    detection.automatic = { true }
    detection.follow(true)
    runtime.microphoneWatch.tell?(["us.zoom.xos"])
    try await waitUntil { detection.wakeAt == 5000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 5000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .recording }
    let zoom = try #require(runtime.recording.lastID)
    runtime.detectionClock.ms = 6000; runtime.microphoneWatch.tell?(["us.zoom.xos", "com.google.Chrome.helper"])
    try await waitUntil { detection.wakeAt == 11000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 11000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { detection.inCall && runtime.detectionSleeper.asleep.isEmpty }
    runtime.detectionClock.ms = 20000; runtime.microphoneWatch.tell?(["com.google.Chrome.helper"])
    try await waitUntil { detection.wakeAt == 40000 && runtime.detectionSleeper.asleep == [20000] }
    runtime.detectionClock.ms = 40000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .idle && island.prompt?.app == "Chrome" }
    #expect(runtime.recording.lastID == zoom && runtime.recording.store.readStop(zoom) == .callEnded)
    island.answerPrompt(record: true)
    try await waitUntil { runtime.recording.state == .recording && runtime.recording.lastID != zoom }
    let chrome = try #require(runtime.recording.lastID)
    #expect(try await runtime.recording.store.load(zoom).header.title == "Weekly sync")
    #expect(try await runtime.recording.store.load(chrome).header.title.hasPrefix(S.notesTitleApp("Chrome", "")))
    runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
    let store = runtime.recording.store, limits = runtime.people.limits
    guard case .file(let meeting) = store.readMeeting(zoom, limits: limits) else { Issue.record("Missing Zoom meeting"); return }
    #expect(meeting.attendees.contains("Ana Ruiz") && meeting.agenda == "Plan the week.")
    #expect(store.readMeeting(chrome, limits: limits) == .none)
}
// A meeting the stopped note took by R2's fallback, with no link of its own app's, stays the next call's: an ad hoc Zoom call takes
// "Project review", whose link is Teams', and when Teams' call in it goes on in a new note, that note takes it, with its people and
// agenda, through the app's calendar wiring.
// spec: detection R5, spec: calendar R2
@Test(.timeLimit(.minutes(1))) @MainActor func theNextCallsNoteTakesItsOwnMeetingWithItsPeople() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), island = runtime.island, detection = runtime.detection, now = nowMs()
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }; island.announce = { _ in } // off screen, and nothing is announced
    defer { island.hide(); detection.follow(false) }
    try await allowCalendar(runtime, [calendarMeeting("review", "Project review", start: now - 600_000, end: now + 3_000_000, people: ["Ana Ruiz"],
                                                      notes: "Plan the launch. https://teams.microsoft.com/l/meetup-join/1")])
    soundingRecording(runtime)
    detection.automatic = { true }
    detection.follow(true)
    runtime.microphoneWatch.tell?(["us.zoom.xos"])
    try await waitUntil { detection.wakeAt == 5000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 5000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .recording }
    let zoom = try #require(runtime.recording.lastID)
    runtime.detectionClock.ms = 6000; runtime.microphoneWatch.tell?(["us.zoom.xos", "com.microsoft.teams2"])
    try await waitUntil { detection.wakeAt == 11000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 11000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { detection.inCall && runtime.detectionSleeper.asleep.isEmpty }
    runtime.detectionClock.ms = 20000; runtime.microphoneWatch.tell?(["com.microsoft.teams2"])
    try await waitUntil { detection.wakeAt == 40000 && runtime.detectionSleeper.asleep == [20000] }
    runtime.detectionClock.ms = 40000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .recording && runtime.recording.lastID != zoom }
    let teams = try #require(runtime.recording.lastID)
    #expect(try await runtime.recording.store.load(zoom).header.title == "Project review")
    #expect(try await runtime.recording.store.load(teams).header.title == "Project review")
    func meeting() -> MeetingFile? { if case .file(let file) = runtime.recording.store.readMeeting(teams, limits: runtime.people.limits) { file } else { nil } }
    try await waitUntil { meeting() != nil }
    #expect(meeting()?.attendees.contains("Ana Ruiz") == true && meeting()?.agenda?.hasPrefix("Plan the launch.") == true)
    runtime.recording.stop(); try await waitUntil { runtime.recording.state == .idle }
}
// Quit while the fresh read is still unanswered: Quit's Stop ends the recording, the late answer starts nothing, and Quit ends.
// spec: detection R5
@Test(.timeLimit(.minutes(1))) @MainActor func quitBeforeTheReadIsAnsweredStartsNoNewNoteAndEnds() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), island = runtime.island, detection = runtime.detection
    island.screens = { [ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -7344, y: 950, width: 200, height: 32), builtin: true)] }
    island.pointer = { nil }; island.announce = { _ in } // off screen, and nothing is announced
    defer { island.hide(); detection.follow(false) }
    soundingRecording(runtime)
    runtime.microphoneWatch.holds = true
    detection.automatic = { true }
    detection.follow(true)
    runtime.microphoneWatch.tell?(["us.zoom.xos"])
    try await waitUntil { detection.wakeAt == 5000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 5000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.recording.state == .recording }
    let zoom = try #require(runtime.recording.lastID)
    runtime.detectionClock.ms = 6000; runtime.microphoneWatch.tell?(["us.zoom.xos", "com.microsoft.teams2"])
    try await waitUntil { detection.wakeAt == 11000 && runtime.detectionSleeper.asleep == [5000] }
    runtime.detectionClock.ms = 11000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { detection.inCall && runtime.detectionSleeper.asleep.isEmpty }
    runtime.detectionClock.ms = 20000; runtime.microphoneWatch.tell?(["com.microsoft.teams2"])
    try await waitUntil { detection.wakeAt == 40000 && runtime.detectionSleeper.asleep == [20000] }
    runtime.detectionClock.ms = 40000; runtime.detectionSleeper.wakeAll()
    try await waitUntil { runtime.microphoneWatch.asked.count == 1 }
    var finished = false
    let quitting = Task { let allowed = await settleBeforeQuit(runtime: runtime) { Issue.record("asked about My notes"); return .quitAnyway }; finished = true; return allowed }
    try await waitUntil { runtime.recording.state != .recording }
    runtime.microphoneWatch.answer(.holding(["com.microsoft.teams2"]))
    try await waitUntil { finished }
    #expect(await quitting.value && runtime.recording.state == .idle && runtime.recording.lastID == zoom)
    #expect(try await runtime.recording.store.load(zoom).header.status == .processing && runtime.recording.store.readStop(zoom) == .none)
}
