import Foundation
import Testing

private func presence() throws -> PresenceConfig {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try JSONDecoder().decode(PresenceConfig.self, from: Data(contentsOf: root.appending(path: "shared/config/presence.json")))
}

/// Records each wait; a wait ends only when the test releases it, and throws when its task is cancelled.
@MainActor private final class Waits {
    private(set) var durations: [Duration] = []
    private(set) var cancelled = 0
    private var released: Set<Int> = []
    func release(_ index: Int) { released.insert(index) }
    func sleep(_ duration: Duration) async throws {
        durations.append(duration)
        let index = durations.count - 1
        do { while !released.contains(index) { try await Task.sleep(for: .milliseconds(1)) } }
        catch { cancelled += 1; throw error }
    }
}

/// A monotonic clock the test moves by hand.
@MainActor private final class Ticks {
    private let origin = ContinuousClock.now
    var elapsed = Duration.zero
    func now() -> ContinuousClock.Instant { origin + elapsed }
}

@MainActor private func until(_ condition: () -> Bool) async {
    for _ in 0..<2000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
}

private let start = Date(timeIntervalSinceReferenceDate: 1000)

// docs/brand/motion.md, Mac mascot view: blinks at rest and while a recording is open, only while she is visible with
// motion; never while the ready check turns
@Test func blinksAreAllowedOnlyWhileVisibleAndMovingAndNeverWhenReady() {
    for state in [MascotState.idle, .listening(level: 0.3), .paused] {
        #expect(blinkAllowed(state, visible: true, reduceMotion: false))
        #expect(!blinkAllowed(state, visible: false, reduceMotion: false) && !blinkAllowed(state, visible: true, reduceMotion: true))
    }
    #expect(!blinkAllowed(.ready(since: start), visible: true, reduceMotion: false))
}

// docs/brand/motion.md, Mac mascot view: one blink at a time, cancelled when she is hidden
@MainActor @Test func aBlinkRunsWhileRecordingAndIsCancelledWhenItsStateEnds() async throws {
    let p = try presence(), waits = Waits(), ticks = Ticks(), motion = MascotMotion(sleep: waits.sleep, clock: ticks.now)
    defer { motion.stop() }
    func update(_ state: MascotState, visible: Bool = true, at seconds: Double) {
        ticks.elapsed = .seconds(seconds)
        motion.update(state, visible: visible, reduceMotion: false, presence: p, now: start.addingTimeInterval(seconds))
    }
    update(.idle, visible: false, at: 0)
    #expect(!motion.scheduled)
    update(.listening(level: 0.2), at: 1)
    await until { waits.durations.count == 1 }
    #expect(waits.durations.count == 1 && (Duration.milliseconds(p.blinkMinMs)...Duration.milliseconds(p.blinkMaxMs)).contains(waits.durations[0]))
    update(.listening(level: 0.6), at: 2) // a new level keeps the pending blink
    waits.release(0)
    await until { motion.blinking }
    #expect(motion.blinking && waits.durations.count == 2 && waits.durations[1] == .milliseconds(p.blinkMs))
    update(.idle, visible: false, at: 3) // the window closes as the recording ends, while her eyes are closed
    #expect(!motion.blinking && !motion.scheduled)
    await until { waits.cancelled == 1 }
    #expect(waits.cancelled == 1)

    update(.paused, at: 4)
    #expect(motion.scheduled)
    update(.paused, visible: false, at: 5)
    #expect(!motion.scheduled)
    update(.ready(since: start.addingTimeInterval(6)), visible: false, at: 6) // a completed ready schedules nothing
    #expect(!motion.scheduled && !motion.blinking)
}

// docs/brand/motion.md, Mac mascot view: the turn ends when the check lands, and then nothing is scheduled
@MainActor @Test func theReadyTurnLandsAtTheCheckAndThenNothingIsScheduled() async throws {
    let p = try presence(), waits = Waits(), ticks = Ticks(), motion = MascotMotion(sleep: waits.sleep, clock: ticks.now)
    defer { motion.stop() }
    let ready = MascotState.ready(since: start)
    motion.update(ready, visible: true, reduceMotion: false, presence: p, now: start.addingTimeInterval(0.25))
    #expect(motion.spinning(ready, visible: true, reduceMotion: false) && motion.scheduled)
    await until { waits.durations.count == 1 }
    #expect(waits.durations == [.milliseconds(p.readyCheckMs - 250)])
    waits.release(0)
    await until { motion.landed == start }
    #expect(motion.landed == start && !motion.scheduled && !motion.spinning(ready, visible: true, reduceMotion: false))

    let hidden = start.addingTimeInterval(10)
    motion.update(.ready(since: hidden), visible: false, reduceMotion: false, presence: p, now: hidden)
    #expect(motion.landed == hidden && !motion.scheduled && waits.durations.count == 1)
}

// docs/brand/motion.md, Mac mascot view: at most waveFps redraws a second, and the newest held level is the one drawn
@MainActor @Test func theWaveRedrawsAtMostWaveFpsAndDrawsTheNewestLevel() async throws {
    let p = try presence(), waits = Waits(), ticks = Ticks(), motion = MascotMotion(sleep: waits.sleep, clock: ticks.now)
    defer { motion.stop() }
    let frame = 1 / Double(p.waveFps)
    func listen(_ level: Float, at seconds: Double) {
        ticks.elapsed = .seconds(seconds)
        motion.update(.listening(level: level), visible: true, reduceMotion: false, presence: p)
    }
    listen(0.2, at: 0)
    #expect(motion.level == 0.2 && motion.pose(.listening(level: 0.9)) == .listening(level: 0.2))
    listen(0.5, at: frame / 3)
    listen(0.7, at: frame * 2 / 3)
    #expect(motion.level == 0.2)
    await until { waits.durations.contains { $0 < .milliseconds(100) } }
    let held = waits.durations.indices.filter { waits.durations[$0] < .milliseconds(100) }
    #expect(held.count == 1 && waits.durations[held[0]] <= .seconds(frame))
    ticks.elapsed = .seconds(frame)
    waits.release(held[0])
    await until { motion.level == 0.7 }
    #expect(motion.level == 0.7)
    listen(0.9, at: 1) // a frame later: at once
    #expect(motion.level == 0.9)
    ticks.elapsed = .seconds(2)
    motion.update(.paused, visible: true, reduceMotion: false, presence: p)
    #expect(motion.level == 0)
}

// docs/brand/motion.md, Mac mascot view: Reduce Motion stops the wave, the turn and the blink
@MainActor @Test func reduceMotionDrawsNoWaveNoTurnAndSchedulesNothing() throws {
    let p = try presence(), waits = Waits(), ticks = Ticks(), motion = MascotMotion(sleep: waits.sleep, clock: ticks.now)
    defer { motion.stop() }
    motion.update(.listening(level: 0.8), visible: true, reduceMotion: true, presence: p, now: start)
    #expect(motion.level == 0 && motion.pose(.listening(level: 0.8)) == .listening(level: 0) && !motion.scheduled)
    motion.update(.ready(since: start), visible: true, reduceMotion: true, presence: p, now: start)
    #expect(motion.landed == start && !motion.spinning(.ready(since: start), visible: true, reduceMotion: true) && !motion.scheduled)

    // Turned on mid-recording: the blink is cancelled and the wave flattens.
    motion.update(.listening(level: 0.8), visible: true, reduceMotion: false, presence: p, now: start.addingTimeInterval(1))
    #expect(motion.level == 0.8 && motion.scheduled)
    motion.update(.listening(level: 0.8), visible: true, reduceMotion: true, presence: p, now: start.addingTimeInterval(2))
    #expect(motion.level == 0 && !motion.scheduled && !motion.blinking)
}

/// The listening level updates of one test: each moves the fake clock to `ms` and hands her the level.
@MainActor private func listener(_ motion: MascotMotion, _ ticks: Ticks, _ p: PresenceConfig) -> (Float, Int) -> Void {
    { level, ms in
        ticks.elapsed = .milliseconds(ms)
        motion.update(.listening(level: level), visible: true, reduceMotion: false, presence: p)
    }
}
@MainActor private func waveWaits(_ waits: Waits) -> [Int] { waits.durations.indices.filter { waits.durations[$0] < .milliseconds(100) } }

// docs/brand/motion.md, Mac mascot view: a held level drawn late starts its frame when it is drawn
@MainActor @Test func aHeldLevelDrawnLateStartsItsFrameWhenItIsDrawn() async throws {
    let p = try presence(), waits = Waits(), ticks = Ticks(), motion = MascotMotion(sleep: waits.sleep, clock: ticks.now)
    defer { motion.stop() }
    let listen = listener(motion, ticks, p)
    listen(0.2, 0)
    listen(0.5, 10)
    await until { waveWaits(waits).count == 1 }
    // The wake due at the end of the frame (33 ms at 30 fps) comes late, at 100 ms.
    ticks.elapsed = .milliseconds(100)
    waits.release(try #require(waveWaits(waits).first))
    await until { motion.level == 0.5 }
    #expect(motion.level == 0.5)
    listen(0.7, 120) // 20 ms after the late redraw: held
    #expect(motion.level == 0.5)
    await until { waveWaits(waits).count == 2 }
    let second = try #require(waveWaits(waits).last)
    #expect(waits.durations[second] > .milliseconds(13) && waits.durations[second] < .milliseconds(14))
    ticks.elapsed = .milliseconds(134)
    waits.release(second)
    await until { motion.level == 0.7 }
    #expect(motion.level == 0.7)
}

// docs/brand/motion.md, Mac mascot view: a level drawn at once cancels the held redraw it overtakes
@MainActor @Test func aLevelDrawnAtOnceCancelsTheHeldRedrawItOvertakes() async throws {
    let p = try presence(), waits = Waits(), ticks = Ticks(), motion = MascotMotion(sleep: waits.sleep, clock: ticks.now)
    defer { motion.stop() }
    let listen = listener(motion, ticks, p)
    listen(0.2, 0)
    listen(0.5, 10)
    await until { waveWaits(waits).count == 1 }
    let overtaken = try #require(waveWaits(waits).first)
    listen(0.6, 40) // past the frame: drawn at once, before the held redraw has woken
    #expect(motion.level == 0.6)
    await until { waits.cancelled == 1 }
    #expect(waits.cancelled == 1)
    listen(0.7, 50) // within the frame that began at 40 ms: held, with a wait of its own
    await until { waveWaits(waits).count == 2 }
    #expect(waveWaits(waits).count == 2)
    // Even if the overtaken wait ended now, 0.7 must wait for the frame that began at 40 ms.
    ticks.elapsed = .milliseconds(60)
    waits.release(overtaken)
    try await Task.sleep(for: .milliseconds(30))
    #expect(motion.level == 0.6)
    ticks.elapsed = .milliseconds(74)
    waits.release(try #require(waveWaits(waits).last))
    await until { motion.level == 0.7 }
    #expect(motion.level == 0.7)
}
