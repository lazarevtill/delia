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
        try saveSetupState(dir,[("model-parakeet",.done)])
        let setup=try SetupController(dir:dir,config:SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0")),modelSteps:steps)
        setup.modelAvailability("ultra",state:.failed(code))
        #expect(setup.states.first{$0.0=="model-parakeet"}?.1 == .failed(sentence))
    }
}
// spec: setup R13: the progress on Home and the note says what is being done, with the count, not the count alone
@Test @MainActor func theSetupSummarySaysSettingUpDeliaWithTheCount() throws {
    let dir=try tempDir();defer{try? FileManager.default.removeItem(at:dir.root)}
    try saveSetupState(dir,[("os-version",.done),("disk-space",.skipped)])
    let setup=try SetupController(dir:dir,config:SetupConfig(maxParallel:2,minFreeDiskBytes:0,minVersions:.init(macos:"26.0.0")))
    #expect(setupSummaryText(setup)==S.setupSummary("2","4") && setupSummaryText(setup) != S.setupProgress("2","4"))
}
