@testable import DeliaAudio
import AppKit
import CoreAudio
import DeliaAudioRT
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import SwiftUI
import Testing

// The screens for a person to look at, opt-in: `DELIA_SCREENS=<folder>` renders the real views in windows of the test
// process, placed off screen, at 1156×700 in light and dark, as PNGs (docs/platforms/mac.md, The screens). No input is
// sent; without the variable nothing renders.

/// The window server's image of the test's own window, frame and toolbar included; the views' own drawing when it has
/// none. shortcut: CGWindowListCreateImage is obsolete in the SDK and looked up at run time, as it still captures this
/// process's own windows with no permission; ScreenCaptureKit once it can do that without Screen Recording access. While
/// the screen is locked the window server's image is blank, so the views' own drawing is taken then.
@MainActor private func image(_ window: NSWindow) throws -> Data {
    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    if !locked, let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage"),
       let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue(),
       let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) { return png }
    return try windowImage(window)
}

@MainActor private func scrolls(_ view: NSView) -> [NSScrollView] {
    ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls)
}

@MainActor private func settle(_ turns: Int = 40) async throws {
    for _ in 0..<turns {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try await Task.sleep(for: .milliseconds(15))
    }
}

/// The main window as the app makes it, or with `settings` a small window sized to Settings' content. `before` runs before
/// each window opens; `act` runs once it is drawn and returns the windows it opened, a sheet or a popover, which are
/// drawn too, as `<name>-<scheme>-<n>.png`.
@MainActor private func shoot(_ view: some View, _ name: String, to folder: URL, settings: Bool = false, before: () -> Void = {},
                              act: (NSWindow) async throws -> [NSWindow] = { _ in [] }) async throws {
    for (scheme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        // The appearance before the window is built, as a person's windows are: a window switched after it is built drew
        // the toolbar search field's words in the appearance before, which left them unseen in light.
        before(); NSApp.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view)
        let window = settings ? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.titled, .closable],
                                         backing: .buffered, defer: false) : makeMainWindow(host)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: appearance); window.title = S.appName()
        window.contentView = host
        if settings { window.setContentSize(NSSize(width: 480, height: max(200, host.fittingSize.height) + 24)) }
        window.setFrameOrigin(NSPoint(x: -4000, y: 0))
        window.orderFrontRegardless() // a window of the test process, off screen; no input
        try await settle()
        // Settings scrolls in a window that fits the screen; for a person to look at, it is drawn whole.
        let whole = scrolls(host).compactMap { $0.documentView?.frame.height }.max() ?? 0
        if settings { window.setContentSize(NSSize(width: 480, height: max(200, host.fittingSize.height, whole) + 24)); try await settle(10) }
        let language = Locale.preferredLanguages.first.map { $0.hasPrefix("en") ? "" : "-" + $0.prefix(2) } ?? ""
        let opened = try await act(window)
        try await settle(10) // what `act` changed is drawn
        try image(window).write(to: folder.appending(path: "\(name)-\(scheme)\(language).png"))
        for (index, other) in opened.enumerated() {
            try image(other).write(to: folder.appending(path: "\(name)-\(scheme)\(language)-\(index + 1).png"))
        }
        window.close(); NSApp.appearance = nil
    }
}

private func handle(_ source: CaptureSource) throws -> HALDevice {
    let f = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
        mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
    return HALDevice(testSource: source, format: f, ring: try PacketRing(slots: 64, frames: 16, format: f, number: 1))
}

/// A runtime over its own folder: Get started clicked, setup as saved, and a few notes over two days, or none when `empty`.
@MainActor private func runtime(_ root: URL, _ name: String, welcomed: Bool = true, setup: [(String, StepState)]? = nil,
                                 textModel: FakeTextModel = FakeTextModel(), empty: Bool = false) async throws -> AppRuntime {
    let dir = try DataDir.at(root.appending(path: name))
    let all = ["os-version", "disk-space", "mic-test", "system-audio-test", "model-parakeet", "load-parakeet", "model-diarizer", "load-diarizer"]
    try saveSetupState(dir, setup ?? all.map { ($0, .done) })
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, textModel: textModel) // no model is checked or fetched
    runtime.player.start = { _ in } // nothing is heard
    if welcomed { runtime.appSettings.keep { $0.welcomed = true } }
    let store = runtime.recording.store
    let me = NoteSpeaker(id: "me", name: S.notesSpeakerMe(), color: 0, isMe: true), anna = NoteSpeaker(id: "p2", name: "Anna", color: 1, isMe: false)
    let lines = [("me", "Morning, Anna. Shall we start with the launch plan?"), ("p2", "Yes. The beta goes out on Thursday to the first forty people."),
                 ("me", "Good. Who is writing the welcome email?"), ("p2", "I am, and I'll send you a draft tomorrow."),
                 ("me", "Great. Then the only open question is the pricing page."), ("p2", "Let's keep it simple: one plan for now.")]
    let notes: [(String, String, NoteStatus)] = [("Weekly planning with Anna", "2026-11-08 09:30", .ready), ("Design review", "2026-11-08 11:00", .ready),
        ("Call with the bakery", "2026-11-07 16:15", .ready), ("Interview: product designer", "2026-11-07 10:00", .ready),
        ("1:1 with Sam", "2026-11-06 14:00", .ready), ("Kickoff", "2026-11-06 09:00", .ready)]
    for (index, (title, local, status)) in notes.enumerated() where !empty {
        var note = try await store.create(startMs: Int64(10_000 - index * 1000), title: title, startLocal: local, status: status)
        note.header.recorded = [.microphone, .system]; note.header.endMs = note.header.startMs + 1_860_000
        note.body.speakers = [me, anna]
        note.body.lines = lines.enumerated().map { i, line in
            NoteLine(id: "l\(i)", speaker: line.0, startMs: Int64(i * 7000), endMs: Int64(i * 7000 + 6000), text: line.1)
        }
        if index == 0 { note.body.myNotes = "Beta on Thursday, forty people\nAnna drafts the welcome email\nPricing: one plan for now" }
        try await store.save(note)
        // The first call keeps its recording, so its page has the player; the others' audio is no longer kept.
        if index == 0 {
            for source in CaptureSource.allCases { try writeWav(Array(repeating: 0, count: 45 * sampleRate), to: store.folder(note.header.id).appending(path: source.file)) }
        }
    }
    await runtime.library.reload()
    try await settle(5)
    return runtime
}

/// Home's meetings over the stand-in calendar, by the real clock (calendar R11): three meetings, one under way with a link and
/// two people, one later and one whose long title wraps; none left; the calendar refused, which shows none; and the first
/// meeting's brief before Send and with its answer, and a meeting's with no earlier calls (ask R5). With
/// `DELIA_SCREENS_LANG=ru` in Russian. Each in light and dark.
@MainActor @Test(.timeLimit(.minutes(3))) func renderTheCalendarForAPersonToLookAt() async throws {
    guard let out = ProcessInfo.processInfo.environment["DELIA_SCREENS"] else { return }
    if let language = ProcessInfo.processInfo.environment["DELIA_SCREENS_LANG"] {
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
    }
    let folder = URL(filePath: out), root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let ru = Locale.preferredLanguages.first?.hasPrefix("ru") == true
    let now = nowMs(), end = localDayEnd(now), step = max(calendarMinute, (end - now) / 4)
    let meetings = [
        calendarMeeting("sync", ru ? "Еженедельная встреча" : "Weekly sync", start: now - 10 * calendarMinute, end: now + 20 * calendarMinute, link: true,
                        people: ["Anna Petrova", "Sam Lee"]),
        calendarMeeting("design", ru ? "Обзор дизайна" : "Design review", start: now + step, end: now + step + 30 * calendarMinute),
        calendarMeeting("long", ru ? "Квартальное планирование с командами Лиссабона, Мадрида и Барселоны: весенний запуск и страница цен"
                                   : "Quarterly planning with the Lisbon, Madrid and Barcelona teams on the spring launch and the pricing page",
                        start: now + step + 15 * calendarMinute, end: now + step + 75 * calendarMinute, link: true, people: ["Anna Petrova"]),
    ] // the last two overlap, so each shows its Overlaps line, the long title's cut with an ellipsis (calendar R11)
    let three = try await runtime(root, "meetings")
    try await allowCalendar(three, meetings)
    try await shoot(MainWindow(runtime: three, library: three.library), "14-home-meetings", to: folder)
    let none = try await runtime(root, "meetings-none")
    try await allowCalendar(none, [])
    try await shoot(MainWindow(runtime: none, library: none.library), "15-home-meetings-none", to: folder)
    let refused = try await runtime(root, "meetings-refused")
    refused.calendarSource.set(permission: .refused); refused.calendarSource.set(events: meetings)
    refused.calendar.start()
    try await shoot(MainWindow(runtime: refused, library: refused.library), "16-home-calendar-refused", to: folder)
    // The brief (ask R5), opened through each Brief's own press: the first meeting's row before Send, with the stand-in model's
    // answer, and a meeting with no earlier calls.
    let answer = ru ? "В прошлый раз решили запустить бету в **четверг** (Weekly planning with Anna, 0:07).\n\n- Открыт вопрос со страницей цен"
                    : "Last time you agreed to launch the beta on **Thursday** (Weekly planning with Anna, 0:07).\n\n- The pricing page is still open"
    let briefing = try await runtime(root, "brief", textModel: FakeTextModel(reply: { _, _ in .success(answer) }))
    try await allowCalendar(briefing, meetings)
    let first = try #require(briefing.library.callIDs.first)
    #expect(await briefing.people.add(first, "Anna Petrova").value)
    briefing.ui.windowOpen = true // the plan is read only while the window is open
    NSApp.finishLaunching(); askOwnAccessibility() // the test process's app answers its own accessibility client only once launched
    let titles = meetings.compactMap(\.title)
    func scope(_ title: String) throws -> AskScope { .brief(try #require(briefing.calendar.events.first { $0.title == title }).id) }
    func open(_ w: NSWindow, _ title: String) async throws {
        try #require(pressAccessibilityElement(w, label: S.briefLabel(title)))
        let id = try scope(title)
        try await waitUntil { briefing.ask.plans[id] != nil }
        try await settle(4) // Send acts on the plan the row was drawn with, so the line read is drawn first
    }
    let home = { MainWindow(runtime: briefing, library: briefing.library) }
    try await shoot(home(), "17-home-brief", to: folder, act: { w in try await open(w, titles[0]); return [] })
    try await shoot(home(), "18-home-brief-answer", to: folder, act: { w in
        try await open(w, titles[0])
        try #require(pressAccessibilityElement(w, label: S.briefSend()))
        let id = try scope(titles[0])
        try await waitUntil { briefing.ask.answers[id]?.text == answer }
        return []
    })
    try await shoot(home(), "19-home-brief-none", to: folder, act: { w in try await open(w, titles[1]); return [] })

    // The selected day in a full month (calendar R16). A saved call, a meeting, then rows beyond the preview.
    let month = try await runtime(root, "month", empty: true)
    let noon = Int64(Calendar.current.startOfDay(for: .now).timeIntervalSince1970) * 1000 + 720 * calendarMinute
    let store = month.recording.store
    var call = try await store.create(startMs: noon, title: ru ? "План" : "Planning", startLocal: localDay(.now), status: .ready)
    let until = noon + 15 * calendarMinute
    let length = callLength(startMs: noon, endMs: until)
    call.header.endMs = until
    call.header.recorded = [.microphone]
    month.library.noteChanged(try await store.save(call))
    let busy = (titles + ["Anna"]).enumerated().map { i, title in
        let start = noon + Int64(i + 1) * 20 * calendarMinute
        return calendarMeeting("month-\(i)", title, start: start, end: start + 15 * calendarMinute)
    }
    try await allowCalendar(month, busy)
    month.ui.meetingsMonth = true
    month.library.selection = .page(.meetings)
    month.calendar.windowOnScreen = true
    for (width, name) in [(760, "narrow"), (1156, "normal"), (1680, "wide")] {
        try await shoot(MainWindow(runtime: month, library: month.library), "19m-month-" + name, to: folder, act: { window in
            window.setContentSize(NSSize(width: width, height: 1080))
            try await waitUntil {
                let rows = accessibilityNodes(window).filter { $0.identifier == "external.meeting-row" }
                return rows.count == busy.count + 1 && rows.contains { $0.label.hasSuffix(length) }
            }
            return []
        })
    }
}

@MainActor @Test(.timeLimit(.minutes(3))) func renderTheScreensForAPersonToLookAt() async throws {
    guard let out = ProcessInfo.processInfo.environment["DELIA_SCREENS"] else { return }
    // `DELIA_SCREENS_LANG=ru` renders the Russian strings.
    // In the test process's own argument domain, which is never saved, so no later run inherits the language.
    if let language = ProcessInfo.processInfo.environment["DELIA_SCREENS_LANG"] {
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
    }
    let folder = URL(filePath: out), root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    func window(_ runtime: AppRuntime) -> MainWindow { MainWindow(runtime: runtime, library: runtime.library) }

    let fresh = try await runtime(root, "welcome", welcomed: false, setup: [])
    try await shoot(window(fresh), "01-welcome", to: folder)
    fresh.ui.welcomeStep = .microphone
    try await shoot(window(fresh), "02-welcome-asking", to: folder)

    let ru = Locale.preferredLanguages.first?.hasPrefix("ru") == true
    let rest = try await runtime(root, "rest")
    try await shoot(window(rest), "03-home", to: folder)

    let ready = try await runtime(root, "ready", setup: [("os-version", .done), ("disk-space", .done)])
    ready.setup.modelStart = { _ in true } // the two checks are saved done and the model steps wait: no step runs or downloads
    ready.setup.start() // the two checks, as they end
    ready.setup.modelAvailability("parakeet-ultra-coreml", state: .downloading)
    ready.setup.modelProgress("parakeet-ultra-coreml", done: 42, total: 100)
    try await shoot(window(ready), "04-home-getting-ready", to: folder)

    let problem = try await runtime(root, "problem")
    problem.permissions.authorizationStatus = { .denied }
    problem.permissions.probe = { _, _, _ in PermissionProbeResult(state: .denied, received: false, peak: 0) } // the host opens no audio
    await problem.permissions.ask(.microphone)
    try await shoot(window(problem), "05-home-microphone-off", to: folder)
    let stalled = try await runtime(root, "stalled")
    stalled.permissions.authorizationStatus = { .authorized }
    stalled.permissions.probe = { _, _, _ in
        var result = PermissionProbeResult(state: .unavailable, received: false, peak: 0); result.soundSystemStopped = true; return result
    }
    await stalled.permissions.ask(.microphone)
    try await shoot(window(stalled), "05b-home-sound-system", to: folder)
    let download = try await runtime(root, "download", setup: [("os-version", .done), ("disk-space", .done)])
    download.setup.modelStart = { _ in true }
    download.setup.start()
    download.setup.modelEvent(.failed("model-parakeet", S.setupFailModelDownload()))
    try await shoot(window(download), "06-home-download-failed", to: folder)

    let recording = try await runtime(root, "recording")
    let controller = recording.recording
    controller.allowed = { [.microphone, .system] }
    controller.configure = { session in await session.useOpening { source, _, _, _ in try handle(source) } }
    controller.record()
    for _ in 0..<200 where controller.state != .recording { try await Task.sleep(for: .milliseconds(10)) }
    try #require(controller.state == .recording)
    try await settle(20)
    try await shoot(window(recording), "07-home-recording", to: folder)
    controller.pause()
    try await settle(10)
    try await shoot(window(recording), "08-home-paused", to: folder)
    controller.stop()
    for _ in 0..<200 where controller.state != .idle { try await Task.sleep(for: .milliseconds(10)) }
    try await settle(10)
    try await shoot(window(recording), "09-home-after-stop", to: folder)

    rest.library.selection = .page(.notes)
    try await shoot(window(rest), "10-notes", to: folder)
    // The list's day headers by the real clock (note R7, R21): Today, Yesterday and a weekday above the older calls' dates.
    let days = try await runtime(root, "days")
    let local = DateFormatter(); local.locale = Locale(identifier: "en_US_POSIX"); local.dateFormat = "yyyy-MM-dd HH:mm"
    for (ago, title) in [(0, "Standup"), (1, "Budget review"), (3, "Customer call")] {
        let at = Calendar.current.date(byAdding: .day, value: -ago, to: .now) ?? .now
        var note = try await days.recording.store.create(startMs: Int64(at.timeIntervalSince1970 * 1000), title: title,
                                                         startLocal: local.string(from: at), status: .ready)
        note.header.recorded = [.microphone, .system]; note.header.endMs = note.header.startMs + 1_800_000
        try await days.recording.store.save(note)
    }
    await days.library.reload()
    days.library.selection = .page(.notes)
    try await shoot(window(days), "10e-notes-day-headers", to: folder)
    // Three notes chosen, with the bar at the list's foot (note R7), then moved to the Trash under one notice (note R17).
    #expect(await days.collections.change(.add(name: ru ? "Клиенты" : "Clients")).value)
    let chosen = days.library.rows.prefix(3).map(\.id)
    try await shoot(window(days), "10g-notes-chosen", to: folder, before: { days.library.chosen = Set(chosen) })
    try await shoot(window(days), "10h-notes-trashed", to: folder, before: { days.library.undoTrash(); days.library.trash(chosen) })
    days.library.undoTrash()
    // Notes with no note at all (note R7): the mascot, the line, Record and New note.
    let blank = try await runtime(root, "empty", empty: true)
    blank.library.selection = .page(.notes)
    try await shoot(window(blank), "10f-notes-empty", to: folder)
    // Search (search R1, R2): a word found in a transcript and My notes, a day set, and the day filter's popover, opened
    // through its button's own accessibility press.
    rest.search.query = "pricing"; rest.search.from = "2026-11-07"
    await rest.search.run()
    // The toolbar's field holds the words, also in a window built after the search was set.
    try await shoot(window(rest), "10a-notes-search", to: folder, act: { w in
        #expect(w.toolbar?.items.compactMap { ($0 as? NSSearchToolbarItem)?.searchField.stringValue } == ["pricing"])
        return []
    })
    rest.search.query = "zebra"; await rest.search.run()
    try await shoot(window(rest), "10b-notes-search-none", to: folder)
    rest.search.clear(); rest.search.from = "2026-11-07"; await rest.search.run()
    NSApp.finishLaunching() // the test process's app answers its own accessibility client only once launched
    askOwnAccessibility()
    try await shoot(window(rest), "10c-notes-days", to: folder, act: { w in
        #expect(pressAccessibilityElement(w, label: S.notesSearchFilterMac()))
        try await settle(20)
        return NSApp.windows.filter { $0 !== w && $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
    })
    rest.search.clear(); await rest.search.run()
    // An import that could not be read heads the list (import R4, R5).
    let notSound = root.appending(path: "Team sync.mp4")
    try Data("not a video".utf8).write(to: notSound)
    rest.importer.add([notSound])
    for _ in 0..<500 where rest.importer.error == nil { try await Task.sleep(for: .milliseconds(10)) }
    try await shoot(window(rest), "10d-notes-import-failed", to: folder)
}

// Give the note, its editing flows and Settings their own runtime and time budget.
@MainActor @Test(.timeLimit(.minutes(3))) func renderTheScreensOfNotesForAPersonToLookAt() async throws {
    guard let out = ProcessInfo.processInfo.environment["DELIA_SCREENS"] else { return }
    // `DELIA_SCREENS_LANG=ru` renders the Russian strings.
    // In the test process's own argument domain, which is never saved, so no later run inherits the language.
    if let language = ProcessInfo.processInfo.environment["DELIA_SCREENS_LANG"] {
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
    }
    let folder = URL(filePath: out), root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    func window(_ runtime: AppRuntime) -> MainWindow { MainWindow(runtime: runtime, library: runtime.library) }

    // The stand-in model's answers for the note's Summary, in the language rendered; one that refuses says why.
    let refuse = Shared(false), ru = Locale.preferredLanguages.first?.hasPrefix("ru") == true
    let writer = FakeTextModel(reply: { system, _ in
        if refuse.value { return .failure(.unsupportedLanguage) }
        if testFollowUp(system) == "actions" {
            return .success(ru ? "- [ ] Анна пишет приветственное письмо (0:21)\n- [ ] Решить вопрос со страницей цен (0:28)"
                               : "- [ ] Anna drafts the welcome email (0:21)\n- [ ] Settle the pricing page (0:28)")
        }
        if system.contains("speaker label") { return .success(automaticSpeakerName("p2") + ": " + (ru ? "Анна" : "Anna")) }
        if testFollowUp(system) == "email" {
            return .success(ru ? "Тема: Запуск беты в четверг\n\nАнна, спасибо за встречу. Бета уходит в четверг первым сорока людям, а черновик письма ты пришлёшь завтра."
                               : "Subject: Beta launch on Thursday\n\nThanks for the call, Anna. The beta goes out on Thursday to the first forty people, and you'll send the welcome email draft tomorrow.")
        }
        return .success(ru ? "Бета уходит в четверг первым сорока людям. Цены пока остаются простыми: один тариф.\n\n## Решения\n\n- Один тариф на старте (0:35)\n\n## Задачи\n\n- [x] Определить дату беты (0:07)\n- [ ] Анна пишет **приветственное письмо** (0:21)"
                           : "The beta goes out on Thursday to the first forty people. Pricing stays simple, with one plan for now.\n\n## Decisions\n\n- One plan at launch (0:35)\n\n## Action items\n\n- [x] Set the beta date (0:07)\n- [ ] Anna drafts the **welcome email** (0:21)")
    })
    let rest = try await runtime(root, "rest", textModel: writer)
    await rest.library.select(try #require(rest.library.rows.first).id)
    try await settle(10)
    try await shoot(window(rest), "11-note", to: folder)

    // The note's own changes (note R17 to R20), each started through the page's own accessibility actions: the title being
    // edited, Rename speaker's field, a line being edited, and Move to Trash's notice.
    NSApp.finishLaunching() // the test process's app answers its own accessibility client only once launched
    askOwnAccessibility()
    let first = try #require(rest.library.rows.first)
    // The find bar (note R26), as Find… opens it once the page shows, with a word found twice typed: the counter and the marks,
    // the current one apart; the page that goes with the window before starts its find again, empty. Before the shots that
    // edit text, whose popover and fields a closed window keeps, as a field taking the cursor then stopped the run.
    try await shoot(window(rest), "11o-note-find", to: folder, act: { _ in
        rest.ui.find.start(first.id); rest.ui.find.type("plan")
        try await settle(20) // the field takes the cursor a turn after the bar shows
        return []
    })
    rest.ui.find.close()
    try await shoot(window(rest), "11a-note-title", to: folder, before: { rest.library.focusTitle = first.id })
    try await shoot(window(rest), "11b-note-speaker", to: folder, act: { w in
        #expect(performAccessibilityAction(w, label: "0:07", action: S.noteSpeakerRename()))
        try await settle(20)
        return NSApp.windows.filter { $0 !== w && $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
    })
    try await shoot(window(rest), "11c-note-line", to: folder, act: { w in
        #expect(performAccessibilityAction(w, label: "0:14", action: S.noteLineEdit()))
        return []
    })
    // Move to Trash asks nothing: the page shows the next note, and the notice its Undo (note R17).
    try await shoot(window(rest), "11d-note-trash", to: folder, before: { rest.library.undoTrash(); rest.library.trash([first.id]) })
    rest.library.undoTrash()
    // The alert once seven notes could not be moved: the first `trashNamed` by their titles and how many more (note R17).
    let seven = ["Budget", "Sync", "Plan", "Hiring", "Retro", "Launch", "Pricing"]
    try await shoot(window(rest), "11p-note-trash-failed", to: folder, before: {
        rest.library.trashProblem = trashFailedText(seven, othersWent: true, named: rest.library.trashNamed)
    }, act: { w in
        try await settle(20)
        return [w.attachedSheet].compactMap { $0 }
    })
    rest.library.trashProblem = nil
    // Two lines chosen for a clip (playback R4), through the rows' own accessibility actions.
    try await shoot(window(rest), "11f-note-clip", to: folder, act: { w in
        for _ in 0..<100 where rest.player.player == nil { try await Task.sleep(for: .milliseconds(20)) }
        try await settle(20) // the rows take the loaded recording's actions
        #expect(performAccessibilityAction(w, label: "0:07", action: S.playbackSelect()))
        #expect(performAccessibilityAction(w, label: "0:14", action: S.playbackSelect()))
        try await settle(10)
        return []
    })
    rest.player.close()
    // Speaker insights opened over the transcript (insights R2), through the disclosure's own accessibility press.
    try await shoot(window(rest), "11e-note-insights", to: folder, act: { w in
        var toggle: NSObject?
        _ = accessibilityNodes(w, stop: { node, object in
            guard node.role == "AXDisclosureTriangle" else { return false }
            toggle = object; return true
        })
        _ = try #require(toggle).perform(NSSelectorFromString("accessibilityPerformPress"))
        try await settle(20)
        return []
    })
    // Send to webhook's question (webhook R4), with an address the test runtime keeps in memory, never the Keychain.
    #expect(await rest.webhook.save("https://hooks.zapier.com/hooks/catch/1/abc/"))
    try await shoot(window(rest), "11g-note-webhook", to: folder, before: { rest.webhook.asked = first.id }, act: { w in
        try await settle(20)
        return [w.attachedSheet].compactMap { $0 }
    })
    rest.webhook.asked = nil
    // Two lines highlighted, one with a comment (marks R2, R3): their stars, and Highlights under the transcript.
    let shown = try #require(rest.library.selected)
    rest.marks.toggle(shown.header.id, shown.body.lines[1]); rest.marks.toggle(shown.header.id, shown.body.lines[4])
    rest.marks.type(shown.header.id, shown.body.lines[4], Locale.preferredLanguages.first?.hasPrefix("ru") == true ? "Спросить Анну про тариф" : "Ask Anna about one plan")
    rest.marks.save(shown.header.id, shown.body.lines[4], saved: nil)
    await rest.settingsWork.settle()
    try await shoot(window(rest), "11h-note-highlights", to: folder)
    // People (people R3): three on the note shown, then as many as a call holds, with long names, wrapping, then a name refused
    // for its length; the note with none is 11-note. They go again before the shots that follow.
    for name in ["Anna Petrova", "sam@bakery.example", "Lee"] { rest.people.add(shown.header.id, name) }
    await rest.settingsWork.settle()
    try await shoot(window(rest), "11j-note-people", to: folder)
    for n in 4...rest.people.limits.maxAttendees { rest.people.add(shown.header.id, "Person \(n), Head of Customer Partnerships at the Bakery") }
    await rest.settingsWork.settle()
    try await shoot(window(rest), "11k-note-people-many", to: folder)
    rest.people.add(shown.header.id, String(repeating: "n", count: rest.people.limits.maxNameChars + 1))
    await rest.settingsWork.settle()
    try await shoot(window(rest), "11l-note-people-notice", to: folder)
    rest.people.add(shown.header.id, "Lee") // there already: no change, and the notice goes once it is taken
    if case .file(let saved) = rest.recording.store.readMeeting(shown.header.id, limits: rest.people.limits) {
        for name in saved.attendees { rest.people.remove(shown.header.id, name) }
    }
    await rest.settingsWork.settle()
    // Collections (collections R1, R2, R5): two, one with a title rule, and the note shown moved into it: its Collection, Notes
    // filtered to it, and below, Settings' section.
    let russian = Locale.preferredLanguages.first?.hasPrefix("ru") == true
    rest.collections.change(.add(name: russian ? "Продажи" : "Sales")); rest.collections.change(.add(name: russian ? "Планы" : "Planning"))
    rest.collections.change(.rules(id: "collection-2", rules: [CollectionRule(kind: "title", text: "planning")]))
    rest.collections.change(.move(note: shown.header.id, collection: "collection-2"))
    await rest.settingsWork.settle()
    try await shoot(window(rest), "11i-note-collection", to: folder)
    rest.search.collection = "collection-2"; rest.library.selection = .page(.notes)
    try await shoot(window(rest), "10d-notes-collection", to: folder)
    rest.search.collection = nil
    // Summary under My notes (summary R14 to R18, R21 to R23): written by the stand-in model, a task ticked, both follow-ups;
    // then a summary being written, with Cancel; a run waiting for Apple Intelligence turned off; and a call in a language
    // it can't write. Nothing is sent.
    await rest.library.select(shown.header.id)
    let runner = rest.summaries, id = shown.header.id
    func written(_ count: Int) async throws { for _ in 0..<500 where runner.saved[id, default: 0] < count { try await Task.sleep(for: .milliseconds(10)) } }
    runner.write(id, template: "general"); try await written(1)
    runner.followUp(id, "actions"); try await written(2)
    runner.followUp(id, "email"); try await written(3)
    try await shoot(window(rest), "11j-note-summary", to: folder)
    // Suggest speaker names (summary R23): Anna's speaker back to the name Delia gave it, the name the engine suggests beside
    // her first line and the line under the follow-ups; then her name again.
    func nameAnna(_ name: String) async throws {
        let model = rest.transcription.transcript, stamp = try #require(model.stamp(id))
        model.edited(try await rest.recording.store.renameSpeaker(id, speaker: "p2", to: name), stamp: stamp)
    }
    try await nameAnna(automaticSpeakerName("p2"))
    try await shoot(window(rest), "11j2-note-speakers-offered", to: folder)
    runner.followUp(id, "speakers"); try await written(4)
    try await shoot(window(rest), "11j3-note-speakers", to: folder)
    // The follow-ups' row at the note column's narrowest, 440 points as the player's bar needs: its buttons wrap, none cut.
    let speakersNote = try await rest.recording.store.load(id)
    try await shoot(SummaryView(runtime: rest, note: speakersNote, roomy: true, picked: rest.ui.pickedTemplate(id)).frame(width: 440).padding(20),
                    "11j4-note-follow-ups-narrow", to: folder, settings: true)
    try await nameAnna("Anna")
    writer.hold()
    runner.write(id, template: "general")
    try await shoot(window(rest), "11k-note-summary-writing", to: folder)
    runner.cancel(id); writer.release()
    writer.set(.off)
    runner.write(id, template: "general")
    try await shoot(window(rest), "11l-note-summary-off", to: folder)
    runner.cancel(id); writer.set(.ready)
    refuse.value = true
    runner.write(id, template: "general")
    for _ in 0..<500 where runner.problems[id] == nil { try await Task.sleep(for: .milliseconds(10)) }
    try await shoot(window(rest), "11m-note-summary-language", to: folder)
    refuse.value = false
    // An AI server on this Mac that does not answer: its card says to check that it runs, never the internet.
    rest.summaries.send = { _, _, _, _, _ in .failure(.network) }
    await rest.engines.choose("ollama")
    runner.write(id, template: "general")
    for _ in 0..<500 where runner.running[id] != nil || runner.problems[id] == nil { try await Task.sleep(for: .milliseconds(10)) }
    try await shoot(window(rest), "11n-note-summary-local-server", to: folder)
    await rest.engines.choose("apple")

    try await shoot(SettingsPage(runtime: rest), "12-settings", to: folder, settings: true)
    // Vocabulary with two saved rows (vocabulary R1).
    #expect(await rest.vocabulary.save([VocabularyEntry(heard: "konkord", written: "Concord"), VocabularyEntry(heard: "delia app", written: "Delia")]) == nil)
    try await shoot(SettingsPage(runtime: rest), "12b-settings-vocabulary", to: folder, settings: true)
    // Delete collection's question (collections R6), asked through the button's own accessibility press; nothing is deleted.
    try await shoot(SettingsPage(runtime: rest), "12n-settings-collection-delete", to: folder, settings: true, before: { rest.collections.deleteAsked = nil }, act: { w in
        #expect(pressAccessibilityElement(w, label: S.settingsCollectionsDelete()))
        try await settle(20)
        return [w.attachedSheet].compactMap { $0 }
    })
    rest.collections.deleteAsked = nil
    // General alone with macOS keeping Delia's notifications off (recording R44): the switch, its sentence and Open System Settings.
    try #require(rest.ready.notifier as? HeldNotifier).answer = false
    try await shoot(Form { LaunchAtLoginSection(login: rest.login, work: rest.settingsWork, ready: ReadyNotificationRows(runtime: rest)) }
        .formStyle(.grouped).frame(width: 480).fixedSize(horizontal: false, vertical: true), "12o-settings-notifications-off", to: folder, settings: true)
    // Summaries and Templates (summary R12, R13, R19, R20) alone: Apple Intelligence, then turned off, then Claude with a key
    // saved and Test answered, then refused with the service's message folded, and the user's own template with the default.
    func summaries() -> some View {
        Form { SummariesSection(runtime: rest, drafts: SummaryDrafts()); TemplatesSection(runtime: rest) }.formStyle(.grouped).frame(width: 480).fixedSize(horizontal: false, vertical: true)
    }
    try await shoot(summaries(), "12c-settings-summaries", to: folder, settings: true)
    let model = try #require(rest.engines.model as? FakeTextModel)
    model.set(.off)
    try await shoot(summaries(), "12d-settings-summaries-off", to: folder, settings: true)
    model.set(.ready)
    rest.engines.send = { _, _, _, _, _ in .success((200, Data(#"{"content": [{"type": "text", "text": "OK"}], "stop_reason": "end_turn"}"#.utf8))) }
    await rest.engines.choose("anthropic")
    #expect(await rest.engines.saveKey("anthropic", "screens-key", base: rest.engines.chosen.base, model: rest.engines.chosen.model))
    await rest.engines.check("anthropic", base: rest.engines.chosen.base, model: rest.engines.chosen.model).value
    #expect(await rest.templates.change(.add(name: russian ? "Звонок с клиентом" : "Sales call",
                                             instructions: russian ? "Перечисли следующие шаги." : "List the deal's next steps.")).value)
    await rest.templates.chooseDefault("custom-1")
    try await shoot(summaries(), "12e-settings-summaries-claude", to: folder, settings: true)
    rest.engines.send = { _, _, _, _, _ in .success((401, Data(#"{"error": {"message": "invalid x-api-key"}}"#.utf8))) }
    await rest.engines.check("anthropic", base: rest.engines.chosen.base, model: rest.engines.chosen.model).value
    try await shoot(summaries(), "12f-settings-summaries-refused", to: folder, settings: true)
    // ChatGPT with no key saved, its Advanced closed; Ollama, a server of the user's, with Advanced open; and Add template's
    // form, opened through its button's own accessibility press, with the window grown to hold it.
    await rest.engines.choose("openai")
    try await shoot(summaries(), "12g-settings-summaries-chatgpt", to: folder, settings: true)
    await rest.engines.choose("ollama")
    try await shoot(summaries(), "12h-settings-summaries-ollama", to: folder, settings: true)
    await rest.engines.choose("apple")
    // The automatic summary paused (summary R26): a note made ready on a Mac that cannot run Apple Intelligence, said under
    // the switch, which stays on.
    model.set(.unsupportedMac)
    rest.auto.begin()
    madeReady(rest.auto, try await autoNote(rest))
    #expect(rest.auto.paused != nil)
    try await shoot(summaries(), "12j-settings-summaries-paused", to: folder, settings: true)
    rest.auto.stop(); rest.engines.pauseMoved(); model.set(.ready)
    try await shoot(summaries(), "12i-settings-templates-form", to: folder, settings: true, act: { w in
        #expect(pressAccessibilityElement(w, label: S.summaryTemplatesAdd()))
        try await settle(10)
        let whole = w.contentView.map(scrolls)?.compactMap { $0.documentView?.frame.height }.max() ?? 0
        w.setContentSize(NSSize(width: 480, height: whole + 24))
        return []
    })
    rest.setup.modelStart = { _ in true }
    rest.setup.start()
    rest.setup.modelAvailability("parakeet-ultra-coreml", state: .failed("model-load-or-download")) // a set lost after it was ready
    try await shoot(SettingsPage(runtime: rest), "13-settings-troubleshooting", to: folder, settings: true)
}

// Ask anything for a person to look at (ask R3, R6), opt-in with `DELIA_SCREENS` as above, on its own runtime and the stand-in
// model, so nothing is sent: Home with the plan for Apple Intelligence, a server's plan with a call left out, an answer with its
// calls, a question asked blank, Apple Intelligence turned off; then a note's Ask about this call, open, with an answer. Each
// question is typed and asked through the field's own editor and Ask's own press, in the window drawn, which is made as tall
// as Home's content so Ask shows under the newest notes.
@MainActor @Test(.timeLimit(.minutes(3))) func renderTheScreensOfAskForAPersonToLookAt() async throws {
    guard let out = ProcessInfo.processInfo.environment["DELIA_SCREENS"] else { return }
    if let language = ProcessInfo.processInfo.environment["DELIA_SCREENS_LANG"] {
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
    }
    let folder = URL(filePath: out), root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    NSApp.finishLaunching() // the test process's app answers its own accessibility client only once launched
    askOwnAccessibility()
    let ru = Locale.preferredLanguages.first?.hasPrefix("ru") == true
    let answer = ru ? "Бета уходит в **четверг** первым сорока людям (Weekly planning with Anna, 0:07).\n\n- Анна пишет приветственное письмо (0:21)"
                    : "The beta goes out on **Thursday** to the first forty people (Weekly planning with Anna, 0:07).\n\n- Anna drafts the welcome email (0:21)"
    // A question across calls asks for its sources (ask R8), and its answer marks them.
    let cited = ru ? "Бета уходит в **четверг** первым сорока людям (0:07) [1].\n\n- Анна пишет приветственное письмо (0:21) [1]"
                   : "The beta goes out on **Thursday** to the first forty people (0:07) [1].\n\n- Anna drafts the welcome email (0:21) [1]"
    let sourcesSystem = Shared("")
    let model = FakeTextModel(reply: { system, _ in .success(system == sourcesSystem.value ? cited : answer) })
    let rest = try await runtime(root, "ask", textModel: model), ask = rest.ask, store = rest.recording.store
    sourcesSystem.value = ask.config.sourcesSystem
    rest.ui.windowOpen = true // the plan is read only while the window is open
    func window() -> MainWindow { MainWindow(runtime: rest, library: rest.library) }
    func tall(_ w: NSWindow) {
        let whole = w.contentView.map(scrolls)?.compactMap { $0.documentView?.frame.height }.max() ?? 0
        w.setContentSize(NSSize(width: w.contentLayoutRect.width, height: max(700, whole + 60))) // drawn by `shoot` after `act`
    }
    /// The plan the page shows for `question` as typed, going to `target`, held by `blocked` or none; the window's own plan,
    /// as the one before goes with its window.
    func planned(_ scope: AskScope, _ question: String, _ target: AskTarget, blocked: AskBlock? = nil) async throws {
        let line = ask.config.labels.question + ": " + (question.isEmpty ? "?" : question)
        try await waitUntil {
            guard let plan = ask.plans[scope] else { return false }
            return plan.target == target && plan.blocked == blocked && (blocked != nil || plan.user.hasPrefix(line))
        }
        try await settle(4) // Ask acts on the plan the page was drawn with, so the line read is drawn first
    }
    /// `question` typed into the field labelled `placeholder` through its own editor, Ask pressed once the line for it is read,
    /// and the stand-in model's answer shown.
    func asked(_ w: NSWindow, _ scope: AskScope, _ placeholder: String, _ question: String) async throws {
        try #require(typeIntoField(w, label: placeholder, question))
        try await planned(scope, question, .onThisMac)
        try #require(pressAccessibilityElement(w, label: S.askButton()))
        try await waitUntil { ask.answers[scope]?.text == (scope == .calls ? cited : answer) }
        w.makeFirstResponder(nil)
    }
    let question = ru ? "Когда выходит бета?" : "When does the beta go out?"
    try await shoot(window(), "14a-home-ask", to: folder, act: { w in try await planned(.calls, "", .onThisMac); tall(w); return [] })
    try await shoot(window(), "14c-home-ask-answer", to: folder, act: { w in
        try await asked(w, .calls, S.askPlaceholder(), question); tall(w); return []
    })
    try await shoot(window(), "14d-home-ask-blank", to: folder, act: { w in
        try await planned(.calls, "", .onThisMac)
        try #require(pressAccessibilityElement(w, label: S.askButton()))
        try await waitUntil { ask.problems[.calls] == .blank }
        tall(w); return []
    })
    ask.problems = [:] // the blank question's card goes with the next question; the next shot shows none
    model.set(.off)
    try await shoot(window(), "14e-home-ask-apple-off", to: folder, act: { w in
        try await planned(.calls, "", .onThisMac, blocked: .model(.off)); tall(w); return []
    })
    model.set(.ready)
    // A server of the user's on another computer, which takes 21,600 characters: a call whose summary is longer stays out.
    let oldest = try #require(rest.library.callIDs.last), read = try await store.load(oldest)
    _ = try await store.saveAnswer(oldest, slot: .summary, answer: SummaryAnswer(text: String(repeating: "A long summary. ", count: 1500), template: "general",
                                   preset: "apple", model: "", createdMs: 1), readWith: read, people: [], agenda: nil, limits: rest.people.limits,
                                   edits: rest.saver.gate.count(oldest), gate: rest.saver.gate)
    #expect(await rest.engines.save("custom", base: "https://ai.example.com/v1", model: "llama3"))
    #expect(await rest.engines.choose("custom"))
    try await shoot(window(), "14b-home-ask-server", to: folder, act: { w in
        try await planned(.calls, "", .named("ai.example.com"))
        #expect(ask.plans[.calls]?.left == 1)
        tall(w); return []
    })
    #expect(await rest.engines.choose("apple"))
    // Ask about this call on the newest call's page, open, with an answer whose times show their line.
    let id = try #require(rest.library.callIDs.first)
    await rest.library.select(id)
    rest.library.askOpen = id
    try await shoot(window(), "15-note-ask", to: folder, act: { w in
        try await asked(w, .call(id), S.askCallPlaceholder(), ru ? "Кто пишет письмо?" : "Who writes the email?"); return []
    })
}

// Settings › AI apps for a person to look at (mcp R1), opt-in with `DELIA_SCREENS` as above, on its own runtime and on the
// held steps, so nothing runs, opens or is copied: as it starts, the switch on with the five named apps and Other apps; with Claude Code and Cursor found
// first, Connect's line on each and Claude's draft and manual entry; Codex not found, with Choose…; retry after an add
// fails; a missing helper; and a Delia opened from a disk image.
@MainActor @Test(.timeLimit(.minutes(3))) func renderTheScreensOfAiAppsForAPersonToLookAt() async throws {
    guard let out = ProcessInfo.processInfo.environment["DELIA_SCREENS"] else { return }
    if let language = ProcessInfo.processInfo.environment["DELIA_SCREENS_LANG"] {
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
    }
    let folder = URL(filePath: out), root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let rest = try await runtime(root, "ai-apps"), apps = rest.aiApps
    func aiApps() -> some View {
        Form { AiAppsSection(apps: apps, work: rest.settingsWork, ui: rest.ui) }.formStyle(.grouped).frame(width: 480).fixedSize(horizontal: false, vertical: true)
    }
    try await shoot(aiApps(), "12j-settings-ai-apps-new", to: folder, settings: true)
    apps.appURL = { $0 == "com.todesktop.230313mzl4w4u92" ? URL(filePath: "/Applications/Cursor.app") : nil }
    apps.isProgram = { $0.lastPathComponent == "claude" }
    apps.refresh()
    for id in ["claude-code", "cursor"] { await apps.connect(id).value }
    await apps.connect("claude-desktop").value
    await rest.settingsWork.settle()
    try await shoot(aiApps(), "12k-settings-ai-apps-on", to: folder, settings: true)
    await apps.copySetup("claude-desktop", entry: true).value
    try await shoot(aiApps(), "12k2-settings-ai-apps-entry", to: folder, settings: true)
    await apps.copySetup("chatgpt-desktop").value
    try await shoot(aiApps(), "12k3-settings-ai-apps-plugin", to: folder, settings: true)
    await apps.connect("codex").value
    try await shoot(aiApps(), "12l-settings-ai-apps-not-found", to: folder, settings: true)
    apps.run = { _, _, _, _, _, _ in .ended(1) }
    await apps.connect("claude-code").value
    try await shoot(aiApps(), "12l2-settings-ai-apps-replace", to: folder, settings: true)
    apps.isProgram = { ["claude", "codex"].contains($0.lastPathComponent) }
    apps.run = { _, _, _, _, _, _ in .ended(0) }
    await apps.connect("codex").value
    try await shoot(aiApps(), "12l2b-settings-ai-apps-existing", to: folder, settings: true)
    apps.helperAvailable = { _ in false }; apps.refresh()
    try await shoot(aiApps(), "12l3-settings-ai-apps-missing", to: folder, settings: true)
    apps.helperAvailable = { _ in true }; apps.onReadOnlyVolume = { _ in true }; apps.refresh()
    try await shoot(aiApps(), "12m-settings-ai-apps-move", to: folder, settings: true)
}

// Transcription progress for a person to look at (note R24), opt-in with `DELIA_SCREENS` as above, from stand-in reports, so
// nothing is transcribed: two calls being transcribed, the newer at its computer's sound's part 5 of 12, on Notes, Home and
// its page, and its page while voices are told apart, with the still bar; then, during a call detection sees over the host's
// stand-in microphone watch (recording R45), its page over the still bar and Notes, each saying it is paused during the call.
@MainActor @Test(.timeLimit(.minutes(3))) func renderTheProgressForAPersonToLookAt() async throws {
    guard let out = ProcessInfo.processInfo.environment["DELIA_SCREENS"] else { return }
    if let language = ProcessInfo.processInfo.environment["DELIA_SCREENS_LANG"] {
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
    }
    let folder = URL(filePath: out), root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let shown = try await runtime(root, "progress"), store = shown.recording.store, progress = shown.transcription.progress
    for (startMs, title) in [(Int64(20_000), "Team sync"), (19_000, "Call with the Lisbon office")] {
        var note = try await store.create(startMs: startMs, title: title, startLocal: "2026-11-08 15:00", status: .processing)
        note.header.recorded = [.microphone, .system]; note.header.endMs = startMs + 1_860_000
        shown.library.noteChanged(try await store.save(note))
    }
    let token = RunToken(id: "20000", generation: "render", languageRevision: 0)
    progress.runStarted(token, selected: false)
    progress.receive(RunProgress(token: token, sequence: 1, stage: .transcribing(1, 4), completed: 5, total: 12))
    let window = { MainWindow(runtime: shown, library: shown.library) }
    shown.library.selection = .page(.notes)
    try await shoot(window(), "20-notes-progress", to: folder)
    shown.library.selection = .page(.home)
    try await shoot(window(), "21-home-progress", to: folder)
    await shown.library.select("20000")
    try await shoot(window(), "22-note-progress", to: folder)
    progress.receive(RunProgress(token: token, sequence: 2, stage: .diarizing, completed: 0, total: 0))
    try await shoot(window(), "23-note-progress-still", to: folder)
    defer { shown.detection.follow(false) }
    try await startCall(shown)
    try await shoot(window(), "24-note-paused", to: folder)
    shown.library.selection = .page(.notes)
    try await shoot(window(), "25-notes-paused", to: folder)
}

// The island for a person to look at (recording R40, R42), opt-in with `DELIA_SCREENS` as above: each state closed and
// open, the peek at rest, a meeting's prompt (open on its own), recording, paused and notes ready, over a light and a dark stand-in desktop whose menu bar has a
// menu left of the notch and icons right of it, with the hardware notch drawn above everything, as the hardware hides
// what is under it, as `island-<state>[-open]-<scheme>.png`. The island's own panel is placed off screen; its real view is
// drawn in a window of the test process, with stand-in levels, so nothing records. `DELIA_SCREENS_LANG=ru` or `es` as above.
@MainActor @Test(.timeLimit(.minutes(3))) func renderTheIslandForAPersonToLookAt() async throws {
    guard let out = ProcessInfo.processInfo.environment["DELIA_SCREENS"] else { return }
    if let language = ProcessInfo.processInfo.environment["DELIA_SCREENS_LANG"] { // as above, never saved
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
    }
    let folder = URL(filePath: out), root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    let rt = try await runtime(root, "island")
    let language = Locale.preferredLanguages.first.map { $0.hasPrefix("en") ? "" : "-" + $0.prefix(2) } ?? ""
    let builtIn = AudioDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", transport: "bltn", inputStreams: 1, aggregate: false)
    let microphones = MicrophoneList(limit: 4, read: { AudioDevices(all: [builtIn], defaultInput: builtIn) })
    let p = rt.mascot.presence // notes ready stays until it is drawn
    let presence = PresenceConfig(waveFps: p.waveFps, levelIntervalMs: p.levelIntervalMs, blinkMinMs: p.blinkMinMs, blinkMaxMs: p.blinkMaxMs,
                                  blinkMs: p.blinkMs, readySpinMs: p.readySpinMs, readyCheckMs: p.readyCheckMs, readyHideMs: 600_000,
                                  hoverCardTransitionMs: p.hoverCardTransitionMs, readyFadeMs: p.readyFadeMs, mascotPoints: p.mascotPoints, island: p.island)
    let island = IslandController(presence: presence, actions: IslandActions(), makeView: { _ in AnyView(EmptyView()) })
    defer { island.keepAtRest(false) }
    let screen = ScreenInfo(id: 1, frame: CGRect(x: -8000, y: 0, width: 1512, height: 982), notch: CGRect(x: -8000 + 656, y: 950, width: 200, height: 32), builtin: true)
    let notch = try #require(screen.notch)
    island.pointer = { nil }; island.screens = { [screen] }
    var mic = SourceInfo(.microphone); mic.received = true
    island.levels = { [SourceSnapshot(info: mic, connected: true, level: 0.55), SourceSnapshot(info: SourceInfo(.system), connected: true, level: 0.3)] }
    let start = Int64(Date().timeIntervalSince1970 * 1000) - 65_000, line = "Great. Then the only open question is the pricing page."
    func shoot(_ name: String) async throws {
        island.visibilityChanged(true)
        let frame = islandPanelFrame(island.phase, open: island.hoverCardVisible, on: screen, sizes: presence.island)
        for (scheme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let light = scheme == "light"
            let view = ZStack(alignment: .top) {
                LinearGradient(colors: light ? [Color(white: 0.92), Color(red: 0.62, green: 0.78, blue: 0.95)] : [Color(white: 0.12), Color(red: 0.1, green: 0.16, blue: 0.32)],
                               startPoint: .top, endPoint: .bottom)
                VStack(spacing: 0) {
                    HStack {
                        Text("Safari   File   Edit   View   History").padding(.leading, 12)
                        Spacer()
                        Text("\(Image(systemName: "wifi"))   \(Image(systemName: "battery.75percent"))   Wed 13:33").padding(.trailing, 12)
                    }
                    .font(.system(size: 13)).foregroundStyle(light ? .black : .white)
                    .frame(height: notch.height).background(light ? Color.white.opacity(0.75) : Color.black.opacity(0.45))
                    Spacer()
                }
                IslandView(island: island, art: rt.mascot.art, colours: rt.mascot.colours, microphone: MicrophoneLine(list: microphones, settings: rt.appSettings))
                    .frame(width: frame.width, height: frame.height)
                // The hardware, above what is drawn under it.
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8).fill(.black).frame(width: notch.width, height: notch.height)
            }
            .frame(width: 960, height: 260)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 260), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: appearance)
            window.contentView = NSHostingView(rootView: view)
            window.setFrameOrigin(NSPoint(x: -4000, y: 0))
            window.orderFrontRegardless() // a window of the test process, off screen; no input
            try await settle(60)
            // The window server now and then gives a smaller image of a window just shown; it is asked again.
            var png = try image(window)
            for _ in 0..<10 where (NSBitmapImageRep(data: png)?.pixelsWide ?? 0) < Int(window.frame.width * window.backingScaleFactor) {
                try await settle(10); png = try image(window)
            }
            try png.write(to: folder.appending(path: "island-\(name)-\(scheme)\(language).png"))
            window.close()
        }
    }
    func both(_ name: String) async throws {
        island.pointerInside(false); try await shoot(name)
        island.pointerInside(true); try await shoot(name + "-open")
        island.pointerInside(false)
    }
    island.keepAtRest(true)
    try await both("peek")
    island.promptMs = 600_000; island.announce = { _ in } // it stays until it is drawn, and nothing is announced
    island.showPrompt(.app(MeetingOffer(app: "Zoom", id: 1)))
    try await shoot("prompt")
    island.endPrompt()
    // A calendar meeting about to start (calendar R12), with a title long enough to be cut to one line.
    let title = language == "-ru" ? "Еженедельная встреча команды запуска и страницы цен" : "Weekly sync with the launch team on the pricing page"
    island.showPrompt(.meeting(MeetingHeadsUp(events: ["sync"], title: title, startMs: nowMs() + 600_000, id: 1)))
    try await shoot("heads-up")
    island.endPrompt()
    // Two meetings starting together: one heads-up naming both, with Open Delia in place of Record.
    let two = language == "-ru" ? "Обзор дизайна, Звонок клиенту" : "Design review, Client call"
    island.showPrompt(.meeting(MeetingHeadsUp(events: ["design", "client"], title: two, startMs: nowMs() + 600_000, id: 2)))
    try await shoot("heads-up-several")
    island.endPrompt()
    island.showRecording(RecordingSummary(noteID: "r", startMs: start, newestLine: line))
    island.visibilityChanged(true)
    for _ in 0..<200 where island.sources.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try await both("recording")
    island.showRecording(RecordingSummary(noteID: "r", startMs: start, pauseState: .paused, newestLine: line))
    try await both("paused")
    island.hide()
    island.showReady(noteID: "r")
    try await both("ready")
}

// The sidebar for a person to look at (search R3, collections R5), opt-in with `DELIA_SCREENS` as above, on its own runtime:
// its collections with their counts and Add collection, then the search field holding words typed through its own editor,
// with the notes they find, a title's first, and with a question, Ask about this first (`24` to `26`). With
// `DELIA_SCREENS_LANG=ru` in Russian. Each in light and dark.
@MainActor @Test(.timeLimit(.minutes(3))) func renderTheSidebarForAPersonToLookAt() async throws {
    guard let out = ProcessInfo.processInfo.environment["DELIA_SCREENS"] else { return }
    if let language = ProcessInfo.processInfo.environment["DELIA_SCREENS_LANG"] {
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
    }
    let folder = URL(filePath: out), root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited)
    NSApp.finishLaunching() // the test process's app answers its own accessibility client only once launched
    askOwnAccessibility()
    let shown = try await runtime(root, "sidebar"), collections = shown.collections, search = shown.search
    #expect(await collections.change(.add(name: "Sales")).value)
    #expect(await collections.change(.add(name: "Hiring")).value)
    for (note, collection) in [("10000", "collection-1"), ("9000", "collection-1"), ("7000", "collection-2")] {
        #expect(await collections.change(.move(note: note, collection: collection)).value)
    }
    func window() -> MainWindow { MainWindow(runtime: shown, library: shown.library) }
    /// `words` typed into the sidebar's field through its own editor, and the answer for them shown.
    func typed(_ w: NSWindow, _ words: String) async throws {
        try #require(typeIntoField(w, label: S.searchSidebar(), words))
        try await waitUntil { search.sidebarOpen && search.sidebarAnswered }
    }
    shown.library.selection = .page(.home)
    try await shoot(window(), "24-sidebar-collections", to: folder)
    try await shoot(window(), "25-sidebar-search", to: folder, act: { w in try await typed(w, "anna"); return [] })
    let ru = Locale.preferredLanguages.first?.hasPrefix("ru") == true
    try await shoot(window(), "26-sidebar-ask", to: folder, act: { w in try await typed(w, ru ? "Когда выходит бета?" : "When does the beta go out?"); return [] })
}
