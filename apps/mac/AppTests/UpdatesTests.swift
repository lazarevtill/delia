// Delia's own updates (docs/specs/updates.md) over stand-ins for the server, the connection and the waits, and the install over a
// disk image the test makes, signed ad hoc. No test asks a server, restarts Delia or touches an installed app.
import CryptoKit
import DeliaCore
import DeliaNet
import DeliaStore
import Foundation
import Testing

private func list(_ version: String, bytes: Data = Data("an image".utf8)) -> Data {
    let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    return Data(#"{"version":"\#(version)","macos-arm64":{"file":"Delia_\#(version)_arm64.dmg","size":\#(bytes.count),"sha256":"\#(hash)"}}"#.utf8)
}
private let tools = UpdatesMacConfig(toolSeconds: 60, reopenPollSeconds: 0.2)
private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

/// A folder with 0.4.0 downloaded, for the running `version`.
private func downloaded(_ dir: DataDir, running: String = "0.3.0", genuine: Bool = true) throws -> (folder: UpdateFolder, release: Release) {
    let folder = UpdateFolder(root: dir.root.appending(path: "updates", directoryHint: .isDirectory), running: running, tools: tools, genuine: { _ in genuine })
    let release = try #require(Release(list: list("0.4.0")))
    try folder.makeRoom(for: release)
    try Data("an image".utf8).write(to: folder.image(release))
    try folder.keep(list("0.4.0"))
    return (folder, release)
}

// spec: updates R3 R4: a launch installs a downloaded update once; Restart to update still can; once it runs, its image goes
@Test func aLaunchInstallsADownloadedUpdateOnce() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (folder, release) = try downloaded(dir)
    #expect(folder.due() == release)
    #expect(folder.due() == nil, "an install that did not take is not tried again at each launch")
    #expect(folder.staged() == release)
    folder.tryAgain()
    #expect(folder.due() == release)
    let updated = UpdateFolder(root: folder.root, running: "0.4.0", tools: tools, genuine: folder.genuine)
    #expect(updated.due() == nil && !exists(folder.root))
}

// spec: updates R2 R3: changed bytes or another signature never install, and what they were goes
@Test func anImageThatIsNotTheListedOneNeverInstalls() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (changed, release) = try downloaded(dir)
    try Data("another!".utf8).write(to: changed.image(release))
    #expect(changed.due() == nil && !exists(changed.root))
    let unsigned = try downloaded(dir, genuine: false).folder
    #expect(unsigned.due() == nil && !exists(unsigned.root))
}

// spec: updates R3: a download under way is kept across launches, and another version's image makes room for the new one
@Test func aDownloadUnderWayIsKeptAndAnOlderImageGoes() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let (folder, old) = try downloaded(dir)
    #expect(folder.due() == old) // tried
    let new = try #require(Release(list: list("0.5.0"))), part = folder.root.appending(path: new.file + ".part")
    try Data("an".utf8).write(to: part)
    try folder.makeRoom(for: new)
    #expect(exists(part) && !exists(folder.image(old)) && folder.staged() == nil)
    #expect(folder.due() == nil && exists(part))
    #expect(try String(contentsOf: folder.root.appending(path: "tried"), encoding: .utf8) == "0.4.0")
}

/// A signed app bundle that names `version`, and a tool run to make it.
private func tool(_ path: String, _ arguments: String...) throws {
    let process = Process(); process.executableURL = URL(filePath: path); process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
    try process.run(); process.waitUntilExit()
    try #require(process.terminationStatus == 0)
}
private func app(_ url: URL, _ version: String, identifier: String) throws {
    let contents = url.appending(path: "Contents"), program = contents.appending(path: "MacOS/Delia")
    try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: program)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Delia", "CFBundleShortVersionString": version],
                                       format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
    try tool("/usr/bin/codesign", "--force", "--sign", "-", url.path)
}

// spec: updates R2 R3: the image's app takes the place of the one that runs, whole, only when image and app meet the signature and
// the app is the version listed; anything else leaves the app as it was
@Test(.timeLimit(.minutes(1))) func theDownloadedAppTakesThisOnesPlace() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let identifier = "example.delia.check", rule = "identifier \"\(identifier)\"", other = "identifier \"example.other\""
    let mine = dir.root.appending(path: "Applications/Delia.app", directoryHint: .isDirectory)
    try app(mine, "0.3.0", identifier: identifier)
    func version() -> String? { NSDictionary(contentsOf: mine.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
    let source = dir.root.appending(path: "source"), dmg = dir.root.appending(path: "Delia.dmg")
    try app(source.appending(path: "Delia.app"), "0.4.0", identifier: identifier)
    try tool("/usr/bin/hdiutil", "create", "-quiet", "-volname", "Delia", "-srcfolder", source.path, "-format", "ULFO", dmg.path)
    try tool("/usr/bin/codesign", "--sign", "-", "--identifier", identifier, dmg.path)
    let bytes = try Data(contentsOf: dmg)
    /// The image listed as `listed`, for a Delia whose signature asks `image` of an image and `inside` of an app.
    func folder(_ name: String, listed: String = "0.4.0", image: String = rule, inside: String = rule) throws -> (UpdateFolder, Release) {
        let data = list(listed, bytes: bytes), release = try #require(Release(list: data))
        let folder = UpdateFolder(root: dir.root.appending(path: name), running: "0.3.0", tools: tools,
                                  genuine: { meets($0.pathExtension == "dmg" ? image : inside, $0) })
        try folder.makeRoom(for: release); try bytes.write(to: folder.image(release)); try folder.keep(data)
        return (folder, release)
    }
    #expect(try folder("other-image", image: other).0.staged() == nil, "the image is not signed as this app is")
    let (forged, listed) = try folder("other-app", inside: other)
    #expect(forged.staged() == listed)
    #expect(throws: UpdateFailure.app) { try forged.install(listed, over: mine) }
    let (misnamed, newer) = try folder("other-version", listed: "0.5.0")
    #expect(throws: UpdateFailure.app) { try misnamed.install(newer, over: mine) }
    #expect(version() == "0.3.0" && meets(rule, mine))
    let (update, release) = try folder("good")
    #expect(update.due() == release)
    try update.install(release, over: mine)
    #expect(version() == "0.4.0" && meets(rule, mine))
    #expect(try FileManager.default.contentsOfDirectory(atPath: mine.deletingLastPathComponent().path) == ["Delia.app"])
    // One byte of the app changed after it was signed.
    let info = mine.appending(path: "Contents/Info.plist")
    try (Data(contentsOf: info) + Data(" ".utf8)).write(to: info)
    #expect(!meets(rule, mine))
}

// spec: updates R1 R2: only a build with the server's https address and a Developer ID has updates, and a test build has none
@Test func onlyABuildMadeForItUpdatesItself() throws {
    #expect(updateServer(["DeliaUpdateURL": "https://updates.example"])?.absoluteString == "https://updates.example")
    for text in ["", "http://updates.example", "updates.example"] { #expect(updateServer(["DeliaUpdateURL": text]) == nil) }
    #expect(updateServer([:]) == nil && updateServer(nil) == nil)
    #expect(ownRequirement() == nil)
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    #expect(canReplace(dir.root))
    #expect(!canReplace(URL(filePath: "/System/Applications/Calculator.app")))
}

/// Stand-ins for the server, the connection, the disk and the waits.
@MainActor private final class Held {
    var answer: Result<Data, any Error> = .success(list("0.4.0")), free = true, staged: Release?, genuine = true
    /// Told while the list is on its way, and as the download starts.
    var asking: @MainActor () -> Void = {}, during: @MainActor () -> Void = {}
    private(set) var steps: [String] = [], waits: [Duration] = [], cancelled = false
    private var sleeping: CheckedContinuation<Void, Never>?
    private var told: ((Bool) -> Void)?
    func allow(_ on: Bool) { free = on; told?(on) }
    func operations(running: String = "0.3.0") -> UpdateOperations {
        UpdateOperations(
            running: running,
            list: { try await MainActor.run { self.steps.append("list"); self.asking(); return try self.answer.get() } },
            download: { release, progress in
                await MainActor.run { self.steps.append("download"); self.cancelled = false; self.during() }
                await progress(release.size / 2)
                if await self.cancelled { throw CancellationError() }
                await progress(release.size)
                await MainActor.run { if self.genuine { self.staged = release } }
            },
            cancel: { _ in await MainActor.run { self.steps.append("cancel"); self.cancelled = true } },
            staged: { await self.staged },
            makeRoom: { _ in await MainActor.run { self.steps.append("room"); self.staged = nil } },
            keep: { _ in await MainActor.run { self.steps.append("keep") } },
            clear: { await MainActor.run { self.steps.append("clear") } },
            watch: { told in self.told = told; Task { @MainActor in told(self.free) }; return { self.told = nil } },
            sleep: { wait in await self.sleep(wait) },
            restart: { self.steps.append("restart") },
            reopen: { self.steps.append("reopen") })
    }
    private func sleep(_ wait: Duration) async {
        waits.append(wait)
        await withTaskCancellationHandler {
            await withCheckedContinuation { if Task.isCancelled { $0.resume() } else { sleeping = $0 } }
        } onCancel: { Task { @MainActor in self.wake() } }
    }
    func wake() { sleeping?.resume(); sleeping = nil }
    /// The looks so far have ended and Delia waits for the `count`th time.
    func waited(_ count: Int) async throws {
        while waits.count < count { try await Task.sleep(for: .milliseconds(2)) }
        try #require(waits.count == count)
    }
    func forget() { steps = [] }
}
@MainActor private func updates(_ held: Held, _ dir: DataDir, running: String = "0.3.0", call: Shared<Bool> = Shared(false), recording: Shared<Bool> = Shared(false))
    -> (updates: Updates, settings: AppSettings, following: Task<Void, Never>) {
    let settings = AppSettings(dir: dir)
    let updates = Updates(config: UpdatesConfig(checkHours: 24, retryMinutes: 30, manifestMaxBytes: 65536), settings: settings, operations: held.operations(running: running),
                          callOn: { call.value }, recording: { recording.value })
    return (updates, settings, Task { await updates.follow() })
}
private let day = Duration.seconds(24 * 3600), soon = Duration.seconds(30 * 60)

// spec: updates R1 R3: a launch looks, downloads the newer image and offers it, then looks again a day later, downloading nothing twice
@MainActor @Test(.timeLimit(.minutes(1))) func aLaunchFindsANewerDeliaAndLooksAgainADayLater() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let held = Held(), (updates, _, following) = updates(held, dir); defer { following.cancel() }
    var seen: Updates.Phase?
    held.during = { seen = updates.phase }
    try await held.waited(1)
    #expect(seen == .downloading(version: "0.4.0", percent: 0))
    #expect(updates.phase == .ready(version: "0.4.0") && updates.line == S.updateReadyMac("0.4.0") && !updates.busy)
    #expect(held.steps == ["list", "room", "download", "keep"] && held.waits == [day])
    held.forget(); held.wake()
    try await held.waited(2)
    #expect(held.steps == ["list"] && updates.phase == .ready(version: "0.4.0"))
    // A newer one still replaces it.
    held.answer = .success(list("0.5.0")); held.forget(); held.wake()
    try await held.waited(3)
    #expect(held.steps == ["list", "room", "download", "keep"] && updates.phase == .ready(version: "0.5.0"))
}

// spec: updates R1 R2: the same or an older version is never offered; no answer, or a list that names nothing, is tried again soon
@MainActor @Test(.timeLimit(.minutes(1))) func anOlderListOffersNothingAndAFailedLookIsTriedAgainSoon() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let held = Held(), (updates, _, following) = updates(held, dir, running: "0.4.0"); defer { following.cancel() }
    try await held.waited(1)
    #expect(updates.phase == .current && held.steps == ["list"] && held.waits == [day])
    held.answer = .failure(ModelDownloadError.response); held.wake()
    try await held.waited(2)
    #expect(updates.phase == .failed && held.waits.last == soon)
    held.answer = .success(Data("<html>".utf8)); held.wake()
    try await held.waited(3)
    #expect(updates.phase == .failed && held.waits.last == soon)
}

// spec: updates R1 R2: an image that is not signed as this app is goes, is never offered, and is not downloaded again before the next
// day's look
@MainActor @Test(.timeLimit(.minutes(1))) func anImageOfAnotherSignatureIsDeleted() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let held = Held(); held.genuine = false
    let (updates, _, following) = updates(held, dir); defer { following.cancel() }
    try await held.waited(1)
    #expect(updates.phase == .failed && held.steps.last == "clear" && held.waits == [day])
}

// spec: updates R1 R5: a look by itself waits for a call and for a connection that costs nothing; a click looks whatever the
// connection costs and the switch says, and waits only for a call, saying so
@MainActor @Test(.timeLimit(.minutes(1))) func aLookByItselfWaitsAndAClickLooksAtOnce() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let held = Held(), call = Shared(true); held.free = false
    let (updates, settings, following) = updates(held, dir, running: "0.4.0", call: call); defer { following.cancel() }
    try await held.waited(1)
    #expect(updates.phase == .idle && held.steps.isEmpty && held.waits == [soon], "a call")
    updates.check()
    try await held.waited(2)
    #expect(updates.phase == .failed && held.steps.isEmpty)
    call.value = false; held.wake()
    try await held.waited(3)
    #expect(held.steps.isEmpty, "the connection costs something")
    updates.check()
    try await held.waited(4)
    #expect(updates.phase == .current && held.steps == ["list"])
    // The switch: off looks at nothing by itself, a click still does, and on looks at once.
    held.free = true; held.forget()
    await updates.setAuto(false)
    #expect(!settings.value.autoUpdate && !AppSettings(dir: dir).value.autoUpdate)
    held.wake()
    try await held.waited(5)
    #expect(held.steps.isEmpty && held.waits.last == day)
    updates.check()
    try await held.waited(6)
    #expect(held.steps == ["list"])
    held.forget()
    await updates.setAuto(true)
    try await held.waited(7)
    #expect(held.steps == ["list"] && settings.value.autoUpdate)
}

// spec: updates R1 R3 R5: a call, the connection's cost or the switch, once the list was asked for, starts no download
@MainActor @Test(.timeLimit(.minutes(1))) func whatChangesWhileTheListIsOnItsWayStartsNoDownload() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let held = Held(), call = Shared(false)
    held.asking = { call.value = true }
    let (updates, _, following) = updates(held, dir, call: call); defer { following.cancel() }
    try await held.waited(1)
    #expect(held.steps == ["list"] && updates.phase == .idle && held.waits == [soon])
    call.value = false; held.asking = { held.allow(false) }; held.forget(); held.wake()
    try await held.waited(2)
    #expect(held.steps == ["list"] && updates.phase == .idle)
}

// spec: updates R3 R5: a call stops any download; the switch and the connection's cost stop one the user did not ask for
@MainActor @Test(.timeLimit(.minutes(1))) func aCallTheSwitchAndTheCostStopADownload() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let held = Held(), call = Shared(false)
    held.during = { call.value = true }
    let (updates, settings, following) = updates(held, dir, call: call); defer { following.cancel() }
    try await held.waited(1)
    #expect(held.steps == ["list", "room", "download", "cancel"] && updates.phase == .idle && held.waits == [soon])
    call.value = false; held.during = { held.allow(false) }; held.forget(); held.wake()
    try await held.waited(2)
    #expect(held.steps.last == "cancel" && updates.phase == .idle)
    // Asked for, the same cost stops nothing.
    held.forget(); updates.check()
    try await held.waited(3)
    #expect(held.steps == ["list", "room", "download", "keep"] && updates.phase == .ready(version: "0.4.0"))
    held.staged = nil; held.free = true; held.forget()
    var off: Task<Void, Never>?
    held.during = { off = Task { await updates.setAuto(false) } }
    held.wake()
    try await held.waited(4)
    await off?.value
    #expect(!settings.value.autoUpdate)
}

// spec: updates R4: Restart to update is refused while a recording runs or is being saved, and with nothing to install
@MainActor @Test(.timeLimit(.minutes(1))) func restartToUpdateWaitsForTheRecording() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let held = Held(), recording = Shared(true)
    let (updates, _, following) = updates(held, dir, recording: recording); defer { following.cancel() }
    try await held.waited(1)
    held.forget()
    await updates.restart()
    updates.quitting() // an ordinary Quit
    #expect(updates.problem == S.updateRecording() && held.steps.isEmpty && !updates.restarting)
    recording.value = false
    await updates.restart()
    #expect(updates.problem == nil && held.steps == ["restart"] && updates.restarting)
    updates.quitting()
    #expect(held.steps == ["restart", "reopen"])
    let gone = Held(), other = Updates(config: UpdatesConfig(checkHours: 24, retryMinutes: 30, manifestMaxBytes: 1), settings: AppSettings(dir: dir),
                                       operations: gone.operations(), callOn: { false }, recording: { false })
    await other.restart()
    #expect(other.phase == .failed && gone.steps.isEmpty && !other.restarting)
}
