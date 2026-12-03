// The fold of Speaker insights and Highlights (docs/specs/insights.md R2, docs/specs/marks.md R2): SwiftUI's own
// DisclosureGroup opens from its chevron alone, so this style makes the whole title row one button that opens and closes it.
// SwiftUI still gives the group its own VoiceOver element, a disclosure triangle named by the title with 0 or 1 for its state.

import SwiftUI

struct FoldStyle: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion { configuration.isExpanded.toggle() } else { withAnimation { configuration.isExpanded.toggle() } }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0)).accessibilityHidden(true)
                    configuration.label
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if configuration.isExpanded { configuration.content }
        }
    }
}
