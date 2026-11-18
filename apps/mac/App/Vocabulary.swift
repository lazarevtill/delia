// Spec: docs/specs/vocabulary.md
// The user's vocabulary on the Mac (R1, R3): `vocabulary.json` read at launch and handed to the transcription before its
// first run, and Settings' rows, saved before they are taken.

import DeliaCore
import DeliaStore
import Foundation
import Observation
import SwiftUI

@MainActor @Observable final class VocabularySettings {
    /// The rows as last saved, or read at launch.
    private(set) var saved: [VocabularyEntry] = []
    /// A newer Delia wrote the file: it is left as it is and Settings says so (R1).
    private(set) var newer = false
    /// The file could not be read at launch; Settings says so until a save works.
    private(set) var unreadable = false
    let limits: VocabularyLimits
    private let dir: DataDir
    /// Told the rows at launch and after each save: every run that saves a note ready from then on writes its lines by them.
    private let taken: @MainActor ([VocabularyEntry]) -> Void

    init(dir: DataDir, limits: VocabularyLimits, taken: @escaping @MainActor ([VocabularyEntry]) -> Void) {
        self.dir = dir; self.limits = limits; self.taken = taken
        do {
            switch try loadVocabulary(dir, limits: limits) {
            case .file(let entries): saved = entries
            case .newer: newer = true
            case .none: break
            }
        } catch { appLog.error("vocabulary-read-failed"); unreadable = true }
        taken(saved)
    }

    /// R1, R3: saves `rows` as `vocabularyChecked` leaves them, then hands them on; nil once they are taken, else what to
    /// say. A refused or failed save changes nothing.
    func save(_ rows: [VocabularyEntry]) async -> String? {
        let kept: [VocabularyEntry]
        do { kept = try vocabularyChecked(rows, limits: limits) } catch {
            switch error {
            case .blank: return S.vocabularyErrorBlank()
            case .long: return S.vocabularyErrorLong(String(limits.maxChars))
            case .twice: return S.vocabularyErrorTwice()
            case .full: return S.vocabularyErrorFull(String(limits.maxEntries))
            }
        }
        do { try await Self.write(dir, kept, limits) } catch { appLog.error("vocabulary-save-failed"); return S.vocabularyNotSaved() }
        saved = kept; unreadable = false
        taken(kept)
        return nil
    }
    /// Off the main actor, which never waits on the file.
    @concurrent nonisolated private static func write(_ dir: DataDir, _ entries: [VocabularyEntry], _ limits: VocabularyLimits) async throws {
        try saveVocabulary(dir, entries, limits: limits)
    }
}

/// Settings' Vocabulary (R1): rows of Heard as and Write as, each with Remove, then Add word and Save vocabulary. What was
/// typed stays when a save is refused; the rows scroll once there are many, so Settings keeps its size.
struct VocabularySection: View {
    let vocabulary: VocabularySettings
    /// Where the save runs, so Quit waits for it.
    let work: SettingsWork
    private struct Row: Identifiable { let id = UUID(); var heard = "", written = "" }
    @State private var rows: [Row] = []
    @State private var message: String?
    @State private var done = false
    @State private var busy = false
    var body: some View {
        Section(S.settingsVocabulary()) {
            Text(S.settingsVocabularyHint()).font(.caption).foregroundStyle(.secondary)
            if vocabulary.newer {
                Text(S.vocabularyErrorNewer()).font(.caption)
            } else {
                if !rows.isEmpty {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach($rows) { $row in
                                HStack {
                                    TextField(S.settingsVocabularyHeard(), text: $row.heard, prompt: Text(S.settingsVocabularyHeard()))
                                    Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                                    TextField(S.settingsVocabularyWritten(), text: $row.written, prompt: Text(S.settingsVocabularyWritten()))
                                    Button(S.settingsVocabularyRemove()) { rows.removeAll { $0.id == row.id }; done = false }
                                }
                                .labelsHidden()
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
                HStack {
                    Button(S.settingsVocabularyAdd()) { rows.append(Row()); done = false }
                    Spacer()
                    Button(S.settingsVocabularySave()) { save() }
                }
                if let message { Text(message).font(.caption) }
                else if vocabulary.unreadable { Text(S.vocabularyNotSaved()).font(.caption) }
                else if done { Text(S.settingsVocabularySaved()).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .disabled(busy)
        .onAppear { rows = vocabulary.saved.map { Row(heard: $0.heard, written: $0.written) } }
    }
    private func save() {
        busy = true; message = nil; done = false
        let typed = rows.map { VocabularyEntry(heard: $0.heard, written: $0.written) }
        work.run {
            message = await vocabulary.save(typed)
            if message == nil { done = true; rows = vocabulary.saved.map { Row(heard: $0.heard, written: $0.written) } }
            busy = false
        }
    }
}
