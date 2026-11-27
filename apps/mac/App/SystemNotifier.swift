// Spec: docs/specs/recording.md
// macOS's notifications for the ready notification (recording R44): the only file that imports UserNotifications, never
// compiled by the App tests' host and made only by a launch that is no check launch, so no test, check or render asks macOS or
// shows anything.

import Foundation
import UserNotifications

@MainActor final class SystemNotifier: NSObject, Notifier, UNUserNotificationCenterDelegate {
    var clicked: @MainActor (String) -> Void = { _ in }
    /// Made in `AppRuntime.make`, before Delia finishes launching, so a click that launched Delia reaches it.
    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }
    func allowed() async -> Bool? {
        switch await Self.status() {
        case .notDetermined: nil
        case .denied: false
        default: true // authorized, provisional or ephemeral
        }
    }
    /// The request starts in the same turn as `due`'s read, with no wait between.
    func ask(if due: () -> Bool) async {
        await withCheckedContinuation { (asked: CheckedContinuation<Void, Never>) in
            guard due() else { asked.resume(); return }
            // @Sendable: macOS answers on its own queue, and a closure made here would otherwise be the main actor's, which
            // Swift 6 checks when it runs and stops the app.
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable _, error in
                if let error { appLog.error("notification-ask-failed \((error as NSError).code, privacy: .public)") }
                asked.resume()
            }
        }
    }
    /// No sound is named, so macOS plays its default one, which its settings for Delia can turn off.
    func post(_ post: ReadyPost) { Self.add(post) }

    nonisolated private static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
    nonisolated private static func add(_ post: ReadyPost) {
        let content = UNMutableNotificationContent()
        content.title = post.title; content.body = post.body; content.sound = .default
        // The log holds the error's code, never the note's title.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: post.id, content: content, trigger: nil)) { error in
            if let error { appLog.error("notification-post-failed \((error as NSError).code, privacy: .public)") }
        }
    }

    /// Shown also while Delia is in front: it shows whether or not the window is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
    /// A response to it, forwarded by `forwardClick`: its identifier is the note's id.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        forwardClick(id: response.notification.request.identifier, isDefaultAction: response.actionIdentifier == UNNotificationDefaultActionIdentifier,
                     to: self, done: completionHandler)
    }
}
