@testable import DeliaAudio
import CoreAudio
import Darwin
import Foundation
import Synchronization
import Testing

/// The audio server's process objects, held by the test: which exist, who they are and which run input. A notification
/// fires its listeners as the real server's does; nothing runs unless the test fires one. Like the real server, it
/// holds no reference to a listener: it keeps only its address, so a listener the watch lets go of is gone.
private final class FakeProcesses: ProcessAudio, @unchecked Sendable {
    private struct Listening { let object: AudioObjectID; let selector: AudioObjectPropertySelector; weak var listener: ProcessListener? }
    private let lock = NSLock()
    private var list: [AudioObjectID] = []
    private var names: [AudioObjectID: (String, pid_t)] = [:]
    private var input: Set<AudioObjectID> = []
    private var listeners: [Listening] = []
    /// Each object's failure for reads, registrations and removals: `kAudioHardwareBadObjectError` for one that vanished.
    private var failing: [AudioObjectID: OSStatus] = [:]
    private var failingRemoval: [AudioObjectID: OSStatus] = [:]
    private var failingIdentity: [AudioObjectID: OSStatus] = [:]
    func set(_ list: [AudioObjectID], names: [AudioObjectID: (String, pid_t)] = [:], input: Set<AudioObjectID>) {
        lock.withLock { self.list = list; self.names.merge(names) { $1 }; self.input = input }
    }
    /// From now on, `object`'s reads and registrations fail with `status`.
    func fail(_ object: AudioObjectID, _ status: OSStatus) { lock.withLock { failing[object] = status } }
    /// From now on, reading `object`'s identity fails with `status`, or with nil reads it again.
    func failIdentity(_ object: AudioObjectID, _ status: OSStatus?) { lock.withLock { failingIdentity[object] = status } }
    /// From now on, removing a listener from `object` fails with `status`; the listener stays registered.
    func failRemoval(_ object: AudioObjectID, _ status: OSStatus) { lock.withLock { failingRemoval[object] = status } }
    /// The server restarts: those processes are gone, it forgets every listener on them, or with `everyListener` every
    /// listener at all, and the restart's listeners there were hear of it.
    func restart(everyListener: Bool = false) {
        let hearing: [ProcessListener] = lock.withLock {
            let hearing = listeners.filter { $0.object == system && $0.selector == restarted }.compactMap(\.listener)
            for listening in listeners where listening.object != system { failing[listening.object] = kAudioHardwareBadObjectError }
            listeners.removeAll { everyListener || $0.object != system }
            return hearing
        }
        for listener in hearing { listener.fire() }
    }
    var listened: [AudioObjectID] { lock.withLock { listeners.map(\.object).sorted() } }
    func listener(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> ProcessListener? {
        lock.withLock { listeners.first { $0.object == object && $0.selector == selector }?.listener }
    }
    func fire(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        for listening in lock.withLock({ listeners.filter { $0.object == object && $0.selector == selector } }) { listening.listener?.fire() }
    }

    func processes() throws -> [AudioObjectID] {
        try lock.withLock {
            if let status = failing[system] { throw HALFailure(status: status) }
            return list
        }
    }
    func identity(_ process: AudioObjectID) throws -> (bundleID: String, pid: pid_t)? {
        try lock.withLock {
            if let status = failingIdentity[process] { throw HALFailure(status: status) }
            return names[process].map { ($0.0, $0.1) }
        }
    }
    func runsInput(_ process: AudioObjectID) throws -> Bool {
        try lock.withLock {
            if let status = failing[process] { throw HALFailure(status: status) }
            return input.contains(process)
        }
    }
    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) throws {
        try lock.withLock {
            if let status = failing[object] { throw HALFailure(status: status) }
            listeners.append(Listening(object: object, selector: selector, listener: listener))
        }
    }
    func unlisten(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) -> OSStatus {
        lock.withLock {
            if let status = failingRemoval[object] { return status }
            // Only the very listener that was added comes off, as with the real server.
            let before = listeners.count
            listeners.removeAll { $0.object == object && $0.selector == selector && $0.listener === listener }
            return listeners.count < before ? noErr : kAudioHardwareBadObjectError
        }
    }
}

/// Waits until the watch's queue has run everything sent to it so far.
private func settle(_ watch: MicrophoneWatch) { watch.queue.sync {} }

private final class Told: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [[String]?] = []
    func append(_ value: [String]?) { lock.withLock { values.append(value) } }
    var all: [[String]?] { lock.withLock { values } }
}

private let system = AudioObjectID(kAudioObjectSystemObject)
private let input = kAudioProcessPropertyIsRunningInput, list = kAudioHardwarePropertyProcessObjectList
private let restarted = kAudioHardwarePropertyServiceRestarted

// spec: detection R1 R7
@Test func theWatchListensToEachProcessAndTellsOnlyItsChanges() {
    let fake = FakeProcesses(), told = Told()
    // Delia's own process and one that will not say who it is are never listened to, even while they run input.
    fake.set([10, 11, 12], names: [10: ("us.zoom.xos", 100), 11: ("cloud.lazarev.delia", 200)], input: [11, 12])
    let watch = MicrophoneWatch(audio: fake, own: 200) { told.append($0) }
    settle(watch)
    #expect(told.all == [[]] && fake.listened == [system, system, 10])
    fake.set([10, 11, 12], input: [10, 11, 12]); fake.fire(10, input); settle(watch)
    #expect(told.all == [[], ["us.zoom.xos"]])
    fake.fire(10, input); settle(watch)
    #expect(told.all.count == 2, "nothing changed, so nothing is told")
    // A process that comes is listened to, and one that goes no longer.
    fake.set([10, 13], names: [13: ("com.google.Chrome.helper", 300)], input: [10, 13]); fake.fire(system, list); settle(watch)
    #expect(told.all.last == ["com.google.Chrome.helper", "us.zoom.xos"] && fake.listened == [system, system, 10, 13])
    fake.set([13], input: [13]); fake.fire(system, list); settle(watch)
    #expect(told.all.last == ["com.google.Chrome.helper"] && fake.listened == [system, system, 13])
    // Stop takes every listener away: nothing is told after it.
    watch.stop(); settle(watch)
    #expect(fake.listened.isEmpty && told.all.count == 4)
}

// spec: detection R7
@Test func aWatchTheAudioServerRefusesSaysSoOnceAndListensToNothing() {
    let fake = FakeProcesses(), told = Told()
    fake.fail(system, kAudioHardwareNotRunningError)
    let refused = MicrophoneWatch(audio: fake, own: 1) { told.append($0) }
    settle(refused)
    #expect(told.all == [nil] && fake.listened.isEmpty)
    // A process list that cannot be read later ends the watch the same way.
    let later = FakeProcesses(), toldLater = Told()
    later.set([10], names: [10: ("us.zoom.xos", 100)], input: [10])
    let watch = MicrophoneWatch(audio: later, own: 1) { toldLater.append($0) }
    settle(watch)
    later.fail(system, kAudioHardwareNotRunningError); later.fire(system, list); settle(watch)
    #expect(toldLater.all == [["us.zoom.xos"], nil] && later.listened.isEmpty)
    watch.stop(); settle(watch)
    #expect(toldLater.all.count == 2)
}

// A process that vanished (the server's `kAudioHardwareBadObjectError`) no longer holds the microphone; any other
// failure to read a process or to listen to it ends the watch as a refused one, and never reads as letting go.
// spec: detection R1 R7
@Test func aVanishedProcessLetsGoButAnyOtherFailureEndsTheWatch() {
    let fake = FakeProcesses(), told = Told()
    fake.set([10, 11], names: [10: ("us.zoom.xos", 100), 11: ("com.google.Chrome.helper", 110)], input: [10, 11])
    let watch = MicrophoneWatch(audio: fake, own: 1) { told.append($0) }
    settle(watch)
    #expect(told.all == [["com.google.Chrome.helper", "us.zoom.xos"]])
    // Zoom vanishes before the list says so: it holds nothing, and the watch goes on.
    fake.fail(10, kAudioHardwareBadObjectError); fake.fire(11, input); settle(watch)
    #expect(told.all.last == ["com.google.Chrome.helper"])
    // A new process that vanishes before it is listened to is left out; the watch goes on.
    fake.set([10, 11, 12], names: [12: ("com.tinyspeck.slackmacgap", 120)], input: [10, 11, 12]); fake.fail(12, kAudioHardwareBadObjectError)
    fake.fire(system, list); settle(watch)
    #expect(told.all.count == 2 && fake.listened.contains(11))
    // Chrome's input can't be read, for another reason: the watch ends and says so, it does not let go.
    fake.fail(11, kAudioHardwareUnspecifiedError); fake.fire(11, input); settle(watch)
    #expect(told.all.last == .some(nil) && told.all.count == 3 && fake.listened.isEmpty)

    let other = FakeProcesses(), toldOther = Told()
    other.set([10], names: [10: ("us.zoom.xos", 100)], input: [10])
    let refused = MicrophoneWatch(audio: other, own: 1) { toldOther.append($0) }
    settle(refused)
    // A new process that can't be listened to, for another reason than vanishing, ends the watch the same way.
    other.set([10, 13], names: [13: ("com.google.Chrome.helper", 130)], input: [10, 13]); other.fail(13, kAudioHardwareIllegalOperationError)
    other.fire(system, list); settle(refused)
    #expect(toldOther.all == [["us.zoom.xos"], nil] && other.listened.isEmpty)
}

// The server may call a listener until its removal is confirmed, so one whose removal fails is kept alive for good,
// and one removed is let go with the watch.
// spec: detection R7
@Test func aListenerWhoseRemovalFailsIsKeptAliveAndOneRemovedIsLetGo() {
    let fake = FakeProcesses(), told = Told()
    fake.set([10], names: [10: ("us.zoom.xos", 100)], input: [10])
    weak var processListener: ProcessListener?, listListener: ProcessListener?
    let queue: DispatchQueue
    do {
        let watch = MicrophoneWatch(audio: fake, own: 1) { told.append($0) }
        settle(watch); queue = watch.queue
        processListener = fake.listener(10, input); listListener = fake.listener(system, list)
        #expect(processListener != nil && listListener != nil)
        fake.failRemoval(10, kAudioHardwareUnspecifiedError)
        watch.stop(); settle(watch)
    }
    #expect(processListener != nil, "its removal failed, so the server may still call it")
    #expect(listListener == nil, "removed, so let go")
    fake.fire(10, input); queue.sync {}
    #expect(told.all == [["us.zoom.xos"]], "a kept listener tells nothing once the watch is gone")
}

// After the audio server restarts, its processes and the listeners on them are gone: the watch listens again from the
// start, to the processes there are now.
// spec: detection R7
@Test func aRestartOfTheAudioServerRebuildsTheWatch() {
    let fake = FakeProcesses(), told = Told()
    fake.set([10], names: [10: ("us.zoom.xos", 100)], input: [10])
    let watch = MicrophoneWatch(audio: fake, own: 1) { told.append($0) }
    settle(watch)
    #expect(told.all == [["us.zoom.xos"]] && fake.listened == [system, system, 10])
    // The server keeps the listeners on its own object: listened to again, never twice.
    fake.set([20], names: [20: ("us.zoom.xos", 100)], input: [])
    fake.restart(); settle(watch)
    #expect(told.all.last == [] && fake.listened == [system, system, 20])
    fake.set([20], input: [20]); fake.fire(20, input); settle(watch)
    #expect(told.all.last == ["us.zoom.xos"])
    watch.stop(); settle(watch)
    #expect(fake.listened.isEmpty)
}

// A restart may take every listener with it, the restart's own too: each restart is heard and listened to again, so the
// watch still follows its processes after a second one.
// spec: detection R7
@Test func twoRestartsThatDropEveryListenerLeaveTheWatchFollowing() {
    let fake = FakeProcesses(), told = Told()
    fake.set([10], names: [10: ("us.zoom.xos", 100)], input: [10])
    let watch = MicrophoneWatch(audio: fake, own: 1) { told.append($0) }
    settle(watch)
    fake.set([20], names: [20: ("us.zoom.xos", 100)], input: [])
    fake.restart(everyListener: true); settle(watch)
    #expect(told.all == [["us.zoom.xos"], []] && fake.listened == [system, system, 20])
    fake.set([30], names: [30: ("us.zoom.xos", 100)], input: [30])
    fake.restart(everyListener: true); settle(watch)
    #expect(told.all.last == ["us.zoom.xos"] && fake.listened == [system, system, 30])
    fake.set([30], input: []); fake.fire(30, input); settle(watch)
    #expect(told.all.last == [])
    watch.stop(); settle(watch)
    #expect(fake.listened.isEmpty)
}

// A listener the server keeps over a restart but will not remove may still be registered, so listening again would
// double it: the watch ends as a refused one instead, telling nil once, and a later restart wakes nothing.
// spec: detection R7
@Test func aRestartWhoseListenersCannotBeRemovedEndsTheWatch() {
    let fake = FakeProcesses(), told = Told()
    fake.set([10], names: [10: ("us.zoom.xos", 100)], input: [10])
    let watch = MicrophoneWatch(audio: fake, own: 1) { told.append($0) }
    settle(watch)
    fake.failRemoval(system, kAudioHardwareUnspecifiedError)
    fake.set([20], names: [20: ("us.zoom.xos", 100)], input: [20])
    fake.restart(); settle(watch)
    #expect(told.all == [["us.zoom.xos"], nil])
    #expect(fake.listened == [system, system], "the server's own listeners stay as they were, never doubled, and no process is listened to")
    fake.restart(); settle(watch)
    #expect(told.all.count == 2 && fake.listened == [system, system])
}

/// The answer of a fresh read, kept for the test.
private final class Answer: Sendable {
    private let value = Mutex<FreshRead?>(nil)
    func set(_ read: FreshRead) { value.withLock { $0 = read } }
    var read: FreshRead? { value.withLock { $0 } }
}
/// The watch's fresh read, once its queue has answered it.
private func freshRead(_ watch: MicrophoneWatch) -> FreshRead? {
    let answer = Answer()
    watch.recheck { answer.set($0) }
    settle(watch)
    return answer.read
}

// The fresh read asks the server afresh: a process whose list notification the watch never had is read all the same, and the
// watch itself still knows nothing of it.
// spec: detection R5
@Test func aRecheckFindsANewProcessThatHadNoListNotification() {
    let fake = FakeProcesses(), told = Told()
    fake.set([10], names: [10: ("us.zoom.xos", 100)], input: [])
    let watch = MicrophoneWatch(audio: fake, own: 1) { told.append($0) }
    settle(watch)
    fake.set([10, 11], names: [11: ("com.google.Chrome.helper", 110)], input: [10, 11]) // no notification fires
    #expect(freshRead(watch) == .holding(["com.google.Chrome.helper", "us.zoom.xos"]))
    #expect(told.all == [[]] && fake.listened == [system, system, 10], "the watch told nothing and listens to nothing new")
    watch.stop(); settle(watch)
}

// An identity the server would not give when the watch met the process is read again by the fresh read, which names it; the
// watch still leaves it out.
// spec: detection R5
@Test func aRecheckReadsAnIdentityTheWatchCouldNot() {
    let fake = FakeProcesses(), told = Told()
    fake.set([10, 11], names: [10: ("us.zoom.xos", 100), 11: ("com.google.Chrome.helper", 110)], input: [11])
    fake.failIdentity(11, kAudioHardwareUnspecifiedError)
    let watch = MicrophoneWatch(audio: fake, own: 1) { told.append($0) }
    settle(watch)
    #expect(told.all == [[]] && fake.listened == [system, system, 10])
    fake.failIdentity(11, nil)
    #expect(freshRead(watch) == .holding(["com.google.Chrome.helper"]))
    #expect(told.all == [[]] && fake.listened == [system, system, 10])
    watch.stop(); settle(watch)
}

// A process that vanishes while the fresh read runs, at its identity or its input, is left out, as the watch leaves it out.
// spec: detection R5
@Test func aProcessThatVanishesDuringTheReadIsLeftOut() {
    let fake = FakeProcesses()
    fake.set([10, 11, 12], names: [10: ("us.zoom.xos", 100), 11: ("com.google.Chrome.helper", 110), 12: ("com.tinyspeck.slackmacgap", 120)],
             input: [10, 11, 12])
    let watch = MicrophoneWatch(audio: fake, own: 1) { _ in }
    settle(watch)
    fake.fail(10, kAudioHardwareBadObjectError); fake.failIdentity(11, kAudioHardwareBadObjectError)
    #expect(freshRead(watch) == .holding(["com.tinyspeck.slackmacgap"]))
    watch.stop(); settle(watch)
}

// Delia's own process and one with no bundle id are left out, as the watch leaves them out; any other failed read, of the list,
// an identity or an input, fails the whole read.
// spec: detection R5
@Test func aProcessWithNoBundleIdIsLeftOutAndAFailedIdentityFailsTheRead() {
    let fake = FakeProcesses()
    fake.set([10, 11, 12, 13], names: [10: ("us.zoom.xos", 100), 11: ("cloud.lazarev.delia", 200), 12: ("", 300)], input: [10, 11, 12, 13])
    let watch = MicrophoneWatch(audio: fake, own: 200) { _ in }
    settle(watch)
    #expect(freshRead(watch) == .holding(["us.zoom.xos"]))
    fake.failIdentity(13, kAudioHardwareUnspecifiedError)
    #expect(freshRead(watch) == .failed)
    fake.failIdentity(13, nil); fake.fail(10, kAudioHardwareIllegalOperationError)
    #expect(freshRead(watch) == .failed)
    fake.fail(system, kAudioHardwareNotRunningError)
    #expect(freshRead(watch) == .failed)
    watch.stop(); settle(watch)
}

// The fresh read changes nothing of the watch: the same server, read with and without fresh reads between its notifications,
// gives the same reports, byte for byte, and the same listeners; an identity that recovers and that only a fresh read saw
// brings no report.
// spec: detection R5
@Test func aRecheckChangesNothingOfTheWatch() {
    func run(rechecks: Bool) -> (told: [[String]?], listened: [AudioObjectID], reads: [FreshRead?]) {
        let fake = FakeProcesses(), told = Told()
        var reads: [FreshRead?] = []
        fake.set([10, 11], names: [10: ("us.zoom.xos", 100), 11: ("com.google.Chrome.helper", 110)], input: [10])
        fake.failIdentity(11, kAudioHardwareUnspecifiedError)
        let watch = MicrophoneWatch(audio: fake, own: 1) { told.append($0) }
        settle(watch)
        func between() { if rechecks { reads.append(freshRead(watch)) } }
        between()
        fake.failIdentity(11, nil); fake.set([10, 11], input: [10, 11]); between()
        fake.fire(10, input); settle(watch); between()
        fake.set([10, 11, 12], names: [12: ("com.tinyspeck.slackmacgap", 120)], input: [11, 12]); between()
        fake.fire(system, list); settle(watch); between()
        fake.set([12], input: []); fake.fire(system, list); settle(watch); between()
        let listened = fake.listened
        watch.stop(); settle(watch)
        return (told.all, listened, reads)
    }
    let plain = run(rechecks: false), checked = run(rechecks: true)
    #expect(checked.told == plain.told && checked.listened == plain.listened)
    #expect(plain.told == [["us.zoom.xos"], ["com.tinyspeck.slackmacgap"], []] && plain.listened == [system, system, 12])
    #expect(checked.reads == [.failed, .holding(["com.google.Chrome.helper", "us.zoom.xos"]),
                              .holding(["com.google.Chrome.helper", "us.zoom.xos"]), .holding(["com.google.Chrome.helper", "com.tinyspeck.slackmacgap"]),
                              .holding(["com.google.Chrome.helper", "com.tinyspeck.slackmacgap"]), .holding([])])
}
