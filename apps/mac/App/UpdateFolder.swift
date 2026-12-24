// Spec: docs/specs/updates.md
// The downloaded update on disk (R2, R3): the `updates` folder with the disk image, the list that names it and the version an
// install was tried of; the signature it must carry; and its install in the place of this app. Nothing here asks the network.

import CryptoKit
import Darwin
import DeliaCore
import Foundation
import Security

/// `shared/config/updates.json`, whose `publicKey` is Windows' alone, and `shared/config/updates-mac.json`.
struct UpdatesConfig: Decodable { let checkHours: Double, retryMinutes: Double, manifestMaxBytes: Int }
struct UpdatesMacConfig: Decodable { let toolSeconds: Double, reopenPollSeconds: Double }

enum UpdateFailure: String, Error { case list, image, tool, app, swap }

struct UpdateFolder: Sendable {
    let root: URL
    /// The version of the app that runs.
    let running: String
    let tools: UpdatesMacConfig
    /// R2: whether the disk image or app at a path is signed as this app is.
    let genuine: @Sendable (URL) -> Bool
    private var list: URL { root.appending(path: "latest.json") }
    private var tried: URL { root.appending(path: "tried") }

    /// R3: the disk image that may install: its list names a newer version, and its bytes are the ones the list names and carry
    /// Delia's signature.
    func staged() -> Release? {
        guard let data = try? Data(contentsOf: list), let release = Release(list: data), release.newer(than: running),
              let bytes = try? Data(contentsOf: image(release), options: .alwaysMapped),
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == release.sha256, genuine(image(release)) else { return nil }
        return release
    }
    func image(_ release: Release) -> URL { root.appending(path: release.file) }
    /// R3: the update to install at this launch, marked as tried first: an install that did not take is not tried again by
    /// itself, so a launch never loops. An update that no longer serves is deleted.
    func due() -> Release? {
        guard let release = staged() else {
            // A download still under way has its `.part` and no list, and is kept to go on from.
            if FileManager.default.fileExists(atPath: list.path) { clear() }
            return nil
        }
        guard (try? String(contentsOf: tried, encoding: .utf8)) != release.version else { return nil }
        // Without the mark on disk the install could repeat at every launch, so it does not run.
        guard (try? Data(release.version.utf8).write(to: tried)) != nil else { return nil }
        return release
    }
    /// Deletes what an update left.
    func clear() { try? FileManager.default.removeItem(at: root) }
    /// Before `release` downloads: another version's image goes, its list first, so no launch takes the one for the other.
    func makeRoom(for release: Release) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: list)
        for item in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        where item.lastPathComponent != tried.lastPathComponent && !item.lastPathComponent.hasPrefix(release.file) {
            try? FileManager.default.removeItem(at: item)
        }
    }
    /// The list of the image just downloaded, which makes it an update to install.
    func keep(_ data: Data) throws { try data.write(to: list, options: .atomic) }
    /// R4: Restart to update installs also what a launch tried before.
    func tryAgain() { try? FileManager.default.removeItem(at: tried) }

    /// R3: puts the app of `release`'s disk image in the place of `app`, in one step, once the copy carries Delia's signature and
    /// names that version; anything else leaves `app` as it was. The app that ran goes with the working folder.
    func install(_ release: Release, over app: URL) throws {
        let files = FileManager.default
        // On the app's own volume, so the exchange is one rename.
        let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: work) }
        let mount = work.appending(path: "image", directoryHint: .isDirectory), next = work.appending(path: "Delia.app", directoryHint: .isDirectory)
        try files.createDirectory(at: mount, withIntermediateDirectories: false)
        try run("/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image(release).path)
        do {
            defer { try? run("/usr/bin/hdiutil", "detach", "-force", mount.path) }
            try files.copyItem(at: mount.appending(path: next.lastPathComponent), to: next)
        }
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: next.appending(path: "Contents/Info.plist")), format: nil)
        guard genuine(next), (info as? [String: Any])?["CFBundleShortVersionString"] as? String == release.version else { throw UpdateFailure.app }
        guard renamex_np(next.path, app.path, UInt32(RENAME_SWAP)) == 0 else { throw UpdateFailure.swap }
    }
    private func run(_ tool: String, _ arguments: String...) throws {
        let process = Process(), ended = DispatchSemaphore(value: 0)
        process.executableURL = URL(filePath: tool); process.arguments = arguments
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        guard ended.wait(timeout: .now() + tools.toolSeconds) == .success else { process.terminate(); throw UpdateFailure.tool }
        guard process.terminationStatus == 0 else { throw UpdateFailure.tool }
    }

    /// R3: at launch, before anything opens: an update downloaded earlier takes the place of `app`, and this process goes on as
    /// the new version, so the file or the login it was started with still reaches it.
    func atLaunch(app: URL, executable: URL) {
        guard let release = due() else { return }
        do { try install(release, over: app) } catch {
            appLog.error("update-install-failed \((error as? UpdateFailure)?.rawValue ?? "files", privacy: .public)")
            return
        }
        var arguments = CommandLine.arguments.map { strdup($0) } + [nil]
        execv(executable.path, &arguments)
        // This process is the old version inside the new one's folder: it ends, and the new one starts by itself.
        reopenOnceEnded(app, tools)
        exit(0)
    }
}

/// Starts `app` again once this process ended, so the new one finds no Delia running.
func reopenOnceEnded(_ app: URL, _ tools: UpdatesMacConfig) {
    let waiter = Process()
    waiter.executableURL = URL(filePath: "/bin/sh")
    waiter.arguments = ["-c", "while /bin/kill -0 \"$0\" 2>/dev/null; do /bin/sleep \"$2\"; done; exec /usr/bin/open \"$1\"", String(getpid()), app.path,
                        String(tools.reopenPollSeconds)]
    do { try waiter.run() } catch { appLog.error("update-reopen-failed") }
}

/// R1: where this build looks for updates: the server its Info.plist names; none in a build made without one.
func updateServer(_ info: [String: Any]?) -> URL? {
    guard let text = info?["DeliaUpdateURL"] as? String, let url = URL(string: text), url.scheme == "https", url.host() != nil else { return nil }
    return url
}
/// R1: the update server and the folder of this build's updates, its version and signature in it; nil for a build that has none.
func updateSource(data: URL, tools: UpdatesMacConfig) -> (server: URL, folder: UpdateFolder)? {
    let info = Bundle.main.infoDictionary
    guard let server = updateServer(info), let running = info?["CFBundleShortVersionString"] as? String, let requirement = ownRequirement() else { return nil }
    return (server, UpdateFolder(root: data.appending(path: "updates", directoryHint: .isDirectory), running: running, tools: tools,
                                 genuine: { meets(requirement, $0) }))
}
/// R3: whether an app can put another in its place: its folder and itself can be changed, as neither can on a disk image, or where
/// macOS runs an app it keeps apart until it is moved.
func canReplace(_ app: URL) -> Bool { access(app.deletingLastPathComponent().path, W_OK) == 0 && access(app.path, W_OK) == 0 }

/// R2: what this app's own signature requires of a newer Delia, as macOS keeps the permissions it gave by the same words: the
/// owner's Developer ID and Delia's identifier. Nil for a build that carries no Developer ID.
func ownRequirement() -> String? {
    var me: SecCode?, code: SecStaticCode?, developer: SecRequirement?, own: SecRequirement?, text: CFString?
    guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &code) == errSecSuccess, let code,
          SecRequirementCreateWithString("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" as CFString, [], &developer) == errSecSuccess,
          SecCodeCheckValidity(me, [], developer) == errSecSuccess,
          SecCodeCopyDesignatedRequirement(code, [], &own) == errSecSuccess, let own,
          SecRequirementCopyString(own, [], &text) == errSecSuccess, let text else { return nil }
    return text as String
}
/// R2: whether the disk image or app at `url` is whole and its signature meets `requirement`, the code inside it too.
func meets(_ requirement: String, _ url: URL) -> Bool {
    var code: SecStaticCode?, rule: SecRequirement?
    guard SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule,
          SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
    return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), rule) == errSecSuccess
}
