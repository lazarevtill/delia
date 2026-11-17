import Foundation
import Testing
import DeliaCore
import DeliaAudio
@testable import DeliaSpeech
// spec: recording R33 voice-prints R1 R6; hardware: explicitly opt in, no audio playback.
@Test(.enabled(if:ProcessInfo.processInfo.environment["DELIA_HW_TESTS"]=="1"))
func sherpaAdapterReadsBothReferencesWithLocalWindowsModels() async throws {
    let root=(0..<7).reduce(URL(filePath:#filePath)) {p,_ in p.deletingLastPathComponent()}
    let raw=try Data(contentsOf:root.appending(path:"shared/config/transcription-mac.json"))
    let json=try JSONSerialization.jsonObject(with:raw) as! [String:Any]
    let parameters=try JSONDecoder().decode(DiarizationParameters.self,from:JSONSerialization.data(withJSONObject:json["diarization"]!))
    let manifest=try ModelManifest(json:Data(contentsOf:root.appending(path:"shared/config/models-mac.json")))
    let modelPath=try #require(ProcessInfo.processInfo.environment["DELIA_MODELS_DIR"])
    let engine=SherpaDiarizationEngine(modelsDir:URL(filePath:modelPath),manifest:manifest,set:"diarizer-pyannote3-campplus",parameters:parameters,threads:4,clusterDistance:0.9)
    try await engine.prepare()
    var rows:[[String:Any]]=[]
    for name in ["two-voices","ami-es2004a"] {
        let file=root.appending(path:"shared/fixtures/speech/"+name+".wav"),total=try recordedSampleCount(file)
        let turns=try await engine.diarize(total:total,read:{try readWav(file,offset:$0,count:$1)},progress:{_,_ in})
        #expect(!turns.isEmpty);#expect(turns.compactMap(\.print).allSatisfy{$0.count==192 && $0.allSatisfy(\.isFinite)})
        rows.append(["fixture":name,"turns":turns.map{["speaker":$0.speaker,"start":$0.start,"end":$0.end,"print":$0.print as Any]}])
    }
    if let path=ProcessInfo.processInfo.environment["DELIA_PROBE_OUTPUT"] {
        try JSONSerialization.data(withJSONObject:rows,options:.sortedKeys).write(to:URL(filePath:path))
    }
}
