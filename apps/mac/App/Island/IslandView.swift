// The island's content (Mac design 6): one black shape out of the notch that springs between its forms (recording R40,
// R42). At rest the notch a little wider with the mascot in it, still; while recording or with notes ready, wider, with
// her left of the notch and the time or "Notes ready" right of it; under the pointer, one black panel with a dark card,
// and so is a meeting's prompt or heads-up, on its own (detection R4, calendar R12). Its controls are real buttons outside the
// mascot's Canvas.

import DeliaCore
import SwiftUI

struct IslandView: View {
    let island: IslandController
    let art: MascotArtSet
    let colours: BrandColours
    /// The chosen microphone's line on the open resting island.
    var microphone: MicrophoneLine? = nil
    /// The recording controller, whose Stop taken and Pause held the recording's island follows as the window's controls do
    /// (recording R40); with none, as in a check's synthetic island, nothing is held.
    var recording: RecordingController? = nil
    /// Tests set Increase Contrast and Reduce Motion through these, as a test cannot set the system's; the app reads them.
    var increasedContrast: Bool? = nil
    var reducedMotion: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var sizes: IslandSizes { island.presence.island }
    private var strong: Bool { increasedContrast ?? (contrast == .increased) }
    private var still: Bool { reducedMotion ?? reduceMotion }
    private var secondary: Color { strong ? .white : Color(white: 0.55) }
    private var red: Color { hexColor(colours.tokens.dark.recording) }
    private var spring: Animation { .spring(response: Double(sizes.springResponseMs) / 1000, dampingFraction: sizes.springDamping) }

    private var mascotState: MascotState {
        switch island.phase {
        case .hidden, .rest, .prompt: .idle
        case .recording(let r): r.paused || recording?.stopMs != nil ? .paused : .listening(level: island.sources.map(\.level).max() ?? 0)
        case .ready: .ready(since: island.readySince)
        }
    }
    private var mascotLabel: String {
        switch island.phase {
        case .hidden, .rest, .prompt: S.appName()
        case .recording(let r): r.paused ? S.islandMascotPaused() : S.islandMascotRecording()
        case .ready: S.islandMascotReady()
        }
    }

    var body: some View {
        if let outline = island.outline, let form = island.form {
            // Opening, width, height and corners spring together as one shape. Closing, and under Reduce Motion, it changes
            // at once, as the panel shrinks to it, so nothing outside the closed island takes a click. Only the shape and its
            // mask animate, so the content that leaves goes at once, and with it a closed card's work (its microphone
            // read, its clocks).
            let opening = form != .peek && form != .compact
            let shape = IslandShape(outline), motion = still || !opening ? nil : spring
            ZStack(alignment: .top) {
                shape.fill(Color.black).animation(motion, value: outline).id(island.closings)
                Group {
                    if opening { open(outline) } else { small(outline) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .mask { shape.animation(motion, value: outline).id(island.closings) }
            }
            .environment(\.colorScheme, .dark) // always dark, whatever the system appearance
        }
    }

    /// New content fades in, with the spring or, under Reduce Motion, a short fade, which is then all that moves.
    private var arrival: AnyTransition {
        .asymmetric(insertion: .opacity.animation(still ? .easeOut(duration: Double(island.presence.hoverCardTransitionMs) / 1000) : spring),
                    removal: .identity)
    }

    /// The peek and the compact island: the mascot left of the notch, and right of it the time or "Notes ready".
    private func small(_ outline: IslandGeometry) -> some View {
        let middle = island.row?.width ?? 0
        let side = (outline.rect.width - middle) / 2
        return HStack(spacing: 0) {
            // As far from the island's edge as the words are on the other side; the peek is only as wide as she needs.
            mascot(island.presence.mascotPoints).padding(.leading, min(sizes.cardInsetPoints, (side - island.presence.mascotPoints) / 2))
                .frame(width: side, alignment: .leading)
            Color.clear.frame(width: middle)
            ZStack(alignment: .trailing) { // a slot of its own even when empty, so she stays left of the notch
                if let r = island.recording {
                    let stopMs = recording?.stopMs
                    // "Paused", or "Saving" once a Stop is taken, above the time, so an hour's time fits in any language.
                    VStack(alignment: .trailing, spacing: 0) {
                        if stopMs != nil || r.paused {
                            Text(stopMs != nil ? S.notesStageSaving() : S.recordPaused())
                                .font(.system(size: 9, weight: .medium)).foregroundStyle(secondary).accessibilityHidden(true)
                        }
                        ElapsedText(startMs: r.startMs, endMs: stopMs, paused: r.paused, visible: island.visible, compact: true,
                                    font: .system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white)
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                } else if case .ready(let id) = island.phase {
                    // A button too, so VoiceOver can open the note without the pointer.
                    Button { island.actions.open(id); island.hide() } label: {
                        Text(S.islandNotesReady()).font(Font(readyFont)).foregroundStyle(.white).lineLimit(1).fixedSize() // the check is the mascot's
                    }
                    .buttonStyle(.plain).accessibilityHint(S.islandOpen())
                }
            }
            .padding(.trailing, sizes.cardInsetPoints)
            .frame(width: side, alignment: .trailing)
        }
        .frame(width: outline.rect.width, height: outline.rect.height)
        .transition(arrival)
    }

    /// The open island: the menu-bar row in the panel's own black, then one dark card.
    private func open(_ outline: IslandGeometry) -> some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: island.row?.height ?? 0)
            HStack(spacing: 16) {
                mascot(sizes.cardMascotPoints, glow: true)
                VStack(alignment: .leading, spacing: 8) {
                    if let r = island.recording { recordingCard(r) }
                    else if case .ready(let id) = island.phase { readyCard(id) }
                    else if let offer = island.prompt { promptCard(offer) }
                    else { restCard }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(sizes.cardPaddingPoints)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: sizes.cardCornerPoints, style: .circular).fill(Color(white: 0.11)))
            .overlay(RoundedRectangle(cornerRadius: sizes.cardCornerPoints, style: .circular)
                .strokeBorder(Color.white.opacity(strong ? 0.6 : 0.06), lineWidth: 1))
            .padding([.horizontal, .bottom], sizes.cardInsetPoints)
            .padding(.top, 2)
        }
        .frame(width: outline.rect.width, height: outline.rect.height)
        .transition(arrival)
    }

    private func title(_ title: String, _ line: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
            Text(line).font(.system(size: 12)).foregroundStyle(secondary)
        }
    }

    /// At rest: Record and Open Delia, and the chosen microphone; no Settings (recording R42).
    @ViewBuilder private var restCard: some View {
        title(S.appName(), S.islandRestReady())
        HStack(spacing: 6) {
            Button { island.record() } label: {
                HStack(spacing: 6) {
                    Circle().fill(red).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(S.recordStart())
                }
            }
            .buttonStyle(IslandCapsule(primary: true, strong: strong, sizes: sizes))
            Button(S.trayOpen()) { island.actions.open(nil) }.buttonStyle(IslandCapsule(primary: false, strong: strong, sizes: sizes))
        }
        microphone.font(.system(size: 11)).foregroundStyle(secondary)
    }

    /// The recording: its time, the newest live line, each source's state, level and warnings, and Stop, Pause or
    /// Resume, and Open note. Once a Stop is taken it says "Saving", its time stopped at the Stop.
    @ViewBuilder private func recordingCard(_ r: RecordingSummary) -> some View {
        let line = r.liveWarning != nil ? S.noteLiveStopped() : r.newestLine, stopMs = recording?.stopMs
        HStack(spacing: 6) {
            Circle().fill(r.paused || stopMs != nil ? secondary : red).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(stopMs != nil ? S.notesStageSaving() : r.paused ? S.recordPaused() : S.notesStatusRecording())
                .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .accessibilityHidden(true) // the time reads the whole line
            ElapsedText(startMs: r.startMs, endMs: stopMs, paused: r.paused, visible: island.visible, compact: true, font: .system(size: 12, design: .monospaced))
                .foregroundStyle(secondary)
        }
        .lineLimit(1)
        if !line.isEmpty { Text(line).font(.system(size: 13)).foregroundStyle(.white).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
        if island.levelsUnavailable { Text(S.islandLevelsUnavailable()).font(.system(size: 11)).foregroundStyle(secondary).lineLimit(2) }
        if !island.sources.isEmpty {
            HStack(alignment: .top, spacing: 14) {
                ForEach(island.sources, id: \.info.kind) { source in
                    let name = source.info.kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem()
                    let state = r.paused ? S.recordPaused() : source.connected ? S.notesStatusRecording() : S.recordSourceOff()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(S.captureSourceState(name, state)).font(.system(size: 11)).foregroundStyle(secondary).lineLimit(1).minimumScaleFactor(0.8)
                    LevelBar(level: r.paused || stopMs != nil ? 0 : Double(source.level), name: name)
                            .frame(width: sizes.meterWidthPoints, height: sizes.meterHeightPoints)
                        ForEach(source.info.warnings, id: \.self) {
                            Text(warningText($0, source: source.info.kind)).font(.system(size: 10)).foregroundStyle(secondary).lineLimit(2)
                        }
                    }
                }
            }
        }
        Spacer(minLength: 0)
        HStack(spacing: 6) {
            Button(S.recordStop()) { island.actions.stop() }.buttonStyle(IslandCapsule(primary: true, strong: strong, sizes: sizes))
                .disabled(recording?.stopAsked == true)
            Button(r.paused ? S.recordResume() : S.recordPause()) { island.togglePause() }.buttonStyle(IslandCapsule(primary: false, strong: strong, sizes: sizes))
                .disabled(recording?.pauseHeld == true)
            Button(S.islandOpen()) { island.actions.open(r.noteID) }.buttonStyle(IslandCapsule(primary: false, strong: strong, sizes: sizes))
        }
        .layoutPriority(1)
    }

    /// A meeting's prompt (detection R4, R8, calendar R12): "Meeting detected · Zoom" or "Starting soon · <title>", the titles on
    /// one line and not Delia's words, then Record, or Open Delia for several meetings, which Record cannot tell apart, and Not
    /// now, named after the prompt. A stop's line (note R25): the line, then Open note and Not now.
    @ViewBuilder private func promptCard(_ offer: IslandOffer) -> some View {
        if offer.kind == .stopped { stoppedCard(offer) } else { meetingCard(offer) }
    }
    @ViewBuilder private func stoppedCard(_ offer: IslandOffer) -> some View {
        Text(offer.text).font(.system(size: 15, weight: .bold)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.85)
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 6) {
            Button(S.islandOpen()) { island.openStopped(offer) }.buttonStyle(IslandCapsule(primary: true, strong: strong, sizes: sizes))
            Button(S.detectionDismiss()) { island.answerPrompt(record: false, shown: offer) }.buttonStyle(IslandCapsule(primary: false, strong: strong, sizes: sizes))
        }
    }
    @ViewBuilder private func meetingCard(_ offer: IslandOffer) -> some View {
        let meeting = offer.kind == .meeting
        let several = if case .meeting(let heads) = offer { heads.events.count > 1 } else { false }
        Text(offer.text).font(.system(size: 15, weight: .bold)).foregroundStyle(.white).lineLimit(meeting ? 1 : 2).minimumScaleFactor(0.85)
            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(meeting ? "external.heads-up" : "")
        HStack(spacing: 6) {
            Button { island.answerPrompt(record: true, shown: offer) } label: {
                if several { Text(S.trayOpen()) } else {
                    HStack(spacing: 6) {
                        Circle().fill(red).frame(width: 7, height: 7).accessibilityHidden(true)
                        Text(S.recordStart())
                    }
                }
            }
            .buttonStyle(IslandCapsule(primary: true, strong: strong, sizes: sizes))
            Button(S.detectionDismiss()) { island.answerPrompt(record: false, shown: offer) }.buttonStyle(IslandCapsule(primary: false, strong: strong, sizes: sizes))
        }
    }

    /// Notes ready: Open note opens the note and returns the island to rest.
    @ViewBuilder private func readyCard(_ id: String) -> some View {
        title(S.appName(), S.islandNotesReady())
        Button(S.islandOpen()) { island.actions.open(id); island.hide() }.buttonStyle(IslandCapsule(primary: true, strong: strong, sizes: sizes))
    }

    private func mascot(_ size: Double, glow: Bool = false) -> some View {
        MascotView(art: art, colours: colours, presence: island.presence, state: mascotState, visible: island.mascotVisible, label: mascotLabel, glow: glow)
            .frame(width: size, height: size)
    }
}

/// "Notes ready" beside the notch, and how wide it is on one line.
@MainActor private let readyFont = NSFont.systemFont(ofSize: 11, weight: .medium)
@MainActor func readyWidth(_ words: String) -> CGFloat { (words as NSString).size(withAttributes: [.font: readyFont]).width.rounded(.up) }

/// The island's one outline, centred at the top of its rect: `width` by `height`, with concave ears flaring into the top
/// edge while `shoulder` is negative and convex top corners while it is positive, so it passes through square corners
/// as it springs; size and corners animate together.
struct IslandShape: Shape {
    var width: CGFloat
    var height: CGFloat
    var shoulder: CGFloat
    var bottom: CGFloat
    init(_ outline: IslandGeometry) {
        width = outline.rect.width; height = outline.rect.height; shoulder = outline.top - outline.ear; bottom = outline.bottom
    }
    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(width, height), AnimatablePair(shoulder, bottom)) }
        set { width = newValue.first.first; height = newValue.first.second; shoulder = newValue.second.first; bottom = newValue.second.second }
    }
    func path(in rect: CGRect) -> Path {
        let left = rect.midX - width / 2, right = rect.midX + width / 2, top = rect.minY, base = rect.minY + height
        let b = max(0, min(bottom, width / 2, height / 2)), s = min(abs(shoulder), height / 2)
        var p = Path()
        if shoulder < 0 { // the ears: fillets outside the body, tangent to the top edge
            p.move(to: CGPoint(x: left - s, y: top))
            p.addLine(to: CGPoint(x: right + s, y: top))
            p.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: base), radius: s)
        } else {
            p.move(to: CGPoint(x: left + s, y: top))
            p.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: base), radius: s)
        }
        p.addArc(tangent1End: CGPoint(x: right, y: base), tangent2End: CGPoint(x: left, y: base), radius: b)
        p.addArc(tangent1End: CGPoint(x: left, y: base), tangent2End: CGPoint(x: left, y: top), radius: b)
        if shoulder < 0 {
            p.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: left - s, y: top), radius: s)
        } else {
            p.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: right, y: top), radius: s)
        }
        p.closeSubpath()
        return p
    }
}

/// The island's capsules: white with black text for the main action, dark grey with white text for the others; with
/// Increase Contrast the dark ones are outlined. One that cannot act is dimmed.
private struct IslandCapsule: ButtonStyle {
    let primary: Bool
    let strong: Bool
    let sizes: IslandSizes
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
            .foregroundStyle(primary ? Color.black : .white)
            .padding(.horizontal, sizes.capsuleHorizontalPoints).padding(.vertical, sizes.capsuleVerticalPoints)
            .background(Capsule().fill(primary ? Color.white : Color.white.opacity(0.12)).opacity(configuration.isPressed ? 0.7 : 1))
            .overlay { if strong && !primary { Capsule().strokeBorder(Color.white.opacity(0.7), lineWidth: 1) } }
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.4) // dimmed, as a system button is
    }
}

/// A source's level as a thin bar; VoiceOver reads it as a meter named for its source.
private struct LevelBar: View {
    let level: Double
    let name: String
    var body: some View {
        Capsule().fill(Color.white.opacity(0.12))
            .overlay(alignment: .leading) {
                GeometryReader { g in Capsule().fill(Color.white).frame(width: g.size.width * min(1, max(0, level))) }
            }
            .accessibilityRepresentation { ProgressView(value: min(1, max(0, level)), total: 1).accessibilityLabel(name) }
    }
}
