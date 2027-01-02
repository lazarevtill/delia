// DeliaNet against loopback.py, an HTTP server on 127.0.0.1 started per test, and a strict replay of the shared
// redirect fixture (docs/specs/models.md, sections Rules and Fixtures). No test reaches another host.
import CoreFoundation
import CryptoKit
import Darwin
import Foundation
import Testing
@testable import DeliaNet

private let checkout=(0..<7).reduce(URL(filePath:#filePath)) {p,_ in p.deletingLastPathComponent()}
/// Shared with the webhook's tests.
struct Loopback {
    let root:URL,process:Process,origin:URL
    init() async throws {
        root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        process=Process();process.executableURL=URL(fileURLWithPath:"/usr/bin/env")
        let script=URL(fileURLWithPath:#filePath).deletingLastPathComponent().appending(path:"loopback.py")
        process.arguments=["python3",script.path,root.path];process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
        try process.run()
        let clock=ContinuousClock(),deadline=clock.now.advanced(by:.seconds(5))
        let file=root.appending(path:"port.txt")
        while !FileManager.default.fileExists(atPath:file.path) {
            if !process.isRunning || clock.now>=deadline {if process.isRunning {process.terminate()};throw ModelDownloadError.download}
            try await Task.sleep(for:.milliseconds(10))
        }
        let port=try String(contentsOf:file,encoding:.utf8)
        origin=try #require(URL(string:"http://127.0.0.1:\(port)"))
    }
    // Polls isRunning: waitUntilExit can wait on a run loop that nothing spins.
    func close() {if process.isRunning {process.terminate();while process.isRunning {usleep(10_000)}};try? FileManager.default.removeItem(at:root)}
    /// The lines of one of the server's logs, oldest first; none before its first entry.
    func log(_ name:String) throws -> [[String:Any]] {
        guard let text=try? String(contentsOf:root.appending(path:name),encoding:.utf8) else {return []}
        return try text.split(separator:"\n").map {try #require(JSONSerialization.jsonObject(with:Data($0.utf8)) as? [String:Any])}
    }
    func requests(_ route:String) throws -> [[String:Any]] {try log("requests.jsonl").filter{$0["route"] as? String=="/"+route}}
}
private let body=Data((0..<4096).map{UInt8($0%256)})
private let hash=SHA256.hash(data:body).map{String(format:"%02x",$0)}.joined()
private let config=DownloadConfig(connectSeconds:2,readSeconds:2,redirects:2,bufferBytes:1024,renameAttempts:2,renameRetryMs:1,userAgent:"fixture")
/// A row of `name` fetched from the server's `/route`: the test origin keeps only the last path component.
private func row(_ route:String,name:String?=nil)->DownloadRow {
    DownloadRow(name:name ?? "set/nested/"+route,url:URL(string:"https://huggingface.co/a/resolve/0123456789012345678901234567890123456789/"+route)!,
        sha256:hash,size:4096,license:"MIT",origin:"fixture",allowedRedirectHosts:["huggingface.co"])
}
private func exists(_ url:URL)->Bool {FileManager.default.fileExists(atPath:url.path)}
private func models(_ server:Loopback) throws -> URL {
    let root=server.root.appending(path:"models");try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true);return root
}
/// The paths of this process's open descriptors that contain `marker`.
private func openPaths(containing marker:String)->[String] {
    ((try? FileManager.default.contentsOfDirectory(atPath:"/dev/fd")) ?? []).compactMap{Int32($0)}.compactMap {fd in
        var path=[CChar](repeating:0,count:Int(MAXPATHLEN))
        guard fcntl(fd,F_GETPATH,&path) != -1 else {return nil}
        let text=path.withUnsafeBufferPointer{String(cString:$0.baseAddress!)}
        return text.contains(marker) ? text : nil
    }
}
/// Waits up to five seconds for `condition`; only the tests poll, the downloader never does.
private func eventually(_ condition:() throws -> Bool) async throws -> Bool {
    let clock=ContinuousClock(),deadline=clock.now.advanced(by:.seconds(5))
    while clock.now<deadline {if try condition() {return true};try await Task.sleep(for:.milliseconds(20))}
    return try condition()
}

// spec: models R2 R3 R4 R5 R6
@Test func rangeResumeAndOutsideRedirectAndVerifiedRenameRepair() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=server.root.appending(path:"models")
    try FileManager.default.createDirectory(at:root.appending(path:"set/nested"),withIntermediateDirectories:true)
    let bytes=Data((0..<4096).map{UInt8($0%256)}),hash=SHA256.hash(data:Data((0..<4096).map{UInt8($0%256)})).map{String(format:"%02x",$0)}.joined()
    let config=DownloadConfig(connectSeconds:2,readSeconds:2,redirects:2,bufferBytes:1024,renameAttempts:2,renameRetryMs:1,userAgent:"fixture")
    func row(_ route:String)->DownloadRow {
        DownloadRow(name:"set/nested/"+route,url:URL(string:"https://huggingface.co/a/resolve/0123456789012345678901234567890123456789/"+route)!,
            sha256:hash,size:4096,license:"MIT",origin:"fixture",allowedRedirectHosts:["huggingface.co"])
    }
    let model=row("model"),part=root.appending(path:model.name+".part")
    try bytes.prefix(1536).write(to:part)
    let failing=ModelDownloader(root:root,config:config,testOrigin:server.origin,move:{_,_ in throw ModelDownloadError.rename})
    do {try await failing.install(model);Issue.record("expected rename failure")}catch ModelDownloadError.rename{}
    #expect(try Data(contentsOf:part)==bytes)
    let before=try String(contentsOf:server.root.appending(path:"requests.jsonl"),encoding:.utf8)
    let working=ModelDownloader(root:root,config:config,testOrigin:server.origin,move:{a,b in try FileManager.default.moveItem(at:a,to:b)})
    try await working.install(model)
    #expect(try Data(contentsOf:root.appending(path:model.name))==bytes)
    #expect(try String(contentsOf:server.root.appending(path:"requests.jsonl"),encoding:.utf8)==before)
    #expect(before.contains("bytes=1536-"))
    do {try await working.install(row("redirect"));Issue.record("redirect should fail")}catch ModelDownloadError.redirect{}
    do {try await working.install(row("bad"));Issue.record("checksum should fail")}catch ModelDownloadError.checksum{}
    #expect(!FileManager.default.fileExists(atPath:root.appending(path:"set/nested/bad.part").path))
    do {try await working.install(row("unsolicited"));Issue.record("unsolicited 206 should fail")}catch ModelDownloadError.range{}
    #expect(!FileManager.default.fileExists(atPath:root.appending(path:"set/nested/unsolicited").path))
    let requests=try String(contentsOf:server.root.appending(path:"requests.jsonl"),encoding:.utf8)
    #expect(requests.contains("\"route\": \"/unsolicited\", \"range\": null"))
    let wrong=row("wrong-range"),wrongPart=root.appending(path:wrong.name+".part")
    try bytes.prefix(1536).write(to:wrongPart)
    do {try await working.install(wrong);Issue.record("range should fail")}catch ModelDownloadError.range{}
    #expect(try Data(contentsOf:wrongPart)==bytes.prefix(1536))
}

// spec: models R1 R2 R3 R5
@Test func rangeResumeAndOutsideRedirect() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=try models(server),downloader=ModelDownloader(root:root,config:config,testOrigin:server.origin)
    let model=row("model");try FileManager.default.createDirectory(at:root.appending(path:"set/nested"),withIntermediateDirectories:true)
    try body.prefix(1536).write(to:root.appending(path:model.name+".part"))
    try await downloader.install(model)
    #expect(try Data(contentsOf:root.appending(path:model.name))==body)
    #expect(try server.requests("model").map{$0["range"] as? String}==["bytes=1536-"])
    // An allowed absolute or one-slash relative Location is followed; the test origin serves its last path part.
    for route in ["hop","hop-relative"] {
        try await downloader.install(row(route))
        #expect(try Data(contentsOf:root.appending(path:"set/nested/"+route))==body)
        #expect(try server.requests(route).count==1)
    }
    #expect(try server.requests("model").count==3)
    // Another host, http and a third redirect fail before any request leaves for them.
    for route in ["redirect","hop-http","loop"] {
        do {try await downloader.install(row(route));Issue.record("\(route) should fail")}catch ModelDownloadError.redirect{}
        #expect(!exists(root.appending(path:"set/nested/"+route)))
    }
    #expect(try server.requests("redirect").count==1)
    #expect(try server.requests("hop-http").count==1)
    #expect(try server.requests("loop").count==config.redirects+1)
    #expect(try server.requests("model").count==3)
    // A plain GET: the configured User-Agent, no compression, no language of the user's, and no cookie although
    // every response sets one.
    for request in try server.log("requests.jsonl") {
        let headers=try #require(request["headers"] as? [String:String])
        #expect(headers["User-Agent"]=="fixture")
        #expect(headers["Accept-Encoding"]=="identity")
        #expect(headers["Accept-Language"]=="*")
        #expect(headers.keys.allSatisfy{!["cookie","authorization"].contains($0.lowercased())})
    }
}

// spec: models R5
@Test func wrongRangeNeverAppends() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=try models(server),downloader=ModelDownloader(root:root,config:config,testOrigin:server.origin)
    try FileManager.default.createDirectory(at:root.appending(path:"set/nested"),withIntermediateDirectories:true)
    for route in ["wrong-range","range-end","range-total","range-missing","range-malformed"] {
        let part=root.appending(path:"set/nested/\(route).part")
        try body.prefix(1536).write(to:part)
        do {try await downloader.install(row(route));Issue.record("\(route) should fail")}catch ModelDownloadError.range{}
        #expect(try Data(contentsOf:part)==body.prefix(1536),"\(route)")
        #expect(!exists(root.appending(path:"set/nested/"+route)))
        #expect(try server.requests(route).map{$0["range"] as? String}==["bytes=1536-"])
    }
    // A 206 is accepted only for a Range request.
    do {try await downloader.install(row("unsolicited"));Issue.record("unsolicited 206 should fail")}catch ModelDownloadError.range{}
    #expect(try server.requests("unsolicited").map{$0["range"] is NSNull}==[true])
    #expect(!exists(root.appending(path:"set/nested/unsolicited")))
    #expect(try Data(contentsOf:root.appending(path:"set/nested/unsolicited.part")).isEmpty)
}

// spec: models R5
@Test func ignoredRangeRestartsAtZero() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=try models(server),downloader=ModelDownloader(root:root,config:config,testOrigin:server.origin)
    try FileManager.default.createDirectory(at:root.appending(path:"set/nested"),withIntermediateDirectories:true)
    try body.prefix(1536).write(to:root.appending(path:"set/nested/ignore.part"))
    try await downloader.install(row("ignore"))
    #expect(try Data(contentsOf:root.appending(path:"set/nested/ignore"))==body)
    #expect(!exists(root.appending(path:"set/nested/ignore.part")))
    #expect(try server.requests("ignore").map{$0["range"] as? String}==["bytes=1536-"])
}

// spec: models R3 R5
@Test func range416AndOversizeNeverInstall() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=try models(server),downloader=ModelDownloader(root:root,config:config,testOrigin:server.origin)
    try FileManager.default.createDirectory(at:root.appending(path:"set/nested"),withIntermediateDirectories:true)
    // The retry's Range shows what the failure left: nothing after a 416 or an oversized body, the prefix otherwise.
    let failures:[(String,ModelDownloadError,String?)]=[("once-416",.range,nil),("once-oversize",.response,"bytes=1536-"),("once-chunked-over",.checksum,nil)]
    for (route,expected,retry) in failures {
        let target=root.appending(path:"set/nested/"+route),part=target.appendingPathExtension("part")
        try body.prefix(1536).write(to:part)
        do {try await downloader.install(row(route));Issue.record("\(route) should fail")}
        catch let error as ModelDownloadError {#expect(error==expected,"\(route)")}
        #expect(!exists(target))
        // Staging only ever holds a prefix of the right bytes: a 416 empties it and an oversized body never lands.
        let staged=(try? Data(contentsOf:part)) ?? Data()
        #expect(body.starts(with:staged),"\(route)")
        try await downloader.install(row(route))
        #expect(try Data(contentsOf:target)==body,"\(route)")
        #expect(try server.requests(route).map{$0["range"] as? String}==["bytes=1536-",retry],"\(route)")
    }
}

// spec: models R5
@Test func truncatedTransferResumesAndCancellationCloses() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=try models(server),downloader=ModelDownloader(root:root,config:config,testOrigin:server.origin)
    let truncated=row("once-truncate"),part=root.appending(path:truncated.name+".part")
    do {try await downloader.install(truncated);Issue.record("a cut transfer should fail")}catch ModelDownloadError.download{}
    #expect(try Data(contentsOf:part)==body.prefix(1024))
    try await downloader.install(truncated)
    #expect(try Data(contentsOf:root.appending(path:truncated.name))==body)
    #expect(try server.requests("once-truncate").map{$0["range"] as? String}==[nil,"bytes=1024-"])
    // Cancelling midstream keeps the saved buffer and closes the connection.
    let stalled=row("stall"),(offsets,offset)=AsyncStream.makeStream(of:Int.self)
    let task=Task {try await downloader.install(stalled,progress:{offset.yield($0)})}
    var iterator=offsets.makeAsyncIterator()
    #expect(await iterator.next()==1024)
    await downloader.cancel(stalled.name)
    do {try await task.value;Issue.record("a cancelled transfer should fail")}catch is CancellationError{}
    #expect(try Data(contentsOf:root.appending(path:stalled.name+".part"))==body.prefix(1024))
    #expect(try await eventually{try server.log("closed.jsonl").count==1})
    // A body that stops for readSeconds fails the same way, keeping its prefix.
    let quiet=ModelDownloader(root:root,config:DownloadConfig(connectSeconds:2,readSeconds:1,redirects:2,bufferBytes:1024,renameAttempts:2,renameRetryMs:1,
        userAgent:"fixture"),testOrigin:server.origin)
    let idle=row("stall",name:"set/idle/stall")
    do {try await quiet.install(idle);Issue.record("a stalled body should time out")}catch ModelDownloadError.download{}
    #expect(try Data(contentsOf:root.appending(path:idle.name+".part"))==body.prefix(1024))
    #expect(try await eventually{try server.log("closed.jsonl").count==2})
    #expect(try server.log("closed.jsonl").allSatisfy{$0["closed"] as? Bool==true})
    // A response that does not start within connectSeconds fails, although its body would arrive later.
    let impatient=ModelDownloader(root:root,config:DownloadConfig(connectSeconds:1,readSeconds:10,redirects:2,bufferBytes:1024,renameAttempts:2,renameRetryMs:1,
        userAgent:"fixture"),testOrigin:server.origin)
    do {try await impatient.install(row("late"));Issue.record("a late response should time out")}catch ModelDownloadError.download{}
    #expect(!exists(root.appending(path:"set/nested/late")))
    #expect(openPaths(containing:server.root.lastPathComponent).isEmpty)
}

// spec: models R5
@Test func aStopEndsTheCheckOfAFinishedFileAtOnceKeepingIt() async throws {
    let root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    try FileManager.default.createDirectory(at:root.appending(path:"set"),withIntermediateDirectories:true)
    defer{try? FileManager.default.removeItem(at:root)}
    // A finished file of 4 GB, sparse, so its holes read as zeros and nothing is written; its hash takes seconds.
    let size=4_000_000_000,file=root.appending(path:"set/large")
    #expect(FileManager.default.createFile(atPath:file.path,contents:nil))
    let handle=try FileHandle(forWritingTo:file);try handle.truncate(atOffset:UInt64(size));try handle.close()
    let large=DownloadRow(name:"set/large",url:URL(string:"https://huggingface.co/a/resolve/0123456789012345678901234567890123456789/large")!,
        sha256:String(repeating:"0",count:64),size:size,license:"MIT",origin:"fixture",allowedRedirectHosts:["huggingface.co"])
    // A port nobody listens on: no request leaves this Mac.
    let downloader=ModelDownloader(root:root,config:config,testOrigin:URL(string:"http://127.0.0.1:9")!)
    let task=Task {try await downloader.install(large)}
    try await Task.sleep(for:.milliseconds(200))
    let clock=ContinuousClock(),asked=clock.now
    await downloader.cancel(large.name)
    do {try await task.value;Issue.record("a stopped check should fail")}catch is CancellationError{}
    #expect(clock.now-asked < .seconds(2),"the stop waits for no more than one block of the hash")
    #expect(try FileManager.default.attributesOfItem(atPath:file.path)[.size] as? Int==size,"the file stays")
}

// spec: models R3
@Test func checksumMismatchRemovesPart() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=try models(server),downloader=ModelDownloader(root:root,config:config,testOrigin:server.origin)
    let bad=row("bad"),target=root.appending(path:bad.name),part=target.appendingPathExtension("part")
    do {try await downloader.install(bad);Issue.record("checksum should fail")}catch ModelDownloadError.checksum{}
    #expect(!exists(target) && !exists(part))
    // A resumed file is checked whole: a good prefix does not save a wrong remainder.
    try body.prefix(1536).write(to:part)
    do {try await downloader.install(bad);Issue.record("checksum should fail")}catch ModelDownloadError.checksum{}
    #expect(!exists(target) && !exists(part))
    #expect(try server.requests("bad").map{$0["range"] as? String}==[nil,"bytes=1536-"])
}

// spec: models R4
@Test func verifiedRenameFailureSurvivesRetry() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=try models(server),model=row("model"),part=root.appending(path:model.name+".part")
    let failing=ModelDownloader(root:root,config:config,testOrigin:server.origin,move:{_,_ in throw ModelDownloadError.rename})
    do {try await failing.install(model);Issue.record("expected rename failure")}catch ModelDownloadError.rename{}
    #expect(try Data(contentsOf:part)==body)
    #expect(!exists(root.appending(path:model.name)))
    try await ModelDownloader(root:root,config:config,testOrigin:server.origin).install(model)
    #expect(try Data(contentsOf:root.appending(path:model.name))==body)
    #expect(!exists(part))
    #expect(try server.requests("model").count==1)
}

private actor Recorder {
    var events:[(String,String,Int)]=[],progress:[(Int,Int)]=[]
    func add(_ event:ModelCatalog.Event) {if case let .installed(set,fingerprint,sequence)=event {events.append((set,fingerprint,sequence))}}
    func add(_ done:Int,_ total:Int) {progress.append((done,total))}
}

// spec: models R4 R6
@Test func existingGoodFileAndDamagedSet() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=try models(server),recorder=Recorder()
    let rows=[row("model",name:"set/one/model.bin"),row("model",name:"set/two/deep/model.bin"),row("model",name:"set-b/model.bin"),
              row("model",name:"broken/a"),row("bad",name:"broken/b"),row("delay",name:"joined/a"),row("stall",name:"stalled/a"),
              row("model",name:"between/a"),row("model",name:"between/b")]
    let catalog=try ModelCatalog(json:JSONEncoder().encode(rows),root:root,downloader:ModelDownloader(root:root,config:config,testOrigin:server.origin),
        installed:{await recorder.add($0)})
    let fingerprint=SHA256.hash(data:Data("set/one/model.bin:\(hash)\nset/two/deep/model.bin:\(hash)".utf8)).map{String(format:"%02x",$0)}.joined()
    #expect(await catalog.files(of:"set").map(\.name)==["set/one/model.bin","set/two/deep/model.bin"])
    #expect(await catalog.files(of:"se").isEmpty)
    #expect(try await !catalog.installed(set:"set"))
    #expect(try await !catalog.installed(set:"missing"))
    try await catalog.verifyAndInstall(set:"set",progress:{await recorder.add($0,$1)})
    #expect(try await catalog.installed(set:"set"))
    #expect(try server.requests("model").count==2)
    let first=await recorder.events
    #expect(first.map(\.2)==[1] && first.allSatisfy{$0.0=="set" && $0.1==fingerprint})
    #expect(await recorder.progress.last.map{[$0.0,$0.1]}==[8192,8192])
    #expect(await recorder.progress.map(\.1).allSatisfy{$0==8192})
    // Verified files count toward progress and need no GET.
    try await catalog.verifyAndInstall(set:"set",progress:{await recorder.add($0,$1)})
    #expect(try server.requests("model").count==2)
    #expect(await recorder.events.map{$0.2}==[1,2])
    // A damaged file is fetched again and replaced; its good neighbour is left alone.
    let good=root.appending(path:"set/one/model.bin"),damaged=root.appending(path:"set/two/deep/model.bin")
    let inode=try FileManager.default.attributesOfItem(atPath:good.path)[.systemFileNumber] as? Int
    try Data(repeating:120,count:4096).write(to:damaged)
    #expect(try await catalog.installed(set:"set")) // R6 reads sizes only
    try await catalog.verifyAndInstall(set:"set",progress:{_,_ in})
    #expect(try Data(contentsOf:damaged)==body)
    #expect(try FileManager.default.attributesOfItem(atPath:good.path)[.systemFileNumber] as? Int==inode)
    #expect(try server.requests("model").count==3)
    #expect(await recorder.events.map{$0.2}==[1,2,3])
    // R6: a half set, a symlink or a wrong size is not installed.
    try FileManager.default.removeItem(at:damaged)
    #expect(try await !catalog.installed(set:"set"))
    try FileManager.default.createSymbolicLink(at:damaged,withDestinationURL:good)
    #expect(try await !catalog.installed(set:"set"))
    try FileManager.default.removeItem(at:damaged);try body.prefix(100).write(to:damaged)
    #expect(try await !catalog.installed(set:"set"))
    // A symlinked folder on the path is not installed either, though the file behind it is right.
    let two=root.appending(path:"set/two"),elsewhere=root.appending(path:"elsewhere")
    try FileManager.default.moveItem(at:two,to:elsewhere);try body.write(to:elsewhere.appending(path:"deep/model.bin"))
    try FileManager.default.createSymbolicLink(at:two,withDestinationURL:elsewhere)
    #expect(try await !catalog.installed(set:"set"))
    // A failed set emits nothing and keeps the file that did verify.
    do {try await catalog.verifyAndInstall(set:"broken",progress:{_,_ in});Issue.record("broken should fail")}catch ModelDownloadError.checksum{}
    #expect(try Data(contentsOf:root.appending(path:"broken/a"))==body)
    #expect(try await !catalog.installed(set:"broken"))
    #expect(await recorder.events.count==3)
    // A second request joins the first one's job; cancelling that observer does not cancel the owner.
    let owner=Task {try await catalog.verifyAndInstall(set:"joined",progress:{_,_ in})}
    #expect(try await eventually{try server.requests("delay").count==1})
    let observer=Task {try await catalog.verifyAndInstall(set:"joined",progress:{_,_ in})}
    observer.cancel()
    try await owner.value;try await observer.value
    #expect(try server.requests("delay").count==1)
    let joined=await recorder.events
    #expect(joined.map(\.2)==[1,2,3,4] && joined.last?.0=="joined")
    // Cancelling a set stops its transfer and emits nothing.
    let stalled=Task {try await catalog.verifyAndInstall(set:"stalled",progress:{_,_ in})}
    #expect(try await eventually{try server.requests("stall").count==1})
    await catalog.cancel(set:"stalled")
    do {try await stalled.value;Issue.record("a cancelled set should fail")}catch is CancellationError{}
    #expect(await recorder.events.count==4)
    #expect(try await !catalog.installed(set:"stalled"))
    // Cancelled once its first file is in place, a set starts no other file and emits nothing.
    let before=try server.requests("model").count,firstFile=root.appending(path:"between/a")
    do {
        try await catalog.verifyAndInstall(set:"between",progress:{_,_ in if exists(firstFile) {await catalog.cancel(set:"between")}})
        Issue.record("a set cancelled between files should fail")
    } catch is CancellationError {}
    #expect(try server.requests("model").count==before+1)
    #expect(try Data(contentsOf:firstFile)==body)
    #expect(!exists(root.appending(path:"between/b")))
    #expect(await recorder.events.count==4)
}

// spec: models R6
@Test func cancelInFinalProgressEmitsNothing() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=try models(server),recorder=Recorder()
    let rows=[row("model",name:"solo/model.bin"),row("delay",name:"shared/model.bin")]
    let catalog=try ModelCatalog(json:JSONEncoder().encode(rows),root:root,downloader:ModelDownloader(root:root,config:config,testOrigin:server.origin),
        installed:{await recorder.add($0)})
    // The last file's final report comes after it is in place; a cancel there still cancels the set.
    let solo=root.appending(path:"solo/model.bin")
    do {
        try await catalog.verifyAndInstall(set:"solo",progress:{_,_ in if exists(solo) {await catalog.cancel(set:"solo")}})
        Issue.record("a set cancelled in its final report should fail")
    } catch is CancellationError {}
    #expect(await recorder.events.isEmpty)
    // A request that joined such a set is cancelled with it.
    let shared=root.appending(path:"shared/model.bin")
    let owner=Task {try await catalog.verifyAndInstall(set:"shared",progress:{_,_ in if exists(shared) {await catalog.cancel(set:"shared")}})}
    #expect(try await eventually{try server.requests("delay").count==1})
    let joined=Task {try await catalog.verifyAndInstall(set:"shared",progress:{_,_ in})}
    for task in [owner,joined] {
        do {try await task.value;Issue.record("a cancelled set should fail for every waiter")}catch is CancellationError{}
    }
    #expect(await recorder.events.isEmpty)
}

// spec: models R4 R6
@Test func failedFlushAndInspectionAreErrors() async throws {
    let server=try await Loopback();defer{server.close()}
    let root=try models(server),model=row("model")
    // A folder that cannot be flushed after the rename fails the install; the file is in place and verifies next time.
    let unflushed=ModelDownloader(root:root,config:config,testOrigin:server.origin,syncFolder:{_ in errno=EIO;return -1})
    do {try await unflushed.install(model);Issue.record("a failed folder flush should fail")}catch ModelDownloadError.rename{}
    #expect(try Data(contentsOf:root.appending(path:model.name))==body)
    try await ModelDownloader(root:root,config:config,testOrigin:server.origin).install(model)
    #expect(try server.requests("model").count==1)
    // A path that cannot be inspected is an error, not a missing file.
    let rows=[row("model",name:"locked/inner/model.bin")]
    let catalog=try ModelCatalog(json:JSONEncoder().encode(rows),root:root,downloader:ModelDownloader(root:root,config:config,testOrigin:server.origin),
        installed:{_ in})
    #expect(try await !catalog.installed(set:"locked"))
    let locked=root.appending(path:"locked")
    try FileManager.default.createDirectory(at:locked.appending(path:"inner"),withIntermediateDirectories:true)
    try FileManager.default.setAttributes([.posixPermissions:0],ofItemAtPath:locked.path)
    defer{try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:locked.path)}
    await #expect(throws:ModelDownloadError.path) {try await catalog.installed(set:"locked")}
}

// spec: models R1
@Test func malformedManifestIsAManifestError() async throws {
    let root=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    let downloader=ModelDownloader(root:root,config:config)
    let good=#"{"name":"set/a","url":"https://huggingface.co/a/resolve/0123456789012345678901234567890123456789/a","sha256":"\#(hash)","size":1,"license":"MIT","origin":"o","allowedRedirectHosts":["huggingface.co"]}"#
    // The top level's shape first, then one bad field each, inside a list so decoding reaches that field.
    let shapes=["[{","{}","null","[1]",#"[{"name":"set/a"}]"#]
    let fields=[good.replacingOccurrences(of:#""size":1"#,with:#""size":"1""#),good.replacingOccurrences(of:#","license":"MIT""#,with:""),
        good.replacingOccurrences(of:#""allowedRedirectHosts":["huggingface.co"]"#,with:#""allowedRedirectHosts":"huggingface.co""#),
        good.replacingOccurrences(of:#""url":"https://huggingface.co/a/resolve/0123456789012345678901234567890123456789/a""#,with:#""url":7"#)]
    let manifests=shapes+fields.map{"[\($0)]"}
    for json in manifests {
        #expect(throws:ModelDownloadError.manifest,"\(json)") {_=try ModelCatalog(json:Data(json.utf8),root:root,downloader:downloader,installed:{_ in})}
    }
    _=try ModelCatalog(json:Data("[\(good)]".utf8),root:root,downloader:downloader,installed:{_ in})
    #expect(!exists(root))
}

// spec: models R4 R6
@Test func normalizedDestinationAndStagingPrefixesFailBeforeWrites() throws {
    func row(_ name:String)->DownloadRow {
        DownloadRow(name:name,url:URL(string:"https://huggingface.co/a/resolve/0123456789012345678901234567890123456789/x")!,
        sha256:String(repeating:"a",count:64),size:1,license:"MIT",origin:"fixture",allowedRedirectHosts:["huggingface.co"])
    }
    for pair in [["set/a","set/a/b"],["set/a","set/a.part/b"],["SET/É","set/e\u{301}/b"],["set/A.PART","set/a"]] {
        #expect(throws:ModelDownloadError.manifest){try validateDownloadRows(pair.map(row))}
    }
    try validateDownloadRows([row("set/a"),row("set/ab/b")])
}

// spec: models R1 R4
@Test func nestedPathsRejectAliasesAndSymlinks() async throws {
    let server=try await Loopback();defer{server.close()}
    func named(_ name:String,url:String="https://huggingface.co/a/resolve/0123456789012345678901234567890123456789/model",
               sha256:String=hash,size:Int=4096)->DownloadRow {
        DownloadRow(name:name,url:URL(string:url)!,sha256:sha256,size:size,license:"MIT",origin:"fixture",allowedRedirectHosts:["huggingface.co"])
    }
    let invalid:[[DownloadRow]]=[
        ["../x","set/../x","set/./x","/set/x","set//x","set/","set","set\\x","C:/x","set/a.","set/a ","set/a\u{0}"].map{[named($0)]},
        [[named("set/É"),named("set/e\u{301}")],[named("set/A"),named("set/a")],[named("set/a"),named("set/a.part")]],
        [[named("set/x",url:"http://huggingface.co/a/resolve/0123456789012345678901234567890123456789/x")],
         [named("set/x",url:"https://huggingface.co/a/resolve/main/x")],
         [named("set/x",url:"https://user:secret@huggingface.co/a/resolve/0123456789012345678901234567890123456789/x")],
         [named("set/x",sha256:hash.uppercased())],[named("set/x",sha256:"abc")],[named("set/x",size:0)]],
    ].flatMap{$0}
    let root=try models(server),downloader=ModelDownloader(root:root,config:config,testOrigin:server.origin)
    for rows in invalid {
        #expect(throws:ModelDownloadError.manifest,"\(rows.map(\.name))"){try validateDownloadRows(rows)}
        #expect(throws:ModelDownloadError.manifest,"\(rows.map(\.name))"){
            _=try ModelCatalog(json:JSONEncoder().encode(rows),root:root,downloader:downloader,installed:{_ in})
        }
        if rows.count==1 {do {try await downloader.install(rows[0]);Issue.record("\(rows[0].name) should fail")}catch ModelDownloadError.manifest{}}
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath:root.path).isEmpty)
    // A symlink or other nonregular file anywhere on the path is refused before a write; the outside file is untouched.
    let outside=server.root.appending(path:"outside"),sentinel=outside.appending(path:"model")
    try FileManager.default.createDirectory(at:outside,withIntermediateDirectories:true);try Data("sentinel".utf8).write(to:sentinel)
    try FileManager.default.createSymbolicLink(at:root.appending(path:"parent"),withDestinationURL:outside)
    try FileManager.default.createDirectory(at:root.appending(path:"leaf"),withIntermediateDirectories:true)
    try FileManager.default.createSymbolicLink(at:root.appending(path:"leaf/model"),withDestinationURL:sentinel)
    try FileManager.default.createDirectory(at:root.appending(path:"staging"),withIntermediateDirectories:true)
    try FileManager.default.createSymbolicLink(at:root.appending(path:"staging/model.part"),withDestinationURL:sentinel)
    try FileManager.default.createDirectory(at:root.appending(path:"folder/model"),withIntermediateDirectories:true)
    try FileManager.default.createDirectory(at:root.appending(path:"fifo"),withIntermediateDirectories:true)
    #expect(mkfifo(root.appending(path:"fifo/model").path,0o600)==0)
    for name in ["parent/model","parent/deeper/model","leaf/model","staging/model","folder/model","fifo/model"] {
        do {try await downloader.install(named(name));Issue.record("\(name) should fail")}catch ModelDownloadError.path{}
    }
    let linkedRoot=server.root.appending(path:"linked-models")
    try FileManager.default.createSymbolicLink(at:linkedRoot,withDestinationURL:outside)
    let linked=ModelDownloader(root:linkedRoot,config:config,testOrigin:server.origin)
    do {try await linked.install(named("set/model"));Issue.record("a symlinked root should fail")}catch ModelDownloadError.path{}
    #expect(try Data(contentsOf:sentinel)==Data("sentinel".utf8))
    #expect(try FileManager.default.contentsOfDirectory(atPath:outside.path)==["model"])
    #expect(try server.log("requests.jsonl").isEmpty)
    // The pinned Mac manifest itself passes.
    let manifest=try ModelCatalog(json:Data(contentsOf:checkout.appending(path:"shared/config/models-mac.json")),root:root,downloader:downloader,installed:{_ in})
    #expect(await !manifest.files(of:"parakeet-ultra-coreml").isEmpty)
}

private enum BadFixture: Error {case shape}
private struct J {
    let value:Any
    init(_ value:Any) {self.value=value}
    func object(_ keys:Set<String>) throws -> [String:J] {
        guard let d=value as? [String:Any],Set(d.keys)==keys else {throw BadFixture.shape}
        return d.mapValues(J.init)
    }
    func array() throws -> [J] {guard let a=value as? [Any],!a.isEmpty else {throw BadFixture.shape};return a.map(J.init)}
    func string() throws -> String {guard let s=value as? String else {throw BadFixture.shape};return s}
    func bool() throws -> Bool {guard let n=value as? NSNumber,CFGetTypeID(n)==CFBooleanGetTypeID() else {throw BadFixture.shape};return n.boolValue}
    var null:Bool {value is NSNull}
}
/// Replays `folder`, which must hold exactly `redirects.json`: every key required, `to` a string or null, no list empty.
private func replayRedirects(_ folder:URL) throws {
    let files=try FileManager.default.contentsOfDirectory(atPath:folder.path).filter{$0.hasSuffix(".json")}
    guard files==["redirects.json"] else {throw BadFixture.shape}
    let top=try J(JSONSerialization.jsonObject(with:Data(contentsOf:folder.appending(path:"redirects.json")))).object(["rules","allowedRedirectHosts","hops","hosts"])
    guard try top["rules"]!.array().map({try $0.string()}).allSatisfy((1...6).map{"R\($0)"}.contains) else {throw BadFixture.shape}
    let allowed=try top["allowedRedirectHosts"]!.array().map{try $0.string()}
    for hop in try top["hops"]!.array() {
        let h=try hop.object(["from","location","to"])
        let from=try h["from"]!.string(),location=try h["location"]!.string(),to=try h["to"]!.null ? nil : h["to"]!.string()
        guard let base=URL(string:from) else {throw BadFixture.shape}
        #expect(modelRedirect(from:base,location:location,allowed:allowed)?.absoluteString==to,"\(from) \(location)")
    }
    for host in try top["hosts"]!.array() {
        let h=try host.object(["host","allowed"])
        #expect(try allowedModelHost(h["host"]!.string(),allowed)==h["allowed"]!.bool(),"\(h["host"]!.value)")
    }
}

// spec: models R2
@Test func everyModelRedirectFixture() throws {
    let folder=checkout.appending(path:"shared/fixtures/models")
    try replayRedirects(folder)
    let original=try #require(JSONSerialization.jsonObject(with:Data(contentsOf:folder.appending(path:"redirects.json"))) as? [String:Any])
    var hop=try #require((original["hops"] as? [[String:Any]])?.first)
    func copy(_ change:(inout [String:Any])->Void) throws -> URL {
        let dir=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        var data=original;change(&data)
        try JSONSerialization.data(withJSONObject:data).write(to:dir.appending(path:"redirects.json"))
        return dir
    }
    hop["to"]=nil
    let mutations:[(inout [String:Any])->Void]=[
        {$0["extra"]=1},{$0["hosts"]=nil},{$0["hops"]=[]},{$0["rules"]=["R7"]},{$0["rules"]=[]},{$0["allowedRedirectHosts"]="huggingface.co"},
        {[hop] in $0["hops"]=[hop]},{[hop] in var h=hop;h["to"]=NSNull();h["note"]="x";$0["hops"]=[h]},{[hop] in var h=hop;h["to"]=1;$0["hops"]=[h]},
        {$0["hosts"]=[["host":"hf.co","allowed":1]]},{$0["hosts"]=[["host":"hf.co"]]},
    ]
    for mutate in mutations {
        let dir=try copy(mutate);defer{try? FileManager.default.removeItem(at:dir)}
        #expect(throws:BadFixture.self){try replayRedirects(dir)}
    }
    // Beyond the fixture: a protocol-relative Location to an allowed host and credentials for one are refused too.
    let from=try #require(URL(string:"https://huggingface.co/a"))
    for location in ["//huggingface.co/b","https://user:secret@huggingface.co/b","https://user@huggingface.co/b"] {
        #expect(modelRedirect(from:from,location:location,allowed:["huggingface.co"])==nil,"\(location)")
    }
    let empty=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
    try FileManager.default.createDirectory(at:empty,withIntermediateDirectories:true);defer{try? FileManager.default.removeItem(at:empty)}
    #expect(throws:BadFixture.self){try replayRedirects(empty)}
}

@_silgen_name("objc_autoreleasePoolPush") private func poolPush()->UnsafeMutableRawPointer
@_silgen_name("objc_autoreleasePoolPop") private func poolPop(_ token:UnsafeMutableRawPointer)
/// How many objects `body` leaves in this thread's autorelease pool: the slots between two pool boundaries on one of
/// the runtime's 16 KB pages, measured again when they fall on two pages.
private func leftAutoreleased(_ body:()throws->Void) rethrows->Int {
    for _ in 0..<3 {
        let start=poolPush();defer{poolPop(start)}
        try body()
        let end=poolPush();poolPop(end)
        if UInt(bitPattern:start)>>14==UInt(bitPattern:end)>>14 {return (Int(bitPattern:end)-Int(bitPattern:start))/8-1}
    }
    return .max
}
/// Verifying a model file leaves none of its blocks behind: the launch hashes every installed file again, and a Swift
/// concurrency thread drains its autorelease pool only once it runs out of queued work.
// spec: models R3
@Test func hashingAFileLeavesNoBlockBehind() throws {
    let url=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString),bytes=Data((0..<(64*1024)).map{UInt8(truncatingIfNeeded:$0)})
    try bytes.write(to:url);defer{try? FileManager.default.removeItem(at:url)}
    var digest=""
    let left=try leftAutoreleased {
        let file=try FileHandle(forReadingFrom:url);defer{try? file.close()}
        digest=try sha256Hex(file,bufferBytes:1024)
    }
    #expect(digest==SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined())
    #expect(left<=1,"at most the handle's own object, never one per block")
}

// spec: models R5 R6. A stopped download can be removed without recursively deleting the model folder.
@Test func optionalModelFilesAreCountedAndRemovedByManifestOnly() async throws {
    let server = try await Loopback()
    defer { server.close() }
    let root = try models(server)
    let rows = [row("model", name: "voices/one"), row("model", name: "voices/deep/two"), row("model", name: "other/one")]
    let catalog = try ModelCatalog(json: JSONEncoder().encode(rows), root: root,
        downloader: ModelDownloader(root: root, config: config, testOrigin: server.origin), installed: { _ in })
    #expect(try await catalog.downloadState(set: "voices") == .absent)
    let file = root.appending(path: "voices/deep/two")
    let partial = file.appendingPathExtension("part")
    let extra = root.appending(path: "voices/deep/keep")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let bytes = Data([1])
    try bytes.write(to: partial)
    try bytes.write(to: extra)
    #expect(try await catalog.downloadState(set: "voices") == .partial)
    try await catalog.removeDownloads(set: "voices")
    #expect(try await catalog.downloadState(set: "voices") == .absent)
    #expect(try Data(contentsOf: extra) == bytes)
    try await catalog.verifyAndInstall(set: "voices", progress: { _, _ in })
    try await catalog.verifyAndInstall(set: "other", progress: { _, _ in })
    #expect(try await catalog.downloadState(set: "voices") == .installed)
    try bytes.write(to: file)
    #expect(try await catalog.downloadState(set: "voices") == .partial)
    try await catalog.removeDownloads(set: "voices")
    #expect(try await catalog.downloadState(set: "voices") == .absent)
    #expect(try await catalog.installed(set: "other"))
    #expect(try Data(contentsOf: extra) == bytes)
    await #expect(throws: ModelDownloadError.manifest) { try await catalog.removeDownloads(set: "../other") }

    let real = root.appending(path: "elsewhere")
    try FileManager.default.moveItem(at: file.deletingLastPathComponent(), to: real)
    try FileManager.default.createSymbolicLink(at: file.deletingLastPathComponent(), withDestinationURL: real)
    try bytes.write(to: partial)
    await #expect(throws: ModelDownloadError.path) { try await catalog.removeDownloads(set: "voices") }
    #expect(try Data(contentsOf: partial) == bytes)
    await #expect(throws: ModelDownloadError.path) { try await catalog.downloadState(set: "voices") }
}

// spec: models R5. A stop can reach the catalog before the queued install, or the downloader before the next file.
@Test func aCancelledModelRequestNeverStartsItsNextTransfer() async throws {
    let server = try await Loopback()
    defer { server.close() }
    let root = try models(server)
    let rows = [row("model", name: "voices/one"), row("model", name: "other/two")]
    let downloader = ModelDownloader(root: root, config: config, testOrigin: server.origin)
    let catalog = try ModelCatalog(json: JSONEncoder().encode(rows), root: root, downloader: downloader, installed: { _ in })
    let first = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try await catalog.verifyAndInstall(set: "voices", progress: { _, _ in })
    }
    await #expect(throws: CancellationError.self) { try await first.value }
    let second = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try await downloader.install(rows[1])
    }
    await #expect(throws: CancellationError.self) { try await second.value }
    #expect(try server.requests("model").isEmpty)
}

// spec: models R6. An absent root has no model to repair, even if it disappeared while Settings was open.
@Test func optionalModelFilesAreAbsentBeforeTheRootExists() async throws {
    let server = try await Loopback()
    defer { server.close() }
    let root = server.root.appending(path: "no-models")
    let catalog = try ModelCatalog(json: JSONEncoder().encode([row("model", name: "voices/one")]),
        root: root, downloader: ModelDownloader(root: root, config: config, testOrigin: server.origin), installed: { _ in })
    #expect(try await catalog.downloadState(set: "voices") == .absent)
    try await catalog.removeDownloads(set: "voices")
    #expect(!FileManager.default.fileExists(atPath: root.path))
}
