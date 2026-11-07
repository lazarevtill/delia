// The mascot in a Canvas under a TimelineView that runs only while she turns and is visible (Mac design 6). Her clocks
// are in MascotMotion; this file only draws.

import SwiftUI

struct MascotView: View {
    let art: MascotArtSet
    let colours: BrandColours
    let presence: PresenceConfig
    let state: MascotState
    /// False while the panel is occluded; then nothing is scheduled.
    let visible: Bool
    let label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = MascotMotion()

    var body: some View {
        let spinning = motion.spinning(state, visible: visible, reduceMotion: reduceMotion)
        let finished = if case .ready(let since) = state { motion.landed == since || reduceMotion } else { false }
        TimelineView(.animation(minimumInterval: 1 / Double(presence.waveFps), paused: !spinning)) { context in
            // Equatable, so a level the wave's cap holds back does not redraw her; the date matters only while she turns.
            MascotDrawing(art: art, colours: colours, presence: presence, pose: motion.pose(state), blinking: motion.blinking,
                          finished: finished, now: spinning ? context.date : .distantPast).equatable()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isImage)
        .onAppear(perform: update)
        .onChange(of: state, update)
        .onChange(of: visible, update)
        .onChange(of: reduceMotion, update)
        .onDisappear { motion.stop() }
    }

    private func update() { motion.update(state, visible: visible, reduceMotion: reduceMotion, presence: presence) }
}

/// One still frame of her.
private struct MascotDrawing: View, Equatable {
    let art: MascotArtSet
    let colours: BrandColours
    let presence: PresenceConfig
    /// The state with the wave's held level.
    let pose: MascotState
    let blinking: Bool
    /// The ready check has landed, or Reduce Motion shows it at once.
    let finished: Bool
    let now: Date

    var body: some View { Canvas { gc, size in draw(&gc, size: size) } }

    private func draw(_ gc: inout GraphicsContext, size: CGSize) {
        let box = art.base.viewBox
        let scale = min(size.width / box.width, size.height / box.height)
        // The brand space fitted and centred; the recording light and the check stay where their files place them.
        let plain = CGAffineTransform(translationX: (size.width - box.width * scale) / 2, y: (size.height - box.height * scale) / 2)
            .scaledBy(x: scale, y: scale).translatedBy(x: -box.minX, y: -box.minY)
        var t = plain
        var bodyCommands = art.base.path(id: "body")?.commands ?? []
        var light: [SVGCircle] = []
        var check: SVGPath?
        var turn: Double = 0
        switch pose {
        case .listening(let level):
            bodyCommands = bodyWithWave(bodyCommands, wave: art.base.path(id: "bottom-wave")?.commands ?? [], level: CGFloat(min(1, max(0, level))))
            fallthrough
        case .paused:
            let g = art.recording.groupTransform
            t = t.translatedBy(x: g.translate.x, y: g.translate.y).scaledBy(x: g.scale, y: g.scale)
            light = art.recording.circles.filter { $0.fill != nil } // the eyes take their fill from their group
        case .ready(let since):
            let elapsed = finished ? .infinity : now.timeIntervalSince(since) * 1000
            turn = min(1, max(0, elapsed / Double(presence.readySpinMs)))
            if elapsed >= Double(presence.readyCheckMs) { check = art.ready.path(cls: "check") }
        case .idle: break
        }
        let outline = CGMutablePath(); outline.add(bodyCommands, transform: .identity)
        let bounds = outline.boundingBoxOfPath
        // The spin turns the body about its own centre, once (docs/brand/motion.md).
        if turn > 0 && turn < 1 {
            t = t.translatedBy(x: bounds.midX, y: bounds.midY).rotated(by: turn * 2 * .pi).translatedBy(x: -bounds.midX, y: -bounds.midY)
        }
        // The gradient runs corner to corner of the body's box, as the SVG's objectBoundingBox, and turns with her.
        let gradient = Gradient(stops: art.base.stops.map { Gradient.Stop(color: hexColor($0.color), location: $0.offset) })
        gc.fill(Path(outline).applying(t), with: .linearGradient(gradient, startPoint: CGPoint(x: bounds.minX, y: bounds.minY).applying(t),
                                                                  endPoint: CGPoint(x: bounds.maxX, y: bounds.maxY).applying(t)))
        let eyes = hexColor(colours.tokens.brand.eyes)
        let unit = hypot(t.a, t.b) // brand units to points, under any turn
        for eye in art.base.circles {
            let c = eye.center.applying(t), r = eye.radius * unit
            if blinking {
                var line = Path(); line.move(to: CGPoint(x: c.x - r, y: c.y)); line.addLine(to: CGPoint(x: c.x + r, y: c.y))
                gc.stroke(line, with: .color(eyes), style: StrokeStyle(lineWidth: max(1, r / 2), lineCap: .round))
            } else {
                gc.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(eyes))
            }
        }
        // The island is always dark, so the light and the check take the dark tokens.
        let lightColour = hexColor(pose == .paused ? colours.tokens.dark.muted : colours.tokens.dark.recording)
        for dot in light {
            let c = dot.center.applying(plain), r = dot.radius * scale
            gc.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(lightColour.opacity(dot.opacity)))
        }
        if let check {
            let path = CGMutablePath(); path.add(check.commands, transform: plain)
            gc.stroke(Path(path), with: .color(hexColor(colours.tokens.dark.success)),
                      style: StrokeStyle(lineWidth: (check.strokeWidth ?? 1) * scale, lineCap: .round, lineJoin: .round))
        }
    }
}
