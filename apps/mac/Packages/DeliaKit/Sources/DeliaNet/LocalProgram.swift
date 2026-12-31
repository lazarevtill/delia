// Spec: docs/specs/summary.md
// The program behind On this Mac (R28's Mac line): llama.cpp's server, started for a request on a free port of 127.0.0.1
// with a key of that start alone, one request at a time, ended after an idle wait (shorter under memory pressure), at once when a call
// starts, and at Remove and Quit, SIGTERM then SIGKILL; a start that fails on the graphics chip is made once more on the
// processor, as every later one is.
import Darwin
import Foundation
import os
import Synchronization

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "local-program")

/// `run` of `shared/config/llama-server-mac.json`.
public struct LocalProgramRun: Sendable, Decodable {
    /// The closed argument list, with `{port}`, `{model}`, `{gpuLayers}` and `{threads}` to fill in.
    public var arguments: [String]
    /// `{gpuLayers}` on the graphics chip; a start on the processor takes 0 and adds `processorArguments`.
    public var gpuLayers: Int, processorArguments: [String]
    public var startSeconds: Double, pollMs: Int, idleSeconds: Double, pressureIdleSeconds: Double, stopSeconds: Double
}

/// Why the program serves no request: it is missing or cannot be run (`program`), the file it writes with is not in place
/// (`file`), it did not start on the processor either (`start`), a call is on or cut the request (`call`), or a stop cut
/// it or came before it (`stopped`).
public enum LocalProgramError: String, Error, Sendable { case program, file, start, call, stopped }

/// The time the program's waits read: now, and a wait that a cancel ends at once. Tests hold it still.
struct LocalProgramClock: Sendable {
    var now: @Sendable () -> ContinuousClock.Instant
    var sleep: @Sendable (Duration) async throws -> Void
    static let continuous = LocalProgramClock(now: { .now }, sleep: { try await Task.sleep(for: $0) })
}

/// R28: the arguments of a start: the closed list with the port, the file, the layers and the threads filled in, and on
/// the processor no layers and `processorArguments` after them.
func programArguments(_ run: LocalProgramRun, port: Int, model: String, threads: Int, processor: Bool) -> [String] {
    let filled = ["{port}": "\(port)", "{model}": model, "{gpuLayers}": "\(processor ? 0 : run.gpuLayers)", "{threads}": "\(threads)"]
    return run.arguments.map { filled[$0] ?? $0 } + (processor ? run.processorArguments : [])
}

/// R28: the program's threads: the chip's performance cores, which only a start on the processor uses, else every processor.
func programThreads(performanceCores: Int?, processors: Int) -> Int { max(1, performanceCores ?? processors) }

/// The chip's performance cores (`hw.perflevel0.physicalcpu`), or nil when macOS does not say.
func performanceCores() -> Int? {
    var cores: Int32 = 0, size = MemoryLayout<Int32>.size
    return sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) == 0 && cores > 0 ? Int(cores) : nil
}

/// R28: whether a Mac with `installed` bytes of memory can run the program: at least `download.minMemoryBytes`.
public func meetsMemoryFloor(installed: UInt64, floor: UInt64) -> Bool { installed >= floor }

/// A process as the orphan sweep reads it: its id, its parent's and the path of its program.
struct ProcessEntry: Sendable { let pid: pid_t, parent: pid_t, path: String }

/// R28: the processes running `program` whose parent is gone, so launchd (pid 1) adopted them.
func orphans(of program: String, in processes: [ProcessEntry]) -> [pid_t] {
    processes.filter { $0.path == program && $0.parent == 1 }.map(\.pid)
}

/// Every process this user may read, with its parent and its program's path.
func systemProcesses() -> [ProcessEntry] {
    let count = proc_listallpids(nil, 0)
    guard count > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(count) + 64)
    let listed = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
    return pids.prefix(max(0, Int(listed))).compactMap { pid in
        var info = proc_bsdinfo(), path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, proc_pidpath(pid, &path, UInt32(path.count)) > 0
        else { return nil }
        return ProcessEntry(pid: pid, parent: pid_t(info.pbi_ppid), path: path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
    }
}

/// `url`'s path with every link resolved, as `proc_pidpath` names a program; the path itself when it cannot be resolved.
func realPath(_ url: URL) -> String {
    guard let resolved = realpath(url.path, nil) else { return url.path }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// R28: a port no one listens on now: macOS gives one to a socket bound to port 0 of 127.0.0.1, which is closed again.
func freePort() -> Int? {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard socket >= 0 else { return nil }
    defer { close(socket) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian // 127.0.0.1
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, size) == 0 && getsockname(socket, $0, &size) == 0 }
    }
    return bound ? Int(UInt16(bigEndian: address.sin_port)) : nil
}

/// R28: whether `GET /health` on 127.0.0.1 at `port` answers 200 within `seconds`. It carries no key and no content,
/// follows no redirect and goes around a proxy.
func answersHealth(port: Int, seconds: Double) async -> Bool {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
    configuration.connectionProxyDictionary = [:]
    configuration.timeoutIntervalForRequest = seconds; configuration.timeoutIntervalForResource = seconds
    let session = URLSession(configuration: configuration, delegate: RefuseAutomaticRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    guard let url = URL(string: "http://127.0.0.1:\(port)/health"), let (_, response) = try? await session.data(from: url) else { return false }
    return (response as? HTTPURLResponse)?.statusCode == 200
}

/// R28: whether the process `pid` itself holds a TCP listener on 127.0.0.1 at `port`, read from its own sockets.
func holdsListener(pid: pid_t, port: Int) -> Bool {
    let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard bytes > 0 else { return false }
    let stride = MemoryLayout<proc_fdinfo>.stride
    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 8)
    let listed = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
    return fds.prefix(max(0, Int(listed)) / stride).contains { fd in
        var info = socket_fdinfo()
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        guard fd.proc_fdtype == PROX_FDTYPE_SOCKET, proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
              info.psi.soi_kind == SOCKINFO_TCP else { return false }
        let tcp = info.psi.soi_proto.pri_tcp, local = tcp.tcpsi_ini
        return tcp.tcpsi_state == TSI_S_LISTEN && local.insi_vflag & UInt8(INI_IPV4) != 0
            && local.insi_laddr.ina_46.i46a_addr4.s_addr == UInt32(0x7f00_0001).bigEndian
            && Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: local.insi_lport))) == port
    }
}

/// R28: llama.cpp's server for On this Mac, at most one child, started for a request and ended when it is not wanted.
public actor LocalProgram {
    /// One start: its process, its port and key, which start it is, and a stream that ends once the process exited.
    struct Running: Sendable {
        let process: Process, port: Int, key: String, start: Int, exited: AsyncStream<Never>
    }
    private let program: URL, model: URL, run: LocalProgramRun, threads: Int, clock: LocalProgramClock
    /// `GET /health` on a port within the seconds given, and whether a process holds the listener on a port.
    private let health: @Sendable (Int, Double) async -> Bool, listens: @Sendable (pid_t, Int) -> Bool
    private let processes: @Sendable () -> [ProcessEntry], signal: @Sendable (pid_t, Int32) -> Void
    private var running: Running?
    /// The last end, which a start waits for, so two never run.
    private var ending: Task<Void, Never>?, exiting: Running?
    private(set) var starts = 0
    /// A start on the graphics chip failed in this launch: every later one is on the processor.
    private(set) var processorOnly = false
    private var call = false
    /// Quit's stop: no start ever again.
    private var final = false
    /// How many calls and stops came, and what the last one makes a request it cut fail with.
    private(set) var cuts = 0
    private var cutBy = LocalProgramError.stopped
    /// The one slot (`-np 1`): whether a request holds it, and the requests waiting for it, in turn.
    private var busy = false, waiting: [(id: Int, turn: CheckedContinuation<Bool, Never>)] = [], tickets = 0
    /// The one wait armed after a request, and which arming it is.
    private var idle: (since: ContinuousClock.Instant, task: Task<Void, Never>)?, idleTurn = 0
    private var pressureSource: (any DispatchSourceMemoryPressure)?
    private let underPressure = Mutex(false)
    /// Whether a request may reach the program: closed at Quit's first step and through Remove, and read at once from any
    /// thread, so a request that comes while their stop is still on its way starts nothing.
    private let admission = Mutex(true)

    /// `program` started with the file `model` as `run` says, its threads the chip's performance cores.
    public init(program: URL, model: URL, run: LocalProgramRun) {
        self.init(program: program, model: model, run: run,
                  threads: programThreads(performanceCores: performanceCores(), processors: ProcessInfo.processInfo.activeProcessorCount))
    }

    init(program: URL, model: URL, run: LocalProgramRun, threads: Int, clock: LocalProgramClock = .continuous,
         health: @escaping @Sendable (Int, Double) async -> Bool = { await answersHealth(port: $0, seconds: $1) }, listens: @escaping @Sendable (pid_t, Int) -> Bool = { holdsListener(pid: $0, port: $1) },
         processes: @escaping @Sendable () -> [ProcessEntry] = systemProcesses, signal: @escaping @Sendable (pid_t, Int32) -> Void = { kill($0, $1) }) {
        self.program = program; self.model = model; self.run = run; self.threads = threads; self.clock = clock
        self.health = health; self.listens = listens; self.processes = processes; self.signal = signal
    }

    /// The running child's process id, if one runs.
    var pid: pid_t? { running?.process.processIdentifier }
    /// The requests waiting for the slot.
    var waitingCount: Int { waiting.count }

    /// R28: `request` sent to the program once it holds the one slot and the program runs and answers, with its port and
    /// this start's key; its own time limit, which runs in `request`, starts there. A request waits here for the slot, in
    /// turn, and one cancelled while it waits sends nothing. A `request` that throws ends the start it went to; one a call
    /// cut throws `call`, and one a stop cut `stopped`, whatever it threw itself.
    public func send<T: Sendable>(_ request: @Sendable (_ port: Int, _ key: String) async throws -> T) async throws -> T {
        try await take()
        defer { release() }
        try Task.checkCancellation() // a cancel as the slot came to it sends nothing either
        let generation = cuts
        let running = try await ready(since: generation)
        let answer: T
        do { answer = try await request(running.port, running.key) } catch {
            await end(running.start)?.value
            try cut(since: generation)
            throw error
        }
        try cut(since: generation) // also a request that returned once a call or a stop cut it
        return answer
    }

    /// R28, recording R45: a call starts: the program ends at once with SIGKILL, whoever's request it serves, as it has
    /// nothing to save and its own exit would wait for that request; an end already under way is cut short too. None
    /// starts until `callEnded`. Returns once it exited.
    public func callStarts() async {
        call = true
        cuts += 1; cutBy = .call
        if let exiting, exiting.process.isRunning { kill(exiting.process.processIdentifier, SIGKILL) }
        await end(now: true)?.value
    }

    public func callEnded() { call = false }

    /// macOS signals changes. No polling, and no need to start a program to watch for them.
    public func watchMemoryPressure() {
        guard pressureSource == nil, !final else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: .global(qos: .utility))
        source.setEventHandler { @Sendable [weak self, weak source] in
            if let event = source?.data { self?.memoryPressure(event) }
        }
        pressureSource = source
        source.activate()
    }

    /// Record the latest signal in delivery order. The actor may see a recovery before a warning's task runs.
    nonisolated func memoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        let high = !event.intersection([.warning, .critical]).isEmpty
        underPressure.withLock { $0 = high }
        if high { Task { await shortenIdleWait() } }
    }

    private func shortenIdleWait() {
        guard let idle, underPressure.withLock({ $0 }) else { return }
        waitForNextRequest(since: idle.since, pressure: true)
    }

    /// R28, R30: admission closed fails every request with `stopped`, with no start and no reuse of one running, until it is
    /// opened again; the program running, and a start under way, are `stop`'s to end.
    public nonisolated func admit(_ open: Bool) { admission.withLock { $0 = open } }

    /// Quit (`final`): the program ends and no request starts it again, each failing with `stopped`. Remove (not `final`):
    /// it ends, and the next request starts it again. Either way a request it cuts fails with `stopped`, and a start under
    /// way starts nothing more; returns once the program exited.
    public func stop(final: Bool = true) async {
        if final {
            self.final = true
            pressureSource?.cancel(); pressureSource = nil
        }
        cuts += 1; cutBy = .stopped
        await end()?.value
    }

    /// R28, at launch: a program of this folder whose parent is gone, left by a Delia that ended without ending it, is
    /// ended: SIGTERM, then SIGKILL after `stopSeconds` to one still there.
    public func endOrphans() async {
        let path = realPath(program), found = orphans(of: path, in: processes())
        guard !found.isEmpty else { return }
        for pid in found { signal(pid, SIGTERM) }
        try? await clock.sleep(.seconds(run.stopSeconds))
        for pid in orphans(of: path, in: processes()) where found.contains(pid) { signal(pid, SIGKILL) }
    }

    /// The slot, now or in turn; a cancel while waiting throws and leaves the line. Taking it ends the idle wait.
    private func take() async throws {
        if busy {
            tickets += 1
            let id = tickets
            let taken = await withTaskCancellationHandler {
                await withCheckedContinuation { turn in
                    if Task.isCancelled { turn.resume(returning: false) } else { waiting.append((id, turn)) }
                }
            } onCancel: { Task { await self.leave(id) } }
            guard taken else { throw CancellationError() }
        }
        busy = true
        idle?.task.cancel(); idle = nil
    }

    private func leave(_ id: Int) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).turn.resume(returning: false)
    }

    /// The slot goes to the next request in turn, or, with none, the one idle wait is armed while the program runs.
    private func release() {
        if !waiting.isEmpty { return waiting.removeFirst().turn.resume(returning: true) }
        busy = false
        guard running != nil else { return }
        waitForNextRequest(since: clock.now(), pressure: underPressure.withLock { $0 })
    }

    /// Leave room for the next part of a long note or its title. A warning can only shorten the wait.
    private func waitForNextRequest(since: ContinuousClock.Instant, pressure: Bool) {
        idle?.task.cancel()
        let seconds = pressure ? min(run.pressureIdleSeconds, run.idleSeconds) : run.idleSeconds
        let deadline = since + .seconds(seconds)
        guard clock.now() < deadline else { end(); return }
        idleTurn += 1
        let turn = idleTurn, clock = clock
        idle = (since, Task {
            let left = clock.now().duration(to: deadline)
            if left > .zero {
                do { try await clock.sleep(left) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self.endIdle(turn)
        })
    }

    private func endIdle(_ turn: Int) {
        guard !busy, turn == idleTurn else { return }
        end()
    }

    /// The program for one request: the start that runs, or a new one once the last has exited; a start that fails on the
    /// graphics chip is made once more on the processor, for the rest of the launch.
    private func ready(since generation: Int) async throws -> Running {
        guard admission.withLock({ $0 }) else { throw LocalProgramError.stopped }
        if let running {
            if running.process.isRunning { return running }
            end(running.start) // it ended by itself since its last request
        }
        await ending?.value
        do { return try await start(processor: processorOnly, since: generation) } catch LocalProgramError.start where !processorOnly {
            processorOnly = true
            log.notice("the program on this Mac starts on the processor from now on")
            return try await start(processor: true, since: generation)
        }
    }

    /// A call or a stop since `generation` throws what it makes a request fail with.
    private func cut(since generation: Int) throws { if cuts != generation { throw cutBy } }

    /// One start: ready once `/health` answers 200 within `startSeconds`, looked at every `pollMs`, and its own sockets
    /// hold the listener on its port. One that ends, does not answer in time or answers from another listener fails; one a
    /// call, a stop or a cancel interrupts throws that instead, so it moves nothing to the processor.
    private func start(processor: Bool, since generation: Int) async throws -> Running {
        guard !final else { throw LocalProgramError.stopped }
        guard !call else { throw LocalProgramError.call }
        try cut(since: generation)
        try Task.checkCancellation()
        guard FileManager.default.isReadableFile(atPath: model.path) else { throw LocalProgramError.file }
        guard let port = freePort() else { throw LocalProgramError.start }
        let key = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined() // the system's secure generator
        let process = Process()
        process.executableURL = program
        process.arguments = programArguments(run, port: port, model: model.path, threads: threads, processor: processor)
        process.environment = ["TMPDIR": NSTemporaryDirectory(), "LLAMA_API_KEY": key] // the key never goes on the command line
        process.currentDirectoryURL = program.deletingLastPathComponent()
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        process.qualityOfService = .utility
        let (exited, exit) = AsyncStream<Never>.makeStream()
        process.terminationHandler = { _ in exit.finish() }
        do { try process.run() } catch { throw LocalProgramError.program }
        starts += 1
        let running = Running(process: process, port: port, key: key, start: starts, exited: exited)
        self.running = running
        let deadline = clock.now() + .seconds(run.startSeconds)
        func ours() throws {
            try cut(since: generation)
            if self.running?.start != running.start { throw LocalProgramError.stopped }
        }
        func failed(_ why: String) async throws -> Never {
            log.error("the program on this Mac \(why, privacy: .public)")
            await end(running.start)?.value
            try cut(since: generation) // a call, a stop or a cancel while it ended makes it theirs, not a failed start
            try Task.checkCancellation()
            throw LocalProgramError.start
        }
        while true {
            try ours()
            if !process.isRunning {
                let reason = process.terminationReason == .uncaughtSignal ? "signal" : "exit"
                log.error("the program on this Mac ended as it started: \(reason, privacy: .public) \(process.terminationStatus, privacy: .public)")
                self.running = nil
                throw LocalProgramError.start
            }
            let left = deadline - clock.now()
            if left <= .zero { try await failed("did not answer in time") }
            let answers = await health(port, left / .seconds(1)) // each look gets only the time left
            try ours()
            if Task.isCancelled { // a cancel during the look ends this start, whatever it answered
                await end(running.start)?.value
                throw CancellationError()
            }
            if clock.now() >= deadline { try await failed("did not answer in time") } // an answer after it is none
            if answers {
                if listens(process.processIdentifier, port) { return running }
                try await failed("has no listener of its own on its port")
            }
            do { try await clock.sleep(.milliseconds(run.pollMs)) } catch {
                await end(running.start)?.value
                throw error
            }
        }
    }

    /// Ends the start `start`, or whichever runs: SIGTERM, then SIGKILL after `stopSeconds`, or SIGKILL at once (`now`).
    /// The task ends once it exited.
    @discardableResult private func end(_ start: Int? = nil, now: Bool = false) -> Task<Void, Never>? {
        guard let running, start == nil || running.start == start else { return ending }
        self.running = nil; exiting = running
        idle?.task.cancel(); idle = nil
        let clock = clock, seconds = run.stopSeconds
        ending = Task {
            if running.process.isRunning {
                if now { Darwin.kill(running.process.processIdentifier, SIGKILL) } else { running.process.terminate() }
            }
            let kill = Task {
                guard (try? await clock.sleep(.seconds(seconds))) != nil, running.process.isRunning else { return }
                Darwin.kill(running.process.processIdentifier, SIGKILL)
            }
            for await _ in running.exited {}
            kill.cancel()
        }
        return ending
    }
}
