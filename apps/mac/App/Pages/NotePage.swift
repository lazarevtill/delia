import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import Observation
import SwiftUI

/// The note as a document (Mac design 6, Phase 1): title, date, the capture and transcription status
/// and actions, shown independently, the call's people, My notes, and the transcript with Speaker insights over it and Highlights under it in an
/// inspector (inline when the window is narrow).
struct NotePage: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    @State private var text = ""
    @State private var hydratedID: String?
    /// The shown note's stop file as last read (note R25).
    @State private var stops = StopLines()
    /// This page, as the player's owner: a page going away lets go only of the recording it loaded.
    @State private var playerOwner = UUID()
    @FocusState private var editing: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    /// Whether the note's parts need more height than the window has, so the page scrolls.
    @State private var overflows = false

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
                // The page fills the window; only while its parts need more than that at their smallest does it scroll.
                Group {
                    if overflows { ScrollView { column(note, geometry.size.height, narrow: narrow, tokens: tokens) } }
                    else { column(note, geometry.size.height, narrow: narrow, tokens: tokens) }
                }
                // Any height will do: a page that asked for more than the window has ran AppKit out of layout passes as a narrowed
                // window folded the transcript under it, which ends the app.
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .background { hexColor(tokens.bg).ignoresSafeArea() } // up under the toolbar, beside the inspector
                .inspector(isPresented: Binding(get: { !narrow && runtime.ui.showTranscript }, set: { if !narrow { runtime.ui.showTranscript = $0 } })) {
                    // One surface, up under the toolbar, for the lines and the bars over them (`.background`).
                    transcript(note).background { Rectangle().fill(.background).ignoresSafeArea() }.backgroundStyle(hexColor(tokens.surface))
                        .inspectorColumnWidth(min: 260, ideal: 340)
                }
            }
            .toolbar {
                Toggle(S.noteTranscriptShow(), systemImage: "text.quote", isOn: Binding(get: { runtime.ui.showTranscript }, set: { runtime.ui.showTranscript = $0 }))
                Button(S.noteExport(), systemImage: "square.and.arrow.up") {
                    Task { runtime.ui.noteMessage = await exportNote(note, runtime: runtime, window: NSApp.keyWindow) ?? "" }
                }
                .disabled(!canExport(note.header))
                Menu(S.noteMore(), systemImage: "ellipsis.circle") {
                    NameCallButton(runtime: runtime, header: note.header)
                    CopyPartButtons(runtime: runtime, id: note.header.id, myNotes: text)
                    WebhookSendButton(runtime: runtime, header: note.header)
                    DeleteAudioButton(runtime: runtime, header: note.header)
                    TrashButton(library: library, headers: [note.header])
                }
            }
            .navigationTitle(note.header.title)
            .webhookQuestion(runtime: runtime, id: note.header.id)
            .onChange(of: note.header.id, initial: true) { _, id in
                Task { await runtime.saver.flush() } // leaving a note saves what was typed into it
                hydratedID = nil
                text = runtime.saver.text(for: id, stored: note.body.myNotes) // hydration, through `text`, never the binding
                hydratedID = id
                runtime.ui.noteMessage = ""; runtime.ui.merged = nil
                if library.takeFocus(id) { editing = true } // a new draft opens with the cursor in My notes
                runtime.liveVisibility.inspector(noteID: id, presented: runtime.ui.showTranscript)
                runtime.ui.find.show(note: id) // another note's find starts closed and empty (note R26)
            }
            .onChange(of: runtime.ui.showTranscript) {
                runtime.liveVisibility.inspector(noteID: note.header.id, presented: runtime.ui.showTranscript)
                if !runtime.ui.showTranscript { runtime.ui.find.close() } // the bar goes with the transcript it is over
            }
            .background { FindFeed(runtime: runtime, noteID: note.header.id) }
            // The note's highlights, read again for each note the page shows; its stars wait for them (marks R2).
            .task(id: note.header.id) { await runtime.marks.open(note.header.id) }
            // The note's people, read again for each note the page shows; Add person waits for them (people R3).
            .task(id: note.header.id) { await runtime.people.open(note.header.id) }
            // Why its recording stopped by itself, read again for each note and status the page shows, off the main actor (note R25).
            .task(id: [note.header.id, "\(note.header.status)"]) {
                let store = runtime.recording.store
                await stops.load(note.header.id) { id in await Task.detached { store.readStop(id) }.value }
            }
            // Whether a WAV of the note is in its folder, read again, off the main actor, for each note and status the page shows,
            // each change of its kept audio and each sweep's or Delete audio's result that names it, even one that leaves its audio
            // not kept; Delete audio sets it from its result first (recording R31).
            .task(id: [note.header.id, "\(note.header.status)", String(describing: runtime.transcription.availability[note.header.id]),
                       String(runtime.transcription.retained[note.header.id] ?? 0)]) {
                let store = runtime.recording.store, ui = runtime.ui, id = note.header.id
                let onDisk = await Task.detached { store.audioFilesLeft(id) }.value
                if !Task.isCancelled { ui.audioOnDisk[id] = onDisk }
            }
            // The player over the note's kept recording, loaded while the page shows a ready note whose audio is kept, and let go,
            // paused first, when another note shows, the audio goes or the page does (playback R2); loaded again once a Delete
            // audio of this note that let it go ends with the audio still kept, never another note's (recording R31).
            .task(id: [playerKey(note), String(runtime.ui.audioDeletes[note.header.id] ?? 0)]) {
                guard let key = playerKey(note), let folder = try? runtime.recording.store.folder(key) else { runtime.player.close(owner: playerOwner); return }
                await runtime.player.open(key, tracks: note.header.recorded.map { folder.appending(path: $0.file) }, owner: playerOwner)
            }
            .onDisappear {
                runtime.player.close(owner: playerOwner)
                Task { await runtime.saver.flush() }
                runtime.liveVisibility.inspector(noteID: nil, presented: false)
                runtime.ui.find.show(note: nil)
            }
        } else if library.loadFailed != nil {
            ContentUnavailableView(S.notesErrorGone(), systemImage: "doc.text")
        } else {
            Color.clear // the note's bounded read is still running
        }
    }

    /// The note's parts, one under another, at `height` or at their smallest when that is more.
    private func column(_ note: StoredNote, _ height: CGFloat, narrow: Bool, tokens: BrandColours.Mode) -> some View {
        AtLeast(height: height) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    TitleField(runtime: runtime, library: library, header: note.header)
                    let paused = pausedForCall(note.header, waiting: runtime.transcription.pendingByNote, call: runtime.transcription.callOn)
                    Text(pageLine(note.header, recording: runtime.feed.summary?.noteID, paused: paused)).font(.caption).foregroundStyle(.secondary)
                    CollectionPick(runtime: runtime, id: note.header.id)
                }
                PlayerBar(runtime: runtime, note: note)
                capture(note)
                transcription(note)
                PeopleView(runtime: runtime, id: note.header.id).id(note.header.id)
                if summaryShown(note, myNotes: text), summaryNeedsRoom(runtime, note.header.id) {
                    // A summary, a run or why one wrote nothing: My notes and Summary share the column in the system's own
                    // split, the summary's side the larger, its divider kept while the window shows notes with one.
                    VSplitView {
                        myNotes(note, tokens: tokens).padding(.bottom, 10).frame(minHeight: 110, maxHeight: .infinity)
                            .background(SplitStart(first: 170))
                        SummaryView(runtime: runtime, note: note, roomy: true, picked: runtime.ui.pickedTemplate(note.header.id)).id(note.header.id).padding(.top, 10)
                            .frame(minHeight: 240, maxHeight: .infinity)
                    }
                    .frame(minHeight: 352) // both sides' least and the divider: the split gives a side less rather than ask
                } else {
                    myNotes(note, tokens: tokens)
                    if summaryShown(note, myNotes: text) {
                        SummaryView(runtime: runtime, note: note, roomy: false, picked: runtime.ui.pickedTemplate(note.header.id)).id(note.header.id)
                    }
                }
                if narrow && runtime.ui.showTranscript { transcript(note).frame(minHeight: 200) }
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: Bool.self) { $0.size.height > height + 0.5 } action: { overflows = $0 }
    }
    /// My notes: its heading, the editor, which takes the height it is given, and what its last save or action ran into.
    @ViewBuilder private func myNotes(_ note: StoredNote, tokens: BrandColours.Mode) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(S.notesMyNotes()).font(.headline).accessibilityAddTraits(.isHeader)
            TextEditor(text: editorText(note.header.id))
                .font(.body).scrollContentBackground(.hidden).padding(6)
                .background(hexColor(tokens.surface), in: RoundedRectangle(cornerRadius: 8))
                .overlay { if contrast == .increased { RoundedRectangle(cornerRadius: 8).stroke(hexColor(tokens.text)) } }
                .overlay(alignment: .topLeading) {
                    if text.isEmpty { Text(S.noteMyNotesPlaceholder()).foregroundStyle(.tertiary).padding(11).allowsHitTesting(false).accessibilityHidden(true) }
                }
                .focused($editing)
                .accessibilityLabel(S.notesMyNotes())
                .frame(minHeight: 60)
            if runtime.saver.failed.contains(note.header.id) { Text(S.noteSaveFailed()).font(.caption) }
            if !runtime.ui.noteMessage.isEmpty { Text(runtime.ui.noteMessage).font(.caption) }
        }
    }
    /// The note whose recording the player loads: a ready note that was recorded, while its audio is kept.
    private func playerKey(_ note: StoredNote) -> String? {
        note.header.status == .ready && !note.header.isDraft && runtime.transcription.availability[note.header.id] == true ? note.header.id : nil
    }
    /// The transcript, with the find bar (note R26) and Speaker insights in bars over it (insights R2), the insights folded again
    /// for each note, and Highlights in a bar under it (marks R3). Bars, not a stack: the transcript's scroll view stays the
    /// inspector's own, so a line's edit field takes the cursor.
    private func transcript(_ note: StoredNote) -> some View {
        TranscriptView(runtime: runtime, noteID: note.header.id, editable: transcriptEditable(note.header, closed: runtime.ui.transcriptClosed),
                       markable: note.header.status == .ready && !note.header.isDraft)
            .safeAreaBar(edge: .top, spacing: 0) { SpeakerInsightsView(runtime: runtime, header: note.header).id(note.header.id) }
            .safeAreaBar(edge: .bottom, spacing: 0) { HighlightsView(runtime: runtime, header: note.header).id(note.header.id) }
            .safeAreaBar(edge: .top, spacing: 0) {
                if runtime.ui.find.open, runtime.ui.find.noteID == note.header.id { FindBar(find: runtime.ui.find) }
            }
    }
    /// Capture: the controls for a draft or the recording note, with each source's state; a recorded note's warnings and a copy
    /// of its audio that could not be saved; the live transcript's warning while it records.
    @ViewBuilder private func capture(_ note: StoredNote) -> some View {
        if note.header.isDraft || runtime.recording.lastID == note.header.id && runtime.recording.state != .idle {
            CaptureControls(runtime: runtime, library: library, visible: runtime.ui.windowOnScreen)
        } else {
            ForEach(noteWarnings(note.header.sources), id: \.self) { Text($0).font(.caption) }
            if let stopped = stops.last, stopped.id == note.header.id,
               let line = stopLine(stopped.read, endMs: note.header.endMs, quietMinutes: runtime.recording.config.live.quietStopMinutes) {
                Text(line).font(.caption).foregroundStyle(.secondary)
            }
            // A copy of the call's audio that could not be saved, with Try again once its audio is known kept (recording R47).
            if let folder = runtime.audioCopies.failed[note.header.id] {
                HStack(spacing: 12) {
                    Text(S.noteAudioCopyFailed(folder.name)).font(.caption)
                    if runtime.transcription.availability[note.header.id] == true {
                        Button(S.homeTryAgain()) { runtime.audioCopies.retry(note.header) }.font(.caption)
                    }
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
                ProgressLine(transcription: runtime.transcription, recorded: note.header.recorded)
            } else if note.header.status == .failed, let failure = note.body.error {
                let shown = failureText(failure.code)
                Text(shown.text)
                if shown.retry {
                    Button(S.notesActionRetry()) { act { try await runtime.transcription.coordinator.accept(id: note.header.id, purpose: .retry) } }
                }
            } else if note.header.status == .ready, !note.header.isDraft, runtime.transcription.availability[note.header.id] == true {
                // The user's changes to the transcript go with it, so the page asks first (note R20).
                Menu(S.noteRetranscribe()) {
                    ForEach([(S.noteLanguageAuto(), MeetingLanguage.auto), (S.noteLanguageRu(), .ru)], id: \.1) { label, language in
                        Button(label) {
                            let id = note.header.id, coordinator = runtime.transcription.coordinator
                            act {
                                try await transcribeAgain(id, saver: runtime.saver, store: runtime.recording.store, ui: runtime.ui,
                                                          ask: { await askToTranscribeAgain(NSApp.keyWindow) },
                                                          start: { try await coordinator.accept(id: id, purpose: .retranscribe(language)) })
                            }
                        }
                    }
                }
                .fixedSize()
                .disabled(runtime.ui.transcriptClosed.contains(note.header.id)) // one request at a time (note R20)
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
            catch { appLog.error("note-action-failed \((error as NSError).code, privacy: .public)"); runtime.ui.noteMessage = actionFailureText(error) }
        }
    }
}

/// Note R26: hands the find bar the transcript's lines as they change, and the filler words hidden (fillers R2), while the
/// page shows the note, its transcript shown or not; only this empty view reads them, so a live line lays out nothing else.
private struct FindFeed: View {
    let runtime: AppRuntime
    let noteID: String
    /// The page's note with the transcript's, which can follow it a moment later.
    struct Source: Equatable { let page: String; let note: String?; let lines: [NoteLine]; let fillers: [String]? }
    var body: some View {
        let model = runtime.transcription.transcript, fillers = runtime.appSettings.value.hideFillers ? runtime.fillerWords : nil
        Color.clear.accessibilityHidden(true)
            .onChange(of: Source(page: noteID, note: model.noteID, lines: model.lines, fillers: fillers), initial: true) { _, source in
                if source.note == source.page { runtime.ui.find.lines(source.lines, fillers: source.fillers, of: source.page) }
            }
    }
}

/// Puts the divider of the split it is in `first` points from the split's top, once the split has its height, so the side
/// after it starts the larger; from then on the divider is where the user leaves it, while that split shows.
private struct SplitStart: NSViewRepresentable {
    let first: CGFloat
    func makeNSView(context: Context) -> NSView { Probe(first: first) }
    func updateNSView(_ view: NSView, context: Context) {}
    final class Probe: NSView {
        let first: CGFloat
        private var placed = false
        init(first: CGFloat) { self.first = first; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            guard !placed, let split = sequence(first: superview, next: { $0?.superview }).lazy.compactMap({ $0 as? NSSplitView }).first,
                  split.bounds.height > first * 2 else { return }
            placed = true
            DispatchQueue.main.async { split.setPosition(self.first, ofDividerAt: 0) } // after this layout pass, never inside it
        }
    }
}

/// Its one view at `height`, or at its own smallest height when that is more, so a scroll view around it scrolls only then.
struct AtLeast: Layout {
    let height: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let smallest = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: 0)), height = max(height, smallest.height)
        return CGSize(width: subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: height)).width, height: height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The title, edited in place (note R18): click it and type; Return or clicking away saves, Esc puts it back, and a blank
/// title goes back to the one before. Rename in a list's menu opens the note with it being edited. What is typed is saved
/// into the note it was typed in, also when another note's page takes its place first.
private struct TitleField: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    let header: NoteHeader
    /// The field's words: the title from the first layout on, never empty until `onChange` sets it, as one render showed the
    /// title cut off at the bottom, the field kept at a shorter line than the title's.
    @State private var draft: String
    init(runtime: AppRuntime, library: NotesLibrary, header: NoteHeader) {
        self.runtime = runtime; self.library = library; self.header = header; _draft = State(initialValue: header.title)
    }
    /// The note being edited and its title when editing began, until the edit ends.
    @State private var editingID: String?
    @State private var before = ""
    /// The user changed the field's text while it was open, the same text pasted over itself included: committed, that text is
    /// theirs even when it reads as it did, so the mark of a title Delia gave goes (summary R27).
    @State private var typed = false
    @FocusState private var focused: Bool
    var body: some View {
        TextField(S.noteTitle(), text: $draft)
            .textFieldStyle(.plain).font(.title2.bold())
            .background(FieldEdits { if editingID != nil { typed = true } })
            .focused($focused)
            .onSubmit { focused = false }
            .onExitCommand { draft = before; typed = false; focused = false }
            .onChange(of: focused) {
                // While it is open, Quit can end it as Return would.
                if focused { editingID = header.id; before = header.title; typed = false; runtime.ui.openEdits["title"] = { commit() } } else { commit() }
            }
            .onChange(of: header.title) { if editingID == nil { draft = header.title } }
            .onChange(of: header.id, initial: true) { _, id in
                commit(); draft = header.title
                // A turn later, once the field is in its window, so the cursor is never asked for before it can go there.
                if library.takeTitleFocus(id) { Task { focused = true } }
            }
            // Rename on the note already open: its id does not change, so the request itself is watched too.
            .onChange(of: library.focusTitle) { _, id in if id == header.id, library.takeTitleFocus(header.id) { focused = true } }
            .accessibilityLabel(S.noteTitle())
            // The page going with the cursor in the title ends its edit as clicking away does, so no edit stays open whose field
            // is gone; SwiftUI tells no focus change to a view it removes.
            .onDisappear { commit() }
    }
    private func commit() {
        guard let id = editingID else { return }
        editingID = nil; runtime.ui.openEdits["title"] = nil
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines), edited = typed
        typed = false
        guard !library.isTrashed(id) else { return } // note R17: what was not saved of a note in the Trash is dropped
        guard !title.isEmpty, title != before || edited else { if id == header.id { draft = header.title }; return }
        if id == header.id { draft = title }
        let store = runtime.recording.store, ui = runtime.ui
        let saving = runtime.saver.change(of: id) { try await store.rename(id, to: title) }
        // A note that went to the Trash meanwhile failed nothing (note R17).
        Task { if await saving.value == nil, !library.isTrashed(id) { ui.noteMessage = S.noteChangeFailed() } }
    }
}

/// Tells `edited` of each change the user makes to the text of the field being edited in this view's window: AppKit posts one
/// for what is typed, pasted, cut or undone, the same text pasted over itself included, which a binding cannot tell from no
/// change, and none for text the app sets.
private struct FieldEdits: NSViewRepresentable {
    let edited: @MainActor () -> Void
    func makeNSView(context: Context) -> Probe { Probe(edited: edited) }
    func updateNSView(_ view: Probe, context: Context) { view.edited = edited }
    final class Probe: NSView {
        var edited: @MainActor () -> Void
        private var observer: NSObjectProtocol?
        init(edited: @escaping @MainActor () -> Void) {
            self.edited = edited
            super.init(frame: .zero)
            observer = NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: nil, queue: .main) { [weak self] note in
                nonisolated(unsafe) let note = note // delivered on the main queue (`queue: .main`)
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, let editor = note.object as? NSTextView, editor.isFieldEditor,
                          editor.window === window, window.firstResponder === editor else { return }
                    self.edited()
                }
            }
        }
        required init?(coder: NSCoder) { nil }
        isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

/// A note's Collection (collections R5), while the user has collections: None or one of them. A choice moves the note shown at
/// the choice at once; one refused shows what is saved again and says why.
private struct CollectionPick: View {
    let runtime: AppRuntime
    let id: String
    var body: some View {
        let collections = runtime.collections
        if !collections.list.isEmpty {
            Picker(S.notesCollection(), selection: Binding(get: { collections.of(id)?.id }, set: { chosen in
                let moving = collections.change(.move(note: id, collection: chosen)), ui = runtime.ui
                Task { if await !moving.value { ui.noteMessage = collections.message ?? S.noteChangeFailed() } }
            })) {
                Text(S.notesCollectionNone()).tag(String?.none)
                ForEach(collections.list) { Text($0.name).tag(Optional($0.id)) }
            }
            .fixedSize().font(.caption)
        }
    }
}

/// Note R27: More's Copy My notes and Copy transcript, each only while its part has text: My notes as typed in the editor, the
/// transcript while it shows a line. It reads the transcript's lines itself, so a live line evaluates no more than these items.
private struct CopyPartButtons: View {
    let runtime: AppRuntime
    let id: String
    let myNotes: String
    var body: some View {
        let model = runtime.transcription.transcript, fillers = runtime.appSettings.value.hideFillers ? runtime.fillerWords : nil
        let offers = copyOffers(myNotes: myNotes, lines: model.noteID == id ? model.lines : [], fillers: fillers)
        if offers.notes { Button(S.noteCopyNotes(), systemImage: "doc.on.doc") { copyFromMore(.myNotes, of: id, runtime: runtime) } }
        if offers.transcript { Button(S.noteCopyTranscript(), systemImage: "doc.on.doc") { copyFromMore(.transcript, of: id, runtime: runtime) } }
    }
}

/// Summary R27: More's Name the call, for a ready note with a saved summary: its name written again from that summary, whatever it
/// is now. It is a run of the note, so it is off while one goes on, and the summary's row shows it with Cancel.
private struct NameCallButton: View {
    let runtime: AppRuntime
    let header: NoteHeader
    var body: some View {
        if header.status == .ready, case .file(let file)? = runtime.noteSummary.file(header.id), file.summary != nil {
            Button(S.noteTitleWrite(), systemImage: "text.badge.star") { runtime.summaries.name(header.id) }
                .disabled(runtime.summaries.running[header.id] != nil).help(S.noteTitleWriteTip())
        }
    }
}

/// Move to Trash for notes, in a menu or the Notes list's bar: it asks nothing, and says why it is not offered while one of
/// them records or is written (note R17).
struct TrashButton: View {
    let library: NotesLibrary
    let headers: [NoteHeader]
    var body: some View {
        let refusal = headers.lazy.compactMap { library.trashRefusal($0) }.first
        Button(S.noteTrash(), systemImage: "trash") { library.trash(headers.map(\.id)) }
            .disabled(refusal != nil)
            .help(refusal ?? "")
    }
}

/// Recording R31: More's Delete audio, for a ready note while a WAV of it is in its folder. It asks nothing, as Move to Trash asks
/// nothing: Finder's Put Back brings the files back. It is off with Move to Trash's reason while a failed Stop holds the files.
struct DeleteAudioButton: View {
    let runtime: AppRuntime
    let header: NoteHeader
    var body: some View {
        if deleteAudioOffered(header, onDisk: runtime.ui.audioOnDisk[header.id] == true) {
            let refusal = deleteAudioRefusal(header.id, library: runtime.library)
            Button(S.playbackDeleteAudio(), systemImage: "waveform.slash") { deleteAudio(header.id, runtime: runtime) }
                .disabled(refusal != nil)
                .help(refusal ?? "")
        }
    }
}

/// Recording R31, note R17: why Delete audio moves nothing now: a failed Stop still holds the note's capture until the next
/// Record finishes it, as Move to Trash says; nil when it can go.
@MainActor func deleteAudioRefusal(_ id: String, library: NotesLibrary) -> String? { library.captureRetained(id) ? S.noteTrashSaving() : nil }

/// Recording R31: Delete audio is offered for a ready note while a WAV of it is in its folder, its whole audio or a file left.
func deleteAudioOffered(_ header: NoteHeader, onDisk: Bool) -> Bool { header.status == .ready && onDisk }

/// Recording R31: Delete audio of note `id`, clicked now. The player lets go of the note first, if it has it, so nothing plays or
/// holds its files; then the store moves each WAV in its folder to the Trash. Whether the audio is still kept reaches the notes
/// list, the player bar, Save clip… and Re-transcribe as after a sweep, and the page's player opens again over audio no move took.
/// While the page still shows the note, it says what happened, and VoiceOver hears it.
@MainActor @discardableResult func deleteAudio(_ id: String, runtime: AppRuntime) -> Task<Void, Never> {
    let store = runtime.recording.store, recording = runtime.recording, ui = runtime.ui, library = runtime.library
    let say = { (message: String) in
        guard library.selection == .note(id) else { return } // another page shows now
        ui.noteMessage = message
        ui.announce(message)
    }
    // Note R17: while a failed Stop holds the files they stay, and so does the player.
    if let refusal = deleteAudioRefusal(id, library: library) { say(refusal); return Task {} }
    if runtime.player.noteID == id { runtime.player.close() }
    return Task {
        let message: String?
        do {
            let result = try await store.trashAudio(id)
            ui.audioOnDisk[id] = result.left
            recording.retentionChanged([AudioAvailability(id: id, audioKept: result.kept)])
            if !result.failed.isEmpty { appLog.error("delete-audio-failed \(result.failed.map(\.rawValue).joined(separator: " "), privacy: .public)") }
            // Nothing there, as after a second click or files gone meanwhile, says nothing and takes away an earlier click's line.
            message = !result.failed.isEmpty ? S.playbackDeleteAudioFailedMac() : result.moved.isEmpty ? nil : S.playbackAudioDeletedMac()
        } catch {
            appLog.error("delete-audio-refused \((error as NSError).code, privacy: .public)")
            message = actionFailureText(error)
        }
        ui.audioDeletes[id, default: 0] += 1
        if let message { say(message) }
        else if library.selection == .note(id) { ui.noteMessage = "" } // what an earlier click said no longer holds
    }
}

/// The transcript shows `line` of note `noteID` at its top, opened first when it is hidden, and marks it; while the note's
/// recording is loaded, it plays from the line's start (playback R2). A highlight's time and a summary's do this (marks R3,
/// summary R22).
@MainActor func showLine(_ line: NoteLine, of noteID: String, shown: [NoteLine], runtime: AppRuntime) {
    runtime.ui.shownLine = (noteID, line.id)
    if runtime.ui.showTranscript, runtime.viewport.noteID == noteID { runtime.viewport.restore(.anchor(lineID: line.id, offset: 0), lines: shown) }
    else { runtime.viewport.keep(noteID, at: line); runtime.ui.showTranscript = true } // the transcript opens at the line
    if runtime.player.noteID == noteID, runtime.player.player != nil { runtime.player.playFrom(line.startMs) }
}

/// A ready note's transcript takes the user's speaker names and words (note R19, R20); while the note records or is
/// written the transcription builds it again, a draft has none, and while Transcribe Again is decided and admitted
/// (`closed`) it takes none either.
func transcriptEditable(_ header: NoteHeader, closed: Set<String> = []) -> Bool {
    header.status == .ready && !header.isDraft && !closed.contains(header.id)
}

/// Transcribe Again (note R20): one request per note at a time; the note's transcript is closed to changes until the run is
/// admitted or refused; a correction still open is saved first, as Return would, so Cancel or a refusal never loses it;
/// the changes already asked for are saved; and the note as saved, not the page's copy, decides whether to ask.
@MainActor func transcribeAgain(_ id: String, saver: NoteSaver, store: NoteStore, ui: UIState, ask: @MainActor () async -> Bool,
                                start: @MainActor () async throws -> Void) async throws {
    guard ui.transcriptClosed.insert(id).inserted else { return } // a request for this note is still deciding
    defer { ui.transcriptClosed.remove(id) }
    ui.openEdits["line " + id]?()
    await saver.flush()
    if try await store.load(id).body.edited == true, !(await ask()) { return }
    try await start()
}

/// Transcribe Again's question while the note holds the user's changes to its transcript (note R20), as a sheet on the
/// window: Write Again or Cancel.
@MainActor func askToTranscribeAgain(_ window: NSWindow?) async -> Bool {
    let alert = NSAlert()
    alert.messageText = S.noteRetranscribeAsk()
    alert.addButton(withTitle: S.noteRetranscribeAgain()).hasDestructiveAction = true
    alert.addButton(withTitle: S.noteCancel())
    let response = if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
    return response == .alertFirstButtonReturn
}

/// A note action's failure in one plain sentence: one the note's state no longer allows, as a second Transcribe Again for a
/// note already queued or being transcribed again (recording R32), says the note changed meanwhile.
func actionFailureText(_ error: any Error) -> String {
    switch error {
    case RunStoreError.invalidState, RunStoreError.stale: S.noteChanged()
    default: S.noteActionFailed()
    }
}

/// Export is offered for a ready note that was recorded: a draft has nothing but My notes yet.
func canExport(_ header: NoteHeader) -> Bool { header.status == .ready && !header.isDraft }

/// Note R25: the shown note's stop file as last read, by the note it was read for; a read the page moved on from, its task
/// cancelled as another note or status showed, changes nothing.
@MainActor @Observable final class StopLines {
    private(set) var last: (id: String, read: StopRead)?
    func load(_ id: String, _ read: @escaping @Sendable (String) async -> StopRead) async {
        let value = await read(id)
        guard !Task.isCancelled else { return }
        last = (id, value)
    }
}

/// The run's progress in words over its bar (note R24); while the call holds the queue, as its run stopped, that it is
/// paused during the call over a still bar (recording R45).
struct ProgressLine: View {
    let transcription: TranscriptionApp
    let recorded: [CaptureSource]
    var body: some View {
        let paused = transcription.callOn
        let value = paused ? nil : transcription.progress.value
        let text = progressText(value, recorded: recorded, paused: paused)
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
            if paused || value != nil { ProgressBar(value: value).accessibilityLabel(text).frame(maxWidth: 320) }
        }
    }
}

/// Note R24: a report's bar: a counting one is a progress bar, a still one is full, muted and skipped by screen readers; with
/// no report, as while paused during the call, a still one.
struct ProgressBar: View {
    let value: RunProgress?
    var body: some View {
        let bar = progressBar(value)
        ProgressView(value: bar.value, total: bar.total).tint(bar.still ? Color.secondary : nil).accessibilityHidden(bar.still)
    }
}

/// Note R24: a source's transcribed parts of all its parts, as the runner counts them; for a stage that counts nothing, or
/// no report, a still, full bar.
func progressBar(_ value: RunProgress?) -> (value: Double, total: Double, still: Bool) {
    guard let value, case .transcribing = value.stage, value.total > 0 else { return (1, 1, true) }
    return (Double(min(max(value.completed, 0), value.total)), Double(value.total), false)
}

/// `NoteRunner` numbers only the note's recorded sources, in `CaptureSource` order, so the source being transcribed is
/// named from them: with the microphone off, source 0 is the computer's sound.
private func transcribed(_ index: Int, recorded: [CaptureSource]) -> CaptureSource {
    let sources = CaptureSource.allCases.filter(recorded.contains)
    return sources.indices.contains(index) ? sources[index] : .microphone
}

/// The run's progress in words, or that it is paused during the call (recording R45).
func progressText(_ value: RunProgress?, recorded: [CaptureSource], paused: Bool = false) -> String {
    if paused { return S.notesStagePaused() }
    guard let value else { return S.notesStatusProcessing() }
    switch value.stage {
    case .transcribing(let index, _):
        let completed = String(value.completed), total = String(value.total)
        return transcribed(index, recorded: recorded) == .system ? S.notesStageSystem(completed, total) : S.notesStageMicrophone(completed, total)
    case .diarizing: return S.notesStageSpeakers()
    case .saving: return S.notesStageSaving()
    default: return S.notesStatusProcessing()
    }
}

/// Note R24: a stage's words with no count, so a line that shows them changes only when the stage does; nil before the
/// first stage.
func stageShort(_ value: RunProgress, recorded: [CaptureSource]) -> String? {
    switch value.stage {
    case .transcribing(let index, _): transcribed(index, recorded: recorded) == .system ? S.notesStageSystemShort() : S.notesStageMicrophoneShort()
    case .diarizing: S.notesStageSpeakers()
    case .saving: S.notesStageSaving()
    default: nil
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
