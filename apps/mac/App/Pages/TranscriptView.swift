// The transcript with the follow rule (recording R34, R35): follow only from the bottom, keep the first visible line's
// time and offset while reading, "Jump to live" returns, the final transcript keeps the position by time.

import DeliaCore
import DeliaNotes
import SwiftUI

struct TranscriptView: View {
    let runtime: AppRuntime
    let noteID: String
    @State private var position = ScrollPosition()
    /// The y the view last scrolled to for a restore; the restore is acknowledged when the geometry reaches it.
    @State private var targetY: CGFloat?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var model: TranscriptModel { runtime.transcription.transcript }
    private var viewport: TranscriptViewport { runtime.viewport }

    var body: some View {
        let names = Dictionary(model.speakers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Read here, so a restore re-renders the rows and every one measures again with the new generation.
        let generation = viewport.restoreGeneration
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
                    .accessibilityElement(children: .combine)
                    .id(line.id)
                    .onGeometryChange(for: RowMeasure.self) { RowMeasure(frame: $0.frame(in: .named("transcript")), generation: generation) } action: {
                        viewport.rowFrame(line.id, $0.frame)
                    }
                }
                if model.lines.isEmpty { Text(S.notesNoSpeech()).foregroundStyle(.secondary) }
            }
            .padding()
            .coordinateSpace(name: "transcript")
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in viewport.viewport(viewport.visible, contentHeight: height) }
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
            if let targetY, abs(rect.minY - targetY) <= 1 { viewport.applied(at: rect.minY); self.targetY = nil }
            viewport.viewport(rect, contentHeight: viewport.contentHeight); publishAnchor()
        }
        .onChange(of: model.followRevision) { viewport.restore(model.follow, lines: model.lines) }
        .onChange(of: model.lines.map(\.id)) { viewport.lines(model.lines) }
        // No animation: the reader's place moves only as far as it must, which also honours Reduce Motion.
        .onChange(of: viewport.requestedY, initial: true) { if let y = viewport.requestedY { position.scrollTo(y: y); targetY = y } }
        .onChange(of: viewport.requestedBottom, initial: true) { if viewport.requestedBottom { position.scrollTo(edge: .bottom); viewport.requestedBottom = false } }
        .safeAreaInset(edge: .bottom) {
            if !viewport.atBottom, runtime.feed.summary?.noteID == noteID {
                Button(S.notesJumpToLive()) { viewport.restore(.bottom, lines: model.lines) }.padding(8)
            }
        }
        .onAppear { viewport.open(noteID, lines: model.lines) }
        .onChange(of: noteID) { viewport.open(noteID, lines: model.lines) }
    }
    /// A row's frame plus the restore generation, so a restore re-measures unchanged rows too.
    private struct RowMeasure: Equatable { var frame: CGRect; var generation: Int }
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
