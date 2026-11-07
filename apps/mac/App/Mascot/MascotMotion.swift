// The mascot's clocks (Mac design 6, docs/brand/motion.md): one blink at a time while a recording is open, the end of
// the ready turn, and the wave's cap of `waveFps` redraws a second. Nothing is scheduled at rest or while she is hidden.

import Foundation
import Observation

enum MascotState: Equatable {
    case idle
    case listening(level: Float)
    case paused
    /// `since` is the moment the spin started; the check appears at `readyCheckMs`.
    case ready(since: Date)
}

/// Whether she may blink: only while visible, with motion allowed, and listening or paused.
func blinkAllowed(_ state: MascotState, visible: Bool, reduceMotion: Bool) -> Bool {
    guard visible, !reduceMotion else { return false }
    switch state {
    case .listening, .paused: return true
    case .idle, .ready: return false
    }
}

@MainActor @Observable final class MascotMotion {
    /// Her eyes are closed.
    private(set) var blinking = false
    /// The `since` of the ready turn whose check has landed; from then on she is still.
    private(set) var landed: Date?
    /// The level the wave draws: the newest one, at most `waveFps` times a second; 0 unless she is listening and moving.
    private(set) var level: Float = 0
    /// Whether any clock is pending.
    var scheduled: Bool { blinkTask != nil || readyTask != nil || waveTask != nil }

    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private var blinkTask: Task<Void, Never>?
    @ObservationIgnored private var readyTask: (since: Date, task: Task<Void, Never>)?
    @ObservationIgnored private var waveTask: Task<Void, Never>?
    @ObservationIgnored private var drawnAt: Date?
    @ObservationIgnored private var waiting: Float?

    init(sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) { self.sleep = sleep }

    /// What the Canvas draws for `state`: the listening level is the held one.
    func pose(_ state: MascotState) -> MascotState { if case .listening = state { .listening(level: level) } else { state } }

    /// The ready turn is the only motion that needs frames.
    func spinning(_ state: MascotState, visible: Bool, reduceMotion: Bool) -> Bool {
        guard visible, !reduceMotion, case .ready(let since) = state else { return false }
        return landed != since
    }

    /// Takes every change of the inputs: keeps what is still due, starts what is newly due and cancels the rest.
    func update(_ state: MascotState, visible: Bool, reduceMotion: Bool, presence: PresenceConfig, now: Date = Date()) {
        if !blinkAllowed(state, visible: visible, reduceMotion: reduceMotion) { cancelBlink() }
        else if blinkTask == nil { scheduleBlink(presence) }

        if case .ready(let since) = state, landed != since {
            if !visible || reduceMotion { cancelReady(); landed = since } // nothing to animate: the still check at once
            else if readyTask?.since != since {
                cancelReady()
                let wait = max(0, presence.readyCheckMs - Int((now.timeIntervalSince(since) * 1000).rounded()))
                readyTask = (since, Task { [weak self, sleep] in
                    do { try await sleep(.milliseconds(wait)) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.landed = since; self.readyTask = nil
                })
            }
        } else { cancelReady() }

        if case .listening(let next) = state, visible, !reduceMotion { take(next, now: now, fps: presence.waveFps) } else { cancelWave() }
    }

    /// The view is gone: nothing stays scheduled.
    func stop() { cancelBlink(); cancelReady(); cancelWave() }

    /// A level within one frame of the last redraw waits for that frame's end, and only the newest waiting one is drawn.
    private func take(_ next: Float, now: Date, fps: Int) {
        guard let frameEnd = drawnAt?.addingTimeInterval(1 / Double(fps)), now < frameEnd else {
            level = next; drawnAt = now; waiting = nil; return
        }
        waiting = next
        guard waveTask == nil else { return }
        waveTask = Task { [weak self, sleep] in
            do { try await sleep(.seconds(frameEnd.timeIntervalSince(now))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if let waiting = self.waiting { self.level = waiting; self.drawnAt = frameEnd; self.waiting = nil }
            self.waveTask = nil
        }
    }
    private func scheduleBlink(_ presence: PresenceConfig) {
        let wait = Duration.milliseconds(Int.random(in: presence.blinkMinMs...presence.blinkMaxMs)), closed = Duration.milliseconds(presence.blinkMs)
        blinkTask = Task { [weak self, sleep] in
            do { try await sleep(wait) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.blinking = true
            do { try await sleep(closed) } catch { return }
            guard !Task.isCancelled else { return }
            self.blinking = false
            self.scheduleBlink(presence)
        }
    }
    private func cancelBlink() {
        blinkTask?.cancel(); blinkTask = nil
        if blinking { blinking = false }
    }
    private func cancelReady() { readyTask?.task.cancel(); readyTask = nil }
    private func cancelWave() {
        waveTask?.cancel(); waveTask = nil; waiting = nil; drawnAt = nil
        if level != 0 { level = 0 }
    }
}
