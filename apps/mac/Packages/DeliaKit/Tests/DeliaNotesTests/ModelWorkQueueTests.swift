// Model setup work (docs/specs/setup.md R21, R22): downloads one set at a time, the note's engine first, a set ready
// only after its verified installation and its first load, a failure that waits for Retry, and a diarizer that never
// loads while a recording runs. Fakes report through continuations; nothing waits on a wall clock.
import Foundation
import Testing
import Synchronization
import DeliaCore
@testable import DeliaSpeech
@testable import DeliaNotes

/// A door a fake waits at until the test opens it. A cancelled waiter goes on, so a test's time limit ends a deadlock.
actor Door {
    private var open=false,waiters:[UUID:CheckedContinuation<Void,Never>]=[:]
    func wait() async {
        let id=UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation {c in if open || Task.isCancelled {c.resume()} else {waiters[id]=c}}
        } onCancel:{Task {await self.leave(id)}}
    }
    /// Waits through a cancel too, as a native decode already running does.
    func hold() async {if open {return};await withCheckedContinuation {waiters[UUID()]=$0}}
    private func leave(_ id:UUID) {waiters.removeValue(forKey:id)?.resume()}
    func release() {open=true;let all=waiters.values;waiters=[:];for w in all {w.resume()}}
}
/// Yields until `condition` holds, and stops when the test's time limit cancels it.
func until(isolation:isolated (any Actor)? = #isolation,_ condition:() async->Bool) async throws {
    while !(await condition()) {try Task.checkCancellation();await Task.yield()}
}
private actor Events {
    private(set) var list:[String]=[]
    func add(_ value:String) {list.append(value)}
}
private final class Blank:SpeechEngine,Sendable {
    let chunkPlan=ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)
    func decode(_ samples:[Float],at offset:Double) async->[TimedWord]? {[]}
}
private func name(_ state:ModelState)->String {
    switch state {case .queued:"queued";case .downloading:"downloading";case .loading:"loading";case .ready:"ready";case .failed:"failed"}
}

@Suite(.timeLimit(.minutes(1))) struct ModelWorkQueueTests {
    // spec: setup R22
    @Test func currentEngineDownloadsBeforeOptionalSets() async throws {
        let events=Events(),held=Door(),done=Door(),first=Mutex(true)
        let models=ModelWorkQueue(download:{set in
            await events.add("download:"+set)
            if set=="diarizer",first.withLock({let was=$0;$0=false;return was}) {await held.wait();try Task.checkCancellation()}
        },load:{set in await events.add("load:"+set)},cancelDownload:{set in await events.add("cancel:"+set);await held.release()},
        changed:{set,_,state in if state == .ready {await events.add("ready:"+set);if set=="diarizer" {await done.release()}}})
        await models.request("diarizer")
        try await until{await events.list.contains("download:diarizer")}
        // The note's engine, asked for by setup, takes the only slot from the optional transfer, which waits and then
        // starts again.
        await models.request("parakeet");await models.prioritize("parakeet");await done.wait()
        #expect(await events.list==["download:diarizer","cancel:diarizer","download:parakeet","load:parakeet","ready:parakeet",
            "download:diarizer","load:diarizer","ready:diarizer"])
    }
    // spec: setup R22
    @Test func aNoteDoesNotFetchASetSetupDidNotAskFor() async throws {
        let events=Events(),held=Door(),done=Door()
        let models=ModelWorkQueue(download:{set in await events.add("download:"+set);if set=="diarizer" {await held.wait()}},
            load:{_ in},cancelDownload:{set in await events.add("cancel:"+set)},
            changed:{set,_,state in if state == .ready,set=="diarizer" {await done.release()}})
        await models.request("diarizer");try await until{await events.list.contains("download:diarizer")}
        // The engine's steps were skipped, or it failed and waits for Retry: a recording note does not fetch it.
        await models.prioritize("parakeet");await held.release();await done.wait()
        for _ in 0..<1000 {await Task.yield()}
        #expect(await events.list==["download:diarizer"])
    }
    // spec: setup R21
    @Test func installedButLoadFailedIsNotReady() async throws {
        let pool=DecoderPool(plans:["engine":Blank().chunkPlan],factory:{_ in throw SpeechError.loadFailed("fixture")})
        let loader=ModelLoader(pool:pool,minimum:{_ in 4800},isDiarizer:{_ in false},firstDiarizerLoad:{_ in})
        let states=Events(),finished=Door(),runs=Mutex(0)
        let queue=TranscriptionQueue(run:{_ in runs.withLock{$0+=1}},failed:{_,_ in},unavailable:{_,_ in 0})
        let models=ModelWorkQueue(download:{_ in},load:{try await loader.load($0)},cancelDownload:{_ in},changed:{set,generation,state in
            await states.add(name(state))
            if state == .ready {await queue.modelReady(ModelReady(set:set,generation:generation))}
            if case .failed = state {await finished.release()}
        })
        await queue.enqueue(PendingTranscription(id:"1",revision:0,engineSet:"engine"))
        await models.request("engine");await finished.wait()
        // Installed alone is not ready: the failed first load leaves the note waiting.
        #expect(await states.list==["downloading","loading","failed"])
        #expect(runs.withLock{$0}==0);#expect(await pool.admission.occupancy().isEmpty)
    }
    // spec: setup R14 R21 R22
    @Test func retryDownloadResumesAndThenLoads() async throws {
        let downloads=Mutex(0),loads=Mutex(0),failed=Door(),ready=Door()
        let models=ModelWorkQueue(download:{_ in
            if downloads.withLock({$0+=1;return $0})==1 {throw URLError(.networkConnectionLost)}
        },load:{_ in loads.withLock{$0+=1}},cancelDownload:{_ in},changed:{_,_,state in
            if case .failed = state {await failed.release()}
            if state == .ready {await ready.release()}
        })
        await models.request("engine");await failed.wait()
        for _ in 0..<1000 {await Task.yield()}
        // No reconnect loop: the failure waits for the Retry click.
        #expect(downloads.withLock{$0}==1);#expect(loads.withLock{$0}==0)
        await models.request("engine");await ready.wait()
        #expect(downloads.withLock{$0}==2);#expect(loads.withLock{$0}==1)
    }
    // spec: recording R33 setup R21
    @Test func optionalDownloadCannotLoadDiarizerDuringRecording() async throws {
        let admission=ModelAdmission(),downloaded=Door(),loaded=Mutex(0)
        await admission.recordingChanged(true)
        let pool=DecoderPool(admission:admission,plans:["ultra":Blank().chunkPlan],factory:{_ in Blank()})
        let loader=ModelLoader(pool:pool,minimum:{_ in 4800},isDiarizer:{_ in true},firstDiarizerLoad:{_ in loaded.withLock{$0+=1}})
        let models=ModelWorkQueue(download:{_ in await downloaded.release()},load:{try await loader.load($0)},cancelDownload:{_ in},changed:{_,_,_ in})
        await models.request("diarizer");await downloaded.wait()
        let live=try await pool.acquire("ultra",priority:.userInitiated,live:true)
        #expect(loaded.withLock{$0}==0)
        #expect(await admission.occupancy()==[.asr("ultra",live:true)])
        await pool.release(live);#expect(loaded.withLock{$0}==0)
        await admission.recordingChanged(false)
        for _ in 0..<10000 {if loaded.withLock({$0})==1 {break};await Task.yield()}
        #expect(loaded.withLock{$0}==1)
    }
}
