// Spec: docs/specs/import.md
// Import Audio or Video… and files dropped on the window or the Dock icon (R1, R2, R5): one at a time, in the order they
// came, each decoded off the main actor into a new note, which opens and is then transcribed as a stopped recording is.

import AppKit
import DeliaAudio
import DeliaCore
import DeliaNotes
import DeliaStore
import Foundation
import Observation
import UniformTypeIdentifiers

/// `shared/config/import.json`.
struct ImportConfig: Decodable { let extensions: [String]; let maxSampleRate: Double }

@MainActor @Observable final class Importer {
    /// The file being imported, how many wait after it, and why the last one that failed did (R5).
    private(set) var importing: String?
    private(set) var waiting = 0
    private(set) var error: String?
    @ObservationIgnored private var files: [URL] = []
    @ObservationIgnored private var running = false
    private let store: NoteStore
    private let library: NotesLibrary
    /// The transcription that queues each new note, and where the note is published, as the transcription's saves are.
    private let coordinator: TranscriptionCoordinator
    private let publish: (StoredNote) -> Void
    let config: ImportConfig
    /// Set by the app delegate: shows the window, which then shows what the library selects.
    @ObservationIgnored var show: () -> Void = {}
    init(store: NoteStore, library: NotesLibrary, coordinator: TranscriptionCoordinator, publish: @escaping (StoredNote) -> Void, config: ImportConfig) {
        self.store = store; self.library = library; self.coordinator = coordinator; self.publish = publish; self.config = config
    }
    /// R1's first filter: the configured extensions, and every sound or video type macOS knows.
    var types: [UTType] { config.extensions.compactMap { UTType(filenameExtension: $0) } + [.audiovisualContent] }

    /// R1, R5: files join the imports in the order given; a folder, or a path that is gone, is no file. A file that joins
    /// clears the last error.
    func add(_ urls: [URL]) {
        let kept = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        guard !kept.isEmpty else { return }
        files += kept; error = nil; waiting = files.count
        if !running { running = true; Task { await work() } }
    }
    /// R5: imports the files in turn until none waits; Notes shows as each starts, and each new note opens once made.
    private func work() async {
        while !files.isEmpty {
            let url = files.removeFirst()
            importing = url.lastPathComponent; waiting = files.count
            show(); library.selection = .page(.notes)
            switch await importOne(url) {
            case .success(let note):
                // Published as the transcription's saves are, so it takes its row and notes-ready follows it.
                publish(note)
                coordinator.captureFinished(ResumeCandidate(id: note.header.id, endMs: note.header.endMs ?? note.header.startMs))
                show(); await library.select(note.header.id)
            case .failure(let failure): error = failure.message
            }
        }
        importing = nil; waiting = 0; running = false
    }
    private struct Failed: Error { let message: String }
    /// R2, R3, R4: one file's sound in a new note, or why not; nothing is left behind when it fails.
    private func importOne(_ url: URL) async -> Result<StoredNote, Failed> {
        let name = url.lastPathComponent
        // R2: the earlier of its creation and last change, as a copy keeps the change and a download the creation.
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let made = [values?.creationDate, values?.contentModificationDate].compactMap { $0 }.min() ?? .now
        let startMs = Int64((made.timeIntervalSince1970 * 1000).rounded(.down))
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let local = formatter.string(from: made)
        let temp = store.importTemp()
        do {
            let free = (try? freeBytes(temp.deletingLastPathComponent())) ?? .max
            let samples = try await importSound(from: url, to: temp, freeBytes: free, maxSampleRate: config.maxSampleRate)
            return .success(try await store.importNote(title: importTitle(name) ?? S.captureTitle(local), startMs: startMs, startLocal: local,
                                                       audio: temp, samples: samples))
        } catch {
            try? FileManager.default.removeItem(at: temp)
            appLog.error("import-failed")
            let message = switch error as? ImportFailure {
            case .noAudio?: S.importErrorNoAudio(name)
            case .protected?: S.importErrorProtected(name)
            case .disk?: S.importErrorDisk(name)
            case .unreadable?: S.importUnreadable(name)
            case .save?, nil: S.importNotSaved(name)
            }
            return .failure(Failed(message: message))
        }
    }
}

/// R1: Import Audio or Video… as a sheet on the window (modal without one); the file chosen joins the imports, a cancel
/// adds none.
@MainActor func chooseImport(_ importer: Importer, window: NSWindow?) async {
    let panel = NSOpenPanel()
    panel.message = S.importDialogTitle(); panel.allowedContentTypes = importer.types
    panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
    let response = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
    guard response == .OK, let url = panel.url else { return }
    importer.add([url])
}
