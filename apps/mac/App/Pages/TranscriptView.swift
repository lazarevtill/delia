// The transcript with the follow rule (recording R34, R35): follow only from the bottom, keep the first visible line's
// time and offset while reading, "Jump to live" returns, the final transcript keeps the position by time.

import AppKit
import DeliaCore
import DeliaNotes
import SwiftUI

struct TranscriptView: View {
    let runtime: AppRuntime
    let noteID: String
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
                            Text(speaker?.name ?? line.speaker).font(.caption).bold().foregroundStyle(speakerColour(speaker?.color ?? 0))
                            Text(line.text).textSelection(.enabled)
                        }
                    }
                    // One element: VoiceOver reads the time, the speaker and the words, which a selectable text would
                    // otherwise leave out of a combined row.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(clockText(line.startMs) + ", " + (speaker?.name ?? line.speaker) + ", " + line.text)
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
        .onChange(of: noteID) { viewport.open(noteID, lines: model.lines) }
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
