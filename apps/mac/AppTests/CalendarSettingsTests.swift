// Settings › Calendar (docs/specs/calendar.md R9, the Mac's line), shown in a window of the test process and driven through its
// own buttons' accessibility presses: one sentence and at most one button in each state, Show my meetings asking at once, and
// Open System Settings going through the link seam, which a check launch holds. The stand-in calendar answers; no input is sent.
import AppKit
import DeliaCore
import Foundation
import SwiftUI
import Testing

/// Settings › Calendar alone in a grouped form, off screen, once its heading shows.
@MainActor private func calendarSettings(_ runtime: AppRuntime) async throws -> NSWindow {
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Form { CalendarSection(runtime: runtime) }.formStyle(.grouped).frame(width: 480))
    window.setFrameOrigin(NSPoint(x: -4000, y: 0)); window.orderFrontRegardless() // off screen; no input
    NSApp.finishLaunching(); askOwnAccessibility()
    try await waitUntil { UIRunCheckRules.shows(accessibilityNodes(window), S.calendarHeading()) }
    return window
}
/// The section's texts but its heading, and its buttons' labels.
@MainActor private func shown(_ window: NSWindow) -> (texts: [String], buttons: [String]) {
    let all = accessibilityNodes(window)
    let texts = all.filter { $0.role == "AXStaticText" }.map { $0.label.isEmpty ? $0.value : $0.label }.filter { !$0.isEmpty && $0 != S.calendarHeading() }
    return (texts, all.filter { $0.role == "AXButton" && !$0.label.isEmpty }.map(\.label))
}

@MainActor @Suite(.serialized) struct CalendarSettingsTests {
    // spec: calendar R9: allowed, not asked, refused and restricted each say one sentence; refused has the one way out, Open System
    // Settings, which restricted, set by this Mac's settings, has not
    @Test(.timeLimit(.minutes(1))) func eachStateHasOneSentenceAndAtMostOneButton() async throws {
        for (permission, sentence, button) in [(CalendarPermission.allowed, S.calendarAllowedMac(), nil), (.notAsked, S.calendarNotAskedMac(), S.calendarShowMac()),
                                               (.refused, S.calendarRefusedMac(), S.captureOpenSettings()), (.restricted, S.calendarRestrictedMac(), nil)] {
            let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
            let runtime = try AppRuntime(dir: dir, reconcileModels: false)
            runtime.calendarSource.set(permission: permission)
            runtime.calendar.start()
            let window = try await calendarSettings(runtime); defer { window.close() }
            try await waitUntil { shown(window).texts == [sentence] }
            #expect(shown(window).buttons == (button.map { [$0] } ?? []), "\(permission)")
            #expect(UIRunCheckRules.problems(sentence, try plainWords()).isEmpty, "\(permission)")
        }
    }

    // spec: calendar R9: Show my meetings asks macOS at once, and the meetings are read
    @Test(.timeLimit(.minutes(1))) func showMyMeetingsAsksAtOnce() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false)
        runtime.calendar.start()
        let window = try await calendarSettings(runtime); defer { window.close() }
        #expect(pressAccessibilityElement(window, label: S.calendarShowMac()))
        try await waitUntil { runtime.calendarSource.asks == 1 && shown(window).texts == [S.calendarAllowedMac()] }
        try await waitUntil { runtime.calendarSource.reads.count == 1 }
        #expect(runtime.calendar.allowed && shown(window).buttons.isEmpty)
    }

    // spec: calendar R9: Open System Settings goes through the link seam, which opens nothing in a check launch
    @Test(.timeLimit(.minutes(1))) func aCheckLaunchOpensNoPane() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
        let runtime = try AppRuntime(dir: dir, reconcileModels: false)
        runtime.calendarSource.set(permission: .refused)
        runtime.calendar.start()
        let window = try await calendarSettings(runtime); defer { window.close() }
        #expect(pressAccessibilityElement(window, label: S.captureOpenSettings()))
        try await waitUntil { !runtime.opened.isEmpty }
        #expect(runtime.opened == [URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")])
        for launch in [["Delia", "-DeliaCheckData", "/tmp/x"], ["Delia", "-DeliaUICheck", "/tmp/u"], ["Delia", "-DeliaRunCheck", "/tmp/r"]] {
            #expect(NoteSummary(store: runtime.recording.store, launch: launch).holdsOutside, "\(launch)")
        }
    }
}

/// The plain-words rule's lists, as the UI check reads them.
private func plainWords() throws -> PlainWords {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try JSONDecoder().decode(PlainWords.self, from: Data(contentsOf: root.appending(path: "shared/config/plain-language.json")))
}
