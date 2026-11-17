// The mascot in a Canvas under a TimelineView that runs only while she turns and is visible (Mac design 6), with depth:
// a top light, a soft highlight, a small shadow under her and, where her caller asks, a glow (docs/brand/identity.md).
// Her clocks are in MascotMotion; this file only draws.

import SwiftUI

struct MascotView: View {
    let art: MascotArtSet
    let colours: BrandColours
    let presence: PresenceConfig
    let state: MascotState
    /// False while the panel is occluded; then nothing is scheduled.
    let visible: Bool
    let label: String
    /// A soft glow in her coral behind her, for her larger appearances on dark.
    var glow = false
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
        .background {
            if glow {
                GeometryReader { g in
                    let coral = hexColor(colours.tokens.brand.coral)
                    RadialGradient(stops: [.init(color: coral.opacity(0.3), location: 0), .init(color: coral.opacity(0.1), location: 0.45),
                                           .init(color: coral.opacity(0), location: 1)], center: .center, startRadius: 0, endRadius: g.size.width * 0.75)
                        .frame(width: g.size.width * 1.5, height: g.size.height * 1.5).position(x: g.size.width / 2, y: g.size.height * 0.6)
                }
                .allowsHitTesting(false)
            }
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
        // A small soft shadow under her, in the brand space below her base: a round fade squashed flat.
        let foot = CGPoint(x: bounds.midX, y: bounds.maxY + 4), reach = bounds.width * 0.34
        var under = gc
        under.concatenate(CGAffineTransform(translationX: foot.x, y: foot.y).scaledBy(x: 1, y: 0.12).translatedBy(x: -foot.x, y: -foot.y).concatenating(t))
        under.fill(Path(ellipseIn: CGRect(x: foot.x - reach, y: foot.y - reach, width: 2 * reach, height: 2 * reach)),
                   with: .radialGradient(Gradient(colors: [.black.opacity(0.32), .black.opacity(0)]), center: foot, startRadius: 0, endRadius: reach))
        // The gradient runs corner to corner of the body's box, as the SVG's objectBoundingBox, and turns with her.
        let gradient = Gradient(stops: art.base.stops.map { Gradient.Stop(color: hexColor($0.color), location: $0.offset) })
        let body = Path(outline).applying(t)
        gc.fill(body, with: .linearGradient(gradient, startPoint: CGPoint(x: bounds.minX, y: bounds.minY).applying(t),
                                            endPoint: CGPoint(x: bounds.maxX, y: bounds.maxY).applying(t)))
        // Lit from above: a light that fades down her body, a soft highlight high on her left, a little shade at her base.
        var lit = gc
        lit.clip(to: body)
        lit.concatenate(t)
        lit.fill(Path(bounds), with: .linearGradient(Gradient(stops: [.init(color: .white.opacity(0.3), location: 0),
            .init(color: .white.opacity(0), location: 0.55), .init(color: .black.opacity(0), location: 0.7), .init(color: .black.opacity(0.1), location: 1)]),
            startPoint: CGPoint(x: bounds.midX, y: bounds.minY), endPoint: CGPoint(x: bounds.midX, y: bounds.maxY)))
        let shine = CGPoint(x: bounds.midX - bounds.width * 0.11, y: bounds.minY + bounds.height * 0.4)
        lit.fill(Path(ellipseIn: CGRect(x: shine.x - 20, y: shine.y - 20, width: 40, height: 40)),
                 with: .radialGradient(Gradient(colors: [.white.opacity(0.32), .white.opacity(0)]), center: shine, startRadius: 0, endRadius: 20))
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
        // At the notch she is about 22 points tall, so her light grows to at least 3 points across, still clear of her.
        let grow = max(1, 1.5 / ((light.filter { $0.opacity == 1 }.map(\.radius).max() ?? 1.5) * scale))
        for dot in light {
            let c = dot.center.applying(plain), r = dot.radius * scale * grow
            gc.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(lightColour.opacity(dot.opacity)))
        }
        if let check {
            let path = CGMutablePath(); path.add(check.commands, transform: plain)
            gc.stroke(Path(path), with: .color(hexColor(colours.tokens.dark.success)),
                      style: StrokeStyle(lineWidth: (check.strokeWidth ?? 1) * scale, lineCap: .round, lineJoin: .round))
        }
    }
}
