import AppKit
import DeliaCore
import Foundation
import Darwin

@MainActor final class SingleInstance {
    private let descriptor: Int32
    private var observer: NSObjectProtocol?
    private var pending = false
    private var tokens: [String] = []
    private var show: (() -> Void)?
    private let name: Notification.Name
    private init(descriptor: Int32, identifier: String) {
        self.descriptor = descriptor
        name = Notification.Name(identifier + ".show")
        observer = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
            // Notification is not Sendable; extract its String payload before entering the main actor.
            let token = notification.object as? String
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = true
                if let token { self.tokens.append(token) }
                self.deliver()
            }
        }
    }
    private func deliver() {
        guard let show, pending else { return }
        show(); pending = false
        for token in tokens {
            DistributedNotificationCenter.default().postNotificationName(Notification.Name(token), object: nil, userInfo: nil, deliverImmediately: true)
        }
        tokens.removeAll()
    }
    func install(_ action: @escaping () -> Void) { show = action; deliver() }
    static func acquire(identifier: String, config: CaptureConfig) throws -> SingleInstance? {
        // An atomic advisory lock outside the data folder also covers two simultaneous first launches.
        let lock = FileManager.default.temporaryDirectory.appending(path: identifier + ".instance")
        let fd = Darwin.open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return SingleInstance(descriptor: fd, identifier: identifier) }
        let lockError = errno; Darwin.close(fd)
        guard lockError == EWOULDBLOCK else { throw POSIXError(POSIXErrorCode(rawValue: lockError) ?? .EIO) }
        let token = identifier + ".shown." + UUID().uuidString
        final class Reply: @unchecked Sendable { var received = false }
        let reply = Reply()
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: Notification.Name(token), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { reply.received = true }
        }
        defer { center.removeObserver(observer) }
        let deadline = Date(timeIntervalSinceNow: Double(config.mac.instanceWaitMs) / 1000)
        repeat {
            center.postNotificationName(Notification.Name(identifier + ".show"), object: token, userInfo: nil, deliverImmediately: true)
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: identifier) where app.processIdentifier != getpid() {
                app.activate(options: [])
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: Double(config.mac.instanceRetryMs) / 1000))
        } while !reply.received && Date() < deadline
        guard reply.received else { throw StartupFailure.instanceTimeout }
        return nil
    }
    // Process lifetime lease: the OS releases flock even on a crash. Never unlink the inode while it may be locked.
}
