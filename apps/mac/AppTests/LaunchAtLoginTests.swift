import DeliaStore
import Foundation
import ServiceManagement
import Testing

// Every LaunchAtLogin here gets fakes for register, unregister and readStatus, so no test reaches SMAppService.

// spec: setup R18
@MainActor @Test func launchAtLoginRegistersOnceReconcilesStatusAndNeverAfterRevocation() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var registered = 0, status = SMAppService.Status.notRegistered, complete = false
    let settings = AppSettings(dir: dir)
    let login = LaunchAtLogin(settings: settings, setupComplete: { complete },
                              register: { registered += 1; status = .enabled }, unregister: { status = .notRegistered }, readStatus: { status })
    login.registerOnceWhenSetupComplete(); #expect(registered == 0 && !settings.value.launchAtLoginRegistered)
    complete = true
    login.registerOnceWhenSetupComplete(); #expect(registered == 1 && login.isOn && settings.value.launchAtLoginRegistered)
    status = .requiresApproval; login.registerOnceWhenSetupComplete(); #expect(registered == 1 && login.requiresApproval)
    status = .notRegistered; login.registerOnceWhenSetupComplete(); #expect(registered == 1 && !login.isOn)

    let otherDir = try tempDir(); defer { try? FileManager.default.removeItem(at: otherDir.root) }
    let other = AppSettings(dir: otherDir)
    let second = LaunchAtLogin(settings: other, setupComplete: { true }, register: { Issue.record("registered twice") },
                               unregister: { Issue.record("unregistered") }, readStatus: { .enabled })
    second.registerOnceWhenSetupComplete(); #expect(other.value.launchAtLoginRegistered && second.isOn)

    let thirdDir = try tempDir(); defer { try? FileManager.default.removeItem(at: thirdDir.root) }
    let third = LaunchAtLogin(settings: AppSettings(dir: thirdDir), setupComplete: { true }, register: { throw POSIXError(.EPERM) },
                              unregister: { Issue.record("unregistered") }, readStatus: { .notRegistered })
    third.registerOnceWhenSetupComplete(); #expect(third.registrationFailed)
}

// spec: setup R19
@MainActor @Test func theSwitchIsTheUsersDecisionAndIsSavedBeforeItIsTaken() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var status = SMAppService.Status.notRegistered, registered = 0, failing = false
    let settings = AppSettings(dir: dir)
    let login = LaunchAtLogin(settings: settings, setupComplete: { true },
                              register: { if failing { throw POSIXError(.EPERM) }; registered += 1; status = .enabled },
                              unregister: { status = .notRegistered }, readStatus: { status })
    failing = true; login.registerOnceWhenSetupComplete(); #expect(login.registrationFailed)
    failing = false; login.set(true); #expect(login.isOn && !login.registrationFailed && registered == 1)
    login.set(false); #expect(!login.isOn && settings.value.launchAtLoginRegistered)
    login.registerOnceWhenSetupComplete(); #expect(registered == 1 && !login.isOn)

    // A choice that cannot be saved changes nothing.
    let heldDir = try tempDir(); defer { try? FileManager.default.removeItem(at: heldDir.root) }
    try Data("{\"version\":1,\"launchAtLoginRegistered\":false}\n".utf8).write(to: heldDir.root.appending(path: "settings.json"))
    let file = heldDir.root.appending(path: "settings.json")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
    let held = LaunchAtLogin(settings: AppSettings(dir: heldDir), setupComplete: { true }, register: { Issue.record("registered unsaved") },
                             unregister: { Issue.record("unregistered unsaved") }, readStatus: { .notRegistered })
    held.set(true); #expect(held.registrationFailed && !held.isOn)
    held.registerOnceWhenSetupComplete(); #expect(held.registrationFailed && !held.isOn)
}

// spec: setup R18
@MainActor @Test func anObservedDecisionThatCannotBeSavedIsKeptAndNeverRegistersLater() throws {
    for seen in [SMAppService.Status.enabled, .requiresApproval] {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        var status = seen
        let settings = AppSettings(dir: dir)
        let login = LaunchAtLogin(settings: settings, setupComplete: { true }, register: { Issue.record("registered after the user's decision") },
                                  unregister: { Issue.record("unregistered") }, readStatus: { status })
        // A folder that refuses new files makes the save fail.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.root.path) }
        login.registerOnceWhenSetupComplete(); #expect(login.registrationFailed && !settings.value.launchAtLoginRegistered)
        status = .notRegistered; login.registerOnceWhenSetupComplete(); #expect(login.registrationFailed && !settings.value.launchAtLoginRegistered)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.root.path)
        login.registerOnceWhenSetupComplete(); #expect(!login.registrationFailed && settings.value.launchAtLoginRegistered)
    }
}

// spec: setup R19
@MainActor @Test func theSwitchIsRefusedWhileMacOSWaitsForApprovalAndAFailedChangeIsReported() throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    var status = SMAppService.Status.requiresApproval, failing = false
    let settings = AppSettings(dir: dir)
    let login = LaunchAtLogin(settings: settings, setupComplete: { true },
                              register: { if failing { throw POSIXError(.EPERM) }; status = .enabled },
                              unregister: { if failing { throw POSIXError(.EPERM) }; status = .notRegistered }, readStatus: { status })
    // Only the user changes the system's record of their choice, in Login Items: neither direction changes anything here.
    login.set(true); login.set(false)
    #expect(login.requiresApproval && !login.isOn && !settings.value.launchAtLoginRegistered && !login.registrationFailed)
    // Approved there, the switch reads it at its next change and works again; a change that fails is reported.
    status = .enabled; failing = true
    login.set(false); #expect(login.registrationFailed && login.isOn && settings.value.launchAtLoginRegistered)
    failing = false
    login.set(false); #expect(!login.registrationFailed && !login.isOn)
}
