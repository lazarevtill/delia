// The island's content (Mac design 6): the mascot with her light left of the notch, the time or "Notes ready" right
// of it, the hover card below. Its controls are real buttons outside the mascot's Canvas.

import DeliaCore
import SwiftUI

struct IslandView: View {
    let island: IslandController
    let art: MascotArtSet
    let colours: BrandColours
    /// Tests render the opaque fallback through this; the app reads the accessibility settings.
    var forceOpaque: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var mascotState: MascotState {
        switch island.phase {
        case .hidden: .idle
        case .recording(let r): r.paused ? .paused : .listening(level: island.sources.map(\.level).max() ?? 0)
        case .ready: .ready(since: island.readySince)
        }
    }
    private var mascotLabel: String {
        switch island.phase {
        case .hidden: S.appName()
        case .recording(let r): r.paused ? S.islandMascotPaused() : S.islandMascotRecording()
        case .ready: S.islandMascotReady()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                MascotView(art: art, colours: colours, presence: island.presence, state: mascotState, visible: island.visible, label: mascotLabel)
                    .frame(width: island.presence.mascotPoints, height: island.presence.mascotPoints)
                    .padding(.trailing, 6)
                    .frame(width: island.side, alignment: .trailing)
                Spacer(minLength: island.screen?.notch?.width ?? island.pillGap)
                Group {
                    if let r = island.recording {
                        ElapsedText(startMs: r.startMs, paused: r.paused, visible: island.visible, compact: true)
                    } else if case .ready(let id) = island.phase {
                        Button(S.islandNotesReady()) { island.actions.open(id); island.hide() }
                            .buttonStyle(.plain).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                            .accessibilityHint(S.islandOpen())
                    }
                }
                .foregroundStyle(.primary)
                .padding(.leading, 6)
                .frame(width: island.side, alignment: .leading)
            }
            .frame(height: island.screen?.notch?.height ?? island.pillHeight)
            .background(Color.black) // the notch is black, so the island is too
            if island.hoverCardVisible { card.frame(height: island.cardHeight) }
        }
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
        .environment(\.colorScheme, .dark) // always dark, whatever the system appearance
        .animation(reduceMotion ? nil : .easeOut(duration: Double(island.presence.hoverCardTransitionMs) / 1000), value: island.hoverCardVisible)
    }

    /// The newest live line, each source's state, level and warnings, and Stop, Pause or Resume, and Open note.
    private var card: some View {
        let r = island.recording
        let line = r?.liveWarning != nil ? S.noteLiveStopped() : r?.newestLine ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            Text(line.isEmpty ? " " : line).font(.callout).lineLimit(2).accessibilityHidden(line.isEmpty)
            if island.levelsUnavailable { Text(S.islandLevelsUnavailable()).font(.caption) }
            ForEach(island.sources, id: \.info.kind) { source in
                let name = source.info.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem()
                let state = r?.paused == true ? S.recordPaused() : source.connected ? S.notesStatusRecording() : S.recordSourceOff()
                HStack {
                    Text(S.captureSourceState(name, state)).font(.caption)
                    ProgressView(value: r?.paused == true ? 0 : Double(source.level), total: 1).frame(width: 60).accessibilityLabel(name)
                    ForEach(source.info.warnings, id: \.self) { Text(warningText($0, source: source.info.kind)).font(.caption2) }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button(S.recordStop()) { island.actions.stop() }
                Button(r?.paused == true ? S.recordResume() : S.recordPause()) { island.togglePause() }
                Button(S.islandOpen()) { island.actions.open(r?.noteID) }
            }
            .controlSize(.small)
        }
        .foregroundStyle(.primary)
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            if forceOpaque ?? (reduceTransparency || contrast == .increased) { Color.black } else { Rectangle().fill(.ultraThinMaterial) }
        }
    }
}
