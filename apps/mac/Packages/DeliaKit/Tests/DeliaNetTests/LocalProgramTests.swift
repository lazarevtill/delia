// The program behind On this Mac (docs/specs/summary.md R28's Mac line), against stand-ins: `/bin/sleep`, or a shell
// script that records what it was given and then becomes `/bin/sleep`, with an injected health probe, listener check and
// clock. No test starts llama.cpp's server.
import Darwin
import Foundation
import Synchronization
import Testing
@testable import DeliaNet

private let checkout = (0..<7).reduce(URL(filePath: #filePath)) { p, _ in p.deletingLastPathComponent() }
private let sleeper = URL(filePath: "/bin/sleep")
/// Any readable file stands in for the file the program writes with.
private let model = URL(filePath: #filePath)
private let always: @Sendable (Int, Double) async -> Bool = { _, _ in true }
private let own: @Sendable (pid_t, Int) -> Bool = { _, _ in true }
private struct Refused: Error {}

/// A clock whose time moves only when the test advances it; each wait is listed until it ends.
private final class TestClock: Sendable {
    private struct Sleeper { let id: Int, until: Duration, wake: CheckedContinuation<Void, any Error> }
    private struct State { var now = Duration.zero, sleepers: [Sleeper] = [], ids = 0, cancelled: Set<Int> = [] }
    private let state = Mutex(State())
    private let origin = ContinuousClock.now
    var clock: LocalProgramClock {
        LocalProgramClock(now: { [self] in origin + state.withLock { $0.now } }, sleep: { [self] in try await sleep($0) })
    }
    var elapsed: Duration { state.withLock { $0.now } }
    /// The waits armed and not ended yet.
    var sleepers: Int { state.withLock { $0.sleepers.count } }
    var remaining: [Duration] { state.withLock { state in state.sleepers.map { $0.until - state.now } } }
    func advance(_ by: Duration) {
        let due = state.withLock { s in
            s.now += by
            defer { s.sleepers.removeAll { $0.until <= s.now } }
            return s.sleepers.filter { $0.until <= s.now }
        }
        for sleeper in due { sleeper.wake.resume() }
    }
    private func sleep(_ duration: Duration) async throws {
        let id = state.withLock { $0.ids += 1; return $0.ids }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { s in
                    if s.cancelled.contains(id) { return true }
                    s.sleepers.append(Sleeper(id: id, until: s.now + duration, wake: wake)); return false
                }
                if cancelled { wake.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = state.withLock { s -> Sleeper? in
                guard let index = s.sleepers.firstIndex(where: { $0.id == id }) else { s.cancelled.insert(id); return nil }
                return s.sleepers.remove(at: index)
            }
            sleeper?.wake.resume(throwing: CancellationError())
        }
    }
}

/// A wait the test opens once.
private struct Gate: Sendable {
    let stream: AsyncStream<Never>, continuation: AsyncStream<Never>.Continuation
    init() { (stream, continuation) = AsyncStream<Never>.makeStream() }
    func wait() async { for await _ in stream {} }
    func open() { continuation.finish() }
}

/// What the requests saw, in order.
private final class Seen: Sendable {
    private let lines = Mutex<[String]>([])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}

/// `script` run by `/bin/sh` as a program named `llama-server`, in a folder of its own, which is also where it runs.
private func standIn(_ script: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "delia-local-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let program = folder.appending(path: "llama-server")
    try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: program)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    return program
}

/// The lines of the file `name` beside `program`, none while it is missing.
private func lines(_ name: String, beside program: URL) -> [String] {
    ((try? String(contentsOf: program.deletingLastPathComponent().appending(path: name), encoding: .utf8)) ?? "")
        .split(separator: "\n").map(String.init)
}

/// The shipped `run` with `arguments` and `processorArguments` of its own, the waits as given.
private func run(_ arguments: [String] = ["600"], processor: [String] = ["1"], startSeconds: Double = 10, pollMs: Int = 10)
    throws -> LocalProgramRun {
    var run = try shippedRun()
    run.arguments = arguments; run.processorArguments = processor; run.startSeconds = startSeconds; run.pollMs = pollMs
    return run
}

private func shippedRun() throws -> LocalProgramRun {
    struct File: Decodable { let run: LocalProgramRun }
    return try JSONDecoder().decode(File.self, from: Data(contentsOf: checkout.appending(path: "shared/config/llama-server-mac.json"))).run
}

/// A health probe that answers once the stand-in beside `program` made its file `ready`, which it takes away, so each start
/// answers only once it ran its script.
private func ready(beside program: URL) -> @Sendable (Int, Double) async -> Bool {
    let file = program.deletingLastPathComponent().appending(path: "ready")
    return { _, _ in await eventually { (try? FileManager.default.removeItem(at: file)) != nil } }
}

private func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

/// What `task` failed with, or "none".
private func failure(_ task: Task<Void, any Error>) async -> String {
    do { try await task.value; return "none" } catch { return "\(error)" }
}

/// Whether `condition` holds within 5 s, looked at every 10 ms.
private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

// spec: summary R28: the closed argument list with the port, the file, the layers and the threads filled in, on the
// processor no layers and `processorArguments` after them; a start from its own folder with `TMPDIR` and a key of 32 random
// bytes for that start alone, which the request gets with the port
@Test func aRequestStartsTheProgramWithTheClosedArgumentsAndOnlyItsKey() async throws {
    let shipped = try shippedRun()
    let chip = ["--host", "127.0.0.1", "--port", "50123", "--offline", "--no-slots", "--no-ui",
                "--no-ui-mcp-proxy", "--no-mmproj", "--lazy-mode", "on", "--cache-ram", "0", "-m", "/m/g.gguf",
                "-c", "32768", "-np", "1", "-n", "4096", "--reasoning", "off", "-ngl", "99", "-t", "4"]
    #expect(programArguments(shipped, port: 50123, model: "/m/g.gguf", threads: 4, processor: false) == chip)
    #expect(programArguments(shipped, port: 50123, model: "/m/g.gguf", threads: 4, processor: true)
        == chip.dropLast(3) + ["0", "-t", "4", "--device", "none", "--no-repack"])

    // `/bin/sh` adds PWD, SHLVL and `_` to what it was given; PWD is the folder it runs in.
    let program = try standIn(#"printf '%s\n' "$@" > arguments; env > environment; : > ready; exec /bin/sleep 600"#)
    let folder = program.deletingLastPathComponent(); defer { try? FileManager.default.removeItem(at: folder) }
    let started: @Sendable (Int, Double) async -> Bool = { _, _ in FileManager.default.fileExists(atPath: folder.appending(path: "ready").path) }
    let local = LocalProgram(program: program, model: model,
                             run: try run(["--port", "{port}", "-m", "{model}", "-ngl", "{gpuLayers}", "-t", "{threads}"]), threads: 3,
                             health: started, listens: own)
    let (port, key) = try await local.send { port, key in (port, key) }
    #expect(lines("arguments", beside: program) == ["--port", "\(port)", "-m", model.path, "-ngl", "99", "-t", "3"])
    let environment = lines("environment", beside: program)
    let real = try #require(realpath(folder.path, nil)); defer { free(real) }
    #expect(environment.contains("PWD=" + String(cString: real)), "it runs in its own folder")
    #expect(environment.filter { !["PWD=", "SHLVL=", "_="].contains(where: $0.hasPrefix) }.sorted()
        == ["LLAMA_API_KEY=" + key, "TMPDIR=" + NSTemporaryDirectory()])
    #expect(key.count == 64 && key.allSatisfy(\.isHexDigit))
    #expect((1024...65535).contains(port))

    await local.stop(final: false)
    try FileManager.default.removeItem(at: folder.appending(path: "ready"))
    let again = try await local.send { _, key in key }
    #expect(again != key, "each start has a key of its own")
    await local.stop()
}

// spec: summary R28: one request at a time, in the order they asked, each waiting in Delia, so its own time limit, which
// runs in its request, starts once it holds the slot; a request cancelled while it waits sends nothing
@Test func requestsTakeTheOneSlotInTurnAndTheLimitStartsAtTheSlot() async throws {
    let clock = TestClock(), seen = Seen(), gate = Gate()
    let local = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: clock.clock,
                             health: always, listens: own)
    let first = Task { try await local.send { _, _ in seen.add("first at \(clock.elapsed)"); await gate.wait() } }
    #expect(await eventually { seen.all.count == 1 })
    let second = Task { try await local.send { _, _ in seen.add("second at \(clock.elapsed)") } }
    #expect(await eventually { await local.waitingCount == 1 })
    let third = Task { try await local.send { _, _ in seen.add("third at \(clock.elapsed)") } }
    #expect(await eventually { await local.waitingCount == 2 })
    let cancelled = Task { try await local.send { _, _ in seen.add("cancelled") } }
    #expect(await eventually { await local.waitingCount == 3 })
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(await local.waitingCount == 2)

    clock.advance(.seconds(100)) // the two wait 100 s for the slot
    gate.open()
    try await first.value; try await second.value; try await third.value
    #expect(seen.all == ["first at 0.0 seconds", "second at 100.0 seconds", "third at 100.0 seconds"])
    #expect(await local.starts == 1, "the three shared one start")
    await local.stop()
}

// spec: summary R28: the program ends `idleSeconds` after its last request, through one wait armed after a request, so
// the next request within it takes the same start; once it ended, no wait is left
@Test func theProgramEndsIdleSecondsAfterTheLastRequest() async throws {
    let clock = TestClock()
    let local = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: clock.clock,
                             health: always, listens: own)
    try await local.send { _, _ in }
    let pid = try #require(await local.pid)
    #expect(await eventually { clock.sleepers == 1 }, "one wait after the request")
    clock.advance(.seconds(29))
    try await local.send { _, _ in }
    #expect(await local.pid == pid, "the request within the wait took the same start")
    #expect(await local.starts == 1)
    #expect(await eventually { clock.sleepers == 1 }, "the wait was armed again, once")
    clock.advance(.seconds(29))
    #expect(alive(pid) && clock.sleepers == 1)
    clock.advance(.seconds(1))
    #expect(await eventually { await local.pid == nil && !alive(pid) })
    #expect(await eventually { clock.sleepers == 0 }, "nothing waits while it is idle")
}

// spec: summary R28. A warning shortens the original wait, without adding a second timer or restarting the clock.
@Test func memoryPressureShortensTheWaitFromTheLastAnswer() async throws {
    let clock = TestClock()
    let local = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: clock.clock,
                             health: always, listens: own)
    try await local.send { _, _ in }
    let first = try #require(await local.pid)
    #expect(await eventually { clock.remaining == [.seconds(30)] })
    clock.advance(.seconds(1))
    local.memoryPressure(.warning)
    #expect(await eventually { clock.remaining == [.seconds(1)] })
    clock.advance(.seconds(1))
    #expect(await eventually { !alive(first) && clock.sleepers == 0 })

    local.memoryPressure(.normal)
    try await local.send { _, _ in }
    let next = try #require(await local.pid)
    #expect(await eventually { clock.remaining == [.seconds(30)] })
    clock.advance(.seconds(15))
    local.memoryPressure(.critical)
    #expect(await eventually { !alive(next) && clock.sleepers == 0 })
    #expect(await local.starts == 2)
    await local.stop()
}

// spec: summary R28. A series of parts and its final answer can share one start under pressure.
@Test func memoryPressureLeavesActiveAndQueuedRequestsAlone() async throws {
    let clock = TestClock(), gate = Gate(), seen = Seen()
    let local = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: clock.clock,
                             health: always, listens: own)
    let first = Task { try await local.send { _, _ in seen.add("started"); await gate.wait() } }
    #expect(await eventually { seen.all == ["started"] })
    let second = Task { try await local.send { _, _ in } }
    #expect(await eventually { await local.waitingCount == 1 })
    local.memoryPressure(.critical)
    clock.advance(.seconds(100))
    #expect(clock.sleepers == 0)
    gate.open()
    try await first.value; try await second.value
    #expect(await eventually { clock.remaining == [.seconds(2)] })
    clock.advance(.seconds(1))
    try await local.send { _, _ in }
    #expect(await local.starts == 1)
    #expect(await eventually { clock.remaining == [.seconds(2)] })
    clock.advance(.seconds(2))
    #expect(await eventually { await local.pid == nil && clock.sleepers == 0 })
    #expect(await local.cuts == 0)
    await local.stop()
}

// spec: summary R28: a call ends it at once, whoever's request it serves, the request failing with `call`, and no start
// comes until the call ends; a call while it waits idle ends it and its wait
@Test func aCallEndsItAtOnceAndNoStartUntilTheCallEnds() async throws {
    let clock = TestClock(), gate = Gate(), seen = Seen()
    let local = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: clock.clock,
                             health: always, listens: own)
    // The request a call cuts fails, as its connection to the program ends.
    let cut = Task { try await local.send { _, _ in seen.add("sent"); await gate.wait(); throw Refused() } }
    #expect(await eventually { seen.all == ["sent"] })
    let pid = try #require(await local.pid)
    await local.callStarts()
    #expect(await local.pid == nil)
    #expect(await eventually { !alive(pid) })
    gate.open()
    await #expect(throws: LocalProgramError.call) { try await cut.value }
    await #expect(throws: LocalProgramError.call) { try await local.send { _, _ in } }
    #expect(await local.starts == 1, "no start during the call")

    await local.callEnded()
    try await local.send { _, _ in }
    #expect(await local.starts == 2)
    let idle = try #require(await local.pid)
    #expect(await eventually { clock.sleepers == 1 })
    await local.callStarts()
    #expect(await local.pid == nil)
    #expect(await eventually { !alive(idle) && clock.sleepers == 0 })
    await local.callEnded()
}

// spec: summary R28: a start that ends, does not answer in time or has no listener of its own on its port is made once
// more on the processor alone, as every later start of the launch is; each failed start is ended
@Test func aFailedStartIsMadeOnceMoreOnTheProcessorAndStaysThere() async throws {
    // Ends on the graphics chip: the stand-in exits unless its layers are 0.
    let program = try standIn(#"[ "$1" = 0 ] || exit 3; printf '%s\n' "$@" > arguments; : > ready; exec /bin/sleep 600"#)
    let folder = program.deletingLastPathComponent(); defer { try? FileManager.default.removeItem(at: folder) }
    let started: @Sendable (Int, Double) async -> Bool = { _, _ in FileManager.default.fileExists(atPath: folder.appending(path: "ready").path) }
    let local = LocalProgram(program: program, model: model, run: try run(["{gpuLayers}", "{port}"], processor: ["--device", "none"]),
                             threads: 1, health: started, listens: own)
    let port = try await local.send { port, _ in port }
    #expect(await local.processorOnly)
    #expect(await local.starts == 2)
    #expect(lines("arguments", beside: program) == ["0", "\(port)", "--device", "none"])
    await #expect(throws: Refused.self) { try await local.send { _, _ in throw Refused() } }
    for name in ["arguments", "ready"] { try FileManager.default.removeItem(at: folder.appending(path: name)) }
    let next = try await local.send { port, _ in port }
    #expect(await local.starts == 3, "the next start went to the processor at once")
    #expect(lines("arguments", beside: program) == ["0", "\(next)", "--device", "none"])
    await local.stop()

    // Does not answer in time, on the chip nor on the processor: both starts end.
    // Each start names its pid in a file of its port, whose whole line the probe waits for before it says no.
    let silent = try standIn(#"echo $$ > "pid.$1"; exec /bin/sleep 600"#), dir = silent.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: dir) }
    let late = LocalProgram(program: silent, model: model, run: try run(["{port}"], startSeconds: 0.2), threads: 1,
                            health: { port, _ in
                                _ = await eventually { (try? String(contentsOf: dir.appending(path: "pid.\(port)"), encoding: .utf8))?.hasSuffix("\n") == true }
                                return false
                            }, listens: own)
    await #expect(throws: LocalProgramError.start) { try await late.send { _, _ in } }
    #expect(await late.processorOnly)
    #expect(await late.starts == 2)
    #expect(await late.pid == nil)
    let pids = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("pid.") }
        .compactMap { lines($0, beside: silent).first.flatMap { pid_t($0) } }
    #expect(pids.count == 2)
    #expect(await eventually { !pids.contains(where: alive) })

    // Answers, but the listener on its port is not its own: no wait for the deadline, as the clock never moves.
    let asked = Mutex<[pid_t]>([])
    let shared = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: TestClock().clock,
                              health: always, listens: { pid, _ in asked.withLock { $0.append(pid) }; return false })
    await #expect(throws: LocalProgramError.start) { try await shared.send { _, _ in } }
    #expect(await shared.processorOnly)
    #expect(await shared.starts == 2)
    let others = asked.withLock { $0 }
    #expect(others.count == 2)
    #expect(await eventually { !others.contains(where: alive) })
}

// spec: summary R28: a request that fails ends the start it was sent to, its error passing through, and the next request
// starts it again on a new key; one that succeeds keeps it
@Test func aFailedRequestEndsOnlyItsOwnStart() async throws {
    let local = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: TestClock().clock,
                             health: always, listens: own)
    let key = try await local.send { _, key in key }
    let first = try #require(await local.pid)
    try await local.send { _, _ in }
    #expect(await local.pid == first, "a request that succeeds keeps it")
    await #expect(throws: Refused.self) { try await local.send { _, _ in throw Refused() } }
    #expect(await local.pid == nil)
    #expect(await eventually { !alive(first) })
    let again = try await local.send { _, key in key }
    #expect(again != key)
    #expect(await local.starts == 2)
    let second = try #require(await local.pid)
    #expect(second != first)
    await local.stop()
}

// spec: summary R28: never two: a start begins only once the one before it has exited, SIGKILL following SIGTERM after
// `stopSeconds`; Quit ends it the same way and returns once it is gone
@Test func neverTwoAndQuitEndsIt() async throws {
    let program = try standIn("trap '' TERM; : > ready; exec /bin/sleep 600") // ignores SIGTERM, as a program that hangs would
    defer { try? FileManager.default.removeItem(at: program.deletingLastPathComponent()) }
    let clock = TestClock()
    let local = LocalProgram(program: program, model: model, run: try run(), threads: 1, clock: clock.clock,
                             health: ready(beside: program), listens: own)
    try await local.send { _, _ in }
    let first = try #require(await local.pid)
    let failing = Task { try await local.send { _, _ in throw Refused() } }
    #expect(await eventually { await local.pid == nil && clock.sleepers == 1 }, "the idle wait went, the wait for SIGKILL came")
    let next = Task { try await local.send { _, _ in await local.pid } }
    #expect(await eventually { await local.waitingCount == 1 }, "the next request waits for the slot")
    #expect(alive(first), "the next request waits while the first start lives")
    #expect(await local.starts == 1)
    clock.advance(.seconds(5))
    await #expect(throws: Refused.self) { try await failing.value }
    let second = try #require(try await next.value)
    #expect(await local.starts == 2)
    #expect(second != first && !alive(first))

    let quit = Task { await local.stop() }
    #expect(await eventually { await local.pid == nil && clock.sleepers == 1 })
    #expect(alive(second), "SIGTERM is ignored")
    clock.advance(.seconds(5))
    await quit.value
    #expect(await local.pid == nil)
    #expect(await eventually { !alive(second) })
}

// spec: summary R28: at launch, a program of this app's own folder whose parent is gone is ended, SIGTERM and then SIGKILL
// after `stopSeconds` for one still there; a running Delia's child and another folder's program are left alone
@Test func anOrphanOfThisFolderIsEndedAtLaunch() async throws {
    let program = URL(filePath: "/nowhere/Delia.app/Contents/Helpers/llama/llama-server")
    let listed = Mutex([ProcessEntry(pid: 501, parent: 1, path: program.path),
                        ProcessEntry(pid: 502, parent: 77, path: program.path),
                        ProcessEntry(pid: 503, parent: 1, path: "/opt/llama/llama-server"),
                        ProcessEntry(pid: 504, parent: 1, path: program.path)])
    #expect(orphans(of: program.path, in: listed.withLock { $0 }) == [501, 504])
    let signals = Mutex<[String]>([]), clock = TestClock()
    let local = LocalProgram(program: program, model: model, run: try run(), threads: 1, clock: clock.clock,
                             health: always, listens: own, processes: { listed.withLock { $0 } },
                             signal: { pid, signal in
                                 signals.withLock { $0.append("\(pid) \(signal == SIGTERM ? "TERM" : signal == SIGKILL ? "KILL" : "\(signal)")") }
                                 if pid == 501 { listed.withLock { $0.removeAll { $0.pid == 501 } } } // 504 ignores SIGTERM
                             })
    let sweep = Task { await local.endOrphans() }
    #expect(await eventually { clock.sleepers == 1 })
    #expect(signals.withLock { $0 } == ["501 TERM", "504 TERM"])
    clock.advance(.seconds(5))
    await sweep.value
    #expect(signals.withLock { $0 } == ["501 TERM", "504 TERM", "504 KILL"])
    listed.withLock { $0.removeAll { $0.pid == 504 } }
    await local.endOrphans()
    #expect(signals.withLock { $0 }.count == 3 && clock.sleepers == 0, "no orphan, no wait")

    // The real list names this process with its parent and its program.
    let mine = try #require(systemProcesses().first { $0.pid == getpid() })
    #expect(mine.parent == getppid() && mine.path == realPath(Bundle.main.executableURL ?? URL(filePath: "/")))
}

// spec: summary R28: the real probes: `GET /health` answers 200, a closed port does not; the listener is read from the
// process's own sockets, at 127.0.0.1 and that port
@Test func theRealProbesReadHealthAndTheProcessOwnListener() async throws {
    let server = try await Loopback(); defer { server.close() } // loopback.py answers any GET with 200
    let port = try #require(server.origin.port)
    #expect(await answersHealth(port: port, seconds: 2))
    let closed = try #require(freePort())
    #expect(await !answersHealth(port: closed, seconds: 2))

    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0); defer { close(socket) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let listening = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, size) == 0 && getsockname(socket, $0, &size) == 0 }
    } && listen(socket, 1) == 0
    #expect(listening)
    let mine = Int(UInt16(bigEndian: address.sin_port))
    #expect(holdsListener(pid: getpid(), port: mine))
    #expect(!holdsListener(pid: getpid(), port: port), "the server's listener is another process's")
    #expect(!holdsListener(pid: getpid(), port: closed))
}

// spec: summary R28: the threads are the chip's performance cores, else every processor; the memory floor is the
// installed memory against `download.minMemoryBytes`
@Test func theThreadsAndTheMemoryFloorComeFromTheNumbersGiven() throws {
    #expect(programThreads(performanceCores: 4, processors: 8) == 4)
    #expect(programThreads(performanceCores: nil, processors: 8) == 8)
    #expect(programThreads(performanceCores: 0, processors: 0) == 1)
    struct File: Decodable { struct Download: Decodable { let minMemoryBytes: UInt64 }; let download: Download }
    let floor = try JSONDecoder().decode(File.self, from: Data(contentsOf: checkout.appending(path: "shared/config/llama-server-mac.json")))
        .download.minMemoryBytes
    #expect(meetsMemoryFloor(installed: 17_179_869_184, floor: floor), "a 16 GB Mac")
    #expect(!meetsMemoryFloor(installed: 8_589_934_592, floor: floor), "an 8 GB Mac")
    #expect(performanceCores().map { $0 > 0 } ?? true)
}

// spec: summary R28: Quit's stop is final: the request it cuts and the one waiting fail with `stopped`, as every later one
// does, and nothing starts again; Remove's stop is not: the request it cuts fails with `stopped`, and the next one starts it
@Test func quitIsFinalAndRemoveIsNot() async throws {
    for final in [true, false] {
        let gate = Gate(), seen = Seen()
        let local = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: TestClock().clock, health: always, listens: own)
        let cut = Task { try await local.send { _, _ in seen.add("sent"); await gate.wait(); throw Refused() } }
        #expect(await eventually { seen.all == ["sent"] })
        let waiting = Task { try await local.send { _, _ in seen.add("waited") } }
        #expect(await eventually { await local.waitingCount == 1 })
        let pid = try #require(await local.pid)
        await local.stop(final: final)
        #expect(await eventually { !alive(pid) })
        gate.open()
        #expect(await failure(cut) == "stopped")
        if final {
            #expect(await failure(waiting) == "stopped")
            await #expect(throws: LocalProgramError.stopped) { try await local.send { _, _ in } }
            #expect(await local.starts == 1)
            #expect(await local.pid == nil)
            #expect(seen.all == ["sent"])
        } else {
            #expect(await failure(waiting) == "none")
            #expect(await local.starts == 2)
            #expect(seen.all == ["sent", "waited"])
            await local.stop()
        }
    }
}

// spec: summary R28 R30: admission closed, as at Quit's first step and through Remove, fails every request with `stopped`, starts
// nothing and reuses no running start, until it is opened again
@Test func aClosedAdmissionStartsNothingUntilItOpens() async throws {
    let local = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: TestClock().clock, health: always, listens: own)
    local.admit(false)
    await #expect(throws: LocalProgramError.stopped) { try await local.send { _, _ in } }
    #expect(await local.starts == 0)
    local.admit(true)
    try await local.send { _, _ in }
    #expect(await local.starts == 1)
    local.admit(false)
    await #expect(throws: LocalProgramError.stopped) { try await local.send { _, _ in } }
    #expect(await local.starts == 1, "no new start, and the running one serves nothing")
    await local.stop()
}

// spec: summary R28: with the file it writes with not in place, a request fails with `file`, starts nothing and leaves the
// launch on the graphics chip
@Test func aMissingFileStartsNothingAndLeavesTheChip() async throws {
    let local = LocalProgram(program: sleeper, model: URL(filePath: "/nowhere/gemma.gguf"), run: try run(), threads: 1,
                             clock: TestClock().clock, health: always, listens: own)
    await #expect(throws: LocalProgramError.file) { try await local.send { _, _ in } }
    #expect(await local.starts == 0)
    #expect(await !local.processorOnly)
}

// spec: summary R28: a call, a stop or a cancel while it starts ends the start and is no failed start: the request fails
// with `call`, `stopped` or the cancel, and the launch stays on the graphics chip
@Test func aCallAStopOrACancelWhileItStartsIsNoFailedStart() async throws {
    for way in ["call", "stop", "cancel"] {
        let gate = Gate(), asked = Seen()
        let local = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1,
                                 health: { _, _ in asked.add("asked"); await gate.wait(); return false }, listens: own)
        let request = Task { try await local.send { _, _ in } }
        #expect(await eventually { asked.all.count == 1 })
        let pid = try #require(await local.pid)
        switch way {
        case "call": await local.callStarts()
        case "stop": await local.stop(final: false)
        default: request.cancel()
        }
        gate.open()
        #expect(await failure(request) == ["call": "call", "stop": "stopped", "cancel": "CancellationError()"][way], "\(way)")
        #expect(await eventually { !alive(pid) }, "\(way)")
        #expect(await local.starts == 1, "\(way)")
        #expect(await !local.processorOnly, "\(way)")
    }
}

// spec: summary R28: a stop while a failed start is being ended starts nothing more: no start on the processor follows, and
// the request fails with `stopped`
@Test func aStopWhileAFailedStartEndsStartsNothingMore() async throws {
    let program = try standIn("trap '' TERM; : > ready; exec /bin/sleep 600") // ignores SIGTERM, so its end waits for SIGKILL
    defer { try? FileManager.default.removeItem(at: program.deletingLastPathComponent()) }
    let clock = TestClock(), asked = Mutex<[pid_t]>([])
    let local = LocalProgram(program: program, model: model, run: try run(), threads: 1, clock: clock.clock, health: ready(beside: program),
                             listens: { pid, _ in asked.withLock { $0.append(pid) }; return false })
    let request = Task { try await local.send { _, _ in } }
    #expect(await eventually { clock.sleepers == 1 }, "the failed start waits for its SIGKILL")
    let stopping = Task { await local.stop(final: false) }
    #expect(await eventually { await local.cuts == 1 })
    clock.advance(.seconds(5))
    await stopping.value
    #expect(await failure(request) == "stopped")
    #expect(await local.starts == 1)
    #expect(await !local.processorOnly)
    let pids = asked.withLock { $0 }
    #expect(pids.count == 1 && !alive(pids[0]))
}

// spec: summary R28: each look at `/health` gets only the time left of `startSeconds`, and an answer that comes after it is
// none, so the start fails as one that did not answer in time
@Test func aHealthAnswerAfterTheDeadlineIsNone() async throws {
    let clock = TestClock(), given = Mutex<[Double]>([])
    let local = LocalProgram(program: sleeper, model: model, run: try run(startSeconds: 10), threads: 1, clock: clock.clock,
                             health: { _, seconds in
                                 let look = given.withLock { $0.append(seconds); return $0.count }
                                 clock.advance(.seconds(look == 1 ? 4 : 11)) // the first look takes 4 s, the others pass the deadline
                                 return look > 1
                             }, listens: own)
    let request = Task { try await local.send { _, _ in } }
    #expect(await eventually { clock.sleepers == 1 }, "the first look said no; the next waits `pollMs`")
    clock.advance(.milliseconds(10))
    #expect(await failure(request) == "start")
    let looks = given.withLock { $0 }
    #expect(looks.count == 3 && looks[0] == 10 && abs(looks[1] - 5.99) < 1e-9 && looks[2] == 10, "\(looks)")
    #expect(await local.processorOnly)
    #expect(await local.pid == nil)
}

// spec: summary R28: a request a call or a stop cuts fails with `call` or `stopped` also when its own work returns, as a POST
// that hands back its failure does
@Test func aCutRequestFailsEvenWhenItsWorkReturns() async throws {
    for way in ["call", "stop"] {
        let gate = Gate(), seen = Seen()
        let local = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: TestClock().clock, health: always, listens: own)
        let request = Task { try await local.send { _, _ in seen.add("sent"); await gate.wait() } }
        #expect(await eventually { seen.all == ["sent"] })
        if way == "call" { await local.callStarts() } else { await local.stop(final: false) }
        gate.open()
        #expect(await failure(request) == ["call": "call", "stop": "stopped"][way], "\(way)")
        await local.stop()
    }
}

// spec: summary R28: a cancel during a start's look at `/health`, even one that answers 200, or while a failed start is
// being ended, ends the start with the cancel: the request is not sent and the launch stays on the chip
@Test func aCancelLateInAStartIsNoStartAndNoFailure() async throws {
    // During the look: the probe answers 200 once the cancel came.
    let gate = Gate(), seen = Seen()
    let healthy = LocalProgram(program: sleeper, model: model, run: try run(), threads: 1, clock: TestClock().clock,
                               health: { _, _ in seen.add("asked"); await gate.wait(); return true }, listens: own)
    let request = Task { try await healthy.send { _, _ in seen.add("sent") } }
    #expect(await eventually { seen.all == ["asked"] })
    let pid = try #require(await healthy.pid)
    request.cancel()
    #expect(await failure(request) == "CancellationError()")
    #expect(seen.all == ["asked"], "nothing was sent")
    #expect(await eventually { !alive(pid) })
    #expect(await healthy.pid == nil)
    #expect(await !healthy.processorOnly)

    // While a failed start is ended: the stand-in ignores SIGTERM, so the end waits for SIGKILL, and the cancel comes then.
    let program = try standIn("trap '' TERM; : > ready; exec /bin/sleep 600")
    defer { try? FileManager.default.removeItem(at: program.deletingLastPathComponent()) }
    let clock = TestClock()
    let failing = LocalProgram(program: program, model: model, run: try run(), threads: 1, clock: clock.clock, health: ready(beside: program),
                               listens: { _, _ in false })
    let started = Task { try await failing.send { _, _ in } }
    #expect(await eventually { clock.sleepers == 1 }, "the failed start waits for its SIGKILL")
    started.cancel()
    clock.advance(.seconds(5))
    #expect(await failure(started) == "CancellationError()")
    #expect(await failing.starts == 1)
    #expect(await !failing.processorOnly)
}

// spec: summary R28: a call ends the program at once with SIGKILL, never waiting `stopSeconds` for its own exit, also when
// an end that gives it that grace is already under way; the clock never moves here
@Test func aCallsEndWaitsForNoGrace() async throws {
    let program = try standIn("trap '' TERM; : > ready; exec /bin/sleep 600") // ignores SIGTERM, as a program that writes on would
    defer { try? FileManager.default.removeItem(at: program.deletingLastPathComponent()) }
    let clock = TestClock()
    let local = LocalProgram(program: program, model: model, run: try run(), threads: 1, clock: clock.clock, health: ready(beside: program),
                             listens: own)
    try await local.send { _, _ in }
    let first = try #require(await local.pid)
    let call = Task { await local.callStarts() }
    #expect(await eventually { !alive(first) }, "SIGKILL at once")
    clock.advance(.seconds(5)) // lets an end that waited for the grace finish, so a failure above ends too
    await call.value
    await local.callEnded()

    // Remove's end gives it `stopSeconds`; a call meanwhile ends it at once.
    try await local.send { _, _ in }
    let second = try #require(await local.pid)
    let removing = Task { await local.stop(final: false) }
    #expect(await eventually { await local.pid == nil && clock.sleepers == 1 }, "the graceful end waits for its SIGKILL")
    #expect(alive(second))
    let again = Task { await local.callStarts() }
    #expect(await eventually { !alive(second) }, "the call did not wait")
    clock.advance(.seconds(5)) // lets an end that waited for the grace finish, so a failure above ends too
    await again.value; await removing.value
}
