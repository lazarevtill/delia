// Spec: docs/specs/summary.md
// An answer on the note page (R16, R18, R22): `summaryBlocks` drawn as SwiftUI views, never Markdown read by the system and
// never a link, so nothing an engine writes opens or runs. Headings, paragraphs and lists show their bold, emphasis and code;
// a task is a checkbox labelled with its text, which shows what is saved; a transcript time is a button after its text.
// Every text of the answer is external (`external.`): the plain-words rule reads only Delia's own.

import DeliaCore
import SwiftUI

struct AnswerText: View {
    let text: String
    /// R18: a task ticked or unticked, by its number.
    let tick: (_ task: Int, _ checked: Bool) -> Void
    /// R22: a time's line shown in the transcript; nil while the note has no line to show.
    let time: ((Int64) -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(summaryBlocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let runs):
                    line(runs, font: level == 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold())
                        .accessibilityAddTraits(.isHeader)
                case .paragraph(let runs): line(runs)
                case .list(let ordered, let items):
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            if let task = item.task { taskRow(item, task) } else {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(ordered ? "\(index + 1)." : "•").monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
                                    line(item.runs)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// A block's text and, after it, its times.
    private func line(_ runs: [SummaryRun], font: Font = .body) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // One element, so the selectable text's own child is not read as Delia's words.
            Text(shown(runs)).font(font).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore).accessibilityLabel(Text(shown(runs))).accessibilityIdentifier("external.summary-text")
            times(runs)
            Spacer(minLength: 0)
        }
    }
    /// R18: the box and the task's text are one checkbox, labelled with its plain text; its times are buttons beside it,
    /// never inside the label, so a click on a time ticks nothing.
    private func taskRow(_ item: SummaryItem, _ task: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Toggle(isOn: Binding(get: { item.ticked }, set: { tick(task, $0) })) {
                Text(shown(item.runs)).fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel(String(shown(item.runs).characters))
            .accessibilityIdentifier("external.summary-task")
            times(item.runs)
            Spacer(minLength: 0)
        }
    }
    /// R22: each time of `runs` as a button that shows its line; plain text while there is no line to show.
    @ViewBuilder private func times(_ runs: [SummaryRun]) -> some View {
        if let time {
            ForEach(Array(runs.filter { $0.ms != nil }.enumerated()), id: \.offset) { _, run in
                Button(run.text) { if let ms = run.ms { time(ms) } }
                    .buttonStyle(.plain).foregroundStyle(.tint).font(.system(.callout, design: .monospaced))
                    .help(S.summaryTimeShow(run.text)).accessibilityLabel(S.summaryTimeShow(run.text))
            }
        }
    }
    /// The runs' text with their styles, never a link; a time is its button's, so it is left out here, with the space
    /// before it when punctuation or a space follows it. With no button to show, it stays as written.
    private func shown(_ runs: [SummaryRun]) -> AttributedString {
        var out = AttributedString()
        for (index, run) in runs.enumerated() {
            if run.ms != nil {
                if time == nil { out += AttributedString("(" + run.text + ")"); continue }
                let next = runs.dropFirst(index + 1).first?.text.unicodeScalars.first
                if next.map({ $0.properties.isWhitespace || CharacterSet.punctuationCharacters.contains($0) }) ?? true {
                    while out.characters.last?.isWhitespace == true { out.characters.removeLast() }
                }
                continue
            }
            var piece = AttributedString(run.text)
            switch run.style {
            case .bold: piece.inlinePresentationIntent = .stronglyEmphasized
            case .emphasis: piece.inlinePresentationIntent = .emphasized
            case .code: piece.inlinePresentationIntent = .code
            case .plain: break
            }
            out += piece
        }
        return out
    }
}
