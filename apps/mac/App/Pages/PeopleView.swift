// Spec: docs/specs/people.md
// People on the note page (R3), above My notes for every note, a draft too: the heading; once the note's file is read, each
// person as a capsule with Remove, then Add person, a field that adds what is typed on Return and empties itself, the name
// coming back when it is refused; and what the last change ran into, as one line under the row. The row wraps, and scrolls
// once it is taller than `maxRowHeight`, so many long names never push My notes and Summary out of the window: a page taller
// than its window made AppKit lay it out again and again until it stopped the app.

import SwiftUI

struct PeopleView: View {
    let runtime: AppRuntime
    let id: String
    @State private var typed = ""
    /// The row's own height, as laid out in its scroll view.
    @State private var height: CGFloat = 0
    /// About three lines of people.
    private let maxRowHeight: CGFloat = 96
    var body: some View {
        let people = runtime.people, shown = people.people(id)
        VStack(alignment: .leading, spacing: 6) {
            Text(S.peopleHeading()).font(.headline).accessibilityAddTraits(.isHeader)
            if let shown {
                ScrollView {
                    Wrap(spacing: 6) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, name in person(name) }
                        // The field's text is the user's, never Delia's words.
                        TextField(S.peopleAdd(), text: $typed, prompt: Text(S.peopleAdd()))
                            .textFieldStyle(.roundedBorder).frame(width: 180)
                            .accessibilityLabel(S.peopleAdd()).accessibilityIdentifier("external.person-add")
                            .onSubmit(add)
                    }
                    .padding(.vertical, 1) // the field's focus ring
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(height, maxRowHeight))
            }
            if let notice = people.notice(id) { Text(notice).font(.caption) }
        }
    }
    /// One person: their name, which is not Delia's words, and Remove.
    private func person(_ name: String) -> some View {
        HStack(spacing: 4) {
            Text(name).lineLimit(1).accessibilityIdentifier("external.person")
            Button(S.peopleRemove(name), systemImage: "xmark") { runtime.people.remove(id, name) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).imageScale(.small)
                .help(S.peopleRemove(name)).accessibilityIdentifier("external.person-remove")
        }
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 3)
        .background(Capsule().fill(.quaternary))
    }
    /// The field empties at once, and the name comes back only when it was refused or not saved and nothing was typed since:
    /// SwiftUI never reports an edit its string equality holds equal, so a later comparison could not tell another spelling
    /// of the same name typed meanwhile, and would empty it.
    private func add() {
        let name = typed, adding = runtime.people.add(id, name)
        typed = ""
        Task { if await !adding.value, typed.isEmpty { typed = name } }
    }
}

/// Lays its views out left to right, starting a new line when the next one would pass the width offered; a view wider than
/// the line is given the line's width.
private struct Wrap: Layout {
    var spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        lines(proposal.width ?? .infinity, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, lines(bounds.width, subviews).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
    private func lines(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing; line = max(line, size.height); widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + line))
    }
}
