import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import SwiftUI

/// The note as a document (Mac design 6, Phase 1): title, date, setup's progress, the capture and transcription status
/// and actions, shown independently, My notes, and the transcript in an inspector (inline when the window is narrow).
struct NotePage: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    @State private var text = ""
    @State private var hydratedID: String?
    @FocusState private var editing: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    /// The editor's binding: its setter is the only place that records typing, so hydration never looks like it.
    private func editorText(_ id: String) -> Binding<String> {
        Binding(get: { text }, set: { new in
            guard new != text else { return }
            text = new
            if hydratedID == id { runtime.saver.typed(id: id, text: new) }
        })
    }

    var body: some View {
        if let note = library.selected {
            GeometryReader { geometry in
                let narrow = geometry.size.width < 700
                let tokens = scheme == .dark ? runtime.mascot.colours.tokens.dark : runtime.mascot.colours.tokens.light
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(note.header.title).font(.title2).bold().textSelection(.enabled)
                        Text(note.header.startLocal + " · " + statusText(note.header)).font(.caption).foregroundStyle(.secondary)
                        SetupSummary(setup: runtime.setup, library: library)
                    }
                    capture(note)
                    transcription(note)
                    Text(S.notesMyNotes()).font(.headline)
                    TextEditor(text: editorText(note.header.id))
                        .font(.body).scrollContentBackground(.hidden).padding(6)
                        .background(hexColor(tokens.surface), in: RoundedRectangle(cornerRadius: 8))
                        .overlay { if contrast == .increased { RoundedRectangle(cornerRadius: 8).stroke(hexColor(tokens.text)) } }
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty { Text(S.noteMyNotesPlaceholder()).foregroundStyle(.tertiary).padding(11).allowsHitTesting(false).accessibilityHidden(true) }
                        }
                        .focused($editing)
                        .accessibilityLabel(S.notesMyNotes())
                    if runtime.saver.failed.contains(note.header.id) { Text(S.noteSaveFailed()).font(.caption) }
                    if !runtime.ui.noteMessage.isEmpty { Text(runtime.ui.noteMessage).font(.caption) }
                    if narrow && runtime.ui.showTranscript { TranscriptView(runtime: runtime, noteID: note.header.id).frame(minHeight: 200) }
                }
                .padding(24)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background { hexColor(tokens.bg).ignoresSafeArea() } // up under the toolbar, beside the inspector
                .inspector(isPresented: Binding(get: { !narrow && runtime.ui.showTranscript }, set: { if !narrow { runtime.ui.showTranscript = $0 } })) {
                    TranscriptView(runtime: runtime, noteID: note.header.id).inspectorColumnWidth(min: 260, ideal: 340)
                }
            }
            .toolbar {
                Toggle(S.noteTranscriptShow(), systemImage: "text.quote", isOn: Binding(get: { runtime.ui.showTranscript }, set: { runtime.ui.showTranscript = $0 }))
                Button(S.noteExport(), systemImage: "square.and.arrow.up") {
                    Task { runtime.ui.noteMessage = await exportNote(note, runtime: runtime, window: NSApp.keyWindow) ?? "" }
                }
                .disabled(!canExport(note.header))
            }
            .navigationTitle(note.header.title)
            .onChange(of: note.header.id, initial: true) { _, id in
                Task { await runtime.saver.flush() } // leaving a note saves what was typed into it
                hydratedID = nil
                text = runtime.saver.text(for: id, stored: note.body.myNotes) // hydration, through `text`, never the binding
                hydratedID = id
                runtime.ui.noteMessage = ""
                if library.takeFocus(id) { editing = true } // a new draft opens with the cursor in My notes
                runtime.liveVisibility.inspector(noteID: id, presented: runtime.ui.showTranscript)
            }
            .onChange(of: runtime.ui.showTranscript) { runtime.liveVisibility.inspector(noteID: note.header.id, presented: runtime.ui.showTranscript) }
            .onDisappear {
                Task { await runtime.saver.flush() }
                runtime.liveVisibility.inspector(noteID: nil, presented: false)
            }
        } else if library.loadFailed != nil {
            ContentUnavailableView(S.notesErrorGone(), systemImage: "doc.text")
        } else {
            Color.clear // the note's bounded read is still running
        }
    }

    /// Capture: the controls for a draft or the recording note, with each source's state; a recorded note's warnings;
    /// the live transcript's warning while it records.
    @ViewBuilder private func capture(_ note: StoredNote) -> some View {
        if isDraft(note.header) || runtime.recording.lastID == note.header.id && runtime.recording.state != .idle {
            CaptureControls(runtime: runtime, library: library, visible: runtime.ui.windowOnScreen)
        } else {
            ForEach(note.header.sources, id: \.kind) { source in
                ForEach(source.warnings, id: \.self) {
                    Text(warningText($0, name: source.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem())).font(.caption)
                }
            }
        }
        if let summary = runtime.feed.summary, summary.noteID == note.header.id, summary.liveWarning != nil {
            Text(S.noteLiveStopped()).font(.caption).foregroundStyle(.secondary)
        }
    }
    /// Transcription: waiting for the model with Retry for a failed model step, progress, a failure with Retry,
    /// Re-transcribe, and the language while it can change.
    @ViewBuilder private func transcription(_ note: StoredNote) -> some View {
        let transcript = runtime.transcription.transcript
        HStack(spacing: 12) {
            if transcript.noteID == note.header.id, transcript.transcriptionPending {
                let models = Set(runtime.setup.modelSteps.map(\.id))
                if let step = runtime.setup.states.first(where: { if case .failed = $0.1 { models.contains($0.0) } else { false } }) {
                    Text(S.noteSetupFailed())
                    Button(S.notesActionRetry()) { runtime.setup.retry(step.0) }
                } else {
                    Text(S.noteWaitingSetup())
                }
            } else if note.header.status == .processing {
                ProgressLine(progress: runtime.transcription.progress)
            } else if note.header.status == .failed, let failure = note.body.error {
                let shown = failureText(failure.code)
                Text(shown.text)
                if shown.retry {
                    Button(S.notesActionRetry()) { act { try await runtime.transcription.coordinator.accept(id: note.header.id, purpose: .retry) } }
                }
            } else if note.header.status == .ready, !isDraft(note.header), runtime.transcription.availability[note.header.id] == true {
                Menu(S.noteRetranscribe()) {
                    Button(S.noteLanguageAuto()) { act { try await runtime.transcription.coordinator.accept(id: note.header.id, purpose: .retranscribe(.auto)) } }
                    Button(S.noteLanguageRu()) { act { try await runtime.transcription.coordinator.accept(id: note.header.id, purpose: .retranscribe(.ru)) } }
                }
                .fixedSize()
            }
            if note.header.status == .recording || note.header.status == .failed {
                Picker(S.notesLanguage(), selection: Binding(get: { note.header.language }, set: { language in
                    act { try await runtime.transcription.coordinator.setLanguage(id: note.header.id, to: language) }
                })) {
                    Text(S.noteLanguageAuto()).tag(MeetingLanguage.auto)
                    Text(S.noteLanguageRu()).tag(MeetingLanguage.ru)
                }
                .fixedSize()
            }
        }
    }
    /// Every action shows its failure in plain words, never `try?`; the log keeps the code.
    private func act(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work(); runtime.ui.noteMessage = "" }
            catch { appLog.error("note-action-failed \((error as NSError).code, privacy: .public)"); runtime.ui.noteMessage = S.noteActionFailed() }
        }
    }
}

/// Export is offered for a ready note that was recorded: a draft has nothing but My notes yet.
func canExport(_ header: NoteHeader) -> Bool { header.status == .ready && !isDraft(header) }

struct ProgressLine: View {
    let progress: ProgressModel
    var body: some View {
        if let value = progress.value {
            switch value.stage {
            case .transcribing(let source, _):
                Text(source == 0 ? S.notesStageMicrophone(String(value.completed), String(value.total)) : S.notesStageSystem(String(value.completed), String(value.total)))
            case .diarizing: Text(S.notesStageSpeakers())
            case .saving: Text(S.notesStageSaving())
            default: Text(S.notesStatusProcessing())
            }
        } else { Text(S.notesStatusProcessing()) }
    }
}

/// A failed run's code as one plain sentence (the plain-language rule): the recording is gone; it could not be read
/// whole, as when its files were not finished, so nothing is promised about it; or Delia could not finish and Retry
/// may help. The code itself is never shown.
func failureText(_ code: String) -> (text: String, retry: Bool) {
    switch code {
    case "audio-missing": (S.notesErrorAudioMissing(), false)
    case "audio-unreadable": (S.noteFailedUnreadable(), true)
    default: (S.noteFailedRetry(), true)
    }
}
