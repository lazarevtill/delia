import AppKit
import DeliaCore
import DeliaStore
import Foundation
import ServiceManagement
import SwiftUI
import Testing

// Every LaunchAtLogin here gets fakes for register, unregister and readStatus, so no test reaches SMAppService.

// spec: setup R18
@MainActor @Test func launchAtLoginRegistersOnceReconcilesStatusAndNeverAfterRevocation() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var registered = 0, status = SMAppService.Status.notRegistered, complete = false
    let settings = AppSettings(dir: dir)
    let login = LaunchAtLogin(settings: settings, setupComplete: { complete },
                              register: { registered += 1; status = .enabled }, unregister: { status = .notRegistered }, readStatus: { status })
    await login.registerOnceWhenSetupComplete(); #expect(registered == 0 && !settings.value.launchAtLoginRegistered)
    complete = true
    await login.registerOnceWhenSetupComplete(); #expect(registered == 1 && login.isOn && settings.value.launchAtLoginRegistered)
    status = .requiresApproval; await login.registerOnceWhenSetupComplete(); #expect(registered == 1 && login.requiresApproval)
    status = .notRegistered; await login.registerOnceWhenSetupComplete(); #expect(registered == 1 && !login.isOn)

    let otherDir = try tempDir(); defer { try? FileManager.default.removeItem(at: otherDir.root) }
    let other = AppSettings(dir: otherDir)
    let second = LaunchAtLogin(settings: other, setupComplete: { true }, register: { Issue.record("registered twice") },
                               unregister: { Issue.record("unregistered") }, readStatus: { .enabled })
    await second.registerOnceWhenSetupComplete(); #expect(other.value.launchAtLoginRegistered && second.isOn)

    let thirdDir = try tempDir(); defer { try? FileManager.default.removeItem(at: thirdDir.root) }
    let third = LaunchAtLogin(settings: AppSettings(dir: thirdDir), setupComplete: { true }, register: { throw POSIXError(.EPERM) },
                              unregister: { Issue.record("unregistered") }, readStatus: { .notRegistered })
    await third.registerOnceWhenSetupComplete(); #expect(third.registrationFailed)
}

// spec: setup R19
@MainActor @Test func theSwitchIsTheUsersDecisionAndIsSavedBeforeItIsTaken() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var status = SMAppService.Status.notRegistered, registered = 0, failing = false
    let settings = AppSettings(dir: dir)
    let login = LaunchAtLogin(settings: settings, setupComplete: { true },
                              register: { if failing { throw POSIXError(.EPERM) }; registered += 1; status = .enabled },
                              unregister: { status = .notRegistered }, readStatus: { status })
    failing = true; await login.registerOnceWhenSetupComplete(); #expect(login.registrationFailed)
    failing = false; await login.set(true); #expect(login.isOn && !login.registrationFailed && registered == 1)
    await login.set(false); #expect(!login.isOn && settings.value.launchAtLoginRegistered)
    await login.registerOnceWhenSetupComplete(); #expect(registered == 1 && !login.isOn)

    // A choice that cannot be saved changes nothing.
    let heldDir = try tempDir(); defer { try? FileManager.default.removeItem(at: heldDir.root) }
    try Data("{\"version\":1,\"launchAtLoginRegistered\":false}\n".utf8).write(to: heldDir.root.appending(path: "settings.json"))
    let file = heldDir.root.appending(path: "settings.json")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
    let held = LaunchAtLogin(settings: AppSettings(dir: heldDir), setupComplete: { true }, register: { Issue.record("registered unsaved") },
                             unregister: { Issue.record("unregistered unsaved") }, readStatus: { .notRegistered })
    await held.set(true); #expect(held.registrationFailed && !held.isOn)
    await held.registerOnceWhenSetupComplete(); #expect(held.registrationFailed && !held.isOn)
}

// spec: setup R18
@MainActor @Test func anObservedDecisionThatCannotBeSavedIsKeptAndNeverRegistersLater() async throws {
    for seen in [SMAppService.Status.enabled, .requiresApproval] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        var status = seen
        let settings = AppSettings(dir: dir)
        // A folder that refuses new files makes the save fail, from the first read of the status on.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.root.path) }
        let login = LaunchAtLogin(settings: settings, setupComplete: { true }, register: { Issue.record("registered after the user's decision") },
                                  unregister: { Issue.record("unregistered") }, readStatus: { status })
        await login.registerOnceWhenSetupComplete(); #expect(login.registrationFailed && !settings.value.launchAtLoginRegistered)
        status = .notRegistered; await login.registerOnceWhenSetupComplete(); #expect(login.registrationFailed && !settings.value.launchAtLoginRegistered)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.root.path)
        await login.registerOnceWhenSetupComplete(); #expect(!login.registrationFailed && settings.value.launchAtLoginRegistered)
    }
}

// spec: setup R18: `.enabled` or `.requiresApproval` read while setup is still running, at creation or when Delia becomes
// active, is the user's decision; removing Delia from Login Items before setup completes never makes it register
@MainActor @Test func aDecisionSeenBeforeSetupCompletesIsKeptWhenTheUserThenRemovesTheLoginItem() async throws {
    for seen in [SMAppService.Status.requiresApproval, .enabled] {
        for atCreation in [true, false] {
            let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
            var status = atCreation ? seen : .notRegistered, complete = false
            let settings = AppSettings(dir: dir)
            let login = LaunchAtLogin(settings: settings, setupComplete: { complete }, register: { Issue.record("registered after the user's decision") },
                                      unregister: { Issue.record("unregistered") }, readStatus: { status })
            if !atCreation { status = seen; login.refresh() }
            status = .notRegistered; login.refresh() // the user removed Delia from Login Items
            complete = true; await login.registerOnceWhenSetupComplete()
            #expect(!login.isOn && settings.value.launchAtLoginRegistered, "\(seen) \(atCreation)")
            // The next launch remembers it too.
            let next = LaunchAtLogin(settings: AppSettings(dir: dir), setupComplete: { true },
                                     register: { Issue.record("registered at the next launch") }, unregister: { Issue.record("unregistered") },
                                     readStatus: { .notRegistered })
            await next.registerOnceWhenSetupComplete()
        }
    }
}

// spec: setup R19
@MainActor @Test func theSwitchIsRefusedWhileMacOSWaitsForApprovalAndAFailedChangeIsReported() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var status = SMAppService.Status.requiresApproval, failing = false
    let settings = AppSettings(dir: dir)
    let login = LaunchAtLogin(settings: settings, setupComplete: { true },
                              register: { if failing { throw POSIXError(.EPERM) }; status = .enabled },
                              unregister: { if failing { throw POSIXError(.EPERM) }; status = .notRegistered }, readStatus: { status })
    // Only the user changes the system's record of their choice, in Login Items: neither direction changes anything here.
    // Seeing it already recorded it as the user's decision (R18).
    await login.set(true); await login.set(false)
    #expect(login.requiresApproval && !login.isOn && settings.value.launchAtLoginRegistered && !login.registrationFailed)
    // Approved there, the switch reads it at its next change and works again; a change that fails is reported.
    status = .enabled; failing = true
    await login.set(false); #expect(login.registrationFailed && login.isOn && settings.value.launchAtLoginRegistered)
    failing = false
    await login.set(false); #expect(!login.registrationFailed && !login.isOn)
}

// spec: setup R19: the switch's status line names each state macOS has in plain words, `.notFound` apart from Off
@MainActor @Test func theStatusLineNamesEachStateMacOSHasInPlainWords() {
    let texts = [SMAppService.Status.enabled, .notRegistered, .requiresApproval, .notFound].map(loginStatusText)
    #expect(texts == [S.settingsLaunchAtLoginEnabled(), S.settingsLaunchAtLoginOff(), S.settingsLaunchAtLoginApproval(),
                      S.settingsLaunchAtLoginNotFound()])
    #expect(Set(texts).count == 4)
}

/// Main-actor turns until `done` holds, at most about a second; a check that nothing happens waits the whole time.
@MainActor private func turns(until done: () -> Bool = { false }) async {
    for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
}

// spec: setup R18
@MainActor @Test(.timeLimit(.minutes(1))) func launchAtLoginFollowsSetupAtLaunchAndWhenItsLastStepEnds() async throws {
    let base = ["os-version", "disk-space", "mic-test", "system-audio-test"]
    let config = SetupConfig(maxParallel: 2, minFreeDiskBytes: 0, minVersions: .init(macos: "26.0.0"))
    // Complete at launch: registered at once.
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    try saveSetupState(dir, base.map { ($0, StepState.done) })
    var registered = 0, status = SMAppService.Status.notRegistered
    let setup = try SetupController(dir: dir, config: config)
    let login = LaunchAtLogin(settings: AppSettings(dir: dir), setupComplete: { setup.isComplete },
                              register: { registered += 1; status = .enabled }, unregister: { status = .notRegistered }, readStatus: { status })
    let follow = login.followSetup(); defer { follow.cancel() }
    await turns { registered == 1 }
    #expect(registered == 1 && login.isOn)

    // Not complete at launch: nothing until its last step ends, then once; reading the status again registers nothing,
    // and a user who turned it off stays off when setup completes again.
    let laterDir = try tempDir(); defer { try? FileManager.default.removeItem(at: laterDir.root) }
    try saveSetupState(laterDir, base.dropLast().map { ($0, StepState.done) })
    var count = 0, state = SMAppService.Status.notRegistered
    let later = try SetupController(dir: laterDir, config: config); later.start()
    let laterLogin = LaunchAtLogin(settings: AppSettings(dir: laterDir), setupComplete: { later.isComplete },
                                   register: { count += 1; state = .enabled }, unregister: { state = .notRegistered }, readStatus: { state })
    let laterFollow = laterLogin.followSetup(); defer { laterFollow.cancel() }
    await turns()
    #expect(count == 0 && !later.isComplete)
    later.permissionChanged(.system, state: .available)
    await turns { count == 1 }
    #expect(count == 1 && laterLogin.isOn)
    laterLogin.refresh(); await laterLogin.set(false)
    later.permissionChanged(.system, state: .denied); #expect(!later.isComplete)
    later.permissionChanged(.system, state: .available); #expect(later.isComplete)
    await turns()
    #expect(count == 1 && !laterLogin.isOn)
}

/// The switches a view shows, found in its views.
@MainActor private func switches(in view: NSView) -> [NSSwitch] { (view as? NSSwitch).map { [$0] } ?? view.subviews.flatMap(switches) }

// spec: setup R19: the switch as Settings shows it is disabled while macOS waits for approval, in a window of the test
// process shown briefly with no input. In a test process SwiftUI gives its texts no accessibility elements, so the card,
// the sentence and the VoiceOver labels are the UI check's.
@MainActor @Test(.timeLimit(.minutes(1))) func theSwitchIsDisabledWhileMacOSWaitsForApproval() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var status = SMAppService.Status.requiresApproval
    let login = LaunchAtLogin(settings: AppSettings(dir: dir), setupComplete: { true }, register: { status = .enabled },
                              unregister: { Issue.record("unregistered") }, readStatus: { status })
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Form { LaunchAtLoginSection(login: login, work: SettingsWork()) }.formStyle(.grouped))
    window.orderFrontRegardless(); defer { window.close() }
    /// Pumps the main queue until the one switch shows `enabled`, or 20 s pass.
    func shown(enabled: Bool) async -> NSSwitch? {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
            window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            if let only = switches(in: window.contentView!).first, only.isEnabled == enabled { return only }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return switches(in: window.contentView!).first
    }
    let waiting = await shown(enabled: false)
    #expect(waiting?.isEnabled == false && waiting?.state == .off)
    // Approved in Login Items, the switch works again.
    status = .notRegistered; login.refresh()
    #expect(await shown(enabled: true)?.isEnabled == true)
}
