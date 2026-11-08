// Launch at login (Mac design 12, setup R18 and R19): on by default, registered once after setup completes, never
// re-registered after the user turns it off. The switch shows macOS's own status.

import Foundation
import Observation
import os
import ServiceManagement

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "login")

@MainActor @Observable final class LaunchAtLogin {
    private(set) var status: SMAppService.Status
    /// Shown in Settings when the one-time registration failed; a later successful switch clears it.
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
    }
    func refresh() { status = readStatus() }
    var isOn: Bool { status == .enabled }
    var requiresApproval: Bool { status == .requiresApproval }

    /// `.enabled` or `.requiresApproval` seen before the flag could be saved: kept until a save succeeds, so a later
    /// `.notRegistered` never registers.
    private var observedDecision = false
    /// The one registration in progress: its save is awaited, and a second call meanwhile must not register again.
    private var registering = false

    /// The one automatic registration, safe to call at any time and done only while setup is complete: the actual
    /// status is read first; `.requiresApproval` is the user's revocation and counts as done, as does `.enabled`;
    /// a saved flag means it happened. The flag is saved before the registration, so it is never tried twice.
    func registerOnceWhenSetupComplete() async {
        guard setupComplete(), !registering else { return }
        registering = true; defer { registering = false }
        refresh()
        guard !settings.value.launchAtLoginRegistered else { return }
        if observedDecision || status == .requiresApproval || status == .enabled {
            observedDecision = true
            do { try await settings.update { $0.launchAtLoginRegistered = true }; registrationFailed = false }
            catch { registrationFailed = true; log.error("launch-at-login-save \((error as NSError).code, privacy: .public)") }
            return
        }
        guard status == .notRegistered || status == .notFound else { return }
        do {
            try await settings.update { $0.launchAtLoginRegistered = true }
            try register()
            registrationFailed = false
        } catch { registrationFailed = true; log.error("launch-at-login-register \((error as NSError).code, privacy: .public)") }
        refresh()
    }
    /// The user's own switch; both directions count as the user's decision, saved before it is taken.
    func set(_ on: Bool) async throws {
        defer { refresh() }
        try await settings.update { $0.launchAtLoginRegistered = true }
        if on { try register() } else { try unregister() }
        registrationFailed = false
    }
    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
}
