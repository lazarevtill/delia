// Which processes hold the microphone, for meeting detection (docs/specs/detection.md R1, R7): the audio server's
// process objects and, on each, whether it runs input, named by its bundle id. Event-driven: one listener on the process
// list and one on each process's input, and nothing runs between their notifications. Every call to the audio server
// runs on the watch's own serial queue, never on the caller's thread; nothing here opens a device or reads audio.

import CoreAudio
import Darwin
import Dispatch
import Foundation
import os

/// One listener: what the audio server's notification wakes, on the watch's queue. The server is given the C function
/// `listenerWoke` and this object's address, so the same pair always removes it again; the watch keeps the object for
/// its whole life.
public final class ProcessListener: Sendable {
    let queue: DispatchQueue
    let woke: @Sendable () -> Void
    init(queue: DispatchQueue, woke: @escaping @Sendable () -> Void) { self.queue = queue; self.woke = woke }
    /// The notification: only hands the work to the watch's queue.
    public func fire() { queue.async(execute: woke) }
}
private func listenerWoke(_ object: AudioObjectID, _ count: UInt32, _ addresses: UnsafePointer<AudioObjectPropertyAddress>,
                          _ context: UnsafeMutableRawPointer?) -> OSStatus {
    if let context { Unmanaged<ProcessListener>.fromOpaque(context).takeUnretainedValue().fire() }
    return noErr
}

/// The audio server's process objects as the watch asks about them: `HALProcesses` asks the real one, a test a fake.
public protocol ProcessAudio: Sendable {
    /// `kAudioHardwarePropertyProcessObjectList`.
    func processes() throws -> [AudioObjectID]
    /// The process's bundle id and pid, nil when the server will not give them.
    func identity(_ process: AudioObjectID) -> (bundleID: String, pid: pid_t)?
    /// `kAudioProcessPropertyIsRunningInput`; false when it cannot be read.
    func runsInput(_ process: AudioObjectID) -> Bool
    /// Fires `listener` each time `selector` of `object` changes, until `unlisten` with the same listener.
    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) throws
    func unlisten(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener)
}

/// The real audio server.
public struct HALProcesses: ProcessAudio {
    public init() {}
    public func processes() throws -> [AudioObjectID] {
        try halArray(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, scope: kAudioObjectPropertyScopeGlobal)
    }
    public func identity(_ process: AudioObjectID) -> (bundleID: String, pid: pid_t)? {
        guard let pid = try? halRead(process, kAudioProcessPropertyPID, initial: pid_t(-1)),
              let id: CFString = try? halRead(process, kAudioProcessPropertyBundleID, initial: "" as CFString) else { return nil }
        return (id as String, pid)
    }
    public func runsInput(_ process: AudioObjectID) -> Bool {
        ((try? halRead(process, kAudioProcessPropertyIsRunningInput, initial: UInt32(0))) ?? 0) != 0
    }
    public func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        try halCheck(AudioObjectAddPropertyListener(object, &address, listenerWoke, Unmanaged.passUnretained(listener).toOpaque()))
    }
    public func unlisten(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        // A process already gone took its listener with it.
        _ = AudioObjectRemovePropertyListener(object, &address, listenerWoke, Unmanaged.passUnretained(listener).toOpaque())
    }
}

/// Watches which processes run input and tells `changed` their bundle ids, sorted, at the start and at each change;
/// Delia's own process (`own`) never counts, nor one that will not say who it is (R1). A watch the audio server refuses
/// is logged and told as nil, and then watches nothing. `stop` ends it; nothing is told after.
public final class MicrophoneWatch: @unchecked Sendable {
    // The state below `queue` is touched only on it.
    private let audio: any ProcessAudio
    private let own: pid_t
    private let changed: @Sendable ([String]?) -> Void
    let queue = DispatchQueue(label: "meeting-detection")
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "detection")
    private var listChanged: ProcessListener!
    private var inputChanged: ProcessListener!
    /// The processes whose input is listened to, by bundle id.
    private var named: [AudioObjectID: String] = [:]
    /// Delia's own process and those without a name: never listened to.
    private var unnamed: Set<AudioObjectID> = []
    private var listening = false
    private var told: [String]?
    private var stopped = false

    public init(audio: any ProcessAudio = HALProcesses(), own: pid_t = getpid(), changed: @escaping @Sendable ([String]?) -> Void) {
        self.audio = audio; self.own = own; self.changed = changed
        listChanged = ProcessListener(queue: queue) { [weak self] in self?.refresh() }
        inputChanged = ProcessListener(queue: queue) { [weak self] in self?.tell() }
        queue.async { self.start() }
    }
    public func stop() { queue.async { self.end() } }

    private func start() {
        guard !stopped else { return }
        do { try audio.listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, listChanged) }
        catch { return refused(error) }
        listening = true
        refresh()
    }
    /// The process list changed: new processes are listened to, gone ones no longer.
    private func refresh() {
        guard !stopped else { return }
        let now: [AudioObjectID]
        do { now = try audio.processes() } catch { return refused(error) }
        let current = Set(now)
        for (process, _) in named where !current.contains(process) {
            audio.unlisten(process, kAudioProcessPropertyIsRunningInput, inputChanged); named[process] = nil
        }
        unnamed.formIntersection(current)
        for process in now where named[process] == nil && !unnamed.contains(process) {
            guard let identity = audio.identity(process), identity.pid != own, !identity.bundleID.isEmpty else { unnamed.insert(process); continue }
            // One that cannot be listened to is gone already; the next list says so.
            guard (try? audio.listen(process, kAudioProcessPropertyIsRunningInput, inputChanged)) != nil else { continue }
            named[process] = identity.bundleID
        }
        tell()
    }
    /// Tells the processes running input, when they changed.
    private func tell() {
        guard !stopped else { return }
        let holding = named.filter { audio.runsInput($0.key) }.map(\.value).sorted()
        guard holding != told else { return }
        told = holding
        changed(holding)
    }
    private func refused(_ error: Error) {
        log.error("meeting-detection-watch-failed \(halStatus(error) ?? 0, privacy: .public)")
        end()
        changed(nil)
    }
    private func end() {
        guard !stopped else { return }
        stopped = true
        if listening { audio.unlisten(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, listChanged) }
        for process in named.keys { audio.unlisten(process, kAudioProcessPropertyIsRunningInput, inputChanged) }
        named = [:]; unnamed = []; listening = false
    }
}
