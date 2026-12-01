import DeliaCore
import DeliaStore
import Foundation
import Testing

private let day: Int64 = 86_400_000

/// A note with a microphone WAV and My notes, in the given status.
private func note(_ store: NoteStore, start: Int64, _ status: NoteStatus) async throws {
    var note = try await store.create(startMs: start, title: "t", startLocal: "2026-10-08 09:00", status: status)
    note.header.recorded = [.microphone]; note.body.myNotes = "kept"
    try await store.save(note)
    try Data(repeating: 0, count: 46).write(to: store.folder(note.header.id).appending(path: "mic.wav"))
}
private func hasAudio(_ store: NoteStore, _ start: Int64) throws -> Bool {
    FileManager.default.fileExists(atPath: try store.folder(String(start)).appending(path: "mic.wav").path)
}

// spec: recording R43
@MainActor @Test func theAudioChoicesAreSavedBeforeTakenAndAValueNotReadIsTheDefault() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data(#"{"version": 1, "launchAtLoginRegistered": true, "audioBudgetGb": "big", "keepAudioDays": 30}"#.utf8).write(to: file)
    let settings = AppSettings(dir: dir)
    #expect(settings.value.launchAtLoginRegistered && settings.value.audioBudgetGb == nil && settings.value.keepAudioDays == 30)
    #expect(!FileManager.default.fileExists(atPath: file.path + ".bad"))
    try await settings.update { $0.audioBudgetGb = 5; $0.keepAudioDays = nil }
    let saved = AppSettings(dir: dir).value
    #expect(saved.audioBudgetGb == 5 && saved.keepAudioDays == nil)
    #expect(try String(contentsOf: file, encoding: .utf8).contains(#""keepAudioDays" : null"#))
}

// spec: recording R31 R43
@Test func theLimitsAreTheChoicesElseTheDefaultsAndNothingWhileTheFileCouldNotBeRead() {
    let choices = RetentionChoices(budgetChoicesGb: [1, 5], keepDaysChoices: [7, 30]), now: Int64 = 100 * day
    var settings = MacSettings()
    #expect(retentionLimits(settings, readable: true, choices: choices, defaultBytes: 99, nowMs: now) == (99, nil))
    settings.audioBudgetGb = 5; settings.keepAudioDays = 7
    #expect(retentionLimits(settings, readable: true, choices: choices, defaultBytes: 99, nowMs: now) == (5 << 30, 93 * day))
    settings.audioBudgetGb = 3; settings.keepAudioDays = 8 // not offered: none, so no budget it did not offer sweeps
    #expect(retentionLimits(settings, readable: true, choices: choices, defaultBytes: 99, nowMs: now) == (99, nil))
    settings.audioBudgetGb = 1; settings.keepAudioDays = 7
    #expect(retentionLimits(settings, readable: false, choices: choices, defaultBytes: 99, nowMs: now) == (.max, nil))
    settings.retentionUnknown = true // a file set aside held choices nobody knows now
    #expect(retentionLimits(settings, readable: true, choices: choices, defaultBytes: 99, nowMs: now) == (.max, nil))
}

// No limit keeps every ready note's audio whatever the budget, while the days kept still sweep; it is written only while
// chosen, and a file from before it reads as it did.
// spec: recording R43
@MainActor @Test(.timeLimit(.minutes(1))) func noLimitSweepsNothingByTheBudgetAndAnOlderFileReadsAsBefore() async throws {
    let choices = RetentionChoices(budgetChoicesGb: [1, 5], keepDaysChoices: [7, 30]), now: Int64 = 100 * day
    var settings = MacSettings()
    settings.audioBudgetUnlimited = true
    #expect(retentionLimits(settings, readable: true, choices: choices, defaultBytes: 99, nowMs: now) == (.max, nil))
    settings.keepAudioDays = 7
    #expect(retentionLimits(settings, readable: true, choices: choices, defaultBytes: 99, nowMs: now) == (.max, 93 * day))
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data(#"{"version": 1, "launchAtLoginRegistered": true, "audioBudgetGb": 5}"#.utf8).write(to: file)
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    #expect(!runtime.appSettings.value.audioBudgetUnlimited && runtime.appSettings.value.audioBudgetGb == 5)
    let old = nowMs() - day
    try await note(store, start: old, .ready)
    // Over the 2 GB default; sparse, so it takes no room.
    let wav = try FileHandle(forWritingTo: store.folder(String(old)).appending(path: "mic.wav"))
    try wav.truncate(atOffset: 3 << 30); try wav.close()
    #expect(await runtime.chooseRetention { $0.audioBudgetUnlimited = true; $0.audioBudgetGb = nil })
    #expect(try hasAudio(store, old) && String(contentsOf: file, encoding: .utf8).contains(#""audioBudgetUnlimited" : true"#))
    #expect(AppSettings(dir: dir).value.audioBudgetUnlimited)
    #expect(await runtime.chooseRetention { $0.audioBudgetUnlimited = false })
    #expect(try !hasAudio(store, old) && !String(contentsOf: file, encoding: .utf8).contains("audioBudgetUnlimited"))
}

// The user kept 100 GB, then `settings.json` broke in a field that has nothing to do with audio: the launch that sets it
// aside, and the launches after, sweep nothing until the audio choices are saved again.
// spec: recording R28 R43
@MainActor @Test(.timeLimit(.minutes(1))) func afterTheSettingsWereSetAsideNothingIsSweptUntilTheAudioChoicesAreSavedAgain() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data(#"{"version": 1, "launchAtLoginRegistered": "broken", "audioBudgetGb": 100}"#.utf8).write(to: file)
    let runtime = try AppRuntime(dir: dir, reconcileModels: false), store = runtime.recording.store
    let old = nowMs() - 40 * day
    try await note(store, start: old, .ready)
    // Over the 2 GB default; sparse, so it takes no room.
    let wav = try FileHandle(forWritingTo: store.folder(String(old)).appending(path: "mic.wav"))
    try wav.truncate(atOffset: 3 << 30); try wav.close()
    try await runtime.recording.launch()
    #expect(try hasAudio(store, old) && FileManager.default.fileExists(atPath: file.path + ".bad"))
    for _ in 0..<200 where !((try? String(contentsOf: file, encoding: .utf8))?.contains("retentionUnknown\" : true") ?? false) {
        try await Task.sleep(for: .milliseconds(5))
    }
    let relaunched = try AppRuntime(dir: dir, reconcileModels: false)
    try await relaunched.recording.launch()
    #expect(try hasAudio(store, old))
    #expect(await relaunched.chooseRetention { $0.audioBudgetGb = 1 })
    #expect(try !hasAudio(store, old) && !relaunched.appSettings.value.retentionUnknown)
}

// The file set aside, and saying so could not be written: the next launch finds no `settings.json` beside the set-aside
// one and still sweeps nothing; with neither file, a first launch sweeps by the defaults.
// spec: recording R28 R43
@MainActor @Test(.timeLimit(.minutes(1))) func aSetAsideFileWithNoSettingsBesideItStillSweepsNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let file = dir.root.appending(path: "settings.json")
    try Data(#"{"version": 1, "launchAtLoginRegistered": "broken"}"#.utf8).write(to: file)
    let failing = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { _, _ in throw POSIXError(.EIO) })
    let store = failing.recording.store, old = nowMs() - 40 * day
    try await note(store, start: old, .ready)
    let wav = try FileHandle(forWritingTo: store.folder(String(old)).appending(path: "mic.wav"))
    try wav.truncate(atOffset: 3 << 30); try wav.close()
    try await Task.sleep(for: .milliseconds(100)) // the marker's save has failed
    #expect(!FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: file.path + ".bad"))
    let relaunched = try AppRuntime(dir: dir, reconcileModels: false)
    #expect(relaunched.appSettings.value.retentionUnknown)
    try await relaunched.recording.launch()
    #expect(try hasAudio(store, old))
    let fresh = try tempDir(); defer { try? FileManager.default.removeItem(at: fresh.root) }
    #expect(!AppSettings(dir: fresh).value.retentionUnknown)
}

// spec: recording R43
@MainActor @Test(.timeLimit(.minutes(1))) func aChoiceIsSavedThenSweepsOnlyReadyAudioAndKeepsEveryNote() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false)
    let store = runtime.recording.store, old = nowMs() - 40 * day, new = nowMs()
    try await note(store, start: old, .ready)
    try await note(store, start: old + 1, .recording)
    try await note(store, start: old + 2, .processing)
    try await note(store, start: new, .ready)
    #expect(await runtime.chooseRetention { $0.keepAudioDays = 30 })
    #expect(AppSettings(dir: dir).value.keepAudioDays == 30)
    #expect(try !hasAudio(store, old) && hasAudio(store, old + 1) && hasAudio(store, old + 2) && hasAudio(store, new))
    #expect(runtime.transcription.availability[String(old)] == false)
    for start in [old, old + 1, old + 2, new] { #expect(try await store.load(String(start)).body.myNotes == "kept") }
}

// spec: recording R28 R43
@MainActor @Test(.timeLimit(.minutes(1))) func aChoiceThatCannotBeSavedSweepsNothing() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false, settingsWrite: { _, _ in throw POSIXError(.EIO) })
    let old = nowMs() - 40 * day
    try await note(runtime.recording.store, start: old, .ready)
    #expect(await !runtime.chooseRetention { $0.keepAudioDays = 7 })
    #expect(try hasAudio(runtime.recording.store, old) && runtime.appSettings.value.keepAudioDays == nil)
}

// spec: recording R31 R43
@MainActor @Test(.timeLimit(.minutes(1))) func launchAndEachRunSweepByTheSavedChoices() async throws {
    let dir = try tempDir(); defer { try? FileManager.default.removeItem(at: dir.root) }
    try await AppSettings(dir: dir).update { $0.audioBudgetGb = 1; $0.keepAudioDays = 30 }
    let runtime = try AppRuntime(dir: dir, reconcileModels: false)
    let launch = runtime.recording.retentionLimits(), run = runtime.transcription.coordinator.retention()
    let before = try #require(launch.before), runBefore = try #require(run.before)
    #expect(launch.budget == 1 << 30 && run.budget == launch.budget)
    #expect(abs(before - (nowMs() - 30 * day)) < 60_000 && abs(runBefore - before) < 60_000)
    let old = nowMs() - 40 * day
    try await note(runtime.recording.store, start: old, .ready)
    try await runtime.recording.launch()
    #expect(try !hasAudio(runtime.recording.store, old))
}
