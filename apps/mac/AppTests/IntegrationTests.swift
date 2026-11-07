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
