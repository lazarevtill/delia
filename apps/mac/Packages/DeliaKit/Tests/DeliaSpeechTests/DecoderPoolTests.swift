// The decoder pool (Mac design 4): one engine per key shared by every lease, its decodes one at a time, and every
// lease, permit and engine gone once the last lease is released.
import Foundation
import Testing
import Synchronization
import DeliaCore
@testable import DeliaSpeech

private final class Probe:Sendable {
    struct Value:Sendable {var loads=0,alive=0,entered=0,running=0,mostRunning=0}
    let state=Mutex(Value())
}
private actor Door {
    private var open=false,waiters:[CheckedContinuation<Void,Never>]=[]
    func wait() async {if open {return};await withCheckedContinuation{waiters.append($0)}}
    func release() {open=true;let all=waiters;waiters=[];for w in all {w.resume()}}
}
private let probePlans=["ultra":ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)]
private final class ProbeEngine:SpeechEngine,Sendable {
    let probe:Probe,door:Door,result:[TimedWord]?
    let chunkPlan=ChunkPlan(maxSamples:16000,quietWindow:160,search:1600)
    init(_ probe:Probe,door:Door,result:[TimedWord]?=[]) {
        self.probe=probe;self.door=door;self.result=result;probe.state.withLock{$0.loads+=1;$0.alive+=1}
    }
    deinit {probe.state.withLock{$0.alive-=1}}
    func decode(_ samples:[Float],at offset:Double) async->[TimedWord]? {
        probe.state.withLock{$0.entered+=1;$0.running+=1;$0.mostRunning=max($0.mostRunning,$0.running)}
        await door.wait()
        probe.state.withLock{$0.running-=1}
        return result
    }
}
private func until(_ condition:@Sendable()async->Bool) async throws {
    let clock=ContinuousClock(),deadline=clock.now.advanced(by:.seconds(5))
    while !(await condition()) {
        try #require(clock.now<deadline,"condition within 5 s")
        try await Task.sleep(for:.milliseconds(1))
    }
}

// spec: recording R33
@Test(.timeLimit(.minutes(1))) func poolSharesOneEngineAndSerializesItsDecodes() async throws {
    let probe=Probe(),door=Door(),pool=DecoderPool(plans:probePlans,factory:{_ in ProbeEngine(probe,door:door)})
    let live=try await pool.acquire("ultra",priority:.userInitiated,live:true)
    let final=try await pool.acquire("ultra",priority:.utility)
    #expect(await pool.leaseCount==2);#expect(probe.state.withLock{$0.loads}==1)
    let first=Task {try await pool.decode(live,[0.1],at:0,priority:.userInitiated)}
    try await until{probe.state.withLock{$0.entered}==1}
    let second=Task {try await pool.decode(final,[0.1],at:1,priority:.utility)}
    try await Task.sleep(for:.milliseconds(50)) // the second call has had time to reach the engine, were it not serialized
    #expect(probe.state.withLock{$0.entered}==1)
    await door.release()
    _=try await first.value;_=try await second.value
    #expect(probe.state.withLock{$0.mostRunning}==1)
    await pool.release(final)
    #expect(probe.state.withLock{$0.alive}==1,"the live lease still holds the engine")
    await pool.release(live);await pool.release(live)
    #expect(await pool.leaseCount==0);#expect(await pool.admission.occupancy().isEmpty)
    #expect(probe.state.withLock{$0.alive}==0)
    await #expect(throws:CancellationError.self) {try await pool.decode(live,[0.1],at:0,priority:.utility)}
}
// spec: recording R33; spec: speech R6
@Test(.timeLimit(.minutes(1))) func failedOrCancelledAcquisitionLeavesNothing() async throws {
    let missing=DecoderPool(plans:probePlans,factory:{_ in throw SpeechError.modelMissing("ultra")})
    await #expect(throws:ModelAvailabilityError.unavailable("ultra")) {try await missing.acquire("ultra",priority:.utility)}
    let broken=DecoderPool(plans:probePlans,factory:{_ in throw SpeechError.loadFailed("reason")})
    await #expect(throws:ModelAvailabilityError.loadFailed("ultra")) {try await broken.acquire("ultra",priority:.utility)}
    for pool in [missing,broken] {#expect(await pool.leaseCount==0);#expect(await pool.admission.occupancy().isEmpty)}
    // Waiting behind the diarizer, then cancelled: no engine is ever loaded.
    let probe=Probe(),door=Door(),pool=DecoderPool(plans:probePlans,factory:{_ in ProbeEngine(probe,door:door)})
    let diarizer=try await pool.admission.acquire(.diarizer("set"))
    let waiting=Task {try await pool.acquire("ultra",priority:.utility)}
    try await until{await pool.admission.waitingCount==1}
    waiting.cancel()
    await #expect(throws:CancellationError.self) {try await waiting.value}
    await pool.admission.release(diarizer)
    #expect(probe.state.withLock{$0.loads}==0);#expect(await pool.leaseCount==0);#expect(await pool.admission.occupancy().isEmpty)
}
// spec: speech R2
@Test(.timeLimit(.minutes(1))) func anEngineWhosePlanDiffersFromThePoolsNeverLoads() async throws {
    let probe=Probe(),door=Door()
    let pool=DecoderPool(plans:["ultra":ChunkPlan(maxSamples:8000,quietWindow:160,search:1600)],factory:{_ in ProbeEngine(probe,door:door)})
    #expect(pool.plan("ultra")?.maxSamples==8000);#expect(pool.plan("other")==nil)
    await #expect(throws:LiveRuleError.config) {try await pool.acquire("ultra",priority:.utility)}
    await #expect(throws:LiveRuleError.config) {try await pool.acquire("other",priority:.utility)}
    #expect(await pool.leaseCount==0);#expect(await pool.admission.occupancy().isEmpty)
    #expect(probe.state.withLock{$0.alive}==0)
}
// spec: speech R3
@Test(.timeLimit(.minutes(1))) func warmUpWithNoResultIsALoadFailure() async throws {
    let probe=Probe(),door=Door(),pool=DecoderPool(plans:probePlans,factory:{_ in ProbeEngine(probe,door:door,result:nil)})
    await door.release()
    await #expect(throws:ModelAvailabilityError.loadFailed("ultra")) {try await pool.warm("ultra",minimum:4800)}
    #expect(probe.state.withLock{$0.entered}==1);#expect(await pool.leaseCount==0);#expect(probe.state.withLock{$0.alive}==0)
}
