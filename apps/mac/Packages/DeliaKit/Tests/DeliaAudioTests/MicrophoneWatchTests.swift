@testable import DeliaAudio
import CoreAudio
import Darwin
import Foundation
import Testing

/// The audio server's process objects, held by the test: which exist, who they are and which run input. A notification
/// fires its listeners as the real server's does; nothing runs unless the test fires one.
private final class FakeProcesses: ProcessAudio, @unchecked Sendable {
    private struct Listening { let object: AudioObjectID; let selector: AudioObjectPropertySelector; let listener: ProcessListener }
    private let lock = NSLock()
    private var list: [AudioObjectID] = []
    private var names: [AudioObjectID: (String, pid_t)] = [:]
    private var input: Set<AudioObjectID> = []
    private var listeners: [Listening] = []
    private var refuseListening = false, refuseReading = false
    func set(_ list: [AudioObjectID], names: [AudioObjectID: (String, pid_t)] = [:], input: Set<AudioObjectID>) {
        lock.withLock { self.list = list; self.names.merge(names) { $1 }; self.input = input }
    }
    func refuse(listening: Bool = false, reading: Bool = false) { lock.withLock { refuseListening = listening; refuseReading = reading } }
    var listened: [AudioObjectID] { lock.withLock { listeners.map(\.object).sorted() } }
    func fire(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        for listening in lock.withLock({ listeners.filter { $0.object == object && $0.selector == selector } }) { listening.listener.fire() }
    }

    func processes() throws -> [AudioObjectID] {
        try lock.withLock {
            if refuseReading { throw HALFailure(status: kAudioHardwareNotRunningError) }
            return list
        }
    }
    func identity(_ process: AudioObjectID) -> (bundleID: String, pid: pid_t)? { lock.withLock { names[process].map { ($0.0, $0.1) } } }
    func runsInput(_ process: AudioObjectID) -> Bool { lock.withLock { input.contains(process) } }
    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) throws {
        try lock.withLock {
            if refuseListening { throw HALFailure(status: kAudioHardwareNotRunningError) }
            listeners.append(Listening(object: object, selector: selector, listener: listener))
        }
    }
    func unlisten(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) {
        // Only the very listener that was added comes off, as with the real server.
        lock.withLock { listeners.removeAll { $0.object == object && $0.selector == selector && $0.listener === listener } }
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

// spec: detection R1 R7
@Test func theWatchListensToEachProcessAndTellsOnlyItsChanges() {
    let fake = FakeProcesses(), told = Told()
    // Delia's own process and one that will not say who it is are never listened to, even while they run input.
    fake.set([10, 11, 12], names: [10: ("us.zoom.xos", 100), 11: ("cloud.lazarev.delia", 200)], input: [11, 12])
    let watch = MicrophoneWatch(audio: fake, own: 200) { told.append($0) }
    settle(watch)
    #expect(told.all == [[]] && fake.listened == [system, 10])
    fake.set([10, 11, 12], input: [10, 11, 12]); fake.fire(10, input); settle(watch)
    #expect(told.all == [[], ["us.zoom.xos"]])
    fake.fire(10, input); settle(watch)
    #expect(told.all.count == 2, "nothing changed, so nothing is told")
    // A process that comes is listened to, and one that goes no longer.
    fake.set([10, 13], names: [13: ("com.google.Chrome.helper", 300)], input: [10, 13]); fake.fire(system, list); settle(watch)
    #expect(told.all.last == ["com.google.Chrome.helper", "us.zoom.xos"] && fake.listened == [system, 10, 13])
    fake.set([13], input: [13]); fake.fire(system, list); settle(watch)
    #expect(told.all.last == ["com.google.Chrome.helper"] && fake.listened == [system, 13])
    // Stop takes every listener away: nothing is told after it.
    watch.stop(); settle(watch)
    #expect(fake.listened.isEmpty && told.all.count == 4)
}

// spec: detection R7
@Test func aWatchTheAudioServerRefusesSaysSoOnceAndListensToNothing() {
    let fake = FakeProcesses(), told = Told()
    fake.refuse(listening: true)
    let refused = MicrophoneWatch(audio: fake, own: 1) { told.append($0) }
    settle(refused)
    #expect(told.all == [nil] && fake.listened.isEmpty)
    // A process list that cannot be read later ends the watch the same way.
    let later = FakeProcesses(), toldLater = Told()
    later.set([10], names: [10: ("us.zoom.xos", 100)], input: [10])
    let watch = MicrophoneWatch(audio: later, own: 1) { toldLater.append($0) }
    settle(watch)
    later.refuse(reading: true); later.fire(system, list); settle(watch)
    #expect(toldLater.all == [["us.zoom.xos"], nil] && later.listened.isEmpty)
    watch.stop(); settle(watch)
    #expect(toldLater.all.count == 2)
}
