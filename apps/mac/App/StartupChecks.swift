import Darwin
import DeliaCore
import DeliaStore
import Foundation
import os

enum StartupFailure: String, Error {
    case checkDataInvalid = "check-data-invalid"
    case checkDataRelease = "check-data-release"
    case instanceTimeout = "instance-timeout"
    case checkConfiguration = "check-configuration"
    case checkSleep = "check-sleep"
    case checkCancelled = "check-cancelled"
    case startupFailed = "startup-failed"
}

func checkDataURL(_ path: String?, supplied: Bool = false, checkout: URL? = nil) throws -> URL? {
    // A Release build accepts an isolated folder only when it is built for the UI check's timings (`DELIA_UI_CHECK`).
    #if DEBUG || DELIA_UI_CHECK
    guard let path else {
        if supplied { throw StartupFailure.checkDataInvalid }
        return nil
    }
    guard path.hasPrefix("/") else { throw StartupFailure.checkDataInvalid }
    // Inspect the original components before standardizing: link/.. must not hide a symlink.
    var prefix = ""
    for component in path.split(separator: "/") {
        prefix += "/" + component
        var info = stat()
        if lstat(prefix, &info) == 0 {
            guard info.st_mode & S_IFMT != S_IFLNK else { throw StartupFailure.checkDataInvalid }
        } else if errno != ENOENT {
            throw StartupFailure.checkDataInvalid
        }
    }
    // This Debug-only anchor belongs to the checkout that built the executable, never the launch cwd.
    let checkout = (checkout ?? URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()).resolvingSymlinksInPath()
    let anchor = checkout.appending(path: "_prive")
    var info = stat()
    if lstat(anchor.path, &info) == 0 {
        guard info.st_mode & S_IFMT != S_IFLNK else { throw StartupFailure.checkDataInvalid }
    } else if errno != ENOENT {
        throw StartupFailure.checkDataInvalid
    }
    let allowed = anchor.pathComponents
    let candidate = URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL
    guard candidate.pathComponents.count > allowed.count,
          candidate.pathComponents.starts(with: allowed) else { throw StartupFailure.checkDataInvalid }
    return candidate
    #else
    guard path == nil, !supplied else { throw StartupFailure.checkDataRelease }
    return nil
    #endif
}

/// A check launch: one with any `-Delia…` argument.
func isCheckLaunch(_ arguments: [String]) -> Bool { arguments.dropFirst().contains { $0.hasPrefix("-Delia") } }

/// Whether this launch may open real audio devices (docs/development/hardware-tests.md): a check launch never does unless
/// it opts in as the hardware tests do, with `DELIA_HW_TESTS=1` or `-DeliaHardware YES`.
func launchUsesRealAudio(arguments: [String], environment: [String: String], hardware: Bool) -> Bool {
    hardware || environment["DELIA_HW_TESTS"] == "1" || !isCheckLaunch(arguments)
}

/// A check launch's Trash (note R17): a folder in its own data folder, so a check never moves anything into, or out of, the
/// user's Trash. A note's folder goes in by its id, and one of its WAVs as `<id>-<name>`, so two notes' files never meet
/// (recording R31). The real Trash is an owner check.
func checkTrash(_ root: URL) -> @Sendable (URL) throws -> URL? {
    { item in
        let bin = root.appending(path: "check-trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let target = item.hasDirectoryPath ? bin.appending(path: item.lastPathComponent, directoryHint: .isDirectory)
            : bin.appending(path: item.deletingLastPathComponent().lastPathComponent + "-" + item.lastPathComponent)
        try FileManager.default.moveItem(at: item, to: target)
        return target
    }
}

/// The UI check's data folder is new: absent, or empty as the check made it. A folder another run left can hold notes
/// recovery would read and model sets the transcription would check, so it is refused before any controller exists.
func requireFreshCheckData(_ url: URL) throws {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    guard let entries = try? FileManager.default.contentsOfDirectory(atPath: url.path), entries.isEmpty else {
        throw StartupFailure.checkDataInvalid
    }
}

@MainActor final class RunCheckReport {
    static let shared = RunCheckReport(file: UserDefaults.standard.string(forKey: "DeliaRunCheck").map { URL(filePath: $0) })
    private let file: URL?
    private var failure: StartupFailure?
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "startup")
    init(file: URL?) { self.file = file }
    func write(_ state: String) {
        guard failure == nil else { return }
        writeFile(state)
    }
    private func writeFile(_ state: String) {
        guard let file else { return }
        do { try writeAtomic(Data("\(state)\n".utf8), to: file) }
        catch { log.error("run-check-write \((error as NSError).code, privacy: .public)") }
    }
    func fail(_ error: StartupFailure) {
        log.error("\(error.rawValue, privacy: .public)")
        guard failure == nil else { return }
        failure = error
        writeFile("error " + error.rawValue)
    }
}

@MainActor func prepareInstanceCheck(
    config: CaptureConfig,
    sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    close: () -> Void,
    fail: (StartupFailure) -> Void
) async {
    do { try config.validate() }
    catch { fail(.checkConfiguration); return }
    do {
        try Task.checkCancellation()
        try await sleep(.milliseconds(config.mac.instanceRetryMs))
        try Task.checkCancellation()
    } catch is CancellationError {
        fail(.checkCancelled); return
    } catch {
        fail(.checkSleep); return
    }
    close()
}
