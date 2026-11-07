// The mascot in a Canvas under a TimelineView that runs only while she is moving and visible (Mac design 6).

import SwiftUI

enum MascotState: Equatable {
    case idle
    case listening(level: Float)
    case paused
    /// `since` is the moment the spin started; the check appears at `readyCheckMs`.
    case ready(since: Date)
}

/// The three brand files the mascot needs, read once at launch.
struct MascotArtSet: Sendable {
    let base: MascotArt
    let recording: MascotArt
    let ready: MascotArt
    static func load(_ bundle: Bundle) throws -> MascotArtSet {
        func read(_ name: String) throws -> MascotArt {
            guard let url = bundle.url(forResource: name, withExtension: "svg") else { throw CocoaError(.fileNoSuchFile) }
            return try MascotArt.parse(String(contentsOf: url, encoding: .utf8))
        }
        return MascotArtSet(base: try read("delia-base"), recording: try read("delia-recording"), ready: try read("delia-ready"))
    }
}

struct MascotView: View {
    let art: MascotArtSet
    let colours: BrandColours
    let presence: PresenceConfig
    let state: MascotState
    /// False while the panel is occluded; then nothing is scheduled.
    let visible: Bool
    let label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blinking = false
    @State private var blinkTask: Task<Void, Never>?
    /// The `since` of the ready animation whose check has landed; from then on she is still.
    @State private var landed: Date?
    @State private var readyTask: Task<Void, Never>?

    /// Only the ready spin needs a clock: the listening wave redraws when its sampled level changes (the Canvas depends
    /// on `state`) and a blink when it starts and ends. False always under Reduce Motion.
    private var spinning: Bool {
        guard visible, !reduceMotion, case .ready(let since) = state else { return false }
        return landed != since
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / Double(presence.waveFps), paused: !spinning)) { context in
            Canvas { gc, size in draw(&gc, size: size, now: context.date) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isImage)
        .onAppear { scheduleReadyEnd(); scheduleBlink() }
        .onChange(of: state) { scheduleReadyEnd() }
        .onChange(of: visible) { scheduleReadyEnd(); scheduleBlink() }
        .onChange(of: reduceMotion) { scheduleReadyEnd(); scheduleBlink() }
        .onDisappear { blinkTask?.cancel(); blinkTask = nil; blinking = false; readyTask?.cancel(); readyTask = nil }
    }

    /// The ready animation ends at `readyCheckMs`; then the timeline stops and the still check stays.
    private func scheduleReadyEnd() {
        readyTask?.cancel(); readyTask = nil
        guard case .ready(let since) = state, landed != since else { return }
        guard visible, !reduceMotion else { landed = since; return } // nothing to animate: the still check at once
        let wait = max(0, Int(Double(presence.readyCheckMs) - Date().timeIntervalSince(since) * 1000))
        readyTask = Task { @MainActor in
            guard (try? await Task.sleep(for: .milliseconds(wait))) != nil else { return }
            landed = since
        }
    }

    /// One scheduled blink at a time, only while visible and motion is allowed.
    private func scheduleBlink() {
        blinkTask?.cancel(); blinkTask = nil; blinking = false
        guard visible, !reduceMotion else { return }
        blinkTask = Task { @MainActor in
            guard (try? await Task.sleep(for: .milliseconds(Int.random(in: presence.blinkMinMs...presence.blinkMaxMs)))) != nil else { return }
            blinking = true
            guard (try? await Task.sleep(for: .milliseconds(presence.blinkMs))) != nil else { return }
            scheduleBlink()
        }
    }

    private func draw(_ gc: inout GraphicsContext, size: CGSize, now: Date) {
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
        switch state {
        case .listening(let level):
            if !reduceMotion { bodyCommands = bodyWithWave(bodyCommands, wave: art.base.path(id: "bottom-wave")?.commands ?? [], level: CGFloat(min(1, max(0, level)))) }
            fallthrough
        case .paused:
            let g = art.recording.groupTransform
            t = t.translatedBy(x: g.translate.x, y: g.translate.y).scaledBy(x: g.scale, y: g.scale)
            light = art.recording.circles.filter { $0.fill != nil } // the eyes take their fill from their group
        case .ready(let since):
            let elapsed = landed == since || reduceMotion ? .infinity : now.timeIntervalSince(since) * 1000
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
        let lightColour = hexColor(state == .paused ? colours.tokens.dark.muted : colours.tokens.dark.recording)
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
