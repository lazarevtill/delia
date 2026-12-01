// Recordings' audio (recording R31, R43): the most audio kept and the days kept, chosen in Settings and saved in
// `settings.json` before they are taken, and the sweep they give at launch, after each run and after each change.
// Only ready notes' audio goes; the notes and their transcripts always stay.

import DeliaStore
import SwiftUI

/// `shared/config/retention.json`: the budgets in gigabytes and the days kept that Settings offers (recording R43).
struct RetentionChoices: Decodable { let budgetChoicesGb: [Int]; let keepDaysChoices: [Int] }

/// Recording R43: the sweep's budget, none for No limit, the one chosen else `defaultBytes`, and the start before which a ready
/// note's audio goes, `keepAudioDays` before `nowMs`; a choice the config does not offer is none. While `settings.json` could not be
/// read, or after one was set aside until the audio choices are saved again, nothing is swept, as the choices it held may
/// keep more than the defaults.
func retentionLimits(_ settings: MacSettings, readable: Bool, choices: RetentionChoices, defaultBytes: Int64,
                     nowMs: Int64) -> (budget: Int64, before: Int64?) {
    guard readable, !settings.retentionUnknown else { return (.max, nil) }
    let gb = settings.audioBudgetGb.flatMap { choices.budgetChoicesGb.contains($0) ? Int64($0) : nil }
    let days = settings.keepAudioDays.flatMap { choices.keepDaysChoices.contains($0) ? Int64($0) : nil }
    return (settings.audioBudgetUnlimited ? .max : gb.map { $0 << 30 } ?? defaultBytes, days.map { nowMs - $0 * 86_400_000 })
}

/// The launch sweep, the sweep after each run and the one a change starts read the user's choices when they sweep.
@MainActor func connectRetention(settings: AppSettings, recording: RecordingController, choices: RetentionChoices) {
    let limits: @MainActor () -> (budget: Int64, before: Int64?) = {
        retentionLimits(settings.value, readable: settings.writable, choices: choices,
                        defaultBytes: recording.config.audioRetentionBytes, nowMs: nowMs())
    }
    recording.retentionLimits = limits
    recording.transcription?.retention = limits
}

extension AppRuntime {
    /// Saved before it is taken, then the audio over the new limits goes at once; a choice that cannot be saved changes
    /// nothing, and the answer is false. A saved choice makes the audio choices known again.
    func chooseRetention(_ change: (inout MacSettings) -> Void) async -> Bool {
        do { try await appSettings.update { change(&$0); $0.retentionUnknown = false } }
        catch { appLog.error("settings-save-failed"); return false }
        await recording.sweepAudio()
        return true
    }
}

/// Settings' Recordings' audio (recording R43): Keep up to, the default, a budget or No limit, and Delete audio older than,
/// never or a number of days; then where each call's audio is also saved (R47).
struct AudioRetentionSection: View {
    let runtime: AppRuntime
    /// Keep up to's No limit in the picker, a tag no budget of `budgetChoicesGb` can be, saved as `audioBudgetUnlimited`.
    private let noLimit = Int.max
    @State private var notSaved = false
    var body: some View {
        let value = runtime.appSettings.value, choices = runtime.retention
        let defaultGb = Int((Double(runtime.recording.config.audioRetentionBytes) / Double(1 << 30)).rounded())
        Section(S.settingsRetention()) {
            let budget = value.audioBudgetUnlimited ? noLimit : value.audioBudgetGb
            Picker(S.settingsRetentionBudget(), selection: binding(budget, choices.budgetChoicesGb + [noLimit]) {
                $0.audioBudgetUnlimited = $1 == noLimit; $0.audioBudgetGb = $1 == noLimit ? nil : $1
            }) {
                Text(S.settingsRetentionDefault(S.settingsRetentionGb(String(defaultGb)))).tag(Int?.none)
                ForEach(choices.budgetChoicesGb, id: \.self) { Text(S.settingsRetentionGb(String($0))).tag(Int?.some($0)) }
                Text(S.settingsAudioBudgetUnlimitedMac()).tag(Int?.some(noLimit))
            }
            Picker(S.settingsRetentionDays(), selection: binding(value.keepAudioDays, choices.keepDaysChoices) { $0.keepAudioDays = $1 }) {
                Text(S.settingsRetentionNever()).tag(Int?.none)
                ForEach(choices.keepDaysChoices, id: \.self) { Text(S.settingsRetentionDaysCount(String($0))).tag(Int?.some($0)) }
            }
            Text(S.settingsRetentionKept()).font(.caption).foregroundStyle(.secondary)
            if value.retentionUnknown { Text(S.settingsRetentionUnknown()).font(.caption) }
            if notSaved { Text(S.captureChoiceNotSaved()).font(.caption) }
            AudioCopyRows(runtime: runtime)
        }
    }
    /// What is saved, a value not offered showing as the default; a pick is saved before it is taken, on the settings
    /// worker, so Quit waits for it.
    private func binding(_ saved: Int?, _ offered: [Int], _ set: @escaping (inout MacSettings, Int?) -> Void) -> Binding<Int?> {
        Binding(get: { saved.flatMap { offered.contains($0) ? $0 : nil } },
                set: { pick in runtime.settingsWork.run { notSaved = await !runtime.chooseRetention { set(&$0, pick) } } })
    }
}
