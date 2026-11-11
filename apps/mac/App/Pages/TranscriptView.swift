// The transcript with the follow rule (recording R34, R35): follow only from the bottom, keep the first visible line's
// time and offset while reading, "Jump to live" returns, the final transcript keeps the position by time. In a ready
// note the user names a speaker and fixes a line's words in place (note R19, R20).

import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import SwiftUI

struct TranscriptView: View {
    let runtime: AppRuntime
    let noteID: String
    /// A ready note's transcript takes the user's changes; while it records or is written, the transcription builds it.
    var editable = false
    /// The line whose speaker label shows the name field, and the line whose words are being edited, with their text.
    @State private var naming: String?
    @State private var editingLine: String?
    @State private var lineText = ""
    @FocusState private var lineFocused: Bool
    /// The AppKit scroll view the transcript is hosted in; restores scroll it directly.
    @State private var scroller = Scroller()
    /// Between this view's appearance and its disappearance: a window can briefly hold both the inline and the
    /// inspector transcript, and the one taken down reports geometry that is not the reader's place.
    @State private var shown = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var model: TranscriptModel { runtime.transcription.transcript }
    /// A transcript that disappeared, or whose note is no longer the selection, is being taken down: its geometry is not
    /// the reader's place.
    private var current: Bool { shown && runtime.library.selection == .note(noteID) }
    private var viewport: TranscriptViewport { runtime.viewport }

    var body: some View {
        let names = Dictionary(model.speakers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Read here, so a restore re-renders the rows and every one measures again with the new generation.
        let generation = viewport.restoreGeneration, openGeneration = viewport.openGeneration
        ScrollView {
            // The named space is the content's own, so row frames do not move with the scroll offset.
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(model.lines, id: \.id) { line in
                    let speaker = names[line.speaker]
                    HStack(alignment: .top, spacing: 8) {
                        Text(clockText(line.startMs)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            speakerLabel(line, speaker)
                            words(line, speaker)
                        }
                    }
                    // One element: VoiceOver reads the time, the speaker and the words, which a selectable text would
                    // otherwise leave out of a combined row; its actions name the speaker or edit the words. The field
                    // being edited is its own element.
                    .accessibilityElement(children: editingLine == line.id ? .contain : .ignore)
                    .accessibilityLabel(clockText(line.startMs) + ", " + (speaker?.name ?? line.speaker) + ", " + line.text)
                    .accessibilityActions {
                        if editable {
                            Button(S.noteSpeakerRename()) { naming = line.id }
                            Button(S.noteLineEdit()) { beginEdit(line) }
                        }
                    }
                    .id(line.id)
                    .onGeometryChange(for: RowMeasure.self) { RowMeasure(frame: $0.frame(in: .named("transcript")), generation: generation, opened: openGeneration) } action: {
                        viewport.rowFrame(line.id, $0.frame)
                    }
                }
                if model.lines.isEmpty { Text(S.notesNoSpeech()).foregroundStyle(.secondary) }
            }
            .padding()
            .background(ScrollViewProbe(scroller: scroller))
            .coordinateSpace(name: "transcript")
            .onGeometryChange(for: ContentMeasure.self) { ContentMeasure(height: $0.size.height, opened: openGeneration) } action: {
                if current { viewport.viewport(viewport.visible, contentHeight: $0.height) }
            }
        }
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
            scroller.seen(rect.minY)
            guard current else { return }
            viewport.scroll = scroller.request // the view reporting geometry is the one on screen
            if let target = scroller.target, abs(rect.minY - target) <= 1 { viewport.applied(at: rect.minY); scroller.target = nil }
            viewport.viewport(rect, contentHeight: viewport.contentHeight); publishAnchor()
        }
        .onChange(of: model.followRevision) { viewport.restore(model.follow, lines: model.lines) }
        .onChange(of: model.lines.map(\.id)) { viewport.lines(model.lines) }
        // No animation: the reader's place moves only as far as it must, which also honours Reduce Motion.
        .safeAreaInset(edge: .bottom) {
            if !viewport.atBottom, runtime.feed.summary?.noteID == noteID {
                Button(S.notesJumpToLive()) { viewport.restore(.bottom, lines: model.lines) }.padding(8)
            }
        }
        .onAppear { shown = true; viewport.scroll = scroller.request; viewport.open(noteID, lines: model.lines) }
        .onDisappear { shown = false }
        .onChange(of: noteID) { naming = nil; editingLine = nil; viewport.open(noteID, lines: model.lines) }
        .onChange(of: lineFocused) { if !lineFocused { commitLine() } }
        // Transcribe Again or a new run takes the transcript: an edit still open goes unsaved, as the store would refuse it.
        .onChange(of: editable) { if !editable { naming = nil; editingLine = nil } }
    }
    /// The speaker's name in the note's colour; in a ready note a click offers Rename speaker, a small field that Return
    /// saves, for this note only. Cleared, it goes back to the name Delia gives by itself (note R19).
    @ViewBuilder private func speakerLabel(_ line: NoteLine, _ speaker: NoteSpeaker?) -> some View {
        let label = Text(speaker?.name ?? line.speaker).font(.caption).bold().foregroundStyle(speakerColour(speaker?.color ?? 0))
        if editable, let speaker {
            Button { naming = line.id } label: { label }
                .buttonStyle(.plain).help(S.noteSpeakerRename())
                .popover(isPresented: Binding(get: { naming == line.id }, set: { if !$0 { naming = nil } }), arrowEdge: .bottom) {
                    SpeakerNameField(speaker: speaker) { name in
                        naming = nil
                        let id = noteID, store = runtime.recording.store
                        if name != speaker.name { change { try await store.renameSpeaker(id, speaker: speaker.id, to: name) } }
                    }
                }
        } else { label }
    }
    /// The words: in a ready note, a double-click or Edit text in the right-click menu edits them in place; Return or
    /// clicking away saves, Esc cancels, and a blank result keeps the old words (note R20). Elsewhere they are selectable.
    @ViewBuilder private func words(_ line: NoteLine, _ speaker: NoteSpeaker?) -> some View {
        if editingLine == line.id {
            let mode = scheme == .dark ? runtime.mascot.colours.tokens.dark : runtime.mascot.colours.tokens.light
            // A field on the editor's own surface, as My notes is, so it shows the words are being edited.
            TextField(S.noteLineEdit(), text: $lineText, axis: .vertical)
                .textFieldStyle(.plain).focused($lineFocused)
                .padding(4).background(hexColor(mode.surface), in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(hexColor(contrast == .increased ? mode.text : mode.accent)) }
                .onSubmit { lineFocused = false }
                .onExitCommand { editingLine = nil }
                .onAppear { lineFocused = true }
        } else if editable {
            Text(line.text)
                .onTapGesture(count: 2) { beginEdit(line) }
                .contextMenu {
                    Button(S.noteLineEdit()) { beginEdit(line) }
                    if speaker != nil { Button(S.noteSpeakerRename()) { naming = line.id } }
                }
        } else {
            Text(line.text).textSelection(.enabled)
        }
    }
    private func beginEdit(_ line: NoteLine) { lineText = line.text; editingLine = line.id }
    private func commitLine() {
        guard let id = editingLine else { return }
        editingLine = nil
        let text = lineText.trimmingCharacters(in: .whitespacesAndNewlines), note = noteID, store = runtime.recording.store
        guard !text.isEmpty, model.lines.first(where: { $0.id == id })?.text != text else { return }
        change { try await store.editLine(note, line: id, text: text) }
    }
    /// One change of the user's, saved in the note saver's chain and shown in place, with the stamp taken before its save,
    /// so the reader stays where they are; a failure says so on the page.
    private func change(_ write: @escaping @MainActor () async throws -> StoredNote) {
        guard let stamp = model.stamp(noteID) else { return }
        let saver = runtime.saver, ui = runtime.ui, model = model
        Task {
            if let saved = await saver.change(write).value { model.edited(saved, stamp: stamp) } else { ui.noteMessage = S.noteChangeFailed() }
        }
    }
    /// The AppKit scroll view SwiftUI hosts the transcript in. A restore scrolls it directly: a SwiftUI scroll position
    /// asked for while the rows move can be dropped, and its own write-back can move the view.
    @MainActor final class Scroller {
        weak var view: NSScrollView?
        /// The y asked for last, until the view's geometry arrives there (the bottom has none).
        var target: CGFloat?
        /// The clip view's bounds origin minus SwiftUI's visible y, both read at the same geometry: the insets between
        /// the two coordinate spaces.
        private var inset: CGFloat = 0
        func seen(_ visibleY: CGFloat) { if let clip = view?.contentView { inset = clip.bounds.minY - visibleY } }
        /// Scrolls to `y` once the layout that asked for it is done, so the content has its new height.
        func request(_ y: CGFloat) {
            target = y == .greatestFiniteMagnitude ? nil : y
            DispatchQueue.main.async { [weak self] in self?.scroll(to: y) }
        }
        /// Scrolls so the visible rect starts at `y` in the content's own space, kept within the content.
        private func scroll(to y: CGFloat) {
            guard let view else { return }
            let clip = view.contentView
            // The bottom: past the content's end, which the clip view brings back to its last position.
            let bottom = view.documentView?.frame.height ?? 0
            let wanted = NSRect(origin: NSPoint(x: clip.bounds.minX, y: y == .greatestFiniteMagnitude ? bottom : y + inset), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
            view.reflectScrolledClipView(clip)
        }
    }
    /// An empty view inside the scroll content that hands its enclosing AppKit scroll view to the scroller.
    private struct ScrollViewProbe: NSViewRepresentable {
        let scroller: Scroller
        func makeNSView(context: Context) -> Probe { let probe = Probe(); probe.scroller = scroller; return probe }
        func updateNSView(_ probe: Probe, context: Context) { probe.scroller = scroller; probe.report() }
        final class Probe: NSView {
            weak var scroller: Scroller?
            override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); report() }
            func report() { if let found = enclosingScrollView { scroller?.view = found } }
        }
    }
    /// A row's frame plus the restore and open generations, so a restore or an open re-measures unchanged rows too.
    private struct RowMeasure: Equatable { var frame: CGRect; var generation: Int; var opened: Int }
    /// The content's height plus the open generation, so an open measures it again.
    private struct ContentMeasure: Equatable { var height: CGFloat; var opened: Int }
    /// The publisher snapshots these right before `apply` (plan 3): the bottom state and the first visible line.
    private func publishAnchor() {
        runtime.transcription.atBottom = viewport.atBottom
        runtime.transcription.anchor = viewport.anchor
    }
    /// The note file's colour index over the brand tokens that pass contrast in both modes (docs/brand/colours.md);
    /// with Increase Contrast every name is in the text colour, still told apart by the name itself.
    private func speakerColour(_ index: Int) -> Color {
        let mode = scheme == .dark ? runtime.mascot.colours.tokens.dark : runtime.mascot.colours.tokens.light
        guard contrast != .increased else { return hexColor(mode.text) }
        let palette = [mode.accent, mode.success, mode.recording, mode.muted, mode.text]
        return hexColor(palette[((index % palette.count) + palette.count) % palette.count])
    }
}

/// Rename speaker's field: Return saves the name typed, or, when it is empty, the name Delia gives by itself; Esc or a
/// click outside closes it unsaved.
private struct SpeakerNameField: View {
    let speaker: NoteSpeaker
    let save: (String) -> Void
    @State private var name = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(S.noteSpeakerName(), text: $name)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit {
                    let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    save(typed.isEmpty ? automaticSpeakerName(speaker.id) : typed)
                }
            Text(S.noteSpeakerHint(automaticSpeakerName(speaker.id))).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 240).padding(12)
        .onAppear { name = speaker.name; focused = true }
    }
}

/// The name Delia gives a speaker by itself (recording R18): Me, Others, or Person and the speaker's number.
func automaticSpeakerName(_ id: String) -> String {
    switch id {
    case "me": S.notesSpeakerMe()
    case "others": S.notesSpeakerOthers()
    default: id.first == "p" ? Int(id.dropFirst()).map { S.notesSpeakerPerson(String($0)) } ?? id : id
    }
}
