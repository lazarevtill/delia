// The island's content (Mac design 6): the mascot with her light left of the notch, the time or "Notes ready" right
// of it, the hover card below; at rest only the notch until the pointer is over it, then the resting card with her in
// it, the menu bar beside the notch left empty (recording R42). Its controls are real buttons outside the mascot's Canvas.

import DeliaCore
import SwiftUI

struct IslandView: View {
    let island: IslandController
    let art: MascotArtSet
    let colours: BrandColours
    /// The chosen microphone's line on the resting card.
    var microphone: MicrophoneLine? = nil
    /// Tests render the opaque fallback through this; the app reads the accessibility settings.
    var forceOpaque: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var mascotState: MascotState {
        switch island.phase {
        case .hidden, .rest: .idle
        case .recording(let r): r.paused ? .paused : .listening(level: island.sources.map(\.level).max() ?? 0)
        case .ready: .ready(since: island.readySince)
        }
    }
    private var mascotLabel: String {
        switch island.phase {
        case .hidden, .rest: S.appName()
        case .recording(let r): r.paused ? S.islandMascotPaused() : S.islandMascotRecording()
        case .ready: S.islandMascotReady()
        }
    }

    var body: some View {
        // At rest only the notch's own black: nothing to see, nothing scheduled, and only there the pointer is taken.
        if island.phase == .rest && !island.hoverCardVisible { notch } else { content }
    }

    /// Black inside the hardware notch's outline, whose bottom corners are rounded.
    private var notch: some View {
        UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14).fill(Color.black).padding(.horizontal, 2)
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ZStack(alignment: .trailing) { // at rest she is in the card, so the menu bar beside the notch stays empty
                    if island.phase != .rest { mascot(island.presence.mascotPoints).padding(.trailing, 6) }
                }
                .frame(width: island.side, alignment: .trailing)
                Color.clear.frame(width: island.screen?.notch?.width ?? island.pillGap)
                ZStack(alignment: .leading) { // a slot of its own even when empty, so she stays left of the notch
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
            // Black like the notch; at rest beside the notch the menu bar shows and takes its clicks.
            .background { if island.phase == .rest, let width = island.screen?.notch?.width { notch.frame(width: width) } else { Color.black } }
            .frame(maxWidth: .infinity) // centred where the open card is wider; the row beside it is clear
            if island.hoverCardVisible {
                Group { if island.recording != nil { card } else { restCard } }.frame(height: island.cardHeight)
            }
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
        .background { cardBackground }
    }

    private func mascot(_ size: Double) -> some View {
        MascotView(art: art, colours: colours, presence: island.presence, state: mascotState, visible: island.mascotVisible, label: mascotLabel)
            .frame(width: size, height: size)
    }

    /// At rest: the mascot beside one large Record, the chosen microphone, and Open Delia; no Settings (recording R42).
    private var restCard: some View {
        let dark = colours.tokens.dark
        return VStack(spacing: 8) {
            HStack(spacing: 12) {
                mascot(40)
                Button { island.record() } label: { Label(S.recordStart(), systemImage: "circle.fill") }
                    .buttonStyle(PillButtonStyle(fill: hexColor(dark.accent), ink: hexColor(dark.bg)))
            }
            microphone.font(.caption).foregroundStyle(.secondary)
            Button(S.trayOpen()) { island.actions.open(nil) }.controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { cardBackground }
    }

    @ViewBuilder private var cardBackground: some View {
        if forceOpaque ?? (reduceTransparency || contrast == .increased) { Color.black } else { Rectangle().fill(.ultraThinMaterial) }
    }
}
