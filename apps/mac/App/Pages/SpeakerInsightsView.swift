// Speaker insights of a ready note with lines (docs/specs/insights.md R2), above its transcript: folded until opened,
// and worked out from the transcript as it stands only while open, so a folded panel does no work.

import DeliaCore
import DeliaStore
import SwiftUI

struct SpeakerInsightsView: View {
    let runtime: AppRuntime
    let header: NoteHeader
    @State private var open = false
    var body: some View {
        let model = runtime.transcription.transcript
        if header.status == .ready, model.noteID == header.id, !model.lines.isEmpty {
            DisclosureGroup(S.insightsHeading(), isExpanded: $open) {
                InsightRows(runtime: runtime, header: header).padding(.top, 8)
            }
            .disclosureGroupStyle(FoldStyle())
            .padding(.horizontal).padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor)) // the inspector's own, so a line scrolled under the bar never shows through its words
        }
    }
}

/// Each speaker, most talk first: their name in the note, their share, the timeline of their runs, and their talk time,
/// longest monologue, pace and questions, the times as the transcript writes them. The list scrolls once it is taller than
/// half the transcript's area, so the transcript and the disclosure above it stay in view.
private struct InsightRows: View {
    let runtime: AppRuntime
    let header: NoteHeader
    /// The list's own height, as laid out in its scroll view.
    @State private var height: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let model = runtime.transcription.transcript
        let names = Dictionary(model.speakers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        // The bar is as long as the recording, or the last line's end when that is later or the note has no end.
        let span = max(header.endMs.map { $0 - header.startMs } ?? 0, model.lines.map(\.endMs).max() ?? 0, 1)
        let tokens = scheme == .dark ? runtime.mascot.colours.tokens.dark : runtime.mascot.colours.tokens.light
        let increased = contrast == .increased
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(insights(model.lines, limits: runtime.insightLimits), id: \.speaker) { row in
                    let name = names[row.speaker] ?? row.speaker
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(name).bold()
                            Spacer()
                            Text(S.insightsShare(String(row.share))).font(.caption).foregroundStyle(.secondary)
                        }
                        RoundedRectangle(cornerRadius: 4).fill(hexColor(tokens.surface))
                            .overlay { Runs(segments: row.segments, span: Double(span)).fill(hexColor(increased ? tokens.text : tokens.accent)) }
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay { if increased { RoundedRectangle(cornerRadius: 4).stroke(hexColor(tokens.text)) } }
                            .frame(height: 8)
                            .accessibilityElement().accessibilityLabel(S.insightsTimeline(name)).accessibilityAddTraits(.isImage)
                        // Play plays only this speaker's runs, one after another (playback R3).
                        if runtime.player.noteID == header.id, runtime.player.player != nil {
                            Button(S.playbackPlaySpeaker(name), systemImage: "play.fill") { runtime.player.playRuns(row.segments) }
                                .buttonStyle(.borderless).font(.caption)
                        }
                        Text(facts(row)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: runtime.ui.transcriptHeight > 0 ? min(height, runtime.ui.transcriptHeight / 2) : height)
    }
    private func facts(_ row: SpeakerInsight) -> String {
        let pace = row.wpm.map { row.fast ? S.insightsPaceFast(String($0)) : S.insightsPace(String($0)) }
        return ([S.insightsTalk(clockText(row.talkMs)), S.insightsMonologue(clockText(row.longestMs)), pace, S.insightsQuestions(String(row.questions))])
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// A speaker's runs across the bar, each at least 2 points wide so a short one still shows.
private struct Runs: Shape {
    let segments: [[Int64]]
    let span: Double
    func path(in rect: CGRect) -> Path {
        Path { path in
            for run in segments {
                let x = rect.width * min(1, Double(run[0]) / span), width = rect.width * min(1, Double(run[1] - run[0]) / span)
                path.addRect(CGRect(x: x, y: 0, width: max(2, width), height: rect.height))
            }
        }
    }
}
