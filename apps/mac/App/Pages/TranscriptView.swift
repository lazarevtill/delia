// The transcript with the follow rule (recording R34, R35): follow only from the bottom, keep the first visible line's
// time and offset while reading, "Jump to live" returns, the final transcript keeps the position by time. In a ready
// note the user names a speaker and fixes a line's words in place (note R19, R20), gives a speaker a name a summary engine
// suggested with a click (summary R23), makes two speakers one (note R19), and highlights a line (marks R2). The lines one
// speaker says in a row read as one turn, in paragraphs (note R28). While Hide filler words is on, each line
// is shown without its filler words and a line of nothing else is left out (fillers R2); an edit takes the saved words.
// While the find bar is open, its matches are marked in the words shown, the current one apart, and the current one is
// brought into view (note R26).

import AppKit
import DeliaCore
import DeliaNotes
import DeliaStore
import SwiftUI

extension AppRuntime {
    /// Share a single preparation of the selected lines across the transcript, highlights, clips and citations.
    var transcriptDisplay: TranscriptDisplay {
        transcription.transcript.display(fillers: appSettings.value.hideFillers ? fillerWords : nil,
                                         paragraphChars: library.paragraphChars)
    }
}

struct TranscriptView: View {
    let runtime: AppRuntime
    let noteID: String
    /// A ready note's transcript takes the user's changes; while it records or is written, the transcription builds it.
    var editable = false
    /// A ready note's lines are highlighted with their star (marks R2).
    var markable = false
    /// The line whose speaker label shows the name field, and the line whose words are being edited. Each row takes only
    /// whether it is that line, so a change lays out that row alone and the reader's place stays.
    @State private var naming: String?
    @State private var editingLine: String?
    /// The words typed in the open edit, kept as they are typed without laying anything out, so it can be finished from
    /// outside the row (`UIState.openEdits`).
    @State private var typed = Typed()
    final class Typed { var text = "" }
    /// The AppKit scroll view the transcript is hosted in; restores scroll it directly.
    @State private var scroller = Scroller()
    /// The reader's place as last taken at a change of Hide filler words: kept through a change that leaves no line to show,
    /// as an empty view is no place the reader chose (fillers R2), and forgotten at a line's edit and at a new transcript.
    @State private var held = Held()
    final class Held { var place: (atBottom: Bool, first: String, offset: Double)? }
    /// Note R26: the line of the match being brought into view, until it is placed from that line's words as laid out now
    /// (`measured`, a measurement of them since the reveal began); then the reveal is over and later geometry moves nothing.
    @State private var revealing = Revealing()
    /// `asked`: the restore the reveal's last placement asked, so a find left with no match ends only its own.
    final class Revealing { var line: String?; var measured = false; var asked: FollowAction? }
    /// Bumped by each reveal, so the current match's line measures its words again, also where they did not move (note R26).
    @State private var revealed = 0
    /// Between this view's appearance and its disappearance: a window can briefly hold both the inline and the
    /// inspector transcript, and the one taken down reports geometry that is not the reader's place.
    @State private var shown = false
    @State private var attached = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var model: TranscriptModel { runtime.transcription.transcript }
    /// A transcript that disappeared, or whose note is no longer the selection, is being taken down: its geometry is not
    /// the reader's place.
    private var current: Bool { shown && scroller.noteID == noteID && scroller.shows(runtime) }
    private var viewport: TranscriptViewport { runtime.viewport }
    var body: some View {
        let names = Dictionary(model.speakers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mode = scheme == .dark ? runtime.mascot.colours.tokens.dark : runtime.mascot.colours.tokens.light
        let field = hexColor(mode.surface), outline = hexColor(contrast == .increased ? mode.text : mode.accent)
        let box = typed
        let actions = LineActions(edit: { id in if editingLine != id { finishOpenEdit() }; keepingPlace { editingLine = id } }, end: endEdit, typed: { (text: String) in box.text = text },
                                  name: { naming = $0 }, rename: renameSpeaker, merge: mergeSpeakers, undoMerge: undoMerge,
                                  register: { [ui = runtime.ui, noteID] kind, finish in ui.openEdits[kind + " " + noteID] = finish },
                                  play: { [player = runtime.player] in player.playFrom($0) }, choose: { [player = runtime.player] in player.toggleClip($0) },
                                  mark: { [marks = runtime.marks, noteID] in marks.toggle(noteID, $0) },
                                  words: { [viewport = runtime.viewport, revealing] id, frame in
                                      guard current else { return }
                                      viewport.wordsFrame(id, frame)
                                      // The words of the line being revealed, as laid out now: the match is placed in them (note R26).
                                      if revealing.line == id { revealing.measured = true; DispatchQueue.main.async { placeMatch() } }
                                  })
        // While the note's recording is loaded, a line's time plays from it, the line heard is marked and lines are chosen for a
        // clip (playback R2, R4); the player's state is the shown note's only, as transcripts share line ids.
        let player = runtime.player, playable = player.noteID == noteID && player.player != nil
        // With no line heard, the line a time showed is marked (summary R22).
        let shownLine = runtime.ui.shownLine.flatMap { $0.note == noteID ? $0.line : nil }
        let heard = (playable ? player.heard : nil) ?? shownLine, chosen = playable ? player.clip : []
        // Read here, so a restore re-renders the rows and every one measures again with the new generation.
        let generation = viewport.restoreGeneration, openGeneration = viewport.openGeneration
        let rows = runtime.transcriptDisplay, lines = rows.lines
        // The lines highlighted, by id and start; none while the marks are not read, so no star shows (marks R2).
        let starred = markable ? runtime.marks.starred(noteID) : nil
        let suggestions = editable ? firstLineSuggestions(lines) : [:]
        let merged = editable ? runtime.ui.merged.flatMap { $0.note == noteID ? $0 : nil } : nil
        // The find bar's matches in this note's words, none while it is closed (note R26).
        let find = runtime.ui.find, found = find.noteID == noteID ? find.marks : [:], currentLine = find.noteID == noteID ? find.current?.line : nil
        let brand = runtime.mascot.colours.tokens.brand
        let tint = FindTint(match: hexColor(brand.peach), current: hexColor(brand.coral), text: hexColor(brand.eyes))
        ScrollView {
            // The named space is the content's own, so row frames do not move with the scroll offset.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.enumerated(), id: \.element.id) { index, line in
                    let start = rows.starts[index], speaker = names[line.speaker]
                    LineRow(line: line, start: start, shown: rows.words[index], speaker: speaker, colour: speakerColour(speaker?.color ?? 0),
                            others: naming == line.id ? model.speakers.filter { $0.id != line.speaker } : [], merged: merged?.line == line.id ? merged?.merge : nil, editable: editable,
                            editing: editingLine == line.id, naming: naming == line.id, playable: playable, heard: heard == line.id,
                            chosen: chosen.contains(line.id), marked: starred.map { $0.contains(markKey(line.id, line.startMs)) },
                            suggestion: suggestions[line.id], found: found[line.id], opened: found[line.id] == nil ? 0 : openGeneration,
                            revealed: currentLine == line.id ? revealed : 0, tint: tint,
                            field: field, outline: outline, actions: actions)
                        .equatable()
                        .id(line.id)
                        .onGeometryChange(for: RowMeasure.self) { RowMeasure(frame: $0.frame(in: .named("transcript")), generation: generation, opened: openGeneration) } action: {
                            if current { viewport.rowFrame(line.id, $0.frame) }
                        }
                        // Outside the measured frame, so the reader's place in a line stays when it comes to start a paragraph.
                        .padding(.top, index == 0 ? 0 : start == .turn ? 14 : start == .paragraph ? 8 : 2)
                }
                if model.lines.isEmpty { Text(S.notesNoSpeech()).foregroundStyle(.secondary) }
            }
            .padding()
            .background(ScrollViewProbe(scroller: scroller, attached: $attached))
            .coordinateSpace(name: "transcript")
            .onGeometryChange(for: ContentMeasure.self) { ContentMeasure(height: $0.size.height, opened: openGeneration) } action: {
                if current { viewport.viewport(viewport.visible, contentHeight: $0.height); publishAnchor() }
            }
        }
        .onScrollGeometryChange(for: ScrollMeasure.self) {
            ScrollMeasure(rect: unobscured($0.visibleRect, top: $0.contentInsets.top), height: $0.containerSize.height, opened: openGeneration)
        } action: { _, measure in
            guard current else { return }
            let rect = measure.rect
            scroller.seen(rect.minY)
            // Open Speaker insights take at most half the transcript's height (insights R2).
            if runtime.ui.transcriptHeight != measure.height { runtime.ui.transcriptHeight = measure.height }
            if let target = scroller.target, abs(rect.minY - target) <= 1 { viewport.applied(at: rect.minY); scroller.target = nil }
            viewport.viewport(rect, contentHeight: viewport.contentHeight); publishAnchor()
        }
        // A new transcript, as Transcribe Again's, whose ids can stand for other times, forgets the place kept for the switch.
        .onChange(of: model.followRevision) {
            guard current else { return }
            held.place = nil; revealing.line = nil // a reveal still open gives way to this restore (note R26)
            if runtime.ui.merged?.note == noteID { runtime.ui.merged = nil } // its speakers are gone (note R19)
            if runtime.player.noteID == noteID { runtime.player.clearClip() } // a new transcript chooses no line for a clip (playback R4)
            viewport.restore(shownFollow(model.follow, shown: lines, all: model.lines), lines: lines)
        }
        .onChange(of: DisplayChange(ids: rows.ids, hide: runtime.appSettings.value.hideFillers)) { old, new in
            guard current else { return }
            // Read the place before pruning. A row that goes gives the next one its top, and comes
            // back at its own top if the switch hid every row (fillers R2).
            if old.hide != new.hide, let first = viewport.firstVisibleID {
                let frame = new.ids.contains(first) ? viewport.frames[first] : nil
                held.place = (viewport.followsLive, first, frame.map { Double(viewport.visible.minY - $0.minY) } ?? 0)
            }
            if old.ids != new.ids {
                viewport.lines(lines)
                // A line chosen for a clip that leaves the transcript is no longer chosen (playback R4).
                if runtime.player.noteID == noteID { runtime.player.keepClip(Set(new.ids)) }
            }
            guard old.hide != new.hide else { return }
            viewport.relaidOut()
            // The lazy stack moves the row after layout. An intervening edit or replacement forgets this place.
            DispatchQueue.main.async {
                if let place = held.place { restorePlace(atBottom: place.atBottom, first: place.first, offset: place.offset, relaid: true) }
            }
        }
        // No animation: the reader's place moves only as far as it must, which also honours Reduce Motion.
        .safeAreaInset(edge: .bottom) {
            if !viewport.followsLive, runtime.feed.summary?.noteID == noteID {
                Button(S.notesJumpToLive()) {
                    viewport.restore(.bottom, lines: lines)
                    publishAnchor() // a new line can arrive before AppKit finishes scrolling
                }.padding(8)
            }
        }
        // A view made again, as the transcript moving between the inspector and the page, keeps the reader's place: it shows a
        // match only for a find no view has shown yet (note R26).
        .onAppear { shown = true }
        // SwiftUI can briefly make an inline transcript while measuring an inspector. That
        // view appears and disappears without ever acquiring a window. It must not take the
        // scroller or the reader's place from the transcript that actually reached the window.
        .onChange(of: shown && attached, initial: true) {
            guard shown && attached else { return }
            scroller.noteID = noteID; wire(); viewport.open(noteID, lines: lines)
            DispatchQueue.main.async { if find.revealRequests != find.servedReveal { revealMatch() } }
        }
        // After the layout this change brings, as the find bar showing, so the view's geometry is the one the reader sees.
        .onChange(of: find.revealRequests) { DispatchQueue.main.async { revealMatch() } }
        .onDisappear {
            if viewport.owner === scroller { runtime.ui.openEdits["line " + noteID] = nil }
            shown = false; scroller.cancel(); scroller.noteID = nil; scroller.landed = { _, _ in }
        }
        .onChange(of: noteID) { old, _ in
            guard viewport.owner === scroller else { return }
            runtime.ui.openEdits["line " + old] = nil; naming = nil; editingLine = nil; held.place = nil; scroller.noteID = noteID
            viewport.open(noteID, lines: lines)
        }
        // While an edit is open, Transcribe Again can finish it first.
        .onChange(of: editingLine, initial: true) {
            if editingLine == nil { runtime.ui.openEdits["line " + noteID] = nil } else { runtime.ui.openEdits["line " + noteID] = { finishOpenEdit() } }
        }
        // Transcribe Again or a new run takes the transcript: an edit still open goes unsaved, as the store would refuse it.
        .onChange(of: editable) { if !editable { naming = nil; editingLine = nil } }
    }
    /// Note R26: the current match brought to the middle of the transcript when the bars over it or the view's edge hide it,
    /// through the viewport's own restore; the focus stays where it is. Its line measures its words again, and the match is
    /// placed at once by the best geometry there is, then again at each new measurement of those words, until it is placed
    /// from them as laid out now; from then on the reader scrolls freely.
    private func revealMatch() {
        let find = runtime.ui.find
        revealing.line = nil; revealing.measured = false
        guard current, find.open, find.noteID == noteID else { return }
        find.servedReveal = find.revealRequests
        guard let match = find.current else {
            // No match, as a text that finds nothing or a field cleared: the find's own restore still under way is over.
            if let asked = revealing.asked, viewport.pending == asked { viewport.cancel() }
            return
        }
        revealing.line = match.line; revealed += 1
        placeMatch()
    }
    /// The match's place is where its line's words lay it out at their measured width; until the line's row is laid out, its
    /// share of the row's last frame, and with no frame, the row reached first. Worked out for the current match only.
    private func placeMatch() {
        let find = runtime.ui.find, rows = runtime.transcriptDisplay
        guard current, find.open, find.noteID == noteID, let match = find.current, match.line == revealing.line,
              let index = rows.ids.firstIndex(of: match.line) else { revealing.line = nil; return }
        let words = rows.words[index]
        let visible = viewport.visibleNow, frame = viewport.frames[match.line]
        let text = frame == nil ? nil : viewport.wordsFrames[match.line].flatMap { $0.width > 0 ? $0 : nil }
        // The match's top and height in the content's space.
        let place: (y: CGFloat, height: CGFloat)? = frame.map { frame in
            if let text {
                let rect = findMatchRect(words, match.range, width: text.width)
                return (text.minY + rect.minY, max(rect.height, 1))
            }
            return (frame.minY + frame.height * CGFloat(match.range.lowerBound) / CGFloat(max(1, words.unicodeScalars.count)), 1)
        }
        // Done once placed from the words as laid out now; a line that shows no marked words, as one being edited, measures
        // none, so its first placement is its last.
        let drawn = editingLine != match.line && !(find.marks[match.line]?.marks(over: words).isEmpty ?? true)
        if (revealing.measured && text != nil) || !drawn { revealing.line = nil }
        // In view already: a restore still under way, as one to the match before, is over (its scroll queued does nothing).
        if let place, visible.height > 0, place.y >= visible.minY, place.y + place.height <= visible.maxY { viewport.cancel(); return }
        // Before the view's first geometry, as when Find… shows the transcript, the transcript's own height stands in.
        let height = visible.height > 0 ? visible.height : CGFloat(runtime.ui.transcriptHeight)
        let offset = place.map { $0.y + $0.height / 2 - (frame?.minY ?? 0) } ?? 0
        let action = FollowAction.anchor(lineID: match.line, offset: Double(offset - height / 2))
        revealing.asked = action
        viewport.restore(action, lines: rows.lines)
    }
    /// Summary R23: by line id, the name suggested for a speaker, on the first of `lines` that speaker says.
    private func firstLineSuggestions(_ lines: [NoteLine]) -> [String: String] {
        var left = suggestedSpeakerNames(runtime, noteID, model.speakers), byLine: [String: String] = [:]
        for line in lines {
            if left.isEmpty { break }
            if let name = left.removeValue(forKey: line.speaker) { byLine[line.id] = name }
        }
        return byLine
    }
    /// The edit of `line` ended with `typed` (note R20): saved when it holds words that changed; a blank result keeps the
    /// old words.
    private func endEdit(_ line: NoteLine, _ typed: String) {
        guard editingLine == line.id else { return }
        keepingPlace { editingLine = nil }
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines), note = noteID, store = runtime.recording.store
        guard !text.isEmpty, text != line.text else { return }
        held.place = nil // the place kept for the switch is from before the edit
        change { try await store.editLine(note, line: line.id, text: text) }
    }
    /// The open edit ends as Return would end it, with the words typed so far.
    private func finishOpenEdit() {
        guard let id = editingLine, let line = model.lines.first(where: { $0.id == id }) else { return }
        endEdit(line, typed.text)
    }
    /// The name saved in Rename speaker's field (note R19).
    private func renameSpeaker(_ speaker: NoteSpeaker, _ name: String) {
        naming = nil
        let note = noteID, store = runtime.recording.store
        if name != speaker.name { change { try await store.renameSpeaker(note, speaker: speaker.id, to: name) } }
    }
    /// Same person as…: every line of `speaker`, whose name field `line` shows, is the other's (note R19). What was typed as the
    /// name is dropped, as the other's stays.
    private func mergeSpeakers(_ speaker: NoteSpeaker, _ into: String, _ line: String) {
        naming = nil
        let note = noteID, store = runtime.recording.store, ui = runtime.ui, library = runtime.library
        change {
            let (saved, merge) = try await store.mergeSpeakers(note, from: speaker.id, into: into, automatic: namedByDelia)
            if library.selection == .note(note) { ui.merged = (note, line, merge); ui.announce(mergedText(merge)) }
            return saved
        }
    }
    /// Undo of the last merge, taken at the click; one that could not be saved can be undone again (note R19).
    private func undoMerge() {
        guard let last = runtime.ui.merged else { return }
        let store = runtime.recording.store, ui = runtime.ui, library = runtime.library
        ui.merged = nil
        change {
            do { return try await store.unmergeSpeakers(last.note, last.merge) } catch {
                if !(error is NoteFileError), ui.merged == nil, library.selection == .note(last.note) { ui.merged = last }
                throw error
            }
        }
    }
    /// One change of the user's, saved in the note saver's chain and shown in place, with the stamp taken before its save,
    /// so the reader stays where they are; a failure says so on the page.
    private func change(_ write: @escaping @MainActor () async throws -> StoredNote) {
        guard let stamp = model.stamp(noteID) else { return }
        let note = noteID, saving = runtime.saver.change(of: note, transcript: true, write), ui = runtime.ui, model = model, library = runtime.library
        Task {
            if let saved = await saving.value { keepingPlace { model.edited(saved, stamp: stamp) } }
            else if !library.isTrashed(note) { ui.noteMessage = S.noteChangeFailed() } // a note in the Trash failed nothing (note R17)
        }
    }
    /// A row's height changes in place, as an edit opens or closes or its words or name change: the lazy stack can place the
    /// rows above again from estimates, so the reader's first visible line and offset, taken before the change, are restored
    /// after it. By the line's id, not its time: these changes keep every id, and two lines can start at the same time.
    /// Only the rows in view measure again.
    private func keepingPlace(_ change: () -> Void) {
        let atBottom = viewport.followsLive, first = viewport.firstVisibleID
        let offset = first.flatMap { viewport.frames[$0] }.map { Double(viewport.visible.minY - $0.minY) }
        change(); viewport.relaidInPlace()
        restorePlace(atBottom: atBottom, first: first, offset: offset)
    }
    /// The reader's place from before a change, restored among the lines shown after it: a line no longer shown, as one
    /// edited down to filler words, gives its place to the nearest one shown (fillers R2). `relaid`: after Hide filler words'
    /// new layout (`TranscriptViewport.relaidOut`).
    private func restorePlace(atBottom: Bool, first: String?, offset: Double?, relaid: Bool = false) {
        guard current else { return }
        let lines = runtime.transcriptDisplay.lines
        if atBottom { viewport.restore(.bottom, lines: lines) }
        else if let first, let offset { viewport.restore(shownFollow(.anchor(lineID: first, offset: offset), shown: lines, all: model.lines), lines: lines, relaid: relaid) }
    }
    /// The AppKit scroll view SwiftUI hosts the transcript in. A restore scrolls it directly: a SwiftUI scroll position
    /// asked for while the rows move can be dropped, and its own write-back can move the view.
    @MainActor final class Scroller {
        weak var view: NSScrollView?
        /// The note of the view this scroller belongs to, while that view shows; nil once it goes.
        var noteID: String?
        /// That view is the one shown: it shows and its note is the selection.
        func shows(_ runtime: AppRuntime) -> Bool {
            guard let noteID, runtime.viewport.owner === self, runtime.viewport.noteID == noteID else { return false }
            return runtime.library.selection == .note(noteID)
        }
        #if DEBUG
        init() { transcriptScrollerMade?(self) }
        #endif
        /// The y asked for last, until the view's geometry arrives there (the bottom has none).
        var target: CGFloat?
        /// The clip view's bounds origin minus SwiftUI's visible y, both read at the same geometry: the insets between
        /// the two coordinate spaces.
        private var inset: CGFloat = 0
        /// SwiftUI's visible y, the view's place in the viewport's space: at the last geometry, moved with each scroll run since.
        private var seenY: CGFloat = 0
        func seen(_ visibleY: CGFloat) { if let clip = view?.contentView { inset = clip.bounds.minY - visibleY; seenY = visibleY } }
        /// Each request numbered: a scroll queued runs only while it is still the newest one asked and not dropped.
        private var asked = 0
        /// Scrolls to `y` once the layout that asked for it is done, so the content has its new height.
        func request(_ y: CGFloat) {
            target = y == .greatestFiniteMagnitude ? nil : y
            asked += 1
            DispatchQueue.main.async { [weak self, number = asked] in if self?.asked == number { self?.scroll(to: y) } }
        }
        /// The scrolls asked that have not run yet do nothing.
        func cancel() { asked += 1; target = nil }
        /// Told of each scroll it runs to a y: the y asked and, in the same space, the one the scroll view stopped at, the y asked
        /// when it got there.
        var landed: (CGFloat, CGFloat) -> Void = { _, _ in }
        /// Scrolls so the visible rect starts at `y` in the content's own space, kept within the content.
        private func scroll(to y: CGFloat) {
            guard let view else { return }
            let clip = view.contentView
            // The bottom: past the content's end, which the clip view brings back to its last position.
            let bottom = view.documentView?.frame.height ?? 0
            let wanted = NSRect(origin: NSPoint(x: clip.bounds.minX, y: y == .greatestFiniteMagnitude ? bottom : y + inset), size: clip.bounds.size)
            let before = clip.bounds.minY, origin = clip.constrainBoundsRect(wanted).origin
            clip.scroll(to: origin)
            view.reflectScrolledClipView(clip)
            // The view's y moves as far as the clip moved, kept in step until the next geometry says where it is, which holds also
            // when the clip's bounds shifted against SwiftUI's space since the last geometry, as when the content shrank, and for
            // two scrolls before that geometry. Stopped short is decided in the clip's own space.
            seenY += origin.y - before
            if y != .greatestFiniteMagnitude { landed(y, abs(origin.y - wanted.minY) > 1 ? seenY : y) }
        }
    }
    /// An empty view inside the scroll content that hands its enclosing AppKit scroll view to the scroller.
    private struct ScrollViewProbe: NSViewRepresentable {
        let scroller: Scroller
        @Binding var attached: Bool
        func makeNSView(context: Context) -> Probe {
            let probe = Probe()
            probe.scroller = scroller
            probe.attached = $attached
            return probe
        }
        func updateNSView(_ probe: Probe, context: Context) { probe.scroller = scroller; probe.report() }
        final class Probe: NSView {
            weak var scroller: Scroller?
            var attached: Binding<Bool>?
            override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); report() }
            func report() {
                guard let found = enclosingScrollView, window != nil else { return }
                scroller?.view = found
                guard attached?.wrappedValue != true else { return }
                DispatchQueue.main.async { [weak self] in
                    if let self, window != nil, scroller?.view != nil { attached?.wrappedValue = true }
                }
            }
        }
    }
    /// A row's frame plus the restore and open generations, so a restore or an open re-measures unchanged rows too.
    private struct RowMeasure: Equatable { var frame: CGRect; var generation: Int; var opened: Int }
    // The first geometry can arrive before onAppear installs this scroller. Report the same
    // clip again after an open, just as we do for the rows and the height.
    private struct ScrollMeasure: Equatable { var rect: CGRect; var height: CGFloat; var opened: Int }
    private struct DisplayChange: Equatable { var ids: [String]; var hide: Bool }
    /// The content's height plus the open generation, so an open measures it again.
    private struct ContentMeasure: Equatable { var height: CGFloat; var opened: Int }
    /// The viewport asks this view's scroller and hears where its scrolls stop, and the place a restore settles at is published,
    /// while this view is the one shown. Each stored callback holds the scroller and the runtime weakly and reads the view's note
    /// from the scroller when called, so none keeps the view, its scroller or the runtime, or answers for a note it left.
    private func wire() {
        let viewport = viewport, scroller = scroller
        viewport.dropScrolls()
        viewport.owner = scroller
        viewport.scroll = { [weak scroller] in scroller?.request($0) }; viewport.dropScrolls = { [weak scroller] in scroller?.cancel() }
        scroller.landed = { [weak scroller, weak runtime = runtime] asked, y in
            if let scroller, let runtime, scroller.shows(runtime) { runtime.viewport.landed(asked: asked, at: y) }
        }
        viewport.settled = { [weak scroller, weak runtime = runtime] in
            if let scroller, let runtime, scroller.shows(runtime) { Self.publish(runtime) }
        }
    }
    /// The publisher snapshots these right before `apply` (plan 3): the bottom state and the first visible line.
    private func publishAnchor() { Self.publish(runtime) }
    private static func publish(_ runtime: AppRuntime) {
        runtime.transcription.atBottom = runtime.viewport.followsLive
        runtime.transcription.anchor = runtime.viewport.anchor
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

/// What a row asks of its transcript: to edit a line's words or end that edit with the text typed, to show or close a
/// line's name field, and to save a speaker's name. Rebuilt with the view; rows compare without it.
@MainActor final class LineActions {
    let edit: (String) -> Void, end: (NoteLine, String) -> Void, typed: (String) -> Void, name: (String?) -> Void
    let rename: (NoteSpeaker, String) -> Void
    /// Makes a speaker one with the other of an id, asked from a line, and takes the last merge back (note R19).
    let merge: (NoteSpeaker, String, String) -> Void, undoMerge: () -> Void
    /// Registers how an open field ends, or that it closed (`UIState.openEdits`).
    let register: (String, (@MainActor () -> Void)?) -> Void
    /// Plays from a time, and chooses a line for a clip or no longer (playback R2, R4).
    let play: (Int64) -> Void, choose: (String) -> Void
    /// Highlights a line or takes its highlight off (marks R2).
    let mark: (NoteLine) -> Void
    /// The frame of a marked line's words, in the content's space, for a find's match to be placed in them (note R26).
    let words: (String, CGRect) -> Void
    init(edit: @escaping (String) -> Void, end: @escaping (NoteLine, String) -> Void, typed: @escaping (String) -> Void,
         name: @escaping (String?) -> Void, rename: @escaping (NoteSpeaker, String) -> Void,
         merge: @escaping (NoteSpeaker, String, String) -> Void, undoMerge: @escaping () -> Void,
         register: @escaping (String, (@MainActor () -> Void)?) -> Void, play: @escaping (Int64) -> Void, choose: @escaping (String) -> Void,
         mark: @escaping (NoteLine) -> Void = { _ in }, words: @escaping (String, CGRect) -> Void = { _, _ in }) {
        self.edit = edit; self.end = end; self.typed = typed; self.name = name; self.rename = rename; self.register = register
        self.merge = merge; self.undoMerge = undoMerge
        self.play = play; self.choose = choose; self.mark = mark; self.words = words
    }
}

#if DEBUG
/// Called with a line's id each time its row's body is evaluated, for the layout tests; nil outside them.
@MainActor var lineRowEvaluated: ((String) -> Void)?
/// Called with a line's id, its shown words and the find marks its row draws over them, for the find's tests; nil outside them.
@MainActor var lineRowMarked: ((String, String, [Find.Mark]) -> Void)?
/// Called each time a find bar's field is made, for the find's tests; nil outside them.
@MainActor var findFieldMade: (() -> Void)?
/// Called with each transcript scroller made, for the tests that it is freed with its view; nil outside them.
@MainActor var transcriptScrollerMade: ((AnyObject) -> Void)?
#endif

/// One line: its speaker in the note's colour when it starts a turn, its time when it starts a paragraph and else while the
/// pointer or the keyboard is on it (note R28), and its words, selectable and copyable, without their filler words
/// while Hide filler words is on (fillers R2). In a ready note (note R19, R20) a click on the speaker opens Rename speaker, and
/// Edit text in the right-click menu, the pencil shown at the line's end while the pointer is on it, or VoiceOver's action
/// edits the words in place, the field holding them as saved, filler words too: Return or clicking away saves, Esc cancels.
/// A ready note's line has a star, shown while the pointer is on it and always once it is highlighted, which highlights it
/// or takes its highlight off, as Highlight this line in its right-click menu and VoiceOver's actions do (marks R2).
/// Rows are equal when what they show is, so a change of one line, the one edited or named, or the pointer's row lays out
/// that row alone and the lazy stack keeps every other row's measured height.
private struct LineRow: View, Equatable {
    let line: NoteLine
    let start: LineStart
    /// The words displayed. Edits always begin with the original line.
    let shown: String
    let speaker: NoteSpeaker?
    let colour: Color
    /// The note's other speakers, for Same person as…, given while this row names its speaker, and the merge asked from this
    /// line, while it can be undone (note R19).
    let others: [NoteSpeaker], merged: SpeakerMerge?
    let editable: Bool, editing: Bool, naming: Bool
    /// The note's recording is loaded, this line is being heard, and it is chosen for a clip (playback R2, R4).
    let playable: Bool, heard: Bool, chosen: Bool
    /// The line is highlighted; nil while it cannot be, so it has no star (marks R2).
    let marked: Bool?
    /// Summary R23: the name suggested for this line's speaker, shown on its first line only, given only by a click.
    let suggestion: String?
    /// Note R26: the find bar's matches with the words they were found in, and their colours. A marked line's words are
    /// measured again at each new layout of the transcript (`opened`), as its rows are, since a new layout forgets them, and
    /// the current match's line at each reveal (`revealed`).
    let found: FoundWords?
    let opened: Int, revealed: Int
    let tint: FindTint
    /// The field's surface and outline, as My notes has.
    let field: Color, outline: Color
    let actions: LineActions
    @State private var hovered = false
    @State private var text = ""
    @State private var hadFocus = false
    @FocusState private var focused: Bool
    @FocusState private var timeFocused: Bool
    nonisolated static func == (a: LineRow, b: LineRow) -> Bool {
        a.line == b.line && a.start == b.start && a.others == b.others && a.merged == b.merged && a.shown == b.shown && a.speaker == b.speaker && a.colour == b.colour && a.editable == b.editable
            && a.editing == b.editing && a.naming == b.naming && a.playable == b.playable && a.heard == b.heard && a.chosen == b.chosen
            && a.marked == b.marked && a.suggestion == b.suggestion && a.found == b.found && a.opened == b.opened && a.revealed == b.revealed && a.tint == b.tint
            && a.field == b.field && a.outline == b.outline
    }
    var body: some View {
        #if DEBUG
        let _ = lineRowEvaluated?(line.id)
        #endif
        let clock = clockText(line.startMs)
        // Only over the very words they were found in: words changed since show no marks until the find runs again.
        let drawn = found?.marks(over: shown) ?? []
        #if DEBUG
        let _ = lineRowMarked?(line.id, shown, drawn)
        #endif
        HStack(alignment: .top, spacing: 8) {
            let time = Text(clock).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                .opacity(start != .none || hovered || timeFocused ? 1 : 0)
            if playable {
                Button { actions.play(line.startMs) } label: { time }.buttonStyle(.plain).focused($timeFocused).help(S.playbackSeek(clock))
            } else { time }
            VStack(alignment: .leading, spacing: 2) {
                if start == .turn { speakerLabel }
                if let merged {
                    HStack(spacing: 6) {
                        Text(mergedText(merged)).foregroundStyle(.secondary)
                        Button(S.noteSpeakerUndo()) { actions.undoMerge() }.buttonStyle(.borderless).foregroundStyle(.tint)
                    }
                    .font(.caption)
                }
                words(shown, drawn)
            }
            .popover(isPresented: nameShown(start != .turn), arrowEdge: .bottom) { nameField } // a line with no name of its own above it
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        // The line chosen for a clip, and the line being heard, on a tint of the outline's colour.
        .background { if chosen || heard { RoundedRectangle(cornerRadius: 6).fill(outline.opacity(chosen ? 0.22 : 0.1)).padding(-4) } }
        // An overlay, so the star and the pencil move no row; a highlighted line keeps its star.
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) {
                if let marked, marked || hovered, !editing {
                    Button { actions.mark(line) } label: { Image(systemName: marked ? "star.fill" : "star") }
                        .buttonStyle(.borderless).foregroundStyle(marked ? outline : .secondary)
                        .help(highlight).accessibilityLabel(highlight)
                }
                if editable, hovered, !editing {
                    Button { actions.edit(line.id) } label: { Image(systemName: "pencil") }
                        .buttonStyle(.borderless).help(S.noteLineEdit()).accessibilityLabel(S.noteLineEdit())
                }
            }
        }
        .onHover { hovered = $0 }
        .modifier(LineMenu(editable: editable, edit: { actions.edit(line.id) }, rename: speaker.map { _ in { actions.name(line.id) } },
                           clip: playable ? (chosen ? S.playbackDeselect() : S.playbackSelect(), { actions.choose(line.id) }) : nil,
                           mark: marked != nil ? (highlight, { actions.mark(line) }) : nil))
        // One element: VoiceOver reads the time, the speaker and the words, which a selectable text would otherwise leave
        // out of a combined row; its actions name the speaker or edit the words. The field being edited is its own element.
        .accessibilityElement(children: editing ? .contain : .ignore)
        .accessibilityLabel(clock + ", " + (speaker?.name ?? line.speaker) + ", " + shown)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityActions {
            if playable {
                Button(S.playbackSeek(clock)) { actions.play(line.startMs) }
                Button(chosen ? S.playbackDeselect() : S.playbackSelect()) { actions.choose(line.id) }
            }
            if marked != nil { Button(highlight) { actions.mark(line) } }
            if editable, let speaker, let suggestion {
                Button(S.noteSpeakerSuggest(suggestion, speaker.name)) { actions.rename(speaker, suggestion) }
            }
            if editable {
                Button(S.noteSpeakerRename()) { actions.name(line.id) }
                if let merged { Button(mergedText(merged) + " " + S.noteSpeakerUndo()) { actions.undoMerge() } }
                Button(S.noteLineEdit()) { actions.edit(line.id) }
            }
        }
        .onChange(of: editing, initial: true) { if editing { text = line.text; hadFocus = false; actions.typed(line.text) } }
        // Leaving a field that had the cursor saves it; one that has not had it yet stays open.
        .onChange(of: focused) { if focused { hadFocus = true } else if hadFocus, editing { hadFocus = false; actions.end(line, text) } }
    }
    /// What the star does: highlight the line, or take its highlight off.
    private var highlight: String { marked == true ? S.notesUnhighlight() : S.notesHighlight() }
    /// Rename speaker's field shows from this line, `here` on the view it hangs from.
    private func nameShown(_ here: Bool) -> Binding<Bool> { Binding(get: { here && naming }, set: { if !$0 { actions.name(nil) } }) }
    @ViewBuilder private var nameField: some View {
        if let speaker {
            SpeakerNameField(speaker: speaker, others: others, save: { actions.rename(speaker, $0) }, merge: { actions.merge(speaker, $0, line.id) },
                             register: { actions.register("speaker", $0) })
        }
    }
    @ViewBuilder private var speakerLabel: some View {
        let label = Text(speaker?.name ?? line.speaker).font(.caption).bold().foregroundStyle(colour)
        if editable, let speaker {
            HStack(spacing: 6) {
                Button { actions.name(line.id) } label: { label }
                    .buttonStyle(.plain).help(S.noteSpeakerRename())
                    .popover(isPresented: nameShown(true), arrowEdge: .bottom) { nameField }
                // Summary R23: a name the engine suggests, a question until a click gives it, as a rename of note R19.
                if let suggestion {
                    Button(S.noteSpeakerSuggestion(suggestion)) { actions.rename(speaker, suggestion) }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).help(S.noteSpeakerSuggest(suggestion, speaker.name))
                }
            }
        } else { label }
    }
    @ViewBuilder private func words(_ shown: String, _ drawn: [Find.Mark]) -> some View {
        if editing {
            // A field on the editor's own surface, as My notes is, so it shows the words are being edited.
            // The binding's setter records each change as it is typed, so the open edit can be finished at any moment.
            TextField(S.noteLineEdit(), text: Binding(get: { text }, set: { text = $0; actions.typed($0) }), axis: .vertical)
                .textFieldStyle(.plain).focused($focused)
                .padding(4).background(field, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(outline) }
                .onSubmit { focused = false }
                .onExitCommand { hadFocus = false; actions.end(line, line.text) }
                .onAppear { focused = true }
        } else if drawn.isEmpty {
            Text(shown).textSelection(.enabled)
        } else {
            Text(findMarked(shown, drawn, tint: tint)).textSelection(.enabled)
                .onGeometryChange(for: WordsMeasure.self) { WordsMeasure(frame: $0.frame(in: .named("transcript")), opened: opened, revealed: revealed) } action: {
                    [actions, id = line.id] in actions.words(id, $0.frame)
                }
        }
    }
}

/// Note R26: the words with each match on the brand's peach and the current one on its coral, underlined, so it is told apart
/// also without its colour; both in the mascot's dark ink, which keeps its contrast on either.
func findMarked(_ shown: String, _ marks: [Find.Mark], tint: FindTint) -> AttributedString {
    Find.pieces(shown, marks).reduce(into: AttributedString()) { out, piece in
        var part = AttributedString(piece.text)
        if let mark = piece.mark {
            part.backgroundColor = mark == .current ? tint.current : tint.match
            part.foregroundColor = tint.text
            if mark == .current { part.underlineStyle = .single }
        }
        out += part
    }
}

/// Note R26: where `range` (Unicode scalars of `words`) lies when the words are laid out `width` points wide in the font a
/// transcript line is drawn in, in the words' own space.
@MainActor func findMatchRect(_ words: String, _ range: Range<Int>, width: CGFloat) -> CGRect {
    let scalars = words.unicodeScalars, count = scalars.count
    let lower = scalars.index(scalars.startIndex, offsetBy: min(range.lowerBound, count))
    let upper = scalars.index(scalars.startIndex, offsetBy: min(max(range.upperBound, range.lowerBound), count))
    let storage = NSTextStorage(string: words, attributes: [.font: NSFont.preferredFont(forTextStyle: .body)])
    let layout = NSLayoutManager(), container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container); storage.addLayoutManager(layout)
    let glyphs = layout.glyphRange(forCharacterRange: NSRange(lower..<upper, in: words), actualCharacterRange: nil)
    return layout.boundingRect(forGlyphRange: glyphs, in: container)
}

/// Note R26: a marked line's words' frame plus the layout generation and the reveal, so a new layout or a reveal of a match in
/// them measures them again.
private struct WordsMeasure: Equatable { var frame: CGRect; var opened: Int; var revealed: Int }

/// Note R26: the colours of the find bar's marks.
struct FindTint: Equatable { let match: Color, current: Color, text: Color }

/// A ready note's line menu: Highlight this line or Remove the highlight, Edit text, and Rename speaker when the line has
/// one. Elsewhere the row has no menu of its own, so the words keep the text's own.
private struct LineMenu: ViewModifier {
    let editable: Bool
    let edit: () -> Void
    let rename: (() -> Void)?
    /// Select for clip or Remove from clip, while the note's recording is loaded (playback R4).
    let clip: (String, () -> Void)?
    /// Highlight this line or Remove the highlight, once the note's marks are read (marks R2).
    let mark: (String, () -> Void)?
    func body(content: Content) -> some View {
        if editable || clip != nil || mark != nil {
            content.contextMenu {
                if let mark { Button(mark.0, action: mark.1) }
                if let clip { Button(clip.0, action: clip.1) }
                if editable {
                    Button(S.noteLineEdit(), action: edit)
                    if let rename { Button(S.noteSpeakerRename(), action: rename) }
                }
            }
        } else { content }
    }
}

/// Rename speaker's field: Return saves the name typed, or, when it is empty, the name Delia gives by itself; Esc or a
/// click outside closes it unsaved. While it is open, Quit can end it as Return would. For a speaker other than Me, Same person
/// as… has the note's other speakers: choosing one gives them every line of this one.
private struct SpeakerNameField: View {
    let speaker: NoteSpeaker
    let others: [NoteSpeaker]
    let save: (String) -> Void
    let merge: (String) -> Void
    let register: ((@MainActor () -> Void)?) -> Void
    @State private var name = ""
    /// The name as typed, recorded by the field's binding as each change is made, for Quit.
    @State private var typed = TranscriptView.Typed()
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(S.noteSpeakerName(), text: Binding(get: { name }, set: { name = $0; typed.text = $0 }))
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { submit(name) }
            Text(S.noteSpeakerHint(automaticSpeakerName(speaker.id))).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !speaker.isMe, !others.isEmpty {
                Menu(S.noteSpeakerSame()) { ForEach(others, id: \.id) { other in Button(other.name) { merge(other.id) } } }
            }
        }
        .frame(width: 240).padding(12)
        .onAppear {
            name = speaker.name; typed.text = speaker.name; focused = true
            let typed = typed
            register { submit(typed.text) }
        }
        .onDisappear { register(nil) }
    }
    private func submit(_ text: String) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        save(name.isEmpty ? automaticSpeakerName(speaker.id) : name)
    }
}

/// Summary R23: the note's speakers with the names Delia gives them by itself.
func speakerLabels(_ speakers: [NoteSpeaker]) -> [SpeakerLabel] {
    speakers.map { SpeakerLabel(id: $0.id, name: $0.name, automatic: automaticSpeakerName($0.id), isMe: $0.isMe) }
}
/// Summary R23: by speaker id, the names note `id`'s saved speakers answer suggests for `speakers`; none while its summary file
/// is not read.
@MainActor func suggestedSpeakerNames(_ runtime: AppRuntime, _ id: String, _ speakers: [NoteSpeaker]) -> [String: String] {
    let config = runtime.engines.config
    guard let kind = config.prompt.speakers?.id, case .file(let file)? = runtime.noteSummary.file(id), let answer = file.followUps[kind]?.text else {
        return [:]
    }
    return suggestedNames(answer, speakers: speakerLabels(speakers), maxNameChars: config.speakerNameMaxChars)
}

/// The name Delia gives a speaker by itself (recording R18): Me, Others, or Person and the speaker's number.
func automaticSpeakerName(_ id: String) -> String {
    switch id {
    case "me": S.notesSpeakerMe()
    case "others": S.notesSpeakerOthers()
    default: id.first == "p" ? Int(id.dropFirst()).map { S.notesSpeakerPerson(String($0)) } ?? id : id
    }
}

/// Note R19: whether Delia gave the speaker their name, in any of its languages, as a note keeps the one of its day.
func namedByDelia(_ speaker: NoteSpeaker) -> Bool { S.each { automaticSpeakerName(speaker.id) }.contains(speaker.name) }
/// Note R19: what the transcript says of a merge while it can be undone.
func mergedText(_ merge: SpeakerMerge) -> String { S.noteSpeakerMerged(merge.gone.name, merge.into.name) }

/// Note R26: the find bar at the top of the transcript: the field, the counter, Previous, Next and Close.
struct FindBar: View {
    let find: TranscriptFind
    var body: some View {
        HStack(spacing: 6) {
            FindField(find: find, query: find.query, focusRequests: find.focusRequests).accessibilityLabel(S.noteFind())
            Text(find.counter).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
            Group {
                Button(S.noteFindPrevious(), systemImage: "chevron.up") { find.go(-1) }.help(S.noteFindPrevious())
                Button(S.noteFindNext(), systemImage: "chevron.down") { find.go(1) }.help(S.noteFindNext())
            }
            .disabled(find.found.isEmpty)
            Button(S.noteFindClose(), systemImage: "xmark.circle.fill") { find.close() }.help(S.noteFindClose())
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
        .padding(.horizontal).padding(.vertical, 8)
        .background(.background) // the inspector's own, as Speaker insights' bar has
        .onExitCommand { find.close() }
    }
}

/// Note R26: the find bar's field, AppKit's own, so Return, Shift-Return and Escape are its editor's commands, each taken
/// once, and the cursor goes where Find… puts it: into the field as the bar opens and again, its text selected, at each
/// Find…, never when the bar is only made again. While it is edited, its editor checks no spelling, corrects nothing and
/// makes no smart quotes, dashes or text replacements, so what is typed is what is found; it gives each setting back when
/// the editing ends, also when the field goes while it is edited.
private struct FindField: NSViewRepresentable {
    let find: TranscriptFind
    /// Read by the bar, so a change of either updates the field.
    let query: String, focusRequests: Int
    func makeCoordinator() -> Coordinator { Coordinator(find: find) }
    func makeNSView(context: Context) -> Field {
        #if DEBUG
        findFieldMade?()
        #endif
        let field = Field(string: query)
        field.placeholderString = S.noteFind(); field.setAccessibilityLabel(S.noteFind())
        field.bezelStyle = .roundedBezel; field.usesSingleLineMode = true; field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true; field.isAutomaticTextCompletionEnabled = false
        field.delegate = context.coordinator
        return field
    }
    func updateNSView(_ field: Field, context: Context) {
        let coordinator = context.coordinator
        coordinator.find = find
        if !field.stringValue.unicodeScalars.elementsEqual(query.unicodeScalars) { field.stringValue = query }
        guard find.servedFocus != focusRequests else { return }
        find.servedFocus = focusRequests
        // A turn after the field is in its window, which a new bar's field may not be in yet.
        field.whenInWindow { [find] in
            find.remember(field.window?.firstResponder)
            if field.currentEditor() == nil { field.window?.makeFirstResponder(field) }
            field.currentEditor()?.selectAll(nil)
            if let editor = field.currentEditor() as? NSTextView { coordinator.quiet(editor) }
        }
    }
    static func dismantleNSView(_ field: Field, coordinator: Coordinator) { coordinator.giveBack() }
    /// The field, which runs what waits for its window a turn after it is in one.
    final class Field: NSTextField {
        private var waiting: (@MainActor () -> Void)?
        func whenInWindow(_ work: @escaping @MainActor () -> Void) {
            if window == nil { waiting = work } else { DispatchQueue.main.async { work() } }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let work = waiting else { return }
            waiting = nil
            DispatchQueue.main.async { work() }
        }
        /// A click back into the field quiets its editor at once, not only at the first change.
        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            if let editor = currentEditor() as? NSTextView { (delegate as? Coordinator)?.quiet(editor) }
            return true
        }
    }
    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var find: TranscriptFind
        /// The editor quieted and its own settings, given back when the field's editing ends or the field goes.
        private weak var editor: NSTextView?
        private var settings: [Bool]?
        init(find: TranscriptFind) { self.find = find }
        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSTextField { find.type(field.stringValue) }
        }
        func controlTextDidBeginEditing(_ note: Notification) {
            if let editor = note.userInfo?["NSFieldEditor"] as? NSTextView { quiet(editor) }
        }
        func controlTextDidEndEditing(_ note: Notification) { giveBack() }
        func quiet(_ editor: NSTextView) {
            if settings == nil {
                self.editor = editor
                settings = [editor.isContinuousSpellCheckingEnabled, editor.isAutomaticSpellingCorrectionEnabled, editor.isAutomaticQuoteSubstitutionEnabled,
                            editor.isAutomaticDashSubstitutionEnabled, editor.isAutomaticTextReplacementEnabled]
            }
            editor.isContinuousSpellCheckingEnabled = false; editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isAutomaticQuoteSubstitutionEnabled = false; editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
        }
        func giveBack() {
            if let settings, let editor {
                editor.isContinuousSpellCheckingEnabled = settings[0]; editor.isAutomaticSpellingCorrectionEnabled = settings[1]
                editor.isAutomaticQuoteSubstitutionEnabled = settings[2]; editor.isAutomaticDashSubstitutionEnabled = settings[3]
                editor.isAutomaticTextReplacementEnabled = settings[4]
            }
            settings = nil; editor = nil
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                find.go(NSApp?.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1); return true
            case #selector(NSResponder.cancelOperation(_:)): find.close(); return true
            default: return false
            }
        }
    }
}
