// Which processes hold the microphone, for meeting detection (docs/specs/detection.md R1, R5, R7): the audio server's
// process objects and, on each, whether it runs input, named by its bundle id. Event-driven: one listener on the process
// list and one on each process's input, and nothing runs between their notifications; a fresh read of its own is made only
// when asked, for a stop at a call's end (R5). Every call to the audio server runs on the watch's own serial queue, never on
// the caller's thread; nothing here opens a device or reads audio.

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
    /// The process's bundle id and pid, nil for one with no bundle id; a read the server refuses throws, with
    /// `kAudioHardwareBadObjectError` for a process that vanished.
    func identity(_ process: AudioObjectID) throws -> (bundleID: String, pid: pid_t)?
    /// `kAudioProcessPropertyIsRunningInput`; a process that vanished throws `kAudioHardwareBadObjectError`.
    func runsInput(_ process: AudioObjectID) throws -> Bool
    /// Fires `listener` each time `selector` of `object` changes, until `unlisten` with the same listener.
    func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) throws
    /// The server's status: `noErr` once removed, `kAudioHardwareBadObjectError` for an object that vanished.
    func unlisten(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) -> OSStatus
}

/// The real audio server.
public struct HALProcesses: ProcessAudio {
    public init() {}
    public func processes() throws -> [AudioObjectID] {
        try halArray(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, scope: kAudioObjectPropertyScopeGlobal)
    }
    public func identity(_ process: AudioObjectID) throws -> (bundleID: String, pid: pid_t)? {
        let pid = try halRead(process, kAudioProcessPropertyPID, initial: pid_t(-1))
        let id: CFString = try halRead(process, kAudioProcessPropertyBundleID, initial: "" as CFString)
        return (id as String).isEmpty ? nil : (id as String, pid)
    }
    public func runsInput(_ process: AudioObjectID) throws -> Bool {
        try halRead(process, kAudioProcessPropertyIsRunningInput, initial: UInt32(0)) != 0
    }
    public func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        try halCheck(AudioObjectAddPropertyListener(object, &address, listenerWoke, Unmanaged.passUnretained(listener).toOpaque()))
    }
    public func unlisten(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ listener: ProcessListener) -> OSStatus {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectRemovePropertyListener(object, &address, listenerWoke, Unmanaged.passUnretained(listener).toOpaque())
    }
}

/// What a fresh read found (detection R5): the bundle ids of the processes running input now, sorted, or a read that failed.
public enum FreshRead: Sendable, Equatable { case holding([String]), failed }

/// Watches which processes run input and tells `changed` their bundle ids, sorted, at the start and at each change;
/// Delia's own process (`own`) never counts, nor one that will not say who it is, or whose identity cannot be read (R1). A process that vanished holds
/// nothing. A watch the audio server refuses, or any other failure to read or listen, is logged and told as nil once,
/// and then it watches nothing; it never reads as the microphone let go. After the server restarts, it listens again
/// from the start. `stop` ends it; nothing is told after.
public final class MicrophoneWatch: @unchecked Sendable {
    // The state below `queue` is touched only on it.
    private let audio: any ProcessAudio
    private let own: pid_t
    private let changed: @Sendable ([String]?) -> Void
    let queue = DispatchQueue(label: "meeting-detection")
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "detection")
    private var restartListener: ProcessListener!
    private var listChanged: ProcessListener!
    private var inputChanged: ProcessListener!
    /// The processes whose input is listened to, by bundle id.
    private var named: [AudioObjectID: String] = [:]
    /// Delia's own process and those without a name: never listened to.
    private var unnamed: Set<AudioObjectID> = []
    private var listeningRestart = false, listeningList = false
    private var told: [String]?
    private var stopped = false

    public init(audio: any ProcessAudio = HALProcesses(), own: pid_t = getpid(), changed: @escaping @Sendable ([String]?) -> Void) {
        self.audio = audio; self.own = own; self.changed = changed
        restartListener = ProcessListener(queue: queue) { [weak self] in self?.restarted() }
        listChanged = ProcessListener(queue: queue) { [weak self] in self?.refresh() }
        inputChanged = ProcessListener(queue: queue) { [weak self] in self?.tell() }
        queue.async { self.start() }
    }
    public func stop() { queue.async { self.end() } }
    /// R5: a read of its own, on the watch's queue: the process list, each process's identity and its input, read now, and
    /// answered once. It touches none of the watch's state, adds no listener and tells `changed` nothing, so the watch's
    /// reports stay as they are. A process that vanished meanwhile is left out, as is Delia's own and one with no bundle
    /// id; any other failed read fails the answer.
    public func recheck(_ answer: @escaping @Sendable (FreshRead) -> Void) {
        queue.async { [audio, own] in answer(Self.read(audio, own: own)) }
    }
    private static func read(_ audio: any ProcessAudio, own: pid_t) -> FreshRead {
        let vanished = { (error: Error) in halStatus(error) == kAudioHardwareBadObjectError }
        do {
            var holding: [String] = []
            for process in try audio.processes() {
                do {
                    guard let identity = try audio.identity(process), identity.pid != own, !identity.bundleID.isEmpty else { continue }
                    if try audio.runsInput(process) { holding.append(identity.bundleID) }
                } catch where vanished(error) { continue }
            }
            return .holding(holding.sorted())
        } catch { return .failed }
    }

    private func start() {
        guard !stopped else { return }
        do { try audio.listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyServiceRestarted, restartListener) }
        catch { return refused(error) }
        listeningRestart = true
        build()
    }
    /// Listens to the process list and to each process's input, from nothing.
    private func build() {
        do { try audio.listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, listChanged) }
        catch { return refused(error) }
        listeningList = true
        refresh()
    }
    /// The server restarted: its processes are gone, and any listener may be, the restart's own too. Each is removed,
    /// whether it is still there or not, and listened to again, so none is ever doubled. A removal the server does not
    /// confirm may leave its listener registered, so listening again could double it: the watch ends as a refused one.
    private func restarted() {
        guard !stopped else { return }
        let cleared = teardown()
        let status = audio.unlisten(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyServiceRestarted, restartListener)
        guard removed(status, restartListener), cleared else { return refused(HALFailure(status: status == noErr ? kAudioHardwareUnspecifiedError : status)) }
        listeningRestart = false
        start()
    }
    /// The process list changed: new processes are listened to, gone ones no longer.
    private func refresh() {
        guard !stopped else { return }
        let now: [AudioObjectID]
        do { now = try audio.processes() } catch { return refused(error) }
        let current = Set(now)
        for (process, _) in named where !current.contains(process) {
            removed(audio.unlisten(process, kAudioProcessPropertyIsRunningInput, inputChanged), inputChanged); named[process] = nil
        }
        unnamed.formIntersection(current)
        for process in now where named[process] == nil && !unnamed.contains(process) {
            guard let identity = try? audio.identity(process), identity.pid != own, !identity.bundleID.isEmpty else { unnamed.insert(process); continue }
            do { try audio.listen(process, kAudioProcessPropertyIsRunningInput, inputChanged) }
            catch where vanished(error) { continue } // the next list leaves it out
            catch { return refused(error) }
            named[process] = identity.bundleID
        }
        tell()
    }
    /// Tells the processes running input, when they changed.
    private func tell() {
        guard !stopped else { return }
        var holding: [String] = []
        for (process, name) in named {
            do { if try audio.runsInput(process) { holding.append(name) } }
            catch where vanished(error) { continue }
            catch { return refused(error) }
        }
        holding.sort()
        guard holding != told else { return }
        told = holding
        changed(holding)
    }
    private func vanished(_ error: Error) -> Bool { halStatus(error) == kAudioHardwareBadObjectError }
    private func refused(_ error: Error) {
        log.error("meeting-detection-watch-failed \(halStatus(error) ?? 0, privacy: .public)")
        end()
        changed(nil)
    }
    /// Removes the list's and the processes' listeners; whether the server confirmed every removal.
    @discardableResult private func teardown() -> Bool {
        var confirmed = true
        if listeningList {
            confirmed = removed(audio.unlisten(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, listChanged), listChanged)
        }
        for process in named.keys { confirmed = removed(audio.unlisten(process, kAudioProcessPropertyIsRunningInput, inputChanged), inputChanged) && confirmed }
        named = [:]; unnamed = []; listeningList = false
        return confirmed
    }
    private func end() {
        guard !stopped else { return }
        stopped = true
        teardown()
        if listeningRestart { removed(audio.unlisten(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyServiceRestarted, restartListener), restartListener) }
        listeningRestart = false
    }
    /// Whether the removal is confirmed: done, or the listener or its object no longer there. A listener the server may
    /// still call is kept alive for good, so the call never reaches freed memory; it only wakes a watch that is gone.
    @discardableResult private func removed(_ status: OSStatus, _ listener: ProcessListener) -> Bool {
        guard status != noErr, status != kAudioHardwareBadObjectError else { return true }
        log.error("meeting-detection-unlisten-failed \(status, privacy: .public)")
        _ = Unmanaged.passRetained(listener)
        return false
    }
}
