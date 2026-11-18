// Highlights under a ready note's transcript (docs/specs/marks.md R2, R3): the lines highlighted, in the transcript's order,
// each with its time, which shows the line in the transcript and plays from it while the recording is loaded, its speaker,
// its words as the transcript shows them, its comment with Save, and Remove; and what the last change ran into.

import DeliaCore
import DeliaStore
import SwiftUI

struct HighlightsView: View {
    let runtime: AppRuntime
    let header: NoteHeader
    @State private var open = true
    /// The list's own height, as laid out in its scroll view.
    @State private var height: CGFloat = 0
    var body: some View {
        let model = runtime.transcription.transcript, marks = runtime.marks, id = header.id
        // The lines as the transcript shows them: a line of filler words alone is left out while they are hidden (fillers R2).
        let fillers = runtime.appSettings.value.hideFillers ? runtime.fillerWords : nil
        let lines = model.noteID == id ? model.lines.filter { line in fillers.map { !onlyFillers(line.text, fillers: $0) } ?? true } : []
        let shown = marks.highlights(id, lines: lines), notice = marks.notice(id)
        if header.status == .ready, !shown.isEmpty || notice != nil {
            DisclosureGroup(S.notesHighlights(), isExpanded: $open) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(shown, id: \.line.id) { item in row(item.line, item.mark, fillers: fillers, all: lines) }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                // At most a third of the transcript's area, so the transcript stays in view under Speaker insights too.
                .frame(height: runtime.ui.transcriptHeight > 0 ? min(height, runtime.ui.transcriptHeight / 3) : height)
                .padding(.top, 8)
                if let notice { Text(notice).font(.caption).fixedSize(horizontal: false, vertical: true).padding(.top, 4) }
            }
            .padding(.horizontal).padding(.vertical, 8)
        }
    }
    private func row(_ line: NoteLine, _ mark: Mark, fillers: [String]?, all: [NoteLine]) -> some View {
        let marks = runtime.marks, id = header.id, clock = clockText(line.startMs)
        let name = runtime.transcription.transcript.speakers.first { $0.id == line.speaker }?.name ?? line.speaker
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Button(clock) { show(line, all: all) }
                    .buttonStyle(.plain).foregroundStyle(.tint).font(.system(.caption, design: .monospaced))
                    .help(S.notesHighlightShow(clock)).accessibilityLabel(S.notesHighlightShow(clock))
                Text(name).font(.caption).bold()
                Spacer()
                Button(S.notesUnhighlight(), systemImage: "star.slash") { marks.remove(id, line) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help(S.notesUnhighlight())
            }
            Text(fillers.map { withoutFillers(line.text, fillers: $0) } ?? line.text).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField(S.notesHighlightComment(), text: Binding(get: { marks.draft(id, line) ?? mark.comment ?? "" },
                                                                   set: { marks.type(id, line, $0) }))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { marks.save(id, line, saved: mark.comment) }
                    .accessibilityLabel(S.notesHighlightComment())
                Button(S.notesHighlightSave()) { marks.save(id, line, saved: mark.comment) }
                    .disabled(marks.draft(id, line) == nil).fixedSize() // its words whole; the field takes what is left
            }
        }
    }
    /// The line, scrolled to the top of the transcript, and played from while the note's recording is loaded (playback R2).
    private func show(_ line: NoteLine, all: [NoteLine]) {
        runtime.viewport.restore(.anchor(lineID: line.id, offset: 0), lines: all)
        if runtime.player.noteID == header.id, runtime.player.player != nil { runtime.player.playFrom(line.startMs) }
    }
}
