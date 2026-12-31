// Spec: docs/specs/summary.md
// An answer's rows on the note page (R16, R18, R22), read once by `NoteSummary` into rows: a heading, a paragraph or one
// item of a list, drawn as SwiftUI views, never Markdown read by the system. A row's text is one `Text`, so it wraps, with its
// bold, emphasis and code, and each transcript time in it, and an answer across calls' each source (ask R8), a link of Delia's
// own scheme that the row takes itself and that never reaches the system; nothing an engine writes is a link. A task's box is
// a checkbox of its own beside its text. Every text of an answer is external (`external.`): the plain-words rule reads only
// Delia's own.

import DeliaCore
import Foundation
import SwiftUI

/// R22: the scheme of a time's link, which only a row of an answer opens; never a link that leaves Delia.
private let timeScheme = "delia-time"
/// R22: the link a time's text carries.
func timeLink(_ ms: Int64) -> URL? { URL(string: timeScheme + ":" + String(ms)) }
/// R22: the time a link of a row stands for; nil for any other link, which a row never opens.
func timeMs(_ url: URL) -> Int64? { url.scheme == timeScheme ? Int64(url.absoluteString.dropFirst(timeScheme.count + 1)) : nil }
/// Ask R8: the scheme of a source's link, by its place among its row's sources.
private let sourceScheme = "delia-source"
/// Ask R8: the link of a row's source at `index`, counted from 0 among the row's sources.
func sourceLink(_ index: Int) -> URL? { URL(string: sourceScheme + ":" + String(index)) }
/// Ask R8: the place a link of a row stands for among its sources; nil for any other link.
func sourceIndex(_ url: URL) -> Int? { url.scheme == sourceScheme ? Int(url.absoluteString.dropFirst(sourceScheme.count + 1)) : nil }

/// Ask R8: an answer across calls' sources: each named for VoiceOver by its call, and opening it.
struct AnswerSources {
    let name: (AskSource) -> String
    let open: (AskSource) -> Void
}

struct AnswerRowView: View {
    let row: AnswerRow
    /// R18: a task ticked or unticked, by its number; nil for an answer that is not saved, whose boxes take no tick.
    let tick: ((_ task: Int, _ checked: Bool) -> Void)?
    /// R22: a time's line shown in the transcript; nil while the note has no line to show.
    let time: ((Int64) -> Void)?
    /// Ask R8: an answer across calls' sources, each its number in brackets as a link and a VoiceOver action; nil for any other.
    var source: AnswerSources? = nil
    var body: some View {
        switch row.kind {
        case .heading(let level, let runs):
            line(runs).font(level == 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold()).accessibilityAddTraits(.isHeader)
        case .paragraph(let runs): line(runs)
        case .item(let item, let number):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let task = item.task {
                    // R18: the box alone, labelled with the task's whole text, its times too; the times stay in the text.
                    let label = String(shown(item.runs, links: false).characters)
                    Toggle(isOn: Binding(get: { item.ticked }, set: { tick?(task, $0) })) { EmptyView() }
                        .toggleStyle(.checkbox).labelsHidden().disabled(tick == nil)
                        .accessibilityLabel(whiteSpaceTrimmed(label).isEmpty ? S.summaryTaskMac() : label)
                        .accessibilityIdentifier("external.summary-task")
                } else {
                    Text(number.map { "\($0)." } ?? "•").monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
                }
                line(item.runs)
            }
        }
    }

    /// A row's text, wrapping, with its times as links of Delia's own scheme and as VoiceOver actions, “Show 0:42 in the
    /// transcript”, and its sources the same way, each named by its call (ask R8).
    private func line(_ runs: [SummaryRun]) -> some View {
        let text = shown(runs, links: time != nil), times = time == nil ? [] : runs.filter { $0.ms != nil }
        let sources = source == nil ? [] : runs.compactMap(\.source)
        return Text(text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.openURL, OpenURLAction { follow($0, in: runs) })
            .accessibilityElement(children: .ignore).accessibilityLabel(String(text.characters))
            .accessibilityIdentifier("external.summary-text")
            .accessibilityActions {
                ForEach(Array(times.enumerated()), id: \.offset) { _, run in
                    Button(S.summaryTimeShow(run.text)) { if let ms = run.ms { time?(ms) } }
                }
                ForEach(Array(sources.enumerated()), id: \.offset) { _, found in
                    Button(source?.name(found) ?? "") { source?.open(found) }
                }
            }
    }
    /// What a click on a link of the row's `runs` does: a time shows its line, a source opens its call (ask R8), and any other
    /// link is discarded, so nothing an engine writes opens.
    func follow(_ url: URL, in runs: [SummaryRun]) -> OpenURLAction.Result {
        if let ms = timeMs(url) { time?(ms); return .handled }
        let sources = source == nil ? [] : runs.compactMap(\.source)
        guard let at = sourceIndex(url), sources.indices.contains(at) else { return .discarded }
        source?.open(sources[at])
        return .handled
    }
    /// The runs' text with their styles. A time is in its parentheses, as written, and a link when it has a line to show; a
    /// source is its number in brackets, a link while the row has sources; no other text is a link.
    func shown(_ runs: [SummaryRun], links: Bool) -> AttributedString {
        var out = AttributedString(), sources = 0
        for run in runs {
            var piece = AttributedString(run.source == nil ? run.text : "[" + run.text + "]")
            if run.source != nil {
                if source != nil { piece.link = sourceLink(sources) }
                sources += 1
            }
            var intent: InlinePresentationIntent = []
            if run.style.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if run.style.contains(.emphasis) { intent.insert(.emphasized) }
            if run.style.contains(.code) { intent.insert(.code) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            if let ms = run.ms {
                if links { piece.link = timeLink(ms) }
                if !run.listed { piece = AttributedString("(") + piece + AttributedString(")") }
            }
            out += piece
        }
        return out
    }
}
