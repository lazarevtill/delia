// The process's own resources, read as the engine bench reads them (`DeliaSpeechBench/main.swift`, whose executable
// target cannot be imported), plus the strict WAV reader and the measured checkout.
import Foundation
import Darwin

/// The process's memory footprint in bytes, as Activity Monitor counts it: `phys_footprint` now and its lifetime
/// peak, with its disk writes and idle wakeups so far, from `proc_pid_rusage`.
func footprint() throws -> (now: UInt64, peak: UInt64, written: UInt64, wakeups: UInt64) {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    guard ok == 0 else { throw MetricError.invalid }
    return (info.ri_phys_footprint, info.ri_lifetime_max_phys_footprint, info.ri_diskio_byteswritten,
            info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
}

/// The process's CPU time so far, user plus system, in seconds, from `getrusage`.
func cpuSeconds() throws -> Double {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw MetricError.invalid }
    func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
}

/// Swap in use in bytes, from `sysctl vm.swapusage`; a failed read fails the run.
func swapUsed() throws -> UInt64 {
    var usage = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0, size == MemoryLayout<xsw_usage>.size else { throw MetricError.invalid }
    return usage.xsu_used
}

/// The priority work runs at: the QoS class of its thread and Swift's task priority.
struct Priority: Codable, Equatable, Hashable, Sendable {
    let qos: String, task: String
    static let utility = Priority(qos: "utility", task: "utility")
    static let userInitiated = Priority(qos: "userInitiated", task: "userInitiated")
}
func priority() -> Priority {
    let qos: String = switch qos_class_self() {
    case QOS_CLASS_USER_INTERACTIVE: "userInteractive"
    case QOS_CLASS_USER_INITIATED: "userInitiated"
    case QOS_CLASS_DEFAULT: "default"
    case QOS_CLASS_UTILITY: "utility"
    case QOS_CLASS_BACKGROUND: "background"
    default: "unspecified"
    }
    let task: String = switch Task.currentPriority {
    case .userInitiated: "userInitiated"
    case .utility: "utility"
    case .background: "background"
    default: "other(\(Task.currentPriority.rawValue))"
    }
    return Priority(qos: qos, task: task)
}
/// Every priority seen at a decode boundary is `expected`; none seen is no measurement.
func requirePriority(_ seen: [Priority], _ expected: Priority) throws {
    guard !seen.isEmpty, seen.allSatisfy({ $0 == expected }) else { throw MetricError.invalid }
}

/// Seconds on the continuous clock, which counts sleep.
func now() -> Double {
    var info = mach_timebase_info_data_t(); mach_timebase_info(&info)
    return Double(mach_continuous_time()) * Double(info.numer) / Double(info.denom) / 1e9
}

/// The sample count of a complete canonical 16 kHz mono PCM16 WAV. A corrupt or truncated file is refused, never padded.
func strictWavSamples(_ url: URL) throws -> Int {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let size = try file.seekToEnd()
    try file.seek(toOffset: 0)
    guard let h = try file.read(upToCount: 44), h.count == 44 else { throw MetricError.invalid }
    func ascii(_ start: Int, _ value: String) -> Bool { h[start..<start + value.utf8.count] == Data(value.utf8) }
    func u16(_ start: Int) -> UInt32 { UInt32(h[start]) | UInt32(h[start + 1]) << 8 }
    func u32(_ start: Int) -> UInt32 { u16(start) | u16(start + 2) << 16 }
    guard ascii(0, "RIFF"), ascii(8, "WAVEfmt "), u32(16) == 16, u16(20) == 1, u16(22) == 1, u32(24) == 16000, u32(28) == 32000,
        u16(32) == 2, u16(34) == 16, ascii(36, "data"), UInt64(u32(4)) + 8 == size, UInt64(u32(40)) + 44 == size, u32(40) % 2 == 0
    else { throw MetricError.invalid }
    return Int(u32(40) / 2)
}

/// One git command's output in `checkout`; a failed command fails the run.
func git(_ checkout: URL, _ arguments: [String]) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/git")
    process.arguments = ["-C", checkout.path] + arguments
    process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    while process.isRunning { usleep(1000) }
    guard process.terminationStatus == 0 else { throw MetricError.invalid }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
/// The measured commit: the checkout must be clean, so its SHA names exactly the code and config measured.
func cleanCheckoutSHA(_ checkout: URL) throws -> String {
    let sha = try git(checkout, ["rev-parse", "HEAD"])
    guard sha.count == 40, sha.allSatisfy(\.isHexDigit), try git(checkout, ["status", "--porcelain"]).isEmpty else { throw MetricError.invalid }
    return sha
}
