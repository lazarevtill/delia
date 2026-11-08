// Launch at login (Mac design 12, setup R18 and R19): on by default, registered once after setup completes, never
// re-registered after the user turns it off. The switch shows macOS's own status.

import Foundation
import Observation
import os
import ServiceManagement

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "login")

@MainActor @Observable final class LaunchAtLogin {
    private(set) var status: SMAppService.Status
    /// Shown in Settings when the one-time registration, its record or a change of the switch failed; a later success
    /// clears it.
    private(set) var registrationFailed = false
    private let settings: AppSettings
    private let setupComplete: () -> Bool
    private let register: () throws -> Void
    private let unregister: () throws -> Void
    private let readStatus: () -> SMAppService.Status

    /// `setupComplete` says whether setup is complete (setup R8). The other three default to `SMAppService.mainApp`;
    /// tests replace them, so that no test registers this app with macOS.
    init(settings: AppSettings, setupComplete: @escaping () -> Bool,
         register: @escaping () throws -> Void = { try SMAppService.mainApp.register() },
         unregister: @escaping () throws -> Void = { try SMAppService.mainApp.unregister() },
         readStatus: @escaping () -> SMAppService.Status = { SMAppService.mainApp.status }) {
        self.settings = settings; self.setupComplete = setupComplete
        self.register = register; self.unregister = unregister; self.readStatus = readStatus
        status = readStatus()
        keepDecision()
    }
    func refresh() { status = readStatus(); keepDecision() }
    var isOn: Bool { status == .enabled }
    var requiresApproval: Bool { status == .requiresApproval }

    /// `.enabled` or `.requiresApproval` seen before the flag was saved: kept until a save succeeds, so a later
    /// `.notRegistered` never registers.
    private var observedDecision = false
    /// Each read of the status, during setup too, records `.enabled` or `.requiresApproval` (the user's switch turned
    /// off in Login Items) as the decision, so removing Delia from Login Items before setup completes stays the user's.
    private func keepDecision() {
        guard !settings.value.launchAtLoginRegistered, observedDecision || status == .requiresApproval || status == .enabled else { return }
        observedDecision = true
        do { try settings.update { $0.launchAtLoginRegistered = true }; registrationFailed = false }
        catch { registrationFailed = true; log.error("launch-at-login-save \((error as NSError).code, privacy: .public)") }
    }

    /// The one automatic registration, safe to call at any time and done only while setup is complete: the actual
    /// status is read first, which records a decision it finds; a saved flag means it happened. The flag is saved before
    /// the registration, so it is never tried twice.
    func registerOnceWhenSetupComplete() {
        guard setupComplete() else { return }
        refresh()
        guard !settings.value.launchAtLoginRegistered, !observedDecision, status == .notRegistered || status == .notFound else { return }
        do {
            try settings.update { $0.launchAtLoginRegistered = true }
            try register()
            registrationFailed = false
        } catch { registrationFailed = true; log.error("launch-at-login-register \((error as NSError).code, privacy: .public)") }
        refresh()
    }
    /// The user's own switch; both directions count as the user's decision, saved before it is taken. While macOS waits
    /// for the user's approval in Login Items, it changes nothing: only the user changes that record, there.
    func set(_ on: Bool) {
        refresh()
        guard !requiresApproval else { return }
        do {
            try settings.update { $0.launchAtLoginRegistered = true }
            if on { try register() } else { try unregister() }
            registrationFailed = false
        } catch { registrationFailed = true; log.error("launch-at-login-switch \((error as NSError).code, privacy: .public)") }
        refresh()
    }
    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
    /// Follows setup (R18): calls `registerOnceWhenSetupComplete()` at once when setup is complete, and after each
    /// change of setup's state while it is complete. Only the setup-complete check is observed: the call runs on the next
    /// main-actor turn, so its own reads of the status and the record are not.
    func followSetup() -> Observed {
        Observed { [weak self] in
            guard let self, setupComplete() else { return }
            Task { self.registerOnceWhenSetupComplete() }
        }
    }
}
