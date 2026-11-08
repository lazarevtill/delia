import DeliaStore
import Foundation
import ServiceManagement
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
    failing = false; try await login.set(true); #expect(login.isOn && !login.registrationFailed && registered == 1)
    try await login.set(false); #expect(!login.isOn && settings.value.launchAtLoginRegistered)
    await login.registerOnceWhenSetupComplete(); #expect(registered == 1 && !login.isOn)

    // A choice that cannot be saved changes nothing.
    let heldDir = try tempDir(); defer { try? FileManager.default.removeItem(at: heldDir.root) }
    try Data("{\"version\":1,\"launchAtLoginRegistered\":false}\n".utf8).write(to: heldDir.root.appending(path: "settings.json"))
    let file = heldDir.root.appending(path: "settings.json")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
    let held = LaunchAtLogin(settings: AppSettings(dir: heldDir), setupComplete: { true }, register: { Issue.record("registered unsaved") },
                             unregister: { Issue.record("unregistered unsaved") }, readStatus: { .notRegistered })
    await #expect(throws: CocoaError.self) { try await held.set(true) }
    await held.registerOnceWhenSetupComplete(); #expect(held.registrationFailed && !held.isOn)
}

// spec: setup R18
@MainActor @Test func anObservedDecisionThatCannotBeSavedIsKeptAndNeverRegistersLater() async throws {
    for seen in [SMAppService.Status.enabled, .requiresApproval] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        var status = seen
        let settings = AppSettings(dir: dir)
        let login = LaunchAtLogin(settings: settings, setupComplete: { true }, register: { Issue.record("registered after the user's decision") },
                                  unregister: { Issue.record("unregistered") }, readStatus: { status })
        // A folder that refuses new files makes the save fail.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.root.path) }
        await login.registerOnceWhenSetupComplete(); #expect(login.registrationFailed && !settings.value.launchAtLoginRegistered)
        status = .notRegistered; await login.registerOnceWhenSetupComplete(); #expect(login.registrationFailed && !settings.value.launchAtLoginRegistered)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.root.path)
        await login.registerOnceWhenSetupComplete(); #expect(!login.registrationFailed && settings.value.launchAtLoginRegistered)
    }
}
